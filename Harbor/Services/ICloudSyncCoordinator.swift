import Foundation
import SwiftUI

/// iCloud 同步协调器：拉取 → 纯函数合并 → 应用 → 推送
@MainActor
@Observable
final class ICloudSyncCoordinator {

    var isEnabled: Bool {
        ICloudSyncService.isEnabled
    }

    var iCloudLastSyncText: String = ""
    /// 容量超限提示（设置页）
    var capacityWarning: String?

    private(set) var isApplyingICloud = false
    internal(set) var feedsLoadFailed = false
    internal(set) var loadFailureMessage: String?
    private(set) var groupsLoadFailed = false

    unowned let store: AppStore

    private var iCloudObserver: NSObjectProtocol?
    private var iCloudPushTask: Task<Void, Never>?

    init(store: AppStore) {
        self.store = store
    }

    // MARK: - 启动与观察

    func start() {
        iCloudObserver = ICloudSyncService.startObserving { [weak self] in
            Task { @MainActor in
                self?.pullIfNeeded()
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            await pullIfNeeded()
            schedulePush()
            refreshStatusText()
        }
    }

    func stop() {
        ICloudSyncService.stopObserving(iCloudObserver)
        iCloudObserver = nil
        iCloudPushTask?.cancel()
        iCloudPushTask = nil
    }

    // MARK: - 推送

    enum PushKind {
        case settings
        case catalog
        case readState

        var delayNs: UInt64 {
            switch self {
            case .settings: return 500_000_000
            case .catalog: return 800_000_000
            case .readState: return 3_000_000_000
            }
        }
    }

    func schedulePush(kind: PushKind = .catalog) {
        guard isEnabled, !isApplyingICloud, !feedsLoadFailed else { return }
        iCloudPushTask?.cancel()
        let delay = kind.delayNs
        iCloudPushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            pushNow()
        }
    }

    /// 先拉取合并，再推送；超限则不写并提示
    func pushNow() {
        guard isEnabled, !isApplyingICloud, !feedsLoadFailed else { return }

        // 推送前先拉（F08）
        if let remote = ICloudSyncService.forcePullV2() {
            let localSnap = buildLocalSnapshot()
            let merged = ICloudSyncService.mergeSnapshots(
                local: localSnap,
                remote: remote,
                deviceID: ICloudSyncService.deviceID
            )
            // 仅当远端更新于本机上次推送时才应用，避免无谓写回
            if remote.updatedAt > (ICloudSyncService.lastLocalPushAt ?? .distantPast) {
                applyMerged(merged, fromRemote: remote)
            }
        }

        let settingsData = try? JSONEncoder().encode(store.makePersistedSettingsForCloud())
        let settingsAt = ICloudSyncService.localSettingsUpdatedAt
        let collapsedAt = ICloudSyncService.localCollapsedUpdatedAt
        let ok = ICloudSyncService.pushV2(
            feeds: store.feeds,
            groups: store.groups,
            settingsData: settingsData,
            readLinks: store.readArticleLinks,
            favoriteLinks: store.favoriteArticleLinks,
            collapsedGroupIDs: store.collapsedGroupIDs,
            isUngroupedCollapsed: store.isUngroupedCollapsed,
            tombstones: nil,
            settingsUpdatedAt: settingsAt == .distantPast ? nil : settingsAt,
            collapsedUpdatedAt: collapsedAt == .distantPast ? nil : collapsedAt
        )
        if !ok && ICloudSyncService.lastPushRejectedForCapacity {
            capacityWarning = "iCloud 同步数据超过容量上限，本次未上传。请减少订阅或已读记录后重试。"
        } else if ok {
            capacityWarning = nil
        }
        refreshStatusText()
    }

    // MARK: - 拉取

    func pullIfNeeded() {
        guard isEnabled, !feedsLoadFailed else { return }
        guard let snap = ICloudSyncService.pullIfNewerV2() else {
            refreshStatusText()
            return
        }
        applySnapshotV2(snap)
    }

    func forcePull() -> ICloudSyncService.SnapshotV2? {
        guard isEnabled else { return nil }
        return ICloudSyncService.forcePullV2()
    }

    func syncNow() {
        guard isEnabled else { return }
        if let snap = forcePull() {
            applySnapshotV2(snap)
        }
        pushNow()
        refreshStatusText()
    }

    // MARK: - 应用

    private func buildLocalSnapshot() -> ICloudSyncService.SnapshotV2 {
        let meta = SyncMetaStore.load()
        let flags = ICloudSyncService.flagEntriesFromMeta()
        let tombs = ICloudSyncService.snapshotTombstonesFromMeta()
        let feeds = store.feeds.map { feed -> ICloudSyncService.FeedRecordV2 in
            let key = AppStore.canonicalLink(feed.url)
            let ts = meta.feeds[key]?.updatedAt ?? .distantPast
            return ICloudSyncService.FeedRecordV2(from: feed, updatedAt: ts)
        }
        let settingsData = try? JSONEncoder().encode(store.makePersistedSettingsForCloud())
        let settingsAt = ICloudSyncService.localSettingsUpdatedAt
        return ICloudSyncService.SnapshotV2(
            updatedAt: ICloudSyncService.lastLocalPushAt ?? Date(),
            deviceID: ICloudSyncService.deviceID,
            feeds: feeds,
            groups: store.groups,
            settingsData: settingsData,
            readLinks: Array(store.readArticleLinks),
            favoriteLinks: Array(store.favoriteArticleLinks),
            collapsedGroupIDs: Array(store.collapsedGroupIDs),
            isUngroupedCollapsed: store.isUngroupedCollapsed,
            tombstones: tombs,
            readFlags: flags.read,
            favoriteFlags: flags.favorite,
            settingsUpdatedAt: settingsAt == .distantPast ? nil : settingsAt,
            collapsedUpdatedAt: {
                let c = ICloudSyncService.localCollapsedUpdatedAt
                return c == .distantPast ? nil : c
            }()
        )
    }

    private func applySnapshotV2(_ snap: ICloudSyncService.SnapshotV2) {
        let localSnap = buildLocalSnapshot()
        let merged = ICloudSyncService.mergeSnapshots(
            local: localSnap,
            remote: snap,
            deviceID: ICloudSyncService.deviceID
        )
        applyMerged(merged, fromRemote: snap)
    }

    private func applyMerged(_ merged: ICloudSyncService.SnapshotV2, fromRemote: ICloudSyncService.SnapshotV2) {
        isApplyingICloud = true
        SyncMetaStore.suppressRecording = true
        defer {
            SyncMetaStore.suppressRecording = false
            isApplyingICloud = false
            ICloudSyncService.lastLocalPushAt = fromRemote.updatedAt
            refreshStatusText()
        }

        // 分组：合并结果（同名两端保留）
        store.groups = merged.groups
        store.collapsedGroupIDs = Set(merged.collapsedGroupIDs)
        store.isUngroupedCollapsed = merged.isUngroupedCollapsed

        // feeds：保留本机文章；按 canonical URL 对齐
        var articleBags: [String: [Article]] = [:]
        for f in store.feeds {
            let k = AppStore.canonicalLink(f.url)
            if !k.isEmpty {
                articleBags[k, default: []].append(contentsOf: f.articles)
            }
        }

        var newFeeds: [RSSFeed] = []
        for rec in merged.feeds where !rec.deleted {
            let key = AppStore.canonicalLink(rec.url)
            var feed = rec.makeFeed()
            if let existing = store.feeds.first(where: { AppStore.canonicalLink($0.url) == key }) {
                rec.applyMetadata(to: &feed)
                feed.id = existing.id
                feed.articles = existing.articles
            } else if let arts = articleBags[key], !arts.isEmpty {
                feed.articles = arts
            }
            newFeeds.append(feed)
        }
        // 稳定顺序
        newFeeds.sort { $0.sortOrder < $1.sortOrder || ($0.sortOrder == $1.sortOrder && $0.title < $1.title) }
        store.feeds = newFeeds

        // 已读/收藏：支持 false
        applyFlags(merged.readFlags, favorite: merged.favoriteFlags)

        // 设置 LWW（云端包）；应用远端时不把本机 settingsUpdatedAt 推到现在
        if let data = merged.settingsData,
           let decoded = try? JSONDecoder().decode(PersistedAppSettings.self, from: data) {
            store.applyPersistedSettings(decoded)
            if let at = merged.settingsUpdatedAt {
                ICloudSyncService.localSettingsUpdatedAt = at
            }
        }
        if let at = merged.collapsedUpdatedAt {
            ICloudSyncService.localCollapsedUpdatedAt = at
        }

        store.articleStateCoordinator.rebuildArticleIndex()
        for i in store.feeds.indices {
            store.feeds[i].unreadCount = store.feeds[i].articles.filter { !$0.isRead }.count
        }

        // R02：合并胜出的时间戳与墓碑写回 SyncMeta（不受 suppressRecording 影响）
        let existingGroupMeta = SyncMetaStore.load().groups
        SyncMetaStore.applyCloudMergedState(
            feeds: merged.feeds.map { rec in
                (AppStore.canonicalLink(rec.url), rec.updatedAt, rec.deleted)
            },
            groups: merged.groups.map { g in
                let gm = existingGroupMeta[g.id.uuidString]
                return (g.id.uuidString, g.name, gm?.nameUpdatedAt ?? .distantPast, false)
            },
            tombstones: merged.tombstones.map { t in
                (t.kind, t.key ?? t.id.uuidString, t.deletedAt, t.deviceID)
            },
            readFlags: merged.readFlags.map { ($0.link, $0.value, $0.updatedAt) },
            favoriteFlags: merged.favoriteFlags.map { ($0.link, $0.value, $0.updatedAt) }
        )

        // R05：加载失败时禁止用合并结果覆盖本地 feeds 文件
        if !feedsLoadFailed {
            FeedRepository.saveFeeds(store.feeds)
        }
        if !store.groupsLoadFailed {
            FeedRepository.saveGroups(store.groups)
        }
        store.articleStateCoordinator.persistReadLinks()
        store.articleStateCoordinator.persistFavoriteLinks()
        SettingsRepository.save(store.makePersistedSettings())
    }

    private func applyFlags(_ readFlags: [ICloudSyncService.FlagEntry], favorite: [ICloudSyncService.FlagEntry]) {
        // R04：字典查找，链接只规范化一次
        var readMap: [String: Bool] = [:]
        readMap.reserveCapacity(readFlags.count)
        for f in readFlags {
            let key = AppStore.canonicalLink(f.link)
            guard !key.isEmpty else { continue }
            readMap[key] = f.value
            // 兼容短哈希键：同时建立 compact 映射
            let compact = ICloudSyncService.compactLinkKey(key)
            if compact != key { readMap[compact] = f.value }
        }
        var favMap: [String: Bool] = [:]
        favMap.reserveCapacity(favorite.count)
        for f in favorite {
            let key = AppStore.canonicalLink(f.link)
            guard !key.isEmpty else { continue }
            favMap[key] = f.value
            let compact = ICloudSyncService.compactLinkKey(key)
            if compact != key { favMap[compact] = f.value }
        }

        var reads = store.readArticleLinks
        for (key, value) in readMap where key.count > 16 || key.contains("://") || key.contains(".") {
            // 仅全链接写入本机集合（短哈希无法还原 URL）
            if value { reads.insert(key) } else { reads.remove(key) }
        }
        // 短哈希 true 项无法还原，保留原 reads；false 短哈希见文章层
        store.readArticleLinks = reads

        var favs = store.favoriteArticleLinks
        for (key, value) in favMap where key.count > 16 || key.contains("://") || key.contains(".") {
            if value { favs.insert(key) } else { favs.remove(key) }
        }
        store.favoriteArticleLinks = favs

        for i in store.feeds.indices {
            for j in store.feeds[i].articles.indices {
                let key = AppStore.canonicalLink(store.feeds[i].articles[j].link)
                guard !key.isEmpty else { continue }
                let compact = ICloudSyncService.compactLinkKey(key)
                if let v = readMap[key] ?? readMap[compact] {
                    store.feeds[i].articles[j].isRead = v
                } else if reads.contains(key) {
                    store.feeds[i].articles[j].isRead = true
                }
                if let v = favMap[key] ?? favMap[compact] {
                    store.feeds[i].articles[j].isFavorite = v
                } else if favs.contains(key) {
                    store.feeds[i].articles[j].isFavorite = true
                }
            }
        }
    }

    // MARK: - 状态

    func refreshStatusText() {
        let fmt = DateFormatter()
        fmt.dateStyle = .short
        fmt.timeStyle = .short
        if ICloudSyncService.lastPushRejectedForCapacity {
            iCloudLastSyncText = "容量不足，未上传"
        } else if let cloud = ICloudSyncService.cloudUpdatedAt {
            iCloudLastSyncText = "云端：\(fmt.string(from: cloud))"
        } else if let local = ICloudSyncService.lastLocalPushAt {
            iCloudLastSyncText = "本机已上传：\(fmt.string(from: local))"
        } else {
            iCloudLastSyncText = ICloudSyncService.isEnabled ? "等待首次同步…" : "已关闭"
        }
        if ICloudSyncService.lastPushRejectedForCapacity {
            capacityWarning = capacityWarning ?? "iCloud 同步数据超过容量上限，本次未上传。"
        }
    }

    func handleFeedsLoadFailure(_ error: Error) {
        feedsLoadFailed = true
        let backup = OfflineCache.backupFeedsFile()
        let pathHint = backup?.lastPathComponent ?? "（无原文件可备份）"
        loadFailureMessage = "订阅数据加载失败，已禁止覆盖。备份：\(pathHint)。\(error.localizedDescription)"
    }

    func handleGroupsLoadFailure(_ error: Error) {
        groupsLoadFailed = true
        let msg = "分组数据加载失败：\(error.localizedDescription)"
        if loadFailureMessage == nil {
            loadFailureMessage = msg
        }
    }
}
