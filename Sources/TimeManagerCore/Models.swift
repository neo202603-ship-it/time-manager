import Foundation

public enum ActivityCategory: String, Codable, Sendable {
    case productive
    case unproductive
    case neutral
}

public enum RuleScope: String, Codable, Sendable {
    case app
    case domain
}

public enum RuleSource: String, Codable, Sendable {
    case bundled
    case user
}

public struct ActivityIdentity: Hashable, Sendable {
    public let appBundleID: String
    public let appName: String
    public let domain: String?

    public init(appBundleID: String, appName: String, domain: String?) {
        self.appBundleID = appBundleID
        self.appName = appName
        self.domain = domain
    }
}

public struct Rule: Codable, Equatable, Sendable {
    public let scope: RuleScope
    public let value: String
    public let category: ActivityCategory
    public let source: RuleSource

    public init(scope: RuleScope, value: String, category: ActivityCategory, source: RuleSource) {
        self.scope = scope
        self.value = value
        self.category = category
        self.source = source
    }
}

public enum ActivityFormatting {
    public static func duration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds) / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return minutes > 0 ? "\(hours)시간 \(minutes)분" : "\(hours)시간"
        }
        return "\(minutes)분"
    }

    public static func score(_ score: Double?) -> String {
        guard let score else { return "—" }
        return "\(Int(score.rounded()))점"
    }
}

public enum AppSessionPresentation {
    public static func title(for reason: AppTerminationReason) -> String {
        switch reason {
        case .userQuit: "사용자 종료"
        case .systemTermination: "시스템 정상 종료"
        case .persistenceDelayed: "종료 중 저장 지연"
        case .abnormalInferred: "비정상 종료 감지"
        }
    }

    public static func detail(for reason: AppTerminationReason) -> String {
        switch reason {
        case .userQuit:
            "사용자가 앱을 정상적으로 종료했습니다."
        case .systemTermination:
            "시스템이 앱을 정상적으로 종료했습니다."
        case .persistenceDelayed:
            "종료 중 활동 기록 저장이 지연되었습니다."
        case .abnormalInferred:
            "이전 실행은 정상적으로 종료되지 않았습니다. 원인은 추정되며 강제 종료, 크래시 또는 전원 중단일 수 있습니다."
        }
    }

    public static func accessibilityLabel(for reason: AppTerminationReason) -> String {
        "\(title(for: reason)). \(detail(for: reason))"
    }
}

public enum ActivityPresentation {
    public static func topActivities(_ activities: [ActivityTotal], limit: Int = 5) -> [ActivityTotal] {
        activities
            .sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                return $0.identity.appName.localizedStandardCompare($1.identity.appName) == .orderedAscending
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

    public static func categoryTitle(_ category: ActivityCategory) -> String {
        switch category {
        case .productive: "생산적"
        case .unproductive: "비생산적"
        case .neutral: "중립"
        }
    }

    public static func categorySymbol(_ category: ActivityCategory) -> String {
        switch category {
        case .productive: "arrow.up.circle.fill"
        case .unproductive: "arrow.down.circle.fill"
        case .neutral: "minus.circle.fill"
        }
    }

    public static func timelineAccessibilityLabel(
        _ bucket: TimelineBucket,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let hour = calendar.component(.hour, from: bucket.start)
        let period = hour < 12 ? "오전" : "오후"
        let displayHour = hour % 12 == 0 ? 12 : hour % 12
        var parts = ["\(period) \(displayHour)시"]
        let categories: [(String, TimeInterval)] = [
            ("생산적", bucket.productiveSeconds),
            ("비생산적", bucket.unproductiveSeconds),
            ("중립", bucket.neutralSeconds)
        ]
        parts.append(contentsOf: categories.compactMap { title, seconds in
            seconds > 0 ? "\(title) \(ActivityFormatting.duration(seconds))" : nil
        })
        return parts.joined(separator: ", ")
    }
}

public struct RuleCandidate: Identifiable, Equatable, Sendable {
    public let scope: RuleScope
    public let value: String
    public let displayName: String
    public let category: ActivityCategory
    public let isSaved: Bool

    public var id: String { "\(scope.rawValue):\(value)" }

    public init(
        scope: RuleScope,
        value: String,
        displayName: String,
        category: ActivityCategory,
        isSaved: Bool
    ) {
        self.scope = scope
        self.value = value
        self.displayName = displayName
        self.category = category
        self.isSaved = isSaved
    }
}

public enum RulePresentation {
    public static func candidates(
        rules: [Rule],
        activities: [ActivityTotal],
        appCategories: [String: ActivityCategory]
    ) -> [RuleCandidate] {
        var candidates: [String: RuleCandidate] = [:]

        for activity in activities {
            let app = RuleCandidate(
                scope: .app,
                value: activity.identity.appBundleID,
                displayName: activity.identity.appName,
                category: appCategories[activity.identity.appBundleID] ?? .neutral,
                isSaved: false
            )
            candidates[app.id] = app
            if let domain = activity.identity.domain, !domain.isEmpty {
                let domainCandidate = RuleCandidate(
                    scope: .domain,
                    value: domain,
                    displayName: domain,
                    category: activity.category,
                    isSaved: false
                )
                candidates[domainCandidate.id] = domainCandidate
            }
        }

        for rule in rules {
            let key = "\(rule.scope.rawValue):\(rule.value)"
            let existing = candidates[key]
            candidates[key] = RuleCandidate(
                scope: rule.scope,
                value: rule.value,
                displayName: existing?.displayName ?? rule.value,
                category: rule.category,
                isSaved: true
            )
        }

        return candidates.values.sorted {
            if $0.scope != $1.scope { return $0.scope.rawValue < $1.scope.rawValue }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }
}
