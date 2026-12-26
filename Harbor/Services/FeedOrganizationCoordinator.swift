import Foundation

/// 分组增删改、排序、折叠、源级开关（全文/评论/自动翻译等）
@MainActor
@Observable
final class FeedOrganizationCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    // MARK: - Groups

    func addGroup(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if store.groups.contains(where: { $0.name == trimmed }) { return }
        let order = (store.groups.map(\.sortOrder).max() ?? -1) + 1
        let g = FeedGroup(name: trimmed, sortOrder: order)
        store.groups.append(g)
        SyncMetaStore.recordGroupUpsert(groupID: g.id, name: g.name)
        store.saveToStorage()
    }

    func renameGroup(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = store.groups.firstIndex(where: { $0.id == id }) else { return }
        store.groups[idx].name = trimmed
        SyncMetaStore.recordGroupUpsert(groupID: id, name: trimmed)
        store.saveToStorage()
    }

    func deleteGroup(_ id: UUID) {
        let allowDelete = !(store.iCloudSyncCoordinator?.feedsLoadFailed ?? false)
        for i in store.feeds.indices where store.feeds[i].groupID == id {
            store.feeds[i].groupID = nil
        }
        store.groups.removeAll { $0.id == id }
        store.collapsedGroupIDs.remove(id)
        SyncMetaStore.recordGroupDeletion(groupID: id, allowed: allowDelete)
        store.saveToStorage()
    }

    func moveFeed(_ feedID: UUID, toGroup groupID: UUID?) {
        guard let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        store.feeds[idx].groupID = groupID
        let key = AppStore.canonicalLink(store.feeds[idx].url)
        if !key.isEmpty {
            SyncMetaStore.recordFeedUpsert(canonicalURL: key)
        }
        store.saveToStorage()
    }

    func reorderGroups(from source: IndexSet, to destination: Int) {
        store.groups.move(fromOffsets: source, toOffset: destination)
        for i in store.groups.indices {
            store.groups[i].sortOrder = i
        }
        store.saveToStorage()
    }

    func reorderFeeds(groupID: UUID?, from source: IndexSet, to destination: Int) {
        var indices: [Int] = []
        for (i, feed) in store.feeds.enumerated() {
            let match: Bool
            if let groupID {
                match = feed.groupID == groupID
            } else {
                match = feed.groupID == nil || !store.groups.contains(where: { $0.id == feed.groupID })
            }
            if match { indices.append(i) }
        }
        var ordered = indices.map { store.feeds[$0] }
        ordered.move(fromOffsets: source, toOffset: destination)
        for (k, feed) in ordered.enumerated() {
            if let idx = store.feeds.firstIndex(where: { $0.id == feed.id }) {
                var f = store.feeds[idx]
                f.sortOrder = k
                store.feeds[idx] = f
            }
        }
        store.saveToStorage()
    }

    // MARK: - Collapse

    func toggleGroupCollapsed(_ id: UUID) {
        if store.collapsedGroupIDs.contains(id) {
            store.collapsedGroupIDs.remove(id)
        } else {
            store.collapsedGroupIDs.insert(id)
        }
        ICloudSyncService.noteLocalCollapsedChanged()
        store.saveToStorage()
    }

    func toggleUngroupedCollapsed() {
        store.isUngroupedCollapsed.toggle()
        ICloudSyncService.noteLocalCollapsedChanged()
        store.saveToStorage()
    }

    // MARK: - Feed switches

    func setFetchFullContent(_ feedID: UUID, enabled: Bool) {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        store.feeds[i].fetchFullContentEnabled = enabled
        recordFeed(store.feeds[i])
        store.saveToStorage()
    }

    func setFetchComments(_ feedID: UUID, enabled: Bool) {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        store.feeds[i].fetchCommentsEnabled = enabled
        recordFeed(store.feeds[i])
        store.saveToStorage()
    }

    func setAutoTranslate(_ feedID: UUID, enabled: Bool) {
        guard let i = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        store.feeds[i].autoTranslateEnabled = enabled
        recordFeed(store.feeds[i])
        store.saveToStorage()
    }

    func renameFeed(_ feedID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = store.feeds[idx]
        feed.title = trimmed
        for j in feed.articles.indices {
            feed.articles[j].feedTitle = trimmed
        }
        store.feeds[idx] = feed
        recordFeed(feed)
        store.saveToStorage()
    }

    private func recordFeed(_ feed: RSSFeed) {
        let key = AppStore.canonicalLink(feed.url)
        if !key.isEmpty {
            SyncMetaStore.recordFeedUpsert(canonicalURL: key)
        }
    }

    // MARK: - Feed CRUD

    func addFeed(_ feed: RSSFeed) {
        var f = feed
        f.sortOrder = (store.feeds.map(\.sortOrder).max() ?? -1) + 1
        store.feeds.append(f)
        let key = AppStore.canonicalLink(f.url)
        if !key.isEmpty {
            SyncMetaStore.recordFeedUpsert(canonicalURL: key)
        }
        store.saveToStorage()
    }

    func deleteFeed(at offsets: IndexSet) {
        let allowDelete = !(store.iCloudSyncCoordinator?.feedsLoadFailed ?? false)
        let removed = offsets.compactMap { store.feeds.indices.contains($0) ? store.feeds[$0] : nil }
        for f in removed {
            let key = AppStore.canonicalLink(f.url)
            if !key.isEmpty {
                SyncMetaStore.recordFeedDeletion(canonicalURL: key, allowed: allowDelete)
            }
        }
        store.feeds.remove(atOffsets: offsets)
        store.saveToStorage()
    }

    func deleteAllFeeds() {
        let allowDelete = !(store.iCloudSyncCoordinator?.feedsLoadFailed ?? false)
        for f in store.feeds {
            let key = AppStore.canonicalLink(f.url)
            if !key.isEmpty {
                SyncMetaStore.recordFeedDeletion(canonicalURL: key, allowed: allowDelete)
            }
        }
        store.feeds = []
        store.saveToStorage()
    }

    // MARK: - List sections

    func visibleFeedSectionsSnapshot() -> [(sectionID: String, group: FeedGroup?, feeds: [RSSFeed])] {
        let token = feedSectionsCacheToken()
        if token == store._feedSectionsCacheToken {
            return store._feedSectionsSnapshot
        }
        let built: [(sectionID: String, group: FeedGroup?, feeds: [RSSFeed])] = store.feedsByGroup.compactMap { section in
            let items = store.showReadArticles
                ? section.feeds
                : section.feeds.filter { $0.unreadCount > 0 }
            guard !items.isEmpty else { return nil }
            let sid = section.group?.id.uuidString ?? "__ungrouped__"
            return (sid, section.group, items)
        }
        store._feedSectionsCacheToken = token
        store._feedSectionsSnapshot = built
        return built
    }

    func feedSectionsCacheToken() -> Int {
        var hasher = Hasher()
        hasher.combine(store.articleFlagsEpoch)
        hasher.combine(store.showReadArticles)
        hasher.combine(store.feedSortMode.rawValue)
        hasher.combine(store.groups.count)
        for g in store.groups {
            hasher.combine(g.id)
            hasher.combine(g.sortOrder)
            hasher.combine(g.name)
        }
        hasher.combine(store.feeds.count)
        for f in store.feeds {
            hasher.combine(f.id)
            hasher.combine(f.groupID)
            hasher.combine(f.unreadCount)
            hasher.combine(f.title)
            hasher.combine(f.sortOrder)
            hasher.combine(f.lastFetched?.timeIntervalSince1970 ?? 0)
            hasher.combine(f.lastRefreshError)
            hasher.combine(f.faviconURL)
        }
        return hasher.finalize()
    }

    func sortedFeeds(_ list: [RSSFeed]) -> [RSSFeed] {
        switch store.feedSortMode {
        case .unreadThenTitle:
            return list.sorted {
                if $0.unreadCount != $1.unreadCount { return $0.unreadCount > $1.unreadCount }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .title:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .lastFetched:
            return list.sorted {
                let a = $0.lastFetched ?? .distantPast
                let b = $1.lastFetched ?? .distantPast
                if a != b { return a > b }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .manual:
            return list.sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
    }

    func setFeedSummaryPreset(_ feedID: UUID, presetID: String) {
        guard let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        store.feeds[idx].summaryPromptPresetID = presetID
        store.saveToStorage()
    }

    func setUseFullContentURLPrefix(_ feedID: UUID, enabled: Bool) {
        guard let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        store.feeds[idx].useFullContentURLPrefix = enabled
        recordFeed(store.feeds[idx])
        store.saveToStorage()
    }

    func markFaviconFetchDone(_ feedID: UUID) {
        guard let idx = store.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        guard !store.feeds[idx].faviconFetchDone else { return }
        store.feeds[idx].faviconFetchDone = true
        store.saveToStorage()
    }
}

