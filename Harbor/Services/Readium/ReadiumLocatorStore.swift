import Foundation
import ReadiumShared

/// E1：Readium Locator 独立文件存储（不改动旧「章节 + 滚动比例」格式）
enum ReadiumLocatorStore {
    private static func fileURL(bookID: UUID) -> URL {
        BookLibrary.bookDirectory(id: bookID).appendingPathComponent("readium_locator.json")
    }

    static func load(bookID: UUID) -> Locator? {
        let url = fileURL(bookID: bookID)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        // 优先标准 JSON；失败再试 legacy（升级场景）
        if let locator = try? Locator(json: JSONValue(jsonString: text), warnings: nil) {
            return locator
        }
        return try? Locator(legacyJSONString: text)
    }

    static func save(bookID: UUID, locator: Locator) {
        let url = fileURL(bookID: bookID)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let text = try? locator.jsonString(),
              let data = text.data(using: .utf8) else {
            return
        }
        try? data.write(to: url, options: [.atomic])
    }

    static func clear(bookID: UUID) {
        try? FileManager.default.removeItem(at: fileURL(bookID: bookID))
    }
}
