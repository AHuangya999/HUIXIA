// 从游戏回到书架。书架先露在底下，盖住它的窗口再淡出并轻轻缩小，避免画面被一下子拆掉。
import UIKit

enum ShelfReturn {
    static func fade(except shelf: UIWindow?, then done: @escaping () -> Void) {
        let scene = shelf?.windowScene ?? foregroundScene()
        let covers = scene?.windows.filter { window in
            window !== shelf && !window.isHidden && window.alpha > 0.01
        } ?? []
        shelf?.makeKeyAndVisible()
        guard !covers.isEmpty else {
            done()
            return
        }
        UIView.animate(withDuration: 0.46, delay: 0, options: [.curveEaseInOut]) {
            for window in covers {
                window.alpha = 0
                window.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            }
        } completion: { _ in
            for window in covers {
                window.isHidden = true
                window.alpha = 1
                window.transform = .identity
            }
            done()
        }
    }

    private static func foregroundScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }
}
