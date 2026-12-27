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
    var onLocationChange: ((Locator) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onLocationChange: onLocationChange)
    }

    func makeUIViewController(context: Context) -> EPUBNavigatorViewController {
        var preferences = EPUBPreferences(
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
            // 构造失败时返回占位导航器不可行；用空配置再试一次会同样失败。
            // 上层应在打开 Publication 成功后再嵌入本视图。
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
            // CSP：禁止远程脚本；与 EPUBRemoteRequestBlocker 互补
            let csp = EPUBHTMLSanitizer.contentSecurityPolicyScript
            let userScript = WKUserScript(source: csp, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            userContentController.addUserScript(userScript)
            if let list = contentRuleList {
                userContentController.add(list)
            }
        }
    }
}
