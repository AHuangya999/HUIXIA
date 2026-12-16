import SwiftUI
import EkiCore
import AVFoundation

struct PlayerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let game: GameRecord
    @StateObject private var player: PlayerModel
    @State private var showLog = false
    @State private var showWarnings = false
    @State private var auto = false

    init(game: GameRecord, directory: URL) {
        self.game = game
        _player = StateObject(wrappedValue: PlayerModel(game: game, directory: directory))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                stage(in: proxy.size)
                VStack {
                    topBar
                    Spacer()
                    if !player.snapshot.choices.isEmpty {
                        choices
                    }
                    if !player.hideText {
                        textPanel
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { player.advance() }
            .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                if value.translation.height > 50 { showLog = true }
            })
        }
        .background(Color.black)
        .statusBarHidden()
        .onAppear {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.start(bookmark: model.bookmarkURL(game.id))
        }
        .onDisappear {
            if let data = player.engine.makeBookmark() {
                try? data.write(to: model.bookmarkURL(game.id), options: .atomic)
            }
            player.stopAudio()
        }
        .onChange(of: player.snapshot.musicPath) { _, _ in player.syncMusic() }
        .onChange(of: player.snapshot.effectPath) { _, _ in player.playEffect() }
        .onChange(of: auto) { _, enabled in player.setAuto(enabled) }
        .sheet(isPresented: $showLog) { backlog }
        .alert("运行提示", isPresented: $showWarnings) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(player.snapshot.warnings.joined(separator: "\n"))
        }
    }

    private func stage(in size: CGSize) -> some View {
        ZStack {
            if let color = player.snapshot.backgroundColor {
                Color(red: color.red, green: color.green, blue: color.blue)
            } else {
                Color.black
            }
            if let path = player.snapshot.backgroundPath, let image = UIImage(contentsOfFile: path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            }
            ForEach(player.snapshot.sprites.filter { !$0.hidden }) { sprite in
                if let path = sprite.path, let image = UIImage(contentsOfFile: path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(height: size.height * 0.78)
                        .position(spritePosition(sprite, in: size))
                }
            }
            if let reason = player.snapshot.blockedReason {
                blocked(reason)
            }
        }
        .ignoresSafeArea()
    }

    private func spritePosition(_ sprite: StageSprite, in size: CGSize) -> CGPoint {
        let y = size.height * 0.46
        switch sprite.anchor {
        case .left: return CGPoint(x: size.width * 0.24, y: y)
        case .right: return CGPoint(x: size.width * 0.76, y: y)
        case .center: return CGPoint(x: size.width * 0.5, y: y)
        case .absolute: return CGPoint(x: size.width * min(1, max(0, sprite.x)), y: size.height * min(1, max(0, sprite.y * 0.7)))
        }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .padding(10)
                    .background(.black.opacity(0.35), in: Circle())
            }
            .accessibilityLabel("返回书架")
            VStack(alignment: .leading, spacing: 2) {
                Text(player.snapshot.title.isEmpty ? game.title : player.snapshot.title)
                    .font(Typeface.display(18))
                    .lineLimit(1)
                Text(model.livePlayTime > 0 ? PlayTimeFormat.string(seconds: model.livePlayTime) : game.playTimeText)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Button {
                auto.toggle()
            } label: {
                Image(systemName: auto ? "play.circle.fill" : "play.circle")
            }
            .accessibilityLabel(auto ? "关闭自动" : "自动播放")
            Button {
                player.hideText.toggle()
            } label: {
                Image(systemName: player.hideText ? "text.bubble" : "text.bubble.fill")
            }
            .accessibilityLabel("隐藏文本")
            if !player.snapshot.warnings.isEmpty {
                Button { showWarnings = true } label: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityLabel("查看提示")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }

    private var textPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let speaker = player.snapshot.speaker, !speaker.isEmpty {
                Text(speaker)
                    .font(Typeface.display(18))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Ink.paper.opacity(0.92), in: Capsule())
            }
            Text(player.snapshot.text.isEmpty ? " " : player.snapshot.text)
                .font(Typeface.body(22))
                .foregroundStyle(Ink.paper)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineSpacing(6)
            HStack {
                Spacer()
                if player.snapshot.waiting == .ended {
                    Text("完")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                } else if player.snapshot.choices.isEmpty {
                    Image(systemName: "chevron.down")
                        .font(.caption)
                        .foregroundStyle(Ink.muted)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.62))
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 28)
        .padding(.bottom, 22)
    }

    private var choices: some View {
        VStack(spacing: 10) {
            ForEach(player.snapshot.choices) { choice in
                Button(choice.title) { player.choose(choice.id) }
                    .font(Typeface.body(18))
                    .frame(maxWidth: 520)
                    .padding(.vertical, 12)
                    .background(Ink.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.black)
            }
        }
        .padding(.bottom, 8)
    }

    private func blocked(_ reason: String) -> some View {
        VStack(spacing: 14) {
            Text("已经读到这个包")
                .font(Typeface.display(28))
                .foregroundStyle(Ink.paper)
            Text(reason)
                .font(.body)
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            if !game.markers.isEmpty {
                Text(game.markers.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(Ink.paper.opacity(0.7))
            }
            Button("返回书架") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
        .padding(40)
    }

    private var backlog: some View {
        NavigationStack {
            List(player.snapshot.log) { line in
                VStack(alignment: .leading, spacing: 4) {
                    if let speaker = line.speaker {
                        Text(speaker).font(.caption).foregroundStyle(Ink.accent)
                    }
                    Text(line.text).font(Typeface.body(17))
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("履历")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showLog = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published var snapshot: StageSnapshot
    @Published var hideText = false
    let engine: ScenarioEngine
    let game: GameRecord
    private var music: AVAudioPlayer?
    private var effect: AVAudioPlayer?
    private var autoTask: Task<Void, Never>?
    private var currentMusic: String?

    init(game: GameRecord, directory: URL) {
        self.game = game
        engine = EngineFactory.make(directory: directory, engine: game.engine, scriptName: game.scriptName)
        snapshot = engine.snapshot
    }

    func start(bookmark url: URL) {
        let data = try? Data(contentsOf: url)
        engine.start(bookmark: data)
        publish()
    }

    func advance() {
        guard snapshot.blockedReason == nil else { return }
        if snapshot.waiting == .choice { return }
        engine.advance()
        publish()
    }

    func choose(_ id: Int) {
        engine.choose(id)
        publish()
    }

    func setAuto(_ enabled: Bool) {
        autoTask?.cancel()
        guard enabled else { return }
        autoTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                await MainActor.run {
                    guard let self, self.snapshot.waiting == .click, self.snapshot.choices.isEmpty else { return }
                    self.engine.advance()
                    self.publish()
                }
            }
        }
    }

    func syncMusic() {
        guard snapshot.musicPath != currentMusic else { return }
        currentMusic = snapshot.musicPath
        music?.stop()
        music = nil
        guard let path = snapshot.musicPath else { return }
        guard let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { return }
        player.numberOfLoops = -1
        player.prepareToPlay()
        player.play()
        music = player
    }

    func playEffect() {
        guard let path = snapshot.effectPath else { return }
        effect = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
        effect?.play()
        engine.consumeEffect()
    }

    func stopAudio() {
        autoTask?.cancel()
        music?.stop()
        effect?.stop()
    }

    private func publish() {
        snapshot = engine.snapshot
        if case .time(let ms) = snapshot.waiting {
            let delay = min(max(ms, 0), 1600)
            Task {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
                engine.resumeTimer()
                publish()
            }
        }
        syncMusic()
        playEffect()
    }
}


