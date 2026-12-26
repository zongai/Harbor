import XCTest
@testable import Harbor

@MainActor
final class AIChatCoordinatorTests: XCTestCase {

    override func setUp() {
        super.setUp()
        AppStorageEnvironment.install(AppStorageEnvironment.makeEphemeral(label: "AIChat_\(name)"))
    }

    override func tearDown() {
        AppStorageEnvironment.reset()
        super.tearDown()
    }

    private func makeStore() -> AppStore {
        AppStore()
    }

    func testCreateConversationOwnsStateOnCoordinator() {
        let store = makeStore()
        let coord = store.aiChatCoordinator!
        XCTAssertTrue(coord.conversations.isEmpty)

        let conv = coord.createChatConversation()
        XCTAssertEqual(coord.conversations.count, 1)
        XCTAssertEqual(coord.activeID, conv.id)
        // AppStore 转发同一份状态
        XCTAssertEqual(store.chatConversations.count, 1)
        XCTAssertEqual(store.activeChatID, conv.id)
    }

    func testRenameAndDeletePersistOwnership() {
        // 若 loadFromStorage/seed 注入额外会话导致删除后非空，属 R09 对话状态隔离问题
        let store = makeStore()
        let coord = store.aiChatCoordinator!
        let conv = coord.createChatConversation()
        coord.renameChatConversation(conv.id, to: "测试会话")
        XCTAssertEqual(coord.conversations.first?.title, "测试会话")
        XCTAssertEqual(store.chatConversations.first?.title, "测试会话")

        coord.deleteChatConversation(conv.id)
        XCTAssertTrue(coord.conversations.isEmpty)
        XCTAssertNil(coord.activeID)
        XCTAssertTrue(store.chatConversations.isEmpty)
        XCTAssertNil(store.activeChatID)
    }

    func testClearAllConversations() {
        let store = makeStore()
        let coord = store.aiChatCoordinator!
        _ = coord.createChatConversation()
        _ = coord.createChatConversation()
        XCTAssertEqual(coord.conversations.count, 2)
        coord.clearAllChatConversations()
        XCTAssertTrue(coord.conversations.isEmpty)
        XCTAssertNil(store.activeChatID)
    }

    func testAppStoreForwardersDelegateToCoordinator() {
        let store = makeStore()
        let created = store.createChatConversation()
        XCTAssertEqual(store.aiChatCoordinator.conversations.first?.id, created.id)
        store.renameChatConversation(created.id, to: "转发")
        XCTAssertEqual(store.aiChatCoordinator.conversations.first?.title, "转发")
        store.deleteChatConversation(created.id)
        XCTAssertTrue(store.aiChatCoordinator.conversations.isEmpty)
    }
}
