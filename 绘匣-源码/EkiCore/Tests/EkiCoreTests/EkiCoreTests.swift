import XCTest
import EkiCore
@testable import EkiCore

final class EkiCoreTests: XCTestCase {
    func testPlayTimeAndCoverMatch() {
        XCTAssertEqual(PlayTimeFormat.string(seconds: 0), "尚未游玩")
        XCTAssertEqual(PlayTimeFormat.string(seconds: 125), "2 分钟")
        XCTAssertEqual(PlayTimeFormat.string(seconds: 3700), "1 小时 1 分")
        let hit = VNDBTitle(id: "v1", title: "CLANNAD", altTitles: ["クラナド"], thumbnailURL: nil, imageURL: nil, released: nil, rating: nil)
        XCTAssertTrue(CoverMatch.isStrong(query: "CLANNAD", candidate: hit))
        XCTAssertFalse(CoverMatch.isStrong(query: "空气", candidate: hit))
    }

    func testVNDBParsing() throws {
        let json = #"{"results":[{"id":"v4","title":"CLANNAD","alttitle":"クラナド","image":{"url":"https://t.vndb.org/cv/95/75895.jpg","thumbnail":"https://t.vndb.org/cv.t/95/75895.jpg"},"released":"2004-04-28","rating":85.2}]}"#
        let titles = try VNDBClient.parse(data: Data(json.utf8))
        XCTAssertEqual(titles.count, 1)
        XCTAssertEqual(titles[0].id, "v4")
        XCTAssertEqual(titles[0].altTitles, ["クラナド"])
        XCTAssertEqual(titles[0].imageURL?.host, "t.vndb.org")
    }

    func testZipExtractsUTF8AndDeflate() throws {
        let root = try makeTemp()
        let zip = root.appendingPathComponent("game.zip")
        let stored = Data("stored-text".utf8)
        let raw = Data("deflated-hello".utf8)
        let deflated = try Inflate.compressRaw(raw)
        try writeZip(at: zip, entries: [
            ("Game/0.txt", stored, false),
            ("Game/note.txt", deflated, true)
        ])
        let output = root.appendingPathComponent("out")
        try ZipExtractor.extract(from: zip, to: output)
        let script = try String(contentsOf: output.appendingPathComponent("Game/0.txt"), encoding: .utf8)
        let note = try String(contentsOf: output.appendingPathComponent("Game/note.txt"), encoding: .utf8)
        XCTAssertEqual(script, "stored-text")
        XCTAssertEqual(note, "deflated-hello")
    }

    func testZipRejectsPathTraversal() throws {
        let root = try makeTemp()
        let zip = root.appendingPathComponent("bad.zip")
        try writeZip(at: zip, entries: [("../../etc/passwd", Data("no".utf8), false)])
        XCTAssertThrowsError(try ZipExtractor.extract(from: zip, to: root.appendingPathComponent("out")))
    }

    func testSARRoundTripThroughIndex() throws {
        let root = try makeTemp()
        let game = root.appendingPathComponent("ons")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        try Data(sar(name: "HELLO.TXT", payload: Data("from-sar".utf8))).write(to: game.appendingPathComponent("arc.sar"))
        let index = AssetIndex(root: game)
        let url = try XCTUnwrap(index.resolve("hello.txt"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "from-sar")
    }

    func testXP3RoundTripAndProbe() throws {
        let root = try makeTemp()
        let game = root.appendingPathComponent("krkr")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        let script = "[title name=\"夜灯\"]\n灯亮了。[l]\n".data(using: .utf8)!
        try xp3(files: ["first.ks": script]).write(to: game.appendingPathComponent("data.xp3"))
        let index = AssetIndex(root: game)
        let url = try XCTUnwrap(index.resolve("first.ks"))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("夜灯"))
        let probe = PackageInspector.probe(root: game)
        XCTAssertEqual(probe.engine, .krkr)
        XCTAssertEqual(probe.title, "夜灯")
        XCTAssertTrue(probe.canLaunch)
    }

    func testImportONSZipAndPlay() throws {
        let storage = try makeTemp().appendingPathComponent("support")
        let documents = try makeTemp().appendingPathComponent("docs")
        let library = try LibraryStore(storageRoot: storage, documentsRoot: documents)
        let zip = documents.appendingPathComponent("night.zip")
        let script = """
        caption "夜灯"
        bg black,1
        【店主】灯还没灭。@
        select "留下",*stay,"离开",*leave
        *stay
        你留下了。/
        end
        *leave
        你推开门。/
        end
        """
        try writeZip(at: zip, entries: [("Night/0.txt", Data(script.utf8), false)])
        let games = try PackageImporter.importItem(at: zip, library: library)
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games[0].engine, .ons)
        XCTAssertEqual(games[0].title, "夜灯")
        XCTAssertTrue(games[0].canLaunch)
        let engine = EngineFactory.make(directory: library.gameDirectory(games[0]), engine: .ons, scriptName: games[0].scriptName)
        engine.start(bookmark: nil)
        XCTAssertEqual(engine.snapshot.speaker, "店主")
        XCTAssertTrue(engine.snapshot.text.contains("灯还没灭"))
        XCTAssertEqual(engine.snapshot.waiting, .click)
        engine.advance()
        XCTAssertEqual(engine.snapshot.waiting, .choice)
        XCTAssertEqual(engine.snapshot.choices.map(\.title), ["留下", "离开"])
        let leave = try XCTUnwrap(engine.snapshot.choices.last)
        engine.choose(leave.id)
        XCTAssertTrue(engine.snapshot.text.contains("推开门"))
        try library.addPlayTime(95, to: games[0].id, now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(library.games[0].playTimeSeconds, 95)
        XCTAssertEqual(library.games[0].playTimeText, "1 分钟")
        let bookmark = try XCTUnwrap(engine.makeBookmark())
        let again = EngineFactory.make(directory: library.gameDirectory(games[0]), engine: .ons, scriptName: games[0].scriptName)
        again.start(bookmark: bookmark)
        XCTAssertTrue(again.snapshot.text.contains("推开门"))
    }

    func testKAGChoicesAndConditionalSkip() throws {
        let root = try makeTemp()
        let game = root.appendingPathComponent("kag")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        let script = """
        [title name="纸船"]
        *start
        [if exp="f.cleared==1"]
        这是二周目。[p]
        [else]
        初见。[l]
        [endif]
        [link target=*left]左边[endlink][r]
        [link target=*right]右边[endlink][s]
        *left
        去了左边。[p]
        *right
        去了右边。[p]
        """
        try script.write(to: game.appendingPathComponent("first.ks"), atomically: true, encoding: .utf8)
        let probe = PackageInspector.probe(root: game)
        XCTAssertEqual(probe.engine, .krkr)
        XCTAssertEqual(probe.title, "纸船")
        let engine = EngineFactory.make(directory: game, engine: .krkr, scriptName: "first.ks")
        engine.start(bookmark: nil)
        XCTAssertTrue(engine.snapshot.text.contains("初见"), engine.snapshot.blockedReason ?? engine.snapshot.text)
        XCTAssertFalse(engine.snapshot.text.contains("二周目"))
        engine.advance()
        XCTAssertEqual(engine.snapshot.waiting, .choice)
        let right = try XCTUnwrap(engine.snapshot.choices.first { $0.title == "右边" })
        engine.choose(right.id)
        XCTAssertTrue(engine.snapshot.text.contains("右边"))
    }

    func testLibraryDeleteRemovesFolder() throws {
        let storage = try makeTemp().appendingPathComponent("support")
        let documents = try makeTemp().appendingPathComponent("docs")
        let library = try LibraryStore(storageRoot: storage, documentsRoot: documents)
        let zip = documents.appendingPathComponent("one.zip")
        try writeZip(at: zip, entries: [("G/0.txt", Data("*start\n你好。@\nend\n".utf8), false)])
        let games = try PackageImporter.importItem(at: zip, library: library)
        let dir = library.gameDirectory(games[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
        try library.delete(games[0].id)
        XCTAssertTrue(library.games.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    private func makeTemp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writeZip(at url: URL, entries: [(String, Data, Bool)]) throws {
        var locals = Data()
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let name = Data(entry.0.utf8)
            let payload = entry.1
            var local = Data()
            local.append(le32(0x04034B50))
            local.append(le16(20))
            local.append(le16(1 << 11))
            local.append(le16(entry.2 ? 8 : 0))
            local.append(le16(0))
            local.append(le16(0))
            local.append(le32(0))
            local.append(le32(UInt32(payload.count)))
            local.append(le32(UInt32(payload.count)))
            local.append(le16(UInt16(name.count)))
            local.append(le16(0))
            local.append(name)
            local.append(payload)
            locals.append(local)
            var item = Data()
            item.append(le32(0x02014B50))
            item.append(le16(20))
            item.append(le16(20))
            item.append(le16(1 << 11))
            item.append(le16(entry.2 ? 8 : 0))
            item.append(le16(0))
            item.append(le16(0))
            item.append(le32(0))
            item.append(le32(UInt32(payload.count)))
            item.append(le32(UInt32(payload.count)))
            item.append(le16(UInt16(name.count)))
            item.append(le16(0))
            item.append(le16(0))
            item.append(le16(0))
            item.append(le16(0))
            item.append(le32(0))
            item.append(le32(offset))
            item.append(name)
            central.append(item)
            offset += UInt32(local.count)
        }
        var eocd = Data()
        eocd.append(le32(0x06054B50))
        eocd.append(le16(0))
        eocd.append(le16(0))
        eocd.append(le16(UInt16(entries.count)))
        eocd.append(le16(UInt16(entries.count)))
        eocd.append(le32(UInt32(central.count)))
        eocd.append(le32(offset))
        eocd.append(le16(0))
        var file = locals
        file.append(central)
        file.append(eocd)
        try file.write(to: url)
    }

    private func sar(name: String, payload: Data) -> Data {
        let nameData = Data(name.utf8) + Data([0])
        let base = UInt32(2 + 4 + nameData.count + 8)
        var data = Data()
        data.append(le16(1))
        data.append(le32(base))
        data.append(nameData)
        data.append(le32(0))
        data.append(le32(UInt32(payload.count)))
        data.append(payload)
        return data
    }

    private func xp3(files: [String: Data]) throws -> Data {
        var index = Data()
        var payload = Data()
        let headerSize = 19
        for (name, body) in files {
            let offset = UInt64(headerSize + payload.count)
            payload.append(body)
            var info = Data()
            info.append(le32(0))
            info.append(le64(UInt64(body.count)))
            info.append(le64(UInt64(body.count)))
            let utf16 = Array(name.utf16)
            info.append(le16(UInt16(utf16.count)))
            for unit in utf16 {
                info.append(le16(unit))
            }
            var segm = Data()
            segm.append(le32(0))
            segm.append(le64(offset))
            segm.append(le64(UInt64(body.count)))
            segm.append(le64(UInt64(body.count)))
            var file = Data()
            file.append(Data("info".utf8))
            file.append(le64(UInt64(info.count)))
            file.append(info)
            file.append(Data("segm".utf8))
            file.append(le64(UInt64(segm.count)))
            file.append(segm)
            index.append(Data("File".utf8))
            index.append(le64(UInt64(file.count)))
            index.append(file)
        }
        let compressed = try Inflate.compressZlib(index)
        var archive = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01])
        let indexOffset = UInt64(headerSize + payload.count)
        archive.append(le64(indexOffset))
        archive.append(payload)
        archive.append(0x80)
        archive.append(le64(UInt64(compressed.count)))
        archive.append(le64(UInt64(index.count)))
        archive.append(compressed)
        return archive
    }

    private func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }
    private func le64(_ value: UInt64) -> Data {
        var data = Data()
        var rest = value
        for _ in 0..<8 {
            data.append(UInt8(rest & 0xFF))
            rest >>= 8
        }
        return data
    }
}
