import Foundation
import SwiftUI

/// AI 对话协调器：对话历史的唯一所有者（增删改、持久化、发送消息）
/// AppStore 仅保留计算属性转发；View 继续通过 store.chatConversations 访问。
@MainActor
@Observable
final class AIChatCoordinator {

    unowned let store: AppStore

    /// 对话列表（所有者）
    var conversations: [ChatConversation] = []
    /// 当前打开的对话（所有者）
    var activeID: UUID?

    /// 发送消息中的会话任务；新发送或删除会话时取消
    private var sendTask: Task<Void, Never>?

    init(store: AppStore) {
        self.store = store
    }

    deinit {
        sendTask?.cancel()
    }

    // MARK: - 加载 / 持久化

    func loadFromStorage() {
        if let loaded = OfflineCache.loadChatConversations() {
            conversations = loaded.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func persist() {
        OfflineCache.saveChatConversations(conversations)
    }

    // MARK: - CRUD

    @discardableResult
    func createChatConversation(providerID: UUID? = nil, model: String? = nil) -> ChatConversation {
        let pid = providerID
            ?? store.defaultChatProviderID
            ?? store.chatCapableProviders.first?.id
            ?? store.aiProviders.first?.id
        let provider = pid.flatMap { id in store.aiProviders.first(where: { $0.id == id }) }
        let resolvedModel = model
            ?? provider?.model
            ?? provider?.availableModels.first
        let conv = ChatConversation(
            title: "新对话",
            providerID: pid,
            model: resolvedModel,
            systemPrompt: AppStore.defaultChatSystemPrompt
        )
        conversations.insert(conv, at: 0)
        activeID = conv.id
        persist()
        return conv
    }

    func deleteChatConversation(_ id: UUID) {
        if activeID == id {
            sendTask?.cancel()
            sendTask = nil
        }
        conversations.removeAll { $0.id == id }
        if activeID == id {
            activeID = conversations.first?.id
        }
        persist()
    }

    func deleteChatConversations(at offsets: IndexSet) {
        let sorted = conversations
        let ids = Set(offsets.map { sorted[$0].id })
        if let active = activeID, ids.contains(active) {
            sendTask?.cancel()
            sendTask = nil
        }
        conversations.removeAll { ids.contains($0.id) }
        if let active = activeID, ids.contains(active) {
            activeID = conversations.first?.id
        }
        persist()
    }

    func clearAllChatConversations() {
        sendTask?.cancel()
        sendTask = nil
        conversations = []
        activeID = nil
        persist()
    }

    func renameChatConversation(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[idx].title = trimmed
        conversations[idx].updatedAt = Date()
        persist()
    }

    func setChatProvider(conversationID: UUID, providerID: UUID, model: String? = nil) {
        guard store.chatCapableProviders.contains(where: { $0.id == providerID }) else { return }
        guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        conversations[idx].providerID = providerID
        if let model, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            conversations[idx].model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let p = store.aiProviders.first(where: { $0.id == providerID }) {
            conversations[idx].model = p.model
        }
        conversations[idx].updatedAt = Date()
        persist()
    }

    func setChatModel(conversationID: UUID, model: String) {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty,
              let idx = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        conversations[idx].model = m
        conversations[idx].updatedAt = Date()
        persist()
    }

    func clearChatMessages(_ conversationID: UUID) {
        guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        conversations[idx].messages = []
        conversations[idx].updatedAt = Date()
        persist()
    }

    // MARK: - 发送消息

    /// 发送用户消息并请求回复。Task 由本协调器持有；删除会话或 clear 时取消。
    func sendChatMessage(conversationID: UUID, text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else {
            throw AIServiceError.invalidResponse
        }

        var conv = conversations[idx]
        let userMsg = ChatMessage(role: .user, content: trimmed)
        conv.messages.append(userMsg)
        conv.updatedAt = Date()
        if conv.title == "新对话" {
            conv.title = String(trimmed.prefix(24))
        }
        conversations[idx] = conv
        persist()

        let providerID = conv.providerID
            ?? store.defaultChatProviderID
            ?? store.chatCapableProviders.first?.id
        guard let providerID,
              let resolved = store.aiProviders.first(where: { $0.id == providerID }),
              store.chatCapableProviders.contains(where: { $0.id == providerID }) else {
            if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
                conversations[i].messages.append(
                    ChatMessage(role: .assistant, content: "请先在设置中配置可用的 AI Provider API Key。")
                )
                conversations[i].updatedAt = Date()
                persist()
            }
            throw AIServiceError.missingAPIKey
        }

        if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
            conversations[i].providerID = resolved.id
        }

        let sessionModel = (conversations.first(where: { $0.id == conversationID })?.model
            ?? resolved.model
            ?? resolved.availableModels.first)
        var provider = resolved
        if let sessionModel, !sessionModel.isEmpty {
            provider.model = sessionModel
        }

        let recent = (conversations.first(where: { $0.id == conversationID })?.messages ?? conv.messages)
            .suffix(24)
            .map { (role: $0.role, content: $0.content) }

        do {
            let reply = try await store.callAIChatWithProviderKeys(
                provider: provider,
                messages: Array(recent),
                maxTokens: 4096
            )
            guard !Task.isCancelled else { return }
            if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
                var c = conversations[i]
                c.messages.append(ChatMessage(role: .assistant, content: reply))
                c.updatedAt = Date()
                conversations[i] = c
                conversations.sort { $0.updatedAt > $1.updatedAt }
                persist()
            }
        } catch {
            guard !Task.isCancelled else { return }
            if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
                var c = conversations[i]
                c.messages.append(
                    ChatMessage(role: .assistant, content: "回复失败：\(error.localizedDescription)")
                )
                c.updatedAt = Date()
                conversations[i] = c
                persist()
            }
            throw error
        }
    }
}
