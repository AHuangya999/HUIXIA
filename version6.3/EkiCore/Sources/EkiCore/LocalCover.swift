// 游戏包里的 icon.png 多半是一张立绘，不是书架封面。只用来认出「这张封面是从包里抄来的」，好换成 VNDB 的图。
import Foundation

public enum LocalCover {
    private static let preferred = ["icon.png", "icon.jpg", "icon.jpeg", "cover.png", "cover.jpg", "cover.jpeg"]

    public static func sameBytes(cover: URL, gameDirectory: URL) -> Bool {
        guard let bundled = file(in: gameDirectory),
              let left = try? Data(contentsOf: cover),
              let right = try? Data(contentsOf: bundled) else { return false }
        return left == right
    }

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
