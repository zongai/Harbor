import Foundation

/// 响应超限专用错误（R06：不用 fileDoesNotExist）
struct ResponseSizeExceededError: Error, LocalizedError {
    let limit: Int64
    let actual: Int64?
    var errorDescription: String? {
        if let actual {
            return "响应大小 \(actual) 超过上限 \(limit) 字节"
        }
        return "响应大小超过上限 \(limit) 字节"
    }
}

/// 同时处理重定向校验与响应大小流式检查的委托
final class RedirectAndSizeDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate {

    let allowPrivateRedirect: Bool
    let sizeLimit: Int64?
    var accumulated: Int64 = 0
    private(set) var exceededLimit = false
    private(set) var contentLengthRejected = false

    init(allowPrivateRedirect: Bool = false, sizeLimit: Int64? = nil) {
        self.allowPrivateRedirect = allowPrivateRedirect
        self.sizeLimit = sizeLimit
    }

    /// 跨源（scheme/host/port 任一不同）或 https→http 时剥离敏感头
    static func stripSensitiveHeaders(from request: URLRequest, original: URLRequest?) -> URLRequest {
        var req = request
        guard let original, let oURL = original.url, let nURL = request.url else { return req }
        let oHost = (oURL.host ?? "").lowercased()
        let nHost = (nURL.host ?? "").lowercased()
        let oScheme = (oURL.scheme ?? "").lowercased()
        let nScheme = (nURL.scheme ?? "").lowercased()
        let oPort = oURL.port ?? (oScheme == "https" ? 443 : 80)
        let nPort = nURL.port ?? (nScheme == "https" ? 443 : 80)
        let crossOrigin = oHost != nHost || oScheme != nScheme || oPort != nPort
        let httpsToHttp = oScheme == "https" && nScheme == "http"
        if crossOrigin || httpsToHttp {
            for h in ["Authorization", "Cookie", "Proxy-Authorization"] {
                req.setValue(nil, forHTTPHeaderField: h)
            }
            if let headers = req.allHTTPHeaderFields {
                for key in headers.keys {
                    let lower = key.lowercased()
                    if lower.contains("api-key") || lower == "x-api-key" || lower.hasSuffix("-api-key")
                        || lower == "api_key" || lower == "x-goog-api-key" {
                        req.setValue(nil, forHTTPHeaderField: key)
                    }
                }
            }
        }
        return req
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var finalRequest = Self.stripSensitiveHeaders(from: request, original: task.originalRequest)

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

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let limit = sizeLimit,
           let http = response as? HTTPURLResponse {
            let len = http.expectedContentLength
            if len > 0, len > limit {
                contentLengthRejected = true
                exceededLimit = true
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard let limit = sizeLimit else { return }
        accumulated += Int64(data.count)
        if accumulated > limit {
            exceededLimit = true
            dataTask.cancel()
        }
    }
}

/// 带大小上限与重定向策略的 data 请求
struct LimitedURLSession {
    /// - Parameters:
    ///   - limit: 响应字节上限
    ///   - allowPrivateRedirect: 是否允许重定向到私网（OPDS 局域网）
    ///   - useSharedCookieStorage: 恢复 shared 的 Cookie/缓存行为
    static func data(
        for request: URLRequest,
        limit: Int64,
        allowPrivateRedirect: Bool = false,
        useSharedCookieStorage: Bool = true
    ) async throws -> (Data, URLResponse) {
        let delegate = RedirectAndSizeDelegate(allowPrivateRedirect: allowPrivateRedirect, sizeLimit: limit)
        let config = URLSessionConfiguration.ephemeral
        if useSharedCookieStorage {
            config.httpCookieStorage = HTTPCookieStorage.shared
            config.urlCache = URLCache.shared
            config.httpCookieAcceptPolicy = .always
        }
        config.timeoutIntervalForRequest = request.timeoutInterval > 0 ? request.timeoutInterval : 30
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if delegate.exceededLimit || delegate.contentLengthRejected {
                    continuation.resume(throwing: ResponseSizeExceededError(
                        limit: limit,
                        actual: delegate.accumulated > 0 ? delegate.accumulated : nil
                    ))
                    return
                }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: URLError(.unknown))
                    return
                }
                if Int64(data.count) > limit {
                    continuation.resume(throwing: ResponseSizeExceededError(limit: limit, actual: Int64(data.count)))
                    return
                }
                continuation.resume(returning: (data, response))
            }
            task.resume()
        }
    }
}
