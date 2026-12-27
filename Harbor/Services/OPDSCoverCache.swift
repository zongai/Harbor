import Foundation
import UIKit

/// O4：封面内存缓存（按 URL），上限条目数；磁盘可选后续。
enum OPDSCoverCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 200
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()

    static func image(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    static func store(_ image: UIImage, for urlString: String) {
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: urlString as NSString, cost: cost)
    }
}
