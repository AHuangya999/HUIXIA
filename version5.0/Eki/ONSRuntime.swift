// ONScripter 真引擎（5.0）。
// 官方启动器在脚本结束后调用 exit()。这里改成阻塞到游戏自己结束或点「返回书架」，然后回到书架。
#if EKI_ONS_ENGINE
import Foundation
import UIKit

final class ONSRuntime {
    static let shared = ONSRuntime()

    private(set) var startupError: String?
    private var shelf: UIWindow?

    @discardableResult
    func start(gameDirectory: URL, gameID: String) -> Bool {
        startupError = nil
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        shelf = scenes.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        eki_install_sdl_window_scene_hook()
        let root = ONSLaunch.resolveRoot(gameDirectory)
        let save = ONSLaunch.saveDirectory(for: root)
        let font = ONSLaunch.fontFile(in: root) ?? ""
        let encoding = ONSLaunch.encoding(from: EngineSettings.encoding(for: gameID))
        EngineLaunch.rotateLogs()
        let line = "ons 5.0 root=\(root.path)\nsave=\(save.path)\nfont=\(font.isEmpty ? "default.ttf" : font)\nencoding=\(encoding)\n"
        try? line.write(to: EngineLaunch.logDirectory().appendingPathComponent("engine.log"), atomically: true, encoding: .utf8)
        NSLog("EKI ons: root=%@ save=%@ encoding=%@", root.path, save.path, encoding)
        // 让「返回书架」先挂上窗口，再把主线程交给引擎的事件循环。
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let status = root.path.withCString { rootPath in
            save.path.withCString { savePath in
                font.withCString { fontPath in
                    encoding.withCString { encodingPath in
                        eki_ons_start(rootPath, savePath, fontPath, encodingPath)
                    }
                }
            }
        }
        shelf?.makeKeyAndVisible()
        shelf = nil
        guard status == 0 else {
            startupError = message(for: status, save: save)
            return false
        }
        return true
    }

    func quit() {
        eki_ons_request_quit()
    }

    func consumeStartupError() -> String? {
        defer { startupError = nil }
        return startupError
    }

    private func message(for status: Int32, save: URL) -> String {
        let log = (try? String(contentsOf: save.appendingPathComponent("stderr.txt"), encoding: .utf8))
            ?? (try? String(contentsOf: save.appendingPathComponent("stdout.txt"), encoding: .utf8))
            ?? ""
        let tail = log.split(separator: "\n").suffix(6).joined(separator: "\n")
        let reason: String
        switch status {
        case 1: reason = "没有找到游戏目录。"
        case 2: reason = "这个目录里没有 ONScripter 能读的脚本（0.txt / nscript.dat）。"
        case 3: reason = "ONScripter 没有把窗口建起来。"
        case 4: reason = "上一部游戏还没退出。"
        case 5: reason = "脚本运行出错，已经回到书架。"
        default: reason = "ONScripter 启动失败。"
        }
        if tail.isEmpty { return reason }
        return reason + "\n" + tail
    }
}
#endif
