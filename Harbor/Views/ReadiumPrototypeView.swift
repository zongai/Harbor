import SwiftUI
import AVFoundation
import ReadiumShared
import ReadiumStreamer
import ReadiumNavigator

/// Readium 阅读器：目录、正文、书签/高亮、翻译与 Edge TTS。
struct ReadiumPrototypeView: View {
    let book: Book
    @Environment(\.theme) private var theme
    @Environment(AppStore.self) private var store

    @State private var status: String = "正在打开…"
    @State private var title: String = ""
    @State private var authors: String = ""
    @State private var tocItems: [TOCItem] = []
    @State private var linkCount: Int = 0
    @State private var publication: Publication?
    @State private var scrollEnabled: Bool = false
    @State private var fontSize: Double = 1.0
    @State private var locationSummary: String = ""
    @State private var progressFraction: Double = 0
    @State private var showReader: Bool = true
    @State private var showChrome: Bool = true
    @State private var requestHighlightTick: Int = 0
    @State private var showBookmarks: Bool = false
    @State private var showHighlights: Bool = false
    @State private var editingHighlight: BookHighlight?
    @State private var editingNote: String = ""
    @State private var exportMarkdownText: String = ""
    @State private var showExport: Bool = false
    @State private var extractPreview: String = ""
    @State private var isExtracting: Bool = false
    @State private var isTranslatingPreview: Bool = false
    @State private var isTranslatingChapter = false
    @State private var chapterTranslationStatus = ""
    @State private var chapterBilingualHTML = ""
    @State private var chapterTranslationLines: [String] = []
    @State private var showChapterTranslation = false
    @State private var translationPreview: String = ""
    @State private var isSpeakingPreview: Bool = false
    @State private var speechSynthesizer = AVSpeechSynthesizer()
    @State private var bookTTS = BookTTSController()
    @State private var ttsMode: BookReadingMode = .original
    @State private var goToLink: ReadiumShared.Link?
    @State private var goToLocator: Locator?
    @State private var lastLocatorJSON: String = ""
    @State private var initialLocator: Locator?
    @State private var saveTask: Task<Void, Never>?
    @State private var bookmarkHint: String = ""
    @State private var bookmarks: [BookBookmark] = []
    @State private var showSearch: Bool = false
    @State private var searchQuery: String = ""
    @State private var searchResults: [Locator] = []
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var pendingExternalURL: URL?
    @State private var footnoteContent: String?
    @State private var footnoteTitle: String = "脚注"
    @State private var highlights: [BookHighlight] = []

    struct TOCItem: Identifiable {
        let id = UUID()
        let title: String
        let link: ReadiumShared.Link
        let depth: Int
    }

    var body: some View {
        AnyView(decoratedStack)
    }

    private var decoratedStack: some View {
        coreStack
        .navigationTitle(showReader ? (title.isEmpty ? book.title : title) : "目录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        // 隐藏时靠右上浮动按钮恢复；见 ZStack
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if publication != nil {
                    Button(showReader ? "目录" : "阅读") {
                        showReader.toggle()
                        showChrome = true
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if publication != nil {
                    Button {
                        showSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if publication != nil {
                    Menu {
                        Button {
                            addBookmarkAtCurrentLocation()
                        } label: {
                            Label("添加书签", systemImage: "bookmark")
                        }
                        Button {
                            bookmarks = BookBookmarkStore.load(bookID: book.id)
                            showBookmarks = true
                        } label: {
                            Label("书签列表", systemImage: "bookmark.fill")
                        }
                        Button {
                            highlights = BookHighlightStore.load(bookID: book.id)
                            showHighlights = true
                        } label: {
                            Label("高亮列表", systemImage: "highlighter")
                        }
                        Button {
                            let before = highlights.count
                            requestHighlightTick += 1
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 300_000_000)
                                if highlights.count == before {
                                    bookmarkHint = "请先长按选中文字，再使用选区菜单「高亮」"
                                }
                            }
                        } label: {
                            Label("高亮选区", systemImage: "pencil.tip")
                        }
                        Divider()
                        Button {
                            Task { await translateCurrentChapter() }
                        } label: {
                            Label("翻译当前章节", systemImage: "character.book.closed")
                        }
                        Button {
                            showChrome = true
                        } label: {
                            Label("朗读与排版", systemImage: "textformat.size")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多")
                }
            }
        }
        .sheet(isPresented: $showBookmarks) {
            NavigationStack {
                List {
                    if bookmarks.isEmpty {
                        Text("暂无书签")
                            .foregroundStyle(theme.muted)
                    } else {
                        ForEach(bookmarks) { bm in
                            Button {
                                jumpToBookmark(bm)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(bm.title)
                                        .font(AppTypography.body())
                                        .foregroundStyle(theme.text)
                                        .multilineTextAlignment(.leading)
                                    Text(bm.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(AppTypography.caption())
                                        .foregroundStyle(theme.muted)
                                }
                            }
                        }
                        .onDelete { indexSet in
                            for i in indexSet {
                                BookBookmarkStore.remove(bookID: book.id, id: bookmarks[i].id)
                            }
                            bookmarks = BookBookmarkStore.load(bookID: book.id)
                        }
                    }
                }
                .navigationTitle("书签")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showBookmarks = false }
                    }
                }
            }
        }

        .sheet(isPresented: $showHighlights) {
            NavigationStack {
                List {
                    if highlights.isEmpty {
                        Text("暂无高亮")
                            .foregroundStyle(theme.muted)
                    } else {
                        ForEach(highlights) { h in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(h.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(AppTypography.caption())
                                    .foregroundStyle(theme.muted)
                                Text(h.note.isEmpty ? "（无笔记，点按编辑）" : h.note)
                                    .font(AppTypography.body())
                                    .foregroundStyle(theme.text)
                                HStack {
                                    Button("跳转") {
                                        if let loc = Self.locator(from: h.locatorJSON) {
                                            goToLocator = loc
                                            showHighlights = false
                                            showReader = true
                                        }
                                    }
                                    .font(AppTypography.caption())
                                    Button("笔记") {
                                        editingHighlight = h
                                        editingNote = h.note
                                    }
                                    .font(AppTypography.caption())
                                    Button("删除", role: .destructive) {
                                        BookHighlightStore.remove(bookID: book.id, id: h.id)
                                        highlights = BookHighlightStore.load(bookID: book.id)
                                        bookmarkHint = "已删除高亮（剩余 \(highlights.count)）"
                                    }
                                    .font(AppTypography.caption())
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .onDelete { idx in
                            for i in idx {
                                BookHighlightStore.remove(bookID: book.id, id: highlights[i].id)
                            }
                            highlights = BookHighlightStore.load(bookID: book.id)
                        }
                    }
                }
                .navigationTitle("高亮与笔记")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showHighlights = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("导出") {
                            exportMarkdownText = BookHighlightStore.exportMarkdown(
                                bookID: book.id,
                                bookTitle: title.isEmpty ? book.title : title
                            )
                            showExport = true
                        }
                        .disabled(highlights.isEmpty)
                    }
                }
                .sheet(item: $editingHighlight) { h in
                    NavigationStack {
                        TextEditor(text: $editingNote)
                            .padding()
                            .navigationTitle("编辑笔记")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("取消") { editingHighlight = nil }
                                }
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("保存") {
                                        BookHighlightStore.updateNote(bookID: book.id, id: h.id, note: editingNote)
                                        highlights = BookHighlightStore.load(bookID: book.id)
                                        editingHighlight = nil
                                    }
                                }
                            }
                    }
                    .presentationDetents([.medium, .large])
                }
                .sheet(isPresented: $showExport) {
                    NavigationStack {
                        ScrollView {
                            Text(exportMarkdownText)
                                .font(.system(.body, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                                .textSelection(.enabled)
                        }
                        .navigationTitle("Markdown")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { showExport = false }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                ShareLink(item: exportMarkdownText) {
                                    Image(systemName: "square.and.arrow.up")
                                }
                            }
                        }
                    }
                }
            }
        }

        .sheet(isPresented: $showSearch) {
            NavigationStack {
                VStack(spacing: 0) {
                    HStack {
                        TextField("搜索正文", text: $searchQuery)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.search)
                            .onSubmit { Task { await runSearch() } }
                        Button("搜索") { Task { await runSearch() } }
                            .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
                    }
                    .padding()
                    if isSearching {
                        ProgressView("搜索中…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let searchError {
                        Text(searchError)
                            .foregroundStyle(.red)
                            .padding()
                        Spacer()
                    } else if searchResults.isEmpty {
                        Text(searchQuery.isEmpty ? "输入关键词搜索全书" : "无结果")
                            .foregroundStyle(theme.muted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(Array(searchResults.enumerated()), id: \.offset) { _, loc in
                            Button {
                                goToLocator = loc
                                showSearch = false
                                showReader = true
                                showChrome = true
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(Self.snippet(loc))
                                        .font(AppTypography.body())
                                        .foregroundStyle(theme.text)
                                        .multilineTextAlignment(.leading)
                                    Text(Self.describe(loc))
                                        .font(AppTypography.caption())
                                        .foregroundStyle(theme.muted)
                                }
                            }
                        }
                    }
                }
                .navigationTitle("全文搜索")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showSearch = false }
                    }
                }
            }
        }
        .alert("打开外部链接？", isPresented: Binding(
            get: { pendingExternalURL != nil },
            set: { if !$0 { pendingExternalURL = nil } }
        )) {
            Button("取消", role: .cancel) { pendingExternalURL = nil }
            Button("打开") {
                if let url = pendingExternalURL {
                    UIApplication.shared.open(url)
                }
                pendingExternalURL = nil
            }
        } message: {
            Text(pendingExternalURL?.absoluteString ?? "")
        }
        .sheet(isPresented: Binding(
            get: { footnoteContent != nil },
            set: { if !$0 { footnoteContent = nil } }
        )) {
            NavigationStack {
                ScrollView {
                    Text(Self.stripHTML(footnoteContent ?? ""))
                        .font(AppTypography.body())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(footnoteTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { footnoteContent = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showChapterTranslation) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !chapterTranslationStatus.isEmpty {
                            Text(chapterTranslationStatus)
                                .font(AppTypography.caption())
                                .foregroundStyle(.secondary)
                        }
                        if !chapterTranslationLines.isEmpty {
                            ForEach(Array(chapterTranslationLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(AppTypography.body())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            let plain = Self.stripHTML(chapterBilingualHTML)
                            if !plain.isEmpty {
                                Text(plain)
                                    .font(AppTypography.body())
                                    .textSelection(.enabled)
                            } else if !translationPreview.isEmpty {
                                Text(translationPreview)
                                    .font(AppTypography.body())
                                    .textSelection(.enabled)
                            } else {
                                Text("暂无译文。请确认已完成「翻译当前章节」，且本章有正文。")
                                    .font(AppTypography.body())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .navigationTitle("本章双语")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showChapterTranslation = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .task { await open() }
        .onDisappear {
            bookTTS.stop()
            if speechSynthesizer.isSpeaking {
                speechSynthesizer.stopSpeaking(at: .immediate)
            }
        }
        .onChange(of: ttsMode) { _, _ in
            // 切换原文/译文/双语：若正在播则按新模式从头重开
            if bookTTS.isPlaying || bookTTS.isLoading {
                toggleEdgeTTS(forceFromStart: true)
            }
        }
    }

    @ViewBuilder
    private var coreStack: some View {
        VStack(spacing: 0) {
            if showReader, let publication {
                // 始终在 WKWebView 上方：避免覆盖层被 UIKit 吞触摸
                readerChromeBar
                if showChrome {
                    controlsBar
                }
                ZStack(alignment: .bottom) {
                    ReadiumEPUBNavigatorView(
                        publication: publication,
                        scrollEnabled: scrollEnabled,
                        fontSize: fontSize,
                        initialLocator: initialLocator,
                        goToLink: $goToLink,
                        goToLocator: $goToLocator,
                        onLocationChange: handleLocationChange,
                        onExternalURL: { pendingExternalURL = $0 },
                        onNote: { footnoteContent = $0; footnoteTitle = $1 },
                        highlightsToApply: highlights,
                        ttsFollowText: (bookTTS.isPlaying || bookTTS.isLoading) ? bookTTS.currentSegmentText : "",
                        onHighlightFromSelection: handleHighlightFromSelection,
                        requestHighlightTick: $requestHighlightTick
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    VStack(spacing: 2) {
                        Slider(
                            value: $progressFraction,
                            in: 0...1,
                            onEditingChanged: { editing in
                                if !editing {
                                    seekToProgress(progressFraction)
                                }
                            }
                        )
                        .accessibilityLabel("全书进度")
                        Text("\(Int(progressFraction * 100))%")
                            .font(AppTypography.caption())
                            .foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .background(theme.card.opacity(0.92))
                }
            } else {
                metaList
            }
        }
    }

    private func runSearch() async {
        guard publication != nil else { return }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        searchError = nil
        searchResults = []
        defer { isSearching = false }
        var collected: [Locator] = []
        if let publication {
            do {
                let iterator = try await publication.search(query: q).get()
                while collected.count < 80 {
                    guard let page = try await iterator.next().get() else { break }
                    collected.append(contentsOf: page.locators)
                }
            } catch {
                searchError = error.localizedDescription
            }
        }
        if collected.isEmpty {
            collected = Self.searchExtractedHTML(bookID: book.id, query: q, limit: 80)
            if collected.isEmpty {
                if searchError == nil { searchError = "无匹配结果" }
            } else {
                searchError = nil
            }
        }
        searchResults = collected
    }

    private static func searchExtractedHTML(bookID: UUID, query: String, limit: Int) -> [Locator] {
        let root = BookLibrary.bookDirectory(id: bookID).appendingPathComponent("extracted", isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path),
              let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        let q = query.lowercased()
        var out: [Locator] = []
        for case let url as URL in en {
            let ext = url.pathExtension.lowercased()
            guard ext == "html" || ext == "xhtml" || ext == "htm" else { continue }
            guard let data = try? Data(contentsOf: url),
                  let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { continue }
            let plain = ReadiumContentExtract.stripHTML(html)
            let lower = plain.lowercased()
            guard let range = lower.range(of: q) else { continue }
            let start = plain.index(range.lowerBound, offsetBy: -48, limitedBy: plain.startIndex) ?? plain.startIndex
            let end = plain.index(range.upperBound, offsetBy: 72, limitedBy: plain.endIndex) ?? plain.endIndex
            var snippet = String(plain[start..<end])
            snippet = snippet.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            let rel = String(url.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let escapedSnippet = snippet
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let json = "{\"href\":\"\(rel)\",\"type\":\"application/xhtml+xml\",\"locations\":{},\"text\":{\"highlight\":\"\(escapedSnippet)\"}}"
            if let loc = locator(from: json) {
                out.append(loc)
            }
            if out.count >= limit { break }
        }
        return out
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
            if !bookmarkHint.isEmpty {
                Text(bookmarkHint)
                    .font(AppTypography.caption())
                    .foregroundStyle(theme.accent)
                    .lineLimit(2)
            }
            Text("更多菜单可添加书签与查看高亮；正文长按可选「高亮」。")
                .font(AppTypography.caption())
                .foregroundStyle(theme.muted.opacity(0.8))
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
            Section("工具") {
                Button {
                    Task { await extractText() }
                } label: {
                    if isExtracting {
                        ProgressView()
                    } else {
                        Text("提取全书文本预览")
                    }
                }
                .disabled(publication == nil || isExtracting)
                if !extractPreview.isEmpty {
                    Text(extractPreview)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                        .lineLimit(8)
                }
                Button("保存阅读进度快照") {
                    let s = ReadiumStateSync.saveSnapshot(bookID: book.id)
                    bookmarkHint = "已保存快照 \(s.updatedAt.formatted(date: .omitted, time: .standard))"
                }
                Button {
                    Task { await translateExtractPreview() }
                } label: {
                    if isTranslatingPreview {
                        ProgressView()
                    } else {
                        Text("翻译文本预览")
                    }
                }
                .disabled(extractPreview.isEmpty || isTranslatingPreview)
                Button {
                    Task { await translateVisibleChapter() }
                } label: {
                    if isTranslatingChapter {
                        ProgressView()
                    } else {
                        Text("翻译当前章节（正式管线）")
                    }
                }
                .disabled(isTranslatingChapter || publication == nil)
                if !chapterTranslationStatus.isEmpty {
                    Text(chapterTranslationStatus)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                }
                Picker("朗读模式", selection: $ttsMode) {
                    ForEach(BookReadingMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                Button {
                    toggleEdgeTTS()
                } label: {
                    if bookTTS.isLoading {
                        ProgressView()
                    } else {
                        Text(bookTTS.isPlaying ? "停止 Edge TTS" : "Edge TTS 朗读本章（\(ttsMode.title)）")
                    }
                }
                .disabled(publication == nil && !bookTTS.isPlaying)
                if let st = bookTTS.statusText, bookTTS.isPlaying || bookTTS.isLoading {
                    Text(st)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                }
                if let err = bookTTS.errorMessage, !err.isEmpty {
                    Text(err)
                        .font(AppTypography.caption())
                        .foregroundStyle(.red)
                }
                if !bookTTS.currentSegmentText.isEmpty, bookTTS.isPlaying {
                    Text("当前段：" + bookTTS.currentSegmentText)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.text)
                        .lineLimit(4)
                }
                Button {
                    speakExtractPreview()
                } label: {
                    Text(isSpeakingPreview ? "停止系统 TTS 预览" : "系统 TTS 预览（备用）")
                }
                if !translationPreview.isEmpty {
                    Text(translationPreview)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.text)
                        .lineLimit(12)
                }
                Text("与经典引擎共用语音缓存；朗读时跟读高亮当前段。")
                    .font(AppTypography.caption())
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
                    if !bookmarkHint.isEmpty {
                        Text(bookmarkHint)
                            .font(AppTypography.caption())
                            .foregroundStyle(theme.muted)
                    }
                    Text("书签 \(bookmarks.count) 个")
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                    if !lastLocatorJSON.isEmpty {
                        Text("最近 Locator 已捕获（\(lastLocatorJSON.count) 字符）")
                            .font(AppTypography.caption())
                            .foregroundStyle(theme.muted)
                    }
                }
            }
            if !bookmarks.isEmpty {
                Section("书签") {
                    ForEach(bookmarks) { bm in
                        Button {
                            jumpToBookmark(bm)
                        } label: {
                            Text(bm.title)
                                .font(AppTypography.body())
                                .foregroundStyle(theme.text)
                                .lineLimit(2)
                        }
                    }
                }
            }
            if !tocItems.isEmpty {
                Section("目录（点选跳转）") {
                    ForEach(tocItems.prefix(60)) { item in
                        Button {
                            goToLink = item.link
                            showReader = true
                            showChrome = true
                        } label: {
                            Text(String(repeating: "  ", count: item.depth) + item.title)
                                .font(AppTypography.body())
                                .foregroundStyle(theme.text)
                        }
                    }
                }
            }
        }
    }

    private func jumpToBookmark(_ bm: BookBookmark) {
        if let locator = Self.locator(from: bm.locatorJSON) {
            goToLocator = locator
            showReader = true
            showChrome = true
            showBookmarks = false
            bookmarkHint = "已跳转到书签"
        } else {
            bookmarkHint = "书签 Locator 无法解析"
            showBookmarks = false
        }
    }


    private func seekToProgress(_ fraction: Double) {
        let clamped = min(1, max(0, fraction))
        guard !lastLocatorJSON.isEmpty,
              let data = lastLocatorJSON.data(using: .utf8),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            bookmarkHint = "尚无位置信息，无法拖动跳转"
            return
        }
        var locations = obj["locations"] as? [String: Any] ?? [:]
        locations["totalProgression"] = clamped
        locations["progression"] = clamped
        obj["locations"] = locations
        guard let out = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: out, encoding: .utf8),
              let loc = Self.locator(from: str) else {
            bookmarkHint = "进度 Locator 构造失败"
            return
        }
        goToLocator = loc
        progressFraction = clamped
    }


    /// 当前 Locator → 章节 HTML + 稳定 chapterID（与翻译共用）
    private func resolveCurrentChapter() -> (id: UUID, href: String, html: String)? {
        guard let publication else { return nil }
        let href: String? = {
            if let loc = Self.locator(from: lastLocatorJSON) {
                return Self.hrefString(from: loc)
            }
            if let loc = initialLocator {
                return Self.hrefString(from: loc)
            }
            return publication.readingOrder.first?.url().string
        }()
        guard let href, !href.isEmpty else { return nil }
        let base = href.split(separator: "#").first.map(String.init) ?? href
        let chapterID: UUID = {
            if let ch = book.chapters.first(where: {
                let h = $0.href
                return h == base || h.hasSuffix(base) || base.hasSuffix(h)
            }) {
                return ch.id
            }
            var hasher = Hasher()
            hasher.combine(book.id)
            hasher.combine(base)
            let h = hasher.finalize()
            let bytes = withUnsafeBytes(of: h) { Data($0) }
            var uuidBytes = [UInt8](repeating: 0, count: 16)
            for i in 0..<min(8, bytes.count) { uuidBytes[i] = bytes[i] }
            uuidBytes[6] = (uuidBytes[6] & 0x0F) | 0x40
            uuidBytes[8] = (uuidBytes[8] & 0x3F) | 0x80
            return UUID(uuid: (
                uuidBytes[0], uuidBytes[1], uuidBytes[2], uuidBytes[3],
                uuidBytes[4], uuidBytes[5], uuidBytes[6], uuidBytes[7],
                uuidBytes[8], uuidBytes[9], uuidBytes[10], uuidBytes[11],
                uuidBytes[12], uuidBytes[13], uuidBytes[14], uuidBytes[15]
            ))
        }()
        let dir = BookLibrary.bookDirectory(id: book.id)
        guard let html = EPUBParser.loadChapterHTML(bookDirectory: dir, href: base), !html.isEmpty else {
            return nil
        }
        return (chapterID, base, html)
    }

    private func toggleEdgeTTS(forceFromStart: Bool = false) {
        if bookTTS.isPlaying || bookTTS.isLoading {
            bookTTS.stop()
            if !forceFromStart { return }
        }
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
            isSpeakingPreview = false
        }
        guard let resolved = resolveCurrentChapter() else {
            bookTTS.errorMessage = "无法定位当前章节 HTML，请先在正文中翻页定位"
            return
        }
        let translation = BookTranslationService.load(bookID: book.id, chapterID: resolved.id)
        let mode = ttsMode
        if mode != .original, translation == nil || translation?.status != .done {
            bookTTS.errorMessage = "译文/双语需先点「翻译当前章节」成功后再朗读"
            return
        }
        // EPUB 噪声标签：先抽纯文本再包成简单 HTML，降低 Edge 合成失败
        let plain = ReadiumContentExtract.stripHTML(resolved.html)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else {
            bookTTS.errorMessage = "本章没有可朗读的文本"
            return
        }
        let safeHTML = plain
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(400)
            .map { "<p>\($0)</p>" }
            .joined(separator: "\n")
        bookTTS.errorMessage = nil
        bookTTS.playbackRate = store.ttsRate
        bookTTS.continuousChapterPlay = false
        bookTTS.toggleContent(
            bookID: book.id,
            chapterID: resolved.id,
            mode: mode,
            html: safeHTML,
            translation: mode == .original ? nil : translation,
            voice: store.ttsVoice.isEmpty ? nil : store.ttsVoice,
            rate: store.ttsRate,
            resumeFromSaved: !forceFromStart,
            forceFromStart: forceFromStart
        )
    }

    private func speakExtractPreview() {
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
            isSpeakingPreview = false
            return
        }
        var sample = String(extractPreview.prefix(2000)).trimmingCharacters(in: .whitespacesAndNewlines)
        if sample.isEmpty {
            // 未提取预览时：读当前章节纯文本
            if let loc = Self.locator(from: lastLocatorJSON) ?? initialLocator {
                let href = Self.hrefString(from: loc)
                let base = href.split(separator: "#").first.map(String.init) ?? href
                let dir = BookLibrary.bookDirectory(id: book.id)
                if let html = EPUBParser.loadChapterHTML(bookDirectory: dir, href: base) {
                    sample = String(ReadiumContentExtract.stripHTML(html).prefix(2000))
                }
            }
        }
        guard !sample.isEmpty else {
            bookmarkHint = "没有可朗读的文本，请先打开章节或提取预览"
            return
        }
        let u = AVSpeechUtterance(string: sample)
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        u.prefersAssistiveTechnologySettings = true
        isSpeakingPreview = true
        speechSynthesizer.speak(u)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            isSpeakingPreview = false
        }
    }

    private func translateExtractPreview() async {
        let sample = String(extractPreview.prefix(800)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return }
        isTranslatingPreview = true
        defer { isTranslatingPreview = false }
        do {
            let result = try await store.translateText(sample)
            translationPreview = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if translationPreview.isEmpty {
                translationPreview = "（翻译结果为空）"
            }
        } catch {
            translationPreview = "翻译失败：" + error.localizedDescription
        }
    }


    /// E5：当前 Locator 对应章节 → BookTranslationService（与经典引擎共用缓存）。
    private func translateVisibleChapter() async {
        guard let publication else { return }
        isTranslatingChapter = true
        chapterTranslationStatus = "准备章节…"
        defer { isTranslatingChapter = false }
        let href: String? = {
            if let loc = Self.locator(from: lastLocatorJSON) {
                return Self.hrefString(from: loc)
            }
            if let loc = initialLocator {
                return Self.hrefString(from: loc)
            }
            return publication.readingOrder.first?.url().string
        }()
        guard let href, !href.isEmpty else {
            chapterTranslationStatus = "无法定位当前章节"
            return
        }
        // 匹配书架章节；否则用 href 哈希派生稳定 UUID
        let chapterID: UUID = {
            let base = href.split(separator: "#").first.map(String.init) ?? href
            if let ch = book.chapters.first(where: {
                let h = $0.href
                return h == base || h.hasSuffix(base) || base.hasSuffix(h)
                    || ($0.localHTMLFileName?.contains(base) == true)
            }) {
                return ch.id
            }
            var hasher = Hasher()
            hasher.combine(book.id)
            hasher.combine(base)
            let h = hasher.finalize()
            let bytes = withUnsafeBytes(of: h) { Data($0) }
            var uuidBytes = [UInt8](repeating: 0, count: 16)
            for i in 0..<min(8, bytes.count) { uuidBytes[i] = bytes[i] }
            uuidBytes[6] = (uuidBytes[6] & 0x0F) | 0x40
            uuidBytes[8] = (uuidBytes[8] & 0x3F) | 0x80
            return UUID(uuid: (
                uuidBytes[0], uuidBytes[1], uuidBytes[2], uuidBytes[3],
                uuidBytes[4], uuidBytes[5], uuidBytes[6], uuidBytes[7],
                uuidBytes[8], uuidBytes[9], uuidBytes[10], uuidBytes[11],
                uuidBytes[12], uuidBytes[13], uuidBytes[14], uuidBytes[15]
            ))
        }()
        if let cached = BookTranslationService.load(bookID: book.id, chapterID: chapterID),
           cached.status == .done, !cached.paragraphs.isEmpty {
            chapterBilingualHTML = cached.bilingualHTML
            chapterTranslationStatus = "已用缓存译文（\(cached.paragraphs.count) 段）"
            chapterTranslationLines = cached.paragraphs.prefix(80).map { p in
                let o = p.original.trimmingCharacters(in: .whitespacesAndNewlines)
                let tr = p.translated.trimmingCharacters(in: .whitespacesAndNewlines)
                if tr.isEmpty { return o }
                return o + "\n→ " + tr
            }.filter { !$0.isEmpty }
            translationPreview = chapterTranslationLines.prefix(12).joined(separator: "\n\n")
            if chapterBilingualHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chapterBilingualHTML = chapterTranslationLines.joined(separator: "\n\n")
            }
            showChapterTranslation = true
            return
        }
        let dir = BookLibrary.bookDirectory(id: book.id)
        let base = href.split(separator: "#").first.map(String.init) ?? href
        guard let html = EPUBParser.loadChapterHTML(bookDirectory: dir, href: base), !html.isEmpty else {
            chapterTranslationStatus = "未找到章节 HTML：\(base)"
            return
        }
        do {
            let result = try await BookTranslationService.translateChapter(
                bookID: book.id,
                chapterID: chapterID,
                html: html,
                targetLanguage: store.targetLanguage,
                store: store,
                onProgress: { p, label in
                    Task { @MainActor in
                        chapterTranslationStatus = "\(label) \(Int(p * 100))%"
                    }
                }
            )
            chapterBilingualHTML = result.bilingualHTML
            chapterTranslationStatus = "完成（\(result.paragraphs.count) 段）"
            chapterTranslationLines = result.paragraphs.prefix(80).map { p in
                let o = p.original.trimmingCharacters(in: .whitespacesAndNewlines)
                let tr = p.translated.trimmingCharacters(in: .whitespacesAndNewlines)
                if tr.isEmpty { return o }
                return o + "\n→ " + tr
            }.filter { !$0.isEmpty }
            translationPreview = chapterTranslationLines.prefix(12).joined(separator: "\n\n")
            if chapterBilingualHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chapterBilingualHTML = chapterTranslationLines.joined(separator: "\n\n")
            }
            showChapterTranslation = true
        } catch {
            chapterTranslationStatus = "翻译失败：\(error.localizedDescription)"
        }
    }

    private func extractText() async {
        isExtracting = true
        defer { isExtracting = false }
        var chunks = ReadiumContentExtract.extractFromBookDirectory(bookID: book.id)
        if chunks.isEmpty, let publication {
            chunks = await ReadiumContentExtract.extractPlainText(from: publication)
        }
        let joined = chunks.map { chunk -> String in
            return "[" + chunk.href + "]\n" + chunk.text
        }.joined(separator: "\n\n")
        extractPreview = String(joined.prefix(2500))
        if extractPreview.isEmpty {
            extractPreview = "未提取到文本（确认已导入并解压 EPUB）"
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
            tocItems = flattenTOC(toc, depth: 0)
            initialLocator = ReadiumLocatorStore.load(bookID: book.id)
            bookmarks = BookBookmarkStore.load(bookID: book.id)
            highlights = BookHighlightStore.load(bookID: book.id)
            if let m = BookReadingMode(rawValue: store.settings.bookDefaultReadingMode) {
                ttsMode = m
            }
            publication = pub
            let restored = initialLocator != nil ? "；已恢复 Locator" : ""
            status = "已打开\(restored)"
        } catch {
            status = "打开失败：\(error.localizedDescription)"
        }
    }


    private func handleLocationChange(_ locator: Locator) {
        locationSummary = Self.describe(locator)
        lastLocatorJSON = (try? locator.jsonString()) ?? locator.description
        if let total = locator.locations.totalProgression {
            progressFraction = min(1, max(0, total))
        }
        scheduleSave(locator)
    }

    private func handleHighlightFromSelection(_ locator: Locator) {
        let json = (try? locator.jsonString()) ?? ""
        guard !json.isEmpty else { return }
        _ = BookHighlightStore.add(bookID: book.id, locatorJSON: json)
        highlights = BookHighlightStore.load(bookID: book.id)
        bookmarkHint = "已从选区添加高亮（共 \(highlights.count)）"
    }


    @ViewBuilder

    /// 阅读页常驻工具条（在 WebView 外，保证可点）
    private var readerChromeBar: some View {
        HStack(spacing: 4) {
            chromeIconButton("bookmark", "添加书签") { addBookmarkAtCurrentLocation() }
            chromeIconButton("bookmark.fill", "书签") {
                bookmarks = BookBookmarkStore.load(bookID: book.id)
                showBookmarks = true
            }
            chromeIconButton("highlighter", "高亮") {
                highlights = BookHighlightStore.load(bookID: book.id)
                showHighlights = true
            }
            chromeIconButton("speaker.wave.2.fill", "朗读") {
                withAnimation { showChrome = true }
            }
            Spacer(minLength: 0)
            if !locationSummary.isEmpty {
                Text(locationSummary)
                    .font(AppTypography.caption())
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showChrome.toggle() }
            } label: {
                Image(systemName: showChrome ? "chevron.up.circle.fill" : "slider.horizontal.3")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 40, height: 36)
            }
            .accessibilityLabel(showChrome ? "收起工具" : "排版与朗读")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func chromeIconButton(_ systemName: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func floatingToolButton(systemName: String, label: String, size: CGFloat = 20, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func addBookmarkAtCurrentLocation() {
        var json = lastLocatorJSON
        if json.isEmpty, let loc = initialLocator {
            json = (try? loc.jsonString()) ?? ""
        }
        guard !json.isEmpty else {
            bookmarkHint = "尚未获得阅读位置，请先翻页或等待定位"
            return
        }
        let label = locationSummary.isEmpty ? "书签" : String(locationSummary.prefix(80))
        _ = BookBookmarkStore.add(bookID: book.id, title: label, locatorJSON: json)
        bookmarks = BookBookmarkStore.load(bookID: book.id)
        bookmarkHint = "已保存书签（共 \(bookmarks.count)）"
        showChrome = true
    }

    private func scheduleSave(_ locator: Locator) {
        saveTask?.cancel()
        let bookID = book.id
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            ReadiumLocatorStore.save(bookID: bookID, locator: locator)
            ReadiumStateSync.saveSnapshot(bookID: bookID)
        }
    }

    private func flattenTOC(_ links: [ReadiumShared.Link], depth: Int) -> [TOCItem] {
        var out: [TOCItem] = []
        for link in links {
            let name = link.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label: String
            if let name, !name.isEmpty {
                label = name
            } else {
                label = link.url().string
            }
            out.append(TOCItem(title: label, link: link, depth: depth))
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

    private static func hrefString(from locator: Locator) -> String {
        // Readium 3: Locator.href is AnyURL（.string 为非可选）
        locator.href.string
    }

    private static func locator(from json: String) -> Locator? {
        if let locator = try? Locator(json: JSONValue(jsonString: json), warnings: nil) {
            return locator
        }
        return try? Locator(legacyJSONString: json)
    }

    private static func snippet(_ locator: Locator) -> String {
        // Locator.text is non-optional; before/highlight/after are optional Strings.
        let before = locator.text.before ?? ""
        let highlight = locator.text.highlight ?? ""
        let after = locator.text.after ?? ""
        let s = (before + highlight + after).trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return locator.href.string }
        return s
    }

    private static func stripHTML(_ html: String) -> String {
        var s = html
        while let r = s.range(of: #"<[^>]+>"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

}
