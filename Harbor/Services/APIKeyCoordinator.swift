import Foundation

/// 多 Key 读写、轮换、失败冷却（AI / Microsoft / DeepL / Google）
/// 不持有 AppStore；纯钥匙串 + 会话态调度。
@MainActor
final class APIKeyCoordinator {

    // MARK: - 失败分类与冷却簿

    enum KeyFailureKind {
        case invalid
        case limited
        case quotaExhausted
        case other
    }

    /// 多 Key 冷却：429 短冷却；401/403 长冷却；456 本会话剔除
    struct KeyCooldownBook {
        private var until: [String: Date] = [:]
        private var exhausted: Set<String> = []
        private let invalidCooldown: TimeInterval = 3600
        private let limitedCooldown: TimeInterval = 300

        private func fp(_ key: String) -> String {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if k.count <= 8 { return k }
            return String(k.prefix(6)) + "#" + String(k.suffix(6)) + "#\(k.count)"
        }

        mutating func isAvailable(_ key: String, now: Date = Date()) -> Bool {
            let id = fp(key)
            if exhausted.contains(id) { return false }
            if let u = until[id], u > now { return false }
            if let u = until[id], u <= now { until.removeValue(forKey: id) }
            return true
        }

        mutating func mark(_ key: String, kind: KeyFailureKind, now: Date = Date()) {
            let id = fp(key)
            switch kind {
            case .invalid:
                until[id] = now.addingTimeInterval(invalidCooldown)
            case .limited:
                until[id] = now.addingTimeInterval(limitedCooldown)
            case .quotaExhausted:
                exhausted.insert(id)
                until.removeValue(forKey: id)
            case .other:
                until[id] = now.addingTimeInterval(20)
            }
        }

        mutating func availableKeys(from keys: [String]) -> [String] {
            let open = keys.filter { isAvailable($0) }
            if !open.isEmpty { return open }
            until.removeAll()
            let after = keys.filter { isAvailable($0) }
            if !after.isEmpty { return after }
            return []
        }
    }

        static func keyFailureKind(_ error: Error) -> KeyFailureKind {
        let msg = error.localizedDescription.lowercased()
        // 先匹配 456 / quota，避免被笼统 "exceed" 误判为 429
        let quotaTokens = [" 456", "456:", "quota exceeded", "quota_exceeded", "character limit",
                           "cost limit", "额度耗尽", "配额用尽", "已用尽"]
        for t in quotaTokens where msg.contains(t) { return .quotaExhausted }
        if msg.contains("456") { return .quotaExhausted }

        let invalidTokens = ["401", "403", "unauthorized", "forbidden", "invalid api", "invalid key",
                             "authentication", "鉴权", "授权", "无效", "not valid", "incorrect api"]
        for t in invalidTokens where msg.contains(t) { return .invalid }

        let limitedTokens = ["429", "rate limit", "too many", "resource exhausted", "限流", "throttle"]
        for t in limitedTokens where msg.contains(t) { return .limited }

        // 无状态码时的模糊配额词
        if msg.contains("quota") || msg.contains("额度") || msg.contains("配额") {
            return .quotaExhausted
        }
        return .other
    }

    // MARK: - 会话态

    private var googleKeyRoundRobin: Int = 0
    private var microsoftKeyRoundRobin: Int = 0
    private var deeplKeyRoundRobin: Int = 0
    private var deeplStickyIndex: Int = 0
    private var deeplKeySuccessCount: [String: Int] = [:]
    private var deeplKeyCooldown = KeyCooldownBook()
    private var microsoftKeyCooldown = KeyCooldownBook()
    private var aiKeyCooldown: [UUID: KeyCooldownBook] = [:]
    private var aiKeyRoundRobin: [UUID: Int] = [:]

    // MARK: - 通用多 Key 存储

    func loadMultiKeys(multiKey: String, legacyKey: String) -> [String] {
        if let raw = Keychain.load(key: multiKey), !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let arr = try? JSONDecoder().decode([String].self, from: data) {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let legacy = (Keychain.load(key: legacyKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return legacy.isEmpty ? [] : [legacy]
    }

    func saveMultiKeys(_ keys: [String], multiKey: String, legacyKey: String) {
        var seen = Set<String>()
        let cleaned = keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
        if cleaned.isEmpty {
            Keychain.delete(key: multiKey)
            Keychain.delete(key: legacyKey)
            return
        }
        guard let data = try? JSONEncoder().encode(cleaned),
              let raw = String(data: data, encoding: .utf8) else {
            Keychain.save(key: legacyKey, value: cleaned.joined(separator: "\n"))
            return
        }
        Keychain.save(key: multiKey, value: raw)
        Keychain.save(key: legacyKey, value: cleaned[0])
        if loadMultiKeys(multiKey: multiKey, legacyKey: legacyKey) != cleaned {
            Keychain.delete(key: multiKey)
            Keychain.delete(key: legacyKey)
            Keychain.save(key: multiKey, value: raw)
            Keychain.save(key: legacyKey, value: cleaned[0])
        }
    }

    // MARK: - AI Provider Keys

    func loadAIKeys(for providerID: UUID) -> [String] {
        let multiKey = "ai_keys_\(providerID.uuidString)"
        if let raw = Keychain.load(key: multiKey), !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let arr = try? JSONDecoder().decode([String].self, from: data) {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let legacy = Keychain.load(key: "ai_key_\(providerID.uuidString)") ?? ""
        let one = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
        return one.isEmpty ? [] : [one]
    }

    func saveAIKeys(for providerID: UUID, keys: [String]) {
        let cleaned = keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let multiKey = "ai_keys_\(providerID.uuidString)"
        let legacyKey = "ai_key_\(providerID.uuidString)"
        if cleaned.isEmpty {
            Keychain.delete(key: multiKey)
            Keychain.delete(key: legacyKey)
            return
        }
        if let data = try? JSONEncoder().encode(cleaned), let raw = String(data: data, encoding: .utf8) {
            Keychain.save(key: multiKey, value: raw)
        }
        Keychain.save(key: legacyKey, value: cleaned[0])
    }

    func nextAIKey(for providerID: UUID) -> String? {
        let keys = loadAIKeys(for: providerID)
        guard !keys.isEmpty else { return nil }
        let start = aiKeyRoundRobin[providerID] ?? 0
        let idx = start % keys.count
        aiKeyRoundRobin[providerID] = idx + 1
        return keys[idx]
    }

    /// 多 Key 轮询调用 AI；`call` 由外部注入（实际 HTTP）
    func callWithAIKeys(
        providerID: UUID,
        allKeys: [String]? = nil,
        call: (String) async throws -> String
    ) async throws -> String {
        let keysAll = allKeys ?? loadAIKeys(for: providerID)
        guard !keysAll.isEmpty else { throw TranslationError.apiError("未配置 API Key") }
        var book = aiKeyCooldown[providerID] ?? KeyCooldownBook()
        let keys = book.availableKeys(from: keysAll)
        guard !keys.isEmpty else { throw TranslationError.apiError("全部 Key 不可用") }
        let start = (aiKeyRoundRobin[providerID] ?? 0) % keys.count
        var lastError: Error = TranslationError.apiError("全部 Key 失败")
        for offset in 0..<keys.count {
            let idx = (start + offset) % keys.count
            let key = keys[idx]
            do {
                let text = try await call(key)
                if text.isEmpty {
                    book.mark(key, kind: .other)
                    aiKeyCooldown[providerID] = book
                    lastError = TranslationError.apiError("空响应")
                    continue
                }
                aiKeyRoundRobin[providerID] = (keysAll.firstIndex(of: key) ?? idx) + 1
                aiKeyCooldown[providerID] = book
                return text
            } catch {
                lastError = error
                book.mark(key, kind: Self.keyFailureKind(error))
                aiKeyCooldown[providerID] = book
                continue
            }
        }
        aiKeyCooldown[providerID] = book
        throw lastError
    }

    // MARK: - DeepL / Microsoft / Google

    func loadDeepLKeys() -> [String] {
        let multiKey = "deepl_translate_keys"
        if let raw = Keychain.load(key: multiKey), !raw.isEmpty {
            if let data = raw.data(using: .utf8),
               let arr = try? JSONDecoder().decode([String].self, from: data) {
                return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            let parts = raw.components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count > 1 { return parts }
        }
        let legacy = Keychain.load(key: "deepl_translate_key") ?? ""
        let legacyParts = legacy.components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if legacyParts.count > 1 { return legacyParts }
        let one = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
        return one.isEmpty ? [] : [one]
    }

    func saveDeepLKeys(_ keys: [String]) {
        saveMultiKeys(keys, multiKey: "deepl_translate_keys", legacyKey: "deepl_translate_key")
    }

    func loadGoogleKeys() -> [String] {
        loadMultiKeys(multiKey: "google_translate_keys", legacyKey: "google_translate_key")
    }

    func saveGoogleKeys(_ keys: [String]) {
        saveMultiKeys(keys, multiKey: "google_translate_keys", legacyKey: "google_translate_key")
    }

    func loadMicrosoftKeys() -> [String] {
        loadMultiKeys(multiKey: "microsoft_translate_keys", legacyKey: "microsoft_translate_key")
    }

    func saveMicrosoftKeys(_ keys: [String]) {
        saveMultiKeys(keys, multiKey: "microsoft_translate_keys", legacyKey: "microsoft_translate_key")
    }

    func translateWithMicrosoftKeys(
        text: String,
        targetLang: String,
        region: String,
        call: (String, String, String, String) async throws -> String
    ) async throws -> String {
        let allKeys = loadMicrosoftKeys()
        guard !allKeys.isEmpty else { throw TranslationError.apiError("未配置 Microsoft API Key") }
        let keys = microsoftKeyCooldown.availableKeys(from: allKeys)
        guard !keys.isEmpty else { throw TranslationError.apiError("Microsoft 全部 Key 不可用") }
        let start = microsoftKeyRoundRobin % keys.count
        var lastError: Error = TranslationError.apiError("Microsoft 全部 Key 不可用")
        for offset in 0..<keys.count {
            let idx = (start + offset) % keys.count
            let key = keys[idx]
            do {
                let out = try await call(text, key, region, targetLang)
                microsoftKeyRoundRobin = (allKeys.firstIndex(of: key) ?? idx) + 1
                return out
            } catch {
                lastError = error
                microsoftKeyCooldown.mark(key, kind: Self.keyFailureKind(error))
                continue
            }
        }
        throw lastError
    }

    func translateWithDeepLKeys(
        text: String,
        targetLang: String,
        highConcurrency: Bool,
        call: (String, String, String) async throws -> String
    ) async throws -> String {
        let allKeys = loadDeepLKeys()
        guard !allKeys.isEmpty else { throw TranslationError.apiError("未配置 DeepL API Key") }
        let available = deeplKeyCooldown.availableKeys(from: allKeys)
        guard !available.isEmpty else { throw TranslationError.apiError("DeepL 全部 Key 不可用") }
        // 健康度排序：成功次数高的优先（对齐拆分前 orderedDeepLKeys）
        let keys = available.sorted { a, b in
            let sa = deeplKeySuccessCount[deeplFingerprint(a), default: 0]
            let sb = deeplKeySuccessCount[deeplFingerprint(b), default: 0]
            if sa != sb { return sa > sb }
            return a < b
        }

        if highConcurrency {
            let start = deeplKeyRoundRobin % keys.count
            var lastError: Error = TranslationError.apiError("DeepL 全部 Key 不可用")
            for offset in 0..<keys.count {
                let idx = (start + offset) % keys.count
                let key = keys[idx]
                do {
                    let out = try await call(text, key, targetLang)
                    deeplKeyRoundRobin = (allKeys.firstIndex(of: key) ?? idx) + 1
                    let fp = deeplFingerprint(key)
                    deeplKeySuccessCount[fp, default: 0] += 1
                    return out
                } catch {
                    lastError = error
                    deeplKeyCooldown.mark(key, kind: Self.keyFailureKind(error))
                    continue
                }
            }
            throw lastError
        } else {
            // 低并发粘性
            if deeplStickyIndex >= keys.count { deeplStickyIndex = 0 }
            var lastError: Error = TranslationError.apiError("DeepL 全部 Key 不可用")
            for offset in 0..<keys.count {
                let idx = (deeplStickyIndex + offset) % keys.count
                let key = keys[idx]
                do {
                    let out = try await call(text, key, targetLang)
                    deeplStickyIndex = idx
                    let fp = deeplFingerprint(key)
                    deeplKeySuccessCount[fp, default: 0] += 1
                    return out
                } catch {
                    lastError = error
                    let kind = Self.keyFailureKind(error)
                    deeplKeyCooldown.mark(key, kind: kind)
                    if kind == .quotaExhausted {
                        deeplStickyIndex = (idx + 1) % max(keys.count, 1)
                    }
                    continue
                }
            }
            throw lastError
        }
    }


    /// 批量等场景：租用一把可用 DeepL Key 执行闭包（失败按错误类型冷却后换下一把）
    func withDeepLKey<T>(
        highConcurrency: Bool,
        _ body: (String) async throws -> T
    ) async throws -> T {
        let allKeys = loadDeepLKeys()
        guard !allKeys.isEmpty else { throw TranslationError.apiError("未配置 DeepL API Key") }
        let keys = deeplKeyCooldown.availableKeys(from: allKeys)
        guard !keys.isEmpty else { throw TranslationError.apiError("DeepL 全部 Key 不可用") }

        var ordered: [String]
        if highConcurrency {
            let start = deeplKeyRoundRobin % keys.count
            ordered = (0..<keys.count).map { keys[(start + $0) % keys.count] }
        } else {
            if deeplStickyIndex >= keys.count { deeplStickyIndex = 0 }
            let start = deeplStickyIndex
            ordered = (0..<keys.count).map { keys[(start + $0) % keys.count] }
        }

        var lastError: Error = TranslationError.apiError("DeepL 全部 Key 不可用")
        for key in ordered {
            do {
                let out = try await body(key)
                if highConcurrency {
                    if let i = allKeys.firstIndex(of: key) { deeplKeyRoundRobin = i + 1 }
                } else if let i = keys.firstIndex(of: key) {
                    deeplStickyIndex = i
                }
                let fp = deeplFingerprint(key)
                deeplKeySuccessCount[fp, default: 0] += 1
                return out
            } catch {
                lastError = error
                let kind = Self.keyFailureKind(error)
                deeplKeyCooldown.mark(key, kind: kind)
                if !highConcurrency, kind == .quotaExhausted, let i = keys.firstIndex(of: key) {
                    deeplStickyIndex = (i + 1) % max(keys.count, 1)
                }
                continue
            }
        }
        throw lastError
    }

    /// 批量等场景：租用一把可用 Microsoft Key
    func withMicrosoftKey<T>(_ body: (String) async throws -> T) async throws -> T {
        let allKeys = loadMicrosoftKeys()
        guard !allKeys.isEmpty else { throw TranslationError.apiError("未配置 Microsoft API Key") }
        let keys = microsoftKeyCooldown.availableKeys(from: allKeys)
        guard !keys.isEmpty else { throw TranslationError.apiError("Microsoft 全部 Key 不可用") }
        var lastError: Error = TranslationError.apiError("Microsoft 全部 Key 不可用")
        let start = microsoftKeyRoundRobin % keys.count
        for offset in 0..<keys.count {
            let idx = (start + offset) % keys.count
            let key = keys[idx]
            do {
                let out = try await body(key)
                microsoftKeyRoundRobin = idx + 1
                return out
            } catch {
                lastError = error
                microsoftKeyCooldown.mark(key, kind: Self.keyFailureKind(error))
                continue
            }
        }
        throw lastError
    }

    private func deeplFingerprint(_ key: String) -> String {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.count <= 8 { return k }
        return String(k.prefix(6)) + "#" + String(k.suffix(6)) + "#\(k.count)"
    }

    var deeplSuccessStats: [String: Int] { deeplKeySuccessCount }
}
