// 封包读写的公共底座：小端整数、按偏移切片读文件、zlib / raw deflate / bzip2 封装。
// 脚本和文件名没有统一编码声明，在 UTF-8、Shift-JIS、GB18030 之间择优，避免日文或汉化文本被解成乱码。
// Paths 去掉 `..` 和绝对路径，防止解压写出游戏目录；PlayTimeFormat 只格式化游玩时长，不参与解包。
import Foundation
import CInflate

public struct EkiError: Error, LocalizedError, CustomStringConvertible, Equatable { // 读封包失败时抛出；message 就是界面和日志里看到的原因
    public let message: String
    public init(_ message: String) { self.message = message } // 用一句人话构造错误，调用点不必再包一层
    public var description: String { message } // 打印时直接出 message，不套类型名
    public var errorDescription: String? { message } // 关键：没有它，系统只会显示「EkiCore.EkiError错误1」，看不到真正原因
}

enum ByteOrder { // SAR/NSA/XP3/ZIP 目录都是小端；集中读，避免各处手写移位时漏掉越界
    static func u16(_ data: Data, _ offset: Int) throws -> UInt16 { // 从 offset 读 2 字节小端无符号整数
        guard offset >= 0, offset + 2 <= data.count else { throw EkiError("封包在读取时提前结束") } // 再读就会落到缓冲区外，说明这一段目录被截断
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8) // 低字节在前：b0 | (b1 << 8)
    }

    static func u32(_ data: Data, _ offset: Int) throws -> UInt32 { // 从 offset 读 4 字节小端无符号整数
        guard offset >= 0, offset + 4 <= data.count else { throw EkiError("封包在读取时提前结束") } // 4 字节跨出已读范围就拒绝，避免拼出半截字段
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24) // 第 i 字节左移 8*i，得到小端 u32
    }

    static func u64(_ data: Data, _ offset: Int) throws -> UInt64 { // 从 offset 读 8 字节小端无符号整数；zip64 和 XP3 偏移用这个
        guard offset >= 0, offset + 8 <= data.count else { throw EkiError("封包在读取时提前结束") } // 8 字节不齐就不是完整的 64 位偏移或长度
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[offset + i]) << (8 * i) // 同样低字节在前，逐字节拼，避免一次强转读错端序
        }
        return value
    }
}

struct FileSlice { // 不把整个封包读进内存：记下 URL 和长度，按偏移只读需要的一段
    let url: URL
    let size: UInt64

    init(_ url: URL) throws { // 打开前先取文件大小，后面每次 read 都用它挡越界
        self.url = url
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        self.size = UInt64(values.fileSize ?? 0) // 取不到大小就当成 0，后续读取会立刻失败，而不是从未知长度里读
    }

    func read(offset: UInt64, count: Int) throws -> Data { // 从封包绝对偏移读恰好 count 字节；短读视为封包被截断
        guard count >= 0 else { throw EkiError("读取长度无效") } // 负长度转成 UInt64 会回绕成巨大值，必须先拒绝
        if count == 0 { return Data() } // 空读不打开文件，避免无意义的 seek
        guard offset <= size, offset + UInt64(count) <= size else {
            throw EkiError("封包在读取时提前结束") // 偏移加长度越过文件尾，目录里的位置是假的
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset) // 定位到成员数据或目录的绝对偏移，而不是从文件头顺序读
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw EkiError("封包在读取时提前结束") } // 实际读到的比声明短，文件在该偏移处被截断
        return data
    }

    func copyRange(offset: UInt64, count: UInt64, to destination: URL) throws { // 未压缩成员按块拷出，避免把整张大图一次读进内存
        guard offset <= size, offset + count <= size else { throw EkiError("封包范围超出文件") } // 拷贝前再验范围，防止按坏目录写出文件尾后面的字节
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: url)
        let output = try FileHandle(forWritingTo: destination)
        defer {
            try? input.close()
            try? output.close()
        }
        try input.seek(toOffset: offset) // 从该成员的数据起点开始，不是从封包头
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, 1024 * 1024) // 每次最多 1 MiB，控制内存峰值
            let data = try input.read(upToCount: Int(chunk)) ?? Data()
            if data.isEmpty { throw EkiError("复制封包数据时提前结束") } // 还没拷完就读到 EOF，封包比目录声称的短
            try output.write(contentsOf: data)
            remaining -= UInt64(data.count) // 按实际读到的字节扣减，短读时不会死循环
        }
    }
}

enum Inflate { // 把 CInflate 的 zlib / raw deflate / bzip2 包成抛 EkiError 的 Swift API
    static func compressZlib(_ data: Data) throws -> Data { // 压成带 zlib 头的数据；小块回写或测试用
        try compress(data, raw: false) // raw=false：windowBits=+15，输出带 CMF/FLG 头
    }

    static func compressRaw(_ data: Data) throws -> Data { // 压成无头 raw deflate，对应 zip 方法 8
        try compress(data, raw: true) // raw=true：windowBits=-15，不写 zlib 头
    }

    static func zlibBuffer(_ data: Data, expected: Int) throws -> Data { // 把一小段 zlib 解进内存；XP3 索引必须先这样解开才能解析
        let cap = max(expected, data.count * 4, 64) // 输出缓冲至少按声明的解压长度，防止结果写越界
        var output = Data(count: cap)
        var produced: size_t = 0
        let code: Int32 = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                eki_inflate_zlib_buf( // windowBits=+15：要求 zlib 头，不是 zip 那种裸 deflate
                    src.bindMemory(to: UInt8.self).baseAddress,
                    data.count,
                    dst.bindMemory(to: UInt8.self).baseAddress,
                    cap,
                    &produced
                )
            }
        }
        guard code == 0 else { throw EkiError("zlib 解压失败") } // C 侧非 0 表示没走到流结束，或输出缓冲不够
        return output.prefix(produced) // 只保留实际解出的字节，丢掉缓冲尾部没写到的区
    }

    static func rawFile(source: URL, offset: UInt64, length: UInt64, destination: URL) throws -> UInt64 { // 从封包偏移解 raw deflate（zip 方法 8）直接写到目标文件
        try inflateFile(source: source, offset: offset, length: length, destination: destination, raw: true) // 负 windowBits：不读 zlib 头，否则 zip 数据会被当成损坏
    }

    static func zlibFile(source: URL, offset: UInt64, length: UInt64, destination: URL) throws -> UInt64 { // 从封包偏移解带 zlib 头的数据，XP3 分段走这里
        try inflateFile(source: source, offset: offset, length: length, destination: destination, raw: false)
    }

    static func bz2File(source: URL, offset: UInt64, length: UInt64, destination: URL) throws -> UInt64 { // 从封包偏移解 bzip2；NSA 压缩方式 2 / NBZ 用这个
        var produced: UInt64 = 0
        let code: Int32 = source.path.withCString { src in
            destination.path.withCString { dst in
                eki_bz2_path(src, offset, length, dst, &produced) // 只解 length 字节，不会把后面的下一个成员吃进去
            }
        }
        guard code == 0 else { throw EkiError("bzip2 解压失败") } // 魔数不对或流没结束时 C 侧返回负值
        return produced // 解出的字节数，调用方用来确认没有写出空文件
    }

    private static func compress(_ data: Data, raw: Bool) throws -> Data { // 按 raw 选择有没有 zlib 头；输出缓冲按最坏膨胀预留
        let cap = max(data.count + 64 + data.count / 5, 64) // deflate 最坏大约膨胀 0.1% 加常数，这里留 1/5 余量
        var output = Data(count: cap)
        var produced: size_t = 0
        let code: Int32 = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                let destination = dst.bindMemory(to: UInt8.self).baseAddress
                let source = src.bindMemory(to: UInt8.self).baseAddress
                if raw {
                    return eki_deflate_raw_buf(source, data.count, destination, cap, &produced) // windowBits=-15，无 zlib 头
                }
                return eki_deflate_zlib_buf(source, data.count, destination, cap, &produced) // windowBits=+15，带 zlib 头
            }
        }
        guard code == 0 else { throw EkiError("压缩失败") } // 缓冲不够或 deflate 没到 STREAM_END
        return output.prefix(produced) // 丢掉未写入的缓冲尾
    }

    private static func inflateFile(source: URL, offset: UInt64, length: UInt64, destination: URL, raw: Bool) throws -> UInt64 { // 按偏移解一段到文件；length 限制输入，避免跨进下一个成员
        var produced: UInt64 = 0
        let code: Int32 = source.path.withCString { src in
            destination.path.withCString { dst in
                if raw {
                    return eki_inflate_raw_path(src, offset, length, dst, &produced) // zip 方法 8：裸 deflate
                }
                return eki_inflate_zlib_path(src, offset, length, dst, &produced) // XP3 等：带 zlib 头
            }
        }
        guard code == 0 else { throw EkiError(raw ? "deflate 解压失败" : "zlib 解压失败") } // 头类型和数据对不上时走这里
        return produced
    }
}

public enum TextCodec { // 脚本和 zip 文件名常常不声明编码，按内容在 UTF-8 / Shift-JIS / GB18030 里选最像正文的一种
    public static func decode(_ data: Data) -> String { // 解脚本正文：先信干净的 UTF-8，否则比较假名和汉字得分
        if data.isEmpty { return "" }
        if let utf = String(data: data, encoding: .utf8), !utf.contains("\u{FFFD}") { // 含替换字符说明不是干净 UTF-8，不能直接信
            let han = count(utf, in: 0x4E00...0x9FFF) // 汉字区，中日脚本都会命中
            let kana = count(utf, in: 0x3040...0x30FF) // 平假名 + 片假名，用来确认这是日文而不是误读的 GBK
            // Valid UTF-8 that already contains CJK, or that is mostly ASCII, is trusted.
            if han + kana > 0 || utf.utf8.count == data.count { // 有 CJK，或每个字节都是单字节（纯 ASCII 的 UTF-8）
                let ascii = utf.unicodeScalars.filter { $0.value < 128 }.count
                if han + kana > 0 || ascii * 10 >= utf.unicodeScalars.count * 8 { // ASCII 占 80% 以上才信，避免把 Shift-JIS 误当成合法 UTF-8
                    return utf
                }
            }
        }
        let sjis = decode(data, encoding: .shiftJIS) // 日本 Galgame 脚本最常见的编码
        let gbk = decode(data, encoding: .GB_18030_2000) // 汉化补丁常用 GB18030，比 GBK 多覆盖生僻字
        return better(sjis, gbk) ?? sjis ?? gbk ?? String(decoding: data, as: UTF8.self) // 两种都失败时按 UTF-8 替换输出，至少不崩
    }

    public static func decodeFilename(_ data: Data, utf8Flag: Bool) -> String { // zip 文件名：通用位 11 置位就按 UTF-8，否则再猜测
        if utf8Flag, let utf = String(data: data, encoding: .utf8) { return utf } // 规范要求该标志置位时文件名是 UTF-8
        if let utf = String(data: data, encoding: .utf8), !utf.contains("\u{FFFD}") { return utf } // 没标志但能无损解成 UTF-8 也采用，避免中文名变乱码
        return decode(data) // 退回 Shift-JIS / GB18030 比较
    }

    private static func decode(_ data: Data, encoding: CFStringEncodings) -> String? { // 用 CoreFoundation 编码解；解不开返回 nil，而不是塞替换字符
        let cf = CFStringEncoding(UInt32(encoding.rawValue))
        let ns = CFStringConvertEncodingToNSStringEncoding(cf) // CF 编码号和 NSStringEncoding 不是同一套数字
        return String(data: data, encoding: String.Encoding(rawValue: ns))
    }

    private static func better(_ sjis: String?, _ gbk: String?) -> String? { // 假名多判为 Shift-JIS；平局留 GB18030，汉化包更常走这条
        guard sjis != nil || gbk != nil else { return nil }
        func score(_ text: String?) -> Int { // 局部打分：假名权重大，因为汉字两种编码都会解出
            guard let text else { return Int.min } // 这一侧解失败，直接出局
            var value = 0
            value += count(text, in: 0x3040...0x30FF) * 4 // 假名几乎只在 Shift-JIS 正确时出现
            value += count(text, in: 0x4E00...0x9FFF) // 汉字加分，但不压过假名
            if text.contains("caption") || text.contains("[bg") || text.contains("*start") { value += 20 } // 命中 ONS/KAG 脚本关键字，说明这条解码更像正文
            if text.contains("\u{FFFD}") { value -= 50 } // 替换字符说明这套编码解坏了
            return value
        }
        let left = score(sjis)
        let right = score(gbk)
        if left == right { return gbk ?? sjis } // 分不出时优先 GB18030
        return left > right ? sjis : gbk
    }

    private static func count(_ text: String, in range: ClosedRange<UInt32>) -> Int { // 统计落在码位区间里的标量个数，供编码打分
        text.unicodeScalars.reduce(0) { $0 + (range.contains($1.value) ? 1 : 0) }
    }
}

enum Paths { // 解压路径清洗：封包里的名字不能把文件写到目标目录外面
    static func sanitized(_ name: String) -> String { // 反斜杠改斜杠，丢掉 `.`、`..` 和空段，得到相对路径
        let trimmed = name.replacingOccurrences(of: "\\", with: "/") // Windows 封包用反斜杠，URL 拼接只认斜杠
        let parts = trimmed.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." && !$0.isEmpty } // 去掉 `..`，防止路径穿越
        return parts.joined(separator: "/")
    }

    static func rejected(_ name: String) -> Bool { // 绝对路径或以 `..` 跳出目录的名字直接拒绝，不尝试修好再写
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") { return true } // 绝对路径会写到目标目录之外
        return normalized.split(separator: "/").contains("..") // 任一路径段是 `..` 就是穿越
    }
}

public enum PlayTimeFormat { // 把游玩秒数格式化成中文；和封包无关，只是和启动器 UI 共用这一文件
    public static func string(seconds: TimeInterval) -> String { // 详情页用的完整说法：尚未游玩 / N 秒 / N 分钟 / N 小时 N 分
        let total = max(0, Int(seconds.rounded(.down))) // 负时长和小数秒都收成非负整数，避免显示 -1 秒
        if total <= 0 { return "尚未游玩" }
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分钟" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if minutes == 0 { return "\(hours) 小时" }
        return "\(hours) 小时 \(minutes) 分"
    }

    public static func compact(seconds: TimeInterval) -> String { // 列表用的短说法；0 秒显示空串，避免每个未玩条目都写 0
        let total = max(0, Int(seconds.rounded(.down))) // 同样先收成非负整数
        if total < 60 { return total == 0 ? "" : "\(total)秒" }
        if total < 3600 { return "\(total / 60)分" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if minutes == 0 { return "\(hours)小时" }
        return "\(hours).\(minutes * 10 / 60)小时" // 分钟折成一位小数小时，不是精确到分
    }
}

extension String { // 脚本参数常带引号或 `:标签;` 前缀，查找文件前先剥掉
    func trimmingQuotes() -> String { // 去掉首尾空白、成对引号，以及开头的 `:标签;`
        var text = trimmingCharacters(in: .whitespaces)
        if text.count >= 2 {
            let pairs: [(Character, Character)] = [("\"", "\""), ("'", "'")]
            for (open, close) in pairs where text.first == open && text.last == close {
                text = String(text.dropFirst().dropLast()) // 只剥一层成对引号，避免把名字中间的引号吃掉
                break
            }
        }
        if let range = text.range(of: #"^:[^;]+;"#, options: .regularExpression) { // KAG 属性形如 `:name;`，不是文件名的一部分
            text.removeSubrange(range)
        }
        return text
    }
}
