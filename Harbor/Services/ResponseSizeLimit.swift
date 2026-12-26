import Foundation

/// 响应大小上限（R06）
enum ResponseSizeLimit {
    /// 正文抓取：5 MiB
    static let fullContent: Int64 = 5 * 1024 * 1024
    /// Feed XML：10 MiB（部分订阅源超过原 2 MiB）
    static let feedXML: Int64 = 10 * 1024 * 1024
    /// 评论：1 MiB
    static let comments: Int64 = 1 * 1024 * 1024
    /// 图片预取：2 MiB
    static let imagePrefetch: Int64 = 2 * 1024 * 1024
    /// EPUB 下载：50 MiB
    static let epubDownload: Int64 = 50 * 1024 * 1024
    /// OPDS 下载：200 MiB
    static let opdsDownload: Int64 = 200 * 1024 * 1024
    /// 翻译/AI API 响应：8 MiB
    static let apiResponse: Int64 = 8 * 1024 * 1024
    /// 通用小请求（图标等）：1 MiB
    static let small: Int64 = 1 * 1024 * 1024
}
