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

    func testStripsSVGEmbeddedScript() {
        let html = #"<svg><script>alert(1)</script></svg><p>ok</p>"#
        let out = EPUBHTMLSanitizer.sanitize(html)
        XCTAssertFalse(out.lowercased().contains("<script"))
        XCTAssertTrue(out.contains("ok"))
    }

    func testRemoteBlockerRuleJSONIsValid() {
        let data = Data(EPUBRemoteRequestBlocker.ruleListJSON.utf8)
        let obj = try? JSONSerialization.jsonObject(with: data)
        XCTAssertNotNil(obj)
        XCTAssertTrue(EPUBRemoteRequestBlocker.ruleListJSON.contains("https?://"))
    }
}
