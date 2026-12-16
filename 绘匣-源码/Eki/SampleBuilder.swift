import Foundation
import UIKit

enum SampleBuilder {
    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        """
        try script.write(to: folder.appendingPathComponent("0.txt"), atomically: true, encoding: .utf8)
        try render(named: "room", colors: [UIColor(red: 0.16, green: 0.18, blue: 0.28, alpha: 1), UIColor(red: 0.42, green: 0.28, blue: 0.18, alpha: 1)], symbol: "窗")
            .write(to: folder.appendingPathComponent("room.png"))
        try render(named: "host", colors: [UIColor(red: 0.28, green: 0.20, blue: 0.16, alpha: 1), UIColor(red: 0.72, green: 0.55, blue: 0.42, alpha: 1)], symbol: "人")
            .write(to: folder.appendingPathComponent("host.png"))
        try tone().write(to: folder.appendingPathComponent("tone.wav"))
    }

    private static func render(named _: String, colors: [UIColor], symbol: String) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 1080))
        let image = renderer.image { context in
            let colorspace = CGColorSpaceCreateDeviceRGB()
            let cgColors = colors.map(\.cgColor) as CFArray
            let gradient = CGGradient(colorsSpace: colorspace, colors: cgColors, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 720, y: 1080), options: [])
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont(name: "Songti SC", size: 180) ?? UIFont.systemFont(ofSize: 180),
                .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                .paragraphStyle: paragraph
            ]
            let text = symbol as NSString
            text.draw(in: CGRect(x: 0, y: 430, width: 720, height: 220), withAttributes: attributes)
        }
        return image.pngData() ?? Data()
    }

    private static func tone() -> Data {
        let sampleRate = 22_050
        let count = sampleRate
        var samples = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            let t = Double(index) / Double(sampleRate)
            let envelope = min(1, t * 12) * min(1, (1 - t) * 4)
            let wave = sin(2 * Double.pi * 440 * t) * 0.22 * envelope
            samples[index] = Int16(max(-1, min(1, wave)) * 32767)
        }
        var data = Data()
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        let chunk = UInt32(36 + count * 2)
        data.append(contentsOf: withUnsafeBytes(of: chunk.littleEndian) { Array($0) })
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20])
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate * 2).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { Array($0) })
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        data.append(contentsOf: withUnsafeBytes(of: UInt32(count * 2).littleEndian) { Array($0) })
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
