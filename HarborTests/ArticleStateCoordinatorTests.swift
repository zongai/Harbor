import XCTest
@testable import Harbor

@MainActor
final class ArticleStateCoordinatorTests: XCTestCase {

    private func makeStore() -> AppStore {
        AppStore()
    }

    /// 读取/收藏链接即时落盘到 UserDefaults
    func testReadAndFavoriteLinksPersistImmediately() throws {
        let store = makeStore()
        let coordinator = ArticleStateCoordinator(store: store)

        coordinator.rememberReadLink("https://example.com/r1")
        coordinator.rememberFavoriteLink("https://example.com/f1")

        XCTAssertTrue(coordinator.readLinks.contains("https://example.com/r1"))
        XCTAssertTrue(coordinator.favoriteLinks.contains("https://example.com/f1"))
        XCTAssertTrue(FeedRepository.loadReadLinks().contains("https://example.com/r1"))
        XCTAssertTrue(FeedRepository.loadFavoriteLinks().contains("https://example.com/f1"))
    }

    /// 移除已读/收藏链接应同步更新 UserDefaults
    func testForgetLinks() throws {
        let store = makeStore()
        let coordinator = ArticleStateCoordinator(store: store)

        coordinator.rememberReadLink("https://example.com/r2")
        coordinator.forgetReadLink("https://example.com/r2")
        XCTAssertFalse(coordinator.readLinks.contains("https://example.com/r2"))
        XCTAssertFalse(FeedRepository.loadReadLinks().contains("https://example.com/r2"))

        coordinator.rememberFavoriteLink("https://example.com/f2")
        coordinator.forgetFavoriteLink("https://example.com/f2")
        XCTAssertFalse(coordinator.favoriteLinks.contains("https://example.com/f2"))
        XCTAssertFalse(FeedRepository.loadFavoriteLinks().contains("https://example.com/f2"))
    }

    /// indexArticle / rebuildArticleIndex 维护 article.id → feed.id 映射
    func testArticleIndexMapping() throws {
        let store = makeStore()
        let coordinator = ArticleStateCoordinator(store: store)

        let feedID = UUID()
        let articleID = UUID()
        coordinator.indexArticle(articleID, feedID: feedID)
        XCTAssertEqual(coordinator.articleIDToFeedID[articleID], feedID)

        store.feeds = [RSSFeed(id: feedID, title: "F", url: "https://example.com/feed.xml",
                               articles: [Article(id: articleID, feedID: feedID, feedTitle: "F",
                                                  title: "T", link: "https://example.com/a",
                                                  summary: "s", content: "")])]
        coordinator.rebuildArticleIndex()
        XCTAssertEqual(coordinator.articleIDToFeedID[articleID], feedID)
    }

    /// applyFlagLinksToFeeds 把链接集恢复到文章的 isRead/isFavorite
    func testApplyFlagLinksToFeeds() throws {
        let store = makeStore()
        let coordinator = ArticleStateCoordinator(store: store)

        let feedID = UUID()
        let articleID = UUID()
        store.feeds = [RSSFeed(id: feedID, title: "F", url: "https://example.com/feed.xml",
                               articles: [Article(id: articleID, feedID: feedID, feedTitle: "F",
                                                  title: "T", link: "https://example.com/a",
                                                  summary: "s", content: "")])]
        coordinator.readLinks.insert("https://example.com/a")
        coordinator.favoriteLinks.insert("https://example.com/a")
        coordinator.applyFlagLinksToFeeds()

        let a = store.feeds.first { $0.id == feedID }?.articles.first { $0.id == articleID }
        XCTAssertTrue(a?.isRead ?? false)
        XCTAssertTrue(a?.isFavorite ?? false)
        XCTAssertEqual(store.feeds.first { $0.id == feedID }?.unreadCount, 0)
    }

    /// rebuildReadLinksFromArticles 从 feeds 重建已读链接集
    func testRebuildReadLinksFromArticles() throws {
        let store = makeStore()
        let coordinator = ArticleStateCoordinator(store: store)

        let feedID = UUID()
        let articleID = UUID()
        store.feeds = [RSSFeed(id: feedID, title: "F", url: "https://example.com/feed.xml",
                               articles: [Article(id: articleID, feedID: feedID, feedTitle: "F",
                                                  title: "T", link: "https://example.com/a",
                                                  summary: "s", content: "", isRead: true)])]
        coordinator.readLinks.removeAll()
        coordinator.rebuildReadLinksFromArticles()
        XCTAssertTrue(coordinator.readLinks.contains("https://example.com/a"))
    }
}