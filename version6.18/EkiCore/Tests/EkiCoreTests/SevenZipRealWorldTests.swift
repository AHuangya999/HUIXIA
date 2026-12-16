// 真实 7z 的回归测试：这一份是用 macOS 自带的 bsdtar（libarchive 3.8.2）写出来的真 7z，
// 不是我们手拼的夹具。它验证了「PackPos 是相对签名头之后 32 字节」这个真实格式口径，
// 也顺带覆盖真实头部里带 CRC、带未压缩大小等字段的情况。
import XCTest
@testable import EkiCore

final class SevenZipRealWorldTests: XCTestCase {
    // bsdtar -cf real.7z --format 7zip 0.txt
    // 0.txt 内容：caption "真七"\n你好。@\nend\n
    private let realArchiveBase64 = "N3q8ryccAAPJh6xDLQAAAAAAAABiAAAAAAAAAN0D5DIAMZhKaCMo3BcDqtpGJGYS6MKebcdO7hz1x2UQmJhDslBodW7NGrv//7OuAAABBAYAAQktAAcLAQABIwMBAQVdAACAAAwgAAgKAbLO1qAAAAUBEQ0AMAAuAHQAeAB0AAAAFAoBAD8HTztud90BEgoBAD8HTztud90BEwoBAG7+Tjtud90BFQYBACCApIEAAA=="

    func testBsdtarWrittenArchiveExtracts() throws { // 独立写入器写出的包也要能解，说明偏移语义和真实格式对上了
        let root = try makeTemp()
        let archive = root.appendingPathComponent("real.7z")
        try Data(base64Encoded: realArchiveBase64)!.write(to: archive)
        let out = root.appendingPathComponent("out")
        try SevenZipExtractor.extract(from: archive, to: out)
        let script = out.appendingPathComponent("0.txt")
        let text = try String(contentsOf: script, encoding: .utf8)
        XCTAssertTrue(text.contains("真七"), text)
    }

    // py7zr 1.1.3 真实写出的加密包（密码 nacht-1234）：验证 AES 属性、SHA-256 派生和绑定对图与真实实现一致。
    private let py7zrEncryptedBase64 = "N3q8ryccAAS3uuQNmQAAAAAAAAAUAAAAAAAAALFu+5eiF40rlYzmrwX5ayFvBn5ihcSCcPZ1jQDqcVLgPZ9Cg70B3dAfs/5g/GOdWZI4+3EBAGQBBAYAAQkwCgGIZK43AAcLAQACJAbxBwESUw9C/GF8qVtJitjCkbh2e8x1ISEBGAEADComAAgKAbMIZOYAAAUBEQ0AMAAuAHQAeAB0AAAAFAoBAJCaLatud90BFQYBACCAgIEAAAAXBjABCWkABwsBAAEhIQEYDGUAAA=="

    func testPy7zrEncryptedArchiveExtracts() throws {
        let root = try makeTemp()
        let archive = root.appendingPathComponent("py7zr-enc.7z")
        try Data(base64Encoded: py7zrEncryptedBase64)!.write(to: archive)
        let out = root.appendingPathComponent("out")
        try SevenZipExtractor.extract(from: archive, to: out, password: "nacht-1234")
        let text = try String(contentsOf: out.appendingPathComponent("0.txt"), encoding: .utf8)
        XCTAssertTrue(text.contains("真七密码"), text)
    }

    func testPy7zrEncryptedArchiveRejectsWrongPassword() throws {
        let root = try makeTemp()
        let archive = root.appendingPathComponent("py7zr-enc.7z")
        try Data(base64Encoded: py7zrEncryptedBase64)!.write(to: archive)
        XCTAssertThrowsError(try SevenZipExtractor.extract(from: archive, to: root.appendingPathComponent("bad"), password: "wrong")) { error in
            XCTAssertEqual((error as? ArchivePasswordRequired)?.incorrect, true) // 7z 没有校验字节，靠解压失败判定
        }
    }

    private func makeTemp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-real7z-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
