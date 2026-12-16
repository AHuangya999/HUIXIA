import Foundation

enum ArchiveMethod: Equatable {
    case stored
    case zlib
    case rawDeflate
    case bzip2
    case spb
    case protected
    case unsupported(Int)
}

struct ArchiveMember: Equatable {
    var name: String
    var offset: UInt64
    var packedSize: UInt64
    var originalSize: UInt64
    var method: ArchiveMethod
    var archive: URL
}

enum SarNsaArchive {
    static func members(in url: URL) -> [ArchiveMember] {
        let ext = url.pathExtension.lowercased()
        if ext == "ns2" { return (try? ns2Members(in: url)) ?? [] }
        let preferNSA = ext == "nsa" || ext == "___"
        if preferNSA, let members = try? read(url, kind: .nsa), !members.isEmpty { return members }
        if let members = try? read(url, kind: .sar), !members.isEmpty { return members }
        if !preferNSA, let members = try? read(url, kind: .nsa), !members.isEmpty { return members }
        return []
    }

    private enum Kind { case sar, nsa }

    private static func read(_ url: URL, kind: Kind) throws -> [ArchiveMember] {
        let file = try FileSlice(url)
        guard file.size >= 6 else { return [] }
        let prefix = try file.read(offset: 0, count: 6)
        let count = Int(try ByteOrder.u16(prefix, 0))
        let base = UInt64(try ByteOrder.u32(prefix, 2))
        guard count > 0, count < 200_000, base >= 6, base <= file.size, base <= 48 * 1024 * 1024 else { return [] }
        let head = try file.read(offset: 0, count: Int(base))
        var cursor = 6
        var members: [ArchiveMember] = []
        members.reserveCapacity(min(count, 4096))
        for _ in 0..<count {
            guard let nameEnd = head[cursor...].firstIndex(of: 0) else { return [] }
            let nameData = head.subdata(in: cursor..<nameEnd)
            guard let name = String(data: nameData, encoding: .ascii) ?? String(data: nameData, encoding: .utf8), !name.isEmpty, name.count < 512 else {
                return []
            }
            if name.contains("\u{0}") { return [] }
            cursor = nameEnd + 1
            var compression = 0
            if kind == .nsa {
                guard cursor < head.count else { return [] }
                compression = Int(head[cursor])
                cursor += 1
            }
            guard cursor + (kind == .nsa ? 12 : 8) <= head.count else { return [] }
            let relative = UInt64(try ByteOrder.u32(head, cursor))
            cursor += 4
            let length = UInt64(try ByteOrder.u32(head, cursor))
            cursor += 4
            var original = length
            if kind == .nsa {
                original = UInt64(try ByteOrder.u32(head, cursor))
                cursor += 4
            }
            let offset = base &+ relative
            if offset > file.size || length > file.size || offset + length > file.size { return [] }
            let method: ArchiveMethod
            switch compression {
            case 0: method = .stored
            case 1: method = .spb
            case 2: method = .bzip2
            default: method = .unsupported(compression)
            }
            members.append(ArchiveMember(name: name.replacingOccurrences(of: "\\", with: "/"), offset: offset, packedSize: length, originalSize: original, method: method, archive: url))
        }
        return members
    }

    private static func ns2Members(in url: URL) throws -> [ArchiveMember] {
        let file = try FileSlice(url)
        guard file.size > 8 else { return [] }
        let base = UInt64(try ByteOrder.u32(try file.read(offset: 0, count: 4), 0).byteSwapped)
        guard base <= file.size else { return [] }
        var cursor: UInt64 = 4
        var descriptors: [(String, UInt64)] = []
        while cursor < base {
            let mark = try file.read(offset: cursor, count: 1)
            if mark.first != 0x22 { break }
            cursor += 1
            var nameBytes = Data()
            while cursor < base {
                let byte = try file.read(offset: cursor, count: 1)
                cursor += 1
                if byte.first == 0x22 { break }
                nameBytes.append(byte)
            }
            let length = UInt64(try ByteOrder.u32(try file.read(offset: cursor, count: 4), 0).byteSwapped)
            cursor += 4
            let name = String(data: nameBytes, encoding: .ascii) ?? TextCodec.decode(nameBytes)
            if !name.isEmpty { descriptors.append((name, length)) }
            if descriptors.count > 200_000 { return [] }
        }
        var dataCursor = base
        return descriptors.compactMap { name, length in
            let member = ArchiveMember(name: name, offset: dataCursor, packedSize: length, originalSize: length, method: .stored, archive: url)
            dataCursor += length
            return dataCursor <= file.size ? member : nil
        }
    }
}

enum XP3Archive {
    private static let magic = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67])

    static func members(in url: URL) -> [ArchiveMember] {
        (try? read(url)) ?? []
    }

    static func read(_ url: URL) throws -> [ArchiveMember] {
        let file = try FileSlice(url)
        guard file.size > 20 else { return [] }
        let header = try file.read(offset: 0, count: 19)
        guard header.prefix(10) == magic else { return [] }
        let indexOffset = try ByteOrder.u64(header, 11)
        guard indexOffset + 1 < file.size else { return [] }
        let flag = try file.read(offset: indexOffset, count: 1)[0]
        let index: Data
        if flag == 0x80 {
            let sizes = try file.read(offset: indexOffset + 1, count: 16)
            let packed = try ByteOrder.u64(sizes, 0)
            let unpacked = try ByteOrder.u64(sizes, 8)
            guard packed < 64 * 1024 * 1024, unpacked < 256 * 1024 * 1024 else { return [] }
            let payload = try file.read(offset: indexOffset + 17, count: Int(packed))
            index = try Inflate.zlibBuffer(payload, expected: Int(unpacked))
        } else {
            let sizes = try file.read(offset: indexOffset, count: 8)
            let unpacked = try ByteOrder.u64(sizes, 0)
            guard unpacked > 0, unpacked < 256 * 1024 * 1024, indexOffset + 8 + unpacked <= file.size else { return [] }
            index = try file.read(offset: indexOffset + 8, count: Int(unpacked))
        }
        return try parseIndex(index, archive: url, fileSize: file.size)
    }

    private static func parseIndex(_ index: Data, archive: URL, fileSize: UInt64) throws -> [ArchiveMember] {
        var cursor = 0
        var members: [ArchiveMember] = []
        while cursor + 12 <= index.count {
            let name = index.subdata(in: cursor..<cursor + 4)
            let size = try ByteOrder.u64(index, cursor + 4)
            let start = cursor + 12
            guard size < UInt64(index.count), start + Int(size) <= index.count else { break }
            if name == Data("File".utf8) {
                if let member = try? parseFile(index.subdata(in: start..<start + Int(size)), archive: archive, fileSize: fileSize) {
                    members.append(member)
                }
            }
            cursor = start + Int(size)
        }
        return members
    }

    private static func parseFile(_ chunk: Data, archive: URL, fileSize: UInt64) throws -> ArchiveMember? {
        var cursor = 0
        var fileName: String?
        var protected = false
        var segments: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)] = []
        while cursor + 12 <= chunk.count {
            let kind = chunk.subdata(in: cursor..<cursor + 4)
            let size = try ByteOrder.u64(chunk, cursor + 4)
            let start = cursor + 12
            guard size < UInt64(chunk.count), start + Int(size) <= chunk.count else { return nil }
            let payload = chunk.subdata(in: start..<start + Int(size))
            if kind == Data("info".utf8), payload.count >= 22 {
                let flags = try ByteOrder.u32(payload, 0)
                protected = flags & 1 != 0
                let nameUnits = Int(try ByteOrder.u16(payload, 20))
                let nameBytes = nameUnits * 2
                if 22 + nameBytes <= payload.count {
                    let encoded = payload.subdata(in: 22..<22 + nameBytes)
                    fileName = String(data: encoded, encoding: .utf16LittleEndian)?.replacingOccurrences(of: "\\", with: "/")
                }
            } else if kind == Data("segm".utf8) {
                var seg = 0
                while seg + 28 <= payload.count {
                    let flags = try ByteOrder.u32(payload, seg)
                    let offset = try ByteOrder.u64(payload, seg + 4)
                    let original = try ByteOrder.u64(payload, seg + 12)
                    let packed = try ByteOrder.u64(payload, seg + 20)
                    segments.append((flags & 7 != 0, offset, original, packed))
                    seg += 28
                }
            }
            cursor = start + Int(size)
        }
        guard let fileName, !fileName.isEmpty, !segments.isEmpty else { return nil }
        if segments.contains(where: { $0.offset > fileSize || $0.packed > fileSize || $0.offset + $0.packed > fileSize }) {
            return nil
        }
        let packed = segments.reduce(UInt64(0)) { $0 + $1.packed }
        let original = segments.reduce(UInt64(0)) { $0 + $1.original }
        let method: ArchiveMethod
        if protected {
            method = .protected
        } else if segments.allSatisfy({ !$0.compressed }) {
            method = .stored
        } else if segments.allSatisfy({ $0.compressed }) {
            method = .zlib
        } else {
            method = .zlib
        }
        return ArchiveMember(name: fileName, offset: segments[0].offset, packedSize: packed, originalSize: original, method: method, archive: archive)
    }

    static func segmentMap(in url: URL) -> [String: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)]] {
        guard let file = try? FileSlice(url), file.size > 20 else { return [:] }
        guard let header = try? file.read(offset: 0, count: 19), header.prefix(10) == magic else { return [:] }
        guard let indexOffset = try? ByteOrder.u64(header, 11) else { return [:] }
        guard let flagData = try? file.read(offset: indexOffset, count: 1) else { return [:] }
        let index: Data
        if flagData[0] == 0x80 {
            guard let sizes = try? file.read(offset: indexOffset + 1, count: 16),
                  let packed = try? ByteOrder.u64(sizes, 0),
                  let unpacked = try? ByteOrder.u64(sizes, 8),
                  packed < 64 * 1024 * 1024,
                  let payload = try? file.read(offset: indexOffset + 17, count: Int(packed)),
                  let decoded = try? Inflate.zlibBuffer(payload, expected: Int(unpacked)) else { return [:] }
            index = decoded
        } else {
            guard let sizes = try? file.read(offset: indexOffset, count: 8),
                  let unpacked = try? ByteOrder.u64(sizes, 0),
                  unpacked < 256 * 1024 * 1024,
                  let raw = try? file.read(offset: indexOffset + 8, count: Int(unpacked)) else { return [:] }
            index = raw
        }
        var cursor = 0
        var map: [String: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)]] = [:]
        while cursor + 12 <= index.count {
            let name = index.subdata(in: cursor..<cursor + 4)
            guard let size = try? ByteOrder.u64(index, cursor + 4) else { break }
            let start = cursor + 12
            guard start + Int(size) <= index.count else { break }
            if name == Data("File".utf8) {
                let payload = index.subdata(in: start..<start + Int(size))
                if let parsed = try? fileSegments(payload) {
                    map[parsed.name.lowercased()] = parsed.segments
                }
            }
            cursor = start + Int(size)
        }
        return map
    }

    private static func fileSegments(_ chunk: Data) throws -> (name: String, segments: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)])? {
        var cursor = 0
        var fileName: String?
        var segments: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)] = []
        var protected = false
        while cursor + 12 <= chunk.count {
            let kind = chunk.subdata(in: cursor..<cursor + 4)
            let size = try ByteOrder.u64(chunk, cursor + 4)
            let start = cursor + 12
            guard start + Int(size) <= chunk.count else { return nil }
            let payload = chunk.subdata(in: start..<start + Int(size))
            if kind == Data("info".utf8), payload.count >= 22 {
                protected = (try ByteOrder.u32(payload, 0)) & 1 != 0
                let units = Int(try ByteOrder.u16(payload, 20))
                if 22 + units * 2 <= payload.count {
                    fileName = String(data: payload.subdata(in: 22..<22 + units * 2), encoding: .utf16LittleEndian)
                }
            } else if kind == Data("segm".utf8) {
                var seg = 0
                while seg + 28 <= payload.count {
                    segments.append((
                        (try ByteOrder.u32(payload, seg)) & 7 != 0,
                        try ByteOrder.u64(payload, seg + 4),
                        try ByteOrder.u64(payload, seg + 12),
                        try ByteOrder.u64(payload, seg + 20)
                    ))
                    seg += 28
                }
            }
            cursor = start + Int(size)
        }
        guard let fileName, !protected else { return nil }
        return (fileName, segments)
    }
}

enum ArchiveExtractor {
    static func extract(_ member: ArchiveMember, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch member.method {
        case .protected:
            throw EkiError("文件被游戏专用加密保护：\(member.name)")
        case .spb:
            throw EkiError("SPB 图像暂不能解码：\(member.name)")
        case .unsupported(let code):
            throw EkiError("不支持的压缩方式 \(code)：\(member.name)")
        case .stored:
            if member.archive.pathExtension.lowercased() == "xp3" {
                try extractXP3(member, to: destination)
            } else {
                try FileSlice(member.archive).copyRange(offset: member.offset, count: member.packedSize, to: destination)
            }
        case .bzip2:
            try extractBzip(member, to: destination)
        case .zlib, .rawDeflate:
            if member.archive.pathExtension.lowercased() == "xp3" {
                try extractXP3(member, to: destination)
            } else {
                _ = try Inflate.zlibFile(source: member.archive, offset: member.offset, length: member.packedSize, destination: destination)
            }
        }
    }

    private static func extractBzip(_ member: ArchiveMember, to destination: URL) throws {
        let file = try FileSlice(member.archive)
        let prefixCount = min(6, Int(member.packedSize))
        let prefix = try file.read(offset: member.offset, count: prefixCount)
        if prefix.starts(with: Data("BZ".utf8)) {
            _ = try Inflate.bz2File(source: member.archive, offset: member.offset, length: member.packedSize, destination: destination)
            return
        }
        if prefix.count >= 6, prefix[4] == 0x42, prefix[5] == 0x5A {
            _ = try Inflate.bz2File(source: member.archive, offset: member.offset + 4, length: member.packedSize - 4, destination: destination)
            return
        }
        if prefix.count >= 4, prefix[2] == 0x42, prefix[3] == 0x5A {
            _ = try Inflate.bz2File(source: member.archive, offset: member.offset + 2, length: member.packedSize - 2, destination: destination)
            return
        }
        throw EkiError("无法识别的 NBZ 数据：\(member.name)")
    }

    private static func extractXP3(_ member: ArchiveMember, to destination: URL) throws {
        let map = XP3Archive.segmentMap(in: member.archive)
        guard let segments = map[member.name.lowercased()], !segments.isEmpty else {
            throw EkiError("找不到 XP3 分段：\(member.name)")
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let temp = destination.appendingPathExtension("part")
        for segment in segments {
            if segment.compressed {
                _ = try Inflate.zlibFile(source: member.archive, offset: segment.offset, length: segment.packed, destination: temp)
                let data = try Data(contentsOf: temp)
                try output.write(contentsOf: data)
                try? FileManager.default.removeItem(at: temp)
            } else {
                let slice = try FileSlice(member.archive)
                var remaining = segment.packed
                var cursor = segment.offset
                let input = try FileHandle(forReadingFrom: member.archive)
                defer { try? input.close() }
                try input.seek(toOffset: cursor)
                while remaining > 0 {
                    let chunk = min(remaining, 1024 * 1024)
                    let data = try input.read(upToCount: Int(chunk)) ?? Data()
                    if data.isEmpty { throw EkiError("XP3 分段提前结束") }
                    try output.write(contentsOf: data)
                    remaining -= UInt64(data.count)
                    cursor += UInt64(data.count)
                }
                _ = slice
            }
        }
    }
}
