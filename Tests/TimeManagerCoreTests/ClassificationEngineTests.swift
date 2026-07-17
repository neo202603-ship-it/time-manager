import XCTest
@testable import TimeManagerCore

final class ClassificationEngineTests: XCTestCase {
    let youtube = ActivityIdentity(
        appBundleID: "com.apple.Safari",
        appName: "Safari",
        domain: "youtube.com"
    )

    func testUserDomainRuleOverridesBundledAndAppRules() throws {
        let data = #"[{"scope":"domain","value":"youtube.com","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!
        let engine = try ClassificationEngine(defaultRulesData: data)
        let userRules = [
            Rule(scope: .domain, value: "youtube.com", category: .productive, source: .user)
        ]

        XCTAssertEqual(engine.classify(youtube, userRules: userRules), .productive)
    }

    func testDomainRuleOverridesBrowserAppRule() throws {
        let data = #"[{"scope":"app","value":"com.apple.Safari","category":"neutral","source":"bundled"},{"scope":"domain","value":"youtube.com","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!

        XCTAssertEqual(
            try ClassificationEngine(defaultRulesData: data).classify(youtube, userRules: []),
            .unproductive
        )
    }

    func testUnknownActivityIsNeutral() throws {
        let engine = try ClassificationEngine(defaultRulesData: Data("[]".utf8))

        XCTAssertEqual(
            engine.classify(
                .init(appBundleID: "unknown", appName: "Unknown", domain: nil),
                userRules: []
            ),
            .neutral
        )
    }

    func testUserAppRuleOverridesBundledDomainRule() throws {
        let data = #"[{"scope":"domain","value":"youtube.com","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!
        let engine = try ClassificationEngine(defaultRulesData: data)
        let userRules = [
            Rule(scope: .app, value: "com.apple.Safari", category: .productive, source: .user)
        ]

        XCTAssertEqual(engine.classify(youtube, userRules: userRules), .productive)
    }

    func testDomainComparisonNormalizesCaseDotsAndLeadingWWW() throws {
        let data = #"[{"scope":"domain","value":".WWW.YouTube.COM.","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!
        let engine = try ClassificationEngine(defaultRulesData: data)
        let activity = ActivityIdentity(
            appBundleID: "com.apple.Safari",
            appName: "Safari",
            domain: "..youtube.com..."
        )

        XCTAssertEqual(engine.classify(activity, userRules: []), .unproductive)
    }

    func testAppBundleIDComparisonRemainsCaseSensitive() throws {
        let data = #"[{"scope":"app","value":"COM.APPLE.SAFARI","category":"productive","source":"bundled"}]"#.data(using: .utf8)!
        let engine = try ClassificationEngine(defaultRulesData: data)

        XCTAssertEqual(engine.classify(youtube, userRules: []), .neutral)
    }

    func testDefaultRuleFixtureContainsRequiredProductiveAndUnproductiveRules() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let packageRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Resources/default-rules.json"))
        let rules = try JSONDecoder().decode([Rule].self, from: data)

        let productiveApps = Set(
            rules
                .filter { $0.scope == .app && $0.category == .productive && $0.source == .bundled }
                .map(\.value)
        )
        XCTAssertEqual(
            productiveApps,
            ["com.openai.codex", "com.apple.dt.Xcode", "com.apple.Terminal", "com.microsoft.VSCode"]
        )

        let productiveDomains = Set(
            rules
                .filter { $0.scope == .domain && $0.category == .productive && $0.source == .bundled }
                .map(\.value)
        )
        XCTAssertEqual(productiveDomains, ["github.com"])

        let unproductiveDomains = Set(
            rules
                .filter { $0.scope == .domain && $0.category == .unproductive && $0.source == .bundled }
                .map(\.value)
        )
        XCTAssertEqual(
            unproductiveDomains,
            ["youtube.com", "netflix.com", "instagram.com", "tiktok.com"]
        )
    }
}
