#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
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
    @Environment(AppSettings.self) private var settings
    let artworkNamespace: Namespace.ID

    @AuraState private var showsOutputPopover = false
    @AuraState private var backdropImage: PlatformImage? = nil
    @AuraState private var backdropLoadedKey: String = ""
    @AuraState private var isImmersiveIdle = false
    @AuraState private var idleHideTask: Task<Void, Never>? = nil
    @AuraState private var activityMonitor: Any? = nil
    @AuraState private var dragDismissOffset: CGFloat = 0

    private var track: Track? { model.currentTrack }

    private var canAutoHideChrome: Bool {
#if os(macOS)
        settings.immersiveFullScreenEnabled
            && model.isFullScreen
            && model.isNowPlayingPresented
            && !showsOutputPopover
            && !model.isQueuePresented
            && !model.isImportPresented
#else
        false
#endif
    }

    private var chromeHidden: Bool {
        canAutoHideChrome && isImmersiveIdle
    }

    private var artworkKey: String {
        guard let track else { return "" }
        return "\(ArtworkStore.cacheKey(for: track))|\(track.key)"
    }

    var body: some View {
        let shownBackdrop: PlatformImage? = {
            if backdropLoadedKey == artworkKey {
                return backdropImage
            }
            guard let track else { return nil }
            return ArtworkStore.shared.cachedBlurredBackdrop(for: track)
        }()
        ZStack {
            ArtworkBackdrop(image: shownBackdrop)
                .id(artworkKey)
                .transition(.opacity)
            if !model.showsLyrics && settings.beatRipplesEnabled {
                BeatRippleBackground(track: track, centeredImmersive: chromeHidden)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                topBar
                    .opacity(chromeHidden ? 0 : 1)
                    .allowsHitTesting(!chromeHidden)
                if let track {
                    GeometryReader { geo in
                        playerBody(track, backdrop: shownBackdrop, in: geo.size)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
        .offset(y: max(0, dragDismissOffset))
        .animation(.easeInOut(duration: 0.45), value: artworkKey)
        .animation(.easeInOut(duration: 0.42), value: chromeHidden)
        .onAppear { syncImmersiveMonitoring() }
        .onDisappear { stopImmersiveMonitoring() }
        .onChange(of: canAutoHideChrome) { _, _ in syncImmersiveMonitoring() }
        .task(id: artworkKey) {
            guard let track else {
                backdropImage = nil
                backdropLoadedKey = ""
                return
            }
            let store = ArtworkStore.shared
            if let cached = store.cachedBlurredBackdrop(for: track) {
                backdropImage = cached
                backdropLoadedKey = artworkKey
                return
            }
            if let blurred = await store.blurredBackdrop(for: track), !Task.isCancelled {
                backdropImage = blurred
                backdropLoadedKey = artworkKey
            }
        }
        .platformExitCommand {
            close()
        }
    }

    private func close() {
        withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
            dragDismissOffset = 0
            model.isNowPlayingPresented = false
        }
    }

    private func toggleFullScreen() {
#if os(macOS)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              !(window is NSPanel), !window.isSheet else { return }
        window.toggleFullScreen(nil)
#endif
    }

    // MARK: - Fullscreen immersive auto-hide

    private func syncImmersiveMonitoring() {
#if os(macOS)
        guard canAutoHideChrome else {
            stopImmersiveMonitoring()
            return
        }
        installActivityMonitorIfNeeded()
        scheduleImmersiveHide()
#endif
    }

    private func installActivityMonitorIfNeeded() {
#if os(macOS)
        guard activityMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .rightMouseDown,
            .leftMouseDragged, .scrollWheel, .keyDown,
        ]
        activityMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            if event.type == .mouseMoved && abs(event.deltaX) < 0.5 && abs(event.deltaY) < 0.5 {
                return event
            }
            if isImmersiveIdle {
                withAnimation(.easeOut(duration: 0.24)) {
                    isImmersiveIdle = false
                }
            }
            scheduleImmersiveHide()
            return event
        }
#endif
    }

    private func scheduleImmersiveHide() {
#if os(macOS)
        idleHideTask?.cancel()
        guard canAutoHideChrome else { return }
        idleHideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, canAutoHideChrome else { return }
            withAnimation(.easeInOut(duration: 0.55)) {
                isImmersiveIdle = true
            }
            if NSApp.isActive {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
#endif
    }

    private func stopImmersiveMonitoring() {
#if os(macOS)
        idleHideTask?.cancel()
        idleHideTask = nil
        if let activityMonitor {
            NSEvent.removeMonitor(activityMonitor)
            self.activityMonitor = nil
        }
        if isImmersiveIdle {
            withAnimation(.easeOut(duration: 0.22)) {
                isImmersiveIdle = false
            }
        }
#endif
    }

    // MARK: - Top bar

    private var topBar: some View {
        VStack(spacing: 8) {
#if os(iOS)
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.24))
                .frame(width: 38, height: 5)
                .padding(.top, 6)
#endif
            ZStack {
                Text("正在播放")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Color.auraSecondary)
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
#if os(macOS)
                    .keyboardShortcut(.escape, modifiers: [])
#endif

                    Spacer()

#if os(macOS)
                    // Balances the leading button and offers one-click fullscreen toggle (F).
                    Button {
                        toggleFullScreen()
                    } label: {
                        Image(systemName: model.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.auraText)
                            .frame(width: 42, height: 42)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .help(model.isFullScreen ? "退出全屏 (F)" : "进入全屏 (F)")
#else
                    Color.clear
                        .frame(width: 42, height: 42)
#endif
                }
            }
        }
#if os(macOS)
        .padding(.horizontal, 84)
        .padding(.top, 20)
        .padding(.bottom, 6)
#else
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    if value.translation.height > 0 {
                        dragDismissOffset = value.translation.height
                    }
                }
                .onEnded { value in
                    if value.translation.height > 110 || value.predictedEndTranslation.height > 180 {
                        close()
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            dragDismissOffset = 0
                        }
                    }
                }
        )
#endif
    }

    // MARK: - Layout

    @ViewBuilder
    private func playerBody(_ track: Track, backdrop: PlatformImage?, in size: CGSize) -> some View {
        let contentHeight = max(240, size.height - 16)
        if size.width < 820 {
            compactPortraitBody(track, backdrop: backdrop, in: size, contentHeight: contentHeight)
        } else if model.showsLyrics {
            // Symmetric two-column layout with generous reading width and
            // responsive lyrics sizing (~16–17 CJK chars per line) so standard
            // single-line lyrics stay on one line without premature wrapping.
            let outerPad = min(max(36, size.width * 0.04), 84)
            let gutter = min(max(48, size.width * 0.05), 96)
            let maxColumnWidth: CGFloat = 680
            let available = max(0, size.width - outerPad * 2 - gutter)
            let columnWidth = max(360, min(maxColumnWidth, available / 2))
            let artworkSize = max(220, min(columnWidth - 40, contentHeight - 256, 460))
            let usableLyricWidth = max(280, columnWidth - 28)
            let lyricsFontSize = min(38, max(30, ((usableLyricWidth / 16.6) / 2).rounded() * 2))
            HStack(alignment: .center, spacing: gutter) {
                playerColumn(track, artworkSize: artworkSize, columnWidth: columnWidth)
                LyricsPanel(track: track, fontSize: lyricsFontSize)
                    .frame(width: columnWidth, height: contentHeight)
                    .transition(.opacity)
            }
            .padding(.horizontal, outerPad)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.24), value: model.showsLyrics)
        } else {
            // Centered physical LP sleeve + translucent artwork-tinted audiophile
            // vinyl record + articulated turntable tonearm over beat ripples.
            let maxHeroWidth = min(size.width - 120, 860)
            let artworkSize = max(220, min(maxHeroWidth / 1.84, contentHeight - 252, 420))
            let discSize = artworkSize * 0.94
            let peek = discSize * 0.85
            let heroWidth = artworkSize + peek
            let controlsWidth = min(520, max(artworkSize, heroWidth * 0.72))
            VStack(spacing: 0) {
                VinylSleeveHero(
                    track: track,
                    backdropImage: backdrop,
                    sleeveSize: artworkSize,
                    discSize: discSize,
                    isPlaying: model.isPlaying(track),
                    isResolving: model.isResolving,
                    artworkNamespace: artworkNamespace
                )
                .frame(width: heroWidth, height: artworkSize)
                .offset(y: chromeHidden ? 88 : 0)

                Group {
                    titleRow(track)
                        .frame(width: controlsWidth)
                        .padding(.top, 22)
                    NowPlayingProgressBlock(track: track)
                        .frame(width: controlsWidth)
                        .padding(.top, 14)
                    transportRow(track)
                        .padding(.top, 16)
                    bottomActions(track)
                        .padding(.top, 20)
                }
                .opacity(chromeHidden ? 0 : 1)
                .allowsHitTesting(!chromeHidden)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    /// Portrait / narrow-width layout for iPhone and iPad Portrait / Split View:
    /// full-height lyrics with compact top track header when lyrics are shown,
    /// or centered translucent vinyl + beat ripples when lyrics are hidden.
    @ViewBuilder
    private func compactPortraitBody(
        _ track: Track,
        backdrop: PlatformImage?,
        in size: CGSize,
        contentHeight: CGFloat
    ) -> some View {
        let sidePad: CGFloat = size.width < 430 ? 22 : 40
        let controlsWidth = max(240, min(520, size.width - sidePad * 2))
        if model.showsLyrics {
            let lyricsFontSize: CGFloat = size.width < 430 ? 24 : 30
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkView(track: track, size: 52, cornerRadius: 10, shadow: true)
                        .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)
                    titleRow(track)
                }
                .frame(width: controlsWidth)
                .padding(.top, 4)

                LyricsPanel(track: track, fontSize: lyricsFontSize)
                    .frame(maxWidth: controlsWidth + 16, maxHeight: .infinity)
                    .padding(.vertical, 8)

                NowPlayingProgressBlock(track: track)
                    .frame(width: controlsWidth)
                transportRow(track, compact: size.width < 420)
                    .padding(.top, 8)
                bottomActions(track)
                    .padding(.top, 10)
            }
            .padding(.horizontal, sidePad)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let maxHeroWidth = max(240, size.width - sidePad * 2)
            let sleeveSize = max(140, min(maxHeroWidth / 1.80, contentHeight - 260, 290))
            let discSize = sleeveSize * 0.94
            let heroWidth = sleeveSize + discSize * 0.85
            VStack(spacing: 0) {
                Spacer(minLength: 4)
                VinylSleeveHero(
                    track: track,
                    backdropImage: backdrop,
                    sleeveSize: sleeveSize,
                    discSize: discSize,
                    isPlaying: model.isPlaying(track),
                    isResolving: model.isResolving,
                    artworkNamespace: artworkNamespace
                )
                .frame(width: heroWidth, height: sleeveSize)
                Spacer(minLength: 14)
                titleRow(track)
                    .frame(width: controlsWidth)
                NowPlayingProgressBlock(track: track)
                    .frame(width: controlsWidth)
                    .padding(.top, 14)
                transportRow(track, compact: size.width < 420)
                    .padding(.top, 14)
                bottomActions(track)
                    .padding(.top, 14)
            }
            .padding(.horizontal, sidePad)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func playerColumn(_ track: Track, artworkSize: CGFloat, columnWidth: CGFloat) -> some View {
        let contentWidth = min(columnWidth, artworkSize)
        return VStack(spacing: 0) {
            Group {
                artworkView(track, size: artworkSize)
                titleRow(track)
                    .frame(width: contentWidth)
                    .padding(.top, 16)
            }
            .offset(y: chromeHidden ? 56 : 0)

            Group {
                NowPlayingProgressBlock(track: track)
                    .frame(width: contentWidth)
                    .padding(.top, 14)
                transportRow(track)
                    .padding(.top, 16)
                bottomActions(track)
                    .padding(.top, 22)
            }
            .opacity(chromeHidden ? 0 : 1)
            .allowsHitTesting(!chromeHidden)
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
                    .foregroundStyle(Color.auraText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(track.artist.isEmpty ? "未知艺人" : track.artist)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Color.auraText.opacity(0.72))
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
                .platformPlainMenuStyle()
                .help("更多操作")
            }
            .opacity(chromeHidden ? 0 : 1)
            .allowsHitTesting(!chromeHidden)
        }
    }

    // MARK: - Transport

    private func transportRow(_ track: Track, compact: Bool = false) -> some View {
        let sideSize: CGFloat = compact ? 44 : 52
        let skipSize: CGFloat = compact ? 54 : 64
        let playSize: CGFloat = compact ? 64 : 72
        return HStack(spacing: 0) {
            NowPlayingGlyphButton(
                symbol: "shuffle",
                size: sideSize,
                symbolSize: compact ? 15 : 16,
                active: model.queue.shuffle,
                help: "随机播放"
            ) {
                model.toggleShuffle()
            }
            NowPlayingGlyphButton(
                symbol: "backward.fill",
                size: skipSize,
                symbolSize: compact ? 21 : 23,
                help: "上一首"
            ) {
                model.previous()
            }
            Group {
                if model.pendingTrackKey == track.key && !model.engine.isPlaying {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.auraText)
                        .frame(width: skipSize, height: 60)
                } else {
                    NowPlayingGlyphButton(
                        symbol: model.isPlaying(track) ? "pause.fill" : "play.fill",
                        size: playSize,
                        symbolSize: compact ? 28 : 30,
                        help: model.engine.isPlaying ? "暂停" : "播放"
                    ) {
                        model.togglePlayPause()
                    }
                }
            }
            .frame(width: playSize, height: 60)
            NowPlayingGlyphButton(
                symbol: "forward.fill",
                size: skipSize,
                symbolSize: compact ? 21 : 23,
                help: "下一首"
            ) {
                model.next()
            }
            NowPlayingGlyphButton(
                symbol: model.queue.repeatMode == "one" ? "repeat.1" : "repeat",
                size: sideSize,
                symbolSize: compact ? 15 : 16,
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

#if os(iOS)
            AirPlayRoutePickerView()
                .frame(width: 44, height: 44)
#else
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
#endif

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

// MARK: - Skeuomorphic translucent audiophile vinyl + sleeve + tonearm

/// Centered physical LP sleeve with a translucent artwork-tinted spinning vinyl
/// record and an articulated metallic turntable tonearm perched at upper-right.
/// The vinyl grooves, curved audiophile stamping, and center label rotate as a
/// pre-rasterized GPU texture while the anisotropic bow-tie reflection stays
/// stationary relative to the room light.
private struct VinylSleeveHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let track: Track
    let backdropImage: PlatformImage?
    let sleeveSize: CGFloat
    let discSize: CGFloat
    let isPlaying: Bool
    let isResolving: Bool
    let artworkNamespace: Namespace.ID

    @AuraState private var accumulatedAngle: Double = 0
    @AuraState private var spinStartedAt: Date? = nil

    private let degreesPerSecond: Double = 18.0
    private var isDark: Bool { colorScheme == .dark }
    private var shouldSpin: Bool { isPlaying && !reduceMotion }
    // ~85% of the vinyl disc emerges past the sleeve right edge so the full
    // center label, curved micro-type, and tonearm remain cleanly unobstructed.
    private var currentPeek: CGFloat { discSize * 0.85 }

    var body: some View {
        let radius = min(8, sleeveSize * 0.022)
        // Exact geometric centering around x = 0 for the combined sleeve + disc unit.
        let sleeveOffset = -currentPeek / 2
        let vinylOffset = (sleeveSize + currentPeek - discSize) / 2

        ZStack {
            // 1. Translucent artwork-tinted vinyl record behind the sleeve right edge.
            vinylAssembly(relSleeveRight: discSize / 2 - currentPeek)
                .frame(width: discSize, height: discSize)
                .offset(x: vinylOffset)
                .shadow(
                    color: Color.black.opacity(isDark ? 0.50 : 0.24),
                    radius: isDark ? 26 : 18,
                    x: 4,
                    y: 12
                )

            // 2. Articulated turntable tonearm mounted at the upper-right of the disc.
            VinylTonearm(discSize: discSize, isPlaying: isPlaying)
                .frame(width: discSize, height: discSize)
                .offset(x: vinylOffset)
                .allowsHitTesting(false)

            // 3. Front physical LP album jacket sleeve.
            ZStack {
                ArtworkView(track: track, size: sleeveSize, cornerRadius: radius, shadow: false)
                    .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)

                // Subtle cardboard jacket finish: left spine crease + right opening edge shadow.
                HStack(spacing: 0) {
                    Color.clear.frame(width: max(6, sleeveSize * 0.022))
                    Rectangle()
                        .fill(Color.black.opacity(0.24))
                        .frame(width: 1)
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1)
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.20)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 8)
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.22 : 0.40),
                                Color.white.opacity(0.05),
                                Color.black.opacity(0.26),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)

                if isResolving {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.black.opacity(0.38))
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
            .frame(width: sleeveSize, height: sleeveSize)
            .shadow(
                color: Color.black.opacity(isDark ? 0.56 : 0.28),
                radius: isDark ? 28 : 20,
                x: 8,
                y: 14
            )
            .offset(x: sleeveOffset)
        }
        .onAppear {
            if shouldSpin && spinStartedAt == nil {
                spinStartedAt = Date()
            }
        }
        .onChange(of: shouldSpin) { _, spinning in
            let now = Date()
            if spinning {
                spinStartedAt = now
            } else if let started = spinStartedAt {
                accumulatedAngle = (accumulatedAngle + now.timeIntervalSince(started) * degreesPerSecond)
                    .truncatingRemainder(dividingBy: 360)
                spinStartedAt = nil
            }
        }
        .onChange(of: track.key) { _, _ in
            accumulatedAngle = 0
            spinStartedAt = shouldSpin ? Date() : nil
        }
    }

    private func vinylAssembly(relSleeveRight: CGFloat) -> some View {
        ZStack {
            // Stationary translucent color base derived from the track's own cover palette,
            // letting the warm/cool hues glow gently through the spinning vinyl grooves.
            translucentVinylBase

            // Rotating micro-grooves, audiophile curved arc stamping, and center record label.
            TimelineView(.animation(paused: !shouldSpin)) { context in
                let angle = currentAngle(at: context.date)
                VinylRotatingOverlay(track: track, size: discSize)
                    .rotationEffect(.degrees(angle))
            }

            // Stationary diagonal bow-tie anisotropic light sheen + frosted translucent rim.
            VinylSpecularSheen(size: discSize)
                .allowsHitTesting(false)

            // Contact shadow cast by the sleeve's right edge onto the emerging disc.
            LinearGradient(
                colors: [Color.black.opacity(0.50), Color.black.opacity(0.16), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 24, height: discSize)
            .offset(x: relSleeveRight + 11)
            .allowsHitTesting(false)
        }
        .clipShape(Circle())
    }

    private var translucentVinylBase: some View {
        ZStack {
            if let backdropImage {
                Image(platformImage: backdropImage)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1.25)
                    .saturation(1.45)
                    .brightness(isDark ? 0.02 : -0.08)
            } else {
                ArtworkPalette.gradient(for: track.title.isEmpty ? track.id : track.title)
            }

            // Translucent colored-vinyl depth glaze so luminous grooves and white label
            // typography stay crisp across both dark and bright album covers.
            RadialGradient(
                stops: [
                    .init(color: Color.black.opacity(0.30), location: 0.00),
                    .init(color: Color.black.opacity(0.24), location: 0.34),
                    .init(color: Color.black.opacity(0.16), location: 0.56),
                    .init(color: Color.black.opacity(0.26), location: 0.86),
                    .init(color: Color.white.opacity(0.16), location: 0.96),
                    .init(color: Color.black.opacity(0.36), location: 1.00),
                ],
                center: .center,
                startRadius: 0,
                endRadius: discSize / 2
            )

            // Warm/cool directional depth gradient giving physical colored-resin volume.
            LinearGradient(
                colors: [
                    Color.white.opacity(0.16),
                    Color.clear,
                    Color.black.opacity(0.22),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .frame(width: discSize, height: discSize)
    }

    private func currentAngle(at date: Date) -> Double {
        guard let started = spinStartedAt, shouldSpin else { return accumulatedAngle }
        let elapsed = max(0, date.timeIntervalSince(started))
        return (accumulatedAngle + elapsed * degreesPerSecond).truncatingRemainder(dividingBy: 360)
    }
}

/// Rotating vinyl surface: concentric grooves with LP track dividers, curved
/// audiophile arc lettering, matte center label with track title/artist, and
/// machined center spindle hole. Rasterized once via `.drawingGroup()`.
private struct VinylRotatingOverlay: View {
    let track: Track
    let size: CGFloat

    var body: some View {
        let labelSize = size * 0.34
        let holeSize = max(13, size * 0.056)
        let titleText = track.title.isEmpty ? "Opus" : track.title
        let artistText = (track.artist.isEmpty ? track.sourceLabel : track.artist).uppercased()

        ZStack {
            Canvas(opaque: false, rendersAsynchronously: false) { ctx, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height
                let center = CGPoint(x: w / 2, y: h / 2)
                let maxR = min(w, h) / 2

                // Fine concentric micro-grooves across the translucent playing surface.
                let grooveCount = 48
                let innerRatio: CGFloat = 0.425
                let outerRatio: CGFloat = 0.955
                let dividerRatios: [CGFloat] = [0.555, 0.685, 0.815]

                for i in 0..<grooveCount {
                    let t = CGFloat(i) / CGFloat(grooveCount - 1)
                    let ratio = innerRatio + t * (outerRatio - innerRatio)
                    let isDivider = dividerRatios.contains { abs(ratio - $0) < 0.011 }
                    let r = maxR * ratio
                    let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    if isDivider {
                        ctx.stroke(
                            Path(ellipseIn: rect),
                            with: .color(Color.white.opacity(0.24)),
                            lineWidth: 1.0
                        )
                    } else {
                        let alpha = (i % 4 == 0) ? 0.14 : ((i % 2 == 0) ? 0.08 : 0.045)
                        ctx.stroke(
                            Path(ellipseIn: rect),
                            with: .color(Color.white.opacity(alpha)),
                            lineWidth: 0.65
                        )
                    }
                }

                // Subtle lead-in outer track boundary & dead-wax runout groove.
                for (ratio, alpha, width) in [(CGFloat(0.962), 0.24, 1.0), (CGFloat(0.415), 0.18, 0.8)] {
                    let r = maxR * ratio
                    ctx.stroke(
                        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                        with: .color(Color.white.opacity(alpha)),
                        lineWidth: width
                    )
                }

                // Curved audiophile stamping printed on the dead-wax ring around the label.
                let arcRadius = maxR * 0.378
                let stampFont = Font.system(size: max(6.0, size * 0.0185), weight: .semibold, design: .rounded)
                drawCurvedText(
                    "SIDE A   33⅓ RPM   STEREO",
                    in: ctx,
                    center: center,
                    radius: arcRadius,
                    centerAngleDeg: -102,
                    angularStepDeg: 4.1,
                    bottomArc: false,
                    font: stampFont,
                    color: Color.white.opacity(0.68)
                )
                drawCurvedText(
                    "180G AUDIOPHILE PRESSING",
                    in: ctx,
                    center: center,
                    radius: arcRadius,
                    centerAngleDeg: 78,
                    angularStepDeg: 4.2,
                    bottomArc: true,
                    font: stampFont,
                    color: Color.white.opacity(0.64)
                )
            }
            .frame(width: size, height: size)

            // Center matte circular record label with track title & artist.
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.black.opacity(0.24),
                                Color.black.opacity(0.40),
                            ],
                            center: .center,
                            startRadius: holeSize * 0.5,
                            endRadius: labelSize * 0.5
                        )
                    )
                Circle()
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 1.0)
                Circle()
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                    .frame(width: labelSize * 0.62, height: labelSize * 0.62)

                VStack(spacing: 0) {
                    Text(titleText)
                        .font(.system(size: max(9.5, labelSize * 0.115), weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                        .frame(width: labelSize * 0.78)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)

                    Spacer(minLength: holeSize + labelSize * 0.10)

                    Text(artistText)
                        .font(.system(size: max(7.5, labelSize * 0.078), weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(width: labelSize * 0.70)
                }
                .padding(.vertical, labelSize * 0.17)
                .frame(width: labelSize, height: labelSize)
            }
            .frame(width: labelSize, height: labelSize)
            .rotationEffect(.degrees(-14))

            // Machined center spindle hole with bright silver-white rim.
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.06), Color(white: 0.18)],
                            center: .topLeading,
                            startRadius: 1,
                            endRadius: holeSize * 0.6
                        )
                    )
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.90), Color.white.opacity(0.45), Color.white.opacity(0.82)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: max(1.6, holeSize * 0.13)
                    )
            }
            .frame(width: holeSize, height: holeSize)
            .shadow(color: .black.opacity(0.42), radius: 3, y: 1)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .drawingGroup()
    }

    private func drawCurvedText(
        _ text: String,
        in ctx: GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        centerAngleDeg: Double,
        angularStepDeg: Double,
        bottomArc: Bool,
        font: Font,
        color: Color
    ) {
        let chars = Array(text)
        guard !chars.isEmpty else { return }
        let totalSpan = Double(chars.count - 1) * angularStepDeg
        for (idx, ch) in chars.enumerated() {
            if ch == " " { continue }
            let offsetFromMid = Double(idx) * angularStepDeg - totalSpan / 2.0
            let angleDeg = bottomArc ? (centerAngleDeg - offsetFromMid) : (centerAngleDeg + offsetFromMid)
            let rad = angleDeg * .pi / 180.0
            let x = center.x + radius * CGFloat(cos(rad))
            let y = center.y + radius * CGFloat(sin(rad))
            let glyphRotDeg = bottomArc ? (angleDeg - 90.0) : (angleDeg + 90.0)
            var sub = ctx
            sub.translateBy(x: x, y: y)
            sub.rotate(by: .degrees(glyphRotDeg))
            let resolved = sub.resolve(Text(String(ch)).font(font).foregroundStyle(color))
            sub.draw(resolved, at: .zero, anchor: .center)
        }
    }
}

/// Non-rotating anisotropic bow-tie reflection and frosted translucent outer
/// bevel edge on the vinyl record.
private struct VinylSpecularSheen: View {
    let size: CGFloat

    var body: some View {
        let labelCutout = size * 0.345
        ZStack {
            // Diagonal bow-tie light reflection confined to the glossy vinyl surface.
            AngularGradient(
                stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: Color.white.opacity(0.04), location: 0.06),
                    .init(color: Color.white.opacity(0.28), location: 0.14),
                    .init(color: Color.white.opacity(0.06), location: 0.22),
                    .init(color: .clear, location: 0.30),
                    .init(color: Color.white.opacity(0.05), location: 0.42),
                    .init(color: .clear, location: 0.50),
                    .init(color: Color.white.opacity(0.04), location: 0.57),
                    .init(color: Color.white.opacity(0.26), location: 0.65),
                    .init(color: Color.white.opacity(0.05), location: 0.74),
                    .init(color: .clear, location: 0.84),
                    .init(color: .clear, location: 1.00),
                ],
                center: .center,
                angle: .degrees(-120)
            )
            .clipShape(Circle())
            .mask {
                ZStack {
                    Circle().fill(Color.white)
                    Circle()
                        .frame(width: labelCutout, height: labelCutout)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }

            // Frosted translucent colored-vinyl edge rim highlight.
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.55),
                            Color.white.opacity(0.18),
                            Color.white.opacity(0.45),
                            Color.black.opacity(0.22),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(2.0, size * 0.0085)
                )
        }
        .frame(width: size, height: size)
    }
}

/// Articulated skeuomorphic turntable tonearm mounted at the upper-right rim
/// of the vinyl disc. Swings onto the grooves when playing and parks cleanly
/// outside the rim when paused.
private struct VinylTonearm: View {
    let discSize: CGFloat
    let isPlaying: Bool

    var body: some View {
        let r = discSize / 2
        let pivotX = r * 0.88
        let pivotY = -r * 0.70
        let baseSize = r * 0.31
        let collarSize = r * 0.20
        let tubeWidth = max(4.2, r * 0.028)
        let tubeLength = r * 1.08
        let headW = max(13, r * 0.095)
        let headH = max(27, r * 0.205)
        let counterweightW = max(13, r * 0.092)
        let counterweightH = max(17, r * 0.125)
        // Positive clockwise angle swings the downward arm leftward into the grooves.
        let armAngle: Double = isPlaying ? 16.5 : -6.0

        ZStack {
            // 1. Stationary anodized dark-metal pivot housing & gimbal base.
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.26), Color(white: 0.11), Color(white: 0.06)],
                            center: .topLeading,
                            startRadius: 2,
                            endRadius: baseSize * 0.58
                        )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.36), Color.black.opacity(0.65)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.0
                            )
                    )
                    .frame(width: baseSize, height: baseSize)
                    .shadow(color: .black.opacity(0.55), radius: 8, x: 2, y: 5)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.32), Color(white: 0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                    .frame(width: collarSize, height: collarSize)
            }
            .offset(x: pivotX, y: pivotY)

            // 2. Rotating arm assembly: counterweight, brushed chrome tube, and angled headshell.
            ZStack {
                // Rear machined counterweight cylinder above the pivot.
                RoundedRectangle(cornerRadius: counterweightW * 0.28, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.10), Color(white: 0.36), Color(white: 0.16), Color(white: 0.07)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        VStack(spacing: counterweightH * 0.22) {
                            Rectangle().fill(Color.white.opacity(0.30)).frame(height: 1)
                            Rectangle().fill(Color.white.opacity(0.22)).frame(height: 0.8)
                        }
                        .padding(.horizontal, 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: counterweightW * 0.28, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                    )
                    .frame(width: counterweightW, height: counterweightH)
                    .offset(y: -(collarSize * 0.55 + counterweightH * 0.42))

                // Slender brushed aluminum tonearm tube extending downward from pivot.
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.56), Color(white: 0.96), Color(white: 0.72), Color(white: 0.34)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: tubeWidth, height: tubeLength)
                    .offset(y: tubeLength / 2)

                // Locking collar nut at the headshell joint.
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.40), Color(white: 0.88), Color(white: 0.28)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: tubeWidth * 1.75, height: max(5, r * 0.036))
                    .offset(y: tubeLength - 1)

                // Angled matte-black anodized headshell, finger lift, and stylus tip.
                ZStack {
                    // Curved metallic finger lift hook protruding off the right side.
                    Path { p in
                        p.move(to: CGPoint(x: headW * 0.76, y: headH * 0.42))
                        p.addQuadCurve(
                            to: CGPoint(x: headW * 1.54, y: headH * 0.72),
                            control: CGPoint(x: headW * 1.38, y: headH * 0.36)
                        )
                    }
                    .stroke(
                        LinearGradient(
                            colors: [Color(white: 0.88), Color(white: 0.48)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        style: StrokeStyle(lineWidth: max(1.6, r * 0.011), lineCap: .round)
                    )
                    .frame(width: headW, height: headH)

                    // Headshell body.
                    RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.24), Color(white: 0.09), Color(white: 0.05)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
                        )
                        .overlay(alignment: .center) {
                            HStack(spacing: headW * 0.24) {
                                Circle().fill(Color.white.opacity(0.68)).frame(width: 2.3, height: 2.3)
                                Circle().fill(Color.white.opacity(0.68)).frame(width: 2.3, height: 2.3)
                            }
                            .offset(y: -headH * 0.12)
                        }
                        .frame(width: headW, height: headH)

                    // Subtle glowing stylus contact glint while playing.
                    if isPlaying {
                        Circle()
                            .fill(Color.white.opacity(0.82))
                            .frame(width: 3.5, height: 3.5)
                            .blur(radius: 1.5)
                            .offset(y: headH * 0.50)
                    }
                }
                .rotationEffect(.degrees(14), anchor: .top)
                .offset(y: tubeLength + headH * 0.46)

                // Top gimbal center pivot screw cap.
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.92), Color(white: 0.46), Color(white: 0.20)],
                            center: .topLeading,
                            startRadius: 1,
                            endRadius: collarSize * 0.3
                        )
                    )
                    .frame(width: max(7, collarSize * 0.36), height: max(7, collarSize * 0.36))
            }
            .shadow(color: .black.opacity(0.45), radius: 7, x: 5, y: 8)
            .rotationEffect(.degrees(armAngle), anchor: .center)
            .offset(x: pivotX, y: pivotY)
            .animation(.spring(response: 0.62, dampingFraction: 0.80), value: isPlaying)
        }
    }
}

/// Audio-reactive concentric water-ripple backdrop radiating outward from the
/// center of the vinyl centerpiece to the window corners.
///
/// Uses real low-frequency beat onset timestamps from `AudioBeatAnalyzer` to
/// spawn expanding wave crests + shadowed troughs on every beat, blended with
/// a velvety continuous carrier swell. Rendered with two analytic Metal
/// `RadialGradient` passes (zero offscreen blurs, zero Canvas path tessellation)
/// and pauses cleanly at 0% CPU when playback stops or Reduce Motion is enabled.
private struct BeatRippleBackground: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let track: Track?
    var centeredImmersive: Bool = false

    private var isDark: Bool { colorScheme == .dark }
    private var isPlaying: Bool {
        guard let track else { return false }
        return model.isPlaying(track)
    }
    private var shouldAnimate: Bool { isPlaying && !reduceMotion }

    var body: some View {
        let analysis = model.beatAnalysis
        let waveform = model.waveform
        let engine = model.engine
        let trackDuration = track?.durationSeconds ?? 180
        let dark = isDark

        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let origin = UnitPoint(x: 0.5, y: centeredImmersive ? 0.50 : 0.41)
            let maxRadius = hypot(w * 0.54, h * 0.64)

            TimelineView(.animation(paused: !shouldAnimate)) { _ in
                let mediaTime = engine.clockSnapshot().time
                let stops = Self.buildWaveStops(
                    time: mediaTime,
                    analysis: analysis,
                    fallbackWaveform: waveform,
                    fallbackDuration: trackDuration,
                    isDark: dark
                )
                ZStack {
                    // Sculpted deep concentric water troughs carving 3D depth out of the artwork glow.
                    RadialGradient(
                        stops: stops.troughs,
                        center: origin,
                        startRadius: 0,
                        endRadius: maxRadius
                    )

                    // Luminous expanding wave crests catching ambient light as beats radiate outward.
                    RadialGradient(
                        stops: stops.crests,
                        center: origin,
                        startRadius: 0,
                        endRadius: maxRadius
                    )
                    .blendMode(dark ? .softLight : .normal)

                    if dark {
                        // Subtle bright specular rim on strong beat crests.
                        RadialGradient(
                            stops: stops.highlights,
                            center: origin,
                            startRadius: 0,
                            endRadius: maxRadius
                        )
                        .blendMode(.plusLighter)
                    }
                }
                .frame(width: w, height: h)
            }
        }
        .ignoresSafeArea()
    }

    private struct WaveStopSet {
        let troughs: [Gradient.Stop]
        let crests: [Gradient.Stop]
        let highlights: [Gradient.Stop]
    }

    private static func buildWaveStops(
        time: Double,
        analysis: BeatAnalysis?,
        fallbackWaveform: [Float],
        fallbackDuration: Double,
        isDark: Bool
    ) -> WaveStopSet {
        let sampleCount = 60
        let maxAge: Double = 3.2
        let t = max(0, time)

        let liveEnergy: Double = {
            if let analysis {
                return Double(analysis.energy(at: t))
            }
            if !fallbackWaveform.isEmpty, fallbackDuration > 0 {
                let idx = min(fallbackWaveform.count - 1, max(0, Int((t / fallbackDuration) * Double(fallbackWaveform.count))))
                return Double(fallbackWaveform[idx])
            }
            return 0.45
        }()

        // Gather active beat ripples spawned in the last `maxAge` seconds.
        let recentSlice = analysis?.recentBeats(at: t, maxAge: maxAge) ?? []

        // Precompute active beat wave parameters once per frame (typically 4–9 beats).
        var activeRipples: [(centerU: Double, amp: Double)] = []
        activeRipples.reserveCapacity(12)
        if !recentSlice.isEmpty {
            for beat in recentSlice {
                let age = t - beat.time
                guard age >= 0, age <= maxAge else { continue }
                let p = age / maxAge
                // Smooth launch from center and gentle fluid deceleration toward edges.
                let centerU = pow(p, 0.86) * 1.06
                let attack = min(1.0, p / 0.055)
                let decay = pow(max(0, 1.0 - p), 0.62)
                let amp = Double(beat.strength) * attack * decay
                if amp > 0.015 {
                    activeRipples.append((centerU: centerU, amp: amp))
                }
            }
        } else {
            // Smooth fallback cadence while offline beat analysis finishes (~40ms).
            let period = 0.62
            let latestIdx = Int(floor(t / period))
            for k in max(0, latestIdx - 5)...latestIdx {
                let age = t - Double(k) * period
                guard age >= 0, age <= maxAge else { continue }
                let p = age / maxAge
                let centerU = pow(p, 0.86) * 1.06
                let attack = min(1.0, p / 0.055)
                let decay = pow(max(0, 1.0 - p), 0.65)
                let amp = (0.45 + 0.45 * liveEnergy) * attack * decay
                activeRipples.append((centerU: centerU, amp: amp))
            }
        }

        var troughStops: [Gradient.Stop] = []
        var crestStops: [Gradient.Stop] = []
        var highlightStops: [Gradient.Stop] = []
        troughStops.reserveCapacity(sampleCount + 1)
        crestStops.reserveCapacity(sampleCount + 1)
        highlightStops.reserveCapacity(sampleCount + 1)

        // Broad ambient concentric carrier swell (3.4 rings across the frame, moving outward).
        let carrierStrength = 0.40 + 0.34 * liveEnergy
        let carrierPhase = t * 0.46
        let troughGain = isDark ? 0.56 : 0.14
        let crestGain = isDark ? 0.34 : 0.44
        let highlightGain = isDark ? 0.16 : 0.0

        for i in 0...sampleCount {
            let u = Double(i) / Double(sampleCount)

            // Soft center glow taper so the hub behind the turntable never darkens harshly.
            let radialEnvelope = min(1.0, u / 0.09) * (1.0 - 0.18 * u)

            // 1. Continuous outward-traveling broad concentric water swell.
            var wave = sin((u * 3.4 - carrierPhase) * .pi * 2.0) * carrierStrength

            // 2. Superimpose real beat-triggered outward water ripples (crest + trailing trough).
            for r in activeRipples {
                let d = u - r.centerU
                // Only evaluate within support of the wave packet for speed.
                if abs(d) < 0.24 {
                    let crest = exp(-(d * d) / 0.0028)
                    let trail = d + 0.068
                    let trough = exp(-(trail * trail) / 0.0040)
                    wave += r.amp * (crest * 0.92 - trough * 0.72)
                }
            }

            wave *= radialEnvelope
            let clamped = max(-1.0, min(1.0, wave))
            let loc = CGFloat(u)

            if clamped < 0 {
                let tVal = -clamped
                // Smoothly sculpt deeper shaded rings between luminous crests.
                troughStops.append(.init(color: Color.black.opacity(tVal * troughGain), location: loc))
                crestStops.append(.init(color: .clear, location: loc))
                highlightStops.append(.init(color: .clear, location: loc))
            } else {
                troughStops.append(.init(color: .clear, location: loc))
                crestStops.append(.init(color: Color.white.opacity(clamped * crestGain), location: loc))
                let peak = max(0, (clamped - 0.32) / 0.68)
                highlightStops.append(.init(color: Color.white.opacity(peak * peak * highlightGain), location: loc))
            }
        }

        return WaveStopSet(troughs: troughStops, crests: crestStops, highlights: highlightStops)
    }
}

// MARK: - Progress (isolated so 5 Hz clock ticks do not rebuild the whole page)

private struct NowPlayingProgressBlock: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        let elapsed = elapsedTime
        let duration = displayDuration
        VStack(spacing: 1) {
            Scrubber(value: elapsed, duration: duration) { seconds in
                model.seek(to: seconds)
            }
            ZStack {
                HStack(spacing: 0) {
                    Text(Fmt.seconds(elapsed))
                    Spacer(minLength: 8)
                    Text("-" + Fmt.seconds(max(0, duration - elapsed)))
                }
                Text(qualityLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: 220)
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.auraSecondary)
        }
    }

    private var elapsedTime: Double {
        model.engine.itemKey == track.key ? model.engine.currentTime : 0
    }

    private var displayDuration: Double {
        if model.engine.itemKey == track.key && model.engine.duration > 0 {
            return model.engine.duration
        }
        if let resolved = model.resolved, resolved.track.key == track.key {
            return Double(resolved.durationMs) / 1000.0
        }
        return track.durationSeconds
    }

    private var qualityLabel: String {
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
                .foregroundStyle(active ? activeColor : Color.auraText.opacity(hovering ? 1.0 : 0.88))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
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
            .foregroundStyle(Color.auraText.opacity(hovering ? 1.0 : 0.88))
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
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
                        .fill(Color.primary.opacity(0.07))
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
                .overlay(Color.auraSeparator)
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
        .background(Color.auraPopoverBg)
    }
}
