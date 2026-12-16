import Foundation

public enum PackageInspector {
    public static func probe(root: URL) -> PackageProbe {
        let folderTitle = cleanedTitle(root.lastPathComponent)
        let index = AssetIndex(root: root)
        var markers: [String] = []
        var score = 0
        let onsMarkers = ["0.txt", "00.txt", "nscript.dat", "arc.sar", "arc.nsa", "arc1.nsa", "ons.cfg"]
        for name in onsMarkers where index.resolve(name) != nil {
            markers.append(name)
            score += name.hasSuffix(".txt") || name == "nscript.dat" ? 12 : 8
        }
        if index.archiveNames.contains(where: { $0.lowercased().hasSuffix(".nsa") || $0.lowercased().hasSuffix(".sar") }) {
            score += 6
            markers.append(contentsOf: index.archiveNames.filter { ["nsa", "sar", "ns2"].contains($0.split(separator: ".").last?.lowercased() ?? "") })
        }
        let xp3s = index.archiveNames.filter { $0.lowercased().hasSuffix(".xp3") }
        if !xp3s.isEmpty {
            markers.append(contentsOf: xp3s)
            score += 10
        }
        for name in ["startup.tjs", "data/startup.tjs"] where index.resolve(name) != nil {
            markers.append(name)
            score += 12
        }
        let onsScript = ScriptDiscovery.onsName(in: index)
        let kagScript = ScriptDiscovery.kagName(in: index)
        if kagScript != nil { score += 8 }
        let engine: EngineKind
        if onsScript != nil && kagScript == nil && xp3s.isEmpty {
            engine = .ons
        } else if (kagScript != nil || !xp3s.isEmpty) && onsScript == nil {
            engine = .krkr
        } else if onsScript != nil && (kagScript != nil || !xp3s.isEmpty) {
            engine = scoreKRKR(index) > scoreONS(index) ? .krkr : .ons
        } else if score >= 8 {
            engine = xp3s.isEmpty ? .ons : .krkr
        } else {
            engine = .unknown
        }
        let script = engine == .krkr ? kagScript : onsScript
        var title = folderTitle
        if let script, let text = index.readText(script, maxBytes: 80_000) {
            if let found = caption(in: text) ?? kagTitle(in: text) { title = found }
        }
        if title == folderTitle {
            for name in ["startup.tjs", "Config.tjs"] {
                if let text = index.readText(name, maxBytes: 80_000), let found = kagTitle(in: text) {
                    title = found
                    break
                }
            }
        }
        let canLaunch = script != nil
        let note = launchNote(engine: engine, script: script, archives: index.archiveNames, markers: markers)
        return PackageProbe(
            engine: engine,
            title: title.isEmpty ? "未命名游戏" : title,
            markers: Array(NSOrderedSet(array: markers)) as? [String] ?? markers,
            scriptName: script,
            archiveNames: index.archiveNames,
            canLaunch: canLaunch,
            note: note,
            score: score
        )
    }

    public static func candidateRoots(in root: URL) -> [URL] {
        var found: [URL] = []
        if probe(root: root).score >= 8 { found.append(root) }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return found.isEmpty ? [root] : found
        }
        for case let url as URL in enumerator {
            if url.lastPathComponent == "__MACOSX" || url.lastPathComponent == ".eki-cache" {
                enumerator.skipDescendants()
                continue
            }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            guard isDirectory else { continue }
            if probe(root: url).score >= 8 { found.append(url) }
        }
        let leaves = found.filter { candidate in
            !found.contains { other in Self.isAncestor(candidate, of: other) }
        }
        return leaves.isEmpty ? [root] : leaves
    }

    private static func isAncestor(_ ancestor: URL, of descendant: URL) -> Bool {
        let parent = ancestor.resolvingSymlinksInPath().standardizedFileURL.path
        let child = descendant.resolvingSymlinksInPath().standardizedFileURL.path
        return child != parent && child.hasPrefix(parent + "/")
    }

    static func cleanedTitle(_ raw: String) -> String {
        var title = raw.replacingOccurrences(of: "_", with: " ")
        title = title.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func scoreONS(_ index: AssetIndex) -> Int {
        (index.resolve("0.txt") == nil ? 0 : 20) + (index.resolve("arc.nsa") == nil ? 0 : 8)
    }

    private static func scoreKRKR(_ index: AssetIndex) -> Int {
        (index.resolve("startup.tjs") == nil ? 0 : 20) + index.archiveNames.filter { $0.lowercased().hasSuffix(".xp3") }.count * 8
    }

    private static func caption(in text: String) -> String? {
        let patterns = [#"(?im)^\s*caption\s+\"([^\"]+)\""#, #"(?im)^\s*caption\s+([^\s;]+)"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1, let swift = Range(match.range(at: 1), in: text) else { continue }
            let value = String(text[swift]).trimmingQuotes()
            if !value.isEmpty { return value }
        }
        return nil
    }

    private static func kagTitle(in text: String) -> String? {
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
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    private static func launchNote(engine: EngineKind, script: String?, archives: [String], markers: [String]) -> String {
        switch engine {
        case .ons where script != nil:
            return "可以运行。已读取明文脚本 \(script!)。点击封面即开始。存档、视频和部分特效指令会被跳过。"
        case .krkr where script != nil:
            return "可以运行。已读取 KAG 脚本 \(script!)。未加密的背景、立绘和文本会显示；TJS 插件和视频不能执行。"
        case .ons:
            let encrypted = archives.contains { $0.hasSuffix("___") }
            if encrypted { return "已识别为 ONScripter，但封包使用了密钥加密（.___），绘匣不能通用解密。" }
            if markers.contains("nscript.dat") { return "已识别为 ONScripter，但只有二进制 nscript.dat，没有明文 0.txt。" }
            return "已识别为 ONScripter，但没有找到可执行的明文脚本。"
        case .krkr:
            if !archives.isEmpty { return "已识别为 Kirikiri。XP3 已读取，但脚本被游戏专用加密保护，或包内没有明文 .ks。绘匣不能通用解密。" }
            return "已识别为 Kirikiri，但没有找到可执行的明文脚本。"
        case .unknown:
            return "没有找到 KRKR 或 ONS 的游戏标记。"
        }
    }
}
