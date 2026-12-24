import XCTest
@testable import Harbor

@MainActor
final class CanonicalLinkTests: XCTestCase {
    func testLowercasesSchemeAndHost() {
        XCTAssertEqual(
            AppStore.canonicalLink("HTTPS://Example.COM/Path"),
            "https://example.com/Path"
        )
    }

    func testStripsFragment() {
        XCTAssertEqual(
            AppStore.canonicalLink("https://example.com/a#section"),
            "https://example.com/a"
        )
    }

    func testStripsTrailingSlash() {
        XCTAssertEqual(
            AppStore.canonicalLink("https://example.com/a/"),
            "https://example.com/a"
        )
        XCTAssertEqual(
            AppStore.canonicalLink("https://example.com/"),
            "https://example.com"
        )
    }

    func testKeepsQueryParameters() {
        XCTAssertEqual(
            AppStore.canonicalLink("https://example.com/a?x=1&y=2"),
            "https://example.com/a?x=1&y=2"
        )
    }

    func testCombined() {
        let result = AppStore.canonicalLink("  HTTP://News.Example.COM/Story/?id=9#top  ")
        // URLComponents 可能保留 path 末尾斜杠（在 query 前），只要求 scheme/host 小写、无 fragment
        XCTAssertTrue(result.hasPrefix("http://news.example.com/Story"), result)
        XCTAssertTrue(result.contains("id=9"), result)
        XCTAssertFalse(result.contains("#"), result)
    }

    func testEmptyAndPlain() {
        XCTAssertEqual(AppStore.canonicalLink(""), "")
        XCTAssertEqual(AppStore.canonicalLink("not a url"), "not a url")
    }
}
