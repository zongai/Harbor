import SwiftUI
import ReadiumShared
import ReadiumStreamer

/// E1 调试入口：用 Readium 打开本地 EPUB，展示元数据与目录（非正式阅读器）
struct ReadiumPrototypeView: View {
    let book: Book
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var status: String = "正在打开…"
    @State private var title: String = ""
    @State private var authors: String = ""
    @State private var tocLines: [String] = []
    @State private var linkCount: Int = 0

    var body: some View {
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
        .navigationTitle("Readium 原型")
        .navigationBarTitleDisplayMode(.inline)
        .task { await open() }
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
            // Readium 3.11: tableOfContents 为异步 () async -> ReadResult<[Link]>
            let toc = try await pub.tableOfContents().get()
            tocLines = flattenTOC(toc, depth: 0)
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
}
