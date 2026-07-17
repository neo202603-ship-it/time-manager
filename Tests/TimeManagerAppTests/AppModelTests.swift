import Foundation
import XCTest
@testable import TimeManagerApp
import TimeManagerCore

@MainActor
final class AppModelTests: XCTestCase {
    func testFirstRunSuggestsLoginItemUntilUserDeclinesOnce() async {
        let loginItems = FakeLoginItemManager(status: .notRegistered)
        let preferences = MemoryLoginItemPreferenceStore()
        let model = makeModel(loginItems: loginItems, loginItemPreferences: preferences)

        XCTAssertTrue(model.shouldSuggestLoginItem)

        model.recordLoginItemSuggestionChoice(enabled: false)

        XCTAssertFalse(model.shouldSuggestLoginItem)
        XCTAssertEqual(preferences.recordedChoice, false)
        await model.shutdown()
    }

    func testAlreadyEnabledLoginItemRecordsImplicitAcceptance() async {
        let preferences = MemoryLoginItemPreferenceStore()
        let model = makeModel(
            loginItems: FakeLoginItemManager(status: .enabled),
            loginItemPreferences: preferences
        )

        XCTAssertFalse(model.shouldSuggestLoginItem)
        XCTAssertEqual(preferences.recordedChoice, true)
        await model.shutdown()

        let relaunchedAfterExternalDisable = makeModel(
            loginItems: FakeLoginItemManager(status: .notRegistered),
            loginItemPreferences: preferences
        )
        XCTAssertFalse(relaunchedAfterExternalDisable.shouldSuggestLoginItem)
        await relaunchedAfterExternalDisable.shutdown()
    }

    func testLoginItemChangeReadsActualStatusAndSanitizesFailure() async {
        let loginItems = FakeLoginItemManager(
            status: .notRegistered,
            error: NSError(
                domain: "test",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "/Users/private/path could not register"]
            )
        )
        let model = makeModel(loginItems: loginItems)

        let changed = model.setLoginItemEnabled(true)

        XCTAssertFalse(changed)
        XCTAssertEqual(model.loginItemStatus, .notRegistered)
        XCTAssertEqual(model.operationErrorMessage, "로그인 시 실행 설정을 변경하지 못했습니다. 시스템 설정에서 로그인 항목을 확인해 주세요.")
        XCTAssertFalse(model.operationErrorMessage?.contains("/Users/") == true)
        await model.shutdown()
    }

    func testBrowserAccessRetryDoesNotReceiveOrPersistURLResult() async {
        let browserAccess = FakeBrowserAccessRequester()
        let model = makeModel(browserAccess: browserAccess)

        let requested = await model.requestBrowserAccess()

        XCTAssertTrue(requested)
        let requestCount = await browserAccess.requestCount
        XCTAssertEqual(requestCount, 1)
        XCTAssertNil(model.operationErrorMessage)
        await model.shutdown()
    }

    func testBrowserAccessRetryFailureIsNonblockingAndLocalized() async {
        let browserAccess = FakeBrowserAccessRequester(error: NSError(
            domain: "test",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "https://private.example/account"]
        ))
        let model = makeModel(browserAccess: browserAccess)

        let requested = await model.requestBrowserAccess()

        XCTAssertFalse(requested)
        XCTAssertEqual(model.operationErrorMessage, "브라우저 접근 권한을 확인하지 못했습니다. 시스템 설정의 자동화에서 권한을 확인해 주세요.")
        XCTAssertFalse(model.operationErrorMessage?.contains("private.example") == true)
        await model.shutdown()
    }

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

    func testSavingRulePersistsAndRefreshesPublishedRules() async {
        let recorder = AppMutationRecorder()
        let rule = Rule(scope: .app, value: "com.apple.dt.Xcode", category: .productive, source: .user)
        let emptySummary = Self.emptySummary
        let model = AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in
                AppStatisticsSnapshot(today: emptySummary, week: [], rules: [rule])
            },
            upsertRule: { await recorder.record(rule: $0) },
            deleteRule: { _, _ in },
            deleteAllActivity: {},
            installsLifecycleObservers: false
        )

        let didSave = await model.saveRule(rule)
        XCTAssertTrue(didSave)

        let savedRule = await recorder.savedRule
        XCTAssertEqual(savedRule, rule)
        XCTAssertEqual(model.rules, [rule])
        await model.shutdown()
    }

    func testDeletingActivityInvokesStoreAndRefreshesStatistics() async {
        let recorder = AppMutationRecorder()
        let emptySummary = Self.emptySummary
        let model = AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in
                AppStatisticsSnapshot(today: emptySummary, week: [], rules: [])
            },
            upsertRule: { _ in },
            deleteRule: { _, _ in },
            deleteAllActivity: { await recorder.recordActivityDeletion() },
            installsLifecycleObservers: false
        )

        let didDelete = await model.deleteAllActivity()
        XCTAssertTrue(didDelete)

        let deletionCount = await recorder.activityDeletionCount
        XCTAssertEqual(deletionCount, 1)
        XCTAssertEqual(model.today, Self.emptySummary)
        await model.shutdown()
    }

    func testDeletingActivityQuiescesOpenIntervalAndRestoresTrackingWithoutRecreatingHistory() async {
        let writer = DeletionIntegrationWriter()
        let clock = AppFakeClock()
        let monitor = makeMonitor(writer: writer, clock: clock)
        let emptySummary = Self.emptySummary
        let model = AppModel(
            monitor: monitor,
            calendar: utcCalendar,
            loadStatistics: { _ in
                AppStatisticsSnapshot(today: emptySummary, week: [], rules: [])
            },
            deleteAllActivity: { await writer.deleteAll() },
            installsLifecycleObservers: false
        )
        model.start()
        await model.waitForStartup()
        await monitor.tick()
        clock.advance(by: 30)

        let didDelete = await model.deleteAllActivity()
        await eventually { model.isTracking }
        let trackingWasRestored = model.isTracking
        await model.shutdown()

        XCTAssertTrue(didDelete)
        XCTAssertTrue(trackingWasRestored)
        let persistedCount = await writer.persistedCount
        let pendingCount = await writer.pendingCount
        XCTAssertEqual(persistedCount, 0)
        XCTAssertEqual(pendingCount, 0)
    }

    func testRuleRowModelSynchronizesCandidateAndRollsBackRejectedSave() async {
        let original = RuleCandidate(
            scope: .app,
            value: "com.apple.Safari",
            displayName: "Safari",
            category: .neutral,
            isSaved: false
        )
        let row = RuleRowModel(candidate: original) { _ in false }

        await row.select(.productive)
        XCTAssertEqual(row.category, .neutral)

        let refreshed = RuleCandidate(
            scope: original.scope,
            value: original.value,
            displayName: original.displayName,
            category: .unproductive,
            isSaved: true
        )
        row.update(refreshed)
        XCTAssertEqual(row.category, .unproductive)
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

    private func makeModel(
        loginItems: any LoginItemManaging = FakeLoginItemManager(status: .notRegistered),
        loginItemPreferences: any LoginItemPreferenceStoring = MemoryLoginItemPreferenceStore(),
        browserAccess: any BrowserAccessRequesting = FakeBrowserAccessRequester()
    ) -> AppModel {
        AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            loginItems: loginItems,
            loginItemPreferences: loginItemPreferences,
            browserAccess: browserAccess,
            installsLifecycleObservers: false
        )
    }

    private func eventually(condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<1_000 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Condition was not satisfied")
    }

    private static let emptySummary = DailySummary(
        date: Date(timeIntervalSince1970: 0),
        productiveSeconds: 0,
        unproductiveSeconds: 0,
        neutralSeconds: 0,
        productivityScore: nil,
        activityTotals: [],
        timelineBuckets: []
    )
}

@MainActor
private final class FakeLoginItemManager: LoginItemManaging {
    var status: LoginItemStatus
    private let error: Error?

    init(status: LoginItemStatus, error: Error? = nil) {
        self.status = status
        self.error = error
    }

    func setEnabled(_ enabled: Bool) throws {
        if let error { throw error }
        status = enabled ? .enabled : .notRegistered
    }
}

@MainActor
private final class MemoryLoginItemPreferenceStore: LoginItemPreferenceStoring {
    var recordedChoice: Bool?
}

private actor FakeBrowserAccessRequester: BrowserAccessRequesting {
    private(set) var requestCount = 0
    private let error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    func requestAccess() async throws {
        requestCount += 1
        if let error { throw error }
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

private actor DeletionIntegrationWriter: ActivityIntervalWriting {
    private var pending: [ActivityInterval] = []
    private var persisted: [ActivityInterval] = []

    var pendingCount: Int { pending.count }
    var persistedCount: Int { persisted.count }

    func enqueue(_ interval: ActivityInterval) {
        pending.append(interval)
    }

    func flush() {
        persisted.append(contentsOf: pending)
        pending.removeAll()
    }

    func deleteAll() {
        persisted.removeAll()
    }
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

private actor AppMutationRecorder {
    private(set) var savedRule: Rule?
    private(set) var activityDeletionCount = 0

    func record(rule: Rule) { savedRule = rule }
    func recordActivityDeletion() { activityDeletionCount += 1 }
}
