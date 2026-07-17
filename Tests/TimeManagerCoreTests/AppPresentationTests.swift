import XCTest
@testable import TimeManagerCore

final class AppPresentationTests: XCTestCase {
    func testTerminationReasonsHaveHonestLocalizedCopy() {
        XCTAssertEqual(AppSessionPresentation.title(for: .userQuit), "사용자 종료")
        XCTAssertEqual(AppSessionPresentation.title(for: .systemTermination), "시스템 정상 종료")
        XCTAssertEqual(AppSessionPresentation.title(for: .persistenceDelayed), "종료 중 저장 지연")
        XCTAssertEqual(AppSessionPresentation.title(for: .abnormalInferred), "비정상 종료 감지")
        XCTAssertTrue(
            AppSessionPresentation.detail(for: .abnormalInferred)
                .contains("강제 종료, 크래시 또는 전원 중단")
        )
    }

    func testTerminationAccessibilityLabelUsesStableTitleAndDetail() {
        XCTAssertEqual(
            AppSessionPresentation.accessibilityLabel(for: .abnormalInferred),
            "비정상 종료 감지. 이전 실행은 정상적으로 종료되지 않았습니다. 원인은 추정되며 강제 종료, 크래시 또는 전원 중단일 수 있습니다."
        )
    }

    func testDurationAndUnavailableScoreFormatting() {
        XCTAssertEqual(ActivityFormatting.duration(4 * 3600 + 12 * 60), "4시간 12분")
        XCTAssertEqual(ActivityFormatting.duration(52 * 60), "52분")
        XCTAssertEqual(ActivityFormatting.score(nil), "—")
        XCTAssertEqual(ActivityFormatting.score(82.4), "82점")
    }

    func testPresentationSortsTopActivitiesAndDescribesCategoriesWithoutColor() {
        let shorter = ActivityTotal(
            identity: ActivityIdentity(appBundleID: "b", appName: "메시지", domain: nil),
            category: .unproductive,
            seconds: 600
        )
        let longer = ActivityTotal(
            identity: ActivityIdentity(appBundleID: "a", appName: "Xcode", domain: nil),
            category: .productive,
            seconds: 1_800
        )

        XCTAssertEqual(ActivityPresentation.topActivities([shorter, longer]).map(\.identity.appName), ["Xcode", "메시지"])
        XCTAssertEqual(ActivityPresentation.categoryTitle(.productive), "생산적")
        XCTAssertEqual(ActivityPresentation.categorySymbol(.unproductive), "arrow.down.circle.fill")
    }

    func testTimelineAccessibilityIncludesHourCategoryAndDuration() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let bucket = TimelineBucket(
            start: Date(timeIntervalSince1970: 9 * 3_600),
            productiveSeconds: 1_500,
            unproductiveSeconds: 300,
            neutralSeconds: 0
        )

        XCTAssertEqual(
            ActivityPresentation.timelineAccessibilityLabel(bucket, calendar: calendar),
            "오전 9시, 생산적 25분, 비생산적 5분"
        )
    }

    func testRuleCandidatesMergeSavedRulesWithDetectedActivities() {
        let activity = ActivityTotal(
            identity: ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: "example.com"),
            category: .neutral,
            seconds: 60
        )
        let saved = Rule(scope: .domain, value: "example.com", category: .productive, source: .user)

        let candidates = RulePresentation.candidates(
            rules: [saved],
            activities: [activity],
            appCategories: ["com.apple.Safari": .neutral]
        )

        XCTAssertEqual(candidates.map(\.value), ["com.apple.Safari", "example.com"])
        XCTAssertEqual(candidates.map(\.category), [.neutral, .productive])
        XCTAssertEqual(candidates.map(\.displayName), ["Safari", "example.com"])
    }

    func testBrowserAppCandidateUsesAppScopeClassificationIndependentOfDomainOrder() throws {
        let defaults = try JSONEncoder().encode([
            Rule(scope: .app, value: "com.apple.Safari", category: .productive, source: .bundled)
        ])
        let classifier = try ClassificationEngine(defaultRulesData: defaults)
        let first = ActivityTotal(
            identity: ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: "work.example"),
            category: .productive,
            seconds: 60
        )
        let second = ActivityTotal(
            identity: ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: "video.example"),
            category: .unproductive,
            seconds: 120
        )
        let appCategory = classifier.classifyApp(first.identity, userRules: [])

        let forward = RulePresentation.candidates(
            rules: [],
            activities: [first, second],
            appCategories: [first.identity.appBundleID: appCategory]
        )
        let reversed = RulePresentation.candidates(
            rules: [],
            activities: [second, first],
            appCategories: [first.identity.appBundleID: appCategory]
        )

        XCTAssertEqual(forward.first { $0.scope == .app }?.category, .productive)
        XCTAssertEqual(reversed.first { $0.scope == .app }?.category, .productive)
    }
}
