// ONScripter 启动前的目录、存档和字体（5.0）。
// 游戏根是含 0.txt / nscript.dat / arc.nsa 的那一层。存档放在这部游戏自己的 savedata 里。
import CoreText
import Foundation

enum ONSLaunch {
    static func resolveRoot(_ directory: URL) -> URL {
        if hasEntry(directory) { return directory }
        var queue: [(URL, Int)] = [(directory, 0)]
        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            guard depth < 4 else { continue }
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: current, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { continue }
                if hasEntry(item) { return item }
                queue.append((item, depth + 1))
            }
        }
        return directory
    }

    static func hasEntry(_ directory: URL) -> Bool {
        let manager = FileManager.default
        let names = ["0.txt", "00.txt", "nscript.dat", "nscript.___", "arc.nsa", "arc.sar", "arc1.nsa", "ons.cfg"]
        for name in names where manager.fileExists(atPath: directory.appendingPathComponent(name).path) {
            return true
        }
        if let items = try? manager.contentsOfDirectory(atPath: directory.path) {
            return items.contains { name in
                let lower = name.lowercased()
                return lower.hasSuffix(".nsa") || lower.hasSuffix(".sar") || lower.hasSuffix(".ns2")
            }
        }
        return false
    }

    /// 存档目录和游戏正文分开，避免两部 ONS 写到同一个地方。
    static func saveDirectory(for root: URL) -> URL {
        let directory = root.appendingPathComponent("savedata", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 优先用游戏自带的 ttf。没有就用系统里的冬青黑体或苹方，路径交给 SDL_ttf。
    static func fontFile(in root: URL) -> String? {
        let manager = FileManager.default
        for name in ["default.ttf", "default.ttc", "default.otf", "FONT.TTF"] {
            let path = root.appendingPathComponent(name).path
            if manager.fileExists(atPath: path) { return path }
        }
        if let items = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let fonts = items.filter { ["ttf", "ttc", "otf"].contains($0.pathExtension.lowercased()) }
            if let first = fonts.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first {
                return first.path
            }
        }
        for name in ["HiraginoSans-W3", "Hiragino Sans", "PingFangSC-Regular", "PingFang SC"] {
            let font = CTFontCreateWithName(name as CFString, 16, nil)
            guard let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL else { continue }
            if manager.fileExists(atPath: url.path) { return url.path }
        }
        return nil
    }

    /// 绘匣里的编码名换成 onsyuri 的三种：sjis / utf8 / gbk。留空时用 gbk，这是这套引擎的默认。
    static func encoding(from setting: String) -> String {
        let folded = setting.lowercased()
        if folded.contains("shift") || folded.contains("sjis") || folded == "932" { return "sjis" }
        if folded.contains("utf") { return "utf8" }
        return "gbk"
    }
}
