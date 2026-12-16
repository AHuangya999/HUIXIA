// 「文件」App 里绘匣自己的文件夹。压缩包放进 database/galgame/archives，解开的游戏在 extracted。
// 漫画同样在 database/comic。logs 里直接放日志。打开时扫一遍：已经解开的目录直接用，没解过的压缩包才解。
// 记录里按压缩包文件名 + 大小 + 修改时间判断是不是同一个包，换过的包会重新解。
import Foundation

// 把游戏目录换算成「相对 Documents 的路径」。iOS 上 /var 和 /private/var 这两种写法会交替出现，
// 所以多试几种归一化再比前缀；都对不上就返回 nil，由调用方存绝对路径兜底。
public enum InboxPaths {
    public static func relativePath(of url: URL, under root: URL) -> String? {
        let pairs: [(String, String)] = [
            (url.resolvingSymlinksInPath().standardizedFileURL.path, root.resolvingSymlinksInPath().standardizedFileURL.path),
            (url.standardizedFileURL.path, root.standardizedFileURL.path),
            (url.path, root.path)
        ]
        for (child, parent) in pairs where child.hasPrefix(parent + "/") {
            return String(child.dropFirst(parent.count + 1))
        }
        return nil
    }
}

public struct InboxEntry: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pending // 已经解压，还没登记进书架
        case done // 已登记，正常
        case failed // 解压失败，记下原因，避免每次启动都卡在同一处
        case ignored // 用户从书架移除过，不再自动加回来
    }

    public var name: String // 压缩包文件名，或 folder:<目录名>
    public var size: Int64 // 用来判断包有没有被换过
    public var modified: TimeInterval
    public var folder: String // 解压出来的目录名，在 extracted 下面
    public var status: Status
    public var error: String?

    public init(name: String, size: Int64, modified: TimeInterval, folder: String, status: Status, error: String? = nil) {
        self.name = name
        self.size = size
        self.modified = modified
        self.folder = folder
        self.status = status
        self.error = error
    }
}

public final class Inbox {
    public let documents: URL
    public let root: URL // Documents/database
    public let archives: URL // database/galgame/archives
    public let extracted: URL // database/galgame/extracted
    public let comicArchives: URL // database/comic/archives
    public let comicExtracted: URL // database/comic/extracted
    public let musicArchives: URL // database/music/archives，先留着
    public let musicExtracted: URL // database/music/extracted，先留着
    private var cache: [String: InboxEntry]?

    public init(documentsRoot: URL) {
        self.documents = documentsRoot
        self.root = documentsRoot.appendingPathComponent("database", isDirectory: true)
        let galgame = root.appendingPathComponent("galgame", isDirectory: true)
        let comic = root.appendingPathComponent("comic", isDirectory: true)
        let music = root.appendingPathComponent("music", isDirectory: true)
        self.archives = galgame.appendingPathComponent("archives", isDirectory: true)
        self.extracted = galgame.appendingPathComponent("extracted", isDirectory: true)
        self.comicArchives = comic.appendingPathComponent("archives", isDirectory: true)
        self.comicExtracted = comic.appendingPathComponent("extracted", isDirectory: true)
        self.musicArchives = music.appendingPathComponent("archives", isDirectory: true)
        self.musicExtracted = music.appendingPathComponent("extracted", isDirectory: true)
    }

    // 启动时确保目录都在，并放一份说明；已经存在就什么都不做。
    public func prepare() throws {
        for folder in [archives, extracted, comicArchives, comicExtracted, musicArchives, musicExtracted] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        migrateLegacyLayout()
        let comicNote = comicArchives.appendingPathComponent("把压缩包放这里.txt")
        if !FileManager.default.fileExists(atPath: comicNote.path) {
            let text = """
            把漫画压缩包放在这个文件夹里。

            一本一个 zip / cbz / 7z 就可以。打开绘匣后会自动解到旁边的 extracted。
            一部作品有很多话时，建一个文件夹，里面按文件名排好，例如「第01话.zip」「第02话.zip」。
            已经解开的图片文件夹请直接放进 extracted。第2话会排在第10话前面。
            """
            try? text.write(to: comicNote, atomically: true, encoding: .utf8)
        }
        let note = root.appendingPathComponent("说明.txt")
        if !FileManager.default.fileExists(atPath: note.path) {
            let text = """
            绘匣的文件夹

            logs：日志直接放在这里。
            database/galgame：压缩包放进 archives，解开的游戏在 extracted。
            database/comic：压缩包放进 archives，解开的漫画在 extracted。
            database/music：先留着，以后用。
            打开绘匣会自动解压。加密的包会弹出输入框问密码。
            """
            try? text.write(to: note, atomically: true, encoding: .utf8)
        }
    }

    // 旧目录是「游戏库」，再早一版游戏包直接放在「游戏库/安装包」，漫画放在「游戏库/漫画」。
    // 已经在新位置的文件不动。
    private func migrateLegacyLayout() {
        let oldLibrary = documents.appendingPathComponent("游戏库", isDirectory: true)
        relocateChildren(from: oldLibrary.appendingPathComponent("Galgame").appendingPathComponent("安装包"), to: archives)
        relocateChildren(from: oldLibrary.appendingPathComponent("Galgame").appendingPathComponent("已解压"), to: extracted)
        relocateChildren(from: oldLibrary.appendingPathComponent("Comic").appendingPathComponent("安装包"), to: comicArchives)
        relocateChildren(from: oldLibrary.appendingPathComponent("Comic").appendingPathComponent("已解压"), to: comicExtracted)
        moveFileIfAbsent(
            from: oldLibrary.appendingPathComponent("Comic").appendingPathComponent("安装包").appendingPathComponent(".解压记录.json"),
            to: comicArchives.appendingPathComponent(".解压记录.json")
        )
        relocateChildren(from: oldLibrary.appendingPathComponent("安装包"), to: archives)
        relocateChildren(from: oldLibrary.appendingPathComponent("已解压"), to: extracted)
        let oldComic = oldLibrary.appendingPathComponent("漫画", isDirectory: true)
        relocateChildren(from: oldComic.appendingPathComponent("已解压"), to: comicExtracted)
        moveFileIfAbsent(from: oldComic.appendingPathComponent(".解压记录.json"), to: comicArchives.appendingPathComponent(".解压记录.json"))
        moveFileIfAbsent(from: oldLibrary.appendingPathComponent(".记录.json"), to: manifestURL)
        guard let items = try? FileManager.default.contentsOfDirectory(at: oldComic, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        for item in items {
            let name = item.lastPathComponent
            if name == "已解压" || name.hasPrefix(".") || name.hasSuffix(".txt") { continue }
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let destinationFolder = isDirectory ? comicExtracted : comicArchives
            let target = destinationFolder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            try? FileManager.default.moveItem(at: item, to: target)
        }
    }

    private func moveFileIfAbsent(from source: URL, to destination: URL) {
        guard FileManager.default.fileExists(atPath: source.path), !FileManager.default.fileExists(atPath: destination.path) else { return }
        try? FileManager.default.moveItem(at: source, to: destination)
    }

    private func relocateChildren(from source: URL, to destination: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") || name.hasSuffix(".txt") { continue }
            let target = destination.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            try? FileManager.default.moveItem(at: item, to: target)
        }
    }

    private var manifestURL: URL { root.appendingPathComponent(".记录.json") }

    // 读记录；文件坏了就当空记录，最多重新解一次，不影响启动。
    public func entries() -> [String: InboxEntry] {
        if let cache { return cache }
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([String: InboxEntry].self, from: data) else {
            cache = [:]
            return [:]
        }
        cache = decoded
        return decoded
    }

    public func save(_ entries: [String: InboxEntry]) throws {
        cache = entries
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        try data.write(to: manifestURL, options: .atomic)
    }

    // 记一个压缩包的结果；签名和原来不同说明包换了，覆盖掉旧记录。
    public func record(_ archive: URL, folder: String, status: InboxEntry.Status, error: String? = nil) throws {
        var all = entries()
        let signature = signature(of: archive) ?? (0, 0)
        all[archive.lastPathComponent] = InboxEntry(
            name: archive.lastPathComponent,
            size: signature.size,
            modified: signature.modified,
            folder: folder,
            status: status,
            error: error
        )
        try save(all)
    }

    // extracted 里的目录没有对应压缩包（用户直接拷进来的），用 folder: 前缀单独记一条。
    public func recordFolder(_ name: String, status: InboxEntry.Status, error: String? = nil) throws {
        var all = entries()
        let item = InboxEntry(name: name, size: 0, modified: 0, folder: name, status: status, error: error)
        all["folder:\(name)"] = item
        try save(all)
    }

    // 用户删掉游戏后标记 ignored，下次启动不会再把同一个包加回来。
    public func markIgnored(folder: String) throws {
        var all = entries()
        for key in all.keys where all[key]?.folder == folder {
            all[key]?.status = .ignored
            all[key]?.error = nil
        }
        try save(all)
    }

    // 解压过程中在目标目录里放一个标记文件。App 被强行杀掉时标记还在，
    // 下次启动据此删掉半成品目录重新解，避免把残缺文件当成完整游戏。
    static let extractingMarker = ".eki-extracting"

    public func markExtracting(_ folder: URL) {
        try? Data().write(to: folder.appendingPathComponent(Self.extractingMarker))
    }

    public func finishExtracting(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(Self.extractingMarker))
    }

    // 启动时调用：清掉上次没解完的目录，返回清掉了几个。
    @discardableResult
    public func cleanInterruptedExtractions() -> Int {
        var cleaned = 0
        for folder in extractedFolders() {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.extractingMarker).path) {
                try? FileManager.default.removeItem(at: folder)
                cleaned += 1
            }
        }
        return cleaned
    }

    // 只认 archives 直接下面的压缩包，不递归。
    public func archiveItems() -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: archives, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        let known: Set<String> = ["zip", "7z", "rar"]
        return items.filter { known.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // extracted 下面每个子目录都是一部游戏，按名字排序保证启动顺序稳定。
    public func extractedFolders() -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: extracted, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public func signature(of url: URL) -> (size: Int64, modified: TimeInterval)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return (Int64(values.fileSize ?? 0), values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    // 解压目标目录名：去掉扩展名和路径分隔符；重名时加序号，除非那个目录本来就是同一个包解出来的。
    public func folderName(for archive: URL) -> String {
        let base = archive.deletingPathExtension().lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "未命名" : trimmed
        let owned = entries()[archive.lastPathComponent]?.folder // 这个包上次解到哪，重解时沿用，不会多出一个副本
        var candidate = owned ?? name
        var suffix = 2
        while true {
            if candidate == owned { return candidate } // 自己上次的目录，直接覆盖重解
            let path = extracted.appendingPathComponent(candidate).path
            if !FileManager.default.fileExists(atPath: path) { return candidate } // 没被占用
            candidate = "\(name) \(suffix)" // 被别的包占了，加序号
            suffix += 1
        }
    }
}
