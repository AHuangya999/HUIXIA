// 游戏自己带的封面。ONScripter 的安装包通常在脚本旁边放 icon.png，书架以前只问 VNDB，对不上就一直是占位字。
// 只认这几个固定文件名，不去封包里翻 CG。已经有封面的书不覆盖，避免把用户选过的图换掉。
import Foundation

public enum LocalCover {
    private static let preferred = ["icon.png", "icon.jpg", "icon.jpeg", "cover.png", "cover.jpg", "cover.jpeg"]

    /// 在游戏目录，或它的直接子目录里找一张封面。找不到返回 nil。
    public static func file(in root: URL) -> URL? {
        if let hit = match(in: root) { return hit }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        for name in names where !name.hasPrefix(".") && name != "savedata" {
            let child = root.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: child.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            if let hit = match(in: child) { return hit }
        }
        return nil
    }

    /// 这本书还没有封面时，把游戏目录里的 icon/cover 图抄进 Covers/。已经有封面就什么都不做。
    @discardableResult
    public static func adopt(game: GameRecord, library: LibraryStore) throws -> Bool {
        guard game.coverFileName == nil else { return false }
        let root = library.gameDirectory(game)
        guard let file = file(in: root) else { return false }
        let data = try Data(contentsOf: file)
        guard !data.isEmpty else { return false }
        let ext = file.pathExtension.isEmpty ? "png" : file.pathExtension.lowercased()
        _ = try library.saveCover(data, for: game.id, fileExtension: ext)
        return true
    }

    private static func match(in directory: URL) -> URL? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        var folded: [String: String] = [:]
        for name in names { folded[name.lowercased()] = name }
        for want in preferred {
            guard let actual = folded[want] else { continue }
            let url = directory.appendingPathComponent(actual)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                return url
            }
        }
        return nil
    }
}
