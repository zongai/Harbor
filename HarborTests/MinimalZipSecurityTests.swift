import XCTest
@testable import Harbor

@MainActor
final class MinimalZipSecurityTests: XCTestCase {

    /// 最小合法 store ZIP（本地头 + 中央目录 + EOCD）
    private static func makeStoreZip(entries: [(name: String, data: Data)], modTime: UInt16 = 0, modDate: UInt16 = 0) -> Data {
        var out = Data()
        var localOffsets: [UInt32] = []

        for (name, data) in entries {
            localOffsets.append(UInt32(out.count))
            let nameData = Data(name.utf8)
            // Local file header
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04]) // sig
            out.append(contentsOf: UInt16(20).littleEndianBytes) // version needed
            out.append(contentsOf: UInt16(0).littleEndianBytes)  // flags
            out.append(contentsOf: UInt16(0).littleEndianBytes)  // method store
            out.append(contentsOf: modTime.littleEndianBytes)  // time
            out.append(contentsOf: modDate.littleEndianBytes)  // date
            out.append(contentsOf: UInt32(0).littleEndianBytes)  // crc
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes) // extra
            out.append(nameData)
            out.append(data)
        }

        let centralStart = UInt32(out.count)
        for (i, (name, data)) in entries.enumerated() {
            let nameData = Data(name.utf8)
            out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02]) // central sig
            out.append(contentsOf: UInt16(20).littleEndianBytes) // ver made by
            out.append(contentsOf: UInt16(20).littleEndianBytes) // ver needed
            out.append(contentsOf: UInt16(0).littleEndianBytes)  // flags
            out.append(contentsOf: UInt16(0).littleEndianBytes)  // method
            out.append(contentsOf: modTime.littleEndianBytes)  // time
            out.append(contentsOf: modDate.littleEndianBytes)  // date
            out.append(contentsOf: UInt32(0).littleEndianBytes)  // crc
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes) // extra
            out.append(contentsOf: UInt16(0).littleEndianBytes) // comment
            out.append(contentsOf: UInt16(0).littleEndianBytes) // disk start
            out.append(contentsOf: UInt16(0).littleEndianBytes) // int attr
            out.append(contentsOf: UInt32(0).littleEndianBytes) // ext attr
            out.append(contentsOf: localOffsets[i].littleEndianBytes)
            out.append(nameData)
        }
        let centralSize = UInt32(out.count) - centralStart
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06]) // EOCD
        out.append(contentsOf: UInt16(0).littleEndianBytes) // disk
        out.append(contentsOf: UInt16(0).littleEndianBytes) // start disk
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: centralSize.littleEndianBytes)
        out.append(contentsOf: centralStart.littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes) // comment len
        return out
    }

    func testPathTraversalRejected() {
        let zip = Self.makeStoreZip(entries: [(name: "../evil.txt", data: Data("x".utf8))])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-trav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try MinimalZip.extract(from: zip, to: dir))
    }

    func testAbsolutePathRejected() {
        let zip = Self.makeStoreZip(entries: [(name: "/tmp/x.txt", data: Data("x".utf8))])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-abs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try MinimalZip.extract(from: zip, to: dir))
    }


    /// 回归：中央目录 method 在 +10；勿把 +12 的 DOS 时间当成压缩方式（用户报 45169/mimetype）
    func testMimetypeWithNonZeroModTimeExtracts() throws {
        let payload = Data("application/epub+zip".utf8)
        let zip = Self.makeStoreZip(
            entries: [(name: "mimetype", data: payload)],
            modTime: 45169,
            modDate: 0x4A3C
        )
        let entries = try MinimalZip.entries(from: zip)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "mimetype")
        XCTAssertEqual(entries[0].data, payload)
    }

    func testNormalExtractWorks() throws {
        let payload = Data("hello harbor".utf8)
        let zip = Self.makeStoreZip(entries: [(name: "a.txt", data: payload)])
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
        let nameData = Data("x.txt".utf8)
        var out = Data()
        out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
        out.append(contentsOf: UInt16(20).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(contentsOf: UInt16(8).littleEndianBytes) // deflate
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(contentsOf: UInt32(0).littleEndianBytes)
        let garbage = Data((0..<200).map { UInt8($0 & 0xff) })
        out.append(contentsOf: UInt32(garbage.count).littleEndianBytes)
        out.append(contentsOf: UInt32(10_000).littleEndianBytes)
        out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(nameData)
        out.append(garbage)
        // EOCD pointing past local only (no central) → local fallback path
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-stall-\(UUID().uuidString)", isDirectory: true)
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
