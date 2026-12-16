// 引擎启动前的目录与日志准备（3.x）。
// 作用：把「游戏目录」校正到真正含 data.xp3 / startup.tjs 的那一层，并给引擎挂上日志文件，
// 黑屏时能直接取出引擎自己写的错误，而不是只看到一片黑。
import Foundation

enum EngineLaunch {
    /// 引擎要的根目录：含 data.xp3 或 startup.tjs 的那一层（最多往下找三层）。
    static func resolveGameRoot(_ directory: URL) -> URL {
        if hasEntry(directory) { return directory }
        var queue: [(URL, Int)] = [(directory, 0)]
        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            guard depth < 3 else { continue }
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
        for name in ["data.xp3", "startup.tjs", "patch.xp3", "data.xp3.bak"] {
            if manager.fileExists(atPath: directory.appendingPathComponent(name).path) { return true }
        }
        // 任何 xp3 都算：有些游戏叫 data2.xp3、game.xp3
        if let items = try? manager.contentsOfDirectory(atPath: directory.path),
           items.contains(where: { $0.lowercased().hasSuffix(".xp3") }) {
            return true
        }
        return false
    }

    /// 日志直接放在 Documents/logs，不再套一层。文件 App：我的 iPad → 绘匣 → logs。
    static func logDirectory() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = documents.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previous = documents.appendingPathComponent("EngineLogs", isDirectory: true)
        if let items = try? FileManager.default.contentsOfDirectory(at: previous, includingPropertiesForKeys: nil) {
            for item in items {
                let target = dir.appendingPathComponent(item.lastPathComponent)
                if FileManager.default.fileExists(atPath: target.path) { continue }
                try? FileManager.default.moveItem(at: item, to: target)
            }
        }
        return dir
    }

    static func engineLogURL() -> URL {
        // 引擎默认把日志写到自己的 pref 目录（Application Support/krkrsdl2/krkr.console.log）。
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("krkrsdl2/krkr.console.log")
    }

    /// 读日志供设置页展示：崩溃栈优先，其次是桥接日志和引擎控制台日志合并。
    static func crashLogURL() -> URL {
        logDirectory().appendingPathComponent("crash.log")
    }

    /// 把上一轮的 engine.log 留成 engine.prev.log，避免闪退后什么都看不到。
    static func rotateLogs() {
        let manager = FileManager.default
        let current = logDirectory().appendingPathComponent("engine.log")
        let previous = logDirectory().appendingPathComponent("engine.prev.log")
        try? manager.removeItem(at: previous)
        if manager.fileExists(atPath: current.path) {
            try? manager.moveItem(at: current, to: previous)
        }
    }

    static func tailLog(maxLines: Int = 200) -> String {
        if let crash = try? String(contentsOf: crashLogURL(), encoding: .utf8), !crash.isEmpty {
            return "=== crash.log（上次崩溃） ===\n" + crash.suffix(6000)
        }
        var sections: [String] = []
        if let bridge = try? String(contentsOf: logDirectory().appendingPathComponent("engine.log"), encoding: .utf8),
           !bridge.isEmpty {
            sections.append("=== 桥接日志（eki-bridge） ===\n" + bridge.suffix(4000))
        }
        let console = engineLogURL()
        if let data = try? Data(contentsOf: console), !data.isEmpty,
           let text = String(data: data, encoding: .utf16) ?? String(data: data, encoding: .utf8) {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            sections.append("=== 引擎控制台日志 ===\n" + lines.suffix(maxLines).joined(separator: "\n"))
        }
        return sections.isEmpty ? "（还没有引擎日志）\n\n可能原因：引擎还没启动过，或它在创建窗口之前就失败了。" : sections.joined(separator: "\n\n")
    }

    static func clearLog() {
        try? FileManager.default.removeItem(at: logDirectory().appendingPathComponent("engine.log"))
    }
}
