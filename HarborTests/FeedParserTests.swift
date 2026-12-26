import XCTest
@testable import Harbor

@MainActor
final class FeedParserTests: XCTestCase {

    // MARK: - RSS

    func testParseRSSBasic() throws {
        let data = Self.rssFeedXML.data(using: .utf8)!
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Test Feed")
        XCTAssertEqual(articles.count, 2)
        XCTAssertEqual(articles[0].title, "First Article")
        XCTAssertEqual(articles[0].link, "https://example.com/1")
        XCTAssertEqual(articles[0].summary, "First summary")
        XCTAssertNotNil(articles[0].publishedDate)
        XCTAssertFalse(articles[0].isRead)
        XCTAssertEqual(articles[0].feedTitle, "Test Feed")
    }

    func testParseRSSWithContentEncoded() throws {
        let data = Self.rssFeedXML.data(using: .utf8)!
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Test Feed")
        XCTAssertEqual(articles[0].content, "<p>Full content of first article</p>")
    }

    func testParseRSSItemWithoutTitleIsSkipped() throws {
        let data = Self.rssNoTitleItemXML.data(using: .utf8)!
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Test Feed")
        XCTAssertEqual(articles.count, 1)
        XCTAssertEqual(articles[0].title, "Valid Article")
    }

    func testParseRSSMalformedXML() throws {
        let data = "this is not xml".data(using: .utf8)!
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Test Feed")
        XCTAssertTrue(articles.isEmpty)
    }

    func testParseRSSEmptyData() throws {
        let data = Data()
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Test Feed")
        XCTAssertTrue(articles.isEmpty)
    }

    // MARK: - Atom

    func testParseAtomBasic() throws {
        let data = Self.atomFeedXML.data(using: .utf8)!
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Atom Feed")
        XCTAssertEqual(articles.count, 1)
        XCTAssertEqual(articles[0].title, "Atom Entry")
        XCTAssertEqual(articles[0].link, "https://example.com/atom-entry")
        XCTAssertNotNil(articles[0].publishedDate)
    }

    func testParseAtomFallsBackToRSSWhenNoFeedTag() throws {
        // 没有 <feed> 标签时应按 RSS 解析
        let data = Self.rssFeedXML.data(using: .utf8)!
        let articles = FeedParser.parse(data: data, feedID: UUID(), feedTitle: "Test Feed")
        XCTAssertFalse(articles.isEmpty)
    }

    // MARK: - extractFeedTitle

    func testExtractFeedTitleFromRSS() throws {
        let data = Self.rssFeedXML.data(using: .utf8)!
        let title = FeedParser.extractFeedTitle(from: data)
        XCTAssertEqual(title, "Example RSS Feed")
    }

    func testExtractFeedTitleFromAtom() throws {
        let data = Self.atomFeedXML.data(using: .utf8)!
        let title = FeedParser.extractFeedTitle(from: data)
        XCTAssertEqual(title, "Example Atom Feed")
    }

    func testExtractFeedTitleFromInvalid() throws {
        let data = "not xml".data(using: .utf8)!
        XCTAssertNil(FeedParser.extractFeedTitle(from: data))
    }

    // MARK: - extractFeedLink

    func testExtractFeedLinkFromRSS() throws {
        let data = Self.rssFeedXML.data(using: .utf8)!
        let link = FeedParser.extractFeedLink(from: data)
        XCTAssertEqual(link, "https://example.com/")
    }

    // MARK: - stripHTML

    func testStripHTMLRemovesTags() {
        let result = FeedParser.stripHTML("<p>Hello <b>World</b></p>")
        XCTAssertEqual(result, "Hello World")
    }

    func testStripHTMLRemovesScriptAndStyle() {
        let result = FeedParser.stripHTML("<script>alert('x')</script><style>body{}</style><p>Text</p>")
        XCTAssertTrue(result.contains("Text"))
        XCTAssertFalse(result.contains("script"))
        XCTAssertFalse(result.contains("style"))
    }

    func testStripHTMLHandlesCDATA() {
        let result = FeedParser.stripHTML("<![CDATA[<p>raw</p>]]>")
        XCTAssertEqual(result, "raw")
    }

    // MARK: - parseDate

    func testParseDateRFC2822() {
        let date = FeedParser.parseDate("Wed, 21 Oct 2015 07:28:00 GMT")
        XCTAssertNotNil(date)
    }

    func testParseDateISO8601() {
        let date = FeedParser.parseDate("2015-10-21T07:28:00Z")
        XCTAssertNotNil(date)
    }

    func testParseDateInvalid() {
        XCTAssertNil(FeedParser.parseDate("not-a-date"))
    }

    // MARK: - Nested Fixtures

    private static let rssFeedXML = """
    <?xml version="1.0" encoding="UTF-8" ?>
    <rss version="2.0">
      <channel>
        <title>Example RSS Feed</title>
        <link>https://example.com/</link>
        <item>
          <title>First Article</title>
          <link>https://example.com/1</link>
          <description>First summary</description>
          <content:encoded><p>Full content of first article</p></content:encoded>
          <pubDate>Wed, 21 Oct 2015 07:28:00 GMT</pubDate>
        </item>
        <item>
          <title>Second Article</title>
          <link>https://example.com/2</link>
          <description>Second summary</description>
          <pubDate>2015-10-22T08:30:00Z</pubDate>
        </item>
      </channel>
    </rss>
    """

    private static let rssNoTitleItemXML = """
    <?xml version="1.0" encoding="UTF-8" ?>
    <rss version="2.0">
      <channel>
        <title>Example RSS Feed</title>
        <item>
          <title>Valid Article</title>
          <link>https://example.com/valid</link>
        </item>
        <item>
          <link>https://example.com/no-title</link>
        </item>
      </channel>
    </rss>
    """

    private static let atomFeedXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom">
      <title>Example Atom Feed</title>
      <entry>
        <title>Atom Entry</title>
        <link href="https://example.com/atom-entry"/>
        <summary>Atom summary</summary>
        <content type="html">Atom content</content>
        <published>2015-10-21T07:28:00Z</published>
      </entry>
    </feed>
    """
}
