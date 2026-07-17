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
