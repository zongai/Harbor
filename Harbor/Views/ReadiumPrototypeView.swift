import SwiftUI
import ReadiumShared
import ReadiumStreamer
import ReadiumNavigator

/// E1 调试入口：打开本地 EPUB，展示元数据 / 目录，并嵌入 Readium 导航器（非正式阅读器）
struct ReadiumPrototypeView: View {
    let book: Book
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var status: String = "正在打开…"
    @State private var title: String = ""
    @State private var authors: String = ""
    @State private var tocLines: [String] = []
    @State private var linkCount: Int = 0
    @State private var publication: Publication?
    @State private var scrollEnabled: Bool = false
    @State private var fontSize: Double = 1.0
    @State private var locationSummary: String = ""
    @State private var showReader: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            if showReader, let publication {
                controlsBar
                ReadiumEPUBNavigatorView(
                    publication: publication,
                    scrollEnabled: scrollEnabled,
                    fontSize: fontSize,
                    initialLocator: nil,
                    onLocationChange: { locator in
                        locationSummary = Self.describe(locator)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                metaList
            }
        }
        .navigationTitle("Readium 原型")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if publication != nil {
                    Button(showReader ? "元数据" : "阅读") {
                        showReader.toggle()
                    }
                }
            }
        }
        .task { await open() }
    }

    private var controlsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("滚动", isOn: $scrollEnabled)
                    .labelsHidden()
                Text(scrollEnabled ? "连续滚动" : "分页")
                    .font(AppTypography.caption())
                Spacer()
                Text("字号")
                    .font(AppTypography.caption())
                Slider(value: $fontSize, in: 0.7 ... 1.8, step: 0.1)
                    .frame(maxWidth: 140)
                Text(String(format: "%.1f", fontSize))
                    .font(AppTypography.caption())
                    .foregroundStyle(theme.muted)
            }
            if !locationSummary.isEmpty {
                Text(locationSummary)
                    .font(AppTypography.caption())
                    .foregroundStyle(theme.muted)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.card.opacity(0.95))
    }

    private var metaList: some View {
        List {
            Section("状态") {
                Text(status)
                    .font(AppTypography.body())
                    .foregroundStyle(theme.muted)
            }
            if !title.isEmpty {
                Section("出版物") {
                    Text(title).font(AppTypography.title())
                    if !authors.isEmpty {
                        Text(authors).font(AppTypography.caption()).foregroundStyle(theme.muted)
                    }
                    Text("阅读顺序资源：\(linkCount)")
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                }
            }
            if !tocLines.isEmpty {
                Section("目录（最多 40 项）") {
                    ForEach(Array(tocLines.prefix(40).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(AppTypography.body())
                    }
                }
            }
        }
    }

    private func open() async {
        let dir = BookLibrary.bookDirectory(id: book.id)
        let epub = dir.appendingPathComponent("book.epub")
        guard FileManager.default.fileExists(atPath: epub.path) else {
            status = "未找到 book.epub"
            return
        }
        do {
            let pub = try await ReadiumLinkage.openLocalEPUB(at: epub)
            title = pub.metadata.title ?? book.title
            authors = pub.metadata.authors.map(\.name).joined(separator: "、")
            linkCount = pub.readingOrder.count
            let toc = try await pub.tableOfContents().get()
            tocLines = flattenTOC(toc, depth: 0)
            publication = pub
            status = "已打开（Readium \(ReadiumLinkage.toolkitVersionHint)）"
        } catch {
            status = "打开失败：\(error.localizedDescription)"
        }
    }

    private func flattenTOC(_ links: [ReadiumShared.Link], depth: Int) -> [String] {
        var out: [String] = []
        let pad = String(repeating: "  ", count: depth)
        for link in links {
            let name = link.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label: String
            if let name, !name.isEmpty {
                label = name
            } else {
                label = link.url().string
            }
            out.append(pad + label)
            if !link.children.isEmpty {
                out.append(contentsOf: flattenTOC(link.children, depth: depth + 1))
            }
        }
        return out
    }

    private static func describe(_ locator: Locator) -> String {
        let href = locator.href.string
        let progress: String
        if let total = locator.locations.totalProgression {
            progress = String(format: "%.1f%%", total * 100)
        } else if let p = locator.locations.progression {
            progress = String(format: "章内 %.1f%%", p * 100)
        } else {
            progress = "—"
        }
        return "位置 \(href) · \(progress)"
    }
}
