import Foundation

/// 摘要 Prompt 预设：内置合并、解析、分组绑定、增删改
@MainActor
final class SummaryPresetCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    func ensureSummaryPromptPresets() {
        var byID = Dictionary(uniqueKeysWithValues: store.summaryPromptPresets.map { ($0.id, $0) })
        for built in SummaryPromptPreset.builtInDefaults {
            if byID[built.id] == nil {
                byID[built.id] = built
            } else if var existing = byID[built.id] {
                existing.isBuiltIn = true
                if existing.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    existing.name = built.name
                }
                byID[built.id] = existing
            }
        }
        let builtIDs = SummaryPromptPreset.builtInDefaults.map(\.id)
        var ordered: [SummaryPromptPreset] = []
        for id in builtIDs {
            if let p = byID[id] { ordered.append(p) }
        }
        for p in store.summaryPromptPresets where !builtIDs.contains(p.id) {
            ordered.append(p)
        }
        store.summaryPromptPresets = ordered
        if !store.summaryPromptPresets.contains(where: { $0.id == store.globalSummaryPresetID }) {
            store.globalSummaryPresetID = SummaryPromptPreset.standardID
        }
    }

    func preset(forID id: String) -> SummaryPromptPreset? {
        if id == SummaryPromptPreset.globalID { return nil }
        return store.summaryPromptPresets.first(where: { $0.id == id })
    }

    func displayName(forPresetID id: String) -> String {
        if id == SummaryPromptPreset.globalID { return SummaryPromptPreset.globalName }
        return preset(forID: id)?.name ?? id
    }

    /// 分组预设 → 全局默认 → 自定义/标准模板
    func resolvedSummaryPrompt(for article: Article) -> String {
        ensureSummaryPromptPresets()
        var presetID = SummaryPromptPreset.globalID
        if let feed = store.feeds.first(where: { $0.id == article.feedID }),
           let gid = feed.groupID,
           let group = store.groups.first(where: { $0.id == gid }) {
            presetID = group.summaryPromptPresetID
        }
        if presetID.isEmpty || presetID == SummaryPromptPreset.globalID {
            presetID = store.globalSummaryPresetID
        }
        if let preset = preset(forID: presetID) {
            let t = preset.template.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        let custom = store.summaryPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return SummaryPromptPreset.builtInDefaults.first(where: { $0.id == SummaryPromptPreset.standardID })?.template
            ?? AppStore.defaultSummaryPrompt
    }

    func setGroupSummaryPreset(_ groupID: UUID, presetID: String) {
        guard let idx = store.groups.firstIndex(where: { $0.id == groupID }) else { return }
        store.groups[idx].summaryPromptPresetID = presetID.isEmpty ? SummaryPromptPreset.globalID : presetID
        if !store.groupsLoadFailed { FeedRepository.saveGroups(store.groups) }
        store.saveToStorage()
    }

    func upsertSummaryPreset(_ preset: SummaryPromptPreset) {
        ensureSummaryPromptPresets()
        if let idx = store.summaryPromptPresets.firstIndex(where: { $0.id == preset.id }) {
            store.summaryPromptPresets[idx] = preset
        } else {
            store.summaryPromptPresets.append(preset)
        }
        store.persistSettings()
    }

    func deleteSummaryPreset(id: String) {
        ensureSummaryPromptPresets()
        guard let p = store.summaryPromptPresets.first(where: { $0.id == id }), !p.isBuiltIn else { return }
        store.summaryPromptPresets.removeAll { $0.id == id }
        if store.globalSummaryPresetID == id {
            store.globalSummaryPresetID = SummaryPromptPreset.standardID
        }
        for i in store.feeds.indices where store.feeds[i].summaryPromptPresetID == id {
            store.feeds[i].summaryPromptPresetID = SummaryPromptPreset.globalID
        }
        for i in store.groups.indices where store.groups[i].summaryPromptPresetID == id {
            store.groups[i].summaryPromptPresetID = SummaryPromptPreset.globalID
        }
        if !store.groupsLoadFailed { FeedRepository.saveGroups(store.groups) }
        store.persistSettings()
        store.saveToStorage()
    }

    func resetSummaryPresetToDefault(id: String) {
        guard let built = SummaryPromptPreset.builtInDefaults.first(where: { $0.id == id }) else { return }
        upsertSummaryPreset(built)
    }
}
