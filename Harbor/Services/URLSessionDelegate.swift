import Foundation

/// 共用的 URLSessionTaskDelegate：逐跳校验重定向，并在跨主机或 https→http 重定向时移除 Authorization。
/// 不改超时、User-Agent 回退等抓取行为。
final class RedirectValidatingDelegate: NSObject, URLSessionTaskDelegate {

    /// 公网策略：拒绝跳向私网地址
    let allowPrivateRedirect: Bool

    init(allowPrivateRedirect: Bool = false) {
        self.allowPrivateRedirect = allowPrivateRedirect
    }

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
}

extension NetworkURLPolicy {
    /// 供 RedirectValidatingDelegate 使用：判断主机是否为私网/危险地址（仅 IP 字面量）
    static func isPrivateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".localhost") { return true }
        if h.hasSuffix(".local") { return true }
        if h == "0.0.0.0" { return true }
        if let ipv4 = parseIPv4(h) {
            return isPrivateIPv4(ipv4)
        }
        if isIPv6Literal(h) {
            return isPrivateIPv6Literal(h)
        }
        return false
    }
}
