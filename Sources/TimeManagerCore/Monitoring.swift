import Foundation

public protocol FrontmostAppProviding: Sendable {
    func currentApp() async -> ActivityIdentity?
}

public protocol IdleTimeProviding: Sendable {
    func secondsSinceLastInput() -> TimeInterval
}

public protocol BrowserDomainProviding: Sendable {
    func activeDomain(for bundleID: String) async -> String?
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
