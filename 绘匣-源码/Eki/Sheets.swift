import SwiftUI
import EkiCore
import PhotosUI

struct GameDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let game: GameRecord
    @State private var title: String
    @State private var photo: PhotosPickerItem?

    init(game: GameRecord) {
        self.game = game
        _title = State(initialValue: game.title)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 18) {
                        CoverArtwork(url: model.coverImageURL(game), title: game.title)
                            .frame(width: 150, height: 225)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("标题", text: $title)
                                .font(Typeface.display(28))
                                .textFieldStyle(.plain)
                                .onSubmit { model.rename(game, to: title) }
                            Text(game.engine.longName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(game.engine.tint)
                            Text(game.playTimeText)
                                .foregroundStyle(Ink.muted)
                            if let last = game.lastPlayedAt {
                                Text("上次 \(last.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(Ink.muted)
                            }
                            Text("打开 \(game.sessionCount) 次")
                                .font(.caption)
                                .foregroundStyle(Ink.muted)
                        }
                    }
                    Text(game.launchNote)
                        .font(.body)
                        .foregroundStyle(Ink.paper.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                    if let script = game.scriptName {
                        labeled("脚本", script)
                    }
                    if !game.archiveNames.isEmpty {
                        labeled("封包", game.archiveNames.joined(separator: "、"))
                    }
                    if !game.markers.isEmpty {
                        labeled("标记", game.markers.joined(separator: "、"))
                    }
                    HStack {
                        Button(game.canLaunch ? "开始" : "查看说明") {
                            let current = game
                            dismiss()
                            Task {
                                try? await Task.sleep(nanoseconds: 350_000_000)
                                model.play(current)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("搜索封面") {
                            let current = game
                            dismiss()
                            Task {
                                try? await Task.sleep(nanoseconds: 350_000_000)
                                await model.searchCover(for: current, automatic: false)
                            }
                        }
                        .buttonStyle(.bordered)
                        PhotosPicker(selection: $photo, matching: .images) {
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
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存标题") { model.rename(game, to: title) }
                }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    try? model.applyCover(data: data, to: game.id)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func labeled(_ name: String, _ value: String) -> some View {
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

struct CoverSearchSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let game: GameRecord

    var body: some View {
        NavigationStack {
            Group {
                if model.searchingCover && model.coverResults.isEmpty {
                    ProgressView("正在搜索 VNDB")
                } else if model.coverResults.isEmpty {
                    ContentUnavailableView("没有封面候选", systemImage: "photo", description: Text("可以在详情里改标题后再搜。"))
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                            ForEach(model.coverResults, id: \.id) { item in
                                Button {
                                    Task {
                                        if let url = item.imageURL ?? item.thumbnailURL {
                                            try? await model.applyCover(from: url, vndbID: item.id, to: game.id)
                                            dismiss()
                                        }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        AsyncImage(url: item.thumbnailURL ?? item.imageURL) { phase in
                                            switch phase {
                                            case .success(let image):
                                                image.resizable().scaledToFill()
                                            default:
                                                Ink.card
                                            }
                                        }
                                        .frame(height: 190)
                                        .clipped()
                                        Text(item.title)
                                            .font(.caption)
                                            .foregroundStyle(Ink.paper)
                                            .lineLimit(2)
                                        if let alt = item.altTitles.first {
                                            Text(alt)
                                                .font(.caption2)
                                                .foregroundStyle(Ink.muted)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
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
                        model.coverTarget = nil
                        dismiss()
                    }
                }
            }
        }
        .task {
            if model.coverResults.isEmpty {
                await model.searchCover(for: game, automatic: false)
            }
        }
    }
}
