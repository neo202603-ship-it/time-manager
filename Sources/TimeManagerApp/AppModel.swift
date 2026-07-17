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
    private let writer: RetryingActivityWriter
    private let store: any ActivityStoring
    private let statistics: StatisticsService
    private let calendar: Calendar
    private let refreshCoordinator = SerializedRefreshCoordinator()
    private let latestState = LatestMonitorState()
    private let midnightGeneration = GenerationGate()

    private var observerTokens: [ObserverRegistration] = []
    private var startupTask: Task<Void, Never>?
    private var midnightTask: Task<Void, Never>?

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
        self.writer = writer
        self.store = store
        self.statistics = statistics
        self.calendar = calendar
        today = Self.emptySummary(for: calendar.startOfDay(for: Date()))
        installLifecycleObservers()
    }

    deinit {
        startupTask?.cancel()
        midnightTask?.cancel()
        midnightGeneration.invalidate()
        for observer in observerTokens {
            observer.center.removeObserver(observer.token)
        }
        let monitor = monitor
        let refreshCoordinator = refreshCoordinator
        Task {
            await refreshCoordinator.cancelAndWait()
            await monitor.stop()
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
        enqueueStatisticsRefresh(now: now)
        await refreshCoordinator.waitUntilIdle()
    }

    private func performStatisticsRefresh(now: Date) async {
        do {
            await writer.flush()
            let dayStart = calendar.startOfDay(for: now)
            guard let rangeStart = calendar.date(byAdding: .day, value: -6, to: dayStart),
                  let rangeEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
            else { return }

            async let intervals = store.intervals(from: rangeStart, to: rangeEnd)
            async let rules = store.rules()
            let (loadedIntervals, loadedRules) = try await (intervals, rules)
            today = statistics.today(now: now, intervals: loadedIntervals, rules: loadedRules)
            week = statistics.week(endingAt: now, intervals: loadedIntervals, rules: loadedRules)
        } catch {
            // Statistics are best-effort; tracking continues and no activity data is logged.
        }
    }

    private func start() {
        let refreshCoordinator = refreshCoordinator
        let latestState = latestState
        startupTask = Task { [weak self, monitor] in
            await monitor.setStateHandler { [weak self, refreshCoordinator, latestState] state in
                latestState.set(state)
                refreshCoordinator.request { [weak self, latestState] in
                    guard let self else { return }
                    await self.apply(latestState.value)
                    await self.performStatisticsRefresh(now: Date())
                }
            }
            await monitor.start()
        }
        scheduleMidnightBoundaries()
    }

    private func enqueueStatisticsRefresh(now: Date) {
        let latestState = latestState
        refreshCoordinator.request { [weak self, latestState] in
            guard let self else { return }
            await self.apply(latestState.value)
            await self.performStatisticsRefresh(now: now)
        }
    }

    private func apply(_ state: ActivityMonitorState) {
        isTracking = state.isTracking
        currentActivity = state.currentActivity
        browserPermissionLimited = state.browserPermissionLimited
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
                self?.scheduleMidnightBoundaries()
            }
        }
        observerTokens.append(ObserverRegistration(center: workspaceCenter, token: wakeToken))

        let applicationCenter = NotificationCenter.default
        let terminateToken = applicationCenter.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [monitor, refreshCoordinator] _ in
            let stopped = DispatchSemaphore(value: 0)
            Task.detached {
                await monitor.stop()
                await refreshCoordinator.cancelAndWait()
                stopped.signal()
            }
            _ = stopped.wait(timeout: .now() + 5)
        }
        observerTokens.append(ObserverRegistration(center: applicationCenter, token: terminateToken))
    }

    private func scheduleMidnightBoundaries() {
        let generation = midnightGeneration.begin()
        midnightTask?.cancel()
        midnightTask = Task { [weak self, monitor, calendar, midnightGeneration] in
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
                guard !Task.isCancelled, midnightGeneration.isCurrent(generation) else { return }
                await monitor.handleDayBoundary(at: midnight)
                guard midnightGeneration.isCurrent(generation) else { return }
                await self?.refreshStatistics(now: midnight)
            }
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

private final class LatestMonitorState: @unchecked Sendable {
    private let lock = NSLock()
    private var state = ActivityMonitorState(
        isTracking: false,
        currentActivity: nil,
        browserPermissionLimited: false
    )

    var value: ActivityMonitorState { lock.withLock { state } }

    func set(_ state: ActivityMonitorState) {
        lock.withLock { self.state = state }
    }
}
