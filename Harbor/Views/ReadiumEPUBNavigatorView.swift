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

        /// 用短句检索，避免整段 120 字命中过大范围导致「整页高亮」。
        private func ttsSearchQueries(from text: String) -> [String] {
            var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
            guard !t.isEmpty else { return [] }
            var out: [String] = []
            // 1) 首句（标点截断）
            for sep in ["。", "！", "？", "；", "，", ".", "!", "?", ";", ",", "\n"] {
                if let r = t.range(of: sep) {
                    let s = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if s.count >= 6 {
                        out.append(String(s.prefix(28)))
                        break
                    }
                }
            }
            // 2) 前 18 / 28 字
            if t.count >= 10 { out.append(String(t.prefix(18))) }
            if t.count >= 20 { out.append(String(t.prefix(28))) }
            // 去重保序
            var seen = Set<String>()
            return out.filter { seen.insert($0).inserted }
        }

        func applyTTSFollow(_ text: String, on navigator: EPUBNavigatorViewController, publication: Publication) {
            let queries = ttsSearchQueries(from: text)
            if queries.isEmpty {
                ttsFollowTask?.cancel()
                lastTTSFollowQuery = ""
                navigator.apply(decorations: [], in: "tts-follow")
                return
            }
            let key = queries.joined(separator: "|")
            if key == lastTTSFollowQuery { return }
            lastTTSFollowQuery = key
            ttsFollowTask?.cancel()
            ttsFollowTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled else { return }
                var chosen: Locator?
                for q in queries {
                    guard !Task.isCancelled else { return }
                    do {
                        let iterator = try await publication.search(query: q).get()
                        if let page = try await iterator.next().get(),
                           let first = page.locators.first {
                            chosen = first
                            break
                        }
                    } catch {
                        continue
                    }
                }
                guard !Task.isCancelled else { return }
                if let loc = chosen {
                    // 尽量收窄高亮：若 locator 带 highlight 文本且过长，仅用其前缀构造不稳定，仍用原 locator
                    navigator.apply(
                        decorations: [
                            Decoration(id: "tts-0", locator: loc, style: .highlight(tint: .systemOrange))
                        ],
                        in: "tts-follow"
                    )
                    // 仅当与当前位置 href 不同或进度差较大时再 go，减少跳动
                    _ = try? await navigator.go(to: loc)
                } else {
                    navigator.apply(decorations: [], in: "tts-follow")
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
