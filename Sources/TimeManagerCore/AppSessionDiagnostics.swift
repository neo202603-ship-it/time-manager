import Foundation

public enum AppTerminationReason: String, Codable, CaseIterable, Sendable {
    case userQuit
    case systemTermination
    case persistenceDelayed
    case abnormalInferred
}

public struct AppSessionRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public let endedAt: Date?
    public let terminationReason: AppTerminationReason?
    public let appVersion: String
    public let buildVersion: String
    public let diagnosticAcknowledged: Bool

    public init(
        id: UUID,
        startedAt: Date,
        endedAt: Date?,
        terminationReason: AppTerminationReason?,
        appVersion: String,
        buildVersion: String,
        diagnosticAcknowledged: Bool
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.terminationReason = terminationReason
        self.appVersion = appVersion
        self.buildVersion = buildVersion
        self.diagnosticAcknowledged = diagnosticAcknowledged
    }
}

public struct AppSessionStartResult: Equatable, Sendable {
    public let current: AppSessionRecord
    public let recovered: AppSessionRecord?

    public init(current: AppSessionRecord, recovered: AppSessionRecord?) {
        self.current = current
        self.recovered = recovered
    }
}

public struct AppSessionRetentionPolicy: Equatable, Sendable {
    public let maxAge: TimeInterval
    public let maxCount: Int
    public static let standard = Self(maxAge: 30 * 86_400, maxCount: 100)

    public init(maxAge: TimeInterval, maxCount: Int) {
        self.maxAge = maxAge
        self.maxCount = maxCount
    }
}

public protocol AppSessionStoring: Sendable {
    func startSession(
        id: UUID,
        startedAt: Date,
        appVersion: String,
        buildVersion: String,
        policy: AppSessionRetentionPolicy
    ) async throws -> AppSessionStartResult
    func finishSession(
        id: UUID,
        endedAt: Date,
        reason: AppTerminationReason,
        policy: AppSessionRetentionPolicy
    ) async throws
    func sessions() async throws -> [AppSessionRecord]
    func acknowledgeSession(id: UUID) async throws
    func deleteCompletedSessions() async throws
}

public protocol SessionDiagnosticLogWriting: Sendable {
    func synchronize(records: [AppSessionRecord]) async throws
}

public struct AppSessionSnapshot: Equatable, Sendable {
    public let records: [AppSessionRecord]
    public let warning: AppSessionRecord?
    public let logWriteFailed: Bool
    public let persistenceRestricted: Bool

    public init(
        records: [AppSessionRecord],
        warning: AppSessionRecord?,
        logWriteFailed: Bool,
        persistenceRestricted: Bool
    ) {
        self.records = records
        self.warning = warning
        self.logWriteFailed = logWriteFailed
        self.persistenceRestricted = persistenceRestricted
    }
}

public actor JSONLSessionDiagnosticLogWriter: SessionDiagnosticLogWriting {
    private struct LogRecord: Encodable {
        let id: UUID
        let startedAt: Date
        let endedAt: Date
        let terminationReason: AppTerminationReason
        let appVersion: String
        let buildVersion: String
    }

    private let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public func synchronize(records: [AppSessionRecord]) throws {
        let completed = records.compactMap { record -> LogRecord? in
            guard let endedAt = record.endedAt, let terminationReason = record.terminationReason else {
                return nil
            }
            return LogRecord(
                id: record.id,
                startedAt: record.startedAt,
                endedAt: endedAt,
                terminationReason: terminationReason,
                appVersion: record.appVersion,
                buildVersion: record.buildVersion
            )
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let lines = try completed.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        let data = Data((lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n").utf8)
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let temporaryURL = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        defer { try? fileManager.removeItem(at: temporaryURL) }
        try data.write(to: temporaryURL, options: .atomic)
        if fileManager.fileExists(atPath: fileURL.path) {
            _ = try fileManager.replaceItemAt(fileURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: fileURL)
        }
    }
}

public actor AppSessionLifecycle {
    private let store: any AppSessionStoring
    private let logWriter: any SessionDiagnosticLogWriting
    private let appVersion: String
    private let buildVersion: String
    private let retentionPolicy: AppSessionRetentionPolicy
    private var currentSessionID: UUID?
    private var warningID: UUID?
    private var finishAttempted = false

    public init(
        store: any AppSessionStoring,
        logWriter: any SessionDiagnosticLogWriting,
        appVersion: String,
        buildVersion: String,
        retentionPolicy: AppSessionRetentionPolicy = .standard
    ) {
        self.store = store
        self.logWriter = logWriter
        self.appVersion = appVersion
        self.buildVersion = buildVersion
        self.retentionPolicy = retentionPolicy
    }

    public func start(id: UUID = UUID(), at: Date = Date()) async -> AppSessionSnapshot {
        do {
            let result = try await store.startSession(
                id: id,
                startedAt: at,
                appVersion: appVersion,
                buildVersion: buildVersion,
                policy: retentionPolicy
            )
            currentSessionID = result.current.id
            warningID = result.recovered?.diagnosticAcknowledged == false ? result.recovered?.id : nil
            finishAttempted = false
            return await refresh()
        } catch {
            return restrictedSnapshot
        }
    }

    public func finish(
        reason: AppTerminationReason,
        at: Date = Date()
    ) async -> AppSessionSnapshot {
        guard !finishAttempted, let currentSessionID else {
            return await refresh()
        }
        finishAttempted = true
        do {
            try await store.finishSession(
                id: currentSessionID,
                endedAt: at,
                reason: reason,
                policy: retentionPolicy
            )
            return await refresh()
        } catch {
            return restrictedSnapshot
        }
    }

    public func acknowledgeWarning() async -> AppSessionSnapshot {
        guard let warningID else { return await refresh() }
        do {
            try await store.acknowledgeSession(id: warningID)
            self.warningID = nil
            return await refresh()
        } catch {
            return restrictedSnapshot
        }
    }

    public func deleteCompletedSessions() async -> AppSessionSnapshot {
        do {
            try await store.deleteCompletedSessions()
            warningID = nil
            return await refresh()
        } catch {
            return restrictedSnapshot
        }
    }

    private func refresh() async -> AppSessionSnapshot {
        do {
            let records = try await store.sessions()
            let warning = warningID.flatMap { id in
                records.first { $0.id == id && !$0.diagnosticAcknowledged }
            }
            do {
                try await logWriter.synchronize(records: records.filter { $0.endedAt != nil })
                return AppSessionSnapshot(
                    records: records,
                    warning: warning,
                    logWriteFailed: false,
                    persistenceRestricted: false
                )
            } catch {
                return AppSessionSnapshot(
                    records: records,
                    warning: warning,
                    logWriteFailed: true,
                    persistenceRestricted: false
                )
            }
        } catch {
            return restrictedSnapshot
        }
    }

    private var restrictedSnapshot: AppSessionSnapshot {
        AppSessionSnapshot(
            records: [],
            warning: nil,
            logWriteFailed: false,
            persistenceRestricted: true
        )
    }
}
