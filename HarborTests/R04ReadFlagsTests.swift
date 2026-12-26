import XCTest
@testable import Harbor

@MainActor
final class R04ReadFlagsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        AppStorageEnvironment.install(AppStorageEnvironment.makeEphemeral(label: "R04_\(name)"))
        SyncMetaStore.resetForTesting()
    }

    override func tearDown() {
        SyncMetaStore.resetForTesting()
        AppStorageEnvironment.reset()
        super.tearDown()
    }

    func testCompactLinkKeyStableAndShort() {
        let a = ICloudSyncService.compactLinkKey("https://example.com/a")
        let b = ICloudSyncService.compactLinkKey("https://example.com/a")
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, 16)
        XCTAssertNotEqual(a, ICloudSyncService.compactLinkKey("https://example.com/b"))
    }

    func testMergeTwentyThousandFlagsUnderOneSecond() {
        let n = 20_000
        let now = Date()
        var localFlags: [ICloudSyncService.FlagEntry] = []
        var remoteFlags: [ICloudSyncService.FlagEntry] = []
        localFlags.reserveCapacity(n)
        remoteFlags.reserveCapacity(n / 2)
        for i in 0..<n {
            let link = "https://ex.com/p/\(i)"
            localFlags.append(ICloudSyncService.FlagEntry(link: link, value: true, updatedAt: now.addingTimeInterval(Double(-i))))
        }
        for i in 0..<(n / 2) {
            let link = "https://ex.com/p/\(i)"
            remoteFlags.append(ICloudSyncService.FlagEntry(link: link, value: false, updatedAt: now.addingTimeInterval(1)))
        }
        let local = ICloudSyncService.SnapshotV2(
            updatedAt: now, deviceID: "a", feeds: [], groups: [],
            settingsData: nil, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            readFlags: localFlags
        )
        let remote = ICloudSyncService.SnapshotV2(
            updatedAt: now, deviceID: "b", feeds: [], groups: [],
            settingsData: nil, readLinks: [], favoriteLinks: [],
            collapsedGroupIDs: [], isUngroupedCollapsed: false,
            readFlags: remoteFlags
        )
        let start = Date()
        let m = ICloudSyncService.mergeSnapshots(local: local, remote: remote, deviceID: "x")
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0, "2 万条标记合并应在 1 秒内，实际 \(elapsed)")
        XCTAssertFalse(m.readFlags.isEmpty)
    }

    func testRecordReadStatesDebouncedDoesNotCrash() {
        let items = (0..<2000).map { ("https://ex.com/r/\($0)", true) }
        SyncMetaStore.recordReadStates(items)
        SyncMetaStore.flushToDiskNow()
        let meta = SyncMetaStore.load()
        XCTAssertGreaterThanOrEqual(meta.read.count, 2000)
    }
}
