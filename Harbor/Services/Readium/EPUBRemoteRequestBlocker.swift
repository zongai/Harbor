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

    static func makeContentRuleList() async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        do {
            if let existing = try await store.contentRuleList(forIdentifier: listIdentifier) {
                return existing
            }
            return try await store.compileContentRuleList(
                forIdentifier: listIdentifier,
                encodedContentRuleList: ruleListJSON
            )
        } catch {
            #if DEBUG
            print("EPUBRemoteRequestBlocker compile failed: \(error)")
            #endif
            return nil
        }
    }

    static func install(into configuration: WKWebViewConfiguration) async {
        guard let list = await makeContentRuleList() else { return }
        await MainActor.run {
            configuration.userContentController.add(list)
        }
    }
}
