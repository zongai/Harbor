import SwiftUI
import UIKit

/// OPDS 书库浏览：瀑布流海报封面
struct OPDSBrowserView: View {
    @Environment(BookLibrary.self) private var library
    @Environment(\.theme) private var theme

    let rootTitle: String
    let rootURL: String
    var username: String? = nil
    var password: String? = nil

    private var resolvedUsername: String? {
        let u = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return u.isEmpty ? nil : u
    }
    private var resolvedPassword: String? {
        let p = password?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return p.isEmpty ? nil : p
    }

    @State private var feed: OPDSFeed?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var path: [String] = []
    @State private var downloadingID: String?
    @State private var downloadProgress: Double = 0
    @State private var statusMessage: String?
    @State private var downloadTask: Task<Void, Never>?
    /// 默认只显示尚未加入本地书架的书（按标题粗匹配）
    @State private var showOnlyNotInLibrary: Bool = true
    @State private var searchText: String = ""
    @State private var useListLayout: Bool = false
    @State private var detailEntry: OPDSEntry?
    @State private var loadMoreError: String?
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<String> = []
    @State private var showDownloadQueue: Bool = false
    /// 当前列表是否来自目录搜索结果（有 searchURL 时）
    @State private var isCatalogSearchActive: Bool = false
    @State private var searchError: String?

    private var navigationEntries: [OPDSEntry] {
        (feed?.entries ?? []).filter(\.isNavigation)
    }

    private var allPublications: [OPDSEntry] {
        (feed?.entries ?? []).filter { !$0.isNavigation }
    }

    private var libraryTitleKeys: Set<String> {
        Set(library.books.map { Self.normalizeTitle($0.title) })
    }

    private var publicationEntries: [OPDSEntry] {
        var all = allPublications
        if showOnlyNotInLibrary {
            all = all.filter { !libraryTitleKeys.contains(Self.normalizeTitle($0.title)) }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            all = all.filter {
                $0.title.lowercased().contains(q)
                    || $0.authors.joined(separator: " ").lowercased().contains(q)
            }
        }
        return all
    }

    private static func normalizeTitle(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    var body: some View {
        Group {
            if isLoading && feed == nil {
                ProgressView("加载中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, feed == nil {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await load(url: rootURL) }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.md) {
                        if let statusMessage {
                            Text(statusMessage)
                                .font(AppTypography.caption())
                                .foregroundStyle(theme.muted)
                                .padding(.horizontal, AppSpacing.md)
                        }

                        if downloadingID != nil {
                            ProgressView(value: downloadProgress)
                                .padding(.horizontal, AppSpacing.md)
                        }

                        if !navigationEntries.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(navigationEntries) { entry in
                                        if let nav = entry.navigationURL {
                                            NavigationLink {
                                                OPDSBrowserView(
                                                    rootTitle: entry.title,
                                                    rootURL: nav,
                                                    username: username,
                                                    password: password
                                                )
                                            } label: {
                                                Text(entry.title)
                                                    .font(AppTypography.caption())
                                                    .foregroundStyle(theme.text)
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 8)
                                                    .background(theme.card, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .padding(.horizontal, AppSpacing.md)
                            }
                        }

                        if allPublications.isEmpty && navigationEntries.isEmpty && feed != nil {
                            Text("此目录暂无条目")
                                .font(AppTypography.body())
                                .foregroundStyle(theme.muted)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 40)
                        } else if publicationEntries.isEmpty && !allPublications.isEmpty {
                            VStack(spacing: 10) {
                                Text(showOnlyNotInLibrary ? "没有未入库的书籍" : "暂无条目")
                                    .font(AppTypography.body())
                                    .foregroundStyle(theme.muted)
                                if showOnlyNotInLibrary {
                                    Button("显示全部书籍") { showOnlyNotInLibrary = false }
                                        .font(AppTypography.caption())
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                        } else if !publicationEntries.isEmpty {
                            publicationsBlock
                        }

                        if let next = feed?.nextURL {
                            Button {
                                Task { await load(url: next, append: true) }
                            } label: {
                                if isLoading {
                                    ProgressView()
                                        .frame(maxWidth: .infinity)
                                        .padding()
                                } else {
                                    Text("加载更多")
                                        .font(AppTypography.body())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                }
                            }
                            .buttonStyle(.bordered)
                            .padding(.horizontal, AppSpacing.md)
                            .padding(.bottom, AppSpacing.lg)
                            .disabled(isLoading)
                        }
                    }
                    .padding(.vertical, AppSpacing.sm)
                }
            }
        }
        .appScreenBackground()
        .navigationTitle(feed?.title ?? rootTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { browserToolbar }
        .searchable(text: $searchText, prompt: (feed?.searchURL != nil) ? "搜索书库（Calibre）" : "搜索本页书名/作者")
        .onSubmit(of: .search) {
            Task { await submitCatalogSearch() }
        }
        .sheet(isPresented: $showDownloadQueue) {
            NavigationStack {
                OPDSDownloadQueueView()
            }
        }
        .sheet(item: $detailEntry) { entry in
            NavigationStack {
                OPDSEntryDetailView(
                    entry: entry,
                    username: username,
                    password: password,
                    alreadyInLibrary: libraryTitleKeys.contains(Self.normalizeTitle(entry.title)),
                    onDownload: {
                        detailEntry = nil
                        startDownload(entry)
                    }
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .opdsDownloadCompleted)) { note in
            guard let file = note.userInfo?["fileURL"] as? URL,
                  let title = note.userInfo?["title"] as? String else { return }
            Task {
                do {
                    let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
                    if let existing = library.existingBook(matchingTitle: title, fileSize: size) {
                        try? FileManager.default.removeItem(at: file)
                        statusMessage = "已在书架：\(existing.title)"
                        return
                    }
                    statusMessage = "正在导入书架…"
                    let book = try await library.importEPUB(from: file)
                    try? FileManager.default.removeItem(at: file)
                    statusMessage = "已加入书架：\(book.title)"
                    NotificationCenter.default.post(name: .harborBookDataDidImport, object: nil)
                } catch {
                    statusMessage = "导入失败：\(error.localizedDescription)"
                }
            }
        }

        .task {
            OPDSDownloadQueue.shared.username = username
            OPDSDownloadQueue.shared.password = password
            await load(url: rootURL)
        }
        .onDisappear { /* O3: 不取消队列下载 */ }
    }



    @ToolbarContentBuilder
    private var browserToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                isSelecting.toggle()
                if !isSelecting { selectedIDs.removeAll() }
            } label: {
                Text(isSelecting ? "完成" : "选择")
                    .font(AppTypography.caption())
            }
        }
        if isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("下载(\(selectedIDs.count))") {
                    batchDownloadSelected()
                }
                .disabled(selectedIDs.isEmpty)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                useListLayout.toggle()
            } label: {
                Image(systemName: useListLayout ? "square.grid.2x2" : "list.bullet")
            }
            .accessibilityLabel(useListLayout ? "网格视图" : "列表视图")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showOnlyNotInLibrary.toggle()
            } label: {
                Text(showOnlyNotInLibrary ? "未入库" : "全部")
                    .font(AppTypography.caption())
            }
            .accessibilityLabel(showOnlyNotInLibrary ? "当前仅显示未入库，点按显示全部" : "当前显示全部，点按仅未入库")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showDownloadQueue = true
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .accessibilityLabel("下载队列")
        }
    }

    @ViewBuilder
    private var publicationsBlock: some View {
        if useListLayout {
            LazyVStack(spacing: 8) {
                ForEach(publicationEntries) { entry in
                    Button {
                        if isSelecting {
                            if selectedIDs.contains(entry.id) {
                                selectedIDs.remove(entry.id)
                            } else if entry.preferredEPUBURL != nil {
                                selectedIDs.insert(entry.id)
                            }
                        } else {
                            detailEntry = entry
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            if isSelecting {
                                Image(systemName: selectedIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIDs.contains(entry.id) ? theme.accent : theme.muted)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title)
                                    .font(AppTypography.listTitle())
                                    .foregroundStyle(theme.text)
                                    .multilineTextAlignment(.leading)
                                if !entry.authors.isEmpty {
                                    Text(entry.authors.joined(separator: "、"))
                                        .font(AppTypography.caption())
                                        .foregroundStyle(theme.muted)
                                }
                                if let summary = entry.summary, !summary.isEmpty {
                                    Text(summary)
                                        .font(AppTypography.listSummary())
                                        .foregroundStyle(theme.muted)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, AppSpacing.md)
        } else {
            let cols = max(2, Int((UIScreen.main.bounds.width - 32) / 160))
            WaterfallGrid(items: publicationEntries, columns: cols, spacing: 10) { entry in
                OPDSPosterCard(
                    entry: entry,
                    catalogRootURL: rootURL,
                    username: username,
                    password: password,
                    isDownloading: downloadingID == entry.id,
                    downloadProgress: downloadingID == entry.id ? downloadProgress : nil,
                    alreadyInLibrary: libraryTitleKeys.contains(Self.normalizeTitle(entry.title)),
                    onDownload: {
                        if isSelecting {
                            if selectedIDs.contains(entry.id) {
                                selectedIDs.remove(entry.id)
                            } else if entry.preferredEPUBURL != nil {
                                selectedIDs.insert(entry.id)
                            }
                        } else {
                            detailEntry = entry
                        }
                    }
                )
            }
            .padding(.horizontal, AppSpacing.md)
        }
    }

    private func submitCatalogSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        searchError = nil
        guard !q.isEmpty else {
            // 清空搜索词：回到根目录
            if isCatalogSearchActive {
                isCatalogSearchActive = false
                await load(url: rootURL)
            }
            return
        }
        // 优先用当前 feed 的 search；缺失则回根目录再取
        var searchLink = feed?.searchURL
        if searchLink == nil {
            do {
                let root = try await OPDSClient.fetchFeed(
                    from: rootURL,
                    username: resolvedUsername,
                    password: resolvedPassword
                )
                searchLink = root.searchURL
            } catch {
                searchError = error.localizedDescription
                statusMessage = "搜索失败：\(error.localizedDescription)"
                return
            }
        }
        guard let searchLink else {
            statusMessage = "当前目录无搜索接口，仅过滤本页结果"
            return
        }
        isLoading = true
        statusMessage = "正在搜索「\(q)」…"
        defer { isLoading = false }
        do {
            let result = try await OPDSClient.searchFeed(
                searchURL: searchLink,
                query: q,
                username: resolvedUsername,
                password: resolvedPassword
            )
            // 保留 searchURL 便于继续搜索
            var merged = result
            if merged.searchURL == nil {
                merged.searchURL = searchLink
            }
            feed = merged
            isCatalogSearchActive = true
            path = []
            statusMessage = result.entries.isEmpty ? "无搜索结果" : "搜索到 \(result.entries.filter { !$0.isNavigation }.count) 本"
        } catch {
            searchError = error.localizedDescription
            statusMessage = "搜索失败：\(error.localizedDescription)"
        }
    }

    private func load(url: String, append: Bool = false) async {

        isLoading = true
        errorMessage = nil
        do {
            let f = try await OPDSClient.fetchFeed(
                from: url,
                username: resolvedUsername,
                password: resolvedPassword
            )
            if append, var existing = feed {
                existing.entries.append(contentsOf: f.entries)
                existing.nextURL = f.nextURL
                if existing.searchURL == nil { existing.searchURL = f.searchURL }
                feed = existing
            } else {
                var loaded = f
                // 子目录常不带 search：保留根目录搜索链接
                if loaded.searchURL == nil, let kept = feed?.searchURL {
                    loaded.searchURL = kept
                }
                feed = loaded
                if url == rootURL {
                    isCatalogSearchActive = false
                }
            }
            if !append {
                if path.last != url, url != rootURL {
                    path.append(url)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func batchDownloadSelected() {
        let map = Dictionary(uniqueKeysWithValues: publicationEntries.map { ($0.id, $0) })
        for id in selectedIDs {
            guard let entry = map[id] else { continue }
            startDownload(entry)
        }
        selectedIDs.removeAll()
        isSelecting = false
        statusMessage = "已加入批量下载队列"
    }

    private func startDownload(_ entry: OPDSEntry) {
        guard let href = entry.preferredEPUBURL else {
            statusMessage = OPDSError.noEPUB.localizedDescription
            return
        }
        if library.books.contains(where: { Self.normalizeTitle($0.title) == Self.normalizeTitle(entry.title) }) {
            statusMessage = "书架中可能已有「\(entry.title)」，已加入下载队列"
        } else {
            statusMessage = "已加入下载队列：\(entry.title)"
        }
        downloadingID = entry.id
        OPDSDownloadQueue.shared.username = username
        OPDSDownloadQueue.shared.password = password
        OPDSDownloadQueue.shared.enqueue(id: entry.id, title: entry.title, url: href)
    }
}

// MARK: - Waterfall

private struct WaterfallGrid<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let columns: Int
    let spacing: CGFloat
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<columns, id: \.self) { col in
                LazyVStack(spacing: spacing) {
                    ForEach(itemsForColumn(col)) { item in
                        content(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func itemsForColumn(_ col: Int) -> [Item] {
        items.enumerated().compactMap { $0.offset % columns == col ? $0.element : nil }
    }
}

// MARK: - Poster card

private struct OPDSPosterCard: View {
    @Environment(\.theme) private var theme
    let entry: OPDSEntry
    var catalogRootURL: String? = nil
    var username: String?
    var password: String?
    var isDownloading: Bool
    var downloadProgress: Double?
    var alreadyInLibrary: Bool = false
    var onDownload: () -> Void

    var body: some View {
        Button(action: onDownload) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottom) {
                    OPDSCoverImage(
                        urlString: entry.coverURL,
                        catalogRootURL: catalogRootURL,
                        username: username,
                        password: password
                    )
                    .id(entry.coverURL ?? entry.id)
                    .aspectRatio(2 / 3, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipped()

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.75)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    if alreadyInLibrary {
                        Text("已入库")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(8)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(AppTypography.font(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if !entry.authors.isEmpty {
                            Text(entry.authors.joined(separator: " · "))
                                .font(AppTypography.caption())
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                        if isDownloading, let downloadProgress {
                            ProgressView(value: min(1, max(0, downloadProgress)))
                                .tint(.white)
                                .scaleEffect(x: 1, y: 0.7, anchor: .center)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)

                if let summary = entry.summary, !summary.isEmpty {
                    Text(summary)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }

                if entry.preferredEPUBURL != nil {
                    Label(isDownloading ? "下载中…" : "获取 EPUB", systemImage: "arrow.down.circle")
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isDownloading)
        .accessibilityLabel(entry.title)
        .accessibilityHint(entry.preferredEPUBURL != nil ? "下载并导入书架" : "无 EPUB")
    }

}

/// 支持可选 Basic 认证的封面图（按完整 URL 缓存；url 变化时重置状态）
private struct OPDSCoverImage: View {
    @Environment(\.theme) private var theme
    let urlString: String?
    /// 目录根地址：仅当封面与根同源时附加认证
    var catalogRootURL: String? = nil
    var username: String?
    var password: String?

    @State private var image: UIImage?
    @State private var failed = false
    @State private var loadedURL: String?

    var body: some View {
        Group {
            if let image, loadedURL == urlString {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed || urlString == nil || urlString?.isEmpty == true {
                ZStack {
                    LinearGradient(
                        colors: [theme.card, theme.card.opacity(0.7)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 6) {
                        Image(systemName: "book.closed.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(theme.muted)
                        Text("暂无封面")
                            .font(AppTypography.caption())
                            .foregroundStyle(theme.muted)
                    }
                }
            } else {
                ZStack {
                    theme.card
                    ProgressView()
                }
            }
        }
        .task(id: urlString) {
            await load()
        }
    }

    private func load() async {
        let target = urlString
        image = nil
        failed = false
        loadedURL = nil

        guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else {
            failed = true
            return
        }
        if let cached = OPDSCoverCache.image(for: urlString) {
            // 任务可能被取消/切换，只在仍指向同一 URL 时写入
            guard target == self.urlString else { return }
            image = cached
            loadedURL = urlString
            failed = false
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        // 仅同源才带 Basic（与 O0 一致）
        if shouldAttachCredentials(cover: url) {
            if let username, !username.isEmpty {
                let userPass = "\(username):\(password ?? "")"
                if let data = userPass.data(using: .utf8) {
                    request.setValue("Basic \(data.base64EncodedString())", forHTTPHeaderField: "Authorization")
                }
            }
        }
        do {
            let (data, response) = try await LimitedURLSession.data(
                for: request,
                limit: ResponseSizeLimit.opdsDownload,
                allowPrivateRedirect: true
            )
            guard target == self.urlString else { return }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                failed = true
                return
            }
            if let ui = UIImage(data: data) {
                image = ui
                loadedURL = urlString
                OPDSCoverCache.store(ui, for: urlString)
            } else {
                failed = true
            }
        } catch {
            guard target == self.urlString else { return }
            failed = true
        }
    }

    private func shouldAttachCredentials(cover: URL) -> Bool {
        guard let rootStr = catalogRootURL, let root = URL(string: rootStr) else {
            // 无根地址时保持旧行为：有账号就带（兼容）
            return username?.isEmpty == false
        }
        let cScheme = (cover.scheme ?? "").lowercased()
        let rScheme = (root.scheme ?? "").lowercased()
        let cHost = (cover.host ?? "").lowercased()
        let rHost = (root.host ?? "").lowercased()
        let cPort = cover.port ?? defaultPort(cScheme)
        let rPort = root.port ?? defaultPort(rScheme)
        return cScheme == rScheme && cHost == rHost && cPort == rPort
    }

    private func defaultPort(_ scheme: String) -> Int {
        scheme == "https" ? 443 : 80
    }
}

struct AddOPDSCatalogView: View {
    @Environment(OPDSCatalogStore.self) private var catalogs
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    @State private var title = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var testing = false
    @State private var testMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("名称（可选）", text: $title)
                TextField("OPDS URL", text: $url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            } footer: {
                Text("支持 http:// 与 https://。示例：http://192.168.1.10:8080/opds 或 https://example.com/opds")
            }
            Section {
                TextField("用户名（可选）", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码（可选）", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("使用 HTTP Basic 认证。密码保存在系统钥匙串，不会写入书库列表文件。")
            }
            if let testMessage {
                Section {
                    Text(testMessage)
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                }
            }
            Section {
                Button {
                    Task { await testAndSave() }
                } label: {
                    if testing {
                        ProgressView()
                    } else {
                        Text("验证并添加")
                    }
                }
                .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testing)
            }
        }
        .navigationTitle("添加 OPDS")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func testAndSave() async {
        testing = true
        testMessage = nil
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = password
        do {
            let feed = try await OPDSClient.fetchFeed(
                from: u,
                username: user.isEmpty ? nil : user,
                password: user.isEmpty ? nil : pass
            )
            let name = title.isEmpty ? feed.title : title
            if let err = catalogs.add(
                title: name,
                url: u,
                username: user.isEmpty ? nil : user,
                password: user.isEmpty ? nil : pass
            ) {
                testMessage = err
            } else {
                testMessage = "已添加：\(feed.title)（\(feed.entries.count) 条）"
                dismiss()
            }
        } catch {
            testMessage = error.localizedDescription
        }
        testing = false
    }
}


// MARK: - Entry detail (O3)

struct OPDSEntryDetailView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    let entry: OPDSEntry
    var username: String?
    var password: String?
    var alreadyInLibrary: Bool
    var onDownload: () -> Void

    var body: some View {
        List {
            Section {
                Text(entry.title)
                    .font(AppTypography.title())
                if !entry.authors.isEmpty {
                    Text(entry.authors.joined(separator: "、"))
                        .foregroundStyle(theme.muted)
                }
                if alreadyInLibrary {
                    Text("可能已在本地书架")
                        .font(AppTypography.caption())
                        .foregroundStyle(theme.muted)
                }
            }
            if let summary = entry.summary, !summary.isEmpty {
                Section("简介") {
                    Text(summary)
                        .font(AppTypography.body())
                }
            }
            Section("获取") {
                if entry.acquisitionLinks.isEmpty {
                    Text("无可用下载链接")
                        .foregroundStyle(theme.muted)
                } else {
                    ForEach(Array(entry.acquisitionLinks.enumerated()), id: \.offset) { _, link in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(link.type)
                                .font(AppTypography.caption())
                            Text(link.href)
                                .font(AppTypography.caption())
                                .foregroundStyle(theme.muted)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("下载 EPUB") {
                    onDownload()
                }
                .disabled(entry.preferredEPUBURL == nil)
            }
        }
    }
}
