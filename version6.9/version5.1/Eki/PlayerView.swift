// 全屏播放器。舞台画背景和立绘，底部是台词；点屏幕推进剧本，选项出现时改成点按钮。
// PlayerView 只负责界面和手势。真正读脚本、改快照的是 PlayerModel 里的 ScenarioEngine。
// 出现时打开音频会话并读书签，消失时把书签写回这本书的路径，并停掉 BGM 和自动播放。
// 音乐跟 snapshot.musicPath 走，音效只播一次；自动模式每 2.2 秒尝试推进一句。
import SwiftUI
import EkiCore
import AVFoundation

struct PlayerView: View { // 全屏游戏画面。LibraryView 在 playing 非空时盖上来
    @EnvironmentObject private var model: AppModel // 读存档路径、显示累计时长。返回时由外层 onDismiss 停计时
    @Environment(\.dismiss) private var dismiss // 关掉这个全屏。顶栏返回和「读到这个包」的按钮都用它
    let game: GameRecord // 打开时的记录。标题兜底和书签路径用它的 id
    @StateObject private var player: PlayerModel // 播放状态。init 里创建，界面重建不会新开一局
    @State private var showLog = false // 为 true 时弹出履历。上滑也会打开它
    @State private var showWarnings = false // 为 true 时弹出引擎运行提示
    @State private var auto = false // 自动播放开关。真正的循环在 PlayerModel.setAuto

    init(game: GameRecord, directory: URL) { // directory 是解压后的游戏目录，引擎从这里找脚本和图片
        self.game = game
        _player = StateObject(wrappedValue: PlayerModel(game: game, directory: directory)) // 用游戏目录建引擎。StateObject 的包装必须在 init 里完成
    }

    var body: some View { // 舞台铺满，顶栏和文本浮在上面。点空白推进，上滑开履历
        GeometryReader { proxy in // 要舞台的真实宽高。立绘位置按比例算，不写死像素
            ZStack {
                stage(in: proxy.size) // 背景色、背景图、立绘、读不下去时的说明
                VStack {
                    topBar
                    Spacer() // 把选项和文本顶到底部，舞台中间留给立绘
                    if !player.snapshot.choices.isEmpty { // 有选项时先画按钮。点屏幕不会把选项跳过
                        choices
                    }
                    if !player.hideText { // 顶栏可以藏起文本框，看背景
                        textPanel
                    }
                }
            }
            .contentShape(Rectangle()) // 空白区域也能接到点击，否则点到背景图没反应
            .onTapGesture { player.advance() } // 点一下读下一句。等选项或被阻塞时 advance 自己会忽略
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in // 拖过 30 点才算手势，避免和点击打架
                if value.translation.height > 50 { showLog = true } // 向下滑超过 50 点打开履历
            })
        }
        .background(Color.black) // 舞台没铺满时露出黑底，而不是系统默认背景
        .statusBarHidden() // 全屏阅读时藏状态栏
        .onAppear { // 每次进入全屏准备音频和书签。书签文件可以不存在
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default) // 播放类别：静音开关下仍出声，适合 BGM
            try? AVAudioSession.sharedInstance().setActive(true) // 激活会话，否则 AVAudioPlayer 可能没声音
            player.start(bookmark: model.bookmarkURL(game.id)) // 有存档就从书签恢复，没有就从脚本开头
        }
        .onDisappear { // 离开全屏：先存进度再停声音。外层还会 stopPlaying 结算时长
            if let data = player.engine.makeBookmark() { // 引擎能生成书签才写。有的包读到阻塞处可能没有可存的位置
                try? data.write(to: model.bookmarkURL(game.id), options: .atomic) // 原子写入这本书的书签路径，写一半崩溃不会留下坏文件
            }
            player.stopAudio() // 停 BGM、音效和自动播放任务，否则返回书架还在响
        }
        .onChange(of: player.snapshot.musicPath) { _, _ in player.syncMusic() } // 剧本换曲时路径变了才切歌，同一首不重启
        .onChange(of: player.snapshot.effectPath) { _, _ in player.playEffect() } // 新音效路径出现就播一次，播完引擎会清掉
        .onChange(of: auto) { _, enabled in player.setAuto(enabled) } // 顶栏开关驱动自动推进任务
        .sheet(isPresented: $showLog) { backlog } // 履历列表
        .alert("运行提示", isPresented: $showWarnings) { // 引擎警告，例如不认识的指令
            Button("知道了", role: .cancel) {}
        } message: {
            Text(player.snapshot.warnings.joined(separator: "\n")) // 多条警告拼成一段
        }
    }

    private func stage(in size: CGSize) -> some View { // 一层层画：底色、背景图、立绘、读不下去时的说明
        ZStack {
            if let color = player.snapshot.backgroundColor { // 剧本给了纯色背景，例如示例里的 bg black
                Color(red: color.red, green: color.green, blue: color.blue)
            } else {
                Color.black // 没指定颜色时用黑，避免露出未初始化的灰
            }
            if let path = player.snapshot.backgroundPath, let image = UIImage(contentsOfFile: path) { // 背景图路径来自引擎解析出的文件。读失败就只留底色
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height) // 铺满当前舞台，旋转屏幕时跟着变
                    .clipped()
            }
            ForEach(player.snapshot.sprites.filter { !$0.hidden }) { sprite in // 隐藏的立绘不画，但引擎里还留着位置
                if let path = sprite.path, let image = UIImage(contentsOfFile: path) { // 立绘文件缺失就跳过这一张，不挡住台词
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(height: size.height * 0.78) // 立绘高度跟舞台走，大约占 78%
                        .position(spritePosition(sprite, in: size)) // 左中右，或脚本给的绝对坐标
                }
            }
            if let reason = player.snapshot.blockedReason { // 引擎读不下去，盖一层说明，而不是停在空白
                blocked(reason)
            }
        }
        .ignoresSafeArea() // 舞台伸进安全区，文本框自己留边
    }

    private func spritePosition(_ sprite: StageSprite, in size: CGSize) -> CGPoint { // 把脚本里的锚点换成舞台上的点。y 固定在偏上，给底部文本留空
        let y = size.height * 0.46 // 左中右三种站位共用这条高度
        switch sprite.anchor {
        case .left: return CGPoint(x: size.width * 0.24, y: y) // 靠左，不贴边
        case .right: return CGPoint(x: size.width * 0.76, y: y) // 靠右
        case .center: return CGPoint(x: size.width * 0.5, y: y) // 正中。示例里的店主走这里
        case .absolute: return CGPoint(x: size.width * min(1, max(0, sprite.x)), y: size.height * min(1, max(0, sprite.y * 0.7))) // 脚本坐标夹到 0...1，y 再乘 0.7，避免立绘沉进文本框
        }
    }

    private var topBar: some View { // 返回、标题、已玩时长，以及自动、隐藏文本、警告
        HStack(spacing: 14) {
            Button {
                dismiss() // 关全屏。onDisappear 写书签，外层 onDismiss 停计时
            } label: {
                Image(systemName: "chevron.left")
                    .padding(10)
                    .background(.black.opacity(0.35), in: Circle())
            }
            .accessibilityLabel("返回书架")
            VStack(alignment: .leading, spacing: 2) {
                Text(player.snapshot.title.isEmpty ? game.title : player.snapshot.title) // 剧本 caption 优先，没有就用书架标题
                    .font(Typeface.display(18))
                    .lineLimit(1)
                Text(model.livePlayTime > 0 ? PlayTimeFormat.string(seconds: model.livePlayTime) : game.playTimeText) // 心跳更新后的累计优先。刚进来还是 0 就用记录里的文案
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Button {
                auto.toggle() // 切换本地开关，onChange 再去启停自动任务
            } label: {
                Image(systemName: auto ? "play.circle.fill" : "play.circle") // 填充表示正在自动
            }
            .accessibilityLabel(auto ? "关闭自动" : "自动播放")
            Button {
                player.hideText.toggle() // 只藏文本框，不推进剧本
            } label: {
                Image(systemName: player.hideText ? "text.bubble" : "text.bubble.fill")
            }
            .accessibilityLabel("隐藏文本")
            if !player.snapshot.warnings.isEmpty { // 没有警告就不占按钮位
                Button { showWarnings = true } label: { // 打开警告弹窗，内容是 snapshot.warnings
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityLabel("查看提示")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }

    private var textPanel: some View { // 底部台词框。说话人、正文，以及「还在等点击」或「完」的标记
        VStack(alignment: .leading, spacing: 8) {
            if let speaker = player.snapshot.speaker, !speaker.isEmpty { // 有名字才画名牌，旁白不占一行
                Text(speaker)
                    .font(Typeface.display(18))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Ink.stagePaper.opacity(0.92), in: Capsule())
            }
            Text(player.snapshot.text.isEmpty ? " " : player.snapshot.text) // 空字符串会把框高塌掉，用一个空格撑住
                .font(Typeface.body(22))
                .foregroundStyle(Ink.stagePaper)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineSpacing(6)
            HStack {
                Spacer()
                if player.snapshot.waiting == .ended { // 剧本走到 end，不再提示点击
                    Text("完")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                } else if player.snapshot.choices.isEmpty { // 没有选项、也没结束，就显示向下箭头表示还能点
                    Image(systemName: "chevron.down")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.62))
        .background(.ultraThinMaterial) // 两层背景：先磨砂再压一层黑，字在亮背景上仍可读
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 28)
        .padding(.bottom, 22)
    }

    private var choices: some View { // 选项按钮。点了把选项 id 交给引擎，不走 advance
        VStack(spacing: 10) {
            ForEach(player.snapshot.choices) { choice in
                Button(choice.title) { player.choose(choice.id) } // id 是引擎里的分支编号，标题只用于显示
                    .font(Typeface.body(18))
                    .frame(maxWidth: 520) // 宽屏上选项不要拉成一整条
                    .padding(.vertical, 12)
                    .background(Ink.stagePaper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.black)
            }
        }
        .padding(.bottom, 8)
    }

    private func blocked(_ reason: String) -> some View { // 引擎给出的阻塞原因。例如封包还读不全，不能假装还能继续点
        VStack(spacing: 14) {
            Text("已经读到这个包")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.stagePaper)
            Text(reason) // 引擎写的具体原因，不是固定文案
                .font(.body)
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            if !game.markers.isEmpty { // 导入时记下的标记，帮助判断缺了什么文件
                Text(game.markers.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(Ink.paper.opacity(0.7))
            }
            Button("返回书架") { dismiss() } // 和顶栏返回同一条退出路
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
        .padding(40)
    }

    private var backlog: some View { // 已读台词列表。数据是 snapshot.log，只读，不从这里回退剧本
        NavigationStack {
            List(player.snapshot.log) { line in
                VStack(alignment: .leading, spacing: 4) {
                    if let speaker = line.speaker { // 旁白没有说话人，只画正文
                        Text(speaker).font(.caption).foregroundStyle(Ink.accent)
                    }
                    Text(line.text).font(Typeface.body(17))
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("履历")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showLog = false } // 关掉 sheet。上滑打开的也从这里关
                }
            }
        }
        .presentationDetents([.medium, .large]) // 可以拉到半屏或全屏，不挡死舞台
    }
}

@MainActor // 改 snapshot 必须在主线程，界面才能跟着刷新
final class PlayerModel: ObservableObject { // 播放器的状态。引擎推进后把快照公布出去，并处理声音和自动播放
    @Published var snapshot: StageSnapshot // 当前画面：背景、立绘、台词、选项、等待原因。界面只读它
    @Published var hideText = false // 顶栏「隐藏文本」。不影响引擎，只影响画不画文本框
    let engine: ScenarioEngine // 真正解释脚本的对象。由引擎种类在 init 里选定
    let game: GameRecord // 这部游戏的记录。播放路径在构造时已经交给引擎
    private var music: AVAudioPlayer? // 循环 BGM。换曲时先停再换
    private var effect: AVAudioPlayer? // 一次性音效。新的会替换旧的播放器
    private var autoTask: Task<Void, Never>? // 自动播放的循环任务。关掉自动或离开画面时取消
    private var currentMusic: String? // 正在播的文件路径。和快照相同就不要重启，避免每句台词都重开 BGM

    init(game: GameRecord, directory: URL) { // 按引擎种类造解释器，并取出开局快照
        self.game = game
        engine = EngineFactory.make(directory: directory, engine: game.engine, scriptName: game.scriptName) // ONS / KRKR 走不同解释器。目录是解压后的游戏文件夹
        snapshot = engine.snapshot // 还没 start，先让界面有一份空快照，避免第一帧读到未初始化
    }

    func start(bookmark url: URL) { // 读这本书的书签并让引擎开始。文件不存在就从开头演
        let data = try? Data(contentsOf: url) // 读失败得到 nil，引擎把 nil 当成没有存档
        engine.start(bookmark: data) // 恢复到书签位置，或从脚本入口开始
        publish() // 把开局画面、音乐、音效同步到界面
    }

    func advance() { // 用户点屏幕，或自动播放到点。选项和阻塞状态不往下走
        guard snapshot.blockedReason == nil else { return } // 已经读不下去，点屏幕无效
        if snapshot.waiting == .choice { return } // 等选项时必须点按钮，点空白不能替用户选
        engine.advance() // 引擎读下一条指令，更新自己的快照
        publish() // 把新快照交给界面，并处理这一步带来的音乐、音效和等待
    }

    func choose(_ id: Int) { // 用户点了某个选项。id 来自按钮，对应引擎里的分支
        engine.choose(id) // 跳到该选项指向的标签
        publish()
    }

    func setAuto(_ enabled: Bool) { // 开或关自动播放。每次都先取消旧任务，避免两个循环同时推进
        autoTask?.cancel() // 旧循环在下一次检查 isCancelled 时停
        guard enabled else { return } // 关闭就到此为止，不再建新任务
        autoTask = Task { [weak self] in // 弱引用：播放器销毁后任务不要把它留住
            while !Task.isCancelled { // 被取消或换成新任务后退出循环
                try? await Task.sleep(nanoseconds: 2_200_000_000) // 每 2.2 秒看一次能不能往下读
                await MainActor.run { // 推进引擎必须回到主线程
                    guard let self, self.snapshot.waiting == .click, self.snapshot.choices.isEmpty else { return } // 只在「等点击且没有选项」时自动翻页，不替用户做选择
                    self.engine.advance()
                    self.publish()
                }
            }
        }
    }

    func syncMusic() { // 让正在播的 BGM 和快照里的路径一致。路径没变就什么都不做
        guard snapshot.musicPath != currentMusic else { return } // 同一首，不要 stop 再 play，否则每句台词都会重头响
        currentMusic = snapshot.musicPath // 先记下。即使文件打不开，也不会反复尝试同一条坏路径
        music?.stop() // 停掉上一首
        music = nil
        guard let path = snapshot.musicPath else { return } // 剧本要求静音，停完就结束
        guard let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { return } // 文件缺失或格式不对就保持静音
        player.numberOfLoops = -1 // -1 表示无限循环，直到下一首或离开画面
        player.prepareToPlay() // 先缓冲，减少第一声的延迟
        player.play() // 开始播
        music = player // 留着。下次换曲或 stopAudio 能停掉它
    }

    func playEffect() { // 播一次音效，然后告诉引擎这段效果已经消费，避免下一帧又播
        guard let path = snapshot.effectPath else { return } // 这一步没有音效
        effect = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) // 替换播放器。上一声如果还在，会被释放停掉
        effect?.play() // 不循环，播完即止
        engine.consumeEffect() // 清掉快照里的音效路径，onChange 不会因为同一次效果再触发
    }

    func stopAudio() { // 离开播放器时调用：停自动任务、BGM 和音效
        autoTask?.cancel() // 否则返回书架后仍每 2.2 秒推进
        music?.stop() // 停掉循环 BGM，否则返回书架还在响
        effect?.stop() // 停掉还没播完的音效
    }

    private func publish() { // 引擎状态变了之后的统一出口：刷新界面，并处理等待、音乐、音效
        snapshot = engine.snapshot // 界面观察的就是这个已发布快照
        if case .time(let ms) = snapshot.waiting { // 剧本要求等若干毫秒再继续，例如转场
            let delay = min(max(ms, 0), 1600) // 夹到 0...1600 毫秒，避免脚本写了一个极长等待把界面冻住
            Task { // 等待放进异步任务，publish 立刻返回，台词不会被 sleep 冻住
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) // 毫秒换成纳秒再睡
                engine.resumeTimer() // 通知引擎等待结束，可以读下一条
                publish() // 再公布一次，把等待结束后的画面推到界面
            }
        }
        syncMusic() // 这一步可能换了 BGM
        playEffect() // 这一步可能有一次性音效
    }
}
