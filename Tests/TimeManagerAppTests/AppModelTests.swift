import Foundation
import XCTest
@testable import TimeManagerApp
import TimeManagerCore

@MainActor
final class AppModelTests: XCTestCase {
    func testStartupLoadsPersistedStatisticsWithoutWaitingForLifecycleEvent() async {
        let expectedToday = summary(date: Date(timeIntervalSince1970: 1_000), productive: 600)
        let expectedWeek = [expectedToday]
        let monitor = makeMonitor(writer: AppMemoryWriter())
        let model = AppModel(
            monitor: monitor,
            calendar: utcCalendar,
            loadStatistics: { _ in
                AppStatisticsSnapshot(today: expectedToday, week: expectedWeek)
            },
            installsLifecycleObservers: false
        )

        model.start()
        await model.waitForStartup()

        XCTAssertEqual(model.today, expectedToday)
        XCTAssertEqual(model.week, expectedWeek)
        await model.shutdown()
    }

    func testNormalShutdownWaitsForStopPersistenceWithoutCancellingFlush() async {
        let writer = CancellationAwareDelayedWriter()
        let clock = AppFakeClock()
        let monitor = makeMonitor(writer: writer, clock: clock)
        let model = AppModel(
            monitor: monitor,
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            installsLifecycleObservers: false
        )
        await monitor.tick()
        clock.advance(by: 5)
        model.start()
        await model.waitForStartup()
        let completion = AppCompletionProbe()

        let shutdown = Task { @MainActor in
            await model.shutdown()
            await completion.markCompleted()
        }
        await writer.waitUntilFlushStarted()

        let completedBeforePersistence = await completion.value
        let flushWasCancelled = await writer.wasCancelled
        XCTAssertFalse(completedBeforePersistence)
        XCTAssertFalse(flushWasCancelled)
        await writer.releaseFlush()
        await shutdown.value
        let completedAfterPersistence = await completion.value
        XCTAssertTrue(completedAfterPersistence)
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func summary(date: Date, productive: TimeInterval) -> DailySummary {
        DailySummary(
            date: date,
            productiveSeconds: productive,
            unproductiveSeconds: 0,
            neutralSeconds: 0,
            productivityScore: 100,
            activityTotals: [],
            timelineBuckets: []
        )
    }

    private func makeMonitor(
        writer: any ActivityIntervalWriting,
        clock: any ActivityMonitorClock = AppFakeClock()
    ) -> ActivityMonitor {
        ActivityMonitor(
            clock: clock,
            frontmostApp: AppFakeApps(),
            idleTime: AppFakeIdle(),
            browserDomain: AppFakeBrowser(),
            writer: writer,
            sleeper: AppGateSleeper()
        )
    }
}

private final class AppFakeClock: ActivityMonitorClock, @unchecked Sendable {
    private let lock = NSLock()
    private var wall = Date(timeIntervalSince1970: 1_000)
    private var monotonic: TimeInterval = 0

    func now() -> ActivityMonitorInstant {
        lock.withLock { ActivityMonitorInstant(wall: wall, monotonic: monotonic) }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            wall = wall.addingTimeInterval(seconds)
            monotonic += seconds
        }
    }
}

private struct AppFakeApps: FrontmostAppProviding {
    func currentApp() async -> ActivityIdentity? {
        ActivityIdentity(appBundleID: "com.openai.codex", appName: "Codex", domain: nil)
    }
}

private struct AppFakeIdle: IdleTimeProviding {
    func secondsSinceLastInput() -> TimeInterval { 0 }
}

private struct AppFakeBrowser: BrowserDomainProviding {
    func activeDomain(for bundleID: String) async -> String? { nil }
}

private actor AppMemoryWriter: ActivityIntervalWriting {
    func enqueue(_ interval: ActivityInterval) {}
    func flush() {}
}

private actor CancellationAwareDelayedWriter: ActivityIntervalWriting {
    private var continuation: CheckedContinuation<Void, Never>?
    private var flushStarted = false
    private(set) var wasCancelled = false

    func enqueue(_ interval: ActivityInterval) {}

    func flush() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                continuation = $0
                flushStarted = true
            }
        } onCancel: {
            Task { await self.cancelFlush() }
        }
    }

    func waitUntilFlushStarted() async {
        while !flushStarted { await Task.yield() }
    }

    func releaseFlush() {
        continuation?.resume()
        continuation = nil
    }

    private func cancelFlush() {
        wasCancelled = true
        releaseFlush()
    }
}

private actor AppGateSleeper: ActivityMonitorSleeping {
    private var continuation: CheckedContinuation<Void, Never>?

    func sleep(for duration: Duration) async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation = $0 }
        } onCancel: {
            Task { await self.release() }
        }
        try Task.checkCancellation()
    }

    private func release() {
        continuation?.resume()
        continuation = nil
    }
}

private actor AppCompletionProbe {
    private(set) var value = false
    func markCompleted() { value = true }
}
