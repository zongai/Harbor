import Foundation

/// 文章状态协调器：已读/收藏链接集与文章索引的独立职责
/// 单一所有者：readLinks / favoriteLinks / articleIDToFeedID
/// 持久化复用 FeedRepository（UserDefaults 键与原行为一致，不改变持久化格式）
@MainActor
@Observable
final class ArticleStateCoordinator {

    unowned let store: AppStore

    /// 已读文章规范化链接集（即时写 UserDefaults，不依赖 feeds 防抖）
    var readLinks: Set<String> = []
    /// 收藏文章规范化链接集
    var favoriteLinks: Set<String> = []
    /// article.id → feed.id 辅助索引，避免按 id 全库扫描
    internal(set) var articleIDToFeedID: [UUID: UUID] = [:]

    init(store: AppStore) {
        self.store = store
    }

    // MARK: - 持久化（复用 FeedRepository，键不变）

    func loadReadLinks() {
        readLinks = FeedRepository.loadReadLinks()
    }

    func loadFavoriteLinks() {
        favoriteLinks = FeedRepository.loadFavoriteLinks()
    }

    func persistReadLinks() {
        FeedRepository.saveReadLinks(readLinks)
    }

    func persistFavoriteLinks() {
        FeedRepository.saveFavoriteLinks(favoriteLinks)
    }

    // MARK: - 文章索引

    func indexArticle(_ articleID: UUID, feedID: UUID) {
        articleIDToFeedID[articleID] = feedID
    }

    func rebuildArticleIndex() {
        var map: [UUID: UUID] = [:]
        map.reserveCapacity(store.feeds.reduce(0) { $0 + $1.articles.count })
        for f in store.feeds {
            for a in f.articles {
                map[a.id] = f.id
            }
        }
        articleIDToFeedID = map
    }

    // MARK: - 链接集变更（即时落盘）

    func rememberReadLink(_ link: String) {
        let key = AppStore.canonicalLink(link)
        guard !key.isEmpty else { return }
        if readLinks.insert(key).inserted {
            persistReadLinks()
            SyncMetaStore.recordReadState(canonicalLink: key, value: true)
        }
    }

    func forgetReadLink(_ link: String) {
        let key = AppStore.canonicalLink(link)
        guard !key.isEmpty else { return }
        if readLinks.remove(key) != nil {
            persistReadLinks()
            SyncMetaStore.recordReadState(canonicalLink: key, value: false)
        }
    }

    func rememberFavoriteLink(_ link: String) {
        let key = AppStore.canonicalLink(link)
        guard !key.isEmpty else { return }
        if favoriteLinks.insert(key).inserted {
            persistFavoriteLinks()
            SyncMetaStore.recordFavoriteState(canonicalLink: key, value: true)
        }
    }

    func forgetFavoriteLink(_ link: String) {
        let key = AppStore.canonicalLink(link)
        guard !key.isEmpty else { return }
        if favoriteLinks.remove(key) != nil {
            persistFavoriteLinks()
            SyncMetaStore.recordFavoriteState(canonicalLink: key, value: false)
        }
    }

    // MARK: - 启动恢复与重建

    /// 把已读/收藏链接集应回 feeds（防抖窗口杀进程后的兜底）
    func applyFlagLinksToFeeds() {
        guard !readLinks.isEmpty || !favoriteLinks.isEmpty else { return }
        for i in store.feeds.indices {
            for j in store.feeds[i].articles.indices {
                let key = AppStore.canonicalLink(store.feeds[i].articles[j].link)
                guard !key.isEmpty else { continue }
                if readLinks.contains(key) {
                    store.feeds[i].articles[j].isRead = true
                }
                if favoriteLinks.contains(key) {
                    store.feeds[i].articles[j].isFavorite = true
                }
            }
            store.feeds[i].unreadCount = store.feeds[i].articles.filter { !$0.isRead }.count
        }
        // 若收藏集为空则从现有 feeds 反填一次（迁移旧数据）
        if favoriteLinks.isEmpty {
            for a in store.feeds.flatMap { $0.articles } where a.isFavorite {
                let key = AppStore.canonicalLink(a.link)
                if !key.isEmpty { favoriteLinks.insert(key) }
            }
            if !favoriteLinks.isEmpty { persistFavoriteLinks() }
        }
    }

    /// 从 feeds 中重建已读链接集
    func rebuildReadLinksFromArticles() {
        for article in store.allArticles where article.isRead {
            let key = AppStore.canonicalLink(article.link)
            if !key.isEmpty { readLinks.insert(key) }
        }
        persistReadLinks()
    }
}