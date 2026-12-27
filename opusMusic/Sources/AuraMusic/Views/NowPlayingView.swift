#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import SwiftUI

/// Authentic macOS 26 / iPadOS 26 / iOS 26 Apple Music Now Playing screen.
///
/// Desktop / Regular iPad layout mirrors Apple Music 26:
/// - Top-left unified Liquid Glass capsule: Close (×) + Fullscreen toggle
/// - Top-right unified Liquid Glass capsule: AirPlay + Volume slider + Speaker mute
/// - Bottom-right unified Liquid Glass capsule: Lyrics toggle + Playing Next Queue toggle
/// - Left column: Living album artwork, title/clickable artist + frosted Favorite/More,
///   expanding glass scrubber + audiophile quality tier badge (标准/高品/无损/Hi-Res),
///   and unified transport row (mutually exclusive Shuffle & Repeat)
/// - Right column: Luminous white AMLL word-by-word lyrics OR native translucent Playing Next queue
/// - Lyrics hidden: Centered LP sleeve + translucent spinning vinyl + tonearm + beat ripples
struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let artworkNamespace: Namespace.ID

    @AuraState private var showsOutputPopover = false
    @AuraState private var backdropImage: PlatformImage? = nil
    @AuraState private var backdropLoadedKey: String = ""
    @AuraState private var isImmersiveIdle = false
    @AuraState private var manualImmersiveActive = false
    private enum DismissDragAxis {
        case undecided
        case active
        case ignored
    }

    @AuraState private var idleHideTask: Task<Void, Never>? = nil
    @AuraState private var activityMonitor: Any? = nil
    @AuraState private var compactVinylMode = false
    @AuraState private var dragDismissOffset: CGFloat = 0
    @AuraState private var dismissDragAxis: DismissDragAxis = .undecided
    @AuraState private var dismissDragStartY: CGFloat = 0
    @AuraState private var isDismissingBySwipe = false
    @AuraState private var compactFullHeight: CGFloat = 900

    private var track: Track? { model.currentTrack }

    private var canAutoHideChrome: Bool {
#if os(macOS)
        settings.immersiveFullScreenEnabled
            && model.isFullScreen
            && model.isNowPlayingPresented
            && !showsOutputPopover
            && !model.isQueuePresented
            && !model.isImportPresented
            && !model.isAccountSheetPresented
#else
        settings.immersiveFullScreenEnabled
            && model.isNowPlayingPresented
            && !showsOutputPopover
            && !model.isQueuePresented
            && !model.isImportPresented
            && !model.isAccountSheetPresented
            && model.engine.isPlaying
#endif
    }

    private var chromeHidden: Bool {
#if os(iOS)
        isImmersiveIdle && (canAutoHideChrome || manualImmersiveActive)
#else
        canAutoHideChrome && isImmersiveIdle
#endif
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
        let playingNow = track.map { model.isPlaying($0) } ?? false

        ZStack {
            ArtworkBackdrop(image: shownBackdrop, isPlaying: playingNow)
                .id(artworkKey)
                .transition(.opacity)
                .allowsHitTesting(false)

            if !model.showsLyrics && !model.isQueuePresented && settings.beatRipplesEnabled {
                BeatRippleBackground(track: track, centeredImmersive: chromeHidden)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            GeometryReader { geo in
                let isWideDesktop = geo.size.width >= 820
                let fullHeight = max(1, geo.size.height)

                ZStack {
                    // Main player canvas respects real hardware safe area automatically.
                    VStack(spacing: 0) {
                        if !isWideDesktop {
                            compactTopGrabber
#if os(iOS)
                                .gesture(verticalDismissGesture(fullHeight: fullHeight))
#endif
                        }
                        if let track {
                            playerBody(track, backdrop: shownBackdrop, in: geo.size, isWideDesktop: isWideDesktop)
                        } else {
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.top, isWideDesktop ? 52 : 0)

                    // macOS 26 / iPadOS 26 Apple Music floating Liquid Glass corner capsules
                    if isWideDesktop {
                        desktopCornerCapsules
                            .opacity(chromeHidden ? 0 : 1)
                            .allowsHitTesting(!chromeHidden)
                    }
                }
                .frame(width: geo.size.width, height: fullHeight)
                .onAppear {
                    compactFullHeight = fullHeight
                }
                .onChange(of: fullHeight) { _, newValue in
                    compactFullHeight = newValue
                }
#if os(iOS)
                .contentShape(Rectangle())
                .onTapGesture { handleBackgroundTap() }
                .gesture(
                    verticalDismissGesture(fullHeight: fullHeight),
                    isEnabled: !isWideDesktop && !model.showsLyrics && !model.isQueuePresented
                )
                .overlay {
                    if chromeHidden {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { noteImmersiveActivity() }
                    }
                }
#endif
            }
        }
        .modifier(SwipeDismissMaskModifier(cornerRadius: dragDismissOffset > 0.5 ? min(48, 28 + dragDismissOffset * 0.12) : 0))
        .offset(y: dragDismissOffset)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.45), value: artworkKey)
        .animation(.easeInOut(duration: 0.42), value: chromeHidden)
        .onAppear {
            dragDismissOffset = 0
            dismissDragAxis = .undecided
            dismissDragStartY = 0
            isDismissingBySwipe = false
            syncImmersiveMonitoring()
        }
        .onDisappear { stopImmersiveMonitoring(animated: false) }
        .onChange(of: canAutoHideChrome) { _, _ in syncImmersiveMonitoring() }
        .onChange(of: model.engine.isPlaying) { _, _ in syncImmersiveMonitoring() }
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
        idleHideTask?.cancel()
#if os(iOS)
        model.isNowPlayingPresented = false
#else
        withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) {
            model.isNowPlayingPresented = false
        }
#endif
    }

    private func handleBackgroundTap() {
#if os(iOS)
        if chromeHidden {
            noteImmersiveActivity()
        } else {
            toggleManualImmersive()
        }
#endif
    }

    private func toggleFullScreen() {
#if os(macOS)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              !(window is NSPanel), !window.isSheet else { return }
        window.toggleFullScreen(nil)
#endif
    }

    // MARK: - Fullscreen immersive auto-hide & touch toggle

    private func toggleManualImmersive() {
#if os(iOS)
        idleHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.35)) {
            if chromeHidden {
                isImmersiveIdle = false
                manualImmersiveActive = false
            } else {
                isImmersiveIdle = true
                manualImmersiveActive = true
            }
        }
        if !chromeHidden, canAutoHideChrome {
            scheduleImmersiveHide()
        }
#endif
    }

    private func noteImmersiveActivity() {
        if isImmersiveIdle || chromeHidden {
            withAnimation(.easeOut(duration: 0.25)) {
                isImmersiveIdle = false
                manualImmersiveActive = false
            }
        }
        if canAutoHideChrome {
            scheduleImmersiveHide()
        }
    }

    private func syncImmersiveMonitoring() {
        guard canAutoHideChrome else {
            if !manualImmersiveActive { stopImmersiveMonitoring() }
            return
        }
#if os(macOS)
        installActivityMonitorIfNeeded()
#endif
        scheduleImmersiveHide()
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
        idleHideTask?.cancel()
        guard canAutoHideChrome else { return }
#if os(iOS)
        let delayNs: UInt64 = 3_500_000_000
#else
        let delayNs: UInt64 = 3_000_000_000
#endif
        idleHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, canAutoHideChrome else { return }
            withAnimation(.easeInOut(duration: 0.5)) {
                isImmersiveIdle = true
                manualImmersiveActive = false
            }
#if os(macOS)
            if NSApp.isActive {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
#endif
        }
    }

    private func stopImmersiveMonitoring(animated: Bool = true) {
        idleHideTask?.cancel()
        idleHideTask = nil
#if os(macOS)
        if let activityMonitor {
            NSEvent.removeMonitor(activityMonitor)
            self.activityMonitor = nil
        }
#endif
        if isImmersiveIdle || manualImmersiveActive {
            if animated {
                withAnimation(.easeOut(duration: 0.22)) {
                    isImmersiveIdle = false
                    manualImmersiveActive = false
                }
            } else {
                isImmersiveIdle = false
                manualImmersiveActive = false
            }
        }
    }

    // MARK: - macOS 26 / iPadOS 26 Apple Music Corner Liquid Glass Capsules

    private var desktopCornerCapsules: some View {
        ZStack {
            // Top bar: Top-Left [× | ⛶] + Top-Right [AirPlay | Volume | 🔊]
            VStack {
                HStack(alignment: .center) {
                    // Top-Left Liquid Glass Capsule (next to macOS traffic lights)
                    HStack(spacing: 4) {
                        Button {
                            close()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .frame(width: 32, height: 30)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(settings.t("收起正在播放 (Esc)", "Close Now Playing (Esc)"))
#if os(macOS)
                        .keyboardShortcut(.escape, modifiers: [])
#endif

#if os(macOS)
                        Button {
                            toggleFullScreen()
                        } label: {
                            Image(systemName: model.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "rectangle.inset.bottomright.filled")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .frame(width: 32, height: 30)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(model.isFullScreen ? settings.t("退出全屏 (F)", "Exit Fullscreen (F)") : settings.t("进入全屏 (F)", "Enter Fullscreen (F)"))
#endif
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 36)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Spacer(minLength: 16)

                    // Top-Right Liquid Glass Capsule: [AirPlay | Volume Slider | Speaker]
                    HStack(spacing: 10) {
#if os(iOS)
                        AirPlayRoutePickerView(
                            tintColor: UIColor.white.withAlphaComponent(0.9),
                            activeTintColor: UIColor.white
                        )
                        .frame(width: 28, height: 28)
#else
                        Button {
                            showsOutputPopover.toggle()
                        } label: {
                            Image(systemName: "airplayaudio")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(settings.t("播放输出", "Audio Output"))
                        .popover(isPresented: $showsOutputPopover, arrowEdge: .bottom) {
                            OutputPopover()
                        }
#endif

                        AppleMusicCapsuleVolumeSlider()
                            .frame(width: 112)

                        Button {
                            model.engine.isMuted.toggle()
                        } label: {
                            let vol = model.engine.isMuted ? 0 : model.engine.volume
                            Image(systemName: vol <= 0.001 ? "speaker.slash.fill" : (vol < 0.35 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.90))
                                .frame(width: 26, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(model.engine.isMuted ? settings.t("取消静音", "Unmute") : settings.t("静音", "Mute"))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
#if os(macOS)
                .padding(.leading, 84)
                .padding(.trailing, 20)
                .padding(.top, 14)
#else
                .padding(.horizontal, 20)
                .padding(.top, 14)
#endif
                Spacer(minLength: 0)
            }

            // Bottom-Right Liquid Glass Capsule: [Lyrics | Playing Next Queue]
            VStack {
                Spacer(minLength: 0)
                HStack {
                    Spacer(minLength: 0)
                    let lyricsActive = model.showsLyrics && !model.isQueuePresented
                    let queueActive = model.isQueuePresented
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                if model.isQueuePresented {
                                    model.isQueuePresented = false
                                    model.showsLyrics = true
                                } else {
                                    model.showsLyrics.toggle()
                                }
                            }
                        } label: {
                            Image(systemName: lyricsActive ? "quote.bubble.fill" : "quote.bubble")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(lyricsActive ? Color.black.opacity(0.88) : Color.white.opacity(0.84))
                                .frame(width: 34, height: 32)
                                .background(
                                    Circle()
                                        .fill(lyricsActive ? Color.white.opacity(0.92) : Color.clear)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(lyricsActive ? settings.t("隐藏歌词（黑胶视图）", "Hide Lyrics (Vinyl View)") : settings.t("显示动态歌词", "Show Lyrics"))

                        Button {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                model.isQueuePresented.toggle()
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(queueActive ? Color.black.opacity(0.88) : Color.white.opacity(0.84))
                                .frame(width: 34, height: 32)
                                .background(
                                    Circle()
                                        .fill(queueActive ? Color.white.opacity(0.92) : Color.clear)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("q", modifiers: [.command, .option])
                        .help(settings.t("待播清单", "Playing Next"))
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 40)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                .padding(.trailing, 20)
                .padding(.bottom, 18)
            }
        }
    }

    // MARK: - iOS Compact Top Grabber & Interactive Swipe-Down Dismiss

#if os(iOS)
    private func verticalDismissGesture(fullHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                guard !isDismissingBySwipe else { return }
                let t = value.translation
                if dismissDragAxis == .undecided {
                    guard hypot(t.width, t.height) >= 10 else { return }
                    if t.height > 0 && t.height > abs(t.width) * 1.35 {
                        dismissDragAxis = .active
                        dismissDragStartY = t.height
                    } else {
                        dismissDragAxis = .ignored
                        return
                    }
                }
                guard dismissDragAxis == .active else { return }
                dragDismissOffset = max(0, t.height - dismissDragStartY)
            }
            .onEnded { value in
                defer {
                    dismissDragAxis = .undecided
                    dismissDragStartY = 0
                }
                guard dismissDragAxis == .active, !isDismissingBySwipe else { return }
                if dragDismissOffset > 110 || value.predictedEndTranslation.height > 280 {
                    isDismissingBySwipe = true
                    idleHideTask?.cancel()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.96)) {
                        dragDismissOffset = fullHeight + 80
                    } completion: {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            model.isNowPlayingPresented = false
                        }
                    }
                } else {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        dragDismissOffset = 0
                    }
                }
            }
    }
#endif

    private var compactTopGrabber: some View {
        VStack(spacing: 4) {
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.42))
                .frame(width: 40, height: 5)
                .padding(.vertical, 11)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { close() }
        .opacity(chromeHidden ? 0 : 1)
    }

    // MARK: - Responsive Layouts

    @ViewBuilder
    private func playerBody(_ track: Track, backdrop: PlatformImage?, in size: CGSize, isWideDesktop: Bool) -> some View {
        let contentHeight = max(260, size.height - (isWideDesktop ? 76 : 36))
        if !isWideDesktop {
            compactPortraitBody(track, backdrop: backdrop, in: size, contentHeight: contentHeight)
        } else if model.showsLyrics || model.isQueuePresented {
            // macOS 26 / iPadOS 26 Symmetric Two-Column Layout (matching Apple Music 26 desktop):
            // Left: Artwork + Title/Artist + Scrubber/Quality + Single Transport Row
            // Right: Luminous AMLL Lyrics OR Native Translucent Playing Next Queue
            let outerPad = min(max(48, size.width * 0.065), 110)
            let gutter = min(max(56, size.width * 0.06), 112)
            let available = max(0, size.width - outerPad * 2 - gutter)
            let leftColumnWidth = max(340, min(440, available * 0.42))
            let rightColumnWidth = max(360, min(680, available - leftColumnWidth))
            let artworkSize = max(220, min(leftColumnWidth - 16, contentHeight - 230, 420))
            let usableLyricWidth = max(300, rightColumnWidth - 28)
            let lyricsFontSize = min(38, max(30, ((usableLyricWidth / 16.4) / 2).rounded() * 2))

            HStack(alignment: .center, spacing: gutter) {
                desktopPlayerColumn(track, artworkSize: artworkSize, columnWidth: leftColumnWidth)

                ZStack {
                    if model.isQueuePresented {
                        NowPlayingInlineQueueView()
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    } else {
                        LyricsPanel(track: track, fontSize: lyricsFontSize, forceDarkStyle: true)
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0.0),
                                        .init(color: .white, location: 0.09),
                                        .init(color: .white, location: 0.88),
                                        .init(color: .clear, location: 1.0),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .transition(.opacity)
                    }
                }
                .frame(width: rightColumnWidth, height: contentHeight)
                .animation(.spring(response: 0.36, dampingFraction: 0.86), value: model.isQueuePresented)
            }
            .padding(.horizontal, outerPad)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.24), value: model.showsLyrics)
        } else {
            // Centered LP Sleeve + Translucent Vinyl + Tonearm + Beat Ripples
            let maxHeroWidth = min(size.width - 140, 860)
            let artworkSize = max(210, min(maxHeroWidth / 1.84, contentHeight - 224, 410))
            let discSize = artworkSize * 0.94
            let peek = discSize * 0.85
            let heroWidth = artworkSize + peek
            let controlsWidth = min(460, max(artworkSize, heroWidth * 0.68))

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
                .offset(y: chromeHidden ? 84 : 0)

                Group {
                    titleRow(track)
                        .frame(width: controlsWidth)
                        .padding(.top, 24)
                    NowPlayingProgressBlock(track: track)
                        .frame(width: controlsWidth)
                        .padding(.top, 14)
                    transportRow(track)
                        .padding(.top, 16)
                }
                .opacity(chromeHidden ? 0 : 1)
                .allowsHitTesting(!chromeHidden)
            }
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    private func desktopPlayerColumn(_ track: Track, artworkSize: CGFloat, columnWidth: CGFloat) -> some View {
        let contentWidth = min(columnWidth, max(artworkSize, 340))
        return VStack(spacing: 0) {
            Group {
                artworkView(track, size: artworkSize)
                titleRow(track)
                    .frame(width: contentWidth)
                    .padding(.top, 22)
            }
            .offset(y: chromeHidden ? 48 : 0)

            Group {
                NowPlayingProgressBlock(track: track)
                    .frame(width: contentWidth)
                    .padding(.top, 14)
                transportRow(track)
                    .padding(.top, 18)
            }
            .opacity(chromeHidden ? 0 : 1)
            .allowsHitTesting(!chromeHidden)
        }
        .frame(width: columnWidth)
    }

    /// Compact iPhone Portrait Layout (iOS 26 Apple Music).
    @ViewBuilder
    private func compactPortraitBody(
        _ track: Track,
        backdrop: PlatformImage?,
        in size: CGSize,
        contentHeight: CGFloat
    ) -> some View {
        let sidePad: CGFloat = size.width < 430 ? 24 : 42
        let controlsWidth = max(250, min(520, size.width - sidePad * 2))

        if model.isQueuePresented {
            VStack(spacing: 0) {
                compactHeaderRow(track, width: controlsWidth)
                    .padding(.top, 4)
                    .opacity(chromeHidden ? 0 : 1)
                    .allowsHitTesting(!chromeHidden)
                NowPlayingInlineQueueView()
                    .frame(maxWidth: controlsWidth + 16, maxHeight: .infinity)
                    .padding(.vertical, 10)
                Group {
                    compactTransportRow(track)
                        .padding(.top, 4)
                    compactVolumeRow
                        .frame(width: controlsWidth)
                        .padding(.top, 10)
                    compactBottomActions(track)
                        .padding(.top, 10)
                }
                .opacity(chromeHidden ? 0 : 1)
                .allowsHitTesting(!chromeHidden)
            }
            .padding(.horizontal, sidePad)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.showsLyrics {
            let lyricsFontSize: CGFloat = size.width < 430 ? 25 : 30
            VStack(spacing: 0) {
                if !chromeHidden {
                    compactHeaderRow(track, width: controlsWidth)
                        .padding(.top, 4)
                        .transition(.opacity)
                }

                LyricsPanel(track: track, fontSize: lyricsFontSize, forceDarkStyle: true)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white, location: 0.08),
                                .init(color: .white, location: 0.88),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(maxWidth: controlsWidth + 16, maxHeight: .infinity)
                    .padding(.vertical, 6)

                if !chromeHidden {
                    Group {
                        NowPlayingProgressBlock(track: track)
                            .frame(width: controlsWidth)
                        compactTransportRow(track)
                            .padding(.top, 10)
                        compactVolumeRow
                            .frame(width: controlsWidth)
                            .padding(.top, 10)
                        compactBottomActions(track)
                            .padding(.top, 10)
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, sidePad)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let maxHeroWidth = max(240, size.width - sidePad * 2)
            let coverSize = min(controlsWidth, max(240, contentHeight * 0.48))
            let sleeveSize = max(144, min(maxHeroWidth / 1.80, contentHeight - 300, 286))
            let discSize = sleeveSize * 0.94
            let heroWidth = sleeveSize + discSize * 0.85

            VStack(spacing: 0) {
                Spacer(minLength: 8)
                Group {
                    if compactVinylMode {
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
                    } else {
                        compactArtworkHero(track, size: coverSize)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { handleBackgroundTap() }
                .scaleEffect(chromeHidden ? 1.05 : 1.0)
                .offset(y: chromeHidden ? 28 : 0)

                Spacer(minLength: 18)

                Group {
                    titleRow(track, bareActions: true)
                        .frame(width: controlsWidth)
                    NowPlayingProgressBlock(track: track)
                        .frame(width: controlsWidth)
                        .padding(.top, 16)
                    compactTransportRow(track)
                        .padding(.top, 18)
                    compactVolumeRow
                        .frame(width: controlsWidth)
                        .padding(.top, 14)
                    compactBottomActions(track)
                        .padding(.top, 14)
                }
                .opacity(chromeHidden ? 0 : 1)
                .allowsHitTesting(!chromeHidden)
            }
            .padding(.horizontal, sidePad)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func compactArtworkHero(_ track: Track, size: CGFloat) -> some View {
        let radius: CGFloat = 14
        let playing = model.isPlaying(track)
        return ArtworkView(track: track, size: size, cornerRadius: radius, shadow: false)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
                    .allowsHitTesting(false)
            )
            .shadow(
                color: Color.black.opacity(playing ? 0.44 : 0.24),
                radius: playing ? 30 : 14,
                x: 0,
                y: playing ? 16 : 8
            )
            .scaleEffect(playing ? 1.0 : 0.86)
            .animation(.spring(response: 0.48, dampingFraction: 0.78), value: playing)
            .overlay(alignment: .center) {
                if model.isResolving {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.black.opacity(0.38))
                        ProgressView()
                            .controlSize(.regular)
                            .tint(Color.white)
                    }
                }
            }
            .frame(width: size, height: size)
    }

    private func compactHeaderRow(_ track: Track, width: CGFloat) -> some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, size: 52, cornerRadius: 9, shadow: true)
            titleRow(track, compactHeader: true, bareActions: true)
        }
        .frame(width: width)
        .contentShape(Rectangle())
#if os(iOS)
        .gesture(verticalDismissGesture(fullHeight: compactFullHeight))
#endif
    }

    // MARK: - Living Album Artwork

    private func artworkView(_ track: Track, size: CGFloat) -> some View {
        let radius = min(18, size * 0.045)
        let playing = model.isPlaying(track)
        return ArtworkView(track: track, size: size, cornerRadius: radius, shadow: false)
            .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                    .allowsHitTesting(false)
            )
            .shadow(
                color: Color.black.opacity(playing ? 0.46 : 0.28),
                radius: playing ? 34 : 18,
                x: 0,
                y: playing ? 16 : 9
            )
            .scaleEffect(playing ? 1.0 : 0.90)
            .animation(.spring(response: 0.50, dampingFraction: 0.80), value: playing)
            .overlay(alignment: .center) {
                if model.isResolving {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.black.opacity(0.42))
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                                .tint(Color.white)
                            Text(settings.t("正在加载音频…", "Loading audio…"))
                                .font(.aura(12.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.90))
                        }
                    }
                }
            }
            .frame(width: size, height: size)
    }

    // MARK: - Title Row

    private func titleRow(_ track: Track, compactHeader: Bool = false, bareActions: Bool = false) -> some View {
        let favorite = model.isFavorite(track)
        let primaryArtist = track.artist
            .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? track.artist

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(track.title)
                    .font(.system(size: compactHeader ? 17.5 : 22, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)

                Button {
                    guard !primaryArtist.isEmpty else { return }
                    close()
                    model.navigate(to: .artist(primaryArtist))
                } label: {
                    Text(track.artist.isEmpty ? settings.t("未知艺人", "Unknown Artist") : track.artist)
                        .font(.system(size: compactHeader ? 14.5 : 17.5, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .buttonStyle(.plain)
                .disabled(primaryArtist.isEmpty)
            }

            Spacer(minLength: 8)

            HStack(spacing: bareActions ? 6 : 10) {
                FavoriteStarButton(
                    isFavorite: favorite,
                    style: bareActions ? .bareDark : .darkCircle,
                    size: 32,
                    helpText: favorite ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite")
                ) {
                    noteImmersiveActivity()
                    model.toggleFavorite(track)
                }
                .keyboardShortcut("l", modifiers: .command)

                Menu {
                    Button {
                        model.toggleFavorite(track)
                    } label: {
                        Label(
                            favorite ? settings.t("取消喜爱", "Remove Favorite") : settings.t("喜爱歌曲", "Favorite"),
                            systemImage: favorite ? "star.slash" : "star"
                        )
                    }
                    if bareActions && !model.showsLyrics {
                        Button {
                            withAnimation(.easeInOut(duration: 0.24)) {
                                compactVinylMode.toggle()
                            }
                        } label: {
                            Label(
                                compactVinylMode ? settings.t("切换专辑封面视图", "Album Cover View") : settings.t("切换黑胶唱片视图", "Vinyl Record View"),
                                systemImage: compactVinylMode ? "square.fill" : "opticaldisc"
                            )
                        }
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            model.isQueuePresented = false
                            model.showsLyrics.toggle()
                        }
                    } label: {
                        Label(
                            model.showsLyrics ? settings.t("切换封面视图", "Switch to Cover View") : settings.t("显示动态歌词", "Show Lyrics"),
                            systemImage: "quote.bubble"
                        )
                    }
                    Button {
                        model.playNext(track)
                    } label: {
                        Label(settings.t("下一首播放", "Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                    Divider()
                    if !primaryArtist.isEmpty {
                        Button {
                            close()
                            model.navigate(to: .artist(primaryArtist))
                        } label: {
                            Label(settings.t("前往艺人：\(primaryArtist)", "Go to Artist: \(primaryArtist)"), systemImage: "music.mic")
                        }
                    }
                    if !track.album.isEmpty {
                        Button {
                            close()
                            model.navigate(to: .album(track.album, primaryArtist))
                        } label: {
                            Label(settings.t("前往专辑：\(track.album)", "Go to Album: \(track.album)"), systemImage: "square.stack")
                        }
                    }
                    Divider()
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            model.isQueuePresented.toggle()
                        }
                    } label: {
                        Label(settings.t("待播清单", "Playing Next"), systemImage: "list.bullet")
                    }
                } label: {
                    MoreGlyphLabel(bare: bareActions)
                }
                .platformPlainMenuStyle()
                .help(settings.t("更多操作", "More"))
            }
            .opacity(chromeHidden ? 0 : 1)
            .allowsHitTesting(!chromeHidden)
        }
    }

    // MARK: - Unified Transport Row (Mutually Exclusive Shuffle & Repeat)

    private func transportRow(_ track: Track, compact: Bool = false) -> some View {
        let sideSize: CGFloat = compact ? 38 : 42
        let skipSize: CGFloat = compact ? 54 : 62
        let playSize: CGFloat = compact ? 66 : 74
        let repeatActive = !model.queue.shuffle && model.queue.repeatMode != "off"

        return HStack(spacing: compact ? 8 : 14) {
            NowPlayingGlyphButton(
                symbol: "shuffle",
                size: sideSize,
                symbolSize: compact ? 14 : 15,
                active: model.queue.shuffle,
                activePill: true,
                help: model.queue.shuffle ? settings.t("关闭随机播放", "Shuffle Off") : settings.t("随机播放", "Shuffle")
            ) {
                model.toggleShuffle()
            }

            NowPlayingGlyphButton(
                symbol: "backward.fill",
                size: skipSize,
                symbolSize: compact ? 23 : 26,
                help: settings.t("上一首", "Previous")
            ) {
                model.previous()
            }

            Group {
                if model.pendingTrackKey == track.key && !model.engine.isPlaying {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.white)
                        .frame(width: playSize, height: 60)
                } else {
                    NowPlayingGlyphButton(
                        symbol: model.isPlaying(track) ? "pause.fill" : "play.fill",
                        size: playSize,
                        symbolSize: compact ? 34 : 38,
                        weight: .bold,
                        help: model.engine.isPlaying ? settings.t("暂停", "Pause") : settings.t("播放", "Play")
                    ) {
                        model.togglePlayPause()
                    }
                }
            }
            .frame(width: playSize, height: 60)

            NowPlayingGlyphButton(
                symbol: "forward.fill",
                size: skipSize,
                symbolSize: compact ? 23 : 26,
                help: settings.t("下一首", "Next")
            ) {
                model.next()
            }

            NowPlayingGlyphButton(
                symbol: model.queue.repeatMode == "one" ? "repeat.1" : "repeat",
                size: sideSize,
                symbolSize: compact ? 14 : 15,
                active: repeatActive,
                activePill: true,
                help: settings.t("切换循环模式", "Repeat Mode")
            ) {
                model.cycleRepeat()
            }
        }
        .frame(height: 60)
    }

    // MARK: - iOS Compact 3-Button Transport & Volume Row

    private func compactTransportRow(_ track: Track) -> some View {
        HStack(spacing: 42) {
            NowPlayingGlyphButton(
                symbol: "backward.fill",
                size: 52,
                symbolSize: 28,
                help: settings.t("上一首", "Previous")
            ) {
                noteImmersiveActivity()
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
                        size: 64,
                        symbolSize: 40,
                        weight: .bold,
                        help: model.engine.isPlaying ? settings.t("暂停", "Pause") : settings.t("播放", "Play")
                    ) {
                        noteImmersiveActivity()
                        model.togglePlayPause()
                    }
                }
            }
            .frame(width: 64, height: 60)

            NowPlayingGlyphButton(
                symbol: "forward.fill",
                size: 52,
                symbolSize: 28,
                help: settings.t("下一首", "Next")
            ) {
                noteImmersiveActivity()
                model.next()
            }
        }
        .frame(height: 60)
    }

    private var compactVolumeRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.62))
            AppleMusicCapsuleVolumeSlider()
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.62))
        }
        .frame(height: 24)
    }

    // MARK: - iOS Compact Bottom Mode Trio

    private func compactBottomActions(_ track: Track) -> some View {
        let lyricsHighlighted = model.showsLyrics && !model.isQueuePresented
        let queueHighlighted = model.isQueuePresented
        let hasActivePlayMode = model.queue.shuffle || model.queue.repeatMode != "off"
        return HStack(spacing: 42) {
            AppleMusicModeToggleButton(
                symbol: lyricsHighlighted ? "quote.bubble.fill" : "quote.bubble",
                active: lyricsHighlighted,
                help: lyricsHighlighted ? settings.t("切换封面视图", "Cover View") : settings.t("显示歌词", "Lyrics")
            ) {
                noteImmersiveActivity()
                withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                    if model.isQueuePresented {
                        model.isQueuePresented = false
                        model.showsLyrics = true
                    } else {
                        model.showsLyrics.toggle()
                    }
                }
            }

#if os(iOS)
            AirPlayRoutePickerView(
                tintColor: UIColor.white.withAlphaComponent(0.76),
                activeTintColor: UIColor.white
            )
            .frame(width: 40, height: 40)
#else
            AppleMusicModeToggleButton(
                symbol: "airplayaudio",
                active: showsOutputPopover,
                help: settings.t("播放输出", "Audio Output")
            ) {
                showsOutputPopover.toggle()
            }
            .popover(isPresented: $showsOutputPopover, arrowEdge: .bottom) {
                OutputPopover()
            }
#endif

            ZStack(alignment: .bottom) {
                AppleMusicModeToggleButton(
                    symbol: "list.bullet",
                    active: queueHighlighted,
                    help: settings.t("待播清单", "Playing Next")
                ) {
                    noteImmersiveActivity()
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                        model.isQueuePresented.toggle()
                    }
                }
                if hasActivePlayMode && !queueHighlighted {
                    Circle()
                        .fill(Color.white.opacity(0.86))
                        .frame(width: 4, height: 4)
                        .offset(y: 4)
                }
            }
        }
        .frame(height: 40)
    }
}

// MARK: - Top-Right Capsule Volume Slider (macOS 26 Apple Music Style)

private struct AppleMusicCapsuleVolumeSlider: View {
    @Environment(AppModel.self) private var model
    @AuraState private var dragging = false
    @AuraState private var dragFraction: Double = 0

    private var shownFraction: Double {
        if dragging { return dragFraction }
        return model.engine.isMuted ? 0 : min(max(model.engine.volume, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let trackH: CGFloat = dragging ? 6 : 4
            let knobW: CGFloat = dragging ? 20 : 18
            let knobH: CGFloat = dragging ? 13 : 11
            let x = max(knobW / 2, min(w - knobW / 2, w * shownFraction))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.26))
                    .frame(width: w, height: trackH)
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: max(0, x), height: trackH)
                Capsule(style: .continuous)
                    .fill(Color.white)
                    .frame(width: knobW, height: knobH)
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                    .offset(x: x - knobW / 2)
            }
            .frame(width: w, height: geo.size.height)
            .contentShape(Rectangle())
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
        .frame(height: 24)
        .animation(.easeOut(duration: 0.14), value: dragging)
    }
}

// MARK: - Native Inline "待播清单" (Playing Next) inside Now Playing

private struct NowPlayingInlineQueueView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let repeatActive = !model.queue.shuffle && model.queue.repeatMode != "off"
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t("待播清单", "Playing Next"))
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color.white)
                    Text(settings.t(
                        "共 \(model.queue.total) 首 · \(model.queue.upNext.count) 首待播",
                        "\(model.queue.total) total · \(model.queue.upNext.count) up next"
                    ))
                    .font(.aura(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.60))
                }
                Spacer()

                Button {
                    model.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(model.queue.shuffle ? Color.black.opacity(0.88) : Color.white.opacity(0.86))
                        .frame(width: 34, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(model.queue.shuffle ? Color.white.opacity(0.90) : Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .help(settings.t("随机播放", "Shuffle"))

                Button {
                    model.cycleRepeat()
                } label: {
                    Image(systemName: model.queue.repeatMode == "one" ? "repeat.1" : "repeat")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(repeatActive ? Color.black.opacity(0.88) : Color.white.opacity(0.86))
                        .frame(width: 34, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(repeatActive ? Color.white.opacity(0.90) : Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .help(settings.t("循环模式", "Repeat"))

                if !model.queue.upNext.isEmpty {
                    Button {
                        model.clearQueue()
                    } label: {
                        Text(settings.t("清除", "Clear"))
                            .font(.aura(12.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.7)

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if model.queue.upNext.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 28, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.45))
                            Text(settings.t("接下来没有更多歌曲", "No Upcoming Songs"))
                                .font(.aura(14, .semibold))
                                .foregroundStyle(Color.white.opacity(0.76))
                            Text(settings.t("在歌单或搜索中点击歌曲即可加入队列", "Play from a playlist or search to fill your queue"))
                                .font(.aura(12))
                                .foregroundStyle(Color.white.opacity(0.50))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    } else {
                        ForEach(Array(model.queue.upNext.enumerated()), id: \.offset) { pos, track in
                            InlineQueueTrackRow(
                                track: track,
                                position: pos,
                                trackIndex: model.queue.upNextIndices[pos]
                            )
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .padding(.vertical, 8)
    }
}

private struct InlineQueueTrackRow: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let track: Track
    let position: Int
    let trackIndex: Int

    @AuraState private var hovering = false
    @AuraState private var targeted = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, size: 46, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.aura(14, .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                    .font(.aura(12.5))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if hovering {
                Button {
                    model.removeQueueTrack(at: trackIndex)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.white.opacity(0.78))
                }
                .buttonStyle(.plain)
                .help(settings.t("从队列移除", "Remove"))
            } else {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.36))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(targeted ? Color.white.opacity(0.24) : Color.white.opacity(hovering ? 0.12 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.jumpToQueueTrack(trackIndex)
        }
        .onHover { hovering = $0 }
        .draggable("\(position)")
        .dropDestination(for: String.self) { items, _ in
            guard let first = items.first, let from = Int(first), from != position else { return false }
            withAnimation(.easeInOut(duration: 0.2)) {
                model.moveUpcoming(from: from, to: position)
            }
            return true
        } isTargeted: { targeted = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

// MARK: - Apple Music Expanding Thumb-less Scrubber

private struct AppleMusicPillBar: View {
    let fraction: Double
    var restingHeight: CGFloat = 7
    var activeHeight: CGFloat = 11
    let onDragChanged: (Double) -> Void
    let onDragEnded: (Double) -> Void

    @AuraState private var hovering = false
    @AuraState private var dragging = false
    @AuraState private var dragFraction: Double = 0

    private var shownFraction: Double {
        dragging ? dragFraction : min(max(fraction, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = (dragging || hovering) ? activeHeight : restingHeight
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(dragging ? 0.30 : 0.22))
                    .frame(width: w, height: h)
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(dragging ? 1.0 : 0.88))
                    .frame(width: max(0, w * shownFraction), height: h)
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
                        onDragChanged(f)
                    }
                    .onEnded { value in
                        let f = min(max(value.location.x / w, 0), 1)
                        dragging = false
                        onDragEnded(f)
                    }
            )
        }
        .frame(height: 20)
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: dragging)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Skeuomorphic Translucent Vinyl + Sleeve + Tonearm

private struct VinylSleeveHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    private var shouldSpin: Bool { isPlaying && !reduceMotion }
    private var currentPeek: CGFloat { discSize * 0.85 }

    var body: some View {
        let radius = min(8, sleeveSize * 0.022)
        let sleeveOffset = -currentPeek / 2
        let vinylOffset = (sleeveSize + currentPeek - discSize) / 2

        ZStack {
            vinylAssembly(relSleeveRight: discSize / 2 - currentPeek)
                .frame(width: discSize, height: discSize)
                .offset(x: vinylOffset)
                .shadow(color: Color.black.opacity(0.52), radius: 26, x: 4, y: 12)

            VinylTonearm(discSize: discSize, isPlaying: isPlaying)
                .frame(width: discSize, height: discSize)
                .offset(x: vinylOffset)
                .allowsHitTesting(false)

            ZStack {
                ArtworkView(track: track, size: sleeveSize, cornerRadius: radius, shadow: false)
                    .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)

                HStack(spacing: 0) {
                    Color.clear.frame(width: max(6, sleeveSize * 0.022))
                    Rectangle().fill(Color.black.opacity(0.24)).frame(width: 1)
                    Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1)
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, Color.black.opacity(0.20)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 8)
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0.05), Color.black.opacity(0.28)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)

                if isResolving {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color.black.opacity(0.42))
                        ProgressView().controlSize(.regular).tint(Color.white)
                    }
                }
            }
            .frame(width: sleeveSize, height: sleeveSize)
            .shadow(color: Color.black.opacity(0.56), radius: 28, x: 8, y: 14)
            .offset(x: sleeveOffset)
        }
        .onAppear {
            if shouldSpin && spinStartedAt == nil { spinStartedAt = Date() }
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
            translucentVinylBase
            TimelineView(.animation(paused: !shouldSpin)) { context in
                let angle = currentAngle(at: context.date)
                VinylRotatingOverlay(track: track, size: discSize)
                    .rotationEffect(.degrees(angle))
            }
            VinylSpecularSheen(size: discSize).allowsHitTesting(false)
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
                    .brightness(0.02)
            } else {
                ArtworkPalette.gradient(for: track.title.isEmpty ? track.id : track.title)
            }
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
            LinearGradient(
                colors: [Color.white.opacity(0.16), Color.clear, Color.black.opacity(0.22)],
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
                        ctx.stroke(Path(ellipseIn: rect), with: .color(Color.white.opacity(0.24)), lineWidth: 1.0)
                    } else {
                        let alpha = (i % 4 == 0) ? 0.14 : ((i % 2 == 0) ? 0.08 : 0.045)
                        ctx.stroke(Path(ellipseIn: rect), with: .color(Color.white.opacity(alpha)), lineWidth: 0.65)
                    }
                }
                for (ratio, alpha, width) in [(CGFloat(0.962), 0.24, 1.0), (CGFloat(0.415), 0.18, 0.8)] {
                    let r = maxR * ratio
                    ctx.stroke(
                        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                        with: .color(Color.white.opacity(alpha)),
                        lineWidth: width
                    )
                }
                let arcRadius = maxR * 0.378
                let stampFont = Font.system(size: max(6.0, size * 0.0185), weight: .semibold, design: .rounded)
                drawCurvedText("SIDE A   33⅓ RPM   STEREO", in: ctx, center: center, radius: arcRadius, centerAngleDeg: -102, angularStepDeg: 4.1, bottomArc: false, font: stampFont, color: Color.white.opacity(0.68))
                drawCurvedText("180G AUDIOPHILE PRESSING", in: ctx, center: center, radius: arcRadius, centerAngleDeg: 78, angularStepDeg: 4.2, bottomArc: true, font: stampFont, color: Color.white.opacity(0.64))
            }
            .frame(width: size, height: size)

            ZStack {
                Circle().fill(RadialGradient(colors: [Color.black.opacity(0.24), Color.black.opacity(0.40)], center: .center, startRadius: holeSize * 0.5, endRadius: labelSize * 0.5))
                Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1.0)
                Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7).frame(width: labelSize * 0.62, height: labelSize * 0.62)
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

            ZStack {
                Circle().fill(RadialGradient(colors: [Color(white: 0.06), Color(white: 0.18)], center: .topLeading, startRadius: 1, endRadius: holeSize * 0.6))
                Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.90), Color.white.opacity(0.45), Color.white.opacity(0.82)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(1.6, holeSize * 0.13))
            }
            .frame(width: holeSize, height: holeSize)
            .shadow(color: .black.opacity(0.42), radius: 3, y: 1)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .drawingGroup()
    }

    private func drawCurvedText(_ text: String, in ctx: GraphicsContext, center: CGPoint, radius: CGFloat, centerAngleDeg: Double, angularStepDeg: Double, bottomArc: Bool, font: Font, color: Color) {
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

private struct VinylSpecularSheen: View {
    let size: CGFloat

    var body: some View {
        let labelCutout = size * 0.345
        ZStack {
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
                    Circle().frame(width: labelCutout, height: labelCutout).blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            Circle()
                .strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.18), Color.white.opacity(0.45), Color.black.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: max(2.0, size * 0.0085)
                )
        }
        .frame(width: size, height: size)
    }
}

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
        let armAngle: Double = isPlaying ? 16.5 : -6.0

        ZStack {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.26), Color(white: 0.11), Color(white: 0.06)], center: .topLeading, startRadius: 2, endRadius: baseSize * 0.58))
                    .overlay(Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.36), Color.black.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.0))
                    .frame(width: baseSize, height: baseSize)
                    .shadow(color: .black.opacity(0.55), radius: 8, x: 2, y: 5)
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.32), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                    .frame(width: collarSize, height: collarSize)
            }
            .offset(x: pivotX, y: pivotY)

            ZStack {
                RoundedRectangle(cornerRadius: counterweightW * 0.28, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.10), Color(white: 0.36), Color(white: 0.16), Color(white: 0.07)], startPoint: .leading, endPoint: .trailing))
                    .overlay(VStack(spacing: counterweightH * 0.22) { Rectangle().fill(Color.white.opacity(0.30)).frame(height: 1); Rectangle().fill(Color.white.opacity(0.22)).frame(height: 0.8) }.padding(.horizontal, 1))
                    .overlay(RoundedRectangle(cornerRadius: counterweightW * 0.28, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
                    .frame(width: counterweightW, height: counterweightH)
                    .offset(y: -(collarSize * 0.55 + counterweightH * 0.42))

                Capsule(style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.56), Color(white: 0.96), Color(white: 0.72), Color(white: 0.34)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: tubeWidth, height: tubeLength)
                    .offset(y: tubeLength / 2)

                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.40), Color(white: 0.88), Color(white: 0.28)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: tubeWidth * 1.75, height: max(5, r * 0.036))
                    .offset(y: tubeLength - 1)

                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: headW * 0.76, y: headH * 0.42))
                        p.addQuadCurve(to: CGPoint(x: headW * 1.54, y: headH * 0.72), control: CGPoint(x: headW * 1.38, y: headH * 0.36))
                    }
                    .stroke(LinearGradient(colors: [Color(white: 0.88), Color(white: 0.48)], startPoint: .top, endPoint: .bottom), style: StrokeStyle(lineWidth: max(1.6, r * 0.011), lineCap: .round))
                    .frame(width: headW, height: headH)

                    RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                        .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.09), Color(white: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(RoundedRectangle(cornerRadius: 3.2, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7))
                        .overlay(alignment: .center) {
                            HStack(spacing: headW * 0.24) {
                                Circle().fill(Color.white.opacity(0.68)).frame(width: 2.3, height: 2.3)
                                Circle().fill(Color.white.opacity(0.68)).frame(width: 2.3, height: 2.3)
                            }
                            .offset(y: -headH * 0.12)
                        }
                        .frame(width: headW, height: headH)

                    if isPlaying {
                        Circle().fill(Color.white.opacity(0.82)).frame(width: 3.5, height: 3.5).blur(radius: 1.5).offset(y: headH * 0.50)
                    }
                }
                .rotationEffect(.degrees(14), anchor: .top)
                .offset(y: tubeLength + headH * 0.46)

                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.92), Color(white: 0.46), Color(white: 0.20)], center: .topLeading, startRadius: 1, endRadius: collarSize * 0.3))
                    .frame(width: max(7, collarSize * 0.36), height: max(7, collarSize * 0.36))
            }
            .shadow(color: .black.opacity(0.45), radius: 7, x: 5, y: 8)
            .rotationEffect(.degrees(armAngle), anchor: .center)
            .offset(x: pivotX, y: pivotY)
            .animation(.spring(response: 0.62, dampingFraction: 0.80), value: isPlaying)
        }
    }
}

// MARK: - Beat Ripple Background

private struct BeatRippleBackground: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track?
    var centeredImmersive: Bool = false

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

        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let origin = UnitPoint(x: 0.5, y: centeredImmersive ? 0.50 : 0.41)
            let maxRadius = hypot(w * 0.54, h * 0.64)

            TimelineView(.animation(paused: !shouldAnimate)) { _ in
                let mediaTime = engine.clockSnapshot().time
                let stops = Self.buildWaveStops(time: mediaTime, analysis: analysis, fallbackWaveform: waveform, fallbackDuration: trackDuration)
                ZStack {
                    RadialGradient(stops: stops.troughs, center: origin, startRadius: 0, endRadius: maxRadius)
                    RadialGradient(stops: stops.crests, center: origin, startRadius: 0, endRadius: maxRadius).blendMode(.softLight)
                    RadialGradient(stops: stops.highlights, center: origin, startRadius: 0, endRadius: maxRadius).blendMode(.plusLighter)
                }
                .drawingGroup()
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

    private static func buildWaveStops(time: Double, analysis: BeatAnalysis?, fallbackWaveform: [Float], fallbackDuration: Double) -> WaveStopSet {
        let sampleCount = 36
        let maxAge: Double = 3.2
        let t = max(0, time)
        let liveEnergy: Double = {
            if let analysis { return Double(analysis.energy(at: t)) }
            if !fallbackWaveform.isEmpty, fallbackDuration > 0 {
                let idx = min(fallbackWaveform.count - 1, max(0, Int((t / fallbackDuration) * Double(fallbackWaveform.count))))
                return Double(fallbackWaveform[idx])
            }
            return 0.45
        }()

        let recentSlice = analysis?.recentBeats(at: t, maxAge: maxAge) ?? []
        var activeRipples: [(centerU: Double, amp: Double)] = []
        activeRipples.reserveCapacity(12)
        if !recentSlice.isEmpty {
            for beat in recentSlice {
                let age = t - beat.time
                guard age >= 0, age <= maxAge else { continue }
                let p = age / maxAge
                let centerU = pow(p, 0.86) * 1.06
                let attack = min(1.0, p / 0.055)
                let decay = pow(max(0, 1.0 - p), 0.62)
                let amp = Double(beat.strength) * attack * decay
                if amp > 0.015 { activeRipples.append((centerU: centerU, amp: amp)) }
            }
        } else {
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

        let carrierStrength = 0.40 + 0.34 * liveEnergy
        let carrierPhase = t * 0.46

        for i in 0...sampleCount {
            let u = Double(i) / Double(sampleCount)
            let radialEnvelope = min(1.0, u / 0.09) * (1.0 - 0.18 * u)
            var wave = sin((u * 3.4 - carrierPhase) * .pi * 2.0) * carrierStrength
            for r in activeRipples {
                let d = u - r.centerU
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
                troughStops.append(.init(color: Color.black.opacity(-clamped * 0.56), location: loc))
                crestStops.append(.init(color: .clear, location: loc))
                highlightStops.append(.init(color: .clear, location: loc))
            } else {
                troughStops.append(.init(color: .clear, location: loc))
                crestStops.append(.init(color: Color.white.opacity(clamped * 0.34), location: loc))
                let peak = max(0, (clamped - 0.32) / 0.68)
                highlightStops.append(.init(color: Color.white.opacity(peak * peak * 0.16), location: loc))
            }
        }
        return WaveStopSet(troughs: troughStops, crests: crestStops, highlights: highlightStops)
    }
}

// MARK: - Apple Music Progress Block with Standard Audiophile Quality Tier Badge

private struct NowPlayingProgressBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let track: Track

    var body: some View {
        let elapsed = elapsedTime
        let duration = displayDuration
        let frac = duration > 0 ? min(max(elapsed / duration, 0), 1) : 0
        let resolvedForTrack = (model.resolved?.track.key == track.key) ? model.resolved : nil

        VStack(spacing: 4) {
            AppleMusicPillBar(
                fraction: frac,
                restingHeight: 7,
                activeHeight: 11,
                onDragChanged: { _ in },
                onDragEnded: { f in
                    model.seek(to: f * max(duration, 0))
                }
            )

            ZStack {
                HStack(spacing: 0) {
                    Text(Fmt.seconds(elapsed))
                    Spacer(minLength: 8)
                    Text("-" + Fmt.seconds(max(0, duration - elapsed)))
                }
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.62))

                // Standard Audiophile Quality Tier Pill: Hi-Res / 无损 / 高品 / 标准 / 流畅 / 试听
                HStack(spacing: 4) {
                    Image(systemName: (resolvedForTrack?.isHiResOrLossless ?? false) ? "waveform.badge.plus" : "waveform")
                        .font(.system(size: 9.5, weight: .bold))
                    Text(qualityTierText(resolved: resolvedForTrack))
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white.opacity(0.84))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.14))
                )
                .help(resolvedForTrack?.technicalSummary ?? "")
            }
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

    private func qualityTierText(resolved: ResolveResponse?) -> String {
        if model.pendingTrackKey == track.key {
            return settings.t("解析中…", "Loading…")
        }
        if let resolved {
            return resolved.qualityTierLabel(isEnglish: settings.isEnglish)
        }
        if model.playbackError != nil {
            return settings.t("暂不可用", "Unavailable")
        }
        if track.preview {
            return settings.t("试听", "Preview")
        }
        return settings.t("标准", "Standard")
    }
}

// MARK: - Buttons & Popover

private struct NowPlayingGlyphButton: View {
    let symbol: String
    var size: CGFloat = 44
    var symbolSize: CGFloat = 17
    var weight: Font.Weight = .semibold
    var active: Bool = false
    var activePill: Bool = false
    var help: String = ""
    var shortcut: KeyEquivalent? = nil
    var shortcutModifiers: EventModifiers = []
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .foregroundStyle(
                    active && activePill
                        ? Color.black.opacity(0.86)
                        : (active ? Color.white : Color.white.opacity(hovering ? 1.0 : 0.86))
                )
                .frame(width: size, height: size)
                .background {
                    if active && activePill {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.90))
                            .frame(width: size - 4, height: size - 8)
                    } else if hovering {
                        Circle().fill(Color.white.opacity(0.14))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(OptionalShortcut(key: shortcut, modifiers: shortcutModifiers))
        .scaleEffect(hovering ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.14), value: hovering)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct AppleMusicModeToggleButton: View {
    let symbol: String
    var active: Bool = false
    var help: String = ""
    var shortcut: KeyEquivalent? = nil
    var shortcutModifiers: EventModifiers = []
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(active ? Color.black.opacity(0.86) : Color.white.opacity(hovering ? 0.96 : 0.72))
                .frame(width: 42, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(active ? Color.white.opacity(0.88) : Color.white.opacity(hovering ? 0.14 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(OptionalShortcut(key: shortcut, modifiers: shortcutModifiers))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: active)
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
    var bare: Bool = false
    @AuraState private var hovering = false

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: bare ? 17 : 14, weight: .bold))
            .foregroundStyle(Color.white.opacity(hovering ? 1.0 : (bare ? 0.86 : 0.90)))
            .frame(width: 32, height: 32)
            .background(
                Circle()
                    .fill(bare ? Color.clear : Color.white.opacity(hovering ? 0.24 : 0.16))
            )
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct OutputPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(settings.t("播放输出", "Audio Output"))
                .font(.aura(13, .semibold))
                .foregroundStyle(Color.auraText)
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Color.primary.opacity(0.07)).frame(width: 34, height: 34)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.auraText)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(settings.t("此 Mac", "This Mac"))
                        .font(.aura(13, .medium))
                        .foregroundStyle(Color.auraText)
                    Text(settings.t("系统默认音频输出", "System Default Output"))
                        .font(.aura(11.5))
                        .foregroundStyle(Color.auraSecondary)
                }
                Spacer(minLength: 12)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.auraAccentSoft)
            }
            Divider().overlay(Color.auraSeparator)
            Toggle(isOn: Binding(get: { model.engine.isMuted }, set: { model.engine.isMuted = $0 })) {
                HStack(spacing: 8) {
                    Image(systemName: model.engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.auraSecondary)
                    Text(settings.t("静音", "Mute"))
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

private struct SwipeDismissMaskModifier: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if cornerRadius > 0.5 {
            content.mask {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .ignoresSafeArea()
            }
        } else {
            content
        }
    }
}
