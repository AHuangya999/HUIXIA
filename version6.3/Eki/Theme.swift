// 绘匣的视觉常量。书架、详情页、播放器都从这里取颜色和字体。
// Ink 是调色板，Typeface 把「宋体 SC」收成两个入口，避免各处各写一套色值和字体名。
// EngineKind.tint 把引擎种类映射成封面角标颜色；改这里只改外观，不改导入或播放。
import SwiftUI
import EkiCore

enum Ink { // 颜色全部跟着外观走：深色是墨黑暖纸，浅色是米白深字
    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let background = adaptive(
        dark: UIColor(red: 0.07, green: 0.06, blue: 0.05, alpha: 1),
        light: UIColor(red: 0.97, green: 0.96, blue: 0.94, alpha: 1)
    )
    static let sidebar = adaptive(
        dark: UIColor(red: 0.11, green: 0.09, blue: 0.08, alpha: 1),
        light: UIColor(red: 0.93, green: 0.91, blue: 0.88, alpha: 1)
    )
    static let card = adaptive(
        dark: UIColor(red: 0.14, green: 0.12, blue: 0.10, alpha: 1),
        light: UIColor(red: 1, green: 1, blue: 1, alpha: 1)
    )
    static let paper = adaptive(
        dark: UIColor(red: 0.93, green: 0.89, blue: 0.82, alpha: 1),
        light: UIColor(red: 0.16, green: 0.13, blue: 0.11, alpha: 1)
    )
    static let muted = adaptive(
        dark: UIColor(red: 0.62, green: 0.56, blue: 0.48, alpha: 1),
        light: UIColor(red: 0.42, green: 0.38, blue: 0.34, alpha: 1)
    )
    static let accent = Color(red: 0.86, green: 0.46, blue: 0.34) // 主色两种外观共用
    static let ons = adaptive(
        dark: UIColor(red: 0.86, green: 0.62, blue: 0.28, alpha: 1),
        light: UIColor(red: 0.62, green: 0.42, blue: 0.12, alpha: 1)
    )
    static let krkr = adaptive(
        dark: UIColor(red: 0.58, green: 0.50, blue: 0.78, alpha: 1),
        light: UIColor(red: 0.36, green: 0.30, blue: 0.62, alpha: 1)
    )
    static let line = adaptive(
        dark: UIColor.white.withAlphaComponent(0.08),
        light: UIColor.black.withAlphaComponent(0.08)
    )
    static let stagePaper = Color(red: 0.93, green: 0.89, blue: 0.82) // 播放器永远是深底，文字固定浅色
}

enum Typeface { // 字体入口。界面要宋体时走这里，缺字重时仍由系统回退
    static func display(_ size: CGFloat) -> Font { .custom("Songti SC", size: size) } // 标题字号：绘匣、空书架大字、说话人名
    static func body(_ size: CGFloat) -> Font { .custom("Songti SC", size: size) } // 正文字号：台词和选项按钮
}

extension EngineKind { // 给数据层的引擎枚举补界面颜色。EkiCore 本身不依赖 SwiftUI
    var tint: Color { // 封面角标和详情页引擎名用的颜色，随 engine 变化
        switch self {
        case .ons: return Ink.ons // ONScripter 用琥珀，和侧栏「ONScripter」是同一类游戏
        case .krkr: return Ink.krkr // Kirikiri 用紫
        case .unknown: return Ink.muted // 认不出引擎时用次要色，避免假装已经识别
        }
    }
}
