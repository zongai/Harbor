import XCTest
@testable import Harbor

final class EPUBHTMLSanitizerTests: XCTestCase {
    func testStripsScriptAndEventHandlers() {
        let html = """
        <html><body>
        <p onclick="alert(1)">Hi</p>
        <script>evil()</script>
        <img src="x" onerror="alert(2)"/>
        <a href="javascript:alert(3)">x</a>
        </body></html>
        """
        let out = EPUBHTMLSanitizer.sanitize(html)
        XCTAssertFalse(out.lowercased().contains("<script"))
        XCTAssertFalse(out.lowercased().contains("onclick"))
        XCTAssertFalse(out.lowercased().contains("onerror"))
        XCTAssertFalse(out.lowercased().contains("javascript:"))
        XCTAssertTrue(out.contains("Hi"))
    }

    func testCSPBlocksScript() {
        let csp = EPUBHTMLSanitizer.strictContentSecurityPolicy
        XCTAssertTrue(csp.contains("script-src 'none'"))
        XCTAssertTrue(csp.contains("default-src 'none'"))
    }
}
