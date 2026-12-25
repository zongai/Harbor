import Foundation

/// 阅读进度与划线高亮（写回 feeds 中的 Article）
@MainActor
final class ArticleReadingCoordinator {
    unowned let store: AppStore

    init(store: AppStore) {
        self.store = store
    }

    func updateReadingProgress(articleID: UUID, progress: Double, position: ReaderPosition? = nil, persist: Bool = true) {
        let p = min(1, max(0, progress))
        for i in store.feeds.indices {
            if let j = store.feeds[i].articles.firstIndex(where: { $0.id == articleID }) {
                let old = store.feeds[i].articles[j].readingProgress
                let finalP = p >= 0.98 ? 1.0 : p
                if abs(old - finalP) < 0.02, position == nil, finalP < 1.0 { return }
                store.feeds[i].articles[j].readingProgress = finalP
                if let position {
                    store.feeds[i].articles[j].readerPosition = position
                } else {
                    store.feeds[i].articles[j].readerPosition = ReaderPosition(
                        paragraphIndex: max(0, Int(finalP * 100)),
                        offsetInParagraph: finalP
                    )
                }
                if persist { store.saveToStorage() }
                return
            }
        }
    }

    func addHighlight(articleID: UUID, text: String, note: String = "") {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        for i in store.feeds.indices {
            if let j = store.feeds[i].articles.firstIndex(where: { $0.id == articleID }) {
                var list = store.feeds[i].articles[j].highlights
                if list.contains(where: { $0.text == t }) { return }
                list.insert(TextHighlight(text: t, note: note), at: 0)
                if list.count > 50 { list = Array(list.prefix(50)) }
                store.feeds[i].articles[j].highlights = list
                store.saveToStorage()
                return
            }
        }
    }

    func removeHighlight(articleID: UUID, highlightID: UUID) {
        for i in store.feeds.indices {
            if let j = store.feeds[i].articles.firstIndex(where: { $0.id == articleID }) {
                store.feeds[i].articles[j].highlights.removeAll { $0.id == highlightID }
                store.saveToStorage()
                return
            }
        }
    }
}
