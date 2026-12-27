import Foundation
import UIKit

/// O4：封面内存 + 磁盘缓存（按 URL 哈希隔离，内存条目上限）。
enum OPDSCoverCache {
    private static let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 200
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()

    private static var diskDir: URL {
        let root = AppStorageEnvironment.fileRoot
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("OPDSCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func diskURL(for urlString: String) -> URL {
        let name = urlString.data(using: .utf8).map { data in
            data.map { String(format: "%02x", $0) }.joined()
        } ?? "unknown"
        let short = String(name.prefix(64))
        return diskDir.appendingPathComponent(short + ".img")
    }

    static func image(for urlString: String) -> UIImage? {
        if let mem = memory.object(forKey: urlString as NSString) {
            return mem
        }
        let file = diskURL(for: urlString)
        guard let data = try? Data(contentsOf: file),
              let ui = UIImage(data: data) else {
            return nil
        }
        storeMemory(ui, for: urlString)
        return ui
    }

    static func store(_ image: UIImage, for urlString: String) {
        storeMemory(image, for: urlString)
        let file = diskURL(for: urlString)
        // 简单 JPEG 落盘，单张体积由下载层限额约束
        if let data = image.jpegData(compressionQuality: 0.82) {
            try? data.write(to: file, options: [.atomic])
        }
    }

    private static func storeMemory(_ image: UIImage, for urlString: String) {
        let cost = Int(image.size.width * image.size.height * 4)
        memory.setObject(image, forKey: urlString as NSString, cost: cost)
    }

    /// 清空磁盘封面缓存（设置里可调用）
    static func clearDisk() {
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        memory.removeAllObjects()
    }
}
