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
    @Published public private(set) var browserPermissionLimited = false

    private let monitor: ActivityMonitor
    private let statisticsLoader: StatisticsLoader
    private let calendar: Calendar
    private var lifecycle: AppLifecycleCoordinator<ActivityMonitorState>?

    private var observerTokens: [ObserverRegistration] = []
    private var startupTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?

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
            let monitor = ActivityMonitor(
                frontmostApp: WorkspaceFrontmostAppProvider(),
                idleTime: CGEventIdleTimeProvider(),
                browserDomain: AppleScriptBrowserDomainProvider(),
                writer: writer,
                pollInterval: ProductMetadata.pollInterval
            )

            let model = AppModel(
                monitor: monitor,
                writer: writer,
                store: store,
                statistics: StatisticsService(calendar: calendar, classifier: classifier),
                calendar: calendar
            )
            model.start()
            return model
        }
    }

    init(
        monitor: ActivityMonitor,
        writer: RetryingActivityWriter,
        store: any ActivityStoring,
        statistics: StatisticsService,
        calendar: Calendar
    ) {
        self.monitor = monitor
        self.calendar = calendar
        statisticsLoader = StatisticsLoader(
            writer: writer,
            store: store,
            statistics: statistics,
            calendar: calendar
        )
        today = Self.emptySummary(for: calendar.startOfDay(for: Date()))
        lifecycle = AppLifecycleCoordinator { [weak self] state in
            await self?.apply(state)
        }
        installLifecycleObservers()
    }

    deinit {
        startupTask?.cancel()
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
            await monitor.pause()
            await self?.refreshStatistics()
        }
    }

    public func resume() {
        Task { [monitor] in await monitor.resume() }
    }

    public func refreshStatistics(now: Date = Date()) async {
        requestStatisticsRefresh(now: now)
        await lifecycle?.waitForRefreshes()
    }

    public func shutdown() async {
        if let shutdownTask {
            await shutdownTask.value
            return
        }

        removeLifecycleObservers()
        startupTask?.cancel()
        let startupTask = startupTask
        let lifecycle = lifecycle
        let monitor = monitor
        let task = Task {
            await startupTask?.value
            await monitor.setStateHandler(nil)
            await lifecycle?.shutdown()
            let stop = Task { await monitor.stop() }
            stop.cancel()
            await stop.value
        }
        shutdownTask = task
        await task.value
    }

    private func start() {
        guard let lifecycle else { return }
        startupTask = Task { [weak self, monitor, lifecycle] in
            await monitor.setStateHandler { [lifecycle] state in
                lifecycle.sendState(state)
            }
            await monitor.start()
            await self?.scheduleMidnightBoundaries()
        }
    }

    private func requestStatisticsRefresh(now: Date) {
        guard let lifecycle else { return }
        let loader = statisticsLoader
        lifecycle.requestRefresh { [weak self, loader] in
            guard let snapshot = await loader.load(now: now), !Task.isCancelled else { return }
            await self?.apply(snapshot)
        }
    }

    private func apply(_ state: ActivityMonitorState) {
        isTracking = state.isTracking
        currentActivity = state.currentActivity
        browserPermissionLimited = state.browserPermissionLimited
    }

    private func apply(_ snapshot: StatisticsSnapshot) {
        today = snapshot.today
        week = snapshot.week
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
        ) { [monitor, lifecycle] _ in
            let stopped = DispatchSemaphore(value: 0)
            Task.detached {
                await monitor.setStateHandler(nil)
                await lifecycle?.shutdown()
                await monitor.stop()
                stopped.signal()
            }
            _ = stopped.wait(timeout: .now() + 5)
        }
        observerTokens.append(ObserverRegistration(center: applicationCenter, token: terminateToken))
    }

    private func scheduleMidnightBoundaries() async {
        guard let lifecycle else { return }
        await lifecycle.replaceMidnightTask { [weak self, monitor, calendar] in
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
                await monitor.handleDayBoundary(at: midnight)
                guard !Task.isCancelled else { return }
                await self?.requestStatisticsRefresh(now: midnight)
            }
        }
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
        guard let url = Bundle.module.url(forResource: "default-rules", withExtension: "json") else {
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

private struct ObserverRegistration: @unchecked Sendable {
    let center: NotificationCenter
    let token: NSObjectProtocol
}

private struct StatisticsSnapshot: Sendable {
    let today: DailySummary
    let week: [DailySummary]
}

private struct StatisticsLoader: Sendable {
    let writer: RetryingActivityWriter
    let store: any ActivityStoring
    let statistics: StatisticsService
    let calendar: Calendar

    func load(now: Date) async -> StatisticsSnapshot? {
        guard !Task.isCancelled else { return nil }
        await writer.flush()
        guard !Task.isCancelled else { return nil }
        let dayStart = calendar.startOfDay(for: now)
        guard let rangeStart = calendar.date(byAdding: .day, value: -6, to: dayStart),
              let rangeEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
        else { return nil }

        do {
            async let intervals = store.intervals(from: rangeStart, to: rangeEnd)
            async let rules = store.rules()
            let (loadedIntervals, loadedRules) = try await (intervals, rules)
            guard !Task.isCancelled else { return nil }
            return StatisticsSnapshot(
                today: statistics.today(now: now, intervals: loadedIntervals, rules: loadedRules),
                week: statistics.week(endingAt: now, intervals: loadedIntervals, rules: loadedRules)
            )
        } catch {
            return nil
        }
    }
}
