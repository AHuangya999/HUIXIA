// Kirikiri 的 KAG 引擎：读 .ks，把行首 @指令、[标签] 和中间的台词切成语句。
// 实例：[l] 停住等点击且不清屏，[p] 停住且下次点击清文本框；[link target=*left]左边[endlink] 变成按钮。
// *标签记在当前文件里；[jump storage=别的.ks target=*a] 会换文件再改 pc。画面写进 snapshot。
import Foundation

final class KAGEngine: ScenarioEngine {
    // KAG 解释器：切 .ks 的标签和台词，[l]/[p] 等点击，jump 改 pc
    private let index: AssetIndex // 按文件名在游戏包里找图、音频和别的 .ks
    private var files: [String: ParsedFile] = [:] // 已经切好的 .ks，换文件时不用再切一遍
    private var script = "" // 当前正在跑的脚本文件名
    private var statements: [Stmt] = [] // 当前文件切好的语句，pc 是下一条的下标
    private var pc = 0 // 下一条要执行的语句下标
    private var stack: [ReturnPoint] = [] // call 的返回点：哪个文件、哪一条
    private var macros: [String: [Stmt]] = [:] // [macro] 收好的正文，碰到同名标签就插进来
    private var characters: [String: String] = [:] // [chara_new] 的角色名对应的立绘文件
    private var skipDepth = 0 // [if] 跳过的嵌套层数；大于 0 时台词和立绘都不改
    private var skippingElse = false // true 时 if 分支不演，画面保持跳过前的样子
    private var pendingClear = false // 玩家下一次点击时清空文本框，[p] 会把它设上
    private var linkTarget: String? // 正在收集的选项要跳去的 *标签
    private var linkCall = false // 这个选项跳走前要不要记返回点
    private var linkBuffer = "" // 选项按钮上的字，不进文本框
    private var logID = 0 // 回顾句子的编号
    private var choiceID = 0 // 选项按钮编号，点下去靠它找回标签
    private var warned: Set<String> = [] // 同一种缺图或未知标签只提示一次
    private(set) var snapshot: StageSnapshot // 界面正在画的一帧：背景、立绘、台词、选项、音乐

    init(index: AssetIndex, script: String?) { // 找到明文 .ks 就切句；找不到就停在说明画面
        self.index = index
        let resolved = script.flatMap { index.resolve($0) == nil ? nil : $0 } ?? ScriptDiscovery.kagName(in: index)
        // 指定文件不存在就改用目录里扫到的 .ks
        if let resolved, index.resolve(resolved) != nil {
            snapshot = StageSnapshot.blocked("")
            snapshot.waiting = .click // 先停在黑底等点击；start 才跑到第一个 [l] 或 [p]
            snapshot.blockedReason = nil
            snapshot.backgroundColor = .black // 第一帧是黑底，还没有背景图
            load(resolved, jump: nil, resetPC: true) // 把这份 .ks 切成语句，pc 放在开头，画面先不动
        } else {
            snapshot = .blocked("没有找到可执行的明文 KAG 脚本。加密 XP3 里的剧本需要每个游戏自己的解密插件，绘匣不能通用解密。")
            // 找不到明文剧本时画面停在这句，点屏幕也不会开始
        }
    }

    func start(bookmark: Data?) { // 从书签恢复这一帧，或从第 0 条语句开始跑
        guard snapshot.blockedReason == nil || !statements.isEmpty else { return }
        // 没有可执行语句就停在初始化时的说明画面
        if snapshot.blockedReason != nil && statements.isEmpty { return }
        if let bookmark, let saved = EngineIO.decode(bookmark, kind: "kag") {
            load(saved.script, jump: nil, resetPC: true) // 读档先换回存档时的脚本文件
            pc = min(max(0, saved.line), statements.count)
            // 从存档的语句下标继续，不超出已切好的语句
            snapshot.text = saved.text // 文本框还原存档时的台词
            snapshot.speaker = saved.speaker // 说话人名字也还原
            applyImage(saved.backgroundName, asBackground: true) // 背景图回到存档那张，铺满画面
            snapshot.sprites = saved.sprites // 立绘的位置一起还原
            if let music = saved.musicName { playMusic(music) } // 背景音乐按存档曲名重新播放
            snapshot.waiting = .click // 读档后停在点击，不自动往下演
            snapshot.blockedReason = nil // 拿掉错误说明，这一帧可以点
            return
        }
        pc = 0 // 没有书签就从当前脚本第一条开始
        pump() // 一直跑到第一次要等点击、选项或计时
    }

    func advance() { // 玩家点了屏幕：若上一句是 [p]，先清文本框再继续
        guard snapshot.waiting == .click else { return } // 正在等选项或计时的时候，点屏幕无效
        if pendingClear {
            snapshot.text = "" // [p] 之后的这次点击：文本框清空
            snapshot.speaker = nil // 名字也去掉
            pendingClear = false
        }
        snapshot.choices = [] // 点屏幕后选项按钮消失；等选项时进不了这里
        pump() // 从下一条继续，直到再次停住
    }

    func choose(_ id: Int) { // 点了某个选项：清掉台词，按 target 在当前脚本里跳 *标签
        guard let choice = snapshot.choices.first(where: { $0.id == id }) else { return }
        // 点到不存在的按钮就不动画面
        snapshot.choices = [] // 选项按钮从画面上拿掉
        snapshot.text = "" // 文本框清空，准备显示跳转后的新台词
        snapshot.speaker = nil // 名字也清掉
        if choice.call { stack.append(ReturnPoint(script: script, line: pc)) }
        // 选项带 call：跳走前记住当前脚本和语句
        jump(target: choice.target, storage: nil) // 按 target 改 pc；这里不换文件
        pump() // 从标签后继续跑，直到再次停住
    }

    func resumeTimer() { // 计时到了，从 wait 停住的地方继续
        guard case .time = snapshot.waiting else { return } // 不是计时等待就忽略，避免提前把台词往前推
        pump()
    }

    func makeBookmark() -> Data? { // 把当前脚本名、语句下标和这一帧画面收成书签
        guard !script.isEmpty, snapshot.blockedReason == nil else { return nil } // 没有脚本或已报错就不存
        return EngineIO.encode(EngineBookmark(
            kind: "kag",
            script: script, // 存档时的 .ks 文件名，读档先换回这个文件
            line: pc, // 下一条语句的下标
            stack: stack.map(\.line), // 这里只存了行号，读档时不会恢复调用栈
            ints: [:],
            strs: [:],
            text: snapshot.text, // 文本框里的字
            speaker: snapshot.speaker,
            backgroundName: snapshot.backgroundName, // 背景文件名，读档时重新找图
            backgroundColor: snapshot.backgroundColor,
            sprites: snapshot.sprites, // 立绘位置
            musicName: snapshot.musicName // 背景音乐曲名，读档时重新播放
        ))
    }

    func consumeEffect() { snapshot.effectPath = nil } // 界面播完音效后清掉路径，避免同一声反复响

    private func pump() { // 连续执行语句，直到要等点击、选项、计时，或脚本结束
        var steps = 0
        while steps < 200_000 {
            steps += 1
            if pc >= statements.count {
                snapshot.waiting = .ended // 语句跑完：文本框停住，再点也不会有新台词
                return
            }
            let statement = statements[pc]
            pc += 1 // 先移到下一条，call 记住的才是返回点
            if execute(statement) == .yield { return } // 这条要求把画面交给玩家，pump 停在这一帧
        }
        snapshot.blockedReason = "脚本可能陷入死循环，已停止。" // 画面停在这句提示上，不再往下演
        snapshot.waiting = .blocked // 点屏幕也不会继续
    }

    private func execute(_ statement: Stmt) -> Flow {
        // 执行一条已切好的语句；被 [if] 跳过的不改画面
        switch statement {
        case .label:
            return .continue // *标签不改画面，只是跳转落点
        case .text(let text):
            if skippingElse || skipDepth > 0 { return .continue }
            // 被跳过的字不进文本框，二周目那种句子不会出现
            if linkTarget != nil {
                linkBuffer += text // 这段字不进文本框，攒成选项按钮的标题
                return .continue
            }
            appendText(text) // 写进文本框，先不等点击；停住要靠后面的 [l] 或 [p]
            return .continue
        case .newline:
            if skippingElse || skipDepth > 0 || linkTarget != nil { return .continue }
            // 跳过分支里、或选项文字中间的换行，不改文本框
            if !snapshot.text.isEmpty, !snapshot.text.hasSuffix("\n") { snapshot.text += "\n" }
            // [r]：文本框立刻换行，不等点击
            return .continue
        case .wait(let clear):
            if skippingElse || skipDepth > 0 { return .continue } // 跳过的 [l]/[p] 不会让画面停住
            recordLog() // 停住前把当前台词收进回顾，框里的字还在
            pendingClear = clear // [p] 为 true：字先留着，下次点击才清屏
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            // 已经有选项就等点按钮，否则等点屏幕
            return .yield // 停住，把这一帧交给玩家
        case .tag(let name, let attrs):
            return tag(name, attrs)
        }
    }

    private func tag(_ name: String, _ attrs: [String: String]) -> Flow {
        // 执行一个标签：改画面、跳转，或开始跳过 [if]
        let key = name.lowercased()
        if key == "if" || key == "ifdef" || key == "ifexp" {
            skipDepth += 1 // 不计算条件，进入跳过；if 到 else 之间的画面不变
            skippingElse = true // if 分支的台词和立绘都不会出现
            return .continue
        }
        if key == "else" || key == "elsif" || key == "elif" { // elsif 也不再比较，和 else 一样改演后面
            if skipDepth == 1 && skippingElse {
                skippingElse = false // 碰到 else：后面的台词和立绘才会进画面
                skipDepth = 0 // 结束这一层跳过，else 里的 [l] 才会真正停住
            } else if skipDepth == 0 {
                skipDepth = 1 // 没有配对的 if 时，else 后面先不演
                skippingElse = true
            }
            return .continue
        }
        if key == "endif" {
            if skipDepth > 0 { skipDepth -= 1 } // 跳出一层 if
            if skipDepth == 0 { skippingElse = false } // 跳过结束，后面的指令重新改画面
            return .continue
        }
        if skippingElse || skipDepth > 0 { return .continue } // 被跳过的指令不改立绘、背景和台词
        if key == "macro" {
            return .continue // 宏定义本身不演，正文在解析时已经收走
        }
        if let body = macros[key] {
            statements.insert(contentsOf: body, at: pc)
            // 把宏正文插到下一条，宏里的 [l] 同样会停住等点击
            return .continue
        }
        switch key {
        case "bg", "cg", "image", "fg":
            let storage = attrs["storage"] ?? attrs["file"] ?? attrs["_0"] ?? ""
            // storage 或 file 是要换上的图
            if key == "image" || key == "fg" {
                let layer = Int(attrs["layer"] ?? "0") ?? 0
                let x = Double(attrs["left"] ?? attrs["x"] ?? "0") ?? 0
                let y = Double(attrs["top"] ?? attrs["y"] ?? "0") ?? 0
                upsert(id: layer, name: storage, anchor: .absolute, x: x / 800, y: y / 600)
                // 按 layer 把图钉到 left/top 换算后的位置；同层再写就是换图
            } else {
                applyImage(storage, asBackground: true) // 背景换成这张图，铺满画面
            }
        case "freeimage", "layopt":
            if let layer = Int(attrs["layer"] ?? attrs["_0"] ?? "") {
                snapshot.sprites.removeAll { $0.id == layer } // 按 layer 把那张图从画面拿掉
            }
        case "chara_new", "chara":
            if let name = attrs["name"], let storage = attrs["storage"] { characters[name] = storage }
            // 记住角色用哪张图，这时还不显示
        case "chara_show":
            let name = attrs["name"] ?? ""
            let storage = characters[name] ?? name // 没有登记过就用角色名当文件名
            upsert(id: stableID(name), name: storage, anchor: .center, x: 0.5, y: 1)
            // 角色出现在画面正中；同名再 show 就是换图
        case "chara_hide", "chara_delete":
            let name = attrs["name"] ?? ""
            snapshot.sprites.removeAll { $0.id == stableID(name) } // 这个角色从画面消失
        case "playbgm", "bgm", "fadeinbgm":
            if let storage = attrs["storage"] ?? attrs["file"] { playMusic(storage) }
            // 背景音乐换成这一首，循环播放
        case "stopbgm", "fadeoutbgm", "bgmstop":
            snapshot.musicName = nil // 背景音乐停掉，画面保持不动
            snapshot.musicPath = nil // 清掉路径，界面不再播这首
        case "playse", "se", "dwave":
            if let storage = attrs["storage"] ?? attrs["file"] ?? attrs["_0"] {
                snapshot.effectPath = index.resolve(storage)?.path // 叠一层一次性音效，不换背景音乐
                if snapshot.effectPath == nil { warn("audio:\(storage)") }
                // 找不到音效就警告，不会发出声音
            }
        case "wait", "delay", "waittimer":
            let ms = Int(attrs["time"] ?? attrs["_0"] ?? "0") ?? 0 // 毫秒数，time 或第一个无名参数
            snapshot.waiting = .time(milliseconds: max(0, ms)) // 画面冻住这么多毫秒，到点再继续
            return .yield // 停住，这期间点屏幕不会推进剧情
        case "l", "ct":
            recordLog() // 把当前台词收进回顾
            pendingClear = false // [l]：点击后不清屏，旧字还留着
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            // 有选项就等点按钮，否则台词留在框里等点屏幕
            return .yield // 停住
        case "p", "pg":
            recordLog() // 把当前台词收进回顾
            pendingClear = true // [p]：点击后才清空文本框，现在字还在
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            // 有选项就等点按钮，否则等点屏幕
            return .yield // 停住
        case "r", "lr":
            if key == "lr" {
                recordLog()
                snapshot.waiting = .click // [lr]：停住等点击，不清屏
                pendingClear = false
                return .yield
            }
            if !snapshot.text.isEmpty { snapshot.text += "\n" }
            // [r]：文本框非空就立刻再加一个换行，不等点击
        case "cm", "er":
            snapshot.text = "" // 文本框立刻清空
            snapshot.speaker = nil // 名字也去掉
        case "s":
            recordLog() // 停住前把当前台词收进回顾
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            // 停住等点击或选项，不主动清文本框
            return .yield // 停住
        case "link", "button":
            linkTarget = attrs["target"] ?? attrs["storage"]
            // 记下点下去要跳的标签，按钮要等收尾才出现
            linkCall = key == "button" ? false : (attrs["call"] == "true")
            // [button] 不记返回点；[link] 只有 call=true 才记
            linkBuffer = attrs["text"] ?? attrs["graphic"] ?? ""
            // button 用 text 当按钮字；link 则等中间那截台词
            if key == "button" {
                finishLink() // [button] 马上变成一个选项，先不因此停住
            }
        case "endlink":
            finishLink() // [link] 和 [endlink] 之间的字变成一个选项按钮
        case "jump", "call", "buttonjump":
            if key == "call" { stack.append(ReturnPoint(script: script, line: pc)) }
            // [call] 跳走前记住当前文件和语句
            jump(target: attrs["target"], storage: attrs["storage"])
            // 改 pc；storage 是别的 .ks 就先换剧本
        case "return":
            if let point = stack.popLast() {
                load(point.script, jump: nil, resetPC: true)
                // 换回 call 之前的脚本；这一步会先把 pc 归零
                pc = point.line // 再改回 call 的下一条，从那里继续改画面
            }
        case "title":
            if let name = attrs["name"] ?? attrs["_0"], !name.isEmpty { snapshot.title = name }
            // 只改顶栏标题，文本框里的台词不动
        case "iscript", "endscript", "emb", "font", "style", "position", "nowait", "endnowait", "quake":
            break // 这些脚本块和样式这里不演，画面不变
        default:
            warn(key) // 不认识的标签跳过，名字不会出现在台词里
        }
        return .continue // 这个标签没有要求停住，继续下一条
    }

    private func finishLink() { // 把收集到的链接收成一个选项按钮
        let title = linkBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        // 按钮上的字，去掉首尾空白
        if let target = linkTarget, !title.isEmpty {
            choiceID += 1
            snapshot.choices.append(StageChoice(id: choiceID, title: title, target: target, call: linkCall))
            // 选项列表多一个按钮；真正停住要等后面的 [s] 或 [l]
        }
        linkTarget = nil // 收尾后，后面的字重新进文本框，不再当按钮标题
        linkBuffer = ""
    }

    private func jump(target: String?, storage: String?) {
        // 改 pc 到 *标签；storage 是别的文件就先换 .ks
        if let storage, !storage.isEmpty, storage.lowercased() != script.lowercased() {
            load(storage, jump: target, resetPC: true)
            // 换到另一个 .ks，并从 target 标签开始；旧台词和立绘先留着
            return
        }
        guard var label = target?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return }
        if label.hasPrefix("*") { label.removeFirst() } // *left 和 left 是同一个落点
        if let destination = files[script]?.labels[label.lowercased()] {
            pc = destination // 同一文件内跳转，画面先不变，从标签后的指令才改
        } else {
            warn("missing:\(label)") // 找不到标签就留在原地，警告写在提示里
        }
    }

    private func load(_ name: String, jump: String?, resetPC: Bool) {
        // 读入一份 .ks 并切句；已经切过的直接复用
        let resolvedName = name.replacingOccurrences(of: "\\", with: "/")
        // 脚本路径里的反斜杠换成目录分隔，才能找到文件
        if files[resolvedName] == nil {
            guard let text = index.readText(resolvedName) else {
                warn("missing:\(resolvedName)") // 文件读不到就留在当前剧本，画面不跳
                return
            }
            files[resolvedName] = Parser.parse(text, macros: &macros)
            // 整份 .ks 切成语句，宏定义收进 macros
        }
        script = resolvedName // 之后的语句都来自这个文件
        statements = files[resolvedName]?.statements ?? [] // 换成这份已切好的语句队列
        if let jump {
            var label = jump
            if label.hasPrefix("*") { label.removeFirst() }
            pc = files[resolvedName]?.labels[label.lowercased()] ?? 0
            // 找到 *标签 就从那里开始，找不到就从文件开头
        } else if resetPC {
            pc = 0 // 不跳标签时从第一条语句开始
        }
        snapshot.blockedReason = nil // 换文件成功，错误说明拿掉，画面可以继续演
    }

    private func appendText(_ raw: String) { // 把一截台词接进文本框，名字单独放到说话人
        let parsed = ScriptSyntax.dialogue(from: raw) // 【名字】或 名字「台词」拆开；拆不出就当旁白
        if let speaker = parsed.speaker { snapshot.speaker = speaker } // 文本框上方的名字换成这个人
        snapshot.text += parsed.body // 字接在文本框后面；换行要靠 [r]，不会按源文件自动换行
    }

    private func recordLog() { // 停住前把文本框里的字收进回顾，画面上的台词不动
        let text = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return } // 空台词不进回顾
        if snapshot.log.last?.text == text { return } // 和上一句正文一样就不重复记
        logID += 1
        snapshot.log.append(LogLine(id: logID, speaker: snapshot.speaker, text: text))
        // 回顾多这一句，文本框内容不变
        if snapshot.log.count > 200 { snapshot.log.removeFirst(snapshot.log.count - 200) }
        // 回顾只留最近 200 句
    }

    private func applyImage(_ name: String?, asBackground: Bool) {
        // 按文件名找图，找到就换成铺满的背景
        guard let name, !name.isEmpty else { return }
        let url = index.resolve(name)
        snapshot.backgroundName = name // 记下脚本里的名字，书签靠它找回这张图
        snapshot.backgroundPath = url?.path // 找到就用这条路径把背景铺满；找不到就没有图
        if url == nil {
            if let color = ScriptSyntax.color(name) { snapshot.backgroundColor = color }
            // 名字是颜色就改铺那层纯色，上一张背景图已经拿掉
            warn("asset:\(name)") // 找不到就在警告里提示，不把文件名写进台词
        }
    }

    private func upsert(id: Int, name: String, anchor: SpriteAnchor, x: Double, y: Double) {
        // 同编号换图，没有就在画面上新贴一张
        guard !name.isEmpty else { return } // 没有文件名就不动立绘
        let path = index.resolve(name)?.path // 按文件名找图；找不到就没有图可画
        if path == nil { warn("asset:\(name)") }
        let sprite = StageSprite(id: id, imageName: name, path: path, anchor: anchor, x: x, y: y, hidden: false)
        if let index = snapshot.sprites.firstIndex(where: { $0.id == id }) {
            snapshot.sprites[index] = sprite // 这个位置的图换成新的
        } else {
            snapshot.sprites.append(sprite) // 画面上多一张图
        }
    }

    private func playMusic(_ name: String) { // 背景音乐换成这首并循环；找不到文件就警告
        snapshot.musicName = name // 记下曲名，书签靠它找回
        snapshot.musicPath = index.resolve(name)?.path // 界面按这条路径循环播放
        if snapshot.musicPath == nil { warn("audio:\(name)") } // 找不到音频就警告，听不到这首
    }

    private func stableID(_ name: String) -> Int { // 用角色名算出稳定编号，同名再 show 就是换同一张
        var hash = 0
        for scalar in name.unicodeScalars { hash = (hash &* 33 &+ Int(scalar.value)) % 50_000 }
        // 同名角色算出同一个号，避免和 layer 的小号撞车
        return 10_000 + hash // 从 10000 起，避开 [image layer] 常用的小编号
    }

    private func warn(_ key: String) { // 同一种问题只警告一次，最多 24 条，不挡画面
        guard warned.insert(key).inserted, snapshot.warnings.count < 24 else { return }
        if key.hasPrefix("asset:") { snapshot.warnings.append("找不到素材 \(key.dropFirst(6))") }
        // 缺图：警告出现在提示里，不写进台词
        else if key.hasPrefix("audio:") { snapshot.warnings.append("找不到音频 \(key.dropFirst(6))") }
        // 缺音频
        else if key.hasPrefix("missing:") { snapshot.warnings.append("找不到 \(key.dropFirst(8))") }
        // 找不到脚本或标签
        else if key.count > 1 { snapshot.warnings.append("已跳过指令 \(key)") }
        // 不认识的标签被跳过，单字母标签不提示，避免刷屏
    }

    private struct ReturnPoint { var script: String; var line: Int }
    // call 要回来的文件名和语句下标
    private enum Flow { case `continue`, yield } // continue 接着跑下一条；yield 把这一帧交给玩家
    private enum Stmt { // 一条已切分的语句
        case label(String) // *标签，执行时跳过，跳转时落到这里
        case tag(String, [String: String]) // 方括号或行首 @ 的标签名和属性
        case text(String) // 还没写进文本框的一截台词
        case newline // [r]，执行时文本框换行，不等点击
        case wait(Bool) // [l] 是 false 不清屏，[p] 是 true 下次点击清屏
    }
    private struct ParsedFile { var statements: [Stmt]; var labels: [String: Int] }
    // 一份 .ks 切完的语句和 *标签 表

    private enum Parser { // 把 .ks 切成语句：行首 *、@、分号，以及中间的 [标签]
        static func parse(_ text: String, macros: inout [String: [Stmt]]) -> ParsedFile {
            // 扫描全文；源文件换行本身不会让文本框换行
            var statements: [Stmt] = []
            var labels: [String: Int] = [:]
            var cursor = text.startIndex
            var lineStart = true // true 表示下一个字在行首，才会认分号、* 和 @
            var buffer = "" // 还没切完的一截台词
            var macroName: String? // 正在收集的宏名；空表示这些字属于当前剧本
            var macroBody: [Stmt] = [] // 宏正文，先不进画面，调用宏时才插入
            func flush() { // 把积着的字收成一条台词；宏里的先不进画面
                let value = buffer
                buffer = ""
                guard !value.isEmpty else { return }
                if macroName != nil { macroBody.append(.text(value)) }
                // 宏里面的字先不进语句队列，调用时才出现在文本框
                else { statements.append(.text(value)) } // 一截台词入队；这时还不显示，要等执行到它
            }
            while cursor < text.endIndex {
                let character = text[cursor]
                if lineStart {
                    var look = cursor
                    while look < text.endIndex, text[look] == " " || text[look] == "\t" { look = text.index(after: look) }
                    if look < text.endIndex, text[look] == ";" {
                        // 行首分号是注释，整行不进语句，画面上不会出现
                        cursor = skipLine(text, look)
                        lineStart = true
                        continue
                    }
                    if look < text.endIndex, text[look] == "*" {
                        flush() // 先把这一行前面积着的字入队，避免和标签粘在一起
                        let labelStart = text.index(after: look)
                        var labelEnd = labelStart
                        while labelEnd < text.endIndex, text[labelEnd] != "\n", text[labelEnd] != "|", text[labelEnd] != " " {
                            labelEnd = text.index(after: labelEnd)
                        }
                        let label = String(text[labelStart..<labelEnd])
                        labels[label.lowercased()] = statements.count // 跳转用这个下标改 pc
                        statements.append(.label(label)) // 标签占一条，执行时跳过，不改画面
                        cursor = skipLine(text, labelEnd) // 标签这一行剩下的字不当台词
                        lineStart = true
                        continue
                    }
                    if look < text.endIndex, text[look] == "@" {
                        flush() // 行首 @ 前面的字先入队
                        let parsed = readTag(text, text.index(after: look), stopAtNewline: true)
                        // 行首 @ 指令读到换行结束，不是读到右方括号
                        absorb(parsed.tag, into: &statements, macros: &macros, macroName: &macroName, macroBody: &macroBody)
                        // 行首 @ 标签在这里入队；@l 会变成等待，@bg 会换背景
                        cursor = parsed.end
                        lineStart = true
                        continue
                    }
                }
                if character == "[" {
                    flush() // 方括号前的字先成为台词
                    let parsed = readTag(text, text.index(after: cursor), stopAtNewline: false)
                    // [标签] 读到右方括号结束
                    absorb(parsed.tag, into: &statements, macros: &macros, macroName: &macroName, macroBody: &macroBody)
                    // 收成等待、换行或普通标签
                    cursor = parsed.end
                    lineStart = cursor >= text.endIndex || text[text.index(before: min(cursor, text.endIndex))] == "\n"
                    // 标签结束后判断下一个字算不算行首，行首才会再认 * 和 @
                    continue
                }
                if character == "\n" {
                    lineStart = true // 源文件换行只表示下一行行首，文本框不会因此换行
                    cursor = text.index(after: cursor)
                    continue
                }
                if character != "\r" { buffer.append(character) }
                // 普通字积成台词；行中间的 @ 只是字，不是等待点击
                lineStart = false
                cursor = text.index(after: cursor)
            }
            flush() // 文件结尾还有没切完的字，收成最后一条台词
            return ParsedFile(statements: statements, labels: labels)
        }

        private static func absorb(_ tag: (String, [String: String])?, into statements: inout [Stmt], macros: inout [String: [Stmt]], macroName: inout String?, macroBody: inout [Stmt]) {
            // 把一个标签收成语句；macro 到 endmacro 之间先存起来
            guard let tag else { return }
            let name = tag.0.lowercased()
            if name == "macro", let macro = tag.1["name"] {
                macroName = macro.lowercased() // 开始收宏正文，这些语句先不进当前剧本，画面不变
                macroBody = []
                return
            }
            if name == "endmacro", let macro = macroName {
                macros[macro] = macroBody // 宏收好；之后同名标签会把这段插进来执行
                macroName = nil
                macroBody = []
                return
            }
            let statement: Stmt
            switch name {
            case "r": statement = .newline // [r] 记成换行，执行时文本框加一行，不等点击
            case "l", "ct": statement = .wait(false) // [l]：停住等点击，点击后不清屏
            case "p", "pg": statement = .wait(true) // [p]：停住等点击，点击后清空文本框
            default: statement = .tag(name, tag.1) // 其余标签原样入队，执行时才改画面或跳转
            }
            if macroName != nil { macroBody.append(statement) } // 宏还没结束，这条先放进宏正文
            else { statements.append(statement) } // 普通指令进入当前剧本的语句队列
        }

        private static func readTag(_ text: String, _ start: String.Index, stopAtNewline: Bool) -> (tag: (String, [String: String])?, end: String.Index) {
            // 读一个标签的名字和属性，停在右方括号或换行
            var cursor = start
            var body = ""
            while cursor < text.endIndex {
                let character = text[cursor]
                if character == "]" && !stopAtNewline { cursor = text.index(after: cursor); break }
                // [指令] 读到右方括号结束，括号本身不进属性
                if character == "\n" { break } // 换行也结束；行首 @ 指令本来就读到行尾
                body.append(character)
                cursor = text.index(after: cursor)
            }
            let pieces = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
            guard let name = pieces.first, !name.isEmpty else { return (nil, cursor) }
            let attrs = pieces.count > 1 ? ScriptSyntax.attributes(pieces[1]) : [:]
            // storage= 这类收成字典；没有等号的词放进 _0、_1
            return ((name, attrs), cursor)
        }

        private static func skipLine(_ text: String, _ start: String.Index) -> String.Index {
            // 跳过这一行剩下的字，调用方从下一行行首继续切
            var cursor = start
            while cursor < text.endIndex, text[cursor] != "\n" { cursor = text.index(after: cursor) }
            if cursor < text.endIndex { cursor = text.index(after: cursor) }
            return cursor
        }
    }
}

public enum EngineFactory { // 按引擎种类或脚本后缀挑 ONS 或 KAG
    public static func make(directory: URL, engine: EngineKind, scriptName: String?) -> ScenarioEngine {
        // 建资源索引并选出解释器；找不到明文就让引擎自己停在说明画面
        let index = AssetIndex(root: directory)
        if engine == .krkr || scriptName?.lowercased().hasSuffix(".ks") == true {
            // 吉里吉里，或文件名以 .ks 结尾，走 KAG
            let script = scriptName ?? ScriptDiscovery.kagName(in: index)
            return KAGEngine(index: index, script: script) // 用这份 .ks 跑，按 [l]、[p]、* 切句
        }
        let script = scriptName ?? ScriptDiscovery.onsName(in: index)
        return ONSEngine(index: index, script: script) // 否则当 ONScripter，跑 0.txt 那种明文脚本
    }
}
