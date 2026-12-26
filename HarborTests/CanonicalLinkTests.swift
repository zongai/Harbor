import XCTest
@testable import Harbor

@MainActor
final class CanonicalLinkTests: XCTestCase {

    /// 大小写归一化：Host 与 Scheme 应统一为小写
    func testCanonicalLinkLowercasesHostAndScheme() {
        let input = "HTTP://Example.COM/Path/To/Article"
        let expected = "http://example.com/Path/To/Article"
        XCTAssertEqual(AppStore.canonicalLink(input), expected)
    }

    /// Fragment 应被剔除
    func testCanonicalLinkStripsFragment() {
        let input = "https://example.com/path/to/article#section-1"
        let expected = "https://example.com/path/to/article"
        XCTAssertEqual(AppStore.canonicalLink(input), expected)
    }

    /// 末尾斜杠应被剔除（两次：URLComponents 重建后再检查一次）
    func testCanonicalLinkStripsTrailingSlash() {
        let input = "https://example.com/path/to/article/"
        let expected = "https://example.com/path/to/article"
        XCTAssertEqual(AppStore.canonicalLink(input), expected)
    }

    /// 查询参数应被保留
    func testCanonicalLinkKeepsQueryParameters() {
        let input = "https://example.com/path?a=1&b=2"
        let expected = "https://example.com/path?a=1&b=2"
        XCTAssertEqual(AppStore.canonicalLink(input), expected)
    }

    /// 大小写 + fragment + 末尾斜杠组合
    func testCanonicalLinkCombined() {
        let input = "HTTPS://Example.COM/Path/To/#frag/"
        let expected = "https://example.com/Path/To"
        XCTAssertEqual(AppStore.canonicalLink(input), expected)
    }

    /// 无 scheme 的字符串：URL(string:) 无法解析，应原样返回（经 trim 后）
    func testCanonicalLinkNoScheme() {
        let input = "   example.com/path   "
        let expected = "example.com/path"
        XCTAssertEqual(AppStore.canonicalLink(input), expected)
    }

    /// 空字符串应返回空字符串
    func testCanonicalLinkEmpty() {
        XCTAssertEqual(AppStore.canonicalLink(""), "")
    }

    /// 仅空白字符应返回空字符串
    func testCanonicalLinkWhitespaceOnly() {
        XCTAssertEqual(AppStore.canonicalLink("   \n\t   "), "")
    }
}
