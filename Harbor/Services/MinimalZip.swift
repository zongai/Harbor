import Foundation
import zlib

/// 轻量 ZIP 读取：EPUB 常用 store / deflate（raw），无第三方依赖。
/// 安全：按字段识别 ZIP64；加密拒绝；解压前校验声明大小；inflate 累计限流；路径穿越防护。
enum MinimalZip {
    struct Entry: Sendable {
        let name: String
        let data: Data
    }

    // MARK: - 限额（报告依据：常见 EPUB < 数百条目、< 几十 MiB；留余量防拒正常书）

    /// 单包最大条目数
    static let maxEntryCount = 10_000
    /// 单条目最大解压后大小（64 MiB）
    static let maxEntryUncompressedSize = 64 * 1024 * 1024
    /// 整包最大解压后总大小（256 MiB）
    static let maxTotalUncompressedSize = 256 * 1024 * 1024

    // MARK: - 公开 API

    static func entries(from url: URL) throws -> [Entry] {
        try entries(from: Data(contentsOf: url))
    }

    /// 读入全部条目到内存（EPUB 解析等需要）。仅当「找不到 EOCD」时回退本地头；其余错误原样抛出。
    static func entries(from data: Data) throws -> [Entry] {
        do {
            return try entriesFromCentralDirectory(data)
        } catch let error as BookImportError {
            if case .unzipFailed(let msg) = error, msg.contains("未找到 End of Central Directory") {
                return try entriesFromLocalHeaders(data)
            }
            throw error
        }
    }

    /// 按条目解压并立即写盘；失败时删除整个目标目录。避免整包解压结果同时驻留内存。
    static func extract(from url: URL, to directory: URL) throws {
        try extract(from: Data(contentsOf: url), to: directory)
    }

    static func extract(from data: Data, to directory: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            try fm.removeItem(at: directory)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            let records = try catalogFromCentralDirectory(data)
            try extractRecords(records, from: data, to: directory)
        } catch let error as BookImportError {
            if case .unzipFailed(let msg) = error, msg.contains("未找到 End of Central Directory") {
                let entries = try entriesFromLocalHeaders(data)
                try extract(entries: entries, to: directory)
            } else {
                try? fm.removeItem(at: directory)
                throw error
            }
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    /// 兼容旧调用：已在内存中的条目写盘（仍做路径/总量校验）
    static func extract(entries: [Entry], to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        guard entries.count <= maxEntryCount else {
            throw BookImportError.unzipFailed("条目数超限（\(entries.count) > \(maxEntryCount)）")
        }

        var resolvedTargets: [(entry: Entry, dest: URL)] = []
        resolvedTargets.reserveCapacity(entries.count)
        var totalUncompressed: Int64 = 0

        for e in entries {
            let dest = try resolveSafeDestination(name: e.name, in: directory)
            totalUncompressed += Int64(e.data.count)
            if totalUncompressed > Int64(maxTotalUncompressedSize) {
                throw BookImportError.unzipFailed("解压总量超限（> \(maxTotalUncompressedSize / 1024 / 1024) MiB）")
            }
            if e.data.count > maxEntryUncompressedSize {
                throw BookImportError.unzipFailed("单条目超限（> \(maxEntryUncompressedSize / 1024 / 1024) MiB）")
            }
            resolvedTargets.append((e, dest))
        }

        for (e, dest) in resolvedTargets {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try e.data.write(to: dest, options: [.atomic])
        }
    }

    // MARK: - 中央目录目录项（不解压）

    private struct CentralRecord {
        let name: String
        let method: Int
        let generalFlag: Int
        let compSize: Int
        let uncompSize: Int
        let localHeaderOffset: Int
    }

    /// 解析中央目录并**在任何 inflate 之前**校验条目数与声明大小。
    private static func catalogFromCentralDirectory(_ data: Data) throws -> [CentralRecord] {
        let count = data.count
        let eocd = try findEOCD(in: data)

        let totalEntriesField = Int(readU16(data, eocd + 10))
        let centralSize = Int(readU32(data, eocd + 12))
        let centralOffset = Int(readU32(data, eocd + 16))
        let commentLen = Int(readU16(data, eocd + 20))

        // ZIP64 EOCD：字段为 0xFFFF / 0xFFFFFFFF 表示需 ZIP64
        if totalEntriesField == 0xFFFF
            || centralSize == 0xFFFF_FFFF
            || centralOffset == 0xFFFF_FFFF
            || hasZIP64EOCDLocator(in: data, beforeEOCD: eocd) {
            throw BookImportError.unzipFailed("不支持 ZIP64 包")
        }

        guard centralOffset >= 0, centralSize >= 0,
              centralOffset + centralSize <= count else {
            throw BookImportError.unzipFailed("中央目录超出文件范围")
        }
        guard eocd + 22 + commentLen <= count else {
            throw BookImportError.unzipFailed("EOCD 注释超出文件范围")
        }
        guard totalEntriesField <= maxEntryCount else {
            throw BookImportError.unzipFailed("条目数超限（\(totalEntriesField) > \(maxEntryCount)）")
        }

        var records: [CentralRecord] = []
        records.reserveCapacity(totalEntriesField)
        var declaredTotal: Int64 = 0
        var pos = centralOffset

        for _ in 0..<totalEntriesField {
            guard pos + 46 <= count, readU32(data, pos) == 0x02014b50 else {
                throw BookImportError.unzipFailed("中央目录条目签名非法")
            }

            // Central directory (APPNOTE): flag@+8, method@+10, time@+12, date@+14, crc@+16,
            // comp@+20, uncomp@+24, nameLen@+28, extraLen@+30, commentLen@+32, localOff@+42
            let generalFlag = Int(readU16(data, pos + 8))
            let method = Int(readU16(data, pos + 10))
            var compSize = Int(readU32(data, pos + 20))
            var uncompSize = Int(readU32(data, pos + 24))
            let nameLen = Int(readU16(data, pos + 28))
            let extraLen = Int(readU16(data, pos + 30))
            let commentLenField = Int(readU16(data, pos + 32))
            var localHeaderOffset = Int(readU32(data, pos + 42))

            let nameStart = pos + 46
            guard nameStart + nameLen + extraLen + commentLenField <= count else {
                throw BookImportError.unzipFailed("中央目录条目扩展字段超出范围")
            }

            // ZIP64：大小/偏移为 0xFFFFFFFF，或 extra 含 id 0x0001
            let extraData = data.subdata(in: (nameStart + nameLen)..<(nameStart + nameLen + extraLen))
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localHeaderOffset == 0xFFFF_FFFF
                || extraContainsZIP64(extraData) {
                throw BookImportError.unzipFailed("不支持 ZIP64 条目")
            }

            if (generalFlag & 0x0001) != 0 {
                throw BookImportError.unzipFailed("不支持加密条目")
            }

            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? "unknown"

            pos = nameStart + nameLen + extraLen + commentLenField

            if name.hasSuffix("/") { continue }

            // 声明大小在分配/解压前拒绝
            if uncompSize > maxEntryUncompressedSize {
                throw BookImportError.unzipFailed("单条目声明大小超限（\(name)）")
            }
            declaredTotal += Int64(uncompSize)
            if declaredTotal > Int64(maxTotalUncompressedSize) {
                throw BookImportError.unzipFailed("声明解压总量超限")
            }

            // store：compSize 必须等于 uncompSize（允许 0 字节）
            if method == 0 {
                if compSize != uncompSize {
                    throw BookImportError.unzipFailed("store 条目大小不一致（\(name)）")
                }
            } else if method != 8 {
                throw BookImportError.unzipFailed("不支持的压缩方式 \(method)（\(name)）")
            }

            records.append(CentralRecord(
                name: name,
                method: method,
                generalFlag: generalFlag,
                compSize: compSize,
                uncompSize: uncompSize,
                localHeaderOffset: localHeaderOffset
            ))
        }

        if records.isEmpty {
            throw BookImportError.unzipFailed("未找到 ZIP 条目")
        }
        return records
    }

    private static func entriesFromCentralDirectory(_ data: Data) throws -> [Entry] {
        let records = try catalogFromCentralDirectory(data)
        var entries: [Entry] = []
        entries.reserveCapacity(records.count)
        for r in records {
            let payload = try readPayload(record: r, from: data)
            entries.append(Entry(name: r.name, data: payload))
        }
        return entries
    }

    private static func extractRecords(_ records: [CentralRecord], from data: Data, to directory: URL) throws {
        let fm = FileManager.default
        var actualTotal: Int64 = 0
        for r in records {
            let dest = try resolveSafeDestination(name: r.name, in: directory)
            let payload = try readPayload(record: r, from: data)
            actualTotal += Int64(payload.count)
            if actualTotal > Int64(maxTotalUncompressedSize) {
                throw BookImportError.unzipFailed("实际解压总量超限")
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: dest, options: [.atomic])
            // payload 随循环释放，不整包驻留
        }
    }

    private static func readPayload(record r: CentralRecord, from data: Data) throws -> Data {
        let count = data.count
        let lh = r.localHeaderOffset
        guard lh + 30 <= count, readU32(data, lh) == 0x04034b50 else {
            throw BookImportError.unzipFailed("本地文件头非法（\(r.name)）")
        }
        let localNameLen = Int(readU16(data, lh + 26))
        let localExtraLen = Int(readU16(data, lh + 28))
        let dataStart = lh + 30 + localNameLen + localExtraLen
        guard dataStart >= 0, dataStart <= count else {
            throw BookImportError.unzipFailed("本地数据偏移非法（\(r.name)）")
        }

        // data descriptor：中央目录中的大小为准；本地头可能为 0
        let compSize = r.compSize
        let uncompSize = r.uncompSize
        guard dataStart + compSize <= count else {
            throw BookImportError.unzipFailed("压缩数据超出范围（\(r.name)）")
        }

        if r.method == 0 {
            // store：允许 0 字节；读取 compSize 字节
            return data.subdata(in: dataStart..<(dataStart + compSize))
        }

        // deflate
        let compressed = data.subdata(in: dataStart..<(dataStart + compSize))
        return try inflateRaw(compressed, expected: uncompSize)
    }

    // MARK: - EOCD / ZIP64 探测

    private static func findEOCD(in data: Data) throws -> Int {
        let count = data.count
        let searchStart = max(0, count - 65535 - 22)
        var offset = count - 22
        while offset >= searchStart {
            if offset + 4 <= count, readU32(data, offset) == 0x06054b50 {
                return offset
            }
            offset -= 1
        }
        throw BookImportError.unzipFailed("未找到 End of Central Directory")
    }

    /// ZIP64 end of central directory locator 签名 0x07064b50，位于 EOCD 前
    private static func hasZIP64EOCDLocator(in data: Data, beforeEOCD eocd: Int) -> Bool {
        // locator 固定 20 字节，通常紧挨 EOCD 之前
        let start = max(0, eocd - 20 - 64)
        var o = eocd - 20
        while o >= start {
            if o + 4 <= data.count, readU32(data, o) == 0x07064b50 {
                return true
            }
            o -= 1
        }
        return false
    }

    private static func extraContainsZIP64(_ extra: Data) -> Bool {
        var i = 0
        while i + 4 <= extra.count {
            let headerID = Int(readU16(extra, i))
            let size = Int(readU16(extra, i + 2))
            if headerID == 0x0001 { return true }
            i += 4 + size
            if size < 0 { break }
        }
        return false
    }

    // MARK: - 本地头回退（仅无 EOCD 的简易 ZIP）

    private static func entriesFromLocalHeaders(_ data: Data) throws -> [Entry] {
        var entries: [Entry] = []
        var pos = 0
        let count = data.count
        var declaredTotal: Int64 = 0

        while pos + 30 <= count {
            let sig = readU32(data, pos)
            if sig == 0x04034b50 {
                let generalFlag = Int(readU16(data, pos + 6))
                let method = Int(readU16(data, pos + 8))
                let compSize = Int(readU32(data, pos + 18))
                let uncompSize = Int(readU32(data, pos + 22))
                let nameLen = Int(readU16(data, pos + 26))
                let extraLen = Int(readU16(data, pos + 28))

                if (generalFlag & 0x0001) != 0 {
                    throw BookImportError.unzipFailed("不支持加密条目")
                }
                if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF {
                    throw BookImportError.unzipFailed("不支持 ZIP64 条目")
                }

                let nameStart = pos + 30
                guard nameStart + nameLen + extraLen <= count else {
                    throw BookImportError.unzipFailed("本地头扩展超出范围")
                }
                let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
                let name = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: .isoLatin1)
                    ?? "unknown"
                let dataStart = nameStart + nameLen + extraLen

                if name.hasSuffix("/") {
                    pos = dataStart + max(compSize, 0)
                    continue
                }

                if entries.count >= maxEntryCount {
                    throw BookImportError.unzipFailed("条目数超限")
                }
                if uncompSize > maxEntryUncompressedSize {
                    throw BookImportError.unzipFailed("单条目声明大小超限（\(name)）")
                }
                declaredTotal += Int64(max(uncompSize, 0))
                if declaredTotal > Int64(maxTotalUncompressedSize) {
                    throw BookImportError.unzipFailed("声明解压总量超限")
                }

                guard dataStart + compSize <= count else {
                    throw BookImportError.unzipFailed("压缩数据超出范围（\(name)）")
                }

                let payload: Data
                if method == 0 {
                    if compSize != uncompSize {
                        throw BookImportError.unzipFailed("store 条目大小不一致（\(name)）")
                    }
                    payload = data.subdata(in: dataStart..<(dataStart + compSize))
                } else if method == 8 {
                    let compressed = data.subdata(in: dataStart..<(dataStart + compSize))
                    payload = try inflateRaw(compressed, expected: uncompSize)
                } else {
                    throw BookImportError.unzipFailed("不支持的压缩方式 \(method)（\(name)）")
                }

                entries.append(Entry(name: name, data: payload))
                pos = dataStart + compSize
            } else if sig == 0x02014b50 || sig == 0x06054b50 {
                break
            } else {
                pos += 1
            }
        }

        if entries.isEmpty {
            throw BookImportError.unzipFailed("未找到 ZIP 条目")
        }
        return entries
    }

    // MARK: - 路径安全

    private static func resolveSafeDestination(name: String, in directory: URL) throws -> URL {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BookImportError.unzipFailed("条目名为空")
        }
        if trimmed.hasPrefix("/")
            || (trimmed.first?.isLetter == true && trimmed.count > 1
                && trimmed[trimmed.index(after: trimmed.startIndex)] == ":") {
            throw BookImportError.unzipFailed("拒绝绝对路径条目：\(name)")
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains(where: { $0 == ".." }) {
            throw BookImportError.unzipFailed("条目含 .. 路径段：\(name)")
        }
        if trimmed.split(separator: "\\", omittingEmptySubsequences: false).contains(where: { $0 == ".." }) {
            throw BookImportError.unzipFailed("条目含反斜杠 .. 路径段：\(name)")
        }

        let dest = directory.appendingPathComponent(trimmed)
        let destStd = dest.standardizedFileURL.path
        let dirStd = directory.standardizedFileURL.path
        guard destStd.hasPrefix(dirStd.hasSuffix("/") ? dirStd : dirStd + "/") || destStd == dirStd else {
            throw BookImportError.unzipFailed("路径穿越：\(name)")
        }
        return dest
    }

    // MARK: - 二进制读取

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
        if src.isEmpty {
            if expected == 0 { return Data() }
            throw BookImportError.unzipFailed("inflate 源为空")
        }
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
            // R05：无进展或超迭代上限时退出，防止损坏流死循环
            var iterations = 0
            let maxIterations = max(64, src.count / 256 + expected / (64 * 1024) + 64)
            var lastTotalOut: uLong = 0
            var stallCount = 0
            repeat {
                iterations += 1
                if iterations > maxIterations {
                    throw BookImportError.unzipFailed("inflate 迭代超限（疑似死循环）")
                }
                let produced: Int = outBuffer.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress
                    stream.avail_out = uInt(buf.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return buf.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(outBuffer, count: produced)
                    stallCount = 0
                } else if stream.total_out == lastTotalOut {
                    stallCount += 1
                    if stallCount > 4 {
                        throw BookImportError.unzipFailed("inflate 无进展")
                    }
                }
                lastTotalOut = stream.total_out
                if output.count > maxEntryUncompressedSize {
                    throw BookImportError.unzipFailed("inflate 单条目超限（> \(maxEntryUncompressedSize / 1024 / 1024) MiB）")
                }
                if expected > 0, expected <= maxEntryUncompressedSize, output.count > expected + 64 * 1024 {
                    throw BookImportError.unzipFailed("inflate 输出远超声明大小")
                }
                if status == Z_STREAM_END { break }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw BookImportError.unzipFailed("inflate 失败 (\(status))")
                }
                // avail_in 已耗尽且无输出时结束，避免 Z_BUF_ERROR 空转
                if stream.avail_in == 0 && produced == 0 && status != Z_STREAM_END {
                    throw BookImportError.unzipFailed("inflate 未正常结束")
                }
            } while status != Z_STREAM_END
        }
        return output
    }
}
