// 书架的唯一数据源。界面不直接碰磁盘，导入、删除、改名、计时、封面都经这个类。
// games 是内存里的游戏列表；store 才是写在「应用支持」目录里的书架。
// 播放中的时长靠 heartbeat 每 15 秒落盘一次，切到后台时由 LibraryView 再补一次 checkpoint。
// 封面搜索走 VNDB：自动导入时只在标题高度匹配时直接套用，手动搜索则把候选交给选择页。
import Foundation
import SwiftUI
import EkiCore

// 导航栏的四层。Galgame、Comic 下面还有子项；Music、Video 先占住位置。
enum SidebarGroup: Int, CaseIterable, Identifiable {
    case galgame, comic, music, video

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .galgame: return "Galgame"
        case .comic: return "Comic"
        case .music: return "Music"
        case .video: return "Video"
        }
    }

    var branches: Bool { self == .galgame || self == .comic }
}

extension Array where Element == SidebarEntry {
    func sidebarGroups() -> [SidebarGroup] {
        var order: [SidebarGroup] = []
        for item in self where !order.contains(item.group) {
            order.append(item.group)
        }
        return order
    }
}

extension SidebarGroup {

    var symbol: String {
        switch self {
        case .galgame: return "gamecontroller"
        case .comic: return "book.closed"
        case .music: return "music.note"
        case .video: return "play.rectangle"
        }
    }
}

// 左侧栏里可以拖动排序的项目。设置不在这里，它固定在左下角。
enum SidebarEntry: String, Codable, CaseIterable, Identifiable {
    case all, krkr, ons, comics, music, video

    var id: String { rawValue }

    var group: SidebarGroup {
        switch self {
        case .all, .krkr, .ons: return .galgame
        case .comics: return .comic
        case .music: return .music
        case .video: return .video
        }
    }

    var title: String {
        switch self {
        case .all, .comics: return "全部"
        case .ons: return "ONScripter"
        case .krkr: return "Kirikiri"
        case .music: return "Music"
        case .video: return "Video"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .ons: return "text.book.closed"
        case .krkr: return "sparkles"
        case .comics: return "book.closed"
        case .music: return "music.note"
        case .video: return "play.rectangle"
        }
    }

    var filter: ShelfFilter? {
        switch self {
        case .all: return .all
        case .ons: return .ons
        case .krkr: return .krkr
        case .comics, .music, .video: return nil
        }
    }

    static func resolved(_ raw: [String]?) -> [SidebarEntry] {
        var seen = Set<SidebarEntry>()
        var items: [SidebarEntry] = []
        for item in (raw ?? []).compactMap(SidebarEntry.init(rawValue:)) where seen.insert(item).inserted {
            items.append(item)
        }
        for item in SidebarEntry.allCases where seen.insert(item).inserted {
            items.append(item)
        }
        return items
    }
}

// 上面一块是显示，下面一块是隐藏。两块分开，拖过去就换边。
struct SidebarLayout: Equatable {
    var visible: [SidebarEntry]
    var hidden: [SidebarEntry]

    static func load() -> SidebarLayout {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "eki.sidebarLayout"),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            return resolve(visible: stored.visible, hidden: stored.hidden)
        }
        return SidebarLayout(visible: SidebarEntry.resolved(defaults.stringArray(forKey: "eki.sidebarOrder")), hidden: [])
    }

    func save() {
        let stored = Stored(visible: visible.map(\.rawValue), hidden: hidden.map(\.rawValue))
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: "eki.sidebarLayout")
        }
    }

    private struct Stored: Codable {
        var visible: [String]
        var hidden: [String]
    }

    private static func resolve(visible rawVisible: [String], hidden rawHidden: [String]) -> SidebarLayout {
        var seen = Set<SidebarEntry>()
        var visible: [SidebarEntry] = []
        var hidden: [SidebarEntry] = []
        for item in rawVisible.compactMap(SidebarEntry.init(rawValue:)) where seen.insert(item).inserted {
            visible.append(item)
        }
        for item in rawHidden.compactMap(SidebarEntry.init(rawValue:)) where seen.insert(item).inserted {
            hidden.append(item)
        }
        for item in SidebarEntry.allCases where seen.insert(item).inserted {
            visible.append(item)
        }
        let legacy = rawVisible.contains("recent") || rawHidden.contains("recent")
        return SidebarLayout(
            visible: legacy ? Self.sketchOrder(visible) : visible,
            hidden: legacy ? Self.sketchOrder(hidden) : hidden
        )
    }

    // 旧侧栏是「全部、最近、ONScripter、Kirikiri」。导航图改成 Kirikiri 在 ONScripter 上面，只搬这一次。
    private static func sketchOrder(_ items: [SidebarEntry]) -> [SidebarEntry] {
        let galgame = items.filter { $0.group == .galgame }
        guard galgame == [.all, .ons, .krkr] else { return items }
        var result: [SidebarEntry] = []
        var placed = false
        for item in items {
            if item.group == .galgame {
                if !placed {
                    result.append(contentsOf: [.all, .krkr, .ons])
                    placed = true
                }
            } else {
                result.append(item)
            }
        }
        return result
    }

    func repaired() -> SidebarLayout {
        var seen = Set<SidebarEntry>()
        var visibleItems: [SidebarEntry] = []
        var hiddenItems: [SidebarEntry] = []
        for item in visible where seen.insert(item).inserted {
            visibleItems.append(item)
        }
        for item in hidden where seen.insert(item).inserted {
            hiddenItems.append(item)
        }
        for item in SidebarEntry.allCases where seen.insert(item).inserted {
            visibleItems.append(item)
        }
        return SidebarLayout(visible: visibleItems, hidden: hiddenItems)
    }
}

enum LaunchPrompt: Equatable {
    case mark
    case ask
    case done
}

enum ComicSort: String, CaseIterable, Identifiable {
    case title, recent, pages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "标题"
        case .recent: return "最近阅读"
        case .pages: return "页数"
        }
    }
}

struct ComicShelf: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var bookIDs: [String]

    static func load() -> [ComicShelf] {
        guard let data = UserDefaults.standard.data(forKey: "eki.comic.shelves"),
              let shelves = try? JSONDecoder().decode([ComicShelf].self, from: data) else { return [] }
        return shelves
    }

    static func save(_ shelves: [ComicShelf]) {
        if let data = try? JSONEncoder().encode(shelves) {
            UserDefaults.standard.set(data, forKey: "eki.comic.shelves")
        }
    }
}

struct GameShelf: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var gameIDs: [UUID]

    static func load() -> [GameShelf] {
        guard let data = UserDefaults.standard.data(forKey: "eki.game.shelves"),
              let shelves = try? JSONDecoder().decode([GameShelf].self, from: data) else { return [] }
        return shelves
    }

    static func save(_ shelves: [GameShelf]) {
        if let data = try? JSONEncoder().encode(shelves) {
            UserDefaults.standard.set(data, forKey: "eki.game.shelves")
        }
    }
}

enum ShelfDragItem: Equatable {
    case game(UUID)
    case comic(String)

    var payload: String {
        switch self {
        case .game(let id): return "eki:game:\(id.uuidString)"
        case .comic(let id): return "eki:comic:\(id)"
        }
    }

    init?(payload: String) {
        if payload.hasPrefix("eki:game:") {
            let raw = String(payload.dropFirst("eki:game:".count))
            guard let id = UUID(uuidString: raw) else { return nil }
            self = .game(id)
            return
        }
        if payload.hasPrefix("eki:comic:") {
            let raw = String(payload.dropFirst("eki:comic:".count))
            guard !raw.isEmpty else { return nil }
            self = .comic(raw)
            return
        }
        return nil
    }
}

@MainActor // 已发布状态都在主线程改，SwiftUI 才能安全刷新
final class AppModel: ObservableObject { // 书架模型。@Published 一变，订阅它的界面就重绘
    @Published var games: [GameRecord] = [] // 已入库的游戏。只有 reload() 会从 store 整表换入
    @Published var filter: ShelfFilter = .all // 侧栏当前筛选项。visibleGames 用它决定网格里留哪些
    @Published var sort: ShelfSort = .added // 网格排序。默认按加入时间，新的在前
    @Published var sortAscending = UserDefaults.standard.object(forKey: "eki.sortAscending") as? Bool ?? false {
        didSet { UserDefaults.standard.set(sortAscending, forKey: "eki.sortAscending") }
    }
    @Published var largeCovers = true { // 大封面还是小封面。一改就会写进 UserDefaults
        didSet { UserDefaults.standard.set(largeCovers, forKey: "eki.largeCovers") } // 下次启动 init 再读回来，视图大小不会丢
    }
    @Published var query = "" // 搜索框文字。visibleGames 用它匹配标题和引擎名
    @Published var importing = false // 为 true 时书架上盖一层「正在收入书架」进度卡
    @Published var importProgress = ImportProgress(fraction: 0, message: "准备导入") // 解压进度。导入回调在主线程写这里，进度条跟着动
    @Published var lastError: String? // 非空时 LibraryView 弹出「无法继续」
    @Published var statusMessage: String? // 底部短暂提示，例如「已加入某游戏」。界面约 2.6 秒后清掉
    @Published var playing: GameRecord? // 非空时全屏打开播放器；置 nil 播放器消失
    @Published var detail: GameRecord? // 非空时弹出详情。改名或换封面后会换成 store 里的新记录
    @Published var coverTarget: GameRecord? // 非空时弹出封面选择页，表示正在给这一部选封面
    @Published var coverResults: [VNDBTitle] = [] // VNDB 返回的候选。选择页用它画网格
    @Published var searchingCover = false // 为 true 且候选为空时，选择页显示「正在搜索 VNDB」
    @Published var livePlayTime: TimeInterval = 0 // 播放器顶栏的累计秒数。checkpoint 落盘后更新
    @Published var passwordPrompt: PasswordPrompt? // 非空时界面弹出密码输入框，等用户填
    @Published var scanDetail = "" // 进度卡第二行：当前在解压哪个文件、正在读取哪个目录
    @Published var scanIssues: [String] = [] // 这一轮扫描没处理成功的包和原因，界面上用横幅提示，不再静默
    @Published var scanCancelled = false // 用户点了「停止」，下面的 isCancelled 闭包会看到
    @Published var showSettings = false // 为 true 时弹出设置页
    @Published var darkMode = true { // 外观开关。默认深色，一改就写进 UserDefaults
        didSet { UserDefaults.standard.set(darkMode, forKey: "eki.darkMode") }
    }
    @Published var inboxSummary: String? // 启动扫描结束后的一句汇总，例如「解压 2 个包，加入 3 部游戏」
    @Published var comics: [ComicBook] = [] // database/comic/extracted 里扫到的书
    @Published var comicShelves: [ComicShelf] = ComicShelf.load() { // 漫画书柜。只记分类，不移动文件
        didSet { ComicShelf.save(comicShelves) }
    }
    @Published var comicShelfID: UUID? // 非空时漫画网格只显示这个书柜
    @Published var comicSort: ComicSort = ComicSort(rawValue: UserDefaults.standard.string(forKey: "eki.comic.sort") ?? "") ?? .title {
        didSet { UserDefaults.standard.set(comicSort.rawValue, forKey: "eki.comic.sort") }
    }
    @Published var comicSortAscending = UserDefaults.standard.object(forKey: "eki.comic.sortAscending") as? Bool ?? true {
        didSet { UserDefaults.standard.set(comicSortAscending, forKey: "eki.comic.sortAscending") }
    }
    @Published var creatingComicShelf = false // 为 true 时侧栏弹出新建书柜
    @Published var gameShelves: [GameShelf] = GameShelf.load() {
        didSet { GameShelf.save(gameShelves) }
    }
    @Published var gameShelfID: UUID?
    @Published var creatingGameShelf = false
    @Published var launchPrompt = LaunchPrompt.mark // 每次打开先出图标，再问今天想做什么
    @Published var sidebarLayout: SidebarLayout = SidebarLayout.load() {
        didSet { sidebarLayout.save() }
    }

    private func compare<T: Comparable>(_ lhs: T, _ rhs: T, ascending: Bool) -> Bool {
        lhs == rhs ? false : (ascending ? lhs < rhs : lhs > rhs)
    }

    func dropComic(_ bookID: String, on shelfID: UUID) {
        guard comicShelves.contains(where: { $0.id == shelfID }) else { return }
        guard comics.contains(where: { $0.id == bookID }) else { return }
        if let current = comicShelfID, current != shelfID {
            removeComic(bookID, from: current)
        }
        guard let index = comicShelves.firstIndex(where: { $0.id == shelfID }) else { return }
        if !comicShelves[index].bookIDs.contains(bookID) {
            comicShelves[index].bookIDs.append(bookID)
        }
        statusMessage = "已放进「\(comicShelves[index].name)」"
    }

    func removeComic(_ bookID: String, from shelfID: UUID, announce: Bool = false) {
        guard let index = comicShelves.firstIndex(where: { $0.id == shelfID }) else { return }
        let name = comicShelves[index].name
        comicShelves[index].bookIDs.removeAll { $0 == bookID }
        if announce { statusMessage = "已从「\(name)」拿出" }
    }

    func setSidebar(_ entry: SidebarEntry, hidden hide: Bool) {
        var visible = sidebarLayout.visible.filter { $0 != entry }
        var hiddenItems = sidebarLayout.hidden.filter { $0 != entry }
        if hide {
            hiddenItems = Self.place(entry, into: hiddenItems)
        } else {
            visible = Self.place(entry, into: visible)
        }
        sidebarLayout = SidebarLayout(visible: visible, hidden: hiddenItems)
    }

    func moveSidebar(_ entry: SidebarEntry, upward: Bool) {
        let inHidden = sidebarLayout.hidden.contains(entry)
        var pool = inHidden ? sidebarLayout.hidden : sidebarLayout.visible
        let peers = pool.indices.filter { pool[$0].group == entry.group }
        guard let at = pool.firstIndex(of: entry), let peerAt = peers.firstIndex(of: at) else { return }
        let neighbor = upward ? peerAt - 1 : peerAt + 1
        guard peers.indices.contains(neighbor) else { return }
        pool.swapAt(at, peers[neighbor])
        if inHidden { sidebarLayout.hidden = pool } else { sidebarLayout.visible = pool }
    }

    private static func place(_ entry: SidebarEntry, into pool: [SidebarEntry]) -> [SidebarEntry] {
        var result: [SidebarEntry] = []
        var inserted = false
        for item in pool {
            if !inserted, item.group.rawValue > entry.group.rawValue {
                result.append(entry)
                inserted = true
            }
            result.append(item)
        }
        if !inserted { result.append(entry) }
        return result
    }

    let store: LibraryStore // 磁盘书架。init 里一旦建好就不再换
    let inbox: Inbox // 「文件」里的 database/galgame 和 database/comic
    private var passwordContinuation: CheckedContinuation<String?, Never>? // 密码框的结果回传；同一时刻只有一个包在等密码
    private var pendingArchive: URL? // 正在解压、等密码的那个包
    private let workQueue = DispatchQueue(label: "app.eki.import", qos: .userInitiated) // 解压、遍历、写盘都排这里，主线程只更新界面
    private let engineOverlay = KREngineOverlay() // 引擎运行时盖在上面的「返回书架」
    private let scanControl = ScanControl() // 后台线程读它判断要不要停；主线程点「停止」就置位
    private let progressLock = NSLock() // 节流用的锁：后台每秒可能回调上千次，不能每次都跳主线程
    private var lastProgressAt = Date.distantPast // 上一次真正送到界面的时间
    private var sessionID: UUID? // 当前正在计时的游戏 id。不在播放时为 nil，checkpoint 会直接返回
    private var sessionStart: Date? // 这一小段计时的起点。落盘后重置成现在，避免同一段被加两次
    private var heartbeat: Timer? // 播放中每 15 秒调一次 checkpoint，闪退时最多丢 15 秒

    init() { // 启动时定位书架目录，读出已有游戏和封面大小偏好
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] // 系统给本 App 的「应用支持」目录，用户在「文件」里通常看不到
            .appendingPathComponent("Eki", isDirectory: true) // 绘匣自己的子目录。解压后的游戏放这里，不和文稿里的原始包混在一起
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] // 「文件」App 里能看到的文稿目录，用来扫描用户丢进来的包
        if let stored = try? LibraryStore(storageRoot: support, documentsRoot: documents) { // 正式目录能创建就用它
            store = stored
        } else { // 正式目录失败才退到临时目录，否则 App 起不来
            let fallback = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("EkiFallback", isDirectory: true) // 临时目录，系统可能清掉，所以要告诉用户
            store = try! LibraryStore(storageRoot: fallback, documentsRoot: documents) // 临时目录再失败就没有书架可显示
            lastError = "书架目录无法创建，已暂时使用临时目录。" // 进书架后立刻弹出，避免用户以为导入丢了
        }
        inbox = Inbox(documentsRoot: documents) // 「文件」里能看到的绘匣游戏文件夹，启动时自动扫
        games = store.games // 把磁盘上已有的记录灌进界面列表
        largeCovers = UserDefaults.standard.object(forKey: "eki.largeCovers") as? Bool ?? true // 没存过偏好时默认大封面。这次赋值会再触发上面的 didSet 写回
        darkMode = UserDefaults.standard.object(forKey: "eki.darkMode") as? Bool ?? true // 没存过就默认深色，和原来的观感一致
    }

    var visibleGames: [GameRecord] { // 侧栏筛选、搜索框、排序之后，网格真正要画的那一份
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() // 去掉首尾空白再小写。空字符串表示不按标题过滤
        var items = games.filter { game in // 先按侧栏缩小范围，搜索和排序都在这个结果上做
            switch filter {
            case .all: return true // 全部：一本不丢
            case .recent: return game.lastPlayedAt != nil // 最近：只留打开过的。从没玩过的 lastPlayedAt 是 nil
            case .ons: return game.engine == .ons // 只留 ONScripter
            case .krkr: return game.engine == .krkr // 只留 Kirikiri
            }
        }
        if let shelfID = gameShelfID, let shelf = gameShelves.first(where: { $0.id == shelfID }) {
            let ids = Set(shelf.gameIDs)
            items = items.filter { ids.contains($0.id) }
        }
        if !needle.isEmpty { // 搜索框有字才再滤一层，避免空搜索把列表清空
            items = items.filter { $0.title.lowercased().contains(needle) || $0.engine.displayName.lowercased().contains(needle) } // 标题或引擎短名包含关键字才留下
        }
        switch sort { // 排序只改顺序，不改哪些游戏可见。升序是从小到大，降序反过来。
        case .name:
            items.sort {
                let order = $0.title.localizedStandardCompare($1.title)
                return sortAscending ? order == .orderedAscending : order == .orderedDescending
            }
        case .recent:
            items.sort { compare($0.lastPlayedAt ?? .distantPast, $1.lastPlayedAt ?? .distantPast, ascending: sortAscending) }
        case .playTime:
            items.sort { compare($0.playTimeSeconds, $1.playTimeSeconds, ascending: sortAscending) }
        case .added:
            items.sort { compare($0.addedAt, $1.addedAt, ascending: sortAscending) }
        }
        return items // 网格 ForEach 用的就是这个数组，不是 games 原文
    }

    func reload() { // 磁盘记录有变时整表换进 games，并让正在播放的那一条跟上新数据
        games = store.games // 界面列表的唯一刷新入口
        pruneGameShelves()
        if let playing, let fresh = games.first(where: { $0.id == playing.id }) { // 播放中改了时长或次数，全屏不能继续拿着旧记录
            self.playing = fresh // 换成刚读出的那条，顶栏和次数才是新的
        }
    }

    func coverImageURL(_ game: GameRecord) -> URL? { // 给卡片和详情一个能直接加载的封面地址。没有或文件丢了就返回 nil，界面改画占位
        guard let url = store.coverURL(for: game), FileManager.default.fileExists(atPath: url.path) else { return nil } // 记录里有封面名，并且磁盘上真的有这个文件
        return url // 文件在，封面视图用这个地址解码
    }

    func importURLs(_ urls: [URL], announceErrors: Bool = true) async { // 把用户选中的包或文件夹逐个入库。静默扫描时 announceErrors 为 false，失败不弹窗
        guard !importing else { return } // 已经在导就不重入，避免两轮进度互相覆盖
        importing = true // 打开进度卡
        defer { importing = false } // 无论成功、失败还是中途返回，离开函数都关掉进度卡
        var imported: [GameRecord] = [] // 这一轮真正新入库的，用来写提示和自动搜封面
        for url in urls { // 文件选择器可以一次多选，这里一个一个处理
            let accessing = url.startAccessingSecurityScopedResource() // 「文件」选出的地址带安全作用域，不先申请就读不到
            defer { if accessing { url.stopAccessingSecurityScopedResource() } } // 这一项处理完就还回权限，避免一直占着
            do {
                imported.append(contentsOf: try await importOne(url)) // 加密包会在里面弹密码框重试
            } catch {
                if announceErrors { lastError = describe(error) } // 手动导入才弹错。静默扫描失败就跳过这一项
            }
        }
        reload() // 新记录进列表。进度卡还在，但网格已经能看到新游戏
        announce(imported) // 底部提示 + 自动搜封面
    }

    // 把所有耗时活（解压、遍历目录、写 library.json）放到后台串行队列；界面只等结果，不会卡住。
    private func perform<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            workQueue.async {
                do { continuation.resume(returning: try body()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    // 后台线程把进度送回来。@Published 只能在主线程改，所以跳一次。
    private func relay(_ update: ImportProgress) {
        importProgress = update
        scanDetail = update.message
    }

    // 进度节流：解压大包时可能每个文件都回调一次，几万次跳主线程会把界面压死。
    // 这里最多每 0.12 秒送一次，显式进度（fraction >= 1）和「正在解压」这种关键节点必送。
    private func progressSink() -> (ImportProgress) -> Void {
        { [weak self] update in
            guard let self else { return }
            self.progressLock.lock()
            let now = Date()
            let important = update.fraction >= 1 || update.message.hasPrefix("正在解压") || update.message.hasPrefix("正在读取")
            let due = now.timeIntervalSince(self.lastProgressAt) > 0.12 || important
            if due { self.lastProgressAt = now }
            self.progressLock.unlock()
            guard due else { return }
            Task { @MainActor in self.relay(update) }
        }
    }

    func requestCancelScan() {
        scanCancelled = true // 让后台的循环下一轮退出
        scanControl.cancel()
    }

    // 这个包是不是要密码：先问再解，免得后台解压到一半才弹框、界面看起来像卡住。
    // 把底层错误统一成一句能看懂的话。以前这里会退化成「EkiCore.EkiError错误1」。
    private func describe(_ error: Error) -> String {
        if let eki = error as? EkiError { return eki.message }
        let ns = error as NSError
        if ns.domain == "EkiCore.EkiError" { return ns.localizedDescription }
        return ns.localizedDescription
    }

    private func archiveNeedsPassword(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "zip", "cbz": return ZipExtractor.isEncrypted(url)
        case "7z": return SevenZipExtractor.isEncrypted(url)
        default: return false
        }
    }

    // 导入单个包：需要密码就在主线程问，再带密码去后台解；错一次再问一次。
    private func importOne(_ url: URL) async throws -> [GameRecord] {
        var password: String? = nil
        if archiveNeedsPassword(url) {
            guard let entered = await requestPassword(archiveName: url.lastPathComponent, incorrect: false) else {
                throw EkiError("已跳过需要密码的「\(url.lastPathComponent)」。")
            }
            password = entered
        }
        var attempts = 0
        while true {
            do {
                let sink = progressSink()
                let control = scanControl
                return try await perform { [store] in
                    try PackageImporter.importItem(at: url, library: store, password: password, isCancelled: { control.isCancelled }, progress: sink)
                }
            } catch let need as ArchivePasswordRequired {
                attempts += 1
                guard attempts <= 4 else { throw EkiError("「\(need.archiveName)」的密码试了太多次，先跳过。") }
                guard let entered = await requestPassword(archiveName: need.archiveName, incorrect: need.incorrect) else {
                    throw EkiError("已跳过需要密码的「\(need.archiveName)」。")
                }
                password = entered // 带着这次输入的密码回到循环开头重试
            }
        }
    }

    private func folderNeedsImport(_ folder: URL, announce: Bool) -> Bool {
        let name = folder.lastPathComponent
        let prefix = "database/galgame/extracted/\(name)"
        if games.contains(where: { $0.sourceFolder == prefix || $0.sourceFolder?.hasPrefix(prefix + "/") == true }) { return false }
        if inbox.entries()["folder:\(name)"]?.status == .ignored { return false }
        if inbox.entries()["folder:\(name)"]?.status == .failed, !announce { return false }
        if inbox.entries()["folder:\(name)"]?.status == .done { return false }
        return true
    }

    private func archiveNeedsWork(_ archive: URL, announce: Bool) -> Bool {
        let key = archive.lastPathComponent
        let signature = inbox.signature(of: archive) ?? (0, 0)
        guard let entry = inbox.entries()[key],
              entry.size == signature.0, abs(entry.modified - signature.1) < 1 else { return true }
        switch entry.status {
        case .done, .ignored: return false
        case .failed: return announce
        case .pending: return true
        }
    }

    // 启动扫描：先认「已解压」里现成的游戏，再处理「安装包」里还没解过的压缩包。
    // 已经登记过且包没变的跳过；包换过（大小或修改时间变了）才重解。
    func prepareInbox(announce: Bool = false) async {
        guard !importing else { return } // 手动导入进行中就不打断
        do {
            try inbox.prepare() // 确保 database 下面的目录都在，并把旧的「游戏库」挪过去
        } catch {
            lastError = describe(error)
            return
        }
        rewriteLegacyGameFolders()
        let extractedRoot = inbox.extracted
        try? await perform { Self.cleanInterrupted(extractedRoot) } // 删半成品目录可能很大，放后台，别卡首屏
        let pendingFolders = inbox.extractedFolders().filter { folderNeedsImport($0, announce: announce) }
        let pendingArchives = inbox.archiveItems().filter { archiveNeedsWork($0, announce: announce) }
        if pendingFolders.isEmpty, pendingArchives.isEmpty, !announce {
            await refreshComics()
            Task { await replaceBundledCovers() }
            return
        }
        importing = true
        scanControl.reset() // 新的一轮，取消开关归零
        scanCancelled = false
        defer { importing = false; scanDetail = "" }
        var added: [GameRecord] = []
        var extractedCount = 0
        var issues: [String] = []

        // 用户可能把压缩包放在文稿根目录，而不是「安装包」。顺手挪进去，避免「放进去了却没反应」。
        for item in store.dropboxItems() where ["zip", "7z"].contains(item.pathExtension.lowercased()) {
            let target = inbox.archives.appendingPathComponent(item.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: target) }
            if (try? FileManager.default.moveItem(at: item, to: target)) != nil {
                issues.append("已把文稿根目录的「\(item.lastPathComponent)」移到 database/galgame/archives")
            }
        }

        for folder in pendingFolders { // 1. 已经解开、但还没登记的目录
            let name = folder.lastPathComponent
            let prefix = "database/galgame/extracted/\(name)" // 游戏根可能在这层下面一层，所以按前缀判断
            if games.contains(where: { $0.sourceFolder == prefix || $0.sourceFolder?.hasPrefix(prefix + "/") == true }) { continue } // 已在书架
            if inbox.entries()["folder:\(name)"]?.status == .ignored { continue } // 用户删过，不再自动加回
            if inbox.entries()["folder:\(name)"]?.status == .failed, !announce { continue } // 上次失败，静默启动时不反复试；手动扫描才重试
            relay(ImportProgress(fraction: 0.1, message: "正在读取 \(name)"))
            do {
                var records = try await importFolder(folder) // 后台读原目录并登记，不复制
                if records.isEmpty, await unpackNested(in: folder) {
                    records = try await importFolder(folder) // 包里还套着压缩包：解开再登记一次
                }
                if records.isEmpty {
                    try? inbox.recordFolder(name, status: .failed, error: "目录里没有可识别的游戏")
                    issues.append("「\(name)」里没认出游戏")
                } else {
                    added.append(contentsOf: records)
                    try? inbox.recordFolder(name, status: .done)
                }
            } catch {
                issues.append("「\(name)」：\(describe(error))")
                try? inbox.recordFolder(name, status: .failed, error: describe(error))
            }
        }

        let archives = pendingArchives // 2. 还没处理过、或换过的压缩包。已经入库的不再检查。
        for (index, archive) in archives.enumerated() {
            let key = archive.lastPathComponent
            let signature = inbox.signature(of: archive) ?? (0, 0)
            let progressBase = 0.2 + 0.7 * Double(index) / Double(max(archives.count, 1))

            if let entry = inbox.entries()[key],
               entry.size == signature.0, abs(entry.modified - signature.1) < 1 { // 同一个包
                switch entry.status {
                case .done, .ignored:
                    continue // 处理过、用户删过，本轮都不再动
                case .failed:
                    if !announce { continue } // 静默启动不反复试坏包；手动「重新扫描」才重来
                case .pending:
                    if let folder = inbox.entries()[key]?.folder {
                        let records = (try? await importFolder(inbox.extracted.appendingPathComponent(folder, isDirectory: true))) ?? []
                        if records.isEmpty { issues.append("「\(key)」解压后没认出游戏") } else { added.append(contentsOf: records) }
                    }
                    continue
                }
            }

            let folderName = inbox.folderName(for: archive) // 解压目标目录名
            let target = inbox.extracted.appendingPathComponent(folderName, isDirectory: true)
            relay(ImportProgress(fraction: progressBase, message: "正在解压 \(key)"))
            do {
                try await extractArchive(archive, to: target) // 清旧目录、解压、写标记全在后台
                extractedCount += 1
                var records = try await importFolder(target) // 解压完直接登记，不复制
                if records.isEmpty, await unpackNested(in: target) {
                    records = try await importFolder(target) // 7z 里还套着 zip：再解一层再登记
                }
                if records.isEmpty {
                    try? inbox.record(archive, folder: folderName, status: .failed, error: "解压后没找到游戏")
                    issues.append("「\(key)」解压后没认出游戏")
                } else {
                    added.append(contentsOf: records)
                    try? inbox.record(archive, folder: folderName, status: .done)
                }
            } catch let error as ArchivePasswordRequired {
                try? inbox.record(archive, folder: folderName, status: .failed, error: describe(error)) // 记住失败，下次启动不再卡在这里
                issues.append("「\(key)」需要密码，已跳过")
            } catch {
                try? inbox.record(archive, folder: folderName, status: .failed, error: describe(error))
                issues.append("「\(key)」：\(describe(error))")
            }
        }

        reload()
        Task { await replaceBundledCovers() }
        var pieces: [String] = []
        if !added.isEmpty { pieces.append("加入 \(added.count) 部游戏") }
        if extractedCount > 0 { pieces.append("解压 \(extractedCount) 个包") }
        if !pieces.isEmpty { statusMessage = pieces.joined(separator: "，") }
        if announce {
            if pieces.isEmpty { statusMessage = "没有新的压缩包要处理。" }
            if !issues.isEmpty { lastError = issues.joined(separator: "\n") } // 手动扫描把问题摊开说，不再静默
        }
        inboxSummary = pieces.isEmpty ? nil : pieces.joined(separator: "，")
        let comicProblems = await refreshComics()
        issues.append(contentsOf: comicProblems)
        scanIssues = issues // 失败的包摊在界面上：哪一份、什么原因
        for game in added {
            await searchCover(for: game, automatic: true) // 封面搜索不挡「已加入」提示
        }
    }

    func addComicShelf(named raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let shelf = ComicShelf(id: UUID(), name: name, bookIDs: [])
        comicShelves.append(shelf)
        comicShelfID = shelf.id
    }

    func renameComicShelf(_ id: UUID, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = comicShelves.firstIndex(where: { $0.id == id }) else { return }
        comicShelves[index].name = name
    }

    func deleteComicShelf(_ id: UUID) {
        comicShelves.removeAll { $0.id == id }
        if comicShelfID == id { comicShelfID = nil }
    }

    func addGameShelf(named raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let shelf = GameShelf(id: UUID(), name: name, gameIDs: [])
        gameShelves.append(shelf)
        gameShelfID = shelf.id
        filter = .all
    }

    func renameGameShelf(_ id: UUID, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = gameShelves.firstIndex(where: { $0.id == id }) else { return }
        gameShelves[index].name = name
    }

    func deleteGameShelf(_ id: UUID) {
        gameShelves.removeAll { $0.id == id }
        if gameShelfID == id { gameShelfID = nil }
    }

    func dropGame(_ gameID: UUID, on shelfID: UUID) {
        guard games.contains(where: { $0.id == gameID }) else { return }
        guard gameShelves.contains(where: { $0.id == shelfID }) else { return }
        if let current = gameShelfID, current != shelfID {
            removeGame(gameID, from: current)
        }
        guard let index = gameShelves.firstIndex(where: { $0.id == shelfID }) else { return }
        if !gameShelves[index].gameIDs.contains(gameID) {
            gameShelves[index].gameIDs.append(gameID)
        }
        statusMessage = "已放进「\(gameShelves[index].name)」"
    }

    func removeGame(_ gameID: UUID, from shelfID: UUID, announce: Bool = false) {
        guard let index = gameShelves.firstIndex(where: { $0.id == shelfID }) else { return }
        let name = gameShelves[index].name
        gameShelves[index].gameIDs.removeAll { $0 == gameID }
        if announce { statusMessage = "已从「\(name)」拿出" }
    }

    private func pruneGameShelves() {
        let live = Set(games.map(\.id))
        var copy = gameShelves
        var changed = false
        for index in copy.indices {
            let kept = copy[index].gameIDs.filter { live.contains($0) }
            if kept != copy[index].gameIDs {
                copy[index].gameIDs = kept
                changed = true
            }
        }
        if changed { gameShelves = copy }
    }

    func toggleComic(_ bookID: String, shelf id: UUID) {
        guard let index = comicShelves.firstIndex(where: { $0.id == id }) else { return }
        if let at = comicShelves[index].bookIDs.firstIndex(of: bookID) {
            comicShelves[index].bookIDs.remove(at: at)
        } else {
            comicShelves[index].bookIDs.append(bookID)
        }
    }

    private func pruneComicShelves() {
        let live = Set(comics.map(\.id))
        var copy = comicShelves
        var changed = false
        for index in copy.indices {
            let kept = copy[index].bookIDs.filter { live.contains($0) }
            if kept != copy[index].bookIDs {
                copy[index].bookIDs = kept
                changed = true
            }
        }
        if changed { comicShelves = copy }
    }

    // 和游戏安装包一样：先把「漫画」里还没解过的压缩包解开，再按解开的图片编目录。
    @discardableResult
    func refreshComics(reportErrors: Bool = false) async -> [String] {
        let archives = inbox.comicArchives
        let extracted = inbox.comicExtracted
        try? FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let jobs = ComicStore.extractJobs(in: archives, extracted: extracted).filter { !$0.isFresh }
        var problems: [String] = []
        if !jobs.isEmpty {
            let alreadyImporting = importing
            if !alreadyImporting {
                importing = true
                scanCancelled = false
                scanControl.reset()
            }
            defer { if !alreadyImporting { importing = false; scanDetail = "" } }
            for (index, job) in jobs.enumerated() {
                if scanControl.isCancelled { break }
                let name = job.source.lastPathComponent
                relay(ImportProgress(fraction: Double(index) / Double(jobs.count), message: "正在解压 \(name)"))
                do {
                    try await extractArchive(job.source, to: job.destination)
                    _ = await unpackNested(in: job.destination)
                    ComicStore.markExtracted(job.source, archives: archives)
                } catch is ArchivePasswordRequired {
                    problems.append("「\(name)」需要密码，已跳过")
                } catch {
                    problems.append("「\(name)」：\(describe(error))")
                }
            }
        }
        let books = await Task.detached(priority: .utility) { ComicStore.scan(extracted) }.value
        comics = books
        pruneComicShelves()
        if reportErrors, !problems.isEmpty { lastError = problems.joined(separator: "\n") }
        return problems
    }

    // 后台清理「已解压」里带 .eki-extracting 标记的半成品目录。
    private static func cleanInterrupted(_ root: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        for item in items {
            let marker = item.appendingPathComponent(".eki-extracting")
            if FileManager.default.fileExists(atPath: marker.path) {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    // 导入一个已解压的目录（原地登记，不复制），整个过程在后台。
    private func importFolder(_ folder: URL) async throws -> [GameRecord] {
        let sink = progressSink()
        let control = scanControl
        return try await perform { [store] in
            try PackageImporter.importItem(at: folder, library: store, inPlace: true, isCancelled: { control.isCancelled }, progress: sink)
        }
    }

    // 解压结果里还套着 zip/7z 时（分流用的包裹包），往下找两层、解开、删掉原包。
    private func unpackNested(in root: URL) async -> Bool {
        var worked = false
        func scan(_ dir: URL, depth: Int) async {
            guard depth <= 2 else { return }
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
            for item in items {
                let ext = item.pathExtension.lowercased()
                if ext == "zip" || ext == "cbz" || ext == "7z" {
                    let folder = dir.appendingPathComponent(item.deletingPathExtension().lastPathComponent, isDirectory: true)
                    do {
                        try await extractArchive(item, to: folder) // 复用同一套密码流程
                        try? FileManager.default.removeItem(at: item)
                        worked = true
                    } catch {
                        // 嵌套包失败不影响外层已解出的内容
                    }
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    await scan(item, depth: depth + 1)
                }
            }
        }
        await scan(root, depth: 0)
        return worked
    }

    // 把一个压缩包解到目录里。密码在主线程问，写盘在后台。
    private func extractArchive(_ archive: URL, to folder: URL) async throws {
        var password: String? = nil
        if archiveNeedsPassword(archive) {
            guard let entered = await requestPassword(archiveName: archive.lastPathComponent, incorrect: false) else {
                throw ArchivePasswordRequired(archiveName: archive.lastPathComponent, incorrect: false)
            }
            password = entered
        }
        var attempts = 0
        while true {
            do {
                let sink = progressSink()
                let isSevenZip = archive.pathExtension.lowercased() == "7z"
                let control = scanControl
                try await perform {
                    // 大目录的删除/创建放在后台，否则首屏会被几十 GB 的残包卡住
                    if FileManager.default.fileExists(atPath: folder.path) {
                        try? FileManager.default.removeItem(at: folder)
                    }
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let marker = folder.appendingPathComponent(".eki-extracting")
                    try? Data().write(to: marker) // 中途被杀能看出这是半成品
                    if isSevenZip {
                        try SevenZipExtractor.extract(from: archive, to: folder, password: password, isCancelled: { control.isCancelled }, progress: sink)
                    } else {
                        try ZipExtractor.extract(from: archive, to: folder, password: password, isCancelled: { control.isCancelled }, progress: sink)
                    }
                    try? FileManager.default.removeItem(at: marker) // 解完去掉标记
                }
                return
            } catch let need as ArchivePasswordRequired {
                attempts += 1
                guard attempts <= 4 else { throw EkiError("「\(need.archiveName)」的密码试了太多次。") }
                guard let entered = await requestPassword(archiveName: need.archiveName, incorrect: need.incorrect) else {
                    throw need // 用户取消，交给上层记成失败
                }
                password = entered
            }
        }
    }

    // 停在密码框上等用户输入。返回 nil 表示用户点了取消。
    private func requestPassword(archiveName: String, incorrect: Bool) async -> String? {
        await withCheckedContinuation { continuation in
            passwordContinuation = continuation
            passwordPrompt = PasswordPrompt(archiveName: archiveName, incorrect: incorrect)
        }
    }

    func submitPassword(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        passwordPrompt = nil // 先关框，再放行等待中的解压
        passwordContinuation?.resume(returning: trimmed.isEmpty ? nil : trimmed)
        passwordContinuation = nil
    }

    func cancelPassword() {
        passwordPrompt = nil
        passwordContinuation?.resume(returning: nil) // 让解压流程收到「用户放弃」，记成失败并继续后面的包
        passwordContinuation = nil
    }

    func scanDocuments(quiet: Bool = false) async { // 保留旧入口名：现在等价于重新扫一遍游戏文件夹
        await prepareInbox(announce: !quiet)
    }

    // 底部提示 + 新游戏自动配封面。
    private func announce(_ imported: [GameRecord]) {
        if !imported.isEmpty {
            statusMessage = imported.count == 1 ? "已加入「\(imported[0].title)」" : "已加入 \(imported.count) 个游戏"
        }
        for game in imported {
            Task { await searchCover(for: game, automatic: true) }
        }
    }

    // 旧记录写的是「游戏库/…」。目录挪到 database 下面之后，把这条路径改掉，不然书架找不到游戏。
    private func rewriteLegacyGameFolders() {
        let rewrites = [
            ("游戏库/Galgame/已解压/", "database/galgame/extracted/"),
            ("游戏库/已解压/", "database/galgame/extracted/")
        ]
        var changed = false
        for game in store.games {
            guard let source = game.sourceFolder else { continue }
            guard let match = rewrites.first(where: { source.hasPrefix($0.0) }) else { continue }
            let updated = match.1 + source.dropFirst(match.0.count)
            try? store.update(game.id) { $0.sourceFolder = updated }
            changed = true
        }
        if changed { reload() }
    }

    func delete(_ game: GameRecord) { // 从书架和磁盘删掉这一部。确认对话框在 LibraryView，这里只执行
        if playing?.id == game.id { stopPlaying() } // 正在玩的不能留着计时器和全屏，先停再删
        var sharesFolder = false // 同一个解压目录里是否还有别的游戏
        if let source = game.sourceFolder {
            let components = source.split(separator: "/")
            let parts = Array(components)
            let root: String
            if let index = parts.firstIndex(of: "extracted"), index + 1 < parts.count {
                root = parts.prefix(index + 2).joined(separator: "/") // database/galgame/extracted/<名字>
            } else {
                root = source
            }
            sharesFolder = games.contains { other in
                other.id != game.id && (other.sourceFolder == root || other.sourceFolder?.hasPrefix(root + "/") == true)
            }
            if sharesFolder {
                try? store.forget(game.id) // 目录里还有别的游戏，只把这一条移出书架，不删文件
            }
        }
        if !sharesFolder {
            try? store.delete(game.id) // 删目录和记录。失败就保持原列表，不假装已经移出
        }
        if let source = game.sourceFolder, !sharesFolder { // 整目录都删掉了，记成 ignored，下次启动不会又加回来
            try? inbox.markIgnored(folder: URL(fileURLWithPath: source).lastPathComponent)
        }
        reload() // 网格去掉这一部
    }

    func rename(_ game: GameRecord, to title: String) { // 详情页保存标题。空标题直接忽略，避免书架出现无名卡片
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines) // 只去掉首尾空白，中间空格留着
        guard !trimmed.isEmpty else { return } // 空标题不写盘，书架上不会出现无名卡片
        try? store.update(game.id) { $0.title = trimmed } // 写进记录。封面文件名不跟着改
        reload()
        detail = store.games.first { $0.id == game.id } // 详情 sheet 绑的是 detail。不换成新记录的话，标题会停在打开时的旧值
    }

    func usesNativeEngine(_ game: GameRecord) -> Bool {
        game.engine == .krkr && !game.canLaunch && game.archiveNames.contains {
            $0.lowercased().hasSuffix(".xp3")
        }
    }

    func usesNativeONS(_ game: GameRecord) -> Bool { game.engine == .ons }

    func canStart(_ game: GameRecord) -> Bool { game.canLaunch || usesNativeEngine(game) || usesNativeONS(game) }

    func play(_ game: GameRecord) { // 开始一部游戏。不能启动的改开详情；能启动的记一次会话并打开全屏
        if usesNativeEngine(game) {
            startEngine(game)
            return
        }
        if usesNativeONS(game) {
            startONS(game)
            return
        }
        guard game.canLaunch else { // 没有入口脚本就不能进播放器。canLaunch 在导入识别时写进记录
            detail = game // 详情页里有 launchNote，说明为什么不能直接运行
            return
        }
        checkpoint() // 如果上一部还没结算，先把那段时长落盘，再换 session
        sessionID = game.id // 之后的 checkpoint 都记到这部
        sessionStart = Date() // 这一段的起点
        livePlayTime = game.playTimeSeconds // 顶栏先显示已有累计，不等 15 秒心跳
        try? store.update(game.id) { game in // 打开就算一次，即使马上返回
            game.sessionCount += 1 // 「打开 N 次」靠这个数
            game.lastPlayedAt = Date() // 「最近」筛选和排序靠这个时间
        }
        reload() // 次数和时间写进列表
        playing = store.games.first { $0.id == game.id } // 用刚写过的记录打开全屏，避免次数还是旧的
        heartbeat?.invalidate() // 停掉上一个计时器，防止两部游戏各跳一次
        heartbeat = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in // 每 15 秒把这段时长加上去
            Task { @MainActor in self?.checkpoint() } // Timer 回调不保证在 MainActor 上，跳回来再改模型
        }
    }

    // 用 krkrsdl2 真引擎跑 KRKR 游戏：主线程按帧驱动，SDL 自己建窗口，再叠「返回书架」浮层。
    private func startEngine(_ game: GameRecord) {
        let directory = store.gameDirectory(game)
        checkpoint()
        let started = KREngine.shared.start(gameDirectory: directory, gameID: game.id.uuidString) { [weak self] in
            self?.stopEngine()
        }
        guard started else {
            lastError = KREngine.shared.consumeStartupError() ?? "真引擎启动失败。"
            return
        }
        sessionID = game.id
        sessionStart = Date()
        livePlayTime = game.playTimeSeconds
        try? store.update(game.id) { record in
            record.sessionCount += 1
            record.lastPlayedAt = Date()
        }
        reload()
        engineOverlay.show(in: KREngine.shared.windowScene) { KREngine.shared.quit() }
    }

    // ONScripter：主线程进脚本，直到游戏结束或点导航栏上的「书架」。
    private func startONS(_ game: GameRecord) {
        if KREngine.shared.isRunning {
            lastError = "Kirikiri 还在运行。先返回书架，再打开这部游戏。"
            return
        }
        let directory = store.gameDirectory(game)
        checkpoint()
        sessionID = game.id
        sessionStart = Date()
        livePlayTime = game.playTimeSeconds
        let started = ONSRuntime.shared.start(gameDirectory: directory, gameID: game.id.uuidString)
        if started {
            try? store.update(game.id) { record in
                record.sessionCount += 1
                record.lastPlayedAt = Date()
            }
        }
        stopEngine()
        if !started {
            lastError = ONSRuntime.shared.consumeStartupError() ?? "ONScripter 启动失败。"
        }
    }

    private var shelfScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }

    // 按游戏设置脚本编码（空=回退全局/引擎默认）。
    func encoding(for game: GameRecord) -> String {
        EngineSettings.encoding(for: game.id.uuidString)
    }

    func setEncoding(_ encoding: String, for game: GameRecord) {
        EngineSettings.setEncoding(encoding, for: game.id.uuidString)
        objectWillChange.send()
    }

    private func stopEngine() {
        checkpoint()
        sessionID = nil
        sessionStart = nil
        engineOverlay.hide()
        reload()
    }

    func stopPlaying() { // 退出全屏时结算这一段，并清掉会话，书架时长才会停
        checkpoint() // 把不足 15 秒的尾巴也记上
        heartbeat?.invalidate() // 不 invalidate 的话，返回书架后仍每 15 秒写盘
        heartbeat = nil // 计时器已经停掉，引用也丢掉，避免以后误用
        sessionID = nil // checkpoint 看到 nil 就不再累加
        sessionStart = nil // 没有起点，下一次 play 会重新记
        playing = nil // 全屏 cover 的 item 变 nil，播放器消失
        reload() // 书架拿到刚落盘的时长
    }

    func checkpoint() { // 把「从 sessionStart 到现在」的秒数加进这部的累计时长，然后把起点拨到现在
        guard let sessionID, let sessionStart else { return } // 没在玩就什么都不写
        let delta = Date().timeIntervalSince(sessionStart) // 这一小段过了多少秒
        guard delta > 0.4 else { return } // 不到 0.4 秒的连点或重复调用丢掉，避免把同一刻记两次
        try? store.addPlayTime(delta, to: sessionID) // 加到磁盘记录，不是只改内存
        self.sessionStart = Date() // 起点重置。下次心跳只加新的一段，不会把 delta 再加一遍
        reload()
        livePlayTime = store.games.first { $0.id == sessionID }?.playTimeSeconds ?? livePlayTime // 顶栏跟磁盘走。读失败就保持刚才显示的数
    }

    // 包里的 icon.png 如果已经被当成封面，清掉再去 VNDB 匹配。相册选的图对不上包内文件，不会被清。
    func replaceBundledCovers() async {
        let copied = store.games.filter { game in
            guard game.vndbID == nil, let cover = store.coverURL(for: game) else { return false }
            return LocalCover.sameBytes(cover: cover, gameDirectory: store.gameDirectory(game))
        }
        for game in copied {
            try? store.clearCover(for: game.id)
            await searchCover(for: game, automatic: true)
        }
        if !copied.isEmpty { reload() }
    }

    func searchCover(for game: GameRecord, automatic: Bool) async { // 用书名问 VNDB。标题对得上就直接装上；系列有好几部时打开选择页
        searchingCover = true // 选择页如果开着，会看到转圈
        defer { searchingCover = false } // 成功、没结果、网络失败都要关掉转圈
        do {
            var results: [VNDBTitle] = []
            for query in CoverMatch.lookupTitles(for: game.title) { // 先原标题，搜空再试万花镜→万华镜这类写法
                let found = try await VNDBClient.search(title: query)
                if !found.isEmpty {
                    results = found
                    break
                }
            }
            guard !results.isEmpty else { // VNDB 没有候选
                if !automatic { lastError = "VNDB 没有找到「\(game.title)」。可以改个标题再搜，或从相册选封面。" } // 自动匹配失败不弹窗，避免每导入一部就打断
                return
            }
            let series = CoverMatch.seriesHits(query: game.title, results: results)
            if automatic, let best = results.first(where: { CoverMatch.isStrong(query: game.title, candidate: $0) })
                ?? (series.count == 1 ? series.first : nil),
               let url = best.imageURL ?? best.thumbnailURL { // 有大图用大图，否则用缩略图
                try await applyCover(from: url, vndbID: best.id, to: game.id) // 下载并写成这本书的封面，同时记下 VNDB 条目 id
                statusMessage = "已匹配封面：\(best.title)" // 告诉用户套上的是哪一条，方便发现错配
                return // 自动成功就不再打开选择页
            }
            if !automatic || series.count > 1 { // 手动搜索，或系列有多部、不能替用户挑错封面
                coverTarget = game // 书架根据这个值弹出封面选择页
                coverResults = series.count > 1 ? series : results // 系列只列出对得上的那几部
            }
        } catch {
            if !automatic { lastError = error.localizedDescription } // 自动搜封面断网时静默，手动才把错误给用户
        }
    }

    func applyCover(from url: URL, vndbID: String?, to id: UUID) async throws { // 从网络地址下载封面，存进这本书，并记下 VNDB id
        let data = try await VNDBClient.download(url) // 网络下载图片字节
        let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension // 没有后缀就当 jpg，否则沿用原后缀，保存后的文件名才对得上
        _ = try store.saveCover(data, for: id, fileExtension: ext) // 写入封面目录，并在记录里记下文件名。返回值这里用不到
        if let vndbID { // 有条目 id 才写。相册选图不走这个函数
            try store.update(id) { $0.vndbID = vndbID }
        }
        reload() // 卡片才能读到新的 coverFileName
        if detail?.id == id { detail = store.games.first { $0.id == id } } // 详情还开着就换成带新封面的记录
    }

    func applyCover(data: Data, to id: UUID) throws { // 相册选来的图片字节，不经过网络，扩展名固定 jpg
        _ = try store.saveCover(data, for: id, fileExtension: "jpg")
        reload()
        if detail?.id == id { detail = store.games.first { $0.id == id } } // 同步详情，否则封面要关掉再开才变
    }

    func bookmarkURL(_ id: UUID) -> URL { store.bookmarkURL(id) } // 这本书的书签路径。播放器用它恢复进度，离开时再写回去

    func addSample() async { // 空书架上的「放入示例」：在临时目录生成一部迷你 ONS，再走正常导入
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("eki-sample-\(UUID().uuidString)", isDirectory: true) // 每次一个新临时文件夹，避免和上次残留撞名
        do {
            try SampleBuilder.write(to: folder) // 写出 0.txt、两张 png 和一段 wav
            await importURLs([folder]) // 当作用户选中的文件夹导入，识别引擎、进书架
            try? FileManager.default.removeItem(at: folder) // 导入会复制进书架目录，临时文件夹可以删
        } catch {
            lastError = error.localizedDescription // 生成或导入失败时告诉用户，而不是静默
        }
    }

}

// 后台线程判断要不要停：主线程点「停止」后这里立刻返回 true，解压循环下一轮就退出。
final class ScanControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func reset() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

// 密码框要显示的内容：哪个包、是不是上一次输错了。
struct PasswordPrompt: Identifiable { // 界面用它弹出输入框；id 稳定，SwiftUI 不会反复重建
    let id = UUID()
    let archiveName: String
    let incorrect: Bool
}
