// 滤镜框架（3.x）在 App 侧的门面。
// 现在只负责初始化与显示版本；真正的 XP3 挂钩等 KrKr2-Next 引擎接进来后再打开。
import Foundation

enum FilterHost {
    /// 链接进 App 的滤镜框架版本，形如 1.0.1；没链接时返回 nil。
    static var versionText: String? {
        let raw = eki_filters_version()
        guard raw != 0 else { return nil }
        let major = Int((raw >> 24) & 0xFF)
        let minor = Int((raw >> 16) & 0xFF)
        let patch = Int(raw & 0xFFFF)
        return "\(major).\(minor).\(patch)"
    }

    /// 启动时初始化：内置占位插件 + 用户插件目录（暂时传 nil，等插件导入做好再接）。
    static func initialize() {
        guard let version = versionText else {
            NSLog("EKI filters: 未链接")
            return
        }
        _ = eki_filters_init(nil) // 内置占位插件；用户插件目录等导入功能做好再接
        NSLog("EKI filters: 已初始化，版本 %@", version)
    }

    /// 给某个游戏设置滤镜配置（例如 chain=..., key=...）。留给后续设置页用。
    static func setConfig(gameID: String, text: String) {
        guard versionText != nil else { return }
        text.withCString { config in
            gameID.withCString { id in
                _ = eki_filters_set_game_config(id, config)
            }
        }
    }
}
