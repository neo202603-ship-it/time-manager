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
    func finishSession(id: UUID, endedAt: Date, reason: AppTerminationReason) async throws
    func sessions() async throws -> [AppSessionRecord]
    func acknowledgeSession(id: UUID) async throws
    func deleteCompletedSessions() async throws
}
