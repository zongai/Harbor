import XCTest
@testable import Harbor

@MainActor
final class CacheMaintenanceCoordinatorTests: XCTestCase {

    /// 构造一个最小的 AppStore 供协调器使用；不触发 loadFromStorage 的副作用。
    private func makeStore() -> AppStore {
        AppStore()
    }

    /// 在真实缓存目录中写入一篇带指定 mtime 的文章 HTML，返回 link。
    private func writeArticleHTML(link: String, ageSeconds: TimeInterval) throws -> String {
        let norm = OfflineCache.normalizeLink(link)
        let file = OfflineCache.articlesDir.appendingPathComponent(OfflineCache.key(for: norm) + ".html")
        try "<html>body</html>".data(using: .utf8)!.write(to: file, options: [.atomic])
        let meta = OfflineCache.articlesDir.appendingPathComponent(OfflineCache.key(for: norm) + ".meta")
        let ts = String(Date().timeIntervalSince1970 - ageSeconds)
        try ts.data(using: .utf8)!.write(to: meta, options: [.atomic])
        return link
    }

    override func tearDown() {
        super.tearDown()
    }

    /// days == 0 不应清理任何缓存（保留原始行为）。
    func testPruneFullContentCacheZeroDaysDoesNotClear() throws {
        let link = try writeArticleHTML(link: "https://example.com/a", ageSeconds: 100 * 24 * 3600)
        XCTAssertTrue(OfflineCache.hasArticleBody(link: link), "预置文章应存在")

        let store = makeStore()
        let coordinator = CacheMaintenanceCoordinator(store: store)
        store.fullContentCacheDays = 0
        coordinator.pruneFullContentCache()

        XCTAssertTrue(OfflineCache.hasArticleBody(link: link), "days==0 时不应清理缓存")
    }

    /// days 为正且文章已过期，应被 pruneArticleHTML 清理。
    func testPruneFullContentCachePositiveDaysPrunesExpired() throws {
        let link = try writeArticleHTML(link: "https://example.com/b", ageSeconds: 100 * 24 * 3600)
        XCTAssertTrue(OfflineCache.hasArticleBody(link: link), "预置文章应存在")

        let store = makeStore()
        let coordinator = CacheMaintenanceCoordinator(store: store)
        store.fullContentCacheDays = 30
        coordinator.pruneFullContentCache()

        XCTAssertFalse(OfflineCache.hasArticleBody(link: link), "超过保留期的文章 HTML 应被清理")
    }

    /// metadataOnly 应把长正文落盘并从内存清空。
    func testMetadataOnlyEvacuatesHeavyBody() throws {
        let article = Article(
            id: UUID(),
            feedID: UUID(),
            feedTitle: "F",
            title: "T",
            link: "https://example.com/c",
            summary: "s",
            content: String(repeating: "x", count: 1000),
            publishedDate: Date()
        )
        let store = makeStore()
        let coordinator = CacheMaintenanceCoordinator(store: store)
        let result = coordinator.metadataOnly(article)
        XCTAssertTrue(result.content.isEmpty, "长正文应从内存清空")
        XCTAssertTrue(OfflineCache.hasArticleBody(link: article.link), "正文应落盘到 OfflineCache")
    }

    /// recoverOrphanFullContentFlags：hasFullContent 且内存与磁盘都无正文 → 清标志。
    func testRecoverOrphanFullContentFlags() throws {
        let feedID = UUID()
        let article = Article(
            id: UUID(),
            feedID: feedID,
            feedTitle: "F",
            title: "T",
            link: "https://example.com/d",
            summary: "s",
            content: "",
            publishedDate: Date(),
            hasFullContent: true
        )
        let store = makeStore()
        store.feeds = [RSSFeed(id: feedID, title: "F", url: "https://example.com/feed.xml", articles: [article])]
        let coordinator = CacheMaintenanceCoordinator(store: store)
        coordinator.recoverOrphanFullContentFlags()
        let updated = store.feeds.first { $0.id == feedID }?.articles.first { $0.id == article.id }
        XCTAssertFalse(updated?.hasFullContent ?? true, "孤立的全文标志应被纠正")
    }
}
