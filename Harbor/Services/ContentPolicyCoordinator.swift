import Foundation

/// 内容策略：全文 URL 前缀管理、文章/AI 黑名单匹配与应用
@MainActor
final class ContentPolicyCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    // MARK: - Full content URL prefixes

    func ensureFullContentURLPrefixesSeeded() {
        if store.settings.fullContentURLPrefixes.isEmpty {
            let legacy = store.settings.fullContentURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                store.settings.fullContentURLPrefixes = [
                    FullContentURLPrefixEntry(prefix: legacy, mode: .append, isEnabled: true)
                ]
            } else {
                store.settings.fullContentURLPrefixes = FullContentURLPrefixEntry.builtInDefaults
            }
        }
        if let unlockDefault = FullContentURLPrefixEntry.builtInDefaults.first(where: { $0.mode == .unlockAPI }),
           !store.settings.fullContentURLPrefixes.contains(where: {
               $0.mode == .unlockAPI
                   || $0.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                       .localizedCaseInsensitiveContains("freedium/v1/unlock")
           }) {
            store.settings.fullContentURLPrefixes.insert(unlockDefault, at: 0)
        }
        syncLegacyFullContentURLPrefix()
    }

    func syncLegacyFullContentURLPrefix() {
        if let first = store.settings.fullContentURLPrefixes.first(where: {
            $0.isEnabled && !$0.prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            store.settings.fullContentURLPrefix = first.prefix
        } else if let first = store.settings.fullContentURLPrefixes.first {
            store.settings.fullContentURLPrefix = first.prefix
        }
    }

    func addFullContentURLPrefix(_ entry: FullContentURLPrefixEntry = FullContentURLPrefixEntry(prefix: "https://")) {
        store.settings.fullContentURLPrefixes.append(entry)
        syncLegacyFullContentURLPrefix()
        store.persistSettings()
    }

    func updateFullContentURLPrefix(_ entry: FullContentURLPrefixEntry) {
        guard let i = store.settings.fullContentURLPrefixes.firstIndex(where: { $0.id == entry.id }) else { return }
        store.settings.fullContentURLPrefixes[i] = entry
        syncLegacyFullContentURLPrefix()
        store.persistSettings()
    }

    func removeFullContentURLPrefix(id: UUID) {
        store.settings.fullContentURLPrefixes.removeAll { $0.id == id }
        syncLegacyFullContentURLPrefix()
        store.persistSettings()
    }

    func moveFullContentURLPrefix(from source: IndexSet, to destination: Int) {
        store.settings.fullContentURLPrefixes.move(fromOffsets: source, toOffset: destination)
        syncLegacyFullContentURLPrefix()
        store.persistSettings()
    }

    func resetFullContentURLPrefixesToDefaults() {
        store.settings.fullContentURLPrefixes = FullContentURLPrefixEntry.builtInDefaults
        syncLegacyFullContentURLPrefix()
        store.persistSettings()
    }

    // MARK: - Blacklist

    func containsBlacklistedTerm(_ text: String) -> Bool {
        let terms = store.aiBlacklistTerms
        guard !terms.isEmpty else { return false }
        let hay = text.lowercased()
        for raw in terms {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !t.isEmpty, hay.contains(t) else { continue }
            return true
        }
        return false
    }

    func matchesArticleBlacklist(_ article: Article) -> Bool {
        !(articleBlacklistMatchedTerms(article).isEmpty)
    }

    func articleBlacklistMatchedTerms(_ article: Article) -> [String] {
        guard !store.articleBlacklistTerms.isEmpty else { return [] }
        let haystack = (article.title + "\n" + article.summary).lowercased()
        var hits: [String] = []
        for raw in store.articleBlacklistTerms {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, haystack.contains(t.lowercased()) else { continue }
            hits.append(t)
        }
        return hits
    }

    func articleBlacklistReason(for article: Article) -> String? {
        let hits = articleBlacklistMatchedTerms(article)
        guard !hits.isEmpty else { return nil }
        // 用「」标出关键词，避免 $ 等符号被当成装饰
        let quoted = hits.prefix(4).map { "「\($0)」" }.joined(separator: "、")
        var s = "黑名单命中" + quoted
        if article.isRead {
            s += " · 已自动标已读"
        }
        return s
    }

    @discardableResult
    func applyArticleBlacklist(in feedID: UUID? = nil) -> Int {
        var marked = 0
        let indices: [Int]
        if let feedID, let i = store.feeds.firstIndex(where: { $0.id == feedID }) {
            indices = [i]
        } else {
            indices = Array(store.feeds.indices)
        }
        for i in indices {
            var feed = store.feeds[i]
            var changed = false
            for j in feed.articles.indices {
                guard !feed.articles[j].isRead else { continue }
                guard matchesArticleBlacklist(feed.articles[j]) else { continue }
                feed.articles[j].isRead = true
                let key = AppStore.canonicalLink(feed.articles[j].link)
                if !key.isEmpty { store.readArticleLinks.insert(key) }
                marked += 1
                changed = true
            }
            if changed {
                feed.unreadCount = feed.articles.filter { !$0.isRead }.count
                store.feeds[i] = feed
            }
        }
        if marked > 0 {
            store.articleStateCoordinator.persistReadLinks()
            store.saveToStorage()
        }
        return marked
    }
}
