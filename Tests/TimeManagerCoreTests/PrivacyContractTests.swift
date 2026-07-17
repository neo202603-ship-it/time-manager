import XCTest
@testable import TimeManagerCore

final class PrivacyContractTests: XCTestCase {
    func testPersistedIdentityContainsDomainButNoURLFields() {
        let labels = Mirror(
            reflecting: ActivityIdentity(appBundleID: "a", appName: "b", domain: "youtube.com")
        ).children.compactMap(\.label)

        XCTAssertEqual(Set(labels), Set(["appBundleID", "appName", "domain"]))
        XCTAssertFalse(labels.contains("url"))
        XCTAssertFalse(labels.contains("title"))
    }

    func testTerminationDiagnosticJSONLContainsOnlyApprovedFieldsAndNoActivityDetails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("session-termination.jsonl")
        let writer = JSONLSessionDiagnosticLogWriter(fileURL: fileURL)
        let session = AppSessionRecord(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 10),
            endedAt: Date(timeIntervalSince1970: 20),
            terminationReason: .abnormalInferred,
            appVersion: "1.0",
            buildVersion: "42",
            diagnosticAcknowledged: true
        )

        try await writer.synchronize(records: [session])

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        let line = try XCTUnwrap(contents.split(separator: "\n").first)
        let decoded = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        let allowedKeys: Set<String> = [
            "id", "startedAt", "endedAt", "terminationReason",
            "appVersion", "buildVersion"
        ]

        XCTAssertEqual(Set(decoded.keys), allowedKeys)
        XCTAssertFalse(contents.contains("diagnosticAcknowledged"))
        for sensitiveValue in ["Safari", "github.com", "/Users/example", "typed text"] {
            XCTAssertFalse(contents.contains(sensitiveValue))
        }
    }
}
