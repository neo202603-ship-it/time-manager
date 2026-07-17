import Foundation
import XCTest
@testable import TimeManagerCore

final class StatisticsServiceTests: XCTestCase {
    func testScoreExcludesNeutralAndSplitsAtLocalMidnight() throws {
        let calendar = utcCalendar()
        let service = try makeService(calendar: calendar)
        let day = date("1970-01-02T00:00:00Z")
        let intervals = [
            interval("productive", name: "Work", from: day.addingTimeInterval(-30), duration: 90),
            interval("unproductive", name: "Video", from: day.addingTimeInterval(60), duration: 30),
            interval("neutral", name: "Finder", from: day.addingTimeInterval(90), duration: 30)
        ]

        let summary = service.today(
            now: day.addingTimeInterval(200),
            intervals: intervals,
            rules: []
        )

        XCTAssertEqual(summary.date, day)
        XCTAssertEqual(summary.productiveSeconds, 60)
        XCTAssertEqual(summary.unproductiveSeconds, 30)
        XCTAssertEqual(summary.neutralSeconds, 30)
        XCTAssertEqual(try XCTUnwrap(summary.productivityScore), 66.666, accuracy: 0.01)
    }

    func testEmptyAndNeutralOnlyDaysHaveNoProductivityScore() throws {
        let calendar = utcCalendar()
        let service = try makeService(calendar: calendar)
        let day = date("2026-07-17T00:00:00Z")

        XCTAssertNil(service.today(now: day, intervals: [], rules: []).productivityScore)

        let neutralSummary = service.today(
            now: day,
            intervals: [interval("neutral", name: "Finder", from: day, duration: 60)],
            rules: []
        )
        XCTAssertEqual(neutralSummary.neutralSeconds, 60)
        XCTAssertNil(neutralSummary.productivityScore)
    }

    func testWeekAlwaysReturnsSevenCalendarDaysOldestFirstIncludingEmptyDays() throws {
        let calendar = utcCalendar()
        let service = try makeService(calendar: calendar)
        let endingAt = date("2026-07-17T12:00:00Z")
        let activeDay = date("2026-07-15T00:00:00Z")

        let summaries = service.week(
            endingAt: endingAt,
            intervals: [interval("productive", name: "Work", from: activeDay, duration: 60)],
            rules: []
        )

        XCTAssertEqual(summaries.count, 7)
        XCTAssertEqual(summaries.map(\.date), (11...17).map { date("2026-07-\($0)T00:00:00Z") })
        XCTAssertEqual(summaries.map(\.productiveSeconds), [0, 0, 0, 0, 60, 0, 0])
        XCTAssertTrue(summaries.filter { $0.date != activeDay }.allSatisfy { $0.activityTotals.isEmpty })
    }

    func testCurrentRulesReclassifyHistoricalIdentityAndPopulateActivityTotals() throws {
        let calendar = utcCalendar()
        let service = try makeService(calendar: calendar)
        let day = date("2026-07-17T00:00:00Z")
        let work = interval("productive", name: "Work", from: day, duration: 120)
        let currentRules = [
            Rule(scope: .app, value: "productive", category: .unproductive, source: .user)
        ]

        let summary = service.today(now: day, intervals: [work], rules: currentRules)

        XCTAssertEqual(summary.productiveSeconds, 0)
        XCTAssertEqual(summary.unproductiveSeconds, 120)
        XCTAssertEqual(
            summary.activityTotals,
            [ActivityTotal(identity: work.identity, category: .unproductive, seconds: 120)]
        )
        XCTAssertEqual(summary.productivityScore, 0)
    }

    func testTimelineBucketsAndActivityTotalsEqualDailyTotalsWithoutDoubleCounting() throws {
        let calendar = utcCalendar()
        let service = try makeService(calendar: calendar)
        let day = date("2026-07-17T00:00:00Z")
        let interval = interval(
            "productive",
            name: "Work",
            from: day.addingTimeInterval(30 * 60),
            duration: 90 * 60
        )

        let summary = service.today(now: day, intervals: [interval], rules: [])

        XCTAssertEqual(summary.timelineBuckets.count, 24)
        XCTAssertEqual(summary.timelineBuckets.first?.productiveSeconds, 30 * 60)
        XCTAssertEqual(summary.timelineBuckets.dropFirst().first?.productiveSeconds, 60 * 60)
        XCTAssertEqual(summary.timelineBuckets.reduce(0) { $0 + $1.productiveSeconds }, 90 * 60)
        XCTAssertEqual(summary.activityTotals.reduce(0) { $0 + $1.seconds }, 90 * 60)
        XCTAssertEqual(
            summary.productiveSeconds + summary.unproductiveSeconds + summary.neutralSeconds,
            90 * 60
        )
    }

    func testSpringDSTDayUsesCalendarBoundariesAndHasTwentyThreeHourlyBuckets() throws {
        let calendar = losAngelesCalendar()
        let service = try makeService(calendar: calendar)
        let day = localDate(year: 2026, month: 3, day: 8, calendar: calendar)
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))

        let summary = service.today(
            now: day,
            intervals: [interval("productive", name: "Work", from: day, duration: nextDay.timeIntervalSince(day))],
            rules: []
        )

        XCTAssertEqual(nextDay.timeIntervalSince(day), 23 * 60 * 60)
        XCTAssertEqual(summary.productiveSeconds, 23 * 60 * 60)
        XCTAssertEqual(summary.timelineBuckets.count, 23)
        XCTAssertEqual(summary.timelineBuckets.reduce(0) { $0 + $1.productiveSeconds }, 23 * 60 * 60)
    }

    func testFallDSTDayUsesCalendarBoundariesAndHasTwentyFiveHourlyBuckets() throws {
        let calendar = losAngelesCalendar()
        let service = try makeService(calendar: calendar)
        let day = localDate(year: 2026, month: 11, day: 1, calendar: calendar)
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))

        let summary = service.today(
            now: day,
            intervals: [interval("productive", name: "Work", from: day, duration: nextDay.timeIntervalSince(day))],
            rules: []
        )

        XCTAssertEqual(nextDay.timeIntervalSince(day), 25 * 60 * 60)
        XCTAssertEqual(summary.productiveSeconds, 25 * 60 * 60)
        XCTAssertEqual(summary.timelineBuckets.count, 25)
        XCTAssertEqual(summary.timelineBuckets.reduce(0) { $0 + $1.productiveSeconds }, 25 * 60 * 60)
    }

    private func makeService(calendar: Calendar) throws -> StatisticsService {
        let defaults = #"[{"scope":"app","value":"productive","category":"productive","source":"bundled"},{"scope":"app","value":"unproductive","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!
        return StatisticsService(
            calendar: calendar,
            classifier: try ClassificationEngine(defaultRulesData: defaults)
        )
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func losAngelesCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    private func localDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func interval(
        _ bundleID: String,
        name: String,
        domain: String? = nil,
        from start: Date,
        duration: TimeInterval
    ) -> ActivityInterval {
        ActivityInterval(
            identity: .init(appBundleID: bundleID, appName: name, domain: domain),
            start: start,
            end: start.addingTimeInterval(duration)
        )
    }
}
