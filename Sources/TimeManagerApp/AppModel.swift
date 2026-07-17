import AppKit
import Combine
import Foundation
import TimeManagerCore

@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var isTracking = false
    @Published public private(set) var currentActivity: ActivityIdentity?
    @Published public private(set) var today: DailySummary
    @Published public private(set) var week: [DailySummary] = []
    @Published public private(set) var rules: [Rule] = []
    @Published public private(set) var appCategories: [String: ActivityCategory] = [:]
    @Published public private(set) var browserPermissionLimited = false
    @Published public private(set) var browserPermissionState: BrowserPermissionState = .unknown
    @Published public private(set) var loginItemStatus: LoginItemStatus
    @Published public private(set) var shouldSuggestLoginItem: Bool
    @Published public private(set) var operationErrorMessage: String?
    @Published public private(set) var onboardingCompleted: Bool
    @Published public private(set) var writerHealth = ActivityWriterHealth(pendingCount: 0, retryCount: 0, droppedCount: 0)
    @Published public private(set) var domainTrackingEnabled: Bool
    @Published public private(set) var terminationWarning: AppSessionRecord?
    @Published public private(set) var sessionHistory: [AppSessionRecord] = []
    @Published public private(set) var sessionDiagnosticMessage: String?

    private static let onboardingKey = "privacyOnboardingCompleted"
    private static let domainTrackingKey = "browserDomainTrackingEnabled"

    private let monitor: ActivityMonitor
    private let loadStatistics: @Sendable (Date) async -> AppStatisticsSnapshot?
    private let upsertRule: @Sendable (Rule) async throws -> Void
    private let deleteRule: @Sendable (RuleScope, String) async throws -> Void
    private let deleteAllStoredActivity: @Sendable () async throws -> Void
    private let loginItems: any LoginItemManaging
    private let loginItemPreferences: any LoginItemPreferenceStoring
    private let browserAccess: any BrowserAccessRequesting
    private let sessionLifecycle: AppSessionLifecycle
    private let calendar: Calendar
    private var lifecycle: AppLifecycleCoordinator<ActivityMonitorState>?

    private var observerTokens: [ObserverRegistration] = []
    private var startupTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    private var statisticsTimerTask: Task<Void, Never>?
    private var persistenceDiagnosticMessage: String?

    public static var live: AppModel {
        get throws {
            let applicationSupport = try applicationSupportDirectory()
            let store = try SQLiteActivityStore(
                path: applicationSupport.appendingPathComponent("activity.sqlite3").path
            )
            let rulesData = try bundledRulesData()
            let classifier = try ClassificationEngine(defaultRulesData: rulesData)
            let calendar = Calendar.autoupdatingCurrent
            let writer = RetryingActivityWriter(store: store)
            let defaults = UserDefaults.standard
            let onboardingCompleted = defaults.bool(forKey: onboardingKey)
            let domainTrackingEnabled = defaults.object(forKey: domainTrackingKey) as? Bool
                ?? onboardingCompleted
            let monitor = ActivityMonitor(
                frontmostApp: WorkspaceFrontmostAppProvider(),
                idleTime: CGEventIdleTimeProvider(),
                browserDomain: AppleEventBrowserDomainProvider(),
                writer: writer,
                pollInterval: ProductMetadata.pollInterval,
                domainTrackingEnabled: domainTrackingEnabled
            )
            let diagnosticURL = applicationSupport
                .appendingPathComponent("diagnostics", isDirectory: true)
                .appendingPathComponent("session-termination.jsonl")
            let sessionLifecycle = AppSessionLifecycle(
                store: store,
                logWriter: JSONLSessionDiagnosticLogWriter(fileURL: diagnosticURL),
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                buildVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
            )

            let model = AppModel(
                monitor: monitor,
                writer: writer,
                store: store,
                statistics: StatisticsService(calendar: calendar, classifier: classifier),
                calendar: calendar,
                sessionLifecycle: sessionLifecycle
            )
            if model.onboardingCompleted { model.start() }
            return model
        }
    }

    convenience init(
        monitor: ActivityMonitor,
        writer: RetryingActivityWriter,
        store: any ActivityStoring,
        statistics: StatisticsService,
        calendar: Calendar,
        sessionLifecycle: AppSessionLifecycle
    ) {
        let loader = StatisticsLoader(
            writer: writer,
            store: store,
            statistics: statistics,
            calendar: calendar
        )
        let onboardingCompleted = UserDefaults.standard.bool(forKey: Self.onboardingKey)
        let domainTrackingEnabled = UserDefaults.standard.object(forKey: Self.domainTrackingKey) as? Bool
            ?? onboardingCompleted
        self.init(
            monitor: monitor,
            calendar: calendar,
            loadStatistics: { now in
                await loader.load(now: now, provisional: await monitor.currentIntervalSnapshot())
            },
            upsertRule: { try await store.upsert($0) },
            deleteRule: { try await store.deleteRule(scope: $0, value: $1) },
            deleteAllActivity: { try await store.deleteAllActivity() },
            onboardingCompleted: onboardingCompleted,
            domainTrackingEnabled: domainTrackingEnabled,
            sessionLifecycle: sessionLifecycle,
            installsLifecycleObservers: true
        )
        let model = self
        Task {
            await writer.setHealthHandler { health in
                Task { @MainActor [weak model] in model?.apply(health) }
            }
        }
    }

    init(
        monitor: ActivityMonitor,
        calendar: Calendar,
        loadStatistics: @escaping @Sendable (Date) async -> AppStatisticsSnapshot?,
        upsertRule: @escaping @Sendable (Rule) async throws -> Void = { _ in },
        deleteRule: @escaping @Sendable (RuleScope, String) async throws -> Void = { _, _ in },
        deleteAllActivity: @escaping @Sendable () async throws -> Void = {},
        loginItems: any LoginItemManaging = LoginItemManager(),
        loginItemPreferences: any LoginItemPreferenceStoring = UserDefaultsLoginItemPreferenceStore(),
        browserAccess: any BrowserAccessRequesting = AppleEventBrowserAccessRequester(),
        onboardingCompleted: Bool = true,
        domainTrackingEnabled: Bool = true,
        sessionLifecycle: AppSessionLifecycle,
        installsLifecycleObservers: Bool
    ) {
        self.monitor = monitor
        self.calendar = calendar
        self.loadStatistics = loadStatistics
        self.upsertRule = upsertRule
        self.deleteRule = deleteRule
        self.deleteAllStoredActivity = deleteAllActivity
        self.loginItems = loginItems
        self.loginItemPreferences = loginItemPreferences
        self.browserAccess = browserAccess
        self.sessionLifecycle = sessionLifecycle
        self.onboardingCompleted = onboardingCompleted
        self.domainTrackingEnabled = domainTrackingEnabled
        let initialLoginItemStatus = loginItems.status
        let recordedLoginItemChoice = loginItemPreferences.recordedChoice
        if recordedLoginItemChoice == nil && initialLoginItemStatus == .enabled {
            loginItemPreferences.recordedChoice = true
        }
        loginItemStatus = initialLoginItemStatus
        shouldSuggestLoginItem = recordedLoginItemChoice == nil && initialLoginItemStatus != .enabled
        today = Self.emptySummary(for: calendar.startOfDay(for: Date()))
        lifecycle = AppLifecycleCoordinator { [weak self] state in
            await self?.apply(state)
        }
        if installsLifecycleObservers { installLifecycleObservers() }
    }

    deinit {
        startupTask?.cancel()
        statisticsTimerTask?.cancel()
        for observer in observerTokens {
            observer.center.removeObserver(observer.token)
        }
        let monitor = monitor
        let lifecycle = lifecycle
        Task {
            await monitor.setStateHandler(nil)
            await lifecycle?.shutdown()
            let stop = Task { await monitor.stop() }
            stop.cancel()
            await stop.value
        }
    }

    public func pause() {
        Task { [weak self, monitor] in
            let flushed = await monitor.pause(flushTimeout: .seconds(2))
            if !flushed {
                self?.operationErrorMessage = "활동 기록을 아직 저장하지 못했습니다. 백그라운드에서 다시 시도합니다."
            }
            await self?.refreshStatistics()
        }
    }

    public func resume() {
        Task { [monitor] in await monitor.resume() }
    }

    public func refreshLoginItemStatus() {
        loginItemStatus = loginItems.status
    }

    @discardableResult
    public func setLoginItemEnabled(_ enabled: Bool) -> Bool {
        do {
            try loginItems.setEnabled(enabled)
            loginItemStatus = loginItems.status
            operationErrorMessage = nil
            return true
        } catch {
            loginItemStatus = loginItems.status
            operationErrorMessage = "로그인 시 실행 설정을 변경하지 못했습니다. 시스템 설정에서 로그인 항목을 확인해 주세요."
            return false
        }
    }

    public func recordLoginItemSuggestionChoice(enabled: Bool) {
        loginItemPreferences.recordedChoice = enabled
        shouldSuggestLoginItem = false
        if enabled { _ = setLoginItemEnabled(true) }
    }

    public func completeOnboarding(enableLoginItem: Bool, requestBrowserPermission: Bool) async {
        recordLoginItemSuggestionChoice(enabled: enableLoginItem)
        if requestBrowserPermission {
            _ = await requestBrowserAccess()
        } else {
            domainTrackingEnabled = false
            UserDefaults.standard.set(false, forKey: Self.domainTrackingKey)
            await monitor.setDomainTrackingEnabled(false)
        }
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        onboardingCompleted = true
        start()
    }

    @discardableResult
    public func requestBrowserAccess() async -> Bool {
        do {
            try await browserAccess.requestAccess()
            domainTrackingEnabled = true
            UserDefaults.standard.set(true, forKey: Self.domainTrackingKey)
            await monitor.setDomainTrackingEnabled(true)
            operationErrorMessage = nil
            return true
        } catch {
            domainTrackingEnabled = false
            UserDefaults.standard.set(false, forKey: Self.domainTrackingKey)
            await monitor.setDomainTrackingEnabled(false)
            operationErrorMessage = "브라우저 접근 권한을 확인하지 못했습니다. 시스템 설정의 자동화에서 권한을 확인해 주세요."
            return false
        }
    }

    @discardableResult
    public func saveRule(_ rule: Rule) async -> Bool {
        do {
            try await upsertRule(rule)
            operationErrorMessage = nil
            await refreshStatistics()
            return true
        } catch {
            operationErrorMessage = "규칙을 저장하지 못했습니다."
            return false
        }
    }

    @discardableResult
    public func removeRule(scope: RuleScope, value: String) async -> Bool {
        do {
            try await deleteRule(scope, value)
            operationErrorMessage = nil
            await refreshStatistics()
            return true
        } catch {
            operationErrorMessage = "규칙을 삭제하지 못했습니다."
            return false
        }
    }

    @discardableResult
    public func deleteAllActivity() async -> Bool {
        let wasTracking = await monitor.state.isTracking
        let quiesced = await monitor.pause(flushTimeout: .seconds(2))
        guard quiesced else {
            operationErrorMessage = "대기 중인 활동을 안전하게 저장하지 못해 삭제를 중단했습니다. 잠시 후 다시 시도해 주세요."
            if wasTracking { await monitor.resume() }
            return false
        }
        let succeeded: Bool
        do {
            try await deleteAllStoredActivity()
            operationErrorMessage = nil
            await refreshStatistics()
            succeeded = true
        } catch {
            operationErrorMessage = "기록을 삭제하지 못했습니다."
            succeeded = false
        }
        if wasTracking { await monitor.resume() }
        return succeeded
    }

    public func refreshStatistics(now: Date = Date()) async {
        requestStatisticsRefresh(now: now)
        await lifecycle?.waitForRefreshes()
    }

    public func shutdown(reason requestedReason: AppTerminationReason = .systemTermination) async {
        if let shutdownTask {
            await shutdownTask.value
            return
        }

        removeLifecycleObservers()
        startupTask?.cancel()
        statisticsTimerTask?.cancel()
        let startupTask = startupTask
        let lifecycle = lifecycle
        let monitor = monitor
        let sessionLifecycle = sessionLifecycle
        let task = Task {
            await startupTask?.value
            await monitor.setStateHandler(nil)
            await lifecycle?.shutdown()
            let flushed = await monitor.stop(flushTimeout: .seconds(3))
            if !flushed {
                await MainActor.run { self.operationErrorMessage = "종료 전 활동 저장이 지연되어 백그라운드 재시도 대기 중입니다." }
            }
            let reason = flushed ? requestedReason : .persistenceDelayed
            self.apply(await sessionLifecycle.finish(reason: reason))
        }
        shutdownTask = task
        await task.value
    }

    public func requestQuit() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.shutdown(reason: .userQuit)
            NSApplication.shared.terminate(nil)
        }
    }

    public func dismissTerminationWarning() async {
        apply(await sessionLifecycle.acknowledgeWarning())
    }

    public func deleteSessionDiagnostics() async {
        apply(await sessionLifecycle.deleteCompletedSessions())
    }

    func start() {
        guard let lifecycle else { return }
        startupTask = Task { [weak self, monitor, lifecycle, sessionLifecycle] in
            self?.apply(await sessionLifecycle.start())
            await monitor.setStateHandler { [lifecycle] state in
                lifecycle.sendState(state)
            }
            await monitor.start()
            self?.requestStatisticsRefresh(now: Date())
            await self?.scheduleMidnightBoundaries()
            self?.startStatisticsTimer()
        }
    }

    private func startStatisticsTimer() {
        statisticsTimerTask?.cancel()
        statisticsTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task<Never, Never>.sleep(for: ProductMetadata.pollInterval) }
                catch { return }
                guard !Task.isCancelled else { return }
                await self?.refreshStatistics()
            }
        }
    }

    func waitForStartup() async {
        await startupTask?.value
        await lifecycle?.waitForRefreshes()
    }

    private func requestStatisticsRefresh(now: Date) {
        guard let lifecycle else { return }
        let loadStatistics = loadStatistics
        lifecycle.requestRefresh { [weak self, loadStatistics] in
            guard let snapshot = await loadStatistics(now), !Task.isCancelled else { return }
            await self?.apply(snapshot)
        }
    }

    private func apply(_ state: ActivityMonitorState) {
        isTracking = state.isTracking
        currentActivity = state.currentActivity
        browserPermissionLimited = state.browserPermissionLimited
        if let bundleID = state.currentActivity?.appBundleID,
           bundleID == "com.apple.Safari" || bundleID == "com.google.Chrome" {
            browserPermissionState = state.browserPermissionLimited ? .limited : .allowed
        }
    }

    private func apply(_ snapshot: AppStatisticsSnapshot) {
        today = snapshot.today
        week = snapshot.week
        rules = snapshot.rules
        appCategories = snapshot.appCategories
    }

    private func apply(_ snapshot: AppSessionSnapshot) {
        terminationWarning = snapshot.warning
        sessionHistory = snapshot.records
        if snapshot.persistenceRestricted {
            sessionDiagnosticMessage = "종료 진단 기록을 사용할 수 없습니다."
        } else if snapshot.logWriteFailed {
            sessionDiagnosticMessage = "진단 로그 파일을 갱신하지 못했습니다."
        } else {
            sessionDiagnosticMessage = nil
        }
    }

    func apply(_ health: ActivityWriterHealth) {
        writerHealth = health
        if health.droppedCount > 0 {
            let message = "저장 오류가 계속되어 일부 오래된 활동이 보존되지 못했습니다."
            operationErrorMessage = message
            persistenceDiagnosticMessage = message
        } else if health.retryCount > 0 && health.pendingCount > 0 {
            let message = "활동 기록 저장을 다시 시도하고 있습니다."
            operationErrorMessage = message
            persistenceDiagnosticMessage = message
        } else if let persistenceDiagnosticMessage, health.pendingCount == 0 {
            if operationErrorMessage == persistenceDiagnosticMessage { operationErrorMessage = nil }
            self.persistenceDiagnosticMessage = nil
        }
    }

    private func installLifecycleObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let sleepToken = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [monitor] _ in
            Task { await monitor.handleSleep() }
        }
        observerTokens.append(ObserverRegistration(center: workspaceCenter, token: sleepToken))

        let wakeToken = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self, monitor] _ in
            Task { @MainActor [weak self] in
                await monitor.handleWake()
                await self?.scheduleMidnightBoundaries()
            }
        }
        observerTokens.append(ObserverRegistration(center: workspaceCenter, token: wakeToken))

        let applicationCenter = NotificationCenter.default
        let terminateToken = applicationCenter.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [monitor, sessionLifecycle] _ in
            let stopped = DispatchSemaphore(value: 0)
            Task.detached {
                await monitor.setStateHandler(nil)
                let flushed = await monitor.emergencyStop(flushTimeout: .seconds(3))
                _ = await sessionLifecycle.finish(
                    reason: flushed ? .systemTermination : .persistenceDelayed
                )
                stopped.signal()
            }
            _ = stopped.wait(timeout: .now() + 5)
        }
        observerTokens.append(ObserverRegistration(center: applicationCenter, token: terminateToken))
    }

    private func scheduleMidnightBoundaries() async {
        guard let lifecycle else { return }
        await lifecycle.replaceMidnightTask { [weak self, calendar] in
            while !Task.isCancelled {
                let now = Date()
                guard let midnight = calendar.nextDate(
                    after: now,
                    matching: DateComponents(hour: 0, minute: 0, second: 0),
                    matchingPolicy: .nextTime
                ) else { return }

                do {
                    try await Task<Never, Never>.sleep(for: .seconds(max(0, midnight.timeIntervalSince(now))))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self?.handleMidnightBoundary(at: midnight)
            }
        }
    }

    func handleMidnightBoundary(at midnight: Date) async {
        await monitor.handleDayBoundary(at: midnight)
        guard !Task.isCancelled else { return }
        apply(await sessionLifecycle.prune(at: midnight))
        guard !Task.isCancelled else { return }
        requestStatisticsRefresh(now: midnight)
    }

    private func removeLifecycleObservers() {
        let observers = observerTokens
        observerTokens.removeAll()
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
    }

    private static func applicationSupportDirectory() throws -> URL {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let directory = base.appendingPathComponent("TimeManager", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    private static func bundledRulesData() throws -> Data {
        guard let url = Bundle.main.url(forResource: "default-rules", withExtension: "json")
                ?? Bundle.module.url(forResource: "default-rules", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    private static func emptySummary(for date: Date) -> DailySummary {
        DailySummary(
            date: date,
            productiveSeconds: 0,
            unproductiveSeconds: 0,
            neutralSeconds: 0,
            productivityScore: nil,
            activityTotals: [],
            timelineBuckets: []
        )
    }
}

public enum BrowserPermissionState: Equatable, Sendable {
    case unknown, allowed, limited
}

private struct ObserverRegistration: @unchecked Sendable {
    let center: NotificationCenter
    let token: NSObjectProtocol
}

struct AppStatisticsSnapshot: Sendable {
    let today: DailySummary
    let week: [DailySummary]
    let rules: [Rule]
    let appCategories: [String: ActivityCategory]

    init(
        today: DailySummary,
        week: [DailySummary],
        rules: [Rule] = [],
        appCategories: [String: ActivityCategory] = [:]
    ) {
        self.today = today
        self.week = week
        self.rules = rules
        self.appCategories = appCategories
    }
}

private struct StatisticsLoader: Sendable {
    let writer: RetryingActivityWriter
    let store: any ActivityStoring
    let statistics: StatisticsService
    let calendar: Calendar

    func load(now: Date, provisional: ActivityInterval? = nil) async -> AppStatisticsSnapshot? {
        guard !Task.isCancelled else { return nil }
        _ = await writer.flush(timeout: .milliseconds(250))
        guard !Task.isCancelled else { return nil }
        let dayStart = calendar.startOfDay(for: now)
        guard let rangeStart = calendar.date(byAdding: .day, value: -6, to: dayStart),
              let rangeEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
        else { return nil }

        do {
            async let intervals = store.intervals(from: rangeStart, to: rangeEnd)
            async let rules = store.rules()
            var (loadedIntervals, loadedRules) = try await (intervals, rules)
            if let provisional, provisional.duration > 0 { loadedIntervals.append(provisional) }
            loadedIntervals = ActivityInterval.deduplicatingByID(loadedIntervals)
            guard !Task.isCancelled else { return nil }
            var appCategories: [String: ActivityCategory] = [:]
            for interval in loadedIntervals {
                appCategories[interval.identity.appBundleID] = statistics.appCategory(
                    for: interval.identity,
                    rules: loadedRules
                )
            }
            return AppStatisticsSnapshot(
                today: statistics.today(now: now, intervals: loadedIntervals, rules: loadedRules),
                week: statistics.week(endingAt: now, intervals: loadedIntervals, rules: loadedRules),
                rules: loadedRules,
                appCategories: appCategories
            )
        } catch {
            return nil
        }
    }
}
