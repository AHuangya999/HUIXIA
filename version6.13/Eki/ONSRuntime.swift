// ONScripter 真引擎（6.13）。
// 官方启动器在脚本结束后调用 exit()。这里改成阻塞到游戏自己结束或点「书架」，然后回到书架。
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
        let line = "ons 6.13 root=\(root.path)\nsave=\(save.path)\nfont=\(font.isEmpty ? "default.ttf" : font)\nencoding=\(encoding)\n"
        try? line.write(to: EngineLaunch.logDirectory().appendingPathComponent("engine.log"), atomically: true, encoding: .utf8)
        NSLog("EKI ons: root=%@ save=%@ encoding=%@", root.path, save.path, encoding)
        let bar = ONSPlaybackBar()
        bar.show(in: shelf?.windowScene ?? scenes.first)
        var handedOff = false
        defer { if !handedOff { bar.hide() } }
        // 让导航栏先挂上窗口，再把主线程交给引擎的事件循环。
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        #if DEBUG
        if ProcessInfo.processInfo.environment["EKI_SMOKE_QUIT"] == "1" {
            Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in
                eki_ons_request_quit()
            }
        }
        #endif
        let status = root.path.withCString { rootPath in
            save.path.withCString { savePath in
                font.withCString { fontPath in
                    encoding.withCString { encodingPath in
                        eki_ons_start(rootPath, savePath, fontPath, encodingPath)
                    }
                }
            }
        }
        let shelfWindow = shelf
        shelf = nil
        handedOff = true
        ShelfReturn.fade(except: shelfWindow) {
            bar.hide()
        }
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

/// 盖在 ONScripter 上的导航栏。点空白处仍点到游戏。
private final class ONSPlaybackBar {
    private var window: UIWindow?
    private var controller: ONSPlaybackBarController?

    func show(in scene: UIWindowScene?) {
        guard let scene else { return }
        let window = ONSBarWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        let controller = ONSPlaybackBarController()
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        self.controller = controller
    }

    func hide() {
        controller?.stop()
        window?.isHidden = true
        window = nil
        controller = nil
    }
}

private final class ONSBarWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}

private final class ONSPlaybackBarController: UIViewController {
    private var timer: Timer?
    private let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let reveal = UIButton(type: .system)
    private var modeButtons: [Int: UIButton] = [:]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        bar.layer.cornerRadius = 22
        bar.clipsToBounds = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.contentView.addSubview(stack)

        stack.addArrangedSubview(commandButton("自动", command: 1))
        stack.addArrangedSubview(commandButton("快进", command: 2))
        stack.addArrangedSubview(commandButton("回想", command: 4))
        stack.addArrangedSubview(commandButton("菜单", command: 3))
        stack.addArrangedSubview(actionButton("隐藏", action: #selector(collapse)))
        stack.addArrangedSubview(actionButton("书架", action: #selector(leave)))

        var revealConfig = UIButton.Configuration.plain()
        revealConfig.title = "导航"
        revealConfig.baseForegroundColor = .white
        revealConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        revealConfig.background.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        revealConfig.background.cornerRadius = 16
        reveal.configuration = revealConfig
        reveal.addTarget(self, action: #selector(expand), for: .touchUpInside)
        reveal.translatesAutoresizingMaskIntoConstraints = false
        reveal.isHidden = true
        view.addSubview(reveal)

        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: bar.contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bar.contentView.bottomAnchor, constant: -6),
            reveal.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            reveal.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])

        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            self?.sync()
        }
        sync()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func commandButton(_ title: String, command: Int) -> UIButton {
        let button = makeButton(title)
        button.tag = command
        button.addTarget(self, action: #selector(sendCommand(_:)), for: .touchUpInside)
        if command == 1 || command == 2 { modeButtons[command] = button }
        return button
    }

    private func actionButton(_ title: String, action: Selector) -> UIButton {
        let button = makeButton(title)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func makeButton(_ title: String) -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.title = title
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        config.background.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        config.background.cornerRadius = 14
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 15, weight: .semibold)
            return outgoing
        }
        button.configuration = config
        return button
    }

    @objc private func sendCommand(_ sender: UIButton) {
        let command = Int32(sender.tag)
        if command == 2 && eki_ons_mode() == 2 {
            // 正在自动播放时，第一下只是把自动关掉，再发一次才进入快进。
            eki_ons_command(command)
        }
        eki_ons_command(command)
        sync()
    }

    @objc private func collapse() {
        bar.isHidden = true
        reveal.isHidden = false
    }

    @objc private func expand() {
        bar.isHidden = false
        reveal.isHidden = true
    }

    @objc private func leave() {
        timer?.invalidate()
        timer = nil
        eki_ons_request_quit()
    }

    private func sync() {
        let mode = eki_ons_mode()
        for (command, button) in modeButtons {
            let on = (command == 1 && mode == 2) || (command == 2 && mode == 1)
            var config = button.configuration ?? .plain()
            config.baseForegroundColor = on
                ? UIColor(red: 1, green: 0.86, blue: 0.55, alpha: 1)
                : .white
            config.background.backgroundColor = on
                ? UIColor.white.withAlphaComponent(0.22)
                : UIColor.white.withAlphaComponent(0.08)
            button.configuration = config
        }
    }
}
#endif
