import CSQLite
import Foundation

public struct ActivityStoreError: Error, Equatable, CustomStringConvertible, Sendable {
    public let code: Int32
    public let operation: String

    public var description: String {
        "SQLite error \(code) during \(operation)"
    }

    init(code: Int32, operation: String) {
        self.code = code
        self.operation = operation
    }
}

public actor SQLiteActivityStore: ActivityStoring, AppSessionStoring {
    private static let schema = """
    BEGIN;
    CREATE TABLE IF NOT EXISTS activity_intervals (
      id TEXT PRIMARY KEY,
      app_bundle_id TEXT NOT NULL,
      app_name TEXT NOT NULL,
      domain TEXT,
      started_at REAL NOT NULL,
      ended_at REAL NOT NULL,
      CHECK (ended_at >= started_at)
    );
    CREATE INDEX IF NOT EXISTS activity_time_idx ON activity_intervals(started_at, ended_at);
    CREATE TABLE IF NOT EXISTS classification_rules (
      scope TEXT NOT NULL,
      value TEXT NOT NULL,
      category TEXT NOT NULL,
      source TEXT NOT NULL,
      PRIMARY KEY(scope, value)
    );
    CREATE TABLE IF NOT EXISTS app_sessions (
      id TEXT PRIMARY KEY,
      started_at REAL NOT NULL,
      ended_at REAL,
      termination_reason TEXT,
      app_version TEXT NOT NULL,
      build_version TEXT NOT NULL,
      diagnostic_acknowledged INTEGER NOT NULL DEFAULT 0,
      CHECK ((ended_at IS NULL AND termination_reason IS NULL)
          OR (ended_at IS NOT NULL AND termination_reason IS NOT NULL))
    );
    CREATE INDEX IF NOT EXISTS app_sessions_started_idx
      ON app_sessions(started_at DESC, id ASC);
    COMMIT;
    """

    nonisolated(unsafe) private let database: OpaquePointer

    public init(path: String) throws {
        var openedDatabase: OpaquePointer?
        let openCode = sqlite3_open_v2(
            path,
            &openedDatabase,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard openCode == SQLITE_OK, let openedDatabase else {
            if let openedDatabase {
                sqlite3_close(openedDatabase)
            }
            throw ActivityStoreError(code: openCode, operation: "open database")
        }

        var errorMessage: UnsafeMutablePointer<CChar>?
        let schemaCode = sqlite3_exec(openedDatabase, Self.schema, nil, nil, &errorMessage)
        if let errorMessage {
            sqlite3_free(errorMessage)
        }
        guard schemaCode == SQLITE_OK else {
            sqlite3_close(openedDatabase)
            throw ActivityStoreError(code: schemaCode, operation: "create schema")
        }
        database = openedDatabase
    }

    deinit {
        sqlite3_close(database)
    }

    public func insert(_ interval: ActivityInterval) throws {
        guard interval.duration > 0 else { return }

        try withStatement(
            """
            INSERT INTO activity_intervals
              (id, app_bundle_id, app_name, domain, started_at, ended_at)
            VALUES (?, ?, ?, ?, ?, ?);
            """,
            operation: "insert activity"
        ) { statement in
            try bind(interval.id.uuidString, at: 1, to: statement, operation: "bind activity id")
            try bind(interval.identity.appBundleID, at: 2, to: statement, operation: "bind bundle id")
            try bind(interval.identity.appName, at: 3, to: statement, operation: "bind app name")
            if let domain = interval.identity.domain {
                try bind(domain, at: 4, to: statement, operation: "bind domain")
            } else {
                try check(sqlite3_bind_null(statement, 4), operation: "bind domain")
            }
            try check(
                sqlite3_bind_double(statement, 5, interval.start.timeIntervalSince1970),
                operation: "bind start time"
            )
            try check(
                sqlite3_bind_double(statement, 6, interval.end.timeIntervalSince1970),
                operation: "bind end time"
            )
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "insert activity")
        }
    }

    public func intervals(from: Date, to: Date) throws -> [ActivityInterval] {
        try withStatement(
            """
            SELECT id, app_bundle_id, app_name, domain, started_at, ended_at
            FROM activity_intervals
            WHERE started_at < ? AND ended_at > ?
            ORDER BY started_at ASC, id ASC;
            """,
            operation: "query activities"
        ) { statement in
            try check(
                sqlite3_bind_double(statement, 1, to.timeIntervalSince1970),
                operation: "bind query end"
            )
            try check(
                sqlite3_bind_double(statement, 2, from.timeIntervalSince1970),
                operation: "bind query start"
            )

            var result: [ActivityInterval] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return result }
                try check(code, expected: SQLITE_ROW, operation: "query activities")

                guard
                    let id = UUID(uuidString: try text(at: 0, from: statement, operation: "decode activity"))
                else {
                    throw ActivityStoreError(code: SQLITE_CORRUPT, operation: "decode activity")
                }
                let identity = ActivityIdentity(
                    appBundleID: try text(at: 1, from: statement, operation: "decode activity"),
                    appName: try text(at: 2, from: statement, operation: "decode activity"),
                    domain: optionalText(at: 3, from: statement)
                )
                result.append(
                    ActivityInterval(
                        id: id,
                        identity: identity,
                        start: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                        end: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
                    )
                )
            }
        }
    }

    public func rules() throws -> [Rule] {
        try withStatement(
            """
            SELECT scope, value, category, source
            FROM classification_rules
            ORDER BY scope ASC, value ASC;
            """,
            operation: "query rules"
        ) { statement in
            var result: [Rule] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return result }
                try check(code, expected: SQLITE_ROW, operation: "query rules")

                guard
                    let scope = RuleScope(rawValue: try text(at: 0, from: statement, operation: "decode rule")),
                    let category = ActivityCategory(rawValue: try text(at: 2, from: statement, operation: "decode rule")),
                    let source = RuleSource(rawValue: try text(at: 3, from: statement, operation: "decode rule"))
                else {
                    throw ActivityStoreError(code: SQLITE_CORRUPT, operation: "decode rule")
                }
                result.append(
                    Rule(
                        scope: scope,
                        value: try text(at: 1, from: statement, operation: "decode rule"),
                        category: category,
                        source: source
                    )
                )
            }
        }
    }

    public func upsert(_ rule: Rule) throws {
        try withStatement(
            """
            INSERT INTO classification_rules (scope, value, category, source)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(scope, value) DO UPDATE SET
              category = excluded.category,
              source = excluded.source;
            """,
            operation: "upsert rule"
        ) { statement in
            try bind(rule.scope.rawValue, at: 1, to: statement, operation: "bind rule scope")
            try bind(rule.value, at: 2, to: statement, operation: "bind rule value")
            try bind(rule.category.rawValue, at: 3, to: statement, operation: "bind rule category")
            try bind(rule.source.rawValue, at: 4, to: statement, operation: "bind rule source")
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "upsert rule")
        }
    }

    public func deleteRule(scope: RuleScope, value: String) throws {
        try withStatement(
            "DELETE FROM classification_rules WHERE scope = ? AND value = ?;",
            operation: "delete rule"
        ) { statement in
            try bind(scope.rawValue, at: 1, to: statement, operation: "bind rule scope")
            try bind(value, at: 2, to: statement, operation: "bind rule value")
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "delete rule")
        }
    }

    public func deleteAllActivity() throws {
        try withStatement("DELETE FROM activity_intervals;", operation: "delete activities") { statement in
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "delete activities")
        }
    }

    public func startSession(
        id: UUID,
        startedAt: Date,
        appVersion: String,
        buildVersion: String,
        policy: AppSessionRetentionPolicy
    ) throws -> AppSessionStartResult {
        try execute("BEGIN IMMEDIATE;", operation: "begin session transaction")
        do {
            let openPredecessor = try newestOpenSession()
            try withStatement(
                """
                UPDATE app_sessions
                SET ended_at = ?, termination_reason = ?
                WHERE ended_at IS NULL;
                """,
                operation: "recover open sessions"
            ) { statement in
                try check(
                    sqlite3_bind_double(statement, 1, startedAt.timeIntervalSince1970),
                    operation: "bind recovered end time"
                )
                try bind(
                    AppTerminationReason.abnormalInferred.rawValue,
                    at: 2,
                    to: statement,
                    operation: "bind recovered reason"
                )
                try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "recover open sessions")
            }

            try withStatement(
                """
                INSERT INTO app_sessions
                  (id, started_at, app_version, build_version)
                VALUES (?, ?, ?, ?);
                """,
                operation: "insert session"
            ) { statement in
                try bind(id.uuidString, at: 1, to: statement, operation: "bind session id")
                try check(
                    sqlite3_bind_double(statement, 2, startedAt.timeIntervalSince1970),
                    operation: "bind session start time"
                )
                try bind(appVersion, at: 3, to: statement, operation: "bind app version")
                try bind(buildVersion, at: 4, to: statement, operation: "bind build version")
                try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "insert session")
            }

            try pruneCompletedSessions(referenceDate: startedAt, policy: policy)

            try execute("COMMIT;", operation: "commit session transaction")

            let current = AppSessionRecord(
                id: id,
                startedAt: startedAt,
                endedAt: nil,
                terminationReason: nil,
                appVersion: appVersion,
                buildVersion: buildVersion,
                diagnosticAcknowledged: false
            )
            let recovered = openPredecessor.map {
                AppSessionRecord(
                    id: $0.id,
                    startedAt: $0.startedAt,
                    endedAt: startedAt,
                    terminationReason: .abnormalInferred,
                    appVersion: $0.appVersion,
                    buildVersion: $0.buildVersion,
                    diagnosticAcknowledged: $0.diagnosticAcknowledged
                )
            }
            return AppSessionStartResult(current: current, recovered: recovered)
        } catch {
            try? execute("ROLLBACK;", operation: "rollback session transaction")
            throw error
        }
    }

    public func finishSession(
        id: UUID,
        endedAt: Date,
        reason: AppTerminationReason,
        policy: AppSessionRetentionPolicy
    ) throws {
        try execute("BEGIN IMMEDIATE;", operation: "begin finish session transaction")
        do {
            try withStatement(
                """
                UPDATE app_sessions
                SET ended_at = ?, termination_reason = ?
                WHERE id = ? AND ended_at IS NULL;
                """,
                operation: "finish session"
            ) { statement in
                try check(
                    sqlite3_bind_double(statement, 1, endedAt.timeIntervalSince1970),
                    operation: "bind session end time"
                )
                try bind(reason.rawValue, at: 2, to: statement, operation: "bind termination reason")
                try bind(id.uuidString, at: 3, to: statement, operation: "bind session id")
                try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "finish session")
            }
            try pruneCompletedSessions(referenceDate: endedAt, policy: policy)
            try execute("COMMIT;", operation: "commit finish session transaction")
        } catch {
            try? execute("ROLLBACK;", operation: "rollback finish session transaction")
            throw error
        }
    }

    private func pruneCompletedSessions(
        referenceDate: Date,
        policy: AppSessionRetentionPolicy
    ) throws {
        try withStatement(
            "DELETE FROM app_sessions WHERE ended_at IS NOT NULL AND ended_at < ?;",
            operation: "delete aged sessions"
        ) { statement in
            try check(
                sqlite3_bind_double(
                    statement,
                    1,
                    referenceDate.timeIntervalSince1970 - policy.maxAge
                ),
                operation: "bind session age cutoff"
            )
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "delete aged sessions")
        }

        try withStatement(
            """
            DELETE FROM app_sessions
            WHERE ended_at IS NOT NULL
              AND id NOT IN (
                SELECT id FROM app_sessions
                WHERE ended_at IS NOT NULL
                ORDER BY ended_at DESC, id ASC
                LIMIT ?
              );
            """,
            operation: "trim session count"
        ) { statement in
            try check(
                sqlite3_bind_int64(statement, 1, Int64(max(0, policy.maxCount))),
                operation: "bind session count"
            )
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "trim session count")
        }
    }

    public func pruneSessions(
        referenceDate: Date,
        policy: AppSessionRetentionPolicy
    ) throws -> [AppSessionRecord] {
        try execute("BEGIN IMMEDIATE;", operation: "begin prune sessions transaction")
        do {
            try pruneCompletedSessions(referenceDate: referenceDate, policy: policy)
            let snapshot = try sessions()
            try execute("COMMIT;", operation: "commit prune sessions transaction")
            return snapshot
        } catch {
            try? execute("ROLLBACK;", operation: "rollback prune sessions transaction")
            throw error
        }
    }

    public func sessions() throws -> [AppSessionRecord] {
        try withStatement(
            """
            SELECT id, started_at, ended_at, termination_reason,
                   app_version, build_version, diagnostic_acknowledged
            FROM app_sessions
            ORDER BY started_at DESC, id ASC;
            """,
            operation: "query sessions"
        ) { statement in
            var result: [AppSessionRecord] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return result }
                try check(code, expected: SQLITE_ROW, operation: "query sessions")
                result.append(try decodeSession(from: statement))
            }
        }
    }

    public func acknowledgeSession(id: UUID) throws {
        try withStatement(
            "UPDATE app_sessions SET diagnostic_acknowledged = 1 WHERE id = ?;",
            operation: "acknowledge session"
        ) { statement in
            try bind(id.uuidString, at: 1, to: statement, operation: "bind session id")
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "acknowledge session")
        }
    }

    public func deleteCompletedSessions() throws {
        try withStatement(
            "DELETE FROM app_sessions WHERE ended_at IS NOT NULL;",
            operation: "delete completed sessions"
        ) { statement in
            try check(sqlite3_step(statement), expected: SQLITE_DONE, operation: "delete completed sessions")
        }
    }

    private func newestOpenSession() throws -> AppSessionRecord? {
        try withStatement(
            """
            SELECT id, started_at, ended_at, termination_reason,
                   app_version, build_version, diagnostic_acknowledged
            FROM app_sessions
            WHERE ended_at IS NULL
            ORDER BY started_at DESC, id ASC
            LIMIT 1;
            """,
            operation: "query open session"
        ) { statement in
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return nil }
            try check(code, expected: SQLITE_ROW, operation: "query open session")
            return try decodeSession(from: statement)
        }
    }

    private func decodeSession(from statement: OpaquePointer) throws -> AppSessionRecord {
        guard let id = UUID(uuidString: try text(at: 0, from: statement, operation: "decode session")) else {
            throw ActivityStoreError(code: SQLITE_CORRUPT, operation: "decode session")
        }

        let endedAt: Date?
        if sqlite3_column_type(statement, 2) == SQLITE_NULL {
            endedAt = nil
        } else {
            endedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
        }

        let terminationReason: AppTerminationReason?
        if let rawReason = optionalText(at: 3, from: statement) {
            guard let decodedReason = AppTerminationReason(rawValue: rawReason) else {
                throw ActivityStoreError(code: SQLITE_CORRUPT, operation: "decode session")
            }
            terminationReason = decodedReason
        } else {
            terminationReason = nil
        }

        guard (endedAt == nil) == (terminationReason == nil) else {
            throw ActivityStoreError(code: SQLITE_CORRUPT, operation: "decode session")
        }

        return AppSessionRecord(
            id: id,
            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
            endedAt: endedAt,
            terminationReason: terminationReason,
            appVersion: try text(at: 4, from: statement, operation: "decode session"),
            buildVersion: try text(at: 5, from: statement, operation: "decode session"),
            diagnosticAcknowledged: sqlite3_column_int(statement, 6) != 0
        )
    }

    private func execute(_ sql: String, operation: String) throws {
        let code = sqlite3_exec(database, sql, nil, nil, nil)
        try check(code, operation: operation)
    }

    private func withStatement<Result>(
        _ sql: String,
        operation: String,
        body: (OpaquePointer) throws -> Result
    ) throws -> Result {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            if let statement {
                sqlite3_finalize(statement)
            }
            throw ActivityStoreError(code: code, operation: operation)
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    private func bind(
        _ value: String,
        at index: Int32,
        to statement: OpaquePointer,
        operation: String
    ) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        try check(sqlite3_bind_text(statement, index, value, -1, transient), operation: operation)
    }

    private func text(
        at index: Int32,
        from statement: OpaquePointer,
        operation: String
    ) throws -> String {
        guard let rawText = sqlite3_column_text(statement, index) else {
            throw ActivityStoreError(code: SQLITE_CORRUPT, operation: operation)
        }
        return String(cString: rawText)
    }

    private func optionalText(at index: Int32, from statement: OpaquePointer) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let rawText = sqlite3_column_text(statement, index)
        else {
            return nil
        }
        return String(cString: rawText)
    }

    private func check(
        _ code: Int32,
        expected: Int32 = SQLITE_OK,
        operation: String
    ) throws {
        guard code == expected else {
            throw ActivityStoreError(code: code, operation: operation)
        }
    }
}
