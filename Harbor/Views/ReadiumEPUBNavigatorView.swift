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
    /// 书签 / 恢复：非 nil 时 `go(to: Locator)`，消费后清空。
    @Binding var goToLocator: Locator?
    var onLocationChange: ((Locator) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onLocationChange: onLocationChange)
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
        let preferences = EPUBPreferences(
            fontSize: fontSize,
            publisherStyles: false,
            scroll: scrollEnabled
        )
        uiViewController.submitPreferences(preferences)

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
        weak var navigator: EPUBNavigatorViewController?
        private var contentRuleList: WKContentRuleList?

        init(onLocationChange: ((Locator) -> Void)?) {
            self.onLocationChange = onLocationChange
            super.init()
            Task { @MainActor in
                self.contentRuleList = await EPUBRemoteRequestBlocker.makeContentRuleList()
            }
        }

        func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
            onLocationChange?(locator)
        }

        /// NavigatorDelegate 无默认实现，必须提供。
        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
            #if DEBUG
            print("Readium navigator error: \(error)")
            #endif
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
