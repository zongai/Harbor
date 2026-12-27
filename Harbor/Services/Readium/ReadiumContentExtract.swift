import Foundation
import ReadiumShared

/// E5：文本提取脚手架。
/// - 优先从本地 `Books/{id}/extracted` HTML 抽正文（与经典解析共用解压结果）
/// - 回退：Publication.readingOrder 元数据列表
enum ReadiumContentExtract {
    struct Chunk: Sendable {
        var href: String
        var text: String
    }

    /// 从书目录已解压 HTML 提取纯文本。
    static func extractFromBookDirectory(
        bookID: UUID,
        maxFiles: Int = 40,
        maxChars: Int = 120_000
    ) -> [Chunk] {
        let root = AppStorageEnvironment.fileRoot
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
            .appendingPathComponent("extracted", isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }

        var htmlFiles: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let ext = url.pathExtension.lowercased()
                if ext == "html" || ext == "xhtml" || ext == "htm" {
                    htmlFiles.append(url)
                }
            }
        }
        htmlFiles.sort { $0.path < $1.path }

        var chunks: [Chunk] = []
        var total = 0
        for url in htmlFiles.prefix(maxFiles) {
            guard total < maxChars else { break }
            guard let data = try? Data(contentsOf: url),
                  let html = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .utf16) else { continue }
            let plain = stripHTML(html)
            guard !plain.isEmpty else { continue }
            let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
            let clipped: String
            if total + plain.count > maxChars {
                clipped = String(plain.prefix(max(0, maxChars - total)))
            } else {
                clipped = plain
            }
            total += clipped.count
            chunks.append(Chunk(href: rel, text: clipped))
        }
        return chunks
    }

    static func extractPlainText(
        from publication: Publication,
        maxResources: Int = 30,
        maxChars: Int = 120_000
    ) async -> [Chunk] {
        var chunks: [Chunk] = []
        var total = 0
        let title = publication.metadata.title ?? ""
        let authors = publication.metadata.authors.map(\.name).joined(separator: ", ")
        let header = [
            title.isEmpty ? nil : "标题：\(title)",
            authors.isEmpty ? nil : "作者：\(authors)",
            "阅读顺序资源数：\(publication.readingOrder.count)"
        ].compactMap { $0 }.joined(separator: "\n")
        chunks.append(Chunk(href: "meta", text: header))
        total += header.count

        for link in publication.readingOrder.prefix(maxResources) {
            guard total < maxChars else { break }
            let href = link.url().string
            let label = link.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let line: String
            if let label, !label.isEmpty {
                line = "\(label) — \(href)"
            } else {
                line = href
            }
            chunks.append(Chunk(href: href, text: line))
            total += line.count
        }
        return chunks
    }

    static func stripHTML(_ html: String) -> String {
        var s = html
        while let r = s.range(of: #"<script[^>]*>[\s\S]*?</script>"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        while let r = s.range(of: #"<style[^>]*>[\s\S]*?</style>"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        while let r = s.range(of: #"<[^>]+>"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
