// 用手工拼出来的 zip、SAR、XP3 当实例，验证时长格式、封面匹配、导入和删游戏。
// 临时目录在系统 temporaryDirectory/eki-test-<UUID>/，测完由 teardown 删掉，不写进真书架。
// 时长实例：Night/0.txt 导入后 addPlayTime(95)，library.json 里 playTimeSeconds 为 95，文案是「1 分钟」。
import XCTest
import EkiCore
@testable import EkiCore

final class EkiCoreTests: XCTestCase { // 核心库实例测试；不访问真机沙盒，也不请求 VNDB
    func testPlayTimeAndCoverMatch() { // 实例：0 秒、125 秒、3700 秒；封面候选是 CLANNAD / クラナド
        XCTAssertEqual(PlayTimeFormat.string(seconds: 0), "尚未游玩") // 0 秒不显示「0 分钟」
        XCTAssertEqual(PlayTimeFormat.string(seconds: 125), "2 分钟") // 125/60 = 2，不足 1 小时只显示分钟
        XCTAssertEqual(PlayTimeFormat.string(seconds: 3700), "1 小时 1 分") // 3700 = 1 小时 + 100 秒，余 1 分
        let hit = VNDBTitle(id: "v1", title: "CLANNAD", altTitles: ["クラナド"], thumbnailURL: nil, imageURL: nil, released: nil, rating: nil) // 候选主标题 CLANNAD，别名 クラナド
        XCTAssertTrue(CoverMatch.isStrong(query: "CLANNAD", candidate: hit)) // 归一化后全等
        XCTAssertFalse(CoverMatch.isStrong(query: "空气", candidate: hit)) // 与 CLANNAD、クラナド 都不包含
        let episode = VNDBTitle(id: "v8038", title: "美少女万华镜 -被诅咒之传说少女-", altTitles: ["美少女万華鏡 -呪われし伝説の少女-"], thumbnailURL: nil, imageURL: nil, released: nil, rating: nil)
        XCTAssertEqual(CoverMatch.lookupTitles(for: "美少女万花镜").contains("美少女万华镜"), true) // 花是误写，搜索要改成华
        XCTAssertFalse(CoverMatch.isStrong(query: "美少女万花镜", candidate: episode)) // 系列名比单话短，不能当成同一部直接套
        XCTAssertEqual(CoverMatch.seriesHits(query: "美少女万花镜", results: [episode]).map(\.id), ["v8038"])
        XCTAssertEqual(CoverMatch.seriesHits(query: "美少女万花镜1", results: [episode]).map(\.id), ["v8038"])
    }

    func testVNDBParsing() throws { // 实例：一条 id=v4 的 CLANNAD JSON，不联网
        let json = #"{"results":[{"id":"v4","title":"CLANNAD","alttitle":"クラナド","image":{"url":"https://t.vndb.org/cv/95/75895.jpg","thumbnail":"https://t.vndb.org/cv.t/95/75895.jpg"},"released":"2004-04-28","rating":85.2}]}"#
        let titles = try VNDBClient.parse(data: Data(json.utf8))
        XCTAssertEqual(titles.count, 1)
        XCTAssertEqual(titles[0].id, "v4")
        XCTAssertEqual(titles[0].altTitles, ["クラナド"]) // alttitle 进了别名
        XCTAssertEqual(titles[0].imageURL?.host, "t.vndb.org") // image.url 解析成 URL
    }

    func testZipExtractsUTF8AndDeflate() throws { // 实例：game.zip 里 Game/0.txt 是 stored，Game/note.txt 是 deflate
        let root = try makeTemp()
        let zip = root.appendingPathComponent("game.zip")
        let stored = Data("stored-text".utf8)
        let raw = Data("deflated-hello".utf8)
        let deflated = try Inflate.compressRaw(raw)
        try writeZip(at: zip, entries: [
            ("Game/0.txt", stored, false), // 方法 0，原样存
            ("Game/note.txt", deflated, true) // 方法 8，正文已是 deflate
        ])
        let output = root.appendingPathComponent("out")
        try ZipExtractor.extract(from: zip, to: output)
        let script = try String(contentsOf: output.appendingPathComponent("Game/0.txt"), encoding: .utf8)
        let note = try String(contentsOf: output.appendingPathComponent("Game/note.txt"), encoding: .utf8)
        XCTAssertEqual(script, "stored-text") // 方法 0，原样取出
        XCTAssertEqual(note, "deflated-hello") // 方法 8，解压后对上原文
    }

    func testZipRejectsPathTraversal() throws { // 实例：bad.zip 的条目名是 ../../etc/passwd，解压必须抛错
        let root = try makeTemp()
        let zip = root.appendingPathComponent("bad.zip")
        try writeZip(at: zip, entries: [("../../etc/passwd", Data("no".utf8), false)])
        XCTAssertThrowsError(try ZipExtractor.extract(from: zip, to: root.appendingPathComponent("out"))) // 不能把文件写到 out 外面
    }

    func testSARRoundTripThroughIndex() throws { // 实例：ons/arc.sar 里有 HELLO.TXT，用 hello.txt 大小写不敏感取出
        let root = try makeTemp()
        let game = root.appendingPathComponent("ons")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        try Data(sar(name: "HELLO.TXT", payload: Data("from-sar".utf8))).write(to: game.appendingPathComponent("arc.sar"))
        let index = AssetIndex(root: game)
        let url = try XCTUnwrap(index.resolve("hello.txt")) // 封包内名字是 HELLO.TXT
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "from-sar")
    }

    func testXP3RoundTripAndProbe() throws { // 实例：krkr/data.xp3 里的 first.ks，标题行是 [title name="夜灯"]
        let root = try makeTemp()
        let game = root.appendingPathComponent("krkr")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        let script = "[title name=\"夜灯\"]\n灯亮了。[l]\n".data(using: .utf8)!
        try xp3(files: ["first.ks": script]).write(to: game.appendingPathComponent("data.xp3"))
        let index = AssetIndex(root: game)
        let url = try XCTUnwrap(index.resolve("first.ks"))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("夜灯"))
        let probe = PackageInspector.probe(root: game)
        XCTAssertEqual(probe.engine, .krkr) // 有 .xp3 和 .ks，没有 0.txt
        XCTAssertEqual(probe.title, "夜灯") // 从 [title name="夜灯"] 抽出，不用文件夹名 krkr
        XCTAssertTrue(probe.canLaunch) // 明文 first.ks 在，scriptName 非 nil
    }

    func testImportONSZipAndPlay() throws { // 实例：docs/night.zip 里的 Night/0.txt，caption 是「夜灯」；选「离开」后记 95 秒
        let storage = try makeTemp().appendingPathComponent("support") // storageRoot，下面会出现 library.json 和 Games/
        let documents = try makeTemp().appendingPathComponent("docs") // documentsRoot，zip 放这里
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
        XCTAssertEqual(games[0].engine, .ons) // 有 0.txt，没有 xp3/ks
        XCTAssertEqual(games[0].title, "夜灯") // caption "夜灯"，不是文件夹名 Night
        XCTAssertTrue(games[0].canLaunch)
        let engine = EngineFactory.make(directory: library.gameDirectory(games[0]), engine: .ons, scriptName: games[0].scriptName) // 目录是 storage/Games/<UUID>/
        engine.start(bookmark: nil)
        XCTAssertEqual(engine.snapshot.speaker, "店主") // 【店主】灯还没灭。
        XCTAssertTrue(engine.snapshot.text.contains("灯还没灭"))
        XCTAssertEqual(engine.snapshot.waiting, .click)
        engine.advance()
        XCTAssertEqual(engine.snapshot.waiting, .choice) // 下一句是 select
        XCTAssertEqual(engine.snapshot.choices.map(\.title), ["留下", "离开"])
        let leave = try XCTUnwrap(engine.snapshot.choices.last)
        engine.choose(leave.id) // 选「离开」，跳到 *leave
        XCTAssertTrue(engine.snapshot.text.contains("推开门"))
        try library.addPlayTime(95, to: games[0].id, now: Date(timeIntervalSince1970: 1_700_000_000)) // 95 秒写入 library.json；时刻固定，不取当前时间
        XCTAssertEqual(library.games[0].playTimeSeconds, 95) // 累加进 playTimeSeconds，不是另写时长文件
        XCTAssertEqual(library.games[0].playTimeText, "1 分钟") // 95 秒向下取整后只有 1 分钟
        let bookmark = try XCTUnwrap(engine.makeBookmark())
        let again = EngineFactory.make(directory: library.gameDirectory(games[0]), engine: .ons, scriptName: games[0].scriptName)
        again.start(bookmark: bookmark)
        XCTAssertTrue(again.snapshot.text.contains("推开门")) // 书签恢复到选完「离开」之后
        XCTAssertNil(library.games[0].coverFileName) // 这包没有 icon.png，封面仍空
    }

    func testONSIconIsNotTheShelfCover() throws { // 包里的 icon.png 是立绘，不能当成书架封面
        let storage = try makeTemp().appendingPathComponent("support")
        let documents = try makeTemp().appendingPathComponent("docs")
        let library = try LibraryStore(storageRoot: storage, documentsRoot: documents)
        let zip = documents.appendingPathComponent("night.zip")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try writeZip(at: zip, entries: [
            ("Night/0.txt", Data("caption \"夜灯\"\nend\n".utf8), false),
            ("Night/icon.png", png, false)
        ])
        let games = try PackageImporter.importItem(at: zip, library: library)
        let game = try XCTUnwrap(games.first)
        XCTAssertNil(game.coverFileName)
        let saved = storage.appendingPathComponent("Covers").appendingPathComponent("\(game.id.uuidString).png")
        try png.write(to: saved)
        try library.update(game.id) { $0.coverFileName = saved.lastPathComponent }
        XCTAssertTrue(LocalCover.sameBytes(cover: saved, gameDirectory: library.gameDirectory(game)))
    }

    func testComicOrderAndZipPages() throws { // 第2话要排在第10话前；zip 里的页也按数字排，不是按字符
        XCTAssertEqual(NaturalOrder.sorted(["第10话", "第2话", "第1话"]), ["第1话", "第2话", "第10话"])
        XCTAssertEqual(NaturalOrder.sorted(["第十话", "第二话", "第一话"]), ["第一话", "第二话", "第十话"])
        let root = try makeTemp()
        let comic = root.appendingPathComponent("漫画")
        try FileManager.default.createDirectory(at: comic, withIntermediateDirectories: true)
        let chapter = comic.appendingPathComponent("第3话")
        try FileManager.default.createDirectory(at: chapter.appendingPathComponent("第10话"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: chapter.appendingPathComponent("第2话"), withIntermediateDirectories: true)
        try Data("page-10".utf8).write(to: chapter.appendingPathComponent("第10话/10.jpg"))
        try Data("page-2".utf8).write(to: chapter.appendingPathComponent("第10话/2.jpg"))
        try Data("page-1".utf8).write(to: chapter.appendingPathComponent("第2话/1.jpg"))
        let zip = comic.appendingPathComponent("第1话.cbz")
        try writeZip(at: zip, entries: [
            ("10.png", Data("ten".utf8), false),
            ("2.png", Data("two".utf8), false),
            ("note.txt", Data("skip".utf8), false)
        ])
        let books = ComicStore.scan(comic)
        XCTAssertEqual(books.map(\.title), ["第1话", "第3话"])
        let zipped = try XCTUnwrap(books.first)
        XCTAssertEqual(zipped.chapters.first?.pages.map(\.name), ["2.png", "10.png"])
        let bytes = try ComicStore.pageData(try XCTUnwrap(zipped.chapters.first?.pages.first))
        XCTAssertEqual(bytes, Data("two".utf8))
        let folderBook = books[1]
        XCTAssertEqual(folderBook.chapters.map(\.title), ["第2话", "第10话"])
        XCTAssertEqual(folderBook.chapters[0].pages.map(\.name), ["1.jpg"])
        XCTAssertEqual(folderBook.chapters[1].pages.map(\.name), ["2.jpg", "10.jpg"])
    }

    func testComicExtractPrefersUnpackedPages() throws { // 压缩包在安装包，解开的图片在已解压；记下记录后不再要求重解
        let comic = try makeTemp().appendingPathComponent("Comic")
        let archives = comic.appendingPathComponent("archives")
        let extracted = comic.appendingPathComponent("extracted")
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let zip = archives.appendingPathComponent("第1话.cbz")
        try writeZip(at: zip, entries: [("9.png", Data("packed".utf8), false)])
        var jobs = ComicStore.extractJobs(in: archives, extracted: extracted)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertFalse(jobs[0].isFresh)
        XCTAssertEqual(jobs[0].destination.lastPathComponent, "第1话")
        XCTAssertEqual(jobs[0].destination.deletingLastPathComponent().lastPathComponent, "extracted")
        let dest = jobs[0].destination
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        try Data("unpacked-2".utf8).write(to: dest.appendingPathComponent("2.jpg"))
        try Data("unpacked-10".utf8).write(to: dest.appendingPathComponent("10.jpg"))
        ComicStore.markExtracted(zip, archives: archives)
        jobs = ComicStore.extractJobs(in: archives, extracted: extracted)
        XCTAssertTrue(jobs[0].isFresh)
        let books = ComicStore.scan(extracted)
        XCTAssertEqual(books.map(\.title), ["第1话"])
        XCTAssertEqual(books[0].chapters[0].pages.map(\.name), ["2.jpg", "10.jpg"])
        XCTAssertEqual(try ComicStore.pageData(books[0].chapters[0].pages[0]), Data("unpacked-2".utf8))
    }

    func testKAGChoicesAndConditionalSkip() throws { // 实例：kag/first.ks，标题「纸船」；f.cleared 未设置，应走 [else] 而不是二周目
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
        XCTAssertEqual(probe.engine, .krkr) // 有 first.ks，没有 0.txt
        XCTAssertEqual(probe.title, "纸船")
        let engine = EngineFactory.make(directory: game, engine: .krkr, scriptName: "first.ks")
        engine.start(bookmark: nil)
        XCTAssertTrue(engine.snapshot.text.contains("初见"), engine.snapshot.blockedReason ?? engine.snapshot.text) // [if exp="f.cleared==1"] 不成立，走 else
        XCTAssertFalse(engine.snapshot.text.contains("二周目"))
        engine.advance()
        XCTAssertEqual(engine.snapshot.waiting, .choice)
        let right = try XCTUnwrap(engine.snapshot.choices.first { $0.title == "右边" })
        engine.choose(right.id) // 选 link target=*right
        XCTAssertTrue(engine.snapshot.text.contains("右边"))
    }

    func testLibraryDeleteRemovesFolder() throws { // 实例：one.zip 里的 G/0.txt；delete 要删掉 Games/<UUID>/ 和 library.json 里的记录
        let storage = try makeTemp().appendingPathComponent("support")
        let documents = try makeTemp().appendingPathComponent("docs")
        let library = try LibraryStore(storageRoot: storage, documentsRoot: documents)
        let zip = documents.appendingPathComponent("one.zip")
        try writeZip(at: zip, entries: [("G/0.txt", Data("*start\n你好。@\nend\n".utf8), false)])
        let games = try PackageImporter.importItem(at: zip, library: library)
        let dir = library.gameDirectory(games[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path)) // 导入后目录在 storageRoot/Games/<UUID>/
        try library.delete(games[0].id)
        XCTAssertTrue(library.games.isEmpty) // library.json 里不再有这条
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path)) // Games/<UUID>/ 已删除
    }

    func testSevenZipLzma2RoundTrip() throws { // 实例：LZMA2 压缩的 blob.txt，以及目录也被 LZMA2 压过的同一份包
        try assertSevenZip("N3q8ryccAAQAAAAALQAAAAAAAAAvAAAAAAAAAAAAAADgC7cAJV0ANBlJ24Vc25OXrZarrirdcC99iHUh4n7A5frVfdqm5yypbmt0AAABBAYAAQktAAcLAQABISEBAAyLuAAABQEREwBiAGwAbwBiAC4AdAB4AHQAAAAAAA==", name: "blob.txt", count: 3000)
        try assertSevenZip("N3q8ryccAAQAAAAAYAAAAAAAAAAUAAAAAAAAAAAAAADgC7cAJV0ANBlJ24Vc25OXrZarrirdcC99iHUh4n7A5frVfdqm5yypbmt0AAABAC4BBAYAAQktAAcLAQABISEBAAyLuAAABQEREwBiAGwAbwBiAC4AdAB4AHQAAAAAAAAXBi0BCTMABwsBAAEhIQEADC8AAA==", name: "blob.txt", count: 3000)
    }

    private func assertSevenZip(_ base64: String, name: String, count: Int) throws {
        let root = try makeTemp()
        let archive = root.appendingPathComponent("sample.7z")
        try Data(base64Encoded: base64)!.write(to: archive)
        let output = root.appendingPathComponent("out")
        try SevenZipExtractor.extract(from: archive, to: output)
        let data = try Data(contentsOf: output.appendingPathComponent(name))
        XCTAssertEqual(data.count, count)
        XCTAssertEqual(data.prefix(15), Data("hello-7z-solid-".utf8))
    }

    func testSevenZipCopyRoundTripAndImport() throws { // 实例：原样存储的 7z，里面是 Night/0.txt，用来验证目录解析和导入
        let root = try makeTemp()
        let archive = root.appendingPathComponent("night.7z")
        let script = Data("*start\ncaption \"夜灯\"\n你好。@\nend\n".utf8)
        try writeCopy7z(at: archive, files: [("Night/0.txt", script)])
        let extracted = root.appendingPathComponent("out")
        try SevenZipExtractor.extract(from: archive, to: extracted)
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("Night/0.txt")), script)
        let library = try LibraryStore(storageRoot: root.appendingPathComponent("support"), documentsRoot: root.appendingPathComponent("docs"))
        let games = try PackageImporter.importItem(at: archive, library: library)
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games[0].engine, .ons)
        XCTAssertEqual(games[0].title, "夜灯")
    }

    private func writeCopy7z(at url: URL, files: [(String, Data)]) throws { // 手写一个未压缩 7z：PackPos=32，编码器 ID 是 0x00
        let payload = files.reduce(into: Data()) { $0.append($1.1) }
        var header = Data([0x01, 0x04, 0x06, 0x00, 0x01, 0x09]) // Header / MainStreams / PackInfo / PackPos=32 / 1 个流 / Size
        header.append(UInt8(payload.count))
        header.append(contentsOf: [0x00, 0x07, 0x0B, 0x01, 0x00, 0x01, 0x01, 0x00, 0x0C])
        header.append(UInt8(payload.count))
        header.append(0x00) // 编码信息结束
        if files.count > 1 {
            header.append(contentsOf: [0x08, 0x0D, UInt8(files.count), 0x09])
            var known = 0
            for file in files.dropLast() {
                header.append(UInt8(file.1.count))
                known += file.1.count
            }
            _ = known
            header.append(0x00)
        }
        header.append(0x00) // 流信息结束
        header.append(contentsOf: [0x05, UInt8(files.count), 0x11])
        var names = Data([0x00]) // external = 0，名字紧跟在后面
        for file in files {
            for unit in file.0.utf16 {
                names.append(UInt8(unit & 0xFF))
                names.append(UInt8(unit >> 8))
            }
            names.append(contentsOf: [0x00, 0x00])
        }
        header.append(UInt8(names.count))
        header.append(names)
        header.append(contentsOf: [0x00, 0x00])
        var signature = Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04, 0, 0, 0, 0])
        signature.append(le64(UInt64(payload.count)))
        signature.append(le64(UInt64(header.count)))
        signature.append(le32(0))
        var archive = signature
        archive.append(payload)
        archive.append(header)
        try archive.write(to: url)
    }

    private func makeTemp() throws -> URL { // 建 temporaryDirectory/eki-test-<UUID>/，测试结束删除
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) } // 清理失败不掩盖断言
        return url
    }

    private func writeZip(at url: URL, entries: [(String, Data, Bool)]) throws { // 写最小 zip：UTF-8 文件名（标志位 1<<11），方法 0 或 8，校验和填 0
        var locals = Data()
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let name = Data(entry.0.utf8)
            let payload = entry.1
            var local = Data()
            local.append(le32(0x04034B50)) // 本地文件头
            local.append(le16(20))
            local.append(le16(1 << 11)) // 通用标志位 11：文件名是 UTF-8
            local.append(le16(entry.2 ? 8 : 0)) // true 为 deflate，false 为 stored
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
            item.append(le32(0x02014B50)) // 中央目录头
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
        eocd.append(le32(0x06054B50)) // 中央目录结束记录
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

    private func sar(name: String, payload: Data) -> Data { // 拼 1 个条目的 SAR：个数、数据起点、以 0 结尾的文件名、偏移、长度、正文
        let nameData = Data(name.utf8) + Data([0])
        let base = UInt32(2 + 4 + nameData.count + 8) // 2 字节个数 + 4 字节起点 + 名字 + 8 字节偏移和长度
        var data = Data()
        data.append(le16(1)) // 1 个文件
        data.append(le32(base)) // 正文从 base 开始
        data.append(nameData)
        data.append(le32(0)) // 相对数据区的偏移 0
        data.append(le32(UInt32(payload.count)))
        data.append(payload)
        return data
    }

    private func xp3(files: [String: Data]) throws -> Data { // 拼未压缩正文、zlib 压缩索引的 XP3；文件名用 UTF-16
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
            segm.append(le64(offset)) // 正文在文件头之后的偏移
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
        var archive = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01]) // 魔数 XP3，接着是版本字节
        let indexOffset = UInt64(headerSize + payload.count)
        archive.append(le64(indexOffset))
        archive.append(payload)
        archive.append(0x80) // 索引压缩标志：最高位表示 zlib
        archive.append(le64(UInt64(compressed.count)))
        archive.append(le64(UInt64(index.count)))
        archive.append(compressed)
        return archive
    }

    private func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) } // 小端 16 位
    private func le32(_ value: UInt32) -> Data { // 小端 32 位
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }
    private func le64(_ value: UInt64) -> Data { // 小端 64 位，低字节在前
        var data = Data()
        var rest = value
        for _ in 0..<8 {
            data.append(UInt8(rest & 0xFF))
            rest >>= 8
        }
        return data
    }
}
