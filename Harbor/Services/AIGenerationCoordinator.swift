import Foundation

/// AI 生成：故障切换、模型路由、自动分类、Provider 排序
@MainActor
final class AIGenerationCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    struct FeedAutoClassifyOutcome: Sendable {
        var feedID: UUID
        var feedTitle: String
        var assignedGroupName: String?
        var uncertain: Bool
        var confidence: Double?
        var detail: String
    }

    @discardableResult
    func autoClassifyFeed(_ feedID: UUID, apply: Bool = true) async -> FeedAutoClassifyOutcome {
        guard let feed = store.feeds.first(where: { $0.id == feedID }) else {
            return FeedAutoClassifyOutcome(
                feedID: feedID, feedTitle: "", assignedGroupName: nil,
                uncertain: true, confidence: nil, detail: "源不存在"
            )
        }
        let title = feed.title.isEmpty ? "未命名源" : feed.title
        let taxonomy = store.groups.map(\.name).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !taxonomy.isEmpty else {
            return FeedAutoClassifyOutcome(
                feedID: feedID, feedTitle: title, assignedGroupName: nil,
                uncertain: true, confidence: nil, detail: "请先在「管理分组」中创建分类"
            )
        }
        guard !store.aiProviders.isEmpty else {
            return FeedAutoClassifyOutcome(
                feedID: feedID, feedTitle: title, assignedGroupName: nil,
                uncertain: true, confidence: nil, detail: "请先配置 AI 服务商"
            )
        }

        let desc = Self.extractChannelDescription(feedURL: feed.url)
        let recent = feed.articles
            .sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
            .prefix(8)
        var articleLines: [String] = []
        for (i, a) in recent.enumerated() {
            let t = a.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let s = a.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = a.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet: String = {
                if !s.isEmpty { return String(s.prefix(280)) }
                let plain = body
                    .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return String(plain.prefix(280))
            }()
            var line = "\(i + 1). 标题：\(t.isEmpty ? "（无标题）" : t)"
            if !snippet.isEmpty { line += "\n   摘要：\(snippet)" }
            articleLines.append(line)
        }
        let articlesBlock = articleLines.isEmpty ? "（暂无文章，仅根据名称与网址判断）" : articleLines.joined(separator: "\n")
        let taxonomyBlock = taxonomy.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")

        let prompt = """
        根据 RSS 订阅源信息与最近文章，从给定 Taxonomy 中选择合适分类。

        【订阅源名称】
        \(title)

        【订阅源描述】
        \(desc.isEmpty ? "（无）" : desc)

        【订阅源网址】
        \(feed.url)

        【最近文章】
        \(articlesBlock)

        【Taxonomy（只能从中选择，禁止自造）】
        \(taxonomyBlock)

        规则：
        - 只能输出 Taxonomy 中已有的分类名，禁止创建新分类。
        - 反映长期主要内容，不要因单篇偶然主题分类。
        - 优先参考多篇文章的主题分布；名称/描述与文章冲突时以文章为准。
        - 可选 1 个或多个 categories，但勿凑数；无把握时 categories 为空且 uncertain=true。
        - primary_category 为最能代表主内容的一项（须在 categories 中，或与之同名）。
        - confidence 为 0～1；低于 0.60 的不要选入 categories。
        - 不要仅凭域名、站名字面或单篇标题推断。

        只输出一个 JSON 对象，不要 Markdown 代码块或其它说明，格式：
        {"primary_category":"分类名或null","categories":[{"name":"分类名","confidence":0.0}],"uncertain":false,"reason":"一句话依据"}
        """

        do {
            let preferred = store.defaultSummaryProviderID ?? store.defaultTranslationProviderID
            let (raw, _) = try await self.callAIWithFailover(
                preferredID: preferred,
                probeText: title,
                maxTokens: 512,
                buildPrompt: { prompt }
            )
            let parsed = Self.parseFeedClassifyJSON(raw, taxonomy: taxonomy)
            let minConfidence = 0.60
            let primary = parsed.primary
            let conf = parsed.categories.first(where: { $0.name == primary })?.confidence
                ?? parsed.categories.map(\.confidence).max()

            if parsed.uncertain || primary == nil {
                return FeedAutoClassifyOutcome(
                    feedID: feedID, feedTitle: title, assignedGroupName: nil,
                    uncertain: true, confidence: conf,
                    detail: parsed.reason.isEmpty ? "证据不足，未改分组" : parsed.reason
                )
            }
            guard let name = primary,
                  let confValue = conf, confValue >= minConfidence,
                  let group = store.groups.first(where: { $0.name == name }) else {
                return FeedAutoClassifyOutcome(
                    feedID: feedID, feedTitle: title, assignedGroupName: nil,
                    uncertain: true, confidence: conf,
                    detail: parsed.reason.isEmpty ? "未匹配到有效分组" : parsed.reason
                )
            }
            if apply {
                store.moveFeed(feedID, toGroup: group.id)
            }
            return FeedAutoClassifyOutcome(
                feedID: feedID, feedTitle: title, assignedGroupName: name,
                uncertain: false, confidence: confValue,
                detail: parsed.reason.isEmpty ? "已归入「\(name)」" : "已归入「\(name)」· \(parsed.reason)"
            )
        } catch {
            return FeedAutoClassifyOutcome(
                feedID: feedID, feedTitle: title, assignedGroupName: nil,
                uncertain: true, confidence: nil,
                detail: error.localizedDescription
            )
        }
    }

    func autoClassifyUngroupedFeeds() async -> [FeedAutoClassifyOutcome] {
        let targets = store.feeds.filter { $0.groupID == nil }
        var results: [FeedAutoClassifyOutcome] = []
        results.reserveCapacity(targets.count)
        for feed in targets {
            let r = await self.autoClassifyFeed(feed.id, apply: true)
            results.append(r)
            await Task.yield()
        }
        return results
    }

    private struct ParsedClassify {
        var primary: String?
        var categories: [(name: String, confidence: Double)]
        var uncertain: Bool
        var reason: String
    }

    private static func parseFeedClassifyJSON(_ raw: String, taxonomy: [String]) -> ParsedClassify {
        let taxonomySet = Set(taxonomy)
        func matchName(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if taxonomySet.contains(t) { return t }
            return taxonomy.first { $0.caseInsensitiveCompare(t) == .orderedSame }
        }

        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text
                .replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ParsedClassify(primary: nil, categories: [], uncertain: true, reason: "无法解析模型输出")
        }

        var cats: [(name: String, confidence: Double)] = []
        if let arr = obj["categories"] as? [[String: Any]] {
            for item in arr {
                guard let n = item["name"] as? String, let mapped = matchName(n) else { continue }
                let c: Double = {
                    if let d = item["confidence"] as? Double { return d }
                    if let i = item["confidence"] as? Int { return Double(i) }
                    if let s = item["confidence"] as? String, let d = Double(s) { return d }
                    return 0
                }()
                if c >= 0.60 { cats.append((mapped, min(1, max(0, c)))) }
            }
        }
        var primary: String? = nil
        if let p = obj["primary_category"] as? String {
            primary = matchName(p)
        }
        if primary == nil {
            primary = cats.max(by: { $0.confidence < $1.confidence })?.name
        } else if !cats.contains(where: { $0.name == primary }) {
            cats.append((primary!, 0.75))
        }
        let uncertain = (obj["uncertain"] as? Bool) ?? (primary == nil)
        let reason = (obj["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ParsedClassify(primary: primary, categories: cats, uncertain: uncertain, reason: reason)
    }

    private static func extractChannelDescription(feedURL: String) -> String {
        guard let data = OfflineCache.loadFeedXML(url: feedURL),
              let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return "" }
        let patterns = [
            #"<channel[^>]*>[\s\S]*?<description[^>]*>([\s\S]*?)</description>"#,
            #"<feed[^>]*>[\s\S]*?<subtitle[^>]*>([\s\S]*?)</subtitle>"#,
            #"<feed[^>]*>[\s\S]*?<tagline[^>]*>([\s\S]*?)</tagline>"#
        ]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
               let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               m.numberOfRanges >= 2,
               let r = Range(m.range(at: 1), in: raw) {
                var s = String(raw[r])
                s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
                s = s.replacingOccurrences(of: #"&lt;"#, with: "<")
                s = s.replacingOccurrences(of: #"&gt;"#, with: ">")
                s = s.replacingOccurrences(of: #"&amp;"#, with: "&")
                s = s.replacingOccurrences(of: #"&quot;"#, with: "\"")
                s = s.replacingOccurrences(of: #"&#39;"#, with: "'")
                s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return String(s.prefix(500)) }
            }
        }
        return ""
    }

    func resolveAIProvider(preferredID: UUID?, forText text: String) -> AIProvider? {
        let preferred = preferredID.flatMap { id in store.aiProviders.first(where: { $0.id == id }) } ?? store.aiProviders.first
        guard let preferred else { return nil }
        guard store.containsBlacklistedTerm(text),
              let fallbackID = store.aiBlacklistFallbackProviderID,
              fallbackID != preferred.id,
              let fallback = store.aiProviders.first(where: { $0.id == fallbackID }) else {
            return preferred
        }
        return fallback
    }

    func orderedAIProviders(preferredID: UUID?, forText text: String) -> [AIProvider] {
        var ordered: [AIProvider] = []
        var seen = Set<UUID>()
        if let first = self.resolveAIProvider(preferredID: preferredID, forText: text) {
            ordered.append(first)
            seen.insert(first.id)
        }
        for p in store.aiProviders where !seen.contains(p.id) {
            ordered.append(p)
            seen.insert(p.id)
        }
        return ordered
    }

    func resolvedModel(for provider: AIProvider, probeText: String, preferStrong: Bool) -> String? {
        guard store.modelRoutingEnabled, !preferStrong else { return nil }
        let eco = provider.economyModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !eco.isEmpty, eco != provider.model else { return nil }
        let len = HTMLUtils.stripTags(probeText).count
        if len <= max(100, store.modelRoutingShortLimit) { return eco }
        return nil
    }

    func callAIWithFailover(
        preferredID: UUID?,
        probeText: String,
        maxTokens: Int = 500,
        preferStrongModel: Bool = false,
        buildPrompt: () -> String
    ) async throws -> (text: String, provider: AIProvider) {
        let providers = self.orderedAIProviders(preferredID: preferredID, forText: probeText)
        guard !providers.isEmpty else { throw TranslationError.noProvider }
        let prompt = buildPrompt()
        var lastError: Error = TranslationError.noProvider
        var triedAnyKey = false
        for provider in providers {
            let keys = store.loadAIKeys(for: provider.id)
            guard !keys.isEmpty else { continue }
            triedAnyKey = true
            do {
                let model = self.resolvedModel(for: provider, probeText: probeText, preferStrong: preferStrongModel)
                let text = try await store.callAIWithProviderKeys(
                    provider: provider,
                    prompt: prompt,
                    maxTokens: maxTokens,
                    modelOverride: model
                )
                return (text, provider)
            } catch {
                lastError = error
                continue
            }
        }
        if !triedAnyKey { throw TranslationError.apiError("未配置任何可用的 API Key") }
        throw lastError
    }

}
