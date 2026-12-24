import Foundation
import SwiftUI

/// 订阅刷新协调器：从 AppStore 迁出的独立职责
/// 负责单源与全部刷新、并发窗口、进度与错误
@MainActor
@Observable
final class FeedRefreshCoordinator {

    unowned let store: AppStore

    /// 刷新会话号：递增即取消进行中的 refreshAll
    private var refreshSessionID = 0

    init(store: AppStore) {
        self.store = store
    }

    /// 刷新单个源；返回失败说明（已含源名），成功返回 nil
    @discardableResult
    func refreshFeedResult(_ feedID: UUID, manageLoading: Bool = true, persist: Bool = true) async -> String? {
        guard let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return nil }
        let feedTitle = store.feeds[idx].title.isEmpty ? "未命名源" : store.feeds[idx].title
        let urlStr = store.feeds[idx].url
        guard var url = NetworkURLPolicy.validate(urlStr) else {
            let reason = "不允许的地址（仅支持公网 http/https）"
            setFeedRefreshError(feedID, reason: reason, persist: persist)
            let msg = "「\(feedTitle)」：\(reason)"
            if manageLoading { store.errorMessage = msg }
            return msg
        }
        if manageLoading {
            withAnimation(.easeInOut(duration: 0.28)) {
                store.isLoading = true
                if !store.isRefreshingAll {
                    store.refreshProgressTotal = 1
                    store.refreshProgressCurrent = 1
                    store.refreshProgressTitle = feedTitle
                }
            }
        }
        defer {
            if manageLoading, !store.isRefreshingAll {
                Task { @MainActor in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        store.refreshProgressTitle = "完成"
                    }
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    withAnimation(.easeInOut(duration: 0.35)) {
                        store.isLoading = false
                        store.refreshProgressCurrent = 0
                        store.refreshProgressTotal = 0
                        store.refreshProgressTitle = ""
                    }
                }
            }
        }
        do {
            // 网络 + 解析在 FeedRefreshService.nonisolated 完成；此处仅 MainActor 合并
            let payload = try await FeedRefreshService.fetchAndParse(
                url: url,
                feedID: feedID,
                feedTitle: feedTitle,
                cacheKeyURLString: urlStr
            )
            if payload.notModified {
                // 304：源站无更新，跳过 merge，仅刷新时间戳
                if let i = store.feeds.firstIndex(where: { $0.id == feedID }) {
                    store.feeds[i].lastFetched = Date()
                }
                clearFeedRefreshError(feedID, persist: persist)
                if persist { store.scheduleFeedsPersist() }
            } else {
                applyParsedFeed(
                    data: payload.data,
                    preParsedArticles: payload.articles,
                    feedID: feedID,
                    urlStr: urlStr,
                    persist: persist
                )
                if payload.upgradedToHTTPS,
                   let i = store.feeds.firstIndex(where: { $0.id == feedID }) {
                    store.feeds[i].url = payload.resolvedURL.absoluteString
                    if persist { store.saveToStorage() }
                }
                clearFeedRefreshError(feedID, persist: persist)
            }
            return nil
        } catch {
            if let cached = OfflineCache.loadFeedXML(url: urlStr) {
                let articles = await FeedRefreshService.parseOffline(
                    data: cached,
                    feedID: feedID,
                    feedTitle: feedTitle
                )
                applyParsedFeed(
                    data: cached,
                    preParsedArticles: articles,
                    feedID: feedID,
                    urlStr: urlStr,
                    persist: persist
                )
                let detail = Self.friendlyNetworkError(error)
                let reason = "已用本地缓存（\(detail)）"
                setFeedRefreshError(feedID, reason: reason, persist: persist)
                let msg = "「\(feedTitle)」：\(reason)"
                if manageLoading { store.errorMessage = msg }
                return msg
            } else {
                let reason = Self.friendlyNetworkError(error)
                setFeedRefreshError(feedID, reason: reason, persist: persist)
                let msg = "「\(feedTitle)」：\(reason)"
                if manageLoading { store.errorMessage = msg }
                return msg
            }
        }
    }

    func refreshFeed(_ feedID: UUID) async {
        _ = await refreshFeedResult(feedID)
    }

    private func setFeedRefreshError(_ feedID: UUID, reason: String, persist: Bool) {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        let clipped = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clipped.isEmpty else { return }
        if store.feeds[i].lastRefreshError == clipped { return }
        store.feeds[i].lastRefreshError = clipped
        // 批量 refreshAll 结束时统一落盘；单源刷新可即时持久化
        if persist { store.saveToStorage() }
    }

    private func clearFeedRefreshError(_ feedID: UUID, persist: Bool) {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        guard store.feeds[i].lastRefreshError != nil else { return }
        store.feeds[i].lastRefreshError = nil
        if persist { store.saveToStorage() }
    }

    private static func friendlyNetworkError(_ error: Error) -> String {
        // 优先使用带状态码/主机的明确错误
        if let fetch = error as? FeedRefreshService.FetchError {
            return fetch.errorDescription ?? "网络异常"
        }
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .notConnectedToInternet:
                return "设备未连接网络，请检查 Wi‑Fi 或蜂窝数据"
            case .timedOut:
                return "连接超时（约 12 秒无响应），源站可能较慢或不可达"
            case .cannotFindHost, .dnsLookupFailed:
                return "无法解析主机名，请检查订阅地址是否正确"
            case .cannotConnectToHost:
                return "无法连接到服务器，源站可能宕机或拒绝连接"
            case .networkConnectionLost:
                return "网络连接中断，请稍后重试"
            case .secureConnectionFailed:
                return "安全连接失败（证书或 TLS 异常）"
            case .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return "服务器证书不受信任，无法建立 HTTPS"
            case .appTransportSecurityRequiresSecureConnection:
                return "需要 HTTPS 连接（系统 ATS 限制了明文 HTTP）"
            case .noPermissionsToReadFile:
                return "源站开启了访问验证（如 Cloudflare），应用内无法读取 Feed"
            case .cannotParseResponse:
                return "无法解析为有效的 RSS/Atom 内容"
            case .badServerResponse:
                return "服务器响应异常"
            case .badURL, .unsupportedURL:
                return "订阅地址无效"
            case .dataNotAllowed:
                return "当前网络策略不允许数据访问（如关闭了蜂窝数据）"
            case .internationalRoamingOff:
                return "国际漫游已关闭，无法访问网络"
            case .callIsActive:
                return "通话中，网络暂时不可用"
            case .cancelled:
                return "请求已取消"
            default:
                break
            }
        }
        let ns = error as NSError
        let text = error.localizedDescription
        if text.localizedCaseInsensitiveContains("App Transport Security")
            || text.localizedCaseInsensitiveContains("secure connection") {
            return "该源使用了不安全的 HTTP。请确认系统允许，或改用 HTTPS 地址。"
        }
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "设备未连接网络，请检查 Wi‑Fi 或蜂窝数据"
            case NSURLErrorTimedOut: return "连接超时（约 12 秒无响应），源站可能较慢或不可达"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "无法解析主机名，请检查订阅地址是否正确"
            case NSURLErrorCannotConnectToHost: return "无法连接到服务器，源站可能宕机或拒绝连接"
            case NSURLErrorNetworkConnectionLost: return "网络连接中断，请稍后重试"
            case NSURLErrorAppTransportSecurityRequiresSecureConnection: return "需要 HTTPS 连接（系统 ATS 限制了明文 HTTP）"
            case NSURLErrorNoPermissionsToReadFile:
                return "源站开启了访问验证（如 Cloudflare），应用内无法读取 Feed"
            case NSURLErrorCannotParseResponse:
                return "无法解析为有效的 RSS/Atom 内容"
            default: break
            }
        }
        // 仍不明确时给出简短原文，避免只显示「网络异常」
        let clipped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clipped.isEmpty { return "网络请求失败，请稍后重试" }
        if clipped.count > 80 { return String(clipped.prefix(80)) + "…" }
        return clipped
    }

    private func applyParsedFeed(
        data: Data,
        preParsedArticles: [Article]? = nil,
        feedID: UUID,
        urlStr: String,
        persist: Bool = true,
        deferInterestScoring: Bool = false
    ) {
        // 刷新过程中禁用隐式动画，避免列表因未读数/排序变化而“自动展开/折叠”
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            applyParsedFeedUnanimated(
                data: data,
                preParsedArticles: preParsedArticles,
                feedID: feedID,
                urlStr: urlStr,
                persist: persist,
                deferInterestScoring: deferInterestScoring
            )
        }
    }

    private func applyParsedFeedUnanimated(
        data: Data,
        preParsedArticles: [Article]?,
        feedID: UUID,
        urlStr: String,
        persist: Bool,
        deferInterestScoring: Bool = false
    ) {
        // 并发刷新时 idx 可能过期，始终按 feedID 重定位
        guard let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        let parsed = preParsedArticles ?? FeedParser.parse(data: data, feedID: feedID, feedTitle: store.feeds[idx].title)
        var existingByLink: [String: Int] = [:]
        for (i, a) in store.feeds[idx].articles.enumerated() {
            let key = Self.canonicalLink(a.link)
            if !key.isEmpty { existingByLink[key] = i }
        }
        var newArticles: [Article] = []
        for var article in parsed {
            let key = Self.canonicalLink(article.link)
            if key.isEmpty { continue }
            if let ei = existingByLink[key] {
                // 刷新时补全 commentsURL（HN 等）
                if let c = article.commentsURL, !c.isEmpty,
                   store.feeds[idx].articles[ei].commentsURL == nil {
                    store.feeds[idx].articles[ei].commentsURL = c
                }
                continue
            }
            if store.readArticleLinks.contains(key) { article.isRead = true }
            if store.favoriteArticleLinks.contains(key) { article.isFavorite = true }
            // 仅标记有缓存，不把全文读入列表内存
            if OfflineCache.hasArticleBody(link: article.link) {
                article.hasFullContent = true
                article.content = ""
            } else if !article.content.isEmpty {
                // RSS 自带长 content → 落盘后列表只留元数据
                article = metadataOnly(article)
            }
            newArticles.append(article)
        }
        // 文章黑名单：新条目直接标已读
        for i in newArticles.indices {
            if store.matchesArticleBlacklist(newArticles[i]) {
                newArticles[i].isRead = true
                let key = Self.canonicalLink(newArticles[i].link)
                if !key.isEmpty { store.readArticleLinks.insert(key) }
            }
        }
        newArticles = newArticles.map { metadataOnly($0) }
        let newUnread = newArticles.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
        store.feeds[idx].articles.insert(contentsOf: newArticles, at: 0)
        store.feeds[idx].unreadCount += newUnread
        for a in newArticles {
            store.indexArticle(a.id, feedID: store.feeds[idx].id)
        }
        store.feeds[idx].lastFetched = Date()
        // 仅解析/更新图标 URL，真正下载由 FeedIcon 负责（勿在此标记 faviconFetchDone）
        if let resolved = FeedParser.resolveFaviconURL(from: data, feedURL: urlStr) {
            var feed = store.feeds[idx]
            let current = feed.faviconURL ?? ""
            let isFallbackOnly = current.isEmpty
                || current.contains("duckduckgo.com/ip3/")
                || current.contains("google.com/s2/favicons")
            let fromFeed = FeedParser.extractFeedImage(from: data) != nil
            if isFallbackOnly || fromFeed {
                if feed.faviconURL != resolved {
                    feed.faviconURL = resolved
                    // URL 变更时允许重新下载
                    if feed.faviconFetchDone {
                        feed.faviconFetchDone = false
                    }
                    store.feeds[idx] = feed
                }
            }
        }
        // 全量刷新时延后兴趣打分，避免每源一次全表扫描卡顿
        if store.smartInterestFilterEnabled, !deferInterestScoring {
            store.applyInterestScoring(toFeed: feedID)
        }
        if persist {
            store.purgeOldReadArticles()
            store.pruneFullContentCache()
            store.saveToStorage()
        }
    }

    /// 刷新全部源（带滑动窗口并发）
    func refreshAll() async {
        let snapshot = store.feeds
        guard !snapshot.isEmpty else { return }
        // 新一轮刷新才递增 session；切换页面不取消（仅用户点「取消」或再次全量刷新会换 session）
        refreshSessionID += 1
        let session = refreshSessionID
        // 切到后台时尽量跑完本轮（iOS 约数十秒，超时由系统回收）
        var bgTaskID = UIBackgroundTaskIdentifier.invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "Harbor.refreshAll") {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
        defer {
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }
        withAnimation(.easeInOut(duration: 0.28)) {
            store.isRefreshingAll = true
            store.isLoading = true
            store.refreshProgressTotal = snapshot.count
            store.refreshProgressCurrent = 0
            store.refreshProgressTitle = "准备中…"
        }
        var failures: [String] = []
        let limit = max(1, FeedRefreshService.HTTP.refreshConcurrency)
        var completed = 0
        var cancelled = false
        var interestDirty: Set<UUID> = []
        var lastProgressFlush = Date.distantPast
        // 滑动窗口：完成一个立刻补一个，减少「整批被最慢源拖住」
        await withTaskGroup(of: (UUID, String, Result<FeedRefreshService.ParsedFeedPayload, Error>).self) { group in
            var nextIndex = 0
            var inFlight = 0

            func spawnAvailable() {
                while !cancelled && inFlight < limit && nextIndex < snapshot.count {
                    let feed = snapshot[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    let title = feed.title.isEmpty ? "未命名源" : feed.title
                    let id = feed.id
                    let urlStr = feed.url
                    group.addTask {
                        guard let url = NetworkURLPolicy.validate(urlStr) else {
                            let err = NSError(
                                domain: "Harbor.FeedRefresh",
                                code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "不允许的地址（仅支持公网 http/https）"]
                            )
                            return (id, title, .failure(err))
                        }
                        do {
                            let payload = try await FeedRefreshService.fetchAndParse(
                                url: url,
                                feedID: id,
                                feedTitle: title,
                                cacheKeyURLString: urlStr
                            )
                            return (id, title, .success(payload))
                        } catch {
                            return (id, title, .failure(error))
                        }
                    }
                }
            }

            spawnAvailable()
            for await (id, title, outcome) in group {
                inFlight = max(0, inFlight - 1)
                if session != refreshSessionID {
                    cancelled = true
                    group.cancelAll()
                    break
                }
                completed += 1
                // 进度条节流：约 120ms 或最后一项才刷新文案，减少列表重绘
                let now = Date()
                if completed >= snapshot.count || now.timeIntervalSince(lastProgressFlush) >= 0.12 {
                    store.refreshProgressCurrent = completed
                    store.refreshProgressTitle = title
                    lastProgressFlush = now
                }
                switch outcome {
                case .success(let payload):
                    if payload.notModified {
                        if let i = store.feeds.firstIndex(where: { $0.id == id }) {
                            store.feeds[i].lastFetched = Date()
                        }
                        clearFeedRefreshError(id, persist: false)
                    } else {
                        applyParsedFeed(
                            data: payload.data,
                            preParsedArticles: payload.articles,
                            feedID: id,
                            urlStr: store.feeds.first(where: { $0.id == id })?.url ?? "",
                            persist: false,
                            deferInterestScoring: true
                        )
                        interestDirty.insert(id)
                        if payload.upgradedToHTTPS,
                           let i = store.feeds.firstIndex(where: { $0.id == id }) {
                            store.feeds[i].url = payload.resolvedURL.absoluteString
                        }
                        clearFeedRefreshError(id, persist: false)
                    }
                case .failure(let error):
                    let urlStr = store.feeds.first(where: { $0.id == id })?.url ?? ""
                    if let cached = OfflineCache.loadFeedXML(url: urlStr), !cached.isEmpty {
                        let articles = await FeedRefreshService.parseOffline(
                            data: cached,
                            feedID: id,
                            feedTitle: title
                        )
                        applyParsedFeed(
                            data: cached,
                            preParsedArticles: articles,
                            feedID: id,
                            urlStr: urlStr,
                            persist: false,
                            deferInterestScoring: true
                        )
                        interestDirty.insert(id)
                        let detail = Self.friendlyNetworkError(error)
                        let reason = "已用本地缓存（\(detail)）"
                        setFeedRefreshError(id, reason: reason, persist: false)
                        failures.append("「\(title)」：\(reason)")
                    } else {
                        let reason = Self.friendlyNetworkError(error)
                        setFeedRefreshError(id, reason: reason, persist: false)
                        failures.append("「\(title)」：\(reason)")
                    }
                }
                // 每处理几个源让出主线程一帧，避免连点/滑动卡顿
                if completed % 3 == 0 {
                    await Task.yield()
                }
                if !cancelled {
                    spawnAvailable()
                }
            }
        }
        // 统一兴趣打分（仅有更新的源）
        if store.smartInterestFilterEnabled, session == refreshSessionID {
            for (i, fid) in interestDirty.enumerated() {
                store.applyInterestScoring(toFeed: fid)
                if i % 4 == 3 { await Task.yield() }
            }
        }
        // 全部源刷新完后统一落盘，避免每源写一次磁盘
        store.purgeOldReadArticles()
        store.pruneFullContentCache()
        store.saveToStorage()
        if session != refreshSessionID {
            return
        }
        // 收尾：先走到 100%，再淡出，避免进度条突然消失
        withAnimation(.easeInOut(duration: 0.28)) {
            store.refreshProgressCurrent = cancelled ? completed : snapshot.count
            store.refreshProgressTitle = cancelled ? "已取消" : "完成"
        }
        try? await Task.sleep(nanoseconds: 320_000_000)
        if session != refreshSessionID { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            store.isRefreshingAll = false
            store.isLoading = false
            store.refreshProgressCurrent = 0
            store.refreshProgressTotal = 0
            store.refreshProgressTitle = ""
        }
        if failures.isEmpty {
            store.errorMessage = nil
        } else if failures.count == 1 {
            store.errorMessage = failures[0]
        } else {
            // 摘要：源名 + 原因（最多 3 条），其余只计数量
            let preview = failures.prefix(3).joined(separator: "；")
            let extra = failures.count > 3 ? "；…共 \(failures.count) 个源失败" : ""
            store.errorMessage = preview + extra
        }
        // 刷新成功跑完后：Wi‑Fi 下静默预缓存全文与图片
        if !cancelled {
            store.scheduleWifiPrefetch(reason: "afterRefresh")
        }
    }

    func cancelRefreshAll() {
        refreshSessionID += 1
        withAnimation(.easeInOut(duration: 0.3)) {
            store.isRefreshingAll = false
            store.isLoading = false
            store.refreshProgressCurrent = 0
            store.refreshProgressTotal = 0
            store.refreshProgressTitle = ""
        }
        // 取消时仍落盘当前已拉到的数据
        store.saveToStorage()
    }

    // MARK: - Private

    private static func canonicalLink(_ raw: String) -> String {
        AppStore.canonicalLink(raw)
    }

    private func metadataOnly(_ article: Article) -> Article {
        var a = article
        if !a.content.isEmpty {
            a.content = ""
        }
        return a
    }
}
