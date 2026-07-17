import XCTest
@testable import TimeManagerCore

final class DomainSanitizerTests: XCTestCase {
    func testReturnsOnlyNormalizedHost() {
        XCTAssertEqual(
            DomainSanitizer.domain(from: "https://www.YouTube.com/watch?v=secret"),
            "youtube.com"
        )
        XCTAssertEqual(
            DomainSanitizer.domain(from: "https://github.com/openai/private?q=token"),
            "github.com"
        )
        XCTAssertEqual(
            DomainSanitizer.domain(from: "https://m.youtube.com/watch?v=secret"),
            "youtube.com"
        )
        XCTAssertEqual(
            DomainSanitizer.domain(from: "https://news.bbc.co.uk/story"),
            "bbc.co.uk"
        )
    }

    func testRecognizesKnownTwoLabelSuffixes() {
        XCTAssertEqual(DomainSanitizer.domain(from: "https://shop.example.com.au/cart"), "example.com.au")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://docs.example.co.jp/private"), "example.co.jp")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://m.example.co.kr/account"), "example.co.kr")
    }

    func testPreservesIPAddressesAndSingleLabelLocalHosts() {
        XCTAssertEqual(DomainSanitizer.domain(from: "http://192.168.0.1/private"), "192.168.0.1")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://[2001:db8::1]/private"), "2001:db8::1")
        XCTAssertEqual(DomainSanitizer.domain(from: "http://localhost/private"), "localhost")
        XCTAssertEqual(DomainSanitizer.domain(from: "http://intranet/private"), "intranet")
    }

    func testRejectsNonHTTPAndInvalidValues() {
        XCTAssertNil(DomainSanitizer.domain(from: "file:///Users/neo/private.txt"))
        XCTAssertNil(DomainSanitizer.domain(from: "not a url"))
    }

    func testUnknownMultiLabelPublicSuffixRetainsFullNormalizedHost() {
        XCTAssertEqual(DomainSanitizer.domain(from: "https://shop.one.com.br/private"), "shop.one.com.br")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://shop.two.com.br/private"), "shop.two.com.br")
    }
}
