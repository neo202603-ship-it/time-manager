import XCTest
@testable import TimeManagerCore

final class AppPresentationTests: XCTestCase {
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

        let candidates = RulePresentation.candidates(rules: [saved], activities: [activity])

        XCTAssertEqual(candidates.map(\.value), ["com.apple.Safari", "example.com"])
        XCTAssertEqual(candidates.map(\.category), [.neutral, .productive])
        XCTAssertEqual(candidates.map(\.displayName), ["Safari", "example.com"])
    }
}
