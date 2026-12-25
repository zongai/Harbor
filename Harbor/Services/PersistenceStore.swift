import Foundation

/// 持久化协议：为测试注入提供抽象，格式、键、路径与现有实现保持一致
protocol PersistenceStore: Sendable {
    /// 加载订阅，区分不存在/成功/失败
    func loadFeeds() -> OfflineCache.FeedsLoadResult
    /// 保存订阅；失败时抛出可记录的错误，不再静默吞掉
    func saveFeeds(_ feeds: [RSSFeed]) throws
    /// 加载分组
    func loadGroups() -> FeedRepository.GroupsLoadResult
    /// 保存分组
    func saveGroups(_ groups: [FeedGroup]) throws
    /// 加载折叠状态
    func loadCollapsedGroupIDs() -> Set<UUID>
    func loadIsUngroupedCollapsed() -> Bool
    func saveCollapsedState(groupIDs: Set<UUID>, isUngroupedCollapsed: Bool) throws
    /// 加载已读链接
    func loadReadLinks() -> Set<String>
    /// 保存已读链接
    func saveReadLinks(_ links: Set<String>) throws
    /// 加载收藏链接
    func loadFavoriteLinks() -> Set<String>
    /// 保存收藏链接
    func saveFavoriteLinks(_ links: Set<String>) throws
}

/// 默认实现：基于 UserDefaults / OfflineCache，与现有行为一致
final class DefaultPersistenceStore: PersistenceStore {
    func loadFeeds() -> OfflineCache.FeedsLoadResult {
        OfflineCache.loadFeeds()
    }

    func saveFeeds(_ feeds: [RSSFeed]) throws {
        try OfflineCache.saveFeedsThrowing(feeds)
    }

    func loadGroups() -> FeedRepository.GroupsLoadResult {
        FeedRepository.loadGroups()
    }

    func saveGroups(_ groups: [FeedGroup]) throws {
        try FeedRepository.saveGroupsThrowing(groups)
    }

    func loadCollapsedGroupIDs() -> Set<UUID> {
        FeedRepository.loadCollapsedGroupIDs()
    }

    func loadIsUngroupedCollapsed() -> Bool {
        FeedRepository.loadIsUngroupedCollapsed()
    }

    func saveCollapsedState(groupIDs: Set<UUID>, isUngroupedCollapsed: Bool) throws {
        try FeedRepository.saveCollapsedStateThrowing(groupIDs: groupIDs, isUngroupedCollapsed: isUngroupedCollapsed)
    }

    func loadReadLinks() -> Set<String> {
        FeedRepository.loadReadLinks()
    }

    func saveReadLinks(_ links: Set<String>) throws {
        try FeedRepository.saveReadLinksThrowing(links)
    }

    func loadFavoriteLinks() -> Set<String> {
        FeedRepository.loadFavoriteLinks()
    }

    func saveFavoriteLinks(_ links: Set<String>) throws {
        try FeedRepository.saveFavoriteLinksThrowing(links)
    }
}

/// 持久化串行队列：保证 feeds 写入顺序，旧快照不覆盖新数据
final class PersistenceQueue {
    static let shared = PersistenceQueue()
    private let queue = DispatchQueue(label: "harbor.persistence", qos: .utility)

    /// 在串行队列上执行持久化操作，确保写盘完成后再返回
    func sync<T>(_ operation: () throws -> T) rethrows -> T {
        try queue.sync(execute: operation)
    }
}

/// 持久化错误：可记录、可传递，不再静默吞掉
enum PersistenceError: LocalizedError, Sendable {
    case writeFailed(Error)
    case readFailed(Error)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .writeFailed(let e): return "持久化写入失败：\(e.localizedDescription)"
        case .readFailed(let e): return "持久化读取失败：\(e.localizedDescription)"
        case .invalidData: return "持久化数据无效"
        }
    }
}
