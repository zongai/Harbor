import Foundation
import UIKit
import CryptoKit

/// O4：封面内存 + 磁盘缓存。
/// 磁盘键必须对**完整 URL** 做哈希：仅取 URL 前缀会导致 Calibre `/opds/cover/…` 互相覆盖。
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
            .appendingPathComponent("OPDSCovers_v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// 完整 URL 的 SHA-256 hex（避免长公共前缀碰撞）
    private static func cacheKey(for urlString: String) -> String {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func diskURL(for urlString: String) -> URL {
        diskDir.appendingPathComponent(cacheKey(for: urlString) + ".img")
    }

    static func image(for urlString: String) -> UIImage? {
        let key = cacheKey(for: urlString)
        if let mem = memory.object(forKey: key as NSString) {
            return mem
        }
        let file = diskURL(for: urlString)
        guard let data = try? Data(contentsOf: file),
              let ui = UIImage(data: data) else {
            return nil
        }
        storeMemory(ui, key: key)
        return ui
    }

    static func store(_ image: UIImage, for urlString: String) {
        let key = cacheKey(for: urlString)
        storeMemory(image, key: key)
        let file = diskURL(for: urlString)
        if let data = image.jpegData(compressionQuality: 0.82) {
            try? data.write(to: file, options: [.atomic])
        }
    }

    private static func storeMemory(_ image: UIImage, key: String) {
        let cost = Int(image.size.width * image.size.height * 4)
        memory.setObject(image, forKey: key as NSString, cost: cost)
    }

    /// 清空磁盘封面缓存（设置里可调用）
    static func clearDisk() {
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        memory.removeAllObjects()
    }
}
