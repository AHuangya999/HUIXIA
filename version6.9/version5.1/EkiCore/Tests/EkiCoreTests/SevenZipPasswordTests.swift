// 7z 加密包实例测试。夹具由 /tmp/make_7z_fixture.py 用 Python 3 的 lzma + cryptography
// 按 7-Zip / py7zr 的格式手写生成：LZMA2 压缩 + AES-256-CBC 加密（SHA-256 密钥派生，cycles=19）。
// 覆盖：正确密码解出原文、错误密码抛出 incorrect == true、没给密码抛出 incorrect == false、
// 目录头也被加密的包（0x17 的 streams 里有 AES），以及两种绑定对记法（coder 列表顺序相反）。
import XCTest
import EkiCore

final class SevenZipPasswordTests: XCTestCase {
    // 夹具密码故意带中文，顺带验证密码按 UTF-16LE 取字节（和 py7zr calculate_key 一致）。
    private let password = "绘匣-7z-password"
    private let fileName = "blob.txt"

    // encrypted.7z：coder 列表 [AES, LZMA2]，绑定对 (1, 0)，打包流是 AES 密文。
    private let encryptedBase64 = "N3q8ryccAAQ21kKGQAAAAAAAAABcAAAAAAAAAFwVeQrtn/fEvX0BNYRKREy23zlX/7G0m5dSRl/pA4nerZw004RsPblMNNb8Iglk9Ry6bqjzFV+4FiRyLCB+x3nYZ6OqAQQGAAEJQAAHCwEAAiQG8QcBItP/ABEiM0RVZneImaq7zN3u///u3cy7qpmId2ZVRDMiEQAhIQEAAQAMPYu4AAgAAAUBERMAYgBsAG8AYgAuAHQAeAB0AAAAAAA="
    // encrypted_mirror.7z：同一张解码图的另一种写法，coder 列表 [LZMA2, AES]，绑定对 (0, 1)。
    private let mirrorBase64 = "N3q8ryccAATTQBaeQAAAAAAAAABcAAAAAAAAAK8KenDtn/fEvX0BNYRKREy23zlX/7G0m5dSRl/pA4nerZw004RsPblMNNb8Iglk9Ry6bqjzFV+4FiRyLCB+x3nYZ6OqAQQGAAEJQAAHCwEAAiEhAQAkBvEHASLT/wARIjNEVWZ3iJmqu8zd7v//7t3Mu6qZiHdmVUQzIhEAAAEMi7g9AAgAAAUBERMAYgBsAG8AYgAuAHQAeAB0AAAAAAA="
    // encrypted_header.7z：目录头本身也被 AES 加密（0x17 的文件夹只有一层 AES），主数据仍是 AES+LZMA2。
    private let headerEncryptedBase64 = "N3q8ryccAAQXdIQ/oAAAAAAAAAAqAAAAAAAAAOdmYojtn/fEvX0BNYRKREy23zlX/7G0m5dSRl/pA4nerZw004RsPblMNNb8Iglk9Ry6bqjzFV+4FiRyLCB+x3nYZ6OqNaOMwOArx0ePTk817gipA4SeRZuMts8xS7Hsd5i5xeebPac8eq+ESK8DjT1Otq98GiH9ZoL13c9ykabClmW4SRqE+7qqhaoiOO/lSwCk+qGPVfzv3bE3TRiUTxi0L8vhFwZAAQlgAAcLAQABJAbxBwESUw8BI0VniavN7/7cuph2VDIQDFwACAAA"

    func testEncryptedLzma2AESExtractsWithCorrectPassword() throws { // 正确密码：解开 AES 后再 LZMA2，内容逐字节一致
        let data = try extract(self.encryptedBase64, name: "encrypted.7z", password: password)
        XCTAssertEqual(data, expectedPayload)
    }

    func testEncryptedArchiveRejectsWrongPassword() throws { // 错误密码：7z 没有校验字节，靠解压失败判定，incorrect == true
        let root = try makeTemp()
        let archive = try writeArchive(encryptedBase64, name: "encrypted.7z", in: root)
        assertPasswordRequired(archive: archive, password: "wrong-password", incorrect: true)
    }

    func testEncryptedArchiveAsksPasswordWhenMissing() throws { // 没给密码：第一次索要，incorrect == false
        let root = try makeTemp()
        let archive = try writeArchive(encryptedBase64, name: "encrypted.7z", in: root)
        assertPasswordRequired(archive: archive, password: nil, incorrect: false)
        assertPasswordRequired(archive: archive, password: "", incorrect: false) // 空串同样当作没给
    }

    func testHeaderEncryptedArchiveNeedsAndAcceptsPassword() throws { // 目录头加密：先解密目录再解析
        let data = try extract(headerEncryptedBase64, name: "encrypted_header.7z", password: password)
        XCTAssertEqual(data, expectedPayload)
        let root = try makeTemp()
        let archive = try writeArchive(headerEncryptedBase64, name: "encrypted_header.7z", in: root)
        assertPasswordRequired(archive: archive, password: nil, incorrect: false) // 目录头就要密码
        assertPasswordRequired(archive: archive, password: "wrong-password", incorrect: true) // 目录头解出乱码
    }

    func testBothBindPairNotationsExtractTheSameContent() throws { // 绑定对方向由「打包流 = 未被绑定的输入流」决定，与 coder 列表顺序无关
        let real = try extract(encryptedBase64, name: "encrypted.7z", password: password)
        let mirror = try extract(mirrorBase64, name: "encrypted_mirror.7z", password: password)
        XCTAssertEqual(real, expectedPayload)
        XCTAssertEqual(mirror, expectedPayload)
        XCTAssertEqual(real, mirror)
    }

    // 夹具的明文：Python 端是 (b"hello-7z-aes-encrypted-payload\n" * 120)[:3000]
    private var expectedPayload: Data {
        let line = Data("hello-7z-aes-encrypted-payload\n".utf8)
        var data = Data()
        while data.count < 3000 { data.append(line) }
        return Data(data.prefix(3000))
    }

    private func extract(_ base64: String, name: String, password: String?) throws -> Data {
        let root = try makeTemp()
        let archive = try writeArchive(base64, name: name, in: root)
        let output = root.appendingPathComponent("out", isDirectory: true)
        try SevenZipExtractor.extract(from: archive, to: output, password: password)
        return try Data(contentsOf: output.appendingPathComponent(fileName))
    }

    private func writeArchive(_ base64: String, name: String, in root: URL) throws -> URL {
        let archive = root.appendingPathComponent(name)
        let data = try XCTUnwrap(Data(base64Encoded: base64), "测试夹具不是合法的 base64")
        try data.write(to: archive)
        return archive
    }

    private func assertPasswordRequired(archive: URL, password: String?, incorrect: Bool, line: UInt = #line) {
        let output = archive.deletingLastPathComponent().appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        XCTAssertThrowsError(try SevenZipExtractor.extract(from: archive, to: output, password: password), line: line) { error in
            guard let failure = error as? ArchivePasswordRequired else {
                return XCTFail("期望 ArchivePasswordRequired，实际抛的是 \(error)", line: line)
            }
            XCTAssertEqual(failure.incorrect, incorrect, line: line)
            XCTAssertEqual(failure.archiveName, archive.lastPathComponent, line: line)
        }
    }

    private func makeTemp() throws -> URL { // 建 temporaryDirectory/eki-7z-password-<UUID>/，测试结束删除
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-7z-password-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
