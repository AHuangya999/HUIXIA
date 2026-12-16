import Foundation
import CommonCrypto
import CInflate

// 解 7z：签名头在文件开头，真正的文件目录在尾部，而且经常再被 LZMA2 压过一次。
// 游戏包常见的是 LZMA2 或原样存储，也可能用 PPMd、以及 x86(BCJ) / Delta 过滤器处理过可执行文件。
// 加密包是「先压缩、也可能再过滤器、最后 AES-256-CBC 加密」，所以解码顺序固定在打包流那一端开始：
// 先 AES 解密，再解压，最后还原过滤器。
//
// 7z 的一个文件夹里可能叠最多 3 段编码器（例如 LZMA2 + BCJ、PPMd + BCJ、LZMA2 + BCJ + AES）。
// 为了通用，这里把目录里的编码器按绑定对（InIndex 是接收数据的输入流、OutIndex 是产出数据的输出流）
// 走成一条从打包流到最终输出的链，再逐个应用：
//   - 简单链（Copy / LZMA / LZMA2，可带最前面一层 AES）保持原来的流式写文件，不落地中间文件；
//   - 带 PPMd 或过滤器的链，先把每一层的输出写到 FileManager.temporaryDirectory 里的临时文件，
//     最后再按子流大小拆成各个文件（临时文件成功失败都会删掉）。
// 这样既不用把整个固实包读进内存，也避免为每种编码器组合写一遍专门的流程。
public enum SevenZipExtractor {
    public static func extract(from archive: URL, to destination: URL, password: String? = nil, isCancelled: () -> Bool = { false }, progress: (ImportProgress) -> Void = { _ in }) throws {
        let parsed = try Archive(url: archive, password: password, isCancelled: isCancelled) // 读签名头，必要时先解开（可能加密的）目录
        // 目录里已经有带 AES 层的文件夹，却完全没给密码：先报「需要密码」，不要动目标目录。
        if parsed.folders.contains(where: { $0.hasAES }) && (password ?? "").isEmpty {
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
            do {
                try decode(folder: folder, files: members, archive: archive, password: password, to: destination, isCancelled: isCancelled, onFile: onFile)
            } catch is SevenZipPasswordFailure {
                // 加密文件夹解不开或解出乱码：按 7z 的惯例当作密码不对，让界面重新索要。
                // 未加密的文件夹不会走 SevenZipPasswordFailure，损坏时抛的是带具体原因的 EkiError。
                throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: true)
            }
        }
    }

    // 解一个文件夹：先确认密码/派生密钥，再按编码链的复杂度选流式或临时文件方案。
    private static func decode(folder: Folder, files: [StoredFile], archive: URL, password: String?, to destination: URL, isCancelled: () -> Bool, onFile: (String) -> Void) throws {
        var key: Data?
        if folder.hasAES {
            guard let password, !password.isEmpty else {
                throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: false)
            }
            guard let aes = folder.aes else { throw EkiError("7z 加密信息缺失") }
            key = try aes.key(password: password) // SHA-256 密钥派生较慢，每个文件夹只算一次
        }
        if folder.isStreamable {
            try decodeStreaming(folder: folder, files: files, archive: archive, key: key, to: destination, isCancelled: isCancelled, onFile: onFile)
        } else {
            try decodeMaterialized(folder: folder, files: files, archive: archive, key: key, to: destination, isCancelled: isCancelled, onFile: onFile)
        }
    }

    // MARK: - 流式路径：Copy / LZMA / LZMA2（可带一层 AES）

    // 简单链不需要中间文件：加密时先把打包流解到临时文件（因为 CBC 要顺序读），
    // 再让 LZMA/LZMA2/Copy 直接从（临时）文件按文件大小顺序往外写。
    private static func decodeStreaming(folder: Folder, files: [StoredFile], archive: URL, key: Data?, to destination: URL, isCancelled: () -> Bool, onFile: (String) -> Void) throws {
        guard let first = folder.coders.first else { throw EkiError("7z 的编码链为空") }
        var source = archive
        var offset = folder.packOffset
        var packed = folder.packSize
        var temp: URL?
        var decompressor: Coder?
        if case .aes = first.kind {
            guard let key, let aes = first.aes else { throw SevenZipPasswordFailure() }
            let decrypted = try makeTempFile("aes")
            do {
                try decryptRange(source: archive, offset: folder.packOffset, size: folder.packSize, aes: aes, key: key, destination: decrypted, isCancelled: isCancelled)
            } catch {
                try? FileManager.default.removeItem(at: decrypted) // 中途失败别留半截临时文件
                throw error
            }
            temp = decrypted
            source = decrypted
            offset = 0
            // AES 的末块用 0 补齐，真实压缩数据长度是这一层的输出大小（目录里的 unpack size）。
            packed = folder.outputSizes[first.outputIndex]
            decompressor = folder.coders.count > 1 ? folder.coders[1] : nil
        } else {
            decompressor = first
        }
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }

        guard let coder = decompressor else {
            // 链里只有 AES（等价于「AES + Copy」）：解密后的字节按文件大小依次写出。
            var cursor = offset
            for file in files {
                if isCancelled() { throw EkiError("已取消导入") }
                let target = try outputURL(file.name, under: destination)
                if file.size == 0 {
                    FileManager.default.createFile(atPath: target.path, contents: nil)
                } else {
                    try FileSlice(source).copyRange(offset: cursor, count: file.size, to: target)
                    cursor += file.size
                }
                onFile(target.lastPathComponent)
            }
            return
        }

        switch coder.kind {
        case .copy:
            var cursor = offset
            for file in files {
                if isCancelled() { throw EkiError("已取消导入") }
                let target = try outputURL(file.name, under: destination)
                if file.size == 0 {
                    FileManager.default.createFile(atPath: target.path, contents: nil)
                } else {
                    try FileSlice(source).copyRange(offset: cursor, count: file.size, to: target)
                    cursor += file.size
                }
                onFile(target.lastPathComponent)
            }
        case .lzma, .lzma2:
            if folder.hasAES {
                // 各文件大小之和必须等于目录里写的解压后总大小；对不上说明解出来的流不是原来的内容。
                let total = files.reduce(UInt64(0)) { $0 + $1.size }
                guard total == folder.unpackSize else { throw SevenZipPasswordFailure() }
            }
            var reader: OpaquePointer?
            let code: Int32 = source.path.withCString { path in
                coder.props.withUnsafeBytes { raw in
                    eki_lzma_reader_open(&reader, path, offset, packed, folder.unpackSize, raw.bindMemory(to: UInt8.self).baseAddress, Int32(coder.props.count), coder.kind == .lzma2 ? 1 : 0)
                }
            }
            guard code == 0, let reader else {
                throw failure(folder, what: coder.kind == .lzma2 ? "LZMA2" : "LZMA")
            }
            defer { eki_lzma_reader_close(reader) }
            for file in files {
                if isCancelled() { throw EkiError("已取消导入") }
                let target = try outputURL(file.name, under: destination)
                if file.size == 0 {
                    FileManager.default.createFile(atPath: target.path, contents: nil)
                } else {
                    let writeCode: Int32 = target.path.withCString { eki_lzma_reader_write_file(reader, $0, file.size) }
                    // 密码不对时 LZMA2 解出来的字节流结构是乱的，这里通常就是解码报错的地方。
                    guard writeCode == 0 else { throw failure(folder, what: coder.kind == .lzma2 ? "LZMA2" : "LZMA") }
                }
                onFile(target.lastPathComponent)
            }
        default:
            throw EkiError("7z 的编码链异常（流式路径里出现了不该有的编码器）")
        }
    }

    // MARK: - 临时文件路径：PPMd / BCJ / Delta 等需要整段处理或组合的链

    private static func decodeMaterialized(folder: Folder, files: [StoredFile], archive: URL, key: Data?, to destination: URL, isCancelled: () -> Bool, onFile: (String) -> Void) throws {
        var temps: [URL] = []
        defer { for url in temps { try? FileManager.default.removeItem(at: url) } } // 不管成功失败，临时文件都删掉
        let (final, size) = try SevenZipExtractor.materialize(folder: folder, archive: archive, key: key, isCancelled: isCancelled, temps: &temps)
        guard size == folder.unpackSize else {
            if folder.hasAES { throw SevenZipPasswordFailure() }
            throw EkiError("7z 解压后大小与目录不一致（数据可能损坏）")
        }
        // 最终输出是一个连续字节流，按子流大小（目录里的文件大小）依次拆成各个文件。
        let slice = try FileSlice(final)
        var cursor: UInt64 = 0
        for file in files {
            if isCancelled() { throw EkiError("已取消导入") } // 每个文件之间都能取消
            let target = try outputURL(file.name, under: destination)
            guard cursor + file.size <= size else { throw EkiError("7z 子流大小与解压结果对不上") }
            if file.size == 0 {
                FileManager.default.createFile(atPath: target.path, contents: nil)
            } else {
                try slice.copyRange(offset: cursor, count: file.size, to: target)
                cursor += file.size
            }
            onFile(target.lastPathComponent)
        }
    }

    // 把文件夹的整条解码链跑完，返回最终输出的临时文件和它的字节数。
    // temps 收集所有中间文件，由调用方统一清理；每层出结果后上一层的临时文件立刻删掉，磁盘占用不会翻倍。
    fileprivate static func materialize(folder: Folder, archive: URL, key: Data?, isCancelled: () -> Bool, temps: inout [URL]) throws -> (url: URL, size: UInt64) {
        var source = archive
        var offset = folder.packOffset
        var size = folder.packSize
        var produced: URL?
        for (position, coder) in folder.coders.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") }
            guard coder.outputIndex >= 0, coder.outputIndex < folder.outputSizes.count else {
                throw EkiError("7z 的编码链和输出大小对不上")
            }
            let unpack = folder.outputSizes[coder.outputIndex] // 这一层编码器输出的字节数（目录里逐流写了）
            let outputURL: URL
            let outputSize: UInt64
            switch coder.kind {
            case .aes:
                // 解密层只能在最内层（解码链第一段）。加密放在压缩里面不符合 7-Zip 的写法，如实报不支持。
                guard position == 0 else {
                    throw EkiError("这个 7z 把加密放在了压缩之后，绘匣暂不支持。请用 7-Zip 重新压缩并加密。")
                }
                guard let key else { throw SevenZipPasswordFailure() }
                guard let aes = coder.aes else { throw EkiError("7z 加密信息缺失") }
                let temp = try makeTempFile("aes")
                try decryptRange(source: source, offset: offset, size: size, aes: aes, key: key, destination: temp, isCancelled: isCancelled)
                // 7z 的 AES 末块用 0 补齐，真实密文长度由目录里的 unpack size 给出，解出来要按它截断。
                try truncate(temp, to: unpack)
                outputURL = temp
                outputSize = unpack
            case .copy:
                let temp = try makeTempFile("copy")
                try FileSlice(source).copyRange(offset: offset, count: size, to: temp)
                outputURL = temp
                outputSize = size
            case .lzma, .lzma2:
                let temp = try makeTempFile("lzma")
                var reader: OpaquePointer?
                let code: Int32 = source.path.withCString { path in
                    coder.props.withUnsafeBytes { raw in
                        eki_lzma_reader_open(&reader, path, offset, size, unpack, raw.bindMemory(to: UInt8.self).baseAddress, Int32(coder.props.count), coder.kind == .lzma2 ? 1 : 0)
                    }
                }
                guard code == 0, let reader else { throw failure(folder, what: coder.kind == .lzma2 ? "LZMA2" : "LZMA") }
                defer { eki_lzma_reader_close(reader) }
                let writeCode: Int32 = temp.path.withCString { eki_lzma_reader_write_file(reader, $0, unpack) }
                guard writeCode == 0 else { throw failure(folder, what: coder.kind == .lzma2 ? "LZMA2" : "LZMA") }
                outputURL = temp
                outputSize = unpack
            case .ppmd:
                let temp = try makeTempFile("ppmd")
                let code: Int32 = source.path.withCString { src in
                    temp.path.withCString { dst in
                        coder.props.withUnsafeBytes { raw in
                            eki_7z_ppmd_decode_file(src, offset, size, raw.bindMemory(to: UInt8.self).baseAddress, Int32(coder.props.count), unpack, dst)
                        }
                    }
                }
                guard code == 0 else { throw failure(folder, what: "PPMd") }
                outputURL = temp
                outputSize = unpack
            case .bcjX86:
                let temp = try makeTempFile("bcj")
                let code: Int32 = source.path.withCString { src in
                    temp.path.withCString { dst in eki_7z_bcj_x86_file(src, dst) }
                }
                guard code == 0 else { throw failure(folder, what: "x86 BCJ 过滤器") }
                outputURL = temp
                outputSize = size // 过滤器不改变长度
            case .delta(let distance):
                let temp = try makeTempFile("delta")
                let code: Int32 = source.path.withCString { src in
                    temp.path.withCString { dst in eki_7z_delta_file(src, dst, UInt32(distance)) }
                }
                guard code == 0 else { throw failure(folder, what: "Delta 过滤器") }
                outputURL = temp
                outputSize = size // 过滤器不改变长度
            case .unsupported(let name):
                throw EkiError("不支持的压缩方式 0x\(name)。请用 7-Zip 另存为 LZMA2、不要加密。")
            }
            temps.append(outputURL)
            if let previous = produced { try? FileManager.default.removeItem(at: previous) } // 上一层已经用完
            produced = outputURL
            source = outputURL
            offset = 0
            size = outputSize
        }
        guard let final = produced else { throw EkiError("7z 的编码链为空") }
        return (final, size)
    }

    // 加密包没有校验字节，7z 只能靠「解开的结构对不对」判断密码。这里统一把解码失败翻译成密码失败；
    // 未加密时保留具体原因，避免把「数据损坏」误报成「密码不对」。
    private static func failure(_ folder: Folder, what: String) -> Error {
        if folder.hasAES { return SevenZipPasswordFailure() }
        return EkiError("7z 的 \(what) 数据解压失败：压缩数据可能已损坏，或用了绘匣还不支持的参数")
    }

    // 把一段 AES-256-CBC 密文分块解密到目标文件。
    // 分块是为了不把整段密文读进内存；CBC 链里下一块的 IV 正好是上一块密文的最后 16 字节。
    fileprivate static func decryptRange(source: URL, offset: UInt64, size: UInt64, aes: AesInfo, key: Data, destination: URL, isCancelled: () -> Bool) throws {
        // CBC 密文长度必为 16 的倍数；不是就说明目录/数据损坏，按密码不对处理。
        guard size > 0, size % 16 == 0 else { throw SevenZipPasswordFailure() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: offset)
        var remaining = size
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
    }

    // 把临时文件截断到指定字节数（AES 末块的 0 补齐要去掉）。
    private static func truncate(_ url: URL, to size: UInt64) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: size)
    }

    private static func makeTempFile(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-7z-\(tag)-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw EkiError("无法创建 7z 解压临时文件")
        }
        return url
    }

    public static func isEncrypted(_ archive: URL) -> Bool { // 目录头加密或任一文件夹带 AES，就当成需要密码
        do {
            let parsed = try Archive(url: archive, password: nil, isCancelled: { false })
            return parsed.folders.contains { $0.hasAES }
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
// BCJ2 的编码器 ID：多输入多输出过滤器，绘匣明确不支持。
private let sevenZipBCJ2CodecID = Data([0x03, 0x03, 0x01, 0x1B])

// 一个编码器的种类。属性（props）统一放在 Coder 里，AES 的盐/IV 额外解析成 AesInfo。
private enum CoderKind: Equatable {
    case copy
    case lzma
    case lzma2
    case ppmd
    case bcjX86
    case delta(distance: Int)
    case aes
    case unsupported(String) // 解析时通常直接抛错，这个分支只做兜底
}

private struct Coder {
    var kind: CoderKind
    var props: Data
    var aes: AesInfo? // kind == .aes 时非 nil
    var outputIndex: Int // 该编码器输出流在文件夹输出流里的编号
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
        // 这里用一个 SHA-256 上下文边算边喂（2^19 轮约 28 MB 数据，2^24 轮约 900 MB，不能先全部攒在内存里）。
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
    var coders: [Coder] // 解码顺序：打包流 -> 第一段解码器 -> ... -> 最终输出
    var outputSizes: [UInt64] // 每个输出流的大小，下标就是输出流编号（编码器 outputIndex）
    var packOffset: UInt64
    var packSize: UInt64
    var unpackSize: UInt64 // 整个文件夹最终输出的大小（最后一个编码器输出流的大小）
    var substreamSizes: [UInt64] // 一个压缩流里连续的各个文件大小；没有子流信息时就是整个流的大小
    var outputCount: Int // 该文件夹所有编码器的输出流总数（每个输出流在目录里都有一个 unpack size）
    var finalOutputIndex: Int // 最终输出流在该文件夹输出流里的下标

    var aes: AesInfo? { coders.first(where: { $0.aes != nil })?.aes }
    var hasAES: Bool { coders.contains { if case .aes = $0.kind { return true }; return false } }
    // 简单链：Copy / LZMA / LZMA2（可带最前面一层 AES）。这几种维持流式写文件。
    var isStreamable: Bool {
        var rest = coders
        if let first = rest.first, case .aes = first.kind { rest.removeFirst() }
        if rest.isEmpty { return true } // 只有 AES：解密后原样写出
        guard rest.count == 1 else { return false }
        switch rest[0].kind {
        case .copy, .lzma, .lzma2: return true
        default: return false
        }
    }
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

    // 解开编码过的目录头。目录头可能只有 Copy / LZMA / LZMA2 / AES，也可能带过滤器或 PPMd，
    // 所以直接复用主数据的解码链（输出到临时文件），再把结果读回内存。
    private static func decodeEncodedHeader(_ data: Data, archive: URL, password: String?, isCancelled: () -> Bool) throws -> (data: Data, encrypted: Bool) {
        var cursor = Cursor(data)
        guard try cursor.byte() == 0x17 else { throw EkiError("7z 压缩头损坏") }
        let streams = try cursor.streamsInfo() // StreamsInfo 自己的结束符已经读掉，后面不一定再有一个 0
        guard let folder = streams.folders.first, streams.folders.count == 1 else {
            throw EkiError("7z 压缩头的结构绘匣还不认识")
        }
        guard folder.unpackSize < 32 * 1024 * 1024 else { throw EkiError("7z 目录解开后过大") }
        var key: Data?
        if let aes = folder.aes {
            // 加密的压缩头：先解密目录，再按里面的明文解析。没有密码就是第一次索要。
            guard let password, !password.isEmpty else {
                throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: false)
            }
            key = try aes.key(password: password)
        }
        var temps: [URL] = []
        defer { for url in temps { try? FileManager.default.removeItem(at: url) } }
        let (final, size) = try SevenZipExtractor.materialize(folder: folder, archive: archive, key: key, isCancelled: isCancelled, temps: &temps)
        guard size == folder.unpackSize else {
            if folder.hasAES { throw SevenZipPasswordFailure() }
            throw EkiError("7z 目录解压后大小对不上")
        }
        let output = try Data(contentsOf: final)
        guard output.count == Int(folder.unpackSize) else {
            if folder.hasAES { throw SevenZipPasswordFailure() }
            throw EkiError("7z 目录解压后大小对不上")
        }
        return (output, folder.hasAES)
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
            // 这些大小也用来告诉每一层解码器「该产出多少字节」（PPMd/LZMA 需要确切的输出长度）。
            var sizes: [UInt64] = []
            for _ in 0..<folders[index].outputCount { sizes.append(try number()) }
            guard folders[index].finalOutputIndex >= 0, folders[index].finalOutputIndex < sizes.count else {
                throw EkiError("7z 解压后大小数量对不上")
            }
            folders[index].outputSizes = sizes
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
        // 绘匣支持最多 3 段编码链：压缩器 + 可选过滤器 + 可选 AES（任意顺序组合）。
        guard coderCount >= 1, coderCount <= 3 else {
            throw EkiError("这个 7z 使用了 \(coderCount) 段编码链，绘匣暂只支持最多 3 段（压缩 / 过滤器 / AES）")
        }
        struct CoderInfo {
            var codec: Data
            var inCount: Int
            var outCount: Int
            var props: Data
        }
        var coders: [CoderInfo] = []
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
            coders.append(CoderInfo(codec: codec, inCount: inStreams, outCount: coderOut, props: props))
            inTotal += inStreams
            outTotal += coderOut
        }
        // BCJ2 有 4 个打包流，是 7z 里唯一常见的多输入过滤器。先单独识别，给出明确提示。
        if coders.contains(where: { $0.codec == sevenZipBCJ2CodecID }) {
            throw EkiError("这个 7z 使用了 BCJ2 过滤器（0x03 03 01 1B，4 个打包流），绘匣暂不支持。请用 7-Zip 重新压缩为 LZMA2。")
        }
        // 其余受支持的编码器都是 1 进 1 出；这样每条编码器的输入/输出流编号就能直接当代号用。
        guard coders.allSatisfy({ $0.inCount == 1 && $0.outCount == 1 }) else {
            throw EkiError("7z 使用了多输入/多输出编码器，绘匣暂不支持")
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
            throw EkiError("7z 使用了多输入流编码（如 BCJ2），绘匣暂不支持")
        }
        guard packIndex < packs.count else { throw EkiError("7z 压缩流和目录对不上") }
        let pack = packs[packIndex]
        packIndex += 1

        // 打包流是「没有被任何绑定对当作输入」的那个输入流。
        // 从它出发沿着绑定对走（输出 -> 被它喂的输入），走出来的顺序就是解码顺序：
        // 7-Zip 加密包先解 AES 再解压缩，过滤器排在解压之后，所以链头是打包流那一段。
        let boundInputs = Set(pairs.map { $0.inIndex })
        guard let packedInput = (0..<inTotal).first(where: { !boundInputs.contains($0) }) else {
            throw EkiError("7z 的绑定对损坏")
        }
        var chain: [(coder: CoderInfo, outputIndex: Int)] = []
        var inputIndex = packedInput
        var steps = 0
        while true {
            guard inputIndex >= 0, inputIndex < coderCount else { throw EkiError("7z 的绑定对损坏") }
            chain.append((coders[inputIndex], inputIndex)) // 1 进 1 出：第 i 个编码器的输入流和输出流编号都是 i
            steps += 1
            if steps > coderCount { throw EkiError("7z 的编码链有环，绘匣暂不支持") }
            if let pair = pairs.first(where: { $0.outIndex == inputIndex }) {
                inputIndex = pair.inIndex
            } else {
                break
            }
        }
        guard chain.count == coderCount else { throw EkiError("7z 的编码链有分支，绘匣暂不支持") }
        let finalOutputIndex = chain[chain.count - 1].outputIndex

        // 把链上的编码器 ID 翻译成绘匣认识的种类；不认识时抛带 16 进制 ID 的具体错误。
        var decodedCoders: [Coder] = []
        for item in chain {
            let kind = try SevenZipExtractor.coderKind(item.coder.codec, props: item.coder.props)
            var aes: AesInfo?
            if case .aes = kind {
                aes = try AesInfo(props: item.coder.props)
            }
            decodedCoders.append(Coder(kind: kind, props: item.coder.props, aes: aes, outputIndex: item.outputIndex))
        }
        if decodedCoders.filter({ $0.aes != nil }).count > 1 {
            throw EkiError("这个 7z 使用了多重加密，绘匣暂不支持")
        }
        return Folder(index: index, coders: decodedCoders, outputSizes: [], packOffset: pack.offset, packSize: pack.size, unpackSize: 0, substreamSizes: [], outputCount: outTotal, finalOutputIndex: finalOutputIndex)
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

fileprivate extension SevenZipExtractor {
    // 7z 编码器 ID -> 种类。只有这里认识的才会进入解码链，其余一律抛出带 16 进制 ID 的错误。
    static func coderKind(_ codec: Data, props: Data) throws -> CoderKind {
        if codec == sevenZipAESCodecID { return .aes }
        switch [UInt8](codec) {
        case [0x00]:
            return .copy
        case [0x03, 0x01, 0x01]:
            return .lzma
        case [0x21]:
            return .lzma2
        case [0x03, 0x04, 0x01]:
            return .ppmd
        case [0x03, 0x03, 0x01, 0x03]:
            return .bcjX86
        case [0x03]:
            // 7z 的 Delta 属性 1 字节：距离 = props[0] + 1（7-Zip 的 props 存的是距离减 1）。
            guard props.count == 1 else { throw EkiError("7z 的 Delta 过滤器属性长度不对（应为 1 字节）") }
            return .delta(distance: Int(props[0]) + 1)
        case [0x03, 0x03, 0x01, 0x1B]:
            throw EkiError("这个 7z 使用了 BCJ2 过滤器（0x03 03 01 1B，4 个打包流），绘匣暂不支持。请用 7-Zip 重新压缩为 LZMA2。")
        default:
            let hex = codec.map { String(format: "%02X", $0) }.joined(separator: " ")
            if let name = knownCoderName(codec) {
                throw EkiError("不支持的压缩方式 0x\(hex)（\(name)）。请用 7-Zip 另存为 LZMA2、不要加密。")
            }
            throw EkiError("不支持的压缩方式 0x\(hex)（可能是 PPMd / BCJ2 / ARM / PPC / IA64 / SPARC 等过滤器，或别的编码器）。请用 7-Zip 另存为 LZMA2、不要加密。")
        }
    }

    static func knownCoderName(_ codec: Data) -> String? {
        switch [UInt8](codec) {
        case [0x03, 0x03, 0x05, 0x01]: return "ARM 分支过滤器"
        case [0x03, 0x03, 0x07, 0x01]: return "ARMThumb 分支过滤器"
        case [0x03, 0x03, 0x02, 0x05]: return "PowerPC 分支过滤器"
        case [0x03, 0x03, 0x04, 0x01]: return "IA64 分支过滤器"
        case [0x03, 0x03, 0x08, 0x05]: return "SPARC 分支过滤器"
        case [0x04, 0x01, 0x08]: return "Deflate 压缩"
        case [0x04, 0x02, 0x02]: return "BZip2 压缩"
        case [0x03, 0x01, 0x04]: return "LZMA 变体"
        default: return nil
        }
    }
}
