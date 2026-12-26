import XCTest
@testable import Harbor

@MainActor
final class OfflineCacheLoadTests: XCTestCase {

    private var env: AppStorageEnvironment!

    override func setUp() {
        super.setUp()
        env = AppStorageEnvironment.makeEphemeral(label: "OfflineCache_\(name)")
        AppStorageEnvironment.install(env)
    }

    override func tearDown() {
        AppStorageEnvironment.reset()
        env = nil
        super.tearDown()
    }

    private var feedsURL: URL {
        AppStorageEnvironment.fileRoot.appendingPathComponent("feeds.json")
    }

    private var rootDir: URL {
        AppStorageEnvironment.fileRoot
    }

    /// 损坏 JSON 后 loadFeeds 返回 failure，原文件与备份保留
    func testCorruptJSONFlushPreservesOriginal() throws {
        let original = #"[{"id":"11111111-1111-1111-1111-111111111111","title":"Original Feed","url":"https://example.com/feed.xml","articles":[]}]"#
        try original.data(using: .utf8)!.write(to: feedsURL, options: [.atomic])
        var corrupt = original.data(using: .utf8)!
        corrupt.append(Data("CORRUPT".utf8))
        try corrupt.write(to: feedsURL, options: [.atomic])

        // 清除可能干扰的 UD 回退
        AppStorageEnvironment.defaults.removeObject(forKey: "feeds")

        let result = OfflineCache.loadFeeds()
        switch result {
        case .failure:
            break
        case .success:
            XCTFail("损坏 JSON 应返回 failure")
        case .notExists:
            XCTFail("文件存在不应返回 notExists")
        }

        let remaining = try String(data: Data(contentsOf: feedsURL), encoding: .utf8)
        XCTAssertTrue((remaining ?? "").contains("CORRUPT"), "原文件不应被修改：\(remaining ?? "")")

        let backups = try FileManager.default.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("feeds_failed_") && $0.pathExtension == "json" }
        XCTAssertFalse(backups.isEmpty, "应生成带时间戳的备份文件：\(backups.map { $0.lastPathComponent })")
    }

    func testFreshInstallReturnsNotExists() throws {
        AppStorageEnvironment.defaults.removeObject(forKey: "feeds")
        XCTAssertFalse(FileManager.default.fileExists(atPath: feedsURL.path))
        let result = OfflineCache.loadFeeds()
        if case .notExists = result {
            // ok
        } else {
            XCTFail("无文件应返回 notExists，实际：\(result)")
        }
    }

    func testFeedsLoadFailedPreventsWrite() throws {
        var corrupt = Data("{not-json".utf8)
        try corrupt.write(to: feedsURL, options: [.atomic])
        AppStorageEnvironment.defaults.removeObject(forKey: "feeds")

        let result = OfflineCache.loadFeeds()
        guard case .failure = result else {
            XCTFail("损坏 JSON 应返回 failure，实际：\(result)")
            return
        }
        // 调用方应禁止写盘；此处只验证 load 语义
        XCTAssertTrue(FileManager.default.fileExists(atPath: feedsURL.path))
    }

    func testBackupFileHasTimestamp() throws {
        try Data("[]".utf8).write(to: feedsURL, options: [.atomic])
        // 写坏再 load 以触发 backup 路径
        try Data("{".utf8).write(to: feedsURL, options: [.atomic])
        AppStorageEnvironment.defaults.removeObject(forKey: "feeds")
        _ = OfflineCache.loadFeeds()
        // 直接调用 backup
        try Data("[]".utf8).write(to: feedsURL, options: [.atomic])
        let backup = OfflineCache.backupFeedsFile()
        XCTAssertNotNil(backup)
        let name = backup?.lastPathComponent ?? ""
        XCTAssertTrue(name.hasPrefix("feeds_failed_"), "备份文件名应包含时间戳：\(name)")
        XCTAssertTrue(name.hasSuffix(".json"))
    }

    func testValidFeedsLoadSuccess() throws {
        let json = #"[{"id":"11111111-1111-1111-1111-111111111111","title":"T","url":"https://example.com/f.xml","articles":[]}]"#
        try json.data(using: .utf8)!.write(to: feedsURL, options: [.atomic])
        AppStorageEnvironment.defaults.removeObject(forKey: "feeds")
        let result = OfflineCache.loadFeeds()
        guard case .success(let feeds) = result else {
            XCTFail("应 success，实际：\(result)")
            return
        }
        XCTAssertEqual(feeds.count, 1)
        XCTAssertEqual(feeds[0].title, "T")
    }
}
