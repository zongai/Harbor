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
        XCTAssertTrue(result.hasPrefix("http://news.example.com/Story"), result)
        XCTAssertTrue(result.contains("id=9"), result)
        XCTAssertFalse(result.contains("#"), result)
    }

    func testEmptyAndPlain() {
        // 空串：实现可能原样返回或经 URLComponents 处理后仍为空
        let empty = AppStore.canonicalLink("")
        XCTAssertTrue(empty.isEmpty, "empty input should stay empty, got \(empty)")
        // 非 URL 文本：不崩溃即可；若可解析则保持可读
        let plain = AppStore.canonicalLink("not-a-url")
        XCTAssertFalse(plain.isEmpty)
        XCTAssertTrue(plain.contains("not-a-url") || plain == "not-a-url", plain)
    }
}
