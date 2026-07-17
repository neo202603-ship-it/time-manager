import Foundation
import XCTest
@testable import TimeManagerCore

final class SQLiteActivityStoreTests: XCTestCase {
    private let identity = ActivityIdentity(
        appBundleID: "com.openai.codex",
        appName: "Codex",
        domain: nil
    )

    func testRoundTripRuleReplacementAndActivityOnlyDelete() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let interval = makeInterval(index: 1)

        try await store.insert(interval)
        let savedIntervals = try await store.intervals(from: .distantPast, to: .distantFuture)
        XCTAssertEqual(savedIntervals, [interval])

        try await store.upsert(
            .init(scope: .app, value: identity.appBundleID, category: .productive, source: .user)
        )
        try await store.upsert(
            .init(scope: .app, value: identity.appBundleID, category: .neutral, source: .user)
        )
        let savedCategories = try await store.rules().map(\.category)
        XCTAssertEqual(savedCategories, [.neutral])

        try await store.deleteAllActivity()
        let remainingIntervals = try await store.intervals(from: .distantPast, to: .distantFuture)
        let remainingRuleCount = try await store.rules().count
        XCTAssertTrue(remainingIntervals.isEmpty)
        XCTAssertEqual(remainingRuleCount, 1)
    }

    func testZeroDurationIntervalIsIgnored() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let instant = Date(timeIntervalSince1970: 10)

        try await store.insert(
            ActivityInterval(identity: identity, start: instant, end: instant)
        )

        let savedIntervals = try await store.intervals(from: .distantPast, to: .distantFuture)
        XCTAssertTrue(savedIntervals.isEmpty)
    }

    func testNegativeDurationIntervalIsRejectedWithoutSQLiteDetailsOrPersistence() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let end = Date(timeIntervalSince1970: 10)
        try await store.insert(ActivityInterval(identity: identity, start: end.addingTimeInterval(5), end: end))
        let saved = try await store.intervals(from: .distantPast, to: .distantFuture)
        XCTAssertTrue(saved.isEmpty)
        let diagnostic = ActivityStoreError(code: 1, operation: "insert activity").description
        XCTAssertFalse(diagnostic.contains("/Users/"))
        XCTAssertFalse(diagnostic.contains("https://"))
    }

    func testDeleteRuleRemovesOnlyMatchingScopeAndValue() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        try await store.upsert(.init(scope: .app, value: "shared", category: .productive, source: .user))
        try await store.upsert(.init(scope: .domain, value: "shared", category: .unproductive, source: .user))

        try await store.deleteRule(scope: .app, value: "shared")

        let remaining = try await store.rules()
        XCTAssertEqual(remaining, [.init(scope: .domain, value: "shared", category: .unproductive, source: .user)])
    }

    func testIntervalsUseUUIDAsDeterministicTieBreakerForEqualStartTimes() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let start = Date(timeIntervalSince1970: 10)
        let laterID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let earlierID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let later = ActivityInterval(
            id: laterID,
            identity: identity,
            start: start,
            end: start.addingTimeInterval(2)
        )
        let earlier = ActivityInterval(
            id: earlierID,
            identity: identity,
            start: start,
            end: start.addingTimeInterval(1)
        )

        try await store.insert(later)
        try await store.insert(earlier)

        let savedIDs = try await store.intervals(from: .distantPast, to: .distantFuture).map(\.id)
        XCTAssertEqual(savedIDs, [earlierID, laterID])
    }

    func testRetryQueueDropsOldestAtCapacityAndFlushesRemainingFIFO() async throws {
        let store = ControlledActivityStore(failing: true)
        let sleeper = ControlledSleeper()
        let writer = RetryingActivityWriter(store: store, sleep: sleeper.sleep)
        let intervals = (0...100).map(makeInterval(index:))

        for interval in intervals {
            await writer.enqueue(interval)
        }
        await sleeper.waitUntilSleeping()

        let droppedIntervalCount = await writer.droppedIntervalCount
        XCTAssertEqual(droppedIntervalCount, 1)

        await store.setFailing(false)
        await sleeper.resume()
        await eventually {
            await store.insertedIntervals().count == 100
        }

        let insertedIDs = await store.insertedIntervals().map(\.id)
        XCTAssertEqual(insertedIDs, intervals.dropFirst().map(\.id))
    }

    func testRetryWaitsFiveSecondsAndPreservesFIFOAcrossRecovery() async throws {
        let store = ControlledActivityStore(failing: true)
        let sleeper = ControlledSleeper()
        let writer = RetryingActivityWriter(store: store, sleep: sleeper.sleep)
        let first = makeInterval(index: 1)
        let second = makeInterval(index: 2)

        await writer.enqueue(first)
        await writer.enqueue(second)
        await sleeper.waitUntilSleeping()

        let requestedDelays = await sleeper.requestedDelays()
        XCTAssertEqual(requestedDelays, [.seconds(5)])

        await store.setFailing(false)
        await sleeper.resume()
        await eventually {
            await store.insertedIntervals().count == 2
        }

        let insertedIntervals = await store.insertedIntervals()
        XCTAssertEqual(insertedIntervals, [first, second])
    }

    func testEnqueuesDuringInFlightInsertRemainFIFOWithoutFalseDrop() async throws {
        let store = SuspendingFirstInsertStore()
        let writer = RetryingActivityWriter(store: store, sleep: { _ in })
        let intervals = (0...100).map(makeInterval(index:))

        await writer.enqueue(intervals[0])
        await store.waitUntilFirstInsertStarts()
        for interval in intervals.dropFirst() {
            await writer.enqueue(interval)
        }
        await store.resumeFirstInsert()
        await eventually {
            await store.insertedIntervals().count == intervals.count
        }

        let droppedIntervalCount = await writer.droppedIntervalCount
        let insertedIntervals = await store.insertedIntervals()
        XCTAssertEqual(droppedIntervalCount, 0)
        XCTAssertEqual(insertedIntervals, intervals)
    }

    func testCancellingFlushReturnsWhileWriterRetryRemainsBlocked() async {
        let store = ControlledActivityStore(failing: true)
        let sleeper = ControlledSleeper()
        let writer = RetryingActivityWriter(store: store, sleep: sleeper.sleep)
        let completion = AsyncFlag()
        await writer.enqueue(makeInterval(index: 1))
        await sleeper.waitUntilSleeping()

        let flush = Task {
            await writer.flush()
            await completion.set()
        }
        flush.cancel()
        for _ in 0..<1_000 {
            if await completion.value { break }
            await Task.yield()
        }

        let completedWhileBlocked = await completion.value
        XCTAssertTrue(completedWhileBlocked)
        await store.setFailing(false)
        await sleeper.resume()
        await flush.value
    }

    func testPersistentFailurePublishesHealthAndBoundedFlushTimesOut() async {
        let store = ControlledActivityStore(failing: true)
        let sleeper = ControlledSleeper()
        let writer = RetryingActivityWriter(store: store, sleep: sleeper.sleep)
        await writer.enqueue(makeInterval(index: 1))
        await sleeper.waitUntilSleeping()

        let flushed = await writer.flush(timeout: .milliseconds(20))
        let health = await writer.health

        XCTAssertFalse(flushed)
        XCTAssertEqual(health.pendingCount, 1)
        XCTAssertGreaterThanOrEqual(health.retryCount, 1)
        XCTAssertEqual(health.droppedCount, 0)
        await store.setFailing(false)
        await sleeper.resume()
    }

    private func makeInterval(index: Int) -> ActivityInterval {
        ActivityInterval(
            id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!,
            identity: identity,
            start: Date(timeIntervalSince1970: TimeInterval(index * 10)),
            end: Date(timeIntervalSince1970: TimeInterval(index * 10 + 5))
        )
    }

    private func eventually(
        attempts: Int = 1_000,
        condition: @escaping () async -> Bool
    ) async {
        for _ in 0..<attempts {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("Condition was not satisfied")
    }
}

private actor ControlledActivityStore: ActivityStoring {
    enum Failure: Error { case requested }

    private var failing: Bool
    private var inserted: [ActivityInterval] = []

    init(failing: Bool) {
        self.failing = failing
    }

    func setFailing(_ failing: Bool) {
        self.failing = failing
    }

    func insertedIntervals() -> [ActivityInterval] {
        inserted
    }

    func insert(_ interval: ActivityInterval) throws {
        guard !failing else { throw Failure.requested }
        inserted.append(interval)
    }

    func intervals(from: Date, to: Date) throws -> [ActivityInterval] { [] }
    func rules() throws -> [Rule] { [] }
    func upsert(_ rule: Rule) throws {}
    func deleteRule(scope: RuleScope, value: String) throws {}
    func deleteAllActivity() throws {}
}

private actor ControlledSleeper {
    private var delays: [Duration] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var sleepWaiters: [CheckedContinuation<Void, Never>] = []

    func sleep(for delay: Duration) async {
        delays.append(delay)
        let waiters = sleepWaiters
        sleepWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilSleeping() async {
        if continuation != nil { return }
        await withCheckedContinuation { sleepWaiters.append($0) }
    }

    func requestedDelays() -> [Duration] {
        delays
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

private actor SuspendingFirstInsertStore: ActivityStoring {
    private var inserted: [ActivityInterval] = []
    private var firstInsertContinuation: CheckedContinuation<Void, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    func insert(_ interval: ActivityInterval) async {
        if inserted.isEmpty, firstInsertContinuation == nil {
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { firstInsertContinuation = $0 }
        }
        inserted.append(interval)
    }

    func waitUntilFirstInsertStarts() async {
        if firstInsertContinuation != nil { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func resumeFirstInsert() {
        firstInsertContinuation?.resume()
        firstInsertContinuation = nil
    }

    func insertedIntervals() -> [ActivityInterval] { inserted }
    func intervals(from: Date, to: Date) throws -> [ActivityInterval] { [] }
    func rules() throws -> [Rule] { [] }
    func upsert(_ rule: Rule) throws {}
    func deleteRule(scope: RuleScope, value: String) throws {}
    func deleteAllActivity() throws {}
}

private actor AsyncFlag {
    private(set) var value = false
    func set() { value = true }
}
