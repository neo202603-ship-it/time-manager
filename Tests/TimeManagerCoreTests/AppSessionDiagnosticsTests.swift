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

    func finishSession(id: UUID, endedAt: Date, reason: AppTerminationReason) throws {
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
