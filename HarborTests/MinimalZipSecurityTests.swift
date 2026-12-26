import XCTest
@testable import Harbor

@MainActor
final class MinimalZipSecurityTests: XCTestCase {

    private static func makeStoreZip(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var offsets: [UInt32] = []
        for (name, data) in entries {
            offsets.append(UInt32(out.count))
            let nameData = name.data(using: .utf8)!
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            out.append(contentsOf: [20, 0])
            out.append(contentsOf: [0, 0])
            out.append(contentsOf: [0, 0]) // method store
            out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes)
            out.append(nameData)
            out.append(data)
        }
        let centralOffset = UInt32(out.count)
        for (i, (name, data)) in entries.enumerated() {
            let nameData = name.data(using: .utf8)!
            out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            out.append(contentsOf: [20, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
            out.append(contentsOf: offsets[i].littleEndianBytes)
            out.append(nameData)
        }
        let centralSize = UInt32(out.count) - centralOffset
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0])
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: centralSize.littleEndianBytes)
        out.append(contentsOf: centralOffset.littleEndianBytes)
        out.append(contentsOf: [0, 0])
        return out
    }

    func testPathTraversalRejected() {
        let zip = Self.makeStoreZip(entries: [(name: "../evil.txt", data: Data("x".utf8))])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-trav-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try MinimalZip.extract(from: zip, to: dir))
    }

    func testAbsolutePathRejected() {
        let zip = Self.makeStoreZip(entries: [(name: "/tmp/x.txt", data: Data("x".utf8))])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-abs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try MinimalZip.extract(from: zip, to: dir))
    }

    func testNormalExtractWorks() throws {
        let payload = Data("hello harbor".utf8)
        let zip = Self.makeStoreZip(entries: [(name: "a.txt", data: payload)])
        // 先验证解析；再解压到全新目录（extract 失败时会删目标，避免 NSError 冒泡成测试失败噪音）
        let entries = try MinimalZip.entries(from: zip)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "a.txt")
        XCTAssertEqual(entries[0].data, payload)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-ok-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try MinimalZip.extract(entries: entries, to: dir)
        let written = try Data(contentsOf: dir.appendingPathComponent("a.txt"))
        XCTAssertEqual(written, payload)
    }

    func testInflateCorruptDoesNotHang() {
        let name = "x.txt"
        let nameData = name.data(using: .utf8)!
        var out = Data()
        out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
        out.append(contentsOf: [20, 0])
        out.append(contentsOf: [0, 0])
        out.append(contentsOf: UInt16(8).littleEndianBytes) // deflate
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
        let garbage = Data((0..<200).map { UInt8($0 & 0xff) })
        out.append(contentsOf: UInt32(garbage.count).littleEndianBytes)
        out.append(contentsOf: UInt32(10_000).littleEndianBytes)
        out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(nameData)
        out.append(garbage)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-stall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date()
        XCTAssertThrowsError(try MinimalZip.extract(from: out, to: dir))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
    }
}

private extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: self.littleEndian) { Array($0) }
    }
}
