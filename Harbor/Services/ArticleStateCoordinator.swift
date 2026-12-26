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

    // MARK: - 查询与水合

    func articlesForFeed(_ feedID: UUID) -> [Article] {
        store.feeds.first(where: { $0.id == feedID })?.articles ?? []
    }

    func articleSnapshot(id: UUID, feedID: UUID) -> Article? {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }),
              let j = store.feeds[i].articles.firstIndex(where: { $0.id == id }) else { return nil }
        return store.feeds[i].articles[j]
    }

    func articleSnapshot(id: UUID) -> Article? {
        guard let feedID = articleIDToFeedID[id] else {
            rebuildArticleIndex()
            guard let feedID = articleIDToFeedID[id] else { return nil }
            return articleSnapshot(id: id, feedID: feedID)
        }
        return articleSnapshot(id: id, feedID: feedID)
    }

    private func recomputeUnreadCount(at feedIndex: Int) {
        guard store.feeds.indices.contains(feedIndex) else { return }
        store.feeds[feedIndex].unreadCount = store.feeds[feedIndex].articles.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
    }

    func hydratedArticle(_ article: Article) -> Article {
        var a = article
        if a.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let html = OfflineCache.loadArticleBody(link: a.link), !html.isEmpty {
            a.content = html
        }
        let tc = a.translatedContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if tc.isEmpty, let translated = OfflineCache.loadTranslatedHTML(link: a.link), !translated.isEmpty {
            a.translatedContent = translated
        }
        return a
    }

    // MARK: - 已读 / 收藏

    func markAsRead(_ article: Article) {
        for i in store.feeds.indices {
            if let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                if !store.feeds[i].articles[j].isRead {
                    store.feeds[i].articles[j].isRead = true
                    store.feeds[i].unreadCount = max(0, store.feeds[i].unreadCount - 1)
                    store.articleFlags.bump(store.feeds[i].articles[j].id)
                    store.articleFlagsEpoch &+= 1
                }
                rememberReadLink(store.feeds[i].articles[j].link)
            }
        }
        store.scheduleFeedsPersist()
    }

    func markAsUnread(_ article: Article) {
        for i in store.feeds.indices {
            if let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                if store.feeds[i].articles[j].isRead {
                    store.feeds[i].articles[j].isRead = false
                    store.feeds[i].unreadCount += 1
                    store.articleFlags.bump(store.feeds[i].articles[j].id)
                    store.articleFlagsEpoch &+= 1
                }
                forgetReadLink(store.feeds[i].articles[j].link)
            }
        }
        store.scheduleFeedsPersist()
    }

    func markAllAsRead(in feedID: UUID) {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var batch: [(String, Bool)] = []
        var changed = false
        for j in store.feeds[i].articles.indices where !store.feeds[i].articles[j].isRead {
            store.feeds[i].articles[j].isRead = true
            let key = AppStore.canonicalLink(store.feeds[i].articles[j].link)
            if !key.isEmpty, readLinks.insert(key).inserted {
                batch.append((key, true))
            }
            changed = true
        }
        if !batch.isEmpty {
            SyncMetaStore.recordReadStates(batch)
            persistReadLinks()
        }
        if changed {
            store.feeds[i].unreadCount = 0
            store.articleFlags.bumpAll(store.feeds[i].articles.map(\.id))
            store.articleFlagsEpoch &+= 1
            store.scheduleFeedsPersist()
        }
    }

    func toggleFavorite(_ article: Article) {
        for i in store.feeds.indices {
            if let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                let willFavorite = !store.feeds[i].articles[j].isFavorite
                store.feeds[i].articles[j].isFavorite.toggle()
                if willFavorite {
                    store.boostInterest(from: store.feeds[i].articles[j])
                    rememberFavoriteLink(store.feeds[i].articles[j].link)
                } else {
                    forgetFavoriteLink(store.feeds[i].articles[j].link)
                }
                store.articleFlags.bump(store.feeds[i].articles[j].id)
                store.articleFlagsEpoch &+= 1
            }
        }
        store.scheduleFeedsPersist()
    }

    func updateArticle(_ article: Article) {
        var article = article
        article = store.cacheMaintenanceCoordinator.metadataOnly(article)
        let feedID = articleIDToFeedID[article.id] ?? article.feedID
        if let i = store.feeds.firstIndex(where: { $0.id == feedID }),
           let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
            let wasRead = store.feeds[i].articles[j].isRead
            store.feeds[i].articles[j] = article
            if wasRead != article.isRead {
                store.feeds[i].unreadCount += article.isRead ? -1 : 1
                store.feeds[i].unreadCount = max(0, store.feeds[i].unreadCount)
            }
            indexArticle(article.id, feedID: store.feeds[i].id)
            store.articleFlags.bump(article.id)
        } else {
            for i in store.feeds.indices {
                if let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                    let wasRead = store.feeds[i].articles[j].isRead
                    store.feeds[i].articles[j] = article
                    if wasRead != article.isRead {
                        store.feeds[i].unreadCount += article.isRead ? -1 : 1
                        store.feeds[i].unreadCount = max(0, store.feeds[i].unreadCount)
                    }
                    indexArticle(article.id, feedID: store.feeds[i].id)
                    store.articleFlags.bump(article.id)
                    break
                }
            }
        }
        store.saveToStorage()
    }

    func applyListTranslations(
        _ updates: [(id: UUID, title: String?, summary: String?)],
        persist: Bool = true
    ) {
        guard !updates.isEmpty else { return }
        var byID: [UUID: (title: String?, summary: String?)] = [:]
        byID.reserveCapacity(updates.count)
        for u in updates {
            var merged = byID[u.id] ?? (nil, nil)
            if let t = u.title { merged.title = t }
            if let s = u.summary { merged.summary = s }
            byID[u.id] = merged
        }
        var remaining = byID.count
        var changed = false
        for i in store.feeds.indices {
            guard remaining > 0 else { break }
            for j in store.feeds[i].articles.indices {
                guard let patch = byID[store.feeds[i].articles[j].id] else { continue }
                if let t = patch.title { store.feeds[i].articles[j].translatedTitle = t; changed = true }
                if let s = patch.summary { store.feeds[i].articles[j].translatedSummary = s; changed = true }
                remaining -= 1
                if remaining == 0 { break }
            }
        }
        if changed, persist { store.saveToStorage() }
    }
}
