import Foundation
import SwiftUI

/// 全文抓取协调器：从 AppStore 迁出的独立职责
/// 负责候选地址、解锁 API、任务去重与取消、结果回写
@MainActor
@Observable
final class ArticleContentCoordinator {

    unowned let store: AppStore

    /// 全文抓取 in-flight：canonical link → Task（协调器层）
    private var fullContentInflight: [String: Task<Article, Error>] = [:]

    init(store: AppStore) {
        self.store = store
    }

    /// 根据全局开关、源开关与前缀，生成实际抓取 URL；缓存仍用原始 article.link
    /// 兼容旧调用：返回同步可解析的第一个直接 URL（解锁 API 需异步 resolve）
    func fullContentFetchURL(for article: Article) -> String {
        let original = article.link.trimmingCharacters(in: .whitespacesAndNewlines)
        for c in fullContentFetchCandidates(for: article) {
            if case .direct(let u) = c { return u }
        }
        return original
    }

    /// 全文抓取候选 URL（仅直接拼接/编码；不含需 POST 的解锁项）
    func fullContentFetchURLs(for article: Article) -> [String] {
        fullContentFetchCandidates(for: article).compactMap {
            if case .direct(let u) = $0 { return u }
            return nil
        }
    }

    /// 全文抓取候选（含解锁 API）；启用前缀时按列表顺序，失败可依次尝试
    func fullContentFetchCandidates(for article: Article) -> [FullContentFetchCandidate] {
        let original = article.link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return [] }
        guard store.fullContentURLPrefixEnabled else { return [.direct(url: original)] }
        guard let feed = store.feeds.first(where: { $0.id == article.feedID }),
              feed.useFullContentURLPrefix else { return [.direct(url: original)] }

        store.ensureFullContentURLPrefixesSeeded()
        var out: [FullContentFetchCandidate] = []
        var seen = Set<String>()
        for entry in store.fullContentURLPrefixes where entry.isEnabled {
            let p = entry.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { continue }
            switch entry.mode {
            case .unlockAPI:
                let key = "unlock:" + p + "|" + original
                if seen.insert(key).inserted {
                    out.append(.unlockAPI(endpoint: p, articleURL: original))
                }
            case .append, .encode:
                let built = entry.apply(to: original)
                if seen.insert(built).inserted {
                    out.append(.direct(url: built))
                }
            }
        }
        return out.isEmpty ? [.direct(url: original)] : out
    }

    func isFullContentEnabled(for article: Article) -> Bool {
        store.feeds.first(where: { $0.id == article.feedID })?.fetchFullContentEnabled ?? true
    }

    /// - Parameter force: 为 true 时忽略本地正文缓存，重新从网络抓取（用户再次点「获取全文」）
    func fetchFullContent(for article: Article, force: Bool = false) async throws -> Article {
        guard isFullContentEnabled(for: article) else {
            throw TranslationError.apiError("该订阅源已关闭全文获取")
        }
        let linkKey = Self.canonicalLink(article.link)

        // 非强制：优先复用 offline cache / 内存正文
        if !force {
            if let cached = OfflineCache.loadArticleBody(link: article.link), !cached.isEmpty,
               HTMLUtils.stripTags(cached).count >= 400 {
                var updated = article
                updated.content = cached
                updated.hasFullContent = true
                if let i = store.feeds.firstIndex(where: { $0.id == article.feedID }),
                   let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }),
                   !store.feeds[i].articles[j].hasFullContent {
                    store.feeds[i].articles[j].hasFullContent = true
                    store.feeds[i].articles[j].content = ""
                    store.articleFlags.bump(article.id)
                    store.scheduleFeedsPersist()
                }
                return updated
            }
            if article.hasFullContent, !article.content.isEmpty,
               HTMLUtils.stripTags(article.content).count >= 400 {
                OfflineCache.persistArticleBody(link: article.link, html: article.content)
                if let i = store.feeds.firstIndex(where: { $0.id == article.feedID }),
                   let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                    store.feeds[i].articles[j].content = ""
                    store.feeds[i].articles[j].hasFullContent = true
                }
                return article
            }
        }

        // in-flight 去重：强制刷新使用独立 key，避免吃到未 force 的进行中任务
        let inflightKey = force ? linkKey + "#force" : linkKey
        if let existing = fullContentInflight[inflightKey] {
            return try await existing.value
        }
        let task = Task<Article, Error> { @MainActor in
            let candidates = self.fullContentFetchCandidates(for: article)
            var lastError: Error?
            var result: ArticleContentFetcher.Result?
            for (idx, candidate) in candidates.enumerated() {
                do {
                    let fetchURL: String
                    switch candidate {
                    case .direct(let u):
                        fetchURL = u
                    case .unlockAPI(let endpoint, let articleURL):
                        fetchURL = try await ArticleContentFetcher.resolveUnlockAPI(
                            endpoint: endpoint,
                            articleURL: articleURL
                        )
                    }
                    let r = try await ArticleContentFetcher.fetchFullContent(
                        from: fetchURL,
                        forceReload: force || idx > 0,
                        allowGooglebotFallback: self.store.googlebotFullContentFallbackEnabled
                    )
                    let plain = HTMLUtils.stripTags(r.contentHTML).count
                    let hasImg = r.contentHTML.lowercased().contains("<img")
                    // 过短视为失败，尝试下一前缀
                    if plain < 80 && !hasImg {
                        lastError = ArticleContentFetcher.FetchError.tooShort
                        continue
                    }
                    result = r
                    break
                } catch {
                    lastError = error
                    continue
                }
            }
            guard let result else {
                throw lastError ?? ArticleContentFetcher.FetchError.emptyContent
            }
            OfflineCache.persistArticleBody(link: article.link, html: result.contentHTML)
            if let i = self.store.feeds.firstIndex(where: { $0.id == article.feedID }),
               let j = self.store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                self.store.feeds[i].articles[j].hasFullContent = true
                self.store.feeds[i].articles[j].content = ""
                self.store.articleFlags.bump(article.id)
            }
            self.store.scheduleFeedsPersist()
            var forReader = article
            forReader.content = result.contentHTML
            forReader.hasFullContent = true
            return forReader
        }
        fullContentInflight[inflightKey] = task
        defer { fullContentInflight[inflightKey] = nil }
        return try await task.value
    }

    // MARK: - Wi-Fi 全文 / 图片预缓存

    /// 刷新结束后或手动触发：仅在 Wi-Fi 且设置开启时后台预缓存
    func scheduleWifiPrefetch(reason: String = "auto") {
        guard store.wifiPrefetchFullContent else { return }
        guard NetworkReachability.shared.isPrefetchAllowed else { return }
        // 内容缓存过大则先不预抓（约 500MB）
        if OfflineCache.contentCacheSize() > 500 * 1024 * 1024 { return }
        wifiPrefetchTask?.cancel()
        wifiPrefetchSession &+= 1
        let session = wifiPrefetchSession
        wifiPrefetchTask = Task { @MainActor in
            await runWifiPrefetch(session: session)
        }
    }

    func cancelWifiPrefetch() {
        wifiPrefetchSession &+= 1
        wifiPrefetchTask?.cancel()
        wifiPrefetchTask = nil
        store.isWifiPrefetching = false
        store.wifiPrefetchProgressText = ""
    }

    private func runWifiPrefetch(session: Int) async {
        guard session == wifiPrefetchSession else { return }
        guard store.wifiPrefetchFullContent, NetworkReachability.shared.isPrefetchAllowed else { return }

        let candidates = wifiPrefetchCandidates()
        guard !candidates.isEmpty else { return }

        store.isWifiPrefetching = true
        store.wifiPrefetchProgressText = "预缓存 0/\(candidates.count)"
        defer {
            if session == wifiPrefetchSession {
                store.isWifiPrefetching = false
                store.wifiPrefetchProgressText = ""
            }
        }

        let total = candidates.count
        // 串行预抓：避免 TaskGroup 与 MainActor 状态共享问题；单篇内图片仍并发
        for (i, article) in candidates.enumerated() {
            guard session == wifiPrefetchSession else { break }
            guard NetworkReachability.shared.isPrefetchAllowed else { break }
            await prefetchOneArticle(article)
            store.wifiPrefetchProgressText = "预缓存 \(i + 1)/\(total)"
        }
    }

    private func wifiPrefetchCandidates() -> [Article] {
        let maxN = min(100, max(5, store.wifiPrefetchMaxArticles))
        var list: [Article] = []
        for feed in store.feeds {
            guard feed.fetchFullContentEnabled else { continue }
            let sorted = feed.articles.sorted {
                ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast)
            }
            var perFeed = 0
            for a in sorted {
                if perFeed >= 5 { break }
                if store.wifiPrefetchUnreadOnly {
                    let key = Self.canonicalLink(a.link)
                    if !key.isEmpty, store.readArticleLinks.contains(key) { continue }
                    if a.isRead { continue }
                }
                if a.hasFullContent || OfflineCache.hasArticleBody(link: a.link) { continue }
                list.append(a)
                perFeed += 1
            }
        }
        list.sort { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
        if list.count > maxN {
            return Array(list.prefix(maxN))
        }
        return list
    }

    private func prefetchOneArticle(_ article: Article) async {
        // 全文
        do {
            let full = try await fetchFullContent(for: article, force: false)
            await prefetchImages(fromHTML: full.content, baseLink: article.link)
        } catch {
            // 静默失败，不打扰用户
        }
    }

    private func prefetchImages(fromHTML html: String, baseLink: String) async {
        let urls = OfflineCache.imageURLs(in: html, baseLink: baseLink)
        guard !urls.isEmpty else { return }
        let limit = min(12, urls.count)
        let slice = Array(urls.prefix(limit))
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            var inFlight = 0
            while next < slice.count || inFlight > 0 {
                while inFlight < 4 && next < slice.count {
                    let url = slice[next]
                    next += 1
                    inFlight += 1
                    group.addTask {
                        defer { inFlight -= 1 }
                        _ = try? await OfflineCache.downloadAndStoreImage(url: url)
                    }
                }
                if inFlight > 0 {
                    await group.next()
                }
            }
        }
    }

    // MARK: - Private

    private var wifiPrefetchTask: Task<Void, Never>?
    private var wifiPrefetchSession = 0

    private static func canonicalLink(_ raw: String) -> String {
        AppStore.canonicalLink(raw)
    }
}
