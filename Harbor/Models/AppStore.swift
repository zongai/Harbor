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
    private(set) var groupsLoadFailed = false
    var collapsedGroupIDs: Set<UUID> = []
    var isUngroupedCollapsed: Bool = false
    var selectedFeedID: UUID?
    /// 文章已读/收藏等标志变更序号
    var articleFlagsEpoch: UInt64 = 0

    /// 订阅列表 section 快照缓存（仅 token 变化时重建）
    private var _feedSectionsCacheToken: Int = 0
    private var _feedSectionsSnapshot: [(sectionID: String, group: FeedGroup?, feeds: [RSSFeed])] = []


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
        if settings.fullContentURLPrefixes.isEmpty {
            let legacy = settings.fullContentURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                settings.fullContentURLPrefixes = [
                    FullContentURLPrefixEntry(prefix: legacy, mode: .append, isEnabled: true)
                ]
            } else {
                settings.fullContentURLPrefixes = FullContentURLPrefixEntry.builtInDefaults
            }
        }
        // 已有列表：若无解锁 API，插入默认 freedium unlock
        if let unlockDefault = FullContentURLPrefixEntry.builtInDefaults.first(where: { $0.mode == .unlockAPI }),
           !settings.fullContentURLPrefixes.contains(where: {
               $0.mode == .unlockAPI
                   || $0.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                       .localizedCaseInsensitiveContains("freedium/v1/unlock")
           }) {
            settings.fullContentURLPrefixes.insert(unlockDefault, at: 0)
        }
        syncLegacyFullContentURLPrefix()
    }

    func syncLegacyFullContentURLPrefix() {
        if let first = settings.fullContentURLPrefixes.first(where: {
            $0.isEnabled && !$0.prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            settings.fullContentURLPrefix = first.prefix
        } else if let first = settings.fullContentURLPrefixes.first {
            settings.fullContentURLPrefix = first.prefix
        }
    }

    func addFullContentURLPrefix(_ entry: FullContentURLPrefixEntry = FullContentURLPrefixEntry(prefix: "https://")) {
        settings.fullContentURLPrefixes.append(entry)
        syncLegacyFullContentURLPrefix()
        persistSettings()
    }

    func updateFullContentURLPrefix(_ entry: FullContentURLPrefixEntry) {
        guard let i = settings.fullContentURLPrefixes.firstIndex(where: { $0.id == entry.id }) else { return }
        settings.fullContentURLPrefixes[i] = entry
        syncLegacyFullContentURLPrefix()
        persistSettings()
    }

    func removeFullContentURLPrefix(id: UUID) {
        settings.fullContentURLPrefixes.removeAll { $0.id == id }
        syncLegacyFullContentURLPrefix()
        persistSettings()
    }

    func moveFullContentURLPrefix(from source: IndexSet, to destination: Int) {
        settings.fullContentURLPrefixes.move(fromOffsets: source, toOffset: destination)
        syncLegacyFullContentURLPrefix()
        persistSettings()
    }

    func resetFullContentURLPrefixesToDefaults() {
        settings.fullContentURLPrefixes = FullContentURLPrefixEntry.builtInDefaults
        syncLegacyFullContentURLPrefix()
        persistSettings()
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
    private var pendingFeedsPersistTask: Task<Void, Never>?
    private static let feedsPersistDelayNs: UInt64 = 1_200_000_000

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
        feeds.first(where: { $0.id == feedID })?.articles ?? []
    }

    /// 单篇快照（按 feed 定位，避免 allArticles flatMap）
    func articleSnapshot(id: UUID, feedID: UUID) -> Article? {
        guard let i = feeds.firstIndex(where: { $0.id == feedID }),
              let j = feeds[i].articles.firstIndex(where: { $0.id == id }) else { return nil }
        return feeds[i].articles[j]
    }

    /// 仅用 article.id：走辅助索引
    func articleSnapshot(id: UUID) -> Article? {
        guard let feedID = articleIDToFeedID[id] else {
            // 索引未命中时重建一次再试
            articleStateCoordinator.rebuildArticleIndex()
            guard let feedID = articleIDToFeedID[id] else { return nil }
            return articleSnapshot(id: id, feedID: feedID)
        }
        return articleSnapshot(id: id, feedID: feedID)
    }

    private func recomputeUnreadCount(at feedIndex: Int) {
        guard feeds.indices.contains(feedIndex) else { return }
        feeds[feedIndex].unreadCount = feeds[feedIndex].articles.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
    }

    /// 按需从 OfflineCache 按 **规范化 link** 水合正文与译文（阅读/翻译唯一读路径）。
    /// 注意：缓存里可能是 RSS 摘要（evacuate 落盘），**不得**因此把 `hasFullContent` 标为 true，
    /// 否则长摘要会跳过自动全文抓取，只能靠用户手动「重新获取」。
    func hydratedArticle(_ article: Article) -> Article {
        var a = article
        if a.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let html = OfflineCache.loadArticleBody(link: a.link), !html.isEmpty {
            a.content = html
            // 仅恢复正文；hasFullContent 只由成功的 fetchFullContent 写入
        }
        let tc = a.translatedContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if tc.isEmpty, let translated = OfflineCache.loadTranslatedHTML(link: a.link), !translated.isEmpty {
            a.translatedContent = translated
        }
        return a
    }




    func markAsRead(_ article: Article) {
        for i in feeds.indices {
            if let j = feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                if !feeds[i].articles[j].isRead {
                    // 就地改字段 + unreadCount；不整源 feeds[i]= 赋值
                    feeds[i].articles[j].isRead = true
                    feeds[i].unreadCount = max(0, feeds[i].unreadCount - 1)
                    articleFlags.bump(feeds[i].articles[j].id)
                    articleFlagsEpoch &+= 1
                }
                articleStateCoordinator.rememberReadLink(feeds[i].articles[j].link)
            }
        }
        scheduleFeedsPersist()
    }

    func markAsUnread(_ article: Article) {
        for i in feeds.indices {
            if let j = feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                if feeds[i].articles[j].isRead {
                    feeds[i].articles[j].isRead = false
                    feeds[i].unreadCount += 1
                    articleFlags.bump(feeds[i].articles[j].id)
                    articleFlagsEpoch &+= 1
                }
                articleStateCoordinator.forgetReadLink(feeds[i].articles[j].link)
            }
        }
        scheduleFeedsPersist()
    }

    func markAllAsRead(in feedID: UUID) {
        guard let i = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var changed = false
        for j in feeds[i].articles.indices where !feeds[i].articles[j].isRead {
            feeds[i].articles[j].isRead = true
            articleStateCoordinator.rememberReadLink(feeds[i].articles[j].link)
            changed = true
        }
        if changed {
            feeds[i].unreadCount = 0
            articleFlags.bumpAll(feeds[i].articles.map(\.id))
            articleFlagsEpoch &+= 1
            scheduleFeedsPersist()
        }
    }

    func toggleFavorite(_ article: Article) {
        for i in feeds.indices {
            if let j = feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                let willFavorite = !feeds[i].articles[j].isFavorite
                feeds[i].articles[j].isFavorite.toggle()
                if willFavorite {
                    boostInterest(from: feeds[i].articles[j])
                    articleStateCoordinator.rememberFavoriteLink(feeds[i].articles[j].link)
                } else {
                    articleStateCoordinator.forgetFavoriteLink(feeds[i].articles[j].link)
                }
                articleFlags.bump(feeds[i].articles[j].id)
                articleFlagsEpoch &+= 1
            }
        }
        scheduleFeedsPersist()
    }

    func persistSettings() {
        SettingsRepository.save(makePersistedSettings())
        scheduleICloudPush(kind: .settings)
    }

    func updateArticle(_ article: Article) {
        var article = article
        article = cacheMaintenanceCoordinator.metadataOnly(article)
        // 优先索引定位
        let feedID = articleIDToFeedID[article.id] ?? article.feedID
        if let i = feeds.firstIndex(where: { $0.id == feedID }),
           let j = feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
            let wasRead = feeds[i].articles[j].isRead
            feeds[i].articles[j] = article
            if wasRead != article.isRead {
                feeds[i].unreadCount += article.isRead ? -1 : 1
                feeds[i].unreadCount = max(0, feeds[i].unreadCount)
            }
            articleStateCoordinator.indexArticle(article.id, feedID: feeds[i].id)
            articleFlags.bump(article.id)
        } else {
            for i in feeds.indices {
                if let j = feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
                    let wasRead = feeds[i].articles[j].isRead
                    feeds[i].articles[j] = article
                    if wasRead != article.isRead {
                        feeds[i].unreadCount += article.isRead ? -1 : 1
                        feeds[i].unreadCount = max(0, feeds[i].unreadCount)
                    }
                    articleStateCoordinator.indexArticle(article.id, feedID: feeds[i].id)
                    articleFlags.bump(article.id)
                    break
                }
            }
        }
        saveToStorage()
    }

    func indexArticle(_ articleID: UUID, feedID: UUID) {
        articleStateCoordinator.indexArticle(articleID, feedID: feedID)
    }

    /// - Parameter persist: 批量翻译时可传 false，结束后再统一 saveToStorage，避免每批写盘
    func applyListTranslations(
        _ updates: [(id: UUID, title: String?, summary: String?)],
        persist: Bool = true
    ) {
        guard !updates.isEmpty else { return }
        var byID: [UUID: (title: String?, summary: String?)] = [:]
        byID.reserveCapacity(updates.count)
        for u in updates {
            var merged = byID[u.id] ?? (nil, nil)
            if let t = u.title { merged.title = t }
            if let s = u.summary { merged.summary = s }
            byID[u.id] = merged
        }
        var remaining = byID.count
        var changed = false
        for i in feeds.indices {
            guard remaining > 0 else { break }
            for j in feeds[i].articles.indices {
                guard let patch = byID[feeds[i].articles[j].id] else { continue }
                if let t = patch.title { feeds[i].articles[j].translatedTitle = t; changed = true }
                if let s = patch.summary { feeds[i].articles[j].translatedSummary = s; changed = true }
                remaining -= 1
                if remaining == 0 { break }
            }
        }
        if changed, persist { saveToStorage() }
    }

    func addFeed(_ feed: RSSFeed) {
        var f = feed
        f.sortOrder = (feeds.map(\.sortOrder).max() ?? -1) + 1
        feeds.append(f)
        let key = Self.canonicalLink(f.url)
        if !key.isEmpty {
            SyncMetaStore.recordFeedUpsert(canonicalURL: key)
        }
        saveToStorage()
    }
    func deleteFeed(at offsets: IndexSet) {
        let allowDelete = !(iCloudSyncCoordinator?.feedsLoadFailed ?? false)
        let removed = offsets.compactMap { feeds.indices.contains($0) ? feeds[$0] : nil }
        for f in removed {
            let key = Self.canonicalLink(f.url)
            if !key.isEmpty {
                SyncMetaStore.recordFeedDeletion(canonicalURL: key, allowed: allowDelete)
            }
        }
        feeds.remove(atOffsets: offsets)
        saveToStorage()
    }

    func deleteAllFeeds() {
        let allowDelete = !(iCloudSyncCoordinator?.feedsLoadFailed ?? false)
        for f in feeds {
            let key = Self.canonicalLink(f.url)
            if !key.isEmpty {
                SyncMetaStore.recordFeedDeletion(canonicalURL: key, allowed: allowDelete)
            }
        }
        feeds = []
        saveToStorage()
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
        let token = feedSectionsCacheToken()
        if token == _feedSectionsCacheToken {
            return _feedSectionsSnapshot
        }
        let built: [(sectionID: String, group: FeedGroup?, feeds: [RSSFeed])] = feedsByGroup.compactMap { section in
            let items = showReadArticles
                ? section.feeds
                : section.feeds.filter { $0.unreadCount > 0 }
            guard !items.isEmpty else { return nil }
            let sid = section.group?.id.uuidString ?? "__ungrouped__"
            return (sid, section.group, items)
        }
        _feedSectionsCacheToken = token
        _feedSectionsSnapshot = built
        return built
    }

    private func feedSectionsCacheToken() -> Int {
        var hasher = Hasher()
        hasher.combine(articleFlagsEpoch)
        hasher.combine(showReadArticles)
        hasher.combine(feedSortMode.rawValue)
        hasher.combine(groups.count)
        for g in groups {
            hasher.combine(g.id)
            hasher.combine(g.sortOrder)
            hasher.combine(g.name)
        }
        hasher.combine(feeds.count)
        for f in feeds {
            hasher.combine(f.id)
            hasher.combine(f.groupID)
            hasher.combine(f.unreadCount)
            hasher.combine(f.title)
            hasher.combine(f.sortOrder)
            hasher.combine(f.lastFetched?.timeIntervalSince1970 ?? 0)
            hasher.combine(f.lastRefreshError)
            hasher.combine(f.faviconURL)
        }
        return hasher.finalize()
    }

    /// 按当前 `feedSortMode` 对源列表排序
    func sortedFeeds(_ list: [RSSFeed]) -> [RSSFeed] {
        switch feedSortMode {
        case .unreadThenTitle:
            return list.sorted {
                if $0.unreadCount != $1.unreadCount { return $0.unreadCount > $1.unreadCount }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .title:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .lastFetched:
            return list.sorted {
                let a = $0.lastFetched ?? .distantPast
                let b = $1.lastFetched ?? .distantPast
                if a != b { return a > b }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .manual:
            return list.sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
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


    private func persistCollapsedGroups() {
        FeedRepository.saveCollapsedState(groupIDs: collapsedGroupIDs, isUngroupedCollapsed: isUngroupedCollapsed)
    }

    private func loadCollapsedGroups() {
        collapsedGroupIDs = FeedRepository.loadCollapsedGroupIDs()
        isUngroupedCollapsed = FeedRepository.loadIsUngroupedCollapsed()
    }

    func purgeOldReadArticles() {
        let days = max(0, readRetentionDays)
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-TimeInterval(days) * 24 * 3600)
        var changed = false
        for i in feeds.indices {
            let before = feeds[i].articles.count
            feeds[i].articles.removeAll { article in
                guard article.isRead else { return false }
                if article.isFavorite { return false }
                if let date = article.publishedDate { return date < cutoff }
                return true
            }
            if feeds[i].articles.count != before {
                feeds[i].unreadCount = feeds[i].articles.filter { !$0.isRead }.count
                changed = true
            }
        }
        if changed { saveToStorage() }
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
        let haystack = text.lowercased()
        for raw in aiBlacklistTerms {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            if haystack.contains(term.lowercased()) { return true }
        }
        return false
    }

    func matchesArticleBlacklist(_ article: Article) -> Bool {
        !(articleBlacklistMatchedTerms(article).isEmpty)
    }

    func articleBlacklistMatchedTerms(_ article: Article) -> [String] {
        guard !articleBlacklistTerms.isEmpty else { return [] }
        let haystack = (article.title + "\n" + article.summary).lowercased()
        var hits: [String] = []
        for raw in articleBlacklistTerms {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            if haystack.contains(term.lowercased()) { hits.append(term) }
        }
        return hits
    }

    func articleBlacklistReason(for article: Article) -> String? {
        let hits = articleBlacklistMatchedTerms(article)
        guard !hits.isEmpty else { return nil }
        // 用「」标出关键词，避免 $ 等符号被当成装饰
        let quoted = hits.prefix(4).map { "「\($0)」" }.joined(separator: "、")
        var s = "黑名单命中" + quoted
        if article.isRead {
            s += " · 已自动标已读"
        }
        return s
    }

    /// 将命中文章黑名单的条目标为已读
    /// 将命中文章黑名单的条目标为已读（不写 readArticleLinks 以外的额外逻辑）
    @discardableResult
    func applyArticleBlacklist(in feedID: UUID? = nil) -> Int {
        var marked = 0
        let indices: [Int]
        if let feedID, let idx = feeds.firstIndex(where: { $0.id == feedID }) {
            indices = [idx]
        } else {
            indices = Array(feeds.indices)
        }
        for i in indices {
            var feed = feeds[i]
            var changed = false
            for j in feed.articles.indices {
                guard !feed.articles[j].isRead else { continue }
                guard matchesArticleBlacklist(feed.articles[j]) else { continue }
                feed.articles[j].isRead = true
                let key = Self.canonicalLink(feed.articles[j].link)
                if !key.isEmpty { readArticleLinks.insert(key) }
                marked += 1
                changed = true
            }
            if changed {
                feed.unreadCount = feed.articles.filter { !$0.isRead }.count
                feeds[i] = feed
            }
        }
        if marked > 0 {
            articleStateCoordinator.persistReadLinks()
            saveToStorage()
        }
        return marked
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


    private func loadMultiKeys(multiKey: String, legacyKey: String) -> [String] {
        if let raw = Keychain.load(key: multiKey), !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let arr = try? JSONDecoder().decode([String].self, from: data) {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let legacy = (Keychain.load(key: legacyKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return legacy.isEmpty ? [] : [legacy]
    }

    private func saveMultiKeys(_ keys: [String], multiKey: String, legacyKey: String) {
        var seen = Set<String>()
        let cleaned = keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
        if cleaned.isEmpty {
            Keychain.delete(key: multiKey)
            Keychain.delete(key: legacyKey)
            return
        }
        guard let data = try? JSONEncoder().encode(cleaned),
              let raw = String(data: data, encoding: .utf8) else {
            Keychain.save(key: legacyKey, value: cleaned.joined(separator: "\n"))
            return
        }
        Keychain.save(key: multiKey, value: raw)
        Keychain.save(key: legacyKey, value: cleaned[0])
        if loadMultiKeys(multiKey: multiKey, legacyKey: legacyKey) != cleaned {
            Keychain.delete(key: multiKey)
            Keychain.delete(key: legacyKey)
            Keychain.save(key: multiKey, value: raw)
            Keychain.save(key: legacyKey, value: cleaned[0])
        }
    }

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
        var byID = Dictionary(uniqueKeysWithValues: summaryPromptPresets.map { ($0.id, $0) })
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
        // 内置在前，自定义在后
        let builtIDs = SummaryPromptPreset.builtInDefaults.map(\.id)
        var ordered: [SummaryPromptPreset] = []
        for id in builtIDs {
            if let p = byID[id] { ordered.append(p) }
        }
        for p in summaryPromptPresets where !builtIDs.contains(p.id) {
            ordered.append(p)
        }
        summaryPromptPresets = ordered
        if !summaryPromptPresets.contains(where: { $0.id == globalSummaryPresetID }) {
            globalSummaryPresetID = SummaryPromptPreset.standardID
        }
    }

    func preset(forID id: String) -> SummaryPromptPreset? {
        if id == SummaryPromptPreset.globalID { return nil }
        return summaryPromptPresets.first(where: { $0.id == id })
    }

    func displayName(forPresetID id: String) -> String {
        if id == SummaryPromptPreset.globalID { return SummaryPromptPreset.globalName }
        return preset(forID: id)?.name ?? id
    }

    /// 解析摘要 Prompt：分组预设 → 全局默认 → 自定义/标准模板
    func resolvedSummaryPrompt(for article: Article) -> String {
        ensureSummaryPromptPresets()
        var presetID = SummaryPromptPreset.globalID
        if let feed = feeds.first(where: { $0.id == article.feedID }),
           let gid = feed.groupID,
           let group = groups.first(where: { $0.id == gid }) {
            presetID = group.summaryPromptPresetID
        }
        if presetID.isEmpty || presetID == SummaryPromptPreset.globalID {
            presetID = globalSummaryPresetID
        }
        if let preset = preset(forID: presetID) {
            let t = preset.template.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        // 标准预设且用户改过全局 summaryPrompt 时回退
        let custom = summaryPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return SummaryPromptPreset.builtInDefaults.first(where: { $0.id == SummaryPromptPreset.standardID })?.template
            ?? AppStore.defaultSummaryPrompt
    }

    func setGroupSummaryPreset(_ groupID: UUID, presetID: String) {
        guard let idx = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[idx].summaryPromptPresetID = presetID.isEmpty ? SummaryPromptPreset.globalID : presetID
        if !groupsLoadFailed { FeedRepository.saveGroups(groups) }
        saveToStorage()
    }

    func upsertSummaryPreset(_ preset: SummaryPromptPreset) {
        ensureSummaryPromptPresets()
        if let idx = summaryPromptPresets.firstIndex(where: { $0.id == preset.id }) {
            summaryPromptPresets[idx] = preset
        } else {
            summaryPromptPresets.append(preset)
        }
        persistSettings()
    }

    func deleteSummaryPreset(id: String) {
        ensureSummaryPromptPresets()
        guard let p = summaryPromptPresets.first(where: { $0.id == id }), !p.isBuiltIn else { return }
        summaryPromptPresets.removeAll { $0.id == id }
        if globalSummaryPresetID == id {
            globalSummaryPresetID = SummaryPromptPreset.standardID
        }
        for i in feeds.indices where feeds[i].summaryPromptPresetID == id {
            feeds[i].summaryPromptPresetID = SummaryPromptPreset.globalID
        }
        for i in groups.indices where groups[i].summaryPromptPresetID == id {
            groups[i].summaryPromptPresetID = SummaryPromptPreset.globalID
        }
        if !groupsLoadFailed { FeedRepository.saveGroups(groups) }
        persistSettings()
        saveToStorage()
    }

    func resetSummaryPresetToDefault(id: String) {
        guard let built = SummaryPromptPreset.builtInDefaults.first(where: { $0.id == id }) else { return }
        upsertSummaryPreset(built)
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
        guard let idx = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = feeds[idx]
        feed.summaryPromptPresetID = presetID
        feeds[idx] = feed
        saveToStorage()
    }

    func renameFeed(_ feedID: UUID, to name: String) {
        feedOrganizationCoordinator.renameFeed(feedID, to: name)
    }


    func setFeedFetchFullContent(_ feedID: UUID, enabled: Bool) {
        guard let idx = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = feeds[idx]
        feed.fetchFullContentEnabled = enabled
        feeds[idx] = feed
        saveToStorage()
    }

    func setFeedFetchComments(_ feedID: UUID, enabled: Bool) {
        guard let idx = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = feeds[idx]
        feed.fetchCommentsEnabled = enabled
        feeds[idx] = feed
        saveToStorage()
    }

    func setFeedAutoTranslate(_ feedID: UUID, enabled: Bool) {
        guard let idx = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = feeds[idx]
        feed.autoTranslateEnabled = enabled
        feeds[idx] = feed
        saveToStorage()
    }

    func setFeedUseFullContentURLPrefix(_ feedID: UUID, enabled: Bool) {
        guard let idx = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = feeds[idx]
        feed.useFullContentURLPrefix = enabled
        feeds[idx] = feed
        saveToStorage()
    }

    /// 根据全局开关、源开关与前缀，生成实际抓取 URL；缓存仍用原始 article.link
    /// 兼容旧调用：返回同步可解析的第一个直接 URL（解锁 API 需异步 resolve）
    func fullContentFetchURL(for article: Article) -> String {
        let original = article.link.trimmingCharacters(in: .whitespacesAndNewlines)
        for c in fullContentFetchCandidates(for: article) {
            if case .direct(let u) = c { return u }
        }
        return original
    }

    /// 全文抓取候选 URL（仅直接拼接/编码；不含需 POST 的解锁项）
    func fullContentFetchURLs(for article: Article) -> [String] {
        fullContentFetchCandidates(for: article).compactMap {
            if case .direct(let u) = $0 { return u }
            return nil
        }
    }

    /// 全文抓取候选（含解锁 API）；启用前缀时按列表顺序，失败可依次尝试
    func fullContentFetchCandidates(for article: Article) -> [FullContentFetchCandidate] {
        let original = article.link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return [] }
        guard fullContentURLPrefixEnabled else { return [.direct(url: original)] }
        guard let feed = feeds.first(where: { $0.id == article.feedID }),
              feed.useFullContentURLPrefix else { return [.direct(url: original)] }

        ensureFullContentURLPrefixesSeeded()
        var out: [FullContentFetchCandidate] = []
        var seen = Set<String>()
        for entry in fullContentURLPrefixes where entry.isEnabled {
            let p = entry.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { continue }
            switch entry.mode {
            case .unlockAPI:
                let key = "unlock:" + p + "|" + original
                if seen.insert(key).inserted {
                    out.append(.unlockAPI(endpoint: p, articleURL: original))
                }
            case .append, .encode:
                let built = entry.apply(to: original)
                if seen.insert(built).inserted {
                    out.append(.direct(url: built))
                }
            }
        }
        return out.isEmpty ? [.direct(url: original)] : out
    }

    func markFaviconFetchDone(_ feedID: UUID) {
        guard let idx = feeds.firstIndex(where: { $0.id == feedID }) else { return }
        guard !feeds[idx].faviconFetchDone else { return }
        var feed = feeds[idx]
        feed.faviconFetchDone = true
        feeds[idx] = feed
        saveToStorage()
    }

    func isFullContentEnabled(for article: Article) -> Bool {
        feeds.first(where: { $0.id == article.feedID })?.fetchFullContentEnabled ?? true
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
        let p = min(1, max(0, progress))
        for i in feeds.indices {
            if let j = feeds[i].articles.firstIndex(where: { $0.id == articleID }) {
                let old = feeds[i].articles[j].readingProgress
                // 允许向回读更新；末尾强制 100%
                let finalP = p >= 0.98 ? 1.0 : p
                if abs(old - finalP) < 0.02, position == nil, finalP < 1.0 { return }
                feeds[i].articles[j].readingProgress = finalP
                if let position {
                    feeds[i].articles[j].readerPosition = position
                } else {
                    // 由进度近似段落锚点，供恢复滚动
                    feeds[i].articles[j].readerPosition = ReaderPosition(
                        paragraphIndex: max(0, Int(finalP * 100)),
                        offsetInParagraph: finalP
                    )
                }
                if persist { saveToStorage() }
                return
            }
        }
    }

    func addHighlight(articleID: UUID, text: String, note: String = "") {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        for i in feeds.indices {
            if let j = feeds[i].articles.firstIndex(where: { $0.id == articleID }) {
                var list = feeds[i].articles[j].highlights
                if list.contains(where: { $0.text == t }) { return }
                list.insert(TextHighlight(text: t, note: note), at: 0)
                if list.count > 50 { list = Array(list.prefix(50)) }
                feeds[i].articles[j].highlights = list
                saveToStorage()
                return
            }
        }
    }

    func removeHighlight(articleID: UUID, highlightID: UUID) {
        for i in feeds.indices {
            if let j = feeds[i].articles.firstIndex(where: { $0.id == articleID }) {
                feeds[i].articles[j].highlights.removeAll { $0.id == highlightID }
                saveToStorage()
                return
            }
        }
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
        PersistedAppSettings(
            fontSize: fontSize,
            listTitleFontSize: listTitleFontSize,
            listSummaryFontSize: listSummaryFontSize,
            readerTitleFontSize: readerTitleFontSize,
            aiSummaryFontSize: aiSummaryFontSize,
            feedTitleFontSize: feedTitleFontSize,
            groupTitleFontSize: groupTitleFontSize,
            titleDisplayMode: titleDisplayMode,
            defaultTranslationEngine: defaultTranslationEngine,
            translationEngineChain: translationEngineChain,
            showReadArticles: showReadArticles,
            showUnreadCount: showUnreadCount,
            translationPrompt: translationPrompt,
            translationRefinementPrompt: translationRefinementPrompt,
            summaryPrompt: summaryPrompt,
            explainPrompt: explainPrompt,
            readRetentionDays: readRetentionDays,
                        fullContentCacheDays: fullContentCacheDays,
            wifiPrefetchFullContent: wifiPrefetchFullContent,
            wifiPrefetchMaxArticles: wifiPrefetchMaxArticles,
            wifiPrefetchUnreadOnly: wifiPrefetchUnreadOnly,
            fullContentURLPrefixEnabled: fullContentURLPrefixEnabled,
            fullContentURLPrefix: fullContentURLPrefix,
            fullContentURLPrefixes: fullContentURLPrefixes,
            googlebotFullContentFallbackEnabled: googlebotFullContentFallbackEnabled,
            globalSummaryPresetID: globalSummaryPresetID,
            summaryPromptPresets: summaryPromptPresets,
            smartInterestFilterEnabled: smartInterestFilterEnabled,
            autoMarkLowInterestRead: autoMarkLowInterestRead,
            lowInterestThreshold: lowInterestThreshold,
            sortByInterestScore: sortByInterestScore,
            modelRoutingEnabled: modelRoutingEnabled,
            modelRoutingShortLimit: modelRoutingShortLimit,
            interestWeights: interestWeights,
            ttsVoice: ttsVoice,
            ttsRate: ttsRate,
            colorThemeRaw: colorTheme.rawValue,
            appearanceModeRaw: appearanceMode.rawValue,
            appFontFamilyRaw: appFontFamily.rawValue,
            feedSortModeRaw: feedSortMode.rawValue,
            targetLanguage: targetLanguage,
            translationConcurrency: translationConcurrency,
            verifyTranslationLanguage: verifyTranslationLanguage,
            microsoftTranslateRegion: microsoftTranslateRegion,
            lingvaCustomBase: lingvaCustomBase,
            aiOutputLanguage: aiOutputLanguage,
            aiProviders: aiProviders,
            defaultSummaryProviderID: defaultSummaryProviderID,
            defaultTranslationProviderID: defaultTranslationProviderID,
            defaultExplainProviderID: defaultExplainProviderID,
            aiBlacklistTerms: aiBlacklistTerms,
            articleBlacklistTerms: articleBlacklistTerms,
            aiBlacklistFallbackProviderID: aiBlacklistFallbackProviderID,
            defaultChatProviderID: defaultChatProviderID,
            bookDefaultReadingMode: settings.bookDefaultReadingMode,
            bookTTSRate: settings.bookTTSRate,
            bookAutoLanguageVoice: settings.bookAutoLanguageVoice,
            bookLayoutMode: settings.bookLayoutMode,
            readerLineHeight: settings.readerLineHeight,
            readerParagraphSpacing: settings.readerParagraphSpacing,
            readerFirstLineIndentEm: settings.readerFirstLineIndentEm,
            iCloudSyncEnabled: ICloudSyncService.isEnabled
        )
    }

    func applyPersistedSettings(_ s: PersistedAppSettings) {
        fontSize = s.fontSize
        listTitleFontSize = s.listTitleFontSize
        listSummaryFontSize = s.listSummaryFontSize
        readerTitleFontSize = s.readerTitleFontSize
        aiSummaryFontSize = s.aiSummaryFontSize
        feedTitleFontSize = s.feedTitleFontSize
        groupTitleFontSize = s.groupTitleFontSize
        titleDisplayMode = s.titleDisplayMode
        defaultTranslationEngine = s.defaultTranslationEngine
        translationEngineChain = s.translationEngineChain
        showReadArticles = s.showReadArticles
        showUnreadCount = s.showUnreadCount
        translationPrompt = s.translationPrompt
        translationRefinementPrompt = s.translationRefinementPrompt
        summaryPrompt = s.summaryPrompt
        explainPrompt = s.explainPrompt
        Self.migrateLegacyDefaultPrompts(
            translation: &translationPrompt,
            summary: &summaryPrompt,
            explain: &explainPrompt
        )
        readRetentionDays = s.readRetentionDays
        fullContentCacheDays = s.fullContentCacheDays
        wifiPrefetchFullContent = s.wifiPrefetchFullContent
        wifiPrefetchMaxArticles = min(100, max(5, s.wifiPrefetchMaxArticles))
        wifiPrefetchUnreadOnly = s.wifiPrefetchUnreadOnly
        fullContentURLPrefixEnabled = s.fullContentURLPrefixEnabled
        fullContentURLPrefix = s.fullContentURLPrefix
        fullContentURLPrefixes = s.fullContentURLPrefixes
        if fullContentURLPrefixEnabled {
            ensureFullContentURLPrefixesSeeded()
        }
        googlebotFullContentFallbackEnabled = s.googlebotFullContentFallbackEnabled
        globalSummaryPresetID = s.globalSummaryPresetID
        summaryPromptPresets = s.summaryPromptPresets
        ensureSummaryPromptPresets()
        if !summaryPromptPresets.contains(where: { $0.id == globalSummaryPresetID }) {
            globalSummaryPresetID = SummaryPromptPreset.standardID
        }
        smartInterestFilterEnabled = s.smartInterestFilterEnabled
        autoMarkLowInterestRead = s.autoMarkLowInterestRead
        lowInterestThreshold = s.lowInterestThreshold
        sortByInterestScore = s.sortByInterestScore
        modelRoutingEnabled = s.modelRoutingEnabled
        modelRoutingShortLimit = s.modelRoutingShortLimit
        interestWeights = s.interestWeights
        ttsVoice = s.ttsVoice
        ttsRate = s.ttsRate
        settings.bookDefaultReadingMode = s.bookDefaultReadingMode
        settings.bookTTSRate = s.bookTTSRate
        settings.bookAutoLanguageVoice = s.bookAutoLanguageVoice
        settings.bookLayoutMode = s.bookLayoutMode
        settings.readerLineHeight = min(2.5, max(1.15, s.readerLineHeight))
        settings.readerParagraphSpacing = min(1.8, max(0.15, s.readerParagraphSpacing))
        settings.readerFirstLineIndentEm = min(3.0, max(0, s.readerFirstLineIndentEm))
        ICloudSyncService.isEnabled = s.iCloudSyncEnabled
        if let theme = ReadingTheme(rawValue: s.colorThemeRaw) {
            colorTheme = theme
        } else {
            switch s.colorThemeRaw {
            case "azure": colorTheme = .classicLight
            case "sepia": colorTheme = .sepiaPaper
            case "midnight": colorTheme = .midnightBlue
            case "forest": colorTheme = .forestSage
            case "graphite": colorTheme = .nightDark
            default: break
            }
        }
        if let mode = AppearanceMode(rawValue: s.appearanceModeRaw) {
            appearanceMode = mode
        }
        if let font = AppFontFamily(rawValue: s.appFontFamilyRaw) {
            appFontFamily = font
        }
        if let sort = FeedSortMode(rawValue: s.feedSortModeRaw) {
            feedSortMode = sort
        }
        targetLanguage = s.targetLanguage
        translationConcurrency = s.translationConcurrency
        verifyTranslationLanguage = s.verifyTranslationLanguage
        microsoftTranslateRegion = s.microsoftTranslateRegion
        lingvaCustomBase = s.lingvaCustomBase
        aiOutputLanguage = s.aiOutputLanguage
        aiProviders = s.aiProviders
        defaultSummaryProviderID = s.defaultSummaryProviderID
        defaultTranslationProviderID = s.defaultTranslationProviderID
        defaultExplainProviderID = s.defaultExplainProviderID
        aiBlacklistTerms = s.aiBlacklistTerms
        articleBlacklistTerms = s.articleBlacklistTerms
        aiBlacklistFallbackProviderID = s.aiBlacklistFallbackProviderID
        defaultChatProviderID = s.defaultChatProviderID
    }

    /// 高频路径防抖写入 feeds 元数据快照。
    /// 崩溃窗口约定：
    /// - 已读 / 收藏：UserDefaults 链接集**即时**落盘（不依赖本防抖）
    /// - 正文：OfflineCache HTML 在 evacuate / saveFeeds 时落盘
    /// - feeds.json：合并后的元数据（标题/摘要/标志），杀进程最多丢防抖间隔内的非标志字段
    func scheduleFeedsPersist() {
        // 加载失败时禁止写 feeds，防止覆盖原损坏文件
        guard !feedsLoadFailed else { return }
        pendingFeedsPersistTask?.cancel()
        pendingFeedsPersistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.feedsPersistDelayNs)
            guard !Task.isCancelled else { return }
            pendingFeedsPersistTask = nil
            cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
            // 持久化串行化：确保旧快照不覆盖新数据
            PersistenceQueue.shared.sync {
                FeedRepository.saveFeeds(feeds)
            }
            articleStateCoordinator.persistReadLinks()
            articleStateCoordinator.persistFavoriteLinks()
            // 已读/收藏路径：长防抖推 iCloud，避免每次点已读都全量推
            scheduleICloudPush(kind: .readState)
        }
    }

    /// 立即写入待定的 feeds（进入后台 / 完整 save / 刷新结束）
    func flushPendingFeedsPersist() {
        // 加载失败时禁止写 feeds，防止覆盖原损坏文件
        guard !feedsLoadFailed else { return }
        pendingFeedsPersistTask?.cancel()
        pendingFeedsPersistTask = nil
        cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
        // 持久化串行化
        PersistenceQueue.shared.sync {
            FeedRepository.saveFeeds(feeds)
        }
        articleStateCoordinator.persistReadLinks()
        articleStateCoordinator.persistFavoriteLinks()
    }

    func saveToStorage() {
        // 合并未刷盘的已读/收藏变更，避免被后续逻辑覆盖为旧快照
        pendingFeedsPersistTask?.cancel()
        pendingFeedsPersistTask = nil
        cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
        // 加载失败时禁止写 feeds
        guard !feedsLoadFailed else { return }
        // 持久化串行化：保证 feeds 写入顺序
        PersistenceQueue.shared.sync {
            FeedRepository.saveFeeds(feeds)
        }
        if !groupsLoadFailed { FeedRepository.saveGroups(groups) }
        persistCollapsedGroups()
        articleStateCoordinator.persistReadLinks()
        articleStateCoordinator.persistFavoriteLinks()
        SettingsRepository.save(makePersistedSettings())
        aiChatCoordinator.persist()
        scheduleICloudPush(kind: .catalog)
    }

    func loadFromStorage() {
        switch OfflineCache.loadFeeds() {
        case .notExists:
            feeds = []  // 全新安装，无 feeds.json，保持空
        case .success(let loadedFeeds):
            feeds = loadedFeeds
        case .failure(let error):
            // 加载失败：备份原文件，本次会话禁止写 feeds，禁止 iCloud 推送与合并
            handleFeedsLoadFailure(error)
            feeds = []  // 不覆盖原文件，内存中置空以避免崩溃
        }
        switch FeedRepository.loadGroups() {
        case .notExists:
            groups = []
        case .success(let g):
            groups = g
        case .failure(let error, let raw):
            // 备份原始 bytes，禁止本会话 saveGroups 覆盖
            groupsLoadFailed = true
            let backupDir = AppStorageEnvironment.fileRoot
            let backup = backupDir.appendingPathComponent("groups_failed_\(Int(Date().timeIntervalSince1970)).json")
            try? raw.write(to: backup, options: [.atomic])
            let path = backup.lastPathComponent
            let base = loadFailureMessage.map { $0 + "\n" } ?? ""
            loadFailureMessage = base + "分组数据加载失败，已备份 \(path)：\(error.localizedDescription)"
            groups = []
        }
        loadCollapsedGroups()
        articleStateCoordinator.loadReadLinks()
        articleStateCoordinator.loadFavoriteLinks()
        articleStateCoordinator.applyFlagLinksToFeeds()
        articleStateCoordinator.rebuildArticleIndex()
        applyPersistedSettings(SettingsRepository.load())
        aiChatCoordinator.loadFromStorage()
        // 启动后剥离已落盘的大正文，降低常驻内存；并纠正无缓存的误标全文
        cacheMaintenanceCoordinator.evacuateAllHeavyBodiesInMemory()
        cacheMaintenanceCoordinator.recoverOrphanFullContentFlags()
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
        iCloudSyncCoordinator.handleFeedsLoadFailure(error)
    }

    /// 云端设置快照（不含密钥）
    func makePersistedSettingsForCloud() -> PersistedAppSettings {
        makePersistedSettings()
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
