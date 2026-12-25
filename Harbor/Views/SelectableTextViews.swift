import SwiftUI
import UIKit

// MARK: - Selectable paragraph (UITextView + 选区菜单「AI解释」)

enum ParagraphRole: Sendable {
    case body
    case heading
    case quote
}

struct SelectableParagraphView: UIViewRepresentable {
    let attributed: AttributedString
    let fontSize: Double
    var typography: ReaderTypography = .latin
    var role: ParagraphRole = .body
    /// 行高倍数（1.15…2.5）
    var lineHeight: Double = 1.55
    /// 段间距相对字号倍数
    var paragraphSpacing: Double = 0.55
    /// 首行缩进 em（0=关闭；中文 body 默认会用）
    var firstLineIndentEm: Double = 2.0
    var onOpenURL: (URL) -> Void
    var onExplain: (String) -> Void
    var onHighlight: ((String) -> Void)? = nil

    /// 阅读主题色板（环境值）
    @Environment(\.readingTheme) private var readingTheme
    /// 字体家族（环境值）
    @Environment(\.appFontFamily) private var appFontFamily

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenURL: onOpenURL, onExplain: onExplain)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.isOpaque = false
        tv.clipsToBounds = true
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = true
        // 连续布局：与外层 ScrollView + sizeThatFits 配合，避免滚动后叠字
        tv.layoutManager.allowsNonContiguousLayout = false
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator
        // 降低与外层 ScrollView 的手势冲突与额外绘制
        tv.delaysContentTouches = false
        tv.isUserInteractionEnabled = true
        tv.linkTextAttributes = [
            .foregroundColor: UIColor(readingTheme.accent),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        context.coordinator.onExplain = onExplain
        context.coordinator.onHighlight = onHighlight
        context.coordinator.onOpenURL = onOpenURL
        apply(to: tv, coordinator: context.coordinator)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onExplain = onExplain
        context.coordinator.onHighlight = onHighlight
        context.coordinator.onOpenURL = onOpenURL
        // 内容未变则跳过整段属性重建；滚动时父视图刷新不应触碰 UITextView
        let mark = contentMark
        guard context.coordinator.cachedMark != mark else {
            // 主题/链接色仍可能变：同步 linkTextAttributes
            uiView.linkTextAttributes = [
                .foregroundColor: UIColor(readingTheme.accent),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            return
        }
        apply(to: uiView, coordinator: context.coordinator, mark: mark)
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width - 40
        // 同宽同内容：复用高度，避免滚动布局反复 sizeThatFits
        if context.coordinator.cachedWidth == width,
           context.coordinator.cachedMark == contentMark,
           let h = context.coordinator.cachedHeight {
            return CGSize(width: width, height: h)
        }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let h = ceil(size.height)
        context.coordinator.cachedWidth = width
        context.coordinator.cachedHeight = h
        context.coordinator.cachedMark = contentMark
        return CGSize(width: width, height: h)
    }

    /// 轻量内容指纹：避免每次 update 都对全文做 hash + 属性枚举
    private var contentMark: String {
        let sample = attributed.characters
        let len = sample.count
        let head = String(sample.prefix(24))
        let tail = len > 48 ? String(sample.suffix(16)) : ""
        let cat = UIApplication.shared.preferredContentSizeCategory.rawValue
        let lh = String(format: "%.2f", lineHeight)
        let ps = String(format: "%.2f", paragraphSpacing)
        let ind = String(format: "%.1f", firstLineIndentEm)
        // 把主题与字体加入标记，切换后要刷新
        return "\(typography)-\(role)-\(Int(fontSize))-\(lh)-\(ps)-\(ind)-\(cat)-\(readingTheme.name)-\(appFontFamily.rawValue)-\(len)-\(head)-\(tail)"
    }

    private func apply(to tv: UITextView, coordinator: Coordinator, mark: String? = nil) {
        let resolvedMark = mark ?? contentMark
        if coordinator.cachedMark == resolvedMark {
            tv.linkTextAttributes = [
                .foregroundColor: UIColor(readingTheme.accent),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            return
        }

        let ns = NSAttributedString(attributed)
        let mutable = NSMutableAttributedString(attributedString: ns)
        let full = NSRange(location: 0, length: mutable.length)
        let weight: Font.Weight = (role == .heading) ? .semibold : .regular
        let metricsStyle: UIFont.TextStyle = {
            switch role {
            case .heading: return .title2
            case .quote: return .callout
            case .body: return .body
            }
        }()
        // Dynamic Type: scale user/base size with system content size category
        let scaledSize = UIFontMetrics(forTextStyle: metricsStyle).scaledValue(for: fontSize)
        // 正文与标题按 appFontFamily 生成 UIFont，保留 Dynamic Type；代码块仍用等宽字体
        let font = AppTypography.uiFont(
            size: CGFloat(scaledSize),
            weight: weight,
            family: appFontFamily,
            textStyle: metricsStyle
        )
        let para = NSMutableParagraphStyle()
        para.alignment = .natural
        para.lineBreakMode = .byWordWrapping
        // 用户可调行高（lineHeightMultiple）；段距/首行缩进按角色与语言微调
        let lh = min(2.5, max(1.15, lineHeight))
        let gapMul = min(1.8, max(0.15, paragraphSpacing))
        switch role {
        case .heading:
            para.firstLineHeadIndent = 0
            para.lineHeightMultiple = max(1.15, lh * 0.92)
            para.paragraphSpacing = max(4, scaledSize * gapMul * 0.35)
        case .quote:
            para.firstLineHeadIndent = 0
            para.lineHeightMultiple = lh
            para.paragraphSpacing = max(4, scaledSize * gapMul * 0.45)
        case .body:
            switch typography {
            case .chinese:
                let em = firstLineIndentEm > 0.05 ? firstLineIndentEm : 0
                para.firstLineHeadIndent = scaledSize * em
                para.lineHeightMultiple = lh
                para.paragraphSpacing = max(6, scaledSize * gapMul * 0.55)
            case .latin:
                para.firstLineHeadIndent = firstLineIndentEm > 0.05 ? scaledSize * firstLineIndentEm : 0
                para.lineHeightMultiple = lh
                para.paragraphSpacing = max(8, scaledSize * gapMul * 0.7)
            }
        }
        // 正文、引用、链接颜色取当前阅读主题（环境值 readingTheme/theme）
        let textColor: UIColor = {
            switch role {
            case .quote: return UIColor(readingTheme.secondaryText)
            default: return UIColor(readingTheme.primaryText)
            }
        }()
        let linkColor = UIColor(readingTheme.accent)
        let mono = UIFont.monospacedSystemFont(ofSize: scaledSize * 0.92, weight: .regular)
        // 先统一段落样式与正文字体，再只对有 link/背景的区间细调，减少 enumerate 开销
        mutable.addAttributes([
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: para
        ], range: full)
        // 中文标题字距归零（英文保持默认字距）
        if typography == .chinese, role == .heading {
            mutable.addAttribute(.kern, value: 0.0, range: full)
        }
        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            var needsWrite = false
            var next = attrs
            let isMono: Bool = {
                if let f = attrs[.font] as? UIFont {
                    return f.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
                }
                if attrs[.backgroundColor] != nil { return true }
                return false
            }()
            if isMono {
                next[.font] = mono
                next[.backgroundColor] = attrs[.backgroundColor] ?? UIColor.secondarySystemFill
                let codePara = para.mutableCopy() as! NSMutableParagraphStyle
                codePara.firstLineHeadIndent = 0
                next[.paragraphStyle] = codePara
                needsWrite = true
            }
            if attrs[.link] != nil {
                // 链接颜色取主题强调色
                next[.foregroundColor] = linkColor
                needsWrite = true
            }
            if needsWrite {
                mutable.setAttributes(next, range: range)
            }
        }
        tv.attributedText = mutable
        coordinator.cachedMark = resolvedMark
        // 不写 accessibilityValue，避免 VoiceOver 读出缓存标记
        tv.linkTextAttributes = [
            .foregroundColor: UIColor(readingTheme.accent),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        coordinator.cachedHeight = nil
        coordinator.cachedWidth = -1
        coordinator.cachedMark = resolvedMark
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onOpenURL: (URL) -> Void
        var onExplain: (String) -> Void
        var onHighlight: ((String) -> Void)?
        var cachedWidth: CGFloat = -1
        var cachedHeight: CGFloat?
        var cachedMark: String = ""

        init(onOpenURL: @escaping (URL) -> Void, onExplain: @escaping (String) -> Void) {
            self.onOpenURL = onOpenURL
            self.onExplain = onExplain
        }

        private func selectedText(_ textView: UITextView, range: NSRange) -> String? {
            let ns = textView.text as NSString? ?? ""
            guard range.location + range.length <= ns.length else { return nil }
            let selected = ns.substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return selected.isEmpty ? nil : selected
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content {
                return UIAction { [weak self] _ in self?.onOpenURL(url) }
            }
            return defaultAction
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0 else {
                return UIMenu(children: suggestedActions)
            }
            let explain = UIAction(
                title: "AI解释",
                image: UIImage(systemName: "sparkles")
            ) { [weak self] _ in
                guard let self, let selected = self.selectedText(textView, range: range) else { return }
                self.onExplain(selected)
            }
            let highlight = UIAction(
                title: "高亮",
                image: UIImage(systemName: "highlighter")
            ) { [weak self] _ in
                guard let self, let selected = self.selectedText(textView, range: range) else { return }
                self.onHighlight?(selected)
            }
            return UIMenu(children: [explain, highlight] + suggestedActions)
        }

        func textView(
            _ textView: UITextView,
            shouldInteractWith URL: URL,
            in characterRange: NSRange,
            interaction: UITextItemInteraction
        ) -> Bool {
            onOpenURL(URL)
            return false
        }
    }
}

// MARK: - AI 解释结果面板

struct AIExplainSheet: View {
    @Environment(AppStore.self) private var store
    let query: String
    let result: String?
    let error: String?
    let isLoading: Bool
    var onRetry: () -> Void
    var onDismiss: () -> Void

    private var providerName: String? {
        let id = store.defaultExplainProviderID
            ?? store.defaultSummaryProviderID
            ?? store.defaultTranslationProviderID
        return store.aiProviders.first(where: { $0.id == id })?.name
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("选中内容")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(query)
                            .font(.system(size: 15))
                            .foregroundStyle(.primary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 10))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("AI 解释")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                            if let providerName {
                                Text(providerName)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color(.systemBackground))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary, in: .capsule)
                            }
                        }

                        if isLoading {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在解释…")
                                    .font(.system(size: 15))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 12)
                        } else if let error {
                            Text(error)
                                .font(.system(size: 15))
                                .foregroundStyle(.red)
                            Button("重试", action: onRetry)
                                .buttonStyle(.bordered)
                        } else if let result, !result.isEmpty {
                            Text(result)
                                .font(.system(size: 16))
                                .foregroundStyle(.primary)
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text("暂无结果")
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("AI 解释")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { onDismiss() }
                }
            }
        }
    }
}

