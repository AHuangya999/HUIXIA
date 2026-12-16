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
        startupError = nil
        tearingDown = false
        pictureGeneration = 0
        pictureLogged = false
        eki_install_sdl_window_scene_hook() // 必须在 SDL_CreateWindow 之前，窗口创建时才挂得上场景
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        previousWindow = scenes.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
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
            startupError = status == EKI_KRKR_ALREADY_RUNNING
                ? "上一部游戏没有正常退出，引擎状态还在。请从后台关掉绘匣再打开。"
                : EngineSettings.startupErrorSummary()
            return false
        }
        // 启动脚本异常时引擎会继续返回，但游戏没起来：把日志尾部摘要出来并主动退出。
        guard isRunning else {
            startupError = EngineSettings.startupErrorSummary() ?? "启动脚本已经退出，没有可显示的游戏窗口。"
            previousWindow?.makeKeyAndVisible()
            previousWindow = nil
            return false
        }
        _ = presentWindow()
        self.onEnd = onEnd
        eki_set_frame_flush_block { [weak self] in
            self?.flushEngineFrame()
        }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        return true
    }

    private weak var presentedWindow: UIWindow?

    private func findSDLWindow(in scene: UIWindowScene) -> UnsafeMutableRawPointer? {
        for window in scene.windows {
            let rootName = window.rootViewController.map { String(describing: type(of: $0)) } ?? ""
            let viewName = window.rootViewController?.view.map { String(describing: type(of: $0)) } ?? ""
            if rootName.contains("SDL_uikitviewcontroller") || viewName.contains("SDL_uikitview") {
                return Unmanaged.passUnretained(window).toOpaque()
            }
        }
        return nil
    }

    private func foregroundScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? previousWindow?.windowScene
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }

    @discardableResult private func presentWindow() -> Bool {
        guard let scene = foregroundScene() else {
            eki_krkr_log_window("eki-window scene=missing")
            return false
        }
        guard let raw = eki_krkr_engine_window() ?? findSDLWindow(in: scene) else {
            eki_krkr_log_window("eki-window handle=missing")
            return false
        }
        let window = Unmanaged<UIWindow>.fromOpaque(raw).takeUnretainedValue()
        if window.windowScene !== scene { window.windowScene = scene }
        let bounds = scene.coordinateSpace.bounds
        if bounds.width > 1, bounds.height > 1 { window.frame = bounds }
        window.windowLevel = .normal + 1
        window.isHidden = false
        window.backgroundColor = .black
        window.rootViewController?.view.backgroundColor = .black
        window.makeKeyAndVisible()
        window.isUserInteractionEnabled = true
        let rootView = window.rootViewController?.view
        rootView?.isUserInteractionEnabled = true
        if let rootView, rootView.bounds.width < 2 || rootView.bounds.height < 2 {
            rootView.frame = window.bounds
        }
        rootView?.layoutIfNeeded()
        window.layoutIfNeeded()
        presentedWindow = window
        let rootName = window.rootViewController.map { String(describing: type(of: $0)) } ?? "nil"
        let subviews = rootView?.subviews.map { String(describing: type(of: $0)) }.joined(separator: ",") ?? ""
        let listed = scene.windows.map { candidate in
            let name = candidate.rootViewController.map { String(describing: type(of: $0)) } ?? "nil"
            return "\(type(of: candidate))/\(name)/lvl\(candidate.windowLevel.rawValue)/hid\(candidate.isHidden)/\(Int(candidate.bounds.width))x\(Int(candidate.bounds.height))"
        }.joined(separator: " | ")
        eki_krkr_log_window("eki-window scene=\(window.windowScene == nil ? "nil" : "set") level=\(window.windowLevel.rawValue) hidden=\(window.isHidden) root=\(rootName) bounds=\(Int(window.bounds.width))x\(Int(window.bounds.height)) view=\(Int(rootView?.bounds.width ?? 0))x\(Int(rootView?.bounds.height ?? 0)) subs=[\(subviews)] windows=[\(listed)]")
        return true
    }

    var windowScene: UIWindowScene? { presentedWindow?.windowScene ?? previousWindow?.windowScene }

    private var tearingDown = false
    private var pictureWindow: UIWindow?
    private var pictureView: UIImageView?
    private var pictureGeneration: Int32 = 0
    private var pictureLogged = false

    @objc private func tick() {
        // 暂停后再进引擎。脚本错误框会把主循环跑起来，不能让下一次刷新嵌套进来。
        displayLink?.isPaused = true
        let running = eki_krkr_pump()
        if running == 0 { // 引擎要求退出（游戏内退出或点了返回书架）
            beginTeardown()
            return
        }
        if presentedWindow?.windowScene == nil || presentedWindow?.isHidden != false {
            presentWindow() // 窗口可能晚于启动脚本才创建，或被主窗口从场景里挤掉
        }
        takeEngineFrame()
        displayLink?.isPaused = false
    }

    fileprivate func flushEngineFrame() {
        guard !tearingDown else { return }
        takeEngineFrame()
    }

    private func takeEngineFrame() {
        var width: Int32 = 0
        var height: Int32 = 0
        var pitch: Int32 = 0
        var generation: Int32 = 0
        guard let pixels = eki_engine_frame_bgra(&width, &height, &pitch, &generation) else { return }
        guard generation != pictureGeneration, width > 1, height > 1, pitch >= width * 4 else { return }
        pictureGeneration = generation
        let count = Int(pitch) * Int(height)
        showPicture(Data(bytes: pixels, count: count), width: Int(width), height: Int(height), pitch: Int(pitch))
    }

    private func showPicture(_ bytes: Data, width: Int, height: Int, pitch: Int) {
        guard !tearingDown, let scene = foregroundScene() else { return }
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pitch,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: info,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return }
        let uiImage = UIImage(cgImage: image)
        // iPadOS 27 不一定显示额外窗口，所以游戏窗口上也贴一张。
        if presentedWindow == nil { presentWindow() }
        if let host = presentedWindow {
            if pictureView?.superview !== host {
                pictureView?.removeFromSuperview()
                let imageView = UIImageView(frame: host.bounds)
                imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                imageView.contentMode = .scaleAspectFit
                imageView.backgroundColor = .black
                imageView.isUserInteractionEnabled = false
                imageView.layer.zPosition = 1000
                host.addSubview(imageView)
                pictureView = imageView
            }
            pictureView?.frame = host.bounds
            pictureView?.image = uiImage
            if let pictureView { host.bringSubviewToFront(pictureView) }
        }
        // 模拟器上独立窗口能盖住 Metal 的黑屏。点按仍然穿过它。
        if pictureWindow?.windowScene !== scene {
            pictureWindow?.isHidden = true
            let window = EkiPictureWindow(windowScene: scene)
            window.frame = scene.coordinateSpace.bounds
            window.windowLevel = .normal + 2
            window.backgroundColor = .black
            let controller = UIViewController()
            window.rootViewController = controller
            let imageView = UIImageView(frame: window.bounds)
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.contentMode = .scaleAspectFit
            imageView.backgroundColor = .black
            imageView.isUserInteractionEnabled = false
            controller.view.addSubview(imageView)
            window.isHidden = false
            pictureWindow = window
        }
        if pictureWindow?.frame != scene.coordinateSpace.bounds {
            pictureWindow?.frame = scene.coordinateSpace.bounds
        }
        (pictureWindow?.rootViewController?.view.subviews.first as? UIImageView)?.image = uiImage
        if !pictureLogged {
            pictureLogged = true
            eki_krkr_log_window("eki-blit \(width)x\(height) pitch=\(pitch)")
        }
    }

    private func beginTeardown() {
        guard !tearingDown else { return }
        tearingDown = true
        displayLink?.invalidate()
        displayLink = nil
        let shelf = previousWindow
        let callback = onEnd
        onEnd = nil
        // 先让画面淡出去，再拆 SDL。拆窗口仍离开这次显示回调，避免和 Metal 提交抢同一帧。
        ShelfReturn.fade(except: shelf) {
            self.pictureView?.removeFromSuperview()
            self.pictureView = nil
            self.pictureWindow = nil
            self.presentedWindow = nil
            self.previousWindow = nil
            DispatchQueue.main.async {
                eki_krkr_cleanup()
                shelf?.makeKeyAndVisible()
                callback?()
            }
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
}

/// 引擎的 SDL 窗口会盖住整块屏幕，用一个更高层级的透明窗口放「返回书架」。
final class KREngineOverlay {
    private var window: UIWindow?

    func show(in scene: UIWindowScene?, onQuit: @escaping () -> Void) {
        guard let scene else { return }
        let window = EngineControlsWindow(windowScene: scene)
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

private final class EkiPictureWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }
}

private final class EngineControlsWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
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

        var config = UIButton.Configuration.plain()
        config.title = "返回书架"
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        config.background.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        config.background.cornerRadius = 16
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 15, weight: .semibold)
            return outgoing
        }
        let button = UIButton(configuration: config)
        button.addTarget(self, action: #selector(quit), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)

        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
        ])
    }

    @objc private func quit() {
        onQuit()
    }
}
#endif
