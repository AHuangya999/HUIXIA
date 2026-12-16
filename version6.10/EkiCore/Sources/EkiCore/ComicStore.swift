// 离线漫画目录。压缩包放在 database/comic/archives，启动时解到 comic/extracted。
// 一个压缩包是一本，一个文件夹是一本。文件夹里按话分开的包或子目录，每一话单独成章。
// 顺序用 NaturalOrder。已经解开的优先读图片文件；没解开的 zip 仍按页从包里抽。
import Foundation

public struct ComicBook: Identifiable, Hashable, Sendable {
    public var id: String // 相对「漫画」目录的路径，进度按这个记
    public var title: String
    public var chapters: [ComicChapter]

    public var pageCount: Int { chapters.reduce(0) { $0 + $1.pages.count } }

    public var subtitle: String {
        let archived = chapters.contains { chapter in
            if case .sevenZip = chapter.source { return chapter.pages.isEmpty }
            return false
        }
        if chapters.count > 1 {
            return archived ? "\(chapters.count) 话 · 含 7z" : "\(chapters.count) 话"
        }
        if pageCount > 0 { return "\(pageCount) 页" }
        if archived { return "7z" }
        return "没有图片"
    }
}

public struct ComicChapter: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var source: ComicSource
    public var pages: [ComicPage]
}

public enum ComicSource: Hashable, Sendable {
    case zip(URL)
    case folder(URL)
    case sevenZip(URL)
}

public struct ComicPage: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String // 用来排序和显示的相对路径，不是解压后的临时名
    public var file: URL? // 已经在磁盘上的图片
    public var archive: URL? // zip 时和 entry 一起用
    public var entry: String?
}

public struct ComicExtractJob: Equatable, Sendable { // 一本待解压的压缩包，以及它该落到 comic/extracted 的哪一层
    public var source: URL
    public var destination: URL
    public var isFresh: Bool // 大小和修改时间没变，而且目标目录还在，就不用再解
}

public enum ComicStore {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic"]
    public static let extractedFolderName = "extracted"
    private static let archiveExtensions: Set<String> = ["zip", "cbz", "7z"]

    // database/comic/archives 里的 zip / cbz / 7z，包含套在作品文件夹里的每一话。解开到 comic/extracted。
    public static func extractJobs(in archives: URL, extracted: URL) -> [ComicExtractJob] {
        var jobs: [ComicExtractJob] = []
        collectArchives(in: archives, archiveRoot: archives, extracted: extracted, depth: 0, into: &jobs)
        return jobs.sorted { NaturalOrder.comesBefore($0.source.lastPathComponent, $1.source.lastPathComponent) }
    }

    // 解压成功后记下这个包的大小和修改时间。下次扫描对得上就跳过。
    public static func markExtracted(_ source: URL, archives: URL) {
        let key = relative(source, to: archives)
        var records = loadRecords(archives)
        records[key] = signature(of: source)
        saveRecords(records, root: archives)
    }

    // 扫描漫画目录。已经解开的包改读 extracted 里的图片，不再每次从压缩包里抽。
    public static func scan(_ root: URL) -> [ComicBook] {
        let jobs = extractJobs(in: root, extracted: root.appendingPathComponent(extractedFolderName))
        let covered = Set(jobs.map { relative($0.destination, to: root.appendingPathComponent(extractedFolderName)) })
        let items = children(root)
        var books: [ComicBook] = []
        var loose: [URL] = []
        for item in items {
            if item.lastPathComponent == extractedFolderName { continue }
            if isArchive(item) {
                books.append(book(forArchive: item, comicRoot: root))
            } else if isDirectory(item) {
                let book = book(forFolder: item, comicRoot: root)
                if !book.chapters.isEmpty { books.append(book) }
            } else if isImage(item) {
                loose.append(item)
            }
        }
        if !loose.isEmpty {
            let pages = pages(for: loose, root: root, chapterID: "散图")
            books.append(ComicBook(
                id: "散图",
                title: "散图",
                chapters: [ComicChapter(id: "散图", title: "散图", source: .folder(root), pages: pages)]
            ))
        }
        let extractedRoot = root.appendingPathComponent(extractedFolderName, isDirectory: true)
        for item in children(extractedRoot) where isDirectory(item) {
            let name = item.lastPathComponent
            let already = covered.contains(name) || covered.contains(where: { $0.hasPrefix(name + "/") })
            if already { continue }
            let book = book(forFolder: item, comicRoot: root)
            if !book.chapters.isEmpty { books.append(book) }
        }
        return books.sorted { NaturalOrder.comesBefore($0.title, $1.title) }
    }

    // 7z 解开到缓存后返回页列表。zip 和文件夹直接用扫描时列好的页。
    public static func loadPages(_ chapter: ComicChapter, cache: URL) throws -> [ComicPage] {
        guard case .sevenZip(let archive) = chapter.source else { return chapter.pages }
        let folder = try materialize(archive, cache: cache)
        var found: [URL] = []
        collectImages(under: folder, depth: 0, into: &found)
        return pages(for: found, root: folder, chapterID: chapter.id)
    }

    public static func pageData(_ page: ComicPage) throws -> Data {
        if let file = page.file {
            let data = try Data(contentsOf: file, options: [.mappedIfSafe])
            guard !data.isEmpty else { throw EkiError("这一页是空文件") }
            return data
        }
        if let archive = page.archive, let entry = page.entry {
            return try ZipExtractor.entryData(named: entry, in: archive)
        }
        throw EkiError("这一页没有对应的文件")
    }

    // MARK: - 编目

    private static func book(forArchive url: URL, comicRoot: URL) -> ComicBook {
        let title = url.deletingPathExtension().lastPathComponent
        let id = relative(url, to: comicRoot)
        return ComicBook(id: id, title: title, chapters: [chapter(forArchive: url, id: id, title: title, comicRoot: comicRoot)])
    }

    private static func book(forFolder url: URL, comicRoot: URL) -> ComicBook {
        let title = url.lastPathComponent
        let id = relative(url, to: comicRoot)
        return ComicBook(id: id, title: title, chapters: chapters(in: url, bookID: id, bookTitle: title, comicRoot: comicRoot))
    }

    private static func chapters(in directory: URL, bookID: String, bookTitle: String, comicRoot: URL) -> [ComicChapter] {
        let items = children(directory)
        let archives = items.filter(isArchive)
        let folders = items.filter(isDirectory)
        let images = items.filter(isImage)
        let nestedArchives = folders.flatMap { folder in children(folder).filter(isArchive) }
        let imageDirs = folders.filter { containsImage($0, depth: 0) }
        if archives.isEmpty && imageDirs.isEmpty && nestedArchives.isEmpty {
            var found: [URL] = []
            collectImages(under: directory, depth: 0, into: &found)
            guard !found.isEmpty else { return [] }
            return [ComicChapter(id: bookID, title: bookTitle, source: .folder(directory), pages: pages(for: found, root: directory, chapterID: bookID))]
        }
        var chapters: [ComicChapter] = []
        if !images.isEmpty {
            chapters.append(ComicChapter(
                id: bookID + "/正文",
                title: "正文",
                source: .folder(directory),
                pages: pages(for: images, root: directory, chapterID: bookID + "/正文")
            ))
        }
        for archive in archives {
            let name = archive.deletingPathExtension().lastPathComponent
            chapters.append(chapter(forArchive: archive, id: bookID + "/" + name, title: name, comicRoot: comicRoot))
        }
        for folder in folders {
            let folderName = folder.lastPathComponent
            if containsImage(folder, depth: 0) {
                var found: [URL] = []
                collectImages(under: folder, depth: 0, into: &found)
                chapters.append(ComicChapter(
                    id: bookID + "/" + folderName,
                    title: folderName,
                    source: .folder(folder),
                    pages: pages(for: found, root: folder, chapterID: bookID + "/" + folderName)
                ))
            }
            for archive in children(folder).filter(isArchive) {
                let name = archive.deletingPathExtension().lastPathComponent
                chapters.append(chapter(
                    forArchive: archive,
                    id: bookID + "/" + folderName + "/" + name,
                    title: "\(folderName) \(name)",
                    comicRoot: comicRoot
                ))
            }
        }
        return chapters.sorted { lhs, rhs in
            if lhs.title == "正文" { return true }
            if rhs.title == "正文" { return false }
            return NaturalOrder.comesBefore(lhs.title, rhs.title)
        }
    }

    private static func chapter(forArchive url: URL, id: String, title: String, comicRoot: URL) -> ComicChapter {
        let dest = extractedDestination(for: url, root: comicRoot)
        if containsImage(dest, depth: 0) {
            var found: [URL] = []
            collectImages(under: dest, depth: 0, into: &found)
            return ComicChapter(id: id, title: title, source: .folder(dest), pages: pages(for: found, root: dest, chapterID: id))
        }
        let ext = url.pathExtension.lowercased()
        if ext == "7z" {
            return ComicChapter(id: id, title: title, source: .sevenZip(url), pages: [])
        }
        let names = (try? ZipExtractor.entryNames(in: url)) ?? []
        let images = names.filter(isImageName)
        let pages = NaturalOrder.sorted(images).map { name in
            ComicPage(id: id + "\n" + name, name: name, file: nil, archive: url, entry: name)
        }
        return ComicChapter(id: id, title: title, source: .zip(url), pages: pages)
    }

    private static func pages(for files: [URL], root: URL, chapterID: String) -> [ComicPage] {
        let sorted = files.sorted { NaturalOrder.comesBefore(relative($0, to: root), relative($1, to: root)) }
        return sorted.map { file in
            let name = relative(file, to: root)
            return ComicPage(id: chapterID + "\n" + name, name: name, file: file, archive: nil, entry: nil)
        }
    }

    private static func materialize(_ archive: URL, cache: URL) throws -> URL {
        let values = try? archive.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let signature = "\(values?.fileSize ?? 0)-\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let folder = cache.appendingPathComponent(cacheName(archive), isDirectory: true)
        let marker = folder.appendingPathComponent(".ready")
        if FileManager.default.fileExists(atPath: marker.path),
           (try? String(contentsOf: marker, encoding: .utf8)) == signature {
            return folder
        }
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SevenZipExtractor.extract(from: archive, to: folder)
        try signature.write(to: marker, atomically: true, encoding: .utf8)
        return folder
    }

    private static func cacheName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return "\(cleaned)-\(size)"
    }

    // MARK: - 文件

    private static func children(_ url: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items.filter { name in
            let item = name.lastPathComponent
            return !item.hasPrefix(".") && item != "__MACOSX"
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func isArchive(_ url: URL) -> Bool {
        archiveExtensions.contains(url.pathExtension.lowercased())
    }

    private static func isImage(_ url: URL) -> Bool {
        isImageName(url.lastPathComponent)
    }

    private static func isImageName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    private static func containsImage(_ url: URL, depth: Int) -> Bool {
        if depth > 8 { return false }
        for child in children(url) {
            if isImage(child) { return true }
            if isDirectory(child), !isArchive(child), containsImage(child, depth: depth + 1) { return true }
        }
        return false
    }

    private static func collectImages(under url: URL, depth: Int, into result: inout [URL]) {
        if depth > 8 || result.count >= 8_000 { return }
        for child in children(url) {
            if result.count >= 8_000 { return }
            if isImage(child) {
                result.append(child)
            } else if isDirectory(child), !isArchive(child) {
                collectImages(under: child, depth: depth + 1, into: &result)
            }
        }
    }

    private static func relative(_ url: URL, to root: URL) -> String {
        InboxPaths.relativePath(of: url, under: root) ?? url.lastPathComponent
    }

    private static func collectArchives(in directory: URL, archiveRoot: URL, extracted: URL, depth: Int, into jobs: inout [ComicExtractJob]) {
        if depth > 4 { return }
        for child in children(directory) {
            if child.lastPathComponent == extractedFolderName { continue }
            if isArchive(child) {
                let destination = extractedDestination(for: child, archiveRoot: archiveRoot, extracted: extracted)
                jobs.append(ComicExtractJob(
                    source: child,
                    destination: destination,
                    isFresh: isFreshExtract(child, destination: destination, archives: archiveRoot)
                ))
            } else if isDirectory(child) {
                collectArchives(in: child, archiveRoot: archiveRoot, extracted: extracted, depth: depth + 1, into: &jobs)
            }
        }
    }

    private static func extractedDestination(for source: URL, root: URL) -> URL {
        let withoutExtension = (relative(source, to: root) as NSString).deletingPathExtension
        return root.appendingPathComponent(extractedFolderName).appendingPathComponent(withoutExtension, isDirectory: true)
    }

    private static func extractedDestination(for source: URL, archiveRoot: URL, extracted: URL) -> URL {
        let withoutExtension = (relative(source, to: archiveRoot) as NSString).deletingPathExtension
        return extracted.appendingPathComponent(withoutExtension, isDirectory: true)
    }

    private static func isFreshExtract(_ source: URL, destination: URL, archives: URL) -> Bool {
        let records = loadRecords(archives)
        guard records[relative(source, to: archives)] == signature(of: source) else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        let marker = destination.appendingPathComponent(".eki-extracting")
        return !FileManager.default.fileExists(atPath: marker.path)
    }

    private static func signature(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(size)-\(modified)"
    }

    private static func recordURL(_ root: URL) -> URL {
        root.appendingPathComponent(".解压记录.json")
    }

    private static func loadRecords(_ root: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: recordURL(root)),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return decoded
    }

    private static func saveRecords(_ records: [String: String], root: URL) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: recordURL(root), options: .atomic)
    }
}
