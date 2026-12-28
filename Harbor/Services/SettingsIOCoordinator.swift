import Foundation

/// 设置导入导出、Key/引擎探测、OPML/订阅导入导出
@MainActor
final class SettingsIOCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    func exportSettingsJSON(includeSecrets: Bool = false) throws -> Data {
        let groupNameByID = Dictionary(uniqueKeysWithValues: store.groups.map { ($0.id, $0.name) })
        let feedSnaps: [AppStore.FeedSettingsSnapshot] = store.feeds.map { f in
            AppStore.FeedSettingsSnapshot(
                url: f.url,
                title: f.title,
                groupName: f.groupID.flatMap { groupNameByID[$0] },
                fetchFullContentEnabled: f.fetchFullContentEnabled,
                fetchCommentsEnabled: f.fetchCommentsEnabled,
                autoTranslateEnabled: f.autoTranslateEnabled,
                useFullContentURLPrefix: f.useFullContentURLPrefix,
                summaryPromptPresetID: f.summaryPromptPresetID,
                sortOrder: f.sortOrder
            )
        }
        let groupSnaps: [AppStore.GroupSettingsSnapshot] = store.groups.map {
            AppStore.GroupSettingsSnapshot(
                name: $0.name,
                sortOrder: $0.sortOrder,
                summaryPromptPresetID: $0.summaryPromptPresetID
            )
        }
        let snap = store.makePersistedSettings()
        let payload = AppStore.SettingsExportPayload(
            version: 8,
            settings: snap,
            fontSize: store.fontSize,
            listTitleFontSize: store.listTitleFontSize,
            listSummaryFontSize: store.listSummaryFontSize,
            readerTitleFontSize: store.readerTitleFontSize,
            aiSummaryFontSize: store.aiSummaryFontSize,
            feedTitleFontSize: store.feedTitleFontSize,
            groupTitleFontSize: store.groupTitleFontSize,
            titleDisplayMode: store.titleDisplayMode.rawValue,
            defaultTranslationEngine: store.defaultTranslationEngine.rawValue,
            showReadArticles: store.showReadArticles,
            showUnreadCount: store.showUnreadCount,
            translationPrompt: store.translationPrompt,
            summaryPrompt: store.summaryPrompt,
            explainPrompt: store.explainPrompt,
            readRetentionDays: store.readRetentionDays,
            fullContentCacheDays: store.fullContentCacheDays,
            fullContentURLPrefixEnabled: store.fullContentURLPrefixEnabled,
            fullContentURLPrefix: store.fullContentURLPrefix,
            googlebotFullContentFallbackEnabled: store.googlebotFullContentFallbackEnabled,
            feedSortMode: store.feedSortMode.rawValue,
            appFontFamily: store.appFontFamily.rawValue,
            targetLanguage: store.targetLanguage.rawValue,
            aiOutputLanguage: store.aiOutputLanguage.rawValue,
            translationEngineChain: store.translationEngineChain.map(\.rawValue),
            translationConcurrency: store.translationConcurrency,
            verifyTranslationLanguage: store.verifyTranslationLanguage,
            microsoftTranslateRegion: store.microsoftTranslateRegion,
            lingvaCustomBase: store.lingvaCustomBase,
            globalSummaryPresetID: store.globalSummaryPresetID,
            summaryPromptPresets: store.summaryPromptPresets,
            smartInterestFilterEnabled: store.smartInterestFilterEnabled,
            autoMarkLowInterestRead: store.autoMarkLowInterestRead,
            lowInterestThreshold: store.lowInterestThreshold,
            sortByInterestScore: store.sortByInterestScore,
            modelRoutingEnabled: store.modelRoutingEnabled,
            modelRoutingShortLimit: store.modelRoutingShortLimit,
            interestWeights: store.interestWeights,
            defaultChatProviderID: store.defaultChatProviderID,
            ttsVoice: store.ttsVoice,
            ttsRate: store.ttsRate,
            colorTheme: store.colorTheme.rawValue,
            appearanceMode: store.appearanceMode.rawValue,
            aiBlacklistTerms: store.aiBlacklistTerms,
            articleBlacklistTerms: store.articleBlacklistTerms,
            defaultSummaryProviderID: store.defaultSummaryProviderID,
            defaultTranslationProviderID: store.defaultTranslationProviderID,
            defaultExplainProviderID: store.defaultExplainProviderID,
            aiBlacklistFallbackProviderID: store.aiBlacklistFallbackProviderID,
            aiProviders: store.aiProviders,
            translationKeys: includeSecrets ? [
                "google_translate_key": store.loadGoogleKeys().joined(separator: "\n"),
                "microsoft_translate_key": store.loadMicrosoftKeys().joined(separator: "\n"),
                "deepl_translate_key": store.loadDeepLKeys().joined(separator: "\n")
            ].filter { !$0.value.isEmpty } : nil,
            aiKeys: includeSecrets ? Dictionary(uniqueKeysWithValues: store.aiProviders.compactMap { p -> (String, String)? in
                let keys = store.loadAIKeys(for: p.id)
                guard !keys.isEmpty else { return nil }
                return (p.id.uuidString, keys.joined(separator: "\n"))
            }) : nil,
            bookDefaultReadingMode: store.settings.bookDefaultReadingMode,
            bookTTSRate: store.settings.bookTTSRate,
            bookAutoLanguageVoice: store.settings.bookAutoLanguageVoice,
            opdsCatalogs: OPDSCatalogStore().exportItems(includePasswords: includeSecrets),
            books: BookLibrary().exportIndex(),
            bookTTSPositions: BookTTSPositionStore.exportAll(), groups: groupSnaps, feeds: feedSnaps,
            collapsedGroupNames: {
                let nameByID = Dictionary(uniqueKeysWithValues: store.groups.map { ($0.id, $0.name) })
                return store.collapsedGroupIDs.compactMap { nameByID[$0] }
            }(),
            isUngroupedCollapsed: store.isUngroupedCollapsed
        )
        return try JSONEncoder().encode(payload)
    }

    func importSettingsJSON(_ data: Data) throws {
        var data = data
        // UTF-8 BOM
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
            data = data.dropFirst(3)
        }
        // 旧备份缺少字段 / 类型略有差异时尽量兼容
        data = Self.lenientSettingsExportData(data)
        let payload: AppStore.SettingsExportPayload
        do {
            payload = try Self.decodeSettingsExportPayload(data)
        } catch {
            throw NSError(
                domain: "HarborSettingsImport",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "备份格式无法解析（请确认是 Harbor「导出设置」生成的 JSON；若仍失败请反馈版本）：\(error.localizedDescription)"]
            )
        }
        // v6+：整包偏好快照优先（覆盖所有已注册设置，含日后新增字段）
        if let snap = payload.settings {
            store.applyPersistedSettings(snap)
        } else {
            applyLegacyFlatSettingsExport(payload)
        }
        // API Key 与源级开关在快照外，始终按 payload 合并
        for (k, v) in (payload.translationKeys ?? [:]) where !v.isEmpty {
            if k == "deepl_translate_key" {
                let parts = v.components(separatedBy: CharacterSet.newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                store.saveDeepLKeys(parts.isEmpty ? [v] : parts)
            } else {
                Keychain.save(key: k, value: v)
            }
        }
        for (idStr, v) in (payload.aiKeys ?? [:]) where !v.isEmpty {
            guard let uuid = UUID(uuidString: idStr) else { continue }
            let parts = v.components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            store.saveAIKeys(for: uuid, keys: parts.isEmpty ? [v] : parts)
        }
        applyImportedFeedAndGroupSettings(
            groups: payload.groups ?? [],
            feeds: payload.feeds ?? []
        )
        // 书籍：阅读偏好已在 settings 快照 / legacy 中；书架索引 / OPDS / TTS 断点单独合并
        if let opds = payload.opdsCatalogs {
            OPDSCatalogStore().replaceAll(from: opds)
        }
        if let books = payload.books, !books.isEmpty {
            _ = BookLibrary().importIndex(books)
        }
        if let positions = payload.bookTTSPositions, !positions.isEmpty {
            BookTTSPositionStore.importAll(positions)
        }
        if let names = payload.collapsedGroupNames {
            let idByName = Dictionary(uniqueKeysWithValues: store.groups.map { ($0.name, $0.id) })
            store.collapsedGroupIDs = Set(names.compactMap { idByName[$0] })
            if let u = payload.isUngroupedCollapsed {
                store.isUngroupedCollapsed = u
            }
            FeedRepository.saveCollapsedState(groupIDs: store.collapsedGroupIDs, isUngroupedCollapsed: store.isUngroupedCollapsed)
        } else if let u = payload.isUngroupedCollapsed {
            store.isUngroupedCollapsed = u
            FeedRepository.saveCollapsedState(groupIDs: store.collapsedGroupIDs, isUngroupedCollapsed: store.isUngroupedCollapsed)
        }
        store.saveToStorage()
        NotificationCenter.default.post(name: .harborBookDataDidImport, object: nil)
    }


    /// 为旧版设置备份补齐缺失的必填键，避免 Codable 因缺字段整体失败。

    private static func decodeSettingsExportPayload(_ data: Data) throws -> AppStore.SettingsExportPayload {
        let decoders: [JSONDecoder] = {
            let a = JSONDecoder()
            let b = JSONDecoder()
            b.dateDecodingStrategy = .iso8601
            let c = JSONDecoder()
            c.dateDecodingStrategy = .secondsSince1970
            return [a, b, c]
        }()
        var lastError: Error?
        for decoder in decoders {
            do {
                return try decoder.decode(AppStore.SettingsExportPayload.self, from: data)
            } catch {
                lastError = error
            }
        }
        for decoder in decoders {
            if let snap = try? decoder.decode(PersistedAppSettings.self, from: data) {
                return AppStore.SettingsExportPayload(version: 1, settings: snap)
            }
        }
        if var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for key in ["books", "bookTTSPositions", "summaryPromptPresets", "opdsCatalogs"] {
                obj.removeValue(forKey: key)
            }
            if let stripped = try? JSONSerialization.data(withJSONObject: obj) {
                for decoder in decoders {
                    if let p = try? decoder.decode(AppStore.SettingsExportPayload.self, from: stripped) {
                        return p
                    }
                }
            }
            let keep = Set([
                "version", "settings", "fontSize", "listTitleFontSize", "listSummaryFontSize",
                "readerTitleFontSize", "aiSummaryFontSize", "feedTitleFontSize", "groupTitleFontSize",
                "titleDisplayMode", "defaultTranslationEngine", "showReadArticles", "showUnreadCount",
                "translationPrompt", "summaryPrompt", "explainPrompt", "readRetentionDays",
                "fullContentCacheDays", "ttsVoice", "colorTheme", "aiBlacklistTerms",
                "articleBlacklistTerms", "aiProviders", "translationKeys", "aiKeys",
                "feeds", "groups", "collapsedGroupNames", "isUngroupedCollapsed"
            ])
            let minimal = obj.filter { keep.contains($0.key) }
            if let stripped = try? JSONSerialization.data(withJSONObject: minimal) {
                for decoder in decoders {
                    if let p = try? decoder.decode(AppStore.SettingsExportPayload.self, from: stripped) {
                        return p
                    }
                }
            }
        }
        throw lastError ?? NSError(
            domain: "HarborSettingsImport",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "无法识别的备份 JSON"]
        )
    }

    private static func lenientSettingsExportData(_ data: Data) -> Data {
        guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return data
        }
        // 纯 PersistedAppSettings 快照（无 version）：包一层
        if root["version"] == nil, root["fontSize"] != nil, root["settings"] == nil,
           root["feeds"] == nil, root["aiProviders"] == nil {
            root = ["version": 1, "settings": root]
        }
        var patched = root
        let defaults: [String: Any] = [
            "version": 1,
            "fontSize": 17.0,
            "listTitleFontSize": 17.0,
            "listSummaryFontSize": 14.0,
            "readerTitleFontSize": 22.0,
            "aiSummaryFontSize": 16.0,
            "feedTitleFontSize": 17.0,
            "groupTitleFontSize": 15.0,
            "titleDisplayMode": "original",
            "defaultTranslationEngine": "google",
            "showReadArticles": true,
            "translationPrompt": "",
            "summaryPrompt": "",
            "explainPrompt": "",
            "readRetentionDays": 7,
            "fullContentCacheDays": 7,
            "ttsVoice": "",
            "colorTheme": "system",
            "aiBlacklistTerms": [],
            "articleBlacklistTerms": [],
            "aiProviders": []
        ]
        for (k, v) in defaults where patched[k] == nil {
            patched[k] = v
        }
        // Int → Double（旧备份字号有时是整数）
        for key in ["fontSize", "listTitleFontSize", "listSummaryFontSize", "readerTitleFontSize",
                    "aiSummaryFontSize", "feedTitleFontSize", "groupTitleFontSize", "ttsRate", "bookTTSRate"] {
            if let i = patched[key] as? Int {
                patched[key] = Double(i)
            }
        }
        if !(patched["aiProviders"] is [Any]) {
            patched["aiProviders"] = []
        }
        if !(patched["aiBlacklistTerms"] is [Any]) {
            patched["aiBlacklistTerms"] = []
        }
        if !(patched["articleBlacklistTerms"] is [Any]) {
            patched["articleBlacklistTerms"] = []
        }
        // 嵌套 settings 同样做数字修正
        if var settings = patched["settings"] as? [String: Any] {
            for key in ["fontSize", "listTitleFontSize", "listSummaryFontSize", "readerTitleFontSize",
                        "aiSummaryFontSize", "feedTitleFontSize", "groupTitleFontSize", "ttsRate",
                        "bookTTSRate", "readerLineHeight", "readerParagraphSpacing", "readerFirstLineIndentEm"] {
                if let i = settings[key] as? Int {
                    settings[key] = Double(i)
                }
            }
            patched["settings"] = settings
        }
        return (try? JSONSerialization.data(withJSONObject: patched)) ?? data
    }

    private func applyLegacyFlatSettingsExport(_ payload: AppStore.SettingsExportPayload) {
        store.fontSize = payload.fontSize
        store.listTitleFontSize = payload.listTitleFontSize
        store.listSummaryFontSize = payload.listSummaryFontSize
        store.readerTitleFontSize = payload.readerTitleFontSize
        store.aiSummaryFontSize = payload.aiSummaryFontSize
        store.feedTitleFontSize = payload.feedTitleFontSize
        store.groupTitleFontSize = payload.groupTitleFontSize
        if let m = TitleDisplayMode(rawValue: payload.titleDisplayMode) { store.titleDisplayMode = m }
        if let e = TranslationEngine(rawValue: payload.defaultTranslationEngine) { store.defaultTranslationEngine = e }
        store.showReadArticles = payload.showReadArticles
        if let v = payload.showUnreadCount { store.showUnreadCount = v }
        store.translationPrompt = payload.translationPrompt
        store.summaryPrompt = payload.summaryPrompt
        store.explainPrompt = payload.explainPrompt
        store.readRetentionDays = payload.readRetentionDays
        store.fullContentCacheDays = payload.fullContentCacheDays
        if let enabled = payload.fullContentURLPrefixEnabled {
            store.fullContentURLPrefixEnabled = enabled
        }
        if let prefix = payload.fullContentURLPrefix {
            store.fullContentURLPrefix = prefix
        }
        // v6+ 完整 settings 快照会带 prefixes；扁平旧备份仅有单串时上面已写入
        if let snap = payload.settings, !snap.fullContentURLPrefixes.isEmpty {
            store.fullContentURLPrefixes = snap.fullContentURLPrefixes
        } else if store.fullContentURLPrefixes.isEmpty {
            let legacy = store.fullContentURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                store.fullContentURLPrefixes = [
                    FullContentURLPrefixEntry(prefix: legacy, encodeOriginalURL: false, isEnabled: true)
                ]
            }
        }
        if store.fullContentURLPrefixEnabled {
            store.ensureFullContentURLPrefixesSeeded()
        }
        if let gb = payload.googlebotFullContentFallbackEnabled {
            store.googlebotFullContentFallbackEnabled = gb
        }
        if let fam = payload.appFontFamily, let f = AppFontFamily(rawValue: fam) {
            store.appFontFamily = f
        }
        if let raw = payload.targetLanguage, let lang = AppLanguage(rawValue: raw) {
            store.targetLanguage = lang
        }
        if let raw = payload.aiOutputLanguage, let lang = AppLanguage(rawValue: raw) {
            store.aiOutputLanguage = lang
        }
        if let chain = payload.translationEngineChain {
            let engines = chain.compactMap { TranslationEngine(rawValue: $0) }
            if !engines.isEmpty { store.translationEngineChain = engines }
        }
        if let n = payload.translationConcurrency {
            store.translationConcurrency = max(0, n)
        }
        if let v = payload.verifyTranslationLanguage {
            store.verifyTranslationLanguage = v
        }
        if let region = payload.microsoftTranslateRegion {
            store.microsoftTranslateRegion = region
        }
        if let base = payload.lingvaCustomBase {
            store.lingvaCustomBase = base
        }
        if let id = payload.globalSummaryPresetID, !id.isEmpty {
            store.globalSummaryPresetID = id
        }
        if let presets = payload.summaryPromptPresets, !presets.isEmpty {
            store.summaryPromptPresets = presets
        }
        if let v = payload.smartInterestFilterEnabled { store.smartInterestFilterEnabled = v }
        if let v = payload.autoMarkLowInterestRead { store.autoMarkLowInterestRead = v }
        if let v = payload.lowInterestThreshold {
            store.lowInterestThreshold = min(1, max(0, v))
        }
        if let v = payload.sortByInterestScore { store.sortByInterestScore = v }
        if let v = payload.modelRoutingEnabled { store.modelRoutingEnabled = v }
        if let v = payload.modelRoutingShortLimit {
            store.modelRoutingShortLimit = max(100, v)
        }
        if let w = payload.interestWeights { store.interestWeights = w }
        if let id = payload.defaultChatProviderID { store.defaultChatProviderID = id }
        store.ttsVoice = payload.ttsVoice
        if let r = payload.ttsRate {
            store.ttsRate = min(2.0, max(0.5, r))
            store.settings.bookTTSRate = store.ttsRate
        }
        if let mode = payload.bookDefaultReadingMode, !mode.isEmpty {
            store.settings.bookDefaultReadingMode = mode
        }
        if let r = payload.bookTTSRate {
            store.settings.bookTTSRate = min(2.0, max(0.5, r))
            store.ttsRate = store.settings.bookTTSRate
        }
        if let v = payload.bookAutoLanguageVoice {
            store.settings.bookAutoLanguageVoice = v
        }
        if let th = ReadingTheme(rawValue: payload.colorTheme) {
            store.colorTheme = th
        } else {
            switch payload.colorTheme {
            case "azure": store.colorTheme = .classicLight
            case "sepia": store.colorTheme = .sepiaPaper
            case "midnight": store.colorTheme = .midnightBlue
            case "forest": store.colorTheme = .forestSage
            case "graphite": store.colorTheme = .nightDark
            default: break
            }
        }
        if let raw = payload.appearanceMode, let mode = AppearanceMode(rawValue: raw) { store.appearanceMode = mode }
        store.aiBlacklistTerms = payload.aiBlacklistTerms
        store.articleBlacklistTerms = payload.articleBlacklistTerms
        store.defaultSummaryProviderID = payload.defaultSummaryProviderID
        store.defaultTranslationProviderID = payload.defaultTranslationProviderID
        store.defaultExplainProviderID = payload.defaultExplainProviderID
        store.aiBlacklistFallbackProviderID = payload.aiBlacklistFallbackProviderID
        if !payload.aiProviders.isEmpty { store.aiProviders = payload.aiProviders }
        if let sortRaw = payload.feedSortMode, let sort = FeedSortMode(rawValue: sortRaw) {
            store.feedSortMode = sort
        }
    }

    private func applyImportedFeedAndGroupSettings(
        groups groupSnaps: [AppStore.GroupSettingsSnapshot],
        feeds feedSnaps: [AppStore.FeedSettingsSnapshot]
    ) {
        guard !groupSnaps.isEmpty || !feedSnaps.isEmpty else { return }

        for g in groupSnaps {
            let name = g.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if let idx = store.groups.firstIndex(where: { $0.name == name }) {
                if let order = g.sortOrder {
                    store.groups[idx].sortOrder = order
                }
                if let pid = g.summaryPromptPresetID, !pid.isEmpty {
                    store.groups[idx].summaryPromptPresetID = pid
                }
            } else {
                store.groups.append(FeedGroup(
                    name: name,
                    sortOrder: g.sortOrder ?? store.groups.count,
                    summaryPromptPresetID: g.summaryPromptPresetID ?? SummaryPromptPreset.globalID
                ))
            }
        }
        if !store.groupsLoadFailed { FeedRepository.saveGroups(store.groups) }

        let groupIDByName = Dictionary(uniqueKeysWithValues: store.groups.map { ($0.name, $0.id) })
        var touched = false
        for snap in feedSnaps {
            let key = AppStore.canonicalLink(snap.url)
            guard !key.isEmpty else { continue }
            let gName = snap.groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let groupID = (gName?.isEmpty == false) ? groupIDByName[gName!] : nil
            if let i = store.feeds.firstIndex(where: { AppStore.canonicalLink($0.url) == key }) {
                if let v = snap.fetchFullContentEnabled { store.feeds[i].fetchFullContentEnabled = v }
                if let v = snap.fetchCommentsEnabled { store.feeds[i].fetchCommentsEnabled = v }
                if let v = snap.autoTranslateEnabled { store.feeds[i].autoTranslateEnabled = v }
                if let v = snap.useFullContentURLPrefix { store.feeds[i].useFullContentURLPrefix = v }
                if let v = snap.summaryPromptPresetID, !v.isEmpty { store.feeds[i].summaryPromptPresetID = v }
                if let v = snap.sortOrder { store.feeds[i].sortOrder = v }
                if let title = snap.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                    store.feeds[i].title = title
                }
                if groupID != nil { store.feeds[i].groupID = groupID }
                touched = true
            } else {
                // 备份中的源本地不存在时一并恢复订阅（无文章，刷新后拉取）
                let title = snap.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let feed = RSSFeed(
                    title: (title?.isEmpty == false) ? title! : snap.url,
                    url: snap.url,
                    groupID: groupID,
                    fetchFullContentEnabled: snap.fetchFullContentEnabled ?? true,
                    fetchCommentsEnabled: snap.fetchCommentsEnabled ?? false,
                    autoTranslateEnabled: snap.autoTranslateEnabled ?? true,
                    useFullContentURLPrefix: snap.useFullContentURLPrefix ?? false,
                    summaryPromptPresetID: snap.summaryPromptPresetID ?? SummaryPromptPreset.globalID,
                    sortOrder: snap.sortOrder ?? store.feeds.count
                )
                store.feeds.append(feed)
                touched = true
            }
        }
        if touched {
            store.articleFlagsEpoch &+= 1
            store.articleStateCoordinator.rebuildArticleIndex()
        }
    }

    func probeGoogleKey(_ key: String) async -> Bool {
        // 兼容旧调用；Google 已固定无 Key
        do {
            let out = try await GoogleTranslate.translate(text: "Hello", targetLang: store.targetLanguage.googleCode)
            return !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } catch {
            return false
        }
    }

    func probeMicrosoftKey(_ key: String) async -> Bool {
        do {
            let out = try await MicrosoftTranslate.translate(
                text: "Hello",
                apiKey: key,
                region: store.microsoftTranslateRegion,
                targetLang: store.targetLanguage.microsoftCode
            )
            return !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } catch {
            return false
        }
    }

    func probeDeepLKey(_ key: String) async -> Bool {
        do {
            let out = try await DeepLTranslate.translate(
                text: "Hello",
                apiKey: key,
                targetLang: store.targetLanguage.deeplCode
            )
            return !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } catch {
            return false
        }
    }

    func probeAIKey(provider: AIProvider, key: String) async -> Bool {
        let prompt = "Reply with exactly: OK"
        do {
            let text = try await callAI(prompt: prompt, provider: provider, apiKey: key, maxTokens: 16)
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } catch {
            return false
        }
    }

    private func maskKeyForTest(_ key: String) -> String {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.count > 8 else { return String(repeating: "•", count: max(4, k.count)) }
        return String(k.prefix(4)) + "…" + String(k.suffix(4))
    }

    func testAIProvider(_ providerID: UUID?) async throws -> String {
        guard let id = providerID,
              let provider = store.aiProviders.first(where: { $0.id == id }) else {
            throw TranslationError.noProvider
        }
        let keys = store.loadAIKeys(for: id)
        guard !keys.isEmpty else {
            throw TranslationError.apiError("未配置 API Key")
        }
        let prompt = "You are a connectivity probe. Reply with exactly the two letters: OK"
        var lines: [String] = ["\(provider.name)：共 \(keys.count) 个 Key"]
        var okCount = 0
        for (i, key) in keys.enumerated() {
            let label = "Key\(i + 1) (\(maskKeyForTest(key)))"
            do {
                let text = try await callAI(prompt: prompt, provider: provider, apiKey: key, maxTokens: 32)
                let preview = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if preview.isEmpty {
                    lines.append("• \(label)：不可用（空响应）")
                } else {
                    okCount += 1
                    lines.append("• \(label)：可用")
                }
            } catch {
                lines.append("• \(label)：不可用 — \(error.localizedDescription)")
            }
        }
        lines.append(okCount > 0 ? "结果：\(okCount)/\(keys.count) 可用" : "结果：全部不可用")
        if okCount == 0 {
            throw TranslationError.apiError(lines.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n")
    }

    func testTranslationEngine(_ engine: TranslationEngine? = nil) async throws -> String {
        let eng = engine ?? store.defaultTranslationEngine
        let sample = "Hello, world."
        switch eng {
        case .google:
            do {
                let out = try await GoogleTranslate.translate(text: sample, targetLang: store.targetLanguage.googleCode)
                let preview = out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !preview.isEmpty else { throw TranslationError.apiError("返回空译文") }
                return "Google（免 Key）：可用\n试译：\(preview.prefix(60))"
            } catch {
                throw TranslationError.apiError("Google（免 Key）：不可用 — \(error.localizedDescription)")
            }
        case .mymemory:
            do {
                let out = try await MyMemoryTranslate.translate(text: sample, targetLang: store.targetLanguage.mymemoryCode)
                let preview = out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !preview.isEmpty else { throw TranslationError.apiError("MyMemory 返回空译文") }
                return "MyMemory（无需 Key）：可用\n试译：\(preview.prefix(60))"
            } catch {
                throw TranslationError.apiError("MyMemory（无需 Key）：不可用 — \(error.localizedDescription)")
            }
        case .lingva:
            do {
                let out = try await LingvaTranslate.translate(
                    text: sample,
                    targetLang: store.targetLanguage.googleCode,
                    customBase: store.lingvaCustomBase.isEmpty ? nil : store.lingvaCustomBase
                )
                let preview = out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !preview.isEmpty else { throw TranslationError.apiError("Lingva 返回空译文") }
                let hostHint = store.lingvaCustomBase.isEmpty ? "公共实例" : store.lingvaCustomBase
                return "Lingva（\(hostHint)）：可用\n试译：\(preview.prefix(60))"
            } catch {
                throw TranslationError.apiError("Lingva：不可用 — \(error.localizedDescription)")
            }
        case .yandex:
            do {
                let out = try await YandexTranslate.translate(text: sample, targetLang: store.targetLanguage.googleCode)
                let preview = out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !preview.isEmpty else { throw TranslationError.apiError("Yandex 返回空译文") }
                return "Yandex（免 Key）：可用\n试译：\(preview.prefix(60))"
            } catch {
                throw TranslationError.apiError("Yandex：不可用 — \(error.localizedDescription)")
            }
        case .azure:
            do {
                let out = try await AzureBingTranslate.translate(text: sample, targetLang: store.targetLanguage.microsoftCode)
                let preview = out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !preview.isEmpty else { throw TranslationError.apiError("Azure/Bing 返回空译文") }
                return "Azure/Bing（免 Key）：可用\n试译：\(preview.prefix(60))"
            } catch {
                throw TranslationError.apiError("Azure/Bing：不可用 — \(error.localizedDescription)")
            }
        case .microsoft:
            let keys = store.loadMicrosoftKeys()
            guard !keys.isEmpty else { throw TranslationError.apiError("Microsoft：未配置 API Key") }
            var lines: [String] = ["Microsoft：共 \(keys.count) 个 Key · 区域 \(store.microsoftTranslateRegion.isEmpty ? "global" : store.microsoftTranslateRegion)"]
            var ok = 0
            for (i, key) in keys.enumerated() {
                let label = "Key\(i + 1) (\(maskKeyForTest(key)))"
                do {
                    let out = try await MicrosoftTranslate.translate(text: sample, apiKey: key, region: store.microsoftTranslateRegion, targetLang: store.targetLanguage.microsoftCode)
                    if out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lines.append("• \(label)：不可用（空译文）")
                    } else {
                        ok += 1
                        lines.append("• \(label)：可用")
                    }
                } catch {
                    lines.append("• \(label)：不可用 — \(error.localizedDescription)")
                }
            }
            lines.append(ok > 0 ? "结果：\(ok)/\(keys.count) 可用" : "结果：全部不可用")
            if ok == 0 { throw TranslationError.apiError(lines.joined(separator: "\n")) }
            return lines.joined(separator: "\n")
        case .deepl:
            let keys = store.loadDeepLKeys()
            guard !keys.isEmpty else {
                throw TranslationError.apiError("DeepL：未配置 API Key")
            }
            var lines: [String] = ["DeepL：共 \(keys.count) 个 Key"]
            var okCount = 0
            let lang = store.targetLanguage.deeplCode
            for (i, key) in keys.enumerated() {
                let label = "Key\(i + 1) (\(maskKeyForTest(key)))"
                do {
                    let out = try await DeepLTranslate.translate(text: sample, apiKey: key, targetLang: lang)
                    let preview = out.trimmingCharacters(in: .whitespacesAndNewlines)
                    if preview.isEmpty {
                        lines.append("• \(label)：不可用（空译文）")
                    } else {
                        okCount += 1
                        lines.append("• \(label)：可用 — \(preview.prefix(40))")
                    }
                } catch {
                    lines.append("• \(label)：不可用 — \(error.localizedDescription)")
                }
            }
            lines.append(okCount > 0 ? "结果：\(okCount)/\(keys.count) 可用" : "结果：全部不可用")
            if okCount == 0 {
                throw TranslationError.apiError(lines.joined(separator: "\n"))
            }
            return lines.joined(separator: "\n")
        case .ai:
            let id = store.defaultTranslationProviderID ?? store.defaultSummaryProviderID
            return try await testAIProvider(id)
        }
    }

    func exportOPML() -> String {
        var lines: [String] = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<opml version=\"2.0\">", "  <head><title>Harbor Subscriptions</title></head>", "  <body>"]
        func xmlEscape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "\u{0026}amp;").replacingOccurrences(of: "<", with: "\u{0026}lt;").replacingOccurrences(of: ">", with: "\u{0026}gt;").replacingOccurrences(of: "\"", with: "\u{0026}quot;")
        }
        for section in store.feedsByGroup {
            if let g = section.group {
                lines.append("    <outline text=\"\(xmlEscape(g.name))\" title=\"\(xmlEscape(g.name))\">")
                for f in section.feeds {
                    lines.append("      <outline type=\"rss\" text=\"\(xmlEscape(f.title))\" title=\"\(xmlEscape(f.title))\" xmlUrl=\"\(xmlEscape(f.url))\" />")
                }
                lines.append("    </outline>")
            } else {
                for f in section.feeds {
                    lines.append("    <outline type=\"rss\" text=\"\(xmlEscape(f.title))\" title=\"\(xmlEscape(f.title))\" xmlUrl=\"\(xmlEscape(f.url))\" />")
                }
            }
        }
        lines.append("  </body>")
        lines.append("</opml>")
        return lines.joined(separator: "\n")
    }

    func writeExportFile(content: String, filename: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            guard let data = content.data(using: .utf8) else { return nil }
            try data.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }

    func importSubscriptions(data: Data) -> SubscriptionImportResult {
        let items = OPMLParser(data: data).parse()
        if !items.isEmpty {
            var added = 0; var skipped = 0
            let existing = Set(store.feeds.map { AppStore.canonicalLink($0.url) })
            for item in items {
                let key = AppStore.canonicalLink(item.url)
                guard !key.isEmpty else { continue }
                if existing.contains(key) { skipped += 1; continue }
                var feed = RSSFeed(title: item.title.isEmpty ? key : item.title, url: item.url)
                feed.fetchCommentsEnabled = CommentFetcher.shouldAutoEnableComments(feedURL: item.url)
                if let gname = item.groupName, !gname.isEmpty {
                    if let g = store.groups.first(where: { $0.name == gname }) { feed.groupID = g.id }
                    else {
                        let order = (store.groups.map(\.sortOrder).max() ?? -1) + 1
                        let g = FeedGroup(name: gname, sortOrder: order)
                        store.groups.append(g); feed.groupID = g.id
                    }
                }
                if let gname = item.groupName, !gname.isEmpty, let gid = feed.groupID {
                    SyncMetaStore.recordGroupUpsert(groupID: gid, name: gname)
                }
                SyncMetaStore.recordFeedUpsert(canonicalURL: key)
                store.feeds.append(feed); added += 1
            }
            if added > 0 { store.saveToStorage() }
            return SubscriptionImportResult(added: added, skipped: skipped, kind: "opml")
        }
        if let link = FeedParser.extractFeedLink(from: data), !link.isEmpty {
            let url = AppStore.canonicalLink(link)
            if store.feeds.contains(where: { AppStore.canonicalLink($0.url) == url }) {
                return SubscriptionImportResult(added: 0, skipped: 1, kind: "rss")
            }
            let title = FeedParser.extractFeedTitle(from: data) ?? url
            var feed = RSSFeed(title: title, url: link)
            feed.fetchCommentsEnabled = CommentFetcher.shouldAutoEnableComments(feedURL: link)
            store.feeds.append(feed)
            if !url.isEmpty {
                SyncMetaStore.recordFeedUpsert(canonicalURL: url)
            }
            store.saveToStorage()
            return SubscriptionImportResult(added: 1, skipped: 0, kind: "rss")
        }
        return SubscriptionImportResult(added: 0, skipped: 0, kind: "empty")
    }

}
