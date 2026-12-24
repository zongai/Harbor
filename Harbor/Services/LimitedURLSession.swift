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

/// 同时处理重定向校验与响应大小流式检查的委托
final class RedirectAndSizeDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate {

    let allowPrivateRedirect: Bool
    let sizeLimit: Int64?
    var accumulated: Int64 = 0

    init(allowPrivateRedirect: Bool = false, sizeLimit: Int64? = nil) {
        self.allowPrivateRedirect = allowPrivateRedirect
        self.sizeLimit = sizeLimit
    }

    // MARK: - URLSessionTaskDelegate：逐跳校验重定向

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var finalRequest = request

        // 移除 Authorization：跨主机或 https→http 重定向时移除
        if let original = task.originalRequest,
           let originalHost = original.url?.host,
           let newHost = request.url?.host,
           originalHost.lowercased() != newHost.lowercased() {
            finalRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        } else if let original = task.originalRequest,
                  let originalScheme = original.url?.scheme?.lowercased(),
                  let newScheme = request.url?.scheme?.lowercased(),
                  originalScheme == "https", newScheme == "http" {
            finalRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }

        // 公网策略：拒绝跳向私网
        if !allowPrivateRedirect,
           let newURL = finalRequest.url,
           let host = newURL.host?.lowercased(), !host.isEmpty {
            if NetworkURLPolicy.isPrivateHost(host) {
                completionHandler(nil)
                return
            }
        }

        completionHandler(finalRequest)
    }

    // MARK: - URLSessionDataDelegate：流式检查响应大小

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard let limit = sizeLimit else { return }
        accumulated += Int64(data.count)
        if accumulated > limit {
            dataTask.cancel()
        }
    }
}

/// 带大小上限的 data 请求：使用独立会话 + 委托，流式读取中检查大小，超限取消
struct LimitedURLSession {
    /// 执行带大小上限的 data 请求
    static func data(
        for request: URLRequest,
        limit: Int64,
        allowPrivateRedirect: Bool = false
    ) async throws -> (Data, URLResponse) {
        let delegate = RedirectAndSizeDelegate(allowPrivateRedirect: allowPrivateRedirect, sizeLimit: limit)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval > 0 ? request.timeoutInterval : 30
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: URLError(.unknown))
                    return
                }
                // 响应头中的 expectedContentLength 也可提前拒绝
                if let http = response as? HTTPURLResponse,
                   let expected = http.allHeaderFields["Content-Length"] as? String,
                   let expectedLen = Int64(expected), expectedLen > limit {
                    continuation.resume(throwing: URLError(.fileDoesNotExist)) // 超限视为不可用
                    return
                }
                continuation.resume(returning: (data, response))
            }
            task.resume()
        }
    }
}
