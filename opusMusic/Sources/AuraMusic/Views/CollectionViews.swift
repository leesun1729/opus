import SwiftUI

struct PlaylistView: View {
    @Environment(AppModel.self) private var model
    let playlistId: String

    var body: some View {
        if let playlist = model.playlist(withId: playlistId) {
            CollectionDetailView(
                eyebrow: eyebrow(for: playlist),
                title: playlist.name,
                meta: "\(playlist.tracks.count) 首歌曲 · \(Fmt.totalDuration(playlist.totalDurationMs))",
                note: playlist.note,
                tracks: playlist.tracks,
                playlistId: playlist.id,
                importMissed: model.importMissed[playlist.id] ?? [],
                isEditable: true,
                onPlay: { model.playPlaylist(playlist) },
                onShuffle: { model.playPlaylist(playlist, shuffled: true) },
                onRename: { name in model.renamePlaylist(id: playlist.id, to: name) },
                onDelete: { model.deletePlaylist(id: playlist.id) }
            ) {
                PlaylistArtwork(playlist: playlist, size: 172, cornerRadius: 18)
            }
        } else {
            EmptyStateView(
                icon: "music.note.list",
                title: "找不到这个歌单",
                message: "它可能已经被删除了。",
                actionTitle: "返回首页",
                action: { model.destination = .home }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func eyebrow(for playlist: Playlist) -> String {
        switch playlist.source {
        case "bilibili": return "Bilibili 歌单"
        case "netease": return "网易云音乐歌单"
        case "qq": return "QQ音乐歌单"
        case "kugou": return "酷狗音乐歌单"
        case "kuwo": return "酷我音乐歌单"
        case "migu": return "咪咕音乐歌单"
        case "json": return "导入歌单"
        default: return "我的歌单"
        }
    }
}

struct FavoritesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tracks = model.favorites
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }
        CollectionDetailView(
            eyebrow: "我的音乐",
            title: "我的收藏",
            meta: "\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))",
            tracks: tracks,
            emptyTitle: "还没有收藏歌曲",
            emptyMessage: "点击歌曲右侧的爱心，或在右键菜单里选择「添加到收藏」。",
            onPlay: { model.playContext(tracks, startingAt: 0) },
            onShuffle: { model.shufflePlay(tracks) }
        ) {
            HeartArtworkTile(size: 172)
        }
    }
}

struct RecentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tracks = model.recent
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }
        CollectionDetailView(
            eyebrow: "我的音乐",
            title: "最近播放",
            meta: "\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))",
            tracks: tracks,
            emptyTitle: "还没有播放记录",
            emptyMessage: "播放过的歌曲会在这里出现，最多保留 40 首。",
            onPlay: { model.playContext(tracks, startingAt: 0) },
            onShuffle: { model.shufflePlay(tracks) }
        ) {
            ClockArtworkTile(size: 172)
        }
    }
}

struct HeartArtworkTile: View {
    var size: CGFloat = 172

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.99, green: 0.25, blue: 0.45),
                            Color(red: 0.55, green: 0.16, blue: 0.72),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "heart.fill")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.92))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 10)
    }
}

struct ClockArtworkTile: View {
    var size: CGFloat = 172

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.20, green: 0.46, blue: 0.96),
                            Color(red: 0.14, green: 0.18, blue: 0.60),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "clock.fill")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.92))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 10)
    }
}