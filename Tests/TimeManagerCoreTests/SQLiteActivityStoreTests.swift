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

    func testStartingSessionRecoversOpenPredecessorAndCreatesCurrentSession() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let policy = AppSessionRetentionPolicy(maxAge: 30 * 86_400, maxCount: 100)

        _ = try await store.startSession(
            id: firstID, startedAt: Date(timeIntervalSince1970: 100),
            appVersion: "1.0", buildVersion: "1", policy: policy
        )
        let result = try await store.startSession(
            id: secondID, startedAt: Date(timeIntervalSince1970: 200),
            appVersion: "1.0", buildVersion: "2", policy: policy
        )

        XCTAssertEqual(result.recovered?.id, firstID)
        XCTAssertEqual(result.recovered?.endedAt, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(result.recovered?.terminationReason, .abnormalInferred)
        XCTAssertEqual(result.current.id, secondID)
        XCTAssertNil(result.current.endedAt)
    }

    func testFinishedSessionIsNotRecoveredAndCanBeAcknowledged() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let id = UUID()
        let policy = AppSessionRetentionPolicy(maxAge: 30 * 86_400, maxCount: 100)
        _ = try await store.startSession(
            id: id, startedAt: Date(timeIntervalSince1970: 100),
            appVersion: "1.0", buildVersion: "1", policy: policy
        )
        try await store.finishSession(
            id: id, endedAt: Date(timeIntervalSince1970: 110), reason: .userQuit, policy: policy
        )
        try await store.acknowledgeSession(id: id)

        let saved = try await store.sessions()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].terminationReason, .userQuit)
        XCTAssertTrue(saved[0].diagnosticAcknowledged)
    }

    func testStartingSessionPrunesOnlyCompletedSessionsOlderThanMaximumAge() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let seedPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 1_000)
        let ageOnlyPolicy = AppSessionRetentionPolicy(maxAge: 30 * 86_400, maxCount: 1_000)
        let day: TimeInterval = 86_400
        let expiredID = UUID(uuidString: "00000000-0000-0000-0001-000000000001")!
        let eligibleID = UUID(uuidString: "00000000-0000-0000-0001-000000000002")!
        let staleOpenID = UUID(uuidString: "00000000-0000-0000-0001-000000000003")!
        let currentID = UUID(uuidString: "00000000-0000-0000-0001-000000000004")!

        _ = try await store.startSession(
            id: expiredID, startedAt: Date(timeIntervalSince1970: 0),
            appVersion: "1.0", buildVersion: "1", policy: seedPolicy
        )
        try await store.finishSession(
            id: expiredID, endedAt: Date(timeIntervalSince1970: 1),
            reason: .systemTermination, policy: seedPolicy
        )
        _ = try await store.startSession(
            id: eligibleID, startedAt: Date(timeIntervalSince1970: 2 * day),
            appVersion: "1.0", buildVersion: "2", policy: seedPolicy
        )
        try await store.finishSession(
            id: eligibleID, endedAt: Date(timeIntervalSince1970: 2 * day + 1),
            reason: .systemTermination, policy: seedPolicy
        )
        _ = try await store.startSession(
            id: staleOpenID, startedAt: Date(timeIntervalSince1970: 31 * day),
            appVersion: "1.0", buildVersion: "3", policy: seedPolicy
        )
        _ = try await store.startSession(
            id: currentID, startedAt: Date(timeIntervalSince1970: 31 * day + 1),
            appVersion: "1.0", buildVersion: "4", policy: ageOnlyPolicy
        )

        let saved = try await store.sessions()
        XCTAssertFalse(saved.contains { $0.id == expiredID })
        XCTAssertEqual(Set(saved.map(\.id)), [eligibleID, staleOpenID, currentID])
        XCTAssertEqual(saved.filter { $0.endedAt == nil }.map(\.id), [currentID])
    }

    func testLongRunningSessionCompletedNowIsRetainedByCompletionTime() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let day: TimeInterval = 86_400
        let id = UUID()
        let policy = AppSessionRetentionPolicy(maxAge: 30 * day, maxCount: 100)
        _ = try await store.startSession(
            id: id,
            startedAt: Date(timeIntervalSince1970: 0),
            appVersion: "1.0",
            buildVersion: "1",
            policy: policy
        )

        try await store.finishSession(
            id: id,
            endedAt: Date(timeIntervalSince1970: 40 * day),
            reason: .systemTermination,
            policy: policy
        )

        let saved = try await store.sessions()
        XCTAssertEqual(saved.map(\.id), [id])
        XCTAssertEqual(saved.first?.endedAt, Date(timeIntervalSince1970: 40 * day))
    }

    func testLongRunningSessionRecoveredNowIsRetainedByDetectionTime() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let day: TimeInterval = 86_400
        let staleID = UUID()
        let currentID = UUID()
        let policy = AppSessionRetentionPolicy(maxAge: 30 * day, maxCount: 100)
        _ = try await store.startSession(
            id: staleID,
            startedAt: Date(timeIntervalSince1970: 0),
            appVersion: "1.0",
            buildVersion: "1",
            policy: policy
        )

        let result = try await store.startSession(
            id: currentID,
            startedAt: Date(timeIntervalSince1970: 40 * day),
            appVersion: "1.0",
            buildVersion: "2",
            policy: policy
        )

        let saved = try await store.sessions()
        XCTAssertEqual(result.recovered?.id, staleID)
        XCTAssertEqual(Set(saved.map(\.id)), [staleID, currentID])
    }

    func testPruneSessionsReturnsPostPruneSnapshotAndPreservesActiveSession() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let day: TimeInterval = 86_400
        let seedPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 1_000)
        let prunePolicy = AppSessionRetentionPolicy(maxAge: 30 * day, maxCount: 100)
        let agedID = UUID()
        let activeID = UUID()
        _ = try await store.startSession(
            id: agedID,
            startedAt: Date(timeIntervalSince1970: 0),
            appVersion: "1.0",
            buildVersion: "1",
            policy: seedPolicy
        )
        try await store.finishSession(
            id: agedID,
            endedAt: Date(timeIntervalSince1970: day),
            reason: .userQuit,
            policy: seedPolicy
        )
        _ = try await store.startSession(
            id: activeID,
            startedAt: Date(timeIntervalSince1970: 2 * day),
            appVersion: "1.0",
            buildVersion: "2",
            policy: seedPolicy
        )

        let snapshot = try await store.pruneSessions(
            referenceDate: Date(timeIntervalSince1970: 40 * day),
            policy: prunePolicy
        )

        let persisted = try await store.sessions()
        XCTAssertEqual(snapshot.map(\.id), [activeID])
        XCTAssertEqual(persisted.map(\.id), [activeID])
    }

    func testStartingSessionCapsCompletedSessionsAtMaximumCountWithoutAgePruning() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let seedPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 1_000)
        let countOnlyPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 100)
        var completedIDs: [UUID] = []

        for index in 0..<100 {
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", index))!
            let startedAt = Date(timeIntervalSince1970: TimeInterval(index))
            _ = try await store.startSession(
                id: id, startedAt: startedAt,
                appVersion: "1.0", buildVersion: "1", policy: seedPolicy
            )
            try await store.finishSession(
                id: id, endedAt: startedAt.addingTimeInterval(1),
                reason: .systemTermination, policy: seedPolicy
            )
            completedIDs.append(id)
        }

        let staleOpenID = UUID(uuidString: "00000000-0000-0000-0002-000000000001")!
        let currentID = UUID(uuidString: "00000000-0000-0000-0002-000000000002")!
        _ = try await store.startSession(
            id: staleOpenID, startedAt: Date(timeIntervalSince1970: 100),
            appVersion: "1.0", buildVersion: "2", policy: seedPolicy
        )
        _ = try await store.startSession(
            id: currentID, startedAt: Date(timeIntervalSince1970: 101),
            appVersion: "1.0", buildVersion: "3", policy: countOnlyPolicy
        )

        let saved = try await store.sessions()
        let completed = saved.filter { $0.endedAt != nil }
        XCTAssertEqual(saved.filter { $0.endedAt == nil }.map(\.id), [currentID])
        XCTAssertEqual(completed.count, 100)
        XCTAssertEqual(Set(completed.map(\.id)), Set(completedIDs.suffix(99) + [staleOpenID]))
        XCTAssertFalse(saved.contains { $0.id == completedIDs[0] })
    }

    func testDeleteCompletedSessionsPreservesActiveSession() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let completedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let activeID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let policy = AppSessionRetentionPolicy(maxAge: 30 * 86_400, maxCount: 100)

        _ = try await store.startSession(
            id: completedID, startedAt: Date(timeIntervalSince1970: 100),
            appVersion: "1.0", buildVersion: "1", policy: policy
        )
        try await store.finishSession(
            id: completedID, endedAt: Date(timeIntervalSince1970: 110),
            reason: .userQuit, policy: policy
        )
        _ = try await store.startSession(
            id: activeID, startedAt: Date(timeIntervalSince1970: 200),
            appVersion: "1.0", buildVersion: "2", policy: policy
        )

        try await store.deleteCompletedSessions()

        let saved = try await store.sessions()
        XCTAssertEqual(saved.map(\.id), [activeID])
        XCTAssertNil(saved[0].endedAt)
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
