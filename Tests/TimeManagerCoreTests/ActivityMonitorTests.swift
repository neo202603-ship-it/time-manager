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

    func testDayBoundaryClosesAndReopensCurrentActivity() async {
        let fixture = Fixture(app: codex)
        await fixture.monitor.tick()
        fixture.clock.advance(by: 10)

        await fixture.monitor.handleDayBoundary()
        fixture.clock.advance(by: 5)
        await fixture.monitor.stop()

        let saved = await fixture.writer.saved
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved.map(\.identity), [codex, codex])
        XCTAssertEqual(saved[0].end, saved[1].start)
    }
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
                idleThreshold: idleThreshold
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
    func set(_ value: String?) { self.value = value }
    func activeDomain(for bundleID: String) throws -> String? { value }
}

private actor MemoryWriter: ActivityIntervalWriting {
    private(set) var saved: [ActivityInterval] = []
    private(set) var flushCount = 0
    func enqueue(_ interval: ActivityInterval) { saved.append(interval) }
    func flush() { flushCount += 1 }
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
