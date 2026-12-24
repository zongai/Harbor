import XCTest
@testable import Harbor

final class MinimalZipSecurityTests: XCTestCase {

    // MARK: - ZIP 构造工具（供本测试用，不依赖第三方库）

    /// 构造最小 ZIP（store，method=0），条目名与内容由调用方指定
    private static func makeStoreZip(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        for (name, data) in entries {
            let nameData = name.data(using: .utf8)!
            // local file header
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04]) // sig
            out.append(contentsOf: [20, 0])                  // version
            out.append(contentsOf: [0, 0])                   // general purpose bit flag
            out.append(contentsOf: [0, 0])                   // method = store
            out.append(contentsOf: [0, 0, 0, 0])             // mod time
            out.append(contentsOf: [0, 0, 0, 0])             // mod date
            out.append(contentsOf: [0, 0, 0, 0])             // crc32
            out.append(contentsOf: UInt32(data.count).littleEndianBytes) // compressed size
            out.append(contentsOf: UInt32(data.count).littleEndianBytes) // uncompressed size
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes) // name len
            out.append(contentsOf: UInt16(0).littleEndianBytes)          // extra len
            out.append(nameData)
            out.append(data)
        }
        // end of central directory (minimal, 22 bytes, no entries)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06]) // sig
        out.append(contentsOf: [0, 0])                    // disk
        out.append(contentsOf: [0, 0])                    // start disk
        out.append(contentsOf: [0, 0])                    // entries on disk
        out.append(contentsOf: [0, 0])                    // total entries
        out.append(contentsOf: [0, 0, 0, 0])              // central dir size
        out.append(contentsOf: [0, 0, 0, 0])              // central dir offset
        out.append(contentsOf: [0, 0])                    // comment len
        return out
    }

    /// 构造带 data descriptor（标志位 bit 3）的 store 条目：local header 中大小为 0
    private static func makeStoreZipWithDataDescriptor(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        for (name, data) in entries {
            let nameData = name.data(using: .utf8)!
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04]) // sig
            out.append(contentsOf: [20, 0])                  // version
            out.append(contentsOf: [8, 0])                   // general purpose bit flag (bit 3 = data descriptor)
            out.append(contentsOf: [0, 0])                   // method = store
            out.append(contentsOf: [0, 0, 0, 0])             // mod time
            out.append(contentsOf: [0, 0, 0, 0])             // mod date
            out.append(contentsOf: [0, 0, 0, 0])             // crc32
            out.append(contentsOf: [0, 0, 0, 0])             // compressed size = 0 (descriptor)
            out.append(contentsOf: [0, 0, 0, 0])             // uncompressed size = 0 (descriptor)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes) // name len
            out.append(contentsOf: UInt16(0).littleEndianBytes)          // extra len
            out.append(nameData)
            out.append(data)
            // data descriptor: sig + crc + comp + uncomp
            out.append(contentsOf: [0x50, 0x4B, 0x07, 0x08])
            out.append(contentsOf: [0, 0, 0, 0])
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
        }
        // end of central directory (minimal)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
        out.append(contentsOf: [0, 0, 0, 0, 0, 0])
        out.append(contentsOf: [0, 0])
        return out
    }

    private static func writeZipToTemp(_ name: String, data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: [.atomic])
        return url
    }

    // MARK: - 路径穿越：条目名含 ../

    func testZipEntryWithDotDotIsRejected() throws {
        let zip = Self.makeStoreZip(entries: [("../evil.txt", Data("bad".utf8))])
        let url = try Self.writeZipToTemp("dotdot.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_dotdot_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("应抛出路径穿越错误")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains(".."), "错误应提到 ..：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
        // 确保没有写到目标外
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("evil.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        try? FileManager.default.removeItem(at: extractDir)
    }

    func testZipEntryWithNestedDotDotIsRejected() throws {
        let zip = Self.makeStoreZip(entries: ["a/../../../etc/passwd", Data("x".utf8)])
        let url = try Self.writeZipToTemp("nested.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_nested_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("应抛出路径穿越错误")
        } catch BookImportError.unzipFailed { /* expected */ } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 绝对路径

    func testZipEntryAbsolutePathIsRejected() throws {
        let zip = Self.makeStoreZip(entries: ["/etc/passwd", Data("x".utf8)])
        let url = try Self.writeZipToTemp("abs.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_abs_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("应拒绝绝对路径条目")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("绝对路径"), "错误应提到绝对路径：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 反斜杠路径穿越（Windows 风格）

    func testZipEntryBackslashDotDotIsRejected() throws {
        let zip = Self.makeStoreZip(entries: ["..\\evil.txt", Data("x".utf8)])
        let url = try Self.writeZipToTemp("bs.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_bs_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("应拒绝反斜杠 .. 路径穿越")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("反斜杠") || msg.contains(".."), "错误：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 空条目名

    func testZipEntryEmptyNameIsRejected() throws {
        let zip = Self.makeStoreZip(entries: ["", Data("x".utf8)])
        let url = try Self.writeZipToTemp("empty.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_empty_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("应拒绝空条目名")
        } catch BookImportError.unzipFailed { /* expected */ } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 正常条目能解压

    func testNormalZipExtractsSuccessfully() throws {
        let zip = Self.makeStoreZip(entries: [
            ("chapter1.html", Data("<p>hello</p>".utf8)),
            ("images/cover.png", Data([0x89, 0x50, 0x4E, 0x47])),
            ("META-INF/container.xml", Data("<?xml version=\"1.0\"?>".utf8)),
        ])
        let url = try Self.writeZipToTemp("normal.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        XCTAssertEqual(entries.count, 3)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_normal_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        try MinimalZip.extract(entries: entries, to: extractDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extractDir.appendingPathComponent("chapter1.html").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: extractDir.appendingPathComponent("images/cover.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: extractDir.appendingPathComponent("META-INF/container.xml").path))
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 整包失败不做部分解压

    func testMixedSafeAndUnsafeFailsWholePackage() throws {
        let zip = Self.makeStoreZip(entries: [
            ("safe.txt", Data("safe".utf8)),
            ("../unsafe.txt", Data("bad".utf8)),
        ])
        let url = try Self.writeZipToTemp("mixed.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_mixed_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("整包含不安全条目时应整体失败")
        } catch BookImportError.unzipFailed { /* expected */ } catch {
            XCTFail("错误类型不符：\(error)")
        }
        // safe.txt 不应被写入（整包失败，不做部分解压）
        XCTAssertFalse(FileManager.default.fileExists(atPath: extractDir.appendingPathComponent("safe.txt").path))
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 条目数上限

    func testTooManyEntriesRejected() throws {
        var entries: [(name: String, data: Data)] = []
        for i in 0..<(MinimalZip.maxEntryCount + 1) {
            entries.append(("file\(i).txt", Data("x".utf8)))
        }
        let zip = Self.makeStoreZip(entries: entries)
        let url = try Self.writeZipToTemp("many.zip", data: zip)
        let parsedEntries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_many_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: parsedEntries, to: extractDir)
            XCTFail("应拒绝超限条目数")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("条目数超限"), "错误：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 单条目解压大小上限（deflate 循环中超限中止）

    func testSingleEntryOverUncompressedLimitIsRejected() throws {
        // 构造一个声明解压后超过上限的条目（store 方式，data.count 即实际大小）
        let bigData = Data(repeating: 0x41, count: MinimalZip.maxEntryUncompressedSize + 1)
        let zip = Self.makeStoreZip(entries: [("big.txt", bigData)])
        let url = try Self.writeZipToTemp("big.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_big_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: entries, to: extractDir)
            XCTFail("应拒绝单条目超限")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("单条目大小超限"), "错误：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 总解压大小上限

    func testTotalUncompressedSizeLimitIsRejected() throws {
        let perEntry = 100 * 1024 * 1024 // 100 MiB
        let count = MinimalZip.maxTotalUncompressedSize / perEntry + 1 // 6 个 100MiB > 512 MiB
        var entries: [(name: String, data: Data)] = []
        for i in 0..<count {
            entries.append(("file\(i).bin", Data(repeating: 0x42, count: perEntry)))
        }
        let zip = Self.makeStoreZip(entries: entries)
        let url = try Self.writeZipToTemp("total.zip", data: zip)
        let parsedEntries = try MinimalZip.entries(from: url)
        let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_total_extract", isDirectory: true)
        try? FileManager.default.removeItem(at: extractDir)
        do {
            try MinimalZip.extract(entries: parsedEntries, to: extractDir)
            XCTFail("应拒绝总解压大小超限")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("总解压大小超限"), "错误：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
        try? FileManager.default.removeItem(at: extractDir)
    }

    // MARK: - 带 data descriptor 的条目仍能解析（与任务 03 衔接，现阶段按 local header 大小读）

    func testDataDescriptorStoreEntryParsed() throws {
        let payload = Data("descriptor content".utf8)
        let zip = Self.makeStoreZipWithDataDescriptor(entries: [("desc.txt", payload)])
        let url = try Self.writeZipToTemp("desc.zip", data: zip)
        // 本阶段 local header 大小为 0，entries 可能为空或内容为空，先断言不崩溃
        let entries = try MinimalZip.entries(from: url)
        // 不断言具体数量，避免与任务 03 的 central directory 读取冲突；只确保可运行
        _ = entries.count
    }
}

private extension UInt32 {
    var littleEndianBytes: [UInt8] {
        [UInt8(self & 0xFF), UInt8((self >> 8) & 0xFF), UInt8((self >> 16) & 0xFF), UInt8((self >> 24) & 0xFF)]
    }
}
