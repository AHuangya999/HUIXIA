import Foundation

final class ONSEngine: ScenarioEngine {
    private let index: AssetIndex
    private let scriptName: String?
    private var statements: [Stmt] = []
    private var labels: [String: Int] = [:]
    private var pc = 0
    private var stack: [Int] = []
    private var ints: [String: Int] = [:]
    private var strs: [String: String] = [:]
    private var numAlias: [String: Int] = [:]
    private var strAlias: [String: String] = [:]
    private var skipCount = 0
    private var pendingNewline = false
    private var pendingClear = false
    private var logID = 0
    private var warned: Set<String> = []
    private var choiceID = 0
    private(set) var snapshot: StageSnapshot

    init(index: AssetIndex, script: String?) {
        self.index = index
        self.scriptName = script
        if let script, let text = index.readText(script) {
            let parsed = Parser.parse(text)
            statements = parsed.statements
            labels = parsed.labels
            snapshot = StageSnapshot.blocked("")
            snapshot.waiting = .click
            snapshot.blockedReason = nil
            snapshot.backgroundColor = .black
            snapshot.title = script
        } else {
            snapshot = .blocked("没有找到可执行的明文 ONS 脚本。二进制 nscript.dat 和加密封包需要原版引擎才能运行。")
        }
    }

    func start(bookmark: Data?) {
        guard scriptName != nil else { return }
        if let bookmark, let saved = EngineIO.decode(bookmark, kind: "ons") {
            pc = min(max(0, saved.line), statements.count)
            stack = saved.stack
            ints = saved.ints
            strs = saved.strs
            snapshot.text = saved.text
            snapshot.speaker = saved.speaker
            applyImage(saved.backgroundName, asBackground: true)
            snapshot.sprites = saved.sprites
            if let music = saved.musicName { playMusic(music) }
            snapshot.waiting = .click
            snapshot.blockedReason = nil
            return
        }
        pc = 0
        pump()
    }

    func advance() {
        guard snapshot.waiting == .click else { return }
        if pendingClear {
            snapshot.text = ""
            snapshot.speaker = nil
        } else if pendingNewline, !snapshot.text.isEmpty, !snapshot.text.hasSuffix("\n") {
            snapshot.text += "\n"
        }
        pendingClear = false
        pendingNewline = false
        snapshot.choices = []
        pump()
    }

    func choose(_ id: Int) {
        guard let choice = snapshot.choices.first(where: { $0.id == id }) else { return }
        snapshot.choices = []
        snapshot.text = ""
        snapshot.speaker = nil
        if choice.call { stack.append(pc) }
        jump(to: choice.target)
        pump()
    }

    func resumeTimer() {
        guard case .time = snapshot.waiting else { return }
        pump()
    }

    func makeBookmark() -> Data? {
        guard scriptName != nil, snapshot.blockedReason == nil else { return nil }
        return EngineIO.encode(EngineBookmark(
            kind: "ons",
            script: scriptName ?? "",
            line: pc,
            stack: stack,
            ints: ints,
            strs: strs,
            text: snapshot.text,
            speaker: snapshot.speaker,
            backgroundName: snapshot.backgroundName,
            backgroundColor: snapshot.backgroundColor,
            sprites: snapshot.sprites,
            musicName: snapshot.musicName
        ))
    }

    func consumeEffect() { snapshot.effectPath = nil }

    private func pump() {
        var steps = 0
        while steps < 200_000 {
            steps += 1
            if pc >= statements.count {
                snapshot.waiting = .ended
                return
            }
            if skipCount > 0 {
                skipCount -= 1
                pc += 1
                continue
            }
            let statement = statements[pc]
            pc += 1
            if execute(statement) == .yield { return }
        }
        snapshot.blockedReason = "脚本可能陷入死循环，已停止。"
        snapshot.waiting = .blocked
    }

    private func execute(_ statement: Stmt) -> Flow {
        switch statement {
        case .label:
            return .continue
        case .text(let raw):
            appendText(raw)
            return .continue
        case .wait(let kind):
            recordLog()
            switch kind {
            case .at:
                pendingNewline = false
                pendingClear = false
            case .backslash:
                pendingNewline = true
                pendingClear = false
            case .slash:
                pendingClear = true
                pendingNewline = false
            }
            snapshot.waiting = .click
            return .yield
        case .command(let name, let args):
            return command(name, args)
        }
    }

    private func command(_ name: String, _ args: String) -> Flow {
        let key = name.lowercased()
        switch key {
        case "caption":
            let title = expand(ScriptSyntax.splitArgs(args).first ?? args).trimmingQuotes()
            if !title.isEmpty { snapshot.title = title }
        case "bg":
            let parts = ScriptSyntax.splitArgs(args)
            let token = expand(parts.first ?? "")
            if let color = ScriptSyntax.color(token), !token.contains(".") {
                snapshot.backgroundColor = color
                snapshot.backgroundName = nil
                snapshot.backgroundPath = nil
            } else if !token.isEmpty {
                applyImage(token, asBackground: true)
            }
        case "ld":
            let parts = ScriptSyntax.splitArgs(args)
            guard parts.count >= 2 else { break }
            let place = parts[0].trimmingQuotes().lowercased()
            let file = expand(parts[1])
            let anchor = anchorFor(place)
            let id = anchor == .left ? -1 : (anchor == .right ? -3 : -2)
            upsertSprite(id: id, name: file, anchor: anchor, x: anchor == .left ? 0.08 : (anchor == .right ? 0.92 : 0.5), y: 1)
        case "cl":
            let which = (ScriptSyntax.splitArgs(args).first ?? "a").trimmingQuotes().lowercased()
            if which == "a" || which == "all" {
                snapshot.sprites.removeAll { $0.id < 0 }
            } else {
                let id = which == "l" || which == "left" ? -1 : (which == "r" || which == "right" ? -3 : -2)
                snapshot.sprites.removeAll { $0.id == id }
            }
        case "lsp":
            let parts = ScriptSyntax.splitArgs(args)
            guard parts.count >= 2, let id = intValue(parts[0]) else { break }
            let file = expand(parts[1])
            let x = parts.count > 2 ? Double(intValue(parts[2]) ?? 0) / 800 : 0.5
            let y = parts.count > 3 ? Double(intValue(parts[3]) ?? 0) / 600 : 1
            upsertSprite(id: id, name: file, anchor: .absolute, x: x, y: y)
        case "csp":
            let token = ScriptSyntax.splitArgs(args).first ?? ""
            if token == "-1" || token == "all" {
                snapshot.sprites.removeAll { $0.id >= 0 }
            } else if let id = intValue(token) {
                snapshot.sprites.removeAll { $0.id == id }
            }
        case "vsp":
            let parts = ScriptSyntax.splitArgs(args)
            if let id = intValue(parts.first ?? ""), parts.count > 1 {
                let show = intValue(parts[1]) != 0
                if let index = snapshot.sprites.firstIndex(where: { $0.id == id }) {
                    snapshot.sprites[index].hidden = !show
                }
            }
        case "print", "texton", "textoff", "lookbackon", "lookbackoff", "windowback", "quake", "monocro", "nega", "tal", "rmode", "textspeed", "mode_wave", "humanorder":
            break
        case "bgm", "mp3", "play", "loopbgm":
            if let name = ScriptSyntax.splitArgs(args).first { playMusic(expand(name)) }
        case "bgmstop", "mp3stop", "playstop", "stop", "loopbgmstop":
            snapshot.musicName = nil
            snapshot.musicPath = nil
        case "dwave", "dwaveloop", "voice":
            let parts = ScriptSyntax.splitArgs(args)
            let file = parts.count >= 2 && intValue(parts[0]) != nil ? parts[1] : parts.first
            if let file { playEffect(expand(file)) }
        case "dwavestop", "stopn":
            snapshot.effectPath = nil
        case "wait", "delay":
            let ms = intValue(ScriptSyntax.splitArgs(args).first ?? "") ?? 0
            snapshot.waiting = .time(milliseconds: max(0, ms))
            return .yield
        case "click":
            recordLog()
            snapshot.waiting = .click
            return .yield
        case "br":
            if !snapshot.text.hasSuffix("\n") { snapshot.text += snapshot.text.isEmpty ? "" : "\n" }
        case "er", "textclear":
            snapshot.text = ""
            snapshot.speaker = nil
        case "goto", "jump":
            jump(to: expand(ScriptSyntax.splitArgs(args).first ?? args))
        case "gosub":
            stack.append(pc)
            jump(to: expand(ScriptSyntax.splitArgs(args).first ?? args))
        case "return":
            if let next = stack.popLast() { pc = next }
        case "skip":
            skipCount = max(0, intValue(ScriptSyntax.splitArgs(args).first ?? "") ?? 0)
        case "if", "notif":
            return conditional(args, negated: key == "notif")
        case "mov", "mov3", "movl":
            assign(args)
        case "add", "sub", "inc", "dec", "mul", "div":
            arithmetic(key, args)
        case "numalias":
            let parts = ScriptSyntax.splitArgs(args)
            if parts.count >= 2, let number = intValue(parts[1]) {
                numAlias[parts[0].trimmingQuotes()] = number
            }
        case "stralias":
            let parts = ScriptSyntax.splitArgs(args)
            if parts.count >= 2 { strAlias[parts[0].trimmingQuotes()] = expand(parts[1]) }
        case "sel", "select", "selgosub":
            return choices(args, call: key == "selgosub")
        case "game", "reset":
            jump(to: labels["start"] == nil ? "*start" : "start")
        case "end":
            recordLog()
            snapshot.waiting = .ended
            return .yield
        default:
            warnOnce(key)
        }
        return .continue
    }

    private func conditional(_ args: String, negated: Bool) -> Flow {
        guard let parsed = IfParser.parse(args) else {
            warnOnce("if")
            return .continue
        }
        var passed = compare(parsed.left, parsed.op, parsed.right)
        if negated { passed.toggle() }
        guard passed else { return .continue }
        let rest = parsed.rest.trimmingCharacters(in: .whitespaces)
        let pieces = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
        guard let name = pieces.first else { return .continue }
        let tail = pieces.count > 1 ? pieces[1] : ""
        return command(name, tail)
    }

    private func choices(_ args: String, call: Bool) -> Flow {
        let parts = ScriptSyntax.splitArgs(args)
        var choices: [StageChoice] = []
        var index = 0
        while index + 1 < parts.count {
            choiceID += 1
            choices.append(StageChoice(id: choiceID, title: expand(parts[index]), target: expand(parts[index + 1]), call: call))
            index += 2
        }
        guard !choices.isEmpty else { return .continue }
        snapshot.choices = choices
        snapshot.waiting = .choice
        return .yield
    }

    private func assign(_ args: String) {
        let parts = ScriptSyntax.splitArgs(args)
        guard parts.count >= 2 else { return }
        let destination = parts[0].trimmingQuotes()
        if destination.hasPrefix("$") || strAlias[destination] != nil && parts[1].contains("\"") {
            strs[destination.hasPrefix("$") ? destination : "$\(destination)"] = expand(parts[1])
        } else {
            ints[intKey(destination)] = intValue(parts[1]) ?? 0
        }
    }

    private func arithmetic(_ op: String, _ args: String) {
        let parts = ScriptSyntax.splitArgs(args)
        guard let first = parts.first else { return }
        let key = intKey(first)
        var value = ints[key] ?? 0
        let other = parts.count > 1 ? (intValue(parts[1]) ?? 0) : 1
        switch op {
        case "add": value += other
        case "sub": value -= other
        case "inc": value += 1
        case "dec": value -= 1
        case "mul": value *= other
        case "div": if other != 0 { value /= other }
        default: break
        }
        ints[key] = value
    }

    private func compare(_ left: String, _ op: String, _ right: String) -> Bool {
        if left.hasPrefix("$") || right.hasPrefix("\"") {
            let l = expand(left)
            let r = expand(right)
            switch op {
            case "=", "==": return l == r
            case "!=", "<>": return l != r
            default: return false
            }
        }
        let l = intValue(left) ?? 0
        let r = intValue(right) ?? 0
        switch op {
        case "=", "==": return l == r
        case "!=", "<>": return l != r
        case ">": return l > r
        case "<": return l < r
        case ">=": return l >= r
        case "<=": return l <= r
        default: return false
        }
    }

    private func jump(to raw: String) {
        var label = expand(raw).trimmingQuotes()
        if label.hasPrefix("*") { label.removeFirst() }
        label = label.lowercased()
        if let destination = labels[label] {
            pc = destination
        } else {
            warnOnce("missing:\(label)")
        }
    }

    private func appendText(_ raw: String) {
        let parsed = ScriptSyntax.dialogue(from: raw)
        if let speaker = parsed.speaker { snapshot.speaker = speaker }
        if snapshot.text.isEmpty {
            snapshot.text = parsed.body
        } else if snapshot.text.hasSuffix("\n") {
            snapshot.text += parsed.body
        } else {
            snapshot.text += parsed.body
        }
    }

    private func recordLog() {
        let text = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if snapshot.log.last?.text == text && snapshot.log.last?.speaker == snapshot.speaker { return }
        logID += 1
        snapshot.log.append(LogLine(id: logID, speaker: snapshot.speaker, text: text))
        if snapshot.log.count > 200 { snapshot.log.removeFirst(snapshot.log.count - 200) }
    }

    private func applyImage(_ name: String?, asBackground: Bool) {
        guard let name, !name.isEmpty else { return }
        let url = index.resolve(name)
        if asBackground {
            snapshot.backgroundName = name
            snapshot.backgroundPath = url?.path
            if url == nil { snapshot.backgroundColor = .black }
        }
        if url == nil { warnOnce("asset:\(name)") }
    }

    private func upsertSprite(id: Int, name: String, anchor: SpriteAnchor, x: Double, y: Double) {
        let path = index.resolve(name)?.path
        if path == nil { warnOnce("asset:\(name)") }
        let sprite = StageSprite(id: id, imageName: name, path: path, anchor: anchor, x: x, y: y, hidden: false)
        if let index = snapshot.sprites.firstIndex(where: { $0.id == id }) {
            snapshot.sprites[index] = sprite
        } else {
            snapshot.sprites.append(sprite)
        }
    }

    private func playMusic(_ name: String) {
        let cleaned = name.trimmingQuotes()
        guard !cleaned.isEmpty else { return }
        snapshot.musicName = cleaned
        snapshot.musicPath = index.resolve(cleaned)?.path
        if snapshot.musicPath == nil { warnOnce("audio:\(cleaned)") }
    }

    private func playEffect(_ name: String) {
        let cleaned = name.trimmingQuotes()
        snapshot.effectPath = index.resolve(cleaned)?.path
        if snapshot.effectPath == nil { warnOnce("audio:\(cleaned)") }
    }

    private func expand(_ token: String) -> String {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") || trimmed.hasPrefix("'") { return trimmed.trimmingQuotes() }
        if let alias = strAlias[trimmed.trimmingQuotes()] { return alias }
        if trimmed.hasPrefix("$") { return strs[trimmed] ?? "" }
        if trimmed.hasPrefix("%") { return String(ints[trimmed] ?? 0) }
        return trimmed.trimmingQuotes()
    }

    private func intKey(_ token: String) -> String {
        let trimmed = token.trimmingQuotes()
        if trimmed.hasPrefix("%") { return trimmed }
        if let number = numAlias[trimmed] { return "%\(number)" }
        return trimmed
    }

    private func intValue(_ token: String) -> Int? {
        let expanded = expand(token)
        if let value = Int(expanded) { return value }
        if let value = ints[intKey(token)] { return value }
        if expanded.hasPrefix("%"), let value = ints[expanded] { return value }
        return nil
    }

    private func anchorFor(_ place: String) -> SpriteAnchor {
        switch place {
        case "l", "left", "0": return .left
        case "r", "right", "2": return .right
        default: return .center
        }
    }

    private func warnOnce(_ key: String) {
        guard warned.insert(key).inserted, snapshot.warnings.count < 24 else { return }
        if key.hasPrefix("asset:") {
            snapshot.warnings.append("找不到素材 \(key.dropFirst(6))")
        } else if key.hasPrefix("audio:") {
            snapshot.warnings.append("找不到音频 \(key.dropFirst(6))")
        } else if key.hasPrefix("missing:") {
            snapshot.warnings.append("找不到标签 *\(key.dropFirst(8))")
        } else {
            snapshot.warnings.append("已跳过指令 \(key)")
        }
    }

    private enum Flow { case `continue`, yield }
    private enum WaitMark { case at, backslash, slash }
    private enum Stmt {
        case label(String)
        case command(String, String)
        case text(String)
        case wait(WaitMark)
    }

    private enum Parser {
        static let commands: Set<String> = [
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
            var statements: [Stmt] = []
            var labels: [String: Int] = [:]
            for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = String(rawLine).trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix(";") { continue }
                if line.hasPrefix("*") {
                    let name = line.dropFirst().split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    labels[name.lowercased()] = statements.count
                    statements.append(.label(name))
                    continue
                }
                parseMixed(line, into: &statements)
            }
            return (statements, labels)
        }

        private static func parseMixed(_ line: String, into statements: inout [Stmt]) {
            var rest = line
            if let command = leadingCommand(rest) {
                let textStart = rest.firstIndex(where: { "「【".contains($0) })
                let commandPart = textStart.map { String(rest[..<$0]) } ?? rest
                let pieces = commandPart.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
                statements.append(.command(command, pieces.count > 1 ? pieces[1] : ""))
                if let textStart {
                    rest = String(rest[textStart...])
                } else {
                    return
                }
            }
            appendText(rest, into: &statements)
        }

        private static func leadingCommand(_ line: String) -> String? {
            let token = line.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
            let bare = token.split(separator: ",").first.map(String.init) ?? token
            guard commands.contains(bare) else { return nil }
            if line.contains("「") || line.contains("【") {
                let prefix = line.split(whereSeparator: { "「【".contains($0) }).first.map(String.init) ?? ""
                guard prefix.lowercased().hasPrefix(bare) else { return nil }
            }
            return bare
        }

        private static func appendText(_ text: String, into statements: inout [Stmt]) {
            var buffer = ""
            for character in text {
                switch character {
                case "@":
                    if !buffer.isEmpty { statements.append(.text(buffer)); buffer = "" }
                    statements.append(.wait(.at))
                case "\\":
                    if !buffer.isEmpty { statements.append(.text(buffer)); buffer = "" }
                    statements.append(.wait(.backslash))
                case "/":
                    if !buffer.isEmpty { statements.append(.text(buffer)); buffer = "" }
                    statements.append(.wait(.slash))
                default:
                    buffer.append(character)
                }
            }
            if !buffer.isEmpty { statements.append(.text(buffer)) }
        }
    }
}

private enum IfParser {
    struct Parsed { var left: String; var op: String; var right: String; var rest: String }

    static func parse(_ text: String) -> Parsed? {
        let operators = ["==", "!=", "<>", ">=", "<=", "=", ">", "<"]
        var quote: Character?
        let chars = Array(text)
        for index in chars.indices {
            let character = chars[index]
            if let active = quote {
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                continue
            }
            for op in operators where text[text.index(text.startIndex, offsetBy: index)...].hasPrefix(op) {
                let left = String(chars[..<index]).trimmingCharacters(in: .whitespaces)
                guard !left.isEmpty else { continue }
                let remainder = String(chars[(index + op.count)...])
                let pair = splitOperand(remainder)
                return Parsed(left: left, op: op, right: pair.operand, rest: pair.rest)
            }
        }
        return nil
    }

    private static func splitOperand(_ text: String) -> (operand: String, rest: String) {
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
            }
            index = text.index(after: index)
        }
        return (text.trimmingCharacters(in: .whitespaces), "")
    }
}
