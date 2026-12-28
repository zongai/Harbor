import Foundation
import SwiftUI
import UIKit

@Observable
@MainActor
class AppStore: AIService.Runtime {
    // MARK: - 订阅数据域（与 SessionChrome 分观察）
    var feeds: [RSSFeed] = []
    var groups: [FeedGroup] = []
    /// 加载失败时禁止写 feeds；由 iCloudSyncCoordinator 置位
    private(set) var feedsLoadFailed: Bool {
        get { iCloudSyncCoordinator.feedsLoadFailed }
        set { iCloudSyncCoordinator.feedsLoadFailed = newValue }
    }

    /// 持久化加载失败提示（与 iCloud 状态文案独立）
    var loadFailureMessage: String? {
        get { iCloudSyncCoordinator.loadFailureMessage }
        set { iCloudSyncCoordinator.loadFailureMessage = newValue }
    }

    /// 分组解码失败时禁止写回
    var groupsLoadFailed = false
    var collapsedGroupIDs: Set<UUID> = []
    var isUngroupedCollapsed: Bool = false
    var selectedFeedID: UUID?
    /// 文章已读/收藏等标志变更序号
    var articleFlagsEpoch: UInt64 = 0

    /// 订阅列表 section 快照缓存（仅 token 变化时重建）
    var _feedSectionsCacheToken: Int = 0
    var _feedSectionsSnapshot: [(sectionID: String, group: FeedGroup?, feeds: [RSSFeed])] = []


    /// 会话 UI 进度域（独立 @Observable）
    let chrome = SessionChromeState()

    /// 文章级世代（已读/收藏/单篇更新）
    let articleFlags = ArticleFlagsIndex()

    /// 用户偏好 / 引擎配置域（独立 @Observable）
    let settings = SettingsStore()

    // MARK: - Settings 域桥接（存储在 SettingsStore，兼容 AppStore 内访问与协议）
    var fontSize: Double {
        get { settings.fontSize }
        set { settings.fontSize = newValue }
    }

    var listTitleFontSize: Double {
        get { settings.listTitleFontSize }
        set { settings.listTitleFontSize = newValue }
    }

    var listSummaryFontSize: Double {
        get { settings.listSummaryFontSize }
        set { settings.listSummaryFontSize = newValue }
    }

    var readerTitleFontSize: Double {
        get { settings.readerTitleFontSize }
        set { settings.readerTitleFontSize = newValue }
    }

    var aiSummaryFontSize: Double {
        get { settings.aiSummaryFontSize }
        set { settings.aiSummaryFontSize = newValue }
    }

    var feedTitleFontSize: Double {
        get { settings.feedTitleFontSize }
        set { settings.feedTitleFontSize = newValue }
    }

    var groupTitleFontSize: Double {
        get { settings.groupTitleFontSize }
        set { settings.groupTitleFontSize = newValue }
    }

    var titleDisplayMode: TitleDisplayMode {
        get { settings.titleDisplayMode }
        set { settings.titleDisplayMode = newValue }
    }

    var defaultTranslationEngine: TranslationEngine {
        get { settings.defaultTranslationEngine }
        set { settings.defaultTranslationEngine = newValue }
    }

    var translationEngineChain: [TranslationEngine] {
        get { settings.translationEngineChain }
        set { settings.translationEngineChain = newValue }
    }

    var aiProviders: [AIProvider] {
        get { settings.aiProviders }
        set { settings.aiProviders = newValue }
    }

    var defaultSummaryProviderID: UUID? {
        get { settings.defaultSummaryProviderID }
        set { settings.defaultSummaryProviderID = newValue }
    }

    var defaultTranslationProviderID: UUID? {
        get { settings.defaultTranslationProviderID }
        set { settings.defaultTranslationProviderID = newValue }
    }

    var defaultExplainProviderID: UUID? {
        get { settings.defaultExplainProviderID }
        set { settings.defaultExplainProviderID = newValue }
    }

    var aiBlacklistTerms: [String] {
        get { settings.aiBlacklistTerms }
        set { settings.aiBlacklistTerms = newValue }
    }

    var articleBlacklistTerms: [String] {
        get { settings.articleBlacklistTerms }
        set { settings.articleBlacklistTerms = newValue }
    }

    var aiBlacklistFallbackProviderID: UUID? {
        get { settings.aiBlacklistFallbackProviderID }
        set { settings.aiBlacklistFallbackProviderID = newValue }
    }

    var showReadArticles: Bool {
        get { settings.showReadArticles }
        set { settings.showReadArticles = newValue }
    }

    var showUnreadCount: Bool {
        get { settings.showUnreadCount }
        set { settings.showUnreadCount = newValue }
    }

    var translationPrompt: String {
        get { settings.translationPrompt }
        set { settings.translationPrompt = newValue }
    }

    var translationRefinementPrompt: String {
        get { settings.translationRefinementPrompt }
        set { settings.translationRefinementPrompt = newValue }
    }

    var summaryPrompt: String {
        get { settings.summaryPrompt }
        set { settings.summaryPrompt = newValue }
    }

    var explainPrompt: String {
        get { settings.explainPrompt }
        set { settings.explainPrompt = newValue }
    }

    var readRetentionDays: Int {
        get { settings.readRetentionDays }
        set { settings.readRetentionDays = newValue }
    }

    var fullContentCacheDays: Int {
        get { settings.fullContentCacheDays }
        set { settings.fullContentCacheDays = newValue }
    }
    var wifiPrefetchFullContent: Bool {
        get { settings.wifiPrefetchFullContent }
        set { settings.wifiPrefetchFullContent = newValue }
    }
    var wifiPrefetchMaxArticles: Int {
        get { settings.wifiPrefetchMaxArticles }
        set { settings.wifiPrefetchMaxArticles = min(100, max(5, newValue)) }
    }
    var wifiPrefetchUnreadOnly: Bool {
        get { settings.wifiPrefetchUnreadOnly }
        set { settings.wifiPrefetchUnreadOnly = newValue }
    }


    var fullContentURLPrefixEnabled: Bool {
        get { settings.fullContentURLPrefixEnabled }
        set {
            settings.fullContentURLPrefixEnabled = newValue
            if newValue { ensureFullContentURLPrefixesSeeded() }
        }
    }

    var fullContentURLPrefix: String {
        get { settings.fullContentURLPrefix }
        set { settings.fullContentURLPrefix = newValue }
    }

    var fullContentURLPrefixes: [FullContentURLPrefixEntry] {
        get { settings.fullContentURLPrefixes }
        set {
            settings.fullContentURLPrefixes = newValue
            syncLegacyFullContentURLPrefix()
        }
    }

    /// 启用前缀且列表为空时写入内置默认；若已有列表但缺解锁 API 则补上
    func ensureFullContentURLPrefixesSeeded() {
        contentPolicyCoordinator.ensureFullContentURLPrefixesSeeded()
    }

    func syncLegacyFullContentURLPrefix() {
        contentPolicyCoordinator.syncLegacyFullContentURLPrefix()
    }

    func addFullContentURLPrefix(_ entry: FullContentURLPrefixEntry = FullContentURLPrefixEntry(prefix: "https://")) {
        contentPolicyCoordinator.addFullContentURLPrefix(entry)
    }

    func updateFullContentURLPrefix(_ entry: FullContentURLPrefixEntry) {
        contentPolicyCoordinator.updateFullContentURLPrefix(entry)
    }

    func removeFullContentURLPrefix(id: UUID) {
        contentPolicyCoordinator.removeFullContentURLPrefix(id: id)
    }

    func moveFullContentURLPrefix(from source: IndexSet, to destination: Int) {
        contentPolicyCoordinator.moveFullContentURLPrefix(from: source, to: destination)
    }

    func resetFullContentURLPrefixesToDefaults() {
        contentPolicyCoordinator.resetFullContentURLPrefixesToDefaults()
    }


    /// 全文抓取：主 UA 过短或失败时用 Googlebot 再试（默认关）
    var googlebotFullContentFallbackEnabled: Bool {
        get { settings.googlebotFullContentFallbackEnabled }
        set { settings.googlebotFullContentFallbackEnabled = newValue }
    }

    var globalSummaryPresetID: String {
        get { settings.globalSummaryPresetID }
        set { settings.globalSummaryPresetID = newValue }
    }

    var summaryPromptPresets: [SummaryPromptPreset] {
        get { settings.summaryPromptPresets }
        set { settings.summaryPromptPresets = newValue }
    }

    var smartInterestFilterEnabled: Bool {
        get { settings.smartInterestFilterEnabled }
        set { settings.smartInterestFilterEnabled = newValue }
    }

    var autoMarkLowInterestRead: Bool {
        get { settings.autoMarkLowInterestRead }
        set { settings.autoMarkLowInterestRead = newValue }
    }

    var lowInterestThreshold: Double {
        get { settings.lowInterestThreshold }
        set { settings.lowInterestThreshold = newValue }
    }

    var sortByInterestScore: Bool {
        get { settings.sortByInterestScore }
        set { settings.sortByInterestScore = newValue }
    }

    var modelRoutingEnabled: Bool {
        get { settings.modelRoutingEnabled }
        set { settings.modelRoutingEnabled = newValue }
    }

    var modelRoutingShortLimit: Int {
        get { settings.modelRoutingShortLimit }
        set { settings.modelRoutingShortLimit = newValue }
    }

    var interestWeights: [String: Double] {
        get { settings.interestWeights }
        set { settings.interestWeights = newValue }
    }

    var ttsVoice: String {
        get { settings.ttsVoice }
        set { settings.ttsVoice = newValue }
    }

    var ttsRate: Double {
        get { settings.ttsRate }
        set { settings.ttsRate = newValue }
    }

    var colorTheme: ReadingTheme {
        get { settings.colorTheme }
        set { settings.colorTheme = newValue }
    }

    var appearanceMode: AppearanceMode {
        get { settings.appearanceMode }
        set { settings.appearanceMode = newValue }
    }

    var appFontFamily: AppFontFamily {
        get { settings.appFontFamily }
        set { settings.appFontFamily = newValue }
    }

    var feedSortMode: FeedSortMode {
        get { settings.feedSortMode }
        set { settings.feedSortMode = newValue }
    }

    var targetLanguage: AppLanguage {
        get { settings.targetLanguage }
        set { settings.targetLanguage = newValue }
    }

    var translationConcurrency: Int {
        get { settings.translationConcurrency }
        set { settings.translationConcurrency = newValue }
    }
    var verifyTranslationLanguage: Bool {
        get { settings.verifyTranslationLanguage }
        set { settings.verifyTranslationLanguage = newValue }
    }


    var aiOutputLanguage: AppLanguage {
        get { settings.aiOutputLanguage }
        set { settings.aiOutputLanguage = newValue }
    }

    var microsoftTranslateRegion: String {
        get { settings.microsoftTranslateRegion }
        set { settings.microsoftTranslateRegion = newValue }
    }

    var lingvaCustomBase: String {
        get { settings.lingvaCustomBase }
        set { settings.lingvaCustomBase = newValue }
    }

    var defaultChatProviderID: UUID? {
        get { settings.defaultChatProviderID }
        set { settings.defaultChatProviderID = newValue }
    }


    /// 翻译引擎链与限流（与 UI 状态分离）
    let translationCoordinator = TranslationCoordinator()
    /// 订阅刷新协调器（从 AppStore 迁出的独立职责）
    private(set) var feedRefreshCoordinator: FeedRefreshCoordinator!
    /// AI 对话协调器（从 AppStore 迁出的独立职责）
    private(set) var aiChatCoordinator: AIChatCoordinator!
    /// 缓存维护协调器（从 AppStore 迁出的独立职责）
    private(set) var cacheMaintenanceCoordinator: CacheMaintenanceCoordinator!
    /// 已读/收藏等引起的 feeds 全量落盘防抖任务
    static let feedsPersistDelayNs: UInt64 = 1_200_000_000

    // 兼容访问 → chrome（Observation 追踪 chrome 内属性）
    var isLoading: Bool {
        get { chrome.isLoading }
        set { chrome.isLoading = newValue }
    }
    /// Wi‑Fi 预缓存进行中
    var isWifiPrefetching = false
    var wifiPrefetchProgressText: String = ""

    var isRefreshingAll: Bool {
        get { chrome.isRefreshingAll }
        set { chrome.isRefreshingAll = newValue }
    }
    var refreshProgressCurrent: Int {
        get { chrome.refreshProgressCurrent }
        set { chrome.refreshProgressCurrent = newValue }
    }
    var refreshProgressTotal: Int {
        get { chrome.refreshProgressTotal }
        set { chrome.refreshProgressTotal = newValue }
    }
    var refreshProgressTitle: String {
        get { chrome.refreshProgressTitle }
        set { chrome.refreshProgressTitle = newValue }
    }
    var listTranslationProgressText: String {
        get { chrome.listTranslationProgressText }
        set { chrome.listTranslationProgressText = newValue }
    }
    var listTranslationSessionID: Int { chrome.listTranslationSessionID }

    var errorMessage: String?

    /// AI 对话历史（转发给 AIChatCoordinator，协调器为唯一所有者）
    var chatConversations: [ChatConversation] {
        get { aiChatCoordinator.conversations }
        set { aiChatCoordinator.conversations = newValue }
    }
    /// 当前打开的对话（转发给 AIChatCoordinator）
    var activeChatID: UUID? {
        get { aiChatCoordinator.activeID }
        set { aiChatCoordinator.activeID = newValue }
    }

    static let defaultTranslationPrompt = """
你是专业译者。将下面内容翻译成{{lang}}。

要求：
- 只输出译文，不要前言、注释、双语对照或「译文如下」之类说明
- 忠实原意，专有名词可保留原文或通用译法
- 保持段落与换行；不要添加原文没有的标题或列表序号
- 若原文含 [[IMG_数字]] 等占位符，原样保留

{{text}}
"""

    /// 更高质量重译：机器初译 + AI 对照原文审校（占位符见设置说明）
    static let defaultTranslationRefinementPrompt = """
你是翻译审校。根据【原文】校对并润色【初译】，输出最终{{lang}}译文。

原则：
- 以原文含义为准；初译只是草稿，有冲突时按原文改
- 准确：不增删事实、数字、专名与逻辑；已准确自然则少改
- 自然：消除翻译腔，符合{{lang}}表达习惯
- 一致：术语、人名、机构译名前后统一
- 保格式：换行、列表、[[IMG_数字]]、URL、代码与 {{变量}} 等占位符原样保留
- 只输出最终译文，不要解释、标题或引号包裹

【原文】
{{source}}

【初译】
{{translation}}
"""

    static let defaultSummaryPrompt = """
你是资讯编辑。用{{lang}}按 5W1H 压缩下文核心信息。

覆盖（有则写，无则跳过）：谁、什么时间、做了什么、为什么、影响是什么。
要求：
- 3～5 句，每句一行；不要序号、不要「摘要如下」
- 只写原文能支撑的事实；观点须归因（如「作者认为」「据该报道」）
- 时间尽量具体；不要用「最近」「据悉」代替原文已有日期
- 总长约 120～220 字

标题：{{title}}

正文：
{{content}}
"""

    static let defaultExplainPrompt = """
你是知识助手。用简洁的{{lang}}解释用户选中的文字。

要求：
- 只输出解释本身：词义、专有名词、背景或在语境中的含义
- 2～6 句为宜，可分段；不要标题，不要复述整段原文
- 不确定时说明不确定，不要编造
- 不要推荐产品或扩展无关话题

选中文字：
{{text}}
"""


    /// 收藏链接即时集（与 feeds 防抖分离）

    /// iCloud 同步开关（默认开）
    var iCloudSyncEnabled: Bool {
        get { ICloudSyncService.isEnabled }
        set {
            ICloudSyncService.isEnabled = newValue
            if newValue {
                iCloudSyncCoordinator.schedulePush()
                iCloudSyncCoordinator.pullIfNeeded()
            }
        }
    }
    var iCloudLastSyncText: String {
        get { iCloudSyncCoordinator.iCloudLastSyncText }
        set { iCloudSyncCoordinator.iCloudLastSyncText = newValue }
    }

    /// iCloud 同步协调器（从 AppStore 迁出的独立职责）
    private(set) var iCloudSyncCoordinator: ICloudSyncCoordinator!
    /// 全文抓取协调器（从 AppStore 迁出的独立职责）
    /// 文章状态协调器（已读/收藏/索引，从 AppStore 迁出的独立职责）
    private(set) var articleStateCoordinator: ArticleStateCoordinator!
    /// 多 Key 读写 / 轮换 / 失败标记
    private(set) var apiKeyCoordinator: APIKeyCoordinator!
    /// 兴趣打分 / 不感兴趣
    private(set) var interestCoordinator: InterestCoordinator!
    /// 分组与源级开关
    private(set) var feedOrganizationCoordinator: FeedOrganizationCoordinator!
    /// 设置导入导出 / Key 与引擎探测 / OPML
    private(set) var settingsIOCoordinator: SettingsIOCoordinator!
    /// AI 故障切换 / 分类 / 模型路由
    private(set) var aiGenerationCoordinator: AIGenerationCoordinator!
    /// 翻译管线（引擎链执行 / 批量 / 长文）
    private(set) var translationPipelineCoordinator: TranslationPipelineCoordinator!
    /// 内容策略（全文前缀 / 黑名单）
    private(set) var contentPolicyCoordinator: ContentPolicyCoordinator!
    private(set) var summaryPresetCoordinator: SummaryPresetCoordinator!
    private(set) var articleReadingCoordinator: ArticleReadingCoordinator!
    private(set) var appPersistenceCoordinator: AppPersistenceCoordinator!

    /// 已读链接集（转发给 articleStateCoordinator）
    var readArticleLinks: Set<String> {
        get { articleStateCoordinator.readLinks }
        set { articleStateCoordinator.readLinks = newValue }
    }

    /// 收藏链接集（转发给 articleStateCoordinator）
    var favoriteArticleLinks: Set<String> {
        get { articleStateCoordinator.favoriteLinks }
        set { articleStateCoordinator.favoriteLinks = newValue }
    }

    /// article.id → feed.id 索引（转发给 articleStateCoordinator）
    var articleIDToFeedID: [UUID: UUID] {
        get { articleStateCoordinator.articleIDToFeedID }
        set { articleStateCoordinator.articleIDToFeedID = newValue }
    }

    private(set) var articleContentCoordinator: ArticleContentCoordinator!

    init() {
        // 协调器必须在 loadFromStorage 之前创建：loadFromStorage 会访问
        // articleStateCoordinator / cacheMaintenanceCoordinator / iCloudSyncCoordinator。
        iCloudSyncCoordinator = ICloudSyncCoordinator(store: self)
        articleContentCoordinator = ArticleContentCoordinator(store: self)
        feedRefreshCoordinator = FeedRefreshCoordinator(store: self)
        aiChatCoordinator = AIChatCoordinator(store: self)
        cacheMaintenanceCoordinator = CacheMaintenanceCoordinator(store: self)
        articleStateCoordinator = ArticleStateCoordinator(store: self)
        apiKeyCoordinator = APIKeyCoordinator()
        interestCoordinator = InterestCoordinator(store: self)
        feedOrganizationCoordinator = FeedOrganizationCoordinator(store: self)
        settingsIOCoordinator = SettingsIOCoordinator(store: self)
        aiGenerationCoordinator = AIGenerationCoordinator(store: self)
        translationPipelineCoordinator = TranslationPipelineCoordinator(store: self)
        contentPolicyCoordinator = ContentPolicyCoordinator(store: self)
        summaryPresetCoordinator = SummaryPresetCoordinator(store: self)
        articleReadingCoordinator = ArticleReadingCoordinator(store: self)
        appPersistenceCoordinator = AppPersistenceCoordinator(store: self)

        loadFromStorage()

        // 测试环境下跳过有副作用的启动任务（iCloud 观察、seed 数据写入等）
        // 通过 XCTestConfigurationFilePath 环境变量识别（任务 01 允许的唯一业务代码改动）
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }

        iCloudSyncCoordinator.start()
        _ = applyArticleBlacklist()
        if feeds.isEmpty { seedSampleData() }
        if AppStorageEnvironment.defaults.string(forKey: "defaultTranslationEngine") == "Gemini" {
            defaultTranslationEngine = .ai
            if defaultTranslationProviderID == nil {
                defaultTranslationProviderID = aiProviders.first(where: { $0.kind == "gemini" })?.id
            }
        }
        if defaultSummaryProviderID == nil {
            defaultSummaryProviderID = aiProviders.first?.id
        }
        if defaultExplainProviderID == nil {
            defaultExplainProviderID = defaultSummaryProviderID ?? aiProviders.first?.id
        }
        if defaultChatProviderID == nil {
            defaultChatProviderID = defaultSummaryProviderID ?? aiProviders.first?.id
        }
        articleStateCoordinator.rebuildReadLinksFromArticles()
        purgeOldReadArticles()
        pruneFullContentCache()
    }

    nonisolated static func canonicalLink(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("/") { s = String(s.dropLast()) }
        if let url = URL(string: s), var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.fragment = nil
            if let host = comps.host { comps.host = host.lowercased() }
            if let scheme = comps.scheme { comps.scheme = scheme.lowercased() }
            if let rebuilt = comps.url?.absoluteString {
                s = rebuilt
                if s.hasSuffix("/") { s = String(s.dropLast()) }
            }
        }
        return s
    }

    var allArticles: [Article] {
        feeds.flatMap { $0.articles }.sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
    }

    var favoriteArticles: [Article] { allArticles.filter(\.isFavorite) }

    func articlesForFeed(_ feedID: UUID) -> [Article] {
        articleStateCoordinator.articlesForFeed(feedID)
    }

    /// 单篇快照（按 feed 定位，避免 allArticles flatMap）
    func articleSnapshot(id: UUID, feedID: UUID) -> Article? {
        articleStateCoordinator.articleSnapshot(id: id, feedID: feedID)
    }

    func articleSnapshot(id: UUID) -> Article? {
        articleStateCoordinator.articleSnapshot(id: id)
    }


    /// 按需从 OfflineCache 按 **规范化 link** 水合正文与译文（阅读/翻译唯一读路径）。
    /// 注意：缓存里可能是 RSS 摘要（evacuate 落盘），**不得**因此把 `hasFullContent` 标为 true，
    /// 否则长摘要会跳过自动全文抓取，只能靠用户手动「重新获取」。
    func hydratedArticle(_ article: Article) -> Article {
        articleStateCoordinator.hydratedArticle(article)
    }




    func markAsRead(_ article: Article) {
        articleStateCoordinator.markAsRead(article)
    }

    func markAsUnread(_ article: Article) {
        articleStateCoordinator.markAsUnread(article)
    }

    func markAllAsRead(in feedID: UUID) {
        articleStateCoordinator.markAllAsRead(in: feedID)
    }

    func toggleFavorite(_ article: Article) {
        articleStateCoordinator.toggleFavorite(article)
    }

    func persistSettings() {
        appPersistenceCoordinator.persistSettings()
    }

    func updateArticle(_ article: Article) {
        articleStateCoordinator.updateArticle(article)
    }

    func indexArticle(_ articleID: UUID, feedID: UUID) {
        articleStateCoordinator.indexArticle(articleID, feedID: feedID)
    }

    /// - Parameter persist: 批量翻译时可传 false，结束后再统一 saveToStorage，避免每批写盘
    func applyListTranslations(
        _ updates: [(id: UUID, title: String?, summary: String?)],
        persist: Bool = true
    ) {
        articleStateCoordinator.applyListTranslations(updates, persist: persist)
    }

    func addFeed(_ feed: RSSFeed) {
        feedOrganizationCoordinator.addFeed(feed)
    }
    func deleteFeed(at offsets: IndexSet) {
        feedOrganizationCoordinator.deleteFeed(at: offsets)
    }

    func deleteAllFeeds() {
        feedOrganizationCoordinator.deleteAllFeeds()
    }

    // MARK: - Settings export / import / AI probe

    /// 设置备份中的源级偏好（不含文章正文，按 URL 匹配恢复）
    struct FeedSettingsSnapshot: Codable {
        var url: String
        var title: String?
        /// 分组名（跨设备比 UUID 更稳）
        var groupName: String?
        var fetchFullContentEnabled: Bool?
        var fetchCommentsEnabled: Bool?
        var autoTranslateEnabled: Bool?
        var useFullContentURLPrefix: Bool?
        var summaryPromptPresetID: String?
        var sortOrder: Int?
    }

    struct GroupSettingsSnapshot: Codable {
        var name: String
        var sortOrder: Int?
        /// 分组摘要模板预设 ID
        var summaryPromptPresetID: String?
    }

    struct SettingsExportPayload: Codable {
        var version: Int
        /// v6+：完整偏好快照（与本地 PersistedAppSettings 同构；新增设置自动覆盖）
        var settings: PersistedAppSettings?
        // —— 以下为 v1–v5 扁平字段，继续写出以兼容旧导入；新字段以 settings 为准 ——
        var fontSize: Double
        var listTitleFontSize: Double
        var listSummaryFontSize: Double
        var readerTitleFontSize: Double
        var aiSummaryFontSize: Double
        var feedTitleFontSize: Double
        var groupTitleFontSize: Double
        var titleDisplayMode: String
        var defaultTranslationEngine: String
        var showReadArticles: Bool
        var showUnreadCount: Bool?
        var translationPrompt: String
        var summaryPrompt: String
        var explainPrompt: String
        var readRetentionDays: Int
        var fullContentCacheDays: Int
        var fullContentURLPrefixEnabled: Bool?
        var fullContentURLPrefix: String?
        var googlebotFullContentFallbackEnabled: Bool?
        var feedSortMode: String?
        var appFontFamily: String?
        var targetLanguage: String?
        var aiOutputLanguage: String?
        var translationEngineChain: [String]?
        var translationConcurrency: Int?
        var verifyTranslationLanguage: Bool?
        var microsoftTranslateRegion: String?
        var lingvaCustomBase: String?
        var globalSummaryPresetID: String?
        var summaryPromptPresets: [SummaryPromptPreset]?
        var smartInterestFilterEnabled: Bool?
        var autoMarkLowInterestRead: Bool?
        var lowInterestThreshold: Double?
        var sortByInterestScore: Bool?
        var modelRoutingEnabled: Bool?
        var modelRoutingShortLimit: Int?
        var interestWeights: [String: Double]?
        var defaultChatProviderID: UUID?
        var ttsVoice: String
        var ttsRate: Double?
        var colorTheme: String
        var appearanceMode: String?
        var aiBlacklistTerms: [String]
        var articleBlacklistTerms: [String]
        var defaultSummaryProviderID: UUID?
        var defaultTranslationProviderID: UUID?
        var defaultExplainProviderID: UUID?
        var aiBlacklistFallbackProviderID: UUID?
        var aiProviders: [AIProvider]
        var translationKeys: [String: String]?
        var aiKeys: [String: String]?
        var bookDefaultReadingMode: String?
        var bookTTSRate: Double?
        var bookAutoLanguageVoice: Bool?
        /// OPDS 书库列表（设置类；EPUB 文件本身不导出）
        var opdsCatalogs: [OPDSCatalogExportItem]?
        /// 本地书架元数据（阅读进度、章节清单等；不含 EPUB 二进制）
        var books: [Book]?
        /// 书籍 TTS 朗读断点
        var bookTTSPositions: [BookTTSPositionStore.Position]?
        var groups: [GroupSettingsSnapshot]?
        var feeds: [FeedSettingsSnapshot]?
        /// 折叠的分组名（跨设备用名而非 UUID）
        var collapsedGroupNames: [String]?
        var isUngroupedCollapsed: Bool?

        enum CodingKeys: String, CodingKey {
            case version, settings
            case fontSize, listTitleFontSize, listSummaryFontSize, readerTitleFontSize, aiSummaryFontSize
            case feedTitleFontSize, groupTitleFontSize, titleDisplayMode, defaultTranslationEngine
            case showReadArticles, showUnreadCount, translationPrompt, summaryPrompt, explainPrompt
            case readRetentionDays, fullContentCacheDays, fullContentURLPrefixEnabled, fullContentURLPrefix
            case googlebotFullContentFallbackEnabled, feedSortMode, appFontFamily, targetLanguage, aiOutputLanguage
            case translationEngineChain, translationConcurrency, verifyTranslationLanguage
            case microsoftTranslateRegion, lingvaCustomBase, globalSummaryPresetID, summaryPromptPresets
            case smartInterestFilterEnabled, autoMarkLowInterestRead, lowInterestThreshold, sortByInterestScore
            case modelRoutingEnabled, modelRoutingShortLimit, interestWeights, defaultChatProviderID
            case ttsVoice, ttsRate, colorTheme, appearanceMode, aiBlacklistTerms, articleBlacklistTerms
            case defaultSummaryProviderID, defaultTranslationProviderID, defaultExplainProviderID
            case aiBlacklistFallbackProviderID, aiProviders, translationKeys, aiKeys
            case bookDefaultReadingMode, bookTTSRate, bookAutoLanguageVoice
            case opdsCatalogs, books, bookTTSPositions, groups, feeds, collapsedGroupNames, isUngroupedCollapsed
        }

        init(
            version: Int,
            settings: PersistedAppSettings? = nil,
            fontSize: Double = 17,
            listTitleFontSize: Double = 17,
            listSummaryFontSize: Double = 14,
            readerTitleFontSize: Double = 22,
            aiSummaryFontSize: Double = 16,
            feedTitleFontSize: Double = 17,
            groupTitleFontSize: Double = 15,
            titleDisplayMode: String = "original",
            defaultTranslationEngine: String = "google",
            showReadArticles: Bool = true,
            showUnreadCount: Bool? = nil,
            translationPrompt: String = "",
            summaryPrompt: String = "",
            explainPrompt: String = "",
            readRetentionDays: Int = 7,
            fullContentCacheDays: Int = 7,
            fullContentURLPrefixEnabled: Bool? = nil,
            fullContentURLPrefix: String? = nil,
            googlebotFullContentFallbackEnabled: Bool? = nil,
            feedSortMode: String? = nil,
            appFontFamily: String? = nil,
            targetLanguage: String? = nil,
            aiOutputLanguage: String? = nil,
            translationEngineChain: [String]? = nil,
            translationConcurrency: Int? = nil,
            verifyTranslationLanguage: Bool? = nil,
            microsoftTranslateRegion: String? = nil,
            lingvaCustomBase: String? = nil,
            globalSummaryPresetID: String? = nil,
            summaryPromptPresets: [SummaryPromptPreset]? = nil,
            smartInterestFilterEnabled: Bool? = nil,
            autoMarkLowInterestRead: Bool? = nil,
            lowInterestThreshold: Double? = nil,
            sortByInterestScore: Bool? = nil,
            modelRoutingEnabled: Bool? = nil,
            modelRoutingShortLimit: Int? = nil,
            interestWeights: [String: Double]? = nil,
            defaultChatProviderID: UUID? = nil,
            ttsVoice: String = "",
            ttsRate: Double? = nil,
            colorTheme: String = "system",
            appearanceMode: String? = nil,
            aiBlacklistTerms: [String] = [],
            articleBlacklistTerms: [String] = [],
            defaultSummaryProviderID: UUID? = nil,
            defaultTranslationProviderID: UUID? = nil,
            defaultExplainProviderID: UUID? = nil,
            aiBlacklistFallbackProviderID: UUID? = nil,
            aiProviders: [AIProvider] = [],
            translationKeys: [String: String]? = nil,
            aiKeys: [String: String]? = nil,
            bookDefaultReadingMode: String? = nil,
            bookTTSRate: Double? = nil,
            bookAutoLanguageVoice: Bool? = nil,
            opdsCatalogs: [OPDSCatalogExportItem]? = nil,
            books: [Book]? = nil,
            bookTTSPositions: [BookTTSPositionStore.Position]? = nil,
            groups: [GroupSettingsSnapshot]? = nil,
            feeds: [FeedSettingsSnapshot]? = nil,
            collapsedGroupNames: [String]? = nil,
            isUngroupedCollapsed: Bool? = nil
        ) {
            self.version = version
            self.settings = settings
            self.fontSize = fontSize
            self.listTitleFontSize = listTitleFontSize
            self.listSummaryFontSize = listSummaryFontSize
            self.readerTitleFontSize = readerTitleFontSize
            self.aiSummaryFontSize = aiSummaryFontSize
            self.feedTitleFontSize = feedTitleFontSize
            self.groupTitleFontSize = groupTitleFontSize
            self.titleDisplayMode = titleDisplayMode
            self.defaultTranslationEngine = defaultTranslationEngine
            self.showReadArticles = showReadArticles
            self.showUnreadCount = showUnreadCount
            self.translationPrompt = translationPrompt
            self.summaryPrompt = summaryPrompt
            self.explainPrompt = explainPrompt
            self.readRetentionDays = readRetentionDays
            self.fullContentCacheDays = fullContentCacheDays
            self.fullContentURLPrefixEnabled = fullContentURLPrefixEnabled
            self.fullContentURLPrefix = fullContentURLPrefix
            self.googlebotFullContentFallbackEnabled = googlebotFullContentFallbackEnabled
            self.feedSortMode = feedSortMode
            self.appFontFamily = appFontFamily
            self.targetLanguage = targetLanguage
            self.aiOutputLanguage = aiOutputLanguage
            self.translationEngineChain = translationEngineChain
            self.translationConcurrency = translationConcurrency
            self.verifyTranslationLanguage = verifyTranslationLanguage
            self.microsoftTranslateRegion = microsoftTranslateRegion
            self.lingvaCustomBase = lingvaCustomBase
            self.globalSummaryPresetID = globalSummaryPresetID
            self.summaryPromptPresets = summaryPromptPresets
            self.smartInterestFilterEnabled = smartInterestFilterEnabled
            self.autoMarkLowInterestRead = autoMarkLowInterestRead
            self.lowInterestThreshold = lowInterestThreshold
            self.sortByInterestScore = sortByInterestScore
            self.modelRoutingEnabled = modelRoutingEnabled
            self.modelRoutingShortLimit = modelRoutingShortLimit
            self.interestWeights = interestWeights
            self.defaultChatProviderID = defaultChatProviderID
            self.ttsVoice = ttsVoice
            self.ttsRate = ttsRate
            self.colorTheme = colorTheme
            self.appearanceMode = appearanceMode
            self.aiBlacklistTerms = aiBlacklistTerms
            self.articleBlacklistTerms = articleBlacklistTerms
            self.defaultSummaryProviderID = defaultSummaryProviderID
            self.defaultTranslationProviderID = defaultTranslationProviderID
            self.defaultExplainProviderID = defaultExplainProviderID
            self.aiBlacklistFallbackProviderID = aiBlacklistFallbackProviderID
            self.aiProviders = aiProviders
            self.translationKeys = translationKeys
            self.aiKeys = aiKeys
            self.bookDefaultReadingMode = bookDefaultReadingMode
            self.bookTTSRate = bookTTSRate
            self.bookAutoLanguageVoice = bookAutoLanguageVoice
            self.opdsCatalogs = opdsCatalogs
            self.books = books
            self.bookTTSPositions = bookTTSPositions
            self.groups = groups
            self.feeds = feeds
            self.collapsedGroupNames = collapsedGroupNames
            self.isUngroupedCollapsed = isUngroupedCollapsed
        }

        /// 旧备份缺字段、嵌套部分损坏时尽量导入能识别的部分。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            settings = try? c.decodeIfPresent(PersistedAppSettings.self, forKey: .settings)
            fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 17
            listTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .listTitleFontSize) ?? fontSize
            listSummaryFontSize = try c.decodeIfPresent(Double.self, forKey: .listSummaryFontSize) ?? 14
            readerTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .readerTitleFontSize) ?? 22
            aiSummaryFontSize = try c.decodeIfPresent(Double.self, forKey: .aiSummaryFontSize) ?? 16
            feedTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .feedTitleFontSize) ?? 17
            groupTitleFontSize = try c.decodeIfPresent(Double.self, forKey: .groupTitleFontSize) ?? 15
            titleDisplayMode = try c.decodeIfPresent(String.self, forKey: .titleDisplayMode) ?? "original"
            defaultTranslationEngine = try c.decodeIfPresent(String.self, forKey: .defaultTranslationEngine) ?? "google"
            showReadArticles = try c.decodeIfPresent(Bool.self, forKey: .showReadArticles) ?? true
            showUnreadCount = try c.decodeIfPresent(Bool.self, forKey: .showUnreadCount)
            translationPrompt = try c.decodeIfPresent(String.self, forKey: .translationPrompt) ?? ""
            summaryPrompt = try c.decodeIfPresent(String.self, forKey: .summaryPrompt) ?? ""
            explainPrompt = try c.decodeIfPresent(String.self, forKey: .explainPrompt) ?? ""
            readRetentionDays = try c.decodeIfPresent(Int.self, forKey: .readRetentionDays) ?? 7
            fullContentCacheDays = try c.decodeIfPresent(Int.self, forKey: .fullContentCacheDays) ?? 7
            fullContentURLPrefixEnabled = try c.decodeIfPresent(Bool.self, forKey: .fullContentURLPrefixEnabled)
            fullContentURLPrefix = try c.decodeIfPresent(String.self, forKey: .fullContentURLPrefix)
            googlebotFullContentFallbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .googlebotFullContentFallbackEnabled)
            feedSortMode = try c.decodeIfPresent(String.self, forKey: .feedSortMode)
            appFontFamily = try c.decodeIfPresent(String.self, forKey: .appFontFamily)
            targetLanguage = try c.decodeIfPresent(String.self, forKey: .targetLanguage)
            aiOutputLanguage = try c.decodeIfPresent(String.self, forKey: .aiOutputLanguage)
            translationEngineChain = try c.decodeIfPresent([String].self, forKey: .translationEngineChain)
            translationConcurrency = try c.decodeIfPresent(Int.self, forKey: .translationConcurrency)
            verifyTranslationLanguage = try c.decodeIfPresent(Bool.self, forKey: .verifyTranslationLanguage)
            microsoftTranslateRegion = try c.decodeIfPresent(String.self, forKey: .microsoftTranslateRegion)
            lingvaCustomBase = try c.decodeIfPresent(String.self, forKey: .lingvaCustomBase)
            globalSummaryPresetID = try c.decodeIfPresent(String.self, forKey: .globalSummaryPresetID)
            summaryPromptPresets = try? c.decodeIfPresent([SummaryPromptPreset].self, forKey: .summaryPromptPresets)
            smartInterestFilterEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartInterestFilterEnabled)
            autoMarkLowInterestRead = try c.decodeIfPresent(Bool.self, forKey: .autoMarkLowInterestRead)
            lowInterestThreshold = try c.decodeIfPresent(Double.self, forKey: .lowInterestThreshold)
            sortByInterestScore = try c.decodeIfPresent(Bool.self, forKey: .sortByInterestScore)
            modelRoutingEnabled = try c.decodeIfPresent(Bool.self, forKey: .modelRoutingEnabled)
            modelRoutingShortLimit = try c.decodeIfPresent(Int.self, forKey: .modelRoutingShortLimit)
            interestWeights = try c.decodeIfPresent([String: Double].self, forKey: .interestWeights)
            defaultChatProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultChatProviderID)
            ttsVoice = try c.decodeIfPresent(String.self, forKey: .ttsVoice) ?? ""
            ttsRate = try c.decodeIfPresent(Double.self, forKey: .ttsRate)
            colorTheme = try c.decodeIfPresent(String.self, forKey: .colorTheme) ?? "system"
            appearanceMode = try c.decodeIfPresent(String.self, forKey: .appearanceMode)
            aiBlacklistTerms = try c.decodeIfPresent([String].self, forKey: .aiBlacklistTerms) ?? []
            articleBlacklistTerms = try c.decodeIfPresent([String].self, forKey: .articleBlacklistTerms) ?? []
            defaultSummaryProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultSummaryProviderID)
            defaultTranslationProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultTranslationProviderID)
            defaultExplainProviderID = try c.decodeIfPresent(UUID.self, forKey: .defaultExplainProviderID)
            aiBlacklistFallbackProviderID = try c.decodeIfPresent(UUID.self, forKey: .aiBlacklistFallbackProviderID)
            if let boxes = try? c.decodeIfPresent([LenientExportAIProvider].self, forKey: .aiProviders) {
                aiProviders = (boxes ?? []).compactMap(\.value)
            } else {
                aiProviders = []
            }
            translationKeys = try c.decodeIfPresent([String: String].self, forKey: .translationKeys)
            aiKeys = try c.decodeIfPresent([String: String].self, forKey: .aiKeys)
            bookDefaultReadingMode = try c.decodeIfPresent(String.self, forKey: .bookDefaultReadingMode)
            bookTTSRate = try c.decodeIfPresent(Double.self, forKey: .bookTTSRate)
            bookAutoLanguageVoice = try c.decodeIfPresent(Bool.self, forKey: .bookAutoLanguageVoice)
            opdsCatalogs = try? c.decodeIfPresent([OPDSCatalogExportItem].self, forKey: .opdsCatalogs)
            if let boxes = try? c.decodeIfPresent([LenientExportBook].self, forKey: .books) {
                books = (boxes ?? []).compactMap(\.value)
            } else {
                books = nil
            }
            bookTTSPositions = try? c.decodeIfPresent([BookTTSPositionStore.Position].self, forKey: .bookTTSPositions)
            groups = try? c.decodeIfPresent([GroupSettingsSnapshot].self, forKey: .groups)
            feeds = try? c.decodeIfPresent([FeedSettingsSnapshot].self, forKey: .feeds)
            collapsedGroupNames = try c.decodeIfPresent([String].self, forKey: .collapsedGroupNames)
            isUngroupedCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isUngroupedCollapsed)
        }
    }

    /// 单条 Provider 损坏时跳过
    private struct LenientExportAIProvider: Decodable {
        let value: AIProvider?
        init(from decoder: Decoder) throws {
            value = try? AIProvider(from: decoder)
        }
    }

    /// 单本书损坏时跳过
    private struct LenientExportBook: Decodable {
        let value: Book?
        init(from decoder: Decoder) throws {
            value = try? Book(from: decoder)
        }
    }


    func exportSettingsJSON(includeSecrets: Bool = false) throws -> Data {
        try settingsIOCoordinator.exportSettingsJSON(includeSecrets: includeSecrets)
    }

    func importSettingsJSON(_ data: Data) throws {
        try settingsIOCoordinator.importSettingsJSON(data)
    }

    func probeGoogleKey(_ key: String) async -> Bool {
        await settingsIOCoordinator.probeGoogleKey(key)
    }

    func probeMicrosoftKey(_ key: String) async -> Bool {
        await settingsIOCoordinator.probeMicrosoftKey(key)
    }

    func probeDeepLKey(_ key: String) async -> Bool {
        await settingsIOCoordinator.probeDeepLKey(key)
    }

    func probeAIKey(provider: AIProvider, key: String) async -> Bool {
        await settingsIOCoordinator.probeAIKey(provider: provider, key: key)
    }

    func testAIProvider(_ providerID: UUID?) async throws -> String {
        try await settingsIOCoordinator.testAIProvider(providerID)
    }

    func testTranslationEngine(_ engine: TranslationEngine? = nil) async throws -> String {
        try await settingsIOCoordinator.testTranslationEngine(engine)
    }



    var feedsByGroup: [(group: FeedGroup?, feeds: [RSSFeed])] {
        let sortedGroups = groups.sorted { $0.sortOrder < $1.sortOrder || ($0.sortOrder == $1.sortOrder && $0.name < $1.name) }
        var sections: [(FeedGroup?, [RSSFeed])] = []
        for g in sortedGroups {
            let items = sortedFeeds(feeds.filter { $0.groupID == g.id })
            if !items.isEmpty { sections.append((g, items)) }
        }
        let ungrouped = sortedFeeds(feeds.filter { feed in
            guard let gid = feed.groupID else { return true }
            return !groups.contains(where: { $0.id == gid })
        })
        if !ungrouped.isEmpty || sections.isEmpty { sections.append((nil, ungrouped)) }
        return sections
    }

    /// 列表可见 section：稳定快照 + 显式依赖关键字段。
    /// token 包含：feeds 结构/未读/标题/排序/分组、showReadArticles、sortMode、articleFlagsEpoch。
    /// chrome 进度等不参与 token，避免刷新条牵动整表重建。
    func visibleFeedSectionsSnapshot() -> [(sectionID: String, group: FeedGroup?, feeds: [RSSFeed])] {
        feedOrganizationCoordinator.visibleFeedSectionsSnapshot()
    }

    private func feedSectionsCacheToken() -> Int {
        feedOrganizationCoordinator.feedSectionsCacheToken()
    }

    /// 按当前 `feedSortMode` 对源列表排序
    func sortedFeeds(_ list: [RSSFeed]) -> [RSSFeed] {
        feedOrganizationCoordinator.sortedFeeds(list)
    }

    /// 同组内重排：source/destination 为该组可见列表中的下标
    func reorderFeeds(groupID: UUID?, from source: IndexSet, to destination: Int) {
        feedOrganizationCoordinator.reorderFeeds(groupID: groupID, from: source, to: destination)
    }


    func addGroup(name: String) {
        feedOrganizationCoordinator.addGroup(name: name)
    }


    func renameGroup(_ id: UUID, to name: String) {
        feedOrganizationCoordinator.renameGroup(id, to: name)
    }


    func deleteGroup(_ id: UUID) {
        feedOrganizationCoordinator.deleteGroup(id)
    }


    func moveFeed(_ feedID: UUID, toGroup groupID: UUID?) {
        feedOrganizationCoordinator.moveFeed(feedID, toGroup: groupID)
    }


    func group(for feed: RSSFeed) -> FeedGroup? {
        guard let gid = feed.groupID else { return nil }
        return groups.first { $0.id == gid }
    }

    // MARK: - 自动订阅源分类（AI，仅从已有分组 Taxonomy 中选）

    typealias FeedAutoClassifyOutcome = AIGenerationCoordinator.FeedAutoClassifyOutcome

    @discardableResult
    func autoClassifyFeed(_ feedID: UUID, apply: Bool = true) async -> FeedAutoClassifyOutcome {
        await aiGenerationCoordinator.autoClassifyFeed(feedID, apply: apply)
    }

    func autoClassifyUngroupedFeeds() async -> [FeedAutoClassifyOutcome] {
        await aiGenerationCoordinator.autoClassifyUngroupedFeeds()
    }


    func isGroupCollapsed(_ groupID: UUID?) -> Bool {
        if let id = groupID { return collapsedGroupIDs.contains(id) }
        return isUngroupedCollapsed
    }

    func toggleGroupCollapsed(_ groupID: UUID?) {
        if let groupID {
            feedOrganizationCoordinator.toggleGroupCollapsed(groupID)
        } else {
            feedOrganizationCoordinator.toggleUngroupedCollapsed()
        }
    }


    func persistCollapsedGroups() {
        FeedRepository.saveCollapsedState(groupIDs: collapsedGroupIDs, isUngroupedCollapsed: isUngroupedCollapsed)
    }

    func loadCollapsedGroups() {
        collapsedGroupIDs = FeedRepository.loadCollapsedGroupIDs()
        isUngroupedCollapsed = FeedRepository.loadIsUngroupedCollapsed()
    }

    func purgeOldReadArticles() {
        cacheMaintenanceCoordinator.purgeOldReadArticles()
    }

    func pruneFullContentCache() {
        let days = max(0, fullContentCacheDays)
        if days == 0 { return }
        OfflineCache.pruneArticleHTML(maxAge: TimeInterval(days) * 24 * 3600)
    }

    func refreshFeed(_ feedID: UUID) async {
        await feedRefreshCoordinator.refreshFeed(feedID)
    }

    /// 刷新单个源；返回失败说明（已含源名），成功返回 nil
    /// 已迁出至 FeedRefreshCoordinator，AppStore 保留转发接口
    @discardableResult
    func refreshFeedResult(_ feedID: UUID, manageLoading: Bool = true, persist: Bool = true) async -> String? {
        await feedRefreshCoordinator.refreshFeedResult(feedID, manageLoading: manageLoading, persist: persist)
    }

    func cancelRefreshAll() {
        feedRefreshCoordinator.cancelRefreshAll()
    }

    func cancelListTranslation() {
        chrome.cancelListTranslation()
    }

    @discardableResult
    func beginListTranslationSession() -> Int {
        chrome.beginListTranslationSession()
    }

    func isListTranslationSessionActive(_ session: Int) -> Bool {
        session == listTranslationSessionID
    }

    func refreshAll() async {
        await feedRefreshCoordinator.refreshAll()
    }

    func containsBlacklistedTerm(_ text: String) -> Bool {
        contentPolicyCoordinator.containsBlacklistedTerm(text)
    }

    func matchesArticleBlacklist(_ article: Article) -> Bool {
        contentPolicyCoordinator.matchesArticleBlacklist(article)
    }

    func articleBlacklistMatchedTerms(_ article: Article) -> [String] {
        contentPolicyCoordinator.articleBlacklistMatchedTerms(article)
    }

    func articleBlacklistReason(for article: Article) -> String? {
        contentPolicyCoordinator.articleBlacklistReason(for: article)
    }

    @discardableResult
    func applyArticleBlacklist(in feedID: UUID? = nil) -> Int {
        contentPolicyCoordinator.applyArticleBlacklist(in: feedID)
    }


    func resolveAIProvider(preferredID: UUID?, forText text: String) -> AIProvider? {
        aiGenerationCoordinator.resolveAIProvider(preferredID: preferredID, forText: text)
    }


    /// AI 调用顺序：优先 preferred（含黑名单切换），再其余 Provider；跳过无 Key 的
    func orderedAIProviders(preferredID: UUID?, forText text: String) -> [AIProvider] {
        aiGenerationCoordinator.orderedAIProviders(preferredID: preferredID, forText: text)
    }


    /// 判断 AI 返回是否像错误信息（部分网关用 200 + 正文报错）
    static func looksLikeAIErrorResponse(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        if t.count > 400 { return false }
        let lower = t.lowercased()
        let needles = [
            "error", "invalid api key", "incorrect api key", "authentication",
            "unauthorized", "forbidden", "rate limit", "quota", "overloaded",
            "model not found", "does not exist", "permission denied",
            "请求失败", "无效的", "未配置", "余额不足", "频率限制", "鉴权失败",
            "api key", "access denied", "service unavailable"
        ]
        return needles.contains { lower.contains($0) }
    }


    // MARK: - AI Provider 多 Key

    /// 读取某 Provider 的全部 Key（兼容旧版单 Key）
    func loadAIKeys(for providerID: UUID) -> [String] {
        apiKeyCoordinator.loadAIKeys(for: providerID)
    }


    func saveAIKeys(for providerID: UUID, keys: [String]) {
        apiKeyCoordinator.saveAIKeys(for: providerID, keys: keys)
    }


    
    // MARK: - DeepL 多 Key

    func loadDeepLKeys() -> [String] {
        apiKeyCoordinator.loadDeepLKeys()
    }


    func saveDeepLKeys(_ keys: [String]) {
        apiKeyCoordinator.saveDeepLKeys(keys)
    }


    // MARK: - Google / Microsoft 多 Key

    private var googleKeyRoundRobin: Int = 0
    private var microsoftKeyRoundRobin: Int = 0

    func loadGoogleKeys() -> [String] {
        apiKeyCoordinator.loadGoogleKeys()
    }


    func saveGoogleKeys(_ keys: [String]) {
        apiKeyCoordinator.saveGoogleKeys(keys)
    }


    func loadMicrosoftKeys() -> [String] {
        apiKeyCoordinator.loadMicrosoftKeys()
    }


    func saveMicrosoftKeys(_ keys: [String]) {
        apiKeyCoordinator.saveMicrosoftKeys(keys)
    }


    // loadMultiKeys/saveMultiKeys 已迁至 APIKeyCoordinator


    /// 最近一次成功翻译使用的引擎（供阅读页展示）
    var lastUsedTranslationEngine: TranslationEngine?

    // MARK: - 翻译管线（TranslationPipelineCoordinator）

    func translateWithGoogle(_ text: String, targetLang: String) async throws -> String {
        try await translationPipelineCoordinator.translateWithGoogle(text, targetLang: targetLang)
    }

    func translateWithMicrosoft(_ text: String, targetLang: String) async throws -> String {
        try await translationPipelineCoordinator.translateWithMicrosoft(text, targetLang: targetLang)
    }

    func translateWithDeepL(_ text: String, targetLang: String) async throws -> String {
        try await translationPipelineCoordinator.translateWithDeepL(text, targetLang: targetLang)
    }

    func translateTextsWithDeepL(_ texts: [String], targetLang: String) async -> [String?] {
        await translationPipelineCoordinator.translateTextsWithDeepL(texts, targetLang: targetLang)
    }

    func translateTextsWithMicrosoft(_ texts: [String], targetLang: String) async -> [String?] {
        await translationPipelineCoordinator.translateTextsWithMicrosoft(texts, targetLang: targetLang)
    }

    static func isQuotaOrAuthError(_ error: Error) -> Bool {
        APIKeyCoordinator.keyFailureKind(error) != .other
    }

    func nextAIKey(for providerID: UUID) -> String? {
        apiKeyCoordinator.nextAIKey(for: providerID)
    }


    /// 多 Key 轮询：自动跳过冷却中的无效/限流 Key
    func callAIWithProviderKeys(
        provider: AIProvider,
        prompt: String,
        maxTokens: Int,
        modelOverride: String? = nil
    ) async throws -> String {
        try await apiKeyCoordinator.callWithAIKeys(providerID: provider.id) { key in
            let raw = try await callAI(
                prompt: prompt,
                provider: provider,
                apiKey: key,
                maxTokens: maxTokens,
                modelOverride: modelOverride
            )
            let text = AIResponseSanitizer.stripThinking(raw)
            if text.isEmpty || Self.looksLikeAIErrorResponse(text) {
                throw TranslationError.apiError(text.isEmpty ? "空响应" : text)
            }
            return text
        }
    }


    /// 模型路由：短文本 + 已配置 economyModel 时用便宜模型；解释等强制强模型
    func resolvedModel(for provider: AIProvider, probeText: String, preferStrong: Bool) -> String? {
        aiGenerationCoordinator.resolvedModel(for: provider, probeText: probeText, preferStrong: preferStrong)
    }


    /// 依次尝试可用 AI Provider，全部失败再抛错
    func callAIWithFailover(
        preferredID: UUID?,
        probeText: String,
        maxTokens: Int = 500,
        preferStrongModel: Bool = false,
        buildPrompt: () -> String
    ) async throws -> (text: String, provider: AIProvider) {
        try await aiGenerationCoordinator.callAIWithFailover(
            preferredID: preferredID,
            probeText: probeText,
            maxTokens: maxTokens,
            preferStrongModel: preferStrongModel,
            buildPrompt: buildPrompt
        )
    }


    /// 实际用于翻译的引擎顺序（去重、过滤冷却中的引擎；空则回退全部）
    func effectiveTranslationChain() -> [TranslationEngine] {
        translationCoordinator.effectiveChain(configured: translationEngineChain)
    }

    /// 将某引擎移到链中指定位置 / 增删后同步 defaultTranslationEngine
    func setTranslationEngineChain(_ chain: [TranslationEngine]) {
        translationEngineChain = TranslationCoordinator.normalizedChain(chain)
        defaultTranslationEngine = translationEngineChain[0]
        persistSettings()
    }

    func moveTranslationEngine(from source: IndexSet, to destination: Int) {
        var chain = translationEngineChain
        chain.move(fromOffsets: source, toOffset: destination)
        setTranslationEngineChain(chain)
    }

    func toggleTranslationEngineInChain(_ engine: TranslationEngine) {
        var chain = translationEngineChain
        if let idx = chain.firstIndex(of: engine) {
            guard chain.count > 1 else { return } // 至少保留一个
            chain.remove(at: idx)
        } else {
            chain.append(engine)
        }
        setTranslationEngineChain(chain)
    }

    func isTranslationEngineReady(_ engine: TranslationEngine) -> Bool {
        translationPipelineCoordinator.isTranslationEngineReady(engine)
    }

    func translateText(_ text: String, excluding: Set<TranslationEngine> = []) async throws -> String {
        try await translationPipelineCoordinator.translateText(text, excluding: excluding)
    }

    func isAcceptableTranslation(_ result: String, source: String) -> Bool {
        translationPipelineCoordinator.isAcceptableTranslation(result, source: source)
    }

    func resolvedTranslationConcurrency(for engine: TranslationEngine, override: Int? = nil) -> Int {
        translationPipelineCoordinator.resolvedTranslationConcurrency(for: engine, override: override)
    }

    func translateTexts(_ texts: [String], concurrency: Int? = nil) async -> [String?] {
        await translationPipelineCoordinator.translateTexts(texts, concurrency: concurrency)
    }

    func translateLongText(
        _ text: String,
        maxChunkChars: Int = 1800,
        excluding: Set<TranslationEngine> = []
    ) async throws -> String {
        try await translationPipelineCoordinator.translateLongText(text, maxChunkChars: maxChunkChars, excluding: excluding)
    }

    func refineTranslation(source: String, initial: String) async throws -> String {
        try await translationPipelineCoordinator.refineTranslation(source: source, initial: initial)
    }

    func translateLongTextWithAIRefinement(
        _ text: String,
        maxChunkChars: Int = 1600
    ) async throws -> String {
        try await translationPipelineCoordinator.translateLongTextWithAIRefinement(text, maxChunkChars: maxChunkChars)
    }

    static func splitTextIntoChunks(_ text: String, maxChars: Int) -> [String] {
        TranslationPipelineCoordinator.splitTextIntoChunks(text, maxChars: maxChars)
    }


    /// 合并内置默认与已存预设（保证内置始终存在）
    func ensureSummaryPromptPresets() {
        summaryPresetCoordinator.ensureSummaryPromptPresets()
    }

    func preset(forID id: String) -> SummaryPromptPreset? {
        summaryPresetCoordinator.preset(forID: id)
    }

    func displayName(forPresetID id: String) -> String {
        summaryPresetCoordinator.displayName(forPresetID: id)
    }

    func resolvedSummaryPrompt(for article: Article) -> String {
        summaryPresetCoordinator.resolvedSummaryPrompt(for: article)
    }

    func setGroupSummaryPreset(_ groupID: UUID, presetID: String) {
        summaryPresetCoordinator.setGroupSummaryPreset(groupID, presetID: presetID)
    }

    func upsertSummaryPreset(_ preset: SummaryPromptPreset) {
        summaryPresetCoordinator.upsertSummaryPreset(preset)
    }

    func deleteSummaryPreset(id: String) {
        summaryPresetCoordinator.deleteSummaryPreset(id: id)
    }

    func resetSummaryPresetToDefault(id: String) {
        summaryPresetCoordinator.resetSummaryPresetToDefault(id: id)
    }


    func generateSummary(for article: Article) async throws -> (text: String, providerName: String) {
        try await AIService.generateSummary(article: article, runtime: self)
    }

    static func migrateLegacyDefaultPrompts(translation: inout String, summary: inout String, explain: inout String) {
        func normalize(_ s: String) -> String {
            s.replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let legacyTranslation = "请将以下内容翻译成{{lang}}，只输出译文，不要解释：\n\n{{text}}"
        let legacySummary = "请用3-5句话概括以下文章的核心内容，用{{lang}}回答。每句话单独一行，不要使用1. 2. 3.等序号，不要加标题：\n\n标题：{{title}}\n\n内容：{{content}}"
        let legacyExplain = "请用简洁的{{lang}}解释下面这段文字（词义、专有名词、语境或背景）。只输出解释，不要标题，不要复述整段原文：\n\n{{text}}"
        if normalize(translation) == normalize(legacyTranslation) || translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            translation = defaultTranslationPrompt
        }
        if normalize(summary) == normalize(legacySummary) || summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            summary = defaultSummaryPrompt
        }
        if normalize(explain) == normalize(legacyExplain) || explain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            explain = defaultExplainPrompt
        }
    }

    static func cleanSummaryText(_ text: String) -> String {
        AIService.cleanSummaryText(text)
    }

    func explainText(_ text: String) async throws -> String {
        try await AIService.explainText(text, promptTemplate: explainPrompt, runtime: self)
    }

    // MARK: - 兴趣画像 / 评分 / 不感兴趣

    /// 从标题+摘要提取简易词元（中文双字 + 英文词）
    static func interestTokens(from text: String) -> [String] {
        InterestCoordinator.interestTokens(from: text)
    }


    /// 全库搜索：默认仅标题+摘要（`includeFullText` 为 true 时才扫正文）
    func searchArticles(query: String, limit: Int = 50, includeFullText: Bool = false) -> [Article] {
        ArticleSearchService.search(
            feeds: feeds,
            query: query,
            limit: limit,
            includeFullText: includeFullText
        )
    }

    /// 兴趣分可解释：命中的正/负向词
    func interestExplanation(for article: Article) -> String? {
        interestCoordinator.interestExplanation(for: article)
    }


    func scoreInterest(for article: Article) -> Double {
        interestCoordinator.scoreInterest(for: article)
    }


    func applyInterestScoring(toFeed feedID: UUID? = nil) {
        interestCoordinator.applyInterestScoring(toFeed: feedID)
    }


    /// 用户点「不感兴趣」：降权相关词、标已读
    func markNotInterested(_ article: Article) {
        interestCoordinator.markNotInterested(article)
    }


    /// 正向反馈（收藏时调用）
    func boostInterest(from article: Article) {
        interestCoordinator.boostInterest(from: article)
    }


    func setFeedSummaryPreset(_ feedID: UUID, presetID: String) {
        feedOrganizationCoordinator.setFeedSummaryPreset(feedID, presetID: presetID)
    }

    func renameFeed(_ feedID: UUID, to name: String) {
        feedOrganizationCoordinator.renameFeed(feedID, to: name)
    }


    func setFeedFetchFullContent(_ feedID: UUID, enabled: Bool) {
        feedOrganizationCoordinator.setFetchFullContent(feedID, enabled: enabled)
    }

    func setFeedFetchComments(_ feedID: UUID, enabled: Bool) {
        feedOrganizationCoordinator.setFetchComments(feedID, enabled: enabled)
    }

    func setFeedAutoTranslate(_ feedID: UUID, enabled: Bool) {
        feedOrganizationCoordinator.setAutoTranslate(feedID, enabled: enabled)
    }

    func setFeedUseFullContentURLPrefix(_ feedID: UUID, enabled: Bool) {
        feedOrganizationCoordinator.setUseFullContentURLPrefix(feedID, enabled: enabled)
    }

    /// 根据全局开关、源开关与前缀，生成实际抓取 URL；缓存仍用原始 article.link
    /// 兼容旧调用：返回同步可解析的第一个直接 URL（解锁 API 需异步 resolve）
    func fullContentFetchURL(for article: Article) -> String {
        articleContentCoordinator.fullContentFetchURL(for: article)
    }

    /// 全文抓取候选 URL（仅直接拼接/编码；不含需 POST 的解锁项）
    func fullContentFetchURLs(for article: Article) -> [String] {
        articleContentCoordinator.fullContentFetchURLs(for: article)
    }

    /// 全文抓取候选（含解锁 API）；启用前缀时按列表顺序，失败可依次尝试
    func fullContentFetchCandidates(for article: Article) -> [FullContentFetchCandidate] {
        articleContentCoordinator.fullContentFetchCandidates(for: article)
    }

    func markFaviconFetchDone(_ feedID: UUID) {
        feedOrganizationCoordinator.markFaviconFetchDone(feedID)
    }

    func isFullContentEnabled(for article: Article) -> Bool {
        articleContentCoordinator.isFullContentEnabled(for: article)
    }

    func isCommentsEnabled(for article: Article) -> Bool {
        feeds.first(where: { $0.id == article.feedID })?.fetchCommentsEnabled ?? false
    }

    /// - Parameter force: 为 true 时忽略本地正文缓存，重新从网络抓取（用户再次点「获取全文」）
    /// 已迁出至 ArticleContentCoordinator，AppStore 保留转发接口
    func fetchFullContent(for article: Article, force: Bool = false) async throws -> Article {
        try await articleContentCoordinator.fetchFullContent(for: article, force: force)
    }

    /// 刷新结束后或手动触发：仅在 Wi‑Fi 且设置开启时后台预缓存
    /// 已迁出至 ArticleContentCoordinator，AppStore 保留转发接口
    func scheduleWifiPrefetch(reason: String = "auto") {
        articleContentCoordinator.scheduleWifiPrefetch(reason: reason)
    }

    func cancelWifiPrefetch() {
        articleContentCoordinator.cancelWifiPrefetch()
    }

    func clearOfflineContentCache() { cacheMaintenanceCoordinator.clearOfflineContentCache() }
    func cacheSizeDescription() -> String { cacheMaintenanceCoordinator.cacheSizeDescription() }

    var isClearingCache: Bool {
        get { cacheMaintenanceCoordinator.isClearingCache }
        set { cacheMaintenanceCoordinator.isClearingCache = newValue }
    }
    var cacheClearProgress: Double {
        get { cacheMaintenanceCoordinator.cacheClearProgress }
        set { cacheMaintenanceCoordinator.cacheClearProgress = newValue }
    }
    var cacheClearStatus: String {
        get { cacheMaintenanceCoordinator.cacheClearStatus }
        set { cacheMaintenanceCoordinator.cacheClearStatus = newValue }
    }

    func clearOfflineContentCacheAsync() async {
        await cacheMaintenanceCoordinator.clearOfflineContentCacheAsync()
    }

    func updateReadingProgress(articleID: UUID, progress: Double, position: ReaderPosition? = nil, persist: Bool = true) {
        articleReadingCoordinator.updateReadingProgress(articleID: articleID, progress: progress, position: position, persist: persist)
    }

    func addHighlight(articleID: UUID, text: String, note: String = "") {
        articleReadingCoordinator.addHighlight(articleID: articleID, text: text, note: note)
    }

    func removeHighlight(articleID: UUID, highlightID: UUID) {
        articleReadingCoordinator.removeHighlight(articleID: articleID, highlightID: highlightID)
    }



    func exportOPML() -> String {
        settingsIOCoordinator.exportOPML()
    }



    func writeExportFile(content: String, filename: String) -> URL? {
        settingsIOCoordinator.writeExportFile(content: content, filename: filename)
    }


    @discardableResult
    func importSubscriptions(data: Data) -> SubscriptionImportResult {
        settingsIOCoordinator.importSubscriptions(data: data)
    }


    func makePersistedSettings() -> PersistedAppSettings {
        appPersistenceCoordinator.makePersistedSettings()
    }

    func applyPersistedSettings(_ s: PersistedAppSettings) {
        appPersistenceCoordinator.applyPersistedSettings(s)
    }

    /// 高频路径防抖写入 feeds 元数据快照。
    /// 崩溃窗口约定：
    /// - 已读 / 收藏：UserDefaults 链接集**即时**落盘（不依赖本防抖）
    /// - 正文：OfflineCache HTML 在 evacuate / saveFeeds 时落盘
    /// - feeds.json：合并后的元数据（标题/摘要/标志），杀进程最多丢防抖间隔内的非标志字段
    func scheduleFeedsPersist() {
        appPersistenceCoordinator.scheduleFeedsPersist()
    }

    /// 立即写入待定的 feeds（进入后台 / 完整 save / 刷新结束）
    func flushPendingFeedsPersist() {
        appPersistenceCoordinator.flushPendingFeedsPersist()
    }

    func saveToStorage() {
        appPersistenceCoordinator.saveToStorage()
    }

    func loadFromStorage() {
        appPersistenceCoordinator.loadFromStorage()
    }

    // MARK: - iCloud 同步（已迁出至 ICloudSyncCoordinator，AppStore 保留转发接口）

    /// 启动 iCloud 同步（由 iCloudSyncCoordinator 在 init 中调用）
    func startICloudSync() {
        iCloudSyncCoordinator.start()
    }

    /// 触发 iCloud 推送（转发给协调器）
    func scheduleICloudPush(kind: ICloudSyncCoordinator.PushKind = .catalog) {
        iCloudSyncCoordinator.schedulePush(kind: kind)
    }

    /// 立即推送 iCloud（转发给协调器）
    func pushToICloudNow() {
        iCloudSyncCoordinator.pushNow()
    }

    /// 拉取云端快照（转发给协调器）
    func pullICloudIfNeeded() {
        iCloudSyncCoordinator.pullIfNeeded()
    }

    /// 设置页「立即同步」：强制拉再推（转发给协调器）
    func syncICloudNow() {
        iCloudSyncCoordinator.syncNow()
    }

    /// 加载失败处理（转发给协调器）
    func handleFeedsLoadFailure(_ error: Error) {
        appPersistenceCoordinator.handleFeedsLoadFailure(error)
    }

    /// 云端设置快照（不含密钥）
    func makePersistedSettingsForCloud() -> PersistedAppSettings {
        appPersistenceCoordinator.makePersistedSettingsForCloud()
    }

    // MARK: - AI Chat

    static let defaultChatSystemPrompt = """
你是有帮助的助手。用清晰、简洁的语言回答用户问题。
若用户使用中文，优先用中文回复。
"""

    /// 已配置 API Key 的 Provider（对话页仅允许选用这些）
    var chatCapableProviders: [AIProvider] {
        aiProviders.filter { !loadAIKeys(for: $0.id).isEmpty }
    }

    @discardableResult
    func createChatConversation(providerID: UUID? = nil, model: String? = nil) -> ChatConversation {
        aiChatCoordinator.createChatConversation(providerID: providerID, model: model)
    }

    func deleteChatConversation(_ id: UUID) {
        aiChatCoordinator.deleteChatConversation(id)
    }

    func deleteChatConversations(at offsets: IndexSet) {
        aiChatCoordinator.deleteChatConversations(at: offsets)
    }

    func clearAllChatConversations() {
        aiChatCoordinator.clearAllChatConversations()
    }

    func renameChatConversation(_ id: UUID, to title: String) {
        aiChatCoordinator.renameChatConversation(id, to: title)
    }

    func setChatProvider(conversationID: UUID, providerID: UUID, model: String? = nil) {
        aiChatCoordinator.setChatProvider(conversationID: conversationID, providerID: providerID, model: model)
    }

    func setChatModel(conversationID: UUID, model: String) {
        aiChatCoordinator.setChatModel(conversationID: conversationID, model: model)
    }

    func clearChatMessages(_ conversationID: UUID) {
        aiChatCoordinator.clearChatMessages(conversationID)
    }

    /// 发送用户消息并请求回复；仅可使用已配置 Key 的 Provider
    func sendChatMessage(conversationID: UUID, text: String) async throws {
        try await aiChatCoordinator.sendChatMessage(conversationID: conversationID, text: text)
    }

    func callAIChatWithProviderKeys(
        provider: AIProvider,
        messages: [(role: ChatRole, content: String)],
        maxTokens: Int
    ) async throws -> String {
        try await apiKeyCoordinator.callWithAIKeys(providerID: provider.id) { key in
            let raw = try await callAIChat(
                messages: messages,
                provider: provider,
                apiKey: key,
                maxTokens: maxTokens
            )
            let text = AIResponseSanitizer.stripThinking(raw)
            if text.isEmpty || Self.looksLikeAIErrorResponse(text) {
                throw TranslationError.apiError(text.isEmpty ? "空响应" : text)
            }
            return text
        }
    }

    private func seedSampleData() {}
}
