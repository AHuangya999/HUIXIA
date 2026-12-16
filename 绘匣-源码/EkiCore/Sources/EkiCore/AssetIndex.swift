import Foundation

public final class AssetIndex {
    public let root: URL
    public private(set) var archiveNames: [String] = []
    private var loose: [String: URL] = [:]
    private var members: [String: ArchiveMember] = [:]
    private let cache: URL

    public init(root: URL) {
        self.root = root
        self.cache = root.appendingPathComponent(".eki-cache", isDirectory: true)
        indexLooseFiles()
        indexArchives()
    }

    public func resolve(_ name: String) -> URL? {
        let cleaned = name.trimmingQuotes().replacingOccurrences(of: "\\", with: "/")
        if !cleaned.isEmpty, !cleaned.contains(".."), !cleaned.hasPrefix("/") {
            let direct = root.appendingPathComponent(cleaned)
            if FileManager.default.fileExists(atPath: direct.path) { return direct }
        }
        let keys = Self.keys(for: name)
        for key in keys {
            if let url = loose[key], FileManager.default.fileExists(atPath: url.path) { return url }
        }
        for key in keys {
            if let member = members[key] {
                return extract(member)
            }
        }
        return nil
    }

    public func readText(_ name: String, maxBytes: Int = 8_000_000) -> String? {
        guard let url = resolve(name) else { return nil }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        if data.count > maxBytes { return TextCodec.decode(data.prefix(maxBytes)) }
        return TextCodec.decode(data)
    }

    public func containsScriptLikeText(_ name: String) -> Bool {
        guard let text = readText(name, maxBytes: 200_000) else { return false }
        if text.contains("\u{0000}") { return false }
        let sample = text.prefix(4000)
        return sample.contains("*") || sample.contains("caption") || sample.contains("[") || sample.contains("bg ")
    }

    public var relativeLoosePaths: [String] {
        Array(Set(loose.keys.filter { $0.contains("/") || $0.contains(".") })).sorted()
    }

    private func indexLooseFiles() {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return }
        for case let url as URL in enumerator {
            if url.path.contains("/.eki-cache/") || url.lastPathComponent == ".eki-cache" {
                enumerator.skipDescendants()
                continue
            }
            if url.lastPathComponent == "__MACOSX" {
                enumerator.skipDescendants()
                continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            storeLoose(Self.relativePath(url, root: root), url: url)
        }
    }

    private func storeLoose(_ relative: String, url: URL) {
        let key = relative.replacingOccurrences(of: "\\", with: "/").lowercased()
        loose[key] = url
        loose[URL(fileURLWithPath: key).lastPathComponent.lowercased()] = loose[URL(fileURLWithPath: key).lastPathComponent.lowercased()] ?? url
    }

    private func indexArchives() {
        let candidates = loose.values.filter { Self.archiveExtensions.contains($0.pathExtension.lowercased()) }
        var seen = Set<String>()
        for url in candidates {
            let key = url.path
            if seen.contains(key) { continue }
            seen.insert(key)
            let found: [ArchiveMember]
            if url.pathExtension.lowercased() == "xp3" {
                found = XP3Archive.members(in: url)
            } else {
                found = SarNsaArchive.members(in: url)
            }
            if found.isEmpty { continue }
            archiveNames.append(url.lastPathComponent)
            for member in found {
                let name = member.name.replacingOccurrences(of: "\\", with: "/").lowercased()
                if members[name] == nil { members[name] = member }
                let base = URL(fileURLWithPath: name).lastPathComponent.lowercased()
                if members[base] == nil { members[base] = member }
            }
        }
        archiveNames.sort()
    }

    private func extract(_ member: ArchiveMember) -> URL? {
        if member.method == .protected || member.method == .spb { return nil }
        if case .unsupported = member.method { return nil }
        let safe = Paths.sanitized(member.name)
        guard !safe.isEmpty else { return nil }
        let destination = cache.appendingPathComponent(safe)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        do {
            try ArchiveExtractor.extract(member, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private static func relativePath(_ url: URL, root: URL) -> String {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    private static func keys(for name: String) -> [String] {
        let cleaned = name.trimmingQuotes().replacingOccurrences(of: "\\", with: "/").lowercased()
        guard !cleaned.isEmpty else { return [] }
        var keys = [cleaned, URL(fileURLWithPath: cleaned).lastPathComponent]
        let base = URL(fileURLWithPath: cleaned)
        if base.pathExtension.isEmpty {
            for ext in ["png", "jpg", "jpeg", "bmp", "webp", "ogg", "wav", "mp3", "m4a", "ks", "txt", "tjs"] {
                keys.append(cleaned + "." + ext)
                keys.append(base.lastPathComponent + "." + ext)
            }
        }
        var unique: [String] = []
        for key in keys where !unique.contains(key) { unique.append(key) }
        return unique
    }

    private static let archiveExtensions: Set<String> = ["xp3", "sar", "nsa", "ns2", "___"]
}

public enum ScriptDiscovery {
    public static func onsName(in index: AssetIndex) -> String? {
        let names = ["0.txt", "00.txt", "nscript.dat", "nscript.txt", "scenario.txt"]
        for name in names {
            if name == "nscript.dat" {
                if index.containsScriptLikeText(name) { return name }
            } else if index.resolve(name) != nil {
                return name
            }
        }
        return nil
    }

    public static func kagName(in index: AssetIndex) -> String? {
        for config in ["startup.tjs", "Config.tjs", "system/Config.tjs", "data/startup.tjs"] {
            if let text = index.readText(config, maxBytes: 120_000), let found = firstKSReference(in: text) {
                if index.resolve(found) != nil { return found }
            }
        }
        let preferred = ["first.ks", "First.ks", "start.ks", "main.ks", "scenario/first.ks"]
        for name in preferred where index.resolve(name) != nil { return name }
        let all = index.relativeLoosePaths.filter { $0.lowercased().hasSuffix(".ks") }
        if let first = all.first(where: { $0.lowercased().contains("first") }) { return first }
        return all.sorted { $0.count < $1.count }.first
    }

    static func firstKSReference(in text: String) -> String? {
        let pattern = #"[A-Za-z0-9_./\\-]+\.ks"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), let swift = Range(match.range, in: text) else { return nil }
        return String(text[swift]).replacingOccurrences(of: "\\", with: "/")
    }
}
