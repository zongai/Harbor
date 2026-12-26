import Foundation
import CryptoKit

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
        /// "feed" | "group"
        var kind: String
        var deletedAt: Date
        var deviceID: String
        /// 规范化 URL（feed）或 group UUID 字符串；旧快照可能为空
        var key: String?

        init(id: UUID, kind: String, deletedAt: Date, deviceID: String, key: String? = nil) {
            self.id = id
            self.kind = kind
            self.deletedAt = deletedAt
            self.deviceID = deviceID
            self.key = key
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            kind = try c.decode(String.self, forKey: .kind)
            deletedAt = try c.decode(Date.self, forKey: .deletedAt)
            deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
            key = try c.decodeIfPresent(String.self, forKey: .key)
        }

        enum CodingKeys: String, CodingKey { case id, kind, deletedAt, deviceID, key }
    }

    /// 已读/收藏可传播 false 的状态项
    struct FlagEntry: Codable, Hashable {
        var link: String
        var value: Bool
        var updatedAt: Date
    }

    struct SnapshotV2: Codable {
        var version: Int = 2
        /// 结构版本：>=3 起订阅无记录时间戳视为 distantPast；旧包解码后馈时间会被压成 distantPast
        var structureVersion: Int = 4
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
        /// 带时间戳的已读状态（可含 false）；缺省时回退 readLinks 并集
        var readFlags: [FlagEntry] = []
        /// 带时间戳的收藏状态（可含 false）
        var favoriteFlags: [FlagEntry] = []
        /// 推送被拒绝（超容量）时由协调器读取展示
        var capacityExceeded: Bool = false
        /// 设置包最后因用户操作变更的时间；nil/缺省按 distantPast
        var settingsUpdatedAt: Date? = nil
        /// 折叠状态最后用户变更时间
        var collapsedUpdatedAt: Date? = nil

        enum CodingKeys: String, CodingKey {
            case version, structureVersion, updatedAt, deviceID, feeds, groups, settingsData
            case readLinks, favoriteLinks, collapsedGroupIDs, isUngroupedCollapsed
            case tombstones, readFlags, favoriteFlags, capacityExceeded, settingsUpdatedAt, collapsedUpdatedAt
        }

        init(
            version: Int = 2,
            structureVersion: Int = 4,
            updatedAt: Date,
            deviceID: String,
            feeds: [FeedRecordV2],
            groups: [FeedGroup],
            settingsData: Data?,
            readLinks: [String],
            favoriteLinks: [String],
            collapsedGroupIDs: [UUID],
            isUngroupedCollapsed: Bool,
            tombstones: [Tombstone] = [],
            readFlags: [FlagEntry] = [],
            favoriteFlags: [FlagEntry] = [],
            capacityExceeded: Bool = false,
            settingsUpdatedAt: Date? = nil,
            collapsedUpdatedAt: Date? = nil
        ) {
            self.version = version
            self.structureVersion = structureVersion
            self.updatedAt = updatedAt
            self.deviceID = deviceID
            self.feeds = feeds
            self.groups = groups
            self.settingsData = settingsData
            self.readLinks = readLinks
            self.favoriteLinks = favoriteLinks
            self.collapsedGroupIDs = collapsedGroupIDs
            self.isUngroupedCollapsed = isUngroupedCollapsed
            self.tombstones = tombstones
            self.readFlags = readFlags
            self.favoriteFlags = favoriteFlags
            self.capacityExceeded = capacityExceeded
            self.settingsUpdatedAt = settingsUpdatedAt
            self.collapsedUpdatedAt = collapsedUpdatedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
            structureVersion = try c.decodeIfPresent(Int.self, forKey: .structureVersion) ?? 2
            updatedAt = try c.decode(Date.self, forKey: .updatedAt)
            deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
            feeds = try c.decodeIfPresent([FeedRecordV2].self, forKey: .feeds) ?? []
            groups = try c.decodeIfPresent([FeedGroup].self, forKey: .groups) ?? []
            settingsData = try c.decodeIfPresent(Data.self, forKey: .settingsData)
            readLinks = try c.decodeIfPresent([String].self, forKey: .readLinks) ?? []
            favoriteLinks = try c.decodeIfPresent([String].self, forKey: .favoriteLinks) ?? []
            collapsedGroupIDs = try c.decodeIfPresent([UUID].self, forKey: .collapsedGroupIDs) ?? []
            isUngroupedCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isUngroupedCollapsed) ?? false
            tombstones = try c.decodeIfPresent([Tombstone].self, forKey: .tombstones) ?? []
            readFlags = try c.decodeIfPresent([FlagEntry].self, forKey: .readFlags) ?? []
            favoriteFlags = try c.decodeIfPresent([FlagEntry].self, forKey: .favoriteFlags) ?? []
            capacityExceeded = try c.decodeIfPresent(Bool.self, forKey: .capacityExceeded) ?? false
            settingsUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .settingsUpdatedAt)
            collapsedUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .collapsedUpdatedAt)
        }
    }

    
    /// 旧结构版本（无 structureVersion 或 <3）的订阅时间戳按 distantPast 处理
    static func normalizeLegacyTimestamps(_ snap: SnapshotV2) -> SnapshotV2 {
        guard snap.structureVersion < 3 else { return snap }
        var s = snap
        s.feeds = s.feeds.map { f in
            var x = f
            x.updatedAt = .distantPast
            return x
        }
        return s
    }

    
    // MARK: - 本机设置/折叠时间戳（仅用户操作推进；应用远端不更新）

    private static let settingsUpdatedAtKey = "harbor.sync.settingsUpdatedAt"
    private static let collapsedUpdatedAtKey = "harbor.sync.collapsedUpdatedAt"
    private static let lastPushedSettingsHashKey = "harbor.sync.lastSettingsContentHash"

    static var localSettingsUpdatedAt: Date {
        get {
            let ti = AppStorageEnvironment.defaults.double(forKey: settingsUpdatedAtKey)
            return ti > 0 ? Date(timeIntervalSince1970: ti) : .distantPast
        }
        set {
            AppStorageEnvironment.defaults.set(newValue.timeIntervalSince1970, forKey: settingsUpdatedAtKey)
        }
    }

    static var localCollapsedUpdatedAt: Date {
        get {
            let ti = AppStorageEnvironment.defaults.double(forKey: collapsedUpdatedAtKey)
            return ti > 0 ? Date(timeIntervalSince1970: ti) : .distantPast
        }
        set {
            AppStorageEnvironment.defaults.set(newValue.timeIntervalSince1970, forKey: collapsedUpdatedAtKey)
        }
    }

    /// 用户改设置且内容相对上次哈希有变时更新时间戳
    static func noteLocalSettingsChanged(encoded: Data) {
        let hash = String(encoded.count) + ":" + String(encoded.prefix(64).base64EncodedString())
        let prev = AppStorageEnvironment.defaults.string(forKey: lastPushedSettingsHashKey)
        if prev != hash {
            AppStorageEnvironment.defaults.set(hash, forKey: lastPushedSettingsHashKey)
            localSettingsUpdatedAt = Date()
        }
    }

    static func noteLocalCollapsedChanged() {
        localCollapsedUpdatedAt = Date()
    }

    // MARK: - Push / Pull (v2 preferred, v1 fallback)

    /// 最近一次推送是否因容量被拒绝（设置页提示）
    private static let capacityExceededKey = "harbor.sync.capacityExceeded"

    static var lastPushRejectedForCapacity: Bool {
        get { AppStorageEnvironment.defaults.bool(forKey: capacityExceededKey) }
        set { AppStorageEnvironment.defaults.set(newValue, forKey: capacityExceededKey) }
    }

    /// 从 SyncMeta 构造推送用记录时间与墓碑
    static func feedUpdatedAt(canonicalURL: String, fallback: Date = .distantPast) -> Date {
        let meta = SyncMetaStore.load()
        return meta.feeds[canonicalURL]?.updatedAt ?? fallback
    }

    static func snapshotTombstonesFromMeta() -> [Tombstone] {
        SyncMetaStore.currentTombstones().map { t in
            Tombstone(
                id: UUID(uuidString: t.key) ?? UUID(),
                kind: t.kind,
                deletedAt: t.deletedAt,
                deviceID: t.deviceID,
                key: t.key
            )
        }
    }

    static func flagEntriesFromMeta() -> (read: [FlagEntry], favorite: [FlagEntry]) {
        let meta = SyncMetaStore.load()
        let read = meta.read.map { FlagEntry(link: $0.key, value: $0.value.value, updatedAt: $0.value.updatedAt) }
        let fav = meta.favorite.map { FlagEntry(link: $0.key, value: $0.value.value, updatedAt: $0.value.updatedAt) }
        return (read, fav)
    }

    /// 推送本地快照到云端（v2）。超限淘汰后仍超限则 **不写入** 并置 capacity 标志。
    /// - Returns: 是否成功写入
    @discardableResult
    static func pushV2(
        feeds: [RSSFeed],
        groups: [FeedGroup],
        settingsData: Data?,
        readLinks: Set<String>,
        favoriteLinks: Set<String>,
        collapsedGroupIDs: Set<UUID>,
        isUngroupedCollapsed: Bool,
        tombstones: [Tombstone]? = nil,
        settingsUpdatedAt: Date? = nil,
        collapsedUpdatedAt: Date? = nil
    ) -> Bool {
        guard isEnabled else { return false }
        let now = Date()
        let meta = SyncMetaStore.load()
        let feedRecords: [FeedRecordV2] = feeds.map { feed in
            let key = AppStore.canonicalLink(feed.url)
            // R02：无记录一律 distantPast，禁止用推送时刻污染时间戳
            let ts = meta.feeds[key]?.updatedAt ?? .distantPast
            return FeedRecordV2(from: feed, updatedAt: ts, deleted: false)
        }
        let tombs = tombstones ?? snapshotTombstonesFromMeta()
        let flags = flagEntriesFromMeta()
        // R04：上传集合 = meta 标记 ∪ 历史集合（历史按 distantPast）
        var readByKey: [String: FlagEntry] = [:]
        for e in flags.read {
            let k = AppStore.canonicalLink(e.link)
            guard !k.isEmpty else { continue }
            readByKey[k] = FlagEntry(link: k, value: e.value, updatedAt: e.updatedAt)
        }
        for link in readLinks {
            let k = AppStore.canonicalLink(link)
            guard !k.isEmpty, readByKey[k] == nil else { continue }
            readByKey[k] = FlagEntry(link: k, value: true, updatedAt: .distantPast)
        }
        var favByKey: [String: FlagEntry] = [:]
        for e in flags.favorite {
            let k = AppStore.canonicalLink(e.link)
            guard !k.isEmpty else { continue }
            favByKey[k] = FlagEntry(link: k, value: e.value, updatedAt: e.updatedAt)
        }
        for link in favoriteLinks {
            let k = AppStore.canonicalLink(link)
            guard !k.isEmpty, favByKey[k] == nil else { continue }
            favByKey[k] = FlagEntry(link: k, value: true, updatedAt: .distantPast)
        }
        // 容量：flags 用 compact 键，readLinks 仅由 true flags 推导（不双份长 URL）
        var readFlags = readByKey.values.map {
            FlagEntry(link: compactLinkKey($0.link), value: $0.value, updatedAt: $0.updatedAt)
        }
        var favFlags = favByKey.values.map {
            FlagEntry(link: compactLinkKey($0.link), value: $0.value, updatedAt: $0.updatedAt)
        }
        let trueReads = readFlags.filter(\.value).map(\.link)
        let trueFavs = favFlags.filter(\.value).map(\.link)

        var snap = SnapshotV2(
            updatedAt: now,
            deviceID: deviceID,
            feeds: feedRecords,
            groups: groups,
            settingsData: settingsData,
            readLinks: Array(trueReads.prefix(maxReadLinks)),
            favoriteLinks: Array(trueFavs.prefix(maxFavoriteLinks)),
            collapsedGroupIDs: Array(collapsedGroupIDs),
            isUngroupedCollapsed: isUngroupedCollapsed,
            tombstones: tombs,
            readFlags: readFlags,
            favoriteFlags: favFlags,
            settingsUpdatedAt: settingsUpdatedAt,
            collapsedUpdatedAt: collapsedUpdatedAt
        )
        guard let data = try? JSONEncoder().encode(snap) else { return false }
        snap = trimSnapshotUntilFits(snap, initialSize: data.count)
        guard let finalData = try? JSONEncoder().encode(snap) else { return false }
        if finalData.count > maxSnapshotSize {
            // 仍超限：再砍 flags 至极小
            snap.readFlags = Array(snap.readFlags.sorted { $0.updatedAt > $1.updatedAt }.prefix(100))
            snap.favoriteFlags = Array(snap.favoriteFlags.sorted { $0.updatedAt > $1.updatedAt }.prefix(100))
            snap.readLinks = snap.readFlags.filter(\.value).map(\.link)
            snap.favoriteLinks = snap.favoriteFlags.filter(\.value).map(\.link)
            guard let tiny = try? JSONEncoder().encode(snap), tiny.count <= maxSnapshotSize else {
                lastPushRejectedForCapacity = true
                return false
            }
            store.set(tiny, forKey: snapshotKeyV2)
        } else {
            store.set(finalData, forKey: snapshotKeyV2)
        }
        // 写入成功后删除 v1 键
        store.removeObject(forKey: snapshotKeyV1)
        lastLocalPushAt = now
        lastPushRejectedForCapacity = false
        store.synchronize()
        SyncMetaStore.flushToDiskNow()
        return true
    }

    /// 按时间淘汰 flags/tombstones/feeds 直到编码小于上限
    private static func trimSnapshotUntilFits(_ snap: SnapshotV2, initialSize: Int) -> SnapshotV2 {
        var result = snap
        var size = initialSize
        var guardCount = 0
        while size > maxSnapshotSize && guardCount < 20 {
            result = trimSnapshot(result, dataSize: size)
            size = (try? JSONEncoder().encode(result))?.count ?? size
            // 进一步砍半
            if size > maxSnapshotSize {
                let nRead = max(50, result.readFlags.count / 2)
                let nFav = max(50, result.favoriteFlags.count / 2)
                result.readFlags = Array(result.readFlags.sorted { $0.updatedAt > $1.updatedAt }.prefix(nRead))
                result.favoriteFlags = Array(result.favoriteFlags.sorted { $0.updatedAt > $1.updatedAt }.prefix(nFav))
                result.readLinks = result.readFlags.filter(\.value).map(\.link)
                result.favoriteLinks = result.favoriteFlags.filter(\.value).map(\.link)
                size = (try? JSONEncoder().encode(result))?.count ?? size
            }
            guardCount += 1
        }
        return result
    }

    /// 拉取云端最新快照（优先 v2，回退 v1）
    static func pullIfNewerV2() -> SnapshotV2? {
        guard isEnabled else { return nil }
        store.synchronize()
        if let data = store.data(forKey: snapshotKeyV2),
           let snap = try? JSONDecoder().decode(SnapshotV2.self, from: data) {
            if let local = lastLocalPushAt, snap.updatedAt <= local {
                return nil
            }
            return normalizeLegacyTimestamps(snap)
        }
        if let data = store.data(forKey: snapshotKeyV1),
           let v1 = try? JSONDecoder().decode(SnapshotV1.self, from: data) {
            if let local = lastLocalPushAt, v1.updatedAt <= local {
                return nil
            }
            return upgradeV1(v1)
        }
        return nil
    }

    /// 强制拉取（不比较时间）
    static func forcePullV2() -> SnapshotV2? {
        guard isEnabled else { return nil }
        store.synchronize()
        if let data = store.data(forKey: snapshotKeyV2),
           let snap = try? JSONDecoder().decode(SnapshotV2.self, from: data) {
            return normalizeLegacyTimestamps(snap)
        }
        if let data = store.data(forKey: snapshotKeyV1),
           let v1 = try? JSONDecoder().decode(SnapshotV1.self, from: data) {
            return normalizeLegacyTimestamps(upgradeV1(v1))
        }
        return nil
    }

    private static func upgradeV1(_ v1: SnapshotV1) -> SnapshotV2 {
        SnapshotV2(
            updatedAt: v1.updatedAt,
            deviceID: "",
            feeds: v1.feeds.map { FeedRecordV2(from: $0.makeFeed(), updatedAt: v1.updatedAt) },
            groups: v1.groups,
            settingsData: v1.settingsData,
            readLinks: v1.readLinks,
            favoriteLinks: v1.favoriteLinks,
            collapsedGroupIDs: v1.collapsedGroupIDs,
            isUngroupedCollapsed: v1.isUngroupedCollapsed,
            tombstones: [],
            readFlags: v1.readLinks.map { FlagEntry(link: $0, value: true, updatedAt: v1.updatedAt) },
            favoriteFlags: v1.favoriteLinks.map { FlagEntry(link: $0, value: true, updatedAt: v1.updatedAt) }
        )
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
        let notifObject: Any? = (store as? SystemUbiquitousKeyValueStore)?.notificationObject
            ?? NSUbiquitousKeyValueStore.default
        return NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: notifObject,
            queue: .main
        ) { note in
            if let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int {
                if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    lastPushRejectedForCapacity = true
                }
            }
            handler()
        }
    }

    static func stopObserving(_ token: NSObjectProtocol?) {
        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }

        /// 规范化链接的 SHA-256 前 16 个十六进制字符（容量压缩）
    static func compactLinkKey(_ canonical: String) -> String {
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 纯函数合并

    /// 合并本地与云端快照（无 I/O）。幂等、交换律在同输入下成立。
    static func mergeSnapshots(
        local: SnapshotV2,
        remote: SnapshotV2,
        deviceID: String
    ) -> SnapshotV2 {
        let local = normalizeLegacyTimestamps(local)
        let remote = normalizeLegacyTimestamps(remote)
        let now = Date()
        let cutoff = now.addingTimeInterval(-tombstoneRetentionDays)

        // 墓碑按 key 去重，保留较新 deletedAt
        var tombByKey: [String: Tombstone] = [:]
        for t in local.tombstones + remote.tombstones {
            guard t.deletedAt > cutoff else { continue }
            let k = t.key ?? t.id.uuidString
            if let old = tombByKey[k] {
                if t.deletedAt > old.deletedAt { tombByKey[k] = t }
            } else {
                tombByKey[k] = t
            }
        }

        let localByURL = Dictionary(local.feeds.map { (AppStore.canonicalLink($0.url), $0) }, uniquingKeysWith: { a, b in
            a.updatedAt >= b.updatedAt ? a : b
        })
        let remoteByURL = Dictionary(remote.feeds.map { (AppStore.canonicalLink($0.url), $0) }, uniquingKeysWith: { a, b in
            a.updatedAt >= b.updatedAt ? a : b
        })

        var mergedFeeds: [FeedRecordV2] = []
        var urls = Set(localByURL.keys).union(remoteByURL.keys)
        for url in urls.sorted() {
            let l = localByURL[url]
            let r = remoteByURL[url]
            if let tomb = tombByKey[url], tomb.kind == "feed" {
                // 墓碑优先（D6）；若实体 updatedAt 更新于 deletedAt 则视为重加
                let entityAt = max(l?.updatedAt ?? .distantPast, r?.updatedAt ?? .distantPast)
                if entityAt > tomb.deletedAt {
                    // 重新添加：保留较新元数据
                    if let l, let r {
                        mergedFeeds.append(l.updatedAt >= r.updatedAt ? l : r)
                    } else if let l {
                        mergedFeeds.append(l)
                    } else if let r {
                        mergedFeeds.append(r)
                    }
                } else {
                    var dead = (l ?? r)!
                    dead.deleted = true
                    dead.updatedAt = tomb.deletedAt
                    mergedFeeds.append(dead)
                }
                continue
            }
            if let l, let r {
                mergedFeeds.append(l.updatedAt >= r.updatedAt ? l : r)
            } else if let l {
                mergedFeeds.append(l)
            } else if let r {
                mergedFeeds.append(r)
            }
        }
        mergedFeeds.sort { $0.sortOrder < $1.sortOrder || ($0.sortOrder == $1.sortOrder && $0.url < $1.url) }

        // 分组：按 id LWW（名称/排序用 SyncMeta 时间；无记录按 distantPast）
        let groupMeta = SyncMetaStore.load().groups
        func groupTime(_ id: UUID) -> Date {
            groupMeta[id.uuidString]?.nameUpdatedAt ?? .distantPast
        }
        var groupMap: [UUID: FeedGroup] = [:]
        let localG = Dictionary(uniqueKeysWithValues: local.groups.map { ($0.id, $0) })
        let remoteG = Dictionary(uniqueKeysWithValues: remote.groups.map { ($0.id, $0) })
        for id in Set(localG.keys).union(remoteG.keys) {
            if let tomb = tombByKey[id.uuidString], tomb.kind == "group" {
                let entityAt = max(
                    localG[id].map { groupTime($0.id) } ?? .distantPast,
                    remoteG[id].map { groupTime($0.id) } ?? .distantPast
                )
                if entityAt <= tomb.deletedAt {
                    continue // 删除生效
                }
            }
            if let l = localG[id], let r = remoteG[id] {
                // 名称/排序：取较新一侧整组（时间来自 meta；两侧相同则偏 local）
                groupMap[id] = groupTime(l.id) >= groupTime(r.id) ? l : r
            } else if let l = localG[id] {
                groupMap[id] = l
            } else if let r = remoteG[id] {
                groupMap[id] = r
            }
        }
        // 清理仍被墓碑覆盖的分组
        for t in tombByKey.values where t.kind == "group" {
            if let id = UUID(uuidString: t.key ?? t.id.uuidString) {
                let entityAt = groupMap[id].map { groupTime($0.id) } ?? .distantPast
                if entityAt <= t.deletedAt {
                    groupMap.removeValue(forKey: id)
                }
            }
        }

        let mergedGroups = groupMap.values.sorted { $0.sortOrder < $1.sortOrder || ($0.sortOrder == $1.sortOrder && $0.name < $1.name) }

        // 已读 / 收藏：Flag LWW，相等偏 true（D3）
        func flagKey(_ link: String) -> String {
            let c = AppStore.canonicalLink(link)
            guard !c.isEmpty else { return "" }
            // 已是 16 位 hex 压缩键则原样使用
            if c.count == 16, c.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdef").contains($0) }) {
                return c
            }
            return compactLinkKey(c)
        }
        func mergeFlags(local: [FlagEntry], remote: [FlagEntry], legacyTrue: [String]) -> [FlagEntry] {
            var map: [String: FlagEntry] = [:]
            for link in legacyTrue {
                let key = flagKey(link)
                guard !key.isEmpty else { continue }
                map[key] = FlagEntry(link: key, value: true, updatedAt: .distantPast)
            }
            for e in local + remote {
                let key = flagKey(e.link)
                guard !key.isEmpty else { continue }
                if let old = map[key] {
                    if e.updatedAt > old.updatedAt {
                        map[key] = FlagEntry(link: key, value: e.value, updatedAt: e.updatedAt)
                    } else if e.updatedAt == old.updatedAt {
                        map[key] = FlagEntry(link: key, value: old.value || e.value, updatedAt: e.updatedAt)
                    }
                } else {
                    map[key] = FlagEntry(link: key, value: e.value, updatedAt: e.updatedAt)
                }
            }
            return Array(map.values)
        }
        let mergedReadFlags = mergeFlags(local: local.readFlags, remote: remote.readFlags, legacyTrue: local.readLinks + remote.readLinks)
        let mergedFavFlags = mergeFlags(local: local.favoriteFlags, remote: remote.favoriteFlags, legacyTrue: local.favoriteLinks + remote.favoriteLinks)

        // R03：设置按 settingsUpdatedAt LWW；无时间戳按 distantPast
        // 全新安装（本机无订阅且无本地设置时间）接收云端设置
        let localSettingsAt = local.settingsUpdatedAt ?? .distantPast
        let remoteSettingsAt = remote.settingsUpdatedAt ?? .distantPast
        let localIsFreshInstall = local.feeds.filter { !$0.deleted }.isEmpty && localSettingsAt == .distantPast
        let mergedSettings: Data?
        let mergedSettingsAt: Date?
        if localIsFreshInstall, remote.settingsData != nil {
            mergedSettings = remote.settingsData
            mergedSettingsAt = remote.settingsUpdatedAt
        } else if remoteSettingsAt > localSettingsAt {
            mergedSettings = remote.settingsData ?? local.settingsData
            mergedSettingsAt = remote.settingsUpdatedAt ?? local.settingsUpdatedAt
        } else if localSettingsAt > remoteSettingsAt {
            mergedSettings = local.settingsData ?? remote.settingsData
            mergedSettingsAt = local.settingsUpdatedAt ?? remote.settingsUpdatedAt
        } else {
            // 相等：偏本机
            mergedSettings = local.settingsData ?? remote.settingsData
            mergedSettingsAt = local.settingsUpdatedAt ?? remote.settingsUpdatedAt
        }

        let localCollapsedAt = local.collapsedUpdatedAt ?? .distantPast
        let remoteCollapsedAt = remote.collapsedUpdatedAt ?? .distantPast
        let mergedCollapsed: [UUID]
        let mergedUngrouped: Bool
        let mergedCollapsedAt: Date?
        if remoteCollapsedAt > localCollapsedAt {
            mergedCollapsed = remote.collapsedGroupIDs
            mergedUngrouped = remote.isUngroupedCollapsed
            mergedCollapsedAt = remote.collapsedUpdatedAt
        } else if localCollapsedAt > remoteCollapsedAt {
            mergedCollapsed = local.collapsedGroupIDs
            mergedUngrouped = local.isUngroupedCollapsed
            mergedCollapsedAt = local.collapsedUpdatedAt
        } else {
            mergedCollapsed = local.collapsedGroupIDs.isEmpty ? remote.collapsedGroupIDs : local.collapsedGroupIDs
            mergedUngrouped = local.isUngroupedCollapsed
            mergedCollapsedAt = local.collapsedUpdatedAt ?? remote.collapsedUpdatedAt
        }

        let result = SnapshotV2(
            structureVersion: max(local.structureVersion, remote.structureVersion, 3),
            updatedAt: max(local.updatedAt, remote.updatedAt, now),
            deviceID: deviceID,
            feeds: mergedFeeds,
            groups: mergedGroups,
            settingsData: mergedSettings,
            readLinks: mergedReadFlags.filter(\.value).map(\.link),
            favoriteLinks: mergedFavFlags.filter(\.value).map(\.link),
            collapsedGroupIDs: mergedCollapsed,
            isUngroupedCollapsed: mergedUngrouped,
            tombstones: Array(tombByKey.values),
            readFlags: mergedReadFlags,
            favoriteFlags: mergedFavFlags,
            settingsUpdatedAt: mergedSettingsAt,
            collapsedUpdatedAt: mergedCollapsedAt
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

        // 2) 压缩 flags：按 updatedAt 新→旧保留
        result.readFlags = Array(result.readFlags.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxReadLinks))
        result.favoriteFlags = Array(result.favoriteFlags.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxFavoriteLinks))
        result.readLinks = result.readFlags.filter(\.value).map(\.link)
        result.favoriteLinks = result.favoriteFlags.filter(\.value).map(\.link)

        // 3) 压缩 feeds：按 updatedAt 保留最近 maxUploadFeeds
        if result.feeds.count > maxUploadFeeds {
            result.feeds = Array(result.feeds.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxUploadFeeds))
        }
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
