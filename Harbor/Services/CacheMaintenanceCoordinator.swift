import Foundation
import SwiftUI

/// 缓存维护协调器：从 AppStore 迁出的独立职责
/// 负责正文缓存清理、保留期、内存中大正文剥离
@MainActor
@Observable
final class CacheMaintenanceCoordinator {

    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    /// 超过此长度的正文/译文不进列表内存，只按 link 存 Offline cache
    static let heavyBodyThreshold = 400

    /// 列表侧只保留元数据：正文/大译文写入 cache 后从内存清空（读写统一走 Offline cache）。
    /// **不得**在仅因长度落盘时把 `hasFullContent` 标为 true。
    private func evacuateHeavyBodies(in article: inout Article) {
        let content = article.content
        if !content.isEmpty, content.count >= Self.heavyBodyThreshold {
            OfflineCache.persistArticleBody(link: article.link, html: content)
            article.content = ""
        } else if article.hasFullContent, !content.isEmpty {
            // 已确认全文：落盘后清内存，读路径走 cache
            OfflineCache.persistArticleBody(link: article.link, html: content)
            article.content = ""
        }
        if let translated = article.translatedContent, translated.count >= Self.heavyBodyThreshold {
            OfflineCache.saveTranslatedHTML(link: article.link, html: translated)
            article.translatedContent = nil
        }
    }

    /// 刷新合并后的文章：不把 RSS/全文 content 留在列表内存
    func metadataOnly(_ article: Article) -> Article {
        var a = article
        evacuateHeavyBodies(in: &a)
        return a
    }

    /// 清除内存中所有文章的大正文，落盘到 OfflineCache
    func evacuateAllHeavyBodiesInMemory() {
        for i in store.feeds.indices {
            for j in store.feeds[i].articles.indices {
                evacuateHeavyBodies(in: &store.feeds[i].articles[j])
            }
        }
    }

    /// 纠正误标：`hasFullContent` 但内存与磁盘都无正文 → 清标志，允许重新抓取
    func recoverOrphanFullContentFlags() {
        var changed = false
        for i in store.feeds.indices {
            for j in store.feeds[i].articles.indices {
                let a = store.feeds[i].articles[j]
                guard a.hasFullContent else { continue }
                let mem = a.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !mem.isEmpty { continue }
                if OfflineCache.hasArticleBody(link: a.link) { continue }
                store.feeds[i].articles[j].hasFullContent = false
                changed = true
            }
        }
        if changed {
            store.articleFlagsEpoch &+= 1
            store.scheduleFeedsPersist()
        }
    }

    /// 按保留期清理正文缓存（默认按 AppStore.fullContentCacheDays）
    func pruneFullContentCache() {
        let days = max(0, store.fullContentCacheDays)
        if days == 0 { return }
        OfflineCache.pruneArticleHTML(maxAge: TimeInterval(days) * 24 * 3600)
    }

    /// 清理所有离线内容缓存（含正文、翻译、图片等）
    func clearOfflineContentCache() {
        OfflineCache.clearContentCache()
    }

    func cacheSizeDescription() -> String {
        OfflineCache.formattedSize(OfflineCache.contentCacheSize())
    }

    // MARK: - 异步清理进度

    var isClearingCache = false
    var cacheClearProgress: Double = 0
    var cacheClearStatus: String = ""

    func clearOfflineContentCacheAsync() async {
        guard !isClearingCache else { return }
        isClearingCache = true
        cacheClearProgress = 0
        cacheClearStatus = "准备清理…"
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var finished = false
            DispatchQueue.global(qos: .userInitiated).async {
                OfflineCache.clearContentCache { value, status in
                    Task { @MainActor in
                        self.cacheClearProgress = value
                        self.cacheClearStatus = status
                        if value >= 1, !finished {
                            finished = true
                            self.isClearingCache = false
                            self.cacheClearStatus = "已清除"
                            cont.resume()
                        }
                    }
                }
            }
        }
    }

    func purgeOldReadArticles() {
        let days = max(0, store.readRetentionDays)
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-TimeInterval(days) * 24 * 3600)
        var changed = false
        for i in store.feeds.indices {
            let before = store.feeds[i].articles.count
            store.feeds[i].articles.removeAll { article in
                guard article.isRead else { return false }
                if article.isFavorite { return false }
                if let date = article.publishedDate { return date < cutoff }
                return true
            }
            if store.feeds[i].articles.count != before {
                store.feeds[i].unreadCount = store.feeds[i].articles.filter { !$0.isRead }.count
                changed = true
            }
        }
        if changed { store.saveToStorage() }
    }
}

