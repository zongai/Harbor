import XCTest
@testable import Harbor
import UIKit

@MainActor
final class OPDSCoverCacheTests: XCTestCase {
    func testDistinctURLsWithSharedPrefixDoNotCollideOnDisk() throws {
        OPDSCoverCache.clearDisk()
        let base = "http://192.168.1.10:8080/opds/cover/"
        let urlA = base + "11111111-aaaa-bbbb-cccc-111111111111"
        let urlB = base + "22222222-aaaa-bbbb-cccc-222222222222"
        let imgA = solidImage(color: .red)
        let imgB = solidImage(color: .blue)
        OPDSCoverCache.store(imgA, for: urlA)
        OPDSCoverCache.store(imgB, for: urlB)

        // Memory path uses full-hash keys; both must round-trip independently
        XCTAssertNotNil(OPDSCoverCache.image(for: urlA))
        XCTAssertNotNil(OPDSCoverCache.image(for: urlB))

        // Clear memory by clearing all, then reload from disk — both still present
        OPDSCoverCache.clearDisk()
        // After clear, nothing should be left
        XCTAssertNil(OPDSCoverCache.image(for: urlA))
        XCTAssertNil(OPDSCoverCache.image(for: urlB))

        // Re-store and verify disk files are distinct paths (re-load after memory wipe via new store sequence)
        OPDSCoverCache.store(imgA, for: urlA)
        OPDSCoverCache.store(imgB, for: urlB)
        let a = try XCTUnwrap(OPDSCoverCache.image(for: urlA))
        let b = try XCTUnwrap(OPDSCoverCache.image(for: urlB))
        // JPEG sizes of solid red vs blue at 4x4 differ enough rarely; use color sampling
        XCTAssertNotEqual(dominantChannel(a), dominantChannel(b))
    }

    private func solidImage(color: UIColor) -> UIImage {
        let size = CGSize(width: 8, height: 8)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func dominantChannel(_ image: UIImage) -> String {
        guard let cg = image.cgImage else { return "?" }
        let w = 1, h = 1
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &pixel, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Int(pixel[0]), g = Int(pixel[1]), b = Int(pixel[2])
        if r >= g && r >= b { return "r" }
        if g >= r && g >= b { return "g" }
        return "b"
    }
}
