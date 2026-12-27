import Foundation

/// E4：高亮独立文件（每书 `{bookDir}/highlights.json`），不改既有进度格式。
/// 本轮只做持久化与列表；Decoration 渲染待接 `DecorableNavigator`。
struct BookHighlight: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var locatorJSON: String
    var tintName: String
    var note: String
    var createdAt: Date
}

enum BookHighlightStore {
    private static func fileURL(bookID: UUID) -> URL {
        AppStorageEnvironment.fileRoot
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
            .appendingPathComponent("highlights.json")
    }

    static func load(bookID: UUID) -> [BookHighlight] {
        let url = fileURL(bookID: bookID)
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([BookHighlight].self, from: data) else {
            return []
        }
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    static func add(bookID: UUID, locatorJSON: String, tintName: String = "yellow", note: String = "") -> BookHighlight {
        var list = load(bookID: bookID)
        let item = BookHighlight(
            id: UUID(),
            locatorJSON: locatorJSON,
            tintName: tintName,
            note: note,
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

    private static func save(bookID: UUID, list: [BookHighlight]) {
        let url = fileURL(bookID: bookID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}
