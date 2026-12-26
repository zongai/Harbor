import XCTest
@testable import Harbor

@MainActor
final class RSSFeedCodableTests: XCTestCase {

    /// 固定的当前格式 JSON 样本，作为以后改模型的兼容性护栏。
    /// 样本字段与 RSSFeed 的 CodingKeys 严格对齐，任何模型变更都需同步更新此样本。
    private static let feedJSON = """
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "title": "Example Feed",
      "url": "https://example.com/feed.xml",
      "faviconURL": "https://example.com/favicon.ico",
      "unreadCount": 3,
      "articles": [
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "feedID": "33333333-3333-3333-3333-333333333333",
          "feedTitle": "Example Feed",
          "title": "Sample Article",
          "link": "https://example.com/article/1",
          "summary": "A sample summary.",
          "content": "<p>Full article content</p>",
          "publishedDate": "2024-01-15T08:00:00Z",
          "isRead": false,
          "isFavorite": true,
          "translatedTitle": "示例文章",
          "translatedSummary": "一个示例摘要。",
          "translatedContent": "<p>全译文内容</p>",
          "translationEngineName": "Google 翻译",
          "aiSummary": "AI 生成摘要",
          "aiSummaryProvider": "Gemini",
          "interestScore": 0.85,
          "hasFullContent": true,
          "commentsURL": "https://example.com/article/1/comments",
          "readingProgress": 0.5,
          "highlights": []
        }
      ],
      "lastFetched": "2024-01-15T09:00:00Z",
      "groupID": null,
      "fetchFullContentEnabled": true,
      "fetchCommentsEnabled": false,
      "faviconFetchDone": true,
      "autoTranslateEnabled": true,
      "useFullContentURLPrefix": false,
      "summaryPromptPresetID": "global",
      "sortOrder": 0,
      "lastRefreshError": null
    }
    """

    func testRSSFeedDecodesFromFixedSample() throws {
        let data = Self.feedJSON.data(using: .utf8)!
        let feed = try JSONDecoder().decode(RSSFeed.self, from: data)

        XCTAssertEqual(feed.id.uuidString, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(feed.title, "Example Feed")
        XCTAssertEqual(feed.url, "https://example.com/feed.xml")
        XCTAssertEqual(feed.faviconURL, "https://example.com/favicon.ico")
        XCTAssertEqual(feed.unreadCount, 3)
        XCTAssertEqual(feed.articles.count, 1)
        XCTAssertNotNil(feed.lastFetched)
        XCTAssertNil(feed.groupID)
        XCTAssertTrue(feed.fetchFullContentEnabled)
        XCTAssertFalse(feed.fetchCommentsEnabled)
        XCTAssertTrue(feed.faviconFetchDone)
        XCTAssertTrue(feed.autoTranslateEnabled)
        XCTAssertFalse(feed.useFullContentURLPrefix)
        XCTAssertEqual(feed.summaryPromptPresetID, "global")
        XCTAssertEqual(feed.sortOrder, 0)
        XCTAssertNil(feed.lastRefreshError)

        let article = feed.articles[0]
        XCTAssertEqual(article.id.uuidString, "22222222-2222-2222-2222-222222222222")
        XCTAssertEqual(article.feedID.uuidString, "33333333-3333-3333-3333-333333333333")
        XCTAssertEqual(article.title, "Sample Article")
        XCTAssertEqual(article.link, "https://example.com/article/1")
        XCTAssertEqual(article.summary, "A sample summary.")
        XCTAssertEqual(article.content, "<p>Full article content</p>")
        XCTAssertEqual(article.translatedTitle, "示例文章")
        XCTAssertEqual(article.translatedSummary, "一个示例摘要。")
        XCTAssertEqual(article.translatedContent, "<p>全译文内容</p>")
        XCTAssertEqual(article.translationEngineName, "Google 翻译")
        XCTAssertEqual(article.aiSummary, "AI 生成摘要")
        XCTAssertEqual(article.aiSummaryProvider, "Gemini")
        XCTAssertEqual(article.interestScore ?? -1, 0.85, accuracy: 0.0001)
        XCTAssertTrue(article.hasFullContent)
        XCTAssertEqual(article.commentsURL, "https://example.com/article/1/comments")
        XCTAssertEqual(article.readingProgress, 0.5, accuracy: 0.0001)
        XCTAssertTrue(article.highlights.isEmpty)
    }

    func testRSSFeedRoundTripEncodesThenDecodes() throws {
        let data = Self.feedJSON.data(using: .utf8)!
        let feed = try JSONDecoder().decode(RSSFeed.self, from: data)

        let encoded = try JSONEncoder().encode(feed)
        let decodedAgain = try JSONDecoder().decode(RSSFeed.self, from: encoded)

        XCTAssertEqual(decodedAgain.id, feed.id)
        XCTAssertEqual(decodedAgain.title, feed.title)
        XCTAssertEqual(decodedAgain.url, feed.url)
        XCTAssertEqual(decodedAgain.articles.count, feed.articles.count)
        XCTAssertEqual(decodedAgain.articles[0].title, feed.articles[0].title)
        XCTAssertEqual(decodedAgain.articles[0].link, feed.articles[0].link)
    }

    func testRSSFeedDecodesWithMissingOptionalFields() throws {
        let minimal = """
        {
          "id": "44444444-4444-4444-4444-444444444444",
          "title": "Minimal Feed",
          "url": "https://example.com/minimal.xml",
          "articles": []
        }
        """.data(using: .utf8)!
        let feed = try JSONDecoder().decode(RSSFeed.self, from: minimal)
        XCTAssertEqual(feed.title, "Minimal Feed")
        XCTAssertEqual(feed.articles.count, 0)
        XCTAssertEqual(feed.fetchFullContentEnabled, true)
        XCTAssertEqual(feed.autoTranslateEnabled, true)
        XCTAssertEqual(feed.summaryPromptPresetID, SummaryPromptPreset.globalID)
    }

    func testRSSFeedDecodesLegacySummaryPromptPresetKey() throws {
        let legacy = """
        {
          "id": "55555555-5555-5555-5555-555555555555",
          "title": "Legacy Feed",
          "url": "https://example.com/legacy.xml",
          "summaryPromptPreset": "standard",
          "articles": []
        }
        """.data(using: .utf8)!
        let feed = try JSONDecoder().decode(RSSFeed.self, from: legacy)
        XCTAssertEqual(feed.summaryPromptPresetID, "standard")
    }
}
