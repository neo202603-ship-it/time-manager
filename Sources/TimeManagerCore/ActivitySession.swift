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
        let id: UUID
        let identity: ActivityIdentity
        let monotonicStart: TimeInterval
        let wallStart: Date
    }

    private let idleThreshold: TimeInterval
    private let wallClockTolerance: TimeInterval
    private var openInterval: OpenInterval?
    private var lastEmittedEnd: Date?

    public init(idleThreshold: TimeInterval, wallClockTolerance: TimeInterval = 5) {
        self.idleThreshold = idleThreshold
        self.wallClockTolerance = max(0, wallClockTolerance)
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
                    lastInputAgo: lastInputAgo,
                    wallTime: wallTime
                )
            }

            guard let current = openInterval else {
                open(identity: identity, at: monotonicTime, wallTime: wallTime)
                return []
            }

            guard isCoherent(current, at: monotonicTime, wallTime: wallTime) else {
                openInterval = nil
                openExactly(identity: identity, at: monotonicTime, wallTime: wallTime)
                return []
            }

            guard current.identity != identity else {
                return []
            }

            let closed = close(at: monotonicTime, wallTime: wallTime)
            openExactly(identity: identity, at: monotonicTime, wallTime: wallTime)
            return closed.map { [$0] } ?? []

        case .pause, .sleep, .terminate:
            return close(at: monotonicTime, wallTime: wallTime).map { [$0] } ?? []

        case .dayBoundary:
            guard let current = openInterval else {
                return []
            }

            let closed = close(atWallTime: wallTime)
            openExactly(identity: current.identity, at: monotonicTime, wallTime: wallTime)
            return closed.map { [$0] } ?? []
        }
    }

    /// A privacy-safe, in-memory view of the current interval. It never closes or persists it.
    public func snapshot(at monotonicTime: TimeInterval, wallTime: Date) -> ActivityInterval? {
        guard let current = openInterval else { return nil }
        guard lastEmittedEnd.map({ current.wallStart >= $0 }) ?? true else { return nil }
        let elapsed = max(0, monotonicTime - current.monotonicStart)
        let expectedEnd = current.wallStart.addingTimeInterval(elapsed)
        guard abs(wallTime.timeIntervalSince(expectedEnd)) <= wallClockTolerance else { return nil }
        return ActivityInterval(id: current.id, identity: current.identity, start: current.wallStart, end: expectedEnd)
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
            id: UUID(),
            identity: identity,
            monotonicStart: monotonicTime,
            wallStart: wallTime
        )
    }

    private mutating func close(at monotonicTime: TimeInterval, wallTime: Date) -> ActivityInterval? {
        guard let current = openInterval else {
            return nil
        }

        openInterval = nil
        let elapsed = max(0, monotonicTime - current.monotonicStart)
        let end = current.wallStart.addingTimeInterval(elapsed)
        guard abs(wallTime.timeIntervalSince(end)) <= wallClockTolerance else {
            // The civil clock moved materially. Discard this ambiguous interval; callers
            // re-anchor any successor at the observed wall time.
            return nil
        }
        guard lastEmittedEnd.map({ current.wallStart >= $0 }) ?? true else { return nil }
        let interval = ActivityInterval(
            id: current.id,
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
        guard wallTime >= current.wallStart,
              lastEmittedEnd.map({ current.wallStart >= $0 }) ?? true
        else { return nil }
        let interval = ActivityInterval(
            id: current.id,
            identity: current.identity,
            start: current.wallStart,
            end: wallTime
        )
        lastEmittedEnd = interval.end
        return interval
    }

    private mutating func closeForIdle(
        at monotonicTime: TimeInterval,
        lastInputAgo: TimeInterval,
        wallTime: Date
    ) -> [ActivityInterval] {
        guard let current = openInterval else {
            return []
        }

        openInterval = nil
        let elapsed = max(0, monotonicTime - current.monotonicStart)
        let expectedWall = current.wallStart.addingTimeInterval(elapsed)
        guard abs(wallTime.timeIntervalSince(expectedWall)) <= wallClockTolerance else {
            return []
        }
        guard lastEmittedEnd.map({ current.wallStart >= $0 }) ?? true else { return [] }
        let retainedDuration = max(
            0,
            monotonicTime - current.monotonicStart - lastInputAgo
        )
        let end = current.wallStart.addingTimeInterval(retainedDuration)
        let interval = ActivityInterval(
            id: current.id,
            identity: current.identity,
            start: current.wallStart,
            end: end
        )
        lastEmittedEnd = interval.end
        return [interval]
    }

    private func isCoherent(
        _ current: OpenInterval,
        at monotonicTime: TimeInterval,
        wallTime: Date
    ) -> Bool {
        let elapsed = max(0, monotonicTime - current.monotonicStart)
        return abs(wallTime.timeIntervalSince(current.wallStart.addingTimeInterval(elapsed))) <= wallClockTolerance
    }
}

public extension ActivityInterval {
    static func deduplicatingByID(_ intervals: [ActivityInterval]) -> [ActivityInterval] {
        var seen: Set<UUID> = []
        return intervals.filter { seen.insert($0.id).inserted }
    }
}
