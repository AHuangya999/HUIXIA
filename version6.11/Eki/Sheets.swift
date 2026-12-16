// 两张从书架弹出来的页面：游戏详情，和 VNDB 封面候选。
// 详情页改标题、看脚本和封包、从相册换封面；点「开始」会先关掉自己再交给播放器。
// 封面页只负责展示 model.coverResults。点一张就下载并写进这本书，然后关闭。
import SwiftUI
import UIKit
import EkiCore
import PhotosUI

struct GameDetailSheet: View { // 一本书的详情。LibraryView 在 model.detail 非空时以 sheet 打开
    @EnvironmentObject private var model: AppModel // 改名、换封面、播放都走模型，这里不直接写磁盘
    @Environment(\.dismiss) private var dismiss // 关掉这张 sheet。开始和搜封面会先关再做下一步，避免两层页面叠在一起
    let game: GameRecord // 打开时传入的记录。改名成功后模型会换成新记录，但这个 let 仍是打开时的那份
    @State private var title: String // 标题输入框的草稿。提交或点「保存标题」才写进书架
    @State private var photo: PhotosPickerItem? // 相册选中项。onChange 里把它转成图片数据

    init(game: GameRecord) { // 用当前书名填输入框。State 的初值必须在 init 里设
        self.game = game
        _title = State(initialValue: game.title) // 草稿从记录来。用户改字不会立刻改书架
    }

    var body: some View { // 封面、可编辑标题、引擎说明，以及开始、搜封面、从相册选
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 18) {
                        CoverArtwork(url: model.coverImageURL(game), title: game.title) // 和书架同一套封面加载。没有文件就显示书名首字
                            .frame(width: 150, height: 225) // 150×225 仍是 2:3
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("标题", text: $title) // 绑的是草稿，不是 game.title，所以可以改完再保存
                                .font(Typeface.display(28))
                                .textFieldStyle(.plain)
                                .onSubmit { model.rename(game, to: title) } // 键盘提交时写入书架。空标题会被模型忽略
                            Text(game.engine.longName) // 引擎全名，颜色和卡片角标一致
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(game.engine.tint)
                            Text(game.playTimeText) // 这部自己的累计时长，不是全书架合计
                                .foregroundStyle(Ink.muted)
                            if let last = game.lastPlayedAt { // 从没打开过就不显示「上次」
                                Text("上次 \(last.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(Ink.muted)
                            }
                            Text("打开 \(game.sessionCount) 次") // play() 每次成功进入都会加一
                                .font(.caption)
                                .foregroundStyle(Ink.muted)
                        }
                    }
                    Text(model.usesNativeEngine(game) ? "将使用 Kirikiri 真引擎启动。" : (model.usesNativeONS(game) ? "将使用 ONScripter 启动。存档写在这部游戏的 savedata 里。" : game.launchNote))
                    Picker("脚本读取编码", selection: Binding(
                        get: { model.encoding(for: game) },
                        set: { model.setEncoding($0, for: game) }
                    )) {
                        Text("默认（UTF-8）").tag("")
                        Text("Shift_JIS").tag("Shift_JIS")
                        Text("UTF-8").tag("UTF-8")
                        Text("GBK").tag("GBK")
                    }
                    .font(.caption) // 能不能运行、缺什么。导入识别时写进记录，这里原样展示
                        .font(.body)
                        .foregroundStyle(Ink.paper.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true) // 说明可能很长，按内容增高，不要被裁成一行
                    if let script = game.scriptName { // 识别到入口脚本才显示。未知引擎可能没有
                        labeled("脚本", script)
                    }
                    if !game.archiveNames.isEmpty { // 封包文件名，例如 xp3。没有就整行不画
                        labeled("封包", game.archiveNames.joined(separator: "、"))
                    }
                    if !game.markers.isEmpty { // 导入时记下的标记，和播放器阻塞页用的是同一份
                        labeled("标记", game.markers.joined(separator: "、"))
                    }
                    HStack {
                        Button(model.canStart(game) ? "开始" : "查看说明") {
                            let current = game // 先抓住这条记录。dismiss 之后 sheet 可能销毁，闭包里再读 game 不可靠
                            dismiss() // 先关详情，再开全屏，避免播放器盖在 sheet 下面
                            Task { // 等动画不能堵在按钮回调里
                                try? await Task.sleep(nanoseconds: 350_000_000) // 等 0.35 秒让收起动画结束，再切换 playing
                                model.play(current) // 能启动就计时并全屏；不能就再次把 detail 设上
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("搜索封面") {
                            let current = game // 同样先抓住，避免 dismiss 后记录失效
                            dismiss() // 关掉详情，封面选择页才能单独弹出
                            Task { // 搜索是网络请求，先离开按钮回调
                                try? await Task.sleep(nanoseconds: 350_000_000) // 等详情 sheet 关掉再搜，否则选择页可能被这张挡住
                                await model.searchCover(for: current, automatic: false) // 手动：有结果打开选择页，没有就弹错误
                            }
                        }
                        .buttonStyle(.bordered)
                        PhotosPicker(selection: $photo, matching: .images) { // 只许选图片。选中后 photo 变化，下面的 onChange 去读字节
                            Text("从相册选")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(24)
            }
            .background(Ink.background)
            .navigationTitle("详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() } // 不保存草稿。没点保存或提交的标题修改会丢掉
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存标题") { model.rename(game, to: title) } // 和键盘提交同一条写盘路径
                }
            }
        }
        .onChange(of: photo) { _, item in // 相册选择变化
            guard let item else { return } // 清掉选择时 item 为 nil，不要把封面也清掉
            Task { // 读相册字节是异步的，不能堵在 onChange 里
                if let data = try? await item.loadTransferable(type: Data.self) { // 向照片框架要原始字节。失败就保持原封面
                    try? model.applyCover(data: data, to: game.id) // 存成 jpg 并刷新详情里的封面
                }
            }
        }
        .presentationDetents([.large]) // 详情固定大尺寸，封面和说明需要高度
    }

    private func labeled(_ name: String, _ value: String) -> some View { // 「脚本 / 封包 / 标记」三行的统一排法：小标签在上，值在下
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.caption)
                .foregroundStyle(Ink.muted)
            Text(value)
                .font(.callout)
                .foregroundStyle(Ink.paper)
        }
    }
}

struct SettingsSheet: View { // 设置页：外观、游戏文件夹说明、左侧栏顺序。
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    // 「关于」里的版本信息：应用版本、引擎桥接版本、滤镜框架版本。
    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var bridgeVersionText: String {
        String(cString: eki_krkr_version())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $model.darkMode) {
                        Label("深色模式", systemImage: model.darkMode ? "moon.fill" : "sun.max.fill")
                    }
                    .tint(Ink.accent)
                } header: {
                    Text("外观")
                } footer: {
                    Text("关掉就是浅色（米白底、深色字）。所有页面会一起切换。")
                }

                Section("游戏文件夹") {
                    Text("文件 › 绘匣 › database › galgame › archives")
                        .font(.callout)
                    Text("游戏的 zip / 7z 放进 database/galgame/archives，解开后在 database/galgame/extracted。漫画的 zip / cbz / 7z 放进 database/comic/archives，解开后在 database/comic/extracted。日志在 logs。")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                }

                Section {
                    NavigationLink {
                        SidebarOrderEditor()
                    } label: {
                        Label("左侧栏", systemImage: "list.number")
                    }
                } footer: {
                    Text("和导航栏一样，分成 Galgame、Comic、Music、Video。拖到隐藏就会从导航栏拿掉。书柜在导航栏里新建。")
                }

                Section("关于") {
                    LabeledContent("应用版本", value: appVersionText)
                    LabeledContent("引擎桥接", value: bridgeVersionText)
                    Text("绘匣")
                        .font(.callout)
                    Text("本地播放，不上传游戏文件；封面来自 VNDB。")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SidebarOrderEditor: View { // 上下两块分开：上面显示，下面隐藏。空的那一块也留着，才能拖进去。
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SidebarOrderTable(layout: Binding(
            get: { model.sidebarLayout },
            set: { model.sidebarLayout = $0 }
        ))
        .navigationTitle("左侧栏")
        .navigationBarTitleDisplayMode(.inline)
        .background(Ink.background)
    }
}

private struct SidebarOrderTable: UIViewControllerRepresentable {
    @Binding var layout: SidebarLayout

    func makeUIViewController(context: Context) -> SidebarOrderController {
        let controller = SidebarOrderController()
        controller.layout = layout
        controller.onChange = { layout = $0 }
        return controller
    }

    func updateUIViewController(_ controller: SidebarOrderController, context: Context) {
        guard controller.layout != layout else { return }
        controller.layout = layout
        controller.tableView.reloadData()
    }
}

private final class SidebarOrderController: UITableViewController {
    var layout = SidebarLayout(visible: [], hidden: [])
    var onChange: (SidebarLayout) -> Void = { _ in }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private var rowCountsDuringMove: [Int]?

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.setEditing(true, animated: false)
        tableView.allowsSelection = false
        tableView.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 12))
        let repaired = layout.repaired()
        if repaired != layout {
            layout = repaired
            onChange(repaired)
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 8 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if let rowCountsDuringMove, section < rowCountsDuringMove.count { return rowCountsDuringMove[section] }
        let count = entries(in: section).count
        return count == 0 ? 1 : count
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let group = SidebarGroup.allCases[section % 4]
        let leafFilled = !group.branches && !entries(in: section).isEmpty
        if leafFilled && section != 0 && section != 4 { return nil }
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 4
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: section % 4 == 0 ? 16 : 6, left: 4, bottom: 4, right: 0)
        if section % 4 == 0 {
            let block = UILabel()
            block.text = section >= 4 ? "隐藏" : "显示"
            block.font = .preferredFont(forTextStyle: .headline)
            stack.addArrangedSubview(block)
        }
        if !leafFilled {
            let name = UILabel()
            name.text = group.title
            name.font = .preferredFont(forTextStyle: .subheadline)
            name.textColor = .secondaryLabel
            stack.addArrangedSubview(name)
        }
        return stack
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        let group = SidebarGroup.allCases[section % 4]
        let leafFilled = !group.branches && !entries(in: section).isEmpty
        if leafFilled && section != 0 && section != 4 { return 8 }
        return section % 4 == 0 ? 62 : 30
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        entries(in: indexPath.section).isEmpty ? 52 : 48
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let rows = entries(in: indexPath.section)
        let group = SidebarGroup.allCases[indexPath.section % 4]
        if indexPath.row >= rows.count {
            let cell = tableView.dequeueReusableCell(withIdentifier: "drop") ?? UITableViewCell(style: .default, reuseIdentifier: "drop")
            var content = cell.defaultContentConfiguration()
            content.text = rows.isEmpty ? (indexPath.section >= 4 ? "拖到这里隐藏" : "拖到这里显示") : nil
            content.textProperties.color = .secondaryLabel
            content.textProperties.alignment = .center
            cell.contentConfiguration = content
            return cell
        }
        let entry = rows[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry") ?? UITableViewCell(style: .default, reuseIdentifier: "entry")
        var content = cell.defaultContentConfiguration()
        content.text = entry.title
        content.image = UIImage(systemName: entry.symbol)
        cell.contentConfiguration = content
        cell.indentationLevel = group.branches ? 1 : 0
        cell.indentationWidth = 16
        return cell
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        indexPath.row < entries(in: indexPath.section).count
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        let group = sourceIndexPath.section % 4
        let section = proposed.section % 4 == group ? proposed.section : (proposed.section >= 4 ? 4 : 0) + group
        let count = entries(in: section).count
        let maxRow = count == 0 ? 0 : count - 1
        return IndexPath(row: min(max(proposed.row, 0), maxRow), section: section)
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        let sourceRows = entries(in: sourceIndexPath.section)
        guard sourceIndexPath.row < sourceRows.count else { return }
        let before = (0..<8).map { shownCount($0) }
        let group = SidebarGroup.allCases[sourceIndexPath.section % 4]
        var sourceItems = sourceRows
        let item = sourceItems.remove(at: sourceIndexPath.row)
        let sourceHidden = sourceIndexPath.section >= 4
        let destinationHidden = destinationIndexPath.section >= 4
        if sourceIndexPath.section == destinationIndexPath.section {
            var row = destinationIndexPath.row
            if sourceIndexPath.row < row { row -= 1 }
            sourceItems.insert(item, at: min(max(row, 0), sourceItems.count))
            store(sourceItems, group: group, hidden: sourceHidden)
        } else {
            var destinationItems = entries(in: destinationIndexPath.section)
            destinationItems.insert(item, at: min(max(destinationIndexPath.row, 0), destinationItems.count))
            store(sourceItems, group: group, hidden: sourceHidden)
            store(destinationItems, group: group, hidden: destinationHidden)
        }
        layout = layout.repaired()
        onChange(layout)
        var expected = before
        if sourceIndexPath.section != destinationIndexPath.section {
            expected[sourceIndexPath.section] -= 1
            expected[destinationIndexPath.section] += 1
        }
        let after = (0..<8).map { shownCount($0) }
        guard expected != after else { return }
        rowCountsDuringMove = expected
        settleAfterMove(tries: 8)
    }

    private func shownCount(_ section: Int) -> Int {
        let count = entries(in: section).count
        return count == 0 ? 1 : count
    }

    private func settleAfterMove(tries: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.tableView.hasUncommittedUpdates, tries > 0 {
                self.settleAfterMove(tries: tries - 1)
                return
            }
            self.rowCountsDuringMove = nil
            self.tableView.reloadData()
        }
    }

    private func entries(in section: Int) -> [SidebarEntry] {
        let group = SidebarGroup.allCases[section % 4]
        let pool = section >= 4 ? layout.hidden : layout.visible
        return pool.filter { $0.group == group }
    }

    private func store(_ items: [SidebarEntry], group: SidebarGroup, hidden: Bool) {
        let pool = hidden ? layout.hidden : layout.visible
        let replaced = replacing(pool, group: group, with: items)
        if hidden { layout.hidden = replaced } else { layout.visible = replaced }
    }

    private func replacing(_ pool: [SidebarEntry], group: SidebarGroup, with items: [SidebarEntry]) -> [SidebarEntry] {
        var result: [SidebarEntry] = []
        var inserted = false
        for entry in pool {
            if entry.group == group {
                if !inserted {
                    result.append(contentsOf: items)
                    inserted = true
                }
            } else {
                result.append(entry)
            }
        }
        guard !inserted else { return result }
        var ordered: [SidebarEntry] = []
        var placed = false
        for entry in result {
            if !placed, entry.group.rawValue > group.rawValue {
                ordered.append(contentsOf: items)
                placed = true
            }
            ordered.append(entry)
        }
        if !placed { ordered.append(contentsOf: items) }
        return ordered
    }
}

struct PasswordPromptSheet: View { // 解压加密包时弹出，输入密码后原解压流程继续
    @EnvironmentObject private var model: AppModel
    let prompt: PasswordPrompt
    @State private var value = "" // 用户输入的密码，只在内存里，不落盘
    @FocusState private var focused: Bool // 一打开就聚焦，省得再点一下输入框

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(prompt.incorrect ? "密码不对，再试一次" : "这个压缩包需要密码")
                    .font(Typeface.display(22))
                    .foregroundStyle(Ink.paper)
                Text(prompt.archiveName)
                    .font(.callout)
                    .foregroundStyle(Ink.muted)
                SecureField("解压密码", text: $value)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit { submit() } // 键盘上点「前往」等于点解压
                Text("密码只用来解开这个包，不会保存，也不会联网发送。")
                    .font(.caption)
                    .foregroundStyle(Ink.muted)
                HStack {
                    Button("跳过这个包") { model.cancelPassword() } // 跳过：流程记成失败，继续处理后面的包
                    Spacer()
                    Button("解压") { submit() }
                        .buttonStyle(.borderedProminent)
                        .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.background)
            .navigationTitle("输入密码")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.height(300)])
        .interactiveDismissDisabled() // 下滑关掉会让解压流程一直等不到密码，只允许用按钮离开
        .onAppear { focused = true }
    }

    private func submit() {
        let entered = value // 先存下来，再清空输入框，避免下一次弹框还留着旧密码
        value = ""
        model.submitPassword(entered) // 放行等待中的解压；密码错了会再次弹出并显示「密码不对」
    }
}

struct CoverSearchSheet: View { // VNDB 候选网格。model.coverTarget 非空时由书架弹出
    @EnvironmentObject private var model: AppModel // 候选、搜索中状态、下载封面都在模型里
    @Environment(\.dismiss) private var dismiss // 选中一张或点关闭时收起
    let game: GameRecord // 要换封面的那一本。下载时用它的 id，不用 coverTarget，避免中途被改掉

    var body: some View { // 三种状态：正在搜、没有候选、有候选可点
        NavigationStack {
            Group {
                if model.searchingCover && model.coverResults.isEmpty { // 请求还没回来，且没有旧候选可先显示
                    ProgressView("正在搜索 VNDB")
                } else if model.coverResults.isEmpty { // 搜完仍为空。自动匹配失败不会打开这页，所以这里多半是手动搜无结果
                    ContentUnavailableView("没有封面候选", systemImage: "photo", description: Text("可以在详情里改标题后再搜。"))
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) { // 每张候选至少 140 宽，横屏能多列
                            ForEach(model.coverResults, id: \.id) { item in // 用 VNDB 条目 id 区分，标题可能重复
                                Button {
                                    Task { // 下载封面是网络请求，放进异步任务，点选不会卡住网格
                                        if let url = item.imageURL ?? item.thumbnailURL { // 大图优先，没有就用缩略图。两个都没有就不下载
                                            try? await model.applyCover(from: url, vndbID: item.id, to: game.id) // 下载、存封面、记下 VNDB id
                                            dismiss() // 成功后关掉选择页。失败时 try? 吞掉错误，页面留着可以再点
                                        }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        AsyncImage(url: item.thumbnailURL ?? item.imageURL) { phase in // 网格里优先用缩略图，减少流量；没有缩略图才拉大图
                                            switch phase {
                                            case .success(let image): // 下载并解码成功，填满下面的 190 高框
                                                image.resizable().scaledToFill()
                                            default: // 空、失败、加载中都先铺卡片色，不闪白
                                                Ink.card
                                            }
                                        }
                                        .frame(height: 190)
                                        .clipped()
                                        Text(item.title) // VNDB 主标题，可能和书架标题不一样
                                            .font(.caption)
                                            .foregroundStyle(Ink.paper)
                                            .lineLimit(2)
                                        if let alt = item.altTitles.first { // 有别名就再给一行，方便对上中文译名
                                            Text(alt)
                                                .font(.caption2)
                                                .foregroundStyle(Ink.muted)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .buttonStyle(.plain) // 不用系统按钮底，封面自己就是可点区域
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .background(Ink.background)
            .navigationTitle("选择封面")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        model.coverTarget = nil // 清掉打开这页的标记，否则 sheet(item:) 会认为还要显示
                        dismiss()
                    }
                }
            }
        }
        .task { // 页面出现时如果还没有候选，就再搜一次。从详情进来时模型可能已经搜过并填好结果
            if model.coverResults.isEmpty { // 已有结果就不再打一次 VNDB
                await model.searchCover(for: game, automatic: false) // 手动模式：空结果会写 lastError，并再次设置 coverTarget
            }
        }
    }
}
