#if os(macOS)
import AppKit
#endif
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
#elseif os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @Namespace private var artworkNamespace
    @AuraState private var keyMonitor: Any?

    private var isCompactMobile: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            AmbientBackground(accent: accentColor)

            Group {
                if isCompactMobile {
                    compactMobileShell
                } else {
                    HStack(spacing: 0) {
                        SidebarView()
                            .padding(.leading, 12)
                            .padding(.vertical, 12)
                        mainArea
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .opacity(model.isNowPlayingPresented ? 0 : 1)
            .allowsHitTesting(!model.isNowPlayingPresented)
            .accessibilityHidden(model.isNowPlayingPresented)

            if model.isNowPlayingPresented {
                NowPlayingView(artworkNamespace: artworkNamespace)
                    .transition(.opacity)
                    .zIndex(10)
            }

            if model.isQueuePresented && !isCompactMobile {
                QueuePanel()
                    .padding(.top, 14)
                    .padding(.trailing, 14)
                    .padding(.bottom, model.isNowPlayingPresented ? 18 : 100)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(20)
            }
        }
#if os(macOS)
        .frame(minWidth: 1040, minHeight: 680)
        .background(WindowConfigurator(onFullScreenChange: { isFS in
            if model.isFullScreen != isFS {
                model.isFullScreen = isFS
            }
        }))
#else
        .sheet(isPresented: Binding(
            get: { isCompactMobile && model.isQueuePresented },
            set: { if !$0 { model.isQueuePresented = false } }
        )) {
            QueuePanel(isModalSheet: true)
                .environment(model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
#endif
        .onChange(of: settings.appearanceMode) { _, _ in settings.applyAppearanceNow() }
        .onChange(of: model.destination) { _, next in
            if case .playlist = next {
                showsLibraryRoot = false
            }
        }
        .sheet(isPresented: Binding(get: { model.isImportPresented }, set: { model.isImportPresented = $0 })) {
            ImportPlaylistSheet()
                .environment(model)
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                ToastOverlay(toast: toast)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { model.dismissToast() }
                    .zIndex(40)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: model.toast)
        .onAppear {
            settings.applyAppearanceNow()
#if os(macOS)
            WindowCoordinator.shared.register { openWindow(id: "main") }
            installKeyMonitor()
#endif
        }
#if os(macOS)
        .onDisappear { removeKeyMonitor() }
#endif
    }

    // MARK: - iPhone / Compact iPad Shell

    private enum CompactTab: Hashable {
        case home
        case search
        case library
        case settings
    }

    private var activeCompactTab: CompactTab {
        switch model.destination {
        case .home: return .home
        case .search: return .search
        case .settings: return .settings
        case .favorites, .recent, .playlist: return .library
        }
    }

    @AuraState private var showsLibraryRoot = true

    private var compactMobileShell: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if activeCompactTab == .library && !showsLibraryRoot {
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showsLibraryRoot = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 14, weight: .bold))
                                Text("资料库")
                                    .font(.aura(14, .semibold))
                            }
                            .foregroundStyle(Color.auraAccentSoft)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .auraGlassCapsule(tint: Color.auraSurface)
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                }

                Group {
                    if activeCompactTab == .library && showsLibraryRoot {
                        CompactLibraryHubView(onOpenDestination: { dest in
                            model.destination = dest
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showsLibraryRoot = false
                            }
                        })
                    } else {
                        contentView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            VStack(spacing: 8) {
                if !model.isNowPlayingPresented, let current = model.currentTrack {
                    CompactPlayerBarView(track: current, artworkNamespace: artworkNamespace)
                }
                compactTabBar
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var compactTabBar: some View {
        HStack(spacing: 4) {
            compactTabButton(.home, title: "现在就听", symbol: "house.fill") {
                model.destination = .home
            }
            compactTabButton(.search, title: "搜索", symbol: "magnifyingglass") {
                model.destination = .search
            }
            compactTabButton(.library, title: "资料库", symbol: "music.note.list") {
                showsLibraryRoot = true
                if activeCompactTab != .library {
                    model.destination = .favorites
                }
            }
            compactTabButton(.settings, title: "设置", symbol: "gearshape.fill") {
                model.destination = .settings
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .auraGlassCapsule(tint: Color.auraGlassTint)
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.auraStroke, lineWidth: 0.7)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.24), radius: 16, y: 8)
    }

    private func compactTabButton(
        _ tab: CompactTab,
        title: String,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        let selected = activeCompactTab == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                action()
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Color.auraAccentSoft : Color.auraSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(selected ? Color.auraAccent.opacity(0.14) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var accentColor: Color {
        switch model.destination {
        case .home: return .auraAccent
        case .search: return .auraBlue
        case .favorites: return .auraPink
        case .recent: return .auraPurple
        case .playlist: return .auraAccent
        case .settings: return .auraAccent
        }
    }

    private var mainArea: some View {
        ZStack(alignment: .bottom) {
            contentView
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !model.isNowPlayingPresented {
                PlayerBarView(artworkNamespace: artworkNamespace)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
            }
        }
        .clipped()
    }

    @ViewBuilder
    private var contentView: some View {
        switch model.destination {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .favorites:
            FavoritesView()
        case .recent:
            RecentView()
        case .playlist(let id):
            PlaylistView(playlistId: id)
        case .settings:
            SettingsView()
        }
    }

    // MARK: - Keyboard

#if os(macOS)
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKey(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard !model.isImportPresented else { return event }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return event }
        let editingText = NSApp.keyWindow?.firstResponder is NSTextView

        if event.keyCode == 49 { // Space
            guard !editingText else { return event }
            model.togglePlayPause()
            return nil
        }
        if event.keyCode == 3 || event.charactersIgnoringModifiers?.lowercased() == "f" { // F: toggle fullscreen
            guard !editingText, !event.isARepeat,
                  let window = NSApp.keyWindow,
                  !(window is NSPanel), !window.isSheet, window.sheets.isEmpty else {
                return event
            }
            window.toggleFullScreen(nil)
            return nil
        }
        if event.keyCode == 53 { // Escape
            guard !editingText else { return event }
            if model.isQueuePresented {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    model.isQueuePresented = false
                }
                return nil
            }
            if model.isNowPlayingPresented {
                withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                    model.isNowPlayingPresented = false
                }
                return nil
            }
        }
        return event
    }
#endif
}

/// Mobile library hub shown inside the "资料库" tab on iPhone and compact iPad Split View.
private struct CompactLibraryHubView: View {
    @Environment(AppModel.self) private var model
    let onOpenDestination: (AppModel.Destination) -> Void

    @AuraState private var isNewPlaylistPrompt = false
    @AuraState private var newPlaylistName = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center) {
                    Text("资料库")
                        .font(.aura(32, .bold))
                        .foregroundStyle(Color.auraText)
                    Spacer()
                    Button {
                        model.isImportPresented = true
                    } label: {
                        Label("导入", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                }
                .padding(.top, 14)

                VStack(spacing: 0) {
                    hubRow(symbol: "heart.fill", tint: .auraAccent, title: "我的收藏", count: model.favorites.count) {
                        onOpenDestination(.favorites)
                    }
                    Rectangle().fill(Color.auraSeparator).frame(height: 1).padding(.leading, 56)
                    hubRow(symbol: "clock.fill", tint: .auraPurple, title: "最近播放", count: model.recent.count) {
                        onOpenDestination(.recent)
                    }
                }
                .auraGlass(cornerRadius: 20, tint: Color.auraCardGlassTint)
                .auraHairline(cornerRadius: 20)

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("歌单")
                            .font(.aura(18, .bold))
                            .foregroundStyle(Color.auraText)
                        Spacer()
                        Button {
                            newPlaylistName = ""
                            isNewPlaylistPrompt = true
                        } label: {
                            Label("新建", systemImage: "plus")
                                .font(.aura(12.5, .semibold))
                                .foregroundStyle(Color.auraAccentSoft)
                        }
                        .buttonStyle(.plain)
                    }

                    if model.library.playlists.isEmpty {
                        EmptyStateView(
                            icon: "music.note.list",
                            title: "还没有歌单",
                            message: "点击右上角导入或新建歌单。",
                            actionTitle: "导入歌单",
                            action: { model.isImportPresented = true }
                        )
                    } else {
                        VStack(spacing: 10) {
                            ForEach(model.library.playlists) { playlist in
                                Button {
                                    onOpenDestination(.playlist(playlist.id))
                                } label: {
                                    HStack(spacing: 12) {
                                        PlaylistArtwork(playlist: playlist, size: 50, cornerRadius: 10)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .font(.aura(14.5, .semibold))
                                                .foregroundStyle(Color.auraText)
                                                .lineLimit(1)
                                            Text("\(playlist.tracks.count) 首歌曲 · \(playlist.sourceDisplayName)")
                                                .font(.aura(12))
                                                .foregroundStyle(Color.auraSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(Color.auraTertiary)
                                    }
                                    .padding(10)
                                    .auraGlass(cornerRadius: 16, tint: Color.auraCardGlassTint)
                                    .auraHairline(cornerRadius: 16)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 168)
        }
        .alert("新建歌单", isPresented: $isNewPlaylistPrompt) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                model.createPlaylist(named: newPlaylistName)
            }
        } message: {
            Text("给你的新歌单起个名字")
        }
    }

    private func hubRow(symbol: String, tint: Color, title: String, count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.18))
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 34, height: 34)
                Text(title)
                    .font(.aura(15, .semibold))
                    .foregroundStyle(Color.auraText)
                Spacer()
                Text("\(count)")
                    .font(.aura(13).monospacedDigit())
                    .foregroundStyle(Color.auraSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.auraTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#if os(macOS)
struct WindowConfigurator: NSViewRepresentable {
    var onFullScreenChange: ((Bool) -> Void)? = nil

    final class Coordinator {
        var observers: [NSObjectProtocol] = []
        weak var observedWindow: NSWindow?

        func attach(to window: NSWindow, onFullScreenChange: ((Bool) -> Void)?) {
            guard observedWindow !== window else { return }
            removeObservers()
            observedWindow = window
            onFullScreenChange?(window.styleMask.contains(.fullScreen))
            let nc = NotificationCenter.default
            observers = [
                nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { onFullScreenChange?(true) }
                },
                nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { onFullScreenChange?(false) }
                },
            ]
        }

        func removeObservers() {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
            observedWindow = nil
        }

        deinit {
            removeObservers()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let callback = onFullScreenChange
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.appearance = nil
            window.acceptsMouseMovedEvents = true
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = NSColor(name: nil, dynamicProvider: { appearance in
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return dark ? NSColor(calibratedRed: 0.035, green: 0.03, blue: 0.045, alpha: 1) : NSColor(calibratedRed: 0.94, green: 0.93, blue: 0.955, alpha: 1)
            })
            window.isMovableByWindowBackground = false
            window.minSize = NSSize(width: 1040, height: 680)
            coordinator.attach(to: window, onFullScreenChange: callback)
#if DEBUG
            if let raw = ProcessInfo.processInfo.environment["AURA_WINDOW_SIZE"] {
                let parts = raw.lowercased().split(separator: "x").compactMap { Double($0) }
                if parts.count == 2, parts[0] >= 1040, parts[1] >= 680 {
                    window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                    window.center()
                    return
                }
            }
#endif
            if window.frame.width < 1100 {
                window.setContentSize(NSSize(width: 1260, height: 830))
                window.center()
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            context.coordinator.attach(to: window, onFullScreenChange: onFullScreenChange)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeObservers()
    }
}
#endif
