import SwiftUI

struct TrackRow: View {
    @Environment(AppModel.self) private var model
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    let track: Track
    var context: [Track]? = nil
    var number: Int? = nil
    var showAlbum: Bool = true
    var showArtwork: Bool = true
    var isInPlaylistId: String? = nil

    @AuraState private var hovering = false

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    private var isCurrent: Bool { model.isCurrentTrack(track) }
    private var isPlayingNow: Bool { model.isPlaying(track) }
    private var isPending: Bool { model.pendingTrackKey == track.key }
    private var isFavorite: Bool { model.isFavorite(track) }

    private var durationMs: Int {
        if isCurrent, let resolved = model.resolved, resolved.track.key == track.key {
            return resolved.durationMs
        }
        return track.durationMs
    }

    var body: some View {
        HStack(spacing: 12) {
            leadingCell
                .frame(width: 26)
            if showArtwork {
                ArtworkView(track: track, size: 42, cornerRadius: 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title)
                        .font(.aura(14, isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? Color.auraAccentSoft : Color.auraText)
                        .lineLimit(1)
                    if track.preview {
                        PreviewBadge()
                    }
                }
                Text(track.artist.isEmpty ? "未知艺人" : track.artist)
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showAlbum && !isCompact {
                Text(track.album)
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
                    .frame(width: 160, alignment: .leading)
            }

            Button {
                model.toggleFavorite(track)
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isFavorite ? Color.auraAccentSoft : Color.auraSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isFavorite || hovering || isCompact ? 1 : 0)
            .help(isFavorite ? "取消收藏" : "添加到收藏")

            Text(Fmt.duration(durationMs))
                .font(.aura(12.5).monospacedDigit())
                .foregroundStyle(Color.auraSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? Color.auraAccent.opacity(0.08) : Color.primary.opacity(hovering ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture { primaryAction() }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .contextMenu { contextMenuItems }
    }

    @ViewBuilder
    private var leadingCell: some View {
        if isPending {
            ProgressView()
                .controlSize(.mini)
                .tint(.auraAccentSoft)
        } else if hovering {
            Image(systemName: isCurrent && isPlayingNow ? "pause.fill" : "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.auraText)
        } else if isCurrent {
            EqualizerBars(isAnimating: isPlayingNow)
        } else if let number {
            Text("\(number)")
                .font(.aura(12, .medium).monospacedDigit())
                .foregroundStyle(Color.auraTertiary)
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.auraTertiary)
        }
    }

    private func primaryAction() {
        if isCurrent {
            model.togglePlayPause()
        } else {
            model.play(track, in: context ?? [track])
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button {
            model.play(track, in: context ?? [track])
        } label: {
            Label("播放", systemImage: "play.fill")
        }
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
        Divider()
        Menu {
            if model.library.playlists.isEmpty {
                Text("还没有歌单")
            } else {
                ForEach(model.library.playlists) { playlist in
                    Button(playlist.name) {
                        model.addToPlaylist(track, playlistId: playlist.id)
                    }
                }
            }
        } label: {
            Label("添加到歌单", systemImage: "text.badge.plus")
        }
        Button {
            model.toggleFavorite(track)
        } label: {
            Label(isFavorite ? "取消收藏" : "添加到收藏", systemImage: isFavorite ? "heart.slash" : "heart")
        }
        if let id = isInPlaylistId {
            Divider()
            Button(role: .destructive) {
                model.removeTrackFromPlaylist(playlistId: id, trackKey: track.key)
            } label: {
                Label("从歌单中移除", systemImage: "minus.circle")
            }
        }
        Divider()
        Button {
            copyInfo()
        } label: {
            Label("复制歌曲信息", systemImage: "doc.on.doc")
        }
    }

    private func copyInfo() {
        let text = track.artist.isEmpty ? track.title : "\(track.title) - \(track.artist)"
        PlatformPasteboard.copy(text)
        model.showToast("已复制歌曲信息", icon: "doc.on.doc")
    }
}
