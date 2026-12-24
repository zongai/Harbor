import XCTest
@testable import Harbor

final class RSSFeedCodingTests: XCTestCase {
    func testDecodeCompatibilityFixture() throws {
        let url = Bundle(for: RSSFeedCodingTests.self).url(forResource: "rss_feed_sample", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle(for: RSSFeedCodingTests.self).url(forResource: "rss_feed_sample", withExtension: "json")
        XCTAssertNotNil(url, "Missing rss_feed_sample.json")
        let data = try Data(contentsOf: url!)
        let decoder = JSONDecoder()
        let feed = try decoder.decode(RSSFeed.self, from: data)
        XCTAssertEqual(feed.id, UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        XCTAssertEqual(feed.title, "Compat Feed")
        XCTAssertEqual(feed.url, "https://example.com/feed.xml")
        XCTAssertEqual(feed.faviconURL, "https://example.com/favicon.ico")
        XCTAssertEqual(feed.unreadCount, 2)
        XCTAssertTrue(feed.articles.isEmpty)
        XCTAssertEqual(feed.fetchFullContentEnabled, true)
        XCTAssertEqual(feed.fetchCommentsEnabled, false)
        XCTAssertEqual(feed.faviconFetchDone, true)
        XCTAssertEqual(feed.autoTranslateEnabled, true)
        XCTAssertEqual(feed.useFullContentURLPrefix, false)
        XCTAssertEqual(feed.summaryPromptPresetID, "global")
        XCTAssertEqual(feed.sortOrder, 3)
        XCTAssertNil(feed.lastRefreshError)
        XCTAssertNil(feed.groupID)
    }

    func testRoundTripPreservesFields() throws {
        var feed = RSSFeed(
            id: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
            title: "Round",
            url: "https://example.org/r.xml",
            faviconURL: nil,
            unreadCount: 0,
            articles: [],
            lastFetched: Date(timeIntervalSince1970: 1_700_000_000),
            groupID: UUID(uuidString: "99999999-8888-7777-6666-555555555555"),
            fetchFullContentEnabled: false,
            fetchCommentsEnabled: true,
            faviconFetchDone: false,
            autoTranslateEnabled: false,
            useFullContentURLPrefix: true,
            summaryPromptPresetID: "global",
            sortOrder: 9,
            lastRefreshError: "timeout"
        )
        let data = try JSONEncoder().encode(feed)
        let decoded = try JSONDecoder().decode(RSSFeed.self, from: data)
        XCTAssertEqual(decoded.id, feed.id)
        XCTAssertEqual(decoded.title, feed.title)
        XCTAssertEqual(decoded.url, feed.url)
        XCTAssertEqual(decoded.groupID, feed.groupID)
        XCTAssertEqual(decoded.fetchFullContentEnabled, false)
        XCTAssertEqual(decoded.fetchCommentsEnabled, true)
        XCTAssertEqual(decoded.useFullContentURLPrefix, true)
        XCTAssertEqual(decoded.sortOrder, 9)
        XCTAssertEqual(decoded.lastRefreshError, "timeout")
    }

    func testMissingOptionalKeysUseDefaults() throws {
        // 旧样本可能缺少新字段：decodeIfPresent 默认值护栏
        let minimal = """
        {"title":"Old","url":"https://example.com/old.xml"}
        """.data(using: .utf8)!
        let feed = try JSONDecoder().decode(RSSFeed.self, from: minimal)
        XCTAssertEqual(feed.title, "Old")
        XCTAssertEqual(feed.url, "https://example.com/old.xml")
        XCTAssertEqual(feed.fetchFullContentEnabled, true)
        XCTAssertEqual(feed.fetchCommentsEnabled, false)
        XCTAssertEqual(feed.autoTranslateEnabled, true)
        XCTAssertEqual(feed.summaryPromptPresetID, "global")
        XCTAssertEqual(feed.sortOrder, 0)
        XCTAssertTrue(feed.articles.isEmpty)
    }
}
