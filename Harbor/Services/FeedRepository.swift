import Foundation

/// 订阅源 / 分组 / 已读·收藏链接的轻量持久化（与全量 feeds JSON 分离，缩小崩溃窗口丢数据范围）
enum FeedRepository {
    private static let groupsKey = "feedGroups"
    private static let collapsedKey = "collapsedGroupIDs"
    private static let ungroupedCollapsedKey = "isUngroupedCollapsed"
    private static let readLinksKey = "readArticleLinks"
    private static let favoriteLinksKey = "favoriteArticleLinks"

    // MARK: Feeds

    static func loadFeeds() -> OfflineCache.FeedsLoadResult {
        OfflineCache.loadFeeds()
    }

    static func saveFeeds(_ feeds: [RSSFeed]) {
        OfflineCache.saveFeeds(feeds)
    }

    /// 抛错版本的 saveFeeds，供持久化协议使用
    static func saveFeedsThrowing(_ feeds: [RSSFeed]) throws {
        try OfflineCache.saveFeedsThrowing(feeds)
    }

    // MARK: Groups

    static func loadGroups() -> GroupsLoadResult {
        guard let data = AppStorageEnvironment.defaults.data(forKey: groupsKey) else {
            return .notExists
        }
        do {
            let groups = try JSONDecoder().decode([FeedGroup].self, from: data)
            return .success(groups)
        } catch {
            return .failure(error, raw: data)
        }
    }

    enum GroupsLoadResult {
        case notExists
        case success([FeedGroup])
        case failure(Error, raw: Data)
    }

    /// 兼容旧调用：失败时返回空且不区分（请改用 loadGroups 结果枚举）
    static func loadGroupsOrEmpty() -> [FeedGroup] {
        switch loadGroups() {
        case .notExists, .failure: return []
        case .success(let g): return g
        }
    }


    static func saveGroups(_ groups: [FeedGroup]) {
        if let data = try? JSONEncoder().encode(groups) {
            AppStorageEnvironment.defaults.set(data, forKey: groupsKey)
        }
    }

    /// 抛错版本的 saveGroups
    static func saveGroupsThrowing(_ groups: [FeedGroup]) throws {
        guard let data = try? JSONEncoder().encode(groups) else {
            throw PersistenceError.invalidData
        }
        AppStorageEnvironment.defaults.set(data, forKey: groupsKey)
    }

    // MARK: Collapse UI state

    static func loadCollapsedGroupIDs() -> Set<UUID> {
        guard let arr = AppStorageEnvironment.defaults.array(forKey: collapsedKey) as? [String] else {
            return []
        }
        return Set(arr.compactMap(UUID.init(uuidString:)))
    }

    static func loadIsUngroupedCollapsed() -> Bool {
        AppStorageEnvironment.defaults.bool(forKey: ungroupedCollapsedKey)
    }

    static func saveCollapsedState(groupIDs: Set<UUID>, isUngroupedCollapsed: Bool) {
        AppStorageEnvironment.defaults.set(groupIDs.map(\.uuidString), forKey: collapsedKey)
        AppStorageEnvironment.defaults.set(isUngroupedCollapsed, forKey: ungroupedCollapsedKey)
    }

    /// 抛错版本的 saveCollapsedState
    static func saveCollapsedStateThrowing(groupIDs: Set<UUID>, isUngroupedCollapsed: Bool) throws {
        AppStorageEnvironment.defaults.set(groupIDs.map(\.uuidString), forKey: collapsedKey)
        AppStorageEnvironment.defaults.set(isUngroupedCollapsed, forKey: ungroupedCollapsedKey)
    }

    // MARK: Read links（即时写入，不依赖 feeds 防抖）

    static func loadReadLinks() -> Set<String> {
        guard let arr = AppStorageEnvironment.defaults.array(forKey: readLinksKey) as? [String] else {
            return []
        }
        return Set(arr)
    }

    static func saveReadLinks(_ links: Set<String>) {
        AppStorageEnvironment.defaults.set(Array(links), forKey: readLinksKey)
    }

    /// 抛错版本的 saveReadLinks
    static func saveReadLinksThrowing(_ links: Set<String>) throws {
        AppStorageEnvironment.defaults.set(Array(links), forKey: readLinksKey)
    }

    // MARK: Favorite links（即时写入，防抖窗口内杀进程不丢收藏）

    static func loadFavoriteLinks() -> Set<String> {
        guard let arr = AppStorageEnvironment.defaults.array(forKey: favoriteLinksKey) as? [String] else {
            return []
        }
        return Set(arr)
    }

    static func saveFavoriteLinks(_ links: Set<String>) {
        AppStorageEnvironment.defaults.set(Array(links), forKey: favoriteLinksKey)
    }

    /// 抛错版本的 saveFavoriteLinks
    static func saveFavoriteLinksThrowing(_ links: Set<String>) throws {
        AppStorageEnvironment.defaults.set(Array(links), forKey: favoriteLinksKey)
    }
}
