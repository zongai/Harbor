import Foundation

/// E4：书签独立文件（每书 `{bookDir}/bookmarks.json`），不改动既有进度格式。
struct BookBookmark: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var locatorJSON: String
    var createdAt: Date
}

enum BookBookmarkStore {
    private static func fileURL(bookID: UUID) -> URL {
        AppStorageEnvironment.fileRoot
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
            .appendingPathComponent("bookmarks.json")
    }

    static func load(bookID: UUID) -> [BookBookmark] {
        let url = fileURL(bookID: bookID)
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([BookBookmark].self, from: data) else {
            return []
        }
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    static func add(bookID: UUID, title: String, locatorJSON: String) -> BookBookmark {
        var list = load(bookID: bookID)
        let item = BookBookmark(
            id: UUID(),
            title: title,
            locatorJSON: locatorJSON,
            createdAt: Date()
        )
        list.insert(item, at: 0)
        save(bookID: bookID, list: list)
        return item
    }

    static func remove(bookID: UUID, id: UUID) {
        var list = load(bookID: bookID)
        list.removeAll { $0.id == id }
        save(bookID: bookID, list: list)
    }

    private static func save(bookID: UUID, list: [BookBookmark]) {
        let url = fileURL(bookID: bookID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}
