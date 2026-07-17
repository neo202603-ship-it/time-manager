import Foundation

public struct ActivityMonitorState: Equatable, Sendable {
    public let isTracking: Bool
    public let currentActivity: ActivityIdentity?
    public let browserPermissionLimited: Bool

    public init(
        isTracking: Bool,
        currentActivity: ActivityIdentity?,
        browserPermissionLimited: Bool
    ) {
        self.isTracking = isTracking
        self.currentActivity = currentActivity
        self.browserPermissionLimited = browserPermissionLimited
    }
}

public struct ActivityMonitorFailure: Equatable, Sendable, CustomStringConvertible {
    public enum Provider: String, Sendable {
        case frontmostApp
        case idleTime
        case browserDomain
    }

    public let provider: Provider
    public let errorType: String

    public init(provider: Provider, errorType: String) {
        self.provider = provider
        self.errorType = errorType
    }

    public var description: String { "\(provider.rawValue):\(errorType)" }
}

public actor ActivityMonitor {
    public typealias StateHandler = @Sendable (ActivityMonitorState) -> Void
    public typealias FailureHandler = @Sendable (ActivityMonitorFailure) -> Void

    private enum Mode {
        case active
        case paused
        case sleeping
        case stopping
        case stopped
    }

    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome"
    ]

    private let clock: any ActivityMonitorClock
    private let frontmostApp: any FrontmostAppProviding
    private let idleTime: any IdleTimeProviding
    private let browserDomain: any BrowserDomainProviding
    private let writer: any ActivityIntervalWriting
    private let sleeper: any ActivityMonitorSleeping
    private let pollInterval: Duration
    private let failureHandler: FailureHandler?
    private var domainTrackingEnabled: Bool

    private var machine: ActivitySessionMachine
    private var mode: Mode = .active
    private var loopTask: Task<Void, Never>?
    private var loopID: UUID?
    private var stateHandler: StateHandler?
    private var isTicking = false
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []

    public private(set) var state = ActivityMonitorState(
        isTracking: false,
        currentActivity: nil,
        browserPermissionLimited: false
    )
    public private(set) var failures: [ActivityMonitorFailure] = []

    public init(
        clock: any ActivityMonitorClock = SystemActivityMonitorClock(),
        frontmostApp: any FrontmostAppProviding,
        idleTime: any IdleTimeProviding,
        browserDomain: any BrowserDomainProviding,
        writer: any ActivityIntervalWriting,
        sleeper: any ActivityMonitorSleeping = TaskActivityMonitorSleeper(),
        pollInterval: Duration = .seconds(5),
        idleThreshold: TimeInterval = 300,
        domainTrackingEnabled: Bool = true,
        failureHandler: FailureHandler? = nil
    ) {
        self.clock = clock
        self.frontmostApp = frontmostApp
        self.idleTime = idleTime
        self.browserDomain = browserDomain
        self.writer = writer
        self.sleeper = sleeper
        self.pollInterval = pollInterval
        self.machine = ActivitySessionMachine(idleThreshold: idleThreshold)
        self.domainTrackingEnabled = domainTrackingEnabled
        self.failureHandler = failureHandler
    }

    public func setStateHandler(_ handler: StateHandler?) {
        stateHandler = handler
        handler?(state)
    }

    public func setDomainTrackingEnabled(_ enabled: Bool) {
        domainTrackingEnabled = enabled
        if !enabled { publish(browserPermissionLimited: false) }
    }

    public func currentIntervalSnapshot() -> ActivityInterval? {
        let instant = clock.now()
        return machine.snapshot(at: instant.monotonic, wallTime: instant.wall)
    }

    public func start() {
        guard loopTask == nil, mode != .stopping, mode != .stopped else { return }
        mode = .active
        publish(isTracking: true)

        let id = UUID()
        loopID = id
        loopTask = Task { [weak self] in
            await self?.runLoop(id: id)
        }
    }

    public func tick() async {
        guard mode == .active, !Task.isCancelled, !isTicking else { return }
        isTicking = true
        defer { isTicking = false }

        let baseIdentity: ActivityIdentity?
        do {
            baseIdentity = try await frontmostApp.currentApp()
        } catch is CancellationError {
            return
        } catch {
            recordFailure(.frontmostApp, error: error)
            return
        }

        guard mode == .active, !Task.isCancelled else { return }
        guard let baseIdentity else {
            publish(clearCurrentActivity: true, browserPermissionLimited: false)
            return
        }

        var identity = baseIdentity
        var browserLimited = false
        if domainTrackingEnabled, Self.browserBundleIDs.contains(baseIdentity.appBundleID) {
            do {
                let rawDomain = try await browserDomain.activeDomain(for: baseIdentity.appBundleID)
                let domain = rawDomain.flatMap(Self.sanitizeDomain)
                browserLimited = domain == nil
                identity = ActivityIdentity(
                    appBundleID: baseIdentity.appBundleID,
                    appName: baseIdentity.appName,
                    domain: domain
                )
            } catch is CancellationError {
                return
            } catch {
                browserLimited = true
                recordFailure(.browserDomain, error: error)
            }
        }

        guard mode == .active, !Task.isCancelled else { return }
        let lastInputAgo: TimeInterval
        do {
            lastInputAgo = try await idleTime.secondsSinceLastInput()
        } catch is CancellationError {
            return
        } catch {
            recordFailure(.idleTime, error: error)
            return
        }

        guard mode == .active, !Task.isCancelled else { return }
        publish(currentActivity: identity, browserPermissionLimited: browserLimited)
        await emit(.observed(identity, lastInputAgo: max(0, lastInputAgo)))
    }

    public func pause() async {
        _ = await pause(flushTimeout: nil)
    }

    public func pause(flushTimeout: Duration?) async -> Bool {
        if mode == .active {
            mode = .paused
            publish(isTracking: false, clearCurrentActivity: true)
            await emit(.pause)
        }
        if let flushTimeout { return await writer.flush(timeout: flushTimeout) }
        await writer.flush()
        return true
    }

    public func resume() {
        guard mode == .paused else { return }
        mode = .active
        publish(isTracking: loopTask != nil)
    }

    public func handleSleep() async {
        guard mode == .active else { return }
        mode = .sleeping
        publish(isTracking: false, clearCurrentActivity: true)
        await emit(.sleep)
        await writer.flush()
    }

    public func handleWake() {
        guard mode == .sleeping else { return }
        mode = .active
        publish(isTracking: loopTask != nil)
    }

    public func handleDayBoundary(at boundary: Date) async {
        guard mode == .active else { return }
        let observed = clock.now()
        let projectedMonotonic = observed.monotonic + boundary.timeIntervalSince(observed.wall)
        await emit(
            .dayBoundary,
            at: ActivityMonitorInstant(wall: boundary, monotonic: projectedMonotonic)
        )
        await writer.flush()
    }

    public func stop() async {
        _ = await stop(flushTimeout: nil)
    }

    public func stop(flushTimeout: Duration?) async -> Bool {
        if mode == .stopping {
            await withCheckedContinuation { stopWaiters.append($0) }
            return true
        }
        guard mode != .stopped else {
            if let flushTimeout { return await writer.flush(timeout: flushTimeout) }
            await writer.flush()
            return true
        }

        mode = .stopping
        publish(isTracking: false, clearCurrentActivity: true)
        let task = loopTask
        task?.cancel()
        await emit(.terminate)
        let flushed: Bool
        if let flushTimeout { flushed = await writer.flush(timeout: flushTimeout) }
        else { await writer.flush(); flushed = true }
        await task?.value
        loopTask = nil
        loopID = nil
        mode = .stopped
        let waiters = stopWaiters
        stopWaiters.removeAll()
        waiters.forEach { $0.resume() }
        return flushed
    }

    public func emergencyStop(flushTimeout: Duration) async -> Bool {
        guard mode != .stopped else {
            return await writer.flush(timeout: flushTimeout)
        }

        mode = .stopped
        publish(isTracking: false, clearCurrentActivity: true)
        let task = loopTask
        loopTask = nil
        loopID = nil
        task?.cancel()
        await emit(.terminate)
        return await writer.flush(timeout: flushTimeout)
    }

    private func runLoop(id: UUID) async {
        while !Task.isCancelled {
            await tick()
            do {
                try await sleeper.sleep(for: pollInterval)
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled { break }
            }
        }

        if loopID == id {
            loopTask = nil
            loopID = nil
            publish(isTracking: false)
        }
    }

    private func emit(
        _ event: ActivitySessionEvent,
        at instant: ActivityMonitorInstant? = nil
    ) async {
        let instant = instant ?? clock.now()
        for interval in machine.handle(event, at: instant.monotonic, wallTime: instant.wall) {
            await writer.enqueue(interval)
        }
    }

    private func recordFailure(_ provider: ActivityMonitorFailure.Provider, error: Error) {
        let failure = ActivityMonitorFailure(
            provider: provider,
            errorType: String(reflecting: type(of: error)).split(separator: ".").last.map(String.init) ?? "Error"
        )
        failures.append(failure)
        if failures.count > 20 { failures.removeFirst(failures.count - 20) }
        failureHandler?(failure)
    }

    private func publish(
        isTracking: Bool? = nil,
        currentActivity: ActivityIdentity? = nil,
        clearCurrentActivity: Bool = false,
        browserPermissionLimited: Bool? = nil
    ) {
        let next = ActivityMonitorState(
            isTracking: isTracking ?? state.isTracking,
            currentActivity: clearCurrentActivity ? nil : (currentActivity ?? state.currentActivity),
            browserPermissionLimited: browserPermissionLimited ?? state.browserPermissionLimited
        )
        guard next != state else { return }
        state = next
        stateHandler?(next)
    }

    private static func sanitizeDomain(_ raw: String) -> String? {
        DomainSanitizer.domain(from: raw) ?? DomainSanitizer.domain(from: "https://\(raw)")
    }
}
