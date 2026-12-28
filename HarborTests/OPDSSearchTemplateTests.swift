import XCTest
@testable import Harbor

final class OPDSSearchTemplateTests: XCTestCase {
    func testSubstituteSearchTerms() {
        let t = "http://192.168.1.5:8083/opds?query={searchTerms}"
        let out = OPDSClient.substituteSearchTerms(in: t, query: "三体")
        XCTAssertTrue(out.contains("query="), out)
        XCTAssertFalse(out.contains("{searchTerms}"), out)
        XCTAssertTrue(out.contains("%") || out.contains("三体"), out)
    }

    func testSubstituteCaseInsensitive() {
        let t = "http://host/search/{searchterms}"
        let out = OPDSClient.substituteSearchTerms(in: t, query: "abc")
        XCTAssertEqual(out, "http://host/search/abc")
    }
}
