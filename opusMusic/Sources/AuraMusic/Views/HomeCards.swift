import SwiftUI

// MARK: - Apple Music Editorial Portrait Hero Cards

/// Shared portrait editorial card shell modeled on Apple Music's "Top Picks" shelf.
struct EditorialHeroCard<Background: View>: View {
    let eyebrow: String?
    let title: String
    let subtitle: String?
    var centerHeadline: String? = nil
    var width: CGFloat = 224
    var height: CGFloat = 296
    let action: () -> Void
    @ViewBuilder let background: () -> Background

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                background()
                    .frame(width: width, height: height)
                    .clipped()

                // Top-right crisp Opus wordmark badge
                VStack {
                    HStack {
                        Spacer(minLength: 0)
                        Text("Opus")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
                    }
                    Spacer()
                }
                .padding(.top, 14)
                .padding(.horizontal, 16)

                if let centerHeadline, !centerHeadline.isEmpty {
                    Text(centerHeadline)
                        .font(.system(size: 30, weight: .heavy))
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.20), radius: 10, y: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .padding(.bottom, 26)
                }

                // Bottom frosted gradient scrim & editorial metadata
                VStack(alignment: .leading, spacing: 3) {
                    if let eyebrow, !eyebrow.isEmpty {
                        Text(eyebrow)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    if !title.isEmpty {
                        Text(title)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.white)
                            .lineLimit(2)
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 15)
                .padding(.top, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.0), location: 0.0),
                            .init(color: Color.black.opacity(0.32), location: 0.45),
                            .init(color: Color.black.opacity(0.62), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
            )
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.auraSurface)
                    .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Coral-pink fluid ribbon surface for the Daily Recommendations hero card.
struct DailyMixHeroBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 1.0, green: 0.38, blue: 0.54),
                    Color(red: 0.99, green: 0.56, blue: 0.72),
                    Color(red: 0.98, green: 0.27, blue: 0.44),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.white.opacity(0.24))
                .frame(width: 240, height: 240)
                .blur(radius: 28)
                .offset(x: 68, y: -56)
            Ellipse()
                .fill(Color(red: 1.0, green: 0.78, blue: 0.86).opacity(0.45))
                .frame(width: 280, height: 140)
                .rotationEffect(.degrees(-28))
                .blur(radius: 18)
                .offset(x: -36, y: 20)
            Ellipse()
                .fill(Color(red: 0.96, green: 0.16, blue: 0.34).opacity(0.38))
                .frame(width: 260, height: 110)
                .rotationEffect(.degrees(-22))
                .blur(radius: 16)
                .offset(x: 34, y: 74)
        }
        .drawingGroup()
    }
}

/// Deep blue-emerald fluid ribbon surface for the Discovery / Roaming hero card.
struct RoamingHeroBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.24, green: 0.12, blue: 0.58),
                    Color(red: 0.12, green: 0.34, blue: 0.78),
                    Color(red: 0.08, green: 0.62, blue: 0.52),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Ellipse()
                .fill(Color(red: 0.36, green: 0.24, blue: 0.96).opacity(0.58))
                .frame(width: 310, height: 130)
                .rotationEffect(.degrees(-14))
                .blur(radius: 12)
                .offset(x: -12, y: -44)
            Ellipse()
                .fill(Color(red: 0.14, green: 0.80, blue: 0.58).opacity(0.52))
                .frame(width: 300, height: 120)
                .rotationEffect(.degrees(-12))
                .blur(radius: 14)
                .offset(x: 18, y: 42)
        }
        .drawingGroup()
    }
}

/// Apple Music coral-red concentric rings surface for the Personal Radar hero card.
struct RadarHeroBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.99, green: 0.32, blue: 0.18),
                    Color(red: 0.95, green: 0.16, blue: 0.28),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            ForEach(0..<4, id: \.self) { idx in
                Circle()
                    .strokeBorder(Color.white.opacity(0.32 - Double(idx) * 0.05), lineWidth: 18)
                    .frame(width: CGFloat(78 + idx * 66), height: CGFloat(78 + idx * 66))
                    .offset(x: 24, y: -48)
            }
        }
        .drawingGroup()
    }
}

/// Editorial artist-spotlight hero card displaying overlapping circular artist artworks.
struct ArtistSpotlightHeroBackground: View {
    let tracks: [Track]

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.44, green: 0.08, blue: 0.24),
                    Color(red: 0.68, green: 0.18, blue: 0.36),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            ZStack {
                if tracks.count > 1 {
                    ArtworkView(track: tracks[1], size: 84, cornerRadius: 42, shadow: true)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5))
                        .offset(x: 56, y: -14)
                }
                if tracks.count > 2 {
                    ArtworkView(track: tracks[2], size: 76, cornerRadius: 38, shadow: true)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5))
                        .offset(x: 2, y: 38)
                }
                if let first = tracks.first {
                    ArtworkView(track: first, size: 112, cornerRadius: 56, shadow: true)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 2))
                        .offset(x: -36, y: -38)
                }
            }
            .offset(y: -14)
        }
    }
}

// MARK: - Apple Music 3-Row Compact Track Shelf Item

struct CompactShelfTrackRow: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let track: Track
    let context: [Track]

    @AuraState private var hovering = false

    private var isCurrent: Bool { model.isCurrentTrack(track) }
    private var isPlayingNow: Bool { model.isPlaying(track) }
    private var isFavorite: Bool { model.isFavorite(track) }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ArtworkView(track: track, size: 50, cornerRadius: 8, shadow: false)
                if isCurrent || hovering {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.38))
                        .frame(width: 50, height: 50)
                    if isCurrent && isPlayingNow {
                        EqualizerBars(isAnimating: true, color: .white)
                    } else {
                        Image(systemName: isPlayingNow ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
            }
            .frame(width: 50, height: 50)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(track.title)
                    .font(.aura(14.5, .medium))
                    .foregroundStyle(isCurrent ? Color.auraAccentSoft : Color.auraText)
                    .lineLimit(1)
                Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            FavoriteStarButton(
                isFavorite: isFavorite,
                style: .row,
                size: 26,
                helpText: isFavorite ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite")
            ) {
                model.toggleFavorite(track)
            }
            .opacity(isFavorite || hovering ? 1 : 0)

            Menu {
                Button {
                    model.play(track, in: context)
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
                if !track.artist.isEmpty {
                    let primaryArtist = track.artist.components(separatedBy: CharacterSet(charactersIn: "/、,&")).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? track.artist
                    Button {
                        model.navigate(to: .artist(primaryArtist))
                    } label: {
                        Label(settings.t("前往艺人：\(primaryArtist)", "Go to \(primaryArtist)"), systemImage: "music.mic")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.auraSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .platformPlainMenuStyle()
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? Color.auraHover : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if isCurrent {
                model.togglePlayPause()
            } else {
                model.play(track, in: context)
            }
        }
        .onHover { hovering = $0 }
    }
}

// MARK: - Editorial Square Cards (Tracks, Local Playlists, Remote Playlists)

struct RemotePlaylistCard: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let summary: RemotePlaylistSummary
    var cardSize: CGFloat = 166

    var body: some View {
        let isSyncedCloud = model.isSyncedCloudPlaylist(summary)
        let canReorder = isSyncedCloud && model.orderedSyncedCloudPlaylists.count > 1

        Button {
            model.navigate(to: .remotePlaylist(summary))
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                RemoteCoverView(
                    url: summary.normalizedCoverUrl,
                    seed: summary.name,
                    size: cardSize,
                    cornerRadius: 12,
                    shadow: true
                )
                .frame(width: cardSize, height: cardSize)

                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.name)
                        .font(.aura(13.5, .semibold))
                        .foregroundStyle(Color.auraText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(summary.creator.isEmpty ? "精选歌单" : summary.creator)
                        .font(.aura(12))
                        .foregroundStyle(Color.auraSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: cardSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SyncedPlaylistCardDragModifier(enabled: canReorder, routeKey: summary.routeKey))
        .contextMenu {
            Button {
                model.navigate(to: .remotePlaylist(summary))
            } label: {
                Label(settings.t("打开歌单", "Open Playlist"), systemImage: "music.note.list")
            }
            if canReorder {
                Divider()
                if model.canMoveSyncedCloudPlaylist(summary, offset: -1) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            model.pinSyncedCloudPlaylistToTop(summary)
                        }
                    } label: {
                        Label(settings.t("置顶", "Move to Top"), systemImage: "arrow.up.to.line")
                    }
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            model.moveSyncedCloudPlaylist(summary, offset: -1)
                        }
                    } label: {
                        Label(settings.t("前移", "Move Earlier"), systemImage: "arrow.left")
                    }
                }
                if model.canMoveSyncedCloudPlaylist(summary, offset: 1) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            model.moveSyncedCloudPlaylist(summary, offset: 1)
                        }
                    } label: {
                        Label(settings.t("后移", "Move Later"), systemImage: "arrow.right")
                    }
                }
                if model.hasCustomSyncedCloudPlaylistOrder {
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            model.resetSyncedCloudPlaylistOrder()
                        }
                    } label: {
                        Label(settings.t("恢复默认排序", "Reset Order"), systemImage: "arrow.uturn.backward")
                    }
                }
            }
            if summary.isUserOwned || isSyncedCloud {
                Divider()
                Button(role: .destructive) {
                    model.removeRemotePlaylist(summary)
                } label: {
                    Label(settings.t("移除歌单", "Remove Playlist"), systemImage: "trash")
                }
            }
        }
    }
}

private struct SyncedPlaylistCardDragModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    let routeKey: String
    @AuraState private var isDropTargeted = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.auraAccentSoft, lineWidth: isDropTargeted ? 2 : 0)
                        .padding(-4)
                        .allowsHitTesting(false)
                )
                .draggable(routeKey)
                .dropDestination(for: String.self) { items, _ in
                    guard let draggedKey = items.first, draggedKey != routeKey else { return false }
                    return withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        model.moveSyncedCloudPlaylist(fromKey: draggedKey, toKey: routeKey)
                    }
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }
        } else {
            content
        }
    }
}

struct TrackCard: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let context: [Track]
    var cardSize: CGFloat = 156

    @AuraState private var hovering = false

    private var isCurrent: Bool { model.isCurrentTrack(track) }
    private var isPlayingNow: Bool { model.isPlaying(track) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: cardSize, cornerRadius: 12, shadow: true)
                Button {
                    if isCurrent {
                        model.togglePlayPause()
                    } else {
                        model.play(track, in: context)
                    }
                } label: {
                    Image(systemName: isPlayingNow ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 36, height: 36)
                        .background(
                            Circle()
                                .fill(Color.auraAccent)
                                .shadow(color: Color.auraAccent.opacity(0.40), radius: 8, y: 3)
                        )
                }
                .buttonStyle(.plain)
                .padding(9)
                .opacity(hovering || isCurrent ? 1 : 0)
                .scaleEffect(hovering ? 1 : 0.86)
            }
            .frame(width: cardSize, height: cardSize)
            .contentShape(Rectangle())
            .onTapGesture {
                if isCurrent {
                    model.togglePlayPause()
                } else {
                    model.play(track, in: context)
                }
            }
            Text(track.title)
                .font(.aura(13.5, .medium))
                .foregroundStyle(isCurrent ? Color.auraAccentSoft : Color.auraText)
                .lineLimit(1)
            Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                .font(.aura(12))
                .foregroundStyle(Color.auraSecondary)
                .lineLimit(1)
        }
        .frame(width: cardSize, alignment: .leading)
        .onHover { hovering = $0 }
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
                let fav = model.isFavorite(track)
                Label(fav ? "取消喜爱" : "喜爱歌曲", systemImage: fav ? "star.slash" : "star")
            }
        }
    }
}

struct PlaylistCard: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let playlist: Playlist
    var cardSize: CGFloat = 166

    @AuraState private var hovering = false

    private var settingsPlayLabel: String {
        model.isPlayingPlaylist(playlist) ? settings.t("暂停", "Pause") : settings.t("播放", "Play")
    }

    private var showPlayOverlay: Bool {
#if os(iOS)
        return true
#else
        return hovering
#endif
    }

    var body: some View {
        Button {
            model.navigate(to: .playlist(playlist.id))
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                PlaylistArtwork(playlist: playlist, size: cardSize, cornerRadius: 12)
                    .frame(width: cardSize, height: cardSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(.aura(13.5, .semibold))
                        .foregroundStyle(Color.auraText)
                        .lineLimit(1)
                    Text("\(playlist.tracks.count) 首歌曲")
                        .font(.aura(12))
                        .foregroundStyle(Color.auraSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: cardSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            Button {
                if model.isPlayingPlaylist(playlist) {
                    model.togglePlayPause()
                } else {
                    model.playPlaylist(playlist)
                }
            } label: {
                Image(systemName: model.isPlayingPlaylist(playlist) ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(Color.auraAccent)
                            .shadow(color: Color.auraAccent.opacity(0.40), radius: 8, y: 3)
                    )
                    .padding(9)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: 54, height: 54)
            .offset(x: CGFloat(cardSize) - 54, y: CGFloat(cardSize) - 54)
            .opacity(showPlayOverlay ? 1 : 0)
            .allowsHitTesting(showPlayOverlay)
            .accessibilityLabel(settingsPlayLabel)
        }
        .onHover { hovering = $0 }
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
