import SwiftUI
import EkiCore
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showImporter = false
    @State private var pendingDelete: GameRecord?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            shelf
        }
        .navigationSplitViewStyle(.balanced)
        .background(Ink.background)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.zip, .folder, .data, .archive, .item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await model.importURLs(urls) }
            } else if case .failure(let error) = result {
                model.lastError = error.localizedDescription
            }
        }
        .onOpenURL { url in
            Task { await model.importURLs([url]) }
        }
        .alert("无法继续", isPresented: errorPresented) {
            Button("好") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        .confirmationDialog("从书架移出这一部？", isPresented: deletePresented, titleVisibility: .visible) {
            Button("移出", role: .destructive) {
                if let pendingDelete { model.delete(pendingDelete) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("游戏文件会从绘匣中删除，不会影响你在「文件」App 里的原始下载。")
        }
        .sheet(item: $model.detail) { game in
            GameDetailSheet(game: game)
        }
        .sheet(item: $model.coverTarget) { game in
            CoverSearchSheet(game: game)
        }
        .fullScreenCover(item: $model.playing, onDismiss: { model.stopPlaying() }) { game in
            PlayerView(game: game, directory: model.store.gameDirectory(game))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.checkpoint() }
        }
        .task {
            await model.scanDocuments(quiet: true)
        }
    }

    private var filterSelection: Binding<ShelfFilter?> {
        Binding {
            model.filter
        } set: { newValue in
            if let newValue { model.filter = newValue }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var sidebar: some View {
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
            List(selection: filterSelection) {
                ForEach(ShelfFilter.allCases, id: \.self) { item in
                    Label(item.title, systemImage: icon(for: item))
                        .tag(item)
                }
            }
            .scrollContentBackground(.hidden)
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                Text("\(model.games.count) 部")
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                Text(totalTime)
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
            }
            .padding(20)
        }
        .background(Ink.sidebar)
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
    }

    private var shelf: some View {
        ZStack {
            Ink.background.ignoresSafeArea()
            if model.visibleGames.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: model.largeCovers ? 22 : 14) {
                        ForEach(model.visibleGames) { game in
                            GameCard(game: game, large: model.largeCovers) {
                                model.play(game)
                            } onDetail: {
                                model.detail = game
                            } onDelete: {
                                pendingDelete = game
                            }
                        }
                    }
                    .padding(24)
                }
            }
            if model.importing {
                importCard
            }
        }
        .navigationTitle(model.filter.title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, prompt: "在书架里找")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    model.largeCovers.toggle()
                } label: {
                    Image(systemName: model.largeCovers ? "square.grid.2x2" : "rectangle.grid.3x2")
                }
                .accessibilityLabel(model.largeCovers ? "切换到小视图" : "切换到大视图")
                Menu {
                    Picker("排序", selection: $model.sort) {
                        ForEach(ShelfSort.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("排序")
                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("导入游戏")
            }
        }
        .overlay(alignment: .bottom) {
            if let message = model.statusMessage {
                Text(message)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 18)
                    .onAppear {
                        Task {
                            try? await Task.sleep(nanoseconds: 2_600_000_000)
                            if model.statusMessage == message { model.statusMessage = nil }
                        }
                    }
            }
        }
    }

    private var columns: [GridItem] {
        let minimum: CGFloat = model.largeCovers ? 210 : 118
        return [GridItem(.adaptive(minimum: minimum, maximum: model.largeCovers ? 280 : 150), spacing: model.largeCovers ? 22 : 12)]
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Text("匣")
                .font(Typeface.display(72))
                .foregroundStyle(Ink.paper.opacity(0.85))
            Text("书架还是空的")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.paper)
            Text("在 iPad 的「文件」里选中已经下载的 zip、xp3，或整个游戏文件夹。绘匣会解压、识别引擎，并到 VNDB 找封面。")
                .font(.body)
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button("从文件选择") { showImporter = true }
                    .buttonStyle(.borderedProminent)
                Button("扫描文稿") { Task { await model.scanDocuments() } }
                    .buttonStyle(.bordered)
                Button("放入示例") { Task { await model.addSample() } }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 8)
        }
        .padding(32)
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("正在收入书架")
                .font(Typeface.display(22))
            Text(model.importProgress.message)
                .font(.subheadline)
                .foregroundStyle(Ink.muted)
                .lineLimit(2)
            ProgressView(value: model.importProgress.fraction)
                .tint(Ink.accent)
        }
        .padding(22)
        .frame(maxWidth: 420)
        .background(Ink.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Ink.line))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
    }

    private var totalTime: String {
        let seconds = model.games.reduce(0) { $0 + $1.playTimeSeconds }
        return PlayTimeFormat.string(seconds: seconds)
    }

    private func icon(for filter: ShelfFilter) -> String {
        switch filter {
        case .all: return "books.vertical"
        case .recent: return "clock"
        case .ons: return "text.book.closed"
        case .krkr: return "sparkles"
        case .uncoated: return "photo"
        }
    }
}

struct GameCard: View {
    @EnvironmentObject private var model: AppModel
    let game: GameRecord
    let large: Bool
    let onPlay: () -> Void
    let onDetail: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: large ? 10 : 6) {
                cover
                Text(game.title)
                    .font(large ? .headline : .caption)
                    .foregroundStyle(Ink.paper)
                    .lineLimit(large ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if large {
                    HStack {
                        Text(game.engine.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(game.engine.tint)
                        Spacer()
                        Text(game.playTimeText)
                            .font(.caption2)
                            .foregroundStyle(Ink.muted)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("开始", action: onPlay)
            Button("详情与封面", action: onDetail)
            Button("搜索封面") { Task { await model.searchCover(for: game, automatic: false) } }
            Button("移出书架", role: .destructive, action: onDelete)
        }
        .accessibilityLabel("\(game.title)，\(game.engine.longName)，\(game.playTimeText)")
        .accessibilityHint(game.canLaunch ? "轻点开始游戏" : "这部游戏已识别，但还不能直接运行")
    }

    private var cover: some View {
        ZStack(alignment: .bottomLeading) {
            CoverArtwork(url: model.coverImageURL(game), title: game.title)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: large ? 14 : 8, style: .continuous))
            HStack(spacing: 6) {
                Text(game.engine.displayName)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(game.engine.tint.opacity(0.92), in: Capsule())
                    .foregroundStyle(.black.opacity(0.8))
                if !game.canLaunch {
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

struct CoverArtwork: View {
    let url: URL?
    let title: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            placeholder
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: url) { image = await load() }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Ink.card, Ink.accent.opacity(0.35), Ink.background], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(title.prefix(1)))
                .font(Typeface.display(42))
                .foregroundStyle(Ink.paper.opacity(0.9))
        }
    }

    private func load() async -> UIImage? {
        guard let url else { return nil }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: 640,
                kCGImageSourceCreateThumbnailFromImageAlways: true
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}
