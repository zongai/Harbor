import Foundation

/// EPUB 章节内相对图片路径解析：仅允许落在本书 `extracted` 目录内。
enum EPUBLocalImageResolver {
    /// - Parameters:
    ///   - src: img 的 src（相对路径、file://、或 data:image）
    ///   - chapterHref: OPF 中的章节相对路径，如 `OEBPS/ch1.xhtml`
    ///   - bookDirectory: `BookLibrary.bookDirectory`（内含 `extracted/`）
    /// - Returns: 可加载的 file URL 或 data URL；越界返回 nil
    static func resolve(src: String, chapterHref: String, bookDirectory: URL) -> URL? {
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("data:image") {
            return URL(string: trimmed)
        }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if trimmed.lowercased().hasPrefix("file://"), let u = URL(string: trimmed) {
            return sandboxFileURL(u, bookDirectory: bookDirectory)
        }

        let extracted = bookDirectory.appendingPathComponent("extracted", isDirectory: true)
        let chapterDir = chapterDirectory(href: chapterHref)
        let joined = normalizeRelative(baseDir: chapterDir, relative: trimmed)
        guard !joined.isEmpty else { return nil }

        // 路径遍历防护
        let segments = joined.split(separator: "/").map(String.init)
        guard !segments.contains("..") else { return nil }

        var fileURL = extracted
        for s in segments {
            guard s != "." && !s.isEmpty else { continue }
            fileURL = fileURL.appendingPathComponent(s, isDirectory: false)
        }
        return sandboxFileURL(fileURL, bookDirectory: bookDirectory)
    }

    /// 章节文件所在目录（相对 extracted），如 `OEBPS/ch1.xhtml` → `OEBPS`
    static func chapterDirectory(href: String) -> String {
        let canonical = href.replacingOccurrences(of: "\\", with: "/")
        if let range = canonical.range(of: "/", options: .backwards) {
            return String(canonical[..<range.lowerBound])
        }
        return ""
    }

    /// 将 baseDir + relative 合并并去掉 `.` / `..`（越界产生 `..` 则返回空）
    static func normalizeRelative(baseDir: String, relative: String) -> String {
        var parts: [String] = []
        if !baseDir.isEmpty {
            parts.append(contentsOf: baseDir.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." })
        }
        let rel = relative.replacingOccurrences(of: "\\", with: "/")
        // 去掉 query / fragment
        let pathOnly = rel.split(separator: "#", maxSplits: 1).first
            .flatMap { $0.split(separator: "?", maxSplits: 1).first }
            .map(String.init) ?? rel
        for seg in pathOnly.split(separator: "/").map(String.init) {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." {
                if parts.isEmpty { return "" } // 试图逃出根
                parts.removeLast()
            } else {
                parts.append(seg)
            }
        }
        return parts.joined(separator: "/")
    }

    /// 文件必须仍在 extracted 下
    static func sandboxFileURL(_ url: URL, bookDirectory: URL) -> URL? {
        let extracted = bookDirectory.appendingPathComponent("extracted", isDirectory: true)
            .standardizedFileURL
        let target = url.standardizedFileURL
        let rootPath = extracted.path
        let filePath = target.path
        guard filePath == rootPath || filePath.hasPrefix(rootPath + "/") else {
            return nil
        }
        // 允许目标尚未落盘（测试解析）；存在性由加载侧处理
        return target
    }
}
