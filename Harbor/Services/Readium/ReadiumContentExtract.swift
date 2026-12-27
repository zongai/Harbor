import Foundation
import ReadiumShared

/// E5：从 EPUB 资源提取纯文本（不依赖 ContentService 细节，避免 API 漂移）。
/// 正式翻译管线仍走旧 `BookTranslationService`；此处供 Readium 原型预览与后续对接。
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
        for link in publication.readingOrder.prefix(maxResources) {
            guard total < maxChars else { break }
            let href = link.url().string
            guard let resource = publication.get(link) else { continue }
            do {
                let data = try await resource.read().get()
                guard let html = String(data: data, encoding: .utf8)
                        ?? String(data: data, encoding: .utf16) else { continue }
                let plain = stripHTML(html)
                guard !plain.isEmpty else { continue }
                let clipped: String
                if total + plain.count > maxChars {
                    clipped = String(plain.prefix(max(0, maxChars - total)))
                } else {
                    clipped = plain
                }
                total += clipped.count
                chunks.append(Chunk(href: href, text: clipped))
            } catch {
                continue
            }
        }
        return chunks
    }

    static func stripHTML(_ html: String) -> String {
        var s = html
        // 去掉 script/style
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
