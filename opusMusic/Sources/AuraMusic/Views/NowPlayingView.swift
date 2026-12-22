import AppKit
import SwiftUI

/// Apple Music–style Now Playing screen.
///
/// Mirrors the Apple Music full player:
/// - vivid blurred artwork backdrop filling the window
/// - large rounded album artwork (matched-geometry from the mini player)
/// - title / artist row with heart + "…" glyph buttons on the right
/// - thin scrubber with elapsed · quality · remaining below it
/// - plain white shuffle / previous / play-pause / next / repeat glyphs
/// - centered bottom row: lyrics · output · queue
///
/// With lyrics enabled the player column sits on the left and synced lyrics
/// fill the right column (landscape full-player layout); with lyrics hidden the
/// player column is centered as a single column.
struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    let artworkNamespace: Namespace.ID

    @AuraState private var showsOutputPopover = false

    private var track: Track? { model.currentTrack }

    private var artworkKey: String {
        guard let track else { return "" }
        return ArtworkStore.cacheKey(for: track)
    }

    private var artworkImage: NSImage? {
        ArtworkStore.shared.images[artworkKey]
    }

    var body: some View {
        ZStack {
            ArtworkBackdrop(image: artworkImage)
                .id(artworkKey)
                .transition(.opacity)
            VStack(spacing: 0) {
                topBar
                if let track {
                    GeometryReader { geo in
                        playerBody(track, in: geo.size)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
        .animation(.easeInOut(duration: 0.45), value: artworkKey)
        .onExitCommand {
            close()
        }
    }

    private func close() {
        withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
            model.isNowPlayingPresented = false
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        ZStack {
            Text("正在播放")
                .font(.system(size: 12, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(Color.white.opacity(0.56))
            HStack {
                Button {
                    close()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.auraText)
                        .frame(width: 42, height: 42)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .help("收起")
                .keyboardShortcut(.escape, modifiers: [])

                Spacer()

                // Balances the leading button so the caption stays centered.
                Color.clear
                    .frame(width: 42, height: 42)
            }
        }
        .padding(.horizontal, 84)
        .padding(.top, 20)
        .padding(.bottom, 6)
    }

    // MARK: - Layout

    @ViewBuilder
    private func playerBody(_ track: Track, in size: CGSize) -> some View {
        let contentHeight = max(240, size.height - 16)
        if model.showsLyrics {
            // Two clearly separated columns: the player column stays near a
            // fixed visual weight while the lyrics column is capped to a
            // comfortable reading measure. Any leftover fullscreen width
            // becomes symmetric outer margin instead of stretching lyrics
            // right up against the artwork.
            let outerPad = min(max(48, size.width * 0.05), 120)
            let available = max(0, size.width - outerPad * 2)
            let gutter = min(max(72, size.width * 0.075), 150)
            let lyricsMin: CGFloat = 360
            let lyricsMax: CGFloat = 820
            let desiredPlayer = min(560, max(392, available * 0.40))
            let playerWidth = min(desiredPlayer, max(320, available - gutter - lyricsMin))
            let remaining = max(0, available - playerWidth - gutter)
            let lyricsWidth = min(lyricsMax, max(lyricsMin, remaining))
            let artworkSize = max(220, min(playerWidth - 32, contentHeight - 264, 460))
            HStack(alignment: .center, spacing: gutter) {
                playerColumn(track, artworkSize: artworkSize, columnWidth: playerWidth)
                LyricsPanel(track: track)
                    .frame(width: lyricsWidth, height: contentHeight)
                    .transition(.opacity)
            }
            .padding(.horizontal, outerPad)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.24), value: model.showsLyrics)
        } else {
            let columnWidth = min(500, max(380, size.width - 160))
            let artworkSize = max(220, min(columnWidth, contentHeight - 264, 460))
            playerColumn(track, artworkSize: artworkSize, columnWidth: columnWidth)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        }
    }

    private func playerColumn(_ track: Track, artworkSize: CGFloat, columnWidth: CGFloat) -> some View {
        let contentWidth = min(columnWidth, artworkSize)
        return VStack(spacing: 0) {
            artworkView(track, size: artworkSize)
            titleRow(track)
                .frame(width: contentWidth)
                .padding(.top, 16)
            progressBlock(track)
                .frame(width: contentWidth)
                .padding(.top, 14)
            transportRow(track)
                .padding(.top, 16)
            bottomActions(track)
                .padding(.top, 22)
        }
        .frame(width: columnWidth)
    }

    // MARK: - Artwork

    private func artworkView(_ track: Track, size: CGFloat) -> some View {
        let radius = min(20, size * 0.045)
        return ArtworkView(track: track, size: size, cornerRadius: radius, shadow: true)
            .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)
            .scaleEffect(model.engine.isPlaying ? 1.0 : 0.94)
            .animation(.spring(response: 0.5, dampingFraction: 0.82), value: model.engine.isPlaying)
            .overlay(alignment: .center) {
                if model.isResolving {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.black.opacity(0.35))
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                                .tint(Color.white)
                            Text("正在解析音源…")
                                .font(.aura(12.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.86))
                        }
                    }
                }
            }
            .frame(width: size, height: size)
    }

    // MARK: - Title row

    private func titleRow(_ track: Track) -> some View {
        let favorite = model.isFavorite(track)
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(track.artist.isEmpty ? "未知艺人" : track.artist)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 10)

            HStack(spacing: 0) {
                NowPlayingGlyphButton(
                    symbol: favorite ? "heart.fill" : "heart",
                    size: 34,
                    symbolSize: 17,
                    active: favorite,
                    activeColor: Color.auraAccent,
                    help: favorite ? "取消收藏" : "收藏",
                    shortcut: "l",
                    shortcutModifiers: .command
                ) {
                    model.toggleFavorite(track)
                }

                Menu {
                    Button {
                        model.toggleFavorite(track)
                    } label: {
                        Label(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "heart.slash" : "heart")
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            model.showsLyrics.toggle()
                        }
                    } label: {
                        Label(model.showsLyrics ? "隐藏歌词" : "显示歌词", systemImage: "quote.bubble")
                    }
                    Button {
                        model.playNext(track)
                    } label: {
                        Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                    Divider()
                    if !track.album.isEmpty {
                        Button {
                            model.showToast("\(track.album) · \(track.sourceLabel)", icon: "opticaldisc.fill")
                        } label: {
                            Label(track.album, systemImage: "opticaldisc")
                        }
                    }
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            model.isQueuePresented.toggle()
                        }
                    } label: {
                        Label("播放队列", systemImage: "list.bullet")
                    }
                } label: {
                    MoreGlyphLabel()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("更多操作")
            }
        }
    }

    // MARK: - Progress

    private func progressBlock(_ track: Track) -> some View {
        let elapsed = elapsedTime(for: track)
        let duration = displayDuration(track)
        return VStack(spacing: 1) {
            Scrubber(value: elapsed, duration: duration) { seconds in
                model.seek(to: seconds)
            }
            ZStack {
                HStack(spacing: 0) {
                    Text(Fmt.seconds(elapsed))
                    Spacer(minLength: 8)
                    Text("-" + Fmt.seconds(max(0, duration - elapsed)))
                }
                Text(qualityLabel(track))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: 220)
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.58))
        }
    }

    private func elapsedTime(for track: Track) -> Double {
        model.engine.itemKey == track.key ? model.engine.currentTime : 0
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

    private func qualityLabel(_ track: Track) -> String {
        if model.pendingTrackKey == track.key {
            return "正在解析音源…"
        }
        if let resolved = model.resolved, resolved.track.key == track.key {
            var parts: [String] = []
            if resolved.preview { parts.append("试听") }
            if !resolved.quality.isEmpty { parts.append(resolved.quality) }
            if !resolved.format.isEmpty { parts.append(resolved.format.uppercased()) }
            if resolved.cached { parts.append("已缓存") }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        if model.playbackError != nil { return "暂无可用音源" }
        if track.preview { return "试听" }
        return track.sourceLabel
    }

    // MARK: - Transport

    private func transportRow(_ track: Track) -> some View {
        HStack(spacing: 0) {
            NowPlayingGlyphButton(
                symbol: "shuffle",
                size: 52,
                symbolSize: 16,
                active: model.queue.shuffle,
                help: "随机播放"
            ) {
                model.toggleShuffle()
            }
            NowPlayingGlyphButton(
                symbol: "backward.fill",
                size: 64,
                symbolSize: 23,
                help: "上一首"
            ) {
                model.previous()
            }
            Group {
                if model.pendingTrackKey == track.key && !model.engine.isPlaying {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.white)
                        .frame(width: 64, height: 60)
                } else {
                    NowPlayingGlyphButton(
                        symbol: model.isPlaying(track) ? "pause.fill" : "play.fill",
                        size: 72,
                        symbolSize: 30,
                        help: model.engine.isPlaying ? "暂停" : "播放"
                    ) {
                        model.togglePlayPause()
                    }
                }
            }
            .frame(width: 72, height: 60)
            NowPlayingGlyphButton(
                symbol: "forward.fill",
                size: 64,
                symbolSize: 23,
                help: "下一首"
            ) {
                model.next()
            }
            NowPlayingGlyphButton(
                symbol: model.queue.repeatMode == "one" ? "repeat.1" : "repeat",
                size: 52,
                symbolSize: 16,
                active: model.queue.repeatMode != "off",
                help: "循环模式"
            ) {
                model.cycleRepeat()
            }
        }
        .frame(height: 60)
    }

    // MARK: - Bottom actions

    private func bottomActions(_ track: Track) -> some View {
        HStack(spacing: 30) {
            NowPlayingGlyphButton(
                symbol: model.showsLyrics ? "quote.bubble.fill" : "quote.bubble",
                size: 44,
                symbolSize: 17,
                active: model.showsLyrics,
                help: model.showsLyrics ? "隐藏歌词" : "显示歌词"
            ) {
                model.toggleLyrics()
            }

            NowPlayingGlyphButton(
                symbol: "airplayaudio",
                size: 44,
                symbolSize: 17,
                help: "播放输出"
            ) {
                showsOutputPopover.toggle()
            }
            .popover(isPresented: $showsOutputPopover, arrowEdge: .bottom) {
                OutputPopover()
            }

            NowPlayingGlyphButton(
                symbol: "list.bullet",
                size: 44,
                symbolSize: 17,
                active: model.isQueuePresented,
                help: "播放队列",
                shortcut: "q",
                shortcutModifiers: [.command, .option]
            ) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    model.isQueuePresented.toggle()
                }
            }
        }
        .frame(height: 44)
    }
}

// MARK: - Glyph button

private struct NowPlayingGlyphButton: View {
    let symbol: String
    var size: CGFloat = 44
    var symbolSize: CGFloat = 17
    var weight: Font.Weight = .semibold
    var active: Bool = false
    var activeColor: Color = Color.auraAccent
    var help: String = ""
    var shortcut: KeyEquivalent? = nil
    var shortcutModifiers: EventModifiers = []
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .foregroundStyle(active ? activeColor : Color.white.opacity(hovering ? 1.0 : 0.88))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(OptionalShortcut(key: shortcut, modifiers: shortcutModifiers))
        .scaleEffect(hovering ? 1.04 : 1.0)
        .animation(.easeOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct OptionalShortcut: ViewModifier {
    let key: KeyEquivalent?
    let modifiers: EventModifiers

    @ViewBuilder
    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key, modifiers: modifiers)
        } else {
            content
        }
    }
}

private struct MoreGlyphLabel: View {
    @AuraState private var hovering = false

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Color.white.opacity(hovering ? 1.0 : 0.88))
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color.white.opacity(hovering ? 0.10 : 0)))
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Output popover

private struct OutputPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("播放输出")
                .font(.aura(13, .semibold))
                .foregroundStyle(Color.auraText)
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 34, height: 34)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.auraText)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("此 Mac")
                        .font(.aura(13, .medium))
                        .foregroundStyle(Color.auraText)
                    Text("系统默认音频输出")
                        .font(.aura(11.5))
                        .foregroundStyle(Color.auraSecondary)
                }
                Spacer(minLength: 12)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.auraAccentSoft)
            }
            Divider()
                .overlay(Color.white.opacity(0.08))
            Toggle(isOn: Binding(get: { model.engine.isMuted }, set: { model.engine.isMuted = $0 })) {
                HStack(spacing: 8) {
                    Image(systemName: model.engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.auraSecondary)
                    Text("静音")
                        .font(.aura(12.5, .medium))
                        .foregroundStyle(Color.auraText)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(16)
        .frame(width: 250)
        .background(Color(red: 0.10, green: 0.09, blue: 0.13))
        .preferredColorScheme(.dark)
    }
}
