import Foundation

/// 本地同步元数据（修改时间、墓碑、已读/收藏状态时间戳）。
/// 独立于 feeds.json；走 AppStorageEnvironment 注入，测试不碰真实目录。
/// 仅在用户操作入口写入；应用远端快照时由 `suppressRecording` 抑制。
struct SyncMeta: Codable, Equatable {
    struct FeedMeta: Codable, Equatable {
        var updatedAt: Date
        var deletedAt: Date?
    }

    struct GroupMeta: Codable, Equatable {
        var name: String
        var nameUpdatedAt: Date
        var deletedAt: Date?
    }

    struct FlagState: Codable, Equatable {
        var value: Bool
        var updatedAt: Date
    }

    struct Tombstone: Codable, Equatable, Hashable {
        var kind: String // "feed" | "group"
        var key: String  // canonical URL or group UUID string
        var deletedAt: Date
        var deviceID: String
    }

    var version: Int = 1
    var deviceID: String
    var feeds: [String: FeedMeta] = [:]
    var groups: [String: GroupMeta] = [:]
    var read: [String: FlagState] = [:]
    var favorite: [String: FlagState] = [:]
    var tombstones: [Tombstone] = []
}

/// 同步元数据持久化与记录入口。生产路径与 UserDefaults 键不改 feeds/已读既有格式。
enum SyncMetaStore {
    private static let fileName = "sync_meta.json"
    private static let defaultsBackupKey = "harbor.sync.meta.v1"
    /// 墓碑保留期（与 F06 决定 D1 一致）
    static let tombstoneRetention: TimeInterval = 30 * 24 * 3600

    /// 应用远端合并期间为 true，禁止产生新的本地修改记录
    static var suppressRecording = false

    // R04：内存缓存 + 防抖落盘（去掉 UserDefaults 整份备份）
    private static var memoryCache: SyncMeta?
    private static var cacheDirty = false
    private static var flushWorkItem: DispatchWorkItem?
    private static let flushQueue = DispatchQueue(label: "harbor.syncmeta.flush")

    private static var fileURL: URL {
        AppStorageEnvironment.fileRoot.appendingPathComponent(fileName, isDirectory: false)
    }

        // MARK: - Load / Save

    static func load() -> SyncMeta {
        if let memoryCache { return memoryCache }
        let url = fileURL
        if let data = try? Data(contentsOf: url),
           let meta = try? JSONDecoder().decode(SyncMeta.self, from: data) {
            memoryCache = meta
            return meta
        }
        // 一次性迁移旧 UserDefaults 备份后删除
        if let data = AppStorageEnvironment.defaults.data(forKey: defaultsBackupKey),
           let meta = try? JSONDecoder().decode(SyncMeta.self, from: data) {
            memoryCache = meta
            save(meta) // 写磁盘并清 UD
            return meta
        }
        let empty = SyncMeta(deviceID: ICloudSyncService.deviceID)
        memoryCache = empty
        return empty
    }

    static func save(_ meta: SyncMeta) {
        var m = meta
        if m.deviceID.isEmpty {
            m.deviceID = ICloudSyncService.deviceID
        }
        m = pruneExpired(m, now: Date())
        memoryCache = m
        cacheDirty = true
        scheduleDebouncedFlush()
    }

    private static func scheduleDebouncedFlush() {
        flushWorkItem?.cancel()
        let work = DispatchWorkItem { flushToDiskNow() }
        flushWorkItem = work
        flushQueue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// 进后台或关键路径强制落盘
    static func flushToDiskNow() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        guard cacheDirty, var m = memoryCache else { return }
        m = pruneExpired(m, now: Date())
        memoryCache = m
        guard let data = try? JSONEncoder().encode(m) else { return }
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        AppStorageEnvironment.defaults.removeObject(forKey: defaultsBackupKey)
        cacheDirty = false
    }

    static func pruneExpired(_ meta: SyncMeta, now: Date) -> SyncMeta {
        var m = meta
        let cutoff = now.addingTimeInterval(-tombstoneRetention)
        m.tombstones = m.tombstones.filter { $0.deletedAt > cutoff }
        for (k, v) in m.feeds {
            if let d = v.deletedAt, d <= cutoff {
                m.feeds.removeValue(forKey: k)
            }
        }
        for (k, v) in m.groups {
            if let d = v.deletedAt, d <= cutoff {
                m.groups.removeValue(forKey: k)
            }
        }
        return m
    }

    // MARK: - Recording (no-op when suppressRecording)

    private static func mutate(_ body: (inout SyncMeta) -> Void) {
        guard !suppressRecording else { return }
        var meta = load()
        body(&meta)
        save(meta)
    }

    /// 订阅新增或元数据修改（标题、分组、开关等）
    static func recordFeedUpsert(canonicalURL: String, at date: Date = Date()) {
        let key = canonicalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        mutate { meta in
            var fm = meta.feeds[key] ?? SyncMeta.FeedMeta(updatedAt: date, deletedAt: nil)
            fm.updatedAt = date
            fm.deletedAt = nil
            meta.feeds[key] = fm
            meta.tombstones.removeAll { $0.kind == "feed" && $0.key == key }
        }
    }

    /// 订阅删除
    static func recordFeedDeletion(canonicalURL: String, at date: Date = Date(), allowed: Bool = true) {
        guard allowed else { return }
        let key = canonicalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        mutate { meta in
            meta.feeds[key] = SyncMeta.FeedMeta(updatedAt: date, deletedAt: date)
            let tomb = SyncMeta.Tombstone(
                kind: "feed",
                key: key,
                deletedAt: date,
                deviceID: meta.deviceID.isEmpty ? ICloudSyncService.deviceID : meta.deviceID
            )
            meta.tombstones.removeAll { $0.kind == "feed" && $0.key == key }
            meta.tombstones.append(tomb)
        }
    }

    static func recordGroupUpsert(groupID: UUID, name: String, at date: Date = Date()) {
        let key = groupID.uuidString
        mutate { meta in
            var gm = meta.groups[key] ?? SyncMeta.GroupMeta(name: name, nameUpdatedAt: date, deletedAt: nil)
            gm.name = name
            gm.nameUpdatedAt = date
            gm.deletedAt = nil
            meta.groups[key] = gm
            meta.tombstones.removeAll { $0.kind == "group" && $0.key == key }
        }
    }

    static func recordGroupDeletion(groupID: UUID, at date: Date = Date(), allowed: Bool = true) {
        guard allowed else { return }
        let key = groupID.uuidString
        mutate { meta in
            if var gm = meta.groups[key] {
                gm.deletedAt = date
                gm.nameUpdatedAt = date
                meta.groups[key] = gm
            } else {
                meta.groups[key] = SyncMeta.GroupMeta(name: "", nameUpdatedAt: date, deletedAt: date)
            }
            let tomb = SyncMeta.Tombstone(
                kind: "group",
                key: key,
                deletedAt: date,
                deviceID: meta.deviceID.isEmpty ? ICloudSyncService.deviceID : meta.deviceID
            )
            meta.tombstones.removeAll { $0.kind == "group" && $0.key == key }
            meta.tombstones.append(tomb)
        }
    }

    static func recordReadState(canonicalLink: String, value: Bool, at date: Date = Date()) {
        recordReadStates([(canonicalLink, value)], at: date)
    }

    /// 批量记录已读，单次 mutate / 防抖落盘
    static func recordReadStates(_ items: [(String, Bool)], at date: Date = Date()) {
        guard !items.isEmpty else { return }
        mutate { meta in
            for (link, value) in items {
                let key = link.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                meta.read[key] = SyncMeta.FlagState(value: value, updatedAt: date)
            }
        }
    }

    static func recordFavoriteState(canonicalLink: String, value: Bool, at date: Date = Date()) {
        let key = canonicalLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        mutate { meta in
            meta.favorite[key] = SyncMeta.FlagState(value: value, updatedAt: date)
        }
    }

    /// 供合并层读取当前墓碑（feed/group）
    static func currentTombstones() -> [SyncMeta.Tombstone] {
        pruneExpired(load(), now: Date()).tombstones
    }

    /// 测试辅助：清空当前环境中的 meta
    static func resetForTesting() {
        suppressRecording = false
        memoryCache = nil
        cacheDirty = false
        flushWorkItem?.cancel()
        flushWorkItem = nil
        let url = fileURL
        try? FileManager.default.removeItem(at: url)
        AppStorageEnvironment.defaults.removeObject(forKey: defaultsBackupKey)
    }

    // MARK: - Cloud import（应用合并结果；不受 suppressRecording 影响）

    /// 将合并胜出的订阅时间戳、墓碑原样写入本地 SyncMeta（与用户操作记录分离）
    static func applyCloudMergedState(
        feeds: [(canonicalURL: String, updatedAt: Date, deleted: Bool)],
        groups: [(id: String, name: String, nameUpdatedAt: Date, deleted: Bool)],
        tombstones: [(kind: String, key: String, deletedAt: Date, deviceID: String)],
        readFlags: [(link: String, value: Bool, updatedAt: Date)] = [],
        favoriteFlags: [(link: String, value: Bool, updatedAt: Date)] = []
    ) {
        var meta = load()
        for f in feeds {
            let key = f.canonicalURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if f.deleted {
                meta.feeds[key] = SyncMeta.FeedMeta(updatedAt: f.updatedAt, deletedAt: f.updatedAt)
            } else {
                meta.feeds[key] = SyncMeta.FeedMeta(updatedAt: f.updatedAt, deletedAt: nil)
            }
        }
        for g in groups {
            if g.deleted {
                meta.groups[g.id] = SyncMeta.GroupMeta(name: g.name, nameUpdatedAt: g.nameUpdatedAt, deletedAt: g.nameUpdatedAt)
            } else {
                meta.groups[g.id] = SyncMeta.GroupMeta(name: g.name, nameUpdatedAt: g.nameUpdatedAt, deletedAt: nil)
            }
        }
        for t in tombstones {
            meta.tombstones.removeAll { $0.kind == t.kind && $0.key == t.key }
            meta.tombstones.append(SyncMeta.Tombstone(kind: t.kind, key: t.key, deletedAt: t.deletedAt, deviceID: t.deviceID))
        }
        for r in readFlags {
            let key = r.link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            meta.read[key] = SyncMeta.FlagState(value: r.value, updatedAt: r.updatedAt)
        }
        for f in favoriteFlags {
            let key = f.link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            meta.favorite[key] = SyncMeta.FlagState(value: f.value, updatedAt: f.updatedAt)
        }
        save(meta)
    }
}
