import XCTest
@testable import Harbor

final class OPDSReadiumBridgeTests: XCTestCase {
    func testParseMinimalAtomNavigationAndAcquisition() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom"
              xmlns:opds="http://opds-spec.org/2010/catalog">
          <title>Test Catalog</title>
          <link rel="next" href="/page/2" type="application/atom+xml;profile=opds-catalog"/>
          <link rel="search" href="/search?q={searchTerms}" type="application/atom+xml"/>
          <entry>
            <title>Subfolder</title>
            <id>nav-1</id>
            <link rel="subsection" href="/nav/sub" type="application/atom+xml;profile=opds-catalog"/>
          </entry>
          <entry>
            <title>Sample Book</title>
            <id>book-1</id>
            <author><name>Alice</name></author>
            <link rel="http://opds-spec.org/image" href="/covers/1.jpg" type="image/jpeg"/>
            <link rel="http://opds-spec.org/acquisition" href="/download/1.epub" type="application/epub+zip"/>
          </entry>
        </feed>
        """
        let data = Data(xml.utf8)
        let url = URL(string: "https://catalog.example/opds")!
        let response = URLResponse(url: url, mimeType: "application/atom+xml", expectedContentLength: data.count, textEncodingName: "utf-8")
        let feed = try OPDSReadiumBridge.parse(data: data, url: url, response: response)
        XCTAssertEqual(feed.title, "Test Catalog")
        XCTAssertNotNil(feed.nextURL)
        XCTAssertTrue(feed.entries.count >= 1)
    }
}
