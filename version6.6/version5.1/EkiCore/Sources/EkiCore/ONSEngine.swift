// 明文 ONScripter 引擎：把 0.txt 切成语句，按 pc 往下跑，停在点击、选项或计时上。
// 实例：【店主】灯还没灭。@ 会停住等点击；select "留下",*stay 弹出按钮，点了就跳到 *stay。
// goto / gosub 改 pc 跳 *标签；@ 点后不换行，\ 点后换行，/ 点后清文本框。画面只看 snapshot。
import Foundation

final class ONSEngine: ScenarioEngine { // 明文 ONS 解释器：切语句、等点击，goto 改 pc 跳到 *标签
    private let index: AssetIndex // 按文件名在游戏包里找图和音频
    private let scriptName: String? // 要跑的脚本名，通常是 0.txt
    private var statements: [Stmt] = [] // 切好的语句队列，pc 是下一条的下标
    private var labels: [String: Int] = [:] // *标签名的小写，对应它在 statements 里的下标
    private var pc = 0 // 下一条要执行的语句下标
    private var stack: [Int] = [] // gosub 还没 return 的返回点
    private var ints: [String: Int] = [:] // % 整数变量，键多半是 %0 这种
    private var strs: [String: String] = [:] // $ 字符串变量
    private var numAlias: [String: Int] = [:] // numalias 的名字对应的变量号
    private var strAlias: [String: String] = [:] // stralias 的名字对应的固定字符串
    private var skipCount = 0 // skip 还要跳过、不执行的语句条数
    private var pendingNewline = false // 玩家下一次点击时，台词末尾补换行
    private var pendingClear = false // 玩家下一次点击时，清空文本框和名字
    private var logID = 0 // 回顾句子的编号
    private var warned: Set<String> = [] // 同一种缺图或未知指令只提示一次
    private var choiceID = 0 // 选项按钮编号，点下去靠它找回标签
    private(set) var snapshot: StageSnapshot // 界面正在画的一帧：背景、立绘、台词、选项、音乐

    init(index: AssetIndex, script: String?) { // 读入脚本并切句；找不到明文就停在黑屏说明
        self.index = index
        self.scriptName = script
        if let script, let text = index.readText(script) {
            // 读到明文才切句，二进制 nscript.dat 进不来
            let parsed = Parser.parse(text) // 整份 0.txt 变成语句数组和 *标签 表
            statements = parsed.statements
            labels = parsed.labels // goto *start 时从这张表查下标
            snapshot = StageSnapshot.blocked("") // 先借一帧黑屏的空壳，下面改成可点击的开场
            snapshot.waiting = .click // 开场标成等点击；真正往下跑要等 start
            snapshot.blockedReason = nil // 拿掉阻挡说明，否则点屏幕也不会开始
            snapshot.backgroundColor = .black // 第一帧是黑底，还没有背景图
            snapshot.title = script // 顶栏标题先用脚本文件名
        } else {
            snapshot = .blocked("没有找到可执行的明文 ONS 脚本。二进制 nscript.dat 和加密封包需要原版引擎才能运行。")
            // 画面停在这句说明上，点屏幕也不会往下走
        }
    }

    func start(bookmark: Data?) { // 从书签恢复这一帧，或从第 0 条语句开始跑
        guard scriptName != nil else { return } // 没有脚本名就保持说明画面
        if let bookmark, let saved = EngineIO.decode(bookmark, kind: "ons") {
            // 书签对得上 ons，才按存档把台词、立绘、变量和音乐还原
            pc = min(max(0, saved.line), statements.count)
            // 回到存档时的语句下标，不超出已切好的语句
            stack = saved.stack // 还原还没 return 的 gosub
            ints = saved.ints // 还原 % 变量，后面的 if 用存档时的数
            strs = saved.strs // 还原 $ 变量，台词里的 $名 会换成存档的字
            snapshot.text = saved.text // 文本框还原存档时的台词
            snapshot.speaker = saved.speaker // 说话人名字也回到存档那一个
            applyImage(saved.backgroundName, asBackground: true) // 背景图回到存档那张，铺满画面
            snapshot.sprites = saved.sprites // 立绘的位置和显隐一起还原
            if let music = saved.musicName { playMusic(music) }
            // 背景音乐按存档曲名重新找文件并循环播放
            snapshot.waiting = .click // 读档后停在点击，不自动往下演
            snapshot.blockedReason = nil // 拿掉错误说明，这一帧可以点
            return
        }
        pc = 0 // 没有书签就从脚本第一条开始
        pump() // 一直跑到第一次要等点击、选项或计时
    }

    func advance() { // 玩家点了屏幕：先结算换行或清屏，再继续跑
        guard snapshot.waiting == .click else { return } // 正在等选项或计时的时候，点屏幕无效
        if pendingClear {
            snapshot.text = "" // / 之后的这次点击：文本框清空
            snapshot.speaker = nil // 名字也去掉，文本框上方不再显示说话人
        } else if pendingNewline, !snapshot.text.isEmpty, !snapshot.text.hasSuffix("\n") {
            snapshot.text += "\n" // \ 之后的这次点击：台词末尾补一行，旧字还留着
        }
        pendingClear = false // 这次点击的清屏要求用掉
        pendingNewline = false // 这次点击的换行要求用掉
        snapshot.choices = [] // 点下去之后选项按钮消失
        pump() // 从下一条继续，直到再次停住
    }

    func choose(_ id: Int) { // 点了某个选项：清掉台词，跳到该选项的 *标签
        guard let choice = snapshot.choices.first(where: { $0.id == id }) else { return }
        // 点到不存在的按钮就不动画面
        snapshot.choices = [] // 选项按钮从画面上拿掉
        snapshot.text = "" // 文本框清空，准备显示跳转后的新台词
        snapshot.speaker = nil // 名字也清掉
        if choice.call { stack.append(pc) } // selgosub 的选项：跳走前记住回来的语句
        jump(to: choice.target) // 把 pc 改到选项指向的 *标签
        pump() // 从标签后继续跑，直到再次停住
    }

    func resumeTimer() { // 计时到了，从 wait 或 delay 停住的地方继续
        guard case .time = snapshot.waiting else { return } // 不是计时等待就忽略，避免提前把台词往前推
        pump()
    }

    func makeBookmark() -> Data? { // 把当前语句下标、变量和这一帧画面收成书签
        guard scriptName != nil, snapshot.blockedReason == nil else { return nil } // 没有脚本或已报错就不存
        return EngineIO.encode(EngineBookmark(
            kind: "ons",
            script: scriptName ?? "",
            line: pc, // 书签记下一条语句的下标，读档从这里继续
            stack: stack, // 还没 return 的 gosub 返回点
            ints: ints, // 当时的 % 变量
            strs: strs, // 当时的 $ 变量
            text: snapshot.text, // 文本框里的字
            speaker: snapshot.speaker, // 说话人
            backgroundName: snapshot.backgroundName, // 背景文件名，读档时重新找图
            backgroundColor: snapshot.backgroundColor,
            sprites: snapshot.sprites, // 立绘位置和显隐
            musicName: snapshot.musicName // 背景音乐曲名，读档时重新播放
        ))
    }

    func consumeEffect() { snapshot.effectPath = nil } // 界面播完音效后清掉路径，避免同一声反复响

    private func pump() { // 连续执行语句，直到要等点击、选项、计时，或脚本结束
        var steps = 0
        while steps < 200_000 { // 超过这个次数当成死循环，画面不再往下演
            steps += 1
            if pc >= statements.count {
                snapshot.waiting = .ended // 语句跑完：文本框停住，再点也不会有新台词
                return
            }
            if skipCount > 0 { // skip 还没数完：这条不执行，背景和台词保持原样
                skipCount -= 1
                pc += 1
                continue
            }
            let statement = statements[pc]
            pc += 1 // 先移到下一条，gosub 记住的才是返回点，不是指令自己
            if execute(statement) == .yield { return } // 这条要求把画面交给玩家，pump 停在这一帧
        }
        snapshot.blockedReason = "脚本可能陷入死循环，已停止。" // 画面停在这句提示上，不再往下演
        snapshot.waiting = .blocked // 点屏幕也不会继续
    }

    private func execute(_ statement: Stmt) -> Flow {
        // 执行一条已切好的语句：台词写入文本框，等待标记才停住
        switch statement {
        case .label:
            return .continue // *标签本身不改画面，只是跳转落点
        case .text(let raw):
            appendText(raw) // 把这截字写进文本框，先不等点击
            return .continue
        case .wait(let kind):
            recordLog() // 停住前把当前台词收进回顾，框里的字还在
            switch kind {
            case .at: // @：这次点击之后不换行、也不清屏
                pendingNewline = false
                pendingClear = false
            case .backslash:
                pendingNewline = true // \：这次点击之后在台词末尾补换行
                pendingClear = false
            case .slash:
                pendingClear = true // /：这次点击之后清空文本框
                pendingNewline = false
            }
            snapshot.waiting = .click // 台词留在画面上，等玩家点屏幕
            return .yield // 停住；换行或清屏要等下一次点击才发生
        case .command(let name, let args):
            return command(name, args)
        }
    }

    private func command(_ name: String, _ args: String) -> Flow {
        // 执行一条 ONS 指令，改画面、改变量，或改 pc
        let key = name.lowercased()
        switch key {
        case "caption":
            let title = expand(ScriptSyntax.splitArgs(args).first ?? args).trimmingQuotes()
            // 展开变量后的窗口标题，不进文本框
            if !title.isEmpty { snapshot.title = title } // 顶栏标题换成这几个字，游戏画面本身不变
        case "bg":
            let parts = ScriptSyntax.splitArgs(args)
            // 第一个参数是颜色或文件名，后面的过渡号这里不用
            let token = expand(parts.first ?? "")
            if let color = ScriptSyntax.color(token), !token.contains(".") {
                // 没有点号才当纯色，避免把 bg.jpg 认成颜色
                snapshot.backgroundColor = color // 背景铺上这层纯色
                snapshot.backgroundName = nil // 不再记背景文件名，书签也不会存一张图
                snapshot.backgroundPath = nil // 清掉上一张背景图，画面只剩纯色
            } else if !token.isEmpty {
                applyImage(token, asBackground: true) // 背景换成这张图，铺满画面
            }
        case "ld":
            let parts = ScriptSyntax.splitArgs(args)
            guard parts.count >= 2 else { break } // 位置或文件名缺了就不动立绘
            let place = parts[0].trimmingQuotes().lowercased() // l / c / r 决定立绘出现在左、中、右
            let file = expand(parts[1]) // 立绘文件名，可以是 $ 变量
            let anchor = anchorFor(place)
            let id = anchor == .left ? -1 : (anchor == .right ? -3 : -2)
            upsertSprite(id: id, name: file, anchor: anchor, x: anchor == .left ? 0.08 : (anchor == .right ? 0.92 : 0.5), y: 1)
            // 这一侧的立绘换成这张图；同侧再写就是换图
        case "cl":
            let which = (ScriptSyntax.splitArgs(args).first ?? "a").trimmingQuotes().lowercased()
            // 没写就当 a，清掉全部左中右立绘
            if which == "a" || which == "all" { // a 或 all 全清；l / c / r 只拿掉一侧
                snapshot.sprites.removeAll { $0.id < 0 } // 左中右立绘全部从画面拿掉，lsp 放的图还在
            } else {
                let id = which == "l" || which == "left" ? -1 : (which == "r" || which == "right" ? -3 : -2)
                snapshot.sprites.removeAll { $0.id == id } // 只拿掉这一侧的立绘，另一侧还在
            }
        case "lsp":
            let parts = ScriptSyntax.splitArgs(args)
            guard parts.count >= 2, let id = intValue(parts[0]) else { break }
            // 编号或文件名不齐就不动
            let file = expand(parts[1])
            let x = parts.count > 2 ? Double(intValue(parts[2]) ?? 0) / 800 : 0.5
            // 横坐标按 800 宽换成 0 到 1，越大越靠右
            let y = parts.count > 3 ? Double(intValue(parts[3]) ?? 0) / 600 : 1
            // 纵坐标按 600 高换成 0 到 1，越大越靠下
            upsertSprite(id: id, name: file, anchor: .absolute, x: x, y: y)
            // 按编号把这张图钉到该位置；同号再写就是换图
        case "csp":
            let token = ScriptSyntax.splitArgs(args).first ?? ""
            if token == "-1" || token == "all" { // -1 或 all 清掉 lsp 放上的图，ld 的立绘还在
                snapshot.sprites.removeAll { $0.id >= 0 }
            } else if let id = intValue(token) {
                snapshot.sprites.removeAll { $0.id == id } // 只拿掉这个编号的图
            }
        case "vsp":
            let parts = ScriptSyntax.splitArgs(args)
            if let id = intValue(parts.first ?? ""), parts.count > 1 {
                let show = intValue(parts[1]) != 0 // 第二个数是 0 就藏起来，非 0 再显示
                if let index = snapshot.sprites.firstIndex(where: { $0.id == id }) {
                    snapshot.sprites[index].hidden = !show // 立绘留在原位，只是不画或重新画出来
                }
            }
        case "print", "texton", "textoff", "lookbackon", "lookbackoff", "windowback", "quake", "monocro", "nega", "tal", "rmode", "textspeed", "mode_wave", "humanorder":
            // 这些只影响原版窗口特效，这里不改画面
            break
        case "bgm", "mp3", "play", "loopbgm":
            if let name = ScriptSyntax.splitArgs(args).first { playMusic(expand(name)) }
            // 背景音乐换成这一首，循环播放
        case "bgmstop", "mp3stop", "playstop", "stop", "loopbgmstop":
            snapshot.musicName = nil // 背景音乐停掉，画面保持不动
            snapshot.musicPath = nil // 清掉路径，界面不再播这首
        case "dwave", "dwaveloop", "voice":
            let parts = ScriptSyntax.splitArgs(args)
            let file = parts.count >= 2 && intValue(parts[0]) != nil ? parts[1] : parts.first
            if let file { playEffect(expand(file)) } // 叠一层一次性音效，不换正在放的背景音乐
        case "dwavestop", "stopn":
            snapshot.effectPath = nil // 停掉正在响的音效
        case "wait", "delay":
            let ms = intValue(ScriptSyntax.splitArgs(args).first ?? "") ?? 0 // 毫秒数；缺参数就当 0
            snapshot.waiting = .time(milliseconds: max(0, ms)) // 画面冻住这么多毫秒，到点再继续
            return .yield // 停住，这期间点屏幕不会推进剧情
        case "click":
            recordLog() // 把当前台词收进回顾
            snapshot.waiting = .click // 台词留在文本框里，等玩家点一下
            return .yield
        case "br":
            if !snapshot.text.hasSuffix("\n") { snapshot.text += snapshot.text.isEmpty ? "" : "\n" }
            // 框里已有字且末尾还没换行时，立刻换行，不等点击
        case "er", "textclear":
            snapshot.text = "" // 文本框立刻清空
            snapshot.speaker = nil // 名字也去掉
        case "goto", "jump":
            jump(to: expand(ScriptSyntax.splitArgs(args).first ?? args))
            // pc 改到这个 *标签，下一条从那里执行
        case "gosub":
            stack.append(pc) // 记住现在的下一条，return 时回到这里
            jump(to: expand(ScriptSyntax.splitArgs(args).first ?? args))
            // 跳到标签；回来后从 gosub 的下一句继续
        case "return":
            if let next = stack.popLast() { pc = next } // 回到最近一次 gosub 之后；栈空就留在原地
        case "skip":
            skipCount = max(0, intValue(ScriptSyntax.splitArgs(args).first ?? "") ?? 0)
            // 后面这几条不执行，画面先不变
        case "if", "notif":
            return conditional(args, negated: key == "notif") // 条件成立才执行同行后面的指令
        case "mov", "mov3", "movl":
            assign(args) // 改变量，文本框和立绘先不动
        case "add", "sub", "inc", "dec", "mul", "div":
            arithmetic(key, args) // 改 % 变量的数，画面先不变
        case "numalias":
            let parts = ScriptSyntax.splitArgs(args)
            if parts.count >= 2, let number = intValue(parts[1]) {
                numAlias[parts[0].trimmingQuotes()] = number // 之后可以用这个名字代替对应的 %号
            }
        case "stralias":
            let parts = ScriptSyntax.splitArgs(args)
            if parts.count >= 2 { strAlias[parts[0].trimmingQuotes()] = expand(parts[1]) }
            // 这个名字展开后固定是这个字符串
        case "sel", "select", "selgosub": // 弹出选项并停住；selgosub 的按钮会记返回点
            return choices(args, call: key == "selgosub")
        case "game", "reset":
            jump(to: labels["start"] == nil ? "*start" : "start")
            // 回到 *start；没有这个标签就警告，画面留在原地
        case "end":
            recordLog() // 结束前把最后一句收进回顾
            snapshot.waiting = .ended // 剧本结束，文本框停在最后一句，角上会显示完
            return .yield // 停住，再点也不会有新内容
        default:
            warnOnce(key) // 不认识的指令跳过，画面保持上一帧
        }
        return .continue // 这条指令没有要求停住，继续下一条
    }

    private func conditional(_ args: String, negated: Bool) -> Flow {
        // 解析 if / notif，比较成立才执行后面那条指令
        guard let parsed = IfParser.parse(args) else {
            warnOnce("if") // 比较式认不出就跳过，画面不变
            return .continue
        }
        var passed = compare(parsed.left, parsed.op, parsed.right) // 算出左值和右值是否满足比较符
        if negated { passed.toggle() } // notif 把成立和不成立对调
        guard passed else { return .continue } // 不成立：后面的 goto 或 ld 不跑，画面不变
        let rest = parsed.rest.trimmingCharacters(in: .whitespaces)
        let pieces = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
        guard let name = pieces.first else { return .continue }
        let tail = pieces.count > 1 ? pieces[1] : ""
        return command(name, tail) // 成立：立刻执行同行剩下的指令，可能改画面或跳转
    }

    private func choices(_ args: String, call: Bool) -> Flow {
        // select 的参数两两一对：按钮文字、跳转标签
        let parts = ScriptSyntax.splitArgs(args)
        var choices: [StageChoice] = []
        var index = 0
        while index + 1 < parts.count {
            choiceID += 1
            choices.append(StageChoice(id: choiceID, title: expand(parts[index]), target: expand(parts[index + 1]), call: call))
            // 一个按钮；点下去跳到 target，selgosub 还会记返回点
            index += 2
        }
        guard !choices.isEmpty else { return .continue } // 一对都凑不齐就不当成选项，继续往下跑
        snapshot.choices = choices // 这些按钮画出来，盖住继续点屏幕的路
        snapshot.waiting = .choice // 停住等玩家点按钮，点屏幕无效
        return .yield // 把这一帧交给玩家
    }

    private func assign(_ args: String) { // 给变量赋值，不直接改画面
        let parts = ScriptSyntax.splitArgs(args)
        guard parts.count >= 2 else { return } // 左边或右边缺了就不动变量
        let destination = parts[0].trimmingQuotes()
        if destination.hasPrefix("$") || strAlias[destination] != nil && parts[1].contains("\"") {
            // $ 开头，或别名配上带引号的值，就当字符串
            strs[destination.hasPrefix("$") ? destination : "$\(destination)"] = expand(parts[1])
            // 写入 $ 变量；台词和跳转里的 $名 会换成这个字
        } else {
            ints[intKey(destination)] = intValue(parts[1]) ?? 0
            // 写入整数变量；numalias 的名字会落到对应的 %号
        }
    }

    private func arithmetic(_ op: String, _ args: String) { // 改一个 % 变量的数，画面先不变
        let parts = ScriptSyntax.splitArgs(args)
        guard let first = parts.first else { return }
        let key = intKey(first) // 变量还不存在就从 0 算起
        var value = ints[key] ?? 0
        let other = parts.count > 1 ? (intValue(parts[1]) ?? 0) : 1
        // inc / dec 不用第二个数，其余运算用它
        switch op {
        case "add": value += other
        case "sub": value -= other
        case "inc": value += 1
        case "dec": value -= 1
        case "mul": value *= other
        case "div": if other != 0 { value /= other } // 除数是 0 就不除，变量保持原数
        default: break
        }
        ints[key] = value // 写回变量，后面的 if 会用到新值
    }

    private func compare(_ left: String, _ op: String, _ right: String) -> Bool {
        // 比较两个值；字符串只认等于和不等于
        if left.hasPrefix("$") || right.hasPrefix("\"") { // 左边是 $ 变量，或右边带引号，就按字比较
            let l = expand(left)
            let r = expand(right)
            switch op {
            case "=", "==": return l == r // 字相同，if 后面的指令会执行
            case "!=", "<>": return l != r
            default: return false
            }
        }
        let l = intValue(left) ?? 0 // 按整数比较；变量不存在就当 0
        let r = intValue(right) ?? 0
        switch op {
        case "=", "==": return l == r // 数相同才会让 if 后面的跳转或换图发生
        case "!=", "<>": return l != r
        case ">": return l > r
        case "<": return l < r
        case ">=": return l >= r
        case "<=": return l <= r
        default: return false
        }
    }

    private func jump(to raw: String) { // 把 pc 改到 *标签；找不到就留在原地并警告
        var label = expand(raw).trimmingQuotes() // 先展开变量，存在 $ 里的标签名也能跳
        if label.hasPrefix("*") { label.removeFirst() } // *start 和 start 是同一个落点
        label = label.lowercased() // 标签表的键是小写
        if let destination = labels[label] {
            pc = destination // 下一次循环从标签那条开始，标签本身不改画面
        } else {
            warnOnce("missing:\(label)") // 画面不跳，警告里写找不到这个标签
        }
    }

    private func appendText(_ raw: String) { // 把一截台词写进文本框，名字单独放到说话人
        let parsed = ScriptSyntax.dialogue(from: raw) // 【店主】灯还没灭。会拆成名字和正文
        if let speaker = parsed.speaker { snapshot.speaker = speaker } // 文本框上方的名字换成这个人
        if snapshot.text.isEmpty {
            snapshot.text = parsed.body // 空框时，这句就是整框内容
        } else if snapshot.text.hasSuffix("\n") {
            snapshot.text += parsed.body // 上一截已经换行，新字接在下一行
        } else {
            snapshot.text += parsed.body // 没换行就紧接在上一截后面，仍是同一段
        }
    }

    private func recordLog() { // 停住前把文本框里的字收进回顾，画面上的台词不动
        let text = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return } // 空台词不进回顾
        if snapshot.log.last?.text == text && snapshot.log.last?.speaker == snapshot.speaker { return }
        // 和上一句完全一样就不重复记
        logID += 1
        snapshot.log.append(LogLine(id: logID, speaker: snapshot.speaker, text: text))
        // 回顾多这一句，文本框内容不变
        if snapshot.log.count > 200 { snapshot.log.removeFirst(snapshot.log.count - 200) }
        // 回顾只留最近 200 句
    }

    private func applyImage(_ name: String?, asBackground: Bool) {
        // 按文件名找图，找到就换成铺满的背景
        guard let name, !name.isEmpty else { return } // 没有文件名就不动背景
        let url = index.resolve(name)
        if asBackground {
            snapshot.backgroundName = name // 记下脚本里的名字，书签靠它找回这张图
            snapshot.backgroundPath = url?.path // 界面用这条路径把背景铺满
            if url == nil { snapshot.backgroundColor = .black } // 找不到图就退回黑底
        }
        if url == nil { warnOnce("asset:\(name)") } // 找不到就在警告里提示，不把文件名写进台词
    }

    private func upsertSprite(id: Int, name: String, anchor: SpriteAnchor, x: Double, y: Double) {
        // 同编号换图，没有就在画面上新贴一张
        let path = index.resolve(name)?.path // 按文件名找立绘；找不到就没有图可画
        if path == nil { warnOnce("asset:\(name)") }
        let sprite = StageSprite(id: id, imageName: name, path: path, anchor: anchor, x: x, y: y, hidden: false)
        if let index = snapshot.sprites.firstIndex(where: { $0.id == id }) {
            // 这个位置的立绘换成新图
            snapshot.sprites[index] = sprite
        } else {
            snapshot.sprites.append(sprite) // 画面上多一张立绘
        }
    }

    private func playMusic(_ name: String) { // 背景音乐换成这首并循环；找不到文件就警告，画面不变
        let cleaned = name.trimmingQuotes()
        guard !cleaned.isEmpty else { return }
        snapshot.musicName = cleaned // 记下曲名，书签靠它找回
        snapshot.musicPath = index.resolve(cleaned)?.path // 界面按这条路径循环播放
        if snapshot.musicPath == nil { warnOnce("audio:\(cleaned)") }
        // 找不到音频就警告，听不到这首
    }

    private func playEffect(_ name: String) { // 指定一次性音效，不换背景音乐
        let cleaned = name.trimmingQuotes()
        snapshot.effectPath = index.resolve(cleaned)?.path // 界面看到新路径就播一次
        if snapshot.effectPath == nil { warnOnce("audio:\(cleaned)") } // 找不到就警告，不会发出声音
    }

    private func expand(_ token: String) -> String { // 把引号、$变量、%变量和别名换成现在的值
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") || trimmed.hasPrefix("'") { return trimmed.trimmingQuotes() }
        // 带引号的字原样取出，不再当变量名
        if let alias = strAlias[trimmed.trimmingQuotes()] { return alias }
        // stralias 的名字换成登记时的字符串
        if trimmed.hasPrefix("$") { return strs[trimmed] ?? "" }
        // $ 变量没有就当空字，台词里什么都不加
        if trimmed.hasPrefix("%") { return String(ints[trimmed] ?? 0) } // % 变量没有就当成字 0
        return trimmed.trimmingQuotes() // 普通文件名或标签名，去掉一层引号
    }

    private func intKey(_ token: String) -> String {
        // 把变量名收成 ints 用的键，numalias 会变成 %号
        let trimmed = token.trimmingQuotes()
        if trimmed.hasPrefix("%") { return trimmed } // 已经是 %0 这种就直接用
        if let number = numAlias[trimmed] { return "%\(number)" } // love 这类别名落到 %10 这种键
        return trimmed // 没有别名就按原样当键
    }

    private func intValue(_ token: String) -> Int? { // 从字面数字或 % 变量取出整数；都没有就返回空
        let expanded = expand(token)
        if let value = Int(expanded) { return value } // 参数本身就是数字，例如 wait 1000
        if let value = ints[intKey(token)] { return value } // 按变量名或 numalias 去整数表里取
        if expanded.hasPrefix("%"), let value = ints[expanded] { return value }
        // 展开后仍是 %号，再查一次
        return nil
    }

    private func anchorFor(_ place: String) -> SpriteAnchor { // ld 的位置字换成左、中、右
        switch place {
        case "l", "left", "0": return .left // l、left、0 都出现在画面左侧
        case "r", "right", "2": return .right // r、right、2 出现在画面右侧
        default: return .center // 其余，包括 c，出现在画面正中
        }
    }

    private func warnOnce(_ key: String) { // 同一种问题只警告一次，最多 24 条，不挡画面
        guard warned.insert(key).inserted, snapshot.warnings.count < 24 else { return }
        if key.hasPrefix("asset:") {
            snapshot.warnings.append("找不到素材 \(key.dropFirst(6))")
            // 缺图：警告出现在提示里，不写进台词
        } else if key.hasPrefix("audio:") {
            snapshot.warnings.append("找不到音频 \(key.dropFirst(6))") // 缺音频
        } else if key.hasPrefix("missing:") {
            snapshot.warnings.append("找不到标签 *\(key.dropFirst(8))")
            // 跳转落点不存在，画面留在原地
        } else {
            snapshot.warnings.append("已跳过指令 \(key)") // 不认识的指令被跳过
        }
    }

    private enum Flow { case `continue`, yield } // continue 接着跑下一条；yield 把这一帧交给玩家
    private enum WaitMark { case at, backslash, slash }
    // @ 点击后不换行，\ 点击后换行，/ 点击后清屏
    private enum Stmt { // 一条已切分的语句
        case label(String) // *标签，执行时跳过，跳转时落到这里
        case command(String, String) // 指令名和参数原文，例如 bg black
        case text(String) // 还没写进文本框的一截台词
        case wait(WaitMark) // @、\ 或 /，执行到这里画面停住等点击
    }

    private enum Parser { // 把 0.txt 按行切成语句，并记下 *标签 的下标
        static let commands: Set<String> = [ // 行首单词在这张表里才当成指令，否则整行是台词
            "caption", "setwindow", "setwindow2", "setwindow3", "locate", "puttext", "texton", "textoff",
            "bg", "ld", "cl", "lsp", "csp", "msp", "amsp", "vsp", "print", "bgm", "bgmstop", "mp3", "mp3stop",
            "play", "playstop", "stop", "dwave", "dwaveloop", "dwavestop", "loopbgm", "loopbgmstop", "wait",
            "delay", "click", "br", "er", "goto", "gosub", "return", "skip", "if", "notif", "mov", "mov3",
            "add", "sub", "inc", "dec", "mul", "div", "mod", "cmp", "sel", "select", "selgosub", "waittimer",
            "resettimer", "gettimer", "game", "end", "reset", "defsub", "saveon", "saveoff", "savegame",
            "loadgame", "lookbackon", "lookbackoff", "quake", "monocro", "nega", "tal", "rmode", "windowback",
            "btnwait", "spbtn", "textspeed", "clickstr", "numalias", "stralias", "movl", "debug", "textclear",
            "bgmfadein", "bgmfadeout", "voice", "voiceon", "voiceoff", "stopn", "fileexist", "jump", "humanorder",
            "mode_wave", "setcursor", "abssetcursor", "useescspc", "getcursorpos", "cell", "transmode"
        ]

        static func parse(_ text: String) -> (statements: [Stmt], labels: [String: Int]) {
            // 按行扫描：空行和分号注释丢掉，* 记标签，其余再切
            var statements: [Stmt] = []
            var labels: [String: Int] = [:]
            for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = String(rawLine).trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix(";") { continue }
                // 空行和 ; 注释不进语句，画面上不会出现
                if line.hasPrefix("*") { // 行首 * 是跳转标签，不是台词
                    let name = line.dropFirst().split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    labels[name.lowercased()] = statements.count
                    // 跳转时用这个下标改 pc；同名标签以后写的盖住前面的
                    statements.append(.label(name)) // 标签占一条语句，执行时直接跳过，不改画面
                    continue
                }
                parseMixed(line, into: &statements) // 一行里可能前半是指令、后半是台词
            }
            return (statements, labels)
        }

        private static func parseMixed(_ line: String, into statements: inout [Stmt]) {
            // 行首是已知指令就先切指令，遇到「或【再切台词
            var rest = line
            if let command = leadingCommand(rest) { // 例如 ld c,hero.png「你好」：先指令，再台词
                let textStart = rest.firstIndex(where: { "「【".contains($0) })
                // 对白从「或【开始，括号前都算指令参数
                let commandPart = textStart.map { String(rest[..<$0]) } ?? rest
                let pieces = commandPart.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
                statements.append(.command(command, pieces.count > 1 ? pieces[1] : ""))
                // 指令名和参数分开；没有参数就给空字符串
                if let textStart {
                    rest = String(rest[textStart...]) // 括号后面的字留给台词切分
                } else {
                    return // 这一行只有指令，没有台词，先不等点击
                }
            }
            appendText(rest, into: &statements) // 剩下的字按 @、\、/ 再切开；没有这些符号就不会停
        }

        private static func leadingCommand(_ line: String) -> String? {
            // 行首单词在指令表里才算指令，否则整行当台词
            let token = line.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
            let bare = token.split(separator: ",").first.map(String.init) ?? token
            guard commands.contains(bare) else { return nil }
            // 不在表里就当台词，foobar 1 这种会直接出现在文本框
            if line.contains("「") || line.contains("【") {
                // 同一行里有「或【时，再确认指令名确实在括号前面
                let prefix = line.split(whereSeparator: { "「【".contains($0) }).first.map(String.init) ?? ""
                guard prefix.lowercased().hasPrefix(bare) else { return nil }
            }
            return bare // 返回指令名，后面的参数交给上一层切
        }

        private static func appendText(_ text: String, into statements: inout [Stmt]) {
            // 台词里的 @、\、/ 各变成一次等待，前后的字各成一条台词
            var buffer = ""
            for character in text {
                switch character {
                case "@": // 碰到 @：前面的字先成为一条台词
                    if !buffer.isEmpty { statements.append(.text(buffer)); buffer = "" }
                    statements.append(.wait(.at)) // 执行到这里停住等点击，点击后不换行、不清屏
                case "\\": // 碰到 \：同样先把前面的字入队
                    if !buffer.isEmpty { statements.append(.text(buffer)); buffer = "" }
                    statements.append(.wait(.backslash)) // 停住等点击，点击后在台词末尾补换行
                case "/": // 碰到 /：前面的字入队
                    if !buffer.isEmpty { statements.append(.text(buffer)); buffer = "" }
                    statements.append(.wait(.slash)) // 停住等点击，点击后清空文本框
                default:
                    buffer.append(character) // 普通字，包括空格，先积在这截台词里
                }
            }
            if !buffer.isEmpty { statements.append(.text(buffer)) }
            // 行尾没有等待符：字入队，但先不停，引擎会继续往下跑
        }
    }
}

private enum IfParser { // 把 if %0=1 goto *a 拆成左值、比较符、右值和剩下的指令
    struct Parsed { var left: String; var op: String; var right: String; var rest: String }
    // 一次比较，加上比较式后面还要执行的指令原文

    static func parse(_ text: String) -> Parsed? { // 跳过引号里的字符，找到第一个比较符
        let operators = ["==", "!=", "<>", ">=", "<=", "=", ">", "<"]
        var quote: Character?
        let chars = Array(text)
        for index in chars.indices {
            let character = chars[index]
            if let active = quote { // 引号里的等号不算比较，避免把台词切开
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                continue
            }
            for op in operators where text[text.index(text.startIndex, offsetBy: index)...].hasPrefix(op) {
                // 先试 ==、!=、>=，避免单等号把它们截断
                let left = String(chars[..<index]).trimmingCharacters(in: .whitespaces)
                // 比较符左边是左值，例如 %0
                guard !left.isEmpty else { continue }
                let remainder = String(chars[(index + op.count)...])
                let pair = splitOperand(remainder)
                return Parsed(left: left, op: op, right: pair.operand, rest: pair.rest)
                // 右值到空白为止，剩下的 goto *a 交给 command 执行
            }
        }
        return nil
    }

    private static func splitOperand(_ text: String) -> (operand: String, rest: String) {
        // 右值到引号外的空白为止；引号里的空格留给字符串
        var quote: Character?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if let active = quote {
                if character == active { quote = nil }
                index = text.index(after: index)
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace {
                return (String(text[..<index]), String(text[index...]).trimmingCharacters(in: .whitespaces))
                // 空白出现：右值结束，后面整段是条件成立时要执行的指令
            }
            index = text.index(after: index)
        }
        return (text.trimmingCharacters(in: .whitespaces), "") // 比较式一直到结尾，后面没有指令
    }
}
