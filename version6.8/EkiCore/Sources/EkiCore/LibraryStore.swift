// 书架仓库。storageRoot 下放 library.json、Games/、Covers/、Bookmarks/；导入暂存另用 Importing/。
// documentsRoot 是收件箱。顶层名为「已导入」或以 . 开头的项不会出现在待导入列表。
// 时长不单独写文件：addPlayTime 累加 playTimeSeconds，再把整表 atomic 写回 storageRoot/library.json。
import Foundation

public final class LibraryStore: @unchecked Sendable { // 内存中的 games 与 storageRoot/library.json 同步；导入在后台线程也会改它，所以用锁
    public let storageRoot: URL // 沙盒数据根。测试里是临时目录/support
    public let documentsRoot: URL // 收件箱根。测试里是临时目录/docs
    private var storedGames: [GameRecord] = [] // 书架数组，和 library.json 是同一份数据
    private let lock = NSRecursiveLock() // 后台导入与界面读取可能同时发生，读写都走这把锁

    public var games: [GameRecord] { // 界面读的永远是一份快照，避免和后台写入撞上
        lock.lock()
        defer { lock.unlock() }
        return storedGames
    }

    public init(storageRoot: URL, documentsRoot: URL) throws { // 建好 Games/、Covers/、Bookmarks/ 和收件箱，再从 library.json 读回
        self.storageRoot = storageRoot
        self.documentsRoot = documentsRoot
        try FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("Games"), withIntermediateDirectories: true) // 游戏本体：Games/<folderName>/
        try FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("Covers"), withIntermediateDirectories: true) // 封面：Covers/<UUID>.<ext>
        try FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("Bookmarks"), withIntermediateDirectories: true) // 书签：Bookmarks/<UUID>.json
        try FileManager.default.createDirectory(at: documentsRoot, withIntermediateDirectories: true) // 收件箱本身，不在 storageRoot 下
        try reload() // 没有 library.json 时保持空数组
    }

    public func reload() throws { // 从 storageRoot/library.json 解码 [GameRecord]；文件不存在就清空内存
        lock.lock()
        defer { lock.unlock() }
        let url = libraryFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            storedGames = [] // 第一次打开，还没写过书架
            return
        }
        let data = try Data(contentsOf: url)
        do {
            storedGames = try Self.decoder.decode([GameRecord].self, from: data) // 日期按 ISO8601 解
        } catch {
            // 书架文件坏了不要直接崩：留一份备份，从空书架开始。
            // 否则 App 会退到临时目录，每次启动都把「安装包」重新导入一遍，看起来像卡死。
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: backup)
            storedGames = []
        }
    }

    @discardableResult
    public func upsert(_ game: GameRecord) throws -> GameRecord { // 同 id 覆盖，否则追加，然后整表写入 library.json
        lock.lock()
        defer { lock.unlock() }
        if let index = storedGames.firstIndex(where: { $0.id == game.id }) {
            storedGames[index] = game // 已在书架上，按 UUID 替换这一条
        } else {
            storedGames.append(game) // 新游戏，加到数组末尾
        }
        try save()
        return game
    }

    public func update(_ id: UUID, _ body: (inout GameRecord) -> Void) throws { // 按 id 改一条再 save；找不到就不写盘
        lock.lock()
        defer { lock.unlock() }
        guard let index = storedGames.firstIndex(where: { $0.id == id }) else { return } // 没有这条记录，时长和封面文件名都不会落盘
        body(&storedGames[index])
        try save()
    }

    public func delete(_ id: UUID) throws { // 从数组去掉，并删除 Games/、Covers/、Bookmarks/ 里属于这部游戏的文件
        lock.lock()
        defer { lock.unlock() }
        guard let game = storedGames.first(where: { $0.id == id }) else { return }
        storedGames.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: gameDirectory(game)) // 普通游戏删 Games/<folderName>/；收件箱来源的删「已解压」里那一份
        if let cover = coverURL(for: game) { try? FileManager.default.removeItem(at: cover) } // 有封面才删 Covers/<文件名>
        try? FileManager.default.removeItem(at: bookmarkURL(id)) // Bookmarks/<UUID>.json；没有也不报错
        try save() // 目录删失败也仍把书架写回去，避免列表还留着已删 id
    }

    public func addPlayTime(_ seconds: TimeInterval, to id: UUID, now: Date = Date()) throws { // 累加秒数并记下时刻；seconds <= 0 直接返回，不写 library.json
        guard seconds > 0 else { return } // 0 或负数不加，避免一次空调用改掉「尚未游玩」
        try update(id) { game in
            game.playTimeSeconds += seconds // 例：原来 0，传入 95，存 95；文案变成「1 分钟」
            game.lastPlayedAt = now // 同时刷新「最近」筛选和「最近游玩」排序
        }
    }

    public func forget(_ id: UUID) throws { // 只移出书架，不删游戏目录。同一个解压目录里还有别的游戏时用这个
        lock.lock()
        defer { lock.unlock() }
        guard storedGames.contains(where: { $0.id == id }) else { return }
        storedGames.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: bookmarkURL(id)) // 书签没有保留意义
        try save()
    }

    public func gameDirectory(_ game: GameRecord) -> URL { // 这部游戏的脚本目录
        if let source = game.sourceFolder { // 收件箱里已解压的那份，直接读原目录，不复制
            if source.hasPrefix("/") { return URL(fileURLWithPath: source) } // 少数情况下存的是绝对路径（相对路径算不出来时）
            return documentsRoot.appendingPathComponent(source)
        }
        return storageRoot.appendingPathComponent("Games", isDirectory: true).appendingPathComponent(game.folderName, isDirectory: true) // 普通导入：storageRoot/Games/<folderName>/
    }

    public func coverURL(for game: GameRecord) -> URL? { // coverFileName 为 nil 时没有封面文件
        guard let name = game.coverFileName else { return nil }
        return storageRoot.appendingPathComponent("Covers").appendingPathComponent(name) // storageRoot/Covers/<name>
    }

    public func bookmarkURL(_ id: UUID) -> URL { // 书签路径：storageRoot/Bookmarks/<UUID>.json
        storageRoot.appendingPathComponent("Bookmarks").appendingPathComponent("\(id.uuidString).json")
    }

    public func saveCover(_ data: Data, for id: UUID, fileExtension: String) throws -> String { // 封面写到 Covers/<UUID>.<ext>，再把文件名写回 GameRecord
        let ext = fileExtension.isEmpty ? "img" : fileExtension // 空扩展名落成 .img，避免无后缀文件
        let name = "\(id.uuidString).\(ext)"
        let url = storageRoot.appendingPathComponent("Covers").appendingPathComponent(name)
        try data.write(to: url, options: .atomic) // 先写临时文件再换名，避免读到半张图
        try update(id) { $0.coverFileName = name } // 找不到 id 时 update 直接 return，文件已写但记录没改
        return name
    }

    public func clearCover(for id: UUID) throws { // 去掉封面文件和记录。用来换掉游戏包里那张不像封面的 icon.png
        guard let game = games.first(where: { $0.id == id }) else { return }
        if let url = coverURL(for: game) { try? FileManager.default.removeItem(at: url) }
        try update(id) { $0.coverFileName = nil }
    }

    public func dropboxItems() -> [URL] { // 列出 documentsRoot 顶层待导入项；「已导入」和点开头的隐藏项排除
        guard let items = try? FileManager.default.contentsOfDirectory(at: documentsRoot, includingPropertiesForKeys: nil, options: []) else {
            return [] // 目录读失败就当收件箱是空的
        }
        return items.filter { url in
            let name = url.lastPathComponent
            if name == "已导入" || name.hasPrefix(".") { return false } // 已归档目录和 .DS_Store 之类不进列表
            return true
        }
    }

    private var libraryFile: URL { storageRoot.appendingPathComponent("library.json") } // 整张书架的唯一 JSON

    private func save() throws { // 把 storedGames 整表编码进 storageRoot/library.json（调用方已持锁）
        let data = try Self.encoder.encode(storedGames)
        try data.write(to: libraryFile, options: .atomic) // 原子替换，崩溃时不会留下半截 JSON
    }

    private static let encoder: JSONEncoder = { // prettyPrinted + sortedKeys，日期用 ISO8601
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys] // 键排序，方便对着文件找 playTimeSeconds
        encoder.dateEncodingStrategy = .iso8601 // lastPlayedAt、addedAt 写成 2023-11-14T22:13:20Z 这种
        return encoder
    }()

    private static let decoder: JSONDecoder = { // 与 encoder 配对，只认 ISO8601 日期
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
