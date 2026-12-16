import Foundation

public enum ZipExtractor {
    public static func extract(from zipURL: URL, to destination: URL, isCancelled: () -> Bool = { false }, progress: (ImportProgress) -> Void = { _ in }) throws {
        let file = try FileSlice(zipURL)
        let directory = try centralDirectory(in: file)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        if directory.entries.isEmpty { return }
        for (index, entry) in directory.entries.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") }
            let name = entry.name
            if name.isEmpty || name.hasPrefix("__MACOSX/") || name.hasSuffix(".DS_Store") { continue }
            if Paths.rejected(name) { throw EkiError("压缩包包含不安全路径：\(name)") }
            let target = destination.appendingPathComponent(Paths.sanitized(name))
            if name.hasSuffix("/") {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try extractEntry(entry, from: file, to: target)
            }
            let fraction = Double(index + 1) / Double(directory.entries.count)
            progress(ImportProgress(fraction: 0.08 + fraction * 0.72, message: "正在解压 \(target.lastPathComponent)"))
        }
    }

    struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
    }

    struct Directory {
        var entries: [Entry]
    }

    static func centralDirectory(in file: FileSlice) throws -> Directory {
        let tailCount = min(file.size, 22 + 65_535 + 128)
        let tail = try file.read(offset: file.size - tailCount, count: Int(tailCount))
        guard let eocd = lastSignature(tail, [0x50, 0x4B, 0x05, 0x06]) else {
            throw EkiError("这不是有效的 zip 压缩包")
        }
        let eocdAbs = file.size - tailCount + UInt64(eocd)
        var entryCount = UInt64(try ByteOrder.u16(tail, eocd + 10))
        var cdSize = UInt64(try ByteOrder.u32(tail, eocd + 12))
        var cdOffset = UInt64(try ByteOrder.u32(tail, eocd + 16))
        if cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF || entryCount == 0xFFFF {
            guard eocd >= 20 else { throw EkiError("zip64 目录不完整") }
            let locator = eocd - 20
            let signature = try ByteOrder.u32(tail, locator)
            guard signature == 0x0706_4B50 else { throw EkiError("找不到 zip64 目录") }
            let z64Offset = try ByteOrder.u64(tail, locator + 8)
            let z64 = try file.read(offset: z64Offset, count: 56)
            guard try ByteOrder.u32(z64, 0) == 0x0606_4B50 else { throw EkiError("zip64 目录损坏") }
            entryCount = try ByteOrder.u64(z64, 32)
            cdSize = try ByteOrder.u64(z64, 40)
            cdOffset = try ByteOrder.u64(z64, 48)
        }
        guard cdSize < 512 * 1024 * 1024 else { throw EkiError("zip 目录过大") }
        let cd = try file.read(offset: cdOffset, count: Int(cdSize))
        var cursor = 0
        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(entryCount, 100_000)))
        while cursor + 46 <= cd.count, entries.count < Int(entryCount) {
            let signature = try ByteOrder.u32(cd, cursor)
            if signature != 0x0201_4B50 { break }
            let flags = try ByteOrder.u16(cd, cursor + 8)
            let method = try ByteOrder.u16(cd, cursor + 10)
            var compressed = UInt64(try ByteOrder.u32(cd, cursor + 20))
            var uncompressed = UInt64(try ByteOrder.u32(cd, cursor + 24))
            let nameLength = Int(try ByteOrder.u16(cd, cursor + 28))
            let extraLength = Int(try ByteOrder.u16(cd, cursor + 30))
            let commentLength = Int(try ByteOrder.u16(cd, cursor + 32))
            var localOffset = UInt64(try ByteOrder.u32(cd, cursor + 42))
            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLength
            let extraEnd = nameEnd + extraLength
            guard extraEnd + commentLength <= cd.count else { throw EkiError("zip 目录损坏") }
            let nameData = cd.subdata(in: nameStart..<nameEnd)
            if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                let extra = cd.subdata(in: nameEnd..<extraEnd)
                let values = zip64Extra(extra, compressed: compressed, uncompressed: uncompressed, offset: localOffset)
                compressed = values.compressed
                uncompressed = values.uncompressed
                localOffset = values.offset
            }
            let name = TextCodec.decodeFilename(nameData, utf8Flag: flags & (1 << 11) != 0)
            entries.append(Entry(name: name, method: method, compressedSize: compressed, uncompressedSize: uncompressed, localHeaderOffset: localOffset))
            cursor = extraEnd + commentLength
            _ = eocdAbs
        }
        return Directory(entries: entries)
    }

    private static func extractEntry(_ entry: Entry, from file: FileSlice, to destination: URL) throws {
        let header = try file.read(offset: entry.localHeaderOffset, count: 30)
        guard try ByteOrder.u32(header, 0) == 0x0403_4B50 else { throw EkiError("zip 本地文件头损坏") }
        let nameLength = Int(try ByteOrder.u16(header, 26))
        let extraLength = Int(try ByteOrder.u16(header, 28))
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(nameLength + extraLength)
        switch entry.method {
        case 0:
            try file.copyRange(offset: dataOffset, count: entry.compressedSize, to: destination)
        case 8:
            _ = try Inflate.rawFile(source: file.url, offset: dataOffset, length: entry.compressedSize, destination: destination)
        default:
            throw EkiError("暂不支持的 zip 压缩方式 \(entry.method)：\(entry.name)")
        }
    }

    private static func zip64Extra(_ extra: Data, compressed: UInt64, uncompressed: UInt64, offset: UInt64) -> (compressed: UInt64, uncompressed: UInt64, offset: UInt64) {
        var cursor = 0
        var compressed = compressed
        var uncompressed = uncompressed
        var offset = offset
        while cursor + 4 <= extra.count {
            let id = (try? ByteOrder.u16(extra, cursor)) ?? 0
            let size = Int((try? ByteOrder.u16(extra, cursor + 2)) ?? 0)
            let start = cursor + 4
            let end = start + size
            if end > extra.count { break }
            if id == 0x0001 {
                var field = start
                if uncompressed == 0xFFFF_FFFF, field + 8 <= end {
                    uncompressed = (try? ByteOrder.u64(extra, field)) ?? uncompressed
                    field += 8
                }
                if compressed == 0xFFFF_FFFF, field + 8 <= end {
                    compressed = (try? ByteOrder.u64(extra, field)) ?? compressed
                    field += 8
                }
                if offset == 0xFFFF_FFFF, field + 8 <= end {
                    offset = (try? ByteOrder.u64(extra, field)) ?? offset
                }
            }
            cursor = end
        }
        return (compressed, uncompressed, offset)
    }

    private static func lastSignature(_ data: Data, _ signature: [UInt8]) -> Int? {
        guard data.count >= signature.count else { return nil }
        var index = data.count - signature.count
        while index >= 0 {
            if data[index] == signature[0], data[index + 1] == signature[1], data[index + 2] == signature[2], data[index + 3] == signature[3] {
                return index
            }
            if index == 0 { break }
            index -= 1
        }
        return nil
    }
}
