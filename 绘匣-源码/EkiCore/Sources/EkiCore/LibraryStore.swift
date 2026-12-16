import Foundation

public final class LibraryStore {
    public let storageRoot: URL
    public let documentsRoot: URL
    public private(set) var games: [GameRecord]

    public init(storageRoot: URL, documentsRoot: URL) throws {
        self.storageRoot = storageRoot
        self.documentsRoot = documentsRoot
        try FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("Games"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("Covers"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storageRoot.appendingPathComponent("Bookmarks"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documentsRoot, withIntermediateDirectories: true)
        self.games = []
        try reload()
    }

    public func reload() throws {
        let url = libraryFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            games = []
            return
        }
        let data = try Data(contentsOf: url)
        games = try Self.decoder.decode([GameRecord].self, from: data)
    }

    @discardableResult
    public func upsert(_ game: GameRecord) throws -> GameRecord {
        if let index = games.firstIndex(where: { $0.id == game.id }) {
            games[index] = game
        } else {
            games.append(game)
        }
        try save()
        return game
    }

    public func update(_ id: UUID, _ body: (inout GameRecord) -> Void) throws {
        guard let index = games.firstIndex(where: { $0.id == id }) else { return }
        body(&games[index])
        try save()
    }

    public func delete(_ id: UUID) throws {
        guard let game = games.first(where: { $0.id == id }) else { return }
        games.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: gameDirectory(game))
        if let cover = coverURL(for: game) { try? FileManager.default.removeItem(at: cover) }
        try? FileManager.default.removeItem(at: bookmarkURL(id))
        try save()
    }

    public func addPlayTime(_ seconds: TimeInterval, to id: UUID, now: Date = Date()) throws {
        guard seconds > 0 else { return }
        try update(id) { game in
            game.playTimeSeconds += seconds
            game.lastPlayedAt = now
        }
    }

    public func gameDirectory(_ game: GameRecord) -> URL {
        storageRoot.appendingPathComponent("Games", isDirectory: true).appendingPathComponent(game.folderName, isDirectory: true)
    }

    public func coverURL(for game: GameRecord) -> URL? {
        guard let name = game.coverFileName else { return nil }
        return storageRoot.appendingPathComponent("Covers").appendingPathComponent(name)
    }

    public func bookmarkURL(_ id: UUID) -> URL {
        storageRoot.appendingPathComponent("Bookmarks").appendingPathComponent("\(id.uuidString).json")
    }

    public func saveCover(_ data: Data, for id: UUID, fileExtension: String) throws -> String {
        let ext = fileExtension.isEmpty ? "img" : fileExtension
        let name = "\(id.uuidString).\(ext)"
        let url = storageRoot.appendingPathComponent("Covers").appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        try update(id) { $0.coverFileName = name }
        return name
    }

    public func dropboxItems() -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: documentsRoot, includingPropertiesForKeys: nil, options: []) else {
            return []
        }
        return items.filter { url in
            let name = url.lastPathComponent
            if name == "已导入" || name.hasPrefix(".") { return false }
            return true
        }
    }

    private var libraryFile: URL { storageRoot.appendingPathComponent("library.json") }

    private func save() throws {
        let data = try Self.encoder.encode(games)
        try data.write(to: libraryFile, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
