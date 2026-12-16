// 解 zip：中央目录在文件尾而不在文件头，所以先从末尾找 EOCD，再用里面的偏移回头读目录。
// 普通字段装不下时（单文件超过 4 GiB，或条目超过 65535）改读 zip64；支持存储、deflate、以及加密包。
// 加密分两种：通用位 bit 0 置位的是传统 ZipCrypto；压缩方法 99 的是 WinZip AES（参数藏在 0x9901 extra）。
// 解压前拒绝绝对路径和 `..`，避免压缩包把文件写到目标目录外面。
import Foundation

public enum ZipExtractor { // 把 zip 解到目标目录；不依赖系统 unzip，便于在 iPad 上按条目报进度
    public static func extract(from zipURL: URL, to destination: URL, password: String? = nil, isCancelled: () -> Bool = { false }, progress: (ImportProgress) -> Void = { _ in }) throws { // 先读中央目录得到全部条目，再逐个解到 destination
        let file = try FileSlice(zipURL) // 只记大小，不把整个 zip 读进内存
        let directory = try centralDirectory(in: file) // 从文件尾定位 EOCD，得到每个条目的本地头偏移
        // 有一条加密条目却没给密码：在写任何文件之前就抛，避免解到一半才弹输入框。
        if password == nil, directory.entries.contains(where: { $0.encrypted || $0.method == 99 }) {
            throw ArchivePasswordRequired(archiveName: zipURL.lastPathComponent, incorrect: false)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        if directory.entries.isEmpty { return } // 空包不是错误，调用方自己决定要不要提示
        for (index, entry) in directory.entries.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") } // 每个条目前检查，避免解到一半无法停
            let name = entry.name
            if name.isEmpty || name.hasPrefix("__MACOSX/") || name.hasSuffix(".DS_Store") { continue } // 跳过 macOS 打包垃圾，不当成游戏资源
            if Paths.rejected(name) { throw EkiError("压缩包包含不安全路径：\(name)") } // 路径穿越检查：绝对路径或 `..` 直接失败，不写出
            let target = destination.appendingPathComponent(Paths.sanitized(name)) // 再洗一次，去掉残留的 `.` 段
            if name.hasSuffix("/") { // 目录条目没有数据，只建文件夹
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) // 父目录可能没有单独的目录条目
                try extractEntry(entry, from: file, to: target, password: password, archiveName: zipURL.lastPathComponent) // 按方法 0 / 8 或加密方式把这一条写到 target
            }
            let fraction = Double(index + 1) / Double(directory.entries.count) // 按条目数而不是字节数估进度，避免单个大文件看起来卡住
            progress(ImportProgress(fraction: 0.08 + fraction * 0.72, message: "正在解压 \(target.lastPathComponent)")) // 0.08–0.80 留给解压，前后段是导入流程的其他步骤
        }
    }

    public static func isEncrypted(_ zipURL: URL) -> Bool { // 预检：先问密码，再进后台解压，避免界面上白等
        guard let file = try? FileSlice(zipURL), let directory = try? centralDirectory(in: file) else { return false }
        return directory.entries.contains { $0.encrypted || $0.method == 99 }
    }

    // 只读中央目录里的文件名，不解压正文。漫画按这个名单排序，再按需抽出单页。
    public static func entryNames(in zipURL: URL) throws -> [String] {
        let file = try FileSlice(zipURL)
        let directory = try centralDirectory(in: file)
        return directory.entries.map(\.name).filter { !$0.isEmpty && !$0.hasSuffix("/") }
    }

    // 抽出一条的原始字节。存储方式直接读，deflate 先落到临时文件再读回。加密包不在这里解。
    public static func entryData(named name: String, in zipURL: URL) throws -> Data {
        let file = try FileSlice(zipURL)
        let directory = try centralDirectory(in: file)
        guard let entry = directory.entries.first(where: { $0.name == name }) else {
            throw EkiError("压缩包里没有 \(name)")
        }
        if entry.encrypted || entry.method == 99 {
            throw EkiError("这个压缩包有密码，请先解开再放进「漫画」。")
        }
        if entry.uncompressedSize > 64 * 1024 * 1024 {
            throw EkiError("这一页太大")
        }
        let data = try payload(of: entry, from: file)
        if data.count > 64 * 1024 * 1024 { throw EkiError("这一页太大") }
        return data
    }

    private static func payload(of entry: Entry, from file: FileSlice) throws -> Data {
        let header = try file.read(offset: entry.localHeaderOffset, count: 30)
        guard try ByteOrder.u32(header, 0) == 0x0403_4B50 else { throw EkiError("zip 本地文件头损坏") }
        let nameLength = Int(try ByteOrder.u16(header, 26))
        let extraLength = Int(try ByteOrder.u16(header, 28))
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(nameLength + extraLength)
        switch entry.method {
        case 0:
            guard entry.compressedSize <= UInt64(Int.max) else { throw EkiError("这一页太大") }
            return try file.read(offset: dataOffset, count: Int(entry.compressedSize))
        case 8:
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("eki-zip-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            _ = try Inflate.rawFile(source: file.url, offset: dataOffset, length: entry.compressedSize, destination: tmp)
            return try Data(contentsOf: tmp)
        default:
            throw EkiError("暂不支持的 zip 压缩方式 \(entry.method)：\(entry.name)")
        }
    }

    struct Entry { // 中央目录里的一条：名字、压缩方法、两种长度、本地文件头偏移
        var name: String
        var method: UInt16 // 0=存储，8=deflate，99=WinZip AES；其他方法这里不支持
        var compressedSize: UInt64 // 加密条目也含加密头（ZipCrypto 12 字节，AES 含 salt/校验值/HMAC）
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64 // 指向本地文件头，不是压缩数据本身
        var encrypted: Bool // 通用标志 bit 0：这一条用了传统 ZipCrypto 加密
        var crc32: UInt32 // 校验密码用的 CRC 高字节（普通条目的校验值）
        var modTime: UInt16 // DOS 时间；带数据描述符的加密条目改用它的高字节做校验
        var aes: AESInfo? // method 99 时从 0x9901 extra 解出来的参数，nil 表示 extra 缺失或不认识
    }

    struct AESInfo { // WinZip AES 的加密参数：强度决定密钥长度，真实压缩方法也写在 extra 里
        var version: UInt16 // 1/2/3；只影响 CRC 字段有没有意义，解密流程相同
        var keySize: Int // 1/2/3 强度对应 16/24/32 字节
        var method: UInt16 // 真实压缩方法：0 存储，8 deflate
    }

    struct Directory { // 解析完的中央目录，只保留要解的条目
        var entries: [Entry]
    }

    static func centralDirectory(in file: FileSlice) throws -> Directory { // 从文件尾找 EOCD。zip 允许前面有杂数据，目录偏移只写在尾记录里
        let tailCount = min(file.size, 22 + 65_535 + 128) // EOCD 固定 22 字节，注释最长 65535；多读 128 是为了带上前面的 zip64 定位器
        let tail = try file.read(offset: file.size - tailCount, count: Int(tailCount)) // 只读尾部，不扫描整个压缩包
        guard let eocd = lastSignature(tail, [0x50, 0x4B, 0x05, 0x06]) else { // 魔数 PK\x05\x06；从尾往前找，避免注释里的偶合字节抢先命中
            throw EkiError("这不是有效的 zip 压缩包")
        }
        let eocdAbs = file.size - tailCount + UInt64(eocd) // EOCD 在整个文件中的绝对偏移
        var entryCount = UInt64(try ByteOrder.u16(tail, eocd + 10)) // EOCD+10：本盘条目数，普通 zip 只有 16 位
        var cdSize = UInt64(try ByteOrder.u32(tail, eocd + 12)) // EOCD+12：中央目录字节数
        var cdOffset = UInt64(try ByteOrder.u32(tail, eocd + 16)) // EOCD+16：中央目录起点；这就是必须先读文件尾的原因
        if cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF || entryCount == 0xFFFF { // 32/16 位字段放不下时规范要求填全 1，真实值在 zip64
            guard eocd >= 20 else { throw EkiError("zip64 目录不完整") } // 定位器在 EOCD 前 20 字节，尾部被截断就读不到
            let locator = eocd - 20 // zip64 EOCD 定位器紧挨在 EOCD 前面
            let signature = try ByteOrder.u32(tail, locator)
            guard signature == 0x0706_4B50 else { throw EkiError("找不到 zip64 目录") } // 字节 PK\x06\x07，小端读出来是 0x07064B50
            let z64Offset = try ByteOrder.u64(tail, locator + 8) // 定位器+8：zip64 EOCD 的 64 位绝对偏移
            let z64 = try file.read(offset: z64Offset, count: 56) // zip64 EOCD 固定头至少 56 字节
            guard try ByteOrder.u32(z64, 0) == 0x0606_4B50 else { throw EkiError("zip64 目录损坏") } // 魔数 PK\x06\x06
            entryCount = try ByteOrder.u64(z64, 32) // zip64 EOCD+32：64 位条目数
            cdSize = try ByteOrder.u64(z64, 40) // +40：中央目录长度
            cdOffset = try ByteOrder.u64(z64, 48) // +48：中央目录偏移，可能远超 4 GiB
        }
        guard cdSize < 512 * 1024 * 1024 else { throw EkiError("zip 目录过大") } // 拒绝把几百 MB 的“目录”一次读进内存，多半是损坏偏移
        let cd = try file.read(offset: cdOffset, count: Int(cdSize)) // 按尾记录给出的偏移整段读入中央目录
        var cursor = 0
        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(entryCount, 100_000))) // 预留有上限，坏的条目数不会一次分配出天文数字
        while cursor + 46 <= cd.count, entries.count < Int(entryCount) { // 每条中央目录头固定 46 字节，后面才是变长名字
            let signature = try ByteOrder.u32(cd, cursor)
            if signature != 0x0201_4B50 { break } // 魔数 PK\x01\x02；对不上就停，避免把注释或下一条尾记录当条目
            let flags = try ByteOrder.u16(cd, cursor + 8) // 通用标志；bit 0 加密，bit 11 文件名是 UTF-8
            let method = try ByteOrder.u16(cd, cursor + 10) // 压缩方法：0 存储，8 deflate，99 WinZip AES
            let modTime = try ByteOrder.u16(cd, cursor + 12) // +12：DOS 时间，带数据描述符的加密条目用它做校验
            let crc32 = try ByteOrder.u32(cd, cursor + 16) // +16：CRC32，加密条目也用它确认密码
            var compressed = UInt64(try ByteOrder.u32(cd, cursor + 20)) // +20：压缩后大小，全 1 表示去 zip64 extra 读
            var uncompressed = UInt64(try ByteOrder.u32(cd, cursor + 24)) // +24：原始大小
            let nameLength = Int(try ByteOrder.u16(cd, cursor + 28)) // +28：文件名字节数
            let extraLength = Int(try ByteOrder.u16(cd, cursor + 30)) // +30：扩展字段长度，zip64 和 AES 参数都在这里
            let commentLength = Int(try ByteOrder.u16(cd, cursor + 32)) // +32：注释长度，跳过它才能对齐下一条
            var localOffset = UInt64(try ByteOrder.u32(cd, cursor + 42)) // +42：本地文件头偏移，全 1 时同样在 zip64 extra
            let nameStart = cursor + 46 // 固定头结束，文件名从此开始
            let nameEnd = nameStart + nameLength
            let extraEnd = nameEnd + extraLength
            guard extraEnd + commentLength <= cd.count else { throw EkiError("zip 目录损坏") } // 变长字段越过目录缓冲区，这条记录被截断
            let nameData = cd.subdata(in: nameStart..<nameEnd)
            let extraData = cd.subdata(in: nameEnd..<extraEnd) // 一整段 extra，下面按 id 找 zip64 和 AES
            if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF { // 只有仍是全 1 的字段才用 extra 覆盖，不能无条件读
                let values = zip64Extra(extraData, compressed: compressed, uncompressed: uncompressed, offset: localOffset)
                compressed = values.compressed
                uncompressed = values.uncompressed
                localOffset = values.offset
            }
            // 方法 99 的条目必须靠 0x9901 extra 才能知道真实压缩方法和密钥长度；普通条目不用解析。
            let aes = method == 99 ? aesInfo(in: extraData) : nil
            let name = TextCodec.decodeFilename(nameData, utf8Flag: flags & (1 << 11) != 0) // bit 11：文件名按 UTF-8，否则再猜 Shift-JIS/GB18030
            entries.append(Entry(name: name, method: method, compressedSize: compressed, uncompressedSize: uncompressed, localHeaderOffset: localOffset, encrypted: flags & 1 != 0, crc32: crc32, modTime: modTime, aes: aes))
            cursor = extraEnd + commentLength // 跳过扩展和注释，下一条头从这里开始
            _ = eocdAbs // 绝对偏移已算出，当前解析路径不再使用它
        }
        return Directory(entries: entries)
    }

    private static func extractEntry(_ entry: Entry, from file: FileSlice, to destination: URL, password: String?, archiveName: String) throws { // 用本地文件头算出数据起点再解；中央目录偏移后面还有文件名和 extra
        let header = try file.read(offset: entry.localHeaderOffset, count: 30) // 本地文件头固定 30 字节
        guard try ByteOrder.u32(header, 0) == 0x0403_4B50 else { throw EkiError("zip 本地文件头损坏") } // 魔数 PK\x03\x04，对不上说明中央目录偏移错了
        let nameLength = Int(try ByteOrder.u16(header, 26)) // 本地头+26：文件名长度，必须以本地头为准，不能沿用中央目录的长度
        let extraLength = Int(try ByteOrder.u16(header, 28)) // +28：本地 extra 长度
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(nameLength + extraLength) // 压缩数据从本地头、文件名、extra 之后开始
        if entry.method == 99 { // WinZip AES：数据布局和普通条目不同，先按 extra 里的真实方法解出明文
            guard let password else { throw ArchivePasswordRequired(archiveName: archiveName, incorrect: false) } // 入口已拦过，这里只是防御
            try extractAES(entry, from: file, dataOffset: dataOffset, password: password, archiveName: archiveName, to: destination)
            return
        }
        if entry.encrypted { // 传统 ZipCrypto：前 12 字节是加密头，用它的最后一个字节校验密码
            guard let password else { throw ArchivePasswordRequired(archiveName: archiveName, incorrect: false) } // 同上，防止绕过入口直接调用内部方法
            try extractZipCrypto(entry, from: file, dataOffset: dataOffset, password: password, archiveName: archiveName, to: destination)
            return
        }
        switch entry.method {
        case 0: // 方法 0：存储，原样拷贝 compressedSize 字节
            try file.copyRange(offset: dataOffset, count: entry.compressedSize, to: destination)
        case 8: // 方法 8：raw deflate，没有 zlib 头
            _ = try Inflate.rawFile(source: file.url, offset: dataOffset, length: entry.compressedSize, destination: destination)
        default:
            throw EkiError("暂不支持的 zip 压缩方式 \(entry.method)：\(entry.name)") // 方法 12（bzip2）等明确拒绝，避免解出垃圾
        }
    }

    // MARK: - 传统 ZipCrypto

    private static func extractZipCrypto(_ entry: Entry, from file: FileSlice, dataOffset: UInt64, password: String, archiveName: String, to destination: URL) throws { // PKWARE 传统加密：12 字节加密头 + 逐个字节解密后的压缩数据
        guard entry.method == 0 || entry.method == 8 else { // 加密数据解出来之后仍要按原始方法处理
            throw EkiError("暂不支持的 zip 加密压缩方式 \(entry.method)：\(entry.name)")
        }
        guard entry.compressedSize >= 12 else { throw EkiError("加密条目长度异常：\(entry.name)") } // 连 12 字节加密头都放不下
        var cipher = ZipCrypto(password: password) // 密码先推进一遍密钥状态，然后才开始解字节
        let headerPlain = cipher.decrypt(try file.read(offset: dataOffset, count: 12)) // 解密这 12 字节，最后一个字节是校验值
        // 校验值：普通条目是 CRC32 的高字节；带数据描述符（bit 3）的条目是 DOS 时间的高字节。两种都接受。
        let checkByte = headerPlain[11]
        let crcCheck = UInt8(truncatingIfNeeded: entry.crc32 >> 24)
        let timeCheck = UInt8(truncatingIfNeeded: entry.modTime >> 8)
        guard checkByte == crcCheck || checkByte == timeCheck else {
            throw ArchivePasswordRequired(archiveName: archiveName, incorrect: true) // 校验字节对不上：密码错了
        }
        let payloadLength = entry.compressedSize - 12 // 加密头之后才是真正的压缩数据（对 stored 就是原文）
        let payloadOffset = dataOffset + 12
        if entry.method == 0 { // 存储：解密结果就是原文，边解边写，避免大文件整个进内存
            try decryptZipCryptoToFile(cipher: &cipher, from: file, offset: payloadOffset, length: payloadLength, to: destination)
        } else { // deflate：inflate 只能从文件读，所以先解密到临时文件，解压完再删
            let temp = temporaryFile()
            defer { try? FileManager.default.removeItem(at: temp) }
            try decryptZipCryptoToFile(cipher: &cipher, from: file, offset: payloadOffset, length: payloadLength, to: temp)
            _ = try Inflate.rawFile(source: temp, offset: 0, length: payloadLength, destination: destination)
        }
    }

    private static func decryptZipCryptoToFile(cipher: inout ZipCrypto, from file: FileSlice, offset: UInt64, length: UInt64, to destination: URL) throws { // 分块解密并写文件，密钥状态跨块延续
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var cursor = offset
        var remaining = length
        while remaining > 0 {
            let chunk = min(remaining, 1_048_576) // 每次最多 1 MiB，控制内存峰值
            let encrypted = try file.read(offset: cursor, count: Int(chunk))
            try output.write(contentsOf: cipher.decrypt(encrypted))
            cursor += UInt64(encrypted.count)
            remaining -= UInt64(encrypted.count) // 按实际解出的长度扣减，短读不会死循环
        }
    }

    private struct ZipCrypto { // 三个 32 位密钥；密码、加密头、正文都会推进它们，所以解密必须从头按顺序走
        private var key0: UInt32 = 0x1234_5678
        private var key1: UInt32 = 0x2345_6789
        private var key2: UInt32 = 0x3456_7890

        init(password: String) {
            for byte in Data(password.utf8) { update(byte) } // 密码按 UTF-8 字节参与运算，这是各平台打包器的实际做法
        }

        mutating func decrypt(_ data: Data) -> Data { // 逐字节解密；每解出一个明文字节都要用它推进密钥
            var output = [UInt8](repeating: 0, count: data.count)
            for (index, byte) in data.enumerated() {
                let temp = (key2 | 2) & 0xFFFF // 取 key2 低 16 位，最低位强制为 1
                let streamByte = UInt8(truncatingIfNeeded: ((temp &* (temp ^ 1)) >> 8) & 0xFF) // 由 key2 算出这一字节的密钥流
                let plain = byte ^ streamByte
                update(plain) // 注意推进用的是明文，不是密文
                output[index] = plain
            }
            return Data(output)
        }

        private mutating func update(_ byte: UInt8) { // 和 zip 的 CRC32 共用一张表；key1 做线性同余，key2 再混入 key1 的高字节
            key0 = (key0 >> 8) ^ Crypto.crcTable[Int((key0 ^ UInt32(byte)) & 0xFF)]
            key1 = key1 &+ (key0 & 0xFF)
            key1 = (key1 &* 134_775_813) &+ 1
            key2 = (key2 >> 8) ^ Crypto.crcTable[Int((key2 ^ (key1 >> 24)) & 0xFF)]
        }
    }

    // MARK: - WinZip AES

    private static func extractAES(_ entry: Entry, from file: FileSlice, dataOffset: UInt64, password: String, archiveName: String, to destination: URL) throws { // WinZip AES：salt + 2 字节校验值 + AES-CTR 密文 + 10 字节 HMAC-SHA1
        guard let aes = entry.aes else { throw EkiError("zip AES 条目缺少 0x9901 加密信息：\(entry.name)") } // 没有 extra 就不知道密钥长度和真实压缩方法
        guard aes.method == 0 || aes.method == 8 else { throw EkiError("暂不支持的 zip AES 压缩方式 \(aes.method)：\(entry.name)") }
        let keySize = aes.keySize
        let saltSize = keySize / 2 // 规范规定 salt 长度是密钥长度的一半：8 / 12 / 16
        let overhead = UInt64(saltSize + 2 + 10) // salt + 2 字节密码校验值 + 10 字节认证码
        guard entry.compressedSize >= overhead else { throw EkiError("zip AES 条目长度异常：\(entry.name)") }
        let saltAndVerifier = try file.read(offset: dataOffset, count: saltSize + 2)
        let salt = saltAndVerifier.prefix(saltSize)
        let storedVerifier = saltAndVerifier.suffix(2)
        // PBKDF2-SHA1 派生 2*keySize+2 字节：前 keySize 是 AES 密钥，接着 keySize 是 HMAC 密钥，最后 2 字节用来快速判断密码。
        let derived = Crypto.pbkdf2SHA1(password: Data(password.utf8), salt: Data(salt), rounds: 1000, length: 2 * keySize + 2)
        guard derived.count == 2 * keySize + 2 else { throw EkiError("zip AES 密钥派生失败：\(entry.name)") }
        let aesKey = Data(derived.prefix(keySize))
        let authKey = derived.subdata(in: keySize..<(2 * keySize))
        guard Data(derived.suffix(2)) == Data(storedVerifier) else {
            throw ArchivePasswordRequired(archiveName: archiveName, incorrect: true) // 校验值对不上：几乎可以断定密码错了
        }
        let cipherLength = entry.compressedSize - overhead
        guard cipherLength <= UInt64(Int.max) else { throw EkiError("zip AES 条目过大：\(entry.name)") }
        let cipherOffset = dataOffset + UInt64(saltSize + 2)
        let macOffset = dataOffset + entry.compressedSize - 10 // 最后 10 字节是 HMAC-SHA1 的前 10 字节
        let ciphertext = try file.read(offset: cipherOffset, count: Int(cipherLength))
        let storedMAC = try file.read(offset: macOffset, count: 10)
        // HMAC 覆盖全部密文；对不上按密码错误处理（也可能是包被改坏，但上层只需要知道「密码不对，再试」）。
        guard Data(Crypto.hmacSHA1(key: authKey, ciphertext).prefix(10)) == storedMAC else {
            throw ArchivePasswordRequired(archiveName: archiveName, incorrect: true)
        }
        if aes.method == 0 { // 存储：CTR 解出来就是原文，直接写目标
            try decryptAESCTRToFile(key: aesKey, ciphertext: ciphertext, to: destination)
        } else { // deflate：同样先落临时文件再 raw inflate
            let temp = temporaryFile()
            defer { try? FileManager.default.removeItem(at: temp) }
            try decryptAESCTRToFile(key: aesKey, ciphertext: ciphertext, to: temp)
            _ = try Inflate.rawFile(source: temp, offset: 0, length: cipherLength, destination: destination)
        }
    }

    private static func decryptAESCTRToFile(key: Data, ciphertext: Data, to destination: URL) throws { // WinZip AES 的 CTR：计数器块低 4 字节从 1 开始的小端计数，其余字节为 0
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var counter: UInt32 = 1
        var offset = 0
        while offset < ciphertext.count {
            var block = [UInt8](repeating: 0, count: 16) // 16 字节计数器块，高位全 0
            block[0] = UInt8(truncatingIfNeeded: counter)
            block[1] = UInt8(truncatingIfNeeded: counter >> 8)
            block[2] = UInt8(truncatingIfNeeded: counter >> 16)
            block[3] = UInt8(truncatingIfNeeded: counter >> 24)
            guard let stream = Crypto.aesECBEncryptBlock(key: key, block: Data(block)) else {
                throw EkiError("AES 解密失败")
            }
            let count = min(16, ciphertext.count - offset) // 最后一块可能不满 16 字节，只用密钥流的前几字节
            var chunk = [UInt8](repeating: 0, count: count)
            for index in 0..<count {
                chunk[index] = ciphertext[offset + index] ^ stream[index]
            }
            try output.write(contentsOf: Data(chunk))
            offset += count
            counter &+= 1 // 低 32 位回绕是 CTR 规范行为，大文件照常推进
        }
    }

    private static func aesInfo(in extra: Data) -> AESInfo? { // 在 extra 里找 id=0x9901 的 WinZip AES 记录
        var cursor = 0
        while cursor + 4 <= extra.count { // extra 头：2 字节 id + 2 字节长度
            let id = (try? ByteOrder.u16(extra, cursor)) ?? 0
            let size = Int((try? ByteOrder.u16(extra, cursor + 2)) ?? 0)
            let start = cursor + 4
            let end = start + size
            if end > extra.count { break } // 这条被截断，后面的也不能再信
            if id == 0x9901, size >= 7 { // 长度 7：版本、厂商 "AE"、强度、真实压缩方法
                let version = (try? ByteOrder.u16(extra, start)) ?? 0
                guard (1...3).contains(version) else { return nil } // 只认识 AE-1/2/3
                guard extra[start + 2] == 0x41, extra[start + 3] == 0x45 else { return nil } // 厂商标记必须是 "AE"
                let keySize: Int
                switch extra[start + 4] { // 强度 1/2/3 对应密钥 16/24/32 字节
                case 1: keySize = 16
                case 2: keySize = 24
                case 3: keySize = 32
                default: return nil // 未知强度，不能瞎猜密钥长度
                }
                let method = (try? ByteOrder.u16(extra, start + 5)) ?? 0 // +5：真实压缩方法 0 或 8
                return AESInfo(version: version, keySize: keySize, method: method)
            }
            cursor = end // 按声明长度跳到下一条 extra
        }
        return nil
    }

    private static func temporaryFile() -> URL { // 解密中转文件放系统临时目录，用完立即删，不污染目标游戏目录
        FileManager.default.temporaryDirectory.appendingPathComponent("eki-zip-\(UUID().uuidString).tmp")
    }

    private static func zip64Extra(_ extra: Data, compressed: UInt64, uncompressed: UInt64, offset: UInt64) -> (compressed: UInt64, uncompressed: UInt64, offset: UInt64) { // 在 extra 里找 id=0x0001，只替换仍是 0xFFFFFFFF 的字段
        var cursor = 0
        var compressed = compressed
        var uncompressed = uncompressed
        var offset = offset
        while cursor + 4 <= extra.count {
            let id = (try? ByteOrder.u16(extra, cursor)) ?? 0 // extra 头：2 字节 id + 2 字节长度
            let size = Int((try? ByteOrder.u16(extra, cursor + 2)) ?? 0)
            let start = cursor + 4
            let end = start + size
            if end > extra.count { break } // 这条 extra 被截断，后面的也不能再信
            if id == 0x0001 { // zip64 扩展：按未压缩、压缩、偏移的顺序，只出现那些溢出的字段
                var field = start
                if uncompressed == 0xFFFF_FFFF, field + 8 <= end { // 原字段是全 1 时，extra 里才有对应的 8 字节
                    uncompressed = (try? ByteOrder.u64(extra, field)) ?? uncompressed
                    field += 8
                }
                if compressed == 0xFFFF_FFFF, field + 8 <= end {
                    compressed = (try? ByteOrder.u64(extra, field)) ?? compressed
                    field += 8
                }
                if offset == 0xFFFF_FFFF, field + 8 <= end {
                    offset = (try? ByteOrder.u64(extra, field)) ?? offset // 64 位本地头偏移，普通 32 位字段装不下
                }
            }
            cursor = end // 按声明长度跳到下一条 extra，不能按固定 8 字节步进
        }
        return (compressed, uncompressed, offset)
    }

    private static func lastSignature(_ data: Data, _ signature: [UInt8]) -> Int? { // 从缓冲区末尾往前找 4 字节魔数，命中的是最后一条而不是注释里的偶合
        guard data.count >= signature.count else { return nil }
        var index = data.count - signature.count // 最后一个可能放下签名的位置
        while index >= 0 {
            if data[index] == signature[0], data[index + 1] == signature[1], data[index + 2] == signature[2], data[index + 3] == signature[3] { // 逐字节比 PK\x05\x06，避免端序读反
                return index
            }
            if index == 0 { break } // index 是 Int，减到 0 再减会下溢，必须先停
            index -= 1
        }
        return nil
    }
}
