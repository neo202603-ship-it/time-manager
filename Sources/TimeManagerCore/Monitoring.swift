import Foundation

public protocol FrontmostAppProviding: Sendable {
    func currentApp() async throws -> ActivityIdentity?
}

public protocol IdleTimeProviding: Sendable {
    func secondsSinceLastInput() async throws -> TimeInterval
}

public protocol BrowserDomainProviding: Sendable {
    func activeDomain(for bundleID: String) async throws -> String?
}

public protocol ActivityIntervalWriting: Sendable {
    func enqueue(_ interval: ActivityInterval) async
    func flush() async
    func flush(timeout: Duration) async -> Bool
}

public extension ActivityIntervalWriting {
    func flush(timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await self.flush(); return true }
            group.addTask { try? await Task<Never, Never>.sleep(for: timeout); return false }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }
}

public struct ActivityMonitorInstant: Equatable, Sendable {
    public let wall: Date
    public let monotonic: TimeInterval

    public init(wall: Date, monotonic: TimeInterval) {
        self.wall = wall
        self.monotonic = monotonic
    }
}

public protocol ActivityMonitorClock: Sendable {
    func now() -> ActivityMonitorInstant
}

public protocol ActivityMonitorSleeping: Sendable {
    func sleep(for duration: Duration) async throws
}

public struct SystemActivityMonitorClock: ActivityMonitorClock {
    private let startedAt = ContinuousClock.now

    public init() {}

    public func now() -> ActivityMonitorInstant {
        let elapsed = startedAt.duration(to: .now).components
        return ActivityMonitorInstant(
            wall: Date(),
            monotonic: TimeInterval(elapsed.seconds)
                + TimeInterval(elapsed.attoseconds) / 1_000_000_000_000_000_000
        )
    }
}

public struct TaskActivityMonitorSleeper: ActivityMonitorSleeping {
    public init() {}

    public func sleep(for duration: Duration) async throws {
        try await Task<Never, Never>.sleep(for: duration)
    }
}

public enum DomainSanitizer {
    private static let knownTwoLabelSuffixes: Set<String> = [
        "co.uk", "com.au", "co.jp", "co.kr"
    ]

    public static func domain(from rawURL: String) -> String? {
        guard let parts = URLComponents(string: rawURL),
              let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = parts.host?.lowercased()
        else {
            return nil
        }

        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        guard !host.isEmpty else { return nil }

        if isIPAddress(host) {
            return host
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else {
            return labels.count == 1 ? host : nil
        }

        let lastTwo = labels.suffix(2).joined(separator: ".")
        if knownTwoLabelSuffixes.contains(lastTwo), labels.count >= 3 {
            return labels.suffix(3).joined(separator: ".")
        }
        // Without a maintained public-suffix match, collapsing an unfamiliar country-code
        // suffix can merge unrelated sites (for example two independent `com.br` hosts).
        // Retaining the normalized host is the privacy-safe, identity-preserving fallback.
        if labels.last?.count == 2, labels.count >= 3 {
            return labels.joined(separator: ".")
        }
        return lastTwo
    }

    private static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") {
            return true
        }

        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { octet in
            guard !octet.isEmpty,
                  octet.allSatisfy(\.isNumber),
                  let value = Int(octet)
            else {
                return false
            }
            return value <= 255
        }
    }
}
