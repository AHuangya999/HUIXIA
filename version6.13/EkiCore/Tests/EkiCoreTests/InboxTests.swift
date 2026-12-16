// 收件箱的实例测试：目录会不会建、记录能不能存回、删掉游戏后会不会又自动加回来。
// 每个测试用 temporaryDirectory/eki-inbox-<UUID>/ 当「文稿」，不碰真实沙盒。
import XCTest
@testable import EkiCore

final class InboxTests: XCTestCase { // 只测 Inbox 本身的判断，不涉及解压和引擎
    func testPrepareCreatesFoldersAndNote() throws { // 实例：第一次启动，两个子目录和说明文件都该出现
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        XCTAssertEqual(inbox.root.lastPathComponent, "database")
        XCTAssertEqual(inbox.archives.lastPathComponent, "archives")
        XCTAssertEqual(inbox.archives.deletingLastPathComponent().lastPathComponent, "galgame")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.extracted.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.comicArchives.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.comicExtracted.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.musicArchives.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.musicExtracted.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.root.appendingPathComponent("说明.txt").path)) // 说明.txt
        try inbox.prepare() // 再调一次不能报错，也不能把已有内容清掉
    }

    func testRecordPersistsAndMatchesSignature() throws { // 实例：记一个 12 字节的包，再读回来
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let archive = inbox.archives.appendingPathComponent("夜灯.zip")
        try Data(repeating: 7, count: 12).write(to: archive)
        try inbox.record(archive, folder: "夜灯", status: .done)
        let entries = inbox.entries() // 新的 Inbox 也读到同一个 .记录.json
        let entry = try XCTUnwrap(entries["夜灯.zip"])
        XCTAssertEqual(entry.folder, "夜灯")
        XCTAssertEqual(entry.status, .done)
        XCTAssertEqual(entry.size, 12) // 大小写进记录，用来判断包有没有被换过
        let reopened = Inbox(documentsRoot: documents)
        XCTAssertEqual(reopened.entries()["夜灯.zip"]?.status, .done)
    }

    func testMarkIgnoredAfterDelete() throws { // 实例：用户删掉游戏后，同一个包不该在下次启动又被加回来
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let archive = inbox.archives.appendingPathComponent("a.7z")
        try Data([1, 2, 3]).write(to: archive)
        try inbox.record(archive, folder: "a", status: .done)
        try inbox.markIgnored(folder: "a")
        XCTAssertEqual(inbox.entries()["a.7z"]?.status, .ignored)
    }

    func testLegacyFoldersMoveIntoGalgameAndComic() throws { // 旧的「游戏库/安装包」和「游戏库/漫画」要挪进 Galgame、Comic
        let documents = try makeTemp()
        let library = documents.appendingPathComponent("游戏库")
        let oldPack = library.appendingPathComponent("安装包")
        let oldExtracted = library.appendingPathComponent("已解压")
        let oldComic = library.appendingPathComponent("漫画")
        try FileManager.default.createDirectory(at: oldPack, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oldExtracted.appendingPathComponent("夜灯"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oldComic.appendingPathComponent("已解压").appendingPathComponent("第1话"), withIntermediateDirectories: true)
        try Data("zip".utf8).write(to: oldPack.appendingPathComponent("夜灯.zip"))
        try Data("cbz".utf8).write(to: oldComic.appendingPathComponent("第1话.cbz"))
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.archives.appendingPathComponent("夜灯.zip").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.extracted.appendingPathComponent("夜灯").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.comicArchives.appendingPathComponent("第1话.cbz").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.comicExtracted.appendingPathComponent("第1话").path))
    }

    func testPreviousGalgameLayoutMovesIntoDatabase() throws { // 6.7 的「游戏库/Galgame」「游戏库/Comic」要进 database
        let documents = try makeTemp()
        let library = documents.appendingPathComponent("游戏库")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Galgame/安装包"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Galgame/已解压/夜灯"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Comic/安装包"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Comic/已解压/第1话"), withIntermediateDirectories: true)
        try Data("zip".utf8).write(to: library.appendingPathComponent("Galgame/安装包/夜灯.zip"))
        try Data("cbz".utf8).write(to: library.appendingPathComponent("Comic/安装包/第1话.cbz"))
        try Data("{}".utf8).write(to: library.appendingPathComponent(".记录.json"))
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.archives.appendingPathComponent("夜灯.zip").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.extracted.appendingPathComponent("夜灯").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.comicArchives.appendingPathComponent("第1话.cbz").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.comicExtracted.appendingPathComponent("第1话").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.root.appendingPathComponent(".记录.json").path))
    }

    func testArchiveAndFolderListing() throws { // 实例：安装包里 zip/7z 才收；已解压里只列目录
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        try Data().write(to: inbox.archives.appendingPathComponent("one.zip"))
        try Data().write(to: inbox.archives.appendingPathComponent("two.7z"))
        try Data().write(to: inbox.archives.appendingPathComponent("readme.txt")) // 非压缩包，不该进列表
        XCTAssertEqual(inbox.archiveItems().map(\.lastPathComponent), ["one.zip", "two.7z"])
        try FileManager.default.createDirectory(at: inbox.extracted.appendingPathComponent("夜灯"), withIntermediateDirectories: true)
        XCTAssertEqual(inbox.extractedFolders().map(\.lastPathComponent), ["夜灯"])
    }

    func testFolderNameAvoidsCollision() throws { // 实例：两个包都叫「游戏」，第二个要另起目录名
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let first = inbox.archives.appendingPathComponent("游戏.zip")
        let second = inbox.archives.appendingPathComponent("游戏.7z")
        try FileManager.default.createDirectory(at: inbox.extracted.appendingPathComponent("游戏"), withIntermediateDirectories: true)
        XCTAssertEqual(inbox.folderName(for: second), "游戏 2") // 「游戏」已被占用
        XCTAssertEqual(inbox.folderName(for: first), "游戏 2") // 同名的 zip 也会避开已存在目录
    }

    func testInPlaceImportReadsFromExtractedFolder() throws { // 实例：解压到「已解压」后不复制，书架直接读那份目录
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let archive = inbox.archives.appendingPathComponent("night.zip")
        try writeStoredZip(at: archive, entries: [("Night/0.txt", Data("*start\ncaption \"夜灯\"\n你好。@\nend\n".utf8))])
        let target = inbox.extracted.appendingPathComponent("night", isDirectory: true)
        try ZipExtractor.extract(from: archive, to: target) // 模拟启动扫描时解压这一步
        let library = try LibraryStore(storageRoot: documents.appendingPathComponent(".support"), documentsRoot: documents)
        let games = try PackageImporter.importItem(at: target, library: library, inPlace: true)
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games[0].sourceFolder, "database/galgame/extracted/night/Night") // 记录指向「文件」里的原目录
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.gameDirectory(games[0]).appendingPathComponent("0.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.storageRoot.appendingPathComponent("Games").appendingPathComponent(games[0].folderName).path)) // 没有复制到应用支持目录
        try library.delete(games[0].id) // 移出书架时把「已解压」里那份也删掉
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("Night").path))
    }

    func testCandidateRootsStaysFastOnBigGame() throws { // 实例：3000 个文件、20 个子目录的游戏，识别根目录不能慢到像卡死
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let game = inbox.extracted.appendingPathComponent("big", isDirectory: true)
        let night = game.appendingPathComponent("Night", isDirectory: true)
        try FileManager.default.createDirectory(at: night, withIntermediateDirectories: true)
        try Data("*start\n你好。@\n".utf8).write(to: night.appendingPathComponent("0.txt"))
        for folder in 0..<20 {
            let dir = night.appendingPathComponent("sub\(folder)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for file in 0..<150 {
                try Data([UInt8(file % 200)]).write(to: dir.appendingPathComponent("f\(file).dat"))
            }
        }
        let started = Date()
        let roots = PackageInspector.candidateRoots(in: game) // 只看各层直接文件，不做全树索引
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(roots.map(\.lastPathComponent), ["Night"]) // 真正的游戏目录是 Night
        XCTAssertLessThan(elapsed, 0.5, "识别 3000 个文件的游戏用了 \(elapsed) 秒，说明还在逐个 stat 文件")
    }

    func testDeepNestedGameWithDotInFolderNameIsFound() throws { // 实例：游戏本体藏在「名字带点」的两层目录里
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let root = inbox.extracted.appendingPathComponent("同居恋人洛丽塔", isDirectory: true)
        let versioned = root.appendingPathComponent("同居恋人洛丽塔 v1.0", isDirectory: true) // 名字里有点，旧逻辑会跳过
        let inner = versioned.appendingPathComponent("游戏本体", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("caption \"同居恋人洛丽塔\"\n你好。@\n".utf8).write(to: inner.appendingPathComponent("0.txt"))
        let roots = PackageInspector.candidateRoots(in: root)
        XCTAssertEqual(roots.last?.lastPathComponent, "游戏本体") // 能一直找到第三层
        let library = try LibraryStore(storageRoot: documents.appendingPathComponent(".support"), documentsRoot: documents)
        let games = try PackageImporter.importItem(at: root, library: library, inPlace: true)
        XCTAssertEqual(games.count, 1)
        XCTAssertTrue(games[0].sourceFolder?.hasSuffix("游戏本体") == true)
        XCTAssertEqual(games[0].title, "同居恋人洛丽塔")
    }

    func testEncryptedONSWithoutScriptStillAppearsOnShelf() throws { // 实例：只有 nscript.___ 和 arc.nsa，旧逻辑会报「没有游戏标记」
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let root = inbox.extracted.appendingPathComponent("老游戏", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([0x00]).write(to: root.appendingPathComponent("nscript.___"))
        try Data(repeating: 0, count: 64).write(to: root.appendingPathComponent("arc.nsa"))
        let library = try LibraryStore(storageRoot: documents.appendingPathComponent(".support"), documentsRoot: documents)
        let games = try PackageImporter.importItem(at: root, library: library, inPlace: true)
        XCTAssertEqual(games.count, 1) // 宽松识别兜底，不再直接丢掉
        XCTAssertEqual(games[0].engine, .ons)
        XCTAssertFalse(games[0].canLaunch) // 没有明文脚本，确定不能运行
    }

    func testKirikiriXP3WithUnparsableIndexIsRecognized() throws { // 实例：data.xp3 索引被加密，解不出成员，但名字就是证据
        let documents = try makeTemp()
        let inbox = Inbox(documentsRoot: documents)
        try inbox.prepare()
        let root = inbox.extracted.appendingPathComponent("KRKR游戏", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: root.appendingPathComponent("data.xp3")) // 不是合法 XP3 头，模拟加密索引
        try Data([0x00]).write(to: root.appendingPathComponent("patch.xp3"))
        try Data([0x00]).write(to: root.appendingPathComponent("wutcwf.dll"))
        let library = try LibraryStore(storageRoot: documents.appendingPathComponent(".support"), documentsRoot: documents)
        let games = try PackageImporter.importItem(at: root, library: library, inPlace: true)
        XCTAssertEqual(games.count, 1) // 以前这里会报「没有找到游戏文件」
        XCTAssertEqual(games[0].engine, .krkr)
        XCTAssertFalse(games[0].canLaunch) // 索引加密，暂时跑不了，但要出现在书架
    }

    private func writeStoredZip(at url: URL, entries: [(String, Data)]) throws { // 写一个只用存储法的 zip，够测试读回内容
        var locals = Data()
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let name = Data(entry.0.utf8)
            let payload = entry.1
            var local = Data()
            local.append(le32(0x0403_4B50))
            local.append(le16(20))
            local.append(le16(1 << 11))
            local.append(le16(0))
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
            item.append(le32(0x0201_4B50))
            item.append(le16(20))
            item.append(le16(20))
            item.append(le16(1 << 11))
            item.append(le16(0))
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
        var end = Data()
        end.append(le32(0x0605_4B50))
        end.append(le16(0))
        end.append(le16(0))
        end.append(le16(UInt16(entries.count)))
        end.append(le16(UInt16(entries.count)))
        end.append(le32(UInt32(central.count)))
        end.append(le32(offset))
        end.append(le16(0))
        var file = locals
        file.append(central)
        file.append(end)
        try file.write(to: url)
    }

    private func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private func makeTemp() throws -> URL { // 建 temporaryDirectory/eki-inbox-<UUID>/，测试结束删掉
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eki-inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
