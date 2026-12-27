import Foundation
import WebKit

/// 用 WKContentRuleList 阻止书内远程请求（E1 安全门槛）
enum EPUBRemoteRequestBlocker {
    static let listIdentifier = "harbor.epub.block-remote"

    /// 阻止 http/https 子资源（保留 about:blank / 自定义 scheme）
    static var ruleListJSON: String {
        let rules: [[String: Any]] = [
            [
                "trigger": [
                    "url-filter": "https?://.*",
                    "resource-type": ["image", "style-sheet", "script", "font", "media", "raw", "document", "popup", "svg-document"]
                ],
                "action": ["type": "block"]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [])
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    static func install(into configuration: WKWebViewConfiguration) async {
        guard let store = WKContentRuleListStore.default() else {
            #if DEBUG
            print("EPUBRemoteRequestBlocker: WKContentRuleListStore.default() is nil")
            #endif
            return
        }
        do {
            let list: WKContentRuleList
            if let existing = try await store.contentRuleList(forIdentifier: listIdentifier) {
                list = existing
            } else if let compiled = try await store.compileContentRuleList(
                forIdentifier: listIdentifier,
                encodedContentRuleList: ruleListJSON
            ) {
                list = compiled
            } else {
                return
            }
            await MainActor.run {
                configuration.userContentController.add(list)
            }
        } catch {
            #if DEBUG
            print("EPUBRemoteRequestBlocker install failed: \(error)")
            #endif
        }
    }
}
