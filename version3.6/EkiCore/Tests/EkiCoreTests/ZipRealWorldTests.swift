// 真实写入器写出的 zip 的回归测试：这一份是 bsdtar（libarchive）写出来的包。
// 它用了「数据描述符」写法（通用标志 bit 3），本地头里的压缩/原始大小是 0，真实大小只在中央目录里。
// 绘匣一直按中央目录取大小，所以这种包即使没加密也要能正确解出来。
import XCTest
@testable import EkiCore

final class ZipRealWorldTests: XCTestCase {
    // bsdtar -cf enc.zip --format zip 0.txt
    // 0.txt 内容：caption "真七"\n你好。@\nend\n
    private let libarchiveBase64 = "UEsDBBQACAAIABMBc10AAAAAAAAAAAAAAAAFACAAMC50eHR1eAsAAQT1AQAABAAAAABVVA0AB3a//Wp2v/1qdr/9aktOLCjJzM9TUHo+Z/6THc1KXE/2Lni6dO/jhiYHrtS8FC4AUEsHCLLO1qAjAAAAIAAAAFBLAQIUAxQACAAIABMBc12yztagIwAAACAAAAAFABgAAAAAAAAAAACkgQAAAAAwLnR4dHV4CwABBPUBAAAEAAAAAFVUBQABdr/9alBLBQYAAAAAAQABAEsAAAB2AAAAAAA="

    func testLibarchiveZipWithDataDescriptorExtracts() throws { // 大小只写在中央目录里，也要能解出正确内容
        let root = try makeTemp()
        let archive = root.appendingPathComponent("plain.zip")
        try Data(base64Encoded: libarchiveBase64)!.write(to: archive)
        let out = root.appendingPathComponent("out")
        try ZipExtractor.extract(from: archive, to: out) // 没加密，不需要密码
        let text = try String(contentsOf: out.appendingPathComponent("0.txt"), encoding: .utf8)
        XCTAssertTrue(text.contains("真七"), text)
    }

    private func makeTemp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-realzip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
