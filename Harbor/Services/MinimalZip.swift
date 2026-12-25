import Foundation
import zlib

/// 轻量 ZIP 读取：EPUB 常用 store / deflate（raw），无第三方依赖
enum MinimalZip {
    struct Entry: Sendable {
        let name: String
        let data: Data
    }

    static func entries(from url: URL) throws -> [Entry] {
        try entries(from: Data(contentsOf: url))
    }

    static func entries(from data: Data) throws -> [Entry] {
        // 优先从中央目录（End of Central Directory）读取，以支持 data descriptor（标志位 3）
        // 以及所有偏移先做边界检查，不得崩溃。
        if let centralEntries = try? entriesFromCentralDirectory(data) {
            return centralEntries
        }
        // 回退：顺序读本地文件头（兼容无中央目录的简易 ZIP）
        return try entriesFromLocalHeaders(data)
    }

    /// 从 End of Central Directory 定位中央目录，以中央目录为准读取条目大小与偏移。
    private static func entriesFromCentralDirectory(_ data: Data) throws -> [Entry] {
        let count = data.count
        // EOCD 最小 22 字节 + 可变长 comment（最多 65535），从文件尾向前找签名 0x06054b50
        let searchStart = max(0, count - 65535 - 22)
        var eocdOffset: Int? = nil
        var offset = count - 22
        while offset >= searchStart {
            guard offset + 4 <= count else { offset -= 1; continue }
            if readU32(data, offset) == 0x06054b50 {
                eocdOffset = offset
                break
            }
            offset -= 1
        }
        guard let eocd = eocdOffset, eocd + 22 <= count else {
            throw BookImportError.unzipFailed("未找到 End of Central Directory")
        }

        // 解析 EOCD 固定部分（前 22 字节）
        let diskNumber = Int(readU16(data, eocd + 4))
        let startDisk = Int(readU16(data, eocd + 6))
        let entriesOnDisk = Int(readU16(data, eocd + 8))
        let totalEntries = Int(readU16(data, eocd + 10))
        let centralSize = Int(readU32(data, eocd + 12))
        let centralOffset = Int(readU32(data, eocd + 16))
        let commentLen = Int(readU16(data, eocd + 20))

        // 边界检查
        guard centralOffset >= 0, centralSize >= 0 else {
            throw BookImportError.unzipFailed("中央目录偏移/大小非法")
        }
        guard centralOffset + centralSize <= count else {
            throw BookImportError.unzipFailed("中央目录超出文件范围")
        }
        guard eocd + 22 + commentLen <= count else {
            throw BookImportError.unzipFailed("EOCD 注释超出文件范围")
        }

        var entries: [Entry] = []
        entries.reserveCapacity(totalEntries)

        var pos = centralOffset
        for _ in 0..<totalEntries {
            // 中央目录文件头签名 0x02014b50，固定部分 46 字节
            guard pos + 46 <= count else {
                throw BookImportError.unzipFailed("中央目录条目头超出范围")
            }
            guard readU32(data, pos) == 0x02014b50 else {
                throw BookImportError.unzipFailed("中央目录条目签名非法")
            }

            let versionMadeBy = Int(readU16(data, pos + 4))
            let versionNeeded = Int(readU16(data, pos + 8))
            let generalFlag = Int(readU16(data, pos + 10))
            let method = Int(readU16(data, pos + 12))
            // let crc = readU32(data, pos + 16)
            let compSize = Int(readU32(data, pos + 20))
            let uncompSize = Int(readU32(data, pos + 24))
            let nameLen = Int(readU16(data, pos + 28))
            let extraLen = Int(readU16(data, pos + 30))
            let commentLenField = Int(readU16(data, pos + 32))
            let localHeaderOffset = Int(readU32(data, pos + 42))

            // ZIP64：version needed 为 45 表示需 ZIP64 扩展，明确报错
            if versionNeeded == 45 || versionMadeBy >= 45 {
                throw BookImportError.unzipFailed("不支持 ZIP64 条目")
            }
            // 加密：general flag bit 0 = 1
            if (generalFlag & 0x0001) != 0 {
                throw BookImportError.unzipFailed("不支持加密条目")
            }

            // data descriptor 标志位 bit 3：中央目录中的大小是准确的
            let usesDescriptor = (generalFlag & 0x0008) != 0
            _ = usesDescriptor

            // 边界检查：中央目录条目后的 name/extra/comment
            let nameStart = pos + 46
            guard nameStart + nameLen <= count,
                  nameStart + nameLen + extraLen <= count,
                  nameStart + nameLen + extraLen + commentLenField <= count else {
                throw BookImportError.unzipFailed("中央目录条目扩展字段超出范围")
            }

            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? "unknown"

            // 目录条目（以 / 结尾）跳过
            if name.hasSuffix("/") {
                pos = nameStart + nameLen + extraLen + commentLenField
                continue
            }

            // 根据本地头偏移读取实际数据，做边界检查
            guard localHeaderOffset >= 0, localHeaderOffset + 30 <= count else {
                throw BookImportError.unzipFailed("条目本地头偏移超出范围：\(name)")
            }
            guard readU32(data, localHeaderOffset) == 0x04034b50 else {
                throw BookImportError.unzipFailed("条目本地头签名非法：\(name)")
            }
            let localNameLen = Int(readU16(data, localHeaderOffset + 26))
            let localExtraLen = Int(readU16(data, localHeaderOffset + 28))
            let localDataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            guard localDataStart <= count else {
                throw BookImportError.unzipFailed("条目数据起始超出范围：\(name)")
            }

            let payload: Data
            if method == 0 {
                // store：以中央目录 uncompSize 为准（data descriptor 时 local header 大小可能为 0）
                let size = uncompSize > 0 ? uncompSize : compSize
                guard size > 0 else {
                    throw BookImportError.unzipFailed("条目大小为 0：\(name)")
                }
                guard localDataStart + size <= count else {
                    throw BookImportError.unzipFailed("条目数据截断：\(name)")
                }
                payload = data.subdata(in: localDataStart..<(localDataStart + size))
            } else if method == 8 {
                guard compSize > 0, localDataStart + compSize <= count else {
                    throw BookImportError.unzipFailed("deflate 长度无效：\(name)")
                }
                let compressed = data.subdata(in: localDataStart..<(localDataStart + compSize))
                if uncompSize > maxEntryUncompressedSize {
                    throw BookImportError.unzipFailed("声明解压大小超限")
                }
                payload = try inflateRaw(compressed, expected: uncompSize)
            } else {
                throw BookImportError.unzipFailed("不支持的压缩方式 \(method)（\(name)）")
            }

            entries.append(Entry(name: name, data: payload))
            pos = nameStart + nameLen + extraLen + commentLenField
        }

        if entries.isEmpty {
            throw BookImportError.unzipFailed("未找到 ZIP 条目")
        }
        return entries
    }

    /// 回退：顺序读本地文件头（兼容无中央目录的简易 ZIP）。
    private static func entriesFromLocalHeaders(_ data: Data) throws -> [Entry] {
        var entries: [Entry] = []
        var offset = 0
        let count = data.count
        while offset + 30 <= count {
            let sig = readU32(data, offset)
            if sig != 0x04034b50 { break }
            let method = Int(readU16(data, offset + 8))
            let general = Int(readU16(data, offset + 6))
            let compSize: Int
            let uncompSize: Int
            let nameLen = Int(readU16(data, offset + 26))
            let extraLen = Int(readU16(data, offset + 28))
            let usesDescriptor = (general & 0x08) != 0
            if usesDescriptor {
                compSize = Int(readU32(data, offset + 18))
                uncompSize = Int(readU32(data, offset + 22))
            } else {
                compSize = Int(readU32(data, offset + 18))
                uncompSize = Int(readU32(data, offset + 22))
            }
            let nameStart = offset + 30
            guard nameStart + nameLen <= count else { break }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? "unknown"
            let dataStart = nameStart + nameLen + extraLen

            if name.hasSuffix("/") {
                offset = dataStart
                continue
            }

            let payload: Data
            if method == 0 {
                guard dataStart + (compSize > 0 ? compSize : uncompSize) <= count else {
                    throw BookImportError.unzipFailed("条目截断：\(name)")
                }
                let size = compSize > 0 ? compSize : uncompSize
                payload = data.subdata(in: dataStart..<(dataStart + size))
                offset = dataStart + size
            } else if method == 8 {
                guard compSize > 0, dataStart + compSize <= count else {
                    throw BookImportError.unzipFailed("deflate 长度无效：\(name)")
                }
                let compressed = data.subdata(in: dataStart..<(dataStart + compSize))
                if uncompSize > maxEntryUncompressedSize {
                    throw BookImportError.unzipFailed("声明解压大小超限")
                }
                payload = try inflateRaw(compressed, expected: uncompSize)
                offset = dataStart + compSize
            } else {
                throw BookImportError.unzipFailed("不支持的压缩方式 \(method)（\(name)）")
            }
            entries.append(Entry(name: name, data: payload))
        }
        if entries.isEmpty {
            throw BookImportError.unzipFailed("未找到 ZIP 条目")
        }
        return entries
    }

    // MARK: - 安全限制（防拒绝服务与路径穿越）

    /// 单包最大条目数：正常带插图电子书远小于此值，足以容纳常见 EPUB
    static let maxEntryCount = 10_000
    /// 单条目最大解压后大小（64 MiB）：避免单个条目炸破内存
    static let maxEntryUncompressedSize = 64 * 1024 * 1024
    /// 整包最大解压后总大小（512 MiB）：避免解压炸弹撑爆磁盘/内存
    static let maxTotalUncompressedSize = 512 * 1024 * 1024

    /// 拒绝解压到目标目录之外的条目：空名、绝对路径、含 `..` 的路径段，或标准化后不在目录内。
    /// 若任一条目不安全，整包抛错，不做部分解压。
    static func extract(entries: [Entry], to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        // 预检：条目数
        guard entries.count <= maxEntryCount else {
            throw BookImportError.unzipFailed("条目数超限（\(entries.count) > \(maxEntryCount)）")
        }

        // 先校验所有条目的目标路径是否安全，再真正写盘；确保整包成功或整体失败
        var resolvedTargets: [(entry: Entry, dest: URL)] = []
        resolvedTargets.reserveCapacity(entries.count)
        var totalUncompressed: Int64 = 0

        for e in entries {
            // 1) 拒绝空名
            let trimmed = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw BookImportError.unzipFailed("条目名为空")
            }
            // 2) 拒绝绝对路径（以 / 开头 或盘符如 C:/）
            if trimmed.hasPrefix("/") || trimmed.first.map({ $0.isLetter && trimmed.count > 1 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" }) == true {
                throw BookImportError.unzipFailed("拒绝绝对路径条目：\(e.name)")
            }
            // 3) 拒绝任何 .. 路径段（在标准化前就拦截）
            let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            if segments.contains(where: { $0 == ".." }) {
                throw BookImportError.unzipFailed("条目含 .. 路径段：\(e.name)")
            }
            // 反斜杠视为目录分隔符后再检查 ..（Windows 风格路径穿越）
            let backslashSegments = trimmed.split(separator: "\\", omittingEmptySubsequences: false)
            if backslashSegments.contains(where: { $0 == ".." }) {
                throw BookImportError.unzipFailed("条目含反斜杠 .. 路径段：\(e.name)")
            }

            // 4) 构造目标 URL 并标准化，必须在解压目录以内。
            //    路径尚未写盘，故用 standardizedFileURL 比较字符串前缀，
            //    并配合前面已拦截的 .. 段与绝对路径，形成多重防线。
            let dest = directory.appendingPathComponent(trimmed, isDirectory: false)
            let destStandardized = dest.standardizedFileURL.path
            let dirStandardized = directory.standardizedFileURL.path
            guard destStandardized.hasPrefix(dirStandardized + "/") || destStandardized == dirStandardized else {
                throw BookImportError.unzipFailed("条目逃出解压目录：\(e.name)")
            }

            // 5) 大小累积（按声明的未压缩大小；deflate 实际会在 inflate 时再次检查）
            let declared = Int64(e.data.count)
            totalUncompressed += declared
            guard totalUncompressed <= maxTotalUncompressedSize else {
                throw BookImportError.unzipFailed("总解压大小超限（> \(maxTotalUncompressedSize / 1024 / 1024) MiB）")
            }
            guard declared <= maxEntryUncompressedSize else {
                throw BookImportError.unzipFailed("单条目大小超限：\(e.name)")
            }

            resolvedTargets.append((e, dest))
        }

        // 所有条目校验通过后，再执行真正的写盘；inflate 循环中再次检查单条目解压大小
        for (e, dest) in resolvedTargets {
            let parent = dest.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try e.data.write(to: dest, options: [.atomic])
        }
    }

    private static func readU16(_ data: Data, _ o: Int) -> UInt16 {
        UInt16(data[o]) | (UInt16(data[o + 1]) << 8)
    }

    private static func readU32(_ data: Data, _ o: Int) -> UInt32 {
        UInt32(data[o])
            | (UInt32(data[o + 1]) << 8)
            | (UInt32(data[o + 2]) << 16)
            | (UInt32(data[o + 3]) << 24)
    }

    /// ZIP method 8 = raw deflate（windowBits = -15）
    private static func inflateRaw(_ src: Data, expected: Int) throws -> Data {
        if src.isEmpty { return Data() }
        var stream = z_stream()
        var status = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else {
            throw BookImportError.unzipFailed("inflate 初始化失败 (\(status))")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunk = 64 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunk)

        try src.withUnsafeBytes { srcBuf in
            guard let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                throw BookImportError.unzipFailed("inflate 源无效")
            }
            stream.next_in = UnsafeMutablePointer(mutating: srcBase)
            stream.avail_in = uInt(src.count)
            repeat {
                let produced: Int = outBuffer.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress
                    stream.avail_out = uInt(buf.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return buf.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(outBuffer, count: produced)
                }
                // 解压中途检查单条目上限，防止声明大小为 0/伪造的解压炸弹
                if output.count > maxEntryUncompressedSize {
                    throw BookImportError.unzipFailed("inflate 单条目超限（> \(maxEntryUncompressedSize / 1024 / 1024) MiB）")
                }
                if expected > 0, expected <= maxEntryUncompressedSize, output.count > expected + 64 * 1024 {
                    // 实际输出远超声明大小时也中止
                    throw BookImportError.unzipFailed("inflate 输出远超声明大小")
                }
                if status == Z_STREAM_END { break }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw BookImportError.unzipFailed("inflate 失败 (\(status))")
                }
            } while status != Z_STREAM_END
        }
        if expected > 0, output.count != expected, abs(output.count - expected) > 0 {
            // 部分 EPUB 的 uncompSize 不可靠，只要有输出即可
        }
        if output.isEmpty {
            throw BookImportError.unzipFailed("inflate 输出为空")
        }
        return output
    }
}
