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

    init(store: AppStore) {
        self.store = store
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
        conversations.removeAll { $0.id == id }
        if activeID == id {
            activeID = conversations.first?.id
        }
        persist()
    }

    func deleteChatConversations(at offsets: IndexSet) {
        let sorted = conversations
        let ids = offsets.map { sorted[$0].id }
        conversations.removeAll { ids.contains($0.id) }
        if let active = activeID, ids.contains(active) {
            activeID = conversations.first?.id
        }
        persist()
    }

    func clearAllChatConversations() {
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

    /// 发送用户消息并请求回复；仅可使用已配置 Key 的 Provider
    func sendChatMessage(conversationID: UUID, text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else {
            throw TranslationError.apiError("对话不存在")
        }

        var conv = conversations[idx]
        let userMsg = ChatMessage(role: .user, content: trimmed)
        conv.messages.append(userMsg)
        if conv.title == "新对话" {
            conv.title = String(trimmed.prefix(24))
        }
        conv.updatedAt = Date()
        conversations[idx] = conv
        persist()

        let providerID = conv.providerID
            ?? store.defaultChatProviderID
            ?? store.chatCapableProviders.first?.id
        guard let providerID,
              let provider = store.chatCapableProviders.first(where: { $0.id == providerID })
                ?? store.aiProviders.first(where: { $0.id == providerID }),
              !store.loadAIKeys(for: provider.id).isEmpty else {
            var c = conversations[idx]
            c.messages.append(ChatMessage(
                role: .assistant,
                content: "未配置可用的 AI Provider 或 API Key。请到设置 → AI 设置中添加。",
                isError: true
            ))
            c.updatedAt = Date()
            conversations[idx] = c
            persist()
            throw TranslationError.noProvider
        }

        var resolved: AIProvider = {
            if store.chatCapableProviders.contains(where: { $0.id == provider.id }) { return provider }
            return store.chatCapableProviders.first ?? provider
        }()

        let sessionModel = (conversations.first(where: { $0.id == conversationID })?.model
            ?? resolved.model
            ?? resolved.availableModels.first)
        if let sessionModel, !sessionModel.isEmpty {
            resolved.model = sessionModel
        }
        if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
            conversations[i].providerID = resolved.id
        }

        var history: [(role: ChatRole, content: String)] = []
        let system = conv.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !system.isEmpty {
            history.append((.system, system))
        }
        let recentMsgs = Array((conversations.first(where: { $0.id == conversationID })?.messages ?? conv.messages)
            .filter { !$0.isError }
            .suffix(40))
        // 总字符预算，超长从最早消息裁（F14）
        let maxHistoryCharacters = 24_000
        var totalChars = 0
        var keptMsgs: [ChatMessage] = []
        for m in recentMsgs.reversed() {
            let n = m.content.count
            if totalChars + n > maxHistoryCharacters, !keptMsgs.isEmpty { break }
            keptMsgs.append(m)
            totalChars += n
        }
        for m in keptMsgs.reversed() {
            history.append((m.role, m.content))
        }

        do {
            let reply = try await store.callAIChatWithProviderKeys(
                provider: resolved,
                messages: history,
                maxTokens: 2048
            )
            let assistant = ChatMessage(
                role: .assistant,
                content: reply,
                providerID: resolved.id,
                providerName: "\(resolved.name) · \(resolved.model)"
            )
            if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
                var c = conversations[i]
                c.messages.append(assistant)
                c.updatedAt = Date()
                conversations[i] = c
                conversations.sort { $0.updatedAt > $1.updatedAt }
                persist()
            }
        } catch {
            if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
                var c = conversations[i]
                c.messages.append(ChatMessage(
                    role: .assistant,
                    content: error.localizedDescription,
                    providerID: resolved.id,
                    providerName: resolved.name,
                    isError: true
                ))
                c.updatedAt = Date()
                conversations[i] = c
                persist()
            }
            throw error
        }
    }
}
