import XCTest
@testable import TimeManagerCore

final class LifecycleCoordinationTests: XCTestCase {
    func testRefreshesAreSerializedAndPendingRequestsCoalesceToLatest() async {
        let coordinator = SerializedRefreshCoordinator()
        let harness = RefreshHarness()

        coordinator.request { await harness.run(1) }
        await harness.waitUntilStarted(1)
        coordinator.request { await harness.run(2) }
        coordinator.request { await harness.run(3) }
        for _ in 0..<10 { await Task.yield() }

        let beforeRelease = await harness.snapshot
        XCTAssertEqual(beforeRelease.started, [1])
        XCTAssertEqual(beforeRelease.maximumConcurrent, 1)

        await harness.releaseFirst()
        await coordinator.waitUntilIdle()

        let final = await harness.snapshot
        XCTAssertEqual(final.started, [1, 3])
        XCTAssertEqual(final.applied, [1, 3])
        XCTAssertEqual(final.maximumConcurrent, 1)
    }

    func testCancelAndWaitDoesNotReturnUntilActiveRefreshUnwinds() async {
        let coordinator = SerializedRefreshCoordinator()
        let probe = CancellationProbe()
        coordinator.request { await probe.runUntilCancelled() }
        await probe.waitUntilWaiting()

        await coordinator.cancelAndWait()

        let completed = await probe.completed
        XCTAssertTrue(completed)
    }

    func testBlockedRefreshDoesNotDelayOrderedStateAndShutdownCancelsIt() async {
        let states = StateRecorder<Int>()
        let refresh = SuspendedSideEffect()
        let lifecycle = AppLifecycleCoordinator<Int> { state in
            await states.record(state)
        }

        lifecycle.requestRefresh { await refresh.suspendThenRun() }
        await refresh.waitUntilSuspended()
        lifecycle.sendState(1)
        lifecycle.sendState(2)
        await states.waitUntilCount(2)

        let appliedBeforeShutdown = await states.values
        XCTAssertEqual(appliedBeforeShutdown, [1, 2])

        await lifecycle.shutdown()

        let refreshCompleted = await refresh.completed
        let refreshSideEffects = await refresh.sideEffectCount
        XCTAssertTrue(refreshCompleted)
        XCTAssertEqual(refreshSideEffects, 0)
    }

    func testReplacingMidnightTaskCancelsAndAwaitsSuspendedStaleSideEffect() async {
        let lifecycle = AppLifecycleCoordinator<Int> { _ in }
        let stale = SuspendedSideEffect()
        let replacement = SuspendedSideEffect()
        await lifecycle.replaceMidnightTask { await stale.suspendThenRun() }
        await stale.waitUntilSuspended()

        await lifecycle.replaceMidnightTask { await replacement.suspendThenRun() }
        await replacement.waitUntilSuspended()

        let staleCompleted = await stale.completed
        let staleSideEffects = await stale.sideEffectCount
        XCTAssertTrue(staleCompleted)
        XCTAssertEqual(staleSideEffects, 0)
        await lifecycle.shutdown()
    }
}

private actor RefreshHarness {
    struct Snapshot: Sendable {
        let started: [Int]
        let applied: [Int]
        let maximumConcurrent: Int
    }

    private var started: [Int] = []
    private var applied: [Int] = []
    private var concurrent = 0
    private var maximumConcurrent = 0
    private var firstWaiter: CheckedContinuation<Void, Never>?

    var snapshot: Snapshot { Snapshot(started: started, applied: applied, maximumConcurrent: maximumConcurrent) }

    func run(_ value: Int) async {
        started.append(value)
        concurrent += 1
        maximumConcurrent = max(maximumConcurrent, concurrent)
        if value == 1 {
            await withCheckedContinuation { firstWaiter = $0 }
        }
        applied.append(value)
        concurrent -= 1
    }

    func waitUntilStarted(_ count: Int) async {
        while started.count < count { await Task.yield() }
    }

    func releaseFirst() {
        firstWaiter?.resume()
        firstWaiter = nil
    }
}

private actor CancellationProbe {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private var waiting = false
    private(set) var completed = false

    func runUntilCancelled() async {
        started = true
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                continuation = $0
                waiting = true
            }
        } onCancel: {
            Task { await self.release() }
        }
        completed = true
    }

    func waitUntilWaiting() async {
        while !waiting { await Task.yield() }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private actor StateRecorder<Value: Sendable> {
    private(set) var values: [Value] = []

    func record(_ value: Value) { values.append(value) }

    func waitUntilCount(_ count: Int) async {
        while values.count < count { await Task.yield() }
    }
}

private actor SuspendedSideEffect {
    private var continuation: CheckedContinuation<Void, Never>?
    private var suspended = false
    private(set) var completed = false
    private(set) var sideEffectCount = 0

    func suspendThenRun() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                continuation = $0
                suspended = true
            }
        } onCancel: {
            Task { await self.release() }
        }
        if !Task.isCancelled { sideEffectCount += 1 }
        completed = true
    }

    func waitUntilSuspended() async {
        while !suspended { await Task.yield() }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}
