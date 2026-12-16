// KRKR 真引擎桥接（2.x）。
// SDL/UIKit 必须在主线程建窗口和处理事件，所以引擎不跑后台线程：
// 启动在主线程，之后用 CADisplayLink 每帧调用 eki_krkr_pump()。
#if EKI_KRKR_ENGINE
import Foundation
import UIKit
import QuartzCore

final class KREngine {
    static let shared = KREngine()

    private var displayLink: CADisplayLink?
    private var onEnd: (() -> Void)?
    private var previousWindow: UIWindow?
    private(set) var startupError: String? // 本次启动是否在脚本层失败（供 AppModel 提示）

    var isRunning: Bool { eki_krkr_is_running() != 0 }

    /// 启动引擎。必须主线程调用。返回 false 表示初始化失败（游戏目录不对/脚本报错）。
    @discardableResult
    func start(gameDirectory: URL, gameID: String = "", onEnd: @escaping () -> Void) -> Bool {
        guard !isRunning else { return false }
        previousWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        let root = EngineLaunch.resolveGameRoot(gameDirectory) // 校正到含 data.xp3 / startup.tjs 的那一层
        EngineLaunch.rotateLogs() // 上一份日志留成 engine.prev.log，闪退后还能看
        _ = eki_krkr_capture_log(EngineLaunch.logDirectory().path) // 引擎日志逐行写入 engine.log
        eki_krkr_install_crash_handler(EngineLaunch.logDirectory().path) // 崩溃时把栈写进 crash.log
        let encoding = EngineSettings.encoding(for: gameID) // 先按游戏 id，回退全局
        encoding.withCString { eki_krkr_set_read_encoding($0) } // 空串=引擎默认 UTF-8
        gameID.withCString { eki_krkr_set_game_id($0) }
        NSLog("EKI engine: root=%@ game=%@ encoding=%@ logDir=%@", root.path, gameID, encoding.isEmpty ? "default" : encoding, EngineLaunch.logDirectory().path)
        let status = eki_krkr_start(root.path)
        guard status.rawValue == 0 else { // EKI_KRKR_OK
            previousWindow = nil
            // 同进程第二次启动会被桥接层拒绝（引擎状态无法安全重建）。
            let log = (try? String(contentsOf: EngineLaunch.logDirectory().appendingPathComponent("engine.log"), encoding: .utf8)) ?? ""
            startupError = log.contains("stale-refused")
                ? "引擎每次运行后需要完全重启绘匣才能再启动游戏。请从后台关掉绘匣再打开。"
                : nil
            return false
        }
        // 启动脚本异常时引擎会继续返回，但游戏没起来：把日志尾部摘要出来并主动退出。
        self.startupError = EngineSettings.startupErrorSummary()
        if let raw = eki_krkr_engine_window() {
            let window = Unmanaged<UIWindow>.fromOpaque(raw).takeUnretainedValue()
            window.windowLevel = .normal + 1
            window.makeKeyAndVisible() // 让 SDL 窗口盖在绘匣主窗口之上
        }
        self.onEnd = onEnd
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        return true
    }

    @objc private func tick() {
        if eki_krkr_pump() == 0 { // 引擎要求退出（游戏内退出或点了返回书架）
            finish()
        }
    }

    func quit() {
        _ = eki_krkr_request_quit()
    }

    /// 取走并清空本次启动的脚本错误摘要。
    func consumeStartupError() -> String? {
        defer { startupError = nil }
        return startupError
    }

    private func finish() {
        displayLink?.invalidate()
        displayLink = nil
        previousWindow?.makeKeyAndVisible() // SDL 窗口被清掉后，把绘匣主窗口抢回来
        previousWindow = nil
        let callback = onEnd
        onEnd = nil
        callback?()
    }
}

/// 引擎的 SDL 窗口会盖住整块屏幕，用一个更高层级的透明窗口放「返回书架」。
final class KREngineOverlay {
    private var window: UIWindow?

    func show(onQuit: @escaping () -> Void) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.rootViewController = KREngineOverlayController(onQuit: onQuit)
        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

private final class KREngineOverlayController: UIViewController {
    private let onQuit: () -> Void

    init(onQuit: @escaping () -> Void) {
        self.onQuit = onQuit
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let button = UIButton(type: .system)
        button.setTitle("返回书架", for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        button.tintColor = .white
        button.layer.cornerRadius = 16
        button.addTarget(self, action: #selector(quit), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)

        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
        ])
    }

    @objc private func quit() {
        KREngine.shared.quit()
        onQuit() // 先让界面收尾；真正清理在下一帧 pump 返回 0 时做
    }
}
#endif
