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

    func testRemoteBlockerRuleJSONIsValid() throws {
        let json = EPUBRemoteRequestBlocker.ruleListJSON
        let data = Data(json.utf8)
        let obj = try JSONSerialization.jsonObject(with: data)
        guard let arr = obj as? [[String: Any]], let first = arr.first else {
            XCTFail("expected rule array")
            return
        }
        let trigger = first["trigger"] as? [String: Any]
        let filter = trigger?["url-filter"] as? String
        XCTAssertEqual(filter, "https?://.*")
        XCTAssertEqual(first["action"] as? [String: String], ["type": "block"])
    }
}
