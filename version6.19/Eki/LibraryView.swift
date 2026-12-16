// 书架主界面。左侧是筛选侧栏，右侧是封面网格；导入、删除确认、详情和播放都从这里挂出去。
// 它不自己读写磁盘：按钮只改 AppModel 的状态，模型再去调 LibraryStore。
// 启动时静默扫描一次文稿；切到后台时补一次游玩计时，避免 15 秒心跳还没到就丢时长。
import SwiftUI
import UIKit
import EkiCore
import UniformTypeIdentifiers

private struct ShelfHit: Equatable {
    var id: String
    var frame: CGRect
}

private struct ShelfHitKey: PreferenceKey {
    static var defaultValue: [ShelfHit] = []
    static func reduce(value: inout [ShelfHit], nextValue: () -> [ShelfHit]) {
        value.append(contentsOf: nextValue())
    }
}

private struct SidebarDropInstaller: UIViewRepresentable {
    var hits: [ShelfHit]
    @Binding var targeted: String?
    var perform: (String, [String]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(hits: hits, targeted: $targeted, perform: perform)
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.coordinator = context.coordinator
        context.coordinator.probe = view
        return view
    }

    func updateUIView(_ uiView: Probe, context: Context) {
        context.coordinator.hits = hits
        context.coordinator.targeted = $targeted
        context.coordinator.perform = perform
        context.coordinator.probe = uiView
        uiView.coordinator = context.coordinator
        uiView.install()
    }

    static func dismantleUIView(_ uiView: Probe, coordinator: Coordinator) {
        uiView.removeDrop()
    }

    final class Probe: UIView {
        weak var coordinator: Coordinator?
        private weak var host: UIView?
        private var interaction: UIDropInteraction?

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            install()
        }

        func install() {
            guard let coordinator, let host = columnHost() else { return }
            if self.host === host, interaction != nil { return }
            removeDrop()
            let drop = UIDropInteraction(delegate: coordinator)
            host.addInteraction(drop)
            self.host = host
            self.interaction = drop
            coordinator.probe = self
        }

        func removeDrop() {
            if let host, let interaction { host.removeInteraction(interaction) }
            host = nil
            interaction = nil
        }

        private func columnHost() -> UIView? {
            var candidate: UIView?
            var cursor: UIView? = self
            while let view = cursor {
                let width = view.bounds.width
                let height = view.bounds.height
                if width > 80, width < 420, height > 240 { candidate = view }
                if width >= 420 { break }
                cursor = view.superview
            }
            return candidate
        }
    }

    final class Coordinator: NSObject, UIDropInteractionDelegate {
        var hits: [ShelfHit]
        var targeted: Binding<String?>
        var perform: (String, [String]) -> Void
        weak var probe: Probe?

        init(hits: [ShelfHit], targeted: Binding<String?>, perform: @escaping (String, [String]) -> Void) {
            self.hits = hits
            self.targeted = targeted
            self.perform = perform
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            session.hasItemsConforming(toTypeIdentifiers: [UTType.utf8PlainText.identifier, UTType.plainText.identifier, UTType.text.identifier])
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            let id = hitID(session)
            if targeted.wrappedValue != id {
                DispatchQueue.main.async { self.targeted.wrappedValue = id }
            }
            return UIDropProposal(operation: id == nil ? .forbidden : .copy)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
            DispatchQueue.main.async { self.targeted.wrappedValue = nil }
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
            DispatchQueue.main.async { self.targeted.wrappedValue = nil }
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            guard let id = hitID(session) else { return }
            let providers = session.items.map(\.itemProvider)
            Task { @MainActor in
                var texts: [String] = []
                for provider in providers {
                    if let text = await Self.loadPlain(provider) {
                        texts.append(text)
                    }
                }
                self.perform(id, texts)
            }
        }

        private func hitID(_ session: UIDropSession) -> String? {
            guard let probe else { return nil }
            let point = session.location(in: probe)
            return hits.first { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }?.id
        }

        private static func loadPlain(_ provider: NSItemProvider) async -> String? {
            let types = [UTType.utf8PlainText.identifier, UTType.plainText.identifier, UTType.text.identifier]
            for type in types where provider.hasItemConformingToTypeIdentifier(type) {
                let text: String? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                        continuation.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) })
                    }
                }
                if let text, !text.isEmpty { return text }
            }
            return nil
        }
    }
}

private struct LaunchCover: View { // 打开时先看见图标，再问今天想做什么。底下的封面先不露出来。
    let prompt: LaunchPrompt
    let choose: (SidebarGroup) -> Void

    var body: some View {
        ZStack {
            Ink.background.ignoresSafeArea()
            if prompt == .mark {
                Image("LaunchMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 128, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                VStack(spacing: 28) {
                    Text("今天想做些什么？")
                        .font(Typeface.display(34))
                        .foregroundStyle(Ink.paper)
                    VStack(spacing: 12) {
                        choice(.galgame, "玩游戏", SidebarGroup.galgame.symbol)
                        choice(.comic, "看漫画", SidebarGroup.comic.symbol)
                        choice(.music, "听音乐", SidebarGroup.music.symbol)
                        choice(.video, "看视频", SidebarGroup.video.symbol)
                    }
                    .frame(maxWidth: 320)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private func choice(_ group: SidebarGroup, _ title: String, _ symbol: String) -> some View {
        Button { choose(group) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 22)
                Text(title)
                Spacer()
            }
            .font(.body)
            .foregroundStyle(Ink.paper)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct ReservedSection: View { // Music、Video 先占住导航位置，里面还没有内容
    let title: String

    var body: some View {
        ZStack {
            Ink.background.ignoresSafeArea()
            VStack(spacing: 8) {
                Text(title)
                    .font(Typeface.display(28))
                    .foregroundStyle(Ink.paper)
                Text("先留着，以后用。")
                    .foregroundStyle(Ink.muted)
            }
        }
    }
}

private enum LibrarySection { // 左栏四层：Galgame、Comic、Music、Video
    case games
    case comics
    case music
    case video
}

struct LibraryView: View { // 根界面。EkiApp 把它放进窗口，并用 environmentObject 注入 AppModel
    @EnvironmentObject private var model: AppModel // 和入口是同一份书架模型。筛选、导入、播放都改它
    @Environment(\.scenePhase) private var scenePhase // 前台或后台。离开前台时要立刻 checkpoint
    @State private var showImporter = false // 为 true 时弹出系统文件选择器
    @State private var pendingDelete: GameRecord? // 非空时弹出「移出书架」确认。真正删除在用户点「移出」之后
    @State private var showIssues = false // 为 true 时打开「扫描问题」列表
    @State private var section: LibrarySection = .games // 游戏书架或漫画。两边不共用筛选
    @State private var newShelfName = ""
    @State private var renamingShelf: ComicShelf?
    @State private var renameText = ""
    @State private var deletingShelf: ComicShelf?
    @State private var renamingGameShelf: GameShelf?
    @State private var deletingGameShelf: GameShelf?
    @State private var shelfHits: [ShelfHit] = []
    @State private var targetedShelf: String?
    @Namespace private var sidebarNS // 侧栏选中高亮用它做「从旧位置滑到新位置」的匹配动画

    var body: some View {
        dialogs
            .overlay {
                if model.launchPrompt != .done {
                    LaunchCover(prompt: model.launchPrompt) { choice in
                        open(choice)
                    }
                }
            }
            .task {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard model.launchPrompt == .mark else { return }
                withAnimation(.easeInOut(duration: 0.55)) { model.launchPrompt = .ask }
            }
    }

    private var library: some View { // 把侧栏、网格和所有弹层拼成一个界面
        NavigationSplitView { // iPad 左右分栏：左筛选，右书架
            sidebar
        } detail: {
            switch section {
            case .comics:
                ComicShelfView()
            case .music:
                ReservedSection(title: "Music")
            case .video:
                ReservedSection(title: "Video")
            case .games:
                shelf
            }
        }
        .navigationSplitViewStyle(.balanced) // 两侧都保留可见宽度，不把侧栏收成一条
        .background(Ink.background)
        .overlay { if model.importing, model.launchPrompt == .done { importCard } } // 欢迎页还在时不盖进度卡
        .onChange(of: model.sidebarLayout) { _, layout in
            let visible = layout.visible
            if section == .comics, !visible.contains(.comics) { section = .games }
            if section == .music, !visible.contains(.music) { section = .games }
            if section == .video, !visible.contains(.video) { section = .games }
            if section == .games, !visible.contains(where: { $0.filter == model.filter }) {
                model.filter = visible.compactMap(\.filter).first ?? .all
            }
        }
        .fileImporter( // 系统文件选择器。showImporter 被按钮设为 true 才出现
            isPresented: $showImporter,
            allowedContentTypes: [.zip, .folder, .data, .archive, .item], // zip、文件夹和封包都让选。具体能不能导入由 PackageImporter 判断
            allowsMultipleSelection: true // 可以一次选多个包，importURLs 会逐个处理
        ) { result in
            if case .success(let urls) = result { // 用户点了完成。urls 是带安全作用域的地址
                Task { await model.importURLs(urls) } // 导入是异步的，不能堵在界面回调里
            } else if case .failure(let error) = result { // 选择器自己失败。用户取消不算 failure
                model.lastError = error.localizedDescription // 交给下面的 alert 显示
            }
        }
        .onOpenURL { url in // 从「文件」App 或分享直接打开绘匣时，把那个地址当导入项
            Task { await model.importURLs([url]) } // 和文件选择器同一条导入路，来源是外部打开的这一个地址
        }
        .alert("无法继续", isPresented: errorPresented) { // lastError 非空就弹出。errorPresented 是下面那个绑定
            Button("好") { model.lastError = nil } // 关掉弹窗并清错误，否则绑定一直为 true
        } message: {
            Text(model.lastError ?? "")
        }
        .confirmationDialog("从书架移出这一部？", isPresented: deletePresented, titleVisibility: .visible) { // 长按菜单点「移出」后才出现
            Button("移出", role: .destructive) {
                if let pendingDelete { model.delete(pendingDelete) } // 确认后才删磁盘。pendingDelete 是待删的那一条
            }
            Button("取消", role: .cancel) {} // 取消不删。绑定的 set 会把 pendingDelete 清掉
        } message: {
            Text("游戏文件会从绘匣中删除，不会影响你在「文件」App 里的原始下载。")
        }
        .sheet(item: $model.detail) { game in // detail 被设成某条记录时弹出详情，置 nil 就关
            GameDetailSheet(game: game)
        }
        .sheet(item: $model.coverTarget) { game in // 手动搜封面后 AppModel 设置 coverTarget，这里才打开选择页
            CoverSearchSheet(game: game)
        }
        .sheet(item: $model.passwordPrompt) { prompt in // 解压发现加密包时 AppModel 停下等待，这里弹输入框
            PasswordPromptSheet(prompt: prompt)
        }
        .sheet(isPresented: $model.showSettings) { // 设置页：外观开关等。显式注入模型，sheet 里才拿得到
            SettingsSheet().environmentObject(model)
        }
        .sheet(isPresented: $showIssues) { // 扫描失败的明细，逐条列出
            NavigationStack {
                List(model.scanIssues, id: \.self) { line in
                    Text(line).font(.callout).padding(.vertical, 4)
                }
                .navigationTitle("扫描问题")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { showIssues = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $model.playing, onDismiss: { model.stopPlaying() }) { game in // playing 非空就全屏进入游戏。滑掉或返回都会停计时
            PlayerView(game: game, directory: model.store.gameDirectory(game)) // 播放器要的是解压后的游戏目录，不是原始 zip
        }
        .onChange(of: scenePhase) { _, phase in // 前后台切换
            if phase != .active { model.checkpoint() } // 进后台或失活时立刻落盘，不等 15 秒心跳
            if phase == .active { // 用户可能刚从「文件」App 放完压缩包回来，回来就再扫一眼
                Task { await model.prepareInbox() }
            }
        }
    }

    private var dialogs: some View {
        library
        .alert("新建书柜", isPresented: Binding(
            get: { model.creatingComicShelf },
            set: { model.creatingComicShelf = $0 }
        )) {
            TextField("名称", text: $newShelfName)
            Button("创建") {
                let name = newShelfName
                newShelfName = ""
                model.addComicShelf(named: name)
                section = .comics
            }
            Button("取消", role: .cancel) { newShelfName = "" }
        } message: {
            Text("建好之后，把漫画封面拖到左侧这个书柜上。")
        }
        .alert("新建书架", isPresented: Binding(
            get: { model.creatingGameShelf },
            set: { model.creatingGameShelf = $0 }
        )) {
            TextField("名称", text: $newShelfName)
            Button("创建") {
                let name = newShelfName
                newShelfName = ""
                model.addGameShelf(named: name)
                section = .games
            }
            Button("取消", role: .cancel) { newShelfName = "" }
        } message: {
            Text("建好之后，把游戏封面拖到左侧这个书架上。")
        }
        .alert("重命名书架", isPresented: Binding(
            get: { renamingGameShelf != nil },
            set: { if !$0 { renamingGameShelf = nil } }
        )) {
            TextField("名称", text: $renameText)
            Button("保存") {
                if let renamingGameShelf { model.renameGameShelf(renamingGameShelf.id, to: renameText) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这个书架？", isPresented: Binding(
            get: { deletingGameShelf != nil },
            set: { if !$0 { deletingGameShelf = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let deletingGameShelf { model.deleteGameShelf(deletingGameShelf.id) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只去掉分类，游戏文件还在。")
        }
        .alert("重命名书柜", isPresented: Binding(
            get: { renamingShelf != nil },
            set: { if !$0 { renamingShelf = nil } }
        )) {
            TextField("名称", text: $renameText)
            Button("保存") {
                if let renamingShelf { model.renameComicShelf(renamingShelf.id, to: renameText) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这个书柜？", isPresented: Binding(
            get: { deletingShelf != nil },
            set: { if !$0 { deletingShelf = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let deletingShelf { model.deleteComicShelf(deletingShelf.id) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只去掉分类，漫画文件还在。")
        }
        .task { // 界面第一次出现时跑一次，相当于启动扫描
            #if DEBUG
            if let smoke = ProcessInfo.processInfo.environment["EKI_SMOKE_GAME"], !smoke.isEmpty {
                NSLog("EKI smoke: 启动引擎 %@", smoke)
                let next = ProcessInfo.processInfo.environment["EKI_SMOKE_NEXT"]
                _ = KREngine.shared.start(gameDirectory: URL(fileURLWithPath: smoke)) {
                    guard let next, !next.isEmpty else { return }
                    DispatchQueue.main.async {
                        _ = KREngine.shared.start(gameDirectory: URL(fileURLWithPath: next)) { }
                    }
                }
            }
            if let ons = ProcessInfo.processInfo.environment["EKI_SMOKE_ONS"], !ons.isEmpty {
                let repeats = Int(ProcessInfo.processInfo.environment["EKI_SMOKE_ONS_REPEAT"] ?? "1") ?? 1
                for index in 0..<max(repeats, 1) {
                    NSLog("EKI smoke ons: %@ #%d", ons, index + 1)
                    let started = ONSRuntime.shared.start(gameDirectory: URL(fileURLWithPath: ons), gameID: "smoke")
                    NSLog("EKI smoke ons done %@", started ? "ok" : (ONSRuntime.shared.startupError ?? "fail"))
                    if !started { break }
                }
            }
            #endif
            await model.prepareInbox() // 先认「已解压」里现成的游戏，再处理「安装包」里没解过的压缩包
        }
    }

    private func open(_ choice: SidebarGroup) {
        switch choice {
        case .galgame:
            section = .games
            model.filter = .all
            model.gameShelfID = nil
        case .comic:
            section = .comics
            model.comicShelfID = nil
        case .music:
            section = .music
        case .video:
            section = .video
        }
        withAnimation(.easeInOut(duration: 0.45)) { model.launchPrompt = .done }
    }

    private func sidebarRow(_ entry: SidebarEntry) -> some View { // 一行菜单。Galgame 那一组的顺序来自设置里保存的侧栏
        sidebarButton(title: entry.title, symbol: entry.symbol, selected: isSelected(entry), indented: entry.group.branches) {
            switch entry {
            case .comics:
                section = .comics
                model.comicShelfID = nil
            case .music:
                section = .music
            case .video:
                section = .video
            default:
                if let filter = entry.filter {
                    section = .games
                    model.filter = filter
                    model.gameShelfID = nil
                }
            }
        }
    }

    private func sidebarButton(title: String, symbol: String, selected: Bool, indented: Bool = false, targeted: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { action() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .frame(width: 22)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, indented ? 16 : 0)
            .font(.body)
            .foregroundStyle(selected ? Ink.paper : Ink.muted)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Ink.accent.opacity(0.24))
                        .matchedGeometryEffect(id: "sidebar.selection", in: sidebarNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Ink.accent, lineWidth: 2)
                    .padding(.horizontal, 8)
            }
        }
    }

    private func droppingRow(id: String, title: String, symbol: String, selected: Bool, indented: Bool = true, action: @escaping () -> Void) -> some View {
        sidebarButton(title: title, symbol: symbol, selected: selected, indented: indented, targeted: targetedShelf == id, action: action)
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ShelfHitKey.self,
                        value: [ShelfHit(id: id, frame: geo.frame(in: .named("librarySidebar")))]
                    )
                }
            }
            .dropDestination(for: String.self) { values, _ in
                handleShelfDrop(id, values)
            }
    }

    @discardableResult
    private func handleShelfDrop(_ id: String, _ texts: [String]) -> Bool {
        let items = texts.compactMap(ShelfDragItem.init(payload:))
        switch id {
        case "game-all":
            guard let current = model.gameShelfID else { return false }
            var moved = false
            for item in items {
                if case .game(let gameID) = item {
                    model.removeGame(gameID, from: current, announce: true)
                    moved = true
                }
            }
            return moved
        case "comic-all":
            guard let current = model.comicShelfID else { return false }
            var moved = false
            for item in items {
                if case .comic(let bookID) = item {
                    model.removeComic(bookID, from: current, announce: true)
                    moved = true
                }
            }
            return moved
        default:
            if let shelf = shelfID(id, prefix: "game:") {
                var moved = false
                for item in items {
                    if case .game(let gameID) = item {
                        model.dropGame(gameID, on: shelf)
                        moved = true
                    }
                }
                return moved
            }
            if let shelf = shelfID(id, prefix: "comic:") {
                var moved = false
                for item in items {
                    if case .comic(let bookID) = item {
                        model.dropComic(bookID, on: shelf)
                        moved = true
                    }
                }
                return moved
            }
            return false
        }
    }

    private func shelfID(_ id: String, prefix: String) -> UUID? {
        guard id.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(id.dropFirst(prefix.count)))
    }

    private func newCollectionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "plus").frame(width: 22)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.body)
            .foregroundStyle(Ink.muted)
            .padding(.leading, 16)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sidebarLabel(title: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 22)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.body)
        .foregroundStyle(Ink.muted)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func isSelected(_ entry: SidebarEntry) -> Bool {
        switch entry {
        case .comics: return section == .comics && model.comicShelfID == nil
        case .music: return section == .music
        case .video: return section == .video
        default: return section == .games && model.gameShelfID == nil && entry.filter == model.filter
        }
    }

    private var errorPresented: Binding<Bool> { // alert 要 Bool，错误本身是字符串。有错误就显示
        Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } }) // 系统把弹窗关掉时把错误清掉，避免立刻再弹
    }

    private var deletePresented: Binding<Bool> { // 确认框是否出现，取决于有没有待删的游戏
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }) // 关闭确认框时丢掉待删对象，取消不会误删
    }

    @ViewBuilder
    private func sidebarGroups(_ visible: [SidebarEntry]) -> some View {
        ForEach(visible.sidebarGroups()) { group in
            switch group {
            case .galgame:
                sidebarLabel(title: group.title, symbol: group.symbol)
                ForEach(visible.filter { $0.group == .galgame }) { entry in
                    if entry == .all {
                        droppingRow(id: "game-all", title: entry.title, symbol: entry.symbol, selected: isSelected(entry)) {
                            section = .games
                            model.filter = .all
                            model.gameShelfID = nil
                        }
                    } else {
                        sidebarRow(entry)
                    }
                }
                ForEach(model.gameShelves) { shelf in
                    droppingRow(id: "game:\(shelf.id.uuidString)", title: shelf.name, symbol: "books.vertical", selected: section == .games && model.gameShelfID == shelf.id) {
                        section = .games
                        model.filter = .all
                        model.gameShelfID = shelf.id
                    }
                    .contextMenu {
                        Button("重命名") {
                            renameText = shelf.name
                            renamingGameShelf = shelf
                        }
                        Button("删除书架", role: .destructive) { deletingGameShelf = shelf }
                    }
                }
                newCollectionButton("新建书架") {
                    newShelfName = ""
                    model.creatingGameShelf = true
                }
            case .comic:
                sidebarLabel(title: group.title, symbol: group.symbol)
                droppingRow(id: "comic-all", title: SidebarEntry.comics.title, symbol: SidebarEntry.comics.symbol, selected: isSelected(.comics)) {
                    section = .comics
                    model.comicShelfID = nil
                }
                ForEach(model.comicShelves) { shelf in
                    droppingRow(id: "comic:\(shelf.id.uuidString)", title: shelf.name, symbol: "books.vertical", selected: section == .comics && model.comicShelfID == shelf.id) {
                        section = .comics
                        model.comicShelfID = shelf.id
                    }
                    .contextMenu {
                        Button("重命名") {
                            renameText = shelf.name
                            renamingShelf = shelf
                        }
                        Button("删除书柜", role: .destructive) { deletingShelf = shelf }
                    }
                }
                newCollectionButton("新建书柜") {
                    newShelfName = ""
                    model.creatingComicShelf = true
                }
            case .music:
                sidebarRow(.music)
            case .video:
                sidebarRow(.video)
            }
        }
    }

    private var sidebar: some View { // 左栏：标题、五个筛选项、底部的部数和总时长
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("绘匣")
                    .font(Typeface.display(34))
                    .foregroundStyle(Ink.paper)
                Text("把下载好的 KRKR / ONS 放进来")
                    .font(.subheadline)
                    .foregroundStyle(Ink.muted)
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 18)
            ScrollView {
                VStack(spacing: 4) {
                    sidebarGroups(model.sidebarLayout.visible)
                }
                .padding(.horizontal, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            VStack(alignment: .leading, spacing: 8) {
                Text("\(model.games.count) 部") // 部数用全部游戏，不受当前筛选影响
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                Text(totalTime) // 全部游戏的累计时长，不是当前筛选的合计
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                Text("文件 › 绘匣 › database\ngalgame、comic 各自有 archives、extracted") // 告诉用户在哪里放包，省得每次都翻说明
                    .font(.caption2)
                    .foregroundStyle(Ink.muted.opacity(0.8))
                    .padding(.top, 6)
                Button {
                    Task { await model.prepareInbox(announce: true) } // 不等重启，立刻再扫一遍
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Ink.accent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.showSettings = true }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "gearshape").frame(width: 22)
                    Text("设置")
                    Spacer(minLength: 0)
                }
                .font(.body)
                .foregroundStyle(Ink.muted)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .background(Ink.sidebar)
        .coordinateSpace(name: "librarySidebar")
        .onPreferenceChange(ShelfHitKey.self) { hits in
            if hits != shelfHits { shelfHits = hits }
        }
        .background(SidebarDropInstaller(hits: shelfHits, targeted: $targetedShelf) { id, texts in
            handleShelfDrop(id, texts)
        })
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300) // 侧栏宽度夹在这个范围，避免标题被挤没
    }

    private var shelf: some View { // 右栏：空状态或封面网格，加上排序、导入和底部状态条
        ZStack {
            Ink.background.ignoresSafeArea()
            if model.visibleGames.isEmpty { // 筛选或搜索之后没有结果，也走空状态
                if !model.games.isEmpty, model.gameShelfID != nil, model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    gameShelfEmpty
                } else {
                    empty
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: model.largeCovers ? 22 : 14) { // 列宽由 columns 按封面大小决定，多出来的游戏懒加载
                        ForEach(model.visibleGames) { game in
                            GameCard(game: game, large: model.largeCovers) {
                                model.play(game) // 点卡片：能运行就进全屏，不能就改开详情
                            } onDetail: {
                                model.detail = game // 长按「详情与封面」打开详情 sheet
                            } onDelete: {
                                pendingDelete = game // 先记住待删对象，确认框出现。还没删磁盘
                            }
                        }
                    }
                    .padding(24)
                }
                .id(model.filter) // 分类变了就换一份内容，配合下面的 transition 做过渡
                .transition(.asymmetric(insertion: .scale(scale: 0.985).combined(with: .opacity), removal: .opacity)) // 新内容轻微放大淡入，旧的直接淡出
                .animation(.spring(response: 0.3, dampingFraction: 0.86), value: model.filter) // 和系统菜单展开一致的弹簧曲线
            }
            if !model.importing, !model.scanIssues.isEmpty { // 有包没处理成功时给一条横幅，点开看原因
                VStack { issuesBanner; Spacer() }
                    .padding(.top, 8)
            }
        }
        .navigationTitle(gameHeading) // 顶栏标题跟着侧栏筛选项或当前书架变
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, prompt: "在书架里找") // 文字直接写进模型，visibleGames 用它过滤
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    model.largeCovers.toggle() // 切换大小封面。didSet 会把偏好存进 UserDefaults
                } label: {
                    Image(systemName: model.largeCovers ? "square.grid.2x2" : "rectangle.grid.3x2") // 图标表示点了之后会变成的那种视图
                }
                .accessibilityLabel(model.largeCovers ? "切换到小视图" : "切换到大视图")
                Menu {
                    Picker("排序", selection: $model.sort) { // 选中项写进 model.sort，visibleGames 按它重排
                        ForEach(ShelfSort.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Picker("方向", selection: $model.sortAscending) {
                        Text("升序").tag(true)
                        Text("降序").tag(false)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("排序")
                Button {
                    showImporter = true // 打开系统文件选择器。真正导入在 fileImporter 的回调里
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("导入游戏")
            }
        }
        .overlay(alignment: .bottom) { // 底部胶囊。statusMessage 被清掉后这个分支消失
            if let message = model.statusMessage { // 有提示才画胶囊。模型把它清成 nil 后这一支消失
                Text(message)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 18)
                    .onAppear { // 这条提示一出现就开始倒计时，不靠 Timer
                        Task { // 倒计时放进异步任务，不卡住书架滚动
                            try? await Task.sleep(nanoseconds: 2_600_000_000) // 停 2.6 秒。sleep 失败就直接尝试清掉
                            if model.statusMessage == message { model.statusMessage = nil } // 只清自己这条，避免把期间新来的提示擦掉
                        }
                    }
            }
        }
    }

    private var columns: [GridItem] { // 自适应列。大封面最少 210 宽，小封面最少 118，横竖屏都能多排几列
        let minimum: CGFloat = model.largeCovers ? 210 : 118 // 一张卡的最小宽度，决定一行能放几张
        return [GridItem(.adaptive(minimum: minimum, maximum: model.largeCovers ? 280 : 150), spacing: model.largeCovers ? 22 : 12)] // 按最小/最大宽度自动排成多列
    }

    private var gameHeading: String {
        if let id = model.gameShelfID, let shelf = model.gameShelves.first(where: { $0.id == id }) {
            return shelf.name
        }
        return model.filter.title
    }

    private var gameShelfEmpty: some View {
        VStack(spacing: 12) {
            Text("这个书架还没有游戏")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.paper)
            Text("把游戏封面拖到左侧的书架上。")
                .font(.body)
                .foregroundStyle(Ink.muted)
        }
        .padding(32)
    }

    private var empty: some View { // 没有可见游戏时的说明和三个入口：选文件、扫描文稿、放入示例
        VStack(spacing: 16) {
            Text("匣")
                .font(Typeface.display(72))
                .foregroundStyle(Ink.paper.opacity(0.85))
            Text("书架还是空的")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.paper)
            Text("把下载好的压缩包放进「文件」App → 我的 iPad → 绘匣 → database → galgame → archives。\n绘匣每次打开都会自动解压到 database/galgame/extracted，并到 VNDB 找封面。加密的包会在这里问密码。")
                .font(.body)
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button("从文件选择") { showImporter = true } // 和工具栏加号同一条路：打开文件选择器
                    .buttonStyle(.borderedProminent)
                Button("重新扫描") { Task { await model.prepareInbox(announce: true) } } // 手动再看一眼游戏文件夹
                    .buttonStyle(.bordered)
                Button("放入示例") { Task { await model.addSample() } } // 生成一部迷你剧本再走导入，用来在没有包时看播放器
                    .buttonStyle(.bordered)
            }
            .padding(.top, 8)
        }
        .padding(32)
    }

    private var issuesBanner: some View { // 「N 个包没处理」的提示条
        Button { showIssues = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("\(model.scanIssues.count) 个包没处理成功，查看原因")
                Image(systemName: "chevron.right")
            }
            .font(.caption)
            .foregroundStyle(.black.opacity(0.8))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Ink.ons, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var importCard: some View { // 浮在网格上的进度卡。文案和百分比都来自 model.importProgress
        VStack(alignment: .leading, spacing: 12) {
            Text("正在收入书架")
                .font(Typeface.display(22))
            Text(model.importProgress.message) // 解压回调写来的当前步骤，例如正在处理哪个文件
                .font(.subheadline)
                .foregroundStyle(Ink.muted)
                .lineLimit(2)
            if !model.scanDetail.isEmpty, model.scanDetail != model.importProgress.message {
                Text(model.scanDetail) // 第二行：后台正在做的具体事情
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
            }
            HStack(spacing: 12) {
                ProgressView(value: model.importProgress.fraction) // 0 到 1。导入器算好比例再传进来
                    .tint(Ink.accent)
                Button(model.scanCancelled ? "正在停止…" : "停止") { // 大包解压很久时给用户一个出口
                    model.requestCancelScan()
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .disabled(model.scanCancelled)
            }
        }
        .padding(22)
        .frame(maxWidth: 420)
        .background(Ink.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Ink.line))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
    }

    private var totalTime: String { // 侧栏底部的总时长文案。把每部的 playTimeSeconds 加总再格式化
        let seconds = model.games.reduce(0) { $0 + $1.playTimeSeconds } // 全部游戏，不是当前筛选
        return PlayTimeFormat.string(seconds: seconds) // 秒数转成可读的时长字符串
    }

}

struct GameCard: View { // 网格里的一张卡。点按开始，长按出菜单
    @EnvironmentObject private var model: AppModel // 搜封面要调模型。播放和删除由外面传入的闭包做
    let game: GameRecord // 这一张卡对应的记录。标题、引擎、时长都从这里读
    let large: Bool // true 用大封面布局，多一行引擎名和时长
    let onPlay: () -> Void // 点卡片。LibraryView 里接到 model.play
    let onDetail: () -> Void // 长按「详情与封面」
    let onDelete: () -> Void // 长按「移出书架」。只是请求确认，不立刻删

    var body: some View { // 点按开始，拖封面进左侧书架，长按出菜单
        VStack(alignment: .leading, spacing: large ? 10 : 6) {
            cover
            Text(game.title)
                .font(large ? .headline : .caption) // 小视图标题更小，一行放得下
                .foregroundStyle(Ink.paper)
                .lineLimit(large ? 2 : 1) // 大卡允许两行标题，小卡只留一行
                .frame(maxWidth: .infinity, alignment: .leading)
            if large { // 小视图不画这一行，避免卡片被文字撑得比封面还高
                HStack {
                    Text(game.engine.displayName) // 引擎短名，颜色跟引擎走
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(game.engine.tint)
                    Spacer()
                    Text(game.playTimeText) // 这部自己的累计时长，不是全书架合计
                        .font(.caption2)
                        .foregroundStyle(Ink.muted)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .contextMenu { // 长按菜单。四个动作都不在这里改磁盘，只调用闭包或模型
            Button("开始", action: onPlay)
            Button("详情与封面", action: onDetail)
            Button("搜索封面") { Task { await model.searchCover(for: game, automatic: false) } } // 手动搜索：有结果就打开选择页，没有就弹错误
            Button("移出书架", role: .destructive, action: onDelete)
        }
        .draggable(ShelfDragItem.game(game.id).payload) {
            CoverArtwork(url: model.coverImageURL(game), title: game.title)
                .frame(width: large ? 140 : 96, height: large ? 210 : 144)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(game.title)，\(game.engine.longName)，\(game.playTimeText)") // 旁白读标题、引擎全名和时长
        .accessibilityHint(model.canStart(game) ? "轻点开始游戏" : "这部游戏已识别，但还不能直接运行")
    }

    private var cover: some View { // 2:3 封面。没有图时 CoverArtwork 画首字占位；角标标引擎，不能运行时加感叹号
        ZStack(alignment: .bottomLeading) {
            CoverArtwork(url: model.coverImageURL(game), title: game.title) // url 为 nil 时只显示占位，不崩
                .aspectRatio(2 / 3, contentMode: .fit) // 竖版封面比例
                .clipShape(RoundedRectangle(cornerRadius: large ? 14 : 8, style: .continuous))
            HStack(spacing: 6) {
                Text(game.engine.displayName) // 盖在封面上的引擎胶囊。小视图没有下方那一行，所以这里始终显示
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(game.engine.tint.opacity(0.92), in: Capsule())
                    .foregroundStyle(.black.opacity(0.8))
                if !model.canStart(game) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                }
            }
            .padding(8)
        }
        .shadow(color: .black.opacity(0.28), radius: large ? 14 : 6, y: 8)
    }
}

struct CoverArtwork: View { // 封面图或首字占位。书架卡片和详情页共用，所以加载逻辑放在这里而不是 GameCard
    let url: URL? // 封面文件地址。nil 表示这本书还没有封面
    let title: String // 没有图时取第一个字当占位
    @State private var image: UIImage? // 缩略图加载完才非空。先画占位，避免等磁盘时空白

    var body: some View { // 占位垫底，解码成功后再盖上真图。url 一变就重新加载
        ZStack {
            placeholder // 始终垫在下面。图还没解码时用户也能看到书名首字
            if let image { // 解码成功才盖上真图
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill() // 填满 2:3 框，多余的被下面的 clipped 裁掉
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: url) { image = await load() } // url 变了（换了封面）就重新加载。变 nil 时 load 返回 nil，图被清掉
    }

    private var placeholder: some View { // 无封面或还在解码时的底。渐变加书名第一个字
        ZStack {
            LinearGradient(colors: [Ink.card, Ink.accent.opacity(0.35), Ink.background], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(title.prefix(1))) // 只取第一个字符，长标题不会撑破封面
                .font(Typeface.display(42))
                .foregroundStyle(Ink.paper.opacity(0.9))
        }
    }

    private func load() async -> UIImage? { // 在后台把封面解码成最多 640 像素的缩略图，避免网格一次解码多张原图
        guard let url else { return nil } // 没有封面文件，调用方继续显示占位
        return await Task.detached(priority: .utility) { // 离开主线程解码，滚动网格时界面不被卡住
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil } // 打不开文件就放弃，不抛到界面
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: 640, // 长边不超过 640，卡片显示够用
                kCGImageSourceCreateThumbnailFromImageAlways: true // 即使文件里没有内置缩略图也现生成一张
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil } // 第 0 帧。生成失败就保持占位
            return UIImage(cgImage: cg) // 回到主线程后交给 Image 显示
        }.value
    }
}
