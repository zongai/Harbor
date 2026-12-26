import Foundation

/// 从文章原文页抓取完整正文（启发式 Readability 风格提取）
/// 参考常见 RSS 阅读器：拉取 HTML → 去噪 → 候选区块打分 → 输出干净 HTML
enum ArticleContentFetcher {

    struct Result: Sendable {
        let title: String?
        let contentHTML: String
        let textLength: Int
    }

    private static let fullContentDeduper = RequestDeduper<Result>()

    enum FetchError: LocalizedError {
        case invalidURL
        case network(String)
        case emptyContent
        case tooShort
        /// Cloudflare / 人机验证等，需在浏览器中打开
        case cloudflareChallenge
        /// 解锁 API（如 freedium unlock）失败
        case unlockFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "无效的文章链接"
            case .network(let msg): return "网络错误：\(msg)"
            case .emptyContent: return "未能提取到正文内容"
            case .tooShort: return "提取到的正文过短，可能被网站拦截"
            case .cloudflareChallenge: return "网站开启了 Cloudflare 人机验证，应用内无法抓取全文，请用浏览器打开"
            case .unlockFailed(let msg): return "解锁失败：\(msg)"
            }
        }

        var isCloudflare: Bool {
            if case .cloudflareChallenge = self { return true }
            return false
        }
    }

    /// POST 解锁 API：`{"url": 原文}` → 响应 `post_url` 作为最终抓取地址（freedium.net 等）
    static func resolveUnlockAPI(endpoint: String, articleURL: String) async throws -> String {
        let ep = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = articleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: ep), !target.isEmpty else {
            throw FetchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        if let scheme = url.scheme, let host = url.host {
            let origin = "\(scheme)://\(host)"
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        }
        request.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        let body = ["url": target]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await LimitedURLSession.data(
                for: request,
                limit: ResponseSizeLimit.fullContent
            )
        } catch {
            throw FetchError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw FetchError.unlockFailed("HTTP \(http.statusCode) \(snippet)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.unlockFailed("响应不是 JSON")
        }
        if let success = obj["success"] as? Bool, success == false {
            let msg = (obj["message"] as? String) ?? (obj["error"] as? String) ?? "success=false"
            throw FetchError.unlockFailed(msg)
        }
        let postURL = (obj["post_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (obj["postUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (obj["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let postURL, !postURL.isEmpty, postURL.lowercased().hasPrefix("http") else {
            throw FetchError.unlockFailed("响应缺少 post_url")
        }
        return postURL
    }

    /// - Parameter allowGooglebotFallback: 浏览器 UA 正文过短或非 CF 网络失败时，再用 Googlebot UA 重试一次
    static func fetchFullContent(
        from urlString: String,
        forceReload: Bool = false,
        allowGooglebotFallback: Bool = false
    ) async throws -> Result {
        let key = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        // 强制重抓不走去重缓存键共享，避免与「读缓存」请求合并
        if forceReload {
            return try await fetchFullContentUnshared(
                from: key,
                forceReload: true,
                allowGooglebotFallback: allowGooglebotFallback
            )
        }
        // 回退开关参与去重键，避免开/关混用同一 in-flight 结果
        let dedupeKey = allowGooglebotFallback ? key + "#gb" : key
        return try await fullContentDeduper.run(key: dedupeKey) {
            try await fetchFullContentUnshared(
                from: key,
                forceReload: false,
                allowGooglebotFallback: allowGooglebotFallback
            )
        }
    }

    private static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    /// 与常见 SEO 爬虫一致（参考 13ft / Google 移动爬虫形态）
    private static let googlebotUserAgent =
        "Mozilla/5.0 (Linux; Android 6.0.1; Nexus 5X Build/MMB29P) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/127.0.6533.119 Mobile Safari/537.36 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"

    private static func fetchFullContentUnshared(
        from urlString: String,
        forceReload: Bool = false,
        allowGooglebotFallback: Bool = false
    ) async throws -> Result {
        guard let url = NetworkURLPolicy.validate(urlString) else {
            throw FetchError.invalidURL
        }

        // 非强制：仅复用「足够长」的缓存；过短/空壳（历史误存）强制重抓
        // 图表站若缓存无任何 <img>，视为不完整，继续抓取以补主图
        if !forceReload,
           let cached = OfflineCache.loadArticleHTML(link: urlString), !cached.isEmpty {
            let len = HTMLUtils.stripTags(cached).count
            let imgCount = cached.lowercased().components(separatedBy: "<img").count - 1
            if len >= 400 {
                if isWordPressChartHost(url.host), imgCount < 1 {
                    // fall through — 补图
                } else {
                    return Result(title: nil, contentHTML: cached, textLength: len)
                }
            }
        }

        // 少数派：优先官方 JSON API（正文含完整 img）
        if let apiResult = await fetchSspaiAPI(pageURL: url) {
            OfflineCache.saveArticleHTML(link: urlString, html: apiResult.contentHTML)
            return apiResult
        }

        // Sixth Tone：__NEXT_DATA__ 含完整正文 + textImageList 配图
        if isSixthToneHost(url.host) {
            if let st = await fetchSixthToneContent(pageURL: url) {
                OfflineCache.saveArticleHTML(link: urlString, html: st.contentHTML)
                return st
            }
        }

        // SCMP：正文在 __NEXT_DATA__（GraphQL payload），通用 HTML 启发式几乎抓不到
        if isSCMPHost(url.host) {
            if let scmp = await fetchSCMPContent(pageURL: url) {
                OfflineCache.saveArticleHTML(link: urlString, html: scmp.contentHTML)
                return scmp
            }
        }

        // WordPress REST（Visual Capitalist / SpaceNews 等）：比前端 HTML 更稳
        if prefersWordPressREST(url.host),
           var wp = await fetchWordPressBySlug(pageURL: url) {
            if isWordPressChartHost(url.host) {
                wp = Extracted(
                    title: wp.title,
                    content: await supplementChartImages(content: wp.content, pageURL: url)
                )
            }
            OfflineCache.saveArticleHTML(link: urlString, html: wp.content)
            let len = HTMLUtils.stripTags(wp.content).count
            if len >= 80 || wp.content.lowercased().contains("<img") {
                return Result(title: wp.title, contentHTML: wp.content, textLength: max(len, 80))
            }
        }

        // 主路径：浏览器 UA；过短或非 CF 失败时可选 Googlebot 回退
        do {
            let primary = try await fetchAndExtractHTML(
                url: url,
                urlString: urlString,
                userAgent: safariUserAgent
            )
            if primary.textLength >= 400 || !allowGooglebotFallback {
                return primary
            }
            // 正文偏短（常见付费墙/摘要页）：再试 Googlebot
            if let bot = try? await fetchAndExtractHTML(
                url: url,
                urlString: urlString,
                userAgent: googlebotUserAgent
            ), bot.textLength > primary.textLength {
                return bot
            }
            return primary
        } catch let error as FetchError {
            if case .cloudflareChallenge = error {
                throw error
            }
            if allowGooglebotFallback {
                do {
                    return try await fetchAndExtractHTML(
                        url: url,
                        urlString: urlString,
                        userAgent: googlebotUserAgent
                    )
                } catch {
                    throw error
                }
            }
            throw error
        } catch {
            if allowGooglebotFallback {
                return try await fetchAndExtractHTML(
                    url: url,
                    urlString: urlString,
                    userAgent: googlebotUserAgent
                )
            }
            throw error
        }
    }

    /// 单次 HTML 拉取 + 站点内嵌数据 / 启发式抽取（不含专用 JSON API 前置路径）
    private static func fetchAndExtractHTML(
        url: URL,
        urlString: String,
        userAgent: String
    ) async throws -> Result {
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("en-US,en;q=0.9,zh-CN;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("https://www.google.com/", forHTTPHeaderField: "Referer")
        request.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await LimitedURLSession.data(
                for: request,
                limit: ResponseSizeLimit.fullContent
            )
        } catch {
            if let cached = OfflineCache.loadArticleHTML(link: urlString), !cached.isEmpty {
                let len = HTMLUtils.stripTags(cached).count
                return Result(title: nil, contentHTML: cached, textLength: len)
            }
            throw FetchError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if let cached = OfflineCache.loadArticleHTML(link: urlString), !cached.isEmpty {
                let len = HTMLUtils.stripTags(cached).count
                return Result(title: nil, contentHTML: cached, textLength: len)
            }
            throw FetchError.network("HTTP \(http.statusCode)")
        }

        let html = decodeHTML(data: data) ?? ""
        guard !html.isEmpty else { throw FetchError.emptyContent }

        // 已有可用 __NEXT_DATA__ 正文时，不要因页尾 CF 脚本误判为人机验证
        if isCloudflareChallenge(html: html, response: response),
           extractSCMP(from: html, baseURL: url) == nil,
           extractSixthTone(from: html, baseURL: url) == nil {
            throw FetchError.cloudflareChallenge
        }

        if isSixthToneHost(url.host), let st = extractSixthTone(from: html, baseURL: url) {
            OfflineCache.saveArticleHTML(link: urlString, html: st.contentHTML)
            return st
        }

        if let scmp = extractSCMP(from: html, baseURL: url) {
            OfflineCache.saveArticleHTML(link: urlString, html: scmp.contentHTML)
            return scmp
        }

        var extracted = extractArticle(from: html, baseURL: url)
        var plainLen = HTMLUtils.stripTags(extracted.content).count

        if plainLen < 400, let wp = await fetchWordPressContent(pageURL: url, pageHTML: html) {
            let wpLen = HTMLUtils.stripTags(wp.content).count
            if wpLen > plainLen {
                extracted = wp
                plainLen = wpLen
            }
        }

        if isWordPressChartHost(url.host) {
            let withImgs = await supplementChartImages(content: extracted.content, pageURL: url, pageHTML: html)
            extracted = Extracted(title: extracted.title, content: withImgs)
            plainLen = HTMLUtils.stripTags(extracted.content).count
        }

        if plainLen < 80 {
            if isCloudflareChallenge(html: html, response: response) {
                throw FetchError.cloudflareChallenge
            }
            throw FetchError.tooShort
        }
        OfflineCache.saveArticleHTML(link: urlString, html: extracted.content)
        return Result(title: extracted.title, contentHTML: extracted.content, textLength: plainLen)
    }

    /// 图表站正文缺图：oEmbed / 页内 meta 兜底；已有任意配图则只升级 Shareable，绝不再前置重复图
    private static func supplementChartImages(content: String, pageURL: URL, pageHTML: String? = nil) async -> String {
        var work = await upgradeShareableImagesInHTML(content)
        work = dedupeArticleImages(work)
        // 已有配图：只做 Shareable→完整图升级与去重，不再注入 oEmbed / 特色图
        if work.lowercased().components(separatedBy: "<img").count - 1 >= 1 {
            return work
        }
        if let pageHTML, !pageHTML.isEmpty {
            work = ensureChartImages(work, pageHTML: pageHTML, baseURL: pageURL)
            work = await upgradeShareableImagesInHTML(work)
            work = dedupeArticleImages(work)
            if work.lowercased().components(separatedBy: "<img").count - 1 >= 1 {
                return work
            }
        }
        if let thumb = await fetchOEmbedThumbnail(pageURL: pageURL) {
            let resolved = await resolveFullChartImageURL(thumb)
            return dedupeArticleImages("<p><img src=\"\(resolved)\" alt=\"\"></p>\n" + work)
        }
        if let featured = await fetchWordPressFeaturedOnly(pageURL: pageURL) {
            let resolved = await resolveFullChartImageURL(featured)
            return dedupeArticleImages("<p><img src=\"\(resolved)\" alt=\"\"></p>\n" + work)
        }
        return work
    }

    private static func fetchOEmbedThumbnail(pageURL: URL) async -> String? {
        guard var comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = "/wp-json/oembed/1.0/embed"
        comps.queryItems = [URLQueryItem(name: "url", value: pageURL.absoluteString)]
        comps.fragment = nil
        guard let api = comps.url else { return nil }
        var request = URLRequest(url: api, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(pageURL.absoluteString, forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await LimitedURLSession.data(
                for: request,
                limit: ResponseSizeLimit.fullContent
            )
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if let thumb = obj["thumbnail_url"] as? String, !thumb.isEmpty {
                return thumb
            }
            // 部分主题把图放在 html 里
            if let html = obj["html"] as? String,
               let src = matchFirst(#"<img[^>]+src=["']([^"']+)["']"#, in: html) {
                return src
            }
        } catch { return nil }
        return nil
    }

    private static func fetchWordPressFeaturedOnly(pageURL: URL) async -> String? {
        guard let extracted = await fetchWordPressBySlug(pageURL: pageURL) else { return nil }
        // 正文里已有图时取第一张
        if let first = imageSrcs(in: extracted.content).first { return first }
        return nil
    }

    /// 从 JSON-LD / 嵌套字典中收集图片 URL
    private static func collectImageURLs(fromJSON obj: Any) -> [String] {
        var out: [String] = []
        if let s = obj as? String, s.hasPrefix("http") {
            let low = s.lowercased()
            if low.contains(".jpg") || low.contains(".jpeg") || low.contains(".png")
                || low.contains(".webp") || low.contains("uploads") || low.contains("wp-content") {
                out.append(s)
            }
        } else if let arr = obj as? [Any] {
            for item in arr { out.append(contentsOf: collectImageURLs(fromJSON: item)) }
        } else if let dict = obj as? [String: Any] {
            for key in ["image", "thumbnailUrl", "thumbnail", "contentUrl", "url"] {
                if let v = dict[key] {
                    out.append(contentsOf: collectImageURLs(fromJSON: v))
                }
            }
            // 常见 BlogPosting: image 可为 { "@type": "ImageObject", "url": "..." }
            if let img = dict["image"] as? [String: Any], let u = img["url"] as? String {
                out.append(u)
            }
        }
        return out
    }

    /// 识别 Cloudflare / 常见人机验证页（正文抓取无法完成）
    private static func isCloudflareChallenge(html: String, response: URLResponse) -> Bool {
        if let http = response as? HTTPURLResponse {
            let code = http.statusCode
            if code == 403 || code == 503 {
                let server = (http.value(forHTTPHeaderField: "Server") ?? "").lowercased()
                if server.contains("cloudflare") { return true }
            }
            // CF 常通过这些响应头标记
            if http.value(forHTTPHeaderField: "cf-mitigated") != nil { return true }
        }
        // 只扫前 12KB，避免对整篇正文 lowercased 造成多余内存与 CPU
        let head = html.prefix(12_288)
        let lower = head.lowercased()
        let markers = [
            "cf-browser-verification",
            "cf-challenge",
            "challenge-platform",
            "cdn-cgi/challenge",
            "just a moment...",
            "checking your browser",
            "enable javascript and cookies to continue",
            "attention required! | cloudflare",
            "请完成安全验证",
            "人机验证",
            "verify you are human",
            "managed_challenge",
            "turnstile"
        ]
        return markers.contains { lower.contains($0) }
    }

    // MARK: - WordPress REST fallback

    private static func fetchWordPressContent(pageURL: URL, pageHTML: String) async -> Extracted? {
        var apiURL: URL?
        if let link = matchFirst(#"<link[^>]+type=[\"']application/json[\"'][^>]+href=[\"']([^\"']+)[\"']"#, in: pageHTML)
            ?? matchFirst(#"<link[^>]+href=[\"']([^\"']+)[\"'][^>]+type=[\"']application/json[\"']"#, in: pageHTML) {
            apiURL = URL(string: link)
        }
        if apiURL == nil, let id = matchFirst(#"/wp-json/wp/v2/posts/(\d+)"#, in: pageHTML) {
            if var comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) {
                comps.path = "/wp-json/wp/v2/posts/\(id)"
                comps.query = nil
                comps.fragment = nil
                apiURL = comps.url
            }
        }
        if apiURL == nil {
            let postID = matchFirst(#"[?&]p=(\d+)"#, in: pageURL.absoluteString)
                ?? matchFirst(#"/\d{4}/\d{2}/(\d+)\.html"#, in: pageURL.absoluteString)
            if let postID, var comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) {
                comps.path = "/wp-json/wp/v2/posts/\(postID)"
                comps.query = nil
                comps.fragment = nil
                apiURL = comps.url
            }
        }
        guard let apiURL else { return nil }

        var request = URLRequest(url: apiURL, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await LimitedURLSession.data(
                for: request,
                limit: ResponseSizeLimit.fullContent
            )
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let contentHTML: String? = {
                if let content = obj["content"] as? [String: Any],
                   let rendered = content["rendered"] as? String { return rendered }
                return nil
            }()
            let title: String? = {
                if let t = obj["title"] as? [String: Any], let rendered = t["rendered"] as? String {
                    return HTMLUtils.stripTags(rendered).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return nil
            }()
            guard let contentHTML, !contentHTML.isEmpty else { return nil }
            let cleaned = cleanContentHTML(contentHTML, baseURL: pageURL)
            let len = HTMLUtils.stripTags(cleaned).count
            guard len >= 120 else { return nil }
            return Extracted(title: title, content: cleaned)
        } catch {
            return nil
        }
    }

    // MARK: - Encoding

    private static func decodeHTML(data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        if let probe = String(data: data.prefix(2048), encoding: .isoLatin1),
           let range = probe.range(of: #"charset=[\"']?([^\"'>\s]+)"#, options: .regularExpression) {
            let matched = String(probe[range])
            if matched.lowercased().contains("gb") {
                let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
                return String(data: data, encoding: String.Encoding(rawValue: cfEnc))
            }
        }
        return String(data: data, encoding: .windowsCP1252)
    }

    private struct Extracted {
        var title: String?
        var content: String
    }

    /// 少数派公开 API：`/api/v1/articles/{id}`，body 为带图 HTML
    private static func fetchSspaiAPI(pageURL: URL) async -> Result? {
        let host = pageURL.host?.lowercased() ?? ""
        guard host == "sspai.com" || host.hasSuffix(".sspai.com") else { return nil }
        let parts = pageURL.path.split(separator: "/").map(String.init)
        guard let pIdx = parts.firstIndex(of: "post"),
              pIdx + 1 < parts.count,
              parts[pIdx + 1].allSatisfy({ $0.isNumber }) else {
            return nil // /prime/story/slug 无公开 id，走 HTML 提取
        }
        let articleID = parts[pIdx + 1]
        guard let apiURL = URL(string: "https://sspai.com/api/v1/articles/\(articleID)") else { return nil }

        var request = URLRequest(url: apiURL, timeoutInterval: 20)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://sspai.com/", forHTTPHeaderField: "Referer")

        let data: Data
        do {
            let (d, response) = try await LimitedURLSession.data(
                for: request,
                limit: ResponseSizeLimit.fullContent
            )
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            data = d
        } catch {
            return nil
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = json["body"] as? String, !body.isEmpty else {
            return nil
        }
        var html = body
        // 封面图
        if let banner = json["banner"] as? String, !banner.isEmpty {
            let bannerURL: String
            if banner.hasPrefix("http") {
                bannerURL = banner
            } else {
                bannerURL = "https://cdnfile.sspai.com/" + banner.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            if !html.localizedCaseInsensitiveContains(bannerURL) {
                html = "<p><img src=\"\(bannerURL)\" /></p>\n" + html
            }
        }
        // 规范化相对协议图片
        html = html.replacingOccurrences(of: "src=\"//", with: "src=\"https://")
        html = html.replacingOccurrences(of: "src='//", with: "src='https://")
        let cleaned = cleanContentHTML(html, baseURL: pageURL)
        let len = HTMLUtils.stripTags(cleaned).count
        guard len >= 80 else { return nil }
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(title: title, contentHTML: cleaned, textLength: len)
    }

    // MARK: - SCMP (Next.js __NEXT_DATA__ GraphQL payload)

    private static func isSCMPHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "scmp.com"
            || host.hasSuffix(".scmp.com")
            || host == "i-scmp.com"
            || host.hasSuffix(".i-scmp.com")
    }

    private static func fetchSCMPContent(pageURL: URL) async -> Result? {
        var request = URLRequest(url: pageURL, timeoutInterval: 28)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("https://www.scmp.com/", forHTTPHeaderField: "Referer")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await LimitedURLSession.data(for: request, limit: ResponseSizeLimit.fullContent)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let html = decodeHTML(data: data), !html.isEmpty else { return nil }
            return extractSCMP(from: html, baseURL: pageURL)
        } catch {
            return nil
        }
    }

    /// 从 SCMP `__NEXT_DATA__` 取 article.body（text / json 段落）+ 封面图
    private static func extractSCMP(from html: String, baseURL: URL) -> Result? {
        guard let jsonText = matchFirst(
            #"<script[^>]*id=[\"']__NEXT_DATA__[\"'][^>]*>([\s\S]*?)</script>"#,
            in: html
        ) else { return nil }
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any] else {
            return nil
        }

        let article: [String: Any]? = {
            if let payload = pageProps["payload"] as? [String: Any] {
                if let dataObj = payload["data"] as? [String: Any],
                   let art = dataObj["article"] as? [String: Any] {
                    return art
                }
                if let json = payload["json"] as? [String: Any],
                   let dataObj = json["data"] as? [String: Any],
                   let art = dataObj["article"] as? [String: Any] {
                    return art
                }
            }
            if let art = pageProps["article"] as? [String: Any] { return art }
            return nil
        }()
        guard let article else { return nil }

        let title = (article["headline"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (article["socialHeadline"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var parts: [String] = []

        if let images = article["images"] as? [[String: Any]] {
            for img in images {
                if let url = scmpBestImageURL(from: img), !url.isEmpty {
                    parts.append("<p><img src=\"\(url)\" /></p>")
                    break
                }
            }
        }

        if let body = article["body"] as? [String: Any] {
            var gotParas = false
            if let jsonNodes = body["json"] as? [[String: Any]] {
                let htmlParts = scmpParagraphsHTML(from: jsonNodes)
                if !htmlParts.isEmpty {
                    parts.append(contentsOf: htmlParts)
                    gotParas = true
                }
            }
            if !gotParas, let plain = body["text"] as? String {
                let paras = plain
                    .components(separatedBy: CharacterSet.newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                for p in paras {
                    parts.append("<p>\(escapeHTMLText(p))</p>")
                }
            }
        }

        let merged = parts.joined(separator: "\n")
        let cleaned = cleanContentHTML(merged, baseURL: baseURL)
        let len = HTMLUtils.stripTags(cleaned).count
        guard len >= 80 else { return nil }
        return Result(title: title, contentHTML: cleaned, textLength: len)
    }

    private static func scmpBestImageURL(from img: [String: Any]) -> String? {
        let preferredKeys = [
            "1280x720", "768x768", "og_image_scmp_generic", "generic_og",
            "og_image_style", "url"
        ]
        for key in preferredKeys {
            if let s = img[key] as? String, s.hasPrefix("http") { return s }
            if let obj = img[key] as? [String: Any],
               let s = obj["url"] as? String, s.hasPrefix("http") {
                return s
            }
        }
        for (_, v) in img {
            if let s = v as? String, s.hasPrefix("http"), s.contains("cdn.i-scmp.com") {
                return s
            }
            if let obj = v as? [String: Any],
               let s = obj["url"] as? String, s.hasPrefix("http") {
                return s
            }
        }
        return nil
    }

    private static func scmpParagraphsHTML(from nodes: [[String: Any]]) -> [String] {
        var out: [String] = []
        out.reserveCapacity(nodes.count)
        for node in nodes {
            let type = (node["type"] as? String)?.lowercased() ?? ""
            switch type {
            case "p", "paragraph":
                let text = scmpCollectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                out.append("<p>\(escapeHTMLText(text))</p>")
            case "h1", "h2", "h3", "h4":
                let text = scmpCollectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                out.append("<\(type)>\(escapeHTMLText(text))</\(type)>")
            case "blockquote":
                let text = scmpCollectText(node).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                out.append("<blockquote><p>\(escapeHTMLText(text))</p></blockquote>")
            default:
                continue
            }
        }
        return out
    }

    private static func scmpCollectText(_ node: Any) -> String {
        if let s = node as? String { return s }
        if let arr = node as? [Any] {
            return arr.map { scmpCollectText($0) }.joined()
        }
        guard let dict = node as? [String: Any] else { return "" }
        if let data = dict["data"] as? String { return data }
        if let text = dict["text"] as? String { return text }
        if let children = dict["children"] as? [Any] {
            return children.map { scmpCollectText($0) }.joined()
        }
        return ""
    }

    // MARK: - Sixth Tone (Next.js __NEXT_DATA__)

    private static func isSixthToneHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "sixthtone.com" || host.hasSuffix(".sixthtone.com")
    }

    /// 拉取页面并解析 __NEXT_DATA__（与 sspai 一样走专用通道，避免通用启发式丢图）
    private static func fetchSixthToneContent(pageURL: URL) async -> Result? {
        var request = URLRequest(url: pageURL, timeoutInterval: 25)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("https://www.sixthtone.com/", forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await LimitedURLSession.data(for: request, limit: ResponseSizeLimit.fullContent)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let html = decodeHTML(data: data), !html.isEmpty else { return nil }
            return extractSixthTone(from: html, baseURL: pageURL)
        } catch {
            return nil
        }
    }

    /// 从页面 `__NEXT_DATA__` 取出 detailData.data.content + textImageList 配图。
    /// 正文里的空节点 `<div data-index="N" class="illustrationWrap">` 对应 textImageList[N]。
    private static func extractSixthTone(from html: String, baseURL: URL) -> Result? {
        guard let jsonText = matchFirst(
            #"<script[^>]*id=[\"']__NEXT_DATA__[\"'][^>]*>([\s\S]*?)</script>"#,
            in: html
        ) else { return nil }
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any] else {
            return nil
        }

        // detailData 可能是 { code, data: {...} } 或直接为文章对象
        let article: [String: Any]? = {
            if let detail = pageProps["detailData"] as? [String: Any] {
                if let inner = detail["data"] as? [String: Any] { return inner }
                if detail["content"] != nil { return detail }
            }
            if let d = pageProps["data"] as? [String: Any] { return d }
            return nil
        }()
        guard let article else { return nil }

        var contentHTML = (article["content"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !contentHTML.isEmpty else { return nil }

        let title = (article["name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let images = (article["textImageList"] as? [[String: Any]]) ?? []
        // 把 illustrationWrap 占位替换为真实配图（保持文中位置，而非全部堆到文末）
        contentHTML = injectSixthToneIllustrations(into: contentHTML, images: images, baseURL: baseURL)

        var parts: [String] = []

        // 封面图（headPic / bigPic）——仅当正文尚未包含时前置
        let cover = (article["headPic"] as? String)
            ?? (article["bigPic"] as? String)
            ?? (article["smallPic"] as? String)
        if let cover, !cover.isEmpty {
            let absCover = absoluteSixthToneURL(cover, base: baseURL)
            if contentHTML.range(of: absCover, options: .caseInsensitive) == nil,
               contentHTML.range(of: cover, options: .caseInsensitive) == nil {
                parts.append("<p><img src=\"\(absCover)\" alt=\"\" /></p>")
            }
        }

        parts.append(contentHTML)

        // 未被占位消耗的配图（无 illustrationWrap 的旧文）仍附在文末，避免丢图
        if contentHTML.range(of: "illustrationWrap", options: .caseInsensitive) == nil {
            for img in images {
                guard let rawURL = img["url"] as? String, !rawURL.isEmpty else { continue }
                let abs = absoluteSixthToneURL(rawURL, base: baseURL)
                if contentHTML.range(of: abs, options: .caseInsensitive) != nil
                    || contentHTML.range(of: rawURL, options: .caseInsensitive) != nil {
                    continue
                }
                parts.append(sixthToneFigureHTML(url: abs, desc: img["desc"] as? String))
            }
        }

        let merged = parts.joined(separator: "\n")
        let cleaned = cleanContentHTML(merged, baseURL: baseURL)
        let len = HTMLUtils.stripTags(cleaned).count
        guard len >= 80 else { return nil }
        return Result(title: title, contentHTML: cleaned, textLength: len)
    }

    /// 将 `<div data-index="N" class="illustrationWrap">` 替换为 textImageList[N] 的 figure
    private static func injectSixthToneIllustrations(
        into html: String,
        images: [[String: Any]],
        baseURL: URL
    ) -> String {
        guard !images.isEmpty else {
            // 去掉空占位，避免阅读页留白
            return html.replacingOccurrences(
                of: #"<div[^>]*class=["'][^"']*illustrationWrap[^"']*["'][^>]*>\s*</div>"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        guard let regex = try? NSRegularExpression(
            pattern: #"<div([^>]*class=["'][^"']*illustrationWrap[^"']*["'][^>]*)>\s*</div>"#,
            options: .caseInsensitive
        ) else { return html }

        var work = html
        let ns = work as NSString
        let matches = regex.matches(in: work, range: NSRange(location: 0, length: ns.length)).reversed()
        for match in matches {
            guard let full = Range(match.range, in: work) else { continue }
            let openAttrs: String = {
                if match.numberOfRanges >= 2, let r = Range(match.range(at: 1), in: work) {
                    return String(work[r])
                }
                return ""
            }()
            var index = 0
            if let m = openAttrs.range(of: #"data-index=["'](\d+)["']"#, options: .regularExpression) {
                let frag = String(openAttrs[m])
                if let num = frag.components(separatedBy: CharacterSet.decimalDigits.inverted)
                    .first(where: { !$0.isEmpty }),
                   let n = Int(num) {
                    index = n
                }
            }
            guard index >= 0, index < images.count,
                  let rawURL = images[index]["url"] as? String, !rawURL.isEmpty else {
                work.replaceSubrange(full, with: "")
                continue
            }
            let abs = absoluteSixthToneURL(rawURL, base: baseURL)
            let figure = sixthToneFigureHTML(url: abs, desc: images[index]["desc"] as? String)
            work.replaceSubrange(full, with: "\n\(figure)\n")
        }
        // 清理仍为空的 illustrationWrap / authorWrap
        work = work.replacingOccurrences(
            of: #"<div[^>]*class=["'][^"']*(?:illustrationWrap|authorWrap)[^"']*["'][^>]*>\s*</div>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return work
    }

    private static func sixthToneFigureHTML(url: String, desc: String?) -> String {
        var block = "<figure><img src=\"\(url)\" alt=\"\" />"
        if let desc {
            let caption = HTMLUtils.stripTags(desc)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !caption.isEmpty {
                block += "<figcaption>\(escapeHTMLText(caption))</figcaption>"
            }
        }
        block += "</figure>"
        return block
    }

    private static func absoluteSixthToneURL(_ raw: String, base: URL) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("//") { return "https:" + t }
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }
        if let u = URL(string: t, relativeTo: base)?.absoluteString { return u }
        return t
    }

    private static func escapeHTMLText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func extractArticle(from html: String, baseURL: URL) -> Extracted {

        var work = html
        let noiseTags = ["script", "style", "noscript", "svg", "iframe", "object", "embed", "form", "nav", "footer", "header", "aside"]
        for tag in noiseTags {
            work = removeTagBlocks(work, tag: tag)
        }
        work = work.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)

        let title = extractTitle(from: html)

        // 站点特化：在通用语义标签之前尝试（避免 <article> 只匹配到订阅墙短文）
        let hostLower = baseURL.host?.lowercased() ?? ""
        if let site = extractByKnownSite(work, host: hostLower) {
            var cleaned = cleanContentHTML(truncateArticleTail(site), baseURL: baseURL)
            if isWordPressChartHost(baseURL.host) {
                cleaned = ensureChartImages(cleaned, pageHTML: html, baseURL: baseURL)
            }
            if HTMLUtils.stripTags(cleaned).count >= 200
                || cleaned.lowercased().contains("<img") {
                return Extracted(title: title, content: cleaned)
            }
        }

        if let semantic = extractBySemanticTags(work) {
            let cleaned = cleanContentHTML(truncateArticleTail(semantic), baseURL: baseURL)
            // 语义块若明显短于全文启发式，继续往下试
            let semLen = HTMLUtils.stripTags(cleaned).count
            if semLen >= 800 {
                return Extracted(title: title, content: cleaned)
            }
            if let candidate = extractByHeuristics(work) {
                let cand = cleanContentHTML(truncateArticleTail(candidate), baseURL: baseURL)
                if HTMLUtils.stripTags(cand).count > semLen + 200 {
                    return Extracted(title: title, content: cand)
                }
            }
            if semLen >= 120 {
                return Extracted(title: title, content: cleaned)
            }
        }

        if let candidate = extractByHeuristics(work) {
            let cleaned = cleanContentHTML(truncateArticleTail(candidate), baseURL: baseURL)
            if HTMLUtils.stripTags(cleaned).count >= 80 {
                return Extracted(title: title, content: cleaned)
            }
        }

        let paragraphs = collectParagraphs(work)
        if !paragraphs.isEmpty {
            let joined = paragraphs.map { "<p>\($0)</p>" }.joined(separator: "\n")
            return Extracted(title: title, content: cleanContentHTML(joined, baseURL: baseURL))
        }

        let plain = HTMLUtils.stripTags(work)
        return Extracted(title: title, content: "<p>\(plain.prefix(8000))</p>")
    }

    /// 图表站正文缺图时，用 og:image / twitter:image / 页内大图兜底
    private static func ensureChartImages(_ content: String, pageHTML: String, baseURL: URL) -> String {
        var work = content
        let existingCount = work.lowercased().components(separatedBy: "<img").count - 1
        var candidates: [String] = []
        if let og = matchFirst(#"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#, in: pageHTML)
            ?? matchFirst(#"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']"#, in: pageHTML) {
            candidates.append(og)
        }
        if let tw = matchFirst(#"<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']"#, in: pageHTML)
            ?? matchFirst(#"<meta[^>]+content=["']([^"']+)["'][^>]+name=["']twitter:image["']"#, in: pageHTML) {
            candidates.append(tw)
        }
        // 页内所有 img（含 srcset）
        if let re = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) {
            let ns = pageHTML as NSString
            for m in re.matches(in: pageHTML, range: NSRange(location: 0, length: ns.length)).prefix(30) {
                let tag = ns.substring(with: m.range)
                var src = imageSrc(from: tag)
                if src == nil || (src?.hasPrefix("data:") == true) {
                    if let set = matchFirst(#"srcset=["']([^"']+)["']"#, in: tag) {
                        src = bestURLFromSrcset(set)
                    }
                }
                guard let src else { continue }
                let low = src.lowercased()
                if low.contains("avatar") || low.contains("logo") || low.contains("emoji") || low.contains("icon") { continue }
                if low.contains("uploads") || low.contains("wp-content") || low.contains(".wp.com")
                    || low.contains("visualcapitalist") {
                    candidates.append(src)
                }
            }
        }
        // 点图放大：href 指向 uploads
        if let re = try? NSRegularExpression(
            pattern: #"href=["'](https?://[^"']+(?:uploads|\.wp\.com)[^"']*\.(?:jpg|jpeg|png|webp)[^"']*)["']"#,
            options: .caseInsensitive
        ) {
            let ns = pageHTML as NSString
            for m in re.matches(in: pageHTML, range: NSRange(location: 0, length: ns.length)).prefix(16) {
                if m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: pageHTML) {
                    candidates.append(String(pageHTML[r]))
                }
            }
        }
        // JSON-LD image
        if let re = try? NSRegularExpression(
            pattern: #"<script[^>]+type=["']application/ld\+json["'][^>]*>([\s\S]*?)</script>"#,
            options: .caseInsensitive
        ) {
            let ns = pageHTML as NSString
            for m in re.matches(in: pageHTML, range: NSRange(location: 0, length: ns.length)).prefix(6) {
                guard m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: pageHTML) else { continue }
                let json = String(pageHTML[r])
                if let data = json.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) {
                    candidates.append(contentsOf: Self.collectImageURLs(fromJSON: obj))
                }
            }
        }
        var seen = Set<String>()
        for s in imageSrcs(in: work) {
            let k = imageDedupeKey(s)
            if !k.isEmpty { seen.insert(k) }
        }
        // 仅注入页面上真实出现的 URL；Shareable→完整图 的探测升级在 async 路径完成
        let ranked = candidates.map { raw -> (url: String, score: Int) in
            let abs: String = {
                if raw.hasPrefix("//") { return "https:" + raw }
                if raw.hasPrefix("http") { return raw }
                return URL(string: raw, relativeTo: baseURL)?.absoluteString ?? raw
            }()
            return (abs, imageQualityScore(tag: "", src: abs))
        }
        .sorted { $0.score > $1.score }

        // 正文已有图时不再注入（避免与正文主图重复）；仅缺图时补最多 1 张主图
        guard existingCount < 1 else { return work }
        var inject: [String] = []
        for item in ranked {
            let abs = item.url
            let key = imageDedupeKey(abs)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            inject.append("<p><img src=\"\(abs)\" alt=\"\"></p>")
            if inject.count >= 1 { break }
        }
        guard !inject.isEmpty else { return work }
        return inject.joined(separator: "\n") + "\n" + work
    }

    private static func extractTitle(from html: String) -> String? {
        if let og = matchFirst(#"<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)[\"']"#, in: html)
            ?? matchFirst(#"<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']og:title[\"']"#, in: html) {
            return HTMLUtils.decodeEntities(og).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let t = matchFirst(#"<title[^>]*>([\s\S]*?)</title>"#, in: html) {
            return HTMLUtils.decodeEntities(t).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let h1 = matchFirst(#"<h1[^>]*>([\s\S]*?)</h1>"#, in: html) {
            return HTMLUtils.stripTags(h1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// 已知站点正文容器（Foreign Affairs / CarNewsChina 等）
    private static func extractByKnownSite(_ html: String, host: String) -> String? {
        let selectors: [String]
        if host == "foreignaffairs.com" || host.hasSuffix(".foreignaffairs.com") {
            // 正文在 paywall-content / article-dropcap--inner；外层含分享与订阅 CTA
            selectors = [
                "paywall-content",
                "article-dropcap--inner",
                "article__body-content",
                "rich-text__inner"
            ]
        } else if host == "foreignpolicy.com" || host.hasSuffix(".foreignpolicy.com") {
            selectors = [
                "content-gated--main-article",
                "content-gated",
                "post-content-main",
                "content-ungated",
                "post-content"
            ]
        } else if host == "visualcapitalist.com" || host.hasSuffix(".visualcapitalist.com") {
            selectors = [
                "entry-content",
                "post-content",
                "wp-block-post-content",
                "article-content",
                "single-content",
                "content-inner"
            ]
        } else if host == "phys.org" || host.hasSuffix(".phys.org") {
            // 正文在 article-main；整页 <article> 会带相关推荐与侧栏图
            selectors = [
                "article-main",
                "article-main__news",
                "news-article",
                "article__text",
                "article-content",
                "main-news"
            ]
        } else if host == "sspai.com" || host.hasSuffix(".sspai.com") {
            selectors = [
                "article__main__content",
                "wangEditor-txt",
                "prime__story__body",
                "article-body",
                "normal-article"
            ]
        } else if host == "carnewschina.com" || host.hasSuffix(".carnewschina.com") {
            // WP REST 常需鉴权；正文在 js-main-post（比整篇 <article> 少侧栏/订阅页脚）
            selectors = [
                "js-main-post",
                "post_detail__content",
                "post-detail__content"
            ]
        } else if host == "hartpunkt.de" || host.hasSuffix(".hartpunkt.de") {
            // TagDiv Newspaper：正文在 tdb_single_content；首个 <article> 常是登录框
            selectors = [
                "tdb_single_content",
                "td-post-content",
                "tdb-block-inner",
                "tagdiv-type"
            ]
        } else if host == "expreview.com" || host.hasSuffix(".expreview.com") {
            // 超能网：正文区 + 常见懒加载图字段（data-original / data-src）
            selectors = [
                "article-content",
                "article_content",
                "content-article",
                "post-content",
                "entry-content",
                "article-body",
                "main-content",
                "content"
            ]
        } else if host == "spacenews.com" || host.hasSuffix(".spacenews.com") {
            selectors = [
                "entry-content",
                "post-content",
                "article-content",
                "single-content"
            ]
        } else if isNYTimesHost(host) {
            // 中文网正文分散在多个 article-body / article-paragraph
            selectors = [
                "article-content",
                "article-body",
                "story-body"
            ]
        } else {
            selectors = []
        }

        // SpaceNews / NYT：段落拼装优先（不依赖平衡 div 匹配，避免整页空白）
        if host == "spacenews.com" || host.hasSuffix(".spacenews.com") {
            if let body = extractSpaceNewsBody(html) {
                return body
            }
        }
        if isNYTimesHost(host) {
            if let nyt = extractNYTimesCNBody(html) {
                return nyt
            }
        }

        var best: String?
        var bestLen = 0
        for token in selectors {
            let escaped = NSRegularExpression.escapedPattern(for: token)
            // article 标签也参与（cn.nytimes 的 article-content 挂在 <article>）
            let pattern = "<(div|section|article)([^>]*class=[\"'][^\"']*" + escaped + "[^\"']*[\"'][^>]*)>"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                guard match.numberOfRanges >= 2,
                      let tagRange = Range(match.range(at: 1), in: html),
                      let fullOpen = Range(match.range, in: html) else { continue }
                let tag = String(html[tagRange])
                guard var block = extractBalancedFromOpen(html, openEnd: fullOpen.upperBound, tag: tag) else { continue }
                // 截掉推荐/评论/订阅页脚，避免正文后大片空白与噪音
                block = truncateArticleTail(block)
                let len = HTMLUtils.stripTags(block).count
                if len > bestLen {
                    bestLen = len
                    best = block
                }
            }
        }
        if let best, host == "foreignaffairs.com" || host.hasSuffix(".foreignaffairs.com") {
            // 题图在 topper__image，不在 paywall-content 正文内
            return sanitizeForeignAffairsBody(best, pageHTML: html)
        }
        if let best, host == "phys.org" || host.hasSuffix(".phys.org") {
            return sanitizePhysOrgBody(best)
        }
        if let best, host == "visualcapitalist.com" || host.hasSuffix(".visualcapitalist.com") {
            return sanitizeVisualCapitalistBody(best)
        }
        if let best, host == "hartpunkt.de" || host.hasSuffix(".hartpunkt.de") {
            return sanitizeHartpunktBody(best)
        }
        if let best, host == "spacenews.com" || host.hasSuffix(".spacenews.com") {
            return sanitizeSpaceNewsBody(best)
        }
        if let best, host == "cn.nytimes.com" || host.hasSuffix(".cn.nytimes.com")
            || host == "nytimes.com" || host.hasSuffix(".nytimes.com") {
            return sanitizeNYTimesBody(best)
        }
        return bestLen >= 200 ? best : nil
    }

    private static func isNYTimesHost(_ host: String) -> Bool {
        host == "cn.nytimes.com" || host.hasSuffix(".cn.nytimes.com")
            || host == "nytimes.com" || host.hasSuffix(".nytimes.com")
    }

    /// 纽约时报中文网：收集 `article-paragraph` 为标准 `<p>`，并保留文首/段内配图
    private static func extractNYTimesCNBody(_ html: String) -> String? {
        var blocks: [String] = []

        // 文首大图：figure.article-span-photo（在段落列表外）
        if let re = try? NSRegularExpression(
            pattern: #"<figure\b[^>]*class=["'][^"']*\barticle-span-photo\b[^"']*["'][^>]*>[\s\S]*?</figure>"#,
            options: .caseInsensitive
        ) {
            let ns = html as NSString
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(2) {
                let fig = ns.substring(with: m.range)
                if let img = nytNormalizedFigureHTML(fig) {
                    blocks.append(img)
                }
            }
        }

        // 兼容 class 顺序/额外 token：article-paragraph 出现在 class 任意位置
        guard let regex = try? NSRegularExpression(
            pattern: #"<div\b[^>]*class=["'][^"']*\barticle-paragraph\b[^"']*["'][^>]*>([\s\S]*?)</div>"#,
            options: .caseInsensitive
        ) else { return blocks.isEmpty ? nil : blocks.joined(separator: "\n") }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            guard m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: html) else { continue }
            let inner = String(html[r])
            // 段内配图（菜谱插图等）
            if inner.lowercased().contains("<img") || inner.lowercased().contains("<figure") {
                if let figRe = try? NSRegularExpression(
                    pattern: #"<figure\b[^>]*>[\s\S]*?</figure>"#,
                    options: .caseInsensitive
                ) {
                    let ins = inner as NSString
                    for fm in figRe.matches(in: inner, range: NSRange(location: 0, length: ins.length)) {
                        let fig = ins.substring(with: fm.range)
                        if let img = nytNormalizedFigureHTML(fig) {
                            blocks.append(img)
                        }
                    }
                } else if let lone = nytExtractImgTags(from: inner).first {
                    blocks.append(lone)
                }
            }
            let text = HTMLUtils.stripTags(inner)
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // 纯图段落：无足够正文则跳过文字
            guard text.count >= 8 else { continue }
            let lower = text.lowercased()
            if lower == "广告" || lower == "advertisement" { continue }
            if lower.hasPrefix("订阅") && text.count < 24 { continue }
            // 相关推荐缩略图旁的短链标题（「豌豆有多健康？」）常夹在文末，过短且像系列导航则跳过
            if text.count < 40, lower.contains("有多健康") { continue }
            let escaped = text
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
            blocks.append("<p>\(escaped)</p>")
        }
        // 至少要有正文；有图无字也接受（极少见）
        let textLen = HTMLUtils.stripTags(blocks.joined()).count
        let imgCount = blocks.filter { $0.lowercased().contains("<img") }.count
        guard blocks.count >= 2 || (imgCount >= 1 && textLen >= 40) else { return nil }
        guard textLen >= 120 || imgCount >= 1 else { return nil }
        return blocks.joined(separator: "\n")
    }

    /// 将 figure / img 规范为阅读器可识别的简单标签（提升 data-src）
    private static func nytNormalizedFigureHTML(_ figureHTML: String) -> String? {
        let imgs = nytExtractImgTags(from: figureHTML)
        guard !imgs.isEmpty else { return nil }
        // 附带简短说明（若有）
        var caption = ""
        if let cap = matchFirst(#"<figcaption\b[^>]*>([\s\S]*?)</figcaption>"#, in: figureHTML) {
            let t = HTMLUtils.stripTags(cap)
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 2, t.count < 200 {
                caption = "<p><em>\(t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))</em></p>"
            }
        }
        return imgs.joined(separator: "\n") + (caption.isEmpty ? "" : "\n" + caption)
    }

    private static func nytExtractImgTags(from html: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) else {
            return []
        }
        let ns = html as NSString
        var out: [String] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            var tag = ns.substring(with: m.range)
            // 提升 data-src
            if let dataSrc = matchFirst(#"data-src=["']([^"']+)["']"#, in: tag),
               !dataSrc.isEmpty,
               !dataSrc.hasPrefix("data:") {
                if let srcRe = try? NSRegularExpression(pattern: #"\s+src=["'][^"']*["']"#, options: .caseInsensitive) {
                    tag = srcRe.stringByReplacingMatches(
                        in: tag,
                        range: NSRange(location: 0, length: (tag as NSString).length),
                        withTemplate: ""
                    )
                }
                if tag.lowercased().hasPrefix("<img") {
                    tag = "<img src=\"\(dataSrc)\"" + tag.dropFirst(4)
                }
            }
            let src = imageSrc(from: tag)?.lowercased() ?? ""
            // 跳过相关推荐小缩略图
            if src.contains("thumblarge") || src.contains("thumbStandard".lowercased()) { continue }
            if src.contains("logo") || src.contains("icon") { continue }
            if src.isEmpty { continue }
            out.append(tag)
        }
        return out
    }

    /// SpaceNews：从 entry-content 收集 wp-block-paragraph / <p>
    private static func extractSpaceNewsBody(_ html: String) -> String? {
        var region = html
        if let open = firstMatchRange(#"<div[^>]*class=["'][^"']*\bentry-content\b[^"']*["'][^>]*>"#, in: html) {
            // 不依赖严格平衡：截取入口后 80KB 足够一篇新闻
            let start = open.upperBound
            let end = html.index(start, offsetBy: min(80_000, html.distance(from: start, to: html.endIndex)))
            region = String(html[start..<end])
            // 在区域尾部截断礼物/验证/相关
            for marker in ["Gift this article", "Verify your email", "jp-relatedposts", "newspack-content-gifting", "Related Posts"] {
                if let r = region.range(of: marker, options: .caseInsensitive) {
                    region = String(region[..<r.lowerBound])
                    break
                }
            }
        }
        guard let regex = try? NSRegularExpression(
            pattern: #"<p\b[^>]*>([\s\S]*?)</p>"#,
            options: .caseInsensitive
        ) else { return nil }
        let ns = region as NSString
        let matches = regex.matches(in: region, range: NSRange(location: 0, length: ns.length))
        var paragraphs: [String] = []
        for m in matches {
            guard m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: region) else { continue }
            let inner = String(region[r])
            let text = HTMLUtils.stripTags(inner)
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 40 else { continue }
            let lower = text.lowercased()
            if lower.contains("recaptcha") { continue }
            if lower.contains("privacy policy and agree") { continue }
            if lower.hasPrefix("gift this") { continue }
            if lower.hasPrefix("verify your email") { continue }
            paragraphs.append("<p>\(inner)</p>")
        }
        guard paragraphs.count >= 2 else { return nil }
        let joined = paragraphs.joined(separator: "\n")
        let len = HTMLUtils.stripTags(joined).count
        return len >= 200 ? joined : nil
    }

    private static func sanitizeNYTimesBody(_ html: String) -> String {
        var work = truncateArticleTail(html)
        work = removeBlocksWithClassTokens(work, tokens: [
            "big_ad", "article-body-aside", "ad-wrapper", "ad-container",
            "author-info", "article-footer",
            "related-coverage", "share-tools",
            "multi-column-layout-aside"
        ])
        work = work.replacingOccurrences(
            of: #"<[^>]+>\s*广告\s*</[^>]+>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        work = truncateArticleTail(work)
        let textLen = HTMLUtils.stripTags(work).trimmingCharacters(in: .whitespacesAndNewlines).count
        return textLen >= 120 ? work : html
    }

    private static func sanitizeHartpunktBody(_ html: String) -> String {
        var work = truncateArticleTail(html)
        work = removeBlocksWithClassTokens(work, tokens: [
            "td-a-rec", "td-a-ad", "td-adspot", "tdc-a-ad",
            "td-post-share", "td-post-source-tags", "td-post-next-prev",
            "td-related", "related-posts", "comments", "comment-list",
            "td-header", "td-footer", "td-menu", "td-search",
            "sharedaddy"
        ])
        work = work.replacingOccurrences(
            of: #"<p[^>]*>\s*Anzeige\s*</p>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        work = truncateArticleTail(work)
        let textLen = HTMLUtils.stripTags(work).trimmingCharacters(in: .whitespacesAndNewlines).count
        return textLen >= 120 ? work : html
    }

    private static func sanitizeSpaceNewsBody(_ html: String) -> String {
        var work = truncateArticleTail(html)
        // 勿用裸 subscribe/newsletter：会误伤正文容器
        work = removeBlocksWithClassTokens(work, tokens: [
            "jp-relatedposts", "relatedposts", "related-posts",
            "newspack-content-gifting", "newspack-reader-auth",
            "newspack-ui__modal", "newspack-subscribe",
            "sharedaddy", "jetpack-share",
            "comments-area", "entry-footer", "post-footer"
        ])
        work = truncateArticleTail(work)
        let textLen = HTMLUtils.stripTags(work).trimmingCharacters(in: .whitespacesAndNewlines).count
        return textLen >= 120 ? work : html
    }

    /// Phys.org：去掉相关新闻、版权脚注、探索更多等正文外噪音
    private static func sanitizePhysOrgBody(_ html: String) -> String {
        var work = truncateArticleTail(html)
        work = removeBlocksWithClassTokens(work, tokens: [
            "article-main__more", "article-main__aside", "article-gallery",
            "related-articles", "related-stories", "news-article__related",
            "article-main__dt", "article-main__right", "social-buttons",
            "article-main__low", "article-main__nav", "breadcrumbs",
            "pro-note", "pro-cta", "newsletter", "ad-leaderboard",
            "mobile-ad", "desktop-ad", "sidebar"
        ])
        // 「Explore further」「More information」「Citation」等之后截断
        work = truncateArticleTail(work)
        let textLen = HTMLUtils.stripTags(work).trimmingCharacters(in: .whitespacesAndNewlines).count
        return textLen >= 120 ? work : html
    }

    /// Visual Capitalist：去掉订阅/相关图表尾巴；保留正文内图表 img
    private static func sanitizeVisualCapitalistBody(_ html: String) -> String {
        var work = truncateArticleTail(html)
        // 勿用裸 subscribe/newsletter：部分主题会把正文包在含这些词的外层里，误删整段含图内容
        work = removeBlocksWithClassTokens(work, tokens: [
            "related-posts", "jp-relatedposts", "sharedaddy", "jetpack-share",
            "vc-newsletter", "entry-related",
            "wp-block-jetpack-subscriptions", "post-footer",
            "jetpack_subscription_widget", "wp-block-jetpack-email"
        ])
        work = stripVoronoiPromo(work)
        work = truncateArticleTail(work)
        // 图表站：再提升一次懒加载 / 锚点大图，避免只剩模糊占位
        // Shareable→完整图 的网络验证在 async 路径（supplement / WP）里做，此处不盲改
        work = promoteLazyAndSrcsetImages(work)
        work = promoteAnchoredFullImages(work)
        work = promotePictureSourceImages(work)
        work = stripVoronoiPromo(work)
        let textLen = HTMLUtils.stripTags(work).trimmingCharacters(in: .whitespacesAndNewlines).count
        let imgCount = work.lowercased().components(separatedBy: "<img").count - 1
        return (textLen >= 80 || imgCount >= 1) ? work : html
    }

    /// 去掉 Voronoi App 推广句及其紧前配图（如 “See more visualizations like this on the Voronoi app.”）
    private static func stripVoronoiPromo(_ html: String) -> String {
        var work = html
        let lower = work.lowercased()
        let hasVoronoiCue = lower.contains("voronoi")
            || lower.contains("see more visualizations like this")
            || lower.contains("voronoiapp.com")
        let promoPatterns = [
            // 整段含 Voronoi 推广文案的 p / div
            #"(?is)<p\b[^>]*>[^<]{0,120}(?:See more visualizations like this[^<]{0,80}Voronoi|Continue reading on the free Voronoi|Explore (?:further )?on (?:the )?Voronoi|Download (?:the )?Voronoi|on the Voronoi app)[^<]{0,120}</p>\s*"#,
            #"(?is)<div\b[^>]*>\s*(?:<p\b[^>]*>)?[^<]{0,80}(?:See more visualizations like this|Continue reading on the free Voronoi|on the Voronoi app)[\s\S]{0,400}?</div>\s*"#,
            // 纯链接 CTA
            #"(?is)<p\b[^>]*>\s*<a\b[^>]*href=["'][^"']*voronoiapp\.com[^"']*["'][^>]*>[\s\S]{0,200}?</a>\s*</p>\s*"#,
            #"(?is)<a\b[^>]*href=["'][^"']*voronoiapp\.com[^"']*["'][^>]*>\s*See more visualizations[\s\S]{0,120}?</a>\s*"#
        ]
        var removedPromo = false
        for pat in promoPatterns {
            let next = work.replacingOccurrences(of: pat, with: "", options: .regularExpression)
            if next != work { removedPromo = true }
            work = next
        }
        // 残留短句
        let nextPlain = work.replacingOccurrences(
            of: #"(?is)See more visualizations like this on the Voronoi app\.?\s*"#,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            of: #"(?is)Continue reading on the free Voronoi app\.?\s*"#,
            with: "",
            options: .regularExpression
        )
        if nextPlain != work { removedPromo = true }
        work = nextPlain
        // 仅当确实出现过 Voronoi 推广时，再去掉紧前「仅含一张图」的文末块，避免误删正文主图
        if hasVoronoiCue || removedPromo {
            work = stripTrailingImageOnlyBlocks(work, maxBlocks: 1)
        }
        return work
    }

    /// 去掉 HTML 末尾最多 maxBlocks 个「几乎只有一张图」的 p/figure（用于 CTA 前推广图）
    private static func stripTrailingImageOnlyBlocks(_ html: String, maxBlocks: Int) -> String {
        var work = html.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<max(1, maxBlocks) {
            let patterns = [
                #"(?is)<figure\b[^>]*>[\s\S]{0,2500}?</figure>\s*$"#,
                #"(?is)<p\b[^>]*>\s*(?:<a\b[^>]*>\s*)?<img\b[^>]*>\s*(?:</a>\s*)?</p>\s*$"#,
                #"(?is)<p\b[^>]*>\s*<img\b[^>]*>\s*(?:<br\s*/?>\s*)?(?:<em\b[^>]*>[\s\S]{0,120}?</em>\s*)?</p>\s*$"#
            ]
            var removed = false
            for pat in patterns {
                guard let re = try? NSRegularExpression(pattern: pat) else { continue }
                let ns = work as NSString
                let range = NSRange(location: 0, length: ns.length)
                guard let m = re.firstMatch(in: work, range: range), m.range.length > 0 else { continue }
                // 仅当匹配贴在文末时裁掉
                if m.range.location + m.range.length == ns.length {
                    work = ns.substring(to: m.range.location)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    removed = true
                    break
                }
            }
            if !removed { break }
        }
        return work
    }

    /// 将 HTML 中 img 的 Shareable 裁切 src 升级为已验证可访问的完整图；验证失败则保留原 src
    private static func upgradeShareableImagesInHTML(_ html: String) async -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) else {
            return html
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed()
        var result = html
        for m in matches {
            guard let r = Range(m.range, in: result) else { continue }
            let tag = String(result[r])
            guard let src = imageSrc(from: tag), isShareableCroppedImage(src) else { continue }
            let full = await resolveFullChartImageURL(src)
            guard full != src else { continue }
            var out = tag
            if let re = try? NSRegularExpression(pattern: #"\s+src=["'][^"']*["']"#, options: .caseInsensitive) {
                out = re.stringByReplacingMatches(
                    in: out,
                    range: NSRange(location: 0, length: (out as NSString).length),
                    withTemplate: ""
                )
            }
            if out.lowercased().hasPrefix("<img") {
                out = "<img src=\"\(full)\"" + out.dropFirst(4)
            }
            result.replaceSubrange(r, with: out)
        }
        return result
    }

    /// Foreign Affairs：去掉订阅 CTA、JS 提示；补回 topper 题图（正文区本身无 img）
    private static func sanitizeForeignAffairsBody(_ html: String, pageHTML: String? = nil) -> String {
        var work = truncateArticleTail(html)
        // 去掉文末 Loading / enable JavaScript 行
        work = work.replacingOccurrences(
            of: #"<p[^>]*>\s*Loading\.\.\.\s*</p>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        work = work.replacingOccurrences(
            of: #"<[^>]+>\s*Please enable JavaScript[\s\S]*?function properly\.?\s*</[^>]+>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        // 去掉仅含 Share / Subscribe 工具条短段
        work = work.replacingOccurrences(
            of: #"<p[^>]*>\s*(?:Share|Subscribe|Sign In|Sign in)\s*</p>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        // 正文块通常 0 图；从整页 topper / og:image 前置题图
        if work.lowercased().components(separatedBy: "<img").count - 1 < 1 {
            if let page = pageHTML, let lead = extractForeignAffairsLeadImage(from: page) {
                work = lead + "\n" + work
            }
        } else {
            work = promoteForeignAffairsImageURLs(work)
        }
        let textLen = HTMLUtils.stripTags(work).trimmingCharacters(in: .whitespacesAndNewlines).count
        return textLen >= 200 ? work : html
    }

    /// 提取 FA 文首题图（`topper__image` / topper 容器），并提升为清晰大图 src
    private static func extractForeignAffairsLeadImage(from pageHTML: String) -> String? {
        // 1) topper__image 的 img 标签
        var imgTag: String?
        if let re = try? NSRegularExpression(
            pattern: #"<img\b[^>]*class=["'][^"']*\btopper__image\b[^"']*["'][^>]*>"#,
            options: .caseInsensitive
        ),
           let m = re.firstMatch(in: pageHTML, range: NSRange(location: 0, length: (pageHTML as NSString).length)),
           let r = Range(m.range, in: pageHTML) {
            imgTag = String(pageHTML[r])
        }
        // 2) topper__image-container 内的首个 img
        if imgTag == nil,
           let re = try? NSRegularExpression(
            pattern: #"<div\b[^>]*class=["'][^"']*\btopper__image-container\b[^"']*["'][^>]*>[\s\S]{0,4000}?<img\b[^>]*>"#,
            options: .caseInsensitive
           ),
           let m = re.firstMatch(in: pageHTML, range: NSRange(location: 0, length: (pageHTML as NSString).length)),
           let r = Range(m.range, in: pageHTML) {
            let block = String(pageHTML[r])
            if let im = matchFirst(#"(<img\b[^>]*>)"#, in: block) {
                imgTag = im
            }
        }
        if let tag = imgTag {
            let promoted = promoteSingleImageTag(tag)
            let src = imageSrc(from: promoted) ?? imageSrc(from: tag)
            if let src, !src.isEmpty, !src.hasPrefix("data:") {
                let large = preferForeignAffairsLargeImageURL(src)
                let alt = matchFirst(#"alt=["']([^"']*)["']"#, in: tag) ?? ""
                let escAlt = alt
                    .replacingOccurrences(of: "\"", with: "&quot;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                return "<figure><img src=\"\(large)\" alt=\"\(escAlt)\"></figure>"
            }
        }
        // 3) og:image 回退（通常为 social_share 尺寸，仍可用）
        if let og = matchFirst(
            #"<meta\b[^>]*property=["']og:image["'][^>]*content=["']([^"']+)["']"#,
            in: pageHTML
        ) ?? matchFirst(
            #"<meta\b[^>]*content=["']([^"']+)["'][^>]*property=["']og:image["']"#,
            in: pageHTML
        ), !og.isEmpty {
            let large = preferForeignAffairsLargeImageURL(og)
            return "<figure><img src=\"\(large)\" alt=\"\"></figure>"
        }
        return nil
    }

    /// 将 FA CDN 小图样式升为 x_large_2x / large_2x
    private static func preferForeignAffairsLargeImageURL(_ url: String) -> String {
        guard url.contains("foreignaffairs.com") || url.contains("/styles/") else { return url }
        var u = url
        // 优先替换为最大可用样式
        let upgrades: [(String, String)] = [
            ("_webp_small_1x", "_webp_x_large_2x"),
            ("_webp_small_2x", "_webp_x_large_2x"),
            ("_webp_medium_1x", "_webp_x_large_2x"),
            ("_webp_medium_2x", "_webp_x_large_2x"),
            ("_webp_large_1x", "_webp_x_large_2x"),
            ("_webp_large_2x", "_webp_x_large_2x"),
            ("social_share", "_webp_x_large_2x"),
            ("webp_card_square_100", "_webp_x_large_2x"),
            ("webp_card_square_200", "_webp_x_large_2x"),
            ("webp_card_landscape_200x120", "_webp_x_large_2x"),
            ("webp_card_landscape_600x400", "_webp_x_large_2x")
        ]
        for (from, to) in upgrades {
            if u.contains("/styles/\(from)/") {
                u = u.replacingOccurrences(of: "/styles/\(from)/", with: "/styles/\(to)/")
                break
            }
        }
        return u
    }

    private static func promoteForeignAffairsImageURLs(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) else {
            return html
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed()
        var work = html
        for m in matches {
            guard let range = Range(m.range, in: work) else { continue }
            let tag = String(work[range])
            var promoted = promoteSingleImageTag(tag)
            if let src = imageSrc(from: promoted) {
                let large = preferForeignAffairsLargeImageURL(src)
                if large != src {
                    promoted = promoted.replacingOccurrences(of: src, with: large)
                }
            }
            if promoted != tag {
                work.replaceSubrange(range, with: promoted)
            }
        }
        return work
    }

    /// 去掉正文末尾的推荐阅读、评论、邮件订阅等尾巴（仅截后半段命中，避免误伤正文）
    private static func truncateArticleTail(_ html: String) -> String {
        guard html.count > 400 else { return html }
        let markers = [
            "Recommended for you",
            "Most important news in your inbox",
            "Show all 27 topics",
            "0 of 27 topics selected",
            "Bundle into one email per day",
            "Join our Telegram",
            "Follow us on Google News",
            "Subscribe to Foreign Affairs",
            "Already a subscriber?",
            "Please enable JavaScript for this site",
            "Unlock access to the Foreign Affairs",
            "Paywall-free reading",
            "Sign up to our free newsletter",
            "If you found this post interesting",
            "Continue reading on the free Voronoi",
            "See more visualizations like this on the Voronoi",
            "See more visualizations like this",
            "on the Voronoi app",
            "Download the Voronoi",
            "Explore further on Voronoi",
            "voronoiapp.com",
            "Explore further",
            "More information",
            "Citation:",
            "Provided by",
            "This document is subject to copyright",
            "Related Stories",
            "Related articles",
            "You might also like",
            "Sign up for our newsletter",
            // SpaceNews / Newspack
            "Gift this article",
            "Verify your email",
            "This site is protected by reCAPTCHA",
            "newspack-content-gifting",
            "jp-relatedposts",
            // Hartpunkt / TagDiv
            "Kommentare zu",
            "Schreibe einen Kommentar",
            "Ähnliche Artikel",
            "td-related-title",
            // NYT CN
            "相关报道",
            "欢迎访问纽约时报",
            "class=\"comments\"",
            "id=\"comments\"",
            "class=\"related",
            "class=\"post-related",
            "class=\"recommend"
        ]
        // 只在正文约 35% 之后查找尾巴标记
        let minOffset = html.index(html.startIndex, offsetBy: html.count * 35 / 100)
        var cut: String.Index?
        let lower = html.lowercased()
        for m in markers {
            if let r = lower.range(of: m.lowercased(), range: minOffset..<lower.endIndex) {
                let idx = r.lowerBound
                if cut == nil || idx < cut! { cut = idx }
            }
        }
        // Source: 保留该行，在其后截断
        if let r = html.range(
            of: #"<p[^>]*>\s*Source\s*:"#,
            options: [.regularExpression, .caseInsensitive],
            range: minOffset..<html.endIndex
        ) {
            if let close = html.range(of: "</p>", options: .caseInsensitive, range: r.lowerBound..<html.endIndex) {
                let after = close.upperBound
                if cut == nil || after < cut! { cut = after }
            }
        }
        if let cut {
            let prefix = String(html[..<cut])
            // 截断点附近若是 Voronoi CTA，连同紧前一张图一并去掉
            let back = html.index(cut, offsetBy: -180, limitedBy: html.startIndex) ?? html.startIndex
            let forward = html.index(cut, offsetBy: 120, limitedBy: html.endIndex) ?? html.endIndex
            let near = String(html[back..<forward]).lowercased()
            if near.contains("voronoi") || near.contains("visualizations like this") {
                return stripTrailingImageOnlyBlocks(prefix, maxBlocks: 1)
            }
            return prefix
        }
        return html
    }

    private static func extractBySemanticTags(_ html: String) -> String? {
        // 收集多个 <article>/<main>，跳过登录框/弹层，取正文最长者
        for tag in ["article", "main"] {
            if let block = bestSemanticBlock(html, tag: tag) {
                return block
            }
        }
        if let open = firstMatchRange(#"<([a-zA-Z0-9]+)[^>]*role=[\"']main[\"'][^>]*>"#, in: html),
           let tagName = matchFirst(#"<([a-zA-Z0-9]+)[^>]*role=[\"']main[\"']"#, in: html),
           let block = extractBalancedFromOpen(html, openEnd: open.upperBound, tag: tagName) {
            let textLen = HTMLUtils.stripTags(block).count
            if textLen >= 120, !isAuthOrChromeBlock(block) { return block }
        }
        return nil
    }

    /// 在同名语义标签中选最长、且非登录/导航的块（避免 hartpunkt 等首个 article 是登录框）
    private static func bestSemanticBlock(_ html: String, tag: String) -> String? {
        let openPat = "<\(tag)(?:\\s[^>]*)?>"
        guard let regex = try? NSRegularExpression(pattern: openPat, options: .caseInsensitive) else {
            return extractBalancedTagContent(html, tag: tag).flatMap { block in
                HTMLUtils.stripTags(block).count >= 120 && !isAuthOrChromeBlock(block) ? block : nil
            }
        }
        let ns = html as NSString
        var best: String?
        var bestLen = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let fullOpen = Range(match.range, in: html),
                  let block = extractBalancedFromOpen(html, openEnd: fullOpen.upperBound, tag: tag) else { continue }
            if isAuthOrChromeBlock(block) { continue }
            let len = HTMLUtils.stripTags(block).count
            if len > bestLen {
                bestLen = len
                best = block
            }
        }
        return bestLen >= 120 ? best : nil
    }

    private static func isAuthOrChromeBlock(_ html: String) -> Bool {
        let lower = html.lowercased()
        let markers = [
            "password", "passwort", "anmelden", "log in", "log-in", "sign in",
            "sign-in", "forgot password", "passwort vergessen", "username",
            "benutzername", "create account", "registrieren", "cookie consent",
            "datenschutzerklärung", "newsletter signup"
        ]
        let hit = markers.filter { lower.contains($0) }.count
        let textLen = HTMLUtils.stripTags(html).count
        // 短块且含登录词，或登录词密集
        if hit >= 2 && textLen < 2500 { return true }
        if hit >= 3 && textLen < 5000 { return true }
        return false
    }

    private static func extractByHeuristics(_ html: String) -> String? {
        // P2/P3：原子分块 + 窗口打分 + 连续正文区间（ContentBlockExtractor）
        let blockBody = ContentBlockExtractor.extractBodyHTML(from: html)
        let blockLen = blockBody.map { HTMLUtils.stripTags($0).count } ?? 0

        // 旧路径：大容器候选打分（增强 chrome/正文词典后仍作对比与回退）
        let containerBody = extractByContainerHeuristics(html)
        let containerLen = containerBody.map { HTMLUtils.stripTags($0).count } ?? 0

        if blockLen >= 200 || (blockLen >= 120 && blockLen >= containerLen) {
            return blockBody
        }
        if containerLen >= 120 {
            return containerBody
        }
        return blockBody ?? containerBody
    }

    /// 原「按 class/id 找大容器」启发式（保留作回退与对照）
    private static func extractByContainerHeuristics(_ html: String) -> String? {
        // 平衡标签匹配，避免嵌套 div 被非贪婪正则截断（量子位等站点）
        let openPattern = #"<(div|section|td|article)([^>]*(?:class|id)=[\"'][^\"']*(?:article|post|content|entry|story|body|main|text|rich|detail|dropcap|paywall|gated|ungated)[^\"']*[\"'][^>]*)>"#
        guard let regex = try? NSRegularExpression(pattern: openPattern, options: .caseInsensitive) else { return nil }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))

        var best: (score: Double, html: String)?
        let matchCount = max(matches.count, 1)
        for (idx, match) in matches.enumerated() {
            guard match.numberOfRanges >= 3,
                  let tagRange = Range(match.range(at: 1), in: html),
                  let fullOpen = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let openAttrs = Range(match.range(at: 2), in: html).map { String(html[$0]) } ?? ""
            let openLower = openAttrs.lowercased()

            let skipTokens = [
                "text_box", "picture_text", "sidebar", "related", "recommend",
                "comment", "share_box", "share_pc", "nav_", "menu", "footer",
                "breadcrumb", "pagination", "hot-list", "hot_list",
                "newsletter", "subscribe", "cookie", "consent", "modal", "promo",
            ]
            if skipTokens.contains(where: { openLower.contains($0) }) { continue }

            guard let block = extractBalancedFromOpen(html, openEnd: fullOpen.upperBound, tag: tag) else { continue }
            let position = Double(idx) / Double(matchCount)
            let score = scoreBlock(block, openAttrs: openAttrs, position: position)
            if score > (best?.score ?? 0) {
                best = (score, block)
            }
        }
        if let best, HTMLUtils.stripTags(best.html).count >= 200 {
            return best.html
        }
        return best.map { HTMLUtils.stripTags($0.html).count >= 120 ? $0.html : nil } ?? nil
    }

    /// P1：增强特征（标点含中文、系统化 chrome/正文、相对位置、配图）
    private static func scoreBlock(_ html: String, openAttrs: String = "", position: Double = 0.5) -> Double {
        let text = HTMLUtils.stripTags(html)
        let len = Double(text.count)
        guard len > 50 else { return 0 }

        let pCount = countMatches(#"<p[\s>]"#, in: html)
        let punctCount = text.filter { "，。；！？,.!?;:".contains($0) }.count
        let linkTextLen = extractLinkTextLength(html)
        let linkDensity = len > 0 ? Double(linkTextLen) / len : 1
        let hasImg = html.lowercased().contains("<img")

        var score = len * 0.01
        score += Double(pCount) * 4
        score += Double(punctCount) * 0.45
        if hasImg { score += 15 }

        if linkDensity > 0.35 { score *= 0.25 }
        else if linkDensity > 0.2 { score *= 0.55 }

        let lower = (html + " " + openAttrs).lowercased()
        let badTokens = [
            "comment", "share", "related", "recommend", "sidebar", "footer", "nav",
            "advert", "promo", "text_box", "picture_text", "newsletter", "subscribe",
            "cookie", "consent", "breadcrumb", "pagination", "hot-list", "hot_list",
        ]
        var badHits = 0
        for bad in badTokens where lower.contains(bad) { badHits += 1 }
        if badHits >= 1 { score *= 0.4 }
        if badHits >= 2 { score *= 0.5 }

        let goodTokens = [
            "entry-content", "post-content", "article-content", "article_content",
            "post_content", "single-content", "rich-content", "article-body", "post-body",
            "article__body", "body-content", "paywall-content", "rich-text", "dropcap",
            "content-gated", "content-ungated", "post-content-main",
            "wangeditor", "article__main", "prime__story",
            "js-main-post", "post_detail__content", "post-detail__content",
            "tdb_single_content", "td-post-content", "article-paragraph",
            "story-body", "c-entry-content",
        ]
        if goodTokens.contains(where: { openAttrs.lowercased().contains($0) }) {
            score *= 2.5
        }
        if openAttrs.lowercased().contains("class=\"article\"")
            || openAttrs.lowercased().contains("class='article'")
            || openAttrs.lowercased().contains(" article ") {
            score *= 1.8
        }

        // 相对位置：中间候选略加分，极尾略减
        if position < 0.1 { score *= 0.85 }
        else if position > 0.9 { score *= 0.75 }
        else if position >= 0.2 && position <= 0.8 { score *= 1.05 }

        if len < 400 { score *= 0.5 }
        if len < 200 { score *= 0.4 }
        return score
    }

    private static func extractLinkTextLength(_ html: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"<a[^>]*>([\s\S]*?)</a>"#, options: .caseInsensitive) else { return 0 }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var total = 0
        for m in matches {
            if m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: html) {
                total += HTMLUtils.stripTags(String(html[r])).count
            }
        }
        return total
    }

    private static func collectParagraphs(_ html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<p[^>]*>([\s\S]*?)</p>"#, options: .caseInsensitive) else { return [] }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var result: [String] = []
        for m in matches {
            if m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: html) {
                let text = HTMLUtils.stripTags(String(html[r])).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count >= 40 {
                    result.append(HTMLUtils.decodeEntities(text))
                }
            }
        }
        return result
    }

    private static func removeTagBlocks(_ html: String, tag: String) -> String {
        var result = html
        let pair = "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>"
        result = result.replacingOccurrences(of: pair, with: "", options: [.regularExpression, .caseInsensitive])
        let selfClosing = "<\(tag)\\b[^>]*/?>"
        result = result.replacingOccurrences(of: selfClosing, with: "", options: [.regularExpression, .caseInsensitive])
        return result
    }

    private static func extractBalancedTagContent(_ html: String, tag: String) -> String? {
        let openPattern = "<\(tag)\\b[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: openPattern, options: .caseInsensitive) else { return nil }
        let ns = html as NSString
        let opens = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var best: String?
        var bestLen = 0
        for open in opens {
            guard let openRange = Range(open.range, in: html) else { continue }
            if let block = extractBalancedFromOpen(html, openEnd: openRange.upperBound, tag: tag) {
                let len = HTMLUtils.stripTags(block).count
                if len > bestLen {
                    bestLen = len
                    best = block
                }
            }
        }
        return best
    }

    private static func extractBalancedFromOpen(_ html: String, openEnd: String.Index, tag: String) -> String? {
        var depth = 1
        let search = String(html[openEnd...])
        let pattern = "<(/?)\(tag)\\b[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = search as NSString
        let matches = regex.matches(in: search, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            guard let full = Range(m.range, in: search),
                  let slashRange = Range(m.range(at: 1), in: search) else { continue }
            let isClose = !search[slashRange].isEmpty
            let token = String(search[full])
            if token.hasSuffix("/>") { continue }
            if isClose {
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

    private static func firstMatchRange(_ pattern: String, in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Range(m.range, in: text)
    }

    private static func cleanContentHTML(_ html: String, baseURL: URL) -> String {
        var work = html
        for tag in ["script", "style", "noscript", "iframe", "button", "input", "select", "textarea"] {
            work = removeTagBlocks(work, tag: tag)
        }
        // 去掉文内广告 / 会员推广块（CarNewsChina 等）
        work = removeBlocksWithClassTokens(work, tokens: [
            "ad__horizontal", "ad__in_article", "adsbygoogle", "ad-slot",
            "membership", "become-member", "newsletter-signup",
            "content__membership", "subscribe-box",
            // Foreign Affairs：订阅墙/弹层；勿用裸 "paywall"（会误删 paywall-content 正文）
            "paywall-free-article", "paywall-modal", "paywall-overlay",
            "js--fa-overlay", "newsletter-backdrop", "article-tools"
        ])
        // BBC 中文等：正文中间插入的「熱讀 / 热读」推荐列表
        work = stripInlineRecommendationBlocks(work)
        // 去掉仅含空白的标签与连续空段落，减少阅读页大片留白
        work = work.replacingOccurrences(
            of: #"<p[^>]*>\s*(?:&nbsp;|\u{00A0}|\s)*\s*</p>"#,
            with: "",
            options: .regularExpression
        )
        work = work.replacingOccurrences(
            of: #"<div[^>]*>\s*(?:&nbsp;|\u{00A0}|\s)*\s*</div>"#,
            with: "",
            options: .regularExpression
        )
        work = work.replacingOccurrences(
            of: #"<span[^>]*>\s*(?:&nbsp;|\u{00A0}|\s)*\s*</span>"#,
            with: "",
            options: .regularExpression
        )
        work = work.replacingOccurrences(
            of: #"(?:<br\s*/?\s*>\s*){3,}"#,
            with: "<br><br>",
            options: .regularExpression
        )
        // 追踪像素 / 极小占位图
        work = work.replacingOccurrences(
            of: #"<img[^>]*(?:width=[\"']1[\"']|height=[\"']1[\"']|fly-images)[^>]*/?>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        work = promoteLazyAndSrcsetImages(work)
        work = promoteAnchoredFullImages(work)
        work = promotePictureSourceImages(work)
        work = absolutizeAttributes(work, attr: "src", baseURL: baseURL)
        work = absolutizeAttributes(work, attr: "href", baseURL: baseURL)
        // 去掉模糊占位 / 同图清晰+模糊双份（Visual Capitalist 等）
        work = dedupeArticleImages(work)
        work = HTMLUtils.decodeEntities(work)
        work = work.replacingOccurrences(of: #"\n{3,}"# , with: "\n\n", options: .regularExpression)
        return work.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 同一逻辑图只保留最高质量一张：去掉 LQIP/模糊占位与尺寸变体重复
    private static func dedupeArticleImages(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) else {
            return html
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }

        // 收集 (NSRange location, score, key, isPlaceholder)
        var scored: [(loc: Int, len: Int, score: Int, key: String, placeholder: Bool)] = []
        for m in matches {
            let tag = ns.substring(with: m.range)
            let src = imageSrc(from: tag) ?? ""
            let key = imageDedupeKey(src)
            let score = imageQualityScore(tag: tag, src: src)
            let ph = isLowQualityPlaceholderImage(tag)
            scored.append((m.range.location, m.range.length, score, key.isEmpty ? "loc-\(m.range.location)" : key, ph))
        }

        // 每 key 保留最高分且非强占位
        var bestLoc: [String: Int] = [:]
        var bestScore: [String: Int] = [:]
        for item in scored {
            if item.placeholder && item.score < 40 { continue }
            if let prev = bestScore[item.key], prev >= item.score { continue }
            bestScore[item.key] = item.score
            bestLoc[item.key] = item.loc
        }
        // 若全部被当成占位丢掉，至少保留得分最高的一张（图表站首图）
        if bestLoc.isEmpty, let top = scored.max(by: { $0.score < $1.score }) {
            bestLoc[top.key] = top.loc
            bestScore[top.key] = top.score
        }
        let keepLocs = Set(bestLoc.values)

        var result = html
        for m in matches.reversed() {
            let loc = m.range.location
            guard let r = Range(m.range, in: result) else { continue }
            let tag = String(result[r])
            // 已选中的保留；未选中且为占位则删；未选中但非占位且同 key 已有更好图则删
            let shouldDrop = !keepLocs.contains(loc)
            if shouldDrop {
                result.replaceSubrange(r, with: "")
            } else if isLowQualityPlaceholderImage(tag), keepLocs.count > 1 {
                // 多图时仍可丢掉明确占位
                result.replaceSubrange(r, with: "")
            }
        }
        return result
    }

    /// `<a href="full.jpg"><img src="thumb.jpg"></a>` → 用链接大图替换 img src
    private static func promoteAnchoredFullImages(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"<a\b[^>]*href=["']([^"']+\.(?:jpg|jpeg|png|webp|gif)(?:\?[^"']*)?)["'][^>]*>\s*(<img\b[^>]*>)"#,
            options: [.caseInsensitive]
        ) else { return html }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed()
        var result = html
        for m in matches {
            guard m.numberOfRanges >= 3,
                  let hrefR = Range(m.range(at: 1), in: result),
                  let imgR = Range(m.range(at: 2), in: result) else { continue }
            let href = String(result[hrefR])
            let imgTag = String(result[imgR])
            let current = imageSrc(from: imgTag) ?? ""
            // 仅当链接图明显更清晰，或当前 src 是占位时替换
            let hrefScore = imageQualityScore(tag: imgTag, src: href)
            let curScore = imageQualityScore(tag: imgTag, src: current)
            guard hrefScore >= curScore || isLowQualityPlaceholderImage(imgTag) || current.isEmpty else { continue }
            var out = imgTag
            if let re = try? NSRegularExpression(pattern: #"\s+src=["'][^"']*["']"#, options: .caseInsensitive) {
                out = re.stringByReplacingMatches(
                    in: out,
                    range: NSRange(location: 0, length: (out as NSString).length),
                    withTemplate: ""
                )
            }
            if out.lowercased().hasPrefix("<img") {
                out = "<img src=\"\(href)\"" + out.dropFirst(4)
            }
            result.replaceSubrange(imgR, with: out)
        }
        return result
    }

    /// `<picture><source srcset="...">` 提升到内部 `<img src>`
    private static func promotePictureSourceImages(_ html: String) -> String {
        guard let picRe = try? NSRegularExpression(
            pattern: #"<picture\b[^>]*>([\s\S]*?)</picture>"#,
            options: .caseInsensitive
        ) else { return html }
        let ns = html as NSString
        let matches = picRe.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed()
        var result = html
        for m in matches {
            guard let full = Range(m.range, in: result),
                  m.numberOfRanges >= 2,
                  let innerR = Range(m.range(at: 1), in: result) else { continue }
            let inner = String(result[innerR])
            var best: String?
            if let srcset = matchFirst(#"<source\b[^>]*srcset=["']([^"']+)["']"#, in: inner) {
                best = bestURLFromSrcset(srcset)
            }
            if best == nil, let srcset = matchFirst(#"<img\b[^>]*srcset=["']([^"']+)["']"#, in: inner) {
                best = bestURLFromSrcset(srcset)
            }
            guard let url = best, !url.isEmpty else { continue }
            if let imgRange = firstMatchRange(#"<img\b[^>]*>"#, in: String(result[full])) {
                // imgRange is relative to picture substring — re-promote via string replace on picture block
                var block = String(result[full])
                if let imgTagRange = firstMatchRange(#"<img\b[^>]*>"#, in: block) {
                    var tag = String(block[imgTagRange])
                    if let re = try? NSRegularExpression(pattern: #"\s+src=["'][^"']*["']"#, options: .caseInsensitive) {
                        tag = re.stringByReplacingMatches(
                            in: tag,
                            range: NSRange(location: 0, length: (tag as NSString).length),
                            withTemplate: ""
                        )
                    }
                    if tag.lowercased().hasPrefix("<img") {
                        tag = "<img src=\"\(url)\"" + tag.dropFirst(4)
                    }
                    block.replaceSubrange(imgTagRange, with: tag)
                    result.replaceSubrange(full, with: block)
                }
            }
        }
        return result
    }

    private static func imageSrc(from tag: String) -> String? {
        let pat = #"src=[\"']([^\"']+)[\"']"#
        guard let re = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) else { return nil }
        let ns = tag as NSString
        guard let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: tag) else { return nil }
        return String(tag[r])
    }

    private static func imageSrcs(in html: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) else { return [] }
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            imageSrc(from: ns.substring(with: m.range))
        }
    }

    /// 归一化后用于判重：去 query、WP 尺寸后缀、Shareable/-share 社交裁切后缀（与完整图视为同一张）
    private static func imageDedupeKey(_ src: String) -> String {
        guard var url = URL(string: src) else {
            return src.lowercased()
        }
        // 去掉尺寸相关 query
        if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.query = nil
            comps.fragment = nil
            if let u = comps.url { url = u }
        }
        var path = url.path.lowercased()
        path = path.replacingOccurrences(
            of: #"-\d{2,4}x\d{2,4}(?=\.)"#,
            with: "",
            options: .regularExpression
        )
        path = path.replacingOccurrences(of: "-scaled", with: "")
        path = path.replacingOccurrences(of: "-rotated", with: "")
        // Shareable / -share / _shareable_Sep24 与完整图同一逻辑图
        path = path.replacingOccurrences(
            of: #"[_-]shareable[a-z0-9_-]*(?=\.)"#,
            with: "",
            options: .regularExpression
        )
        path = path.replacingOccurrences(
            of: #"[_-]share(?=\.)"#,
            with: "",
            options: .regularExpression
        )
        return (url.host?.lowercased() ?? "") + path
    }

    /// Visual Capitalist 等站点把完整长图裁成横向分享图（`_Shareable` / `-share` / `_shareable_Sep24`）
    private static func isShareableCroppedImage(_ src: String) -> Bool {
        let lower = src.lowercased()
        if lower.contains("_shareable") || lower.contains("-shareable") { return true }
        if lower.contains("_share.") || lower.contains("-share.") { return true }
        if lower.contains("shareable.webp") || lower.contains("shareable.jpg")
            || lower.contains("shareable.png") || lower.contains("shareable.jpeg") {
            return true
        }
        return false
    }

    /// 生成候选完整图 URL 列表（去 Shareable 后缀；可选换扩展名），不保证可访问
    /// 例：Foo_Shareable-1.webp → Foo.webp；Foo_shareable_Sep24.webp → Foo.webp；Foo-share.webp → Foo.webp
    private static func candidateFullChartImageURLs(_ src: String) -> [String] {
        guard isShareableCroppedImage(src) else { return [] }
        let patterns = [
            // _Shareable / -shareable / _shareable_Sep24 / -shareable1
            #"(?i)[_-]shareable[a-z0-9_-]*(?=\.(?:webp|jpe?g|png|gif))"#,
            // VCOC-…-share.webp（避免匹配 shared）
            #"(?i)[_-]share(?=\.(?:webp|jpe?g|png|gif))"#
        ]
        var bases: [String] = []
        for pat in patterns {
            guard let re = try? NSRegularExpression(pattern: pat, options: []) else { continue }
            let range = NSRange(location: 0, length: (src as NSString).length)
            let rewritten = re.stringByReplacingMatches(in: src, range: range, withTemplate: "")
            if rewritten != src, rewritten.lowercased().hasPrefix("http") {
                bases.append(rewritten)
            }
        }
        // 去重并补充常见扩展名变体（webp↔jpg）
        var out: [String] = []
        var seen = Set<String>()
        for b in bases {
            for u in alternateImageExtensions(b) {
                if seen.insert(u).inserted { out.append(u) }
            }
        }
        return out
    }

    private static func candidateFullChartImageURL(_ src: String) -> String? {
        candidateFullChartImageURLs(src).first
    }

    /// 同一路径换 webp/jpg/png 扩展，提高命中完整图概率
    private static func alternateImageExtensions(_ url: String) -> [String] {
        var list = [url]
        let lower = url.lowercased()
        let exts = ["webp", "jpg", "jpeg", "png"]
        guard let dot = lower.lastIndex(of: ".") else { return list }
        let base = String(url[..<dot])
        let current = String(lower[lower.index(after: dot)...])
        for e in exts where e != current {
            list.append(base + "." + e)
        }
        return list
    }

    /// 同步路径保留原 URL，避免把可访问的 Shareable 改写成 404（部分文章只有 Shareable 公网文件）
    private static func preferFullChartImageURL(_ src: String) -> String {
        src
    }

    /// 探测完整图是否可访问：有则用完整图，没有（404/失败）才保留裁剪的 Shareable
    private static func resolveFullChartImageURL(_ src: String) async -> String {
        let candidates = candidateFullChartImageURLs(src)
        guard !candidates.isEmpty else { return src }
        let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            // 1) HEAD
            do {
                var head = URLRequest(url: url, timeoutInterval: 6)
                head.httpMethod = "HEAD"
                head.setValue(ua, forHTTPHeaderField: "User-Agent")
                head.setValue("image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                let (_, response) = try await LimitedURLSession.data(for: head, limit: ResponseSizeLimit.small)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return candidate
                }
            } catch { /* 继续 */ }
            // 2) Range GET
            do {
                var get = URLRequest(url: url, timeoutInterval: 8)
                get.httpMethod = "GET"
                get.setValue(ua, forHTTPHeaderField: "User-Agent")
                get.setValue("image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                get.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                let (_, response) = try await LimitedURLSession.data(for: get, limit: ResponseSizeLimit.fullContent)
                if let http = response as? HTTPURLResponse,
                   (200...299).contains(http.statusCode) || http.statusCode == 206 {
                    return candidate
                }
            } catch { /* 下一候选 */ }
        }
        return src
    }

    private static func imageQualityScore(tag: String, src: String) -> Int {
        var score = 50
        let lower = src.lowercased()
        let tagLower = tag.lowercased()
        if lower.contains("blur") || lower.contains("lqip") || lower.contains("placeholder") { score -= 40 }
        if lower.contains("data:image") { score -= 50 }
        if lower.contains("/thumb") || lower.contains("_thumb") { score -= 20 }
        // 社交裁切图（Visual Capitalist Shareable 等）大幅降权，优先完整长图
        if isShareableCroppedImage(src) { score -= 70 }
        // WP 尺寸后缀
        if let re = try? NSRegularExpression(pattern: #"-(\d{2,4})x(\d{2,4})\."#, options: []),
           let m = re.firstMatch(in: src, range: NSRange(location: 0, length: (src as NSString).length)),
           m.numberOfRanges >= 3 {
            let ns = src as NSString
            let w = Int(ns.substring(with: m.range(at: 1))) ?? 0
            score += min(w / 20, 40)
        } else {
            score += 25 // 无尺寸后缀通常是原图
        }
        if let w = Int(matchFirst(#"width=[\"'](\d+)"#, in: tag) ?? ""), w > 0 {
            score += min(w / 30, 30)
        }
        if tagLower.contains("srcset") { score += 5 }
        if lower.contains("?w=") || lower.contains("&w=") {
            if let wStr = matchFirst(#"[?&]w=(\d+)"#, in: src), let w = Int(wStr) {
                score += min(w / 30, 30)
                if w <= 40 { score -= 35 }
            }
        }
        // Substack CDN：路径内 w_1456 / w_2400
        if let cdnW = widthFromCDNPath(src) {
            score += min(cdnW / 30, 40)
            if cdnW <= 48 { score -= 35 }
        }
        // 明显残缺的 srcset 碎片（无 scheme）降权
        if !lower.hasPrefix("http") { score -= 80 }
        return score
    }

    private static func isLowQualityPlaceholderImage(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        if lower.contains("data:image") { return true }
        if lower.contains("placeholder") || lower.contains("lqip") { return true }
        if lower.contains("blur") && (lower.contains("thumb") || lower.contains("preview")) { return true }
        if let src = imageSrc(from: tag)?.lowercased() {
            if src.contains("1x1") || src.contains("blank.gif") || src.contains("pixel") { return true }
            if src.contains("blur") || src.contains("lqip") { return true }
            if let wStr = matchFirst(#"[?&]w=(\d+)"#, in: src), let w = Int(wStr), w <= 48 {
                return true
            }
            // 极小 WP 缩略图
            if let re = try? NSRegularExpression(pattern: #"-(\d{2,3})x(\d{2,3})\."#, options: []),
               let m = re.firstMatch(in: src, range: NSRange(location: 0, length: (src as NSString).length)),
               m.numberOfRanges >= 3 {
                let ns = src as NSString
                let w = Int(ns.substring(with: m.range(at: 1))) ?? 999
                let h = Int(ns.substring(with: m.range(at: 2))) ?? 999
                if w <= 80 || h <= 80 { return true }
            }
        }
        if let w = Int(matchFirst(#"width=[\"'](\d+)"#, in: tag) ?? ""), w > 0, w <= 8 { return true }
        if let h = Int(matchFirst(#"height=[\"'](\d+)"#, in: tag) ?? ""), h > 0, h <= 8 { return true }
        return false
    }

    /// 删除 class 含指定 token 的 div/section/aside 块（平衡标签）
    private static func removeBlocksWithClassTokens(_ html: String, tokens: [String]) -> String {
        guard !tokens.isEmpty else { return html }
        let tokenAlt = tokens.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let openPattern = "<(div|section|aside)([^>]*class=[\"'][^\"']*(?:" + tokenAlt + ")[^\"']*[\"'][^>]*)>"
        guard let regex = try? NSRegularExpression(pattern: openPattern, options: .caseInsensitive) else { return html }
        var work = html
        var guardCounter = 0
        while guardCounter < 40 {
            guardCounter += 1
            let ns = work as NSString
            guard let match = regex.firstMatch(in: work, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 2,
                  let tagRange = Range(match.range(at: 1), in: work),
                  let fullOpen = Range(match.range, in: work) else { break }
            let tag = String(work[tagRange])
            let openStart = fullOpen.lowerBound
            let afterOpen = fullOpen.upperBound
            if let inner = extractBalancedFromOpen(work, openEnd: afterOpen, tag: tag) {
                let contentEnd = work.index(afterOpen, offsetBy: inner.count)
                let closePattern = "</\(tag)>"
                if let close = work.range(of: closePattern, options: .caseInsensitive, range: contentEnd..<work.endIndex) {
                    work.removeSubrange(openStart..<close.upperBound)
                } else {
                    work.removeSubrange(openStart..<contentEnd)
                }
            } else {
                work.removeSubrange(fullOpen)
            }
        }
        return work
    }

    /// 去掉正文中间的推荐/热读块（BBC 中文 `data-e2e="recommendations-heading"` 等）
    private static func stripInlineRecommendationBlocks(_ html: String) -> String {
        var work = html
        // 1) 按 data-e2e / aria 标记整段 section/aside 移除
        let attrOpenPatterns = [
            #"<section\b[^>]*data-e2e=["']recommendations-heading["'][^>]*>"#,
            #"<section\b[^>]*aria-labelledby=["']recommendations-heading["'][^>]*>"#,
            #"<section\b[^>]*data-e2e=["']most-read["'][^>]*>"#,
            #"<section\b[^>]*data-testid=["']most-read["'][^>]*>"#,
            #"<aside\b[^>]*data-e2e=["']recommendations-heading["'][^>]*>"#,
            #"<div\b[^>]*data-e2e=["']recommendations-heading["'][^>]*>"#
        ]
        for pat in attrOpenPatterns {
            work = removeBalancedBlocksMatchingOpen(work, openPattern: pat)
        }
        // 2) 兜底：Skip 熱讀 … End of 熱讀 / 热读 包裹区（标签被改写时仍可切掉）
        let spanPatterns = [
            #"(?is)<(?:section|div|aside)\b[^>]*>[\s\S]{0,400}?Skip\s*(?:熱讀|热读)[\s\S]*?End of\s*(?:熱讀|热读)[\s\S]*?</(?:section|div|aside)>"#,
            #"(?is)<p[^>]*>\s*(?:End of\s*)?(?:熱讀|热读)\s*</p>"#,
            #"(?is)<a\b[^>]*>\s*Skip\s*(?:熱讀|热读)[^<]*</a>"#,
            #"(?is)<(?:h2|h3|strong|span)\b[^>]*>\s*(?:熱讀|热读)\s*</(?:h2|h3|strong|span)>"#
        ]
        for pat in spanPatterns {
            work = work.replacingOccurrences(of: pat, with: "", options: .regularExpression)
        }
        // 3) 孤立的 end-of-recommendations 锚点
        work = work.replacingOccurrences(
            of: #"<[^>]+id=["']end-of-recommendations["'][^>]*>[\s\S]*?</[^>]+>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return work
    }

    /// 匹配开标签后按同名标签平衡删除整块
    private static func removeBalancedBlocksMatchingOpen(_ html: String, openPattern: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: openPattern, options: .caseInsensitive) else {
            return html
        }
        var work = html
        var guardCounter = 0
        while guardCounter < 20 {
            guardCounter += 1
            let ns = work as NSString
            guard let match = regex.firstMatch(in: work, range: NSRange(location: 0, length: ns.length)),
                  let fullOpen = Range(match.range, in: work) else { break }
            let openTag = String(work[fullOpen])
            let tagName: String = {
                if openTag.lowercased().hasPrefix("<section") { return "section" }
                if openTag.lowercased().hasPrefix("<aside") { return "aside" }
                return "div"
            }()
            let openStart = fullOpen.lowerBound
            let afterOpen = fullOpen.upperBound
            if let inner = extractBalancedFromOpen(work, openEnd: afterOpen, tag: tagName) {
                let contentEnd = work.index(afterOpen, offsetBy: inner.count)
                let closePattern = "</\(tagName)>"
                if let close = work.range(of: closePattern, options: .caseInsensitive, range: contentEnd..<work.endIndex) {
                    work.removeSubrange(openStart..<close.upperBound)
                } else {
                    work.removeSubrange(openStart..<contentEnd)
                }
            } else {
                work.removeSubrange(fullOpen)
            }
        }
        return work
    }

    private static func absolutizeAttributes(_ html: String, attr: String, baseURL: URL) -> String {
        let realPat = "(" + attr + "=[\"'])([^\"']+)([\"'])"
        guard let regex = try? NSRegularExpression(pattern: realPat, options: .caseInsensitive) else { return html }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed()
        var result = html
        for m in matches {
            guard m.numberOfRanges >= 4,
                  let valRange = Range(m.range(at: 2), in: result),
                  let fullRange = Range(m.range, in: result) else { continue }
            let value = String(result[valRange])
            if value.hasPrefix("http://") || value.hasPrefix("https://") || value.hasPrefix("data:") || value.hasPrefix("#") {
                continue
            }
            if let absolute = URL(string: value, relativeTo: baseURL)?.absoluteString {
                let prefix = String(result[Range(m.range(at: 1), in: result)!])
                let suffix = String(result[Range(m.range(at: 3), in: result)!])
                result.replaceSubrange(fullRange, with: "\(prefix)\(absolute)\(suffix)")
            }
        }
        return result
    }


    private static func isWordPressChartHost(_ host: String?) -> Bool {
        prefersWordPressREST(host)
    }

    /// 优先走 WP REST 的站点（HTML 门禁多或前端噪音大）
    private static func prefersWordPressREST(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        // hartpunkt.de 的 /wp-json 返回 401，走 HTML 选择器即可
        return host == "visualcapitalist.com"
            || host.hasSuffix(".visualcapitalist.com")
            || host == "voronoiapp.com"
            || host.hasSuffix(".voronoiapp.com")
            || host == "spacenews.com"
            || host.hasSuffix(".spacenews.com")
    }

    /// 按 slug 拉 WP REST：`/wp-json/wp/v2/posts?slug=...&_embed=1`
    private static func fetchWordPressBySlug(pageURL: URL) async -> Extracted? {
        let path = pageURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty else { return nil }
        // /cp/slug/ 或 /year/month/slug/ → 取最后一段
        let slug = path.split(separator: "/").last.map(String.init) ?? path
        guard !slug.isEmpty, slug != "cp" else { return nil }
        guard var comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = "/wp-json/wp/v2/posts"
        comps.queryItems = [
            URLQueryItem(name: "slug", value: slug),
            URLQueryItem(name: "_embed", value: "1")
        ]
        comps.fragment = nil
        guard let apiURL = comps.url else { return nil }

        var request = URLRequest(url: apiURL, timeoutInterval: 18)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(pageURL.absoluteString, forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await LimitedURLSession.data(for: request, limit: ResponseSizeLimit.fullContent)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let obj = arr.first else { return nil }
            var contentHTML = (obj["content"] as? [String: Any])?["rendered"] as? String ?? ""
            let title: String? = {
                if let t = obj["title"] as? [String: Any], let rendered = t["rendered"] as? String {
                    return HTMLUtils.stripTags(rendered).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return nil
            }()
            // 特色图 / Jetpack 图：图表站正文常依赖首图（始终尽量前置）
            if let featured = featuredImageURL(fromWordPress: obj) {
                let featuredKey = imageDedupeKey(featured)
                let existingKeys = imageSrcs(in: contentHTML).map { imageDedupeKey($0) }
                if featuredKey.isEmpty || !existingKeys.contains(featuredKey) {
                    contentHTML = "<p><img src=\"" + featured + "\" alt=\"\"></p>\n" + contentHTML
                }
            }
            // 附图：_embedded 里可能还有更多 media
            if isWordPressChartHost(pageURL.host),
               let emb = obj["_embedded"] as? [String: Any] {
                var extra: [String] = []
                if let media = emb["wp:featuredmedia"] as? [[String: Any]] {
                    for m in media {
                        if let u = m["source_url"] as? String { extra.append(u) }
                    }
                }
                // 部分主题把图挂在 content.rendered 外的 meta
                for u in extra {
                    let key = imageDedupeKey(u)
                    let existing = imageSrcs(in: contentHTML).map { imageDedupeKey($0) }
                    if !key.isEmpty, !existing.contains(key) {
                        contentHTML += "\n<p><img src=\"\(u)\" alt=\"\"></p>"
                    }
                }
            }
            // 正文里再扫一遍 figure/img 懒加载字段与锚点大图
            contentHTML = promoteLazyAndSrcsetImages(contentHTML)
            contentHTML = promoteAnchoredFullImages(contentHTML)
            contentHTML = promotePictureSourceImages(contentHTML)
            guard !contentHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var cleaned = cleanContentHTML(contentHTML, baseURL: pageURL)
            if isWordPressChartHost(pageURL.host) {
                cleaned = sanitizeVisualCapitalistBody(cleaned)
                cleaned = await upgradeShareableImagesInHTML(cleaned)
                cleaned = dedupeArticleImages(cleaned)
                // 仍无图时，用 featured / jetpack 图兜底（验证完整图，失败保留 Shareable）
                let imgs = cleaned.lowercased().components(separatedBy: "<img").count - 1
                if imgs < 1, let featured = featuredImageURL(fromWordPress: obj) {
                    let resolved = await resolveFullChartImageURL(featured)
                    cleaned = "<p><img src=\"\(resolved)\" alt=\"\"></p>\n" + cleaned
                }
            }
            let len = HTMLUtils.stripTags(cleaned).count
            let imgCount = cleaned.lowercased().components(separatedBy: "<img").count - 1
            // 图表文：允许正文偏短但有图
            guard len >= 80 || imgCount >= 1 else { return nil }
            return Extracted(title: title, content: cleaned)
        } catch {
            return nil
        }
    }

    private static func featuredImageURL(fromWordPress obj: [String: Any]) -> String? {
        var candidates: [String] = []
        if let jet = obj["jetpack_featured_media_url"] as? String, !jet.isEmpty {
            candidates.append(jet)
        }
        if let emb = obj["_embedded"] as? [String: Any],
           let media = emb["wp:featuredmedia"] as? [[String: Any]],
           let first = media.first {
            if let src = first["source_url"] as? String, !src.isEmpty {
                candidates.append(src)
            }
            if let details = first["media_details"] as? [String: Any],
               let sizes = details["sizes"] as? [String: Any] {
                for key in ["full", "large", "medium_large", "medium"] {
                    if let s = sizes[key] as? [String: Any],
                       let u = s["source_url"] as? String, !u.isEmpty {
                        candidates.append(u)
                    }
                }
            }
            // 部分主题把大图放在 guid
            if let guid = first["guid"] as? [String: Any],
               let rendered = guid["rendered"] as? String, !rendered.isEmpty {
                candidates.append(rendered)
            }
        }
        if let yoast = obj["yoast_head_json"] as? [String: Any],
           let og = yoast["og_image"] as? [[String: Any]],
           let url = og.first?["url"] as? String, !url.isEmpty {
            candidates.append(url)
        }
        guard !candidates.isEmpty else { return nil }
        // 只在 API 返回的真实 URL 中选，不在此处合成可能 404 的去后缀路径；
        // 完整图升级由 async resolveFullChartImageURL 负责探测。
        let ranked = candidates
            .map { (url: $0, score: imageQualityScore(tag: "", src: $0)) }
            .sorted { $0.score > $1.score }
        return ranked.first?.url
    }

    /// 将 data-src / data-lazy-src / srcset 提升为可用的 src（取最大宽度）
    private static func promoteLazyAndSrcsetImages(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"<img\b[^>]*>"#,
            options: .caseInsensitive
        ) else { return html }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed()
        var result = html
        for m in matches {
            guard let range = Range(m.range, in: result) else { continue }
            let tag = String(result[range])
            let promoted = promoteSingleImageTag(tag)
            if promoted != tag {
                result.replaceSubrange(range, with: promoted)
            }
        }
        return result
    }

    private static func promoteSingleImageTag(_ tag: String) -> String {
        func attr(_ name: String) -> String? {
            let pat = name + #"=[\"']([^\"']+)[\"']"#
            guard let re = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) else { return nil }
            let ns = tag as NSString
            guard let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 2,
                  let r = Range(m.range(at: 1), in: tag) else { return nil }
            return String(tag[r])
        }
        let existingSrc = attr("src")
        let rawCandidates = [
            attr("data-full-url"),
            attr("data-full"),
            attr("data-large_image"),
            attr("data-large-file"),
            attr("data-original"),
            attr("data-original-src"),
            attr("data-src"),
            attr("data-lazy-src"),
            attr("data-lazy"),
            attr("data-url"),
            attr("data-echo"),
            attr("data-actualsrc"),
            attr("data-real-src"),
            attr("data-img-src"),
            attr("data-lazy-srcset").flatMap { bestURLFromSrcset($0) },
            bestURLFromSrcset(attr("data-srcset")),
            bestURLFromSrcset(attr("srcset")),
            existingSrc
        ].compactMap { $0 }.filter { !$0.isEmpty && !$0.hasPrefix("data:") }

        // 优先清晰大图：按质量分排序，避免 blur/LQIP 占第一位
        let candidates = rawCandidates.sorted { a, b in
            imageQualityScore(tag: tag, src: a) > imageQualityScore(tag: tag, src: b)
        }

        // 现有 src 若是 1x1 / placeholder，优先换掉
        let srcIsPlaceholder: Bool = {
            guard let s = existingSrc?.lowercased() else { return true }
            if s.contains("placeholder") || s.contains("data:image") || s.contains("blur") || s.contains("lqip") { return true }
            if s.contains("1x1") || s.contains("blank.gif") || s.contains("pixel") { return true }
            return false
        }()

        guard let best = candidates.first else { return tag }
        if let existingSrc, !srcIsPlaceholder,
           existingSrc.hasPrefix("http"),
           candidates.first == existingSrc {
            return tag
        }
        // 重写 src，保留其它属性（去掉空 src）
        var out = tag
        if let re = try? NSRegularExpression(pattern: #"\s+src=[\"'][^\"']*[\"']"#, options: .caseInsensitive) {
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "")
        }
        if out.lowercased().hasPrefix("<img") {
            out = "<img src=\"\(best)\"" + out.dropFirst(4)
        }
        return out
    }

    /// 解析 srcset，兼容 Substack 等「URL 路径内含逗号」的 CDN（不能简单按 `,` 切开）
    private static func bestURLFromSrcset(_ srcset: String?) -> String? {
        guard let srcset, !srcset.isEmpty else { return nil }
        var bestURL: String?
        var bestW = -1
        for (url, w) in parseSrcsetEntries(srcset) {
            if w >= bestW {
                bestW = w
                bestURL = url
            } else if bestURL == nil {
                bestURL = url
            }
        }
        return bestURL
    }

    /// 仅在「逗号 + 新的 http(s) URL」处切分；路径里的 `,w_424,c_limit` 不会被拆断
    private static func parseSrcsetEntries(_ srcset: String) -> [(url: String, width: Int)] {
        var chunks: [String] = []
        if let re = try? NSRegularExpression(pattern: #",\s*(?=https?://)"#, options: .caseInsensitive) {
            let ns = srcset as NSString
            var last = 0
            for m in re.matches(in: srcset, range: NSRange(location: 0, length: ns.length)) {
                let r = m.range
                guard r.location >= last else { continue }
                chunks.append(ns.substring(with: NSRange(location: last, length: r.location - last)))
                last = r.location + r.length
            }
            if last < ns.length {
                chunks.append(ns.substring(with: NSRange(location: last, length: ns.length - last)))
            }
        } else {
            chunks = srcset.split(separator: ",").map(String.init)
        }
        var out: [(String, Int)] = []
        out.reserveCapacity(chunks.count)
        for chunk in chunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // 描述符在末尾：`…jpeg 1456w` / `… 2x`
            let bits = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let first = bits.first, first.lowercased().hasPrefix("http") else { continue }
            var w = 0
            if bits.count >= 2 {
                let desc = bits[bits.count - 1].lowercased()
                if desc.hasSuffix("w"), let n = Int(desc.dropLast()) {
                    w = n
                } else if desc.hasSuffix("x"), let x = Double(desc.dropLast()) {
                    w = Int(x * 1000)
                }
            }
            // Substack / CDN 路径参数 w_2400
            if w == 0, let n = widthFromCDNPath(first) {
                w = n
            }
            out.append((first, w))
        }
        return out
    }

    /// 从 `...,w_1456,...` 或 `?w=1456` 提取宽度
    private static func widthFromCDNPath(_ url: String) -> Int? {
        if let re = try? NSRegularExpression(pattern: #"[?/,]w[_=](\d{2,5})"#, options: .caseInsensitive),
           let m = re.firstMatch(in: url, range: NSRange(location: 0, length: (url as NSString).length)),
           m.numberOfRanges >= 2 {
            let n = (url as NSString).substring(with: m.range(at: 1))
            return Int(n)
        }
        return nil
    }


    private static func matchFirst(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func countMatches(_ pattern: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }
}
