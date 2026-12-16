// 判断一个目录是 ONS 还是 KRKR，并抽出标题、明文脚本、封包名。
// 主分：0.txt/00.txt/nscript.dat 各 +12；arc.sar/arc.nsa/arc1.nsa/ons.cfg 各 +8；另有 .nsa 或 .sar 再 +6。
// .xp3 只要出现就 +10（不是每个包 +10）；startup.tjs、data/startup.tjs 各 +12；找到 .ks 再 +8。候选根要求 score >= 8。
import Foundation

public enum PackageInspector { // 只读探测，不复制文件、不写 library.json
    public static func probe(root: URL) -> PackageProbe { // 扫 root，按标记分和脚本有无决定引擎；有明文脚本才 canLaunch
        let folderTitle = cleanedTitle(root.lastPathComponent) // 下划线变空格，脚本里没有标题时用它
        let index = AssetIndex(root: root)
        var markers: [String] = []
        var score = 0
        let onsMarkers = ["0.txt", "00.txt", "nscript.dat", "arc.sar", "arc.nsa", "arc1.nsa", "ons.cfg"]
        for name in onsMarkers where index.resolve(name) != nil {
            markers.append(name)
            score += name.hasSuffix(".txt") || name == "nscript.dat" ? 12 : 8 // 脚本 +12，封包和 ons.cfg +8
        }
        if index.archiveNames.contains(where: { $0.lowercased().hasSuffix(".nsa") || $0.lowercased().hasSuffix(".sar") }) {
            score += 6 // 任意 .nsa/.sar 再加 6，和上面 arc.nsa 的 +8 可以叠
            markers.append(contentsOf: index.archiveNames.filter { ["nsa", "sar", "ns2"].contains($0.split(separator: ".").last?.lowercased() ?? "") }) // 补上 nsa/sar/ns2 文件名
        }
        let allArchiveNames = Array(Set(index.archiveNames + index.looseArchiveNames)) // 解不开索引的 xp3 也算
        let xp3s = allArchiveNames.filter { $0.lowercased().hasSuffix(".xp3") }
        if !xp3s.isEmpty {
            markers.append(contentsOf: xp3s)
            score += 10 // 有 xp3 只加一次 10，不管有几个包
        }
        for name in ["startup.tjs", "data/startup.tjs"] where index.resolve(name) != nil {
            markers.append(name)
            score += 12 // 两个都在就加两次
        }
        let onsScript = ScriptDiscovery.onsName(in: index) // 0.txt / 00.txt / 可读的 nscript.dat / nscript.txt / scenario.txt
        let kagScript = ScriptDiscovery.kagName(in: index) // startup.tjs 点名的 .ks，或 first.ks 等
        if kagScript != nil { score += 8 }
        let engine: EngineKind
        if onsScript != nil && kagScript == nil && xp3s.isEmpty {
            engine = .ons // 只有 ONS 脚本，没有 ks 也没有 xp3
        } else if (kagScript != nil || !xp3s.isEmpty) && onsScript == nil {
            engine = .krkr // 有 ks 或 xp3，且没有 ONS 脚本
        } else if onsScript != nil && (kagScript != nil || !xp3s.isEmpty) {
            engine = scoreKRKR(index) > scoreONS(index) ? .krkr : .ons // 两边都有：KRKR 分更高才判 KRKR，相等判 ONS
        } else if score >= 8 {
            engine = xp3s.isEmpty ? .ons : .krkr // 没有明文脚本，但标记分够 8：没 xp3 当 ONS，有 xp3 当 KRKR
        } else {
            engine = .unknown // 没脚本、没 xp3，且 score < 8
        }
        let script = engine == .krkr ? kagScript : onsScript // .unknown 也取 onsScript，通常是 nil
        var title = folderTitle
        if let script, let text = index.readText(script, maxBytes: 80_000) {
            if let found = caption(in: text) ?? kagTitle(in: text) { title = found } // 先找 ONS 的 caption，再找 KAG 的 title
        }
        if title == folderTitle {
            for name in ["startup.tjs", "Config.tjs"] { // 脚本里没有标题时，再看这两个配置，最多读 80000 字节
                if let text = index.readText(name, maxBytes: 80_000), let found = kagTitle(in: text) {
                    title = found
                    break // 找到就停，不让后面的文件覆盖
                }
            }
        }
        let canLaunch = script != nil // 有脚本名才能跑；二进制 nscript.dat 读不出文本时这里是 false
        let note = launchNote(engine: engine, script: script, archives: allArchiveNames, markers: markers)
        return PackageProbe(
            engine: engine,
            title: title.isEmpty ? "未命名游戏" : title, // 文件夹名清洗后仍是空串才用这个
            markers: Array(NSOrderedSet(array: markers)) as? [String] ?? markers, // 按出现顺序去重
            scriptName: script,
            archiveNames: allArchiveNames,
            canLaunch: canLaunch,
            note: note,
            score: score
        )
    }

    // 只数这一层直接包含的文件，不建 AssetIndex、不递归。
    // 大游戏动辄上万个文件，用完整 probe 给每个子目录打分会在后台跑很久，界面看起来就像卡死。
    public static func quickScore(_ root: URL) -> Int {
        // 只取文件名，不再为每个条目查一次 isDirectory：几千个文件时这一步能从秒级降到毫秒级。
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return 0
        }
        var score = 0
        for rawName in names {
            if rawName.hasPrefix(".") { continue } // 跳过 .DS_Store 之类
            let name = rawName.lowercased()
            if ["0.txt", "00.txt", "nscript.dat", "nscript.txt", "scenario.txt"].contains(name) {
                score += 12 // 明文 ONS 脚本：最强信号
            } else if name == "ons.cfg" {
                score += 8
            } else if name == "startup.tjs" || name == "config.tjs" {
                score += 12 // Kirikiri 配置
            } else if name.hasSuffix(".xp3") {
                score += 10
            } else if name.hasSuffix(".ks") {
                score += 8 // KAG 剧本
            } else if name == "arc.sar" || name == "arc.nsa" || (name.hasPrefix("arc") && name.hasSuffix(".nsa")) {
                score += 6
            }
        }
        return score
    }

    public static func candidateRoots(in root: URL) -> [URL] {
        // 游戏包经常是「压缩包 → 游戏名 → 游戏名 v1.0 → 本体」这种多层嵌套，
        // 中间那层还常带点（v1.0 / 1.01版），所以这里必须：
        // 1) 一视同仁地进入所有子目录，不按名字里有没有点来猜；
        // 2) 允许往下六七层，而不是三层；
        // 3) 设一个条目上限，避免坏包把整个目录树扫穿。
        var found: [URL] = []
        var visited = 0
        let limit = 60_000
        func walk(_ dir: URL, depth: Int) {
            guard visited < limit else { return }
            if quickScore(dir) >= 8 { found.append(dir) }
            guard depth < 6 else { return } // 最多六层，正常游戏不会更深
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names {
                visited += 1
                if visited >= limit { return }
                if name.hasPrefix(".") || name == "__MACOSX" || name == "eki-cache" { continue }
                let child = dir.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: child.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                    continue // 文件：quickScore 已经按名字打过分了，不再逐个 stat
                }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        let leaves = found.filter { candidate in
            !found.contains { other in Self.isAncestor(candidate, of: other) }
        }
        return leaves.isEmpty ? [root] : leaves
    }

    // 宽松识别：只要看得见 ONS / Kirikiri 的痕迹就当作游戏，哪怕分数不到 8。
    // 这样「只有加密 nscript.___ + arc.nsa」或「脚本藏得很深」的包也会出现在书架上，
    // 而不是被一句「没有找到游戏标记」丢掉。
    public static func looseProbe(root: URL) -> PackageProbe? {
        let index = AssetIndex(root: root)
        let archives = Array(Set(index.archiveNames + index.looseArchiveNames))
        let hasXP3 = archives.contains { $0.lowercased().hasSuffix(".xp3") }
        let hasNSA = archives.contains { let name = $0.lowercased(); return name.hasSuffix(".nsa") || name.hasSuffix(".sar") || name.hasSuffix(".ns2") || name.hasSuffix(".___") }
        let hasTJS = index.resolve("startup.tjs") != nil || index.looseFileNames.contains { $0.hasSuffix("startup.tjs") }
        let hasNScript = index.looseFileNames.contains { $0.hasSuffix("nscript.___") || $0.hasSuffix("nscript.dat") }
        let onsScript = ScriptDiscovery.onsName(in: index)
        let kagScript = ScriptDiscovery.kagName(in: index)
        guard hasXP3 || hasNSA || hasTJS || hasNScript || onsScript != nil || kagScript != nil else {
            return nil // 真的没有任何游戏痕迹
        }
        let engine: EngineKind = (hasXP3 || hasTJS || kagScript != nil) ? .krkr : .ons
        let script = engine == .krkr ? kagScript : onsScript
        var title = cleanedTitle(root.lastPathComponent)
        if let script, let text = index.readText(script, maxBytes: 80_000), let found = caption(in: text) ?? kagTitle(in: text) {
            title = found
        }
        let note: String
        if script != nil {
            note = "可以运行。已读取明文脚本 \(script!)。"
        } else if hasNSA || hasNScript {
            note = "已识别为 ONScripter 数据包，但没有明文 0.txt，暂不能直接运行。包已在书架，方便你确认解压是否正确。"
        } else if hasXP3 {
            note = "已识别为 Kirikiri 游戏（\(archives.filter { $0.lowercased().hasSuffix(".xp3") }.joined(separator: "、"))）。封包索引被游戏自己的插件加密，暂时不能直接运行，但解压结果是正确的。"
        } else {
            note = "已识别到游戏文件，但没有可执行的明文脚本。"
        }
        return PackageProbe(
            engine: engine,
            title: title.isEmpty ? cleanedTitle(root.lastPathComponent) : title,
            markers: Array(NSOrderedSet(array: archives + [hasTJS ? "startup.tjs" : ""].filter { !$0.isEmpty })) as? [String] ?? archives,
            scriptName: script,
            archiveNames: archives,
            canLaunch: script != nil,
            note: note,
            score: 6
        )
    }

    private static func isAncestor(_ ancestor: URL, of descendant: URL) -> Bool { // 解析符号链接后，descendant 的路径以 ancestor/ 开头才算祖先
        let parent = ancestor.resolvingSymlinksInPath().standardizedFileURL.path
        let child = descendant.resolvingSymlinksInPath().standardizedFileURL.path
        return child != parent && child.hasPrefix(parent + "/") // 目录自己不是自己的祖先
    }

    static func cleanedTitle(_ raw: String) -> String { // 文件夹名转显示标题：下划线改空格，连续空白压成一个，再去掉首尾空白
        var title = raw.replacingOccurrences(of: "_", with: " ")
        title = title.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func scoreONS(_ index: AssetIndex) -> Int { // 两边标记同时出现时的 ONS 分：有 0.txt +20，有 arc.nsa +8
        (index.resolve("0.txt") == nil ? 0 : 20) + (index.resolve("arc.nsa") == nil ? 0 : 8)
    }

    private static func scoreKRKR(_ index: AssetIndex) -> Int { // 两边标记同时出现时的 KRKR 分：有 startup.tjs +20，每个 .xp3 +8
        (index.resolve("startup.tjs") == nil ? 0 : 20) + index.archiveNames.filter { $0.lowercased().hasSuffix(".xp3") }.count * 8
    }

    private static func caption(in text: String) -> String? { // 从 ONS 脚本抽标题：caption "夜灯" 或 caption 夜灯
        let patterns = [#"(?im)^\s*caption\s+\"([^\"]+)\""#, #"(?im)^\s*caption\s+([^\s;]+)"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1, let swift = Range(match.range(at: 1), in: text) else { continue }
            let value = String(text[swift]).trimmingQuotes()
            if !value.isEmpty { return value } // 空 caption 不当标题，试下一条模式
        }
        return nil
    }

    private static func kagTitle(in text: String) -> String? { // 从 KAG/TJS 抽标题：title="..."、[title name="..."]、System.title="..."
        let patterns = [
            #"(?i)title\s*=\s*\"([^\"]+)\""#,
            #"(?i)\[title\s+name=\"([^\"]+)\""#,
            #"(?i)System\.title\s*=\s*\"([^\"]+)\""#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1, let swift = Range(match.range(at: 1), in: text) {
                let value = String(text[swift]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value } // 例：[title name="夜灯"] 得到 夜灯
            }
        }
        return nil
    }

    private static func launchNote(engine: EngineKind, script: String?, archives: [String], markers: [String]) -> String { // 按引擎和有没有明文脚本，生成书架上的那句说明
        switch engine {
        case .ons where script != nil: // 有 ONS 明文脚本
            return "可以运行。已读取明文脚本 \(script!)。点击封面即开始。存档、视频和部分特效指令会被跳过。"
        case .krkr where script != nil: // 有 .ks
            return "可以运行。已读取 KAG 脚本 \(script!)。未加密的背景、立绘和文本会显示；TJS 插件和视频不能执行。"
        case .ons: // 判成 ONS，但 script == nil
            let encrypted = archives.contains { $0.hasSuffix("___") } // 文件名以 ___ 结尾，视为带密钥的封包
            if encrypted { return "已识别为 ONScripter，但封包使用了密钥加密（.___），绘匣不能通用解密。" }
            if markers.contains("nscript.dat") { return "已识别为 ONScripter，但只有二进制 nscript.dat，没有明文 0.txt。" }
            return "已识别为 ONScripter，但没有找到可执行的明文脚本。"
        case .krkr: // 判成 KRKR，但没有 .ks
            if !archives.isEmpty { return "已识别为 Kirikiri。XP3 已读取，但脚本被游戏专用加密保护，或包内没有明文 .ks。绘匣不能通用解密。" }
            return "已识别为 Kirikiri，但没有找到可执行的明文脚本。"
        case .unknown:
            return "没有找到 KRKR 或 ONS 的游戏标记。"
        }
    }
}
