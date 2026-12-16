import Foundation

final class KAGEngine: ScenarioEngine {
    private let index: AssetIndex
    private var files: [String: ParsedFile] = [:]
    private var script = ""
    private var statements: [Stmt] = []
    private var pc = 0
    private var stack: [ReturnPoint] = []
    private var macros: [String: [Stmt]] = [:]
    private var characters: [String: String] = [:]
    private var skipDepth = 0
    private var skippingElse = false
    private var pendingClear = false
    private var linkTarget: String?
    private var linkCall = false
    private var linkBuffer = ""
    private var logID = 0
    private var choiceID = 0
    private var warned: Set<String> = []
    private(set) var snapshot: StageSnapshot

    init(index: AssetIndex, script: String?) {
        self.index = index
        let resolved = script.flatMap { index.resolve($0) == nil ? nil : $0 } ?? ScriptDiscovery.kagName(in: index)
        if let resolved, index.resolve(resolved) != nil {
            snapshot = StageSnapshot.blocked("")
            snapshot.waiting = .click
            snapshot.blockedReason = nil
            snapshot.backgroundColor = .black
            load(resolved, jump: nil, resetPC: true)
        } else {
            snapshot = .blocked("没有找到可执行的明文 KAG 脚本。加密 XP3 里的剧本需要每个游戏自己的解密插件，绘匣不能通用解密。")
        }
    }

    func start(bookmark: Data?) {
        guard snapshot.blockedReason == nil || !statements.isEmpty else { return }
        if snapshot.blockedReason != nil && statements.isEmpty { return }
        if let bookmark, let saved = EngineIO.decode(bookmark, kind: "kag") {
            load(saved.script, jump: nil, resetPC: true)
            pc = min(max(0, saved.line), statements.count)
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
            pendingClear = false
        }
        snapshot.choices = []
        pump()
    }

    func choose(_ id: Int) {
        guard let choice = snapshot.choices.first(where: { $0.id == id }) else { return }
        snapshot.choices = []
        snapshot.text = ""
        snapshot.speaker = nil
        if choice.call { stack.append(ReturnPoint(script: script, line: pc)) }
        jump(target: choice.target, storage: nil)
        pump()
    }

    func resumeTimer() {
        guard case .time = snapshot.waiting else { return }
        pump()
    }

    func makeBookmark() -> Data? {
        guard !script.isEmpty, snapshot.blockedReason == nil else { return nil }
        return EngineIO.encode(EngineBookmark(
            kind: "kag",
            script: script,
            line: pc,
            stack: stack.map(\.line),
            ints: [:],
            strs: [:],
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
        case .text(let text):
            if skippingElse || skipDepth > 0 { return .continue }
            if linkTarget != nil {
                linkBuffer += text
                return .continue
            }
            appendText(text)
            return .continue
        case .newline:
            if skippingElse || skipDepth > 0 || linkTarget != nil { return .continue }
            if !snapshot.text.isEmpty, !snapshot.text.hasSuffix("\n") { snapshot.text += "\n" }
            return .continue
        case .wait(let clear):
            if skippingElse || skipDepth > 0 { return .continue }
            recordLog()
            pendingClear = clear
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            return .yield
        case .tag(let name, let attrs):
            return tag(name, attrs)
        }
    }

    private func tag(_ name: String, _ attrs: [String: String]) -> Flow {
        let key = name.lowercased()
        if key == "if" || key == "ifdef" || key == "ifexp" {
            skipDepth += 1
            skippingElse = true
            return .continue
        }
        if key == "else" || key == "elsif" || key == "elif" {
            if skipDepth == 1 && skippingElse {
                skippingElse = false
                skipDepth = 0
            } else if skipDepth == 0 {
                skipDepth = 1
                skippingElse = true
            }
            return .continue
        }
        if key == "endif" {
            if skipDepth > 0 { skipDepth -= 1 }
            if skipDepth == 0 { skippingElse = false }
            return .continue
        }
        if skippingElse || skipDepth > 0 { return .continue }
        if key == "macro" {
            return .continue
        }
        if let body = macros[key] {
            statements.insert(contentsOf: body, at: pc)
            return .continue
        }
        switch key {
        case "bg", "cg", "image", "fg":
            let storage = attrs["storage"] ?? attrs["file"] ?? attrs["_0"] ?? ""
            if key == "image" || key == "fg" {
                let layer = Int(attrs["layer"] ?? "0") ?? 0
                let x = Double(attrs["left"] ?? attrs["x"] ?? "0") ?? 0
                let y = Double(attrs["top"] ?? attrs["y"] ?? "0") ?? 0
                upsert(id: layer, name: storage, anchor: .absolute, x: x / 800, y: y / 600)
            } else {
                applyImage(storage, asBackground: true)
            }
        case "freeimage", "layopt":
            if let layer = Int(attrs["layer"] ?? attrs["_0"] ?? "") {
                snapshot.sprites.removeAll { $0.id == layer }
            }
        case "chara_new", "chara":
            if let name = attrs["name"], let storage = attrs["storage"] { characters[name] = storage }
        case "chara_show":
            let name = attrs["name"] ?? ""
            let storage = characters[name] ?? name
            upsert(id: stableID(name), name: storage, anchor: .center, x: 0.5, y: 1)
        case "chara_hide", "chara_delete":
            let name = attrs["name"] ?? ""
            snapshot.sprites.removeAll { $0.id == stableID(name) }
        case "playbgm", "bgm", "fadeinbgm":
            if let storage = attrs["storage"] ?? attrs["file"] { playMusic(storage) }
        case "stopbgm", "fadeoutbgm", "bgmstop":
            snapshot.musicName = nil
            snapshot.musicPath = nil
        case "playse", "se", "dwave":
            if let storage = attrs["storage"] ?? attrs["file"] ?? attrs["_0"] {
                snapshot.effectPath = index.resolve(storage)?.path
                if snapshot.effectPath == nil { warn("audio:\(storage)") }
            }
        case "wait", "delay", "waittimer":
            let ms = Int(attrs["time"] ?? attrs["_0"] ?? "0") ?? 0
            snapshot.waiting = .time(milliseconds: max(0, ms))
            return .yield
        case "l", "ct":
            recordLog()
            pendingClear = false
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            return .yield
        case "p", "pg":
            recordLog()
            pendingClear = true
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            return .yield
        case "r", "lr":
            if key == "lr" {
                recordLog()
                snapshot.waiting = .click
                pendingClear = false
                return .yield
            }
            if !snapshot.text.isEmpty { snapshot.text += "\n" }
        case "cm", "er":
            snapshot.text = ""
            snapshot.speaker = nil
        case "s":
            recordLog()
            snapshot.waiting = snapshot.choices.isEmpty ? .click : .choice
            return .yield
        case "link", "button":
            linkTarget = attrs["target"] ?? attrs["storage"]
            linkCall = key == "button" ? false : (attrs["call"] == "true")
            linkBuffer = attrs["text"] ?? attrs["graphic"] ?? ""
            if key == "button" {
                finishLink()
            }
        case "endlink":
            finishLink()
        case "jump", "call", "buttonjump":
            if key == "call" { stack.append(ReturnPoint(script: script, line: pc)) }
            jump(target: attrs["target"], storage: attrs["storage"])
        case "return":
            if let point = stack.popLast() {
                load(point.script, jump: nil, resetPC: true)
                pc = point.line
            }
        case "title":
            if let name = attrs["name"] ?? attrs["_0"], !name.isEmpty { snapshot.title = name }
        case "iscript", "endscript", "emb", "font", "style", "position", "nowait", "endnowait", "quake":
            break
        default:
            warn(key)
        }
        return .continue
    }

    private func finishLink() {
        let title = linkBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if let target = linkTarget, !title.isEmpty {
            choiceID += 1
            snapshot.choices.append(StageChoice(id: choiceID, title: title, target: target, call: linkCall))
        }
        linkTarget = nil
        linkBuffer = ""
    }

    private func jump(target: String?, storage: String?) {
        if let storage, !storage.isEmpty, storage.lowercased() != script.lowercased() {
            load(storage, jump: target, resetPC: true)
            return
        }
        guard var label = target?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return }
        if label.hasPrefix("*") { label.removeFirst() }
        if let destination = files[script]?.labels[label.lowercased()] {
            pc = destination
        } else {
            warn("missing:\(label)")
        }
    }

    private func load(_ name: String, jump: String?, resetPC: Bool) {
        let resolvedName = name.replacingOccurrences(of: "\\", with: "/")
        if files[resolvedName] == nil {
            guard let text = index.readText(resolvedName) else {
                warn("missing:\(resolvedName)")
                return
            }
            files[resolvedName] = Parser.parse(text, macros: &macros)
        }
        script = resolvedName
        statements = files[resolvedName]?.statements ?? []
        if let jump {
            var label = jump
            if label.hasPrefix("*") { label.removeFirst() }
            pc = files[resolvedName]?.labels[label.lowercased()] ?? 0
        } else if resetPC {
            pc = 0
        }
        snapshot.blockedReason = nil
    }

    private func appendText(_ raw: String) {
        let parsed = ScriptSyntax.dialogue(from: raw)
        if let speaker = parsed.speaker { snapshot.speaker = speaker }
        snapshot.text += parsed.body
    }

    private func recordLog() {
        let text = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if snapshot.log.last?.text == text { return }
        logID += 1
        snapshot.log.append(LogLine(id: logID, speaker: snapshot.speaker, text: text))
        if snapshot.log.count > 200 { snapshot.log.removeFirst(snapshot.log.count - 200) }
    }

    private func applyImage(_ name: String?, asBackground: Bool) {
        guard let name, !name.isEmpty else { return }
        let url = index.resolve(name)
        snapshot.backgroundName = name
        snapshot.backgroundPath = url?.path
        if url == nil {
            if let color = ScriptSyntax.color(name) { snapshot.backgroundColor = color }
            warn("asset:\(name)")
        }
    }

    private func upsert(id: Int, name: String, anchor: SpriteAnchor, x: Double, y: Double) {
        guard !name.isEmpty else { return }
        let path = index.resolve(name)?.path
        if path == nil { warn("asset:\(name)") }
        let sprite = StageSprite(id: id, imageName: name, path: path, anchor: anchor, x: x, y: y, hidden: false)
        if let index = snapshot.sprites.firstIndex(where: { $0.id == id }) {
            snapshot.sprites[index] = sprite
        } else {
            snapshot.sprites.append(sprite)
        }
    }

    private func playMusic(_ name: String) {
        snapshot.musicName = name
        snapshot.musicPath = index.resolve(name)?.path
        if snapshot.musicPath == nil { warn("audio:\(name)") }
    }

    private func stableID(_ name: String) -> Int {
        var hash = 0
        for scalar in name.unicodeScalars { hash = (hash &* 33 &+ Int(scalar.value)) % 50_000 }
        return 10_000 + hash
    }

    private func warn(_ key: String) {
        guard warned.insert(key).inserted, snapshot.warnings.count < 24 else { return }
        if key.hasPrefix("asset:") { snapshot.warnings.append("找不到素材 \(key.dropFirst(6))") }
        else if key.hasPrefix("audio:") { snapshot.warnings.append("找不到音频 \(key.dropFirst(6))") }
        else if key.hasPrefix("missing:") { snapshot.warnings.append("找不到 \(key.dropFirst(8))") }
        else if key.count > 1 { snapshot.warnings.append("已跳过指令 \(key)") }
    }

    private struct ReturnPoint { var script: String; var line: Int }
    private enum Flow { case `continue`, yield }
    private enum Stmt {
        case label(String)
        case tag(String, [String: String])
        case text(String)
        case newline
        case wait(Bool)
    }
    private struct ParsedFile { var statements: [Stmt]; var labels: [String: Int] }

    private enum Parser {
        static func parse(_ text: String, macros: inout [String: [Stmt]]) -> ParsedFile {
            var statements: [Stmt] = []
            var labels: [String: Int] = [:]
            var cursor = text.startIndex
            var lineStart = true
            var buffer = ""
            var macroName: String?
            var macroBody: [Stmt] = []
            func flush() {
                let value = buffer
                buffer = ""
                guard !value.isEmpty else { return }
                if macroName != nil { macroBody.append(.text(value)) }
                else { statements.append(.text(value)) }
            }
            while cursor < text.endIndex {
                let character = text[cursor]
                if lineStart {
                    var look = cursor
                    while look < text.endIndex, text[look] == " " || text[look] == "\t" { look = text.index(after: look) }
                    if look < text.endIndex, text[look] == ";" {
                        cursor = skipLine(text, look)
                        lineStart = true
                        continue
                    }
                    if look < text.endIndex, text[look] == "*" {
                        flush()
                        let labelStart = text.index(after: look)
                        var labelEnd = labelStart
                        while labelEnd < text.endIndex, text[labelEnd] != "\n", text[labelEnd] != "|", text[labelEnd] != " " {
                            labelEnd = text.index(after: labelEnd)
                        }
                        let label = String(text[labelStart..<labelEnd])
                        labels[label.lowercased()] = statements.count
                        statements.append(.label(label))
                        cursor = skipLine(text, labelEnd)
                        lineStart = true
                        continue
                    }
                    if look < text.endIndex, text[look] == "@" {
                        flush()
                        let parsed = readTag(text, text.index(after: look), stopAtNewline: true)
                        absorb(parsed.tag, into: &statements, macros: &macros, macroName: &macroName, macroBody: &macroBody)
                        cursor = parsed.end
                        lineStart = true
                        continue
                    }
                }
                if character == "[" {
                    flush()
                    let parsed = readTag(text, text.index(after: cursor), stopAtNewline: false)
                    absorb(parsed.tag, into: &statements, macros: &macros, macroName: &macroName, macroBody: &macroBody)
                    cursor = parsed.end
                    lineStart = cursor >= text.endIndex || text[text.index(before: min(cursor, text.endIndex))] == "\n"
                    continue
                }
                if character == "\n" {
                    lineStart = true
                    cursor = text.index(after: cursor)
                    continue
                }
                if character != "\r" { buffer.append(character) }
                lineStart = false
                cursor = text.index(after: cursor)
            }
            flush()
            return ParsedFile(statements: statements, labels: labels)
        }

        private static func absorb(_ tag: (String, [String: String])?, into statements: inout [Stmt], macros: inout [String: [Stmt]], macroName: inout String?, macroBody: inout [Stmt]) {
            guard let tag else { return }
            let name = tag.0.lowercased()
            if name == "macro", let macro = tag.1["name"] {
                macroName = macro.lowercased()
                macroBody = []
                return
            }
            if name == "endmacro", let macro = macroName {
                macros[macro] = macroBody
                macroName = nil
                macroBody = []
                return
            }
            let statement: Stmt
            switch name {
            case "r": statement = .newline
            case "l", "ct": statement = .wait(false)
            case "p", "pg": statement = .wait(true)
            default: statement = .tag(name, tag.1)
            }
            if macroName != nil { macroBody.append(statement) }
            else { statements.append(statement) }
        }

        private static func readTag(_ text: String, _ start: String.Index, stopAtNewline: Bool) -> (tag: (String, [String: String])?, end: String.Index) {
            var cursor = start
            var body = ""
            while cursor < text.endIndex {
                let character = text[cursor]
                if character == "]" && !stopAtNewline { cursor = text.index(after: cursor); break }
                if character == "\n" { break }
                body.append(character)
                cursor = text.index(after: cursor)
            }
            let pieces = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
            guard let name = pieces.first, !name.isEmpty else { return (nil, cursor) }
            let attrs = pieces.count > 1 ? ScriptSyntax.attributes(pieces[1]) : [:]
            return ((name, attrs), cursor)
        }

        private static func skipLine(_ text: String, _ start: String.Index) -> String.Index {
            var cursor = start
            while cursor < text.endIndex, text[cursor] != "\n" { cursor = text.index(after: cursor) }
            if cursor < text.endIndex { cursor = text.index(after: cursor) }
            return cursor
        }
    }
}

public enum EngineFactory {
    public static func make(directory: URL, engine: EngineKind, scriptName: String?) -> ScenarioEngine {
        let index = AssetIndex(root: directory)
        if engine == .krkr || scriptName?.lowercased().hasSuffix(".ks") == true {
            let script = scriptName ?? ScriptDiscovery.kagName(in: index)
            return KAGEngine(index: index, script: script)
        }
        let script = scriptName ?? ScriptDiscovery.onsName(in: index)
        return ONSEngine(index: index, script: script)
    }
}
