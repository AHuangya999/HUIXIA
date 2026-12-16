import Foundation
import SwiftUI
import EkiCore

@MainActor
final class AppModel: ObservableObject {
    @Published var games: [GameRecord] = []
    @Published var filter: ShelfFilter = .all
    @Published var sort: ShelfSort = .added
    @Published var largeCovers = true {
        didSet { UserDefaults.standard.set(largeCovers, forKey: "eki.largeCovers") }
    }
    @Published var query = ""
    @Published var importing = false
    @Published var importProgress = ImportProgress(fraction: 0, message: "准备导入")
    @Published var lastError: String?
    @Published var statusMessage: String?
    @Published var playing: GameRecord?
    @Published var detail: GameRecord?
    @Published var coverTarget: GameRecord?
    @Published var coverResults: [VNDBTitle] = []
    @Published var searchingCover = false
    @Published var livePlayTime: TimeInterval = 0

    let store: LibraryStore
    private var sessionID: UUID?
    private var sessionStart: Date?
    private var heartbeat: Timer?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Eki", isDirectory: true)
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let stored = try? LibraryStore(storageRoot: support, documentsRoot: documents) {
            store = stored
        } else {
            let fallback = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("EkiFallback", isDirectory: true)
            store = try! LibraryStore(storageRoot: fallback, documentsRoot: documents)
            lastError = "书架目录无法创建，已暂时使用临时目录。"
        }
        games = store.games
        largeCovers = UserDefaults.standard.object(forKey: "eki.largeCovers") as? Bool ?? true
    }

    var visibleGames: [GameRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var items = games.filter { game in
            switch filter {
            case .all: return true
            case .recent: return game.lastPlayedAt != nil
            case .ons: return game.engine == .ons
            case .krkr: return game.engine == .krkr
            case .uncoated: return game.coverFileName == nil
            }
        }
        if !needle.isEmpty {
            items = items.filter { $0.title.lowercased().contains(needle) || $0.engine.displayName.lowercased().contains(needle) }
        }
        switch sort {
        case .name:
            items.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .recent:
            items.sort { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        case .playTime:
            items.sort { $0.playTimeSeconds > $1.playTimeSeconds }
        case .added:
            items.sort { $0.addedAt > $1.addedAt }
        }
        return items
    }

    func reload() {
        games = store.games
        if let playing, let fresh = games.first(where: { $0.id == playing.id }) {
            self.playing = fresh
        }
    }

    func coverImageURL(_ game: GameRecord) -> URL? {
        guard let url = store.coverURL(for: game), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func importURLs(_ urls: [URL], announceErrors: Bool = true) async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        var imported: [GameRecord] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let records = try PackageImporter.importItem(at: url, library: store, progress: { [weak self] update in
                    Task { @MainActor in self?.importProgress = update }
                })
                imported.append(contentsOf: records)
                let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
                let documents = store.documentsRoot.resolvingSymlinksInPath().path
                if parent == documents || url.resolvingSymlinksInPath().path.hasPrefix(documents + "/") {
                    archiveDrop(url)
                }
            } catch {
                if announceErrors { lastError = error.localizedDescription }
            }
        }
        reload()
        if !imported.isEmpty {
            statusMessage = imported.count == 1 ? "已加入「\(imported[0].title)」" : "已加入 \(imported.count) 个游戏"
        }
        for game in imported {
            await searchCover(for: game, automatic: true)
        }
    }

    func scanDocuments(quiet: Bool = false) async {
        let items = store.dropboxItems().filter { url in
            let ext = url.pathExtension.lowercased()
            return ["zip", "xp3", "sar", "nsa", "ns2"].contains(ext) || ext == "___"
        }
        guard !items.isEmpty else {
            if !quiet {
                statusMessage = "文稿里没有新的游戏包。可以用「文件」App 把下载的压缩包放进绘匣，或直接从文件选择文件夹。"
            }
            return
        }
        await importURLs(items, announceErrors: !quiet)
    }

    func delete(_ game: GameRecord) {
        if playing?.id == game.id { stopPlaying() }
        try? store.delete(game.id)
        reload()
    }

    func rename(_ game: GameRecord, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? store.update(game.id) { $0.title = trimmed }
        reload()
        detail = store.games.first { $0.id == game.id }
    }

    func play(_ game: GameRecord) {
        guard game.canLaunch else {
            detail = game
            return
        }
        checkpoint()
        sessionID = game.id
        sessionStart = Date()
        livePlayTime = game.playTimeSeconds
        try? store.update(game.id) { game in
            game.sessionCount += 1
            game.lastPlayedAt = Date()
        }
        reload()
        playing = store.games.first { $0.id == game.id }
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkpoint() }
        }
    }

    func stopPlaying() {
        checkpoint()
        heartbeat?.invalidate()
        heartbeat = nil
        sessionID = nil
        sessionStart = nil
        playing = nil
        reload()
    }

    func checkpoint() {
        guard let sessionID, let sessionStart else { return }
        let delta = Date().timeIntervalSince(sessionStart)
        guard delta > 0.4 else { return }
        try? store.addPlayTime(delta, to: sessionID)
        self.sessionStart = Date()
        reload()
        livePlayTime = store.games.first { $0.id == sessionID }?.playTimeSeconds ?? livePlayTime
    }

    func searchCover(for game: GameRecord, automatic: Bool) async {
        searchingCover = true
        defer { searchingCover = false }
        do {
            let results = try await VNDBClient.search(title: game.title)
            guard !results.isEmpty else {
                if !automatic { lastError = "VNDB 没有找到「\(game.title)」。可以改个标题再搜，或从相册选封面。" }
                return
            }
            if automatic, let best = results.first(where: { CoverMatch.isStrong(query: game.title, candidate: $0) }),
               let url = best.imageURL ?? best.thumbnailURL {
                try await applyCover(from: url, vndbID: best.id, to: game.id)
                statusMessage = "已匹配封面：\(best.title)"
                return
            }
            if !automatic || !automatic {
                coverTarget = game
                coverResults = results
            }
            if !automatic {
                coverTarget = game
                coverResults = results
            }
        } catch {
            if !automatic { lastError = error.localizedDescription }
        }
    }

    func applyCover(from url: URL, vndbID: String?, to id: UUID) async throws {
        let data = try await VNDBClient.download(url)
        let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
        _ = try store.saveCover(data, for: id, fileExtension: ext)
        if let vndbID {
            try store.update(id) { $0.vndbID = vndbID }
        }
        reload()
        if detail?.id == id { detail = store.games.first { $0.id == id } }
    }

    func applyCover(data: Data, to id: UUID) throws {
        _ = try store.saveCover(data, for: id, fileExtension: "jpg")
        reload()
        if detail?.id == id { detail = store.games.first { $0.id == id } }
    }

    func bookmarkURL(_ id: UUID) -> URL { store.bookmarkURL(id) }

    func addSample() async {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("eki-sample-\(UUID().uuidString)", isDirectory: true)
        do {
            try SampleBuilder.write(to: folder)
            await importURLs([folder])
            try? FileManager.default.removeItem(at: folder)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func archiveDrop(_ url: URL) {
        let done = store.documentsRoot.appendingPathComponent("已导入", isDirectory: true)
        try? FileManager.default.createDirectory(at: done, withIntermediateDirectories: true)
        let target = done.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            try? FileManager.default.removeItem(at: target)
        }
        try? FileManager.default.moveItem(at: url, to: target)
    }
}
