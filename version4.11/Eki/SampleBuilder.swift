// 空书架上的「放入示例」用这个文件生成一部可以马上播放的迷你 ONScripter 游戏。
// write 在临时文件夹里写出脚本 0.txt、两张占位图和一声 440Hz 的 wav，再由 AppModel 走正常导入。
// 脚本是 ONS 语法：黑场、一句店主台词、两个选项；留下会换背景并播声音，出去则直接结束。
import Foundation
import UIKit

enum SampleBuilder { // 没有实例状态。调用方只给一个目标文件夹
    static func write(to folder: URL) throws { // 把示例游戏的全部文件写进 folder。失败抛出，由 addSample 转成界面上的错误
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) // 临时目录可能还不存在，先建好再写文件
        let script = """
        caption "夜灯"
        bg black,1
        【店主】灯还没灭。你要留下，还是推门出去？@
        select "留下",*stay,"出去",*leave
        *stay
        bg room,1
        ld c,"host.png",1
        店主把灯芯拨亮了一点。\\
        「那就坐一会儿。」@
        play "tone.wav"
        窗外的雨还在下。/
        end
        *leave
        你推开门。夜色比屋里更安静。/
        end
        """ // ONS 示例脚本。caption 是标题；@ 等点击，/ 换页；*stay 和 *leave 是选项要跳去的标签
        try script.write(to: folder.appendingPathComponent("0.txt"), atomically: true, encoding: .utf8) // ONS 默认从 0.txt 读。原子写入，避免写到一半被导入读到残稿
        try render(named: "room", colors: [UIColor(red: 0.16, green: 0.18, blue: 0.28, alpha: 1), UIColor(red: 0.42, green: 0.28, blue: 0.18, alpha: 1)], symbol: "窗") // 蓝到暖棕的「窗」，对应脚本里的 bg room
            .write(to: folder.appendingPathComponent("room.png")) // 文件名必须是 room.png，引擎按脚本里的 room 来找
        try render(named: "host", colors: [UIColor(red: 0.28, green: 0.20, blue: 0.16, alpha: 1), UIColor(red: 0.72, green: 0.55, blue: 0.42, alpha: 1)], symbol: "人") // 店主立绘。脚本 ld c 会把它放在画面中间
            .write(to: folder.appendingPathComponent("host.png")) // 和脚本里的 host.png 同名
        try tone().write(to: folder.appendingPathComponent("tone.wav")) // play "tone.wav" 要的那一声，1 秒 440Hz
    }

    private static func render(named _: String, colors: [UIColor], symbol: String) -> Data { // 画一张 720×1080 的渐变图，中间写一个字。名字参数目前不用，文件名由调用处决定
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 1080)) // 竖版，接近封面 2:3。播放器会按舞台再缩放
        let image = renderer.image { context in
            let colorspace = CGColorSpaceCreateDeviceRGB() // 设备 RGB，和下面 UIColor 的红绿蓝分量一致
            let cgColors = colors.map(\.cgColor) as CFArray // 渐变接口要 CFArray。两个颜色从调用处传入
            let gradient = CGGradient(colorsSpace: colorspace, colors: cgColors, locations: [0, 1])! // 0 和 1：从起点色线性过渡到终点色
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 720, y: 1080), options: []) // 从左上画到右下，铺满整张图
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center // 字在 720 宽的矩形里水平居中
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont(name: "Songti SC", size: 180) ?? UIFont.systemFont(ofSize: 180), // 没有宋体就退回系统字体，示例仍能生成
                .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                .paragraphStyle: paragraph
            ]
            let text = symbol as NSString // draw(in:) 是 NSString 的方法，所以转一下
            text.draw(in: CGRect(x: 0, y: 430, width: 720, height: 220), withAttributes: attributes) // 垂直放在画面中部，上下留出渐变
        }
        return image.pngData() ?? Data() // 编码失败就返回空数据。调用方仍会写出文件，导入不会因为这里崩溃
    }

    private static func tone() -> Data { // 手写一段 1 秒、单声道、16 位、22050Hz 的 WAV，不依赖工程里的音频资源
        let sampleRate = 22_050 // 采样率。后面 WAV 头里的几个字段都用这个数
        let count = sampleRate // 正好 1 秒的采样点数
        var samples = [Int16](repeating: 0, count: count) // 16 位有符号采样。先填 0，再逐点写波形
        for index in 0..<count {
            let t = Double(index) / Double(sampleRate) // 当前采样在第几秒，0 到 1
            let envelope = min(1, t * 12) * min(1, (1 - t) * 4) // 开头约 1/12 秒淡入，结尾 1/4 秒淡出，避免爆音
            let wave = sin(2 * Double.pi * 440 * t) * 0.22 * envelope // 440Hz 正弦，音量 0.22，再乘包络
            samples[index] = Int16(max(-1, min(1, wave)) * 32767) // 夹到 -1...1，再换成 16 位整数的满幅
        }
        var data = Data() // 按 WAV 布局往这个缓冲区追加字节，播放器读的就是它
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF" 文件标记
        let chunk = UInt32(36 + count * 2) // 从头之后到文件尾的字节数：36 字节格式头加采样数据
        data.append(contentsOf: withUnsafeBytes(of: chunk.littleEndian) { Array($0) }) // RIFF 块大小，小端序
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20]) // "WAVE" 加上 "fmt "，后面是格式块
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) }) // fmt 块长度 16，表示标准 PCM 头
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) }) // 音频格式 1 = 未压缩 PCM
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) }) // 声道数 1，单声道
        data.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) }) // 采样率 22050
        data.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate * 2).littleEndian) { Array($0) }) // 每秒字节数：采样率 × 每采样 2 字节
        data.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian) { Array($0) }) // 块对齐：一帧 2 字节
        data.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { Array($0) }) // 位深 16
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data" 块标记，后面才是采样
        data.append(contentsOf: withUnsafeBytes(of: UInt32(count * 2).littleEndian) { Array($0) }) // 采样数据的字节数
        samples.withUnsafeBytes { data.append(contentsOf: $0) } // 把 Int16 数组按内存字节追加。小端平台上就是 WAV 要的字节序
        return data // 返回完整 WAV。write 会把它存成 tone.wav
    }
}
