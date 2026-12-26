import Foundation

/// 兴趣打分、不感兴趣、正向反馈（行为对齐拆分前 812bb66 / AppStore）
@MainActor
@Observable
final class InterestCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    static func interestTokens(from text: String) -> [String] {
        let plain = HTMLUtils.stripTags(text).lowercased()
        var tokens: [String] = []
        var seen = Set<String>()
        // 英文词
        let eng = plain.replacingOccurrences(of: #"[^a-z0-9\s]"#, with: " ", options: .regularExpression)
        for w in eng.split(whereSeparator: { $0.isWhitespace }) {
            let s = String(w)
            guard s.count >= 3, seen.insert(s).inserted else { continue }
            tokens.append(s)
        }
        // 中文双字
        let chars = Array(plain).filter { ch in
            ch.unicodeScalars.allSatisfy { s in
                (s.value >= 0x4E00 && s.value <= 0x9FFF)
            }
        }
        if chars.count >= 2 {
            for i in 0..<(chars.count - 1) {
                let bi = String(chars[i]) + String(chars[i + 1])
                if seen.insert(bi).inserted { tokens.append(bi) }
            }
        }
        return Array(tokens.prefix(40))
    }

    func scoreInterest(for article: Article) -> Double {
        guard !store.interestWeights.isEmpty else { return 0.5 }
        let tokens = Self.interestTokens(from: article.title + " " + article.summary)
        guard !tokens.isEmpty else { return 0.5 }
        var sum = 0.0
        var hit = 0
        for t in tokens {
            if let w = store.interestWeights[t] {
                sum += w
                hit += 1
            }
        }
        if hit == 0 { return 0.45 }
        let avg = sum / Double(hit)
        return min(1, max(0, 0.5 + avg * 0.5))
    }

    func interestExplanation(for article: Article) -> String? {
        guard store.smartInterestFilterEnabled, !store.interestWeights.isEmpty else { return nil }
        if let s = article.interestScore, s >= store.lowInterestThreshold + 0.05 { return nil }
        let tokens = Self.interestTokens(from: article.title + " " + article.summary)
        var pos: [(String, Double)] = []
        var neg: [(String, Double)] = []
        for t in tokens {
            guard let w = store.interestWeights[t] else { continue }
            if w > 0.05 { pos.append((t, w)) }
            else if w < -0.05 { neg.append((t, w)) }
        }
        pos.sort { $0.1 > $1.1 }
        neg.sort { $0.1 < $1.1 }
        var parts: [String] = []
        if let s = article.interestScore {
            parts.append(String(format: "兴趣分 %.0f%%", s * 100))
        }
        if !neg.isEmpty {
            let words = neg.prefix(4).map(\.0).joined(separator: "、")
            parts.append("降权：" + words)
        }
        if !pos.isEmpty {
            let words = pos.prefix(4).map(\.0).joined(separator: "、")
            parts.append("加权：" + words)
        }
        if let s = article.interestScore, s < store.lowInterestThreshold {
            parts.append("低于阈值，可能沉底或自动已读")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func applyInterestScoring(toFeed feedID: UUID? = nil) {
        guard store.smartInterestFilterEnabled else { return }
        let targets: [Int]
        if let feedID, let i = store.feeds.firstIndex(where: { $0.id == feedID }) {
            targets = [i]
        } else {
            targets = Array(store.feeds.indices)
        }
        var changed = false
        for i in targets {
            var feed = store.feeds[i]
            for j in feed.articles.indices {
                let score = scoreInterest(for: feed.articles[j])
                if feed.articles[j].interestScore != score {
                    feed.articles[j].interestScore = score
                    changed = true
                }
            }
            store.feeds[i] = feed
        }
        if changed {
            store.saveToStorage()
        }
    }

    func markNotInterested(_ article: Article) {
        let tokens = Self.interestTokens(from: article.title + " " + article.summary)
        for t in tokens {
            let cur = store.interestWeights[t] ?? 0
            store.interestWeights[t] = max(-2.0, cur - 0.35)
        }
        store.markAsRead(article)
        if let i = store.feeds.firstIndex(where: { $0.id == article.feedID }),
           let j = store.feeds[i].articles.firstIndex(where: { $0.id == article.id }) {
            store.feeds[i].articles[j].interestScore = scoreInterest(for: store.feeds[i].articles[j])
        }
        store.persistSettings()
        store.saveToStorage()
    }

    func boostInterest(from article: Article) {
        let tokens = Self.interestTokens(from: article.title + " " + article.summary)
        for t in tokens.prefix(12) {
            let cur = store.interestWeights[t] ?? 0
            store.interestWeights[t] = min(2.0, cur + 0.25)
        }
        store.persistSettings()
    }
}

