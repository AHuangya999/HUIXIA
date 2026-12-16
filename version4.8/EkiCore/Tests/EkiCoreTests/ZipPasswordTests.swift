// 加密 zip 的实例测试：两份夹具由 /tmp/make_zip_fixtures.py 手工拼成（zipfile 写不了加密包），
// 再用 base64 内嵌进来，测试不联网、不依赖系统 unzip。覆盖 ZipCrypto 和 WinZip AES 两条解密路径。
// 每个夹具都测三种情况：密码正确解出原文、密码错误抛 incorrect=true、没给密码抛 incorrect=false 且不写出文件。
import XCTest
@testable import EkiCore

final class ZipPasswordTests: XCTestCase { // 只测 ZipExtractor 的密码入口，不碰导入流程的其他步骤
    // 传统 ZipCrypto 夹具，密码 sakura-123：stored、deflate、带数据描述符（校验字节走 DOS 时间）各一条。
    // 由 Python 生成：本地头 + 中央目录 + EOCD 都是手工拼的，压缩大小把 12 字节加密头算进去了。
    private static let zipCryptoBase64 = "UEsDBBQAAQgAAABgIVCNKsO+JwAAABsAAAAKAAAAR2FtZS8wLnR4dAq6Pw+au//vu6PzVXQSSyZlqhich3gdEsGm2YNwjmfR" +
        "UUc3d0fK4lBLAwQUAAEICAAAYCFQl83BkD8AAABIAQAADQAAAEdhbWUvbm90ZS50eHQ+lDEFo6HcWfLniWHBNxRGO5MfL77K" +
        "C8/DGndG2w3K0KqpGeDsby1t1Rbg0io2ihy3Cye5IZC04fA+rWmdm1JQSwMEFAAJCAAAAGAhUAAAAAAAAAAAAAAAABMAAABH" +
        "YW1lL2Rlc2NyaXB0b3IudHh0ysdHHihk3JciIsScA/4eNbot0tiGGt2C+RPquFcwYElvMBWJ1BvIgwf8WImtKitdabIf/zTv" +
        "vRkE7JDNebBb2qvVC9sEAVBLBwhxZsbeOgAAADoAAABQSwECFAMUAAEIAAAAYCFQjSrDvicAAAAbAAAACgAAAAAAAAAAAAAA" +
        "pIEAAAAAR2FtZS8wLnR4dFBLAQIUAxQAAQgIAABgIVCXzcGQPwAAAEgBAAANAAAAAAAAAAAAAACkgU8AAABHYW1lL25vdGUu" +
        "dHh0UEsBAhQDFAAJCAAAAGAhUHFmxt5GAAAAOgAAABMAAAAAAAAAAAAAAKSBuQAAAEdhbWUvZGVzY3JpcHRvci50eHRQSwUG" +
        "AAAAAAMAAwC0AAAAQAEAAAAA"

    // WinZip AES 夹具，密码 aes-256-pass：一条 AES-128 存储（version 2），一条 AES-256 deflate（version 1）。
    // 0x9901 extra 里写真实压缩方法，密文后面跟 10 字节 HMAC-SHA1。
    private static let aesBase64 = "UEsDBDMAAQhjAABgIVAAAAAAMQAAAB0AAAAOAAsAQUVTL3NlY3JldC50eHQBmQcAAgBBRQEAAKT8s4RSTd+3My/Cq9wd3zdl" +
        "SQUrQHDhK6hoommv0vp0yIBlQfjuYtbhLQx9Vc7M6/5QSwMEMwABCGMAAGAhUF4L9C9HAAAAmAEAAAwACwBBRVMvbm90ZS50" +
        "eHQBmQcAAQBBRQMIAOKMPByiH4NPhb4rst0JS77D5WSNO4ct/gHAe1zyeTqeyEmGoGQXvwuicmmfqi37F0wTZXeffRG9JnHu" +
        "Oc/1iLR+WGzQalOOUEsBAhQDMwABCGMAAGAhUAAAAAAxAAAAHQAAAA4ACwAAAAAAAAAAAKSBAAAAAEFFUy9zZWNyZXQudHh0" +
        "AZkHAAIAQUUBAABQSwECFAMzAAEIYwAAYCFQXgv0L0cAAACYAQAADAALAAAAAAAAAAAApIFoAAAAQUVTL25vdGUudHh0AZkH" +
        "AAEAQUUDCABQSwUGAAAAAAIAAgCMAAAA5AAAAAAA"

    func testZipCryptoWithCorrectPassword() throws { // 正确密码：三个条目都要和原文逐字节一致
        let root = try makeTemp()
        let zip = try makeFixture(Self.zipCryptoBase64, named: "zipcrypto.zip", in: root)
        let output = root.appendingPathComponent("out")
        try ZipExtractor.extract(from: zip, to: output, password: "sakura-123")
        XCTAssertEqual(try text(in: output, path: "Game/0.txt"), "夜灯下的存档：绘匣") // 方法 0 + CRC 高字节校验
        XCTAssertEqual(try text(in: output, path: "Game/note.txt"), String(repeating: "deflate 加密正文：こんにちは。", count: 8)) // 方法 8：先解密再 inflate
        XCTAssertEqual(try text(in: output, path: "Game/descriptor.txt"), "descriptor 条目，用 DOS 时间高字节做密码校验") // 数据描述符条目：校验走时间分支
    }

    func testZipCryptoWrongPasswordIsReportedAsIncorrect() throws { // 密码错误：必须抛 incorrect=true，且不能在磁盘上留下半截文件
        let root = try makeTemp()
        let zip = try makeFixture(Self.zipCryptoBase64, named: "zipcrypto.zip", in: root)
        let output = root.appendingPathComponent("out")
        assertPasswordError({ try ZipExtractor.extract(from: zip, to: output, password: "wrong-password") }, incorrect: true, archiveName: "zipcrypto.zip")
        XCTAssertEqual(files(in: output), []) // 第一条加密条目就失败了，不该解出任何文件
    }

    func testZipCryptoWithoutPasswordAsksBeforeExtracting() throws { // 没给密码：立刻抛 incorrect=false，目标目录都不该创建
        let root = try makeTemp()
        let zip = try makeFixture(Self.zipCryptoBase64, named: "zipcrypto.zip", in: root)
        let output = root.appendingPathComponent("out")
        assertPasswordError({ try ZipExtractor.extract(from: zip, to: output) }, incorrect: false, archiveName: "zipcrypto.zip")
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path)) // 预检发生在建目录之前，避免解到一半
    }

    func testWinZipAESWithCorrectPassword() throws { // 正确密码：AES-128 存储条目和 AES-256 deflate 条目都要解出来
        let root = try makeTemp()
        let zip = try makeFixture(Self.aesBase64, named: "winzipaes.zip", in: root)
        let output = root.appendingPathComponent("out")
        try ZipExtractor.extract(from: zip, to: output, password: "aes-256-pass")
        XCTAssertEqual(try text(in: output, path: "AES/secret.txt"), "AES-128 存储条目：绘匣") // salt 8 字节，CTR 解密后原样写
        XCTAssertEqual(try text(in: output, path: "AES/note.txt"), String(repeating: "AES-256 deflate 条目：绘匣。", count: 12)) // salt 16 字节，解密后再 inflate
    }

    func testWinZipAESWrongPasswordIsReportedAsIncorrect() throws { // 密码错误：先过不了 2 字节校验值，必须抛 incorrect=true
        let root = try makeTemp()
        let zip = try makeFixture(Self.aesBase64, named: "winzipaes.zip", in: root)
        let output = root.appendingPathComponent("out")
        assertPasswordError({ try ZipExtractor.extract(from: zip, to: output, password: "not-the-password") }, incorrect: true, archiveName: "winzipaes.zip")
        XCTAssertEqual(files(in: output), [])
    }

    func testWinZipAESWithoutPasswordAsksBeforeExtracting() throws { // 没给密码：同样在写文件之前就抛 incorrect=false
        let root = try makeTemp()
        let zip = try makeFixture(Self.aesBase64, named: "winzipaes.zip", in: root)
        let output = root.appendingPathComponent("out")
        assertPasswordError({ try ZipExtractor.extract(from: zip, to: output) }, incorrect: false, archiveName: "winzipaes.zip")
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: - 夹具与断言辅助

    private func makeTemp() throws -> URL { // 建 temporaryDirectory/eki-zip-password-<UUID>/，测试结束删除
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-zip-password-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) } // 清理失败不影响断言
        return url
    }

    private func makeFixture(_ base64: String, named name: String, in root: URL) throws -> URL { // 把内嵌的 base64 还原成 .zip 文件
        let data = try XCTUnwrap(Data(base64Encoded: base64), "内嵌的 \(name) 夹具 base64 已损坏")
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func text(in root: URL, path: String) throws -> String { // 读解出来的文件，按 UTF-8 比较原文
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func files(in root: URL) -> [String] { // 递归列出已经写出的普通文件名，用来确认失败时没留下半截产物
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var names: [String] = []
        for case let url as URL in enumerator {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory != true { names.append(url.lastPathComponent) }
        }
        return names.sorted()
    }

    private func assertPasswordError(_ operation: () throws -> Void, incorrect: Bool, archiveName: String, file: StaticString = #filePath, line: UInt = #line) { // 统一检查 ArchivePasswordRequired 的两个字段
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            guard let passwordError = error as? ArchivePasswordRequired else {
                return XCTFail("应当抛 ArchivePasswordRequired，实际是：\(error)", file: file, line: line)
            }
            XCTAssertEqual(passwordError.incorrect, incorrect, file: file, line: line)
            XCTAssertEqual(passwordError.archiveName, archiveName, file: file, line: line)
        }
    }
}
