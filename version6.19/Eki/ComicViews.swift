// 离线漫画。书架是封面网格，阅读器是黑底：卷轴或翻页，点中间收起工具条。
// 压缩包放在「文件」→ 绘匣 → database → comic → archives。解开的内容在 comic/extracted。
import SwiftUI
import EkiCore

enum ComicReadMode: String {
    case scroll
    case page
}

enum ComicProgress {
    private static let progressKey = "eki.comic.progress"
    private static let modeKey = "eki.comic.mode"
    private static let rtlKey = "eki.comic.rtl"

    struct Bookmark: Codable, Equatable {
        var chapterID: String
        var page: Int
        var readAt: Date?
    }

    static func bookmark(for bookID: String) -> Bookmark? {
        guard let data = UserDefaults.standard.data(forKey: progressKey),
              let all = try? JSONDecoder().decode([String: Bookmark].self, from: data) else { return nil }
        return all[bookID]
    }

    static func readAt(for bookID: String) -> Date? {
        bookmark(for: bookID)?.readAt
    }

    static func save(bookID: String, chapterID: String, page: Int) {
        var all: [String: Bookmark] = [:]
        if let data = UserDefaults.standard.data(forKey: progressKey),
           let decoded = try? JSONDecoder().decode([String: Bookmark].self, from: data) {
            all = decoded
        }
        all[bookID] = Bookmark(chapterID: chapterID, page: page, readAt: Date())
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: progressKey)
        }
    }

    static var mode: ComicReadMode {
        get { UserDefaults.standard.string(forKey: modeKey) == "page" ? .page : .scroll }
        set { UserDefaults.standard.set(newValue == .page ? "page" : "scroll", forKey: modeKey) }
    }

    static var rightToLeft: Bool {
        get { UserDefaults.standard.object(forKey: rtlKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: rtlKey) }
    }
}

struct ComicShelfView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var catalog: ComicBook?
    @State private var reading: ComicSession?

    private var books: [ComicBook] {
        var items = model.comics
        if let shelfID = model.comicShelfID,
           let shelf = model.comicShelves.first(where: { $0.id == shelfID }) {
            let ids = Set(shelf.bookIDs)
            items = items.filter { ids.contains($0.id) }
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            items = items.filter { $0.title.lowercased().contains(needle) }
        }
        let ascending = model.comicSortAscending
        switch model.comicSort {
        case .title:
            items.sort { lhs, rhs in
                let before = NaturalOrder.comesBefore(lhs.title, rhs.title)
                return ascending ? before : NaturalOrder.comesBefore(rhs.title, lhs.title)
            }
        case .recent:
            items.sort { lhs, rhs in
                let left = ComicProgress.readAt(for: lhs.id) ?? .distantPast
                let right = ComicProgress.readAt(for: rhs.id) ?? .distantPast
                if left != right { return ascending ? left < right : left > right }
                return NaturalOrder.comesBefore(lhs.title, rhs.title)
            }
        case .pages:
            items.sort { lhs, rhs in
                if lhs.pageCount != rhs.pageCount { return ascending ? lhs.pageCount < rhs.pageCount : lhs.pageCount > rhs.pageCount }
                return NaturalOrder.comesBefore(lhs.title, rhs.title)
            }
        }
        return items
    }

    private var shelfTitle: String {
        if let shelfID = model.comicShelfID,
           let shelf = model.comicShelves.first(where: { $0.id == shelfID }) {
            return shelf.name
        }
        return "漫画"
    }

    var body: some View {
        ZStack {
            Ink.background.ignoresSafeArea()
            if model.comics.isEmpty {
                empty
            } else if books.isEmpty {
                filteredEmpty
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 190), spacing: 16)], spacing: 22) {
                        ForEach(books) { book in
                            ComicCard(book: book) { open(book) }
                        }
                    }
                    .padding(24)
                }
            }
        }
        .navigationTitle(shelfTitle)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "找一本漫画")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("排序", selection: $model.comicSort) {
                        ForEach(ComicSort.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Picker("方向", selection: $model.comicSortAscending) {
                        Text("升序").tag(true)
                        Text("降序").tag(false)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("排序")
                Button {
                    Task { await model.refreshComics(reportErrors: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("重新扫描漫画")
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
        .task { await model.refreshComics() }
        .sheet(item: $catalog) { book in
            ComicCatalogSheet(book: book) { chapter, page in
                catalog = nil
                reading = ComicSession(book: book, chapterIndex: chapter, page: page)
            }
        }
        .fullScreenCover(item: $reading) { session in
            ComicReaderView(session: session).environmentObject(model)
        }
    }

    private func open(_ book: ComicBook) {
        if book.chapters.count <= 1 {
            let page = ComicProgress.bookmark(for: book.id)?.page ?? 0
            reading = ComicSession(book: book, chapterIndex: 0, page: page)
        } else {
            catalog = book
        }
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 44))
                .foregroundStyle(Ink.accent)
            Text("还没有漫画")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.paper)
            Text("把下载好的 zip、cbz 或 7z 放进「文件」App → 我的 iPad → 绘匣 → database → comic → archives。\n打开绘匣就会自动解开到 database/comic/extracted。一本一个包，或一个文件夹里按话数放好几个。第2话会排在第10话前面。")
                .font(.body)
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            Button("重新扫描") { Task { await model.refreshComics(reportErrors: true) } }
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
    }

    private var filteredEmpty: some View {
        VStack(spacing: 12) {
            Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "这个书柜还没有漫画" : "没有找到")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.paper)
            Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "把漫画拖到左侧的书柜里。" : "换个词再找一次。")
                .font(.body)
                .foregroundStyle(Ink.muted)
        }
        .padding(32)
    }
}

private struct ComicCard: View {
    let book: ComicBook
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ComicCover(book: book)
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if let mark = ComicProgress.bookmark(for: book.id),
                       let chapter = book.chapters.first(where: { $0.id == mark.chapterID }) {
                        Text(book.chapters.count > 1 ? chapter.title : "读到 \(mark.page + 1)")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.62), in: Capsule())
                            .padding(8)
                    }
                }
            Text(book.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Ink.paper)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(book.subtitle)
                .font(.caption)
                .foregroundStyle(Ink.muted)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .draggable(ShelfDragItem.comic(book.id).payload) {
            ComicCover(book: book)
                .frame(width: 96, height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityAddTraits(.isButton)
    }
}

private struct ComicCover: View {
    let book: ComicBook
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Ink.card, Ink.accent.opacity(0.35), Ink.background], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(book.title.prefix(1)))
                .font(Typeface.display(42))
                .foregroundStyle(Ink.paper.opacity(0.9))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: book.id) { image = await thumbnail() }
    }

    private func thumbnail() async -> UIImage? {
        guard let page = book.chapters.first?.pages.first else { return nil }
        let data = await Task.detached(priority: .utility) { try? ComicStore.pageData(page) }.value
        guard let data else { return nil }
        return ComicImage.decode(data, maxPixel: 480)
    }
}

private struct ComicSession: Identifiable {
    let book: ComicBook
    var chapterIndex: Int
    var page: Int
    var id: String { book.id }
}

private struct ComicCatalogSheet: View {
    let book: ComicBook
    let read: (Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let mark = ComicProgress.bookmark(for: book.id),
                   let index = book.chapters.firstIndex(where: { $0.id == mark.chapterID }) {
                    Button {
                        read(index, mark.page)
                    } label: {
                        Label("继续 \(book.chapters[index].title)", systemImage: "book")
                    }
                }
                ForEach(Array(book.chapters.enumerated()), id: \.element.id) { index, chapter in
                    Button {
                        let saved = ComicProgress.bookmark(for: book.id)
                        let page = saved?.chapterID == chapter.id ? saved?.page ?? 0 : 0
                        read(index, page)
                    } label: {
                        HStack {
                            Text(chapter.title)
                                .foregroundStyle(Ink.paper)
                            Spacer()
                            Text(chapter.pages.isEmpty ? (isSevenZip(chapter) ? "7z" : "没有图片") : "\(chapter.pages.count) 页")
                                .font(.caption)
                                .foregroundStyle(Ink.muted)
                        }
                    }
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func isSevenZip(_ chapter: ComicChapter) -> Bool {
        if case .sevenZip = chapter.source { return true }
        return false
    }
}

private struct ComicReaderView: View {
    let session: ComicSession
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel

    @State private var chapterIndex: Int
    @State private var pageIndex: Int
    @State private var pages: [ComicPage] = []
    @State private var image: UIImage?
    @State private var chrome = true
    @State private var mode: ComicReadMode
    @State private var rightToLeft: Bool
    @State private var loading = true
    @State private var message: String?
    @State private var pendingPage: Int?
    @State private var scrubbing = false
    @State private var scrubPage = 0

    init(session: ComicSession) {
        self.session = session
        _chapterIndex = State(initialValue: session.chapterIndex)
        _pageIndex = State(initialValue: max(0, session.page))
        _pendingPage = State(initialValue: max(0, session.page))
        _mode = State(initialValue: ComicProgress.mode)
        _rightToLeft = State(initialValue: ComicProgress.rightToLeft)
    }

    private var book: ComicBook { session.book }
    private var chapter: ComicChapter? {
        book.chapters.indices.contains(chapterIndex) ? book.chapters[chapterIndex] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .overlay(alignment: .top) { if chrome { topBar } }
        .overlay(alignment: .bottom) { if chrome { bottomBar } }
        .preferredColorScheme(.dark)
        .statusBarHidden(!chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .task(id: chapterIndex) { await loadChapter() }
        .onChange(of: pageIndex) { _, _ in
            guard mode == .page else {
                remember()
                return
            }
            Task { await showCurrentPage() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView("正在打开")
                .tint(.white)
                .foregroundStyle(.white)
        } else if let message, pages.isEmpty {
            Text(message)
                .foregroundStyle(.white.opacity(0.8))
                .padding(32)
                .onTapGesture { chrome.toggle() }
        } else if mode == .scroll {
            scrollBody
        } else if let image {
            PageStage(image: image, rightToLeft: rightToLeft, onTap: handleTap, onTurn: turn)
                .id(pageIndex)
        } else {
            Text(message ?? "这一页打不开")
                .foregroundStyle(.white.opacity(0.8))
                .onTapGesture { chrome.toggle() }
        }
    }

    private var scrollBody: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    ScrollPage(page: page)
                        .id(index)
                        .onTapGesture { chrome.toggle() }
                }
                if chapterIndex + 1 < book.chapters.count {
                    Button("下一话") { turn(forward: true) }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: scrollID)
    }

    private var scrollID: Binding<Int?> {
        Binding(get: { pageIndex }, set: { value in
            if let value { pageIndex = value }
        })
    }

    private var topBar: some View {
        HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).font(.headline).lineLimit(1)
                    Text(chapter?.title ?? "")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer()
                Menu {
                    ForEach(Array(book.chapters.enumerated()), id: \.element.id) { index, item in
                        Button {
                            pendingPage = 0
                            chapterIndex = index
                        } label: {
                            if index == chapterIndex {
                                Label(item.title, systemImage: "checkmark")
                            } else {
                                Text(item.title)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 36, height: 36)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(.black.opacity(0.72))
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text(pages.isEmpty ? "" : "\(pageIndex + 1) / \(pages.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Picker("阅读方式", selection: $mode) {
                    Text("卷轴").tag(ComicReadMode.scroll)
                    Text("翻页").tag(ComicReadMode.page)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
                if mode == .page {
                    Button(rightToLeft ? "右起" : "左起") {
                        rightToLeft.toggle()
                        ComicProgress.rightToLeft = rightToLeft
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                }
            }
            if pages.count > 1 {
                Slider(
                    value: Binding(
                        get: { Double(scrubbing ? scrubPage : pageIndex) },
                        set: { scrubPage = Int($0.rounded()) }
                    ),
                    in: 0...Double(pages.count - 1),
                    step: 1
                ) { editing in
                    scrubbing = editing
                    if !editing { pageIndex = scrubPage }
                }
                .tint(.white)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .background(.black.opacity(0.72))
        .onChange(of: mode) { _, new in ComicProgress.mode = new }
    }

    private func handleTap(_ point: CGPoint, _ size: CGSize) {
        let x = point.x / max(size.width, 1)
        if x < 0.28 {
            turn(forward: rightToLeft)
        } else if x > 0.72 {
            turn(forward: !rightToLeft)
        } else {
            chrome.toggle()
        }
    }

    private func turn(forward: Bool) {
        if forward {
            if pageIndex + 1 < pages.count {
                pageIndex += 1
            } else if chapterIndex + 1 < book.chapters.count {
                pendingPage = 0
                chapterIndex += 1
            }
        } else if pageIndex > 0 {
            pageIndex -= 1
        } else if chapterIndex > 0 {
            pendingPage = Int.max
            chapterIndex -= 1
        }
    }

    private func loadChapter() async {
        guard let chapter else { return }
        loading = true
        message = nil
        image = nil
        let cache = model.store.storageRoot.appendingPathComponent("ComicCache", isDirectory: true)
        let loaded = await Task.detached(priority: .userInitiated) { () -> Result<[ComicPage], Error> in
            Result { try ComicStore.loadPages(chapter, cache: cache) }
        }.value
        loading = false
        switch loaded {
        case .failure(let error):
            pages = []
            message = error.localizedDescription
        case .success(let list):
            pages = list
            guard !list.isEmpty else {
                message = "这一话里没有图片"
                return
            }
            let wanted = pendingPage ?? pageIndex
            pendingPage = nil
            pageIndex = wanted == Int.max ? list.count - 1 : min(max(0, wanted), list.count - 1)
            if mode == .page { await showCurrentPage() }
            else { remember() }
        }
    }

    private func showCurrentPage() async {
        guard pages.indices.contains(pageIndex) else { return }
        let page = pages[pageIndex]
        let data = await Task.detached(priority: .userInitiated) { try? ComicStore.pageData(page) }.value
        if let data, let decoded = ComicImage.decode(data, maxPixel: 2000) {
            image = decoded
            message = nil
        } else {
            image = nil
            message = "这一页打不开"
        }
        remember()
    }

    private func remember() {
        guard let chapter else { return }
        ComicProgress.save(bookID: book.id, chapterID: chapter.id, page: pageIndex)
    }
}

private struct PageStage: View {
    let image: UIImage
    let rightToLeft: Bool
    let onTap: (CGPoint, CGSize) -> Void
    let onTurn: (Bool) -> Void
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in scale = min(4, max(1, value.magnification)) }
                        .onEnded { value in
                            scale = min(4, max(1, value.magnification))
                            if scale <= 1.01 {
                                scale = 1
                                offset = .zero
                                baseOffset = .zero
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard scale > 1.01 else { return }
                            offset = CGSize(
                                width: baseOffset.width + value.translation.width,
                                height: baseOffset.height + value.translation.height
                            )
                        }
                        .onEnded { value in
                            if scale > 1.01 {
                                baseOffset = offset
                                return
                            }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if hypot(dx, dy) < 16 {
                                onTap(value.startLocation, geo.size)
                            } else if abs(dx) > 48, abs(dx) > abs(dy) {
                                onTurn(rightToLeft ? dx > 0 : dx < 0)
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    if scale > 1.05 {
                        scale = 1
                        offset = .zero
                        baseOffset = .zero
                    } else {
                        scale = 2.4
                    }
                }
        }
    }
}

private struct ScrollPage: View {
    let page: ComicPage
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
            }
        }
        .task(id: page.id) {
            let data = await Task.detached(priority: .utility) { try? ComicStore.pageData(page) }.value
            if let data { image = ComicImage.decode(data, maxPixel: 1600) }
        }
    }
}

enum ComicImage {
    static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
