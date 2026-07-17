import Foundation

public struct ClassificationEngine: Sendable {
    private let bundledRules: [Rule]

    public init(defaultRulesData: Data) throws {
        bundledRules = try JSONDecoder().decode([Rule].self, from: defaultRulesData)
    }

    public func classify(_ activity: ActivityIdentity, userRules: [Rule]) -> ActivityCategory {
        let priorities = [
            userRules.filter { $0.scope == .domain },
            userRules.filter { $0.scope == .app },
            bundledRules.filter { $0.scope == .domain },
            bundledRules.filter { $0.scope == .app }
        ]

        for rules in priorities {
            if let match = rules.first(where: { matches($0, activity: activity) }) {
                return match.category
            }
        }

        return .neutral
    }

    public func classifyApp(_ activity: ActivityIdentity, userRules: [Rule]) -> ActivityCategory {
        classify(
            ActivityIdentity(
                appBundleID: activity.appBundleID,
                appName: activity.appName,
                domain: nil
            ),
            userRules: userRules
        )
    }

    private func matches(_ rule: Rule, activity: ActivityIdentity) -> Bool {
        switch rule.scope {
        case .app:
            return rule.value == activity.appBundleID
        case .domain:
            guard let domain = activity.domain else { return false }
            return Self.normalize(domain: rule.value) == Self.normalize(domain: domain)
        }
    }

    private static func normalize(domain: String) -> String {
        var normalized = domain
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        if normalized.hasPrefix("www.") {
            normalized.removeFirst(4)
        }

        return normalized
    }
}
