// 7z 新压缩方式的实例测试。夹具不是手拼的，全部由本机 py7zr 1.1.3 真实写出：
// 生成脚本在 /tmp/make_7z_codec_fixtures.py，三个包共用同一份 payload.bin：
//   ppmd.7z      —— PPMd 单层（7z 编码器 0x03 04 01，属性 5 字节：order + 小端 memSize）
//   lzma2_x86.7z —— 先 x86(BCJ) 分支转换、再 LZMA2；7z 目录里的 coder 列表是反过来的 [LZMA2, BCJ]
//   ppmd_aes.7z  —— PPMd 压缩后再 AES-256-CBC 加密（目录头不加密，数据文件夹是 [AES, PPMd]）
// 覆盖：能解出原文、带过滤器时字节完全一致（BCJ 转换真的发生了）、AES 错误密码抛
// ArchivePasswordRequired(incorrect: true)、没给密码抛 incorrect == false。
import XCTest
import EkiCore

final class SevenZipCodecTests: XCTestCase {
    // 夹具密码故意带中文，顺带验证密码按 UTF-16LE 取字节（和 py7zr calculate_key 一致）。
    private let password = "绘匣-7z-codec"
    private let fileName = "payload.bin"

    // payload.bin：1024 字节的中日文文本 + 80 组 x86 call/jmp（E8/E9 …），共 1824 字节。
    // 后半段故意塞满分支指令，BCJ 过滤器一定会改写字节；解码时漏掉或做错过滤器都会和这里对不上。
    private let payloadBase64 = "57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUFBNZCAvIEJDSiB4ODYgLyBBRVMNCue7mOWMoyA3eiBjb2RlYyBmaXh0dXJlOiBMWk1BMiAvIFBQTWQgLyBCQ0ogeDg2IC8gQUVTDQrnu5jljKMgN3ogY29kZWMgZml4dHVyZTogTFpNQTIgLyBQUE1kIC8gQkNKIHg4NiAvIEFFUw0K57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUFBNZCAvIEJDSiB4ODYgLyBBRVMNCue7mOWMoyA3eiBjb2RlYyBmaXh0dXJlOiBMWk1BMiAvIFBQTWQgLyBCQ0ogeDg2IC8gQUVTDQrnu5jljKMgN3ogY29kZWMgZml4dHVyZTogTFpNQTIgLyBQUE1kIC8gQkNKIHg4NiAvIEFFUw0K57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUFBNZCAvIEJDSiB4ODYgLyBBRVMNCue7mOWMoyA3eiBjb2RlYyBmaXh0dXJlOiBMWk1BMiAvIFBQTWQgLyBCQ0ogeDg2IC8gQUVTDQrnu5jljKMgN3ogY29kZWMgZml4dHVyZTogTFpNQTIgLyBQUE1kIC8gQkNKIHg4NiAvIEFFUw0K57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUFBNZCAvIEJDSiB4ODYgLyBBRVMNCue7mOWMoyA3eiBjb2RlYyBmaXh0dXJlOiBMWk1BMiAvIFBQTWQgLyBCQ0ogeDg2IC8gQUVTDQrnu5jljKMgN3ogY29kZWMgZml4dHVyZTogTFpNQTIgLyBQUE1kIC8gQkNKIHg4NiAvIEFFUw0K57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUFBNZCAvIEJDSiB4ODYgLyBBRVMNCue7mOWMoyA3eiBjb2RlYyBmaXh0dXJlOiBMWk1BMiAvIFBQTWQgLyBCQ0ogeDg2IC8gQUVTDQrnu5jljKMgN3ogY29kZWMgZml4dHVyZTogTFpNQTIgLyBQUE1kIC8gQkNKIHg4NiAvIEFFUw0K57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUFBNZCAvIEJDSiB4ODYgLyBBRVMNCue7mOWMoyA3eiBjb2RlYyBmaXh0dXJlOiBMWk1BMiAvIFBQTWQgLyBCQ0ogeDg2IC8gQUVTDQrnu5jljKMgN3ogY29kZWMgZml4dHVyZTogTFpNQTIgLyBQUE1kIC8gQkNKIHg4NiAvIEFFUw0K57uY5YyjIDd6IGNvZGVjIGZpeHR1cmU6IExaTUEyIC8gUOgAABI06QBWeJroAQcSNOkDVnia6AIOEjTpBlZ4mugDFRI06QlWeJroBBwSNOkMVnia6AUjEjTpD1Z4mugGKhI06RJWeJroBzESNOkVVnia6Ag4EjTpGFZ4mugJPxI06RtWeJroCkYSNOkeVnia6AtNEjTpIVZ4mugMVBI06SRWeJroDVsSNOknVnia6A5iEjTpKlZ4mugPaRI06S1WeJroEHASNOkwVnia6BF3EjTpM1Z4mugSfhI06TZWeJroE4USNOk5Vnia6BSMEjTpPFZ4mugVkxI06T9WeJroFpoSNOlCVnia6BehEjTpRVZ4mugYqBI06UhWeJroGa8SNOlLVnia6Bq2EjTpTlZ4mugbvRI06VFWeJroHMQSNOlUVnia6B3LEjTpV1Z4muge0hI06VpWeJroH9kSNOldVnia6CDgEjTpYFZ4mugh5xI06WNWeJroIu4SNOlmVnia6CP1EjTpaVZ4mugk/BI06WxWeJroJQMSNOlvVnia6CYKEjTpclZ4mugnERI06XVWeJroKBgSNOl4Vnia6CkfEjTpe1Z4mugqJhI06X5WeJroKy0SNOmBVnia6Cw0EjTphFZ4mugtOxI06YdWeJroLkISNOmKVnia6C9JEjTpjVZ4mugwUBI06ZBWeJroMVcSNOmTVnia6DJeEjTpllZ4mugzZRI06ZlWeJroNGwSNOmcVnia6DVzEjTpn1Z4mug2ehI06aJWeJroN4ESNOmlVnia6DiIEjTpqFZ4mug5jxI06atWeJroOpYSNOmuVnia6DudEjTpsVZ4mug8pBI06bRWeJroPasSNOm3Vnia6D6yEjTpulZ4mug/uRI06b1WeJroQMASNOnAVnia6EHHEjTpw1Z4muhCzhI06cZWeJroQ9USNOnJVnia6ETcEjTpzFZ4muhF4xI06c9WeJroRuoSNOnSVnia6EfxEjTp1VZ4muhI+BI06dhWeJroSf8SNOnbVnia6EoGEjTp3lZ4muhLDRI06eFWeJroTBQSNOnkVnia6E0bEjTp51Z4muhOIhI06epWeJroTykSNOntVnia"

    // py7zr 写出的 PPMd 单层包。
    private let ppmdBase64 = "N3q8ryccAASLS5XvDQIAAAAAAAAVAAAAAAAAAFPRnXEA5tEqmbgQXzt4PwyT5CxFHTV7px1dKhX6TCGq5TLE9DVVJnWtAHMqrCGkWtUfVZXo8T/XxSQAAAAAAAAAAAAFhni6vThB2c6bX/BzogNk453HtjZd6GJxJZn5x04UX0YoRDNsR0d2PgAF8kGocQ8Vx4U0HijE9s8IcctzX5urY7M00xTKJt+vIl5Xn4Cn2K5ctI049I/SJqFI14/Mp8YdFoAigPtpKAX9trp/qWDuVxpl2XY9AQ5VNEBVCw/ePP0oFgjrL2Y+TaFVGfOS2KAjYG2O5JFqMQLzj59Xq994e5m+Fx4miKXg5uYakK003tMbDalffiNdGng/QJm1hB9ymVgmnce4O9/tp+cM5NaCFj/YYjnBcj4YFBGezeDOPdqZKGubOwDfv3swU7jrH4qrlMhrakfIQbuyvGC5BF83wDJJP6tClt5SYNa/LcdXw1+S1Pty3l+FPc7Ic7g5xnLl0ZlYsYeKHyZspS66gRsCWOBWfk/g9buvd2+NSdu2ZpX2C7mdrBxOEpTryqy0B8dpGS8siNqJr60ZFqQUjAui5diJJYlUW1mXRGLgAFwAW10AAIEzB64P1TuWM5ck0/6zfi+YOQ6yagYJxoqiihidePgI4r5f0CP5i2tQNXklUbF1v5t48HdbrmZV+/BV0bYSbAVoZgQgGOhIoMLAL9tm0fSHXvqkgR964AAAAAAXBoGqAQljAAcLAQABISEBGAxdAAA="

    // 先做 x86(BCJ) 转换、再 LZMA2 压缩；目录里的 coder 链是 [LZMA2, BCJ]。
    private let lzma2X86Base64 = "N3q8ryccAAScEnC34QEAAAAAAAAVAAAAAAAAACAChhzgBx8BdV0Ac67PDlRnteVITdEpslipuDSSwWgRy679uspAzahGUDat4kn1U2nZcOMRX/gp7YxJlW98dwsEUYXhw1ik3VN47fs5WAh3YTAhWK31tuK5bHBChknbTUV+jc/dI9ZaTab/mz1Dpxn2fy9uJ3NYRKTqUVTt6V2GB7ARfFhHN4Ox5IL7J8Wl+050npfWP+8aE004hIDebZyXXZuZdH21vmtdKWomSM8w2fmYz6DCOXXLHP8WTT4t7ppi62F8RSwDzmgZxqaaAyf1bjJfXTDtqivflQ3LhVj0OxtCrn/ziUiB1gmYpzAV8bGW0HCoTEFtdX1wBdaAe71cTXDTDi8kV/uVBxeZKNjkAZDsh904TVTVW+307mWab3PKV27uDzXcXRtCEty3UrDlNp7pFtJQrgTnLJCv/i6oUw9PB5uGyXjYtCnmD0IxfXCudF8pBJWCVuTMivfV1GahzZD01c62GIN0FMZBx7WKr+hhEg3YsomuEQmjvYbT5QDgAGAAXF0AAIEzB64P1TqW7Fck0c/j92TRHOdv14BWxtnkgwXEY5lJeGnYvIVb8MXYwOzXB+2exZmEmnDmXhts6eaY7CR+htOVNSRrWL6YYyNkSxI1GIK+j12zNQJPxSwAAAAAFwaBfQEJZAAHCwEAASEhARgMYQAA"

    // PPMd 压缩后再 AES-256-CBC 加密（密码见 password）；目录头未加密。
    private let ppmdAesBase64 = "N3q8ryccAATNnUM9NQIAAAAAAAAXAAAAAAAAAHPBaC8S7wzgpstEkKbhPrbxs3nQGHGPORPbN6Qh9Ha2v1aX9tv7FYOuIp4ADPZUsALWdTf4p+aqcLtlKtkJVGeiD4Q4rnFxDPTav6w6VHqLKTrjG6VXD8K267aivnksVqbrY0XfdAIe4Yz3hBAlZWfQAExypjdAh0bZG9zy89cWkVV+S2b2rdFpO8q4YEWugpRGSaCwwQj2k7Y2sKCkmRAC4GZYmz8BoTnLFh0tbOWlt9seJSjkInFlSL4vtY28MTkhNkOkW2hiOai7CO+APO/863q5ru+Gg70mL377groMJZY+njfQrI+gyzDL/Qm0J7OwvTvpolqTSAP0S/Li1GFE2EIzF6I/TzCMsYUtIZ0UA7O9VrWXirIOnqUjbC0axPAEmGafu7bJhxmKghdOqoLyL75H5b6YdLT+ACqOzYVgS9PHEcaguRSLEoYfDdHpBrz6MG1Z4ePccBWMTBnRfIOHuO5QwkBJC3lFVHhGX+szm4UFSNPXXcSk8oznsvrxgEzhM/nrcdKrBwEaFC72m2AoqA9HwdaQoxefQMNbPsBD/NJNU71z53wiQ13Q8E1BBENkX33gAIAAfV0AAIEzB64P1Tu4WyEEoP/f/NyjhUBV5neGtXqXJQOdvQWW6B+D+JgNghywAF3d2Zf7DMltJVuV7s1n2G6jGlPttgrmfYvFW6ofvwzUgSvjUkQbEAACg5vElOI4NIwJk7pyXacWUgUqHtdaGEDs+SWfrtuOYLXBjJT8SPUAAAAAFwaBsAEJgIUABwsBAAEhIQEYDICBAAA="

    func testPPMdArchiveExtracts() throws { // PPMd 单层：Ppmd7z_RangeDec + Ppmd7_DecodeSymbol 解出原文
        let data = try extract(ppmdBase64, name: "ppmd.7z", password: nil)
        XCTAssertEqual(data, expectedPayload)
    }

    func testLzma2WithX86BCJFilterExtracts() throws { // 两步链：LZMA2 解压后还要还原 x86 分支偏移
        let data = try extract(lzma2X86Base64, name: "lzma2_x86.7z", password: nil)
        XCTAssertEqual(data, expectedPayload)
    }

    func testPPMdWithAESExtractsWithCorrectPassword() throws { // 两步链：先 AES-256-CBC 解密，再 PPMd 解压
        let data = try extract(ppmdAesBase64, name: "ppmd_aes.7z", password: password)
        XCTAssertEqual(data, expectedPayload)
    }

    func testPPMdWithAESRejectsWrongPassword() throws { // 7z 没有校验字节，PPMd 解不开就当作密码不对
        let root = try makeTemp()
        let archive = try writeArchive(ppmdAesBase64, name: "ppmd_aes.7z", in: root)
        assertPasswordRequired(archive: archive, password: "wrong-password", incorrect: true)
    }

    func testPPMdWithAESAsksPasswordWhenMissing() throws { // 没给密码：第一次索要，incorrect == false
        let root = try makeTemp()
        let archive = try writeArchive(ppmdAesBase64, name: "ppmd_aes.7z", in: root)
        assertPasswordRequired(archive: archive, password: nil, incorrect: false)
        assertPasswordRequired(archive: archive, password: "", incorrect: false) // 空串同样当作没给
    }

    // 夹具的明文：1024 字节中日文文本 + 80 组 x86 call/jmp 指令（每组 10 字节），共 1824 字节。
    private var expectedPayload: Data {
        try! XCTUnwrap(Data(base64Encoded: payloadBase64), "测试夹具的 payload 不是合法 base64")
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

    private func makeTemp() throws -> URL { // 建 temporaryDirectory/eki-7z-codec-<UUID>/，测试结束删除
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-7z-codec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
