import Foundation

public struct StageColor: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public static let black = StageColor(red: 0, green: 0, blue: 0)
    public static let white = StageColor(red: 1, green: 1, blue: 1)
}

public enum SpriteAnchor: String, Codable, Equatable, Sendable {
    case left
    case center
    case right
    case absolute
}

public struct StageSprite: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var imageName: String
    public var path: String?
    public var anchor: SpriteAnchor
    public var x: Double
    public var y: Double
    public var hidden: Bool
}

public struct StageChoice: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var title: String
    public var target: String
    public var call: Bool
}

public struct LogLine: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var speaker: String?
    public var text: String
}

public enum WaitKind: Codable, Equatable, Sendable {
    case click
    case choice
    case time(milliseconds: Int)
    case ended
    case blocked
}

public struct StageSnapshot: Codable, Equatable, Sendable {
    public var backgroundPath: String?
    public var backgroundName: String?
    public var backgroundColor: StageColor?
    public var sprites: [StageSprite]
    public var speaker: String?
    public var text: String
    public var choices: [StageChoice]
    public var waiting: WaitKind
    public var log: [LogLine]
    public var title: String
    public var musicPath: String?
    public var musicName: String?
    public var effectPath: String?
    public var warnings: [String]
    public var blockedReason: String?

    public static func blocked(_ reason: String) -> StageSnapshot {
        StageSnapshot(
            backgroundPath: nil,
            backgroundName: nil,
            backgroundColor: .black,
            sprites: [],
            speaker: nil,
            text: "",
            choices: [],
            waiting: .blocked,
            log: [],
            title: "",
            musicPath: nil,
            musicName: nil,
            effectPath: nil,
            warnings: [],
            blockedReason: reason
        )
    }
}

public protocol ScenarioEngine: AnyObject {
    var snapshot: StageSnapshot { get }
    func start(bookmark: Data?)
    func advance()
    func choose(_ id: Int)
    func resumeTimer()
    func makeBookmark() -> Data?
    func consumeEffect()
}

enum ScriptSyntax {
    static func splitArgs(_ text: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        for character in text {
            if let active = quote {
                current.append(character)
                if character == active { quote = nil }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                current.append(character)
            } else if character == "," {
                args.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty || !args.isEmpty { args.append(tail) }
        return args
    }

    static func attributes(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var index = 0
        let scalars = Array(text)
        func skipSpace() {
            while index < scalars.count, scalars[index].isWhitespace { index += 1 }
        }
        var position = 0
        while index < scalars.count {
            skipSpace()
            if index >= scalars.count { break }
            var key = ""
            while index < scalars.count, scalars[index] != "=" && !scalars[index].isWhitespace {
                key.append(scalars[index])
                index += 1
            }
            skipSpace()
            var value = ""
            if index < scalars.count, scalars[index] == "=" {
                index += 1
                skipSpace()
                if index < scalars.count, scalars[index] == "\"" || scalars[index] == "'" {
                    let quote = scalars[index]
                    index += 1
                    while index < scalars.count, scalars[index] != quote {
                        value.append(scalars[index])
                        index += 1
                    }
                    if index < scalars.count { index += 1 }
                } else {
                    while index < scalars.count, !scalars[index].isWhitespace {
                        value.append(scalars[index])
                        index += 1
                    }
                }
            }
            if !key.isEmpty {
                result[key.lowercased()] = value
                result["_\(position)"] = value.isEmpty ? key : value
                position += 1
            }
        }
        return result
    }

    static func color(_ token: String) -> StageColor? {
        let raw = token.trimmingQuotes().lowercased()
        switch raw {
        case "black": return .black
        case "white": return .white
        case "red": return StageColor(red: 0.65, green: 0.12, blue: 0.12)
        case "blue": return StageColor(red: 0.12, green: 0.22, blue: 0.48)
        case "green": return StageColor(red: 0.12, green: 0.38, blue: 0.22)
        default: break
        }
        var hex = raw
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.hasPrefix("0x") { hex.removeFirst(2) }
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        return StageColor(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    static func dialogue(from text: String) -> (speaker: String?, body: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("【"), let end = trimmed.firstIndex(of: "】") {
            let name = trimmed[trimmed.index(after: trimmed.startIndex)..<end]
            let body = trimmed[trimmed.index(after: end)...].trimmingCharacters(in: .whitespaces)
            return (String(name), body)
        }
        if let open = trimmed.firstIndex(of: "「"), open != trimmed.startIndex {
            let name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            if name.count <= 16, !name.contains("。"), !name.contains("，") {
                var body = trimmed[trimmed.index(after: open)...]
                if body.hasSuffix("」") { body = body.dropLast() }
                return (name, String(body))
            }
        }
        return (nil, trimmed)
    }
}

struct EngineBookmark: Codable {
    var kind: String
    var script: String
    var line: Int
    var stack: [Int]
    var ints: [String: Int]
    var strs: [String: String]
    var text: String
    var speaker: String?
    var backgroundName: String?
    var backgroundColor: StageColor?
    var sprites: [StageSprite]
    var musicName: String?
}

enum EngineIO {
    static func encode(_ bookmark: EngineBookmark) -> Data? {
        try? JSONEncoder().encode(bookmark)
    }

    static func decode(_ data: Data, kind: String) -> EngineBookmark? {
        guard let bookmark = try? JSONDecoder().decode(EngineBookmark.self, from: data), bookmark.kind == kind else { return nil }
        return bookmark
    }
}
