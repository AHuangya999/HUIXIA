// 书架数据模型：一部游戏、筛选排序、导入进度、引擎探测结果、VNDB 封面候选。
// GameRecord 整表写入 storageRoot/library.json；脚本在 Games/<folderName>/，封面在 Covers/。
// 时长只存 playTimeSeconds（秒）。95 秒显示成「1 分钟」：不足 60 秒才显示秒，否则用整分钟。
import Foundation

public enum EngineKind: String, Codable, CaseIterable, Sendable { // 引擎种类；rawValue ons/krkr/unknown 写进 library.json 的 engine
    case ons // ONScripter：有 0.txt 等脚本，且没有 .ks / .xp3
    case krkr // Kirikiri：有 startup.tjs、.xp3 或 .ks
    case unknown // 没脚本、没 xp3，且标记分 score < 8

    public var displayName: String { // 书架徽章短名：ONS / KRKR / 未知
        switch self {
        case .ons: return "ONS"
        case .krkr: return "KRKR"
        case .unknown: return "未知"
        }
    }

    public var longName: String { // 详情用的全名：ONScripter / Kirikiri / 未识别
        switch self {
        case .ons: return "ONScripter"
        case .krkr: return "Kirikiri"
        case .unknown: return "未识别"
        }
    }
}

public enum ShelfFilter: String, Codable, CaseIterable, Sendable { // 书架筛选档；比较条件在界面层，这里只提供档位和标题
    case all // 不过滤
    case recent // 保留 lastPlayedAt != nil 的游戏
    case ons // 保留 engine == .ons
    case krkr // 保留 engine == .krkr
    case uncoated // 保留 coverFileName == nil，也就是还没往 Covers/ 写封面

    public var title: String { // 分段控件上的中文标题
        switch self {
        case .all: return "全部"
        case .recent: return "最近"
        case .ons: return "ONScripter"
        case .krkr: return "Kirikiri"
        case .uncoated: return "缺封面"
        }
    }
}

public enum ShelfSort: String, Codable, CaseIterable, Sendable { // 书架排序键；比的是字段本身，不是显示文案
    case name // title 按本地化字符串升序
    case recent // lastPlayedAt 降序；nil 排在最后
    case playTime // playTimeSeconds 降序，95 秒排在 0 秒前面
    case added // addedAt 降序，后导入的在前

    public var title: String { // 排序菜单上的中文标题
        switch self {
        case .name: return "名称"
        case .recent: return "最近游玩"
        case .playTime: return "游玩时长"
        case .added: return "加入时间"
        }
    }
}

public struct GameRecord: Codable, Identifiable, Equatable, Sendable { // 书架上的一部游戏；整表编码进 storageRoot/library.json
    public var id: UUID // 主键；Bookmarks/<id>.json 用这个 UUID
    public var title: String // 显示名。导入时优先脚本里的 caption / [title name=]，否则用文件夹名
    public var engine: EngineKind
    public var folderName: String // Games/ 下的目录名。导入时等于 id.uuidString，不是标题
    public var coverFileName: String? // Covers/ 里的文件名，如 <UUID>.jpg；nil 表示缺封面
    public var vndbID: String? // 套封面时记下的 VNDB id，如 v4；刚导入是 nil
    public var playTimeSeconds: TimeInterval // 累计秒数。例：addPlayTime(95) 之后这里是 95，文案是「1 分钟」
    public var lastPlayedAt: Date? // 最近一次打开或累加时长的时刻；nil 进不了「最近」
    public var addedAt: Date // 登记进书架的时刻，按 ISO8601 写入 library.json
    public var sessionCount: Int // 打开次数。导入写 0；打开游戏时才 +1
    public var markers: [String] // 探测到的文件名，如 0.txt、startup.tjs、data.xp3
    public var scriptName: String? // 能跑的明文脚本；ONS 多为 0.txt，KRKR 多为 first.ks
    public var archiveNames: [String] // 封包文件名，如 arc.nsa、data.xp3
    public var canLaunch: Bool // scriptName != nil 才为 true；二进制 nscript.dat 读不出文本时为 false
    public var launchNote: String // 给书架的一句说明：能不能跑，卡在哪种加密
    // 非空表示游戏本体在「文件」里绘匣自己的文件夹下（相对 Documents 的路径，如 database/galgame/extracted/夜灯）。
    // 收件箱导入的记录直接读这份目录，不再往应用支持目录复制一遍，避免大游戏占两份空间。
    public var sourceFolder: String?

    public var playTimeText: String { PlayTimeFormat.string(seconds: playTimeSeconds) } // 0→「尚未游玩」；125→「2 分钟」；3700→「1 小时 1 分」
}

public struct ImportProgress: Sendable, Equatable { // 导入进度条的一帧；fraction 会被夹到 0...1
    public var fraction: Double
    public var message: String
    public init(fraction: Double, message: String) { // 防止调用方传入负数或大于 1
        self.fraction = min(1, max(0, fraction)) // 小于 0 当 0，大于 1 当 1
        self.message = message
    }
}

public struct PackageProbe: Equatable, Sendable { // probe(root:) 的一次判定；score < 8 或 engine == .unknown 不会进书架
    public var engine: EngineKind
    public var title: String
    public var markers: [String]
    public var scriptName: String?
    public var archiveNames: [String]
    public var canLaunch: Bool
    public var note: String
    public var score: Int // 命中标记的累加分。导入门槛是 score >= 8 且 engine != .unknown
}

public struct VNDBTitle: Equatable, Sendable { // VNDB /kana/vn 的一条作品，封面搜索列表用
    public var id: String // 如 v4
    public var title: String
    public var altTitles: [String] // alttitle 加上 titles[].title，已去掉和主标题重复的
    public var thumbnailURL: URL? // image.thumbnail，列表小图
    public var imageURL: URL? // image.url，下载后存进 Covers/ 的大图
    public var released: String? // 如 2004-04-28
    public var rating: Double?

    public var allTitles: [String] { [title] + altTitles } // 主标题在前，CoverMatch 逐个比
}

public enum CoverMatch { // 判断搜索词和 VNDB 标题是否够像，避免把「空气」配到 CLANNAD
    public static func normalized(_ text: String) -> String { // 小写，去掉半角空格、全角空格和标点后再比
        text.lowercased()
            .replacingOccurrences(of: " ", with: "") // 半角空格
            .replacingOccurrences(of: "　", with: "") // 全角空格
            .filter { !$0.isPunctuation && !$0.isWhitespace } // 标点和剩余空白丢掉
    }

    // 简体、日文旧字形和常见误写收成同一串再比。万花镜是万华镜的误写，VNDB 上查不到。
    public static func folded(_ text: String) -> String {
        var value = normalized(text)
            .replacingOccurrences(of: "万花镜", with: "万华镜")
            .replacingOccurrences(of: "万花鏡", with: "万华镜")
        let pairs: [Character: Character] = [
            "鏡": "镜", "華": "华", "戀": "恋", "國": "国", "學": "学", "會": "会",
            "對": "对", "愛": "爱", "門": "门", "書": "书", "長": "长", "東": "东",
            "來": "来", "過": "过", "這": "这", "說": "说", "語": "语", "時": "时",
            "戰": "战", "龍": "龙", "風": "风", "雲": "云", "電": "电", "馬": "马",
            "鳥": "鸟", "魚": "鱼", "見": "见", "貝": "贝", "頁": "页", "銀": "银",
            "鐵": "铁", "館": "馆", "園": "园", "場": "场", "師": "师", "醫": "医",
            "藥": "药", "義": "义", "氣": "气", "發": "发", "後": "后", "裡": "里"
        ]
        value = String(value.map { pairs[$0] ?? $0 })
        return value
    }

    // 原标题搜不到时再试这些。只在第一次结果为空时用，避免把已经搜到的列表换掉。
    public static func lookupTitles(for query: String) -> [String] {
        var titles = [query]
        let folded = folded(query)
        if folded != normalized(query), !titles.contains(folded) { titles.append(folded) }
        let japanese = folded
            .replacingOccurrences(of: "镜", with: "鏡")
            .replacingOccurrences(of: "华", with: "華")
        if !titles.contains(japanese) { titles.append(japanese) }
        return titles
    }

    public static func isStrong(query: String, candidate: VNDBTitle) -> Bool { // 强匹配才自动套封面：全等，或互相包含且较短/较长 >= 0.62
        let left = folded(query)
        guard left.count >= 2 else { return false } // 归一化后短于 2 字不配，单字容易误中
        for title in candidate.allTitles {
            let right = folded(title)
            if left == right { return true } // 例：查询 CLANNAD，候选 title 也是 CLANNAD
            let shorter = min(left.count, right.count)
            let longer = max(left.count, right.count)
            if shorter >= 4, longer > 0, (left.contains(right) || right.contains(left)), Double(shorter) / Double(longer) >= 0.62 { // 较短边至少 4 字，且较短/较长 >= 0.62
                return true
            }
        }
        return false // 例：查询「空气」对 CLANNAD / クラナド，既不全等也不包含
    }

    // 系列名能当好几部的开头，例如「美少女万花镜」对上每一话。这种不能自动挑其中一部的封面。
    public static func seriesHits(query: String, results: [VNDBTitle]) -> [VNDBTitle] {
        var left = folded(query)
        while let last = left.last, last.isNumber { left.removeLast() } // 「万花镜1」文件夹里的序号不是标题的一部分
        guard left.count >= 4 else { return [] }
        return results.filter { candidate in
            candidate.allTitles.contains { folded($0).hasPrefix(left) }
        }
    }
}
