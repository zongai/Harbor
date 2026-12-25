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
        store.saveToStorage()
    }

    func toggleUngroupedCollapsed() {
        store.isUngroupedCollapsed.toggle()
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
}
