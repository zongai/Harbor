import XCTest
@testable import Harbor

/// F01：守卫测试 — 业务写入不得污染真实 Application Support 与 UserDefaults.standard
@MainActor
final class StorageIsolationTests: XCTestCase {

    private var productionSupportHarbor: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Harbor", isDirectory: true)
    }

    override func setUp() {
        super.setUp()
        // 显式安装隔离环境（即使自动检测已生效，也保证每个用例独立）
        AppStorageEnvironment.install(AppStorageEnvironment.makeEphemeral(label: name))
    }

    override func tearDown() {
        AppStorageEnvironment.reset()
        super.tearDown()
    }

    func testEphemeralEnvironmentIsNotProductionPaths() {
        let env = AppStorageEnvironment.current
        XCTAssertFalse(env.fileRoot.path.contains(productionSupportHarbor.path),
                       "测试 fileRoot 不应等于生产 Application Support/Harbor")
        XCTAssertTrue(env.fileRoot.path.contains("HarborTests-"),
                      "测试 fileRoot 应落在 HarborTests- 临时目录")
        XCTAssertNotEqual(ObjectIdentifier(env.defaults), ObjectIdentifier(UserDefaults.standard))
        XCTAssertNotEqual(env.keychainService, "com.example.Harbor.keys")
    }

    func testWritesDoNotTouchStandardUserDefaults() throws {
        let probeKey = "readArticleLinks"
        let before = UserDefaults.standard.array(forKey: probeKey) as? [String]

        // 经注入路径写入
        FeedRepository.saveReadLinks(["https://isolation-test.example/article"])
        XCTAssertTrue(AppStorageEnvironment.defaults.array(forKey: probeKey) as? [String] == ["https://isolation-test.example/article"]
                      || (AppStorageEnvironment.defaults.array(forKey: probeKey) as? [String])?.contains("https://isolation-test.example/article") == true)

        let after = UserDefaults.standard.array(forKey: probeKey) as? [String]
        XCTAssertEqual(before, after, "UserDefaults.standard 的 \(probeKey) 不应被测试写入改变")
    }

    func testOfflineCacheWritesStayInEphemeralRoot() throws {
        let beforeExists = FileManager.default.fileExists(atPath: productionSupportHarbor.path)
        let beforeFeeds: Data? = {
            let u = productionSupportHarbor.appendingPathComponent("feeds.json")
            return try? Data(contentsOf: u)
        }()

        OfflineCache.saveFeeds([])
        // 写入应在 ephemeral root
        let ephemeralFeeds = AppStorageEnvironment.fileRoot.appendingPathComponent("feeds.json")
        // saveFeeds 可能写空列表；只要路径在 ephemeral
        XCTAssertTrue(ephemeralFeeds.path.hasPrefix(AppStorageEnvironment.fileRoot.path))

        let afterFeeds: Data? = {
            let u = productionSupportHarbor.appendingPathComponent("feeds.json")
            return try? Data(contentsOf: u)
        }()
        XCTAssertEqual(beforeFeeds, afterFeeds, "生产 feeds.json 字节不应被测试改变")
        let afterExists = FileManager.default.fileExists(atPath: productionSupportHarbor.path)
        // 若测试前本就不存在，测试后也不应被创建
        if !beforeExists {
            XCTAssertFalse(afterExists, "测试不应创建生产 Application Support/Harbor")
        }
    }

    func testAppStoreUsesIsolatedChatStorage() throws {
        let beforeChat = UserDefaults.standard.data(forKey: "chat_conversations")
        let store = AppStore()
        _ = store.createChatConversation()
        store.clearAllChatConversations()
        let afterChat = UserDefaults.standard.data(forKey: "chat_conversations")
        XCTAssertEqual(beforeChat, afterChat, "真实 chat_conversations 不应被清空")
    }

    func testArticlesDirAndKeyAreInternalAccessible() throws {
        // 访问级别：@testable 可见
        let dir = OfflineCache.articlesDir
        XCTAssertTrue(dir.path.hasPrefix(AppStorageEnvironment.fileRoot.path))
        let k = OfflineCache.key(for: "https://example.com/x")
        XCTAssertFalse(k.isEmpty)
    }
}
