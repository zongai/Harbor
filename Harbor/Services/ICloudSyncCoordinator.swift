import Foundation
import SwiftUI

/// iCloud 同步协调器：从 AppStore 迁出的独立职责
/// 负责 iCloud 的启动、观察、防抖推送、应用合并结果
@MainActor
@Observable
final class ICloudSyncCoordinator {

    /// iCloud 同步是否启用
    var isEnabled: Bool {
        ICloudSyncService.isEnabled
    }

    /// 云端状态文字（在设置页中可见）
    var iCloudLastSyncText: String = ""

    /// 是否正在应用云端快照
    private(set) var isApplyingICloud = false

    /// 加载失败时禁止写 feeds
    internal(set) var feedsLoadFailed = false
    /// 与 iCloud 状态文案独立；start/refreshStatusText 不得覆盖
    internal(set) var loadFailureMessage: String?

    /// 本地删除的订阅墓碑
    private(set) var localTombstones: [ICloudSyncService.Tombstone] = []

    /// 引用回 AppStore，用于读取当前状态与写回合并结果
    unowned let store: AppStore

    private var iCloudObserver: NSObjectProtocol?
    private var iCloudPushTask: Task<Void, Never>?

    init(store: AppStore) {
        self.store = store
    }

    // MARK: - 启动与观察

    /// 启动 iCloud 同步：注册观察器，启动时拉取云端，推送本地数据
    func start() {
        iCloudObserver = ICloudSyncService.startObserving { [weak self] in
            Task { @MainActor in
                self?.pullIfNeeded()
            }
        }

        // 启动时先 synchronize，再尝试拉云端
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            await pullIfNeeded()
            // 本机有数据且云端空/更旧时推上去
            schedulePush()
            refreshStatusText()
        }
    }

    /// 停止观察（可用于测试或生命周期结束）
    func stop() {
        iCloudObserver = nil
        iCloudPushTask?.cancel()
        iCloudPushTask = nil
    }

    // MARK: - 防抖推送

    /// iCloud 推送动机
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
            await pushNow()
        }
    }

    func pushNow() {
        guard isEnabled, !isApplyingICloud, !feedsLoadFailed else { return }

        let settingsData = try? JSONEncoder().encode(store.makePersistedSettingsForCloud())
        let favoriteLinks = store.feeds.flatMap { $0.articles }.filter(\.isFavorite).map(\.link)

        ICloudSyncService.pushV2(
            feeds: store.feeds,
            groups: store.groups,
            settingsData: settingsData,
            readLinks: store.readArticleLinks,
            favoriteLinks: Set(favoriteLinks),
            collapsedGroupIDs: store.collapsedGroupIDs,
            isUngroupedCollapsed: store.isUngroupedCollapsed,
            tombstones: localTombstones
        )
        refreshStatusText()
    }

    // MARK: - 拉取与应用

    /// 若云端更新，拉取并应用合并
    func pullIfNeeded() {
        guard isEnabled, !feedsLoadFailed else { return }
        guard let snap = ICloudSyncService.pullIfNewerV2() else {
            refreshStatusText()
            return
        }
        applySnapshotV2(snap)
    }

    /// 强制拉取（不比较时间）
    func forcePull() -> ICloudSyncService.SnapshotV2? {
        guard isEnabled else { return nil }
        return ICloudSyncService.forcePullV2()
    }

    /// 设置页「立即同步」：强制拉再推
    func syncNow() {
        guard isEnabled else { return }

        if let snap = forcePull(),
           let local = ICloudSyncService.lastLocalPushAt,
           snap.updatedAt > local {
            applySnapshotV2(snap)
        } else if let snap = forcePull(), ICloudSyncService.lastLocalPushAt == nil {
            applySnapshotV2(snap)
        }
        pushNow()
        refreshStatusText()
    }

    /// 应用云端快照 v2：纯函数合并，本机独有订阅不丢失，删除通过墓碑传播
    private func applySnapshotV2(_ snap: ICloudSyncService.SnapshotV2) {
        isApplyingICloud = true
        SyncMetaStore.suppressRecording = true
        defer {
            SyncMetaStore.suppressRecording = false
            isApplyingICloud = false
            ICloudSyncService.lastLocalPushAt = snap.updatedAt
            refreshStatusText()
        }

        // 构建本地快照（当前内存状态）
        let localSnap = ICloudSyncService.SnapshotV2(
            updatedAt: Date(),
            deviceID: ICloudSyncService.deviceID,
            feeds: store.feeds.map { ICloudSyncService.FeedRecordV2(from: $0, updatedAt: Date()) },
            groups: store.groups,
            settingsData: nil,
            readLinks: Array(store.readArticleLinks),
            favoriteLinks: Array(store.favoriteArticleLinks),
            collapsedGroupIDs: Array(store.collapsedGroupIDs),
            isUngroupedCollapsed: store.isUngroupedCollapsed,
            tombstones: localTombstones
        )

        // 纯函数合并
        let merged = ICloudSyncService.mergeSnapshots(local: localSnap, remote: snap, deviceID: ICloudSyncService.deviceID)

        // 应用合并结果
        store.groups = merged.groups
        store.collapsedGroupIDs = Set(merged.collapsedGroupIDs)
        store.isUngroupedCollapsed = merged.isUngroupedCollapsed

        // feeds：按合并结果重建，保留本机文章内容（非 deleted 的条目）
        var newFeeds: [RSSFeed] = []
        for rec in merged.feeds where !rec.deleted {
            let key = AppStore.canonicalLink(rec.url)
            if var existing = store.feeds.first(where: { AppStore.canonicalLink($0.url) == key }) {
                rec.applyMetadata(to: &existing)
                newFeeds.append(existing)
            } else {
                newFeeds.append(rec.makeFeed())
            }
        }
        store.feeds = newFeeds

        // 应用 tombstones：删除本地对应条目
        let tombstoneIDs = Set(merged.tombstones.filter { $0.kind == "feed" }.map { $0.id })
        store.feeds.removeAll { tombstoneIDs.contains($0.id) }

        // 已读/收藏：并集
        store.readArticleLinks.formUnion(merged.readLinks)
        store.favoriteArticleLinks.formUnion(Set(merged.favoriteLinks))

        // 更新墓碑
        localTombstones = merged.tombstones

        // 设置：云端胜出
        if let data = merged.settingsData,
           let decoded = try? JSONDecoder().decode(PersistedAppSettings.self, from: data) {
            store.applyPersistedSettings(decoded)
        }

        FeedRepository.saveFeeds(store.feeds)
        FeedRepository.saveGroups(store.groups)
        store.articleStateCoordinator.persistReadLinks()
        store.articleStateCoordinator.persistFavoriteLinks()
        SettingsRepository.save(store.makePersistedSettings())
    }

    // MARK: - 状态文本

    func refreshStatusText() {
        let fmt = DateFormatter()
        fmt.dateStyle = .short
        fmt.timeStyle = .short
        if let cloud = ICloudSyncService.cloudUpdatedAt {
            iCloudLastSyncText = "云端：\(fmt.string(from: cloud))"
        } else if let local = ICloudSyncService.lastLocalPushAt {
            iCloudLastSyncText = "本机已上传：\(fmt.string(from: local))"
        } else {
            iCloudLastSyncText = ICloudSyncService.isEnabled ? "等待首次同步…" : "已关闭"
        }
    }

    // MARK: - 加载失败处理

    /// 加载失败：将原文件复制为带时间戳的备份；置位 feedsLoadFailed 禁止本次会话写 feeds 与 iCloud 推送；向用户显示提示
    func handleFeedsLoadFailure(_ error: Error) {
        feedsLoadFailed = true
        let backup = OfflineCache.backupFeedsFile()
        let pathHint = backup?.lastPathComponent ?? "（无原文件可备份）"
        // 独立于 iCloudLastSyncText，refreshStatusText 不会覆盖
        loadFailureMessage = "订阅数据加载失败，已禁止覆盖。备份：\(pathHint)。\(error.localizedDescription)"
    }
}
