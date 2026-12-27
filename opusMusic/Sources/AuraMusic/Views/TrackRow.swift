import SwiftUI

struct TrackRow: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.coverPagePalette) private var coverPalette
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    let track: Track
    var context: [Track]? = nil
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
            if showArtwork {
                artworkCell
            } else if isPending || isCurrent || hovering {
                compactStatusGlyph
                    .frame(width: 24, height: 24)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title)
                        .font(.aura(14, isCurrent ? .semibold : .medium))
                        .foregroundStyle(
                            coverPalette.map { $0.primaryText }
                                ?? (isCurrent ? Color.auraAccentSoft : Color.auraText)
                        )
                        .lineLimit(1)
                    if track.preview {
                        PreviewBadge()
                    }
                }
                Text(track.artist.isEmpty ? settings.t("未知艺人", "Unknown Artist") : track.artist)
                    .font(.aura(12.5))
                    .foregroundStyle(coverPalette?.secondaryText ?? Color.auraSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showAlbum && !isCompact {
                Text(track.album)
                    .font(.aura(12.5))
                    .foregroundStyle(coverPalette?.secondaryText ?? Color.auraSecondary)
                    .lineLimit(1)
                    .frame(width: 160, alignment: .leading)
            }

            FavoriteStarButton(
                isFavorite: isFavorite,
                style: .row,
                size: 28,
                helpText: isFavorite ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite")
            ) {
                model.toggleFavorite(track)
            }
            .opacity(isFavorite || hovering || isCompact ? 1 : 0)

            Text(Fmt.duration(durationMs))
                .font(.aura(12.5).monospacedDigit())
                .foregroundStyle(coverPalette?.secondaryText ?? Color.auraSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowBackgroundFill)
        )
        .overlay(alignment: .bottom) {
            if let palette = coverPalette {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: 0.5)
                    .padding(.leading, showArtwork ? 64 : 10)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { primaryAction() }
        .onHover { hovering = $0 }
        .contextMenu { contextMenuItems }
    }

    private var rowBackgroundFill: Color {
        if let palette = coverPalette {
            return isCurrent ? palette.highlight : (hovering ? palette.controlFill : Color.clear)
        }
        return isCurrent ? Color.auraAccent.opacity(0.08) : Color.primary.opacity(hovering ? 0.05 : 0)
    }

    private var artworkCell: some View {
        ZStack {
            ArtworkView(track: track, size: 42, cornerRadius: 8)
            if isPending || isCurrent || hovering {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.40))
                    .frame(width: 42, height: 42)
                if isPending {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.white)
                } else if hovering {
                    Image(systemName: isCurrent && isPlayingNow ? "pause.fill" : "play.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color.white)
                } else if isCurrent {
                    EqualizerBars(isAnimating: isPlayingNow, color: .white)
                }
            }
        }
        .frame(width: 42, height: 42)
    }

    @ViewBuilder
    private var compactStatusGlyph: some View {
        let tint = coverPalette?.primaryText ?? Color.auraAccentSoft
        if isPending {
            ProgressView()
                .controlSize(.mini)
                .tint(tint)
        } else if hovering {
            Image(systemName: isCurrent && isPlayingNow ? "pause.fill" : "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(coverPalette?.primaryText ?? Color.auraText)
        } else if isCurrent {
            EqualizerBars(isAnimating: isPlayingNow, color: tint)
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
            Label(settings.t("播放", "Play"), systemImage: "play.fill")
        }
        Button {
            model.playNext(track)
        } label: {
            Label(settings.t("下一首播放", "Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            model.enqueue(track)
        } label: {
            Label(settings.t("添加到播放队列", "Add to Queue"), systemImage: "text.append")
        }
        Divider()
        Menu {
            if model.library.playlists.isEmpty {
                Text(settings.t("还没有歌单", "No Playlists Yet"))
            } else {
                ForEach(model.library.playlists) { playlist in
                    Button(playlist.name) {
                        model.addToPlaylist(track, playlistId: playlist.id)
                    }
                }
            }
        } label: {
            Label(settings.t("添加到歌单", "Add to Playlist"), systemImage: "text.badge.plus")
        }
        Button {
            model.toggleFavorite(track)
        } label: {
            Label(
                isFavorite ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite"),
                systemImage: isFavorite ? "star.slash" : "star"
            )
        }
        if let id = isInPlaylistId {
            Divider()
            Button(role: .destructive) {
                model.removeTrackFromPlaylist(playlistId: id, trackKey: track.key)
            } label: {
                Label(settings.t("从歌单中移除", "Remove from Playlist"), systemImage: "minus.circle")
            }
        }
        if !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            Divider()
            if !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let primaryArtist = track.artist
                    .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
                    .first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? track.artist
                Button {
                    model.navigate(to: .artist(primaryArtist))
                } label: {
                    Label(settings.t("前往艺人", "Go to Artist"), systemImage: "music.mic")
                }
            }
            if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    model.navigate(to: .album(track.album, track.artist))
                } label: {
                    Label(settings.t("前往专辑", "Go to Album"), systemImage: "square.stack")
                }
            }
        }
        Divider()
        Button {
            copyInfo()
        } label: {
            Label(settings.t("复制歌曲信息", "Copy Song Info"), systemImage: "doc.on.doc")
        }
    }

    private func copyInfo() {
        let text = track.artist.isEmpty ? track.title : "\(track.title) - \(track.artist)"
        PlatformPasteboard.copy(text)
        model.showToast(settings.t("已复制歌曲信息", "Copied Song Info"), icon: "doc.on.doc")
    }
}
