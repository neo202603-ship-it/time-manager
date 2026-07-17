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
}
