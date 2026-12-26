import XCTest
@testable import Harbor

@MainActor
final class MinimalZipSecurityTests: XCTestCase {

    // MARK: - ZIP 构造工具（本测试用，不依赖第三方库）

    /// 构造最小 ZIP（store，method=0，无中央目录，兼容旧顺序读取）
    private static func makeStoreZip(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        for (name, data) in entries {
            let nameData = name.data(using: .utf8)!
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

    /// 构造带中央目录的完整 ZIP（store，method=0，可选 data descriptor）
    private static func makeCentralDirectoryZip(entries: [(name: String, data: Data)], usesDescriptor: Bool = false) -> Data {
        var out = Data()
        var centralEntries: [Data] = []

        for (name, data) in entries {
            let nameData = name.data(using: .utf8)!
            let localHeaderOffset = out.count
            // local file header
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            out.append(contentsOf: [20, 0])
            out.append(contentsOf: usesDescriptor ? UInt16(8).littleEndianBytes : UInt16(0).littleEndianBytes) // general flag
            out.append(contentsOf: [0, 0])             // method = store
            out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
            if usesDescriptor {
                out.append(contentsOf: [0, 0, 0, 0])   // crc = 0
                out.append(contentsOf: [0, 0, 0, 0])   // comp size = 0
                out.append(contentsOf: [0, 0, 0, 0])   // uncomp size = 0
            } else {
                out.append(contentsOf: [0, 0, 0, 0])
                out.append(contentsOf: UInt32(data.count).littleEndianBytes)
                out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            }
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes)
            out.append(nameData)
            out.append(data)
            if usesDescriptor {
                // data descriptor
                out.append(contentsOf: [0x50, 0x4B, 0x07, 0x08])
                out.append(contentsOf: [0, 0, 0, 0])
                out.append(contentsOf: UInt32(data.count).littleEndianBytes)
                out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            }

            // central directory entry
            var cen = Data()
            cen.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            cen.append(contentsOf: [20, 0])            // version made by
            cen.append(contentsOf: [20, 0])            // version needed
            cen.append(contentsOf: usesDescriptor ? UInt16(8).littleEndianBytes : UInt16(0).littleEndianBytes) // general flag
            cen.append(contentsOf: [0, 0])             // method = store
            cen.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
            cen.append(contentsOf: UInt32(data.count).littleEndianBytes)
            cen.append(contentsOf: UInt32(data.count).littleEndianBytes)
            cen.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            cen.append(contentsOf: UInt16(0).littleEndianBytes)
            cen.append(contentsOf: UInt16(0).littleEndianBytes)
            cen.append(contentsOf: [0, 0])             // disk start
            cen.append(contentsOf: [0, 0])             // internal attr
            cen.append(contentsOf: [0, 0, 0, 0])       // external attr
            cen.append(contentsOf: UInt32(localHeaderOffset).littleEndianBytes)
            cen.append(nameData)
            centralEntries.append(cen)
        }

        let centralData = centralEntries.reduce(Data(), +)
        let centralStart = out.count
        out.append(centralData)

        // EOCD
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0])
        out.append(contentsOf: [0, 0])
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: UInt32(centralData.count).littleEndianBytes)
        out.append(contentsOf: UInt32(centralStart).littleEndianBytes)
        out.append(contentsOf: [0, 0])
        return out
    }

    /// 构造 deflate 条目 ZIP（带中央目录）
    private static func makeDeflateZip(entries: [(name: String, data: Data, compressed: Data)]) -> Data {
        var out = Data()
        var centralEntries: [Data] = []

        for (name, data, compressed) in entries {
            let nameData = name.data(using: .utf8)!
            let localHeaderOffset = out.count
            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            out.append(contentsOf: [20, 0])
            out.append(contentsOf: [0, 0])             // general flag
            out.append(contentsOf: [8, 0])             // method = deflate
            out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
            out.append(contentsOf: [0, 0, 0, 0])       // crc
            out.append(contentsOf: UInt32(compressed.count).littleEndianBytes)
            out.append(contentsOf: UInt32(data.count).littleEndianBytes)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes)
            out.append(nameData)
            out.append(compressed)

            var cen = Data()
            cen.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            cen.append(contentsOf: [20, 0])
            cen.append(contentsOf: [20, 0])
            cen.append(contentsOf: [0, 0])
            cen.append(contentsOf: [8, 0])
            cen.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
            cen.append(contentsOf: UInt32(compressed.count).littleEndianBytes)
            cen.append(contentsOf: UInt32(data.count).littleEndianBytes)
            cen.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            cen.append(contentsOf: UInt16(0).littleEndianBytes)
            cen.append(contentsOf: UInt16(0).littleEndianBytes)
            cen.append(contentsOf: [0, 0])
            cen.append(contentsOf: [0, 0])
            cen.append(contentsOf: [0, 0, 0, 0])
            cen.append(contentsOf: UInt32(localHeaderOffset).littleEndianBytes)
            cen.append(nameData)
            centralEntries.append(cen)
        }

        let centralData = centralEntries.reduce(Data(), +)
        let centralStart = out.count
        out.append(centralData)

        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0])
        out.append(contentsOf: [0, 0])
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: UInt16(entries.count).littleEndianBytes)
        out.append(contentsOf: UInt32(centralData.count).littleEndianBytes)
        out.append(contentsOf: UInt32(centralStart).littleEndianBytes)
        out.append(contentsOf: [0, 0])
        return out
    }

    /// raw deflate 压缩（windowBits = -15）
    private static func deflateRaw(_ input: Data) throws -> Data {
        var stream = z_stream()
        var status = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS,
                                   Int32(MAX_MEM_LEVEL), Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                                   Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw BookImportError.unzipFailed("deflate 初始化失败") }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunk = 64 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunk)

        try input.withUnsafeBytes { srcBuf in
            guard let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: srcBase)
            stream.avail_in = uInt(src.count)
            repeat {
                let produced = outBuffer.withUnsafeMutableBufferPointer { buf -> Int in
                    stream.next_out = buf.baseAddress
                    stream.avail_out = uInt(buf.count)
                    status = deflate(&stream, Z_NO_FLUSH)
                    return buf.count - Int(stream.avail_out)
                }
                if produced > 0 { output.append(outBuffer, count: produced) }
                if status == Z_STREAM_END { break }
            } while status == Z_OK
        }

        // finish
        repeat {
            let produced = outBuffer.withUnsafeMutableBufferPointer { buf -> Int in
                stream.next_out = buf.baseAddress
                stream.avail_out = uInt(buf.count)
                status = deflate(&stream, Z_FINISH)
                return buf.count - Int(stream.avail_out)
            }
            if produced > 0 { output.append(outBuffer, count: produced) }
        } while status != Z_STREAM_END

        return output
    }

    /// 构造中央目录（带可选伪造字段，用于构造攻击样本）
    private static func makeCentralDirectory(entries: [(name: String, localHeaderOffset: Int, compSize: Int, uncompSize: Int, method: Int, versionNeeded: Int, generalFlag: Int)]) -> Data {
        var out = Data()
        for (name, localHeaderOffset, compSize, uncompSize, method, versionNeeded, generalFlag) in entries {
            let nameData = name.data(using: .utf8)!
            out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            out.append(contentsOf: [20, 0])            // version made by
            out.append(contentsOf: UInt16(versionNeeded).littleEndianBytes)
            out.append(contentsOf: UInt16(generalFlag).littleEndianBytes)
            out.append(contentsOf: UInt16(method).littleEndianBytes)
            out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
            out.append(contentsOf: UInt32(compSize).littleEndianBytes)
            out.append(contentsOf: UInt32(uncompSize).littleEndianBytes)
            out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes)
            out.append(contentsOf: UInt16(0).littleEndianBytes)
            out.append(contentsOf: [0, 0])             // disk start
            out.append(contentsOf: [0, 0])             // internal attr
            out.append(contentsOf: [0, 0, 0, 0])       // external attr
            out.append(contentsOf: UInt32(localHeaderOffset).littleEndianBytes)
            out.append(nameData)
        }
        return out
    }

    private static func writeZipToTemp(_ name: String, data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: [.atomic])
        return url
    }

    // MARK: - 路径穿越：条目名含 ../（任务 02 安全测试，任务 03 必须继续通过）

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
            XCTAssertTrue(msg.contains("绝对路径"), "错误：\(msg)")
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

    // MARK: - 单条目解压大小上限

    func testSingleEntryOverUncompressedLimitIsRejected() throws {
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
        let perEntry = 100 * 1024 * 1024
        let count = MinimalZip.maxTotalUncompressedSize / perEntry + 1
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

    // MARK: - 任务 03：带 data descriptor 的条目

    func testDataDescriptorStoreEntryParsedViaCentralDirectory() throws {
        let payload = Data("descriptor content".utf8)
        let zip = Self.makeCentralDirectoryZip(entries: [("desc.txt", payload)], usesDescriptor: true)
        let url = try Self.writeZipToTemp("desc.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "desc.txt")
        XCTAssertEqual(entries[0].data, payload)
    }

    func testDataDescriptorDeflateEntryParsed() throws {
        let payload = Data("compressible content compressible content compressible content compressible content".utf8)
        let compressed = try Self.deflateRaw(payload)
        let zip = Self.makeDeflateZip(entries: [("deflate.txt", payload, compressed)])
        let url = try Self.writeZipToTemp("deflate.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "deflate.txt")
        XCTAssertEqual(entries[0].data, payload)
    }

    // MARK: - 任务 03：截断文件不崩溃

    func testTruncatedZipDoesNotCrash() throws {
        let payload = Data("hello world".utf8)
        let zip = Self.makeStoreZip(entries: [("good.txt", payload)])
        let half = zip.count / 2
        let truncated = zip.subdata(in: 0..<half)
        let url = try Self.writeZipToTemp("truncated.zip", data: truncated)
        do {
            _ = try MinimalZip.entries(from: url)
        } catch BookImportError.unzipFailed {
            // 允许：文件确实截断
        } catch {
            XCTFail("不应抛出非 unzipFailed 错误：\(error)")
        }
    }

    // MARK: - 任务 03：伪造偏移与长度

    func testForgedLocalHeaderOffsetRejected() throws {
        let payload = Data("real content".utf8)
        var zip = Self.makeStoreZip(entries: [("real.txt", payload)])
        let forgedCentral = Self.makeCentralDirectory(entries: [
            (name: "real.txt", localHeaderOffset: zip.count + 100, compSize: payload.count, uncompSize: payload.count, method: 0, versionNeeded: 20, generalFlag: 0)
        ])
        zip.append(forgedCentral)
        let url = try Self.writeZipToTemp("forged_offset.zip", data: zip)
        do {
            _ = try MinimalZip.entries(from: url)
            XCTFail("伪造偏移应被拒绝")
        } catch BookImportError.unzipFailed { /* expected */ } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }

    func testForgedCompressedSizeRejected() throws {
        let payload = Data("hello".utf8)
        var zip = Self.makeStoreZip(entries: [("real.txt", payload)])
        let forgedCentral = Self.makeCentralDirectory(entries: [
            (name: "real.txt", localHeaderOffset: 0, compSize: zip.count + 1000, uncompSize: payload.count, method: 0, versionNeeded: 20, generalFlag: 0)
        ])
        zip.append(forgedCentral)
        let url = try Self.writeZipToTemp("forged_size.zip", data: zip)
        do {
            _ = try MinimalZip.entries(from: url)
            XCTFail("伪造大小应被拒绝")
        } catch BookImportError.unzipFailed { /* expected */ } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }

    // MARK: - 任务 03：ZIP64 与加密明确报错

    func testZip64Rejected() throws {
        let payload = Data("x".utf8)
        var zip = Self.makeStoreZip(entries: [("real.txt", payload)])
        // F02：按字段判定 ZIP64（大小 0xFFFFFFFF），不再用 versionNeeded/versionMadeBy
        let forgedCentral = Self.makeCentralDirectory(entries: [
            (name: "real.txt", localHeaderOffset: 0, compSize: 0xFFFF_FFFF, uncompSize: 0xFFFF_FFFF, method: 0, versionNeeded: 20, generalFlag: 0)
        ])
        zip.append(forgedCentral)
        let url = try Self.writeZipToTemp("zip64.zip", data: zip)
        do {
            _ = try MinimalZip.entries(from: url)
            XCTFail("ZIP64 应被明确报错")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("ZIP64"), "错误：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }

    func testEncryptedEntryRejected() throws {
        let payload = Data("x".utf8)
        var zip = Self.makeStoreZip(entries: [("real.txt", payload)])
        let forgedCentral = Self.makeCentralDirectory(entries: [
            (name: "real.txt", localHeaderOffset: 0, compSize: payload.count, uncompSize: payload.count, method: 0, versionNeeded: 20, generalFlag: 0x0001)
        ])
        zip.append(forgedCentral)
        let url = try Self.writeZipToTemp("encrypted.zip", data: zip)
        do {
            _ = try MinimalZip.entries(from: url)
            XCTFail("加密条目应被明确报错")
        } catch BookImportError.unzipFailed(let msg) {
            XCTAssertTrue(msg.contains("加密"), "错误：\(msg)")
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }

    // MARK: - 任务 03：正常 ZIP 仍能解析（与任务 02 安全测试并行通过）

    func testNormalZipViaCentralDirectory() throws {
        let zip = Self.makeCentralDirectoryZip(entries: [
            ("chapter1.html", Data("<p>hello</p>".utf8)),
            ("META-INF/container.xml", Data("<?xml?>".utf8)),
        ])
        let url = try Self.writeZipToTemp("normal.zip", data: zip)
        let entries = try MinimalZip.entries(from: url)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].data, Data("<p>hello</p>".utf8))
    }
}

private extension UInt32 {
    var littleEndianBytes: [UInt8] {
        [UInt8(self & 0xFF), UInt8((self >> 8) & 0xFF), UInt8((self >> 16) & 0xFF), UInt8((self >> 24) & 0xFF)]
    }


    // MARK: - F02：versionMadeBy 高字节为 OS（Info-ZIP = 798）不得误判 ZIP64

    /// versionMadeBy = 798（0x031E，Unix + 3.0）且带 data descriptor 的包应能解开
    func testInfoZIPVersionMadeBy798WithDataDescriptorExtracts() throws {
        let payload = Data("hello-infozip".utf8)
        // 手工构造：本地头 + 数据 + data descriptor + 中央目录 + EOCD
        // versionMadeBy = 798，versionNeeded = 20，general flag bit3 = data descriptor
        var out = Data()
        let name = "a.txt".data(using: .utf8)!

        // Local file header
        out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
        out.append(contentsOf: UInt16(20).littleEndianBytes) // version needed
        out.append(contentsOf: UInt16(0x0008).littleEndianBytes) // gp flag: data descriptor
        out.append(contentsOf: UInt16(0).littleEndianBytes) // store
        out.append(contentsOf: [0, 0, 0, 0]) // time
        out.append(contentsOf: [0, 0, 0, 0]) // date
        out.append(contentsOf: [0, 0, 0, 0]) // crc (descriptor)
        out.append(contentsOf: [0, 0, 0, 0]) // comp size 0 in local when descriptor
        out.append(contentsOf: [0, 0, 0, 0]) // uncomp size 0
        out.append(contentsOf: UInt16(name.count).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes) // extra
        out.append(name)
        let dataOffset = out.count
        out.append(payload)
        // data descriptor: crc + comp + uncomp
        out.append(contentsOf: [0, 0, 0, 0]) // crc
        out.append(contentsOf: UInt32(payload.count).littleEndianBytes)
        out.append(contentsOf: UInt32(payload.count).littleEndianBytes)

        let centralOffset = out.count
        // Central directory header
        out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
        out.append(contentsOf: UInt16(798).littleEndianBytes) // version made by (Info-ZIP Unix)
        out.append(contentsOf: UInt16(20).littleEndianBytes) // version needed
        out.append(contentsOf: UInt16(0x0008).littleEndianBytes) // gp flag
        out.append(contentsOf: UInt16(0).littleEndianBytes) // method store
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0]) // time/date
        out.append(contentsOf: [0, 0, 0, 0]) // crc
        out.append(contentsOf: UInt32(payload.count).littleEndianBytes)
        out.append(contentsOf: UInt32(payload.count).littleEndianBytes)
        out.append(contentsOf: UInt16(name.count).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes) // extra
        out.append(contentsOf: UInt16(0).littleEndianBytes) // comment
        out.append(contentsOf: UInt16(0).littleEndianBytes) // disk start
        out.append(contentsOf: UInt16(0).littleEndianBytes) // int attr
        out.append(contentsOf: UInt32(0).littleEndianBytes) // ext attr
        out.append(contentsOf: UInt32(0).littleEndianBytes) // local header offset
        out.append(name)

        let centralSize = out.count - centralOffset
        // EOCD
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0]) // disks
        out.append(contentsOf: UInt16(1).littleEndianBytes) // entries on disk
        out.append(contentsOf: UInt16(1).littleEndianBytes) // total entries
        out.append(contentsOf: UInt32(centralSize).littleEndianBytes)
        out.append(contentsOf: UInt32(centralOffset).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes) // comment

        let entries = try MinimalZip.entries(from: out)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "a.txt")
        XCTAssertEqual(entries[0].data, payload)
        _ = dataOffset
    }

    /// 0 字节 store 条目合法
    func testZeroByteStoreEntryAllowed() throws {
        let zip = Self.makeCentralDirectoryZip(entries: [("empty.txt", Data())])
        let entries = try MinimalZip.entries(from: zip)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].data.count, 0)
    }

    /// 中央目录错误（非法签名）不得回退到本地头
    func testCorruptCentralDirectoryDoesNotFallback() throws {
        // 合法 EOCD 指向损坏的中央目录
        var out = Data()
        // minimal local header for "x" so local fallback would otherwise succeed
        let name = "x".data(using: .utf8)!
        out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
        out.append(contentsOf: [20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        out.append(contentsOf: UInt32(1).littleEndianBytes)
        out.append(contentsOf: UInt32(1).littleEndianBytes)
        out.append(contentsOf: UInt16(1).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(name)
        out.append(0x41)

        let centralOffset = out.count
        // 坏中央目录：错误签名
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        out.append(Data(count: 42))

        let centralSize = out.count - centralOffset
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0])
        out.append(contentsOf: UInt16(1).littleEndianBytes)
        out.append(contentsOf: UInt16(1).littleEndianBytes)
        out.append(contentsOf: UInt32(centralSize).littleEndianBytes)
        out.append(contentsOf: UInt32(centralOffset).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)

        XCTAssertThrowsError(try MinimalZip.entries(from: out))
    }

    /// extract(from:to:) 失败时清理目标目录
    func testExtractCleansDirectoryOnFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-fail-\(UUID().uuidString)")
        // 声明超限的 store 条目
        let bigSize = MinimalZip.maxEntryUncompressedSize + 1
        var out = Data()
        let name = "big.bin".data(using: .utf8)!
        // 只写中央目录声明，不真正写入 bigSize 数据 — 中央目录预检应在读数据前失败
        out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
        out.append(contentsOf: [20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        out.append(contentsOf: UInt32(0).littleEndianBytes)
        out.append(contentsOf: UInt32(0).littleEndianBytes)
        out.append(contentsOf: UInt16(name.count).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(name)
        let centralOffset = out.count
        out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
        out.append(contentsOf: UInt16(20).littleEndianBytes) // made by
        out.append(contentsOf: UInt16(20).littleEndianBytes)
        out.append(contentsOf: [0, 0, 0, 0]) // flag method
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
        out.append(contentsOf: [0, 0, 0, 0])
        out.append(contentsOf: UInt32(bigSize).littleEndianBytes) // comp
        out.append(contentsOf: UInt32(bigSize).littleEndianBytes) // uncomp — 超限
        out.append(contentsOf: UInt16(name.count).littleEndianBytes)
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        out.append(contentsOf: UInt32(0).littleEndianBytes)
        out.append(name)
        let centralSize = out.count - centralOffset
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0])
        out.append(contentsOf: UInt16(1).littleEndianBytes)
        out.append(contentsOf: UInt16(1).littleEndianBytes)
        out.append(contentsOf: UInt32(centralSize).littleEndianBytes)
        out.append(contentsOf: UInt32(centralOffset).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)

        XCTAssertThrowsError(try MinimalZip.extract(from: out, to: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "失败后目标目录应被删除")
    }

    /// R05：损坏的 deflate 流不得死循环
    func testInflateCorruptDoesNotHang() {
        // 构造 method=8 但 payload 为随机字节的 ZIP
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
        out.append(contentsOf: UInt32(10_000).littleEndianBytes) // claimed uncomp
        out.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
        out.append(contentsOf: UInt16(0).littleEndianBytes)
        out.append(nameData)
        out.append(garbage)
        // EOCD
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-stall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date()
        XCTAssertThrowsError(try MinimalZip.extract(from: out, to: dir))
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "损坏 deflate 应快速失败，实际 \(elapsed)")
    }

}

private extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: self.littleEndian) { Array($0) }
    }
}

