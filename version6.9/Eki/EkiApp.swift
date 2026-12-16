// 绘匣的 App 入口。系统启动时只经过这里。
// 它创建唯一的书架模型，把模型交给书架界面，并锁成深色主题。
// 导入、计时、播放都不在这个文件里，分别在 AppModel、LibraryView、PlayerView。
import SwiftUI
import EkiCore

@main // 标记启动类型：进程起来后先构造 EkiApp
struct EkiApp: App { // 应用根。body 返回的场景就是 iPad 上的那一个窗口
    @StateObject private var model = AppModel() // 全书架共用这一份数据；界面重建时 StateObject 不会重新 init

    var body: some Scene { // 描述窗口里放什么。模型或颜色一变，SwiftUI 会重绘这块
        WindowGroup { // 主窗口组。iPad 上通常就是这一扇全屏窗口
            LibraryView() // 根界面是书架，不是播放器；播放器由书架在 playing 非空时盖上来
                .environmentObject(model) // 注入环境，子界面用 @EnvironmentObject 取到同一份 AppModel
                .preferredColorScheme(model.darkMode ? .dark : .light) // 跟随设置页的开关，全 App 一起换
                .tint(Ink.accent) // 系统按钮、开关、进度条用暖色，而不是默认蓝
        }
    }
}
