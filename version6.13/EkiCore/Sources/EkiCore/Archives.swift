// 读三种 Galgame 封包的目录：NScripter 的 SAR/NSA/NS2，以及吉里吉里的 XP3。
// XP3 的文件表经常整段 zlib 压缩，不先解压索引就看不到 File/info/segm，也就不知道数据在哪。
// 这里只建目录；真正写出文件在 ArchiveExtractor。加密和 SPB 会明确拒绝，而不是解出垃圾。
import Foundation

enum ArchiveMethod: Equatable { // 成员怎么从封包里还原；提取时按这个分支，而不是再猜一遍魔数
    case stored // 原样存放，按偏移拷贝即可
    case zlib // 带 zlib 头的 deflate，XP3 分段常用
    case rawDeflate // 无头 deflate；当前提取路径未单独走它
    case bzip2 // NSA 压缩方式 2，数据前可能有 NBZ 头
    case spb // NSA 压缩方式 1，NScripter 专用图像，这里不解
    case protected // XP3 info 标志 bit 0：游戏专用加密，没有密钥不能解
    case unsupported(Int) // 目录里出现了不认识的压缩编号，保留原值方便报错
}

struct ArchiveMember: Equatable { // 目录里的一个文件：名字、偏移、压缩前后大小、算法、所属封包
    var name: String
    var offset: UInt64 // 第一段数据的绝对偏移；XP3 多段时其余段在提取时再查
    var packedSize: UInt64 // 封包里占的字节数（压缩后，或多段之和）
    var originalSize: UInt64 // 解压后的字节数；存储型时与 packedSize 相同
    var method: ArchiveMethod
    var archive: URL // 成员所在的封包，提取时再打开，不把数据缓存在结构里
}

enum SarNsaArchive { // NScripter 封包：SAR 无压缩字节，NSA 每条多一个压缩方式和原始长度，NS2 是另一套带引号的目录
    static func members(in url: URL) -> [ArchiveMember] { // 按扩展名决定先试哪种目录；解析失败返回空，不把坏包抛到索引层
        let ext = url.pathExtension.lowercased()
        if ext == "ns2" { return (try? ns2Members(in: url)) ?? [] } // NS2 头不是 SAR 的 6 字节，不能走下面的 read
        let preferNSA = ext == "nsa" || ext == "___" // `___` 是部分汉化包用来伪装的 NSA 扩展名
        if preferNSA, let members = try? read(url, kind: .nsa), !members.isEmpty { return members } // .nsa 先按 NSA 读，避免 SAR 误吞多出来的压缩字节
        if let members = try? read(url, kind: .sar), !members.isEmpty { return members } // 无扩展名或 SAR 优先；NSA 读失败时也退回 SAR
        if !preferNSA, let members = try? read(url, kind: .nsa), !members.isEmpty { return members } // 扩展名不像 NSA 但 SAR 为空，再试一次 NSA
        return []
    }

    private enum Kind { case sar, nsa } // 两种目录只差 NSA 每条多 1 字节压缩方式和 4 字节原始长度

    private static func read(_ url: URL, kind: Kind) throws -> [ArchiveMember] { // 读 SAR/NSA：前 6 字节是条目数和数据区起点，文件体从 base 开始
        let file = try FileSlice(url)
        guard file.size >= 6 else { return [] } // 连 2+4 字节头都不够，不是这种封包
        let prefix = try file.read(offset: 0, count: 6) // 偏移 0：u16 条目数；偏移 2：u32 数据区起点
        let count = Int(try ByteOrder.u16(prefix, 0)) // 小端条目数
        let base = UInt64(try ByteOrder.u32(prefix, 2)) // 目录区结束、第一条文件数据开始的绝对偏移
        guard count > 0, count < 200_000, base >= 6, base <= file.size, base <= 48 * 1024 * 1024 else { return [] } // 条目或目录大得离谱就当不是 SAR，避免把任意文件读成目录
        let head = try file.read(offset: 0, count: Int(base)) // 目录全在 [0, base)，一次读入再逐条切
        var cursor = 6 // 跳过已经读过的 6 字节头
        var members: [ArchiveMember] = []
        members.reserveCapacity(min(count, 4096))
        for _ in 0..<count {
            guard let nameEnd = head[cursor...].firstIndex(of: 0) else { return [] } // 文件名以 0 结尾；找不到说明目录被截断，整包作废
            let nameData = head.subdata(in: cursor..<nameEnd)
            guard let name = String(data: nameData, encoding: .ascii) ?? String(data: nameData, encoding: .utf8), !name.isEmpty, name.count < 512 else {
                return [] // 名字必须是短 ASCII/UTF-8，否则这不是 SAR 目录
            }
            if name.contains("\u{0}") { return [] } // 名字里再出现 NUL 说明切分错了
            cursor = nameEnd + 1 // 跳过结尾的 0
            var compression = 0
            if kind == .nsa {
                guard cursor < head.count else { return [] }
                compression = Int(head[cursor]) // NSA：名字后 1 字节，0 存储 / 1 SPB / 2 bzip2
                cursor += 1
            }
            guard cursor + (kind == .nsa ? 12 : 8) <= head.count else { return [] } // SAR 还要 8 字节（相对偏移+长度），NSA 再加 4 字节原始长度
            let relative = UInt64(try ByteOrder.u32(head, cursor)) // 相对 base 的偏移，不是文件绝对偏移
            cursor += 4
            let length = UInt64(try ByteOrder.u32(head, cursor)) // 封包里这段数据的字节数
            cursor += 4
            var original = length
            if kind == .nsa {
                original = UInt64(try ByteOrder.u32(head, cursor)) // NSA 额外的解压后长度；存储型时通常等于 length
                cursor += 4
            }
            let offset = base &+ relative // 数据绝对偏移 = 目录结束位置 + 相对偏移；用回绕加法，下面再检查是否越过文件
            if offset > file.size || length > file.size || offset + length > file.size { return [] } // 任一范围越界就整包放弃，避免解出相邻文件的尾巴
            let method: ArchiveMethod
            switch compression {
            case 0: method = .stored
            case 1: method = .spb // SPB 不是通用压缩，提取时会拒绝
            case 2: method = .bzip2
            default: method = .unsupported(compression) // 未知编号保留，不假装能解
            }
            members.append(ArchiveMember(name: name.replacingOccurrences(of: "\\", with: "/"), offset: offset, packedSize: length, originalSize: original, method: method, archive: url)) // 反斜杠统一成 URL 能拼接的斜杠
        }
        return members
    }

    private static func ns2Members(in url: URL) throws -> [ArchiveMember] { // NS2：偏移 0 的大端 u32 是数据区起点；目录是 `"名字"` 加大端长度，数据按顺序紧挨存放
        let file = try FileSlice(url)
        guard file.size > 8 else { return [] }
        let base = UInt64(try ByteOrder.u32(try file.read(offset: 0, count: 4), 0).byteSwapped) // NS2 用大端，和 SAR 的小端相反；byteSwapped 把按小端读到的值转回数值
        guard base <= file.size else { return [] } // 数据起点超出文件，头是坏的
        var cursor: UInt64 = 4 // 头占 4 字节，目录从这里到 base
        var descriptors: [(String, UInt64)] = []
        while cursor < base {
            let mark = try file.read(offset: cursor, count: 1)
            if mark.first != 0x22 { break } // 0x22 是 `"`；不是引号就说明目录结束，后面是填充或数据
            cursor += 1
            var nameBytes = Data()
            while cursor < base {
                let byte = try file.read(offset: cursor, count: 1)
                cursor += 1
                if byte.first == 0x22 { break } // 结束引号，名字不含这一字节
                nameBytes.append(byte)
            }
            let length = UInt64(try ByteOrder.u32(try file.read(offset: cursor, count: 4), 0).byteSwapped) // 名字后 4 字节大端长度
            cursor += 4
            let name = String(data: nameBytes, encoding: .ascii) ?? TextCodec.decode(nameBytes) // 先 ASCII，失败再走编码猜测
            if !name.isEmpty { descriptors.append((name, length)) }
            if descriptors.count > 200_000 { return [] } // 防止坏引号把整个文件扫成海量条目
        }
        var dataCursor = base // 文件数据从 base 起按目录顺序紧挨存放，NS2 没有单独的偏移字段
        return descriptors.compactMap { name, length in
            let member = ArchiveMember(name: name, offset: dataCursor, packedSize: length, originalSize: length, method: .stored, archive: url) // NS2 成员不压缩
            dataCursor += length
            return dataCursor <= file.size ? member : nil // 声明长度越过文件尾的条目丢掉，避免读到封包外面
        }
    }
}

enum XP3Archive { // 吉里吉里 XP3：文件头只有魔数和索引偏移；索引本身经常是 zlib 压缩的
    private static let magic = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67]) // 固定 10 字节：XP3、CR LF、空格、LF、0x1A，再加 8B 67；0x8B 在这里不是 gzip 头

    static func members(in url: URL) -> [ArchiveMember] { // 索引读失败时返回空，让资源索引跳过这个文件
        (try? read(url)) ?? []
    }

    static func read(_ url: URL) throws -> [ArchiveMember] { // 读 XP3 成员表。必须先拿到并在需要时解压索引，File 块里才有偏移
        let file = try FileSlice(url)
        guard file.size > 20 else { return [] }
        let header = try file.read(offset: 0, count: 19) // 10 字节魔数 + 1 字节附加标志 + 8 字节索引偏移
        guard header.prefix(10) == magic else { return [] } // 魔数不对就不是 XP3，不要继续解后面的字节
        let indexOffset = try ByteOrder.u64(header, 11) // 偏移 11：索引区绝对位置。它不在文件头后面，通常在文件尾
        guard indexOffset + 1 < file.size else { return [] } // 至少还要能读 1 字节压缩标志
        let flag = try file.read(offset: indexOffset, count: 1)[0] // 索引第一个字节：0x80 表示后面是压缩索引
        let index: Data
        if flag == 0x80 { // 压缩索引：不先 zlib 解开，后面的 "File" 只是压缩字节，解析不到文件名和偏移
            let sizes = try file.read(offset: indexOffset + 1, count: 16) // +1 起 8 字节压缩长度、8 字节解压长度
            let packed = try ByteOrder.u64(sizes, 0)
            let unpacked = try ByteOrder.u64(sizes, 8)
            guard packed < 64 * 1024 * 1024, unpacked < 256 * 1024 * 1024 else { return [] } // 索引不该到几十 MB；超限多半是偏移读错，拒绝分配
            let payload = try file.read(offset: indexOffset + 17, count: Int(packed)) // 压缩数据从标志和两个长度之后开始
            index = try Inflate.zlibBuffer(payload, expected: Int(unpacked)) // 先解压索引到内存，才能按 File/info/segm 解析
        } else { // 未压缩索引：第一个 u64 就是索引字节数，没有 0x80 标志
            let sizes = try file.read(offset: indexOffset, count: 8)
            let unpacked = try ByteOrder.u64(sizes, 0)
            guard unpacked > 0, unpacked < 256 * 1024 * 1024, indexOffset + 8 + unpacked <= file.size else { return [] } // 长度越界说明这不是未压缩索引
            index = try file.read(offset: indexOffset + 8, count: Int(unpacked))
        }
        return try parseIndex(index, archive: url, fileSize: file.size) // 索引里只有元数据，文件正文仍留在封包里按需解
    }

    private static func parseIndex(_ index: Data, archive: URL, fileSize: UInt64) throws -> [ArchiveMember] { // 索引是若干块：4 字节四字符名 + 8 字节长度 + 负载；只收集 File 块
        var cursor = 0
        var members: [ArchiveMember] = []
        while cursor + 12 <= index.count { // 每块头 12 字节，短于这个就不再读
            let name = index.subdata(in: cursor..<cursor + 4) // 块名，例如 "File"；不是文件名
            let size = try ByteOrder.u64(index, cursor + 4) // 负载长度，不含这 12 字节头
            let start = cursor + 12
            guard size < UInt64(index.count), start + Int(size) <= index.count else { break } // 块长度越过索引缓冲，后面的块也不能信
            if name == Data("File".utf8) { // 一个 File 块描述封包里的一个文件
                if let member = try? parseFile(index.subdata(in: start..<start + Int(size)), archive: archive, fileSize: fileSize) {
                    members.append(member)
                }
            }
            cursor = start + Int(size) // 无论是不是 File，都按声明长度跳到下一块
        }
        return members
    }

    private static func parseFile(_ chunk: Data, archive: URL, fileSize: UInt64) throws -> ArchiveMember? { // File 块内部又是 info/segm 等子块；文件名在 info，数据位置在 segm
        var cursor = 0
        var fileName: String?
        var protected = false
        var segments: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)] = []
        while cursor + 12 <= chunk.count {
            let kind = chunk.subdata(in: cursor..<cursor + 4) // 子块名："info" 或 "segm"
            let size = try ByteOrder.u64(chunk, cursor + 4)
            let start = cursor + 12
            guard size < UInt64(chunk.count), start + Int(size) <= chunk.count else { return nil } // 子块被截断则整条文件作废
            let payload = chunk.subdata(in: start..<start + Int(size))
            if kind == Data("info".utf8), payload.count >= 22 { // info 至少要有标志和文件名长度，固定头到偏移 22
                let flags = try ByteOrder.u32(payload, 0) // info+0：标志；bit 0 表示加密
                protected = flags & 1 != 0 // 置位就没有通用解法，后面标成 protected
                let nameUnits = Int(try ByteOrder.u16(payload, 20)) // info+20：UTF-16 码元个数，不是字节数
                let nameBytes = nameUnits * 2
                if 22 + nameBytes <= payload.count {
                    let encoded = payload.subdata(in: 22..<22 + nameBytes) // 文件名紧跟在 22 字节固定头后，小端 UTF-16
                    fileName = String(data: encoded, encoding: .utf16LittleEndian)?.replacingOccurrences(of: "\\", with: "/")
                }
            } else if kind == Data("segm".utf8) { // 一个文件可被切成多段，每段 28 字节
                var seg = 0
                while seg + 28 <= payload.count {
                    let flags = try ByteOrder.u32(payload, seg) // 段标志；低 3 位非 0 表示这段是压缩的
                    let offset = try ByteOrder.u64(payload, seg + 4) // 这段在封包文件中的绝对偏移
                    let original = try ByteOrder.u64(payload, seg + 12) // 解压后长度
                    let packed = try ByteOrder.u64(payload, seg + 20) // 封包里占用的长度
                    segments.append((flags & 7 != 0, offset, original, packed)) // 低 3 位任一置位就当 zlib 压缩
                    seg += 28
                }
            }
            cursor = start + Int(size)
        }
        guard let fileName, !fileName.isEmpty, !segments.isEmpty else { return nil } // 没有名字或没有数据段的 File 块不能提取
        if segments.contains(where: { $0.offset > fileSize || $0.packed > fileSize || $0.offset + $0.packed > fileSize }) {
            return nil // 任一段越过封包末尾就丢弃，防止按坏索引读到文件外
        }
        let packed = segments.reduce(UInt64(0)) { $0 + $1.packed } // 目录里记各段压缩长度之和，供界面显示
        let original = segments.reduce(UInt64(0)) { $0 + $1.original }
        let method: ArchiveMethod
        if protected {
            method = .protected
        } else if segments.allSatisfy({ !$0.compressed }) {
            method = .stored // 每段都未压缩，提取时仍要按段拼接
        } else if segments.allSatisfy({ $0.compressed }) {
            method = .zlib
        } else {
            method = .zlib // 混有压缩段时仍标 zlib；提取按段各自判断，不能整段当存储拷贝
        }
        return ArchiveMember(name: fileName, offset: segments[0].offset, packedSize: packed, originalSize: original, method: method, archive: archive) // 只存第一段偏移；多段详情在提取时用 segmentMap 再读
    }

    static func segmentMap(in url: URL) -> [String: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)]] { // 再解析一遍索引，按小写文件名给出全部分段；提取时要按段解
        guard let file = try? FileSlice(url), file.size > 20 else { return [:] }
        guard let header = try? file.read(offset: 0, count: 19), header.prefix(10) == magic else { return [:] } // 同样先对 10 字节魔数，避免把别的包当 XP3
        guard let indexOffset = try? ByteOrder.u64(header, 11) else { return [:] } // 头偏移 11：索引绝对位置
        guard let flagData = try? file.read(offset: indexOffset, count: 1) else { return [:] }
        let index: Data
        if flagData[0] == 0x80 { // 同 read：0x80 表示索引被 zlib 压缩，必须先解压才能看到 segm
            guard let sizes = try? file.read(offset: indexOffset + 1, count: 16),
                  let packed = try? ByteOrder.u64(sizes, 0),
                  let unpacked = try? ByteOrder.u64(sizes, 8),
                  packed < 64 * 1024 * 1024,
                  let payload = try? file.read(offset: indexOffset + 17, count: Int(packed)),
                  let decoded = try? Inflate.zlibBuffer(payload, expected: Int(unpacked)) else { return [:] } // 解压失败就没有分段表，不能猜偏移
            index = decoded // 解压后的索引才含 "File" 文本块
        } else {
            guard let sizes = try? file.read(offset: indexOffset, count: 8),
                  let unpacked = try? ByteOrder.u64(sizes, 0),
                  unpacked < 256 * 1024 * 1024,
                  let raw = try? file.read(offset: indexOffset + 8, count: Int(unpacked)) else { return [:] }
            index = raw // 未压缩：长度字段后直接就是块数据
        }
        var cursor = 0
        var map: [String: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)]] = [:]
        while cursor + 12 <= index.count {
            let name = index.subdata(in: cursor..<cursor + 4) // 块名，不是文件名
            guard let size = try? ByteOrder.u64(index, cursor + 4) else { break }
            let start = cursor + 12
            guard start + Int(size) <= index.count else { break } // 块越过索引缓冲就停
            if name == Data("File".utf8) {
                let payload = index.subdata(in: start..<start + Int(size))
                if let parsed = try? fileSegments(payload) {
                    map[parsed.name.lowercased()] = parsed.segments // 小写键，和 AssetIndex 的查找一致
                }
            }
            cursor = start + Int(size)
        }
        return map
    }

    private static func fileSegments(_ chunk: Data) throws -> (name: String, segments: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)])? { // 和 parseFile 一样拆 info/segm，但加密文件直接丢弃
        var cursor = 0
        var fileName: String?
        var segments: [(compressed: Bool, offset: UInt64, original: UInt64, packed: UInt64)] = []
        var protected = false
        while cursor + 12 <= chunk.count {
            let kind = chunk.subdata(in: cursor..<cursor + 4)
            let size = try ByteOrder.u64(chunk, cursor + 4)
            let start = cursor + 12
            guard start + Int(size) <= chunk.count else { return nil } // 子块被截断
            let payload = chunk.subdata(in: start..<start + Int(size))
            if kind == Data("info".utf8), payload.count >= 22 {
                protected = (try ByteOrder.u32(payload, 0)) & 1 != 0 // info 标志 bit 0：加密
                let units = Int(try ByteOrder.u16(payload, 20)) // UTF-16 码元数
                if 22 + units * 2 <= payload.count {
                    fileName = String(data: payload.subdata(in: 22..<22 + units * 2), encoding: .utf16LittleEndian) // 小端 UTF-16 文件名
                }
            } else if kind == Data("segm".utf8) {
                var seg = 0
                while seg + 28 <= payload.count {
                    segments.append((
                        (try ByteOrder.u32(payload, seg)) & 7 != 0, // 段标志低 3 位：非 0 即压缩
                        try ByteOrder.u64(payload, seg + 4), // 绝对偏移
                        try ByteOrder.u64(payload, seg + 12), // 原始长度
                        try ByteOrder.u64(payload, seg + 20) // 压缩后长度
                    ))
                    seg += 28 // 每段固定 28 字节
                }
            }
            cursor = start + Int(size)
        }
        guard let fileName, !protected else { return nil } // 加密文件没有可解的分段，不进入提取表
        return (fileName, segments)
    }
}

enum ArchiveExtractor { // 按 ArchiveMember 的方法把一个成员写到目标文件；XP3 要按段重读索引
    static func extract(_ member: ArchiveMember, to destination: URL) throws { // 加密和 SPB 直接失败；XP3 即使未压缩也可能多段，不能一次拷完
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true) // 缓存路径可能多级，父目录不一定存在
        switch member.method {
        case .protected:
            throw EkiError("文件被游戏专用加密保护：\(member.name)") // 没有密钥，继续解只会写出密文
        case .spb:
            throw EkiError("SPB 图像暂不能解码：\(member.name)") // SPB 是 NScripter 图像格式，不是通用压缩
        case .unsupported(let code):
            throw EkiError("不支持的压缩方式 \(code)：\(member.name)")
        case .stored:
            if member.archive.pathExtension.lowercased() == "xp3" {
                try extractXP3(member, to: destination) // XP3 即使未压缩也可能多段，不能按第一段偏移一次拷完
            } else {
                try FileSlice(member.archive).copyRange(offset: member.offset, count: member.packedSize, to: destination) // SAR/NS2：一段连续未压缩数据
            }
        case .bzip2:
            try extractBzip(member, to: destination) // NSA 的 bzip2 前面可能有 2 或 4 字节 NBZ 头
        case .zlib, .rawDeflate:
            if member.archive.pathExtension.lowercased() == "xp3" {
                try extractXP3(member, to: destination) // 每段各自可能压缩，按 segmentMap 逐段解
            } else {
                _ = try Inflate.zlibFile(source: member.archive, offset: member.offset, length: member.packedSize, destination: destination) // 非 XP3 的 zlib 成员是一整段带 zlib 头的数据
            }
        }
    }

    private static func extractBzip(_ member: ArchiveMember, to destination: URL) throws { // 识别裸 bzip2 和两种 NBZ 头，把头跳过后交给 bzip2
        let file = try FileSlice(member.archive)
        let prefixCount = min(6, Int(member.packedSize)) // 最多看 6 字节就够区分 BZ / 4 字节头 / 2 字节头
        let prefix = try file.read(offset: member.offset, count: prefixCount)
        if prefix.starts(with: Data("BZ".utf8)) { // 标准 bzip2 魔数 "BZ"，从成员起点解
            _ = try Inflate.bz2File(source: member.archive, offset: member.offset, length: member.packedSize, destination: destination)
            return
        }
        if prefix.count >= 6, prefix[4] == 0x42, prefix[5] == 0x5A { // 偏移 +4 处是 'B''Z'：前面 4 字节是 NBZ 头，不是压缩数据
            _ = try Inflate.bz2File(source: member.archive, offset: member.offset + 4, length: member.packedSize - 4, destination: destination)
            return
        }
        if prefix.count >= 4, prefix[2] == 0x42, prefix[3] == 0x5A { // 偏移 +2 处是 'B''Z'：2 字节头的另一种 NBZ
            _ = try Inflate.bz2File(source: member.archive, offset: member.offset + 2, length: member.packedSize - 2, destination: destination)
            return
        }
        throw EkiError("无法识别的 NBZ 数据：\(member.name)") // 三种魔数都没有，不能把未知字节交给 bzip2
    }

    private static func extractXP3(_ member: ArchiveMember, to destination: URL) throws { // 按分段写出。压缩段先解到临时文件再追加，未压缩段按 1 MiB 拷贝
        let map = XP3Archive.segmentMap(in: member.archive) // 重新解索引拿到全部分段；ArchiveMember 只存了第一段偏移
        guard let segments = map[member.name.lowercased()], !segments.isEmpty else {
            throw EkiError("找不到 XP3 分段：\(member.name)") // 名字对不上（大小写或加密被丢掉）就不能猜偏移
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil) // 先建空文件，后面按段追加
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let temp = destination.appendingPathExtension("part") // 压缩段的临时解压结果，追加后删除
        for segment in segments {
            if segment.compressed {
                _ = try Inflate.zlibFile(source: member.archive, offset: segment.offset, length: segment.packed, destination: temp) // 这一段是带 zlib 头的数据，不是 raw deflate
                let data = try Data(contentsOf: temp)
                try output.write(contentsOf: data) // 按段顺序追加，恢复原始文件
                try? FileManager.default.removeItem(at: temp)
            } else {
                let slice = try FileSlice(member.archive)
                var remaining = segment.packed
                var cursor = segment.offset
                let input = try FileHandle(forReadingFrom: member.archive)
                defer { try? input.close() }
                try input.seek(toOffset: cursor) // 定位到这一段的绝对偏移
                while remaining > 0 {
                    let chunk = min(remaining, 1024 * 1024) // 每块最多 1 MiB
                    let data = try input.read(upToCount: Int(chunk)) ?? Data()
                    if data.isEmpty { throw EkiError("XP3 分段提前结束") } // 段还没拷完就 EOF，索引长度和文件不符
                    try output.write(contentsOf: data)
                    remaining -= UInt64(data.count)
                    cursor += UInt64(data.count)
                }
                _ = slice // 本分支改用 FileHandle 拷贝；保留这行是为了不丢掉已构造的 FileSlice
            }
        }
    }
}
