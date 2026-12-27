import SwiftUI

struct PlaylistView: View {
    @Environment(AppModel.self) private var model
    let playlistId: String

    var body: some View {
        if let playlist = model.playlist(withId: playlistId) {
            let backdropURL = !playlist.normalizedCoverUrl.isEmpty
                ? playlist.normalizedCoverUrl
                : playlist.tracks.first?.normalizedCoverUrl
            let needsCollage = playlist.normalizedCoverUrl.isEmpty && playlist.tracks.count >= 2
            let collageArt: (() -> AnyView)? = needsCollage ? {
                let sample = Array(playlist.tracks.prefix(4))
                return AnyView(
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            collageCell(sample, index: 0, seed: playlist.name)
                            collageCell(sample, index: 1, seed: playlist.name)
                        }
                        HStack(spacing: 0) {
                            collageCell(sample, index: 2, seed: playlist.name)
                            collageCell(sample, index: 3, seed: playlist.name)
                        }
                    }
                )
            } : nil
            CollectionDetailView(
                eyebrow: eyebrow(for: playlist),
                title: playlist.name,
                meta: "\(playlist.tracks.count) 首歌曲 · \(Fmt.totalDuration(playlist.totalDurationMs))",
                note: playlist.note,
                tracks: playlist.tracks,
                playlistId: playlist.id,
                importMissed: model.importMissed[playlist.id] ?? [],
                isEditable: true,
                backdropCoverURL: backdropURL,
                backdropTrack: playlist.tracks.first,
                fullBleedArt: collageArt,
                onPlay: { model.playPlaylist(playlist) },
                onShuffle: { model.playPlaylist(playlist, shuffled: true) },
                onRename: { name in model.renamePlaylist(id: playlist.id, to: name) },
                onDelete: { model.deletePlaylist(id: playlist.id) }
            ) {
                PlaylistArtwork(playlist: playlist, size: 212, cornerRadius: 16)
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

    @ViewBuilder
    private func collageCell(_ tracks: [Track], index: Int, seed: String) -> some View {
        if index < tracks.count, !tracks[index].normalizedCoverUrl.isEmpty {
            FillRemoteArtworkView(url: tracks[index].normalizedCoverUrl, seed: tracks[index].title, maxPixel: 640)
        } else {
            ArtworkPalette.gradient(for: seed + "\(index)")
        }
    }

    private func eyebrow(for playlist: Playlist) -> String {
        switch playlist.source {
        case "json", "m3u", "m3u8": return "导入歌单"
        default: return "我的歌单"
        }
    }
}

struct FavoritesView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let tracks = model.favorites
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }
        CollectionDetailView(
            eyebrow: settings.t("资料库", "LIBRARY"),
            title: settings.t("喜爱歌曲", "Favorites"),
            meta: settings.t("\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))", "\(tracks.count) songs · \(Fmt.totalDuration(total))"),
            tracks: tracks,
            emptyTitle: settings.t("还没有喜爱歌曲", "No Favorites Yet"),
            emptyMessage: settings.t("点击歌曲右侧的星标，或在右键菜单里选择「喜爱歌曲」。", "Tap the star on any song to save it to Favorites."),
            presetBackdrop: .favorites,
            backdropPreset: .favorites,
            fullBleedArt: {
                AnyView(
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.99, green: 0.28, blue: 0.48),
                                Color(red: 0.72, green: 0.14, blue: 0.44),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "star.fill")
                            .font(.system(size: 132, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.26))
                            .shadow(color: .black.opacity(0.18), radius: 22, y: 8)
                            .offset(y: -26)
                    }
                )
            },
            onPlay: { model.playContext(tracks, startingAt: 0) },
            onShuffle: { model.shufflePlay(tracks) }
        ) {
            FavoriteArtworkTile(size: 196)
        }
    }
}

struct RecentView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let tracks = model.recent
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }
        CollectionDetailView(
            eyebrow: settings.t("资料库", "LIBRARY"),
            title: settings.t("最近播放", "Recently Played"),
            meta: settings.t("\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))", "\(tracks.count) songs · \(Fmt.totalDuration(total))"),
            tracks: tracks,
            emptyTitle: settings.t("还没有播放记录", "No Play History"),
            emptyMessage: settings.t("播放过的歌曲会在这里出现，最多保留 40 首。", "Songs you play will appear here (up to 40 tracks)."),
            presetBackdrop: .recent,
            backdropPreset: .recent,
            fullBleedArt: {
                AnyView(
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.20, green: 0.48, blue: 0.98),
                                Color(red: 0.12, green: 0.24, blue: 0.68),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "clock.fill")
                            .font(.system(size: 132, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.26))
                            .shadow(color: .black.opacity(0.18), radius: 22, y: 8)
                            .offset(y: -26)
                    }
                )
            },
            onPlay: { model.playContext(tracks, startingAt: 0) },
            onShuffle: { model.shufflePlay(tracks) }
        ) {
            ClockArtworkTile(size: 196)
        }
    }
}

struct FavoriteArtworkTile: View {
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
            Image(systemName: "star.fill")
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