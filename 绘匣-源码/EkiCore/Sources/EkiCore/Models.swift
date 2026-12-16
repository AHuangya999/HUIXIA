import Foundation

public enum EngineKind: String, Codable, CaseIterable, Sendable {
    case ons
    case krkr
    case unknown

    public var displayName: String {
        switch self {
        case .ons: return "ONS"
        case .krkr: return "KRKR"
        case .unknown: return "未知"
        }
    }

    public var longName: String {
        switch self {
        case .ons: return "ONScripter"
        case .krkr: return "Kirikiri"
        case .unknown: return "未识别"
        }
    }
}

public enum ShelfFilter: String, Codable, CaseIterable, Sendable {
    case all
    case recent
    case ons
    case krkr
    case uncoated

    public var title: String {
        switch self {
        case .all: return "全部"
        case .recent: return "最近"
        case .ons: return "ONScripter"
        case .krkr: return "Kirikiri"
        case .uncoated: return "缺封面"
        }
    }
}

public enum ShelfSort: String, Codable, CaseIterable, Sendable {
    case name
    case recent
    case playTime
    case added

    public var title: String {
        switch self {
        case .name: return "名称"
        case .recent: return "最近游玩"
        case .playTime: return "游玩时长"
        case .added: return "加入时间"
        }
    }
}

public struct GameRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var engine: EngineKind
    public var folderName: String
    public var coverFileName: String?
    public var vndbID: String?
    public var playTimeSeconds: TimeInterval
    public var lastPlayedAt: Date?
    public var addedAt: Date
    public var sessionCount: Int
    public var markers: [String]
    public var scriptName: String?
    public var archiveNames: [String]
    public var canLaunch: Bool
    public var launchNote: String

    public var playTimeText: String { PlayTimeFormat.string(seconds: playTimeSeconds) }
}

public struct ImportProgress: Sendable, Equatable {
    public var fraction: Double
    public var message: String
    public init(fraction: Double, message: String) {
        self.fraction = min(1, max(0, fraction))
        self.message = message
    }
}

public struct PackageProbe: Equatable, Sendable {
    public var engine: EngineKind
    public var title: String
    public var markers: [String]
    public var scriptName: String?
    public var archiveNames: [String]
    public var canLaunch: Bool
    public var note: String
    public var score: Int
}

public struct VNDBTitle: Equatable, Sendable {
    public var id: String
    public var title: String
    public var altTitles: [String]
    public var thumbnailURL: URL?
    public var imageURL: URL?
    public var released: String?
    public var rating: Double?

    public var allTitles: [String] { [title] + altTitles }
}

public enum CoverMatch {
    public static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
            .filter { !$0.isPunctuation && !$0.isWhitespace }
    }

    public static func isStrong(query: String, candidate: VNDBTitle) -> Bool {
        let left = normalized(query)
        guard left.count >= 2 else { return false }
        for title in candidate.allTitles {
            let right = normalized(title)
            if left == right { return true }
            let shorter = min(left.count, right.count)
            let longer = max(left.count, right.count)
            if shorter >= 4, longer > 0, (left.contains(right) || right.contains(left)), Double(shorter) / Double(longer) >= 0.62 {
                return true
            }
        }
        return false
    }
}
