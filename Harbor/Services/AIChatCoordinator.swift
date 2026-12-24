import Foundation
import SwiftUI

/// AI 对话协调器：从 AppStore 迁出的独立职责
/// 负责对话历史的增删改与持久化、发送消息并请求 AI 回复
@MainActor
@Observable
final class AIChatCoordinator {

    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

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
        var conv = ChatConversation(
            title: "新对话",
            providerID: pid,
            model: resolvedModel,
            systemPrompt: AppStore.defaultChatSystemPrompt
        )
        store.chatConversations.insert(conv, at: 0)
        store.activeChatID = conv.id
        persistChat()
        return conv
    }

    func deleteChatConversation(_ id: UUID) {
        store.chatConversations.removeAll { $0.id == id }
        if store.activeChatID == id {
            store.activeChatID = store.chatConversations.first?.id
        }
        persistChat()
    }

    func deleteChatConversations(at offsets: IndexSet) {
        let sorted = store.chatConversations
        let ids = offsets.map { sorted[$0].id }
        store.chatConversations.removeAll { ids.contains($0.id) }
        if let active = store.activeChatID, ids.contains(active) {
            store.activeChatID = store.chatConversations.first?.id
        }
        persistChat()
    }

    func clearAllChatConversations() {
        store.chatConversations = []
        store.activeChatID = nil
        persistChat()
    }

    func renameChatConversation(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = store.chatConversations.firstIndex(where: { $0.id == id }) else { return }
        store.chatConversations[idx].title = trimmed
        store.chatConversations[idx].updatedAt = Date()
        persistChat()
    }

    func setChatProvider(conversationID: UUID, providerID: UUID, model: String? = nil) {
        guard store.chatCapableProviders.contains(where: { $0.id == providerID }) else { return }
        guard let idx = store.chatConversations.firstIndex(where: { $0.id == conversationID }) else { return }
        store.chatConversations[idx].providerID = providerID
        if let model, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.chatConversations[idx].model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let p = store.aiProviders.first(where: { $0.id == providerID }) {
            store.chatConversations[idx].model = p.model
        }
        store.chatConversations[idx].updatedAt = Date()
        store.defaultChatProviderID = providerID
        persistChat()
        store.saveToStorage()
    }

    func setChatModel(conversationID: UUID, model: String) {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty,
              let idx = store.chatConversations.firstIndex(where: { $0.id == conversationID }) else { return }
        store.chatConversations[idx].model = m
        store.chatConversations[idx].updatedAt = Date()
        persistChat()
    }

    func clearChatMessages(_ conversationID: UUID) {
        guard let idx = store.chatConversations.firstIndex(where: { $0.id == conversationID }) else { return }
        store.chatConversations[idx].messages = []
        store.chatConversations[idx].updatedAt = Date()
        persistChat()
    }

    /// 发送用户消息并请求回复；仅可使用已配置 Key 的 Provider
    func sendChatMessage(conversationID: UUID, text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let idx = store.chatConversations.firstIndex(where: { $0.id == conversationID }) else {
            throw TranslationError.apiError("对话不存在")
        }

        var conv = store.chatConversations[idx]
        let userMsg = ChatMessage(role: .user, content: trimmed)
        conv.messages.append(userMsg)
        if conv.title == "新对话" {
            conv.title = String(trimmed.prefix(24))
        }
        conv.updatedAt = Date()
        store.chatConversations[idx] = conv
        persistChat()

        let providerID = conv.providerID
            ?? store.defaultChatProviderID
            ?? store.chatCapableProviders.first?.id
        guard let providerID,
              let provider = store.chatCapableProviders.first(where: { $0.id == providerID })
                ?? store.aiProviders.first(where: { $0.id == providerID }),
              !store.loadAIKeys(for: provider.id).isEmpty else {
            var c = store.chatConversations[idx]
            c.messages.append(ChatMessage(
                role: .assistant,
                content: "未配置可用的 AI Provider 或 API Key。请到设置 → AI 设置中添加。",
                isError: true
            ))
            c.updatedAt = Date()
            store.chatConversations[idx] = c
            persistChat()
            throw TranslationError.noProvider
        }

        // 若会话绑定的 Provider 已无 Key，自动切到第一个可用
        var resolved: AIProvider = {
            if store.chatCapableProviders.contains(where: { $0.id == provider.id }) { return provider }
            return store.chatCapableProviders.first ?? provider
        }()
        // 会话级模型覆盖（多模型 Provider）
        let sessionModel = (store.chatConversations.first(where: { $0.id == conversationID })?.model
            ?? conv.model)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !sessionModel.isEmpty {
            resolved = resolved.using(model: sessionModel)
        }
        if conv.providerID != resolved.id {
            conv.providerID = resolved.id
            if let i = store.chatConversations.firstIndex(where: { $0.id == conversationID }) {
                store.chatConversations[i].providerID = resolved.id
            }
        }

        var history: [(role: ChatRole, content: String)] = []
        let system = conv.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !system.isEmpty {
            history.append((.system, system))
        }
        // 限制上下文长度，避免超长请求
        let recent = (store.chatConversations.first(where: { $0.id == conversationID })?.messages ?? conv.messages)
            .filter { !$0.isError }
            .suffix(40)
        for m in recent {
            history.append((m.role, m.content))
        }

        do {
            let reply = try await callAIChatWithProviderKeys(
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
            if let i = store.chatConversations.firstIndex(where: { $0.id == conversationID }) {
                var c = store.chatConversations[i]
                c.messages.append(assistant)
                c.updatedAt = Date()
                store.chatConversations[i] = c
                store.chatConversations.sort { $0.updatedAt > $1.updatedAt }
                persistChat()
            }
        } catch {
            if let i = store.chatConversations.firstIndex(where: { $0.id == conversationID }) {
                var c = store.chatConversations[i]
                c.messages.append(ChatMessage(
                    role: .assistant,
                    content: error.localizedDescription,
                    providerID: resolved.id,
                    providerName: resolved.name,
                    isError: true
                ))
                c.updatedAt = Date()
                store.chatConversations[i] = c
                persistChat()
            }
            throw error
        }
    }

    private func callAIChatWithProviderKeys(
        provider: AIProvider,
        messages: [(role: ChatRole, content: String)],
        maxTokens: Int
    ) async throws -> String {
        // 将调用委托给 AppStore 中已有的 AI 聊天实现（AIService Runtime）
        try await store.callAIChatWithProviderKeys(provider: provider, messages: messages, maxTokens: maxTokens)
    }

    private func persistChat() {
        OfflineCache.saveChatConversations(store.chatConversations)
    }
}
