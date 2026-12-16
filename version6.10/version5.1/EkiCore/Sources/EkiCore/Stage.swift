// 两个脚本引擎共用的画面快照：背景、立绘、台词、选项、音乐，以及现在在等点击、选项还是计时。
// 界面只读 StageSnapshot 来画；点屏幕走 advance，点选项走 choose，计时到了走 resumeTimer。
// 书签记下语句下标和这一帧的台词、立绘、背景、曲名，读档时引擎按它把画面还原。
import Foundation

public struct StageColor: Codable, Equatable, Sendable {
    // 背景纯色，红绿蓝都是 0 到 1；bg black 会用到它
    public var red: Double
    public var green: Double
    public var blue: Double

    public static let black = StageColor(red: 0, green: 0, blue: 0) // 找不到图或开场时铺满的黑底
    public static let white = StageColor(red: 1, green: 1, blue: 1) // bg white 时铺满的白底
}

public enum SpriteAnchor: String, Codable, Equatable, Sendable {
    // 立绘贴在画面的哪一侧；左中右不看 x、y
    case left // 出现在画面左侧
    case center // 出现在画面正中
    case right // 出现在画面右侧
    case absolute // 用 x、y 比例自己定位置，lsp 和 [image] 走这里
}

public struct StageSprite: Codable, Equatable, Identifiable, Sendable { // 画面上的一张立绘或贴图
    public var id: Int // 同号再贴就是换图；负数是 ONS 左中右立绘
    public var imageName: String // 脚本里写的文件名
    public var path: String? // 找到的真实路径；空则这张图不画出来
    public var anchor: SpriteAnchor // 左中右，或按坐标贴
    public var x: Double // 0 靠左，1 靠右；只有 absolute 会用它定位
    public var y: Double // 0 靠上，1 靠下；只有 absolute 会用它定位
    public var hidden: Bool // true 时这张图还在名单里，但画面上不画
}

public struct StageChoice: Codable, Equatable, Identifiable, Sendable { // 文本框附近的一个选项按钮
    public var id: Int // 玩家点的就是这个号，引擎用它找回 target
    public var title: String // 按钮上的字，例如 留下、离开
    public var target: String // 点下去要跳的 *标签
    public var call: Bool // true 则跳走前记住返回点，相当于 gosub
}

public struct LogLine: Codable, Equatable, Identifiable, Sendable { // 回顾里的一句已经停住过的台词
    public var id: Int // 界面用它区分每一行
    public var speaker: String? // 没有名字就是旁白
    public var text: String // 停住时文本框里的字
}

public enum WaitKind: Codable, Equatable, Sendable { // 引擎把画面停在哪一种等待
    case click // 等玩家点屏幕，advance 才会继续
    case choice // 等玩家点选项，点屏幕无效
    case time(milliseconds: Int) // 画面冻住这么多毫秒，到点再继续
    case ended // 剧本跑完，文本框角上显示完，再点也不会有新台词
    case blocked // 出错或死循环，画面盖着原因，点屏幕也不会继续
}

public struct StageSnapshot: Codable, Equatable, Sendable { // 界面当前要画的一整帧
    public var backgroundPath: String? // 铺满背景的图片路径；空就只剩底色
    public var backgroundName: String? // 脚本里写的背景文件名，书签靠它找回图
    public var backgroundColor: StageColor? // 没图时铺这层颜色，有图时被图盖住
    public var sprites: [StageSprite] // 叠在背景上的立绘，按数组顺序画
    public var speaker: String? // 文本框上方的名字；空就是旁白
    public var text: String // 文本框里已经显示的字，含换行
    public var choices: [StageChoice] // 非空时画面上有选项按钮
    public var waiting: WaitKind // 现在等点击、等选项、等计时，还是已经结束
    public var log: [LogLine] // 回顾，最多约 200 句，不直接铺在主画面上
    public var title: String // 顶栏标题，不是文本框里的台词
    public var musicPath: String? // 正在循环的背景音乐路径；空就停乐
    public var musicName: String? // 脚本里的曲名，书签靠它找回文件
    public var effectPath: String? // 要播一次的音效；界面播完会清掉
    public var warnings: [String] // 找不到的图、音频、标签，进提示，不挡画面
    public var blockedReason: String? // 非空时画面停在这句说明，剧本不跑

    public static func blocked(_ reason: String) -> StageSnapshot {
        // 做出一帧黑屏：没有立绘、台词和音乐，点屏幕也不会继续
        StageSnapshot(
            backgroundPath: nil,
            backgroundName: nil,
            backgroundColor: .black,
            sprites: [],
            speaker: nil,
            text: "",
            choices: [],
            waiting: .blocked, // 界面只显示原因，不把这帧当成可点击的台词
            log: [],
            title: "",
            musicPath: nil,
            musicName: nil,
            effectPath: nil,
            warnings: [],
            blockedReason: reason // 盖在画面上的说明，例如找不到明文脚本
        )
    }
}

public protocol ScenarioEngine: AnyObject { // ONS 和 KAG 都按这组操作把 snapshot 往前推
    var snapshot: StageSnapshot { get } // 界面只读这一帧来画
    func start(bookmark: Data?) // 从书签恢复这一帧，或从脚本开头跑到第一次停住
    func advance() // 玩家点了屏幕
    func choose(_ id: Int) // 玩家点了这个选项
    func resumeTimer() // 计时到了
    func makeBookmark() -> Data? // 把这一帧收成书签；不能存就返回空
    func consumeEffect() // 音效已经播过，清掉路径
}

enum ScriptSyntax { // 两个引擎共用的切分：逗号参数、标签属性、台词里的名字
    static func splitArgs(_ text: String) -> [String] {
        // 按逗号切开指令参数；引号里的逗号留给按钮文字
        var args: [String] = []
        var current = ""
        var quote: Character?
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" { // 进入引号，里面的逗号不再切段
                quote = character
                current.append(character)
            } else if character == "," {
                args.append(current.trimmingCharacters(in: .whitespaces))
                // 一个参数切完；select 里这是按钮字或 *标签
                current = ""
            } else {
                current.append(character)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty || !args.isEmpty { args.append(tail) }
        // 最后一截也算参数，否则成对的选项会丢掉尾巴
        return args
    }

    static func attributes(_ text: String) -> [String: String] {
        // 把 storage=bg.jpg layer=0 收成字典；没等号的词放进 _0
        var result: [String: String] = [:]
        var index = 0
        let scalars = Array(text)
        func skipSpace() { // 属性名和等号前后的空白跳过，不当成值
            while index < scalars.count, scalars[index].isWhitespace { index += 1 }
        }
        var position = 0
        while index < scalars.count {
            skipSpace()
            if index >= scalars.count { break }
            var key = ""
            while index < scalars.count, scalars[index] != "=" && !scalars[index].isWhitespace {
                // 读到等号或空白为止，这是 storage、layer 这种名字
                key.append(scalars[index])
                index += 1
            }
            skipSpace()
            var value = ""
            if index < scalars.count, scalars[index] == "=" {
                index += 1
                skipSpace()
                if index < scalars.count, scalars[index] == "\"" || scalars[index] == "'" {
                    // 引号里的字才是值，引号本身不留下
                    let quote = scalars[index]
                    index += 1
                    while index < scalars.count, scalars[index] != quote {
                        value.append(scalars[index])
                        index += 1
                    }
                    if index < scalars.count { index += 1 }
                } else {
                    while index < scalars.count, !scalars[index].isWhitespace {
                        // 没有引号就读到空白，例如 layer=0 的 0
                        value.append(scalars[index])
                        index += 1
                    }
                }
            }
            if !key.isEmpty {
                result[key.lowercased()] = value // 指令用名字取值，如 storage、target
                result["_\(position)"] = value.isEmpty ? key : value
                // 没写名字时用第几个参数，[wait 1000] 能从 _0 拿到 1000
                position += 1
            }
        }
        return result
    }

    static func color(_ token: String) -> StageColor? {
        // black、white 或 #RRGGBB 变成铺满背景的纯色；认不出就当文件名
        let raw = token.trimmingQuotes().lowercased()
        switch raw {
        case "black": return .black // 背景变成全黑
        case "white": return .white // 背景变成全白
        case "red": return StageColor(red: 0.65, green: 0.12, blue: 0.12)
        case "blue": return StageColor(red: 0.12, green: 0.22, blue: 0.48)
        case "green": return StageColor(red: 0.12, green: 0.38, blue: 0.22)
        default: break
        }
        var hex = raw
        if hex.hasPrefix("#") { hex.removeFirst() } // 去掉 #，剩下六位才是颜色
        if hex.hasPrefix("0x") { hex.removeFirst(2) } // 去掉 0x，同样按六位红绿蓝解析
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        // 不是六位十六进制就不是颜色，调用方再去找图
        return StageColor(
            red: Double((value >> 16) & 0xFF) / 255, // 前两位是红
            green: Double((value >> 8) & 0xFF) / 255, // 中间两位是绿
            blue: Double(value & 0xFF) / 255 // 后两位是蓝
        )
    }

    static func dialogue(from text: String) -> (speaker: String?, body: String) {
        // 从一截台词里拆名字；拆不出就整段当旁白写进文本框
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("【"), let end = trimmed.firstIndex(of: "】") {
            // 【店主】灯还没灭。这种：括号里是名字
            let name = trimmed[trimmed.index(after: trimmed.startIndex)..<end]
            let body = trimmed[trimmed.index(after: end)...].trimmingCharacters(in: .whitespaces)
            return (String(name), body) // 文本框上方显示这个名字，框里只留括号后的字
        }
        if let open = trimmed.firstIndex(of: "「"), open != trimmed.startIndex {
            // 名字「台词」：左引号不在行首，前面才可能是说话人
            let name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            if name.count <= 16, !name.contains("。"), !name.contains("，") {
                // 名字不超过 16 字，且不像一句话，才从正文里分开
                var body = trimmed[trimmed.index(after: open)...]
                if body.hasSuffix("」") { body = body.dropLast() } // 结尾的右引号不显示在文本框里
                return (name, String(body)) // 名字放到说话人，框里只留引号中的字
            }
        }
        return (nil, trimmed) // 没有名字，整段写进文本框当旁白
    }
}

struct EngineBookmark: Codable { // 一条书签：语句下标加上这一帧的台词、立绘、背景和曲名
    var kind: String // ons 或 kag，两种书签不能混用
    var script: String // 当时在跑的脚本文件
    var line: Int // 下一条语句的下标，读档从这里继续
    var stack: [Int] // ONS 的 gosub 返回点；KAG 读档时不用这份
    var ints: [String: Int] // ONS 的 % 变量
    var strs: [String: String] // ONS 的 $ 变量
    var text: String // 存档时文本框里的字
    var speaker: String? // 存档时的说话人
    var backgroundName: String? // 读档时按这个名字重新找背景图
    var backgroundColor: StageColor? // 存档时的底色
    var sprites: [StageSprite] // 立绘的位置和显隐
    var musicName: String? // 读档时按这个名字重新放背景音乐
}

enum EngineIO { // 书签进出 JSON；kind 不对就当无效存档，画面不恢复
    static func encode(_ bookmark: EngineBookmark) -> Data? {
        // 把这一帧收成数据；编码失败就存不成，游戏画面保持原样
        try? JSONEncoder().encode(bookmark) // 失败时返回空，调用方就不会写成存档
    }

    static func decode(_ data: Data, kind: String) -> EngineBookmark? {
        // 解出来而且 kind 一致才算这份引擎的书签，否则从脚本开头跑
        guard let bookmark = try? JSONDecoder().decode(EngineBookmark.self, from: data), bookmark.kind == kind else { return nil }
        // kind 对得上，把书签交回去，读档用它还原画面
        return bookmark
    }
}
