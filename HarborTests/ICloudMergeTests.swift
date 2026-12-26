import XCTest
@testable import Harbor

/// F08：合并纯函数 — 墓碑、重加、标志 false、幂等
@MainActor
final class ICloudMergeTests: XCTestCase {

    private func feedRec(url: String, title: String, updatedAt: Date, deleted: Bool = false) -> ICloudSyncService.FeedRecordV2 {
        var f = RSSFeed(title: title, url: url)
        return ICloudSyncService.FeedRecordV2(from: f, updatedAt: updatedAt, deleted: deleted)
    }

    private func snap(
        feeds: [ICloudSyncService.FeedRecordV2] = [],
        groups: [FeedGroup] = [],
        readFlags: [ICloudSyncService.FlagEntry] = [],
        favFlags: [ICloudSyncService.FlagEntry] = [],
        tombs: [ICloudSyncService.Tombstone] = [],
        at: Date = Date()
    ) -> ICloudSyncService.SnapshotV2 {
        ICloudSyncService.SnapshotV2(
            updatedAt: at,
            deviceID: "test",
            feeds: feeds,
            groups: groups,
            settingsData: nil,
            readLinks: readFlags.filter(\.value).map(\.link),
            favoriteLinks: favFlags.filter(\.value).map(\.link),
            collapsedGroupIDs: [],
            isUngroupedCollapsed: false,
            tombstones: tombs,
            readFlags: readFlags,
            favoriteFlags: favFlags
        )
    }

    func testDeletionDoesNotResurrect() {
        let url = "https://ex.com/a.xml"
        // 必须在墓碑保留期内（30 天），否则 merge 会丢掉 tombstone
        let t0 = Date().addingTimeInterval(-3600)
        let t1 = Date().addingTimeInterval(-1800)
        let local = snap(feeds: [feedRec(url: url, title: "A", updatedAt: t0)])
        let remote = snap(
            feeds: [feedRec(url: url, title: "A", updatedAt: t0)],
            tombs: [ICloudSyncService.Tombstone(id: UUID(), kind: "feed", deletedAt: t1, deviceID: "r", key: AppStore.canonicalLink(url))]
        )
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        XCTAssertTrue(m.feeds.contains { AppStore.canonicalLink($0.url) == AppStore.canonicalLink(url) && $0.deleted })
    }

    func testDeleteThenReadd() {
        let url = "https://ex.com/b.xml"
        let delAt = Date().addingTimeInterval(-3600)
        let addAt = Date().addingTimeInterval(-1800)
        let local = snap(
            feeds: [feedRec(url: url, title: "B2", updatedAt: addAt)],
            tombs: [ICloudSyncService.Tombstone(id: UUID(), kind: "feed", deletedAt: delAt, deviceID: "a", key: AppStore.canonicalLink(url))]
        )
        let remote = snap(
            feeds: [],
            tombs: [ICloudSyncService.Tombstone(id: UUID(), kind: "feed", deletedAt: delAt, deviceID: "a", key: AppStore.canonicalLink(url))]
        )
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        let hit = m.feeds.first { AppStore.canonicalLink($0.url) == AppStore.canonicalLink(url) }
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.deleted, false)
        XCTAssertEqual(hit?.title, "B2")
    }

    func testUnfavoritePropagates() {
        let link = "https://ex.com/post"
        let t0 = Date().addingTimeInterval(-200)
        let t1 = Date().addingTimeInterval(-100)
        let local = snap(favFlags: [ICloudSyncService.FlagEntry(link: link, value: true, updatedAt: t0)])
        let remote = snap(favFlags: [ICloudSyncService.FlagEntry(link: link, value: false, updatedAt: t1)])
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        XCTAssertEqual(m.favoriteFlags.first?.value, false)
        XCTAssertFalse(m.favoriteLinks.contains(AppStore.canonicalLink(link)))
    }

    func testMergeIdempotentAndCommutative() {
        let url = "https://ex.com/c.xml"
        let t0 = Date().addingTimeInterval(-400)
        let t1 = Date().addingTimeInterval(-200)
        let a = snap(feeds: [feedRec(url: url, title: "old", updatedAt: t0)])
        let b = snap(feeds: [feedRec(url: url, title: "new", updatedAt: t1)])
        let ab = ICloudSyncService.mergeSnapshots(local: a, remote: b, deviceID: "d")
        let ba = ICloudSyncService.mergeSnapshots(local: b, remote: a, deviceID: "d")
        XCTAssertEqual(ab.feeds.first?.title, "new")
        XCTAssertEqual(ba.feeds.first?.title, "new")
        let again = ICloudSyncService.mergeSnapshots(local: ab, remote: ba, deviceID: "d")
        XCTAssertEqual(again.feeds.first?.title, "new")
    }

    func testBothNamedGroupsKept() {
        let g1 = FeedGroup(name: "News", sortOrder: 0)
        let g2 = FeedGroup(name: "News", sortOrder: 1)
        // different ids, same name
        let local = snap(groups: [g1])
        let remote = snap(groups: [g2])
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "d")
        XCTAssertEqual(m.groups.count, 2)
    }

    /// 无真实操作时间（distantPast）的订阅不能压过更晚的墓碑
    func testUnrecordedFeedLosesToTombstone() {
        let url = "https://ex.com/upgrade.xml"
        let delAt = Date().addingTimeInterval(-600)
        let local = snap(feeds: [feedRec(url: url, title: "Old", updatedAt: .distantPast)])
        let remote = snap(
            feeds: [],
            tombs: [ICloudSyncService.Tombstone(id: UUID(), kind: "feed", deletedAt: delAt, deviceID: "r", key: AppStore.canonicalLink(url))]
        )
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        let hit = m.feeds.first { AppStore.canonicalLink($0.url) == AppStore.canonicalLink(url) }
        XCTAssertNotNil(hit)
        XCTAssertTrue(hit!.deleted, "无记录时间戳不得复活已删除订阅")
    }

    /// 删后重加：实体 updatedAt 晚于 deletedAt 时保留
    func testDeleteThenReaddKeepsNewerEntity() {
        let url = "https://ex.com/readd.xml"
        let delAt = Date().addingTimeInterval(-3600)
        let addAt = Date().addingTimeInterval(-1800)
        let local = snap(
            feeds: [feedRec(url: url, title: "New", updatedAt: addAt)],
            tombs: [ICloudSyncService.Tombstone(id: UUID(), kind: "feed", deletedAt: delAt, deviceID: "a", key: AppStore.canonicalLink(url))]
        )
        let remote = snap(feeds: [], tombs: local.tombstones)
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        let hit = m.feeds.first { AppStore.canonicalLink($0.url) == AppStore.canonicalLink(url) }
        XCTAssertNotNil(hit)
        XCTAssertFalse(hit!.deleted)
        XCTAssertEqual(hit!.title, "New")
    }


    func testSettingsLWWKeepsNewerLocal() {
        let tOld = Date().addingTimeInterval(-3600)
        let tNew = Date().addingTimeInterval(-60)
        let localData = Data("local-settings".utf8)
        let remoteData = Data("remote-settings".utf8)
        let local = ICloudSyncService.SnapshotV2(
            updatedAt: tNew, deviceID: "a", feeds: [], groups: [],
            settingsData: localData, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            settingsUpdatedAt: tNew
        )
        let remote = ICloudSyncService.SnapshotV2(
            updatedAt: tNew, deviceID: "b", feeds: [], groups: [],
            settingsData: remoteData, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            settingsUpdatedAt: tOld
        )
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        XCTAssertEqual(m.settingsData, localData, "本机较新设置不应被远端覆盖")
    }

    func testSettingsFreshInstallTakesRemote() {
        let tRemote = Date().addingTimeInterval(-60)
        let remoteData = Data("cloud-settings".utf8)
        let local = ICloudSyncService.SnapshotV2(
            updatedAt: .distantPast, deviceID: "a", feeds: [], groups: [],
            settingsData: nil, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            settingsUpdatedAt: nil
        )
        let remote = ICloudSyncService.SnapshotV2(
            updatedAt: tRemote, deviceID: "b", feeds: [], groups: [],
            settingsData: remoteData, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            settingsUpdatedAt: tRemote
        )
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        XCTAssertEqual(m.settingsData, remoteData)
    }

    func testCollapsedLWW() {
        let tOld = Date().addingTimeInterval(-3600)
        let tNew = Date().addingTimeInterval(-60)
        let gid = UUID()
        let local = ICloudSyncService.SnapshotV2(
            updatedAt: tNew, deviceID: "a", feeds: [], groups: [],
            settingsData: nil, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [gid], isUngroupedCollapsed: true,
            collapsedUpdatedAt: tNew
        )
        let remote = ICloudSyncService.SnapshotV2(
            updatedAt: tNew, deviceID: "b", feeds: [], groups: [],
            settingsData: nil, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            collapsedUpdatedAt: tOld
        )
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        XCTAssertEqual(m.collapsedGroupIDs, [gid])
        XCTAssertTrue(m.isUngroupedCollapsed)
    }
}
