import SwiftUI

struct CollectionDetailView<HeaderArt: View>: View {
    @Environment(AppModel.self) private var model

    let eyebrow: String
    let title: String
    let meta: String
    let note: String?
    let tracks: [Track]
    let playlistId: String?
    let isEditable: Bool
    let emptyTitle: String
    let emptyMessage: String
    let onPlay: () -> Void
    let onShuffle: () -> Void
    let onRename: ((String) -> Void)?
    let onDelete: (() -> Void)?
    let headerArt: () -> HeaderArt

    @AuraState private var isRenamePresented = false
    @AuraState private var renameText = ""
    @AuraState private var isDeletePresented = false

    init(
        eyebrow: String,
        title: String,
        meta: String,
        note: String? = nil,
        tracks: [Track],
        playlistId: String? = nil,
        isEditable: Bool = false,
        emptyTitle: String = "这里还没有歌曲",
        emptyMessage: String = "在搜索结果中右键歌曲，选择「添加到歌单」即可添加。",
        onPlay: @escaping () -> Void,
        onShuffle: @escaping () -> Void,
        onRename: ((String) -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        @ViewBuilder headerArt: @escaping () -> HeaderArt
    ) {
        self.eyebrow = eyebrow
        self.title = title
        self.meta = meta
        self.note = note
        self.tracks = tracks
        self.playlistId = playlistId
        self.isEditable = isEditable
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.onPlay = onPlay
        self.onShuffle = onShuffle
        self.onRename = onRename
        self.onDelete = onDelete
        self.headerArt = headerArt
    }

    private var totalDurationMs: Int {
        tracks.reduce(0) { $0 + max(0, $1.durationMs) }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                heroHeader
                actionBar
                if tracks.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: emptyTitle, message: emptyMessage)
                } else {
                    trackList
                    Text("\(tracks.count) 首歌曲 · \(Fmt.totalDuration(totalDurationMs))")
                        .font(.aura(12))
                        .foregroundStyle(Color.auraTertiary)
                        .padding(.top, 10)
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 28)
            .padding(.bottom, 130)
        }
        .alert("重命名歌单", isPresented: $isRenamePresented) {
            TextField("歌单名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { onRename?(trimmed) }
            }
        } message: {
            Text("输入新的歌单名称")
        }
        .alert("删除歌单", isPresented: $isDeletePresented) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { onDelete?() }
        } message: {
            Text("确定要删除「\(title)」吗？此操作无法撤销。")
        }
    }

    private var heroHeader: some View {
        HStack(alignment: .bottom, spacing: 26) {
            headerArt()
            VStack(alignment: .leading, spacing: 8) {
                Text(eyebrow.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(Color.auraSecondary)
                Text(title)
                    .font(.system(size: 34, weight: .heavy))
                    .foregroundStyle(Color.auraText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                if let note, !note.isEmpty {
                    Text(note)
                        .font(.aura(13))
                        .foregroundStyle(Color.auraSecondary)
                        .lineSpacing(2)
                }
                Text(meta)
                    .font(.aura(13, .medium))
                    .foregroundStyle(Color.auraSecondary)
            }
            .padding(.bottom, 6)
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                Label("播放", systemImage: "play.fill")
            }
            .buttonStyle(AccentPillButtonStyle(prominent: true))
            .disabled(tracks.isEmpty)
            .opacity(tracks.isEmpty ? 0.45 : 1)

            Button(action: onShuffle) {
                Label("随机播放", systemImage: "shuffle")
            }
            .buttonStyle(AccentPillButtonStyle(prominent: false))
            .disabled(tracks.isEmpty)
            .opacity(tracks.isEmpty ? 0.45 : 1)

            Spacer(minLength: 0)

            if isEditable, onRename != nil {
                Button {
                    renameText = title
                    isRenamePresented = true
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(HoverCircleButtonStyle(size: 34))
                .help("重命歌单")
            }
            if isEditable, onDelete != nil {
                Button {
                    isDeletePresented = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(HoverCircleButtonStyle(size: 34))
                .help("删除歌单")
            }
        }
    }

    private var trackList: some View {
        // Only materialize rows near the viewport. Imported playlists can hold
        // thousands of tracks; an eager VStack builds every row (and artwork
        // view) before the first frame can be shown.
        LazyVStack(alignment: .leading, spacing: 2) {
            if isEditable, let playlistId {
                ForEach(Array(tracks.enumerated()), id: \.element.key) { index, track in
                    PlaylistTrackRow(
                        track: track,
                        context: tracks,
                        number: index + 1,
                        playlistId: playlistId
                    )
                }
            } else {
                ForEach(Array(tracks.enumerated()), id: \.element.key) { index, track in
                    TrackRow(
                        track: track,
                        context: tracks,
                        number: index + 1,
                        showAlbum: true
                    )
                }
            }
        }
    }
}

/// Keeps drag-target state local to the row so hovering over one track only
/// invalidates that row, not the whole (potentially huge) playlist body.
private struct PlaylistTrackRow: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let context: [Track]
    let number: Int
    let playlistId: String
    @AuraState private var isDropTarget = false

    var body: some View {
        TrackRow(
            track: track,
            context: context,
            number: number,
            showAlbum: true,
            isInPlaylistId: playlistId
        )
        .draggable(track.key)
        .dropDestination(for: String.self) { items, _ in
            guard let fromKey = items.first, fromKey != track.key else { return false }
            withAnimation(.easeInOut(duration: 0.2)) {
                model.moveTrackInPlaylist(playlistId: playlistId, fromKey: fromKey, toKey: track.key)
            }
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isDropTarget ? Color.auraAccent.opacity(0.85) : Color.clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }
}
