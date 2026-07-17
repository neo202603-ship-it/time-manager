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

public actor SQLiteActivityStore: ActivityStoring {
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
