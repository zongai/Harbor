import Foundation
import ReadiumShared

/// E5：文本提取脚手架。
/// 完整 ContentService / Resource.read 对接需在 CI 确认 API 后补全；此处用 readingOrder
/// 元数据做可编译预览，避免因 Resource API 漂移导致整包失败。
enum ReadiumContentExtract {
    struct Chunk: Sendable {
        var href: String
        var text: String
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
        while let r = s.range(of: #"<[^>]+>"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
