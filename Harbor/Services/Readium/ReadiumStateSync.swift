import Foundation
import ReadiumShared

/// E6：Readium 阅读状态打包（新文件，不改旧 lastChapterID / readingProgress）。
/// 真机双设备同步需再接 iCloud 容器；本层提供本地快照与应用。
struct ReadiumReadingState: Codable, Sendable {
    var bookID: UUID
    var locatorJSON: String?
    var bookmarks: [BookBookmark]
    var highlights: [BookHighlight]
    var updatedAt: Date
}

enum ReadiumStateSync {
    private static func fileURL(bookID: UUID) -> URL {
        AppStorageEnvironment.fileRoot
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
            .appendingPathComponent("readium_state.json")
    }

    static func snapshot(bookID: UUID) -> ReadiumReadingState {
        let locator = ReadiumLocatorStore.load(bookID: bookID)
        let locatorJSON = locator.flatMap { try? $0.jsonString() }
        return ReadiumReadingState(
            bookID: bookID,
            locatorJSON: locatorJSON,
            bookmarks: BookBookmarkStore.load(bookID: bookID),
            highlights: BookHighlightStore.load(bookID: bookID),
            updatedAt: Date()
        )
    }

    @discardableResult
    static func saveSnapshot(bookID: UUID) -> ReadiumReadingState {
        let state = snapshot(bookID: bookID)
        let url = fileURL(bookID: bookID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: url, options: [.atomic])
        }
        return state
    }

    static func loadSnapshot(bookID: UUID) -> ReadiumReadingState? {
        let url = fileURL(bookID: bookID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ReadiumReadingState.self, from: data)
    }

    /// 将快照写回 locator / bookmarks / highlights 独立文件。
    static func applySnapshot(_ state: ReadiumReadingState) {
        if let json = state.locatorJSON {
            if let locator = try? Locator(json: JSONValue(jsonString: json), warnings: nil) {
                ReadiumLocatorStore.save(bookID: state.bookID, locator: locator)
            } else if let locator = try? Locator(legacyJSONString: json) {
                ReadiumLocatorStore.save(bookID: state.bookID, locator: locator)
            }
        }
        let bookDir = AppStorageEnvironment.fileRoot
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(state.bookID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: bookDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state.bookmarks) {
            try? data.write(to: bookDir.appendingPathComponent("bookmarks.json"), options: [.atomic])
        }
        if let data = try? JSONEncoder().encode(state.highlights) {
            try? data.write(to: bookDir.appendingPathComponent("highlights.json"), options: [.atomic])
        }
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: fileURL(bookID: state.bookID), options: [.atomic])
        }
    }

    /// 两台设备快照合并：较新的 `updatedAt` 整包胜出（标注/进度同文件，避免字段级冲突）。
    static func merge(local: ReadiumReadingState, remote: ReadiumReadingState) -> ReadiumReadingState {
        precondition(local.bookID == remote.bookID)
        if remote.updatedAt > local.updatedAt {
            return remote
        }
        if local.updatedAt > remote.updatedAt {
            return local
        }
        // 相同时间：合并书签/高亮（按 id 去重，偏本地）
        var marks = Dictionary(uniqueKeysWithValues: remote.bookmarks.map { ($0.id, $0) })
        for m in local.bookmarks { marks[m.id] = m }
        var highs = Dictionary(uniqueKeysWithValues: remote.highlights.map { ($0.id, $0) })
        for h in local.highlights { highs[h.id] = h }
        return ReadiumReadingState(
            bookID: local.bookID,
            locatorJSON: local.locatorJSON ?? remote.locatorJSON,
            bookmarks: Array(marks.values).sorted { $0.createdAt > $1.createdAt },
            highlights: Array(highs.values).sorted { $0.createdAt > $1.createdAt },
            updatedAt: local.updatedAt
        )
    }


}
