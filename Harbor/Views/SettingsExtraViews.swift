import SwiftUI

struct TranslationSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var microsoftKeys: [String] = []
    @State private var newMicrosoftKey = ""
    @State private var deeplKeys: [String] = []
    @State private var newDeepLKey = ""
    @State private var showDeepLBatchEditor = false
    @State private var deepLBatchText = ""
    @State private var testingEngine: TranslationEngine?
    @State private var testMessage: String?
    @State private var testIsError = false
    /// 各引擎 Key 行旁的可用性：index -> true/false
    @State private var microsoftKeyOK: [Int: Bool] = [:]
    @State private var deeplKeyOK: [Int: Bool] = [:]

    var body: some View {
        @Bindable var settings = store.settings
        @Bindable var store = store
        Form {
            Section {
                Picker("目标语言", selection: $settings.targetLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
            } header: {
                Text("目标语言")
            } footer: {
                Text("翻译引擎将内容译为目标语言。摘要/解释的输出语言在「AI → 功能默认」中配置。目标为简体/繁体时，若正文是另一侧中文，会自动做繁简转换。")
            }

            Section {
                Toggle("校验译文语种", isOn: $settings.verifyTranslationLanguage)
            } header: {
                Text("质量")
            } footer: {
                Text("开启后，若译文不像目标语言（例如仍是英文），将自动换用下一翻译引擎重试；全部未通过时保留最后一次结果。短文本、URL、数字不校验。")
            }

            Section {
                ForEach(store.translationEngineChain, id: \.self) { engine in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(engine.rawValue)
                            if !store.isTranslationEngineReady(engine) {
                                Text("未配置 Key，将自动跳过")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        if store.translationEngineChain.count > 1 {
                            Button(role: .destructive) {
                                store.toggleTranslationEngineInChain(engine)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("从列表移除")
                        }
                    }
                }
                .onMove { source, dest in
                    store.moveTranslationEngine(from: source, to: dest)
                }
                Menu {
                    ForEach(TranslationEngine.allCases, id: \.self) { engine in
                        if !store.translationEngineChain.contains(engine) {
                            Button(engine.rawValue) {
                                store.toggleTranslationEngineInChain(engine)
                            }
                        }
                    }
                } label: {
                    Label("添加引擎", systemImage: "plus")
                }
            } header: {
                Text("翻译引擎顺序")
            } footer: {
                Text("按列表从上到下使用。遇限流自动切换下一个；未配置 Key 的引擎会跳过。可拖动排序。")
            }

            Section {
                Picker("并发度", selection: $settings.translationConcurrency) {
                    Text("自动（推荐）").tag(0)
                    ForEach(1...8, id: \.self) { n in
                        Text("\(n) 路").tag(n)
                    }
                }
            } header: {
                Text("并发")
            } footer: {
                Text("同时请求数。自动：Google 3、MyMemory 4、AI 4。遇 429 请降到 1～2 或换引擎。")
            }


            // Google
            Section {
                engineHeader("Google 翻译", selected: store.translationEngineChain.first == .google)
                testButton(for: .google)
            } header: { Text("Google（免 Key）") }
            footer: { Text("使用免费接口 client=gtx，无需 API Key。并发固定为串行，降低 429 限流。") }


            // Microsoft
            Section {
                engineHeader("Microsoft 翻译", selected: store.translationEngineChain.first == .microsoft)
                ForEach(Array(microsoftKeys.enumerated()), id: \.offset) { idx, key in
                    HStack {
                        Text(maskSecret(key)).font(.system(.body, design: .monospaced))
                        keyStatusBadge(microsoftKeyOK[idx])
                        Spacer()
                        Button(role: .destructive) {
                            microsoftKeys.remove(at: idx)
                            store.saveMicrosoftKeys(microsoftKeys)
                            microsoftKeyOK.removeValue(forKey: idx)
                        } label: { Image(systemName: "trash") }
                    }
                }
                HStack {
                    TextField("添加 Microsoft API Key", text: $newMicrosoftKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("添加") {
                        let k = newMicrosoftKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty else { return }
                        microsoftKeys.append(k)
                        store.saveMicrosoftKeys(microsoftKeys)
                        newMicrosoftKey = ""
                    }
                }
                TextField("资源区域（如 eastasia / eastus / global）", text: $settings.microsoftTranslateRegion)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                testButton(for: .microsoft)
            } header: { Text("Microsoft（多 Key）") }
            footer: { Text("多 Key 自动轮询；无效/限流 Key 自动跳过。区域需与 Azure 资源位置一致。") }

            // DeepL
            Section {
                engineHeader("DeepL", selected: store.translationEngineChain.first == .deepl)
                ForEach(Array(deeplKeys.enumerated()), id: \.offset) { idx, key in
                    HStack {
                        Text(maskSecret(key)).font(.system(.body, design: .monospaced))
                        keyStatusBadge(deeplKeyOK[idx])
                        Spacer()
                        Button(role: .destructive) {
                            deeplKeys.remove(at: idx)
                            store.saveDeepLKeys(deeplKeys)
                            deeplKeyOK.removeValue(forKey: idx)
                        } label: { Image(systemName: "trash") }
                    }
                }
                HStack {
                    TextField("添加 Key（支持逗号/换行批量）", text: $newDeepLKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("添加") {
                        addDeepLKeys(from: newDeepLKey)
                        newDeepLKey = ""
                    }
                }
                Button {
                    deepLBatchText = deeplKeys.joined(separator: "\n")
                    showDeepLBatchEditor = true
                } label: {
                    Label("批量粘贴 / 编辑全部 Key", systemImage: "doc.on.clipboard")
                }
                testButton(for: .deepl)
            } header: { Text("DeepL（多 Key）") }
            footer: {
                Text("支持一次粘贴多个 Key（换行、逗号、分号或空格分隔），自动去重。低并发：固定顺序，额度耗尽（456）再换下一把；高并发：轮询分配，429 冷却约 5 分钟，456 本会话剔除。无效 Key 约 1 小时；全部失败回退 Google。")
            }

            // MyMemory
            Section {
                engineHeader("MyMemory（免 Key）", selected: store.translationEngineChain.first == .mymemory)
                testButton(for: .mymemory)
            } header: { Text("MyMemory") }
            footer: { Text("按 IP 有日配额；限流时请换引擎或稍后再试。") }

            // Lingva
            Section {
                engineHeader("Lingva（免 Key）", selected: store.translationEngineChain.first == .lingva)
                TextField("自定义实例 URL（可选）", text: $settings.lingvaCustomBase)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                testButton(for: .lingva)
            } header: { Text("Lingva") }
            footer: { Text("公共实例：lingva.ml / plausibility.cloud / lunar.icu / projectsegfau.lt / garudalinux.org。也可填自定义实例。") }


            // AI
            Section {
                engineHeader("AI 翻译", selected: store.translationEngineChain.first == .ai)
                Text("在「AI → AI 服务商」中配置 Provider 与 Key，可对单个 Provider 左滑「测试连接」。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                testButton(for: .ai)
            } header: { Text("AI 翻译") }

            if let testMessage {
                Section {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: testIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(testIsError ? Color.red : Color.green)
                        Text(testMessage)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(testIsError ? Color.red : Color.secondary)
                            .textSelection(.enabled)
                    }
                } header: { Text("测试连接结果") }
            }
        }
        .navigationTitle("翻译设置")
        .navigationBarTitleDisplayMode(.inline)
        .appFormChrome()
        .onDisappear { store.persistSettings() }
        .onChange(of: store.translationConcurrency) { _, _ in store.persistSettings() }
        .environment(\.editMode, .constant(.active))
        .onChange(of: store.microsoftTranslateRegion) { _, _ in store.persistSettings() }
        .onChange(of: store.lingvaCustomBase) { _, _ in store.persistSettings() }
        .onAppear {
            microsoftKeys = store.loadMicrosoftKeys()
            deeplKeys = store.loadDeepLKeys()
        }
        .sheet(isPresented: $showDeepLBatchEditor) {
            NavigationStack {
                TextEditor(text: $deepLBatchText)
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
                    .navigationTitle("DeepL Keys")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showDeepLBatchEditor = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                replaceDeepLKeys(from: deepLBatchText)
                                showDeepLBatchEditor = false
                            }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: store.targetLanguage) { _, _ in store.persistSettings() }
        .onChange(of: store.verifyTranslationLanguage) { _, _ in store.persistSettings() }
        .onChange(of: store.aiOutputLanguage) { _, _ in store.persistSettings() }
    }

    /// 解析批量 Key：换行 / 逗号 / 分号 / 空白
    private func parseAPIKeys(_ raw: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        let parts = raw.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        var ordered: [String] = []
        for p in parts where seen.insert(p).inserted {
            ordered.append(p)
        }
        return ordered
    }

    private func addDeepLKeys(from raw: String) {
        let incoming = parseAPIKeys(raw)
        guard !incoming.isEmpty else { return }
        var seen = Set(deeplKeys)
        var added = 0
        for k in incoming where seen.insert(k).inserted {
            deeplKeys.append(k)
            added += 1
        }
        guard added > 0 else { return }
        store.saveDeepLKeys(deeplKeys)
        deeplKeyOK = [:]
    }

    private func replaceDeepLKeys(from raw: String) {
        deeplKeys = parseAPIKeys(raw)
        store.saveDeepLKeys(deeplKeys)
        deeplKeyOK = [:]
    }

    private func maskSecret(_ key: String) -> String {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.count > 8 else { return String(repeating: "•", count: max(4, k.count)) }
        return String(k.prefix(3)) + "…" + String(k.suffix(4))
    }

    @ViewBuilder
    private func keyStatusBadge(_ ok: Bool?) -> some View {
        if let ok {
            Text(ok ? "可用" : "不可用")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ok ? Color.green : Color.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((ok ? Color.green : Color.red).opacity(0.12))
                .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private func engineHeader(_ title: String, selected: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 15, weight: .medium))
            Spacer()
            if selected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.primary)
            }
        }
    }

    private func testButton(for engine: TranslationEngine) -> some View {
        Button {
            Task { await runTest(engine) }
        } label: {
            HStack {
                if testingEngine == engine {
                    ProgressView().scaleEffect(0.85)
                    Text("测试中…")
                } else {
                    Label("测试连接", systemImage: "network")
                }
                Spacer()
            }
        }
        .disabled(testingEngine != nil)
    }

    @MainActor
    private func runTest(_ engine: TranslationEngine) async {
        testingEngine = engine
        testMessage = nil
        testIsError = false
        defer { testingEngine = nil }
        store.saveMicrosoftKeys(microsoftKeys)
        store.saveDeepLKeys(deeplKeys)
        store.persistSettings()

        switch engine {
        case .google:
            do {
                let msg = try await store.testTranslationEngine(.google)
                testMessage = msg
                testIsError = false
            } catch {
                testMessage = error.localizedDescription
                testIsError = true
            }
            return
        case .microsoft:
            microsoftKeyOK = [:]
            guard !microsoftKeys.isEmpty else {
                testMessage = "Microsoft：未配置 API Key"
                testIsError = true
                return
            }
            var okCount = 0
            for (i, key) in microsoftKeys.enumerated() {
                let ok = await store.probeMicrosoftKey(key)
                microsoftKeyOK[i] = ok
                if ok { okCount += 1 }
            }
            testMessage = "Microsoft：\(okCount)/\(microsoftKeys.count) 个 Key 可用"
            testIsError = okCount == 0
            return
        case .deepl:
            deeplKeyOK = [:]
            guard !deeplKeys.isEmpty else {
                testMessage = "DeepL：未配置 API Key"
                testIsError = true
                return
            }
            var okCount = 0
            for (i, key) in deeplKeys.enumerated() {
                let ok = await store.probeDeepLKey(key)
                deeplKeyOK[i] = ok
                if ok { okCount += 1 }
            }
            testMessage = "DeepL：\(okCount)/\(deeplKeys.count) 个 Key 可用"
            testIsError = okCount == 0
            return
        default:
            break
        }

        do {
            let msg = try await store.testTranslationEngine(engine)
            testMessage = msg
            testIsError = false
        } catch {
            testMessage = error.localizedDescription
            testIsError = true
        }
    }
}


// MARK: - 文章黑名单（与 AI 黑名单独立）

struct ArticleBlacklistSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var newTerm = ""
    @State private var appliedCount: Int?

    var body: some View {
        @Bindable var settings = store.settings
        @Bindable var store = store
        Form {
            Section {
                if store.articleBlacklistTerms.isEmpty {
                    Text("暂无关键词").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.articleBlacklistTerms.enumerated()), id: \.offset) { index, term in
                        HStack {
                            Text(term)
                            Spacer()
                            Button {
                                store.articleBlacklistTerms.remove(at: index)
                                store.persistSettings()
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                HStack {
                    TextField("关键词，如广告、招聘", text: $newTerm)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { addTerm() }
                    Button("添加") { addTerm() }
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("关键词")
            } footer: {
                Text("标题或摘要包含任一关键词时，自动标为已读并按未读规则隐藏。与 AI 黑名单互不影响，不区分大小写。")
            }

            if !store.articleBlacklistTerms.isEmpty {
                Section {
                    Button("立即应用到已有文章") {
                        let n = store.applyArticleBlacklist()
                        appliedCount = n
                    }
                    if let appliedCount {
                        Text(appliedCount == 0 ? "没有新的命中条目" : "已将 \(appliedCount) 篇标为已读")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("文章黑名单")
        .navigationBarTitleDisplayMode(.inline)
        .appFormChrome()
    }

    private func addTerm() {
        let term = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let exists = store.articleBlacklistTerms.contains { $0.caseInsensitiveCompare(term) == .orderedSame }
        guard !exists else { newTerm = ""; return }
        store.articleBlacklistTerms.append(term)
        store.persistSettings()
        newTerm = ""
        appliedCount = store.applyArticleBlacklist()
    }
}


import UniformTypeIdentifiers

struct SettingsExportPicker: UIViewControllerRepresentable {
    let url: URL
    var onDismiss: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // asCopy: true 避免系统移动临时文件后路径失效
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        picker.shouldShowFileExtensions = true
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDismiss: () -> Void
        init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            DispatchQueue.main.async { self.onDismiss() }
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            DispatchQueue.main.async { self.onDismiss() }
        }
    }
}

struct SettingsImportPicker: UIViewControllerRepresentable {
    /// 成功时回调已读入的 Data；取消为 nil；读失败时 errorMessage 非空
    var onPick: (_ data: Data?, _ fileName: String?, _ errorMessage: String?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // json / data / plainText：兼容旧备份扩展名缺失或被标成 text
        let types: [UTType] = [.json, .data, .plainText, .item]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.shouldShowFileExtensions = true
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Data?, String?, String?) -> Void
        init(onPick: @escaping (Data?, String?, String?) -> Void) { self.onPick = onPick }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            DispatchQueue.main.async { self.onPick(nil, nil, nil) }
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                DispatchQueue.main.async { self.onPick(nil, nil, nil) }
                return
            }
            // 在 picker 仍持有临时副本时同步读完，避免 sheet 关闭后路径失效
            do {
                let data = try HarborDocumentRead.data(from: url)
                let name = url.lastPathComponent
                DispatchQueue.main.async { self.onPick(data, name, nil) }
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async { self.onPick(nil, url.lastPathComponent, msg) }
            }
        }
    }
}



/// 从文件选择器 URL 可靠读入 Data（安全作用域 + 协调器 + 拷贝到本应用临时目录）
enum HarborDocumentRead {
    static func data(from url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var data: Data?
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, error: &coordError) { coordinated in
            data = try? Data(contentsOf: coordinated, options: [.mappedIfSafe])
        }
        if let data, !data.isEmpty { return data }

        if let d = try? Data(contentsOf: url, options: [.mappedIfSafe]), !d.isEmpty {
            return d
        }

        // 再拷到沙盒临时路径后读（iCloud / Files 未完成下载或 asCopy 生命周期问题）
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("harbor-import-\(UUID().uuidString)-\(url.lastPathComponent)")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            defer { try? FileManager.default.removeItem(at: dest) }
            let d = try Data(contentsOf: dest)
            if d.isEmpty {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileReadCorruptFileError,
                    userInfo: [NSLocalizedDescriptionKey: "文件为空"]
                )
            }
            return d
        } catch {
            if let coordError { throw coordError }
            throw error
        }
    }
}

