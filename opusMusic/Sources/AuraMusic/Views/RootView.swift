#if os(macOS)
import AppKit
#endif
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
#elseif os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @Namespace private var artworkNamespace
    @AuraState private var keyMonitor: Any?
    @AuraState private var activeDetailBackdrop: ActiveDetailBackdrop? = nil

    private var isCompactMobile: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    var body: some View {
#if os(iOS)
        iosNativeShell
#else
        macDesktopShell
#endif
    }

#if os(iOS)
    // MARK: - iOS / iPadOS 26 Native Liquid Glass Shell

    private var syncedCloudPlaylists: [RemotePlaylistSummary] {
        model.orderedSyncedCloudPlaylists
    }

    private var tabSelectionBinding: Binding<AppModel.MobileTab> {
        Binding(
            get: { model.mobileTab },
            set: { newTab in
                PlatformKeyboard.dismiss()
                model.selectMobileTab(newTab)
            }
        )
    }

    private var homePathBinding: Binding<[AppModel.Destination]> {
        Binding(
            get: { model.homeNavPath },
            set: { model.homeNavPath = $0 }
        )
    }

    private var libraryPathBinding: Binding<[AppModel.Destination]> {
        Binding(
            get: { model.libraryNavPath },
            set: { model.libraryNavPath = $0 }
        )
    }

    private var searchPathBinding: Binding<[AppModel.Destination]> {
        Binding(
            get: { model.searchNavPath },
            set: { model.searchNavPath = $0 }
        )
    }

    private var iPadPathBinding: Binding<[AppModel.Destination]> {
        Binding(
            get: { model.iPadDetailNavPath },
            set: { model.iPadDetailNavPath = $0 }
        )
    }

    private var iosNativeShell: some View {
        Group {
            if isCompactMobile {
                iosCompactTabView
            } else {
                iosRegularTabView
            }
        }
        .onChange(of: settings.appearanceMode) { _, _ in settings.applyAppearanceNow() }
        .onAppear { settings.applyAppearanceNow() }
        .sheet(isPresented: Binding(
            get: { model.isSettingsSheetPresented },
            set: { model.isSettingsSheetPresented = $0 }
        )) {
            NavigationStack {
                SettingsView()
                    .navigationTitle(settings.t("账号与设置", "Account & Settings"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(settings.t("完成", "Done")) {
                                model.isSettingsSheetPresented = false
                            }
                            .fontWeight(.semibold)
                        }
                    }
            }
            .environment(model)
            .environment(settings)
            .sheet(isPresented: Binding(
                get: { model.isAccountSheetPresented },
                set: { model.isAccountSheetPresented = $0 }
            )) {
                AccountSheet()
                    .environment(model)
                    .environment(settings)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.isAccountSheetPresented && !model.isSettingsSheetPresented },
            set: { if !$0 { model.isAccountSheetPresented = false } }
        )) {
            AccountSheet()
                .environment(model)
                .environment(settings)
        }
        .sheet(isPresented: Binding(
            get: { model.isImportPresented },
            set: { model.isImportPresented = $0 }
        )) {
            ImportPlaylistSheet()
                .environment(model)
        }
        .sheet(isPresented: Binding(
            get: { model.isQueuePresented && !model.isNowPlayingPresented },
            set: { if !$0 { model.isQueuePresented = false } }
        )) {
            QueuePanel(isModalSheet: true)
                .environment(model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                ToastOverlay(toast: toast)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { model.dismissToast() }
                    .zIndex(40)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: model.toast)
    }

    private var iosCompactTabView: some View {
        TabView(selection: tabSelectionBinding) {
            Tab(settings.t("主页", "Home"), systemImage: "house.fill", value: AppModel.MobileTab.home) {
                NavigationStack(path: homePathBinding) {
                    HomeView()
                        .navigationDestination(for: AppModel.Destination.self) { dest in
                            destinationView(dest)
                        }
                }
            }
            Tab(settings.t("资料库", "Library"), systemImage: "music.note.list", value: AppModel.MobileTab.library) {
                NavigationStack(path: libraryPathBinding) {
                    CompactLibraryHubView(onOpenDestination: { dest in
                        model.navigate(to: dest)
                    })
                    .navigationDestination(for: AppModel.Destination.self) { dest in
                        destinationView(dest)
                    }
                }
            }
            Tab(settings.t("搜索", "Search"), systemImage: "magnifyingglass", value: AppModel.MobileTab.search, role: .search) {
                NavigationStack(path: searchPathBinding) {
                    SearchView()
                        .navigationDestination(for: AppModel.Destination.self) { dest in
                            destinationView(dest)
                        }
                }
            }
        }
        .tint(Color.auraAccentSoft)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            IOSMiniPlayerAccessory()
        }
        .sheet(isPresented: Binding(
            get: { model.isNowPlayingPresented },
            set: { model.isNowPlayingPresented = $0 }
        )) {
            NowPlayingView(artworkNamespace: artworkNamespace)
                .environment(model)
                .environment(settings)
                .presentationDragIndicator(.hidden)
                .presentationBackground(Color(red: 0.06, green: 0.055, blue: 0.08))
        }
    }

    private var iosRegularTabView: some View {
        TabView(selection: tabSelectionBinding) {
            Tab(settings.t("主页", "Home"), systemImage: "house.fill", value: AppModel.MobileTab.home) {
                NavigationStack(path: homePathBinding) {
                    HomeView()
                        .navigationDestination(for: AppModel.Destination.self) { dest in
                            destinationView(dest)
                        }
                }
            }
            Tab(settings.t("资料库", "Library"), systemImage: "music.note.list", value: AppModel.MobileTab.library) {
                NavigationStack(path: libraryPathBinding) {
                    RecentlyAddedView()
                        .navigationDestination(for: AppModel.Destination.self) { dest in
                            destinationView(dest)
                        }
                }
            }
            Tab(settings.t("搜索", "Search"), systemImage: "magnifyingglass", value: AppModel.MobileTab.search, role: .search) {
                NavigationStack(path: searchPathBinding) {
                    SearchView()
                        .navigationDestination(for: AppModel.Destination.self) { dest in
                            destinationView(dest)
                        }
                }
            }

            TabSection(settings.t("资料库", "Library")) {
                Tab(settings.t("最近添加", "Recently Added"), systemImage: "clock", value: AppModel.MobileTab.recentlyAdded) {
                    NavigationStack(path: iPadPathBinding) {
                        RecentlyAddedView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
                Tab(settings.t("艺人", "Artists"), systemImage: "music.mic", value: AppModel.MobileTab.artists) {
                    NavigationStack(path: iPadPathBinding) {
                        ArtistsView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
                Tab(settings.t("专辑", "Albums"), systemImage: "square.stack", value: AppModel.MobileTab.albums) {
                    NavigationStack(path: iPadPathBinding) {
                        AlbumsView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
                Tab(settings.t("歌曲", "Songs"), systemImage: "music.note", value: AppModel.MobileTab.songs) {
                    NavigationStack(path: iPadPathBinding) {
                        AllSongsView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
                Tab(settings.t("喜爱歌曲", "Favorites"), systemImage: "star.fill", value: AppModel.MobileTab.favorites) {
                    NavigationStack(path: iPadPathBinding) {
                        FavoritesView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
                Tab(settings.t("最近播放", "Recently Played"), systemImage: "clock.arrow.circlepath", value: AppModel.MobileTab.recent) {
                    NavigationStack(path: iPadPathBinding) {
                        RecentView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
                Tab(settings.t("所有播放列表", "All Playlists"), systemImage: "square.grid.2x2", value: AppModel.MobileTab.allPlaylists) {
                    NavigationStack(path: iPadPathBinding) {
                        AllPlaylistsView()
                            .navigationDestination(for: AppModel.Destination.self) { dest in
                                destinationView(dest)
                            }
                    }
                }
            }

            TabSection(settings.t("播放列表", "Playlists")) {
                ForEach(model.library.playlists) { playlist in
                    Tab(playlist.name, systemImage: "music.note.list", value: AppModel.MobileTab.playlist(playlist.id)) {
                        NavigationStack(path: iPadPathBinding) {
                            PlaylistView(playlistId: playlist.id)
                                .navigationDestination(for: AppModel.Destination.self) { dest in
                                    destinationView(dest)
                                }
                        }
                    }
                }
                ForEach(syncedCloudPlaylists) { summary in
                    Tab(summary.name, systemImage: summary.isFavorites ? "star.fill" : "music.note.list", value: AppModel.MobileTab.remotePlaylist(summary)) {
                        NavigationStack(path: iPadPathBinding) {
                            RemotePlaylistDetailView(summary: summary)
                                .navigationDestination(for: AppModel.Destination.self) { dest in
                                    destinationView(dest)
                                }
                        }
                    }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(Color.auraAccentSoft)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            IOSMiniPlayerAccessory()
        }
        .fullScreenCover(isPresented: Binding(
            get: { model.isNowPlayingPresented },
            set: { model.isNowPlayingPresented = $0 }
        )) {
            NowPlayingView(artworkNamespace: artworkNamespace)
                .environment(model)
                .environment(settings)
        }
    }
#endif

#if os(macOS)
    private var macDesktopShell: some View {
        ZStack(alignment: .topLeading) {
            if let active = activeDetailBackdrop {
                AmbientCoverBackdropLayer(backdrop: active, heroHeight: 420)
                    .ignoresSafeArea()
                    .transition(.opacity)
            } else {
                AmbientBackground(accent: accentColor)
            }

            HStack(spacing: 0) {
                SidebarView()
                    .padding(.leading, 12)
                    .padding(.vertical, 12)
                mainArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, activeDetailBackdrop?.color.colorScheme ?? colorScheme)
            .allowsHitTesting(!model.isNowPlayingPresented)
            .accessibilityHidden(model.isNowPlayingPresented)

            if model.isNowPlayingPresented {
                NowPlayingView(artworkNamespace: artworkNamespace)
                    .transition(.opacity)
                    .zIndex(10)
            }

            if model.isQueuePresented && !model.isNowPlayingPresented {
                QueuePanel()
                    .padding(.top, 14)
                    .padding(.trailing, 14)
                    .padding(.bottom, 96)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(20)
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .background(WindowConfigurator(onFullScreenChange: { isFS in
            if model.isFullScreen != isFS {
                model.isFullScreen = isFS
            }
        }))
        .onChange(of: settings.appearanceMode) { _, _ in settings.applyAppearanceNow() }
        .onPreferenceChange(ActiveDetailBackdropKey.self) { next in
            if next != activeDetailBackdrop {
                withAnimation(.easeInOut(duration: 0.30)) {
                    activeDetailBackdrop = next
                }
            }
        }
        .onChange(of: model.destination) { _, dest in
            switch dest {
            case .home, .search, .recentlyAdded, .artists, .albums, .songs, .allPlaylists, .settings:
                withAnimation(.easeInOut(duration: 0.25)) {
                    activeDetailBackdrop = nil
                }
            default:
                break
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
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
        .animation(.spring(response: 0.38, dampingFraction: 0.88), value: model.isNowPlayingPresented)
        .onAppear {
            settings.applyAppearanceNow()
            WindowCoordinator.shared.register { openWindow(id: "main") }
            installKeyMonitor()
        }
        .onDisappear { removeKeyMonitor() }
    }
#endif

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
        destinationView(model.destination)
    }

    @ViewBuilder
    private func destinationView(_ destination: AppModel.Destination) -> some View {
        switch destination {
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
    @AuraState private var isOrderSheetPresented = false

    private var cloudPlaylists: [RemotePlaylistSummary] {
        model.orderedSyncedCloudPlaylists
    }

    var body: some View {
        let gridCols = [
            GridItem(.flexible(), spacing: 14, alignment: .top),
            GridItem(.flexible(), spacing: 14, alignment: .top),
        ]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
#if os(macOS)
                HStack(alignment: .center) {
                    Text(settings.t("资料库", "Library"))
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(Color.auraText)
                    Spacer()
                }
                .padding(.top, 14)
#endif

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
                        if cloudPlaylists.count > 1 {
                            Button {
                                isOrderSheetPresented = true
                            } label: {
                                Label(settings.t("排序", "Reorder"), systemImage: "arrow.up.arrow.down")
                                    .font(.aura(12.5, .semibold))
                                    .foregroundStyle(Color.auraAccentSoft)
                            }
                            .buttonStyle(.plain)
                        }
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
#if os(iOS)
            .padding(.top, 6)
            .padding(.bottom, 28)
#else
            .padding(.bottom, 176)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle(settings.t("资料库", "Library"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.isSettingsSheetPresented = true
                } label: {
                    AccountAvatarView(profile: model.accounts.primaryProfile, size: 32)
                }
                .buttonStyle(.plain)
            }
        }
#endif
        .alert("新建歌单", isPresented: $isNewPlaylistPrompt) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                model.createPlaylist(named: newPlaylistName)
            }
        } message: {
            Text("给你的新歌单起个名字")
        }
        .sheet(isPresented: $isOrderSheetPresented) {
            SyncedPlaylistOrderSheet()
                .environment(model)
                .environment(settings)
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
