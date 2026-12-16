import Foundation
import CInflate

public struct EkiError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

enum ByteOrder {
    static func u16(_ data: Data, _ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { throw EkiError("封包在读取时提前结束") }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    static func u32(_ data: Data, _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { throw EkiError("封包在读取时提前结束") }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    static func u64(_ data: Data, _ offset: Int) throws -> UInt64 {
        guard offset >= 0, offset + 8 <= data.count else { throw EkiError("封包在读取时提前结束") }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[offset + i]) << (8 * i)
        }
        return value
    }
}

struct FileSlice {
    let url: URL
    let size: UInt64

    init(_ url: URL) throws {
        self.url = url
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        self.size = UInt64(values.fileSize ?? 0)
    }

    func read(offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else { throw EkiError("读取长度无效") }
        if count == 0 { return Data() }
        guard offset <= size, offset + UInt64(count) <= size else {
            throw EkiError("封包在读取时提前结束")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw EkiError("封包在读取时提前结束") }
        return data
    }

    func copyRange(offset: UInt64, count: UInt64, to destination: URL) throws {
        guard offset <= size, offset + count <= size else { throw EkiError("封包范围超出文件") }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: url)
        let output = try FileHandle(forWritingTo: destination)
        defer {
            try? input.close()
            try? output.close()
        }
        try input.seek(toOffset: offset)
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, 1024 * 1024)
            let data = try input.read(upToCount: Int(chunk)) ?? Data()
            if data.isEmpty { throw EkiError("复制封包数据时提前结束") }
            try output.write(contentsOf: data)
            remaining -= UInt64(data.count)
        }
    }
}

enum Inflate {
    static func compressZlib(_ data: Data) throws -> Data {
        try compress(data, raw: false)
    }

    static func compressRaw(_ data: Data) throws -> Data {
        try compress(data, raw: true)
    }

    static func zlibBuffer(_ data: Data, expected: Int) throws -> Data {
        let cap = max(expected, data.count * 4, 64)
        var output = Data(count: cap)
        var produced: size_t = 0
        let code: Int32 = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                eki_inflate_zlib_buf(
                    src.bindMemory(to: UInt8.self).baseAddress,
                    data.count,
                    dst.bindMemory(to: UInt8.self).baseAddress,
                    cap,
                    &produced
                )
            }
        }
        guard code == 0 else { throw EkiError("zlib 解压失败") }
        return output.prefix(produced)
    }

    static func rawFile(source: URL, offset: UInt64, length: UInt64, destination: URL) throws -> UInt64 {
        try inflateFile(source: source, offset: offset, length: length, destination: destination, raw: true)
    }

    static func zlibFile(source: URL, offset: UInt64, length: UInt64, destination: URL) throws -> UInt64 {
        try inflateFile(source: source, offset: offset, length: length, destination: destination, raw: false)
    }

    static func bz2File(source: URL, offset: UInt64, length: UInt64, destination: URL) throws -> UInt64 {
        var produced: UInt64 = 0
        let code: Int32 = source.path.withCString { src in
            destination.path.withCString { dst in
                eki_bz2_path(src, offset, length, dst, &produced)
            }
        }
        guard code == 0 else { throw EkiError("bzip2 解压失败") }
        return produced
    }

    private static func compress(_ data: Data, raw: Bool) throws -> Data {
        let cap = max(data.count + 64 + data.count / 5, 64)
        var output = Data(count: cap)
        var produced: size_t = 0
        let code: Int32 = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                let destination = dst.bindMemory(to: UInt8.self).baseAddress
                let source = src.bindMemory(to: UInt8.self).baseAddress
                if raw {
                    return eki_deflate_raw_buf(source, data.count, destination, cap, &produced)
                }
                return eki_deflate_zlib_buf(source, data.count, destination, cap, &produced)
            }
        }
        guard code == 0 else { throw EkiError("压缩失败") }
        return output.prefix(produced)
    }

    private static func inflateFile(source: URL, offset: UInt64, length: UInt64, destination: URL, raw: Bool) throws -> UInt64 {
        var produced: UInt64 = 0
        let code: Int32 = source.path.withCString { src in
            destination.path.withCString { dst in
                if raw {
                    return eki_inflate_raw_path(src, offset, length, dst, &produced)
                }
                return eki_inflate_zlib_path(src, offset, length, dst, &produced)
            }
        }
        guard code == 0 else { throw EkiError(raw ? "deflate 解压失败" : "zlib 解压失败") }
        return produced
    }
}

public enum TextCodec {
    public static func decode(_ data: Data) -> String {
        if data.isEmpty { return "" }
        if let utf = String(data: data, encoding: .utf8), !utf.contains("\u{FFFD}") {
            let han = count(utf, in: 0x4E00...0x9FFF)
            let kana = count(utf, in: 0x3040...0x30FF)
            // Valid UTF-8 that already contains CJK, or that is mostly ASCII, is trusted.
            if han + kana > 0 || utf.utf8.count == data.count {
                let ascii = utf.unicodeScalars.filter { $0.value < 128 }.count
                if han + kana > 0 || ascii * 10 >= utf.unicodeScalars.count * 8 {
                    return utf
                }
            }
        }
        let sjis = decode(data, encoding: .shiftJIS)
        let gbk = decode(data, encoding: .GB_18030_2000)
        return better(sjis, gbk) ?? sjis ?? gbk ?? String(decoding: data, as: UTF8.self)
    }

    public static func decodeFilename(_ data: Data, utf8Flag: Bool) -> String {
        if utf8Flag, let utf = String(data: data, encoding: .utf8) { return utf }
        if let utf = String(data: data, encoding: .utf8), !utf.contains("\u{FFFD}") { return utf }
        return decode(data)
    }

    private static func decode(_ data: Data, encoding: CFStringEncodings) -> String? {
        let cf = CFStringEncoding(UInt32(encoding.rawValue))
        let ns = CFStringConvertEncodingToNSStringEncoding(cf)
        return String(data: data, encoding: String.Encoding(rawValue: ns))
    }

    private static func better(_ sjis: String?, _ gbk: String?) -> String? {
        guard sjis != nil || gbk != nil else { return nil }
        func score(_ text: String?) -> Int {
            guard let text else { return Int.min }
            var value = 0
            value += count(text, in: 0x3040...0x30FF) * 4
            value += count(text, in: 0x4E00...0x9FFF)
            if text.contains("caption") || text.contains("[bg") || text.contains("*start") { value += 20 }
            if text.contains("\u{FFFD}") { value -= 50 }
            return value
        }
        let left = score(sjis)
        let right = score(gbk)
        if left == right { return gbk ?? sjis }
        return left > right ? sjis : gbk
    }

    private static func count(_ text: String, in range: ClosedRange<UInt32>) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (range.contains($1.value) ? 1 : 0) }
    }
}

enum Paths {
    static func sanitized(_ name: String) -> String {
        let trimmed = name.replacingOccurrences(of: "\\", with: "/")
        let parts = trimmed.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." && !$0.isEmpty }
        return parts.joined(separator: "/")
    }

    static func rejected(_ name: String) -> Bool {
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") { return true }
        return normalized.split(separator: "/").contains("..")
    }
}

public enum PlayTimeFormat {
    public static func string(seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total <= 0 { return "尚未游玩" }
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分钟" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if minutes == 0 { return "\(hours) 小时" }
        return "\(hours) 小时 \(minutes) 分"
    }

    public static func compact(seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 { return total == 0 ? "" : "\(total)秒" }
        if total < 3600 { return "\(total / 60)分" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if minutes == 0 { return "\(hours)小时" }
        return "\(hours).\(minutes * 10 / 60)小时"
    }
}

extension String {
    func trimmingQuotes() -> String {
        var text = trimmingCharacters(in: .whitespaces)
        if text.count >= 2 {
            let pairs: [(Character, Character)] = [("\"", "\""), ("'", "'")]
            for (open, close) in pairs where text.first == open && text.last == close {
                text = String(text.dropFirst().dropLast())
                break
            }
        }
        if let range = text.range(of: #"^:[^;]+;"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text
    }
}
