import Foundation
import CommonCrypto
import CInflate

// 解 7z：签名头在文件开头，真正的文件目录在尾部，而且经常再被 LZMA2 压过一次。
// 游戏包常见的是 LZMA2 或原样存储。加密包是「先压缩、再 AES-256-CBC 加密」，
// 文件内容本身和目录头都可能被加密。固实包按文件顺序往外写，只在内存里留解码字典。
public enum SevenZipExtractor {
    public static func extract(from archive: URL, to destination: URL, password: String? = nil, isCancelled: () -> Bool = { false }, progress: (ImportProgress) -> Void = { _ in }) throws {
        let parsed = try Archive(url: archive, password: password, isCancelled: isCancelled) // 读签名头，必要时先解开（可能加密的）目录
        // 目录里已经有带 AES 层的文件夹，却完全没给密码：先报「需要密码」，不要动目标目录。
        if parsed.folders.contains(where: { $0.aes != nil }) && (password ?? "").isEmpty {
            throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: false)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let files = parsed.files.filter { !$0.isDirectory }
        if files.isEmpty { return }
        var produced = 0
        for folder in parsed.folders {
            if isCancelled() { throw EkiError("已取消导入") }
            let members = files.filter { $0.folderIndex == folder.index }
            guard !members.isEmpty else { continue }
            let onFile: (String) -> Void = { name in
                produced += 1
                progress(ImportProgress(fraction: 0.08 + 0.72 * Double(produced) / Double(files.count), message: "正在解压 \(name)"))
            }
            if let aes = folder.aes {
                // 加密文件夹：先把打包流（AES 密文）解到临时文件，再让 LZMA/LZMA2/Copy 从临时文件读。
                guard let password, !password.isEmpty else {
                    throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: false)
                }
                let key = try aes.key(password: password)
                let temp = try decryptPack(folder: folder, archive: archive, key: key, isCancelled: isCancelled)
                defer { try? FileManager.default.removeItem(at: temp) } // 不管成功失败，临时文件都删掉
                do {
                    try decode(folder: folder, files: members, packURL: temp, packOffset: 0, encrypted: true, to: destination, onFile: onFile)
                } catch is SevenZipPasswordFailure {
                    // 解不开或解出乱码：按 7z 的惯例当作密码不对，让界面重新索要。
                    throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: true)
                }
            } else {
                try decode(folder: folder, files: members, packURL: archive, packOffset: folder.packOffset, encrypted: false, to: destination, onFile: onFile)
            }
        }
    }

    // 把一个文件夹的打包流解成文件。packURL/packOffset 是压缩数据所在的位置：
    // 未加密时直接指回原 7z；加密时指向上一步解出来的临时文件（从 0 开始）。
    private static func decode(folder: Folder, files: [StoredFile], packURL: URL, packOffset: UInt64, encrypted: Bool, to destination: URL, onFile: (String) -> Void) throws {
        switch folder.method {
        case .copy:
            var cursor = packOffset
            for file in files {
                let target = try outputURL(file.name, under: destination)
                if file.size == 0 {
                    FileManager.default.createFile(atPath: target.path, contents: nil)
                } else {
                    try FileSlice(packURL).copyRange(offset: cursor, count: file.size, to: target)
                    cursor += file.size
                }
                onFile(target.lastPathComponent)
            }
        case .lzma, .lzma2:
            if encrypted {
                // 各文件大小之和必须等于目录里写的解压后总大小；对不上说明解出来的流不是原来的内容。
                let total = files.reduce(UInt64(0)) { $0 + $1.size }
                guard total == folder.unpackSize else { throw SevenZipPasswordFailure() }
            }
            var reader: OpaquePointer?
            let code: Int32 = packURL.path.withCString { path in
                folder.props.withUnsafeBytes { raw in
                    eki_lzma_reader_open(&reader, path, packOffset, folder.packSize, folder.unpackSize, raw.bindMemory(to: UInt8.self).baseAddress, Int32(folder.props.count), folder.method == .lzma2 ? 1 : 0)
                }
            }
            guard code == 0, let reader else {
                if encrypted { throw SevenZipPasswordFailure() }
                throw EkiError("无法开始解压 7z：\(folder.method == .lzma2 ? "LZMA2" : "LZMA")")
            }
            defer { eki_lzma_reader_close(reader) }
            for file in files {
                let target = try outputURL(file.name, under: destination)
                if file.size == 0 {
                    FileManager.default.createFile(atPath: target.path, contents: nil)
                } else {
                    let writeCode: Int32 = target.path.withCString { eki_lzma_reader_write_file(reader, $0, file.size) }
                    guard writeCode == 0 else {
                        // 密码不对时 LZMA2 解出来的字节流结构是乱的，这里通常就是解码报错的地方。
                        if encrypted { throw SevenZipPasswordFailure() }
                        throw EkiError("7z 解压失败：\(file.name)")
                    }
                }
                onFile(target.lastPathComponent)
            }
        case .unsupported(let name):
            throw EkiError("这个 7z 使用了绘匣还不支持的压缩方式（\(name)）。请先用 7-Zip 另存为 LZMA2、不要加密。")
        }
    }

    // 把加密文件夹的打包流（AES-256-CBC 密文）分块解密到临时文件，返回临时文件 URL。
    // 分块是为了不把整段密文读进内存；CBC 链里下一块的 IV 正好是上一块密文的最后 16 字节。
    fileprivate static func decryptPack(folder: Folder, archive: URL, key: Data, isCancelled: () -> Bool) throws -> URL {
        guard let aes = folder.aes else { throw EkiError("7z 加密信息缺失") }
        // CBC 密文长度必为 16 的倍数；不是就说明目录/数据损坏，按密码不对处理。
        guard folder.packSize > 0, folder.packSize % 16 == 0 else { throw SevenZipPasswordFailure() }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("eki-7z-\(UUID().uuidString).bin")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else {
            throw EkiError("无法创建 7z 解密临时文件")
        }
        do {
            let input = try FileHandle(forReadingFrom: archive)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: temp)
            defer { try? output.close() }
            try input.seek(toOffset: folder.packOffset)
            var remaining = folder.packSize
            var iv = aes.iv
            while remaining > 0 {
                if isCancelled() { throw EkiError("已取消导入") } // 大包解密中途也要能取消
                let chunk = min(remaining, 1 << 20) // 每次 1 MiB，且一定是 16 的倍数
                guard let cipher = try input.read(upToCount: Int(chunk)), cipher.count == Int(chunk) else {
                    throw EkiError("7z 加密数据提前结束")
                }
                guard let plain = Crypto.aesCBCDecrypt(key: key, iv: iv, ciphertext: cipher) else {
                    throw SevenZipPasswordFailure()
                }
                try output.write(contentsOf: plain)
                iv = cipher.suffix(16) // 下一块密文的 IV 是这一块密文的末 16 字节（不是明文）
                remaining -= chunk
            }
        } catch {
            try? FileManager.default.removeItem(at: temp) // 中途失败别留半截临时文件
            throw error
        }
        return temp
    }

    public static func isEncrypted(_ archive: URL) -> Bool { // 目录头加密或任一文件夹带 AES，就当成需要密码
        do {
            let parsed = try Archive(url: archive, password: nil, isCancelled: { false })
            return parsed.folders.contains { $0.aes != nil }
        } catch is ArchivePasswordRequired {
            return true // 连目录头都要密码，肯定加密了
        } catch {
            return false
        }
    }

    private static func outputURL(_ name: String, under destination: URL) throws -> URL {
        if Paths.rejected(name) { throw EkiError("7z 包含不安全路径：\(name)") }
        let safe = Paths.sanitized(name)
        guard !safe.isEmpty else { throw EkiError("7z 里有空文件名") }
        let target = destination.appendingPathComponent(safe)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return target
    }
}

// 加密的 7z 没有密码校验字节（7-Zip 不做校验），只能靠「解密后能不能正常解压」判断密码对不对。
// 这个内部错误只表示「密文解开后不像有效数据」，由公开入口统一翻译成 ArchivePasswordRequired(incorrect: true)。
private struct SevenZipPasswordFailure: Error {}

// 7z 的 AES-256 + SHA-256 编码器 ID（0x06F10701）。
private let sevenZipAESCodecID = Data([0x06, 0xF1, 0x07, 0x01])

private enum Method: Equatable {
    case copy
    case lzma
    case lzma2
    case unsupported(String)
}

// AES-256-CBC 层的属性：SHA-256 密钥派生轮数、盐、初始向量。CBC 无补位。
private struct AesInfo {
    var cycles: UInt8
    var salt: Data
    var iv: Data

    // 按 7-Zip / py7zr 的格式解析 AES 编码器属性：
    //   first = props[0]；first & 0x3F 是轮数；first & 0xC0 非 0 表示后面跟着盐和 IV 的长度。
    //   saltSize = ((first >> 7) & 1) + (props[1] >> 4)
    //   ivSize   = ((first >> 6) & 1) + (props[1] & 0x0F)
    //   props[2 ..< 2+saltSize] 是盐，接着 ivSize 字节是 IV；IV 不足 16 字节时在后面补 0。
    init(props: Data) throws {
        guard props.count >= 2 else { throw EkiError("7z 的 AES 属性损坏") }
        let first = props[0]
        guard first & 0xC0 != 0 else { throw EkiError("7z 的 AES 属性损坏") }
        self.cycles = first & 0x3F
        let saltSize = Int((first >> 7) & 1) + Int(props[1] >> 4)
        let ivSize = Int((first >> 6) & 1) + Int(props[1] & 0x0F)
        guard props.count >= 2 + saltSize + ivSize else { throw EkiError("7z 的 AES 属性损坏") }
        self.salt = props.subdata(in: 2..<(2 + saltSize))
        var iv = props.subdata(in: (2 + saltSize)..<(2 + saltSize + ivSize))
        if iv.count < 16 { iv.append(Data(count: 16 - iv.count)) } // IV 不足 16 字节时补 0
        self.iv = iv
    }

    // 密钥派生，完全照 py7zr 的 calculate_key / 7-Zip 7zAes.cpp：
    //   密码按 UTF-16 小端取字节；cycles == 0x3F 时直接拼 salt + 密码 + 32 个 0 再取前 32 字节；
    //   否则 SHA-256 上下文里依次喂每组数据：salt + 密码 + 8 字节小端的轮次计数 i（i = 0 ..< 2^cycles），
    //   只在最后 finalize 一次。轮数按 py7zr 的优化拆成 rounds（最多 64）* stages 两个循环，喂进去的字节完全相同。
    func key(password: String) throws -> Data {
        var passwordBytes = Data()
        passwordBytes.reserveCapacity(password.utf16.count * 2)
        for unit in password.utf16 {
            passwordBytes.append(UInt8(unit & 0xFF))
            passwordBytes.append(UInt8(unit >> 8))
        }
        if cycles == 0x3F {
            var material = salt
            material.append(passwordBytes)
            material.append(Data(count: 32))
            return Data(material.prefix(32))
        }
        guard cycles <= 24 else { throw EkiError("这个 7z 的密钥派生轮数超出绘匣支持范围") } // 7-Zip 自己最多 2^24 轮
        // 轮数按 py7zr 的优化拆成 rounds（最多 64）* stages 两个循环；喂进去的字节和逐轮 update 完全一样。
        // 这里用一个 SHA-256 上下文边算边喂（2^19 轮约 28 MB 数据，2^24 轮约 900 MB，不能先全部攒在内存里），
        // Crypto.sha256(parts:) 只有一次性 finalize 的接口，所以直接用 CommonCrypto 的流式上下文。
        let roundCount = 1 << min(Int(cycles), 6)
        let stageCount = 1 << max(Int(cycles) - 6, 0)
        var saltPassword = salt
        saltPassword.append(passwordBytes)
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        var counter: UInt64 = 0
        for _ in 0..<stageCount {
            // 每个 stage 把 roundCount 轮拼成一块再 update，减少调用次数；只保留这一小块内存。
            var block = Data(capacity: roundCount * (saltPassword.count + 8))
            for _ in 0..<roundCount {
                block.append(saltPassword) // 每轮都重新喂 salt + 密码
                var value = counter.littleEndian
                withUnsafeBytes(of: &value) { block.append(contentsOf: $0) }
                counter += 1
            }
            block.withUnsafeBytes { raw in
                _ = CC_SHA256_Update(&context, raw.baseAddress, CC_LONG(raw.count))
            }
        }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return Data(digest)
    }
}

private struct Folder {
    var index: Int
    var method: Method // 压缩/拷贝那一层；如果整个文件夹只有 AES，就等价于 .copy
    var props: Data // 压缩层的属性（LZMA 5 字节 / LZMA2 1 字节）
    var packOffset: UInt64
    var packSize: UInt64
    var unpackSize: UInt64 // 整个文件夹最终输出的大小（最后一个编码器输出流的大小）
    var substreamSizes: [UInt64] // 一个压缩流里连续的各个文件大小；没有子流信息时就是整个流的大小
    var outputCount: Int // 该文件夹所有编码器的输出流总数（每个输出流在目录里都有一个 unpack size）
    var finalOutputIndex: Int // 最终输出流在该文件夹输出流里的下标
    var aes: AesInfo? // 非 nil 表示这一层是 AES 加密的
}

private struct StoredFile {
    var name: String
    var isDirectory: Bool
    var size: UInt64
    var folderIndex: Int
}

private struct Archive {
    var folders: [Folder]
    var files: [StoredFile]

    init(url: URL, password: String?, isCancelled: () -> Bool) throws {
        let slice = try FileSlice(url)
        guard slice.size >= 32 else { throw EkiError("这不是有效的 7z 压缩包") }
        let signature = try slice.read(offset: 0, count: 32)
        guard signature.prefix(6) == Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) else {
            throw EkiError("这不是有效的 7z 压缩包")
        }
        let nextOffset = try ByteOrder.u64(signature, 12) // 目录相对签名头之后的偏移
        let nextSize = try ByteOrder.u64(signature, 20)
        guard nextSize > 0, nextSize < 64 * 1024 * 1024, 32 + nextOffset + nextSize <= slice.size else {
            throw EkiError("7z 目录损坏或过大")
        }
        var header = try slice.read(offset: 32 + nextOffset, count: Int(nextSize))
        var headerEncrypted = false
        if header.first == 0x17 { // 目录本身也被压过/加过密，先解成明文再读文件名
            do {
                let decoded = try Self.decodeEncodedHeader(header, archive: url, password: password, isCancelled: isCancelled)
                header = decoded.data
                headerEncrypted = decoded.encrypted
            } catch is SevenZipPasswordFailure {
                throw ArchivePasswordRequired(archiveName: url.lastPathComponent, incorrect: true)
            }
        }
        var cursor = Cursor(header)
        do {
            let parsed = try cursor.header()
            self.folders = parsed.folders
            self.files = parsed.files
        } catch {
            // 加密目录解开后是乱码（密码不对）：解析失败也归到「密码不对」，而不是「包坏了」。
            if headerEncrypted { throw ArchivePasswordRequired(archiveName: url.lastPathComponent, incorrect: true) }
            throw error
        }
    }

    private static func decodeEncodedHeader(_ data: Data, archive: URL, password: String?, isCancelled: () -> Bool) throws -> (data: Data, encrypted: Bool) {
        var cursor = Cursor(data)
        guard try cursor.byte() == 0x17 else { throw EkiError("7z 压缩头损坏") }
        let streams = try cursor.streamsInfo() // StreamsInfo 自己的结束符已经读掉，后面不一定再有一个 0
        guard let folder = streams.folders.first, streams.folders.count == 1 else {
            throw EkiError("7z 压缩头的结构绘匣还不认识")
        }
        guard folder.unpackSize < 32 * 1024 * 1024 else { throw EkiError("7z 目录解开后过大") }
        guard let aes = folder.aes else {
            // 未加密的压缩头：与原来一样，直接从 7z 里解。
            if folder.method == .copy {
                let bytes = try FileSlice(archive).read(offset: folder.packOffset, count: Int(folder.packSize))
                return (bytes.prefix(Int(folder.unpackSize)), false)
            }
            guard folder.method == .lzma || folder.method == .lzma2 else {
                throw EkiError("7z 目录使用了不支持的压缩方式")
            }
            var output = Data(count: Int(folder.unpackSize))
            let capacity = output.count
            let code: Int32 = output.withUnsafeMutableBytes { rawOut in
                archive.path.withCString { path in
                    folder.props.withUnsafeBytes { rawProps in
                        var written: size_t = 0
                        return eki_lzma_decode_buf(path, folder.packOffset, folder.packSize, folder.unpackSize, rawProps.bindMemory(to: UInt8.self).baseAddress, Int32(folder.props.count), folder.method == .lzma2 ? 1 : 0, rawOut.bindMemory(to: UInt8.self).baseAddress, capacity, &written)
                    }
                }
            }
            guard code == 0 else { throw EkiError("7z 目录解压失败") }
            return (output, false)
        }
        // 加密的压缩头：先解密目录，再按里面的明文解析。没有密码就是第一次索要。
        guard let password, !password.isEmpty else {
            throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: false)
        }
        let key = try aes.key(password: password)
        let temp = try SevenZipExtractor.decryptPack(folder: folder, archive: archive, key: key, isCancelled: isCancelled)
        defer { try? FileManager.default.removeItem(at: temp) }
        switch folder.method {
        case .copy:
            // 只有 AES 一层（等价于解密后原样拷贝）：目录头用的就是这种写法。
            let plain = try FileSlice(temp).read(offset: 0, count: Int(folder.packSize))
            return (plain.prefix(Int(folder.unpackSize)), true)
        case .lzma, .lzma2:
            var output = Data(count: Int(folder.unpackSize))
            let capacity = output.count
            let code: Int32 = output.withUnsafeMutableBytes { rawOut in
                temp.path.withCString { path in
                    folder.props.withUnsafeBytes { rawProps in
                        var written: size_t = 0
                        return eki_lzma_decode_buf(path, 0, folder.packSize, folder.unpackSize, rawProps.bindMemory(to: UInt8.self).baseAddress, Int32(folder.props.count), folder.method == .lzma2 ? 1 : 0, rawOut.bindMemory(to: UInt8.self).baseAddress, capacity, &written)
                    }
                }
            }
            guard code == 0 else { throw SevenZipPasswordFailure() }
            return (output, true)
        case .unsupported(let name):
            throw EkiError("7z 目录使用了不支持的压缩方式（\(name)）")
        }
    }
}

private struct Cursor {
    var data: Data
    var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = 0
    }

    mutating func byte() throws -> UInt8 {
        guard offset < data.count else { throw EkiError("7z 目录提前结束") }
        let value = data[offset]
        offset += 1
        return value
    }

    mutating func number() throws -> UInt64 { // 7z 的变长整数：高位连续的 1 表示后面还要读几个字节
        let first = try byte()
        var mask: UInt8 = 0x80
        var value: UInt64 = 0
        var shift = 0
        while shift < 64 {
            if first & mask == 0 {
                let high = UInt64(first & (mask &- 1))
                return value &+ (high << shift)
            }
            let next = try byte()
            value |= UInt64(next) << shift
            mask >>= 1
            shift += 8
            if mask == 0 { break }
        }
        return value
    }

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else { throw EkiError("7z 目录提前结束") }
        let slice = data.subdata(in: offset..<(offset + count))
        offset += count
        return slice
    }

    mutating func header() throws -> (folders: [Folder], files: [StoredFile]) {
        guard try byte() == 0x01 else { throw EkiError("7z 目录不是预期的头") }
        var streams: Streams?
        var files: [StoredFile] = []
        while offset < data.count {
            let id = try number()
            if id == 0 { break }
            switch id {
            case 0x02:
                try skipArchiveProperties()
            case 0x03:
                _ = try streamsInfo() // 附加流，游戏包很少用；读过以免后面错位
            case 0x04:
                streams = try streamsInfo()
            case 0x05:
                files = try filesInfo(streams: streams)
            default:
                throw EkiError("7z 目录里有绘匣还不认识的字段")
            }
        }
        return (streams?.folders ?? [], files)
    }

    mutating func skipArchiveProperties() throws {
        while true {
            let type = try byte()
            if type == 0 { return }
            let size = Int(try number())
            _ = try bytes(size)
        }
    }

    mutating func streamsInfo() throws -> Streams {
        var packs: [Pack] = []
        var folders: [Folder] = []
        while offset < data.count {
            let id = try number()
            if id == 0 { break }
            switch id {
            case 0x06:
                packs = try packInfo()
            case 0x07:
                folders = try unpackInfo(packs: packs)
            case 0x08:
                try subStreams(&folders)
            default:
                throw EkiError("7z 流信息里有绘匣还不认识的字段")
            }
        }
        if folders.allSatisfy({ $0.unpackSize == 0 }) == false && folders.contains(where: { $0.substreamSizes.isEmpty }) {
            for index in folders.indices where folders[index].substreamSizes.isEmpty {
                folders[index].substreamSizes = [folders[index].unpackSize]
            }
        }
        return Streams(folders: folders)
    }

    mutating func packInfo() throws -> [Pack] {
        let position = try number() // 相对签名头之后（第 32 字节起）的偏移，不是文件绝对偏移
        let count = Int(try number())
        guard count >= 0, count < 1_000_000 else { throw EkiError("7z 压缩流数量异常") }
        var sizes: [UInt64] = []
        while offset < data.count {
            let id = try number()
            if id == 0 { break }
            if id == 0x09 {
                for _ in 0..<count { sizes.append(try number()) }
            } else if id == 0x0A {
                try skipDigests(count)
            } else {
                throw EkiError("7z 压缩流信息损坏")
            }
        }
        var cursor = position + 32 // 签名头固定 32 字节，真实 7z 就是从这里加上 PackPos 定位数据
        return sizes.map { size in
            let pack = Pack(offset: cursor, size: size)
            cursor += size
            return pack
        }
    }

    mutating func unpackInfo(packs: [Pack]) throws -> [Folder] {
        guard try number() == 0x0B else { throw EkiError("7z 缺少文件夹编码信息") }
        let folderCount = Int(try number())
        guard try byte() == 0 else { throw EkiError("7z 把头信息放在外部流里，绘匣暂不支持") }
        var folders: [Folder] = []
        var packIndex = 0
        for index in 0..<folderCount {
            let parsed = try folder(index: index, packs: packs, packIndex: &packIndex)
            folders.append(parsed)
        }
        guard try number() == 0x0C else { throw EkiError("7z 缺少解压后大小") }
        for index in folders.indices {
            // 7z 给文件夹里每个编码器的每个输出流都写一个解压后大小；文件夹的大小取最终输出流那个。
            var sizes: [UInt64] = []
            for _ in 0..<folders[index].outputCount { sizes.append(try number()) }
            guard folders[index].finalOutputIndex >= 0, folders[index].finalOutputIndex < sizes.count else {
                throw EkiError("7z 解压后大小数量对不上")
            }
            folders[index].unpackSize = sizes[folders[index].finalOutputIndex]
            if folders[index].substreamSizes.isEmpty {
                folders[index].substreamSizes = [folders[index].unpackSize]
            }
        }
        if offset < data.count {
            let next = try number()
            if next == 0x0A {
                try skipDigests(folderCount)
                guard try number() == 0 else { throw EkiError("7z 编码信息没有正常结束") }
            } else if next != 0 {
                throw EkiError("7z 编码信息损坏")
            }
        }
        return folders
    }

    mutating func folder(index: Int, packs: [Pack], packIndex: inout Int) throws -> Folder {
        let coderCount = Int(try number())
        // 未加密的包通常只有 1 个编码器；加密包是「压缩/拷贝 + AES」两个。3 个以上仍不支持。
        guard coderCount >= 1, coderCount <= 2 else {
            throw EkiError("这个 7z 使用了多重编码，绘匣暂只支持单一的 LZMA2 或原样存储。")
        }
        struct Coder {
            var codec: Data
            var inCount: Int
            var outCount: Int
            var props: Data
        }
        var coders: [Coder] = []
        var inTotal = 0
        var outTotal = 0
        for _ in 0..<coderCount {
            let flags = try byte()
            let idSize = Int(flags & 0x0F)
            let codec = try bytes(idSize)
            var inStreams = 1
            var coderOut = 1
            if flags & 0x10 != 0 { // 复杂编码器才在后面写输入输出流个数，简单的默认各 1 个
                inStreams = Int(try number())
                coderOut = Int(try number())
            }
            var props = Data()
            if flags & 0x20 != 0 { // 有属性：LZMA 是 5 字节，LZMA2 是 1 字节日字典，AES 是轮数+盐+IV
                let propSize = Int(try number())
                props = try bytes(propSize)
            }
            coders.append(Coder(codec: codec, inCount: inStreams, outCount: coderOut, props: props))
            inTotal += inStreams
            outTotal += coderOut
        }
        // 绘匣只处理每个编码器 1 进 1 出的简单链；这样输入/输出流的全局编号就等于编码器下标。
        guard coders.allSatisfy({ $0.inCount == 1 && $0.outCount == 1 }) else {
            throw EkiError("7z 使用了多输入/多输出编码，绘匣暂不支持")
        }
        let bindPairs = max(0, outTotal - 1)
        var pairs: [(inIndex: Int, outIndex: Int)] = []
        for _ in 0..<bindPairs { // 绑定对按 (InIndex, OutIndex) 写：OutIndex 号输出流接到 InIndex 号输入流
            let inIndex = Int(try number())
            let outIndex = Int(try number())
            pairs.append((inIndex, outIndex))
        }
        let packedStreams = inTotal - bindPairs
        if packedStreams > 1 {
            for _ in 0..<packedStreams { _ = try number() }
            throw EkiError("7z 使用了多输入流编码，绘匣暂不支持")
        }
        guard packIndex < packs.count else { throw EkiError("7z 压缩流和目录对不上") }
        let pack = packs[packIndex]
        packIndex += 1

        // 打包流是「没有被任何绑定对当作输入」的那个输入流。
        // 从它出发沿着绑定对走（输出 -> 被它喂的输入），走出来的顺序就是解码顺序：
        // 7-Zip 加密包先解 AES 再解压缩，所以链头是 AES，打包数据是密文。
        let boundInputs = Set(pairs.map { $0.inIndex })
        guard let packedInput = (0..<inTotal).first(where: { !boundInputs.contains($0) }) else {
            throw EkiError("7z 的绑定对损坏")
        }
        var chain: [(coder: Coder, outputIndex: Int)] = []
        var inputIndex = packedInput
        while true {
            guard inputIndex >= 0, inputIndex < coderCount else { throw EkiError("7z 的绑定对损坏") }
            let coder = coders[inputIndex] // 1 进 1 出：第 i 个编码器的输入流和输出流编号都是 i
            chain.append((coder, inputIndex))
            guard chain.count <= 2 else {
                throw EkiError("这个 7z 使用了多重编码，绘匣暂只支持单一的 LZMA2 或原样存储。")
            }
            if let pair = pairs.first(where: { $0.outIndex == inputIndex }) {
                inputIndex = pair.inIndex
            } else {
                break
            }
        }
        guard chain.count == coderCount else { throw EkiError("7z 的编码链有分支，绘匣暂不支持") }
        let finalOutputIndex = chain[chain.count - 1].outputIndex

        var method = Method.unsupported("未知")
        var props = Data()
        var aes: AesInfo?
        if coderCount == 1 {
            if chain[0].coder.codec == sevenZipAESCodecID {
                // 只有一层 AES：解密后就是原始字节，等价于「AES + Copy」。
                aes = try AesInfo(props: chain[0].coder.props)
                method = .copy
            } else {
                method = Method.from(chain[0].coder.codec)
                props = chain[0].coder.props
            }
        } else {
            // 两段链：必须是「压缩/拷贝 + AES」，且解码顺序是 AES -> 压缩/拷贝（打包流是密文）。
            let aesCount = chain.filter { $0.coder.codec == sevenZipAESCodecID }.count
            guard aesCount == 1 else {
                throw EkiError("这个 7z 使用了多重编码，绘匣暂只支持单一的 LZMA2 或原样存储。")
            }
            guard chain[0].coder.codec == sevenZipAESCodecID else {
                throw EkiError("这个 7z 把加密放在了压缩之前，绘匣暂不支持。请用 7-Zip 重新压缩并加密。")
            }
            aes = try AesInfo(props: chain[0].coder.props)
            method = Method.from(chain[1].coder.codec)
            props = chain[1].coder.props
        }
        return Folder(index: index, method: method, props: props, packOffset: pack.offset, packSize: pack.size, unpackSize: 0, substreamSizes: [], outputCount: outTotal, finalOutputIndex: finalOutputIndex, aes: aes)
    }

    mutating func subStreams(_ folders: inout [Folder]) throws {
        var counts = Array(repeating: 1, count: folders.count)
        while offset < data.count {
            let id = try number()
            if id == 0 { break }
            if id == 0x0D {
                for index in counts.indices { counts[index] = Int(try number()) }
            } else if id == 0x09 {
                for index in folders.indices {
                    let count = counts[index]
                    guard count > 0 else { continue }
                    var sizes: [UInt64] = []
                    var known: UInt64 = 0
                    if count > 1 {
                        for _ in 0..<(count - 1) {
                            let size = try number()
                            sizes.append(size)
                            known += size
                        }
                    }
                    let total = folders[index].unpackSize
                    sizes.append(total >= known ? total - known : 0)
                    folders[index].substreamSizes = sizes
                }
            } else if id == 0x0A {
                let unknown = counts.reduce(0, +)
                try skipDigests(unknown)
            } else {
                throw EkiError("7z 子流信息损坏")
            }
        }
        for index in folders.indices where folders[index].substreamSizes.isEmpty {
            folders[index].substreamSizes = [folders[index].unpackSize]
        }
    }

    mutating func filesInfo(streams: Streams?) throws -> [StoredFile] {
        let count = Int(try number())
        var names = Array(repeating: "", count: count)
        var empty = Array(repeating: false, count: count)
        var emptyFile = Array(repeating: false, count: count)
        while offset < data.count {
            let type = try byte()
            if type == 0 { break }
            let size = Int(try number())
            let start = offset
            switch type {
            case 0x0E:
                empty = try bits(count)
            case 0x0F:
                let emptyCount = empty.filter { $0 }.count
                let flags = try bits(emptyCount)
                var cursor = 0
                for index in empty.indices where empty[index] {
                    emptyFile[index] = cursor < flags.count ? flags[cursor] : false
                    cursor += 1
                }
            case 0x11:
                guard try byte() == 0 else { throw EkiError("7z 文件名放在外部流里，绘匣暂不支持") }
                names = try utf16Names(count)
            default:
                break
            }
            if offset < start + size { _ = try bytes(start + size - offset) } // 属性有固定长度，读完剩下的，避免下一项错位
            if offset > start + size { throw EkiError("7z 文件信息长度对不上") }
        }
        let folders = streams?.folders ?? []
        var folderCursor = 0
        var streamCursor = 0
        var files: [StoredFile] = []
        for index in 0..<count {
            let isDirectory = empty[index] && !emptyFile[index]
            if isDirectory || (empty[index] && emptyFile[index]) {
                files.append(StoredFile(name: names[index], isDirectory: isDirectory, size: 0, folderIndex: -1))
                continue
            }
            guard folderCursor < folders.count else {
                files.append(StoredFile(name: names[index], isDirectory: false, size: 0, folderIndex: -1))
                continue
            }
            let size = streamCursor < folders[folderCursor].substreamSizes.count ? folders[folderCursor].substreamSizes[streamCursor] : 0
            files.append(StoredFile(name: names[index], isDirectory: false, size: size, folderIndex: folders[folderCursor].index))
            streamCursor += 1
            if streamCursor >= folders[folderCursor].substreamSizes.count {
                folderCursor += 1
                streamCursor = 0
            }
        }
        return files
    }

    mutating func utf16Names(_ count: Int) throws -> [String] {
        var names: [String] = []
        for _ in 0..<count {
            var units: [UInt16] = []
            while true {
                let first = try byte()
                let second = try byte()
                let unit = UInt16(first) | (UInt16(second) << 8)
                if unit == 0 { break }
                units.append(unit)
            }
            let name = String(decoding: units, as: UTF16.self).replacingOccurrences(of: "\\", with: "/")
            names.append(name)
        }
        return names
    }

    mutating func bits(_ count: Int) throws -> [Bool] {
        var values: [Bool] = []
        var current: UInt8 = 0
        var mask: UInt8 = 0
        for _ in 0..<count {
            if mask == 0 {
                current = try byte()
                mask = 0x80
            }
            values.append(current & mask != 0)
            mask >>= 1
        }
        return values
    }

    mutating func skipDigests(_ count: Int) throws {
        let all = try byte()
        let defined = all == 0 ? try bits(count).filter { $0 }.count : count
        _ = try bytes(defined * 4)
    }
}

private struct Pack {
    var offset: UInt64
    var size: UInt64
}

private struct Streams {
    var folders: [Folder]
}

private extension Method {
    static func from(_ codec: Data) -> Method { // 只认游戏包常见的原样存储、LZMA 和 LZMA2
        switch codec {
        case Data([0x00]): return .copy
        case Data([0x03, 0x01, 0x01]): return .lzma
        case Data([0x21]): return .lzma2
        default:
            let hex = codec.map { String(format: "%02X", $0) }.joined(separator: " ")
            return .unsupported(hex)
        }
    }
}
