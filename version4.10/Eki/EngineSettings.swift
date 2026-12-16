// 真引擎的启动参数存储与日志摘要（4.x）。
// 编码按 gameID 存（eki.readEncoding.<id>），没有单独设置时回退到全局 eki.readEncoding。
import Foundation

enum EngineSettings {
    static func encoding(for gameID: String) -> String {
        let defaults = UserDefaults.standard
        if !gameID.isEmpty, let perGame = defaults.string(forKey: "eki.readEncoding.\(gameID)") {
            return perGame
        }
        return defaults.string(forKey: "eki.readEncoding") ?? ""
    }

    static func setEncoding(_ encoding: String, for gameID: String) {
        let defaults = UserDefaults.standard
        if gameID.isEmpty {
            defaults.set(encoding, forKey: "eki.readEncoding")
        } else {
            defaults.set(encoding, forKey: "eki.readEncoding.\(gameID)")
        }
    }

    /// 从本次 engine.log 里找启动脚本异常，返回给界面提示。
    static func startupErrorSummary() -> String? {
        let url = EngineLaunch.logDirectory().appendingPathComponent("engine.log")
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
        guard text.contains("Script exception raised") || text.contains("Fatal Error") else { return nil }
        let lines = text.split(separator: "\n").map(String.init)
        guard let index = lines.lastIndex(where: { $0.contains("Script exception raised") || $0.contains("Fatal Error") }) else { return nil }
        let tail = lines[index..<min(lines.count, index + 6)].joined(separator: "\n")
        return sanitize(tail)
    }

    /// 日志脱敏：绝对路径只留最后两段。
    static func sanitize(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(of: "/private/var/mobile/Containers/Data/Application/", with: "<APP>/")
        result = result.replacingOccurrences(of: "/var/mobile/Containers/Data/Application/", with: "<APP>/")
        return result
    }
}
