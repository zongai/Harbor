import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.theme) private var theme

    @State private var showClearCacheOptions = false
    @State private var confirmClearInterest = false

    private var ttsRateLabel: String {
        let r = store.ttsRate
        if abs(r - 1.0) < 0.001 { return "1.0× 正常" }
        return String(format: "%.2f×", r)
    }

    var body: some View {
        @Bindable var settings = store.settings
        @Bindable var store = store
        NavigationStack {
            Form {
                // MARK: 阅读
                Section {
                    NavigationLink {
                        ReadingAppearanceSettingsView()
                    } label: {
                        Label("外观", systemImage: "paintpalette")
                    }
                    NavigationLink {
                        ReadingTTSSettingsView()
                    } label: {
                        HStack {
                            Label("朗读", systemImage: "speaker.wave.2")
                            Spacer()
                            Text(ttsRateLabel)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    NavigationLink {
                        BookReadingModeSettingsView()
                    } label: {
                        Label("书籍", systemImage: "books.vertical")
                    }
                } header: {
                    Text("阅读")
                } footer: {
                    Text("外观影响列表与阅读页；朗读语速与音色由文章与书籍共用；书籍仅配置默认阅读模式。")
                }

                // MARK: 订阅（与「阅读」同级：入口 → 二级页）
                Section {
                    NavigationLink {
                        SubscriptionListDisplaySettingsView()
                    } label: {
                        Label("列表显示", systemImage: "list.bullet.rectangle")
                    }
                    NavigationLink {
                        SubscriptionFullContentSettingsView()
                    } label: {
                        Label("全文获取", systemImage: "newspaper")
                    }
                    NavigationLink {
                        SubscriptionContentFilterSettingsView()
                    } label: {
                        HStack {
                            Label("内容过滤", systemImage: "line.3.horizontal.decrease.circle")
                            Spacer()
                            if !store.articleBlacklistTerms.isEmpty {
                                Text("\(store.articleBlacklistTerms.count)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("订阅")
                } footer: {
                    Text("源的添加、分组与刷新在「订阅」页；此处配置列表展示、全文与内容过滤。")
                }

                // MARK: AI
                Section {
                    NavigationLink(destination: AISettingsView()) {
                        HStack {
                            Label("AI 服务商与功能", systemImage: "wand.and.stars")
                            Spacer()
                            Text(store.aiProviders.isEmpty ? "未配置" : "\(store.aiProviders.count) 个")
                                .foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        AIPromptsRootView()
                    } label: {
                        Label("提示词", systemImage: "text.bubble")
                    }
                } header: {
                    Text("AI")
                } footer: {
                    Text("服务商与默认引擎在「AI 服务商与功能」；摘要/翻译/审校/解释 Prompt 在「提示词」。")
                }

                // MARK: 翻译
                Section {
                    NavigationLink(destination: TranslationSettingsView()) {
                        HStack {
                            Label("翻译", systemImage: "globe")
                            Spacer()
                            Text(store.targetLanguage.displayName)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("翻译")
                } footer: {
                    Text("目标语言、引擎顺序与各引擎 Key。AI 翻译依赖「AI 服务商」中的 Provider。")
                }

                // MARK: 同步与数据
                Section {
                    NavigationLink {
                        CloudSyncSettingsView()
                    } label: {
                        Label("云同步", systemImage: "icloud")
                    }
                    NavigationLink {
                        StorageSettingsView()
                    } label: {
                        Label("存储", systemImage: "internaldrive")
                    }
                    NavigationLink {
                        SettingsImportExportView()
                    } label: {
                        Label("导入与导出", systemImage: "square.and.arrow.up.on.square")
                    }
                } header: {
                    Text("同步与数据")
                } footer: {
                    Text("云同步、缓存保留与设置备份。清除缓存在底部「危险操作」。")
                }

                // MARK: 危险操作（页面底部）
                Section {
                    Button(role: .destructive) {
                        showClearCacheOptions = true
                    } label: {
                        Label("清除缓存…", systemImage: "trash")
                    }
                    .disabled(store.isClearingCache)

                    Button(role: .destructive) {
                        confirmClearInterest = true
                    } label: {
                        Label("清空兴趣画像", systemImage: "person.crop.circle.badge.minus")
                    }
                    .disabled(!store.smartInterestFilterEnabled && store.interestWeights.isEmpty)
                } header: {
                    Text("危险操作")
                } footer: {
                    Text("清除缓存不删除订阅与已读状态。清空兴趣画像将删除根据收藏与「不感兴趣」学习到的词权重，无法恢复。")
                }

                // MARK: 关于
                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(AppVersion.display).foregroundStyle(.secondary)
                    }
                    if let pid = store.defaultSummaryProviderID,
                       let provider = store.aiProviders.first(where: { $0.id == pid }) {
                        HStack {
                            Text("默认摘要")
                            Spacer()
                            Text(provider.name).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Text("翻译引擎")
                        Spacer()
                        Text(store.translationEngineChain.map(\.rawValue).joined(separator: " → "))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } header: {
                    Text("关于")
                } footer: {
                    Text("Harbor · 观澜")
                }
            }
            .appFormChrome()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .confirmationDialog("清除缓存", isPresented: $showClearCacheOptions, titleVisibility: .visible) {
                Button("全部（全文 + 语音 + 译文）", role: .destructive) {
                    Task {
                        await store.clearOfflineContentCacheAsync()
                        BookTTSController.clearAllCaches()
                        BookTranslationService.clearAll()
                    }
                }
                Button("仅文章全文", role: .destructive) {
                    Task { await store.clearOfflineContentCacheAsync() }
                }
                Button("仅离线语音", role: .destructive) {
                    BookTTSController.clearAllCaches()
                }
                Button("仅书籍译文", role: .destructive) {
                    BookTranslationService.clearAll()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请选择要清除的缓存类型。此操作不可撤销。")
            }
            .confirmationDialog("清空兴趣画像？", isPresented: $confirmClearInterest, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    store.interestWeights = [:]
                    store.persistSettings()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除根据收藏与「不感兴趣」学习到的词权重，无法恢复。")
            }
            .onDisappear { store.persistSettings() }
        }
    }
}

// MARK: - 订阅 · 列表显示

struct SubscriptionListDisplaySettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                Picker("标题显示", selection: $settings.titleDisplayMode) {
                    ForEach(TitleDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Toggle("显示已读文章", isOn: $settings.showReadArticles)
                Toggle("显示未读数", isOn: $settings.showUnreadCount)
                Picker("默认排序", selection: $settings.feedSortMode) {
                    ForEach(FeedSortMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: store.feedSortMode) { _, _ in store.persistSettings() }
            } header: {
                Text("列表显示")
            } footer: {
                Text("排序影响订阅列表顺序。源的添加、分组与刷新在「订阅」页。")
            }
        }
        .appFormChrome()
        .navigationTitle("列表显示")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.persistSettings() }
        .onChange(of: store.showReadArticles) { _, _ in store.persistSettings() }
        .onChange(of: store.showUnreadCount) { _, _ in store.persistSettings() }
        .onChange(of: store.titleDisplayMode) { _, _ in store.persistSettings() }
    }
}

// MARK: - 订阅 · 全文获取

struct SubscriptionFullContentSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                Toggle(isOn: $settings.googlebotFullContentFallbackEnabled) {
                    Label("Googlebot 回退", systemImage: "antenna.radiowaves.left.and.right")
                }
                .onChange(of: store.googlebotFullContentFallbackEnabled) { _, _ in
                    store.persistSettings()
                }
            } header: {
                Text("抓取增强")
            } footer: {
                Text("默认关闭。开启后：先用浏览器身份抓取；若正文过短或请求失败（非 Cloudflare 人机页），再以 Googlebot 身份重试一次。对部分向搜索引擎放行全文的站点有帮助，不能绕过强人机验证；请自行评估目标站服务条款。")
            }

            Section {
                Toggle(isOn: $settings.fullContentURLPrefixEnabled) {
                    Label("全文 URL 前缀", systemImage: "link.badge.plus")
                }
                .onChange(of: store.fullContentURLPrefixEnabled) { _, on in
                    if on { store.ensureFullContentURLPrefixesSeeded() }
                    store.persistSettings()
                }
            } header: {
                Text("全文 URL 前缀")
            } footer: {
                Text(store.fullContentURLPrefixEnabled
                     ? "可配置多个前缀，抓取失败或正文过短时按顺序自动切换。在订阅列表对源左滑/长按「开启全文 URL 前缀」后对该源生效；缓存仍按原始链接。"
                     : "开启后可配置多个代理前缀（默认含 freedium / wallhop / smry），再在订阅列表对指定源启用。")
            }

            if store.fullContentURLPrefixEnabled {
                Section {
                    ForEach(store.fullContentURLPrefixes) { entry in
                        FullContentURLPrefixRow(entry: entry)
                    }
                    .onDelete { indexSet in
                        for i in indexSet {
                            let id = store.fullContentURLPrefixes[i].id
                            store.removeFullContentURLPrefix(id: id)
                        }
                    }
                    .onMove { src, dst in
                        store.moveFullContentURLPrefix(from: src, to: dst)
                    }
                    Button {
                        store.addFullContentURLPrefix(
                            FullContentURLPrefixEntry(prefix: "https://", encodeOriginalURL: false, isEnabled: true)
                        )
                    } label: {
                        Label("添加前缀", systemImage: "plus.circle")
                    }
                    Button {
                        store.resetFullContentURLPrefixesToDefaults()
                    } label: {
                        Label("恢复默认前缀", systemImage: "arrow.counterclockwise")
                    }
                } header: {
                    Text("前缀列表（可拖动排序）")
                } footer: {
                    Text("「直接拼接」：前缀+原文，如 freedium-mirror.cfd/https://…\n「URL 编码」：前缀+编码链接，如 smry.ai/…?url=https%3A%2F%2F…\n「解锁 API」：POST {\"url\":原文}，用响应 post_url 抓正文（freedium unlock）")
                }
            }
        }
        .appFormChrome()
        .navigationTitle("全文获取")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.fullContentURLPrefixEnabled, store.fullContentURLPrefixes.count > 1 {
                EditButton()
            }
        }
        .onDisappear { store.persistSettings() }
    }
}

/// 单条全文 URL 前缀编辑行
private struct FullContentURLPrefixRow: View {
    @Environment(AppStore.self) private var store
    let entry: FullContentURLPrefixEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle(isOn: Binding(
                    get: { entry.isEnabled },
                    set: { on in
                        var e = entry
                        e.isEnabled = on
                        store.updateFullContentURLPrefix(e)
                    }
                )) {
                    Text(entry.mode.label)
                        .font(.subheadline.weight(.medium))
                }
            }
            TextField(entry.mode == .unlockAPI ? "解锁 API 地址" : "前缀 URL", text: Binding(
                get: { entry.prefix },
                set: { text in
                    var e = entry
                    e.prefix = text
                    store.updateFullContentURLPrefix(e)
                }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .font(.footnote.monospaced())

            Picker("使用方式", selection: Binding(
                get: { entry.mode },
                set: { m in
                    var e = entry
                    e.mode = m
                    // 切换到解锁 API 且仍是普通前缀时，填入默认 endpoint
                    if m == .unlockAPI,
                       !e.prefix.localizedCaseInsensitiveContains("unlock") {
                        e.prefix = "https://freedium.net/wp-json/freedium/v1/unlock"
                    }
                    store.updateFullContentURLPrefix(e)
                }
            )) {
                ForEach(FullContentURLPrefixMode.allCases, id: \.self) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)

            Text(previewExample)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(.vertical, 4)
    }

    private var previewExample: String {
        let sample = "https://www.example.com/article"
        switch entry.mode {
        case .unlockAPI:
            return "POST \(entry.prefix)  body {\"url\":\"…\"} → 用响应 post_url 抓正文"
        case .append, .encode:
            return "例：\(entry.apply(to: sample))"
        }
    }
}

// MARK: - 订阅 · 内容过滤

struct SubscriptionContentFilterSettingsView: View {
    @Environment(AppStore.self) private var store

    private var hasAIProviders: Bool { !store.aiProviders.isEmpty }

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                NavigationLink(destination: ArticleBlacklistSettingsView()) {
                    HStack {
                        Text("关键词黑名单")
                        Spacer()
                        if !store.articleBlacklistTerms.isEmpty {
                            Text("\(store.articleBlacklistTerms.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Group {
                    Toggle("智能兴趣过滤", isOn: $settings.smartInterestFilterEnabled)
                        .disabled(!hasAIProviders)
                    if store.smartInterestFilterEnabled {
                        Toggle("低分自动标已读", isOn: $settings.autoMarkLowInterestRead)
                        Toggle("列表按兴趣排序", isOn: $settings.sortByInterestScore)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("低分阈值 \(String(format: "%.2f", store.lowInterestThreshold))")
                                .font(.subheadline)
                            Slider(value: $settings.lowInterestThreshold, in: 0.1...0.7, step: 0.05)
                                .onChange(of: store.lowInterestThreshold) { _, _ in store.persistSettings() }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .opacity(hasAIProviders ? 1 : 0.45)
                .animation(.easeInOut(duration: 0.2), value: store.smartInterestFilterEnabled)
            } header: {
                Text("内容过滤")
            } footer: {
                if !hasAIProviders {
                    Text("关键词黑名单可独立使用。智能兴趣过滤需先在「AI → AI 服务商」添加至少一个 Provider。")
                } else if store.smartInterestFilterEnabled {
                    Text("根据收藏与「不感兴趣」学习词权重打分。清空画像请到设置底部「危险操作」。")
                } else {
                    Text("关键词命中后自动标已读。开启兴趣过滤后可配置阈值与排序。")
                }
            }
        }
        .appFormChrome()
        .navigationTitle("内容过滤")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.persistSettings() }
        .onChange(of: store.smartInterestFilterEnabled) { _, _ in store.persistSettings() }
        .onChange(of: store.autoMarkLowInterestRead) { _, _ in store.persistSettings() }
        .onChange(of: store.sortByInterestScore) { _, _ in store.persistSettings() }
    }
}

// MARK: - 同步与数据 · 云同步

struct CloudSyncSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { store.iCloudSyncEnabled },
                    set: { store.iCloudSyncEnabled = $0 }
                )) {
                    Label("云同步", systemImage: "icloud")
                }
                if store.iCloudSyncEnabled {
                    HStack {
                        Text("同步状态")
                        Spacer()
                        Text(store.iCloudLastSyncText.isEmpty ? "—" : store.iCloudLastSyncText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .transition(.opacity)
                    Button {
                        store.syncICloudNow()
                    } label: {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .transition(.opacity)
                }
            } header: {
                Text("云同步")
            } footer: {
                Text(store.iCloudSyncEnabled
                     ? "同步订阅源、分组与设置到同一 Apple ID 的其它设备。正文换机后刷新即可。API Key 经 iCloud 钥匙串同步。"
                     : "开启后可查看同步状态并手动立即同步。正文换机后刷新即可重新获取。")
            }
            .animation(.easeInOut(duration: 0.2), value: store.iCloudSyncEnabled)
        }
        .appFormChrome()
        .navigationTitle("云同步")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.persistSettings() }
    }
}

// MARK: - 同步与数据 · 存储

struct StorageSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var articleCacheText: String = "—"
    @State private var ttsCacheText: String = "—"
    @State private var bookTranslationCacheText: String = "—"
    @State private var cacheSizeText: String = "计算中…"

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                HStack {
                    Label("缓存占用", systemImage: "internaldrive")
                    Spacer()
                    Text(cacheSizeText).foregroundStyle(.secondary)
                }
                HStack {
                    Text("文章全文")
                    Spacer()
                    Text(articleCacheText).foregroundStyle(.secondary)
                }
                .font(.footnote)
                HStack {
                    Text("离线语音")
                    Spacer()
                    Text(ttsCacheText).foregroundStyle(.secondary)
                }
                .font(.footnote)
                HStack {
                    Text("书籍译文")
                    Spacer()
                    Text(bookTranslationCacheText).foregroundStyle(.secondary)
                }
                .font(.footnote)

                if store.isClearingCache {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: store.cacheClearProgress)
                        Text(store.cacheClearStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(value: $settings.readRetentionDays, in: 0...365) {
                    if store.readRetentionDays == 0 {
                        Text("已读保留：关闭自动清理")
                    } else {
                        Text("已读保留 \(store.readRetentionDays) 天")
                    }
                }
                .onChange(of: store.readRetentionDays) { _, _ in
                    store.persistSettings()
                    store.purgeOldReadArticles()
                }
                Stepper(value: $settings.fullContentCacheDays, in: 0...365) {
                    if store.fullContentCacheDays == 0 {
                        Text("全文缓存：不按时间清理")
                    } else {
                        Text("全文缓存 \(store.fullContentCacheDays) 天")
                    }
                }
                .onChange(of: store.fullContentCacheDays) { _, _ in
                    store.persistSettings()
                    store.pruneFullContentCache()
                }
            } header: {
                Text("存储")
            } footer: {
                Text("已读保留与全文缓存天数在启动与刷新时生效。清除缓存请到设置底部「危险操作」。")
            }

            Section {
                Toggle("Wi‑Fi 下预缓存全文与图片", isOn: $settings.wifiPrefetchFullContent)
                    .onChange(of: store.wifiPrefetchFullContent) { _, on in
                        store.persistSettings()
                        if on {
                            store.scheduleWifiPrefetch(reason: "settingOn")
                        } else {
                            store.cancelWifiPrefetch()
                        }
                    }
                if store.wifiPrefetchFullContent {
                    Toggle("仅未读文章", isOn: $settings.wifiPrefetchUnreadOnly)
                        .onChange(of: store.wifiPrefetchUnreadOnly) { _, _ in store.persistSettings() }
                    Stepper(value: $settings.wifiPrefetchMaxArticles, in: 5...100, step: 5) {
                        Text("每轮最多 \(store.wifiPrefetchMaxArticles) 篇")
                    }
                    .onChange(of: store.wifiPrefetchMaxArticles) { _, _ in store.persistSettings() }
                    if store.isWifiPrefetching {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(store.wifiPrefetchProgressText.isEmpty ? "预缓存中…" : store.wifiPrefetchProgressText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Button("停止") { store.cancelWifiPrefetch() }
                                .font(.caption)
                        }
                    }
                    Button("立即预缓存") {
                        store.scheduleWifiPrefetch(reason: "manual")
                    }
                    .disabled(store.isWifiPrefetching)
                }
            } header: {
                Text("离线预缓存")
            } footer: {
                Text("仅在 Wi‑Fi 且非低数据模式时自动进行。订阅刷新结束后会在后台预抓未读全文与正文图片；蜂窝网络下不会启动。内容缓存超过约 500MB 时自动跳过。")
            }
        }
        .appFormChrome()
        .navigationTitle("存储")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshCacheSizes() }
        .onDisappear { store.persistSettings() }
    }

    private func refreshCacheSizes() {
        articleCacheText = store.cacheSizeDescription()
        ttsCacheText = BookTTSController.formattedCacheSize()
        bookTranslationCacheText = BookTranslationService.formattedCacheSize()
        cacheSizeText = articleCacheText
    }
}

// MARK: - 同步与数据 · 导入与导出

private struct SettingsExportFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct SettingsImportExportView: View {
    @Environment(AppStore.self) private var store
    @State private var settingsExportItem: SettingsExportFileItem?
    @State private var showSettingsImport = false
    @State private var settingsIOMessage: String?
    @State private var exportIncludeSecrets = false
    @State private var showImportConfirm = false
    @State private var pendingImportData: Data?

    var body: some View {
        Form {
            Section {
                Toggle("导出设置时包含 API Key", isOn: $exportIncludeSecrets)
                Button {
                    do {
                        let data = try store.exportSettingsJSON(includeSecrets: exportIncludeSecrets)
                        let name = "Harbor-settings-\(Int(Date().timeIntervalSince1970)).json"
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                        if FileManager.default.fileExists(atPath: url.path) {
                            try? FileManager.default.removeItem(at: url)
                        }
                        try data.write(to: url, options: .atomic)
                        guard FileManager.default.fileExists(atPath: url.path) else {
                            settingsIOMessage = "导出失败：临时文件未写入"
                            return
                        }
                        // item 驱动 sheet，避免 isPresented + 可选 URL 竞态导致白屏
                        settingsExportItem = SettingsExportFileItem(url: url)
                    } catch {
                        settingsIOMessage = "导出失败：\(error.localizedDescription)"
                    }
                } label: {
                    Label("导出设置", systemImage: "square.and.arrow.up")
                }
                Button { showSettingsImport = true } label: {
                    Label("导入设置", systemImage: "square.and.arrow.down")
                }
                if let settingsIOMessage {
                    Text(settingsIOMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("导入与导出")
            } footer: {
                Text("导出包含全部可配置项：字体/主题/翻译/AI/TTS、阅读排版、iCloud 开关、订阅源列表与源级开关（全文/评论/自动翻译等）、分组与折叠状态、书籍阅读偏好、书架元数据与 TTS 断点、OPDS 书库。默认不含 API Key 与 OPDS 密码。本地 EPUB、译文/语音缓存、文章正文体积大不导出。勾选「包含 API Key」时一并导出密钥与 OPDS 密码。")
            }
        }
        .appFormChrome()
        .navigationTitle("导入与导出")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $settingsExportItem) { item in
            SettingsExportPicker(url: item.url) {
                settingsExportItem = nil
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showSettingsImport) {
            SettingsImportPicker { data, fileName, errorMessage in
                showSettingsImport = false
                if let errorMessage {
                    settingsIOMessage = "读取文件失败：\(errorMessage)"
                    return
                }
                guard let data, !data.isEmpty else { return }
                pendingImportData = data
                showImportConfirm = true
                if let fileName {
                    settingsIOMessage = "已选：\(fileName)（\(data.count) 字节）"
                }
            }
        }
        .alert("导入设置？", isPresented: $showImportConfirm) {
            Button("取消", role: .cancel) { pendingImportData = nil }
            Button("导入", role: .destructive) {
                guard let data = pendingImportData else { return }
                do {
                    try store.importSettingsJSON(data)
                    settingsIOMessage = "设置已导入"
                } catch {
                    settingsIOMessage = "导入失败：\(error.localizedDescription)"
                }
                pendingImportData = nil
            }
        } message: {
            Text("将覆盖当前偏好设置，并合并/恢复订阅源与源级开关、分组、书架进度与 OPDS。若文件含 API Key 也会写入。此操作不可撤销。")
        }
    }
}

// MARK: - 阅读 · 外观

struct ReadingAppearanceSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                NavigationLink {
                    Form {
                        ThemePalettePicker(selection: $settings.colorTheme)
                            .onChange(of: store.colorTheme) { _, _ in store.persistSettings() }
                    }
                    .navigationTitle("阅读主题")
                    .navigationBarTitleDisplayMode(.inline)
                    .appScreenBackground()
                } label: {
                    HStack {
                        Text("阅读主题")
                        Spacer()
                        Text(store.colorTheme.displayName)
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("深色模式", selection: $settings.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: store.appearanceMode) { _, _ in store.persistSettings() }

                NavigationLink {
                    Form {
                        ForEach(AppFontFamily.allCases) { family in
                            Button {
                                store.appFontFamily = family
                                store.persistSettings()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(family.displayName)
                                            .font(AppTypography.font(size: 16, weight: .medium, family: family))
                                            .foregroundStyle(Color.primary)
                                        Text(family.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if store.appFontFamily == family {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(store.colorTheme.tokens.accent)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .navigationTitle("字体")
                    .navigationBarTitleDisplayMode(.inline)
                    .appScreenBackground()
                } label: {
                    HStack {
                        Text("字体")
                        Spacer()
                        Text(store.appFontFamily.displayName)
                            .foregroundStyle(.secondary)
                    }
                }

                NavigationLink(destination: FontSettingsView()) {
                    HStack {
                        Text("字体与排版")
                        Spacer()
                        Text("字号 / 行高 / 段距")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("外观")
            } footer: {
                Text("字号随系统「更大字体」缩放。行高、段距与首行缩进可在「字体与排版」中细调。")
            }
        }
        .appFormChrome()
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.persistSettings() }
    }
}

// MARK: - 阅读 · 朗读

struct ReadingTTSSettingsView: View {
    @Environment(AppStore.self) private var store

    private var ttsRateLabel: String {
        let r = store.ttsRate
        if abs(r - 1.0) < 0.001 { return "1.0× 正常" }
        return String(format: "%.2f×", r)
    }

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                Picker("朗读音色", selection: $settings.ttsVoice) {
                    Text("自动（按语言）").tag("")
                    ForEach(EdgeTTS.popularVoices, id: \.id) { v in
                        Text(v.name).tag(v.id)
                    }
                }
                .onChange(of: store.ttsVoice) { _, _ in store.persistSettings() }

                HStack {
                    Text("默认朗读语速")
                    Spacer()
                    Text(ttsRateLabel)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $settings.ttsRate, in: 0.5...2.0, step: 0.05)
                    .onChange(of: settings.ttsRate) { _, v in
                        settings.bookTTSRate = v
                        store.persistSettings()
                    }

                Toggle("双语朗读自动选 Voice", isOn: $settings.bookAutoLanguageVoice)
                    .onChange(of: settings.bookAutoLanguageVoice) { _, _ in
                        store.persistSettings()
                    }
            } header: {
                Text("朗读")
            } footer: {
                Text("文章与书籍共用默认语速与音色。阅读中仍可临时调节。双语朗读按段落语种选 Edge Voice。Edge 在线语音，无需 API Key。")
            }
        }
        .appFormChrome()
        .navigationTitle("朗读")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.persistSettings() }
    }
}

// MARK: - 阅读 · 书籍（仅默认模式）

struct BookReadingModeSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.theme) private var theme
    @State private var readingMode: BookReadingMode = .original

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section {
                
                Picker("阅读引擎", selection: Binding(
                    get: { ReaderEngine.current },
                    set: { ReaderEngine.current = $0 }
                )) {
                    ForEach(ReaderEngine.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                Text("默认使用 Readium 3.11。可切回经典阅读器；书籍进度与书签按引擎分别保存。")
                    .font(AppTypography.caption())
                    .foregroundStyle(theme.muted)

Picker("默认阅读模式", selection: $readingMode) {
                    ForEach(BookReadingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .onChange(of: readingMode) { _, v in
                    settings.bookDefaultReadingMode = v.rawValue
                    store.persistSettings()
                }
                Picker("翻页方式", selection: Binding(
                    get: { BookLayoutMode(rawValue: settings.bookLayoutMode) ?? .scroll },
                    set: {
                        settings.bookLayoutMode = $0.rawValue
                        store.persistSettings()
                    }
                )) {
                    ForEach(BookLayoutMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } header: {
                Text("书籍")
            } footer: {
                Text("打开书籍时应用。阅读中可在「排版」随时改翻页与行高。朗读在「阅读 → 朗读」。")
            }
        }
        .appFormChrome()
        .navigationTitle("书籍")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            readingMode = BookReadingMode(rawValue: settings.bookDefaultReadingMode) ?? .original
        }
        .onDisappear { store.persistSettings() }
    }
}

// MARK: - 字号

struct FontSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var settings = store.settings
        @Bindable var store = store
        Form {
            Section {
                fontRow("分组标题", value: $settings.feedTitleFontSize, range: 13...24)
                fontRow("列表标题", value: $settings.listTitleFontSize, range: 14...26)
                fontRow("列表摘要", value: $settings.listSummaryFontSize, range: 12...20)
            } header: {
                Text("列表")
            }
            Section {
                fontRow("文章标题", value: $settings.readerTitleFontSize, range: 18...34)
                fontRow("正文字号", value: $settings.fontSize, range: 14...28)
                fontRow("AI 摘要", value: $settings.aiSummaryFontSize, range: 14...28)
            } header: {
                Text("阅读")
            }

            Section {
                metricRow("行高", value: $settings.readerLineHeight, range: 1.15...2.5, step: 0.05, format: "%.2f")
                metricRow("段间距", value: $settings.readerParagraphSpacing, range: 0.15...1.8, step: 0.05, format: "%.2f")
                metricRow("首行缩进 (em)", value: $settings.readerFirstLineIndentEm, range: 0...3.0, step: 0.5, format: "%.1f")
            } header: {
                Text("段落排版")
            } footer: {
                Text("行高 / 段距 / 首行缩进作用于文章与书籍正文。首行缩进为 0 时关闭。跟随系统「更大字体」时字号会在基准上再缩放。")
            }
        }
        .appFormChrome()
        .navigationTitle("字体与排版")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.persistSettings() }
    }

    private func fontRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue))").foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: 1)
                .onChange(of: value.wrappedValue) { _, _ in store.persistSettings() }
        }
    }

    private func metricRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .onChange(of: value.wrappedValue) { _, _ in store.persistSettings() }
        }
    }
}
