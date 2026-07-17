import Foundation

public struct ActivityTotal: Equatable, Sendable {
    public let identity: ActivityIdentity
    public let category: ActivityCategory
    public let seconds: TimeInterval

    public init(identity: ActivityIdentity, category: ActivityCategory, seconds: TimeInterval) {
        self.identity = identity
        self.category = category
        self.seconds = seconds
    }
}

public struct TimelineBucket: Equatable, Sendable {
    public let start: Date
    public let productiveSeconds: TimeInterval
    public let unproductiveSeconds: TimeInterval
    public let neutralSeconds: TimeInterval

    public init(
        start: Date,
        productiveSeconds: TimeInterval,
        unproductiveSeconds: TimeInterval,
        neutralSeconds: TimeInterval
    ) {
        self.start = start
        self.productiveSeconds = productiveSeconds
        self.unproductiveSeconds = unproductiveSeconds
        self.neutralSeconds = neutralSeconds
    }
}

public struct DailySummary: Equatable, Sendable {
    public let date: Date
    public let productiveSeconds: TimeInterval
    public let unproductiveSeconds: TimeInterval
    public let neutralSeconds: TimeInterval
    public let productivityScore: Double?
    public let activityTotals: [ActivityTotal]
    public let timelineBuckets: [TimelineBucket]

    public init(
        date: Date,
        productiveSeconds: TimeInterval,
        unproductiveSeconds: TimeInterval,
        neutralSeconds: TimeInterval,
        productivityScore: Double?,
        activityTotals: [ActivityTotal],
        timelineBuckets: [TimelineBucket]
    ) {
        self.date = date
        self.productiveSeconds = productiveSeconds
        self.unproductiveSeconds = unproductiveSeconds
        self.neutralSeconds = neutralSeconds
        self.productivityScore = productivityScore
        self.activityTotals = activityTotals
        self.timelineBuckets = timelineBuckets
    }
}

public struct StatisticsService: Sendable {
    private let calendar: Calendar
    private let classifier: ClassificationEngine

    public init(calendar: Calendar, classifier: ClassificationEngine) {
        self.calendar = calendar
        self.classifier = classifier
    }

    public func today(now: Date, intervals: [ActivityInterval], rules: [Rule]) -> DailySummary {
        summarize(date: calendar.startOfDay(for: now), intervals: intervals, rules: rules)
    }

    public func week(endingAt date: Date, intervals: [ActivityInterval], rules: [Rule]) -> [DailySummary] {
        let endingDay = calendar.startOfDay(for: date)
        guard let firstDay = calendar.date(byAdding: .day, value: -6, to: endingDay) else {
            return []
        }

        return (0..<7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: firstDay).map {
                summarize(date: $0, intervals: intervals, rules: rules)
            }
        }
    }

    public func appCategory(for activity: ActivityIdentity, rules: [Rule]) -> ActivityCategory {
        classifier.classifyApp(activity, userRules: rules)
    }

    private func summarize(date: Date, intervals: [ActivityInterval], rules: [Rule]) -> DailySummary {
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: date) else {
            return emptySummary(for: date)
        }
        var productiveSeconds: TimeInterval = 0
        var unproductiveSeconds: TimeInterval = 0
        var neutralSeconds: TimeInterval = 0
        var totalsByIdentity: [ActivityIdentity: (category: ActivityCategory, seconds: TimeInterval)] = [:]

        for interval in intervals {
            guard let seconds = clippedDuration(of: interval, from: date, to: dayEnd) else {
                continue
            }

            let category = classifier.classify(interval.identity, userRules: rules)
            switch category {
            case .productive:
                productiveSeconds += seconds
            case .unproductive:
                unproductiveSeconds += seconds
            case .neutral:
                neutralSeconds += seconds
            }

            let current = totalsByIdentity[interval.identity]?.seconds ?? 0
            totalsByIdentity[interval.identity] = (category, current + seconds)
        }

        let classifiedSeconds = productiveSeconds + unproductiveSeconds
        return DailySummary(
            date: date,
            productiveSeconds: productiveSeconds,
            unproductiveSeconds: unproductiveSeconds,
            neutralSeconds: neutralSeconds,
            productivityScore: classifiedSeconds > 0 ? productiveSeconds / classifiedSeconds * 100 : nil,
            activityTotals: totalsByIdentity
                .map { ActivityTotal(identity: $0.key, category: $0.value.category, seconds: $0.value.seconds) }
                .sorted(by: activityTotalOrder),
            timelineBuckets: timelineBuckets(
                from: date,
                to: dayEnd,
                intervals: intervals,
                rules: rules
            )
        )
    }

    private func timelineBuckets(
        from dayStart: Date,
        to dayEnd: Date,
        intervals: [ActivityInterval],
        rules: [Rule]
    ) -> [TimelineBucket] {
        var result: [TimelineBucket] = []
        var bucketStart = dayStart

        while bucketStart < dayEnd {
            guard let calculatedEnd = calendar.date(byAdding: .hour, value: 1, to: bucketStart) else {
                break
            }
            let bucketEnd = min(calculatedEnd, dayEnd)
            guard bucketEnd > bucketStart else { break }

            var productiveSeconds: TimeInterval = 0
            var unproductiveSeconds: TimeInterval = 0
            var neutralSeconds: TimeInterval = 0

            for interval in intervals {
                guard let seconds = clippedDuration(of: interval, from: bucketStart, to: bucketEnd) else {
                    continue
                }

                switch classifier.classify(interval.identity, userRules: rules) {
                case .productive:
                    productiveSeconds += seconds
                case .unproductive:
                    unproductiveSeconds += seconds
                case .neutral:
                    neutralSeconds += seconds
                }
            }

            result.append(
                TimelineBucket(
                    start: bucketStart,
                    productiveSeconds: productiveSeconds,
                    unproductiveSeconds: unproductiveSeconds,
                    neutralSeconds: neutralSeconds
                )
            )
            bucketStart = bucketEnd
        }

        return result
    }

    private func clippedDuration(
        of interval: ActivityInterval,
        from rangeStart: Date,
        to rangeEnd: Date
    ) -> TimeInterval? {
        let start = max(interval.start, rangeStart)
        let end = min(interval.end, rangeEnd)
        let seconds = end.timeIntervalSince(start)
        return seconds > 0 ? seconds : nil
    }

    private func activityTotalOrder(_ lhs: ActivityTotal, _ rhs: ActivityTotal) -> Bool {
        if lhs.seconds != rhs.seconds {
            return lhs.seconds > rhs.seconds
        }
        if lhs.identity.appName != rhs.identity.appName {
            return lhs.identity.appName < rhs.identity.appName
        }
        if lhs.identity.appBundleID != rhs.identity.appBundleID {
            return lhs.identity.appBundleID < rhs.identity.appBundleID
        }
        return (lhs.identity.domain ?? "") < (rhs.identity.domain ?? "")
    }

    private func emptySummary(for date: Date) -> DailySummary {
        DailySummary(
            date: date,
            productiveSeconds: 0,
            unproductiveSeconds: 0,
            neutralSeconds: 0,
            productivityScore: nil,
            activityTotals: [],
            timelineBuckets: []
        )
    }
}
