import SwiftUI

/// Floating Apple Music 26 centered Liquid Glass playback capsule used on
/// macOS and regular-width iPad layouts, visually unified with `NowPlayingView`.
struct PlayerBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let artworkNamespace: Namespace.ID

    var body: some View {
        if let track = model.currentTrack {
            barContent(track)
        }
    }

    private func barContent(_ track: Track) -> some View {
        let duration = displayDuration(track)
        let repeatActive = !model.queue.shuffle && model.queue.repeatMode != "off"
        let resolvedForTrack = (model.resolved?.track.key == track.key) ? model.resolved : nil

        return HStack(spacing: 14) {
            // Left transport controls — mutually exclusive Shuffle & Repeat, matching NowPlayingView
            HStack(spacing: 4) {
                UnifiedBarToggleButton(
                    symbol: "shuffle",
                    active: model.queue.shuffle,
                    help: model.queue.shuffle ? settings.t("关闭随机播放", "Shuffle Off") : settings.t("随机播放", "Shuffle")
                ) {
                    model.toggleShuffle()
                }
                IconButton(symbol: "backward.fill", size: 28, help: settings.t("上一首", "Previous")) {
                    model.previous()
                }
                Button {
                    model.togglePlayPause()
                } label: {
                    ZStack {
                        if model.pendingTrackKey == track.key {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Color.auraText)
                        } else {
                            Image(systemName: model.isPlaying(track) ? "pause.fill" : "play.fill")
                                .font(.system(size: 16.5, weight: .bold))
                                .foregroundStyle(Color.auraText)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(model.engine.isPlaying ? settings.t("暂停", "Pause") : settings.t("播放", "Play"))

                IconButton(symbol: "forward.fill", size: 28, help: settings.t("下一首", "Next")) {
                    model.next()
                }
                UnifiedBarToggleButton(
                    symbol: model.queue.repeatMode == "one" ? "repeat.1" : "repeat",
                    active: repeatActive,
                    help: settings.t("切换循环模式", "Repeat Mode")
                ) {
                    model.cycleRepeat()
                }
            }

            // Center track info + quality tier badge + sleek inline progress bar
            VStack(spacing: 3) {
                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        model.isNowPlayingPresented = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        ArtworkView(track: track, size: 36, cornerRadius: 7, shadow: false)
                            .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(track.title)
                                    .font(.aura(13, .semibold))
                                    .foregroundStyle(Color.auraText)
                                    .lineLimit(1)
                                if let resolvedForTrack {
                                    Text(resolvedForTrack.qualityTierLabel(isEnglish: settings.isEnglish))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(Color.auraText.opacity(0.76))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(Color.primary.opacity(0.08))
                                        )
                                } else if track.preview {
                                    PreviewBadge()
                                }
                            }
                            Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                                .font(.aura(11.5))
                                .foregroundStyle(Color.auraSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(settings.t("打开正在播放", "Open Now Playing"))

                PlayerBarProgressRow(track: track, duration: duration)
            }
            .frame(minWidth: 220, maxWidth: 370)

            // Right utility controls — unified with NowPlayingView's bottom-right & top-right capsules
            HStack(spacing: 5) {
                FavoriteStarButton(
                    isFavorite: model.isFavorite(track),
                    style: .glassPill,
                    size: 28,
                    helpText: model.isFavorite(track) ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite")
                ) {
                    model.toggleFavorite(track)
                }

                UnifiedBarToggleButton(
                    symbol: "quote.bubble",
                    active: model.showsLyrics && model.isNowPlayingPresented,
                    help: settings.t("查看动态歌词", "Lyrics")
                ) {
                    model.isQueuePresented = false
                    model.showsLyrics = true
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        model.isNowPlayingPresented = true
                    }
                }

                UnifiedBarToggleButton(
                    symbol: "list.bullet",
                    active: model.isQueuePresented,
                    help: settings.t("待播清单", "Playing Next")
                ) {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        model.isQueuePresented.toggle()
                    }
                }

#if os(macOS)
                Button {
                    model.engine.isMuted.toggle()
                } label: {
                    let vol = model.engine.isMuted ? 0 : model.engine.volume
                    Image(systemName: vol <= 0.001 ? "speaker.slash.fill" : (vol < 0.34 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.auraSecondary)
                        .frame(width: 22, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(model.engine.isMuted ? settings.t("取消静音", "Unmute") : settings.t("静音", "Mute"))

                CompactCapsuleVolumeSlider()
                    .frame(width: 78)
#endif
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(height: 68)
        .auraGlassCapsule()
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.auraStroke, lineWidth: 0.65)
                .allowsHitTesting(false)
        )
        .frame(maxWidth: 860)
    }

    private func displayDuration(_ track: Track) -> Double {
        if model.engine.itemKey == track.key && model.engine.duration > 0 {
            return model.engine.duration
        }
        if let resolved = model.resolved, resolved.track.key == track.key {
            return Double(resolved.durationMs) / 1000.0
        }
        return track.durationSeconds
    }
}

private struct UnifiedBarToggleButton: View {
    let symbol: String
    var active: Bool = false
    var useAccent: Bool = false
    var help: String = ""
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(
                    active
                        ? Color.auraText
                        : Color.auraText.opacity(hovering ? 0.96 : 0.68)
                )
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            active
                                ? Color.primary.opacity(0.14)
                                : Color.primary.opacity(hovering ? 0.08 : 0)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .animation(.easeOut(duration: 0.16), value: active)
        .help(help)
    }
}

/// Matching pill volume slider for `PlayerBarView`, consistent with `NowPlayingView`.
private struct CompactCapsuleVolumeSlider: View {
    @Environment(AppModel.self) private var model
    @AuraState private var hovering = false
    @AuraState private var dragging = false
    @AuraState private var dragFraction: Double = 0

    private var shownFraction: Double {
        if dragging { return dragFraction }
        return model.engine.isMuted ? 0 : min(max(model.engine.volume, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h: CGFloat = (hovering || dragging) ? 6 : 4
            let knobSize: CGFloat = dragging ? 12 : 10
            let x = max(knobSize / 2, min(w - knobSize / 2, w * shownFraction))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: w, height: h)
                Capsule(style: .continuous)
                    .fill(Color.auraText.opacity(0.85))
                    .frame(width: max(0, x), height: h)
                Circle()
                    .fill(Color.auraText)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                    .offset(x: x - knobSize / 2)
                    .opacity(hovering || dragging ? 1 : 0.85)
            }
            .frame(width: w, height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragging = true
                        let f = min(max(value.location.x / w, 0), 1)
                        dragFraction = f
                        model.engine.isMuted = false
                        model.engine.volume = f
                    }
                    .onEnded { value in
                        let f = min(max(value.location.x / w, 0), 1)
                        dragging = false
                        model.engine.isMuted = false
                        model.engine.volume = f
                    }
            )
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

private struct PlayerBarProgressRow: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let duration: Double

    var body: some View {
        let current = model.engine.itemKey == track.key ? model.engine.currentTime : 0
        HStack(spacing: 6) {
            Text(Fmt.seconds(current))
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.auraTertiary)
                .frame(width: 32, alignment: .trailing)
            CompactCapsuleScrubber(value: current, duration: duration) { seconds in
                model.seek(to: seconds)
            }
            Text(Fmt.seconds(duration))
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.auraTertiary)
                .frame(width: 32, alignment: .leading)
        }
        .frame(height: 12)
    }
}

private struct CompactCapsuleScrubber: View {
    let value: Double
    let duration: Double
    let onSeek: (Double) -> Void

    @AuraState private var hovering = false
    @AuraState private var dragging = false
    @AuraState private var dragFraction: Double = 0

    private var fraction: Double {
        if dragging { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(max(value / duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h: CGFloat = (hovering || dragging) ? 5 : 3
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: w, height: h)
                Capsule(style: .continuous)
                    .fill(Color.auraText.opacity(0.82))
                    .frame(width: max(0, w * fraction), height: h)
            }
            .frame(width: w, height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        dragFraction = min(max(g.location.x / w, 0), 1)
                    }
                    .onEnded { g in
                        let f = min(max(g.location.x / w, 0), 1)
                        dragging = false
                        onSeek(f * max(duration, 0))
                    }
            )
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

/// Compact floating Liquid Glass mini player pill docked above the bottom tab
/// bar on iPhone and compact iPad Split View.
struct CompactPlayerBarView: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let artworkNamespace: Namespace.ID

    var body: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    model.isNowPlayingPresented = true
                }
            } label: {
                HStack(spacing: 10) {
                    ArtworkView(track: track, size: 40, cornerRadius: 9, shadow: false)
                        .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title)
                            .font(.aura(13.5, .semibold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                            .font(.aura(11.5))
                            .foregroundStyle(Color.auraSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                model.togglePlayPause()
            } label: {
                Group {
                    if model.pendingTrackKey == track.key {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Color.auraText)
                    } else {
                        Image(systemName: model.isPlaying(track) ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.auraText)
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)

            Button {
                model.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.auraText.opacity(0.88))
                    .frame(width: 34, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .auraGlassCapsule()
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.auraStroke, lineWidth: 0.65)
                .allowsHitTesting(false)
        )
        .contentShape(Capsule())
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onEnded { value in
                        let t = value.translation
                        if t.height < -18 && abs(t.height) > abs(t.width) {
                            withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                                model.isNowPlayingPresented = true
                            }
                        }
                    }
            )
    }
}

#if os(iOS)
/// Native iOS 26/27 `.tabViewBottomAccessory` mini-player.
/// Intentionally omits any custom glass background so UIKit renders the native
/// Liquid Glass capsule and morphs smoothly between `.expanded` and `.inline`.
struct IOSMiniPlayerAccessory: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isInline: Bool { placement == .inline }
    private var isRegular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        if let track = model.currentTrack {
            if isInline {
                inlineActiveContent(track)
            } else if isRegular {
                regularExpandedContent(track)
            } else {
                compactExpandedContent(track)
            }
        } else {
            idleContent
        }
    }

    private func openNowPlaying() {
        model.isQueuePresented = false
        model.isNowPlayingPresented = true
    }

    private func startFallbackPlayback() {
        let candidates = !model.discovery.dailySongs.isEmpty
            ? model.discovery.dailySongs
            : (!model.discovery.recommendedSongs.isEmpty ? model.discovery.recommendedSongs : model.allLibraryTracks)
        guard !candidates.isEmpty else { return }
        model.playContext(candidates, startingAt: 0)
    }

    private func inlineActiveContent(_ track: Track) -> some View {
        HStack(spacing: 8) {
            Button {
                openNowPlaying()
            } label: {
                HStack(spacing: 8) {
                    ArtworkView(track: track, size: 30, cornerRadius: 6, shadow: false)
                    Text(track.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.auraText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            playPauseButton(track, iconSize: 14, frameSize: 30)
        }
        .padding(.horizontal, 10)
    }

    private func compactExpandedContent(_ track: Track) -> some View {
        HStack(spacing: 10) {
            Button {
                openNowPlaying()
            } label: {
                HStack(spacing: 10) {
                    ArtworkView(track: track, size: 38, cornerRadius: 8, shadow: false)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.auraSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            playPauseButton(track, iconSize: 17, frameSize: 36)

            Button {
                model.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.auraText)
                    .frame(width: 32, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
    }

    private func regularExpandedContent(_ track: Track) -> some View {
        HStack(spacing: 16) {
            Button {
                openNowPlaying()
            } label: {
                HStack(spacing: 10) {
                    ArtworkView(track: track, size: 38, cornerRadius: 8, shadow: false)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.auraSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 12) {
                Button {
                    model.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.auraText)
                        .frame(width: 32, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)

                playPauseButton(track, iconSize: 17, frameSize: 36)

                Button {
                    model.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.auraText)
                        .frame(width: 32, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button {
                    model.isQueuePresented = false
                    model.showsLyrics = true
                    model.isNowPlayingPresented = true
                } label: {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.auraText.opacity(0.84))
                        .frame(width: 32, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)

                Button {
                    model.isQueuePresented.toggle()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.auraText.opacity(0.84))
                        .frame(width: 32, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 18)
    }

    private var idleContent: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: isInline ? 6 : 8, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: isInline ? 30 : 38, height: isInline ? 30 : 38)
                Image(systemName: "music.note")
                    .font(.system(size: isInline ? 13 : 16, weight: .semibold))
                    .foregroundStyle(Color.auraSecondary)
            }

            Text(settings.t("未在播放", "Not Playing"))
                .font(.system(size: isInline ? 13 : 14, weight: .medium))
                .foregroundStyle(Color.auraSecondary)
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                startFallbackPlayback()
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: isInline ? 13.5 : 16, weight: .bold))
                    .foregroundStyle(Color.auraText.opacity(0.82))
                    .frame(width: isInline ? 30 : 36, height: isInline ? 30 : 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, isInline ? 10 : 14)
    }

    private func playPauseButton(_ track: Track, iconSize: CGFloat, frameSize: CGFloat) -> some View {
        Button {
            model.togglePlayPause()
        } label: {
            Group {
                if model.pendingTrackKey == track.key {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.auraText)
                } else {
                    Image(systemName: model.isPlaying(track) ? "pause.fill" : "play.fill")
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(Color.auraText)
                }
            }
            .frame(width: frameSize, height: frameSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}
#endif
