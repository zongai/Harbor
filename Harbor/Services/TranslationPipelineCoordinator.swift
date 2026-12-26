import Foundation

/// 翻译管线：引擎链执行、单条/批量/长文、原生批量与 AI 分片
@MainActor
final class TranslationPipelineCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    func translateWithGoogle(_ text: String, targetLang: String) async throws -> String {
        try await GoogleTranslate.translate(text: text, targetLang: targetLang)
    }

    func translateWithMicrosoft(_ text: String, targetLang: String) async throws -> String {
        let region = store.microsoftTranslateRegion
        return try await store.apiKeyCoordinator.translateWithMicrosoftKeys(
            text: text,
            targetLang: targetLang,
            region: region
        ) { text, key, region, lang in
            try await MicrosoftTranslate.translate(text: text, apiKey: key, region: region, targetLang: lang)
        }
    }

    func translateWithDeepL(_ text: String, targetLang: String) async throws -> String {
        let high = self.resolvedTranslationConcurrency(for: .deepl) > 1
        do {
            return try await store.apiKeyCoordinator.translateWithDeepLKeys(
                text: text,
                targetLang: targetLang,
                highConcurrency: high
            ) { text, key, lang in
                try await DeepLTranslate.translate(text: text, apiKey: key, targetLang: lang)
            }
        } catch {
            // 全部 DeepL Key 失败后回退 Google（对齐拆分前行为）
            let lastError = error
            do {
                return try await GoogleTranslate.translate(text: text, targetLang: store.targetLanguage.googleCode)
            } catch {
                throw lastError
            }
        }
    }


    func translateTextsWithDeepL(_ texts: [String], targetLang: String) async -> [String?] {
        let allKeys = store.loadDeepLKeys()
        guard !allKeys.isEmpty else {
            return Array(repeating: nil, count: texts.count)
        }
        let high = self.resolvedTranslationConcurrency(for: .deepl) > 1
        let parallelism = high
            ? min(self.resolvedTranslationConcurrency(for: .deepl), max(1, allKeys.count))
            : 1
        return await self.translateNativeBatchParallel(texts, chunkSize: 30, parallelism: parallelism) { chunk in
            try await self.store.apiKeyCoordinator.withDeepLKey(highConcurrency: high) { key in
                try await DeepLTranslate.translate(texts: chunk, apiKey: key, targetLang: targetLang)
            }
        }
    }

    func translateTextsWithMicrosoft(_ texts: [String], targetLang: String) async -> [String?] {
        let keys = store.loadMicrosoftKeys()
        guard !keys.isEmpty else {
            return Array(repeating: nil, count: texts.count)
        }
        let region = store.microsoftTranslateRegion
        return await self.translateNativeBatchParallel(texts, chunkSize: 40, parallelism: min(3, max(1, keys.count))) { chunk in
            try await self.store.apiKeyCoordinator.withMicrosoftKey { key in
                try await MicrosoftTranslate.translate(
                    texts: chunk,
                    apiKey: key,
                    region: region,
                    targetLang: targetLang
                )
            }
        }
    }

    func isTranslationEngineReady(_ engine: TranslationEngine) -> Bool {
        switch engine {
        case .google, .mymemory, .lingva, .yandex, .azure: return true
        case .microsoft: return !store.loadMicrosoftKeys().isEmpty
        case .deepl: return !store.loadDeepLKeys().isEmpty
        case .ai:
            return store.aiProviders.contains { !store.loadAIKeys(for: $0.id).isEmpty }
        }
    }

    private func translateWithEngine(_ engine: TranslationEngine, text: String) async throws -> String {
        let lang = store.targetLanguage
        switch engine {
        case .google:
            return try await self.translateWithGoogle(text, targetLang: lang.googleCode)
        case .mymemory:
            return try await MyMemoryTranslate.translate(text: text, targetLang: lang.mymemoryCode)
        case .lingva:
            return try await LingvaTranslate.translate(
                text: text,
                targetLang: lang.googleCode,
                customBase: store.lingvaCustomBase.isEmpty ? nil : store.lingvaCustomBase
            )
        case .yandex:
            return try await YandexTranslate.translate(text: text, targetLang: lang.googleCode)
        case .azure:
            return try await AzureBingTranslate.translate(text: text, targetLang: lang.microsoftCode)
        case .microsoft:
            return try await self.translateWithMicrosoft(text, targetLang: lang.microsoftCode)
        case .deepl:
            return try await self.translateWithDeepL(text, targetLang: lang.deeplCode)
        case .ai:
            let preferred = store.defaultTranslationProviderID ?? store.defaultSummaryProviderID
            let template = store.translationPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppStore.defaultTranslationPrompt : store.translationPrompt
            var prompt = template
                .replacingOccurrences(of: "{{lang}}", with: lang.promptLabel)
                .replacingOccurrences(of: "{{text}}", with: text)
            if !template.contains("{{text}}") { prompt += "\n\n" + text }
            let (result, _) = try await store.callAIWithFailover(
                preferredID: preferred,
                probeText: text,
                maxTokens: 2048,
                buildPrompt: { prompt }
            )
            return result
        }
    }

    private func markTranslationEngineLimited(_ engine: TranslationEngine, minutes: Double = 5) {
        store.translationCoordinator.markLimited(engine, minutes: minutes)
    }

    private func isTranslationEngineCooling(_ engine: TranslationEngine) -> Bool {
        store.translationCoordinator.isCooling(engine)
    }

    func effectiveTranslationChain() -> [TranslationEngine] {
        store.translationCoordinator.effectiveChain(configured: store.translationEngineChain)
    }

    /// - Parameter excluding: 跳过的引擎（例如重译时排除某些引擎）
    func translateText(_ text: String, excluding: Set<TranslationEngine> = []) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 简繁转换：正文已是另一侧中文时本地映射，不走翻译 API（与设置说明一致）
        if ChineseScript.needsConversion(text: trimmed, to: store.targetLanguage) {
            let converted = ChineseScript.convert(trimmed, to: store.targetLanguage)
            if converted != trimmed {
                store.lastUsedTranslationEngine = nil
                TranslationCache.set(
                    converted,
                    text: trimmed,
                    targetLang: store.targetLanguage,
                    provider: "zh-script"
                )
                return converted
            }
        }

        // 缓存命中（参考 Readest：原文 + 目标语 + 引擎）
        let cacheProviders = self.effectiveTranslationChain().filter { !excluding.contains($0) }
        for engine in cacheProviders {
            if let cached = TranslationCache.get(
                text: trimmed,
                targetLang: store.targetLanguage,
                provider: engine.rawValue
            ), !cached.isEmpty {
                if self.isAcceptableTranslation(cached, source: trimmed) {
                    store.lastUsedTranslationEngine = engine
                    return cached
                }
                // 缓存译文不像目标语：跳过，走引擎重译
            }
        }

        let chain = self.effectiveTranslationChain().filter { !excluding.contains($0) }
        var lastError: Error = TranslationError.apiError("没有可用的翻译引擎")
        var lastRejected: String?
        for engine in chain {
            guard self.isTranslationEngineReady(engine) else { continue }
            do {
                let raw = try await self.translateWithEngine(engine, text: trimmed)
                var result = TranslationPolish.polish(raw, targetLang: store.targetLanguage)
                // API 结果若仍是另一侧中文，再做一次本地简繁对齐
                if ChineseScript.needsConversion(text: result, to: store.targetLanguage) {
                    result = ChineseScript.convert(result, to: store.targetLanguage)
                }
                if !self.isAcceptableTranslation(result, source: trimmed) {
                    lastRejected = result
                    continue
                }
                store.lastUsedTranslationEngine = engine
                TranslationCache.set(
                    result,
                    text: trimmed,
                    targetLang: store.targetLanguage,
                    provider: engine.rawValue
                )
                return result
            } catch {
                lastError = error
                if APIKeyCoordinator.keyFailureKind(error) == .limited {
                    self.markTranslationEngineLimited(engine)
                    continue
                }
                // 配置/鉴权类错误：跳过该引擎；其它错误也尝试下一个以提高成功率
                continue
            }
        }
        // 全部引擎语种校验未过：退回最后一次拒收结果，避免整段空白
        if let rejected = lastRejected, !rejected.isEmpty {
            return rejected
        }
        throw lastError
    }

    /// 判断译文是否已是目标语言（可关：设置 → 翻译 → 校验译文语种）
    func isAcceptableTranslation(_ result: String, source: String) -> Bool {
        guard store.verifyTranslationLanguage else { return true }
        let r = result.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !r.isEmpty else { return false }
        // 过短或几乎无字母：跳过启发式（URL、数字、符号）
        let letters = r.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if letters < 6 { return true }
        // 源文已是目标语则允许“几乎不变”
        if ListLanguageDetect.isMostlyTarget(s, language: store.targetLanguage) {
            return true
        }
        // 原样回显且源文非目标语 → 视为失败
        if r == s { return false }
        return ListLanguageDetect.isMostlyTarget(r, language: store.targetLanguage)
    }

    /// 解析实际并发度：显式参数 > 用户设置 > 引擎默认（偏稳，避免限流导致大片失败）
    func resolvedTranslationConcurrency(for engine: TranslationEngine, override: Int? = nil) -> Int {
        store.translationCoordinator.resolvedConcurrency(
            for: engine,
            userSetting: store.translationConcurrency,
            override: override
        )
    }

    /// 列表/批量翻译入口：按首选引擎选最优路径
    /// - DeepL / Microsoft：原生「一次请求多句」（非拼串），吞吐高且按条独立译
    /// - Google：kiss Google2 translateHtml（去重 + 按字符切批 + 并发池 + 按 index 回填）
    /// - AI：多 Provider 分片并发
    /// - Lingva / MyMemory：单条请求 + 受控并发
    /// 批量缺口用引擎链单条补齐，避免整批失败
    /// 简繁转换：已是另一侧中文的条目本地映射，不占用 API 名额
    func translateTexts(_ texts: [String], concurrency: Int? = nil) async -> [String?] {
        guard !texts.isEmpty else { return [] }
        let lang = store.targetLanguage

        // 先本地简繁转换，再对剩余条目走 API
        var results: [String?] = Array(repeating: nil, count: texts.count)
        var needAPI: [(Int, String)] = []
        needAPI.reserveCapacity(texts.count)
        for (i, text) in texts.enumerated() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                results[i] = ""
                continue
            }
            if ChineseScript.needsConversion(text: trimmed, to: lang) {
                let converted = ChineseScript.convert(trimmed, to: lang)
                if converted != trimmed {
                    results[i] = converted
                    TranslationCache.set(converted, text: trimmed, targetLang: lang, provider: "zh-script")
                    continue
                }
            }
            needAPI.append((i, text))
        }
        if needAPI.isEmpty { return results }

        let apiTexts = needAPI.map(\.1)
        let chain = self.effectiveTranslationChain()
        let primary = chain.first(where: { self.isTranslationEngineReady($0) && !self.isTranslationEngineCooling($0) })
            ?? chain.first(where: { self.isTranslationEngineReady($0) })
            ?? store.defaultTranslationEngine
        let limit = self.resolvedTranslationConcurrency(for: primary, override: concurrency)

        var apiResults: [String?]
        var usedPrimary = false

        switch primary {
        case .deepl:
            apiResults = await self.translateTextsWithDeepL(apiTexts, targetLang: store.targetLanguage.deeplCode)
            usedPrimary = apiResults.contains(where: { $0?.isEmpty == false })
            if usedPrimary { store.lastUsedTranslationEngine = .deepl }
        case .microsoft:
            apiResults = await self.translateTextsWithMicrosoft(apiTexts, targetLang: store.targetLanguage.microsoftCode)
            usedPrimary = apiResults.contains(where: { $0?.isEmpty == false })
            if usedPrimary { store.lastUsedTranslationEngine = .microsoft }
        case .ai:
            apiResults = await self.translateTextsWithAIProviders(apiTexts, perProviderConcurrency: max(1, limit))
            usedPrimary = apiResults.contains(where: { $0?.isEmpty == false })
            if usedPrimary { store.lastUsedTranslationEngine = .ai }
        case .google:
            // kiss 流程：缓存命中跳过 → Google2 批量 → 缺口单条补齐
            var batchOut: [String?] = Array(repeating: nil, count: apiTexts.count)
            var needFetch: [(Int, String)] = []
            for (j, t) in apiTexts.enumerated() {
                if let cached = TranslationCache.get(
                    text: t, targetLang: lang, provider: TranslationEngine.google.rawValue
                ), !cached.isEmpty {
                    batchOut[j] = cached
                } else {
                    needFetch.append((j, t))
                }
            }
            if !needFetch.isEmpty {
                let fetched = await GoogleTranslate.translate(
                    texts: needFetch.map(\.1),
                    targetLang: store.targetLanguage.googleCode
                )
                for (k, (j, _)) in needFetch.enumerated() where k < fetched.count {
                    batchOut[j] = fetched[k]
                }
            }
            apiResults = batchOut
            usedPrimary = apiResults.contains(where: { $0?.isEmpty == false })
            if usedPrimary { store.lastUsedTranslationEngine = .google }
        case .azure:
            // Bing Edge 免 Key 批量（与 Google2 同骨架）
            var batchOut: [String?] = Array(repeating: nil, count: apiTexts.count)
            var needFetch: [(Int, String)] = []
            for (j, t) in apiTexts.enumerated() {
                if let cached = TranslationCache.get(
                    text: t, targetLang: lang, provider: TranslationEngine.azure.rawValue
                ), !cached.isEmpty {
                    batchOut[j] = cached
                } else {
                    needFetch.append((j, t))
                }
            }
            if !needFetch.isEmpty {
                let fetched = await AzureBingTranslate.translate(
                    texts: needFetch.map(\.1),
                    targetLang: store.targetLanguage.microsoftCode
                )
                for (k, (j, _)) in needFetch.enumerated() where k < fetched.count {
                    batchOut[j] = fetched[k]
                }
            }
            apiResults = batchOut
            usedPrimary = apiResults.contains(where: { $0?.isEmpty == false })
            if usedPrimary { store.lastUsedTranslationEngine = .azure }
        case .mymemory, .lingva, .yandex:
            // 无稳定多句批量 API：并发单条（每条仍走完整引擎链，含简繁）
            let concurrent = await self.translateConcurrently(apiTexts, concurrency: limit)
            for (j, (origIdx, _)) in needAPI.enumerated() {
                if j < concurrent.count { results[origIdx] = concurrent[j] }
            }
            return results
        }

        // 首选批量有缺口时，用引擎链单条补（排除已失败的首选，避免重复撞限流）
        if apiResults.contains(where: { $0 == nil || $0?.isEmpty == true }) {
            let exclude: Set<TranslationEngine> = usedPrimary ? [primary] : []
            apiResults = await fillMissingTranslations(apiResults, texts: apiTexts, excluding: exclude, concurrency: limit)
        }
        // 批量结果润色 + 简繁对齐 + 语种校验 + 写入缓存
        let providerKey = primary.rawValue
        for j in apiResults.indices {
            guard let raw = apiResults[j], !raw.isEmpty else { continue }
            var polished = TranslationPolish.polish(raw, targetLang: lang)
            if ChineseScript.needsConversion(text: polished, to: lang) {
                polished = ChineseScript.convert(polished, to: lang)
            }
            let source = j < apiTexts.count ? apiTexts[j] : ""
            if !self.isAcceptableTranslation(polished, source: source) {
                // 留空走引擎链补译
                apiResults[j] = nil
                continue
            }
            apiResults[j] = polished
            if j < apiTexts.count {
                TranslationCache.set(polished, text: apiTexts[j], targetLang: lang, provider: providerKey)
            }
        }
        for (j, (origIdx, _)) in needAPI.enumerated() {
            if j < apiResults.count { results[origIdx] = apiResults[j] }
        }
        return results
    }
    private func translateTextsWithAIProviders(_ texts: [String], perProviderConcurrency: Int) async -> [String?] {
        let preferred = store.defaultTranslationProviderID ?? store.defaultSummaryProviderID
        let providers = store.orderedAIProviders(preferredID: preferred, forText: texts.first ?? "").filter { p in
            !store.loadAIKeys(for: p.id).isEmpty
        }
        guard !providers.isEmpty else {
            return await self.translateConcurrently(texts, concurrency: perProviderConcurrency)
        }
        if providers.count == 1 {
            return await self.translateConcurrently(texts, concurrency: perProviderConcurrency)
        }
        // 分片：index % n → provider
        var buckets: [[(Int, String)]] = Array(repeating: [], count: providers.count)
        for (i, text) in texts.enumerated() {
            buckets[i % providers.count].append((i, text))
        }
        var results = Array<String?>(repeating: nil, count: texts.count)
        await withTaskGroup(of: [(Int, String?)].self) { group in
            for (pIdx, provider) in providers.enumerated() {
                let jobs = buckets[pIdx]
                guard !jobs.isEmpty else { continue }
                group.addTask {
                    await self.translateBucket(jobs, provider: provider, concurrency: perProviderConcurrency)
                }
            }
            for await part in group {
                for (idx, val) in part { results[idx] = val }
            }
        }
        return results
    }

    private func translateBucket(_ jobs: [(Int, String)], provider: AIProvider, concurrency: Int) async -> [(Int, String?)] {
        var out: [(Int, String?)] = []
        out.reserveCapacity(jobs.count)
        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            let spawn = min(max(concurrency, 1), jobs.count)
            while next < spawn {
                let (idx, text) = jobs[next]
                next += 1
                group.addTask {
                    let r = try? await self.translateTextWithProvider(text, provider: provider)
                    let trimmed = r?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (idx, (trimmed?.isEmpty == false) ? trimmed : nil)
                }
            }
            for await item in group {
                out.append(item)
                if next < jobs.count {
                    let (idx, text) = jobs[next]
                    next += 1
                    group.addTask {
                        let r = try? await self.translateTextWithProvider(text, provider: provider)
                        let trimmed = r?.trimmingCharacters(in: .whitespacesAndNewlines)
                        return (idx, (trimmed?.isEmpty == false) ? trimmed : nil)
                    }
                }
            }
        }
        return out
    }

    /// 指定 Provider 翻译（不做 failover，供多路分片使用）
    private func translateTextWithProvider(_ text: String, provider: AIProvider) async throws -> String {
        let lang = store.targetLanguage
        let template = store.translationPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppStore.defaultTranslationPrompt : store.translationPrompt
        var prompt = template
            .replacingOccurrences(of: "{{lang}}", with: lang.promptLabel)
            .replacingOccurrences(of: "{{text}}", with: text)
        if !template.contains("{{text}}") { prompt += "\n\n" + text }
        return try await store.callAIWithProviderKeys(provider: provider, prompt: prompt, maxTokens: 2048)
    }

    /// 多批并行（用于 Microsoft / DeepL 批量 API）
    private func translateNativeBatchParallel(
        _ texts: [String],
        chunkSize: Int,
        parallelism: Int,
        call: @escaping ([String]) async throws -> [String]
    ) async -> [String?] {
        let chunks: [[String]] = texts.chunked(into: max(1, chunkSize))
        var results = Array<String?>(repeating: nil, count: texts.count)
        await withTaskGroup(of: (Int, [String?]).self) { group in
            var next = 0
            let spawn = min(max(parallelism, 1), chunks.count)
            func submit(_ chunkIndex: Int) {
                let chunk = chunks[chunkIndex]
                group.addTask {
                    let translated = try? await call(chunk)
                    let mapped: [String?] = (translated ?? []).map { $0.isEmpty ? nil : $0 }
                    // pad
                    var row = mapped
                    while row.count < chunk.count { row.append(nil) }
                    return (chunkIndex, Array(row.prefix(chunk.count)))
                }
            }
            while next < spawn {
                submit(next); next += 1
            }
            for await (chunkIndex, row) in group {
                let base = chunkIndex * max(1, chunkSize)
                // recompute base from chunk sizes - safer by scanning
                var offset = 0
                for i in 0..<chunkIndex { offset += chunks[i].count }
                for (j, val) in row.enumerated() where offset + j < results.count {
                    results[offset + j] = val
                }
                if next < chunks.count {
                    submit(next); next += 1
                }
            }
        }
        return results
    }

    private func translateNativeBatch(_ texts: [String], chunkSize: Int, call: ([String]) async throws -> [String]) async -> [String?] {
        var out = Array<String?>(repeating: nil, count: texts.count)
        var offset = 0
        for chunk in texts.chunked(into: chunkSize) {
            do {
                let translated = try await call(chunk)
                for (i, t) in translated.enumerated() where offset + i < out.count {
                    let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    out[offset + i] = trimmed.isEmpty ? nil : trimmed
                }
            } catch {
                for (i, text) in chunk.enumerated() {
                    if let r = try? await self.translateText(text) {
                        let trimmed = r.trimmingCharacters(in: .whitespacesAndNewlines)
                        out[offset + i] = trimmed.isEmpty ? nil : trimmed
                    }
                }
            }
            offset += chunk.count
        }
        return out
    }

    private func translateConcurrently(_ texts: [String], concurrency: Int) async -> [String?] {
        var results = Array<String?>(repeating: nil, count: texts.count)
        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            let spawn = min(max(concurrency, 1), texts.count)
            while next < spawn {
                let i = next; let text = texts[i]
                group.addTask {
                    let r = try? await self.translateText(text)
                    let trimmed = r?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (i, (trimmed?.isEmpty == false) ? trimmed : nil)
                }
                next += 1
            }
            for await (index, result) in group {
                results[index] = result
                if next < texts.count {
                    let i = next; let text = texts[i]; next += 1
                    group.addTask {
                        let r = try? await self.translateText(text)
                        let trimmed = r?.trimmingCharacters(in: .whitespacesAndNewlines)
                        return (i, (trimmed?.isEmpty == false) ? trimmed : nil)
                    }
                }
            }
        }
        return results
    }

    func translateLongText(
        _ text: String,
        maxChunkChars: Int = 1800,
        excluding: Set<TranslationEngine> = []
    ) async throws -> String {
        let chunks = Self.splitTextIntoChunks(text, maxChars: maxChunkChars)
        guard !chunks.isEmpty else { return "" }
        if chunks.count == 1 { return try await self.translateText(chunks[0], excluding: excluding) }
        let primary = self.effectiveTranslationChain().first(where: { !excluding.contains($0) }) ?? store.defaultTranslationEngine
        let chunkLimit = min(2, max(1, self.resolvedTranslationConcurrency(for: primary)))
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var next = 0
            let spawn = min(chunkLimit, chunks.count)
            while next < spawn {
                let index = next
                let chunk = chunks[index]
                next += 1
                group.addTask { (index, try await self.translateText(chunk, excluding: excluding)) }
            }
            var ordered = Array(repeating: "", count: chunks.count)
            var finished = 0
            for try await (index, result) in group {
                ordered[index] = result
                finished += 1
                if finished % 2 == 0 { await Task.yield() }
                if next < chunks.count {
                    let i = next
                    let chunk = chunks[i]
                    next += 1
                    group.addTask { (i, try await self.translateText(chunk, excluding: excluding)) }
                }
            }
            return ordered.joined(separator: "\n\n")
        }
    }
    func translateLongTextWithAIRefinement(
        _ text: String,
        maxChunkChars: Int = 1600
    ) async throws -> String {
        guard !store.aiProviders.isEmpty else {
            throw TranslationError.apiError("更高质量重译需要配置 AI 服务商")
        }
        let chunks = Self.splitTextIntoChunks(text, maxChars: maxChunkChars)
        guard !chunks.isEmpty else { return "" }
        // 初译不用 AI，避免「AI 译完再 AI 审」叠床架屋；审校专用 AI
        let draftExclude: Set<TranslationEngine> = [.ai]
        var refined: [String] = []
        refined.reserveCapacity(chunks.count)
        for chunk in chunks {
            let draft = try await self.translateText(chunk, excluding: draftExclude)
            let polished = try await refineTranslation(source: chunk, initial: draft)
            refined.append(polished)
        }
        store.lastUsedTranslationEngine = .ai
        return refined.joined(separator: "\n\n")
    }
    static func splitTextIntoChunks(_ text: String, maxChars: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.count <= maxChars { return [trimmed] }
        var chunks: [String] = []
        var current = ""
        for para in trimmed.components(separatedBy: CharacterSet.newlines) {
            let p = para.trimmingCharacters(in: .whitespaces)
            if p.isEmpty { continue }
            if current.isEmpty {
                if p.count > maxChars { chunks.append(contentsOf: splitBySentence(p, maxChars: maxChars)) }
                else { current = p }
            } else if current.count + p.count + 1 <= maxChars {
                current += "\n" + p
            } else {
                chunks.append(current)
                if p.count > maxChars {
                    chunks.append(contentsOf: splitBySentence(p, maxChars: maxChars))
                    current = ""
                } else { current = p }
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static func splitBySentence(_ text: String, maxChars: Int) -> [String] {
        var result: [String] = []
        var current = ""
        let separators = CharacterSet(charactersIn: ".!?。！？\n")
        var buffer = ""
        for ch in text {
            buffer.append(ch)
            if String(ch).rangeOfCharacter(from: separators) != nil {
                if current.count + buffer.count <= maxChars { current += buffer }
                else {
                    if !current.isEmpty { result.append(current) }
                    current = buffer
                }
                buffer = ""
            }
        }
        if !buffer.isEmpty {
            if current.count + buffer.count <= maxChars { current += buffer }
            else {
                if !current.isEmpty { result.append(current) }
                current = buffer
            }
        }
        if !current.isEmpty { result.append(current) }
        var final: [String] = []
        for piece in result {
            if piece.count <= maxChars { final.append(piece) }
            else {
                var start = piece.startIndex
                while start < piece.endIndex {
                    let end = piece.index(start, offsetBy: maxChars, limitedBy: piece.endIndex) ?? piece.endIndex
                    final.append(String(piece[start..<end]))
                    start = end
                }
            }
        }
        return final
    }


    private func fillMissingTranslations(
        _ results: [String?],
        texts: [String],
        excluding: Set<TranslationEngine>,
        concurrency: Int
    ) async -> [String?] {
        var out = results
        var missing: [(Int, String)] = []
        missing.reserveCapacity(texts.count)
        for (i, r) in results.enumerated() where i < texts.count {
            if r == nil || r?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                missing.append((i, texts[i]))
            }
        }
        guard !missing.isEmpty else { return out }

        await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            let spawn = min(max(concurrency, 1), missing.count)
            func submit(_ job: (Int, String)) {
                let (idx, text) = job
                group.addTask {
                    let r = try? await self.translateText(text, excluding: excluding)
                    let trimmed = r?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (idx, (trimmed?.isEmpty == false) ? trimmed : nil)
                }
            }
            while next < spawn {
                submit(missing[next]); next += 1
            }
            for await (idx, val) in group {
                if let val { out[idx] = val }
                if next < missing.count {
                    submit(missing[next]); next += 1
                }
            }
        }
        return out
    }

    func refineTranslation(source: String, initial: String) async throws -> String {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = initial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return draft }
        if draft.isEmpty {
            return try await translateText(src, excluding: [])
        }
        let lang = store.targetLanguage
        let template = store.translationRefinementPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppStore.defaultTranslationRefinementPrompt
            : store.translationRefinementPrompt
        var prompt = template
            .replacingOccurrences(of: "{{lang}}", with: lang.promptLabel)
            .replacingOccurrences(of: "{{source}}", with: src)
            .replacingOccurrences(of: "{{SOURCE_TEXT}}", with: src)
            .replacingOccurrences(of: "{{translation}}", with: draft)
            .replacingOccurrences(of: "{{INITIAL_TRANSLATION}}", with: draft)
            .replacingOccurrences(of: "{{GLOSSARY}}", with: "")
        if !template.contains("{{source}}") && !template.contains("{{SOURCE_TEXT}}") {
            prompt += "\n\n【原文】\n" + src
        }
        if !template.contains("{{translation}}") && !template.contains("{{INITIAL_TRANSLATION}}") {
            prompt += "\n\n【初译】\n" + draft
        }
        let preferred = store.defaultTranslationProviderID ?? store.defaultSummaryProviderID
        let (result, _) = try await store.callAIWithFailover(
            preferredID: preferred,
            probeText: src,
            maxTokens: 4096,
            buildPrompt: { prompt }
        )
        let cleaned = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? draft : cleaned
    }

}
