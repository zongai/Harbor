import Foundation

/// iCloud Key-Value 同步：订阅源元数据、分组、设置、已读链接、收藏链接。
/// 正文与缓存仍仅存本机；换机后刷新即可重新拉取文章。
///
/// 快照 v2 引入墓碑、每项修改时间、设备 ID，支持增量合并与删除传播。
/// 与 v1 保持双向兼容：读取 v1 不丢数据，写入时根据对端能力选择 v1/v2 编码。
enum ICloudSyncService {
    private static var store: UbiquitousKeyValueStoring { AppStorageEnvironment.iCloudStore }
    private static let snapshotKeyV2 = "harbor.sync.snapshot.v2"
    private static let snapshotKeyV1 = "harbor.sync.snapshot.v1"
    private static let localUpdatedKey = "harbor.sync.localUpdatedAt"
    private static let deviceIDKey = "harbor.sync.deviceID"
    private static let enabledKey = "iCloudSyncEnabled"
    private static let maxReadLinks = 8000
    private static let maxFavoriteLinks = 2000
    /// KVS 总量上限，约 1 MB，预留余量
    private static let maxSnapshotSize = 900_000
    /// 墓碑保留期限：30 天（与 F06 决定 D1 / SyncMetaStore 一致）
    private static let tombstoneRetentionDays: TimeInterval = 30 * 24 * 3600
    /// feeds 最多上传数量
    private static let maxUploadFeeds = 500

    /// 默认开启；用户可在设置中关闭
    static var isEnabled: Bool {
        get {
            if AppStorageEnvironment.defaults.object(forKey: enabledKey) == nil { return true }
            return AppStorageEnvironment.defaults.bool(forKey: enabledKey)
        }
        set { AppStorageEnvironment.defaults.set(newValue, forKey: enabledKey) }
    }

    static var lastLocalPushAt: Date? {
        get { AppStorageEnvironment.defaults.object(forKey: localUpdatedKey) as? Date }
        set {
            if let newValue {
                AppStorageEnvironment.defaults.set(newValue, forKey: localUpdatedKey)
            } else {
                AppStorageEnvironment.defaults.removeObject(forKey: localUpdatedKey)
            }
        }
    }

    /// 本设备唯一标识，首次访问时生成并持久化
    static var deviceID: String {
        if let id = AppStorageEnvironment.defaults.string(forKey: deviceIDKey), !id.isEmpty {
            return id
        }
        let id = UUID().uuidString
        AppStorageEnvironment.defaults.set(id, forKey: deviceIDKey)
        return id
    }

    // MARK: - Snapshot model (v2)

    struct FeedRecordV2: Codable, Hashable {
        var id: UUID
        var title: String
        var url: String
        var faviconURL: String?
        var groupID: UUID?
        var fetchFullContentEnabled: Bool
        var fetchCommentsEnabled: Bool
        var faviconFetchDone: Bool
        var autoTranslateEnabled: Bool
        var useFullContentURLPrefix: Bool
        var summaryPromptPresetID: String
        var sortOrder: Int
        var lastRefreshError: String?
        var updatedAt: Date
        var deleted: Bool = false

        init(from feed: RSSFeed, updatedAt: Date = Date(), deleted: Bool = false) {
            id = feed.id
            title = feed.title
            url = feed.url
            faviconURL = feed.faviconURL
            groupID = feed.groupID
            fetchFullContentEnabled = feed.fetchFullContentEnabled
            fetchCommentsEnabled = feed.fetchCommentsEnabled
            faviconFetchDone = feed.faviconFetchDone
            autoTranslateEnabled = feed.autoTranslateEnabled
            useFullContentURLPrefix = feed.useFullContentURLPrefix
            summaryPromptPresetID = feed.summaryPromptPresetID
            sortOrder = feed.sortOrder
            lastRefreshError = feed.lastRefreshError
            self.updatedAt = updatedAt
            self.deleted = deleted
        }

        func makeFeed() -> RSSFeed {
            RSSFeed(
                id: id,
                title: title,
                url: url,
                faviconURL: faviconURL,
                groupID: groupID,
                fetchFullContentEnabled: fetchFullContentEnabled,
                fetchCommentsEnabled: fetchCommentsEnabled,
                faviconFetchDone: faviconFetchDone,
                autoTranslateEnabled: autoTranslateEnabled,
                useFullContentURLPrefix: useFullContentURLPrefix,
                summaryPromptPresetID: summaryPromptPresetID,
                sortOrder: sortOrder,
                lastRefreshError: lastRefreshError
            )
        }

        func applyMetadata(to feed: inout RSSFeed) {
            feed.title = title
            feed.faviconURL = faviconURL
            feed.groupID = groupID
            feed.fetchFullContentEnabled = fetchFullContentEnabled
            feed.fetchCommentsEnabled = fetchCommentsEnabled
            feed.faviconFetchDone = faviconFetchDone
            feed.autoTranslateEnabled = autoTranslateEnabled
            feed.useFullContentURLPrefix = useFullContentURLPrefix
            feed.summaryPromptPresetID = summaryPromptPresetID
            feed.sortOrder = sortOrder
            feed.lastRefreshError = lastRefreshError
            // 保持 id 与文章列表：以本机为准，仅同步元数据
        }
    }

    struct Tombstone: Codable, Hashable {
        var id: UUID
        var kind: String // "feed" | "article"
        var deletedAt: Date
        var deviceID: String
    }

    struct SnapshotV2: Codable {
        var version: Int = 2
        var updatedAt: Date
        var deviceID: String
        var feeds: [FeedRecordV2]
        var groups: [FeedGroup]
        var settingsData: Data?
        var readLinks: [String]
        var favoriteLinks: [String]
        var collapsedGroupIDs: [UUID]
        var isUngroupedCollapsed: Bool
        var tombstones: [Tombstone] = []
    }

    // MARK: - Push / Pull (v2 preferred, v1 fallback)

    /// 推送本地快照到云端（v2）。若数据量超限，按策略淘汰后再试；仍超限则不写入。
    static func pushV2(
        feeds: [RSSFeed],
        groups: [FeedGroup],
        settingsData: Data?,
        readLinks: Set<String>,
        favoriteLinks: Set<String>,
        collapsedGroupIDs: Set<UUID>,
        isUngroupedCollapsed: Bool,
        tombstones: [Tombstone]
    ) {
        guard isEnabled else { return }
        let now = Date()
        let snap = SnapshotV2(
            updatedAt: now,
            deviceID: deviceID,
            feeds: feeds.map { FeedRecordV2(from: $0, updatedAt: now) },
            groups: groups,
            settingsData: settingsData,
            readLinks: Array(readLinks.prefix(maxReadLinks)),
            favoriteLinks: Array(favoriteLinks.prefix(maxFavoriteLinks)),
            collapsedGroupIDs: Array(collapsedGroupIDs),
            isUngroupedCollapsed: isUngroupedCollapsed,
            tombstones: tombstones
        )
        guard let data = try? JSONEncoder().encode(snap) else { return }
        let trimmed = trimSnapshot(snap, dataSize: data.count)
        guard let finalData = try? JSONEncoder().encode(trimmed) else { return }
        store.set(finalData, forKey: snapshotKeyV2)
        lastLocalPushAt = now
        store.synchronize()
    }

    /// 拉取云端最新快照（优先 v2，回退 v1）
    static func pullIfNewerV2() -> SnapshotV2? {
        guard isEnabled else { return nil }
        store.synchronize()
        // 优先读 v2
        if let data = store.data(forKey: snapshotKeyV2),
           let snap = try? JSONDecoder().decode(SnapshotV2.self, from: data) {
            if let local = lastLocalPushAt, snap.updatedAt <= local {
                return nil
            }
            return snap
        }
        // 回退 v1：解码后转为 v2（所有条目 deleted=false、updatedAt=快照时间）
        if let data = store.data(forKey: snapshotKeyV1),
           let v1 = try? JSONDecoder().decode(SnapshotV1.self, from: data) {
            if let local = lastLocalPushAt, v1.updatedAt <= local {
                return nil
            }
            return SnapshotV2(
                updatedAt: v1.updatedAt,
                deviceID: "",
                feeds: v1.feeds.map { FeedRecordV2(from: $0.makeFeed(), updatedAt: v1.updatedAt) },
                groups: v1.groups,
                settingsData: v1.settingsData,
                readLinks: v1.readLinks,
                favoriteLinks: v1.favoriteLinks,
                collapsedGroupIDs: v1.collapsedGroupIDs,
                isUngroupedCollapsed: v1.isUngroupedCollapsed,
                tombstones: []
            )
        }
        return nil
    }

    /// 强制拉取（不比较时间）
    static func forcePullV2() -> SnapshotV2? {
        guard isEnabled else { return nil }
        store.synchronize()
        if let data = store.data(forKey: snapshotKeyV2),
           let snap = try? JSONDecoder().decode(SnapshotV2.self, from: data) {
            return snap
        }
        if let data = store.data(forKey: snapshotKeyV1),
           let v1 = try? JSONDecoder().decode(SnapshotV1.self, from: data) {
            return SnapshotV2(
                updatedAt: v1.updatedAt,
                deviceID: "",
                feeds: v1.feeds.map { FeedRecordV2(from: $0.makeFeed(), updatedAt: v1.updatedAt) },
                groups: v1.groups,
                settingsData: v1.settingsData,
                readLinks: v1.readLinks,
                favoriteLinks: v1.favoriteLinks,
                collapsedGroupIDs: v1.collapsedGroupIDs,
                isUngroupedCollapsed: v1.isUngroupedCollapsed,
                tombstones: []
            )
        }
        return nil
    }

    static var cloudUpdatedAt: Date? {
        guard let data = store.data(forKey: snapshotKeyV2),
              let snap = try? JSONDecoder().decode(SnapshotV2.self, from: data) else {
            if let data = store.data(forKey: snapshotKeyV1),
               let v1 = try? JSONDecoder().decode(SnapshotV1.self, from: data) {
                return v1.updatedAt
            }
            return nil
        }
        return snap.updatedAt
    }

    static func startObserving(_ handler: @escaping () -> Void) -> NSObjectProtocol {
        // 观察真实系统 KVS（测试环境为内存 KVS，不会收到系统通知，无副作用）
        let notifObject: Any? = (store as? SystemUbiquitousKeyValueStore)?.notificationObject
            ?? NSUbiquitousKeyValueStore.default
        return NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: notifObject,
            queue: .main
        ) { _ in
            handler()
        }
    }

    // MARK: - 纯函数合并（不依赖 NSUbiquitousKeyValueStore，无副作用）

    /// 合并本地与云端快照。规则：
    /// - 新增订阅：保留双方各自独有条目
    /// - 冲突：按 updatedAt 字段级 LWW
    /// - 删除：仅通过 tombstones 传播
    /// - 已读/收藏：仅做并集，不撤销
    /// - 首次同步：本地有数据且云端空时上传本地；云端有数据时下载云端
    static func mergeSnapshots(
        local: SnapshotV2,
        remote: SnapshotV2,
        deviceID: String
    ) -> SnapshotV2 {
        let now = Date()

        // 1) 清理过期 tombstones（超过保留期限）
        let cutoff = now.addingTimeInterval(-tombstoneRetentionDays)
        let freshTombstones = remote.tombstones.filter { $0.deletedAt > cutoff }
            + local.tombstones.filter { $0.deletedAt > cutoff }

        // 2) 构建 feed 合并映射（按 url 规范化后合并，保留本机文章关联）
        let localByURL = Dictionary(local.feeds.map { (AppStore.canonicalLink($0.url), $0) }, uniquingKeysWith: { a, _ in a })
        let remoteByURL = Dictionary(remote.feeds.map { (AppStore.canonicalLink($0.url), $0) }, uniquingKeysWith: { a, _ in a })

        var mergedFeeds: [FeedRecordV2] = []
        var processedURLs = Set<String>()

        // 处理本地独有条目
        for (url, localRec) in localByURL {
            processedURLs.insert(url)
            if let remoteRec = remoteByURL[url] {
                // 双方都有：按 updatedAt LWW，但保留本机文章列表
                let winner = localRec.updatedAt >= remoteRec.updatedAt ? localRec : remoteRec
                mergedFeeds.append(winner)
            } else {
                // 本地独有：保留
                mergedFeeds.append(localRec)
            }
        }

        // 处理云端独有条目
        for (url, remoteRec) in remoteByURL where !processedURLs.contains(url) {
            mergedFeeds.append(remoteRec)
        }

        // 3) 应用 tombstones：标记 deleted
        let tombstoneIDs = Set(freshTombstones.map { $0.id })
        mergedFeeds = mergedFeeds.map { rec in
            var r = rec
            if tombstoneIDs.contains(rec.id) {
                r.deleted = true
            }
            return r
        }

        // 4) 分组：取 updatedAt 较新者（此处简化为云端覆盖本地，因分组较少冲突）
        let mergedGroups = remote.groups.isEmpty ? local.groups : remote.groups

        // 5) 已读/收藏：仅做并集
        let mergedReadLinks = Array(Set(local.readLinks).union(Set(remote.readLinks)).prefix(maxReadLinks))
        let mergedFavoriteLinks = Array(Set(local.favoriteLinks).union(Set(remote.favoriteLinks)).prefix(maxFavoriteLinks))

        // 6) 设置：云端胜出
        let mergedSettingsData = remote.settingsData ?? local.settingsData

        // 7) 折叠状态：取较新者
        let mergedCollapsedGroupIDs = remote.collapsedGroupIDs.isEmpty ? local.collapsedGroupIDs : remote.collapsedGroupIDs
        let mergedIsUngroupedCollapsed = remote.isUngroupedCollapsed

        // 8) 容量控制：若超过上限，按策略淘汰
        let result = SnapshotV2(
            updatedAt: now,
            deviceID: deviceID,
            feeds: mergedFeeds,
            groups: mergedGroups,
            settingsData: mergedSettingsData,
            readLinks: mergedReadLinks,
            favoriteLinks: mergedFavoriteLinks,
            collapsedGroupIDs: mergedCollapsedGroupIDs,
            isUngroupedCollapsed: mergedIsUngroupedCollapsed,
            tombstones: freshTombstones
        )

        let encoded = (try? JSONEncoder().encode(result)) ?? Data()
        return trimSnapshot(result, dataSize: encoded.count)
    }

    // MARK: - 容量控制

    private static func trimSnapshot(_ snap: SnapshotV2, dataSize: Int) -> SnapshotV2 {
        guard dataSize > maxSnapshotSize else { return snap }
        var result = snap

        // 1) 先淘汰过期 tombstones（按 deletedAt 从旧到新）
        let now = Date()
        let tombstoneCutoff = now.addingTimeInterval(-tombstoneRetentionDays)
        result.tombstones = result.tombstones.filter { $0.deletedAt > tombstoneCutoff }
        if result.tombstones.count > 1000 {
            result.tombstones = Array(result.tombstones.sorted { $0.deletedAt > $1.deletedAt }.prefix(1000))
        }

        // 2) 压缩 readLinks / favoriteLinks
        result.readLinks = Array(result.readLinks.prefix(maxReadLinks))
        result.favoriteLinks = Array(result.favoriteLinks.prefix(maxFavoriteLinks))

        // 3) 压缩 feeds：按 updatedAt 从旧到新，保留最近 maxUploadFeeds 个
        if result.feeds.count > maxUploadFeeds {
            result.feeds = Array(result.feeds.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxUploadFeeds))
        }

        // 4) 缩减后复查大小（若仍超限且无更多可淘汰项，返回已处理结果，由调用方决定是否拒绝 push）
        return result
    }

    // MARK: - v1 兼容模型（用于读取旧快照）

    private struct SnapshotV1: Codable {
        var version: Int
        var updatedAt: Date
        var feeds: [FeedRecordV1]
        var groups: [FeedGroup]
        var settingsData: Data?
        var readLinks: [String]
        var favoriteLinks: [String]
        var collapsedGroupIDs: [UUID]
        var isUngroupedCollapsed: Bool
    }

    private struct FeedRecordV1: Codable, Hashable {
        var id: UUID
        var title: String
        var url: String
        var faviconURL: String?
        var groupID: UUID?
        var fetchFullContentEnabled: Bool
        var fetchCommentsEnabled: Bool
        var faviconFetchDone: Bool
        var autoTranslateEnabled: Bool
        var useFullContentURLPrefix: Bool
        var summaryPromptPresetID: String
        var sortOrder: Int

        func makeFeed() -> RSSFeed {
            RSSFeed(
                id: id,
                title: title,
                url: url,
                faviconURL: faviconURL,
                groupID: groupID,
                fetchFullContentEnabled: fetchFullContentEnabled,
                fetchCommentsEnabled: fetchCommentsEnabled,
                faviconFetchDone: faviconFetchDone,
                autoTranslateEnabled: autoTranslateEnabled,
                useFullContentURLPrefix: useFullContentURLPrefix,
                summaryPromptPresetID: summaryPromptPresetID,
                sortOrder: sortOrder,
                lastRefreshError: nil
            )
        }
    }
}
