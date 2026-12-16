// 导入流水线：zip/7z/文件夹 → storageRoot/Importing/<本次UUID>/ 暂存 → 识别引擎 → 登记进书架。
// 普通导入把游戏搬进 storageRoot/Games/<UUID>/；收件箱模式（inPlace）不复制，只记下「文件」里的原目录。
// 暂存内容里所有候选根 score 都 < 8 时，再解一层直接子项里的嵌套压缩包，然后重新扫描。
// 加密包把密码往下传；需要密码或密码不对时抛 ArchivePasswordRequired，由界面弹输入框。
import Foundation

public enum PackageImporter { // 无状态入口；落盘目录都由传入的 LibraryStore.storageRoot 决定
    public static func importItem(
        at url: URL,
        library: LibraryStore,
        password: String? = nil,
        inPlace: Bool = false,
        isCancelled: () -> Bool = { false },
        progress: (ImportProgress) -> Void = { _ in }
    ) throws -> [GameRecord] { // 导入一个压缩包、文件夹或单文件；一个包里可以登记多部游戏
        if inPlace, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return try registerInPlace(url, library: library, isCancelled: isCancelled, progress: progress) // 已解压目录：直接读，不复制
        }
        progress(ImportProgress(fraction: 0.02, message: "正在读取 \(url.lastPathComponent)")) // 只表示拿到了路径，还没复制
        let scratch = library.storageRoot.appendingPathComponent("Importing", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true) // 本次暂存：storageRoot/Importing/<UUID>/
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) } // 退出时删暂存；已搬进 Games/ 的目录不在这里
        let staged = try stage(url, in: scratch, password: password, isCancelled: isCancelled, progress: progress) // 内容落到 scratch/package/
        var roots = PackageInspector.candidateRoots(in: staged) // score >= 8 的目录；一个都没有时退回 [staged]
        if roots.allSatisfy({ PackageInspector.quickScore($0) < 8 }) { // 全部不够 8 分，才解嵌套压缩包（只看这一层，快）
            let nested = try unpackNestedArchives(in: staged, password: password, isCancelled: isCancelled, progress: progress)
            if nested { roots = PackageInspector.candidateRoots(in: staged) } // 解过才重扫；没解到就沿用旧 roots
        }
        // 只对候选根各做一次完整识别。以前在 filter 里连着 probe 两次，大游戏会白白多扫一遍。
        var viable: [(URL, PackageProbe)] = []
        for root in roots {
            let probe = PackageInspector.probe(root: root)
            if probe.score >= 8 && probe.engine != .unknown { viable.append((root, probe)) }
        }
        if viable.isEmpty, let loose = PackageInspector.looseProbe(root: staged) {
            viable = [(staged, loose)] // 只有封包或脚本藏很深：也先放进书架，说明里讲清楚能不能跑
        }
        guard !viable.isEmpty else {
            throw EkiError("没有在「\(url.lastPathComponent)」里找到 KRKR 或 ONS 游戏。需要 0.txt / nscript.dat / arc.nsa，或 startup.tjs / .xp3 / .ks。")
        }
        var imported: [GameRecord] = []
        for (index, pair) in viable.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") } // 取消发生在这一部登记前；已经 upsert 的不会回滚
            let (root, probe) = pair
            progress(ImportProgress(fraction: 0.84 + 0.14 * Double(index) / Double(viable.count), message: "正在登记 \(probe.title)")) // 第 index 部是 0.84 + 0.14 * index / 部数；全部登记完另报 1
            let id = UUID()
            let folder = id.uuidString // Games/ 目录名用 UUID，避免标题里的斜杠或重名
            let destination = library.storageRoot.appendingPathComponent("Games").appendingPathComponent(folder, isDirectory: true) // storageRoot/Games/<UUID>/
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination) // UUID 撞上已有目录时先清掉
            }
            guard FileManager.default.fileExists(atPath: root.path) else { continue } // 暂存根已经不在就跳过这一部，继续其余游戏
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true) // 确保 Games/ 存在
            try moveReplacing(from: root, to: destination) // 先 move，跨卷失败再 copy
            imported.append(try adopted(library.upsert(record(id: id, folder: folder, probe: probe, sourceFolder: nil)), library: library)) // upsert 会立刻把整表写入 library.json
        }
        progress(ImportProgress(fraction: 1, message: "已加入 \(imported.count) 个游戏"))
        return imported
    }

    // 收件箱里「已解压/<名字>」这类目录：只在原位置登记，不复制十几个 GB 的游戏本体。
    private static func registerInPlace(_ url: URL, library: LibraryStore, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws -> [GameRecord] {
        let roots = PackageInspector.candidateRoots(in: url) // 允许目录里再套一层真实游戏目录；这一步只查各层直接文件
        let viable = roots.filter { root in
            guard PackageInspector.quickScore(root) >= 8 else { return false }
            let probe = PackageInspector.probe(root: root) // 每个候选只完整识别一次
            return probe.score >= 8 && probe.engine != .unknown
        }
        guard !viable.isEmpty else { // 严格识别不到时，先试宽松识别；再不行就把目录里看到的东西列出来
            if let loose = PackageInspector.looseProbe(root: url) {
                let source = InboxPaths.relativePath(of: url, under: library.documentsRoot) ?? url.path
                return [try adopted(library.upsert(record(id: UUID(), folder: UUID().uuidString, probe: loose, sourceFolder: source)), library: library)]
            }
            throw EkiError("「\(url.lastPathComponent)」里没有找到游戏文件。目录里前几项是：\(Self.sampleNames(in: url))")
        }
        var imported: [GameRecord] = []
        for root in viable {
            if isCancelled() { throw EkiError("已取消导入") }
            let probe = PackageInspector.probe(root: root)
            progress(ImportProgress(fraction: 0.9, message: "正在登记 \(probe.title)"))
            // 优先存相对 Documents 的路径；算不出相对路径就存绝对路径，避免因为 /var 与 /private/var 的写法差异被跳过
            let source = InboxPaths.relativePath(of: root, under: library.documentsRoot) ?? root.path
            imported.append(try adopted(library.upsert(record(id: UUID(), folder: UUID().uuidString, probe: probe, sourceFolder: source)), library: library))
        }
        return imported
    }

    // 出错时给用户看「里面到底有什么」，比一句「没找到」有用得多。
    private static func sampleNames(in root: URL) -> String {
        var names: [String] = []
        var depth = 0
        func walk(_ dir: URL) {
            guard depth < 3, names.count < 8 else { return }
            depth += 1
            defer { depth -= 1 }
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in items where !name.hasPrefix(".") {
                if names.count >= 8 { return }
                let child = dir.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: child.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    walk(child)
                } else {
                    names.append(name)
                }
            }
        }
        walk(root)
        if names.isEmpty { return "（空目录）" }
        return names.joined(separator: "、")
    }

    // 登记之后立刻看游戏目录里有没有 icon.png。有就写成封面，没有就保持空，等 VNDB。
    private static func adopted(_ record: GameRecord, library: LibraryStore) throws -> GameRecord {
        try LocalCover.adopt(game: record, library: library)
        return library.games.first { $0.id == record.id } ?? record
    }

    private static func record(id: UUID, folder: String, probe: PackageProbe, sourceFolder: String?) -> GameRecord {
        GameRecord(
            id: id,
            title: probe.title,
            engine: probe.engine,
            folderName: folder,
            coverFileName: nil, // 导入不下载封面
            vndbID: nil,
            playTimeSeconds: 0, // 新游戏是 0 秒，文案「尚未游玩」；之后 addPlayTime 才累加
            lastPlayedAt: nil,
            addedAt: Date(),
            sessionCount: 0,
            markers: probe.markers,
            scriptName: probe.scriptName,
            archiveNames: probe.archiveNames,
            canLaunch: probe.canLaunch,
            launchNote: probe.note,
            sourceFolder: sourceFolder
        )
    }

    private static func stage(_ url: URL, in scratch: URL, password: String?, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws -> URL { // 把源放进 scratch/package/：目录整树复制，压缩包解开，单文件直接复制
        let values = try url.resourceValues(forKeys: [.isDirectoryKey])
        let destination = scratch.appendingPathComponent("package", isDirectory: true) // 统一落点 scratch/package/
        if values.isDirectory == true {
            progress(ImportProgress(fraction: 0.12, message: "正在复制文件夹"))
            try copyTree(from: url, to: destination, isCancelled: isCancelled, progress: progress)
            return destination
        }
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            progress(ImportProgress(fraction: 0.08, message: "正在解压 zip"))
            try ZipExtractor.extract(from: url, to: destination, password: password, isCancelled: isCancelled, progress: progress)
            return destination
        }
        if ext == "7z" { // 和 zip 一样先解开，再按里面的 0.txt / xp3 识别游戏
            progress(ImportProgress(fraction: 0.08, message: "正在解压 7z"))
            try SevenZipExtractor.extract(from: url, to: destination, password: password, isCancelled: isCancelled, progress: progress)
            return destination
        }
        if ["xp3", "sar", "nsa", "ns2", "txt", "ks", "tjs"].contains(ext) || ext == "___" { // 单文件封包/脚本，或 ONS 加密后缀 ___
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let target = destination.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: target)
            return destination
        }
        // 扩展名不在上面的名单里也复制进 scratch/package/；收不收由后面的 probe.score >= 8 决定
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: destination.appendingPathComponent(url.lastPathComponent))
        return destination
    }

    private static func unpackNestedArchives(in root: URL, password: String?, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws -> Bool { // 只看 root 的直接子项；有 zip/7z 就解到同名目录并删掉压缩包
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return false }
        let archives = items.filter { ["zip", "7z"].contains($0.pathExtension.lowercased()) } // 只认直接子项里的 zip / 7z，不递归
        guard !archives.isEmpty else { return false } // 没有嵌套压缩包，调用方不重扫
        for archive in archives {
            if isCancelled() { throw EkiError("已取消导入") }
            let inner = root.appendingPathComponent(archive.deletingPathExtension().lastPathComponent, isDirectory: true) // 例：Game.7z → root/Game/
            if archive.pathExtension.lowercased() == "7z" {
                try SevenZipExtractor.extract(from: archive, to: inner, password: password, isCancelled: isCancelled, progress: progress)
            } else {
                try ZipExtractor.extract(from: archive, to: inner, password: password, isCancelled: isCancelled, progress: progress)
            }
            try? FileManager.default.removeItem(at: archive) // 解完删压缩包，避免下一轮又把它当包
        }
        return true
    }

    private static func copyTree(from source: URL, to destination: URL, isCancelled: () -> Bool, progress: (ImportProgress) -> Void) throws { // 复制目录树；跳过 __MACOSX，以及含 .. 或以 / 开头的相对路径
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        guard let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw EkiError("无法读取文件夹")
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "__MACOSX" { // macOS 压缩出来的垃圾目录，不进沙盒
                enumerator.skipDescendants()
                continue
            }
            files.append(url)
        }
        if files.isEmpty { return } // 空文件夹也算复制完成
        for (index, url) in files.enumerated() {
            if isCancelled() { throw EkiError("已取消导入") }
            let relative = url.path.replacingOccurrences(of: source.path + "/", with: "")
            if Paths.rejected(relative) { continue } // 相对路径以 / 开头或含 .. 就跳过，防路径穿越
            let target = destination.appendingPathComponent(relative)
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target) // 目标已有同名文件先删，再复制
                }
                try FileManager.default.copyItem(at: url, to: target)
            }
            if index % 20 == 0 { // 每 20 个文件报一次，进度从 0.12 走向约 0.72
                progress(ImportProgress(fraction: 0.12 + 0.6 * Double(index) / Double(files.count), message: "正在复制 \(url.lastPathComponent)"))
            }
        }
    }

    private static func moveReplacing(from source: URL, to destination: URL) throws { // 目标已存在先删。move 失败（常见于跨卷）就 copy 再删源
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        do {
            try FileManager.default.moveItem(at: source, to: destination) // 同一卷上改名，不复制字节
        } catch {
            try FileManager.default.copyItem(at: source, to: destination) // 跨卷 move 会失败，退回复制
            try? FileManager.default.removeItem(at: source) // 源删不掉也不让导入失败；defer 还会清 Importing/
        }
    }
}
