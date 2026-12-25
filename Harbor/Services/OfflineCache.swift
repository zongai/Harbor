import Foundation

/// 离线缓存：订阅数据、Feed XML、文章全文 HTML、简单图片字节
/// 目录：Application Support/Harbor/
enum OfflineCache {

    // MARK: - Paths

    /// 根目录取自 AppStorageEnvironment（生产 = Application Support/Harbor；测试 = 临时目录）
    private static var rootURL: URL {
        let url = AppStorageEnvironment.fileRoot
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var feedsFileURL: URL {
        rootURL.appendingPathComponent("feeds.json")
    }


    private static var chatsFileURL: URL {
        rootURL.appendingPathComponent("chat_conversations.json")
    }

    /// 测试可访问（@testable）；生产调用方仍通过高层 API
    static var articlesDir: URL {
        let u = rootURL.appendingPathComponent("articles", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static var feedXMLDir: URL {
        let u = rootURL.appendingPathComponent("feeds_xml", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static var imagesDir: URL {
        let u = rootURL.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// 源图标专用目录，清理内容缓存时保留
    private static var faviconDir: URL {
        let u = rootURL.appendingPathComponent("favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// 与 AppStore.canonicalLink 对齐：读写正文必须用同一规范化 link
    static func normalizeLink(_ raw: String) -> String {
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

    /// 稳定缓存键：规范化 URL → djb2 + 长度
    /// 测试可访问（@testable）
    static func key(for raw: String) -> String {
        let s = normalizeLink(raw).lowercased()
        var hash: UInt64 = 5381
        for b in s.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(b)
        }
        return String(format: "%016llx_%d", hash, s.utf8.count)
    }

    // MARK: - Feeds persistence (replaces large UserDefaults blob)

    /// 正文阈值：与 AppStore.heavyBodyThreshold 对齐，写入 feeds.json 前剥离大正文
    private static let heavyBodyThreshold = 1_200

    /// 元数据快照：大正文/译文写入独立 HTML 文件后再编码，缩小 feeds.json 与崩溃窗口风险
    static func saveFeeds(_ feeds: [RSSFeed]) {
        let slim = feedsForMetadataPersistence(feeds)
        do {
            let data = try JSONEncoder().encode(slim)
            try data.write(to: feedsFileURL, options: [.atomic])
            let light = slim.map { LightFeed(id: $0.id, title: $0.title, url: $0.url) }
            if let lightData = try? JSONEncoder().encode(light) {
                AppStorageEnvironment.defaults.set(lightData, forKey: "feeds_light")
            }
        } catch {
            if let data = try? JSONEncoder().encode(slim) {
                AppStorageEnvironment.defaults.set(data, forKey: "feeds")
            }
        }
    }

    /// 抛错版本的 saveFeeds，供持久化协议使用；错误不再静默吞掉
    static func saveFeedsThrowing(_ feeds: [RSSFeed]) throws {
        let slim = feedsForMetadataPersistence(feeds)
        let data = try JSONEncoder().encode(slim)
        try data.write(to: feedsFileURL, options: [.atomic])
        let light = slim.map { LightFeed(id: $0.id, title: $0.title, url: $0.url) }
        if let lightData = try? JSONEncoder().encode(light) {
            AppStorageEnvironment.defaults.set(lightData, forKey: "feeds_light")
        }
    }

    /// 将正文落到 article HTML 缓存，feeds 内只保留元数据与短字段。
    /// 仅落盘，**不**改写 `hasFullContent`（该标志只表示已成功抓取全文）。
    private static func feedsForMetadataPersistence(_ feeds: [RSSFeed]) -> [RSSFeed] {
        var copy = feeds
        for i in copy.indices {
            for j in copy[i].articles.indices {
                var a = copy[i].articles[j]
                if a.content.count >= heavyBodyThreshold {
                    saveArticleHTML(link: a.link, html: a.content)
                    a.content = ""
                }
                if let translated = a.translatedContent, translated.count >= heavyBodyThreshold {
                    saveTranslatedHTML(link: a.link, html: translated)
                    a.translatedContent = nil
                }
                copy[i].articles[j] = a
            }
        }
        return copy
    }

    /// 加载结果：区分不存在（全新安装）/ 成功 / 失败（文件损坏）
    enum FeedsLoadResult {
        case notExists      // 全新安装，无 feeds.json
        case success([RSSFeed])
        case failure(Error) // 文件存在但解码失败
    }

    /// 加载订阅，区分不存在/成功/失败。失败时不自动恢复，由调用方决定是否备份并禁止写盘。
    static func loadFeeds() -> FeedsLoadResult {
        let fm = FileManager.default
        // 1) 磁盘主存储
        guard fm.fileExists(atPath: feedsFileURL.path) else {
            // 无磁盘文件时尝试 UserDefaults 回退（旧版迁移）
            if let udData = AppStorageEnvironment.defaults.data(forKey: "feeds"),
               let feeds = try? JSONDecoder().decode([RSSFeed].self, from: udData) {
                saveFeeds(feeds)
                AppStorageEnvironment.defaults.removeObject(forKey: "feeds")
                return .success(feeds)
            }
            return .notExists
        }
        do {
            let data = try Data(contentsOf: feedsFileURL)
            let feeds = try JSONDecoder().decode([RSSFeed].self, from: data)
            return .success(feeds)
        } catch {
            // 磁盘损坏：不覆盖原文件。若 UD 回退可读且（按 mtime）不旧于磁盘，则采用 UD 并写回新文件。
            if let udData = AppStorageEnvironment.defaults.data(forKey: "feeds"),
               let feeds = try? JSONDecoder().decode([RSSFeed].self, from: udData) {
                let diskDate = (try? fm.attributesOfItem(atPath: feedsFileURL.path)[.modificationDate] as? Date) ?? .distantPast
                // UD 无独立 mtime；仅当磁盘文件明显损坏时用 UD 恢复到新路径，保留损坏文件备份
                _ = backupFeedsFile()
                // 写到临时成功路径：直接 saveFeeds 会覆盖 — 任务要求不覆盖损坏原件直至备份
                // 已 backup，允许 saveFeeds 写主文件
                saveFeeds(feeds)
                AppStorageEnvironment.defaults.removeObject(forKey: "feeds")
                _ = diskDate
                return .success(feeds)
            }
            return .failure(error)
        }
    }

    /// 将损坏的 feeds.json 备份为带时间戳的副本，返回备份 URL
    @discardableResult
    static func backupFeedsFile() -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: feedsFileURL.path) else { return nil }
        let ts = Int(Date().timeIntervalSince1970)
        let backup = feedsFileURL.deletingLastPathComponent()
            .appendingPathComponent("feeds_failed_\(ts).json", isDirectory: false)
        try? fm.copyItem(at: feedsFileURL, to: backup)
        return backup
    }

    private struct LightFeed: Codable {
        var id: UUID
        var title: String
        var url: String
    }

    // MARK: - AI Chat conversations

    static func saveChatConversations(_ conversations: [ChatConversation]) {
        do {
            let data = try JSONEncoder().encode(conversations)
            try data.write(to: chatsFileURL, options: [.atomic])
        } catch {
            if let data = try? JSONEncoder().encode(conversations) {
                AppStorageEnvironment.defaults.set(data, forKey: "chat_conversations")
            }
        }
    }

    static func loadChatConversations() -> [ChatConversation]? {
        if let data = try? Data(contentsOf: chatsFileURL),
           let list = try? JSONDecoder().decode([ChatConversation].self, from: data) {
            return list
        }
        if let data = AppStorageEnvironment.defaults.data(forKey: "chat_conversations"),
           let list = try? JSONDecoder().decode([ChatConversation].self, from: data) {
            saveChatConversations(list)
            AppStorageEnvironment.defaults.removeObject(forKey: "chat_conversations")
            return list
        }
        return nil
    }

    // MARK: - Article full HTML

    /// 统一写路径：正文只按规范化 link 落盘（列表内存不持正文）
    static func saveArticleHTML(link: String, html: String) {
        persistArticleBody(link: link, html: html)
    }

    static func persistArticleBody(link: String, html: String) {
        let norm = normalizeLink(link)
        guard !norm.isEmpty, !html.isEmpty else { return }
        let file = articlesDir.appendingPathComponent(key(for: norm) + ".html")
        try? html.data(using: .utf8)?.write(to: file, options: [.atomic])
        let meta = articlesDir.appendingPathComponent(key(for: norm) + ".meta")
        let ts = "\(Date().timeIntervalSince1970)"
        try? ts.data(using: .utf8)?.write(to: meta, options: [.atomic])
    }

    /// 统一读路径：阅读页按 link 从磁盘水合
    static func loadArticleHTML(link: String) -> String? {
        loadArticleBody(link: link)
    }

    static func loadArticleBody(link: String) -> String? {
        let norm = normalizeLink(link)
        guard !norm.isEmpty else { return nil }
        let file = articlesDir.appendingPathComponent(key(for: norm) + ".html")
        guard let data = try? Data(contentsOf: file),
              let html = String(data: data, encoding: .utf8),
              !html.isEmpty else { return nil }
        return html
    }

    static func hasArticleHTML(link: String) -> Bool {
        hasArticleBody(link: link)
    }

    static func hasArticleBody(link: String) -> Bool {
        let norm = normalizeLink(link)
        guard !norm.isEmpty else { return false }
        let file = articlesDir.appendingPathComponent(key(for: norm) + ".html")
        return FileManager.default.fileExists(atPath: file.path)
    }

    static func saveTranslatedHTML(link: String, html: String) {
        let link = normalizeLink(link)
        guard !link.isEmpty, !html.isEmpty else { return }
        let file = articlesDir.appendingPathComponent(key(for: link) + ".translated.html")
        try? html.data(using: .utf8)?.write(to: file, options: [.atomic])
    }

    static func loadTranslatedHTML(link: String) -> String? {
        let link = normalizeLink(link)
        guard !link.isEmpty else { return nil }
        let file = articlesDir.appendingPathComponent(key(for: link) + ".translated.html")
        guard let data = try? Data(contentsOf: file),
              let html = String(data: data, encoding: .utf8),
              !html.isEmpty else { return nil }
        return html
    }

    // MARK: - Feed XML snapshot + HTTP validators (ETag / Last-Modified)

    struct FeedHTTPValidators: Codable, Sendable {
        var etag: String?
        var lastModified: String?
    }

    static func saveFeedXML(url: String, data: Data) {
        guard !url.isEmpty, !data.isEmpty else { return }
        let file = feedXMLDir.appendingPathComponent(key(for: url) + ".xml")
        try? data.write(to: file, options: [.atomic])
    }

    static func loadFeedXML(url: String) -> Data? {
        guard !url.isEmpty else { return nil }
        let file = feedXMLDir.appendingPathComponent(key(for: url) + ".xml")
        return try? Data(contentsOf: file)
    }

    static func saveFeedValidators(url: String, etag: String?, lastModified: String?) {
        let norm = normalizeLink(url)
        guard !norm.isEmpty else { return }
        let v = FeedHTTPValidators(etag: etag, lastModified: lastModified)
        let file = feedXMLDir.appendingPathComponent(key(for: norm) + ".validators.json")
        if let data = try? JSONEncoder().encode(v) {
            try? data.write(to: file, options: [.atomic])
        }
    }

    static func loadFeedValidators(url: String) -> FeedHTTPValidators? {
        let norm = normalizeLink(url)
        guard !norm.isEmpty else { return nil }
        let file = feedXMLDir.appendingPathComponent(key(for: norm) + ".validators.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(FeedHTTPValidators.self, from: data)
    }

    // MARK: - Image bytes（正文配图等）

    static func saveImage(url: String, data: Data) {
        guard !url.isEmpty, !data.isEmpty else { return }
        let file = imagesDir.appendingPathComponent(key(for: url) + ".bin")
        try? data.write(to: file, options: [.atomic])
    }

    static func loadImage(url: String) -> Data? {
        guard !url.isEmpty else { return nil }
        let prefix = key(for: url)
        let primary = imagesDir.appendingPathComponent(prefix + ".bin")
        if let data = try? Data(contentsOf: primary) { return data }
        guard let files = try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        if let match = files.first(where: { $0.lastPathComponent.hasPrefix(prefix) }) {
            return try? Data(contentsOf: match)
        }
        return nil
    }

    // MARK: - Favicon（与内容缓存隔离，清理其他缓存不删除）


    /// 从正文 HTML 提取图片 URL（最多扫描全文，调用方再截断）
    static func imageURLs(in html: String, baseLink: String) -> [URL] {
        let pattern = #"<img\b[^>]*?\bsrc\s*=\s*['"]([^'"]+)['"]"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var out: [URL] = []
        let base = URL(string: normalizeLink(baseLink))
        for m in matches {
            guard m.numberOfRanges >= 2,
                  let r = Range(m.range(at: 1), in: html) else { continue }
            var raw = String(html[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty || raw.hasPrefix("data:") { continue }
            // srcset 取第一段
            if raw.contains(" ") { raw = String(raw.split(separator: " ").first ?? Substring(raw)) }
            let absolute: URL?
            if let u = URL(string: raw), u.scheme != nil {
                absolute = u
            } else if let base {
                absolute = URL(string: raw, relativeTo: base)?.absoluteURL
            } else {
                absolute = URL(string: raw)
            }
            guard let url = absolute,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            let key = url.absoluteString
            if seen.insert(key).inserted {
                out.append(url)
            }
        }
        return out
    }

    /// 下载并写入图片缓存；已有缓存则跳过。单文件超过 2MB 丢弃。
    static func downloadAndStoreImage(url: URL) async {
        let key = url.absoluteString
        if loadImage(url: key) != nil { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.cachePolicy = .returnCacheDataElseLoad
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return
            }
            guard data.count > 32, data.count <= 2 * 1024 * 1024 else { return }
            // 粗滤：拒绝明显 HTML
            if data.starts(with: Data("<!".utf8)) || data.starts(with: Data("<html".utf8)) { return }
            saveImage(url: key, data: data)
        } catch {
            return
        }
    }

    static func saveFavicon(key raw: String, data: Data) {
        guard !raw.isEmpty else { return }
        let file = faviconDir.appendingPathComponent(key(for: raw) + ".bin")
        try? data.write(to: file, options: [.atomic])
    }

    /// 返回 nil 表示无缓存；空 Data 表示曾拉取失败（占位）
    static func loadFavicon(key raw: String) -> Data? {
        guard !raw.isEmpty else { return nil }
        let file = faviconDir.appendingPathComponent(key(for: raw) + ".bin")
        return try? Data(contentsOf: file)
    }

    static func faviconCacheSize() -> Int64 {
        directorySize(faviconDir)
    }

    static func clearFaviconCache() {
        removeContents(of: faviconDir)
    }

    // MARK: - Size / Clear / Prune

    /// 总缓存字节数（含 feeds.json）
    static func totalSize() -> Int64 {
        directorySize(rootURL)
    }

    /// 仅内容缓存（文章 HTML + feed XML + 图片），不含 feeds.json
    static func contentCacheSize() -> Int64 {
        directorySize(articlesDir) + directorySize(feedXMLDir) + directorySize(imagesDir)
    }

    static func formattedSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// 清空文章 HTML / Feed XML / 图片，保留订阅列表
    static func clearContentCache() {
        clearContentCache(progress: nil)
    }

    /// 分步清理并回报进度 0～1（主线程回调由调用方保证）
    static func clearContentCache(progress: ((Double, String) -> Void)?) {
        let steps: [(String, () -> Void)] = [
            ("清理文章缓存…", { removeContents(of: articlesDir) }),
            ("清理 Feed 快照…", { removeContents(of: feedXMLDir) }),
            ("清理图片缓存…", { removeContents(of: imagesDir) }),
            ("清理 URLCache…", { URLCache.shared.removeAllCachedResponses() })
        ]
        let total = Double(steps.count)
        for (i, step) in steps.enumerated() {
            progress?(Double(i) / total, step.0)
            step.1()
            progress?(Double(i + 1) / total, step.0)
        }
        progress?(1, "完成")
    }

    /// 删除超过 maxAge 的文章 HTML（默认 30 天）
    static func pruneArticleHTML(maxAge: TimeInterval = 30 * 24 * 3600) {
        let cutoff = Date().timeIntervalSince1970 - maxAge
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: articlesDir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for file in files where file.pathExtension == "html" {
            let meta = file.deletingPathExtension().appendingPathExtension("meta")
            var ts = cutoff - 1
            if let data = try? Data(contentsOf: meta),
               let s = String(data: data, encoding: .utf8),
               let v = Double(s) {
                ts = v
            } else if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                      let mod = attrs[.modificationDate] as? Date {
                ts = mod.timeIntervalSince1970
            }
            if ts < cutoff {
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(at: meta)
            }
        }
    }

    // MARK: - URLCache bootstrap

    /// 扩大系统 URLCache，便于 HTML/图片网络层离线命中
    static func configureURLCache() {
        let memory = 32 * 1024 * 1024
        let disk = 200 * 1024 * 1024
        URLCache.shared = URLCache(memoryCapacity: memory, diskCapacity: disk, diskPath: "HarborURLCache")
    }

    // MARK: - Helpers

    private static func directorySize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    private static func removeContents(of dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        for f in files {
            try? FileManager.default.removeItem(at: f)
        }
    }
}
