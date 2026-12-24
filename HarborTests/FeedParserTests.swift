import XCTest
@testable import Harbor

final class FeedParserTests: XCTestCase {
    private let feedID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let feedTitle = "Fixture Feed"

    private func data(named: String) -> Data {
        let url = Bundle(for: FeedParserTests.self).url(forResource: named, withExtension: nil, subdirectory: "Fixtures")
            ?? Bundle(for: FeedParserTests.self).url(forResource: named, withExtension: nil)
        XCTAssertNotNil(url, "Missing fixture \(named)")
        return try! Data(contentsOf: url!)
    }

    func testParseRSSItems() {
        let articles = FeedParser.parse(data: data(named: "sample_rss.xml"), feedID: feedID, feedTitle: feedTitle)
        XCTAssertEqual(articles.count, 2)
        XCTAssertEqual(articles[0].title, "First Item")
        XCTAssertEqual(articles[0].link, "https://example.com/posts/1")
        XCTAssertEqual(articles[0].feedID, feedID)
        XCTAssertEqual(articles[0].feedTitle, feedTitle)
        XCTAssertFalse(articles[0].summary.isEmpty)
        XCTAssertEqual(articles[0].commentsURL, "https://example.com/posts/1#comments")
        XCTAssertNotNil(articles[0].publishedDate)
        XCTAssertEqual(articles[1].title, "Second Item")
    }

    func testParseAtomEntry() {
        let articles = FeedParser.parse(data: data(named: "sample_atom.xml"), feedID: feedID, feedTitle: feedTitle)
        XCTAssertEqual(articles.count, 1)
        XCTAssertEqual(articles[0].title, "Atom Entry One")
        XCTAssertEqual(articles[0].link, "https://example.com/atom/1")
        XCTAssertFalse(articles[0].content.isEmpty)
        XCTAssertNotNil(articles[0].publishedDate)
    }

    func testMalformedXMLDoesNotCrash() {
        let articles = FeedParser.parse(data: data(named: "malformed.xml"), feedID: feedID, feedTitle: feedTitle)
        // 实现为尽力解析：不崩溃即可；条目数可能为 0
        XCTAssertGreaterThanOrEqual(articles.count, 0)
    }

    func testEmptyData() {
        XCTAssertEqual(FeedParser.parse(data: Data(), feedID: feedID, feedTitle: feedTitle).count, 0)
    }
}
