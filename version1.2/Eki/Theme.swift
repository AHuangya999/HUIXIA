// 绘匣的视觉常量。书架、详情页、播放器都从这里取颜色和字体。
// Ink 是调色板，Typeface 把「宋体 SC」收成两个入口，避免各处各写一套色值和字体名。
// EngineKind.tint 把引擎种类映射成封面角标颜色；改这里只改外观，不改导入或播放。
import SwiftUI
import EkiCore

enum Ink { // 命名色板。界面只引用这些名字，不直接写 RGB
    static let background = Color(red: 0.07, green: 0.06, blue: 0.05) // 主背景：近黑暖色，书架和详情页铺底
    static let sidebar = Color(red: 0.11, green: 0.09, blue: 0.08) // 分栏左侧导航的底，比主背景略亮，两边能分开
    static let card = Color(red: 0.14, green: 0.12, blue: 0.10) // 导入进度卡、无封面占位用的卡片色
    static let paper = Color(red: 0.93, green: 0.89, blue: 0.82) // 正文纸色。标题和台词用它，不直接用纯白
    static let muted = Color(red: 0.62, green: 0.56, blue: 0.48) // 次要说明：副标题、时长、空状态解释
    static let accent = Color(red: 0.86, green: 0.46, blue: 0.34) // 强调色：系统 tint、说话人名牌、进度条
    static let ons = Color(red: 0.86, green: 0.62, blue: 0.28) // ONScripter 角标的琥珀色
    static let krkr = Color(red: 0.58, green: 0.50, blue: 0.78) // Kirikiri 角标的紫色
    static let line = Color.white.opacity(0.08) // 极淡描边，给导入卡片一圈边，避免和背景糊在一起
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
