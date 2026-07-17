import Foundation
import XCTest
@testable import TimeManagerApp
import TimeManagerCore

@MainActor
final class AppModelTests: XCTestCase {
    func testFirstRunDoesNotStartTrackingUntilPrivacyChoiceCompletesOnboarding() async {
        UserDefaults.standard.removeObject(forKey: "privacyOnboardingCompleted")
        UserDefaults.standard.removeObject(forKey: "browserDomainTrackingEnabled")
        defer {
            UserDefaults.standard.removeObject(forKey: "privacyOnboardingCompleted")
            UserDefaults.standard.removeObject(forKey: "browserDomainTrackingEnabled")
        }
        let browser = FakeBrowserAccessRequester()
        let loginPreferences = MemoryLoginItemPreferenceStore()
        let model = AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            loginItemPreferences: loginPreferences,
            browserAccess: browser,
            onboardingCompleted: false,
            sessionLifecycle: makeDiagnostics().lifecycle,
            installsLifecycleObservers: false
        )
        XCTAssertFalse(model.onboardingCompleted)
        XCTAssertFalse(model.isTracking)

        await model.completeOnboarding(enableLoginItem: false, requestBrowserPermission: false)
        await model.waitForStartup()

        XCTAssertTrue(model.onboardingCompleted)
        XCTAssertTrue(model.isTracking)
        XCTAssertFalse(model.domainTrackingEnabled)
        XCTAssertFalse(model.shouldSuggestLoginItem)
        XCTAssertEqual(loginPreferences.recordedChoice, false)
        let requestCount = await browser.requestCount
        XCTAssertEqual(requestCount, 0)
        await model.shutdown()
    }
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
        defer { UserDefaults.standard.removeObject(forKey: "browserDomainTrackingEnabled") }
        let browserAccess = FakeBrowserAccessRequester()
        let model = makeModel(browserAccess: browserAccess, domainTrackingEnabled: false)

        let requested = await model.requestBrowserAccess()

        XCTAssertTrue(requested)
        let requestCount = await browserAccess.requestCount
        XCTAssertEqual(requestCount, 1)
        XCTAssertNil(model.operationErrorMessage)
        XCTAssertTrue(model.domainTrackingEnabled)
        await model.shutdown()
    }

    func testBrowserAccessRetryFailureIsNonblockingAndLocalized() async {
        defer { UserDefaults.standard.removeObject(forKey: "browserDomainTrackingEnabled") }
        let browserAccess = FakeBrowserAccessRequester(error: NSError(
            domain: "test",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "https://private.example/account"]
        ))
        let model = makeModel(browserAccess: browserAccess, domainTrackingEnabled: false)

        let requested = await model.requestBrowserAccess()

        XCTAssertFalse(requested)
        XCTAssertEqual(model.operationErrorMessage, "브라우저 접근 권한을 확인하지 못했습니다. 시스템 설정의 자동화에서 권한을 확인해 주세요.")
        XCTAssertFalse(model.operationErrorMessage?.contains("private.example") == true)
        XCTAssertFalse(model.domainTrackingEnabled)
        await model.shutdown()
    }

    func testPersistenceDiagnosticClearsAfterPendingWriterRecovers() async {
        let model = makeModel()
        model.apply(ActivityWriterHealth(pendingCount: 1, retryCount: 1, droppedCount: 0))
        XCTAssertEqual(model.operationErrorMessage, "활동 기록 저장을 다시 시도하고 있습니다.")
        model.apply(ActivityWriterHealth(pendingCount: 0, retryCount: 1, droppedCount: 0))
        XCTAssertNil(model.operationErrorMessage)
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
            sessionLifecycle: makeDiagnostics().lifecycle,
            installsLifecycleObservers: false
        )

        model.start()
        await model.waitForStartup()

        XCTAssertEqual(model.today, expectedToday)
        XCTAssertEqual(model.week, expectedWeek)
        await model.shutdown()
    }

    func testStartupPublishesRecoveredTerminationWarningAndHistory() async {
        let recovered = makeRecoveredSession()
        let diagnostics = makeDiagnostics(recoveredOnStart: recovered)
        let model = makeModel(sessionLifecycle: diagnostics.lifecycle)

        model.start()
        await model.waitForStartup()

        XCTAssertEqual(model.terminationWarning, recovered)
        XCTAssertEqual(model.sessionHistory.first, recovered)
        await model.shutdown(reason: .systemTermination)
        let finishReasons = await diagnostics.store.finishReasons
        XCTAssertEqual(finishReasons, [.systemTermination])
    }

    func testDismissAcknowledgesWarningAndDeleteKeepsCurrentSession() async {
        let recovered = makeRecoveredSession()
        let diagnostics = makeDiagnostics(recoveredOnStart: recovered)
        let model = makeModel(sessionLifecycle: diagnostics.lifecycle)
        model.start()
        await model.waitForStartup()

        await model.dismissTerminationWarning()
        XCTAssertNil(model.terminationWarning)
        let acknowledgedIDs = await diagnostics.store.acknowledgedIDs
        XCTAssertEqual(acknowledgedIDs, [recovered.id])

        await model.deleteSessionDiagnostics()
        XCTAssertTrue(model.sessionHistory.filter { $0.endedAt != nil }.isEmpty)
        XCTAssertEqual(model.sessionHistory.count, 1)
        await model.shutdown(reason: .systemTermination)
    }

    func testDiagnosticStartupFailureDoesNotBlockTracking() async {
        let diagnostics = makeDiagnostics(shouldFail: true)
        let model = makeModel(sessionLifecycle: diagnostics.lifecycle)

        model.start()
        await model.waitForStartup()

        XCTAssertTrue(model.isTracking)
        XCTAssertEqual(model.sessionDiagnosticMessage, "종료 진단 기록을 사용할 수 없습니다.")
        await model.shutdown(reason: .systemTermination)
    }

    func testDiagnosticLogFailureDoesNotBlockTrackingAndPublishesMessage() async {
        let diagnostics = makeDiagnostics(logWriteFails: true)
        let model = makeModel(sessionLifecycle: diagnostics.lifecycle)

        model.start()
        await model.waitForStartup()

        XCTAssertTrue(model.isTracking)
        XCTAssertEqual(model.sessionDiagnosticMessage, "진단 로그 파일을 갱신하지 못했습니다.")
        await model.shutdown(reason: .systemTermination)
    }

    func testMidnightBoundaryPrunesDiagnosticsAndPublishesSynchronizedSnapshot() async {
        let day: TimeInterval = 86_400
        let aged = AppSessionRecord(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 0),
            endedAt: Date(timeIntervalSince1970: day),
            terminationReason: .systemTermination,
            appVersion: "0.9",
            buildVersion: "9",
            diagnosticAcknowledged: false
        )
        let diagnostics = makeDiagnostics(initialRecords: [aged])
        let model = makeModel(sessionLifecycle: diagnostics.lifecycle)
        model.start()
        await model.waitForStartup()
        XCTAssertTrue(model.sessionHistory.contains { $0.id == aged.id })
        let midnight = Date(timeIntervalSince1970: 40 * day)

        await model.handleMidnightBoundary(at: midnight)

        XCTAssertFalse(model.sessionHistory.contains { $0.id == aged.id })
        let pruneReferenceDates = await diagnostics.store.pruneReferenceDates
        let synchronizedRecords = await diagnostics.log.lastRecords
        XCTAssertEqual(pruneReferenceDates, [midnight])
        XCTAssertFalse(synchronizedRecords.contains { $0.id == aged.id })
        await model.shutdown(reason: .systemTermination)
    }

    func testSettingsDiagnosticPresentationIncludesBothTimesAndAccurateStorageStatus() {
        let session = AppSessionRecord(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_000),
            endedAt: Date(timeIntervalSince1970: 2_000),
            terminationReason: .userQuit,
            appVersion: "1.0",
            buildVersion: "10",
            diagnosticAcknowledged: false
        )

        let accessibilityLabel = SettingsView.sessionAccessibilityLabel(for: session)
        XCTAssertTrue(accessibilityLabel.contains("시작"))
        XCTAssertTrue(accessibilityLabel.contains(session.startedAt.formatted(date: .long, time: .shortened)))
        XCTAssertTrue(accessibilityLabel.contains("종료"))
        XCTAssertTrue(accessibilityLabel.contains(session.endedAt!.formatted(date: .long, time: .shortened)))
        XCTAssertTrue(SettingsView.sessionStartText(for: session).contains(
            session.startedAt.formatted(date: .numeric, time: .shortened)
        ))
        XCTAssertTrue(SettingsView.sessionEndText(for: session).contains(
            session.endedAt!.formatted(date: .numeric, time: .shortened)
        ))
        XCTAssertEqual(SettingsView.diagnosticStorageStatus(message: nil), "정상")
        XCTAssertEqual(
            SettingsView.diagnosticStorageStatus(message: "진단 로그 파일을 갱신하지 못했습니다."),
            "제한됨"
        )
    }

    func testVisibleStatisticsAdvanceForOpenIntervalWithoutPersistenceOrDoubleCount() async throws {
        let path = "/tmp/time-manager-open-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try SQLiteActivityStore(path: path)
        let writer = RetryingActivityWriter(store: store)
        let clock = AppFakeClock()
        let monitor = makeMonitor(writer: writer, clock: clock)
        let classifier = try ClassificationEngine(defaultRulesData: Data("""
        [{"scope":"app","value":"com.openai.codex","category":"productive","source":"bundled"}]
        """.utf8))
        let statistics = StatisticsService(calendar: utcCalendar, classifier: classifier)
        let model = AppModel(
            monitor: monitor,
            calendar: utcCalendar,
            loadStatistics: { now in
                let start = Date(timeIntervalSince1970: 0)
                var intervals = (try? await store.intervals(from: start, to: now.addingTimeInterval(1))) ?? []
                if let open = await monitor.currentIntervalSnapshot() { intervals.append(open) }
                let today = statistics.today(now: now, intervals: intervals, rules: [])
                return AppStatisticsSnapshot(today: today, week: [today])
            },
            sessionLifecycle: makeDiagnostics().lifecycle,
            installsLifecycleObservers: false
        )
        await monitor.tick()
        clock.advance(by: 5)
        await model.refreshStatistics(now: clock.now().wall)
        XCTAssertEqual(model.today.productiveSeconds, 5, accuracy: 0.001)
        let persistedBeforePause = try await store.intervals(from: .distantPast, to: .distantFuture)
        XCTAssertTrue(persistedBeforePause.isEmpty)

        clock.advance(by: 5)
        await model.refreshStatistics(now: clock.now().wall)
        XCTAssertEqual(model.today.productiveSeconds, 10, accuracy: 0.001)
        let capturedBeforePersistence = await monitor.currentIntervalSnapshot()!
        await monitor.pause()
        let persistedAfterCapture = try await store.intervals(from: .distantPast, to: .distantFuture)
        let raced = ActivityInterval.deduplicatingByID(persistedAfterCapture + [capturedBeforePersistence])
        XCTAssertEqual(raced.count, 1)
        XCTAssertEqual(statistics.today(now: clock.now().wall, intervals: raced, rules: []).productiveSeconds, 10, accuracy: 0.001)
        await model.refreshStatistics(now: clock.now().wall)
        XCTAssertEqual(model.today.productiveSeconds, 10, accuracy: 0.001)
        await model.shutdown()
    }

    func testNormalShutdownWaitsForStopPersistenceWithoutCancellingFlush() async {
        let writer = CancellationAwareDelayedWriter()
        let clock = AppFakeClock()
        let monitor = makeMonitor(writer: writer, clock: clock)
        let diagnostics = makeDiagnostics()
        let model = AppModel(
            monitor: monitor,
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            sessionLifecycle: diagnostics.lifecycle,
            installsLifecycleObservers: false
        )
        await monitor.tick()
        clock.advance(by: 5)
        model.start()
        await model.waitForStartup()
        let completion = AppCompletionProbe()

        let shutdown = Task { @MainActor in
            await model.shutdown(reason: .userQuit)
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
        let reasonsAfterUserQuit = await diagnostics.store.finishReasons
        XCTAssertEqual(reasonsAfterUserQuit, [.userQuit])

        await model.shutdown(reason: .systemTermination)
        let reasonsAfterRepeatedShutdown = await diagnostics.store.finishReasons
        XCTAssertEqual(reasonsAfterRepeatedShutdown, [.userQuit])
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
            sessionLifecycle: makeDiagnostics().lifecycle,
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
            sessionLifecycle: makeDiagnostics().lifecycle,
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
            sessionLifecycle: makeDiagnostics().lifecycle,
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

    func testDeleteAbortsVisiblyWhenPendingActivityCannotQuiesce() async {
        let recorder = AppMutationRecorder()
        let monitor = makeMonitor(writer: AppPermanentlyFailingFlushWriter())
        let model = AppModel(
            monitor: monitor,
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            deleteAllActivity: { await recorder.recordActivityDeletion() },
            sessionLifecycle: makeDiagnostics().lifecycle,
            installsLifecycleObservers: false
        )
        let initialPause = await monitor.pause(flushTimeout: .milliseconds(1))
        XCTAssertFalse(initialPause)
        let deleted = await model.deleteAllActivity()
        XCTAssertFalse(deleted)
        let deletionCount = await recorder.activityDeletionCount
        XCTAssertEqual(deletionCount, 0)
        XCTAssertEqual(model.operationErrorMessage, "대기 중인 활동을 안전하게 저장하지 못해 삭제를 중단했습니다. 잠시 후 다시 시도해 주세요.")
        await model.shutdown()
    }

    func testShutdownBudgetSurfacesLocalizedPersistenceFailure() async {
        let diagnostics = makeDiagnostics()
        let model = AppModel(
            monitor: makeMonitor(writer: AppPermanentlyFailingFlushWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            sessionLifecycle: diagnostics.lifecycle,
            installsLifecycleObservers: false
        )
        model.start()
        await model.waitForStartup()
        await model.shutdown(reason: .systemTermination)
        XCTAssertEqual(model.operationErrorMessage, "종료 전 활동 저장이 지연되어 백그라운드 재시도 대기 중입니다.")
        let finishReasons = await diagnostics.store.finishReasons
        XCTAssertEqual(finishReasons, [.persistenceDelayed])
    }

    func testSystemTerminationFallbackDoesNotJoinRefreshWaitingOnMainActor() async {
        let refresh = MainActorWaitingRefresh()
        let finishProbe = EmergencyTerminationProbe()
        let diagnostics = makeDiagnostics(finishProbe: finishProbe)
        let model = AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in
                await refresh.waitForMainActor()
                return nil
            },
            sessionLifecycle: diagnostics.lifecycle,
            installsLifecycleObservers: true
        )
        model.start()
        await refresh.waitUntilStarted()
        await refresh.releaseToMainActor()

        let startedAt = ContinuousClock.now
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        let elapsed = ContinuousClock.now - startedAt

        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertEqual(finishProbe.reasons, [.systemTermination])
        await model.shutdown(reason: .systemTermination)
    }

    func testSystemTerminationFallbackDoesNotJoinPollingProviderWaitingOnMainActor() async {
        let frontmostApp = MainActorWaitingFrontmostApp()
        let finishProbe = EmergencyTerminationProbe()
        let diagnostics = makeDiagnostics(finishProbe: finishProbe)
        let model = AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter(), frontmostApp: frontmostApp),
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            sessionLifecycle: diagnostics.lifecycle,
            installsLifecycleObservers: true
        )
        model.start()
        await frontmostApp.waitUntilStarted()
        await frontmostApp.releaseToMainActor()

        let startedAt = ContinuousClock.now
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        let elapsed = ContinuousClock.now - startedAt

        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertEqual(finishProbe.reasons, [.systemTermination])
        await model.shutdown(reason: .systemTermination)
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
        clock: any ActivityMonitorClock = AppFakeClock(),
        frontmostApp: any FrontmostAppProviding = AppFakeApps()
    ) -> ActivityMonitor {
        ActivityMonitor(
            clock: clock,
            frontmostApp: frontmostApp,
            idleTime: AppFakeIdle(),
            browserDomain: AppFakeBrowser(),
            writer: writer,
            sleeper: AppGateSleeper()
        )
    }

    private func makeModel(
        loginItems: any LoginItemManaging = FakeLoginItemManager(status: .notRegistered),
        loginItemPreferences: any LoginItemPreferenceStoring = MemoryLoginItemPreferenceStore(),
        browserAccess: any BrowserAccessRequesting = FakeBrowserAccessRequester(),
        domainTrackingEnabled: Bool = true,
        sessionLifecycle: AppSessionLifecycle? = nil
    ) -> AppModel {
        AppModel(
            monitor: makeMonitor(writer: AppMemoryWriter()),
            calendar: utcCalendar,
            loadStatistics: { _ in nil },
            loginItems: loginItems,
            loginItemPreferences: loginItemPreferences,
            browserAccess: browserAccess,
            domainTrackingEnabled: domainTrackingEnabled,
            sessionLifecycle: sessionLifecycle ?? makeDiagnostics().lifecycle,
            installsLifecycleObservers: false
        )
    }

    private func makeRecoveredSession() -> AppSessionRecord {
        AppSessionRecord(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_000),
            endedAt: Date(timeIntervalSince1970: 2_000),
            terminationReason: .abnormalInferred,
            appVersion: "0.9",
            buildVersion: "9",
            diagnosticAcknowledged: false
        )
    }

    private func makeDiagnostics(
        recoveredOnStart: AppSessionRecord? = nil,
        initialRecords: [AppSessionRecord] = [],
        shouldFail: Bool = false,
        logWriteFails: Bool = false,
        finishProbe: EmergencyTerminationProbe? = nil
    ) -> AppDiagnosticsFixture {
        let store = AppSessionMemoryStore(
            initialRecords: initialRecords,
            recoveredOnStart: recoveredOnStart,
            shouldFail: shouldFail,
            finishProbe: finishProbe
        )
        let log = AppSessionLogWriter(shouldFail: logWriteFails)
        return AppDiagnosticsFixture(
            lifecycle: AppSessionLifecycle(
                store: store,
                logWriter: log,
                appVersion: "1.0",
                buildVersion: "10"
            ),
            store: store,
            log: log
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

private actor AppPermanentlyFailingFlushWriter: ActivityIntervalWriting {
    func enqueue(_ interval: ActivityInterval) {}
    func flush() async {}
    func flush(timeout: Duration) async -> Bool { false }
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

private struct AppDiagnosticsFixture {
    let lifecycle: AppSessionLifecycle
    let store: AppSessionMemoryStore
    let log: AppSessionLogWriter
}

private enum AppSessionStoreError: Error {
    case expected
}

private actor AppSessionLogWriter: SessionDiagnosticLogWriting {
    private let shouldFail: Bool
    private(set) var lastRecords: [AppSessionRecord] = []

    init(shouldFail: Bool) {
        self.shouldFail = shouldFail
    }

    func synchronize(records: [AppSessionRecord]) throws {
        if shouldFail { throw AppSessionStoreError.expected }
        lastRecords = records
    }
}

private actor AppSessionMemoryStore: AppSessionStoring {
    private var records: [AppSessionRecord]
    private let recoveredOnStart: AppSessionRecord?
    private let shouldFail: Bool
    private let finishProbe: EmergencyTerminationProbe?
    private(set) var acknowledgedIDs: [UUID] = []
    private(set) var finishReasons: [AppTerminationReason] = []
    private(set) var pruneReferenceDates: [Date] = []

    init(
        initialRecords: [AppSessionRecord] = [],
        recoveredOnStart: AppSessionRecord?,
        shouldFail: Bool,
        finishProbe: EmergencyTerminationProbe? = nil
    ) {
        self.records = initialRecords
        self.recoveredOnStart = recoveredOnStart
        self.shouldFail = shouldFail
        self.finishProbe = finishProbe
    }

    func startSession(
        id: UUID,
        startedAt: Date,
        appVersion: String,
        buildVersion: String,
        policy: AppSessionRetentionPolicy
    ) throws -> AppSessionStartResult {
        try checkFailure()
        if let recoveredOnStart { records.append(recoveredOnStart) }
        let current = AppSessionRecord(
            id: id,
            startedAt: startedAt,
            endedAt: nil,
            terminationReason: nil,
            appVersion: appVersion,
            buildVersion: buildVersion,
            diagnosticAcknowledged: false
        )
        records.append(current)
        return AppSessionStartResult(current: current, recovered: recoveredOnStart)
    }

    func finishSession(
        id: UUID,
        endedAt: Date,
        reason: AppTerminationReason,
        policy: AppSessionRetentionPolicy
    ) throws {
        try checkFailure()
        finishReasons.append(reason)
        finishProbe?.record(reason)
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].endedAt == nil else {
            return
        }
        let record = records[index]
        records[index] = AppSessionRecord(
            id: record.id,
            startedAt: record.startedAt,
            endedAt: endedAt,
            terminationReason: reason,
            appVersion: record.appVersion,
            buildVersion: record.buildVersion,
            diagnosticAcknowledged: record.diagnosticAcknowledged
        )
    }

    func sessions() throws -> [AppSessionRecord] {
        try checkFailure()
        return records
    }

    func pruneSessions(
        referenceDate: Date,
        policy: AppSessionRetentionPolicy
    ) throws -> [AppSessionRecord] {
        try checkFailure()
        pruneReferenceDates.append(referenceDate)
        let cutoff = referenceDate.addingTimeInterval(-policy.maxAge)
        records.removeAll { ($0.endedAt ?? .distantFuture) < cutoff }
        return records
    }

    func acknowledgeSession(id: UUID) throws {
        try checkFailure()
        acknowledgedIDs.append(id)
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[index]
        records[index] = AppSessionRecord(
            id: record.id,
            startedAt: record.startedAt,
            endedAt: record.endedAt,
            terminationReason: record.terminationReason,
            appVersion: record.appVersion,
            buildVersion: record.buildVersion,
            diagnosticAcknowledged: true
        )
    }

    func deleteCompletedSessions() throws {
        try checkFailure()
        records.removeAll { $0.endedAt != nil }
    }

    private func checkFailure() throws {
        if shouldFail { throw AppSessionStoreError.expected }
    }
}

private actor MainActorWaitingRefresh {
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func waitForMainActor() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
        await MainActor.run {}
    }

    func waitUntilStarted() async {
        while !started { await Task.yield() }
    }

    func releaseToMainActor() {
        continuation?.resume()
        continuation = nil
    }
}

private actor MainActorWaitingFrontmostApp: FrontmostAppProviding {
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func currentApp() async -> ActivityIdentity? {
        started = true
        await withCheckedContinuation { continuation = $0 }
        return await MainActor.run {
            ActivityIdentity(appBundleID: "com.openai.codex", appName: "Codex", domain: nil)
        }
    }

    func waitUntilStarted() async {
        while !started { await Task.yield() }
    }

    func releaseToMainActor() {
        continuation?.resume()
        continuation = nil
    }
}

private final class EmergencyTerminationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedReasons: [AppTerminationReason] = []

    var reasons: [AppTerminationReason] {
        lock.withLock { recordedReasons }
    }

    func record(_ reason: AppTerminationReason) {
        lock.withLock { recordedReasons.append(reason) }
    }
}
