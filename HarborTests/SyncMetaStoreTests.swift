import XCTest
@testable import Harbor

/// F07：同步元数据记录与持久化（不依赖真实应用数据目录）
@MainActor
final class SyncMetaStoreTests: XCTestCase {

    override func setUp() {
        super.setUp()
        let env = AppStorageEnvironment.makeEphemeral(label: "SyncMeta-\(UUID().uuidString)")
        AppStorageEnvironment.install(env)
        SyncMetaStore.resetForTesting()
    }

    override func tearDown() {
        SyncMetaStore.resetForTesting()
        super.tearDown()
    }

    func testRecordFeedUpsertAndDeletionPersistAcrossReload() {
        let url = "https://example.com/feed.xml"
        SyncMetaStore.recordFeedUpsert(canonicalURL: url)
        var meta = SyncMetaStore.load()
        XCTAssertNotNil(meta.feeds[url])
        XCTAssertNil(meta.feeds[url]?.deletedAt)

        SyncMetaStore.recordFeedDeletion(canonicalURL: url)
        meta = SyncMetaStore.load()
        XCTAssertNotNil(meta.feeds[url]?.deletedAt)
        XCTAssertTrue(meta.tombstones.contains { $0.kind == "feed" && $0.key == url })

        // 模拟重启：重新 load
        let reloaded = SyncMetaStore.load()
        XCTAssertEqual(reloaded.feeds[url]?.deletedAt, meta.feeds[url]?.deletedAt)
        XCTAssertEqual(reloaded.tombstones.count, meta.tombstones.count)
    }

    func testRecordGroupAndFlags() {
        let gid = UUID()
        SyncMetaStore.recordGroupUpsert(groupID: gid, name: "Tech")
        SyncMetaStore.recordReadState(canonicalLink: "https://a.com/1", value: true)
        SyncMetaStore.recordFavoriteState(canonicalLink: "https://a.com/1", value: true)
        SyncMetaStore.recordFavoriteState(canonicalLink: "https://a.com/1", value: false)

        let meta = SyncMetaStore.load()
        XCTAssertEqual(meta.groups[gid.uuidString]?.name, "Tech")
        XCTAssertEqual(meta.read["https://a.com/1"]?.value, true)
        XCTAssertEqual(meta.favorite["https://a.com/1"]?.value, false)
    }

    func testSuppressRecordingDoesNotWrite() {
        SyncMetaStore.suppressRecording = true
        SyncMetaStore.recordFeedUpsert(canonicalURL: "https://x.com/rss")
        SyncMetaStore.recordFeedDeletion(canonicalURL: "https://x.com/rss")
        SyncMetaStore.suppressRecording = false
        let meta = SyncMetaStore.load()
        XCTAssertTrue(meta.feeds.isEmpty)
        XCTAssertTrue(meta.tombstones.isEmpty)
    }

    func testDeletionBlockedWhenNotAllowed() {
        SyncMetaStore.recordFeedUpsert(canonicalURL: "https://y.com/f")
        SyncMetaStore.recordFeedDeletion(canonicalURL: "https://y.com/f", allowed: false)
        let meta = SyncMetaStore.load()
        XCTAssertNil(meta.feeds["https://y.com/f"]?.deletedAt)
        XCTAssertTrue(meta.tombstones.isEmpty)
    }

    func testAppStoreEntryPointsRecordMeta() async {
        // AppStore 在测试环境走 ephemeral（F01）
        let store = AppStore()
        // 等待协调器就绪（init 同步创建）
        let feed = RSSFeed(title: "T", url: "https://entry.example/feed")
        store.addFeed(feed)
        var meta = SyncMetaStore.load()
        let key = AppStore.canonicalLink(feed.url)
        XCTAssertNotNil(meta.feeds[key], "addFeed 应记录 upsert")

        store.renameFeed(feed.id, to: "Renamed")
        meta = SyncMetaStore.load()
        XCTAssertNotNil(meta.feeds[key]?.updatedAt)

        store.addGroup(name: "G1")
        meta = SyncMetaStore.load()
        XCTAssertTrue(meta.groups.values.contains { $0.name == "G1" })

        if let gid = store.groups.first(where: { $0.name == "G1" })?.id {
            store.deleteGroup(gid)
            meta = SyncMetaStore.load()
            XCTAssertNotNil(meta.groups[gid.uuidString]?.deletedAt)
        }

        if let idx = store.feeds.firstIndex(where: { $0.id == feed.id }) {
            store.deleteFeed(at: IndexSet(integer: idx))
        }
        meta = SyncMetaStore.load()
        XCTAssertNotNil(meta.feeds[key]?.deletedAt)
    }
}
