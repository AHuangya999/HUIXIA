// 引擎日志查看页（3.x）：黑屏时把这里的文字发出来，就能定位是没加载游戏还是渲染失败。
import SwiftUI
import UIKit

struct EngineLogView: View {
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "（还没有引擎日志）" : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .navigationTitle("引擎日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(copied ? "已复制" : "复制") {
                    UIPasteboard.general.string = text
                    copied = true
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("刷新") { text = EngineLaunch.tailLog() }
            }
        }
        .onAppear { text = EngineLaunch.tailLog() }
        .background(Ink.background)
    }
}
