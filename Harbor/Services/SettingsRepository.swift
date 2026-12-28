import Foundation

/// 全文代理使用方式
enum FullContentURLPrefixMode: String, Codable, CaseIterable, Sendable {
    /// 前缀 + 原文 URL（freedium-mirror / wallhop）
    case append
    /// 前缀 + percent-encode(原文)（smry.ai）
    case encode
    /// POST JSON `{"url":原文}` 到 API，用响应 `post_url` 作为抓取地址（freedium unlock）
    case unlockAPI

    var label: String {
        switch self {
        case .append: return "直接拼接"
        case .encode: return "URL 编码"
        case .unlockAPI: return "解锁 API"
        }
    }
}

/// 全文 URL 前缀 / 代理条目：失败时按列表顺序自动切换
struct FullContentURLPrefixEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    /// 前缀或解锁 API 地址
    var prefix: String
    var mode: FullContentURLPrefixMode
    var isEnabled: Bool

    /// 兼容旧字段读写
    var encodeOriginalURL: Bool {
        get { mode == .encode }
        set { if newValue { mode = .encode } else if mode == .encode { mode = .append } }
    }

    init(
        id: UUID = UUID(),
        prefix: String,
        mode: FullContentURLPrefixMode = .append,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.prefix = prefix
        self.mode = mode
        self.isEnabled = isEnabled
    }

    /// 旧 API：`encodeOriginalURL` 初始化
    init(
        id: UUID = UUID(),
        prefix: String,
        encodeOriginalURL: Bool,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.prefix = prefix
        self.mode = encodeOriginalURL ? .encode : .append
        self.isEnabled = isEnabled
    }

    enum CodingKeys: String, CodingKey {
        case id, prefix, mode, isEnabled, encodeOriginalURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        if let m = try c.decodeIfPresent(FullContentURLPrefixMode.self, forKey: .mode) {
            mode = m
        } else if let enc = try c.decodeIfPresent(Bool.self, forKey: .encodeOriginalURL) {
            mode = enc ? .encode : .append
        } else {
            mode = .append
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(prefix, forKey: .prefix)
        try c.encode(mode, forKey: .mode)
        try c.encode(isEnabled, forKey: .isEnabled)
        // 仍写出旧字段，便于旧版导入时识别 encode
        try c.encode(mode == .encode, forKey: .encodeOriginalURL)
    }

    /// 同步拼接类前缀（append / encode）；unlockAPI 不走此路径
    func apply(to originalURL: String) -> String {
        let original = originalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, !original.isEmpty else { return original }
        if mode == .unlockAPI { return original }
        if original.hasPrefix(p) { return original }
        if mode == .encode {
            return p + Self.percentEncodeURLForQuery(original)
        }
        return p + original
    }

    /// 适合作为单个 query 值嵌入（`:` `/` 等均编码）
    static func percentEncodeURLForQuery(_ url: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return url.addingPercentEncoding(withAllowedCharacters: allowed) ?? url
    }

    /// 默认前缀列表（启用且列表为空时种子）
    static let builtInDefaults: [FullContentURLPrefixEntry] = [
        FullContentURLPrefixEntry(
            id: UUID(uuidString: "A1000000-0000-4000-8000-000000000004")!,
            prefix: "https://freedium.net/wp-json/freedium/v1/unlock",
            mode: .unlockAPI,
            isEnabled: true
        ),
        FullContentURLPrefixEntry(
            id: UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!,
            prefix: "https://freedium-mirror.cfd/",
            mode: .append,
            isEnabled: true
        ),
        FullContentURLPrefixEntry(
            id: UUID(uuidString: "A1000000-0000-4000-8000-000000000002")!,
            prefix: "https://wallhop.io/",
            mode: .append,
            isEnabled: true
        ),
        FullContentURLPrefixEntry(
            id: UUID(uuidString: "A1000000-0000-4000-8000-000000000003")!,
            prefix: "https://smry.ai/item/open?url=",
            mode: .encode,
            isEnabled: true
        ),
    ]
}

/// 全文抓取候选：直接 URL 或需先 POST 解锁
enum FullContentFetchCandidate: Sendable {
    case direct(url: String)
    /// endpoint = unlock API；articleURL = 原文
    case unlockAPI(endpoint: String, articleURL: String)
}

/// 用户偏好持久化（不含订阅源与已读链接；那些在 FeedRepository）
/// 约定：新增「可配置设置」必须加到本结构，并在 `makePersistedSettings` / `applyPersistedSettings` 同步；
/// 设置备份会整包导出本快照，避免漏字段。
struct PersistedAppSettings: Codable {
    var fontSize: Double = 17
    var listTitleFontSize: Double = 18
    var listSummaryFontSize: Double = 15
    var readerTitleFontSize: Double = 24
    var aiSummaryFontSize: Double = 22
    var feedTitleFontSize: Double = 17
    var groupTitleFontSize: Double = 13
    var titleDisplayMode: TitleDisplayMode = .original
    var defaultTranslationEngine: TranslationEngine = .google
    var translationEngineChain: [TranslationEngine] = TranslationEngine.allCases
    var showReadArticles: Bool = false
    var showUnreadCount: Bool = true
    var translationPrompt: String = AppStore.defaultTranslationPrompt
    var translationRefinementPrompt: String = AppStore.defaultTranslationRefinementPrompt
    var summaryPrompt: String = AppStore.defaultSummaryPrompt
    var explainPrompt: String = AppStore.defaultExplainPrompt
    var readRetentionDays: Int = 7
    var fullContentCacheDays: Int = 30
    var wifiPrefetchFullContent: Bool = true
    var wifiPrefetchMaxArticles: Int = 30
    var wifiPrefetchUnreadOnly: Bool = true
    var fullContentURLPrefixEnabled: Bool = false
    /// 兼容旧版单前缀；与 `fullContentURLPrefixes` 同步（取首个启用项）
    var fullContentURLPrefix: String = ""
    /// 多前缀列表（失败自动切换）
    var fullContentURLPrefixes: [FullContentURLPrefixEntry] = []
    /// 全文抓取：浏览器 UA 结果过短或失败时，再用 Googlebot UA 重试一次（默认关）
    var googlebotFullContentFallbackEnabled: Bool = false
    var globalSummaryPresetID: String = SummaryPromptPreset.standardID
    var summaryPromptPresets: [SummaryPromptPreset] = SummaryPromptPreset.builtInDefaults
    var smartInterestFilterEnabled: Bool = false
    var autoMarkLowInterestRead: Bool = false
    var lowInterestThreshold: Double = 0.35
    var sortByInterestScore: Bool = false
    var modelRoutingEnabled: Bool = false
    var modelRoutingShortLimit: Int = 600
    var interestWeights: [String: Double] = [:]
    var ttsVoice: String = ""
    var ttsRate: Double = 1.2
    var colorThemeRaw: String = ""
    var appearanceModeRaw: String = ""
    var appFontFamilyRaw: String = ""
    var feedSortModeRaw: String = ""
    var targetLanguage: AppLanguage = .zhHans
    var translationConcurrency: Int = 0
    var verifyTranslationLanguage: Bool = true
    var microsoftTranslateRegion: String = "global"
    var lingvaCustomBase: String = ""
    var aiOutputLanguage: AppLanguage = .zhHans
    var aiProviders: [AIProvider] = []
    var defaultSummaryProviderID: UUID?
    var defaultTranslationProviderID: UUID?
    var defaultExplainProviderID: UUID?
    var aiBlacklistTerms: [String] = []
    var articleBlacklistTerms: [String] = []
    var aiBlacklistFallbackProviderID: UUID?
    var defaultChatProviderID: UUID?
    var bookDefaultReadingMode: String = "original"
    var bookTTSRate: Double = 1.0
    var bookAutoLanguageVoice: Bool = true
    var bookLayoutMode: String = "scroll"
    var readerLineHeight: Double = 1.55
    var readerParagraphSpacing: Double = 0.55
    var readerFirstLineIndentEm: Double = 2.0
    var iCloudSyncEnabled: Bool = true

    enum CodingKeys: String, CodingKey {
        case fontSize, listTitleFontSize, listSummaryFontSize, readerTitleFontSize, aiSummaryFontSize
        case feedTitleFontSize, groupTitleFontSize, titleDisplayMode, defaultTranslationEngine
        case translationEngineChain, showReadArticles, showUnreadCount, translationPrompt
        case translationRefinementPrompt, summaryPrompt, explainPrompt, readRetentionDays, fullContentCacheDays
        case wifiPrefetchFullContent, wifiPrefetchMaxArticles, wifiPrefetchUnreadOnly
        case fullContentURLPrefixEnabled, fullContentURLPrefix, fullContentURLPrefixes
        case googlebotFullContentFallbackEnabled, globalSummaryPresetID, summaryPromptPresets
        case smartInterestFilterEnabled, autoMarkLowInterestRead, lowInterestThreshold, sortByInterestScore
        case modelRoutingEnabled, modelRoutingShortLimit, interestWeights, ttsVoice, ttsRate
        case colorThemeRaw, appearanceModeRaw, appFontFamilyRaw, feedSortModeRaw
        case targetLanguage, translationConcurrency, verifyTranslationLanguage
        case microsoftTranslateRegion, lingvaCustomBase, aiOutputLanguage, aiProviders
        case defaultSummaryProviderID, defaultTranslationProviderID, defaultExplainProviderID
        case aiBlacklistTerms, articleBlacklistTerms, aiBlacklistFallbackProviderID, defaultChatProviderID
        case bookDefaultReadingMode, bookTTSRate, bookAutoLanguageVoice, bookLayoutMode
        case readerLineHeight, readerParagraphSpacing, readerFirstLineIndentEm, iCloudSyncEnabled
        // legacy aliases
        case colorTheme, appearanceMode, appFontFamily, feedSortMode
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 17
        listTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .listTitleFontSize) ?? 18
        listSummaryFontSize = try c.decodeIfPresent(Double.self, forKey: .listSummaryFontSize) ?? 15
        readerTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .readerTitleFontSize) ?? 24
        aiSummaryFontSize = try c.decodeIfPresent(Double.self, forKey: .aiSummaryFontSize) ?? 22
        feedTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .feedTitleFontSize) ?? 17
        groupTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .groupTitleFontSize) ?? 13
        titleDisplayMode = try c.decodeIfPresent(TitleDisplayMode.self, forKey: .titleDisplayMode) ?? .original
        defaultTranslationEngine = try c.decodeIfPresent(TranslationEngine.self, forKey: .defaultTranslationEngine) ?? .google
        translationEngineChain = try c.decodeIfPresent([TranslationEngine].self, forKey: .translationEngineChain) ?? TranslationEngine.allCases
        showReadArticles = try c.decodeIfPresent(Bool.self, forKey: .showReadArticles) ?? false
        showUnreadCount = try c.decodeIfPresent(Bool.self, forKey: .showUnreadCount) ?? true
        translationPrompt = try c.decodeIfPresent(String.self, forKey: .translationPrompt) ?? AppStore.defaultTranslationPrompt
        translationRefinementPrompt = try c.decodeIfPresent(String.self, forKey: .translationRefinementPrompt) ?? AppStore.defaultTranslationRefinementPrompt
        summaryPrompt = try c.decodeIfPresent(String.self, forKey: .summaryPrompt) ?? AppStore.defaultSummaryPrompt
        explainPrompt = try c.decodeIfPresent(String.self, forKey: .explainPrompt) ?? AppStore.defaultExplainPrompt
        readRetentionDays = try c.decodeIfPresent(Int.self, forKey: .readRetentionDays) ?? 7
        fullContentCacheDays = try c.decodeIfPresent(Int.self, forKey: .fullContentCacheDays) ?? 30
        wifiPrefetchFullContent = try c.decodeIfPresent(Bool.self, forKey: .wifiPrefetchFullContent) ?? true
        wifiPrefetchMaxArticles = try c.decodeIfPresent(Int.self, forKey: .wifiPrefetchMaxArticles) ?? 30
        wifiPrefetchUnreadOnly = try c.decodeIfPresent(Bool.self, forKey: .wifiPrefetchUnreadOnly) ?? true
        fullContentURLPrefixEnabled = try c.decodeIfPresent(Bool.self, forKey: .fullContentURLPrefixEnabled) ?? false
        fullContentURLPrefix = try c.decodeIfPresent(String.self, forKey: .fullContentURLPrefix) ?? ""
        fullContentURLPrefixes = try c.decodeIfPresent([FullContentURLPrefixEntry].self, forKey: .fullContentURLPrefixes) ?? []
        googlebotFullContentFallbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .googlebotFullContentFallbackEnabled) ?? false
        globalSummaryPresetID = try c.decodeIfPresent(String.self, forKey: .globalSummaryPresetID) ?? SummaryPromptPreset.standardID
        summaryPromptPresets = try c.decodeIfPresent([SummaryPromptPreset].self, forKey: .summaryPromptPresets) ?? SummaryPromptPreset.builtInDefaults
        smartInterestFilterEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartInterestFilterEnabled) ?? false
        autoMarkLowInterestRead = try c.decodeIfPresent(Bool.self, forKey: .autoMarkLowInterestRead) ?? false
        lowInterestThreshold = try c.decodeIfPresent(Double.self, forKey: .lowInterestThreshold) ?? 0.35
        sortByInterestScore = try c.decodeIfPresent(Bool.self, forKey: .sortByInterestScore) ?? false
        modelRoutingEnabled = try c.decodeIfPresent(Bool.self, forKey: .modelRoutingEnabled) ?? false
        modelRoutingShortLimit = try c.decodeIfPresent(Int.self, forKey: .modelRoutingShortLimit) ?? 600
        interestWeights = try c.decodeIfPresent([String: Double].self, forKey: .interestWeights) ?? [:]
        ttsVoice = try c.decodeIfPresent(String.self, forKey: .ttsVoice) ?? ""
        ttsRate = try c.decodeIfPresent(Double.self, forKey: .ttsRate) ?? 1.2
        colorThemeRaw = try c.decodeIfPresent(String.self, forKey: .colorThemeRaw)
            ?? c.decodeIfPresent(String.self, forKey: .colorTheme)
            ?? ""
        appearanceModeRaw = try c.decodeIfPresent(String.self, forKey: .appearanceModeRaw)
            ?? c.decodeIfPresent(String.self, forKey: .appearanceMode)
            ?? ""
        appFontFamilyRaw = try c.decodeIfPresent(String.self, forKey: .appFontFamilyRaw)
            ?? c.decodeIfPresent(String.self, forKey: .appFontFamily)
            ?? ""
        feedSortModeRaw = try c.decodeIfPresent(String.self, forKey: .feedSortModeRaw)
            ?? c.decodeIfPresent(String.self, forKey: .feedSortMode)
            ?? ""
        targetLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .targetLanguage) ?? .zhHans
        translationConcurrency = try c.decodeIfPresent(Int.self, forKey: .translationConcurrency) ?? 0
        verifyTranslationLanguage = try c.decodeIfPresent(Bool.self, forKey: .verifyTranslationLanguage) ?? true
        microsoftTranslateRegion = try c.decodeIfPresent(String.self, forKey: .microsoftTranslateRegion) ?? "global"
        lingvaCustomBase = try c.decodeIfPresent(String.self, forKey: .lingvaCustomBase) ?? ""
        aiOutputLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .aiOutputLanguage) ?? .zhHans
        // 单条失败不拖垮整包
        if let arr = try c.decodeIfPresent([LenientAIProviderBox].self, forKey: .aiProviders) {
            aiProviders = arr.compactMap(\.value)
        } else {
            aiProviders = []
        }
        defaultSummaryProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultSummaryProviderID)
        defaultTranslationProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultTranslationProviderID)
        defaultExplainProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultExplainProviderID)
        aiBlacklistTerms = try c.decodeIfPresent([String].self, forKey: .aiBlacklistTerms) ?? []
        articleBlacklistTerms = try c.decodeIfPresent([String].self, forKey: .articleBlacklistTerms) ?? []
        aiBlacklistFallbackProviderID = try c.decodeIfPresent(UUID.self, forKey: .aiBlacklistFallbackProviderID)
        defaultChatProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultChatProviderID)
        bookDefaultReadingMode = try c.decodeIfPresent(String.self, forKey: .bookDefaultReadingMode) ?? "original"
        bookTTSRate = try c.decodeIfPresent(Double.self, forKey: .bookTTSRate) ?? 1.0
        bookAutoLanguageVoice = try c.decodeIfPresent(Bool.self, forKey: .bookAutoLanguageVoice) ?? true
        bookLayoutMode = try c.decodeIfPresent(String.self, forKey: .bookLayoutMode) ?? "scroll"
        readerLineHeight = try c.decodeIfPresent(Double.self, forKey: .readerLineHeight) ?? 1.55
        readerParagraphSpacing = try c.decodeIfPresent(Double.self, forKey: .readerParagraphSpacing) ?? 0.55
        readerFirstLineIndentEm = try c.decodeIfPresent(Double.self, forKey: .readerFirstLineIndentEm) ?? 2.0
        iCloudSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .iCloudSyncEnabled) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(listTitleFontSize, forKey: .listTitleFontSize)
        try c.encode(listSummaryFontSize, forKey: .listSummaryFontSize)
        try c.encode(readerTitleFontSize, forKey: .readerTitleFontSize)
        try c.encode(aiSummaryFontSize, forKey: .aiSummaryFontSize)
        try c.encode(feedTitleFontSize, forKey: .feedTitleFontSize)
        try c.encode(groupTitleFontSize, forKey: .groupTitleFontSize)
        try c.encode(titleDisplayMode, forKey: .titleDisplayMode)
        try c.encode(defaultTranslationEngine, forKey: .defaultTranslationEngine)
        try c.encode(translationEngineChain, forKey: .translationEngineChain)
        try c.encode(showReadArticles, forKey: .showReadArticles)
        try c.encode(showUnreadCount, forKey: .showUnreadCount)
        try c.encode(translationPrompt, forKey: .translationPrompt)
        try c.encode(translationRefinementPrompt, forKey: .translationRefinementPrompt)
        try c.encode(summaryPrompt, forKey: .summaryPrompt)
        try c.encode(explainPrompt, forKey: .explainPrompt)
        try c.encode(readRetentionDays, forKey: .readRetentionDays)
        try c.encode(fullContentCacheDays, forKey: .fullContentCacheDays)
        try c.encode(wifiPrefetchFullContent, forKey: .wifiPrefetchFullContent)
        try c.encode(wifiPrefetchMaxArticles, forKey: .wifiPrefetchMaxArticles)
        try c.encode(wifiPrefetchUnreadOnly, forKey: .wifiPrefetchUnreadOnly)
        try c.encode(fullContentURLPrefixEnabled, forKey: .fullContentURLPrefixEnabled)
        try c.encode(fullContentURLPrefix, forKey: .fullContentURLPrefix)
        try c.encode(fullContentURLPrefixes, forKey: .fullContentURLPrefixes)
        try c.encode(googlebotFullContentFallbackEnabled, forKey: .googlebotFullContentFallbackEnabled)
        try c.encode(globalSummaryPresetID, forKey: .globalSummaryPresetID)
        try c.encode(summaryPromptPresets, forKey: .summaryPromptPresets)
        try c.encode(smartInterestFilterEnabled, forKey: .smartInterestFilterEnabled)
        try c.encode(autoMarkLowInterestRead, forKey: .autoMarkLowInterestRead)
        try c.encode(lowInterestThreshold, forKey: .lowInterestThreshold)
        try c.encode(sortByInterestScore, forKey: .sortByInterestScore)
        try c.encode(modelRoutingEnabled, forKey: .modelRoutingEnabled)
        try c.encode(modelRoutingShortLimit, forKey: .modelRoutingShortLimit)
        try c.encode(interestWeights, forKey: .interestWeights)
        try c.encode(ttsVoice, forKey: .ttsVoice)
        try c.encode(ttsRate, forKey: .ttsRate)
        try c.encode(colorThemeRaw, forKey: .colorThemeRaw)
        try c.encode(appearanceModeRaw, forKey: .appearanceModeRaw)
        try c.encode(appFontFamilyRaw, forKey: .appFontFamilyRaw)
        try c.encode(feedSortModeRaw, forKey: .feedSortModeRaw)
        try c.encode(targetLanguage, forKey: .targetLanguage)
        try c.encode(translationConcurrency, forKey: .translationConcurrency)
        try c.encode(verifyTranslationLanguage, forKey: .verifyTranslationLanguage)
        try c.encode(microsoftTranslateRegion, forKey: .microsoftTranslateRegion)
        try c.encode(lingvaCustomBase, forKey: .lingvaCustomBase)
        try c.encode(aiOutputLanguage, forKey: .aiOutputLanguage)
        try c.encode(aiProviders, forKey: .aiProviders)
        try c.encodeIfPresent(defaultSummaryProviderID, forKey: .defaultSummaryProviderID)
        try c.encodeIfPresent(defaultTranslationProviderID, forKey: .defaultTranslationProviderID)
        try c.encodeIfPresent(defaultExplainProviderID, forKey: .defaultExplainProviderID)
        try c.encode(aiBlacklistTerms, forKey: .aiBlacklistTerms)
        try c.encode(articleBlacklistTerms, forKey: .articleBlacklistTerms)
        try c.encodeIfPresent(aiBlacklistFallbackProviderID, forKey: .aiBlacklistFallbackProviderID)
        try c.encodeIfPresent(defaultChatProviderID, forKey: .defaultChatProviderID)
        try c.encode(bookDefaultReadingMode, forKey: .bookDefaultReadingMode)
        try c.encode(bookTTSRate, forKey: .bookTTSRate)
        try c.encode(bookAutoLanguageVoice, forKey: .bookAutoLanguageVoice)
        try c.encode(bookLayoutMode, forKey: .bookLayoutMode)
        try c.encode(readerLineHeight, forKey: .readerLineHeight)
        try c.encode(readerParagraphSpacing, forKey: .readerParagraphSpacing)
        try c.encode(readerFirstLineIndentEm, forKey: .readerFirstLineIndentEm)
        try c.encode(iCloudSyncEnabled, forKey: .iCloudSyncEnabled)
    }
}

/// 解码失败的 AIProvider 跳过，避免整包导入失败。
private struct LenientAIProviderBox: Decodable {
    let value: AIProvider?
    init(from decoder: Decoder) throws {
        value = try? AIProvider(from: decoder)
    }
}

enum SettingsRepository {
    static func save(_ s: PersistedAppSettings) {
        let d = AppStorageEnvironment.defaults
        d.set(s.fontSize, forKey: "fontSize")
        d.set(s.listTitleFontSize, forKey: "listTitleFontSize")
        d.set(s.listSummaryFontSize, forKey: "listSummaryFontSize")
        d.set(s.readerTitleFontSize, forKey: "readerTitleFontSize")
        d.set(s.aiSummaryFontSize, forKey: "aiSummaryFontSize")
        d.set(s.feedTitleFontSize, forKey: "feedTitleFontSize")
        d.set(s.groupTitleFontSize, forKey: "groupTitleFontSize")
        d.set(s.titleDisplayMode.rawValue, forKey: "titleDisplayMode")
        d.set(s.defaultTranslationEngine.rawValue, forKey: "defaultTranslationEngine")
        d.set(s.translationEngineChain.map(\.rawValue), forKey: "translationEngineChain")
        d.set(s.showReadArticles, forKey: "showReadArticles")
        d.set(s.showUnreadCount, forKey: "showUnreadCount")
        d.set(s.translationPrompt, forKey: "translationPrompt")
        d.set(s.translationRefinementPrompt, forKey: "translationRefinementPrompt")
        d.set(s.summaryPrompt, forKey: "summaryPrompt")
        d.set(s.explainPrompt, forKey: "explainPrompt")
        d.set(s.readRetentionDays, forKey: "readRetentionDays")
        d.set(s.fullContentCacheDays, forKey: "fullContentCacheDays")
        d.set(s.wifiPrefetchFullContent, forKey: "wifiPrefetchFullContent")
        d.set(s.wifiPrefetchMaxArticles, forKey: "wifiPrefetchMaxArticles")
        d.set(s.wifiPrefetchUnreadOnly, forKey: "wifiPrefetchUnreadOnly")
        d.set(s.fullContentURLPrefixEnabled, forKey: "fullContentURLPrefixEnabled")
        d.set(s.fullContentURLPrefix, forKey: "fullContentURLPrefix")
        if let data = try? JSONEncoder().encode(s.fullContentURLPrefixes) {
            d.set(data, forKey: "fullContentURLPrefixes")
        }
        d.set(s.googlebotFullContentFallbackEnabled, forKey: "googlebotFullContentFallbackEnabled")
        d.set(s.globalSummaryPresetID, forKey: "globalSummaryPresetID")
        if let data = try? JSONEncoder().encode(s.summaryPromptPresets) {
            d.set(data, forKey: "summaryPromptPresets")
        }
        d.set(s.smartInterestFilterEnabled, forKey: "smartInterestFilterEnabled")
        d.set(s.autoMarkLowInterestRead, forKey: "autoMarkLowInterestRead")
        d.set(s.lowInterestThreshold, forKey: "lowInterestThreshold")
        d.set(s.sortByInterestScore, forKey: "sortByInterestScore")
        d.set(s.modelRoutingEnabled, forKey: "modelRoutingEnabled")
        d.set(s.modelRoutingShortLimit, forKey: "modelRoutingShortLimit")
        if let data = try? JSONEncoder().encode(s.interestWeights) {
            d.set(data, forKey: "interestWeights")
        }
        d.set(s.ttsVoice, forKey: "ttsVoice")
        d.set(s.ttsRate, forKey: "ttsRate")
        d.set(s.bookDefaultReadingMode, forKey: "bookDefaultReadingMode")
        d.set(s.bookTTSRate, forKey: "bookTTSRate")
        d.set(s.bookAutoLanguageVoice, forKey: "bookAutoLanguageVoice")
        d.set(s.bookLayoutMode, forKey: "bookLayoutMode")
        d.set(s.readerLineHeight, forKey: "readerLineHeight")
        d.set(s.readerParagraphSpacing, forKey: "readerParagraphSpacing")
        d.set(s.readerFirstLineIndentEm, forKey: "readerFirstLineIndentEm")
        d.set(s.iCloudSyncEnabled, forKey: "iCloudSyncEnabled")
        if !s.colorThemeRaw.isEmpty { d.set(s.colorThemeRaw, forKey: "colorTheme") }
        if !s.appearanceModeRaw.isEmpty { d.set(s.appearanceModeRaw, forKey: "appearanceMode") }
        if !s.appFontFamilyRaw.isEmpty { d.set(s.appFontFamilyRaw, forKey: "appFontFamily") }
        if !s.feedSortModeRaw.isEmpty { d.set(s.feedSortModeRaw, forKey: "feedSortMode") }
        d.set(s.targetLanguage.rawValue, forKey: "targetLanguage")
        d.set(s.translationConcurrency, forKey: "translationConcurrency")
        d.set(s.verifyTranslationLanguage, forKey: "verifyTranslationLanguage")
        d.set(s.microsoftTranslateRegion, forKey: "microsoftTranslateRegion")
        d.set(s.lingvaCustomBase, forKey: "lingvaCustomBase")
        d.set(s.aiOutputLanguage.rawValue, forKey: "aiOutputLanguage")
        if let data = try? JSONEncoder().encode(s.aiProviders) {
            d.set(data, forKey: "aiProviders")
        }
        setUUID(s.defaultSummaryProviderID, key: "defaultSummaryProviderID")
        setUUID(s.defaultTranslationProviderID, key: "defaultTranslationProviderID")
        setUUID(s.defaultExplainProviderID, key: "defaultExplainProviderID")
        setUUID(s.aiBlacklistFallbackProviderID, key: "aiBlacklistFallbackProviderID")
        setUUID(s.defaultChatProviderID, key: "defaultChatProviderID")
        if let data = try? JSONEncoder().encode(s.aiBlacklistTerms) {
            d.set(data, forKey: "aiBlacklistTerms")
        }
        if let data = try? JSONEncoder().encode(s.articleBlacklistTerms) {
            d.set(data, forKey: "articleBlacklistTerms")
        }
    }

    static func load() -> PersistedAppSettings {
        let d = AppStorageEnvironment.defaults
        var s = PersistedAppSettings()
        s.fontSize = d.object(forKey: "fontSize") as? Double ?? 17
        s.listTitleFontSize = d.object(forKey: "listTitleFontSize") as? Double ?? 18
        s.listSummaryFontSize = d.object(forKey: "listSummaryFontSize") as? Double ?? 15
        s.readerTitleFontSize = d.object(forKey: "readerTitleFontSize") as? Double ?? 24
        s.aiSummaryFontSize = d.object(forKey: "aiSummaryFontSize") as? Double ?? 22
        s.feedTitleFontSize = d.object(forKey: "feedTitleFontSize") as? Double ?? 17
        s.groupTitleFontSize = d.object(forKey: "groupTitleFontSize") as? Double ?? 13
        if let raw = d.string(forKey: "titleDisplayMode"),
           let mode = TitleDisplayMode(rawValue: raw) {
            s.titleDisplayMode = mode
        }
        if let region = d.string(forKey: "microsoftTranslateRegion"), !region.isEmpty {
            s.microsoftTranslateRegion = region
        }
        if let lingva = d.string(forKey: "lingvaCustomBase") {
            s.lingvaCustomBase = lingva
        }
        if let raw = d.string(forKey: "defaultTranslationEngine") {
            if raw.contains("Lingva") || raw.contains("Libre") {
                s.defaultTranslationEngine = .google
            } else if let engine = TranslationEngine(rawValue: raw) {
                s.defaultTranslationEngine = engine
            }
        }
        if let arr = d.array(forKey: "translationEngineChain") as? [String] {
            let parsed = arr.compactMap { TranslationEngine(rawValue: $0) }
            if !parsed.isEmpty {
                var seen = Set<TranslationEngine>()
                s.translationEngineChain = parsed.filter { seen.insert($0).inserted }
            }
        } else {
            var chain = [TranslationEngine.google]
            for e in TranslationEngine.allCases where e != .google {
                chain.append(e)
            }
            s.translationEngineChain = chain
        }
        // 持久化链若为空则回退默认
        if s.translationEngineChain.isEmpty {
            s.translationEngineChain = TranslationEngine.allCases
        }
        if let first = s.translationEngineChain.first {
            s.defaultTranslationEngine = first
        }
        s.showReadArticles = d.object(forKey: "showReadArticles") as? Bool ?? false
        s.showUnreadCount = d.object(forKey: "showUnreadCount") as? Bool ?? true
        if let p = d.string(forKey: "translationPrompt") { s.translationPrompt = p }
        if let p = d.string(forKey: "translationRefinementPrompt") { s.translationRefinementPrompt = p }
        if let p = d.string(forKey: "summaryPrompt") { s.summaryPrompt = p }
        if let p = d.string(forKey: "explainPrompt") { s.explainPrompt = p }
        s.readRetentionDays = d.object(forKey: "readRetentionDays") as? Int ?? 7
        s.fullContentCacheDays = d.object(forKey: "fullContentCacheDays") as? Int ?? 30
        if d.object(forKey: "wifiPrefetchFullContent") != nil {
            s.wifiPrefetchFullContent = d.bool(forKey: "wifiPrefetchFullContent")
        }
        if d.object(forKey: "wifiPrefetchMaxArticles") != nil {
            s.wifiPrefetchMaxArticles = min(100, max(5, d.integer(forKey: "wifiPrefetchMaxArticles")))
        }
        if d.object(forKey: "wifiPrefetchUnreadOnly") != nil {
            s.wifiPrefetchUnreadOnly = d.bool(forKey: "wifiPrefetchUnreadOnly")
        }
        s.fullContentURLPrefixEnabled = d.object(forKey: "fullContentURLPrefixEnabled") as? Bool ?? false
        s.fullContentURLPrefix = d.string(forKey: "fullContentURLPrefix") ?? ""
        if let data = d.data(forKey: "fullContentURLPrefixes"),
           let list = try? JSONDecoder().decode([FullContentURLPrefixEntry].self, from: data) {
            s.fullContentURLPrefixes = list
        }
        // 旧版仅有单字符串：迁移为一条；皆空则保持空（启用时再种子默认）
        if s.fullContentURLPrefixes.isEmpty {
            let legacy = s.fullContentURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                s.fullContentURLPrefixes = [
                    FullContentURLPrefixEntry(prefix: legacy, encodeOriginalURL: false, isEnabled: true)
                ]
            }
        }
        if let first = s.fullContentURLPrefixes.first(where: { $0.isEnabled && !$0.prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            s.fullContentURLPrefix = first.prefix
        }
        s.googlebotFullContentFallbackEnabled =
            d.object(forKey: "googlebotFullContentFallbackEnabled") as? Bool ?? false
        if let data = d.data(forKey: "summaryPromptPresets"),
           let list = try? JSONDecoder().decode([SummaryPromptPreset].self, from: data), !list.isEmpty {
            s.summaryPromptPresets = list
        }
        if let raw = d.string(forKey: "globalSummaryPresetID"), !raw.isEmpty {
            s.globalSummaryPresetID = raw == SummaryPromptPreset.globalID ? SummaryPromptPreset.standardID : raw
        } else if let legacy = d.string(forKey: "globalSummaryPreset"), !legacy.isEmpty {
            s.globalSummaryPresetID = legacy == "global" ? SummaryPromptPreset.standardID : legacy
        }
        s.smartInterestFilterEnabled = d.object(forKey: "smartInterestFilterEnabled") as? Bool ?? false
        s.autoMarkLowInterestRead = d.object(forKey: "autoMarkLowInterestRead") as? Bool ?? false
        if d.object(forKey: "lowInterestThreshold") != nil {
            s.lowInterestThreshold = min(1, max(0, d.double(forKey: "lowInterestThreshold")))
        }
        s.sortByInterestScore = d.object(forKey: "sortByInterestScore") as? Bool ?? false
        s.modelRoutingEnabled = d.object(forKey: "modelRoutingEnabled") as? Bool ?? false
        if d.object(forKey: "modelRoutingShortLimit") != nil {
            s.modelRoutingShortLimit = max(100, d.integer(forKey: "modelRoutingShortLimit"))
        }
        if let data = d.data(forKey: "interestWeights"),
           let map = try? JSONDecoder().decode([String: Double].self, from: data) {
            s.interestWeights = map
        }
        s.ttsVoice = d.string(forKey: "ttsVoice") ?? ""
        if d.object(forKey: "ttsRate") != nil {
            s.ttsRate = min(2.0, max(0.5, d.double(forKey: "ttsRate")))
        }
        s.bookDefaultReadingMode = d.string(forKey: "bookDefaultReadingMode") ?? s.bookDefaultReadingMode
        if d.object(forKey: "bookTTSRate") != nil {
            s.bookTTSRate = min(2.0, max(0.5, d.double(forKey: "bookTTSRate")))
        }
        if d.object(forKey: "bookAutoLanguageVoice") != nil {
            s.bookAutoLanguageVoice = d.bool(forKey: "bookAutoLanguageVoice")
        }
        s.bookLayoutMode = d.string(forKey: "bookLayoutMode") ?? s.bookLayoutMode
        if d.object(forKey: "readerLineHeight") != nil {
            s.readerLineHeight = min(2.5, max(1.15, d.double(forKey: "readerLineHeight")))
        }
        if d.object(forKey: "readerParagraphSpacing") != nil {
            s.readerParagraphSpacing = min(1.8, max(0.15, d.double(forKey: "readerParagraphSpacing")))
        }
        if d.object(forKey: "readerFirstLineIndentEm") != nil {
            s.readerFirstLineIndentEm = min(3.0, max(0, d.double(forKey: "readerFirstLineIndentEm")))
        }
        if d.object(forKey: "iCloudSyncEnabled") != nil {
            s.iCloudSyncEnabled = d.bool(forKey: "iCloudSyncEnabled")
        }
        s.colorThemeRaw = d.string(forKey: "colorTheme") ?? ""
        s.appearanceModeRaw = d.string(forKey: "appearanceMode") ?? ""
        s.appFontFamilyRaw = d.string(forKey: "appFontFamily") ?? ""
        s.feedSortModeRaw = d.string(forKey: "feedSortMode") ?? ""
        if let raw = d.string(forKey: "targetLanguage"),
           let lang = AppLanguage(rawValue: raw) {
            s.targetLanguage = lang
        }
        if d.object(forKey: "translationConcurrency") != nil {
            s.translationConcurrency = min(8, max(0, d.integer(forKey: "translationConcurrency")))
        }
        if d.object(forKey: "verifyTranslationLanguage") != nil {
            s.verifyTranslationLanguage = d.bool(forKey: "verifyTranslationLanguage")
        }
        if let raw = d.string(forKey: "aiOutputLanguage"),
           let lang = AppLanguage(rawValue: raw) {
            s.aiOutputLanguage = lang
        }
        if let data = d.data(forKey: "aiProviders"),
           let decoded = try? JSONDecoder().decode([AIProvider].self, from: data) {
            s.aiProviders = decoded
        }
        s.defaultSummaryProviderID = uuid(d, "defaultSummaryProviderID")
        s.defaultTranslationProviderID = uuid(d, "defaultTranslationProviderID")
        s.defaultExplainProviderID = uuid(d, "defaultExplainProviderID")
        s.aiBlacklistFallbackProviderID = uuid(d, "aiBlacklistFallbackProviderID")
        s.defaultChatProviderID = uuid(d, "defaultChatProviderID")
        if let data = d.data(forKey: "aiBlacklistTerms"),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            s.aiBlacklistTerms = decoded
        }
        if let data = d.data(forKey: "articleBlacklistTerms"),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            s.articleBlacklistTerms = decoded
        }
        return s
    }

    private static func setUUID(_ id: UUID?, key: String) {
        if let id {
            AppStorageEnvironment.defaults.set(id.uuidString, forKey: key)
        } else {
            AppStorageEnvironment.defaults.removeObject(forKey: key)
        }
    }

    private static func uuid(_ d: UserDefaults, _ key: String) -> UUID? {
        guard let s = d.string(forKey: key) else { return nil }
        return UUID(uuidString: s)
    }

    /// 抛错版本的 save，供持久化协议使用
    static func saveThrowing(_ s: PersistedAppSettings) throws {
        let d = AppStorageEnvironment.defaults
        do {
            try save(s)
        } catch {
            throw PersistenceError.writeFailed(error)
        }
    }

    /// 抛错版本的 load
    static func loadThrowing() throws -> PersistedAppSettings {
        return load()
    }
}
