import Foundation

public enum PackageImporter {
    public static func importItem(
        at url: URL,
        library: LibraryStore,
        isCancelled: () -> Bool = { false },
        progress: (ImportProgress) -> Void = { _ in }
    ) throws -> [GameRecord] {
        progress(ImportProgress(fraction: 0.02, message: "正在读取 \(url.lastPathComponent)"))
        let scratch = library.storageRoot.appendingPathComponent("Importing", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let staged = try stage(url, in: scratch, isCancelled: isCancelled, progress: progress)
        var roots = PackageInspector.candidateRoots(in: staged)
        if roots.allSatisfy({ PackageInspector.probe(root: $0).score < 8 }) {
            let nested = try unpackNestedZips(in: staged, isCancelled: isCancelled, progress: progress)
            if nested { roots = PackageInspector.candidateRoots(in: staged) }
        }
        let viable = roots.filter { PackageInspector.probe(root: $0).score >= 8 && PackageInspector.probe(root: $0).engine != .unknown }
        guard !viable.isEmpty else {
            throw EkiError("没有在「\(url.lastPathComponent)」里找到 KRKR 或 ONS 游戏。需要 0.txt / nscript.dat / arc.nsa，或 startup.tjs / .xp3 / .ks。")
        }
        var imported: [GameRecord] = []
        for (index, root) in viable.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") }
            let probe = PackageInspector.probe(root: root)
            progress(ImportProgress(fraction: 0.84 + 0.14 * Double(index) / Double(viable.count), message: "正在登记 \(probe.title)"))
            let id = UUID()
            let folder = id.uuidString
            let destination = library.storageRoot.appendingPathComponent("Games").appendingPathComponent(folder, isDirectory: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try moveReplacing(from: root, to: destination)
            let record = GameRecord(
                id: id,
                title: probe.title,
                engine: probe.engine,
                folderName: folder,
                coverFileName: nil,
                vndbID: nil,
                playTimeSeconds: 0,
                lastPlayedAt: nil,
                addedAt: Date(),
                sessionCount: 0,
                markers: probe.markers,
                scriptName: probe.scriptName,
                archiveNames: probe.archiveNames,
                canLaunch: probe.canLaunch,
                launchNote: probe.note
            )
            imported.append(try library.upsert(record))
        }
        progress(ImportProgress(fraction: 1, message: "已加入 \(imported.count) 个游戏"))
        return imported
    }

    private static func stage(_ url: URL, in scratch: URL, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws -> URL {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey])
        let destination = scratch.appendingPathComponent("package", isDirectory: true)
        if values.isDirectory == true {
            progress(ImportProgress(fraction: 0.12, message: "正在复制文件夹"))
            try copyTree(from: url, to: destination, isCancelled: isCancelled, progress: progress)
            return destination
        }
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            progress(ImportProgress(fraction: 0.08, message: "正在解压 zip"))
            try ZipExtractor.extract(from: url, to: destination, isCancelled: isCancelled, progress: progress)
            return destination
        }
        if ["xp3", "sar", "nsa", "ns2", "txt", "ks", "tjs"].contains(ext) || ext == "___" {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let target = destination.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: target)
            return destination
        }
        // A bare file with an unusual extension is still copied; the probe decides if it is a game.
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: destination.appendingPathComponent(url.lastPathComponent))
        return destination
    }

    private static func unpackNestedZips(in root: URL, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return false }
        let zips = items.filter { $0.pathExtension.lowercased() == "zip" }
        guard !zips.isEmpty else { return false }
        for zip in zips {
            if isCancelled() { throw EkiError("已取消导入") }
            let inner = root.appendingPathComponent(zip.deletingPathExtension().lastPathComponent, isDirectory: true)
            try ZipExtractor.extract(from: zip, to: inner, isCancelled: isCancelled, progress: progress)
            try? FileManager.default.removeItem(at: zip)
        }
        return true
    }

    private static func copyTree(from source: URL, to destination: URL, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        guard let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw EkiError("无法读取文件夹")
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "__MACOSX" {
                enumerator.skipDescendants()
                continue
            }
            files.append(url)
        }
        if files.isEmpty { return }
        for (index, url) in files.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") }
            let relative = url.path.replacingOccurrences(of: source.path + "/", with: "")
            if Paths.rejected(relative) { continue }
            let target = destination.appendingPathComponent(relative)
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.copyItem(at: url, to: target)
            }
            if index % 20 == 0 {
                progress(ImportProgress(fraction: 0.12 + 0.6 * Double(index) / Double(files.count), message: "正在复制 \(url.lastPathComponent)"))
            }
        }
    }

    private static func moveReplacing(from source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            try FileManager.default.copyItem(at: source, to: destination)
            try? FileManager.default.removeItem(at: source)
        }
    }
}
