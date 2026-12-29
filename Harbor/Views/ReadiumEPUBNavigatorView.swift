import SwiftUI
import UIKit
import WebKit
import ReadiumShared
import ReadiumNavigator

/// E1 调试：UIKit `EPUBNavigatorViewController` 的 SwiftUI 包装。
/// 选区菜单「高亮」经宿主 VC 的 responder chain 接收。
struct ReadiumEPUBNavigatorView: UIViewControllerRepresentable {
    let publication: Publication
    var scrollEnabled: Bool
    var fontSize: Double
    var initialLocator: Locator?
    @Binding var goToLink: ReadiumShared.Link?
    @Binding var goToLocator: Locator?
    var onLocationChange: ((Locator) -> Void)?
    var onExternalURL: ((URL) -> Void)?
    var onNote: ((String, String) -> Void)?
    var highlightsToApply: [BookHighlight] = []
    /// Edge TTS 当前段：在正文中搜索并临时高亮（跟读）
    var ttsFollowText: String = ""
    /// 选区菜单创建高亮
    var onHighlightFromSelection: ((Locator) -> Void)?
    @Binding var requestHighlightTick: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onLocationChange: onLocationChange,
            onExternalURL: onExternalURL,
            onNote: onNote,
            onHighlightFromSelection: onHighlightFromSelection
        )
    }

    func makeUIViewController(context: Context) -> ReadiumNavigatorHostController {
        let preferences = EPUBPreferences(
            fontSize: fontSize,
            publisherStyles: false,
            scroll: scrollEnabled
        )
        var config = EPUBNavigatorViewController.Configuration()
        config.preferences = preferences
        config.editingActions = EditingAction.defaultActions + [
            EditingAction(title: "高亮", action: #selector(ReadiumNavigatorHostController.harborHighlightSelection))
        ]

        do {
            let navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: initialLocator,
                config: config
            )
            navigator.delegate = context.coordinator
            context.coordinator.navigator = navigator

            let host = ReadiumNavigatorHostController()
            host.onHighlight = { [weak coordinator = context.coordinator] in
                coordinator?.handleHighlightSelection()
            }
            host.embed(navigator)
            return host
        } catch {
            fatalError("EPUBNavigatorViewController init failed: \(error)")
        }
    }

    func updateUIViewController(_ host: ReadiumNavigatorHostController, context: Context) {
        context.coordinator.onLocationChange = onLocationChange
        context.coordinator.onExternalURL = onExternalURL
        context.coordinator.onNote = onNote
        context.coordinator.onHighlightFromSelection = onHighlightFromSelection
        host.onHighlight = { [weak coordinator = context.coordinator] in
            coordinator?.handleHighlightSelection()
        }

        guard let navigator = context.coordinator.navigator else { return }
        let preferences = EPUBPreferences(
            fontSize: fontSize,
            publisherStyles: false,
            scroll: scrollEnabled
        )
        navigator.submitPreferences(preferences)
        context.coordinator.applyHighlights(highlightsToApply, on: navigator)
        context.coordinator.applyTTSFollow(ttsFollowText, on: navigator, publication: publication)

        if context.coordinator.lastHighlightTick != requestHighlightTick {
            context.coordinator.lastHighlightTick = requestHighlightTick
            context.coordinator.handleHighlightSelection()
        }

        if let link = goToLink {
            Task { @MainActor in
                _ = await navigator.go(to: link)
                goToLink = nil
            }
        }
        if let locator = goToLocator {
            Task { @MainActor in
                _ = await navigator.go(to: locator)
                goToLocator = nil
            }
        }
    }

    /// 承载选区菜单 selector 的宿主控制器（SwiftUI 无 responder chain）
    final class ReadiumNavigatorHostController: UIViewController {
        var onHighlight: (() -> Void)?

        override var canBecomeFirstResponder: Bool { true }

        func embed(_ child: UIViewController) {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: view.topAnchor),
                child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            child.didMove(toParent: self)
            DispatchQueue.main.async { [weak self] in
                _ = self?.becomeFirstResponder()
            }
        }

        @objc func harborHighlightSelection() {
            onHighlight?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, EPUBNavigatorDelegate {
        var onLocationChange: ((Locator) -> Void)?
        var onExternalURL: ((URL) -> Void)?
        var onNote: ((String, String) -> Void)?
        var onHighlightFromSelection: ((Locator) -> Void)?
        weak var navigator: EPUBNavigatorViewController?
        private var contentRuleList: WKContentRuleList?
        var lastHighlightTick: Int = 0

        init(
            onLocationChange: ((Locator) -> Void)?,
            onExternalURL: ((URL) -> Void)?,
            onNote: ((String, String) -> Void)?,
            onHighlightFromSelection: ((Locator) -> Void)?
        ) {
            self.onLocationChange = onLocationChange
            self.onExternalURL = onExternalURL
            self.onNote = onNote
            self.onHighlightFromSelection = onHighlightFromSelection
            super.init()
            Task { @MainActor in
                self.contentRuleList = await EPUBRemoteRequestBlocker.makeContentRuleList()
            }
        }

        func handleHighlightSelection() {
            guard let navigator, let selection = navigator.currentSelection else { return }
            onHighlightFromSelection?(selection.locator)
            navigator.clearSelection()
        }


        private var ttsFollowTask: Task<Void, Never>?
        private var lastTTSFollowQuery: String = ""

        func applyTTSFollow(_ text: String, on navigator: EPUBNavigatorViewController, publication: Publication) {
            let q = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
            if q.isEmpty {
                ttsFollowTask?.cancel()
                lastTTSFollowQuery = ""
                navigator.apply(decorations: [], in: "tts-follow")
                return
            }
            if q == lastTTSFollowQuery { return }
            lastTTSFollowQuery = q
            ttsFollowTask?.cancel()
            ttsFollowTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard !Task.isCancelled else { return }
                do {
                    let iterator = try await publication.search(query: q).get()
                    var locs: [Locator] = []
                    if let page = try await iterator.next().get() {
                        locs = Array(page.locators.prefix(1))
                    }
                    guard !Task.isCancelled else { return }
                    let decorations = locs.enumerated().map { i, loc in
                        Decoration(
                            id: "tts-\(i)",
                            locator: loc,
                            style: .highlight(tint: .systemOrange)
                        )
                    }
                    navigator.apply(decorations: decorations, in: "tts-follow")
                    if let first = locs.first {
                        _ = try? await navigator.go(to: first)
                    }
                } catch {
                    #if DEBUG
                    print("TTS follow search failed: \(error)")
                    #endif
                }
            }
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

        func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
            onLocationChange?(locator)
        }

        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
            #if DEBUG
            print("Readium navigator error: \(error)")
            #endif
        }

        func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
            onExternalURL?(url)
        }

        func navigator(
            _ navigator: Navigator,
            shouldNavigateToNoteAt link: ReadiumShared.Link,
            content: String,
            referrer: String?
        ) -> Bool {
            onNote?(content, referrer ?? link.title ?? "脚注")
            return false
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
