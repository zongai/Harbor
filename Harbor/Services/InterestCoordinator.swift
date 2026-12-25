import Foundation

/// 兴趣打分、不感兴趣、正向反馈
@MainActor
@Observable
final class InterestCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    static func interestTokens(from text: String) -> [String] {
        let lower = text.lowercased()
        var tokens: [String] = []
        let latin = lower.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 && $0.count <= 24 }
        tokens.append(contentsOf: latin.prefix(24))
        // 简单中文双字窗
        let hans = lower.filter { $0.unicodeScalars.allSatisfy { s in
            (0x4E00...0x9FFF).contains(s.value)
        }}
        if hans.count >= 2 {
            let arr = Array(hans)
            for i in 0..<min(arr.count - 1, 40) {
                tokens.append(String(arr[i...i+1]))
            }
        }
        return Array(Set(tokens)).prefix(48).map { $0 }
    }

    func scoreInterest(for article: Article) -> Double {
        let tokens = Self.interestTokens(from: article.title + " " + article.summary)
        guard !tokens.isEmpty else { return 0.5 }
        var sum = 0.0
        var n = 0.0
        for t in tokens {
            if let w = store.interestWeights[t] {
                sum += w
                n += 1
            }
        }
        if n == 0 { return 0.5 }
        let avg = sum / n
        // map roughly [-2,2] → [0,1]
        return min(1, max(0, (avg + 2) / 4))
    }

    func interestExplanation(for article: Article) -> String? {
        let tokens = Self.interestTokens(from: article.title + " " + article.summary)
        let hits = tokens.compactMap { t -> (String, Double)? in
            guard let w = store.interestWeights[t], abs(w) > 0.05 else { return nil }
            return (t, w)
        }
        .sorted { abs($0.1) > abs($1.1) }
        .prefix(6)
        guard !hits.isEmpty else { return nil }
        return hits.map { "\($0.0)(\($0.1 >= 0 ? "+" : "")\(String(format: "%.2f", $0.1)))" }.joined(separator: " · ")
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
            for j in store.feeds[i].articles.indices {
                let article = store.feeds[i].articles[j]
                let score = scoreInterest(for: article)
                if store.feeds[i].articles[j].interestScore != score {
                    store.feeds[i].articles[j].interestScore = score
                    changed = true
                }
                if store.autoMarkLowInterestRead,
                   !article.isFavorite,
                   !article.isRead,
                   score < store.lowInterestThreshold {
                    store.feeds[i].articles[j].isRead = true
                    store.articleStateCoordinator.rememberReadLink(store.feeds[i].articles[j].link)
                    changed = true
                }
            }
            store.feeds[i].unreadCount = store.feeds[i].articles.filter { !$0.isRead }.count
        }
        if changed { store.saveToStorage() }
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
        SettingsRepository.save(store.makePersistedSettings())
    }
}
