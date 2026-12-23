import Foundation

/// 原子分块 + 可解释特征打分 + 连续正文区间组装（借鉴 webxtract 思路，仍输出 HTML）。
/// 供 `ArticleContentFetcher.extractByHeuristics` 使用；不依赖 JS / ML 运行时。
enum ContentBlockExtractor {

    // MARK: - Public

    /// 从已去噪 HTML 中提取正文 HTML；失败返回 nil（由调用方回退旧启发式）。
    static func extractBodyHTML(from html: String) -> String? {
        let blocks = partition(html)
        guard blocks.count >= 2 else { return nil }

        let scored = scoreBlocks(blocks)
        guard let run = bestBodyRun(scored) else { return nil }

        let joined = run.map(\.html).joined(separator: "\n")
        let textLen = HTMLUtils.stripTags(joined).count
        // 与旧启发式阈值对齐：过短不采用
        guard textLen >= 120 else { return nil }
        return joined
    }

    // MARK: - Block model

    struct ContentBlock: Sendable {
        let index: Int
        let tag: String
        let html: String
        let text: String
        let openAttrs: String
        /// 在原文中的大致起点（用于排序与位置特征）
        let startOffset: Int
        var rawScore: Double = 0
        var finalScore: Double = 0
        var isChrome: Bool = false
    }

    // MARK: - Chrome / body class tokens（系统化词典）

    /// 导航、侧栏、相关推荐、评论、订阅等 chrome 信号（中英混合）
    private static let chromeTokens: [String] = [
        "nav", "navbar", "navigation", "menu", "menubar", "breadcrumb", "breadcrumbs",
        "footer", "site-footer", "page-footer",
        "sidebar", "side-bar", "aside", "widget",
        "related", "recommend", "recommendation", "recommended", "you-might", "more-from",
        "comment", "comments", "disqus", "reply-box",
        "share", "social", "share-box", "share_pc", "share_box",
        "subscribe", "newsletter", "signup", "sign-up", "cta-",
        "promo", "advert", "adsbygoogle", "ad-slot", "ad__", "sponsor",
        "cookie", "consent", "gdpr", "modal", "popup", "overlay", "lightbox", "toast",
        "pagination", "pager", "hot-list", "hot_list", "trending",
        "text_box", "picture_text", "login", "paywall-modal", "paywall-overlay",
        "membership", "become-member",
    ]

    /// 强正文 class/id 信号
    private static let bodyTokens: [String] = [
        "entry-content", "post-content", "article-content", "article_content",
        "post_content", "single-content", "rich-content", "article-body", "post-body",
        "article__body", "body-content", "paywall-content", "rich-text", "dropcap",
        "content-gated", "content-ungated", "post-content-main",
        "wangeditor", "article__main", "prime__story",
        "js-main-post", "post_detail__content", "post-detail__content",
        "tdb_single_content", "td-post-content", "article-paragraph",
        "article-text", "story-body", "story__body", "entry__content",
        "post__content", "content__body", "main-content", "main__content",
        "article-content", "c-entry-content", "articleBody",
    ]

    // MARK: - Partition

    /// 按文档顺序切成原子块（p / 标题 / li / blockquote / pre / figure / 带正文 class 的 div|section）
    private static func partition(_ html: String) -> [ContentBlock] {
        var candidates: [(start: Int, tag: String, attrs: String, html: String)] = []

        // 1) 语义原子标签（主路径：避免与容器重复拼接）
        let atomicTags = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "pre", "figure"]
        for tag in atomicTags {
            collectBalancedBlocks(html, tag: tag, into: &candidates, requireContentClass: false)
        }
        let atomicCount = candidates.count

        // 2) 原子块过少时，才加入带正文 class 的 div/section 作补充
        if atomicCount < 4 {
            let containerPattern =
                "<(div|section)([^>]*(?:class|id)=[\"'][^\"']*(?:article|post|content|entry|story|body|main|text|rich|detail|dropcap|paywall|gated|ungated)[^\"']*[\"'][^>]*)>"
            if let regex = try? NSRegularExpression(pattern: containerPattern, options: .caseInsensitive) {
                let ns = html as NSString
                for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                    guard match.numberOfRanges >= 3,
                          let tagRange = Range(match.range(at: 1), in: html),
                          let fullOpen = Range(match.range, in: html) else { continue }
                    let tag = String(html[tagRange])
                    let attrs = Range(match.range(at: 2), in: html).map { String(html[$0]) } ?? ""
                    let openLower = attrs.lowercased()
                    if chromeTokens.contains(where: { openLower.contains($0) }) { continue }
                    let start = html.distance(from: html.startIndex, to: fullOpen.lowerBound)
                    if let block = extractFullElement(html, openRange: fullOpen, tag: tag) {
                        candidates.append((start, tag, attrs, block))
                    } else if let inner = extractBalanced(html, openEnd: fullOpen.upperBound, tag: tag) {
                        candidates.append((start, tag, attrs, "<\(tag)\(attrs)>\(inner)</\(tag)>"))
                    }
                }
            }
        }

        // 按起点排序；去掉被已选块完全覆盖的嵌套块（避免 figure 内 p 重复）
        candidates.sort { $0.start < $1.start }
        var filtered: [(start: Int, tag: String, attrs: String, html: String)] = []
        for c in candidates {
            let cText = HTMLUtils.stripTags(c.html)
            guard cText.count >= 20 || c.html.lowercased().contains("<img") else { continue }
            let hint = (c.attrs + " " + c.tag).lowercased()
            if isStrongChrome(hint) { continue }

            let cEnd = c.start + c.html.count
            var covered = false
            for f in filtered {
                let fEnd = f.start + f.html.count
                // 完全落在已选块内部 → 跳过（外层已含 HTML）
                if c.start >= f.start && cEnd <= fEnd {
                    covered = true
                    break
                }
            }
            if covered { continue }
            filtered.append(c)
        }

        // 若容器与内部原子块并存：优先保留原子块序列（去掉几乎等于全文的巨大容器），避免 run 被单块吞掉
        let totalText = HTMLUtils.stripTags(html).count
        filtered = filtered.filter { c in
            if isContainerTag(c.tag) {
                let len = HTMLUtils.stripTags(c.html).count
                // 超大容器（>70% 全文）留给旧启发式；这里只要原子块
                if totalText > 0 && Double(len) / Double(totalText) > 0.7 { return false }
            }
            return true
        }

        var blocks: [ContentBlock] = []
        blocks.reserveCapacity(filtered.count)
        for (i, c) in filtered.enumerated() {
            let text = HTMLUtils.stripTags(c.html).trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append(ContentBlock(
                index: i,
                tag: c.tag.lowercased(),
                html: c.html,
                text: text,
                openAttrs: c.attrs,
                startOffset: c.start
            ))
        }
        return blocks
    }

    private static func collectBalancedBlocks(
        _ html: String,
        tag: String,
        into candidates: inout [(start: Int, tag: String, attrs: String, html: String)],
        requireContentClass: Bool
    ) {
        let openPat = "<\(tag)\\b([^>]*)>"
        guard let regex = try? NSRegularExpression(pattern: openPat, options: .caseInsensitive) else { return }
        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let fullOpen = Range(match.range, in: html) else { continue }
            let attrs = match.numberOfRanges >= 2
                ? (Range(match.range(at: 1), in: html).map { String(html[$0]) } ?? "")
                : ""
            if requireContentClass {
                let low = attrs.lowercased()
                guard bodyTokens.contains(where: { low.contains($0) }) else { continue }
            }
            guard let block = extractFullElement(html, openRange: fullOpen, tag: tag) else { continue }
            let start = html.distance(from: html.startIndex, to: fullOpen.lowerBound)
            candidates.append((start, tag, attrs, block))
        }
    }

    private static func extractFullElement(_ html: String, openRange: Range<String.Index>, tag: String) -> String? {
        guard let inner = extractBalanced(html, openEnd: openRange.upperBound, tag: tag) else { return nil }
        // 闭标签长度：</tag>
        let closePat = "</\(tag)\\s*>"
        let searchStart = html.index(openRange.upperBound, offsetBy: inner.count, limitedBy: html.endIndex) ?? html.endIndex
        let rest = String(html[searchStart...])
        if let closeRange = rest.range(of: closePat, options: [.regularExpression, .caseInsensitive]) {
            let end = html.index(searchStart, offsetBy: rest.distance(from: rest.startIndex, to: closeRange.upperBound))
            return String(html[openRange.lowerBound..<end])
        }
        return String(html[openRange]) + inner
    }

    private static func extractBalanced(_ html: String, openEnd: String.Index, tag: String) -> String? {
        var depth = 1
        let search = String(html[openEnd...])
        let pattern = "<(/?)\(tag)\\b[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = search as NSString
        for m in regex.matches(in: search, range: NSRange(location: 0, length: ns.length)) {
            guard let full = Range(m.range, in: search),
                  let slashRange = Range(m.range(at: 1), in: search) else { continue }
            let token = String(search[full])
            if token.hasSuffix("/>") { continue }
            if !search[slashRange].isEmpty {
                depth -= 1
                if depth == 0 {
                    let innerEnd = search.index(search.startIndex, offsetBy: m.range.location)
                    return String(search[search.startIndex..<innerEnd])
                }
            } else {
                depth += 1
            }
        }
        return nil
    }

    private static func isContainerTag(_ tag: String) -> Bool {
        let t = tag.lowercased()
        return t == "div" || t == "section" || t == "article" || t == "td"
    }

    private static func isStrongChrome(_ hint: String) -> Bool {
        let strong = ["sidebar", "comment", "comments", "related", "recommend", "footer", "nav-", "navbar", "breadcrumb", "newsletter", "subscribe-box"]
        return strong.contains { hint.contains($0) }
    }

    // MARK: - Scoring

    private static func scoreBlocks(_ blocks: [ContentBlock]) -> [ContentBlock] {
        let n = blocks.count
        guard n > 0 else { return [] }

        var scored = blocks
        for i in 0..<n {
            let (raw, chrome) = scoreSingle(scored[i], position: Double(i) / Double(max(n - 1, 1)))
            scored[i].rawScore = raw
            scored[i].isChrome = chrome
            scored[i].finalScore = raw
        }

        // 窗口平滑：邻块与短窗均值（webxtract 式上下文）
        for i in 0..<n {
            if scored[i].isChrome {
                scored[i].finalScore *= 0.15
                continue
            }
            var neighborBoost = 0.0
            var neighborCount = 0
            if i > 0 {
                neighborBoost += scored[i - 1].rawScore
                neighborCount += 1
            }
            if i + 1 < n {
                neighborBoost += scored[i + 1].rawScore
                neighborCount += 1
            }
            let neighborAvg = neighborCount > 0 ? neighborBoost / Double(neighborCount) : scored[i].rawScore

            // 短窗 ±2
            let lo = max(0, i - 2)
            let hi = min(n - 1, i + 2)
            var winSum = 0.0
            for j in lo...hi { winSum += scored[j].rawScore }
            let winAvg = winSum / Double(hi - lo + 1)

            var s = scored[i].rawScore
            // 自身中等但邻域高 → 上调；邻域都是 chrome/低分 → 下调
            if neighborAvg > s * 1.2 && s > 5 { s *= 1.15 }
            if neighborAvg < s * 0.4 && s < 40 { s *= 0.7 }
            s = 0.55 * s + 0.25 * neighborAvg + 0.20 * winAvg
            scored[i].finalScore = s
        }
        return scored
    }

    private static func scoreSingle(_ block: ContentBlock, position: Double) -> (score: Double, isChrome: Bool) {
        let text = block.text
        let len = Double(text.count)
        guard len > 15 || block.html.lowercased().contains("<img") else { return (0, true) }

        let hint = (block.openAttrs + " " + block.tag + " " + block.html.prefix(200)).lowercased()
        let chromeHit = chromeTokens.filter { hint.contains($0) }.count
        let bodyHit = bodyTokens.contains { hint.contains($0) }

        // 强 chrome 且短文本 → 直接标 chrome
        if chromeHit >= 2 && len < 400 { return (1, true) }
        if chromeHit >= 1 && len < 80 && !bodyHit { return (2, true) }

        let pCount = countMatches(#"<p[\s>]"#, in: block.html)
        let punctCount = text.filter { "，。；！？,.!?;:".contains($0) }.count
        let linkTextLen = linkTextLength(block.html)
        let linkDensity = len > 0 ? Double(linkTextLen) / len : 1
        let hasImg = block.html.lowercased().contains("<img")
        let isHeading = ["h1", "h2", "h3", "h4", "h5", "h6"].contains(block.tag)
        let isListItem = block.tag == "li"

        var score = len * 0.012
        score += Double(pCount) * 3.5
        score += Double(punctCount) * 0.35
        if hasImg { score += 12 }
        if isHeading { score += 6 }
        if isListItem { score += 2 }
        if bodyHit { score *= 2.2 }

        if linkDensity > 0.4 { score *= 0.2 }
        else if linkDensity > 0.25 { score *= 0.45 }
        else if linkDensity > 0.15 { score *= 0.75 }

        if chromeHit >= 1 { score *= 0.35 }
        if chromeHit >= 2 { score *= 0.5 }

        // 位置：正文多在中段；极首极尾略降（标题 h 除外）
        if !isHeading {
            if position < 0.08 { score *= 0.75 }
            else if position > 0.92 { score *= 0.65 }
            else if position >= 0.15 && position <= 0.85 { score *= 1.08 }
        }

        if len < 40 && !hasImg { score *= 0.45 }
        if len < 20 && !hasImg { score *= 0.3 }

        let isChrome = chromeHit >= 2 || (chromeHit >= 1 && linkDensity > 0.35 && len < 300)
        return (score, isChrome)
    }

    // MARK: - Assemble continuous runs

    private static func bestBodyRun(_ blocks: [ContentBlock]) -> [ContentBlock]? {
        guard !blocks.isEmpty else { return nil }

        let scores = blocks.map(\.finalScore)
        let sortedPositive = scores.filter { $0 > 0 }.sorted()
        // 自适应阈值：约 40 分位，且不低于硬底
        let percentile: Double
        if sortedPositive.count >= 4 {
            let idx = max(0, sortedPositive.count * 2 / 5)
            percentile = sortedPositive[idx]
        } else {
            percentile = sortedPositive.first ?? 8
        }
        let threshold = max(8.0, min(percentile, 35.0))

        var bestRun: [ContentBlock] = []
        var bestRunScore = 0.0
        var current: [ContentBlock] = []

        func closeRun() {
            guard !current.isEmpty else { return }
            let textLen = current.reduce(0) { $0 + $1.text.count }
            let avg = current.map(\.finalScore).reduce(0, +) / Double(current.count)
            let imgBonus = current.contains { $0.html.lowercased().contains("<img") } ? 20.0 : 0
            // 允许 run 中间夹 1 个低分块时已在扫描中用 gap 处理；此处综合分
            let runScore = avg * log(Double(max(textLen, 2))) + imgBonus + Double(current.count) * 2
            if textLen >= 120 && runScore > bestRunScore {
                bestRunScore = runScore
                bestRun = current
            }
            current = []
        }

        var gap = 0
        for b in blocks {
            let accept = !b.isChrome && b.finalScore >= threshold
            if accept {
                if gap > 0 && gap <= 1 && !current.isEmpty {
                    // 允许跳过单个低分块，不把 chrome 拼进 HTML（不加入 current）
                    gap = 0
                } else if gap > 1 {
                    closeRun()
                    gap = 0
                }
                current.append(b)
            } else {
                if !current.isEmpty {
                    gap += 1
                    if gap > 1 {
                        closeRun()
                        gap = 0
                    }
                }
            }
        }
        closeRun()

        if bestRun.isEmpty {
            // 回退：取最终分最高的连续 3+ 非 chrome 块
            let nonChrome = blocks.filter { !$0.isChrome && $0.finalScore > 5 }
            guard nonChrome.count >= 2 else {
                return blocks.max(by: { $0.finalScore < $1.finalScore }).map { [$0] }
            }
            // 选最长连续 index 段
            var run: [ContentBlock] = [nonChrome[0]]
            var best: [ContentBlock] = run
            for i in 1..<nonChrome.count {
                if nonChrome[i].index == run.last!.index + 1 {
                    run.append(nonChrome[i])
                } else {
                    if run.reduce(0, { $0 + $1.text.count }) > best.reduce(0, { $0 + $1.text.count }) {
                        best = run
                    }
                    run = [nonChrome[i]]
                }
            }
            if run.reduce(0, { $0 + $1.text.count }) > best.reduce(0, { $0 + $1.text.count }) {
                best = run
            }
            return best.reduce(0, { $0 + $1.text.count }) >= 80 ? best : nil
        }
        return bestRun
    }

    // MARK: - Helpers

    private static func countMatches(_ pattern: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return 0 }
        let ns = text as NSString
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func linkTextLength(_ html: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"<a[^>]*>([\s\S]*?)</a>"#, options: .caseInsensitive) else { return 0 }
        let ns = html as NSString
        var total = 0
        for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: html) {
                total += HTMLUtils.stripTags(String(html[r])).count
            }
        }
        return total
    }
}
