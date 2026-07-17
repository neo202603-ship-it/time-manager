import Foundation
import XCTest
@testable import TimeManagerCore

final class AppSessionDiagnosticsTests: XCTestCase {
    func testStartPublishesRecoveredWarningAndSynchronizesCompletedJSONL() async {
        let recovered = makeSession(
            startedAt: Date(timeIntervalSince1970: 10),
            endedAt: Date(timeIntervalSince1970: 20),
            reason: .abnormalInferred
        )
        let store = SessionMemoryStore(recoveredOnStart: recovered)
        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2"
        )

        let snapshot = await lifecycle.start(id: UUID(), at: Date(timeIntervalSince1970: 20))
        let loggedRecords = await log.lastRecords
        let startCallCount = await store.startCallCount

        XCTAssertEqual(snapshot.warning, recovered)
        XCTAssertEqual(loggedRecords, [recovered])
        XCTAssertEqual(startCallCount, 1)
    }

    func testJSONLContainsExactlyApprovedFieldsAndExcludesActiveSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("session-termination.jsonl")
        let writer = JSONLSessionDiagnosticLogWriter(fileURL: url)
        let completed = makeSession(reason: .userQuit, acknowledged: true)
        let active = makeSession(reason: nil)

        try await writer.synchronize(records: [active, completed])

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertTrue(text.contains(completed.id.uuidString))
        XCTAssertFalse(text.contains(active.id.uuidString))
        let line = try XCTUnwrap(text.split(separator: "\n").first)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertEqual(
            Set(object.keys),
            ["id", "startedAt", "endedAt", "terminationReason", "appVersion", "buildVersion"]
        )
        XCTAssertEqual(object["terminationReason"] as? String, AppTerminationReason.userQuit.rawValue)
    }

    func testJSONLWritesEmptyFileWhenThereAreNoCompletedSessions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("session-termination.jsonl")
        let writer = JSONLSessionDiagnosticLogWriter(fileURL: url)

        try await writer.synchronize(records: [makeSession(reason: nil)])

        XCTAssertEqual(try Data(contentsOf: url), Data())
    }

    #if os(macOS)
    func testJSONLSynchronizationReassertsPrivateDirectoryAndFilePermissions() async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: directory) }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("session-termination.jsonl")
        try Data("old".utf8).write(to: url)
        try fileManager.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory.path)
        try fileManager.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
        let writer = JSONLSessionDiagnosticLogWriter(fileURL: url)

        try await writer.synchronize(records: [makeSession(reason: .userQuit)])

        let directoryMode = try XCTUnwrap(
            fileManager.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        ).intValue & 0o777
        let fileMode = try XCTUnwrap(
            fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        ).intValue & 0o777
        XCTAssertEqual(directoryMode, 0o700)
        XCTAssertEqual(fileMode, 0o600)
    }
    #endif

    func testFinishIsIdempotentAndSynchronizesCompletedSession() async {
        let store = SessionMemoryStore()
        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2"
        )
        let id = UUID()
        _ = await lifecycle.start(id: id, at: Date(timeIntervalSince1970: 10))

        let first = await lifecycle.finish(reason: .userQuit, at: Date(timeIntervalSince1970: 20))
        let second = await lifecycle.finish(reason: .systemTermination, at: Date(timeIntervalSince1970: 30))
        let finishCallCount = await store.finishCallCount
        let loggedRecords = await log.lastRecords

        XCTAssertEqual(finishCallCount, 1)
        XCTAssertEqual(first.records.first?.terminationReason, .userQuit)
        XCTAssertEqual(second.records.first?.terminationReason, .userQuit)
        XCTAssertEqual(loggedRecords, first.records.filter { $0.endedAt != nil })
    }

    func testFinishRequestedDuringDelayedStartIsAppliedAfterStartCompletes() async {
        let store = ControllableSessionStore(delaysStart: true)
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: RecordingSessionLogWriter(),
            appVersion: "1.0",
            buildVersion: "2"
        )
        let id = UUID()
        let start = Task {
            await lifecycle.start(id: id, at: Date(timeIntervalSince1970: 10))
        }
        await store.waitUntilStartIsDelayed()

        let firstFinish = Task {
            await lifecycle.finish(reason: .userQuit, at: Date(timeIntervalSince1970: 20))
        }
        for _ in 0..<10 { await Task.yield() }
        await store.releaseStart()

        _ = await start.value
        let firstSnapshot = await firstFinish.value
        let finishReasons = await store.finishReasons
        XCTAssertEqual(finishReasons, [.userQuit])
        XCTAssertEqual(firstSnapshot.records.first?.terminationReason, .userQuit)
    }

    func testFailedFirstFinishRetainsFirstReasonAndLaterCallRetriesIt() async {
        let store = ControllableSessionStore(finishFailuresRemaining: 1)
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: RecordingSessionLogWriter(),
            appVersion: "1.0",
            buildVersion: "2"
        )
        _ = await lifecycle.start(id: UUID(), at: Date(timeIntervalSince1970: 10))

        let failed = await lifecycle.finish(reason: .userQuit, at: Date(timeIntervalSince1970: 20))
        let retried = await lifecycle.finish(reason: .systemTermination, at: Date(timeIntervalSince1970: 30))

        let finishReasons = await store.finishReasons
        XCTAssertTrue(failed.persistenceRestricted)
        XCTAssertEqual(finishReasons, [.userQuit, .userQuit])
        XCTAssertEqual(retried.records.first?.terminationReason, .userQuit)
        XCTAssertEqual(retried.records.first?.endedAt, Date(timeIntervalSince1970: 20))
    }

    func testFinishPrunesToNewestCompletedLimitBeforeSynchronizingJSONL() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let seedPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 1_000)
        let retentionPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 100)
        let oldestID = UUID(uuidString: "00000000-0000-0000-0001-000000000000")!

        for index in 0..<100 {
            let id = index == 0
                ? oldestID
                : UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", index))!
            let startedAt = Date(timeIntervalSince1970: TimeInterval(index))
            _ = try await store.startSession(
                id: id,
                startedAt: startedAt,
                appVersion: "1.0",
                buildVersion: "1",
                policy: seedPolicy
            )
            try await store.finishSession(
                id: id,
                endedAt: startedAt.addingTimeInterval(0.5),
                reason: .systemTermination,
                policy: seedPolicy
            )
        }

        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2",
            retentionPolicy: retentionPolicy
        )
        let currentID = UUID(uuidString: "00000000-0000-0000-0002-000000000000")!
        _ = await lifecycle.start(id: currentID, at: Date(timeIntervalSince1970: 100))

        let snapshot = await lifecycle.finish(
            reason: .userQuit,
            at: Date(timeIntervalSince1970: 101)
        )
        let loggedRecords = await log.lastRecords

        XCTAssertEqual(snapshot.records.filter { $0.endedAt != nil }.count, 100)
        XCTAssertEqual(loggedRecords.count, 100)
        XCTAssertTrue(loggedRecords.contains { $0.id == currentID })
        XCTAssertFalse(loggedRecords.contains { $0.id == oldestID })
    }

    func testFinishPrunesSessionThatAgesOutAfterStartBeforeSynchronizingJSONL() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let seedPolicy = AppSessionRetentionPolicy(maxAge: .greatestFiniteMagnitude, maxCount: 1_000)
        let day: TimeInterval = 86_400
        let agedID = UUID(uuidString: "00000000-0000-0000-0001-000000000001")!
        _ = try await store.startSession(
            id: agedID,
            startedAt: Date(timeIntervalSince1970: 0),
            appVersion: "1.0",
            buildVersion: "1",
            policy: seedPolicy
        )
        try await store.finishSession(
            id: agedID,
            endedAt: Date(timeIntervalSince1970: 1),
            reason: .systemTermination,
            policy: seedPolicy
        )

        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2",
            retentionPolicy: AppSessionRetentionPolicy(maxAge: 10 * day, maxCount: 100)
        )
        let currentID = UUID(uuidString: "00000000-0000-0000-0002-000000000001")!
        _ = await lifecycle.start(id: currentID, at: Date(timeIntervalSince1970: 10 * day))

        let snapshot = await lifecycle.finish(
            reason: .userQuit,
            at: Date(timeIntervalSince1970: 10 * day + 2)
        )
        let loggedRecords = await log.lastRecords

        XCTAssertEqual(snapshot.records.map(\.id), [currentID])
        XCTAssertEqual(loggedRecords.map(\.id), [currentID])
    }

    func testAcknowledgeWarningUpdatesSQLiteOnlyAndClearsWarning() async {
        let recovered = makeSession(reason: .abnormalInferred)
        let store = SessionMemoryStore(recoveredOnStart: recovered)
        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2"
        )
        _ = await lifecycle.start()

        let snapshot = await lifecycle.acknowledgeWarning()
        let acknowledgedIDs = await store.acknowledgedIDs
        let loggedRecords = await log.lastRecords

        XCTAssertEqual(acknowledgedIDs, [recovered.id])
        XCTAssertNil(snapshot.warning)
        XCTAssertEqual(snapshot.records.first(where: { $0.id == recovered.id })?.diagnosticAcknowledged, true)
        XCTAssertEqual(loggedRecords.first?.diagnosticAcknowledged, true)
    }

    func testDeleteCompletedSessionsPreservesActiveSessionAndClearsJSONLInput() async {
        let completed = makeSession(reason: .userQuit)
        let store = SessionMemoryStore(initialRecords: [completed])
        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2"
        )
        let activeID = UUID()
        _ = await lifecycle.start(id: activeID)

        let snapshot = await lifecycle.deleteCompletedSessions()
        let loggedRecords = await log.lastRecords
        let deleteCallCount = await store.deleteCallCount

        XCTAssertEqual(snapshot.records.map(\.id), [activeID])
        XCTAssertEqual(loggedRecords, [])
        XCTAssertEqual(deleteCallCount, 1)
    }

    func testPruneAtReferenceDateSynchronizesAuthoritativeStoreSnapshot() async {
        let day: TimeInterval = 86_400
        let aged = makeSession(
            startedAt: Date(timeIntervalSince1970: 0),
            endedAt: Date(timeIntervalSince1970: day),
            reason: .systemTermination
        )
        let retained = makeSession(
            startedAt: Date(timeIntervalSince1970: 35 * day),
            endedAt: Date(timeIntervalSince1970: 36 * day),
            reason: .userQuit
        )
        let store = SessionMemoryStore(initialRecords: [aged, retained])
        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2",
            retentionPolicy: AppSessionRetentionPolicy(maxAge: 30 * day, maxCount: 100)
        )

        let snapshot = await lifecycle.prune(at: Date(timeIntervalSince1970: 40 * day))

        let loggedRecords = await log.lastRecords
        XCTAssertEqual(snapshot.records, [retained])
        XCTAssertEqual(loggedRecords, [retained])
    }

    func testSQLiteSuccessAndJSONLFailurePreservesRecordsAndReportsLogFailure() async {
        let completed = makeSession(reason: .userQuit)
        let store = SessionMemoryStore(initialRecords: [completed])
        let log = RecordingSessionLogWriter(shouldFail: true)
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2"
        )

        let snapshot = await lifecycle.start()

        XCTAssertTrue(snapshot.logWriteFailed)
        XCTAssertFalse(snapshot.persistenceRestricted)
        XCTAssertTrue(snapshot.records.contains(completed))
    }

    func testSQLiteFailureReturnsRestrictedEmptySnapshot() async {
        let store = SessionMemoryStore(shouldFail: true)
        let log = RecordingSessionLogWriter()
        let lifecycle = AppSessionLifecycle(
            store: store,
            logWriter: log,
            appVersion: "1.0",
            buildVersion: "2"
        )

        let snapshot = await lifecycle.start()
        let synchronizeCallCount = await log.synchronizeCallCount

        XCTAssertTrue(snapshot.persistenceRestricted)
        XCTAssertFalse(snapshot.logWriteFailed)
        XCTAssertTrue(snapshot.records.isEmpty)
        XCTAssertNil(snapshot.warning)
        XCTAssertEqual(synchronizeCallCount, 0)
    }
}

private func makeSession(
    id: UUID = UUID(),
    startedAt: Date = Date(timeIntervalSince1970: 10),
    endedAt: Date? = Date(timeIntervalSince1970: 20),
    reason: AppTerminationReason?,
    acknowledged: Bool = false
) -> AppSessionRecord {
    AppSessionRecord(
        id: id,
        startedAt: startedAt,
        endedAt: endedAt,
        terminationReason: reason,
        appVersion: "1.0",
        buildVersion: "1",
        diagnosticAcknowledged: acknowledged
    )
}

private enum SessionTestError: Error {
    case expected
}

private actor RecordingSessionLogWriter: SessionDiagnosticLogWriting {
    private(set) var lastRecords: [AppSessionRecord] = []
    private(set) var synchronizeCallCount = 0
    private let shouldFail: Bool

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func synchronize(records: [AppSessionRecord]) throws {
        synchronizeCallCount += 1
        if shouldFail { throw SessionTestError.expected }
        lastRecords = records
    }
}

private actor SessionMemoryStore: AppSessionStoring {
    private var records: [AppSessionRecord]
    private let recoveredOnStart: AppSessionRecord?
    private let shouldFail: Bool
    private(set) var startCallCount = 0
    private(set) var finishCallCount = 0
    private(set) var deleteCallCount = 0
    private(set) var acknowledgedIDs: [UUID] = []

    init(
        initialRecords: [AppSessionRecord] = [],
        recoveredOnStart: AppSessionRecord? = nil,
        shouldFail: Bool = false
    ) {
        self.records = initialRecords
        self.recoveredOnStart = recoveredOnStart
        self.shouldFail = shouldFail
    }

    func startSession(
        id: UUID,
        startedAt: Date,
        appVersion: String,
        buildVersion: String,
        policy: AppSessionRetentionPolicy
    ) throws -> AppSessionStartResult {
        try checkFailure()
        startCallCount += 1
        if let recoveredOnStart {
            records.removeAll { $0.id == recoveredOnStart.id }
            records.append(recoveredOnStart)
        }
        let current = AppSessionRecord(
            id: id,
            startedAt: startedAt,
            endedAt: nil,
            terminationReason: nil,
            appVersion: appVersion,
            buildVersion: buildVersion,
            diagnosticAcknowledged: false
        )
        records.append(current)
        sortRecords()
        return AppSessionStartResult(current: current, recovered: recoveredOnStart)
    }

    func finishSession(
        id: UUID,
        endedAt: Date,
        reason: AppTerminationReason,
        policy: AppSessionRetentionPolicy
    ) throws {
        try checkFailure()
        finishCallCount += 1
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].endedAt == nil else {
            return
        }
        let record = records[index]
        records[index] = AppSessionRecord(
            id: record.id,
            startedAt: record.startedAt,
            endedAt: endedAt,
            terminationReason: reason,
            appVersion: record.appVersion,
            buildVersion: record.buildVersion,
            diagnosticAcknowledged: record.diagnosticAcknowledged
        )
    }

    func sessions() throws -> [AppSessionRecord] {
        try checkFailure()
        return records
    }

    func pruneSessions(
        referenceDate: Date,
        policy: AppSessionRetentionPolicy
    ) throws -> [AppSessionRecord] {
        try checkFailure()
        let cutoff = referenceDate.addingTimeInterval(-policy.maxAge)
        records.removeAll { record in
            guard let endedAt = record.endedAt else { return false }
            return endedAt < cutoff
        }
        let completed = records.filter { $0.endedAt != nil }
            .sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
        let retainedIDs = Set(completed.prefix(max(0, policy.maxCount)).map(\.id))
        records.removeAll { $0.endedAt != nil && !retainedIDs.contains($0.id) }
        sortRecords()
        return records
    }

    func acknowledgeSession(id: UUID) throws {
        try checkFailure()
        acknowledgedIDs.append(id)
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records[index]
        records[index] = AppSessionRecord(
            id: record.id,
            startedAt: record.startedAt,
            endedAt: record.endedAt,
            terminationReason: record.terminationReason,
            appVersion: record.appVersion,
            buildVersion: record.buildVersion,
            diagnosticAcknowledged: true
        )
    }

    func deleteCompletedSessions() throws {
        try checkFailure()
        deleteCallCount += 1
        records.removeAll { $0.endedAt != nil }
    }

    private func checkFailure() throws {
        if shouldFail { throw SessionTestError.expected }
    }

    private func sortRecords() {
        records.sort {
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}

private actor ControllableSessionStore: AppSessionStoring {
    private var records: [AppSessionRecord] = []
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private let delaysStart: Bool
    private var finishFailuresRemaining: Int
    private(set) var finishReasons: [AppTerminationReason] = []

    init(delaysStart: Bool = false, finishFailuresRemaining: Int = 0) {
        self.delaysStart = delaysStart
        self.finishFailuresRemaining = finishFailuresRemaining
    }

    func startSession(
        id: UUID,
        startedAt: Date,
        appVersion: String,
        buildVersion: String,
        policy: AppSessionRetentionPolicy
    ) async -> AppSessionStartResult {
        if delaysStart {
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { startContinuation = $0 }
        }
        let current = AppSessionRecord(
            id: id,
            startedAt: startedAt,
            endedAt: nil,
            terminationReason: nil,
            appVersion: appVersion,
            buildVersion: buildVersion,
            diagnosticAcknowledged: false
        )
        records = [current]
        return AppSessionStartResult(current: current, recovered: nil)
    }

    func waitUntilStartIsDelayed() async {
        if startContinuation != nil { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func releaseStart() {
        startContinuation?.resume()
        startContinuation = nil
    }

    func finishSession(
        id: UUID,
        endedAt: Date,
        reason: AppTerminationReason,
        policy: AppSessionRetentionPolicy
    ) throws {
        finishReasons.append(reason)
        if finishFailuresRemaining > 0 {
            finishFailuresRemaining -= 1
            throw SessionTestError.expected
        }
        guard let record = records.first, record.id == id, record.endedAt == nil else { return }
        records = [AppSessionRecord(
            id: record.id,
            startedAt: record.startedAt,
            endedAt: endedAt,
            terminationReason: reason,
            appVersion: record.appVersion,
            buildVersion: record.buildVersion,
            diagnosticAcknowledged: record.diagnosticAcknowledged
        )]
    }

    func sessions() -> [AppSessionRecord] { records }
    func pruneSessions(
        referenceDate: Date,
        policy: AppSessionRetentionPolicy
    ) -> [AppSessionRecord] { records }
    func acknowledgeSession(id: UUID) {}
    func deleteCompletedSessions() { records.removeAll { $0.endedAt != nil } }
}
