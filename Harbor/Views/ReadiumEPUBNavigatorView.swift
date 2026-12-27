import SwiftUI
import UIKit
import WebKit
import ReadiumShared
import ReadiumNavigator

/// E1 调试：UIKit `EPUBNavigatorViewController` 的 SwiftUI 包装。
struct ReadiumEPUBNavigatorView: UIViewControllerRepresentable {
    let publication: Publication
    var scrollEnabled: Bool
    var fontSize: Double
    var initialLocator: Locator?
    /// 目录跳转：非 nil 时 `go(to: Link)`，消费后由父视图清空。
    @Binding var goToLink: ReadiumShared.Link?
    /// 书签 / 搜索结果：非 nil 时 `go(to: Locator)`，消费后清空。
    @Binding var goToLocator: Locator?
    var onLocationChange: ((Locator) -> Void)?
    /// E3：外链需确认后由宿主打开。
    var onExternalURL: ((URL) -> Void)?
    /// E3：脚注内容展示。
    var onNote: ((String, String) -> Void)?
    /// E4：高亮 Decoration（每次全量 apply）
    var highlightsToApply: [BookHighlight] = []

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onLocationChange: onLocationChange,
            onExternalURL: onExternalURL,
            onNote: onNote
        )
    }

    func makeUIViewController(context: Context) -> EPUBNavigatorViewController {
        let preferences = EPUBPreferences(
            fontSize: fontSize,
            publisherStyles: false,
            scroll: scrollEnabled
        )
        var config = EPUBNavigatorViewController.Configuration()
        config.preferences = preferences

        do {
            let navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: initialLocator,
                config: config
            )
            navigator.delegate = context.coordinator
            context.coordinator.navigator = navigator
            return navigator
        } catch {
            fatalError("EPUBNavigatorViewController init failed: \(error)")
        }
    }

    func updateUIViewController(_ uiViewController: EPUBNavigatorViewController, context: Context) {
        context.coordinator.onLocationChange = onLocationChange
        context.coordinator.onExternalURL = onExternalURL
        context.coordinator.onNote = onNote
        let preferences = EPUBPreferences(
            fontSize: fontSize,
            publisherStyles: false,
            scroll: scrollEnabled
        )
        uiViewController.submitPreferences(preferences)
        context.coordinator.applyHighlights(highlightsToApply, on: uiViewController)

        if let link = goToLink {
            Task { @MainActor in
                _ = await uiViewController.go(to: link)
                goToLink = nil
            }
        }
        if let locator = goToLocator {
            Task { @MainActor in
                _ = await uiViewController.go(to: locator)
                goToLocator = nil
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, EPUBNavigatorDelegate {
        var onLocationChange: ((Locator) -> Void)?
        var onExternalURL: ((URL) -> Void)?
        var onNote: ((String, String) -> Void)?
    /// E4：高亮 Decoration（每次全量 apply）
    var highlightsToApply: [BookHighlight] = []
        weak var navigator: EPUBNavigatorViewController?
        private var contentRuleList: WKContentRuleList?

        init(
            onLocationChange: ((Locator) -> Void)?,
            onExternalURL: ((URL) -> Void)?,
            onNote: ((String, String) -> Void)?
        ) {
            self.onLocationChange = onLocationChange
            self.onExternalURL = onExternalURL
            self.onNote = onNote
            super.init()
            Task { @MainActor in
                self.contentRuleList = await EPUBRemoteRequestBlocker.makeContentRuleList()
            }
        }

        func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
            onLocationChange?(locator)
        }

        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
            #if DEBUG
            print("Readium navigator error: \(error)")
            #endif
        }

        /// 拦截默认浏览器打开，交给宿主确认。
        func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
            onExternalURL?(url)
        }

        /// 脚注：展示 content，不跳转。
        func navigator(
            _ navigator: Navigator,
            shouldNavigateToNoteAt link: ReadiumShared.Link,
            content: String,
            referrer: String?
        ) -> Bool {
            onNote?(content, referrer ?? link.title ?? "脚注")
            return false
        }

        func applyHighlights(_ highlights: [BookHighlight], on navigator: EPUBNavigatorViewController) {
            var decorations: [Decoration] = []
            for h in highlights {
                let locator: Locator?
                if let loc = try? Locator(json: JSONValue(jsonString: h.locatorJSON), warnings: nil) {
                    locator = loc
                } else {
                    locator = try? Locator(legacyJSONString: h.locatorJSON)
                }
                guard let locator else { continue }
                let tint: UIColor = {
                    switch h.tintName {
                    case "green": return .systemGreen
                    case "blue": return .systemBlue
                    case "pink": return .systemPink
                    default: return .systemYellow
                    }
                }()
                decorations.append(Decoration(
                    id: h.id.uuidString,
                    locator: locator,
                    style: .highlight(tint: tint)
                ))
            }
            navigator.apply(decorations: decorations, in: "highlights")
        }

        func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts userContentController: WKUserContentController) {
            let csp = EPUBHTMLSanitizer.contentSecurityPolicyScript
            let userScript = WKUserScript(source: csp, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            userContentController.addUserScript(userScript)
            if let list = contentRuleList {
                userContentController.add(list)
            }
        }
    }
}
