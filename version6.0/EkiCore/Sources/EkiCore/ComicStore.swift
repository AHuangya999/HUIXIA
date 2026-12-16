// 离线漫画目录。只看「游戏库/漫画」这一层：一个压缩包是一本，一个文件夹是一本。
// 文件夹里如果是按话分开的压缩包或子目录，每一话单独成章，顺序用 NaturalOrder，不按字符表。
// 读的时候 zip/cbz 只抽出当前页。7z 第一次打开整本解开到缓存，之后当文件夹读。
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

public enum ComicStore {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic"]
    private static let archiveExtensions: Set<String> = ["zip", "cbz", "7z"]

    // 扫描漫画目录。坏掉的压缩包留在列表里，页数为空，阅读时再说明原因。
    public static func scan(_ root: URL) -> [ComicBook] {
        let items = children(root)
        var books: [ComicBook] = []
        var loose: [URL] = []
        for item in items {
            if isArchive(item) {
                books.append(book(forArchive: item, root: root))
            } else if isDirectory(item) {
                let book = book(forFolder: item, root: root)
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

    private static func book(forArchive url: URL, root: URL) -> ComicBook {
        let title = url.deletingPathExtension().lastPathComponent
        let id = relative(url, to: root)
        return ComicBook(id: id, title: title, chapters: [chapter(forArchive: url, id: id, title: title)])
    }

    private static func book(forFolder url: URL, root: URL) -> ComicBook {
        let title = url.lastPathComponent
        let id = relative(url, to: root)
        return ComicBook(id: id, title: title, chapters: chapters(in: url, bookID: id, bookTitle: title))
    }

    private static func chapters(in directory: URL, bookID: String, bookTitle: String) -> [ComicChapter] {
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
            chapters.append(chapter(forArchive: archive, id: bookID + "/" + name, title: name))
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
                    title: "\(folderName) \(name)"
                ))
            }
        }
        return chapters.sorted { lhs, rhs in
            if lhs.title == "正文" { return true }
            if rhs.title == "正文" { return false }
            return NaturalOrder.comesBefore(lhs.title, rhs.title)
        }
    }

    private static func chapter(forArchive url: URL, id: String, title: String) -> ComicChapter {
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
}
