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

    func testReplacingGenerationRejectsStaleMidnightTask() async {
        let gate = GenerationGate()
        let recorder = GenerationRecorder()
        let stale = gate.begin()
        let current = gate.begin()

        if gate.isCurrent(stale) { await recorder.record("stale") }
        if gate.isCurrent(current) { await recorder.record("current") }

        let values = await recorder.values
        XCTAssertEqual(values, ["current"])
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

private actor GenerationRecorder {
    private(set) var values: [String] = []
    func record(_ value: String) { values.append(value) }
}
