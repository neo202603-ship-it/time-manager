import XCTest
@testable import TimeManagerCore

final class ProductMetadataTests: XCTestCase {
    func testFixedProductContract() {
        XCTAssertEqual(ProductMetadata.bundleIdentifier, "com.neo.timemanager")
        XCTAssertEqual(ProductMetadata.minimumMacOS, "14.0")
        XCTAssertEqual(ProductMetadata.pollInterval, .seconds(5))
    }
}
