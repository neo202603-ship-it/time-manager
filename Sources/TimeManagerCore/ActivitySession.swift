import Foundation

public struct ActivityInterval: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let identity: ActivityIdentity
    public let start: Date
    public let end: Date

    public var duration: TimeInterval {
        end.timeIntervalSince(start)
    }

    public init(
        id: UUID = UUID(),
        identity: ActivityIdentity,
        start: Date,
        end: Date
    ) {
        self.id = id
        self.identity = identity
        self.start = start
        self.end = end
    }
}

public enum ActivitySessionEvent: Sendable {
    case observed(ActivityIdentity, lastInputAgo: TimeInterval)
    case pause
    case sleep
    case dayBoundary
    case terminate
}

public struct ActivitySessionMachine: Sendable {
    private struct OpenInterval: Sendable {
        let identity: ActivityIdentity
        let monotonicStart: TimeInterval
        let wallStart: Date
    }

    private let idleThreshold: TimeInterval
    private var openInterval: OpenInterval?
    private var lastEmittedEnd: Date?

    public init(idleThreshold: TimeInterval) {
        self.idleThreshold = idleThreshold
    }

    public mutating func handle(
        _ event: ActivitySessionEvent,
        at monotonicTime: TimeInterval,
        wallTime: Date
    ) -> [ActivityInterval] {
        switch event {
        case let .observed(identity, lastInputAgo):
            if lastInputAgo >= idleThreshold {
                return closeForIdle(
                    at: monotonicTime,
                    lastInputAgo: lastInputAgo
                )
            }

            guard let current = openInterval else {
                open(identity: identity, at: monotonicTime, wallTime: wallTime)
                return []
            }

            guard current.identity != identity else {
                return []
            }

            let closed = close(at: monotonicTime)
            let successorStart = closed.map { max(wallTime, $0.end) } ?? wallTime
            open(identity: identity, at: monotonicTime, wallTime: successorStart)
            return closed.map { [$0] } ?? []

        case .pause, .sleep, .terminate:
            return close(at: monotonicTime).map { [$0] } ?? []

        case .dayBoundary:
            guard let current = openInterval else {
                return []
            }

            let closed = close(atWallTime: wallTime)
            openExactly(identity: current.identity, at: monotonicTime, wallTime: wallTime)
            return closed.map { [$0] } ?? []
        }
    }

    private mutating func open(
        identity: ActivityIdentity,
        at monotonicTime: TimeInterval,
        wallTime: Date
    ) {
        let normalizedWallStart = lastEmittedEnd.map { max(wallTime, $0) } ?? wallTime
        openExactly(
            identity: identity,
            at: monotonicTime,
            wallTime: normalizedWallStart
        )
    }

    private mutating func openExactly(
        identity: ActivityIdentity,
        at monotonicTime: TimeInterval,
        wallTime: Date
    ) {
        openInterval = OpenInterval(
            identity: identity,
            monotonicStart: monotonicTime,
            wallStart: wallTime
        )
    }

    private mutating func close(at monotonicTime: TimeInterval) -> ActivityInterval? {
        guard let current = openInterval else {
            return nil
        }

        openInterval = nil
        let elapsed = max(0, monotonicTime - current.monotonicStart)
        let end = current.wallStart.addingTimeInterval(elapsed)
        let interval = ActivityInterval(
            identity: current.identity,
            start: current.wallStart,
            end: end
        )
        lastEmittedEnd = interval.end
        return interval
    }

    private mutating func close(atWallTime wallTime: Date) -> ActivityInterval? {
        guard let current = openInterval else {
            return nil
        }

        openInterval = nil
        let interval = ActivityInterval(
            identity: current.identity,
            start: current.wallStart,
            end: wallTime
        )
        lastEmittedEnd = interval.end
        return interval
    }

    private mutating func closeForIdle(
        at monotonicTime: TimeInterval,
        lastInputAgo: TimeInterval
    ) -> [ActivityInterval] {
        guard let current = openInterval else {
            return []
        }

        openInterval = nil
        let retainedDuration = max(
            0,
            monotonicTime - current.monotonicStart - lastInputAgo
        )
        let end = current.wallStart.addingTimeInterval(retainedDuration)
        let interval = ActivityInterval(
            identity: current.identity,
            start: current.wallStart,
            end: end
        )
        lastEmittedEnd = interval.end
        return [interval]
    }
}
