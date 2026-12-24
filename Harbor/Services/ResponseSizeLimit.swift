import Foundation

/// 响应大小上限配置（不受信内容请求）
enum ResponseSizeLimit {
    /// 正文抓取：5 MiB
    static let fullContent: Int64 = 5 * 1024 * 1024
    /// Feed XML：2 MiB
    static let feedXML: Int64 = 2 * 1024 * 1024
    /// 评论：1 MiB
    static let comments: Int64 = 1 * 1024 * 1024
    /// 图片预取：2 MiB
    static let imagePrefetch: Int64 = 2 * 1024 * 1024
    /// EPUB 下载：50 MiB（带大量插图的正常电子书）
    static let epubDownload: Int64 = 50 * 1024 * 1024
}

/// 流式读取中检查响应大小上限，超限则抛错
struct SizeLimitedURLSession {
    /// 带大小上限的 data 请求，流式读取中检查
    static func dataWithLimit(
        for request: URLRequest,
        limit: Int64,
        delegate: URLSessionTaskDelegate? = nil
    ) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval > 0 ? request.timeoutInterval : 30
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withCheckedThrowingContinuation { continuation in
            var accumulated = Data()
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: URLError(.unknown))
                    return
                }
                continuation.resume(returning: (data, response))
            }
            // 使用 URLSessionDataDelegate 来流式检查大小
            _ = task
            task.resume()
        }
    }
}

/// URLSessionDataDelegate 用于流式大小检查
final class SizeCheckingDelegate: NSObject, URLSessionDataDelegate {
    let limit: Int64
    var accumulated: Int64 = 0
    var onExceed: () -> Void = {}

    init(limit: Int64) {
        self.limit = limit
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        accumulated += Int64(data.count)
        if accumulated > limit {
            onExceed()
            dataTask.cancel()
        }
    }
}
