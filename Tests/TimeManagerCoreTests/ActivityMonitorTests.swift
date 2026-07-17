import Foundation
import XCTest
@testable import TimeManagerCore

final class ActivityMonitorTests: XCTestCase {
    private let codex = ActivityIdentity(appBundleID: "com.openai.codex", appName: "Codex", domain: nil)
    private let safari = ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: nil)

    func testAppAndBrowserDomainTransitionsCloseIntervals() async throws {
        let fixture = Fixture(app: codex)
        await fixture.monitor.tick()

        fixture.clock.advance(by: 5)
        await fixture.apps.set(fixture.safari)
        await fixture.browser.set("https://www.youtube.com/watch?v=private")
        await fixture.monitor.tick()

        fixture.clock.advance(by: 5)
        await fixture.browser.set("https://mail.google.com/inbox/private")
        await fixture.monitor.tick()

        let saved = await fixture.writer.saved
        XCTAssertEqual(saved.map(\.identity), [codex, ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: "youtube.com")])
    }

    func testNilBrowserDomainKeepsAppIdentityAndReportsLimitedPermission() async {
        let fixture = Fixture(app: safari)
        await fixture.browser.set(nil)

        await fixture.monitor.tick()

        let state = await fixture.monitor.state
        XCTAssertEqual(state.currentActivity, safari)
        XCTAssertTrue(state.browserPermissionLimited)
    }

    func testBrowserDomainProviderIsNeverInvokedWhenDomainTrackingOptedOut() async {
        let fixture = Fixture(app: safari, domainTrackingEnabled: false)
        await fixture.monitor.tick()
        let requestCount = await fixture.browser.requestCount
        let state = await fixture.monitor.state
        XCTAssertEqual(requestCount, 0)
        XCTAssertEqual(state.currentActivity, safari)
    }

    func testPauseClosesCurrentIntervalAndIgnoresObservationsUntilResume() async {
        let fixture = Fixture(app: codex)
        await fixture.monitor.tick()
        fixture.clock.advance(by: 5)

        await fixture.monitor.pause()
        await fixture.apps.set(safari)
        fixture.clock.advance(by: 5)
        await fixture.monitor.tick()
        let pausedSaved = await fixture.writer.saved
        XCTAssertEqual(pausedSaved.count, 1)

        await fixture.monitor.resume()
        await fixture.monitor.tick()
        fixture.clock.advance(by: 5)
        await fixture.monitor.stop()
        let saved = await fixture.writer.saved
        XCTAssertEqual(saved.map(\.identity), [codex, safari])
    }

    func testPauseWaitsForClosedIntervalToPersist() async {
        let clock = FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0)
        let writer = DelayedFlushWriter()
        let monitor = makeMonitor(clock: clock, apps: FakeApps(codex), writer: writer)
        await monitor.tick()
        clock.advance(by: 5)
        let completion = CompletionProbe()

        let pauseTask = Task {
            await monitor.pause()
            await completion.markCompleted()
        }
        let flushStarted = await writer.waitUntilFlushStarted()

        XCTAssertTrue(flushStarted)
        let completedBeforeRelease = await completion.value
        XCTAssertFalse(completedBeforeRelease)
        if flushStarted { await writer.releaseFlush() }
        await pauseTask.value
        let completedAfterRelease = await completion.value
        XCTAssertTrue(completedAfterRelease)
    }

    func testPauseAndShutdownReturnWithinBudgetWhenPersistenceStaysUnavailable() async {
        let writer = PermanentlyFailingFlushWriter()
        let monitor = makeMonitor(clock: FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0), apps: FakeApps(codex), writer: writer)
        await monitor.tick()
        let paused = await monitor.pause(flushTimeout: .milliseconds(10))
        XCTAssertFalse(paused)
        let pausedAgain = await monitor.pause(flushTimeout: .milliseconds(10))
        XCTAssertFalse(pausedAgain, "paused state must still report pending writer failure")
        await monitor.resume()
        await monitor.tick()
        let stopped = await monitor.stop(flushTimeout: .milliseconds(10))
        XCTAssertFalse(stopped)
        let state = await monitor.state
        XCTAssertFalse(state.isTracking)
    }

    func testIdleClosesAtLastInputAndFreshInputStartsNewInterval() async {
        let fixture = Fixture(app: codex, idleThreshold: 300)
        await fixture.monitor.tick()
        fixture.clock.advance(by: 400)
        await fixture.idle.set(300)
        await fixture.monitor.tick()

        let idleSaved = await fixture.writer.saved
        XCTAssertEqual(idleSaved.first?.duration, 100)

        await fixture.idle.set(0)
        fixture.clock.advance(by: 1)
        await fixture.monitor.tick()
        fixture.clock.advance(by: 5)
        await fixture.monitor.stop()
        let saved = await fixture.writer.saved
        XCTAssertEqual(saved.count, 2)
    }

    func testSleepClosesAndWakeAllowsFreshObservation() async {
        let fixture = Fixture(app: codex)
        await fixture.monitor.tick()
        fixture.clock.advance(by: 5)
        await fixture.monitor.handleSleep()

        fixture.clock.advance(by: 5)
        await fixture.monitor.tick()
        let sleepingSaved = await fixture.writer.saved
        XCTAssertEqual(sleepingSaved.count, 1)

        await fixture.monitor.handleWake()
        await fixture.monitor.tick()
        fixture.clock.advance(by: 5)
        await fixture.monitor.stop()
        let saved = await fixture.writer.saved
        XCTAssertEqual(saved.count, 2)
    }

    func testSleepWaitsForClosedIntervalToPersist() async {
        let clock = FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0)
        let writer = DelayedFlushWriter()
        let monitor = makeMonitor(clock: clock, apps: FakeApps(codex), writer: writer)
        await monitor.tick()
        clock.advance(by: 5)
        let completion = CompletionProbe()

        let sleepTask = Task {
            await monitor.handleSleep()
            await completion.markCompleted()
        }
        let flushStarted = await writer.waitUntilFlushStarted()

        XCTAssertTrue(flushStarted)
        let completedBeforeRelease = await completion.value
        XCTAssertFalse(completedBeforeRelease)
        if flushStarted { await writer.releaseFlush() }
        await sleepTask.value
        let completedAfterRelease = await completion.value
        XCTAssertTrue(completedAfterRelease)
    }

    func testStopFlushesCurrentIntervalAndCancelsLoop() async {
        let sleeper = GateSleeper()
        let fixture = Fixture(app: codex, sleeper: sleeper)
        await fixture.monitor.start()
        await sleeper.waitUntilCallCount(1)
        fixture.clock.advance(by: 5)

        await fixture.monitor.stop()

        let saved = await fixture.writer.saved
        let flushCount = await fixture.writer.flushCount
        let state = await fixture.monitor.state
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(flushCount, 1)
        XCTAssertFalse(state.isTracking)
    }

    func testEmergencyStopDoesNotJoinBlockedPollAndRejectsStaleObservation() async {
        let clock = FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0)
        let apps = FirstThenBlockingApps(first: codex, blocked: safari)
        let writer = MemoryWriter()
        let sleeper = GateSleeper()
        let monitor = makeMonitor(clock: clock, apps: apps, writer: writer, sleeper: sleeper)
        await monitor.start()
        await sleeper.waitUntilCallCount(1)
        clock.advance(by: 5)
        await sleeper.releaseOne()
        await apps.waitUntilBlocked()

        let startedAt = ContinuousClock.now
        let flushed = await monitor.emergencyStop(flushTimeout: .seconds(1))
        let elapsed = ContinuousClock.now - startedAt
        let stateAfterEmergencyStop = await monitor.state
        let savedAfterEmergencyStop = await writer.saved

        XCTAssertTrue(flushed)
        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertFalse(stateAfterEmergencyStop.isTracking)
        XCTAssertEqual(savedAfterEmergencyStop.map(\.identity), [codex])

        await apps.releaseBlocked()
        await apps.waitUntilCompleted()
        for _ in 0..<20 { await Task.yield() }
        let savedAfterStalePollCompleted = await writer.saved
        XCTAssertEqual(savedAfterStalePollCompleted.map(\.identity), [codex])
    }

    func testStartCreatesOnlyOnePollingLoop() async {
        let sleeper = GateSleeper()
        let fixture = Fixture(app: codex, sleeper: sleeper)

        await fixture.monitor.start()
        await fixture.monitor.start()
        await sleeper.waitUntilCallCount(1)

        let callCount = await sleeper.callCount
        XCTAssertEqual(callCount, 1)
        await fixture.monitor.stop()
    }

    func testStartDuringStopCannotCreateReplacementLoop() async {
        let clock = FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0)
        let sleeper = GateSleeper()
        let writer = DelayedFlushWriter()
        let monitor = makeMonitor(
            clock: clock,
            apps: FakeApps(codex),
            writer: writer,
            sleeper: sleeper
        )
        await monitor.start()
        await sleeper.waitUntilCallCount(1)
        clock.advance(by: 5)

        let stopTask = Task { await monitor.stop() }
        let flushStarted = await writer.waitUntilFlushStarted()
        XCTAssertTrue(flushStarted)
        await monitor.start()
        if flushStarted { await writer.releaseFlush() }
        await stopTask.value

        let state = await monitor.state
        let sleepCalls = await sleeper.callCount
        XCTAssertFalse(state.isTracking)
        XCTAssertEqual(sleepCalls, 1)
    }

    func testConcurrentTicksDoNotOverlapProviderReadsOrDuplicateIntervals() async {
        let clock = FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0)
        let apps = BlockingApps(codex)
        let writer = MemoryWriter()
        let monitor = makeMonitor(clock: clock, apps: apps, writer: writer)

        let first = Task { await monitor.tick() }
        await apps.waitUntilRequestCount(1)
        let second = Task { await monitor.tick() }
        for _ in 0..<10 { await Task.yield() }

        let requestCount = await apps.requestCount
        XCTAssertEqual(requestCount, 1)
        await apps.releaseAll()
        await first.value
        await second.value
        clock.advance(by: 5)
        await monitor.stop()

        let saved = await writer.saved
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.identity, codex)
    }

    func testProviderErrorDoesNotKillLoopOrExposeErrorMessage() async {
        let sleeper = GateSleeper()
        let fixture = Fixture(app: codex, sleeper: sleeper)
        await fixture.apps.failNext(with: SecretError(message: "private-window-title"))
        await fixture.monitor.start()
        await sleeper.waitUntilCallCount(1)

        let failures = await fixture.monitor.failures
        XCTAssertEqual(failures.first?.provider, .frontmostApp)
        XCTAssertEqual(failures.first?.errorType, "SecretError")
        XCTAssertFalse(failures.description.contains("private-window-title"))

        await sleeper.releaseOne()
        await sleeper.waitUntilCallCount(2)
        let state = await fixture.monitor.state
        XCTAssertEqual(state.currentActivity, codex)
        await fixture.monitor.stop()
    }

    func testDelayedDayBoundaryStillSplitsAtIntendedMidnight() async {
        let start = Date(timeIntervalSince1970: 1_000)
        let midnight = start.addingTimeInterval(10)
        let clock = FakeClock(wall: start, monotonic: 0)
        let writer = MemoryWriter()
        let monitor = makeMonitor(clock: clock, apps: FakeApps(codex), writer: writer)
        await monitor.tick()
        clock.advance(by: 20)

        await monitor.handleDayBoundary(at: midnight)
        clock.advance(by: 5)
        await monitor.stop()

        let saved = await writer.saved
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved.map(\.identity), [codex, codex])
        XCTAssertEqual(saved[0].end, midnight)
        XCTAssertEqual(saved[1].start, midnight)
        XCTAssertEqual(saved[1].end, start.addingTimeInterval(25))
    }
}

private actor PermanentlyFailingFlushWriter: ActivityIntervalWriting {
    func enqueue(_ interval: ActivityInterval) {}
    func flush() async {}
    func flush(timeout: Duration) async -> Bool { false }
}

private func makeMonitor(
    clock: FakeClock,
    apps: any FrontmostAppProviding,
    writer: any ActivityIntervalWriting,
    sleeper: any ActivityMonitorSleeping = GateSleeper()
) -> ActivityMonitor {
    ActivityMonitor(
        clock: clock,
        frontmostApp: apps,
        idleTime: FakeIdle(),
        browserDomain: FakeBrowser(),
        writer: writer,
        sleeper: sleeper,
        pollInterval: .seconds(5),
        idleThreshold: 300
    )
}

private extension ActivityMonitorTests {
    final class Fixture: @unchecked Sendable {
        let safari = ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: nil)
        let clock: FakeClock
        let apps: FakeApps
        let idle = FakeIdle()
        let browser = FakeBrowser()
        let writer = MemoryWriter()
        let monitor: ActivityMonitor

        init(
            app: ActivityIdentity,
            idleThreshold: TimeInterval = 300,
            domainTrackingEnabled: Bool = true,
            sleeper: any ActivityMonitorSleeping = GateSleeper()
        ) {
            clock = FakeClock(wall: Date(timeIntervalSince1970: 1_000), monotonic: 0)
            apps = FakeApps(app)
            monitor = ActivityMonitor(
                clock: clock,
                frontmostApp: apps,
                idleTime: idle,
                browserDomain: browser,
                writer: writer,
                sleeper: sleeper,
                pollInterval: .seconds(5),
                idleThreshold: idleThreshold,
                domainTrackingEnabled: domainTrackingEnabled
            )
        }
    }
}

private final class FakeClock: ActivityMonitorClock, @unchecked Sendable {
    private let lock = NSLock()
    private var wall: Date
    private var monotonic: TimeInterval

    init(wall: Date, monotonic: TimeInterval) {
        self.wall = wall
        self.monotonic = monotonic
    }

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

private actor FakeApps: FrontmostAppProviding {
    private var value: ActivityIdentity?
    private var nextError: Error?

    init(_ value: ActivityIdentity?) { self.value = value }
    func set(_ value: ActivityIdentity?) { self.value = value }
    func failNext(with error: Error) { nextError = error }

    func currentApp() throws -> ActivityIdentity? {
        if let nextError {
            self.nextError = nil
            throw nextError
        }
        return value
    }
}

private actor FakeIdle: IdleTimeProviding {
    private var value: TimeInterval = 0
    func set(_ value: TimeInterval) { self.value = value }
    func secondsSinceLastInput() throws -> TimeInterval { value }
}

private actor FakeBrowser: BrowserDomainProviding {
    private var value: String?
    private(set) var requestCount = 0
    func set(_ value: String?) { self.value = value }
    func activeDomain(for bundleID: String) throws -> String? { requestCount += 1; return value }
}

private actor MemoryWriter: ActivityIntervalWriting {
    private(set) var saved: [ActivityInterval] = []
    private(set) var flushCount = 0
    func enqueue(_ interval: ActivityInterval) { saved.append(interval) }
    func flush() { flushCount += 1 }
}

private actor DelayedFlushWriter: ActivityIntervalWriting {
    private(set) var saved: [ActivityInterval] = []
    private var flushStarted = false
    private var flushWaiter: CheckedContinuation<Void, Never>?

    func enqueue(_ interval: ActivityInterval) { saved.append(interval) }

    func flush() async {
        flushStarted = true
        await withCheckedContinuation { flushWaiter = $0 }
    }

    func waitUntilFlushStarted() async -> Bool {
        for _ in 0..<1_000 {
            if flushStarted { return true }
            await Task.yield()
        }
        return flushStarted
    }

    func releaseFlush() {
        flushWaiter?.resume()
        flushWaiter = nil
    }
}

private actor CompletionProbe {
    private(set) var value = false
    func markCompleted() { value = true }
}

private actor BlockingApps: FrontmostAppProviding {
    private let value: ActivityIdentity?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var requestCount = 0

    init(_ value: ActivityIdentity?) { self.value = value }

    func currentApp() async -> ActivityIdentity? {
        requestCount += 1
        await withCheckedContinuation { waiters.append($0) }
        return value
    }

    func waitUntilRequestCount(_ expected: Int) async {
        while requestCount < expected { await Task.yield() }
    }

    func releaseAll() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

private actor FirstThenBlockingApps: FrontmostAppProviding {
    private let first: ActivityIdentity
    private let blocked: ActivityIdentity
    private var requestCount = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var isBlocked = false
    private var completed = false

    init(first: ActivityIdentity, blocked: ActivityIdentity) {
        self.first = first
        self.blocked = blocked
    }

    func currentApp() async -> ActivityIdentity? {
        requestCount += 1
        if requestCount == 1 { return first }
        isBlocked = true
        await withCheckedContinuation { waiter = $0 }
        completed = true
        return blocked
    }

    func waitUntilBlocked() async {
        while !isBlocked { await Task.yield() }
    }

    func releaseBlocked() {
        waiter?.resume()
        waiter = nil
    }

    func waitUntilCompleted() async {
        while !completed { await Task.yield() }
    }
}

private actor GateSleeper: ActivityMonitorSleeping {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var callCount = 0

    func sleep(for duration: Duration) async throws {
        callCount += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { await self.releaseAll() }
        }
        try Task.checkCancellation()
    }

    func releaseOne() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().resume()
    }

    func releaseAll() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func waitUntilCallCount(_ expected: Int) async {
        while callCount < expected { await Task.yield() }
    }
}

private struct SecretError: Error {
    let message: String
}
