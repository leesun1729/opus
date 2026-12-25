import SwiftUI

struct FeaturedHero: View {
    @Environment(AppModel.self) private var model
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    let playlist: Playlist

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(ArtworkPalette.gradient(for: playlist.name))
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.black.opacity(0.12), Color.black.opacity(0.56)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if isCompact {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        PlaylistArtwork(playlist: playlist, size: 112, cornerRadius: 16)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("精选歌单")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(1.4)
                                .foregroundStyle(Color.white.opacity(0.72))
                            Text(playlist.name)
                                .font(.system(size: 24, weight: .heavy))
                                .foregroundStyle(Color.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.72)
                            Text("\(playlist.tracks.count) 首歌曲 · \(Fmt.totalDuration(playlist.totalDurationMs))")
                                .font(.aura(12.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.76))
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 10) {
                        Button {
                            model.playPlaylist(playlist)
                        } label: {
                            Label("播放", systemImage: "play.fill")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: true))
                        Button {
                            model.playPlaylist(playlist, shuffled: true)
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false, onDarkSurface: true))
                    }
                }
                .padding(20)
            } else {
                HStack(spacing: 28) {
                    PlaylistArtwork(playlist: playlist, size: 216, cornerRadius: 20)
                    VStack(alignment: .leading, spacing: 9) {
                        Text("精选歌单")
                            .font(.system(size: 11.5, weight: .bold))
                            .tracking(1.4)
                            .foregroundStyle(Color.white.opacity(0.72))
                        Text(playlist.name)
                            .font(.system(size: 38, weight: .heavy))
                            .foregroundStyle(Color.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.65)
                        Text("\(playlist.tracks.count) 首歌曲 · \(Fmt.totalDuration(playlist.totalDurationMs))")
                            .font(.aura(13.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                        Text(featuredSourceText(playlist))
                            .font(.aura(12.5))
                            .foregroundStyle(Color.white.opacity(0.58))
                        HStack(spacing: 10) {
                            Button {
                                model.playPlaylist(playlist)
                            } label: {
                                Label("播放", systemImage: "play.fill")
                            }
                            .buttonStyle(AccentPillButtonStyle(prominent: true))
                            Button {
                                model.playPlaylist(playlist, shuffled: true)
                            } label: {
                                Label("随机播放", systemImage: "shuffle")
                            }
                            .buttonStyle(AccentPillButtonStyle(prominent: false, onDarkSurface: true))
                        }
                        .padding(.top, 8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(28)
            }
        }
        .frame(minHeight: isCompact ? 196 : 272)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.4), radius: 26, x: 0, y: 14)
    }

    private func featuredSourceText(_ playlist: Playlist) -> String {
        switch playlist.source {
        case "bilibili": return "来自 Bilibili 音乐投稿"
        case "netease", "qq", "kugou", "kuwo", "migu":
            return "来自\(playlist.sourceDisplayName) · LX 音乐源直接解析"
        default:
            return "来自\(playlist.sourceDisplayName)"
        }
    }
}

struct TrackCard: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let context: [Track]

    @AuraState private var hovering = false

    private var isCurrent: Bool { model.isCurrentTrack(track) }
    private var isPlayingNow: Bool { model.isPlaying(track) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: 156, cornerRadius: 14, shadow: true)
                Button {
                    if isCurrent {
                        model.togglePlayPause()
                    } else {
                        model.play(track, in: context)
                    }
                } label: {
                    Image(systemName: isPlayingNow ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 38, height: 38)
                        .background(
                            Circle()
                                .fill(LinearGradient.auraAccentGradient)
                                .shadow(color: Color.auraAccent.opacity(0.45), radius: 10, y: 4)
                        )
                }
                .buttonStyle(.plain)
                .padding(10)
                .opacity(hovering || isCurrent ? 1 : 0)
                .scaleEffect(hovering ? 1 : 0.85)
            }
            .frame(width: 156, height: 156)
            .contentShape(Rectangle())
            .onTapGesture {
                if isCurrent {
                    model.togglePlayPause()
                } else {
                    model.play(track, in: context)
                }
            }
            Text(track.title)
                .font(.aura(13, .semibold))
                .foregroundStyle(isCurrent ? Color.auraAccentSoft : Color.auraText)
                .lineLimit(1)
            Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                .font(.aura(12))
                .foregroundStyle(Color.auraSecondary)
                .lineLimit(1)
        }
        .frame(width: 156, alignment: .leading)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: hovering)
        .contextMenu {
            Button {
                model.playNext(track)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                model.enqueue(track)
            } label: {
                Label("添加到播放队列", systemImage: "text.append")
            }
            Button {
                model.toggleFavorite(track)
            } label: {
                Label(model.isFavorite(track) ? "取消收藏" : "添加到收藏", systemImage: "heart")
            }
        }
    }
}

struct PlaylistCard: View {
    @Environment(AppModel.self) private var model
    let playlist: Playlist

    @AuraState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                PlaylistArtwork(playlist: playlist, size: 176, cornerRadius: 16)
                Button {
                    if model.isPlayingPlaylist(playlist) {
                        model.togglePlayPause()
                    } else {
                        model.playPlaylist(playlist)
                    }
                } label: {
                    Image(systemName: model.isPlayingPlaylist(playlist) ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 40, height: 40)
                        .background(
                            Circle()
                                .fill(LinearGradient.auraAccentGradient)
                                .shadow(color: Color.auraAccent.opacity(0.45), radius: 10, y: 4)
                        )
                }
                .buttonStyle(.plain)
                .padding(10)
                .opacity(hovering ? 1 : 0)
                .scaleEffect(hovering ? 1 : 0.85)
            }
            .frame(width: 176, height: 176)
            .scaleEffect(hovering ? 1.02 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    model.destination = .playlist(playlist.id)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.aura(14, .semibold))
                    .foregroundStyle(Color.auraText)
                    .lineLimit(1)
                Text("\(playlist.tracks.count) 首歌曲 · \(playlist.sourceDisplayName)")
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 176, alignment: .leading)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: hovering)
        .contextMenu {
            Button {
                model.playPlaylist(playlist)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
            Button {
                model.playPlaylist(playlist, shuffled: true)
            } label: {
                Label("随机播放", systemImage: "shuffle")
            }
            Divider()
            Button(role: .destructive) {
                model.deletePlaylist(id: playlist.id)
            } label: {
                Label("删除歌单", systemImage: "trash")
            }
        }
    }
}
