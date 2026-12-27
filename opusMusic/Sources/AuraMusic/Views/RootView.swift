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

            if model.isQueuePresented && !isCompactMobile && !model.isNowPlayingPresented {
                QueuePanel()
                    .padding(.top, 14)
                    .padding(.trailing, 14)
                    .padding(.bottom, 96)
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
            get: { isCompactMobile && model.isQueuePresented && !model.isNowPlayingPresented },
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
            switch next {
            case .playlist, .remotePlaylist, .artist, .album,
                 .artists, .albums, .songs, .allPlaylists, .favorites, .recent, .settings:
                showsLibraryRoot = false
            default:
                break
            }
        }
        .sheet(isPresented: Binding(get: { model.isImportPresented }, set: { model.isImportPresented = $0 })) {
            ImportPlaylistSheet()
                .environment(model)
        }
        .sheet(isPresented: Binding(get: { model.isAccountSheetPresented }, set: { model.isAccountSheetPresented = $0 })) {
            AccountSheet()
                .environment(model)
                .environment(settings)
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

    // MARK: - iPhone / Compact iPad Shell (Apple Music 3-Tab Floating Liquid Glass Pill)

    private enum CompactTab: Hashable {
        case home
        case library
        case search
    }

    private var activeCompactTab: CompactTab {
        switch model.destination {
        case .home, .dailyMix, .radarMix, .settings:
            return .home
        case .search:
            return .search
        default:
            return .library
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
                                    .font(.system(size: 13.5, weight: .bold))
                                Text(settings.t("资料库", "Library"))
                                    .font(.aura(14, .semibold))
                            }
                            .foregroundStyle(Color.auraAccentSoft)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(minHeight: 36)
                            .contentShape(Capsule())
                            .auraGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Capsule())
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                }

                Group {
                    if activeCompactTab == .library && showsLibraryRoot {
                        CompactLibraryHubView(onOpenDestination: { dest in
                            model.navigate(to: dest)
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

            VStack(spacing: 10) {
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
        HStack(spacing: 6) {
            compactTabButton(.home, title: settings.t("主页", "Home"), symbol: "house.fill") {
                model.navigate(to: .home, recordHistory: false)
            }
            compactTabButton(.library, title: settings.t("资料库", "Library"), symbol: "music.note.list") {
                showsLibraryRoot = true
                if activeCompactTab != .library {
                    model.navigate(to: .recentlyAdded, recordHistory: false)
                }
            }
            compactTabButton(.search, title: settings.t("搜索", "Search"), symbol: "magnifyingglass") {
                model.navigate(to: .search, recordHistory: false)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .auraGlassCapsule()
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.auraStroke, lineWidth: 0.65)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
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
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Color.auraAccentSoft : Color.auraSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(selected ? Color.auraAccent.opacity(0.13) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var accentColor: Color {
        switch model.destination {
        case .search: return .auraBlue
        case .radarMix: return .auraPink
        default: return .auraAccent
        }
    }

    private var mainArea: some View {
        ZStack(alignment: .bottom) {
            contentView
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !model.isNowPlayingPresented {
                PlayerBarView(artworkNamespace: artworkNamespace)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 14)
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
        case .recentlyAdded:
            RecentlyAddedView()
        case .artists:
            ArtistsView()
        case .artist(let name):
            ArtistDetailView(artistName: name)
        case .albums:
            AlbumsView()
        case .album(let name, let artist):
            AlbumDetailView(albumName: name, artistName: artist)
        case .songs:
            AllSongsView()
        case .allPlaylists:
            AllPlaylistsView()
        case .favorites:
            FavoritesView()
        case .recent:
            RecentView()
        case .dailyMix:
            DailyMixView()
        case .radarMix:
            RadarMixView()
        case .playlist(let id):
            PlaylistView(playlistId: id)
        case .remotePlaylist(let summary):
            RemotePlaylistDetailView(summary: summary)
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
        guard !model.isImportPresented, !model.isAccountSheetPresented else { return event }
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

/// Apple Music–style mobile Library hub shown inside the "资料库" tab on iPhone
/// and compact iPad Split View.
private struct CompactLibraryHubView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let onOpenDestination: (AppModel.Destination) -> Void

    @AuraState private var isNewPlaylistPrompt = false
    @AuraState private var newPlaylistName = ""

    private var cloudPlaylists: [RemotePlaylistSummary] {
        model.discovery.neteasePlaylists + model.discovery.kugouPlaylists
    }

    var body: some View {
        let gridCols = [
            GridItem(.flexible(), spacing: 14, alignment: .top),
            GridItem(.flexible(), spacing: 14, alignment: .top),
        ]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center) {
                    Text(settings.t("资料库", "Library"))
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(Color.auraText)
                    Spacer()
                }
                .padding(.top, 14)

                // Apple Music Library category rows
                VStack(spacing: 0) {
                    hubRow(symbol: "music.note.list", title: settings.t("播放列表", "Playlists"), count: model.library.playlists.count + cloudPlaylists.count) {
                        onOpenDestination(.allPlaylists)
                    }
                    rowDivider
                    hubRow(symbol: "music.mic", title: settings.t("艺人", "Artists"), count: model.derivedArtists.count) {
                        onOpenDestination(.artists)
                    }
                    rowDivider
                    hubRow(symbol: "square.stack", title: settings.t("专辑", "Albums"), count: model.derivedAlbums.count) {
                        onOpenDestination(.albums)
                    }
                    rowDivider
                    hubRow(symbol: "music.note", title: settings.t("歌曲", "Songs"), count: model.allLibraryTracks.count) {
                        onOpenDestination(.songs)
                    }
                    rowDivider
                    hubRow(symbol: "star.fill", title: settings.t("喜爱歌曲", "Favorites"), count: model.favorites.count) {
                        onOpenDestination(.favorites)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.auraSurface)
                )
                .auraHairline(cornerRadius: 18)

                // Recently Added 2-column grid (Import Playlist entry lives here)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(settings.t("最近添加", "Recently Added"))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color.auraText)
                        Spacer()
                        Button {
                            model.isImportPresented = true
                        } label: {
                            Label(settings.t("导入歌单", "Import"), systemImage: "square.and.arrow.down")
                                .font(.aura(12.5, .semibold))
                                .foregroundStyle(Color.auraAccentSoft)
                        }
                        .buttonStyle(.plain)
                        Button {
                            newPlaylistName = ""
                            isNewPlaylistPrompt = true
                        } label: {
                            Label(settings.t("新建", "New"), systemImage: "plus")
                                .font(.aura(12.5, .semibold))
                                .foregroundStyle(Color.auraAccentSoft)
                        }
                        .buttonStyle(.plain)
                    }

                    if model.library.playlists.isEmpty && cloudPlaylists.isEmpty {
                        EmptyStateView(
                            icon: "music.note.list",
                            title: "还没有歌单",
                            message: "导入歌单，或点击右上角头像登录网易云/酷狗同步歌单。",
                            actionTitle: "登录账号",
                            action: { model.isAccountSheetPresented = true }
                        )
                    } else {
                        LazyVGrid(columns: gridCols, alignment: .leading, spacing: 18) {
                            ForEach(model.library.playlists) { playlist in
                                PlaylistCard(playlist: playlist, cardSize: 164)
                            }
                            ForEach(cloudPlaylists) { summary in
                                RemotePlaylistCard(summary: summary, cardSize: 164)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 176)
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

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.auraSeparator)
            .frame(height: 0.6)
            .padding(.leading, 48)
    }

    private func hubRow(symbol: String, title: String, count: Int?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.auraAccentSoft)
                    .frame(width: 24)
                Text(title)
                    .font(.aura(16, .medium))
                    .foregroundStyle(Color.auraText)
                Spacer()
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.aura(13.5).monospacedDigit())
                        .foregroundStyle(Color.auraSecondary)
                }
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
                return dark ? NSColor(calibratedRed: 0.03, green: 0.03, blue: 0.04, alpha: 1) : NSColor(calibratedRed: 1, green: 1, blue: 1, alpha: 1)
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
