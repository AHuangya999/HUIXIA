// 按脚本里的文件名找图和脚本：先查已解出的散文件，没有再按需从封包解到 .eki-cache。
// 初始化只建封包目录，不把全部图片解出来，避免在 iPad 上一次性膨胀几 GB。
// 查找会补常见扩展名，并拒绝 `..` 与绝对路径，防止脚本引用写出游戏目录。
import Foundation

public final class AssetIndex { // 一个游戏目录的资源表：散文件 URL 和封包成员分开存，查找时先散文件
    public let root: URL
    public private(set) var archiveNames: [String] = [] // 成功读到目录的封包文件名，供界面显示
    // 目录里「看得见」的封包名，不管索引能不能解开。
    // 有些 Kirikiri 游戏的 xp3 索引被加密，解不出成员，但文件本身就是最可靠的「这是 KRKR 游戏」的证据。
    public private(set) var looseArchiveNames: [String] = []
    public private(set) var looseFileNames: [String] = []
    private var loose: [String: URL] = [:] // 小写相对路径或文件名 → 磁盘上的散文件
    private var members: [String: ArchiveMember] = [:] // 小写路径或文件名 → 封包成员；同名时保留先遇到的
    private let cache: URL // 按需解压的落点，不和游戏原文件混在一起

    public init(root: URL) { // 建索引：先扫散文件，再从中挑出封包读目录
        self.root = root
        self.cache = root.appendingPathComponent(".eki-cache", isDirectory: true) // 缓存目录名以点开头，扫描时会跳过
        indexLooseFiles()
        indexArchives() // 依赖 loose 里已经记下的封包路径
    }

    public func resolve(_ name: String) -> URL? { // 把脚本里的名字变成可读的文件 URL；封包成员会先解到缓存
        let cleaned = name.trimmingQuotes().replacingOccurrences(of: "\\", with: "/") // 去掉引号和 `:标签;`，反斜杠改成路径分隔
        if !cleaned.isEmpty, !cleaned.contains(".."), !cleaned.hasPrefix("/") { // 路径穿越检查：`..` 和绝对路径不直接拼到 root 上
            let direct = root.appendingPathComponent(cleaned)
            if FileManager.default.fileExists(atPath: direct.path) { return direct } // 磁盘上已有同名文件就不用查表
        }
        let keys = Self.keys(for: name) // 原名、纯文件名，以及没写扩展名时补上的 png/ks 等
        for key in keys {
            if let url = loose[key], FileManager.default.fileExists(atPath: url.path) { return url } // 散文件优先于封包，汉化补丁可以盖住封包内原文件
        }
        for key in keys {
            if let member = members[key] {
                return extract(member) // 按需解压：只有脚本真的引用到才解这一份
            }
        }
        return nil
    }

    public func readText(_ name: String, maxBytes: Int = 8_000_000) -> String? { // 读脚本文本并解码；超过上限只解前一段，避免把大资源当文本读进内存
        guard let url = resolve(name) else { return nil }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil } // 能映射就映射，减少大脚本的拷贝
        if data.count > maxBytes { return TextCodec.decode(data.prefix(maxBytes)) } // 截断后再解码，防止超长文件占满内存
        return TextCodec.decode(data)
    }

    public func containsScriptLikeText(_ name: String) -> Bool { // nscript.dat 没有固定魔数，用正文特征判断它是不是脚本
        guard let text = readText(name, maxBytes: 200_000) else { return false } // 只看前 200 KB
        if text.contains("\u{0000}") { return false } // 含 NUL 多半是二进制，不是脚本文本
        let sample = text.prefix(4000)
        return sample.contains("*") || sample.contains("caption") || sample.contains("[") || sample.contains("bg ") // ONS 标签和 KAG 指令的常见片段
    }

    public var relativeLoosePaths: [String] { // 带斜杠或扩展名的散文件键，给脚本发现用来列 .ks
        Array(Set(loose.keys.filter { $0.contains("/") || $0.contains(".") })).sorted() // 去掉纯文件名别名，避免同一文件出现两次
    }

    private func indexLooseFiles() { // 递归扫 root，跳过缓存和 __MACOSX，把普通文件登记进 loose
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return }
        for case let url as URL in enumerator {
            if url.path.contains("/.eki-cache/") || url.lastPathComponent == ".eki-cache" {
                enumerator.skipDescendants() // 不把已解压缓存再当成游戏原文件
                continue
            }
            if url.lastPathComponent == "__MACOSX" {
                enumerator.skipDescendants() // macOS 压缩垃圾，不是资源
                continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue } // 目录本身不登记
            storeLoose(Self.relativePath(url, root: root), url: url)
        }
    }

    private func storeLoose(_ relative: String, url: URL) { // 同时登记完整相对路径和纯文件名，脚本经常只写文件名
        let key = relative.replacingOccurrences(of: "\\", with: "/").lowercased() // 查找不分大小写，Windows 封包也不分
        looseFileNames.append(key) // 只记名字：有些 xp3 索引被加密，解不出成员，但文件名本身就是「这是游戏」的证据
        let ext = url.pathExtension.lowercased()
        if ["xp3", "sar", "nsa", "ns2", "___"].contains(ext) {
            looseArchiveNames.append(url.lastPathComponent)
        }
        loose[key] = url
        loose[URL(fileURLWithPath: key).lastPathComponent.lowercased()] = loose[URL(fileURLWithPath: key).lastPathComponent.lowercased()] ?? url // 纯文件名只在还没有时写入，避免后扫到的同名文件盖住先出现的
    }

    private func indexArchives() { // 在散文件里找封包扩展名，读目录填 members；不在这里解压内容
        let candidates = loose.values.filter { Self.archiveExtensions.contains($0.pathExtension.lowercased()) }
        var seen = Set<String>()
        for url in candidates {
            let key = url.path
            if seen.contains(key) { continue } // 同一路径可能以全路径和文件名登记了两次
            seen.insert(key)
            let found: [ArchiveMember]
            if url.pathExtension.lowercased() == "xp3" {
                found = XP3Archive.members(in: url) // XP3 索引可能要先解压，这一步只建表
            } else {
                found = SarNsaArchive.members(in: url) // sar / nsa / ns2 / ___
            }
            if found.isEmpty { continue } // 扩展名像封包但目录读不出来，不当成已索引
            archiveNames.append(url.lastPathComponent)
            for member in found {
                let name = member.name.replacingOccurrences(of: "\\", with: "/").lowercased()
                if members[name] == nil { members[name] = member } // 同名保留先登记的，让先扫到的包盖住后扫到的
                let base = URL(fileURLWithPath: name).lastPathComponent.lowercased()
                if members[base] == nil { members[base] = member } // 再登记纯文件名，脚本只写 bg.png 时也能命中
            }
        }
        archiveNames.sort()
    }

    private func extract(_ member: ArchiveMember) -> URL? { // 按需解压到 .eki-cache；已存在则直接返回，不重复解
        if member.method == .protected || member.method == .spb { return nil } // 加密和 SPB 解不了，返回 nil 让调用方换下一个候选
        if case .unsupported = member.method { return nil }
        let safe = Paths.sanitized(member.name) // 去掉 `..`，缓存路径不能逃出 .eki-cache
        guard !safe.isEmpty else { return nil }
        let destination = cache.appendingPathComponent(safe)
        if FileManager.default.fileExists(atPath: destination.path) { return destination } // 上次已解过
        do {
            try ArchiveExtractor.extract(member, to: destination) // 真正写文件发生在这里，索引阶段没有做
            return destination
        } catch {
            return nil // 解压失败当成找不到，不把错误抛进脚本解析
        }
    }

    private static func relativePath(_ url: URL, root: URL) -> String { // 去掉 root 前缀得到相对路径；符号链接先解析，避免前缀对不上
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1)) // 去掉 "root/"
        }
        return url.lastPathComponent // 不在 root 下时只留文件名，避免把绝对路径写进索引
    }

    private static func keys(for name: String) -> [String] { // 生成查找键：原路径、文件名，以及缺扩展名时补上的图像/音频/脚本后缀
        let cleaned = name.trimmingQuotes().replacingOccurrences(of: "\\", with: "/").lowercased()
        guard !cleaned.isEmpty else { return [] }
        var keys = [cleaned, URL(fileURLWithPath: cleaned).lastPathComponent]
        let base = URL(fileURLWithPath: cleaned)
        if base.pathExtension.isEmpty { // 脚本常写 `bg` 而不写 `bg.png`
            for ext in ["png", "jpg", "jpeg", "bmp", "webp", "ogg", "wav", "mp3", "m4a", "ks", "txt", "tjs"] {
                keys.append(cleaned + "." + ext)
                keys.append(base.lastPathComponent + "." + ext) // 纯文件名也补后缀，封包索引常常只登记了文件名
            }
        }
        var unique: [String] = []
        for key in keys where !unique.contains(key) { unique.append(key) } // 保序去重，完整路径优先于纯文件名
        return unique
    }

    private static let archiveExtensions: Set<String> = ["xp3", "sar", "nsa", "ns2", "___"] // `___` 是伪装过的 NSA
}

public enum ScriptDiscovery { // 在资源索引里找入口脚本：ONS 看固定文件名，KAG 从 startup.tjs 里抽 .ks
    public static func onsName(in index: AssetIndex) -> String? { // NScripter 入口；nscript.dat 必须像脚本，避免把同名数据文件当成剧本
        let names = ["0.txt", "00.txt", "nscript.dat", "nscript.txt", "scenario.txt"] // 常见入口，按这个顺序优先
        for name in names {
            if name == "nscript.dat" {
                if index.containsScriptLikeText(name) { return name } // 无魔数，靠正文特征确认
            } else if index.resolve(name) != nil {
                return name // 其他名字存在即可，它们本来就是文本
            }
        }
        return nil
    }

    public static func kagName(in index: AssetIndex) -> String? { // 吉里吉里入口：先读配置里的第一个 .ks，再退回常见文件名
        for config in ["startup.tjs", "Config.tjs", "system/Config.tjs", "data/startup.tjs"] {
            if let text = index.readText(config, maxBytes: 120_000), let found = firstKSReference(in: text) {
                if index.resolve(found) != nil { return found } // 配置里写了但文件不存在的引用跳过
            }
        }
        let preferred = ["first.ks", "First.ks", "start.ks", "main.ks", "scenario/first.ks"]
        for name in preferred where index.resolve(name) != nil { return name }
        let all = index.relativeLoosePaths.filter { $0.lowercased().hasSuffix(".ks") } // 只看已解出的散文件，封包里的 .ks 要等被引用后才出现
        if let first = all.first(where: { $0.lowercased().contains("first") }) { return first }
        return all.sorted { $0.count < $1.count }.first // 路径最短的优先，多半是根目录入口而不是深层场景
    }

    static func firstKSReference(in text: String) -> String? { // 在 tjs 文本里找第一处 `*.ks` 引用
        let pattern = #"[A-Za-z0-9_./\\-]+\.ks"# // 只匹配 ASCII 路径，避免把句子里的日文吃进来
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), let swift = Range(match.range, in: text) else { return nil }
        return String(text[swift]).replacingOccurrences(of: "\\", with: "/") // 配置里的反斜杠改成查找用的斜杠
    }
}
