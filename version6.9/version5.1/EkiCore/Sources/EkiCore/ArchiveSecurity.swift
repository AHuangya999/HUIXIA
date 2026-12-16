// 加密压缩包共用的东西：需要密码时抛的错误，以及 AES、SHA-256、HMAC、PBKDF2 的薄封装。
// zip 的 ZipCrypto / WinZip AES 和 7z 的 AES-256 都从这里取原语，避免各写一份。
import Foundation
import CommonCrypto

// 解压时发现需要密码，就抛这个。上层据此弹出输入框，而不是当成「包坏了」。
public struct ArchivePasswordRequired: Error, LocalizedError, Equatable, Sendable {
    public let archiveName: String // 让界面知道是哪一份包在等密码
    public let incorrect: Bool // true = 上一次密码不对；false = 第一次索要

    public init(archiveName: String, incorrect: Bool = false) {
        self.archiveName = archiveName
        self.incorrect = incorrect
    }

    public var errorDescription: String? {
        incorrect ? "「\(archiveName)」的密码不对，再试一次。" : "「\(archiveName)」需要密码。"
    }
}

enum Crypto {
    static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            _ = CC_SHA256(raw.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest)
    }

    // 连续喂几段数据再做一次 SHA-256，7z 的密钥派生按 salt、密码、计数器顺序喂。
    static func sha256(parts: [Data]) -> Data {
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        for part in parts {
            part.withUnsafeBytes { raw in
                _ = CC_SHA256_Update(&context, raw.baseAddress, CC_LONG(part.count))
            }
        }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return Data(digest)
    }

    static func hmacSHA1(key: Data, _ data: Data) -> Data {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1), keyBytes.baseAddress, key.count, dataBytes.baseAddress, data.count, &mac)
            }
        }
        return Data(mac)
    }

    static func pbkdf2SHA1(password: Data, salt: Data, rounds: Int, length: Int) -> Data {
        var derived = [UInt8](repeating: 0, count: length)
        password.withUnsafeBytes { passBytes in
            salt.withUnsafeBytes { saltBytes in
                _ = CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                    password.count,
                    saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    UInt32(rounds),
                    &derived,
                    length
                )
            }
        }
        return Data(derived)
    }

    // AES-CBC 解密，不做补位（zip AES 和 7z 的密文长度本来就是 16 的倍数）。
    static func aesCBCDecrypt(key: Data, iv: Data, ciphertext: Data) -> Data? {
        guard !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0 else { return nil }
        var output = Data(count: ciphertext.count)
        let capacity = output.count // 先取出容量，闭包里再读 output.count 会触发独占访问冲突
        var moved = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                ciphertext.withUnsafeBytes { input in
                    output.withUnsafeMutableBytes { out in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            0, // 不加 PKCS#7
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            input.baseAddress,
                            ciphertext.count,
                            out.baseAddress,
                            capacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        output.removeSubrange(moved..<output.count)
        return output
    }

    // WinZip AES 用 CTR 模式，而 CTR 的计数器块要靠 AES 单块加密，这里补一个 ECB 单块原语。
    static func aesECBEncryptBlock(key: Data, block: Data) -> Data? {
        guard block.count == kCCBlockSizeAES128 else { return nil }
        var output = Data(count: block.count)
        let capacity = output.count // 同上：容量先在闭包外取好
        var moved = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            block.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { out in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        0,
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        input.baseAddress,
                        block.count,
                        out.baseAddress,
                        capacity,
                        &moved
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output
    }

    // zip 的 ZipCrypto 用的 CRC32 表。与 zlib 的 crc32 结果一致，但这里按单字节走，方便逐字节解密。
    static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 != 0 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
        }
        return value
    }

    static func crc32Update(_ crc: UInt32, byte: UInt8) -> UInt32 {
        (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xFF)]
    }
}
