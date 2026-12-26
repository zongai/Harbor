import Foundation

/// 设置与 feeds 持久化：编解码、防抖写盘、启动加载
@MainActor
final class AppPersistenceCoordinator {
    unowned let store: AppStore
    private var pendingFeedsPersistTask: Task<Void, Never>?

    init(store: AppStore) {
        self.store = store
    }

    func persistSettings() {
        let settings = makePersistedSettings()
        SettingsRepository.save(settings)
        if let data = try? JSONEncoder().encode(store.makePersistedSettingsForCloud()) {
            ICloudSyncService.noteLocalSettingsChanged(encoded: data)
        }
        store.scheduleICloudPush(kind: .settings)
    }

        func makePersistedSettings() -> PersistedAppSettings {
        PersistedAppSettings(
            fontSize: store.fontSize,
            listTitleFontSize: store.listTitleFontSize,
            listSummaryFontSize: store.listSummaryFontSize,
            readerTitleFontSize: store.readerTitleFontSize,
            aiSummaryFontSize: store.aiSummaryFontSize,
            feedTitleFontSize: store.feedTitleFontSize,
            groupTitleFontSize: store.groupTitleFontSize,
            titleDisplayMode: store.titleDisplayMode,
            defaultTranslationEngine: store.defaultTranslationEngine,
            translationEngineChain: store.translationEngineChain,
            showReadArticles: store.showReadArticles,
            showUnreadCount: store.showUnreadCount,
            translationPrompt: store.translationPrompt,
            translationRefinementPrompt: store.translationRefinementPrompt,
            summaryPrompt: store.summaryPrompt,
            explainPrompt: store.explainPrompt,
            readRetentionDays: store.readRetentionDays,
                        fullContentCacheDays: store.fullContentCacheDays,
            wifiPrefetchFullContent: store.wifiPrefetchFullContent,
            wifiPrefetchMaxArticles: store.wifiPrefetchMaxArticles,
            wifiPrefetchUnreadOnly: store.wifiPrefetchUnreadOnly,
            fullContentURLPrefixEnabled: store.fullContentURLPrefixEnabled,
            fullContentURLPrefix: store.fullContentURLPrefix,
            fullContentURLPrefixes: store.fullContentURLPrefixes,
            googlebotFullContentFallbackEnabled: store.googlebotFullContentFallbackEnabled,
            globalSummaryPresetID: store.globalSummaryPresetID,
            summaryPromptPresets: store.summaryPromptPresets,
            smartInterestFilterEnabled: store.smartInterestFilterEnabled,
            autoMarkLowInterestRead: store.autoMarkLowInterestRead,
            lowInterestThreshold: store.lowInterestThreshold,
            sortByInterestScore: store.sortByInterestScore,
            modelRoutingEnabled: store.modelRoutingEnabled,
            modelRoutingShortLimit: store.modelRoutingShortLimit,
            interestWeights: store.interestWeights,
            ttsVoice: store.ttsVoice,
            ttsRate: store.ttsRate,
            colorThemeRaw: store.colorTheme.rawValue,
            appearanceModeRaw: store.appearanceMode.rawValue,
            appFontFamilyRaw: store.appFontFamily.rawValue,
            feedSortModeRaw: store.feedSortMode.rawValue,
            targetLanguage: store.targetLanguage,
            translationConcurrency: store.translationConcurrency,
            verifyTranslationLanguage: store.verifyTranslationLanguage,
            microsoftTranslateRegion: store.microsoftTranslateRegion,
            lingvaCustomBase: store.lingvaCustomBase,
            aiOutputLanguage: store.aiOutputLanguage,
            aiProviders: store.aiProviders,
            defaultSummaryProviderID: store.defaultSummaryProviderID,
            defaultTranslationProviderID: store.defaultTranslationProviderID,
            defaultExplainProviderID: store.defaultExplainProviderID,
            aiBlacklistTerms: store.aiBlacklistTerms,
            articleBlacklistTerms: store.articleBlacklistTerms,
            aiBlacklistFallbackProviderID: store.aiBlacklistFallbackProviderID,
            defaultChatProviderID: store.defaultChatProviderID,
            bookDefaultReadingMode: store.settings.bookDefaultReadingMode,
            bookTTSRate: store.settings.bookTTSRate,
            bookAutoLanguageVoice: store.settings.bookAutoLanguageVoice,
            bookLayoutMode: store.settings.bookLayoutMode,
            readerLineHeight: store.settings.readerLineHeight,
            readerParagraphSpacing: store.settings.readerParagraphSpacing,
            readerFirstLineIndentEm: store.settings.readerFirstLineIndentEm,
            iCloudSyncEnabled: ICloudSyncService.isEnabled
        )
    }


    func applyPersistedSettings(_ s: PersistedAppSettings) {
        store.fontSize = s.fontSize
        store.listTitleFontSize = s.listTitleFontSize
        store.listSummaryFontSize = s.listSummaryFontSize
        store.readerTitleFontSize = s.readerTitleFontSize
        store.aiSummaryFontSize = s.aiSummaryFontSize
        store.feedTitleFontSize = s.feedTitleFontSize
        store.groupTitleFontSize = s.groupTitleFontSize
        store.titleDisplayMode = s.titleDisplayMode
        store.defaultTranslationEngine = s.defaultTranslationEngine
        store.translationEngineChain = s.translationEngineChain
        store.showReadArticles = s.showReadArticles
        store.showUnreadCount = s.showUnreadCount
        store.translationPrompt = s.translationPrompt
        store.translationRefinementPrompt = s.translationRefinementPrompt
        store.summaryPrompt = s.summaryPrompt
        store.explainPrompt = s.explainPrompt
        AppStore.migrateLegacyDefaultPrompts(
            translation: &store.translationPrompt,
            summary: &store.summaryPrompt,
            explain: &store.explainPrompt
        )
        store.readRetentionDays = s.readRetentionDays
        store.fullContentCacheDays = s.fullContentCacheDays
        store.wifiPrefetchFullContent = s.wifiPrefetchFullContent
        store.wifiPrefetchMaxArticles = min(100, max(5, s.wifiPrefetchMaxArticles))
        store.wifiPrefetchUnreadOnly = s.wifiPrefetchUnreadOnly
        store.fullContentURLPrefixEnabled = s.fullContentURLPrefixEnabled
        store.fullContentURLPrefix = s.fullContentURLPrefix
        store.fullContentURLPrefixes = s.fullContentURLPrefixes
        if store.fullContentURLPrefixEnabled {
            store.ensureFullContentURLPrefixesSeeded()
        }
        store.googlebotFullContentFallbackEnabled = s.googlebotFullContentFallbackEnabled
        store.globalSummaryPresetID = s.globalSummaryPresetID
        store.summaryPromptPresets = s.summaryPromptPresets
        store.ensureSummaryPromptPresets()
        if !store.summaryPromptPresets.contains(where: { $0.id == store.globalSummaryPresetID }) {
            store.globalSummaryPresetID = SummaryPromptPreset.standardID
        }
        store.smartInterestFilterEnabled = s.smartInterestFilterEnabled
        store.autoMarkLowInterestRead = s.autoMarkLowInterestRead
        store.lowInterestThreshold = s.lowInterestThreshold
        store.sortByInterestScore = s.sortByInterestScore
        store.modelRoutingEnabled = s.modelRoutingEnabled
        store.modelRoutingShortLimit = s.modelRoutingShortLimit
        store.interestWeights = s.interestWeights
        store.ttsVoice = s.ttsVoice
        store.ttsRate = s.ttsRate
        store.settings.bookDefaultReadingMode = s.bookDefaultReadingMode
        store.settings.bookTTSRate = s.bookTTSRate
        store.settings.bookAutoLanguageVoice = s.bookAutoLanguageVoice
        store.settings.bookLayoutMode = s.bookLayoutMode
        store.settings.readerLineHeight = min(2.5, max(1.15, s.readerLineHeight))
        store.settings.readerParagraphSpacing = min(1.8, max(0.15, s.readerParagraphSpacing))
        store.settings.readerFirstLineIndentEm = min(3.0, max(0, s.readerFirstLineIndentEm))
        ICloudSyncService.isEnabled = s.iCloudSyncEnabled
        if let theme = ReadingTheme(rawValue: s.colorThemeRaw) {
            store.colorTheme = theme
        } else {
            switch s.colorThemeRaw {
            case "azure": store.colorTheme = .classicLight
            case "sepia": store.colorTheme = .sepiaPaper
            case "midnight": store.colorTheme = .midnightBlue
            case "forest": store.colorTheme = .forestSage
            case "graphite": store.colorTheme = .nightDark
            default: break
            }
        }
        if let mode = AppearanceMode(rawValue: s.appearanceModeRaw) {
            store.appearanceMode = mode
        }
        if let font = AppFontFamily(rawValue: s.appFontFamilyRaw) {
            store.appFontFamily = font
        }
        if let sort = FeedSortMode(rawValue: s.feedSortModeRaw) {
            store.feedSortMode = sort
        }
        store.targetLanguage = s.targetLanguage
        store.translationConcurrency = s.translationConcurrency
        store.verifyTranslationLanguage = s.verifyTranslationLanguage
        store.microsoftTranslateRegion = s.microsoftTranslateRegion
        store.lingvaCustomBase = s.lingvaCustomBase
        store.aiOutputLanguage = s.aiOutputLanguage
        store.aiProviders = s.aiProviders
        store.defaultSummaryProviderID = s.defaultSummaryProviderID
        store.defaultTranslationProviderID = s.defaultTranslationProviderID
        store.defaultExplainProviderID = s.defaultExplainProviderID
        store.aiBlacklistTerms = s.aiBlacklistTerms
        store.articleBlacklistTerms = s.articleBlacklistTerms
        store.aiBlacklistFallbackProviderID = s.aiBlacklistFallbackProviderID
        store.defaultChatProviderID = s.defaultChatProviderID
    }



    func scheduleFeedsPersist() {
        // 加载失败时禁止写 store.feeds，防止覆盖原损坏文件
        guard !store.feedsLoadFailed else { return }
        pendingFeedsPersistTask?.cancel()
        pendingFeedsPersistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: AppStore.feedsPersistDelayNs)
            guard !Task.isCancelled else { return }
            pendingFeedsPersistTask = nil
            store.cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
            // 持久化串行化：确保旧快照不覆盖新数据
            PersistenceQueue.shared.sync {
                FeedRepository.saveFeeds(store.feeds)
            }
            store.articleStateCoordinator.persistReadLinks()
            store.articleStateCoordinator.persistFavoriteLinks()
            // 已读/收藏路径：长防抖推 iCloud，避免每次点已读都全量推
            store.scheduleICloudPush(kind: .readState)
        }
    }

    func flushPendingFeedsPersist() {
        // 加载失败时禁止写 store.feeds，防止覆盖原损坏文件
        guard !store.feedsLoadFailed else { return }
        pendingFeedsPersistTask?.cancel()
        pendingFeedsPersistTask = nil
        store.cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
        // 持久化串行化
        PersistenceQueue.shared.sync {
            FeedRepository.saveFeeds(store.feeds)
        }
        store.articleStateCoordinator.persistReadLinks()
        store.articleStateCoordinator.persistFavoriteLinks()
    }

    func saveToStorage() {
        // 合并未刷盘的已读/收藏变更，避免被后续逻辑覆盖为旧快照
        pendingFeedsPersistTask?.cancel()
        pendingFeedsPersistTask = nil
        store.cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
        // 加载失败时禁止写 store.feeds
        guard !store.feedsLoadFailed else { return }
        // 持久化串行化：保证 store.feeds 写入顺序
        PersistenceQueue.shared.sync {
            FeedRepository.saveFeeds(store.feeds)
        }
        if !store.groupsLoadFailed { FeedRepository.saveGroups(store.groups) }
        store.persistCollapsedGroups()
        store.articleStateCoordinator.persistReadLinks()
        store.articleStateCoordinator.persistFavoriteLinks()
        SettingsRepository.save(makePersistedSettings())
        store.aiChatCoordinator.persist()
        store.scheduleICloudPush(kind: .catalog)
    }

    func loadFromStorage() {
        switch OfflineCache.loadFeeds() {
        case .notExists:
            store.feeds = []  // 全新安装，无 store.feeds.json，保持空
        case .success(let loadedFeeds):
            store.feeds = loadedFeeds
        case .failure(let error):
            // 加载失败：备份原文件，本次会话禁止写 store.feeds，禁止 iCloud 推送与合并
            handleFeedsLoadFailure(error)
            store.feeds = []  // 不覆盖原文件，内存中置空以避免崩溃
        }
        switch FeedRepository.loadGroups() {
        case .notExists:
            store.groups = []
        case .success(let g):
            store.groups = g
        case .failure(let error, let raw):
            // 备份原始 bytes，禁止本会话 saveGroups 覆盖
            store.groupsLoadFailed = true
            let backupDir = AppStorageEnvironment.fileRoot
            let backup = backupDir.appendingPathComponent("groups_failed_\(Int(Date().timeIntervalSince1970)).json")
            try? raw.write(to: backup, options: [.atomic])
            let path = backup.lastPathComponent
            let base = store.loadFailureMessage.map { $0 + "\n" } ?? ""
            store.loadFailureMessage = base + "分组数据加载失败，已备份 \(path)：\(error.localizedDescription)"
            store.groups = []
        }
        store.loadCollapsedGroups()
        store.articleStateCoordinator.loadReadLinks()
        store.articleStateCoordinator.loadFavoriteLinks()
        store.articleStateCoordinator.applyFlagLinksToFeeds()
        store.articleStateCoordinator.rebuildArticleIndex()
        applyPersistedSettings(SettingsRepository.load())
        store.aiChatCoordinator.loadFromStorage()
        // 启动后剥离已落盘的大正文，降低常驻内存；并纠正无缓存的误标全文
        store.cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
        store.cacheMaintenanceCoordinator.recoverOrphanFullContentFlags()
    }

    func makePersistedSettingsForCloud() -> PersistedAppSettings {
        makePersistedSettings()
    }

    func handleFeedsLoadFailure(_ error: Error) {
        store.iCloudSyncCoordinator.handleFeedsLoadFailure(error)
    }

}
