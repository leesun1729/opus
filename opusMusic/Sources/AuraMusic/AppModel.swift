import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum Destination: Hashable {
        case home
        case search
        case recentlyAdded
        case artists
        case artist(String)
        case albums
        case album(String, String)
        case songs
        case allPlaylists
        case favorites
        case recent
        case dailyMix
        case radarMix
        case playlist(String)
        case remotePlaylist(RemotePlaylistSummary)
        case settings
    }

    enum SearchPlatform: String, CaseIterable, Identifiable {
        case all

        var id: String { rawValue }
    }

    struct ToastMessage: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let icon: String
    }

    enum SkipDirection {
        case forward
        case backward
    }

    struct QueueSlot: Hashable {
        let index: Int?
        let key: String
    }

    private static let maxConsecutiveAutoSkips = 20

    @ObservationIgnored let engine = PlayerEngine()
    @ObservationIgnored let bridge = CoreBridge.shared
    @ObservationIgnored let settings = AppSettings.shared
    @ObservationIgnored var loadToken = UUID()
    @ObservationIgnored var beatToken = UUID()
    @ObservationIgnored var searchGeneration = 0
    @ObservationIgnored var toastTask: Task<Void, Never>?
    @ObservationIgnored var nowPlayingArtworkToken = UUID()
    @ObservationIgnored var lyricsToken = UUID()
    @ObservationIgnored var prefetchTask: Task<Void, Never>?
    @ObservationIgnored var prefetchKey: String?
    @ObservationIgnored var prefetchDoneKeys: Set<String> = []
    @ObservationIgnored var wantsPlayback = false
    @ObservationIgnored var autoSkipVisited: Set<QueueSlot> = []
    @ObservationIgnored var autoSkipCount = 0

    // Navigation & library
    var destination: Destination = .home
    var library = LibraryState() {
        didSet {
            rebuildPlaylistTrackIndex()
            invalidateDerivedCollections()
        }
    }
    /// Kept separate from `library` so `recordPlay` and favorite toggles do not
    /// invalidate playlist/sidebar views, and never clobber concurrent edits.
    var favorites: [Track] = [] {
        didSet {
            // Favorites are queried by every visible row. Keep an O(1) lookup
            // index instead of scanning the whole favorites array per row.
            let next = Set(favorites.map(\.key))
            if next != favoriteKeys { favoriteKeys = next }
            invalidateDerivedCollections()
        }
    }
    var recent: [Track] = [] {
        didSet { invalidateDerivedCollections() }
    }
    private var favoriteKeys: Set<String> = []
    /// Single observed generation counter for memoized derived library views.
    private var derivedLibraryVersion: Int = 0
    @ObservationIgnored private var cachedAllLibraryTracks: [Track]?
    @ObservationIgnored private var cachedDerivedAlbums: [AlbumSummary]?
    @ObservationIgnored private var cachedDerivedArtists: [ArtistSummary]?
    /// O(1) playlist membership lookup keyed by playlist ID so `PlaylistCard`
    /// never linearly scans large playlists on HomeView redraws.
    @ObservationIgnored private var playlistTrackKeys: [String: Set<String>] = [:]
    /// Monotonic counter of explicit playlist mutations on the main actor.
    @ObservationIgnored var libraryMutationEpoch = 0
    @ObservationIgnored var recordPlayGeneration = 0
    @ObservationIgnored private var cacheStatsGeneration = 0
    /// Missed items from recent imports, keyed by playlist id (bounded map).
    var importMissed: [String: [String]] = [:]
    var isBootstrapping = true

    // Queue & playback
    var queue = QueueView.empty
    var isResolving = false
    var pendingTrackKey: String?
    var resolved: ResolveResponse?
    var waveform: [Float] = []
    var beatAnalysis: BeatAnalysis?
    var playbackError: String?

    // Lyrics
    var lyrics: LyricsResult?
    var isLoadingLyrics = false
    var showsLyrics = true

    // Presentation
    var isImportPresented = false
    var isQueuePresented = false
    var isNowPlayingPresented = false
    var isAccountSheetPresented = false
    var isSettingsSheetPresented = false
    var isFullScreen = false
    var toast: ToastMessage?
    var navigationHistory: [Destination] = []

#if os(iOS)
    enum MobileTab: Hashable {
        case home
        case library
        case search
        // iPad sidebar tabs
        case recentlyAdded
        case artists
        case albums
        case songs
        case allPlaylists
        case favorites
        case recent
        case playlist(String)
        case remotePlaylist(RemotePlaylistSummary)
    }

    var mobileTab: MobileTab = .home
    var homeNavPath: [Destination] = []
    var libraryNavPath: [Destination] = []
    var searchNavPath: [Destination] = []
    var iPadDetailNavPath: [Destination] = []
#endif

    // Accounts & Discovery
    var accounts = AccountsState()
    var discovery = DiscoveryFeed.empty {
        didSet { invalidateDerivedCollections() }
    }
    var isLoadingDiscovery = false
    var remotePlaylistCache: [String: RemotePlaylistDetail] = [:]
    var loadingRemotePlaylistKeys: Set<String> = []
    var remotePlaylistErrors: [String: String] = [:]

    // Cache
    var cacheStats: CacheStats?
    var isClearingCache = false

    // Search (unified aggregated search; prefers high audio quality + AMLL synced lyrics)
    var searchPlatform: SearchPlatform = .all
    var searchQuery: String = ""
    var submittedQuery: String = ""
    var searchResults: [Track] = []
    var searchNotice: String?
    var isSearching = false
    var searchError: String?

    // MARK: - Init

    init() {
        engine.volume = min(1, max(0, settings.playbackVolume))
        syncCrossfadeSettings()
        engine.onVolumeChanged = { [weak self] value in
            guard let self else { return }
            let clamped = min(1, max(0, value))
            if self.settings.playbackVolume != clamped {
                self.settings.playbackVolume = clamped
            }
        }
        engine.onTrackEnded = { [weak self] in self?.trackDidEnd() }
        engine.onCrossfadeNeeded = { [weak self] in self?.beginAutomaticCrossfade() }
        engine.onReadyToPlay = { [weak self] in
            guard let self else { return }
            self.resetAutoSkip()
            if self.engine.duration > 0 {
                NowPlayingCenter.shared.updateElapsed(
                    self.engine.currentTime,
                    rate: self.engine.isPlaying ? 1.0 : 0.0,
                    duration: self.engine.duration,
                    force: true
                )
            }
        }
        engine.onFailure = { [weak self] message in
            self?.handleEngineFailure(message)
        }

        let np = NowPlayingCenter.shared
        np.onPlay = { [weak self] in self?.resume() }
        np.onPause = { [weak self] in self?.pause() }
        np.onToggle = { [weak self] in self?.togglePlayPause() }
        np.onNext = { [weak self] in self?.next() }
        np.onPrevious = { [weak self] in self?.previous() }
        np.onSeek = { [weak self] time in self?.seek(to: time) }
        np.onToggleFavorite = { [weak self] in
            guard let self, let track = self.currentTrack else { return }
            self.toggleFavorite(track)
        }
        np.onToggleShuffle = { [weak self] in self?.toggleShuffle() }
        np.onCycleRepeat = { [weak self] in self?.cycleRepeat() }

        if case .success(let state) = bridge.libraryState() {
            library = state
            favorites = state.favorites
            recent = state.recent
        }
        if case .success(let acct) = bridge.accountsState() {
            accounts = acct
        }
        rebuildPlaylistTrackIndex()
        favoriteKeys = Set(favorites.map(\.key))
        if case .success(let q) = bridge.queueState() {
            queue = q
            // Ensure shuffle and repeat/loop modes are never simultaneously active.
            if queue.shuffle && queue.repeatMode != "off",
               case .success(let normalized) = bridge.queueSetRepeat("off")
            {
                queue = normalized
            }
        }
        refreshCacheStats()
        if let current = queue.current {
            pushNowPlaying(track: bestTrack(for: current), elapsed: 0, playing: false)
            loadLyrics(for: bestTrack(for: current))
        }

#if os(macOS) && (DEBUG || AURA_BENCH)
        // Demo fixtures own their data and must not race bootstrap's queue updates.
        if let scenario = ProcessInfo.processInfo.environment["AURA_DEMO"], !scenario.isEmpty {
            Task { [weak self] in await self?.runDemoScenario(scenario) }
        } else {
            Task { await startup() }
        }
#else
        Task { await startup() }
#endif
    }

    private func startup() async {
        // Warm Bilibili credentials + LX source catalogs without blocking first paint.
        Task.detached(priority: .utility) {
            _ = CoreBridge.shared.warmup()
        }
        // `bootstrap` is a no-op once the library is seeded, but retries missing
        // curated playlists (e.g. the LX playlist after a legacy-source migration).
        let showSkeleton = library.playlists.isEmpty
        isBootstrapping = showSkeleton
        let epochAtStart = libraryMutationEpoch
        async let bootstrapTask = runDetached { CoreBridge.shared.bootstrap() }
        async let discoveryTask = runDetached { CoreBridge.shared.discoverHome() }

        let result = await bootstrapTask
        if case .success(let state) = result {
            applyFullLibrary(state, mergeOnlyIfMutatedSince: epochAtStart)
        }
        isBootstrapping = false

        isLoadingDiscovery = true
        if case .success(let feed) = await discoveryTask {
            discovery = filterHiddenRemotePlaylists(feed)
        }
        if case .success(let acct) = await runDetached({ CoreBridge.shared.accountsState() }) {
            accounts = acct
        }
        isLoadingDiscovery = false
#if os(iOS) && DEBUG
        if let mode = ProcessInfo.processInfo.environment["AURA_IOS_PREVIEW"], !mode.isEmpty {
            applyIOSPreviewMode(mode)
        }
#endif
    }

#if os(iOS) && DEBUG
    private func applyIOSPreviewMode(_ mode: String) {
        switch mode {
        case "remote_playlist":
            let candidates = orderedSyncedCloudPlaylists + discovery.recommendedPlaylists
            if let pl = candidates.first(where: { !$0.normalizedCoverUrl.isEmpty }) ?? candidates.first {
                navigate(to: .remotePlaylist(pl))
                loadRemotePlaylistIfNeeded(pl)
            }
        case "daily_mix":
            navigate(to: .dailyMix)
        case "artist":
            if let artist = derivedArtists.first {
                navigate(to: .artist(artist.name))
            } else if let rawArtist = discovery.recommendedSongs.first?.artist, !rawArtist.isEmpty {
                let primary = rawArtist.components(separatedBy: CharacterSet(charactersIn: "/、,&")).first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawArtist
                navigate(to: .artist(primary))
            }
        case "now_playing":
            let songs = !discovery.recommendedSongs.isEmpty
                ? discovery.recommendedSongs
                : (!discovery.dailySongs.isEmpty ? discovery.dailySongs : allLibraryTracks)
            if !songs.isEmpty {
                playContext(songs, startingAt: 0)
                showsLyrics = false
                isNowPlayingPresented = true
            }
        case "now_playing_lyrics":
            let songs = !discovery.recommendedSongs.isEmpty
                ? discovery.recommendedSongs
                : (!discovery.dailySongs.isEmpty ? discovery.dailySongs : allLibraryTracks)
            if !songs.isEmpty {
                playContext(songs, startingAt: 0)
                showsLyrics = true
                isNowPlayingPresented = true
            }
        case "promo_live":
            let candidates = orderedSyncedCloudPlaylists + discovery.recommendedPlaylists
            if let pl = candidates.first(where: { !$0.normalizedCoverUrl.isEmpty }) ?? candidates.first {
                navigate(to: .remotePlaylist(pl))
                loadRemotePlaylistIfNeeded(pl)
            }
            Task { @MainActor in
                let savedVol = engine.volume
                engine.volume = 0
                try? await Task.sleep(nanoseconds: 2_400_000_000)
                let songs = !discovery.dailySongs.isEmpty
                    ? discovery.dailySongs
                    : (!discovery.recommendedSongs.isEmpty ? discovery.recommendedSongs : allLibraryTracks)
                if !songs.isEmpty {
                    playContext(songs, startingAt: 0)
                    showsLyrics = false
                    isNowPlayingPresented = true
                }
                try? await Task.sleep(nanoseconds: 3_600_000_000)
                showsLyrics = true
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                engine.volume = savedVol
            }
        default:
            break
        }
    }
#endif

    // MARK: - Navigation & Discovery Helpers

#if os(iOS)
    func selectMobileTab(_ tab: MobileTab) {
        if mobileTab == tab {
            switch tab {
            case .home: homeNavPath.removeAll()
            case .library: libraryNavPath.removeAll()
            case .search: searchNavPath.removeAll()
            default: iPadDetailNavPath.removeAll()
            }
            return
        }
        mobileTab = tab
        switch tab {
        case .home:
            destination = homeNavPath.last ?? .home
        case .library:
            destination = libraryNavPath.last ?? .recentlyAdded
        case .search:
            destination = searchNavPath.last ?? .search
        case .recentlyAdded:
            iPadDetailNavPath.removeAll()
            destination = .recentlyAdded
        case .artists:
            iPadDetailNavPath.removeAll()
            destination = .artists
        case .albums:
            iPadDetailNavPath.removeAll()
            destination = .albums
        case .songs:
            iPadDetailNavPath.removeAll()
            destination = .songs
        case .allPlaylists:
            iPadDetailNavPath.removeAll()
            destination = .allPlaylists
        case .favorites:
            iPadDetailNavPath.removeAll()
            destination = .favorites
        case .recent:
            iPadDetailNavPath.removeAll()
            destination = .recent
        case .playlist(let id):
            iPadDetailNavPath.removeAll()
            destination = .playlist(id)
        case .remotePlaylist(let summary):
            iPadDetailNavPath.removeAll()
            destination = .remotePlaylist(summary)
            loadRemotePlaylistIfNeeded(summary)
        }
    }

    private func pushToActiveMobileTab(_ next: Destination) {
        switch mobileTab {
        case .home:
            if homeNavPath.last != next { homeNavPath.append(next) }
        case .library:
            if libraryNavPath.last != next { libraryNavPath.append(next) }
        case .search:
            if searchNavPath.last != next { searchNavPath.append(next) }
        default:
            if iPadDetailNavPath.last != next { iPadDetailNavPath.append(next) }
        }
    }
#endif

    func navigate(to next: Destination, recordHistory: Bool = true) {
#if os(iOS)
        switch next {
        case .settings:
            isSettingsSheetPresented = true
            return
        case .home:
            mobileTab = .home
            homeNavPath.removeAll()
            destination = .home
            return
        case .search:
            mobileTab = .search
            searchNavPath.removeAll()
            destination = .search
            return
        default:
            pushToActiveMobileTab(next)
            destination = next
            if case .remotePlaylist(let summary) = next {
                loadRemotePlaylistIfNeeded(summary)
            }
            return
        }
#else
        guard destination != next else { return }
        if recordHistory {
            navigationHistory.append(destination)
            if navigationHistory.count > 24 {
                navigationHistory.removeFirst(navigationHistory.count - 24)
            }
        }
        withAnimation(.easeInOut(duration: 0.18)) {
            destination = next
        }
        if case .remotePlaylist(let summary) = next {
            loadRemotePlaylistIfNeeded(summary)
        }
#endif
    }

    func navigateBack() {
#if os(iOS)
        switch mobileTab {
        case .home:
            if !homeNavPath.isEmpty { homeNavPath.removeLast() }
            destination = homeNavPath.last ?? .home
        case .library:
            if !libraryNavPath.isEmpty { libraryNavPath.removeLast() }
            destination = libraryNavPath.last ?? .recentlyAdded
        case .search:
            if !searchNavPath.isEmpty { searchNavPath.removeLast() }
            destination = searchNavPath.last ?? .search
        default:
            if !iPadDetailNavPath.isEmpty { iPadDetailNavPath.removeLast() }
            if let last = iPadDetailNavPath.last {
                destination = last
            }
        }
#else
        guard let previous = navigationHistory.popLast() else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            destination = previous
        }
#endif
    }

    var canNavigateBack: Bool {
#if os(iOS)
        switch mobileTab {
        case .home: return !homeNavPath.isEmpty
        case .library: return !libraryNavPath.isEmpty
        case .search: return !searchNavPath.isEmpty
        default: return !iPadDetailNavPath.isEmpty
        }
#else
        return !navigationHistory.isEmpty
#endif
    }

    func refreshDiscovery(showFeedback: Bool = false) {
        Task {
            await refreshDiscoveryAsync(showFeedback: showFeedback)
        }
    }

    func refreshDiscoveryAsync(showFeedback: Bool = false) async {
        guard !isLoadingDiscovery else { return }
        isLoadingDiscovery = true
        let result = await runDetached { CoreBridge.shared.discoverHome() }
        if case .success(let feed) = result {
            discovery = filterHiddenRemotePlaylists(feed)
        }
        if case .success(let acct) = await runDetached({ CoreBridge.shared.accountsState() }) {
            accounts = acct
        }
        isLoadingDiscovery = false
        if showFeedback {
            showToast("已刷新推荐与账号歌单", icon: "sparkles")
        }
    }

    func createAccountQR(platform: String) async -> Result<QrLoginStart, CoreError> {
        await runDetached { CoreBridge.shared.accountQrCreate(platform: platform) }
    }

    func pollAccountQR(platform: String, key: String) async -> Result<QrLoginPoll, CoreError> {
        let result = await runDetached { CoreBridge.shared.accountQrPoll(platform: platform, key: key) }
        if case .success(let poll) = result, poll.status == "authorized" {
            await syncAfterAccountChange(
                message: "已登录\(platform == "netease" ? "网易云音乐" : "酷狗音乐")：\(poll.profile?.nickname ?? "")"
            )
        }
        return result
    }

    func loginAccountCookie(platform: String, rawCookie: String) async -> Result<AccountProfile, CoreError> {
        let result = await runDetached { CoreBridge.shared.accountLoginCookie(platform: platform, rawCookie: rawCookie) }
        if case .success(let profile) = result {
            await syncAfterAccountChange(message: "已登录\(profile.platformTitle)：\(profile.nickname)")
        }
        return result
    }

    func logoutAccount(platform: String) {
        Task {
            let result = await runDetached { CoreBridge.shared.accountLogout(platform: platform) }
            if case .success(let state) = result {
                accounts = state
                remotePlaylistCache = remotePlaylistCache.filter { !$0.key.hasPrefix("\(platform):") }
                showToast("已退出\(platform == "netease" ? "网易云音乐" : "酷狗音乐")", icon: "person.crop.circle.badge.xmark")
                refreshDiscovery()
            }
        }
    }

    func refreshAccountProfile(platform: String) {
        Task {
            let result = await runDetached { CoreBridge.shared.accountRefresh(platform: platform) }
            switch result {
            case .success(let profile):
                if platform == "netease" {
                    accounts.netease = profile
                } else if platform == "kugou" {
                    accounts.kugou = profile
                }
                refreshDiscovery(showFeedback: true)
            case .failure(let err):
                showToast(err.message, icon: "exclamationmark.triangle.fill")
            }
        }
    }

    private func syncAfterAccountChange(message: String) async {
        if case .success(let state) = await runDetached({ CoreBridge.shared.accountsState() }) {
            accounts = state
        }
        showToast(message, icon: "checkmark.circle.fill")
        refreshDiscovery()
    }

    func filterHiddenRemotePlaylists(_ feed: DiscoveryFeed) -> DiscoveryFeed {
        let hidden = settings.hiddenRemotePlaylistKeys
        guard !hidden.isEmpty else { return feed }
        var filtered = feed
        filtered.neteasePlaylists.removeAll { hidden.contains($0.routeKey) }
        filtered.kugouPlaylists.removeAll { hidden.contains($0.routeKey) }
        return filtered
    }

    func isSyncedCloudPlaylist(_ summary: RemotePlaylistSummary) -> Bool {
        let key = summary.routeKey
        return discovery.neteasePlaylists.contains { $0.routeKey == key }
            || discovery.kugouPlaylists.contains { $0.routeKey == key }
    }

    var orderedSyncedCloudPlaylists: [RemotePlaylistSummary] {
        var seen = Set<String>()
        var combined: [RemotePlaylistSummary] = []
        for item in discovery.neteasePlaylists + discovery.kugouPlaylists {
            if seen.insert(item.routeKey).inserted {
                combined.append(item)
            }
        }
        let order = settings.syncedCloudPlaylistOrder
        guard !order.isEmpty else { return combined }
        var rankByKey: [String: Int] = [:]
        rankByKey.reserveCapacity(order.count)
        for (idx, key) in order.enumerated() where rankByKey[key] == nil {
            rankByKey[key] = idx
        }
        let fallbackBase = order.count
        return combined.enumerated()
            .sorted { lhs, rhs in
                let lRank = rankByKey[lhs.element.routeKey] ?? (fallbackBase + lhs.offset)
                let rRank = rankByKey[rhs.element.routeKey] ?? (fallbackBase + rhs.offset)
                return lRank < rRank
            }
            .map(\.element)
    }

    var hasCustomSyncedCloudPlaylistOrder: Bool {
        !settings.syncedCloudPlaylistOrder.isEmpty
    }

    func moveSyncedCloudPlaylists(from offsets: IndexSet, to destination: Int) {
        var keys = orderedSyncedCloudPlaylists.map(\.routeKey)
        guard !keys.isEmpty else { return }
        keys.move(fromOffsets: offsets, toOffset: destination)
        settings.syncedCloudPlaylistOrder = keys
    }

    @discardableResult
    func moveSyncedCloudPlaylist(fromKey sourceKey: String, toKey targetKey: String) -> Bool {
        guard sourceKey != targetKey else { return false }
        var keys = orderedSyncedCloudPlaylists.map(\.routeKey)
        guard let fromIndex = keys.firstIndex(of: sourceKey),
              let toIndex = keys.firstIndex(of: targetKey) else {
            return false
        }
        let moved = keys.remove(at: fromIndex)
        keys.insert(moved, at: toIndex)
        settings.syncedCloudPlaylistOrder = keys
        return true
    }

    func moveSyncedCloudPlaylist(_ summary: RemotePlaylistSummary, offset: Int) {
        var keys = orderedSyncedCloudPlaylists.map(\.routeKey)
        guard let index = keys.firstIndex(of: summary.routeKey) else { return }
        let target = min(max(0, index + offset), keys.count - 1)
        guard target != index else { return }
        let moved = keys.remove(at: index)
        keys.insert(moved, at: target)
        settings.syncedCloudPlaylistOrder = keys
    }

    func pinSyncedCloudPlaylistToTop(_ summary: RemotePlaylistSummary) {
        var keys = orderedSyncedCloudPlaylists.map(\.routeKey)
        guard let index = keys.firstIndex(of: summary.routeKey), index > 0 else { return }
        let moved = keys.remove(at: index)
        keys.insert(moved, at: 0)
        settings.syncedCloudPlaylistOrder = keys
    }

    func canMoveSyncedCloudPlaylist(_ summary: RemotePlaylistSummary, offset: Int) -> Bool {
        let keys = orderedSyncedCloudPlaylists.map(\.routeKey)
        guard let index = keys.firstIndex(of: summary.routeKey) else { return false }
        let target = index + offset
        return target >= 0 && target < keys.count
    }

    func resetSyncedCloudPlaylistOrder() {
        guard !settings.syncedCloudPlaylistOrder.isEmpty else { return }
        settings.syncedCloudPlaylistOrder = []
        showToast(settings.t("已恢复云端歌单默认排序", "Restored default cloud playlist order"), icon: "arrow.uturn.backward")
    }

    func removeRemotePlaylist(_ summary: RemotePlaylistSummary) {
        let key = summary.routeKey
        settings.hiddenRemotePlaylistKeys.insert(key)
        settings.syncedCloudPlaylistOrder.removeAll { $0 == key }
        discovery.neteasePlaylists.removeAll { $0.routeKey == key }
        discovery.kugouPlaylists.removeAll { $0.routeKey == key }
        remotePlaylistCache.removeValue(forKey: key)
        remotePlaylistErrors.removeValue(forKey: key)
        loadingRemotePlaylistKeys.remove(key)
#if os(iOS)
        let matches: (Destination) -> Bool = {
            if case .remotePlaylist(let current) = $0 { return current.routeKey == key }
            return false
        }
        homeNavPath.removeAll(where: matches)
        libraryNavPath.removeAll(where: matches)
        searchNavPath.removeAll(where: matches)
        iPadDetailNavPath.removeAll(where: matches)
        if case .remotePlaylist(let current) = mobileTab, current.routeKey == key {
            mobileTab = .allPlaylists
            destination = .allPlaylists
        } else if case .remotePlaylist(let current) = destination, current.routeKey == key {
            destination = .home
        }
#else
        if case .remotePlaylist(let current) = destination, current.routeKey == key {
            withAnimation(.easeInOut(duration: 0.22)) { destination = .home }
        }
#endif
        showToast(settings.t("已移除云端歌单「\(summary.name)」", "Removed \"\(summary.name)\""), icon: "trash.fill")
    }

    func restoreHiddenRemotePlaylists() {
        guard !settings.hiddenRemotePlaylistKeys.isEmpty else { return }
        settings.hiddenRemotePlaylistKeys.removeAll()
        refreshDiscovery(showFeedback: true)
    }

    func loadRemotePlaylistIfNeeded(_ summary: RemotePlaylistSummary, force: Bool = false) {
        let key = summary.routeKey
        if !force, remotePlaylistCache[key] != nil { return }
        if loadingRemotePlaylistKeys.contains(key) { return }
        loadingRemotePlaylistKeys.insert(key)
        remotePlaylistErrors.removeValue(forKey: key)
        Task {
            let result = await runDetached {
                CoreBridge.shared.fetchRemotePlaylist(source: summary.source, playlistId: summary.id)
            }
            loadingRemotePlaylistKeys.remove(key)
            switch result {
            case .success(let detail):
                var merged = detail
                if merged.playlist.name == "酷狗歌单" || merged.playlist.name.isEmpty {
                    merged.playlist.name = summary.name
                }
                if !summary.coverUrl.isEmpty && (merged.playlist.coverUrl.isEmpty || summary.source == "kugou") {
                    merged.playlist.coverUrl = summary.coverUrl
                }
                if summary.coverUrl.isEmpty && !merged.playlist.coverUrl.isEmpty {
                    let backfilled = merged.playlist.coverUrl
                    if let idx = discovery.neteasePlaylists.firstIndex(where: { $0.routeKey == key }) {
                        discovery.neteasePlaylists[idx].coverUrl = backfilled
                    }
                    if let idx = discovery.kugouPlaylists.firstIndex(where: { $0.routeKey == key }) {
                        discovery.kugouPlaylists[idx].coverUrl = backfilled
                    }
                    if let idx = discovery.recommendedPlaylists.firstIndex(where: { $0.routeKey == key }) {
                        discovery.recommendedPlaylists[idx].coverUrl = backfilled
                    }
                }
                if merged.playlist.creator.isEmpty {
                    merged.playlist.creator = summary.creator
                }
                if merged.playlist.description.isEmpty {
                    merged.playlist.description = summary.description
                }
                remotePlaylistCache[key] = merged
            case .failure(let err):
                remotePlaylistErrors[key] = err.message
            }
        }
    }

    func saveRemotePlaylistToLibrary(_ summary: RemotePlaylistSummary, tracks: [Track]) {
        guard !tracks.isEmpty else {
            showToast("歌单暂无可保存的曲目", icon: "exclamationmark.triangle")
            return
        }
        let name = summary.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let coverUrl = summary.normalizedCoverUrl
        Task {
            let created = await runDetached { CoreBridge.shared.createPlaylist(name: name.isEmpty ? "精选歌单" : name) }
            guard case .success(let playlist) = created else {
                showToast("保存到资料库失败", icon: "exclamationmark.triangle.fill")
                return
            }
            let added = await runDetached { CoreBridge.shared.addTracks(playlistId: playlist.id, tracks: tracks) }
            if case .success(var updated) = added {
                if !coverUrl.isEmpty,
                   case .success(let withCover) = await runDetached({
                       CoreBridge.shared.setPlaylistCover(playlistId: playlist.id, coverUrl: coverUrl)
                   })
                {
                    updated = withCover
                }
                libraryMutationEpoch += 1
                library.playlists.append(updated)
                showToast("已将「\(updated.name)」加入资料库", icon: "checkmark.circle.fill")
            }
        }
    }

    // MARK: - Derived Library Collections (Memoized Songs / Artists / Albums)

    private func invalidateDerivedCollections() {
        cachedAllLibraryTracks = nil
        cachedDerivedAlbums = nil
        cachedDerivedArtists = nil
        derivedLibraryVersion &+= 1
    }

    var allLibraryTracks: [Track] {
        _ = derivedLibraryVersion
        if let cached = cachedAllLibraryTracks {
            return cached
        }
        var seen = Set<String>()
        var result: [Track] = []
        let sources: [[Track]] = [
            favorites,
            library.playlists.flatMap(\.tracks),
            recent,
            discovery.dailySongs,
            discovery.recommendedSongs,
        ]
        for group in sources {
            for track in group where seen.insert(track.key).inserted {
                result.append(track)
            }
        }
        cachedAllLibraryTracks = result
        return result
    }

    var derivedAlbums: [AlbumSummary] {
        _ = derivedLibraryVersion
        if let cached = cachedDerivedAlbums {
            return cached
        }
        var buckets: [String: (name: String, artist: String, cover: String, tracks: [Track])] = [:]
        var order: [String] = []
        for track in allLibraryTracks {
            let albumName = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !albumName.isEmpty else { continue }
            let artistName = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(albumName.lowercased())::\(artistName.lowercased())"
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = (albumName, artistName.isEmpty ? "未知艺人" : artistName, track.normalizedCoverUrl, [track])
            } else {
                buckets[key]?.tracks.append(track)
                if buckets[key]?.cover.isEmpty == true, !track.normalizedCoverUrl.isEmpty {
                    buckets[key]?.cover = track.normalizedCoverUrl
                }
            }
        }
        let built = order.compactMap { key -> AlbumSummary? in
            guard let b = buckets[key] else { return nil }
            return AlbumSummary(name: b.name, artist: b.artist, coverUrl: b.cover, tracks: b.tracks)
        }
        cachedDerivedAlbums = built
        return built
    }

    var derivedArtists: [ArtistSummary] {
        _ = derivedLibraryVersion
        if let cached = cachedDerivedArtists {
            return cached
        }
        var buckets: [String: (name: String, cover: String, tracks: [Track])] = [:]
        var order: [String] = []
        for track in allLibraryTracks {
            let rawArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawArtist.isEmpty else { continue }
            let primary = rawArtist
                .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawArtist
            guard !primary.isEmpty else { continue }
            let key = primary.lowercased()
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = (primary, track.normalizedCoverUrl, [track])
            } else {
                buckets[key]?.tracks.append(track)
                if buckets[key]?.cover.isEmpty == true, !track.normalizedCoverUrl.isEmpty {
                    buckets[key]?.cover = track.normalizedCoverUrl
                }
            }
        }
        let albumsByArtist = Dictionary(grouping: derivedAlbums) { album in
            album.artist
                .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
        }
        let built = order.compactMap { key -> ArtistSummary? in
            guard let b = buckets[key] else { return nil }
            return ArtistSummary(
                name: b.name,
                coverUrl: b.cover,
                tracks: b.tracks,
                albums: albumsByArtist[key] ?? []
            )
        }
        .sorted { $0.tracks.count > $1.tracks.count }
        cachedDerivedArtists = built
        return built
    }

    // MARK: - Derived state

    var selectedPlaylist: Playlist? {
        if case .playlist(let id) = destination {
            return library.playlists.first { $0.id == id }
        }
        return nil
    }

    /// The current track enriched with resolved metadata (duration, local path…).
    var currentTrack: Track? {
        guard let current = queue.current else { return nil }
        if let resolved, resolved.track.key == current.key {
            return resolved.track
        }
        return current
    }

    func isCurrentTrack(_ track: Track) -> Bool {
        queue.current?.sameIdentity(as: track) ?? false
    }

    func isPlaying(_ track: Track) -> Bool {
        (queue.current?.sameIdentity(as: track) ?? false) && engine.isPlaying
    }

    func isFavorite(_ track: Track) -> Bool {
        favoriteKeys.contains(track.key)
    }

    var isCurrentInQueue: Bool { queue.current != nil }

    func isPlayingPlaylist(_ playlist: Playlist) -> Bool {
        guard let current = queue.current, engine.isPlaying else { return false }
        if let keys = playlistTrackKeys[playlist.id] {
            return keys.contains(current.key)
        }
        return playlist.tracks.contains { $0.sameIdentity(as: current) }
    }

    private func rebuildPlaylistTrackIndex() {
        var index: [String: Set<String>] = [:]
        index.reserveCapacity(library.playlists.count)
        for playlist in library.playlists {
            index[playlist.id] = Set(playlist.tracks.map(\.key))
        }
        playlistTrackKeys = index
    }

    func playlist(withId id: String) -> Playlist? {
        library.playlists.first { $0.id == id }
    }

    func bestTrack(for track: Track) -> Track {
        if let resolved, resolved.track.sameIdentity(as: track) {
            return resolved.track
        }
        if let t = queue.tracks.first(where: { $0.sameIdentity(as: track) }), t.localPath != nil || t.artworkPath != nil {
            return t
        }
        if let t = favorites.first(where: { $0.sameIdentity(as: track) }), t.artworkPath != nil {
            return t
        }
        return track
    }

    private func applyFullLibrary(_ state: LibraryState, mergeOnlyIfMutatedSince epoch: Int? = nil) {
        if let epoch, libraryMutationEpoch != epoch {
            // User imported or edited playlists while bootstrap was running:
            // merge only genuinely new bootstrap playlists, keep local edits.
            let existingIds = Set(library.playlists.map(\.id))
            let additions = state.playlists.filter { !existingIds.contains($0.id) }
            if !additions.isEmpty {
                library.playlists.append(contentsOf: additions)
            }
            return
        }
        library = state
        favorites = state.favorites
        recent = state.recent
        favoriteKeys = Set(state.favorites.map(\.key))
    }

    private func replacePlaylistInLibrary(_ updated: Playlist) {
        libraryMutationEpoch += 1
        if let idx = library.playlists.firstIndex(where: { $0.id == updated.id }) {
            library.playlists[idx] = updated
        } else {
            library.playlists.append(updated)
        }
    }

    // MARK: - Toast

    func showToast(_ text: String, icon: String = "info.circle.fill") {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            toast = ToastMessage(text: text, icon: icon)
        }
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_900_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.toast = nil
            }
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toast = nil }
    }

    // MARK: - Async plumbing

    func runDetached<T: Sendable>(_ work: @escaping @Sendable () -> Result<T, CoreError>) async -> Result<T, CoreError> {
        await Task.detached(priority: .userInitiated, operation: work).value
    }

    // MARK: - Upcoming audio prefetch

    /// Warm the first upcoming network track while the current one plays.
    /// One low-priority job at a time; results only populate Rust's cache and
    /// never replace the current UI state, lyrics, history or Now Playing item.
    private func prefetchUpcoming() {
        let upcomingCandidate: Track? = {
            if let next = queue.upNext.first(where: { $0.key != queue.current?.key }) {
                return next
            }
            // With list-loop enabled and the last track playing, warm track #1
            // so wrapping back to the start has no cold-resolve gap.
            if queue.repeatMode == "all" {
                return queue.tracks.first(where: { $0.key != queue.current?.key })
            }
            return nil
        }()
        guard prefetchTask == nil, !isResolving, playbackError == nil,
              let current = queue.current, resolved?.track.key == current.key,
              let upcoming = upcomingCandidate else { return }
        let key = upcoming.key
        guard ["bilibili", "netease", "qq", "kugou", "kuwo", "migu"].contains(upcoming.source.lowercased()),
              !prefetchDoneKeys.contains(key) else { return }
        let target = bestTrack(for: upcoming)
        prefetchKey = key
        prefetchTask = Task { [weak self] in
            // Warm both upcoming audio and upcoming lyrics in parallel so track
            // transitions (manual or crossfade) hit disk cache instantaneously.
            await withTaskGroup(of: Void.self) { group in
                group.addTask(priority: .utility) {
                    _ = CoreBridge.shared.resolve(target)
                }
                group.addTask(priority: .utility) {
                    _ = CoreBridge.shared.fetchLyrics(target)
                }
            }
            guard let self else { return }
            self.prefetchDoneKeys.insert(key)
            self.prefetchKey = nil
            self.prefetchTask = nil
            self.prefetchUpcoming()
        }
    }

    // MARK: - Playback

    /// Replaces the queue with `tracks` and starts at `index`.
    func playContext(_ tracks: [Track], startingAt index: Int) {
        guard !tracks.isEmpty else { return }
        let safeIndex = min(max(0, index), tracks.count - 1)
        let result = bridge.queuePlay(tracks: tracks, startIndex: safeIndex)
        guard case .success(let q) = result else {
            if case .failure(let error) = result {
                showToast(error.message, icon: "exclamationmark.triangle.fill")
            }
            return
        }
        queue = q
        startCurrent(autoplay: true)
    }

    /// Plays a list in shuffled order starting with the track at `index`.
    func shufflePlay(_ tracks: [Track], startingAt index: Int? = nil) {
        guard !tracks.isEmpty else { return }
        let start = index ?? Int.random(in: 0..<tracks.count)
        if queue.repeatMode != "off", case .success(let q0) = bridge.queueSetRepeat("off") {
            queue = q0
        }
        if !queue.shuffle, case .success(let q) = bridge.queueSetShuffle(true) {
            queue = q
        }
        playContext(tracks, startingAt: start)
        syncNowPlayingCommandStates()
    }

    func syncCrossfadeSettings() {
        engine.crossfadeEnabled = settings.crossfadeEnabled
        engine.crossfadeSeconds = settings.crossfadeDuration
    }

    func play(_ track: Track, in context: [Track]? = nil) {
        let list = context ?? [track]
        let index = list.firstIndex { $0.key == track.key } ?? 0
        playContext(list, startingAt: index)
    }

    func playPlaylist(_ playlist: Playlist, shuffled: Bool = false, startingAt index: Int = 0) {
        guard !playlist.tracks.isEmpty else {
            showToast("这个歌单还是空的，先导入或在搜索结果里添加歌曲", icon: "music.note.list")
            return
        }
        if shuffled {
            shufflePlay(playlist.tracks, startingAt: index)
        } else {
            playContext(playlist.tracks, startingAt: index)
        }
    }

    func startCurrent(
        autoplay: Bool,
        skipDirection: SkipDirection = .forward,
        preserveSkipState: Bool = false,
        crossfadeOverlap: Double? = nil
    ) {
        guard let track = queue.current else { return }
        if !preserveSkipState {
            resetAutoSkip()
        }
        if autoplay {
            wantsPlayback = true
        }
        let requestedOverlap: Double = {
            if let explicit = crossfadeOverlap { return explicit }
            guard settings.crossfadeEnabled, autoplay, engine.isPlaying else { return 0 }
            return min(1.4, settings.crossfadeDuration * 0.35)
        }()
        let currentSlotIndex = queue.currentIndex
        let token = UUID()
        loadToken = token
        pendingTrackKey = track.key
        isResolving = true
        playbackError = nil
        if resolved?.track.key != track.key {
            resolved = nil
            waveform = []
            beatAnalysis = AudioBeatAnalyzer.shared.cached(for: track.key)
        }
        let target = bestTrack(for: track)
        loadLyrics(for: target)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runDetached { CoreBridge.shared.resolve(target) }
            guard self.loadToken == token else { return }
            self.isResolving = false
            self.pendingTrackKey = nil
            let shouldPlay = autoplay && self.wantsPlayback
            switch result {
            case .success(let response):
                self.resolved = response
                self.waveform = response.waveform ?? []
                let playable = response.track
                let localURL = URL(fileURLWithPath: response.localPath)
                let durationSec = Double(response.durationMs) / 1000.0
                self.loadBeatAnalysis(url: localURL, key: track.key, waveform: self.waveform, duration: durationSec)
                self.engine.load(
                    url: localURL,
                    key: track.key,
                    autoplay: shouldPlay,
                    durationHint: durationSec,
                    crossfadeOverlap: requestedOverlap
                )
                self.pushNowPlaying(track: playable, elapsed: 0, playing: shouldPlay)
                self.recordPlay(playable)
                if !self.isLoadingLyrics,
                   (self.lyrics?.lines.isEmpty ?? true),
                   (playable.title != target.title || playable.artist != target.artist || (target.durationMs <= 0 && playable.durationMs > 0))
                {
                    self.loadLyrics(for: playable)
                }
                self.prefetchDoneKeys.remove(track.key)
                self.prefetchUpcoming()
                if response.preview {
                    self.showToast(response.notice ?? "当前为试听片段", icon: "ear")
                } else if let notice = response.notice {
                    self.showToast(notice, icon: "info.circle.fill")
                }
            case .failure(let error):
                if shouldPlay {
                    self.handlePlaybackFailure(
                        failedTrack: track,
                        failedIndex: currentSlotIndex,
                        errorMessage: error.message,
                        direction: skipDirection
                    )
                } else {
                    self.playbackError = error.message
                    self.engine.stop()
                    self.pushNowPlaying(track: track, elapsed: 0, playing: false)
                    self.showToast("无法播放：\(error.message)", icon: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    private func loadBeatAnalysis(url: URL, key: String, waveform: [Float], duration: Double) {
        if let cached = AudioBeatAnalyzer.shared.cached(for: key) {
            beatAnalysis = cached
            return
        }
        let token = UUID()
        beatToken = token
        Task { [weak self] in
            let analysis = await AudioBeatAnalyzer.shared.analyze(
                url: url,
                key: key,
                fallbackWaveform: waveform,
                duration: duration
            )
            guard let self, self.beatToken == token, self.queue.current?.key == key else { return }
            self.beatAnalysis = analysis
        }
    }

    private func resetAutoSkip() {
        autoSkipVisited.removeAll()
        autoSkipCount = 0
    }

    private func handleEngineFailure(_ message: String) {
        guard let current = queue.current else {
            playbackError = message
            wantsPlayback = false
            showToast("播放出错：\(message)", icon: "exclamationmark.triangle.fill")
            return
        }
        if wantsPlayback && engine.itemKey == current.key {
            handlePlaybackFailure(
                failedTrack: current,
                failedIndex: queue.currentIndex,
                errorMessage: message,
                direction: .forward
            )
        } else {
            playbackError = message
            pushNowPlaying(track: currentTrack ?? current, elapsed: 0, playing: false)
            showToast("播放出错：\(message)", icon: "exclamationmark.triangle.fill")
        }
    }

    /// When active playback hits an unplayable track (even after Bilibili
    /// fallback), advance past it automatically instead of pausing dead.
    /// Tracks visited queue slots and caps consecutive skips so offline or
    /// all-broken playlists terminate cleanly without looping.
    private func handlePlaybackFailure(
        failedTrack: Track,
        failedIndex: Int?,
        errorMessage: String,
        direction: SkipDirection
    ) {
        autoSkipVisited.insert(QueueSlot(index: failedIndex, key: failedTrack.key))
        autoSkipCount += 1

        func stopAfterFailure(toastText: String) {
            let trackForNowPlaying = queue.current ?? failedTrack
            resetAutoSkip()
            wantsPlayback = false
            playbackError = errorMessage
            engine.stop()
            pushNowPlaying(track: trackForNowPlaying, elapsed: 0, playing: false)
            showToast(toastText, icon: "exclamationmark.triangle.fill")
        }

        if queue.total <= 1 {
            stopAfterFailure(toastText: "「\(failedTrack.title)」暂无法播放")
            return
        }
        if autoSkipCount >= Self.maxConsecutiveAutoSkips {
            stopAfterFailure(toastText: "连续 \(autoSkipCount) 首曲目无法播放，已暂停")
            return
        }

        let stepResult: Result<QueueView, CoreError>
        switch direction {
        case .forward:
            stepResult = bridge.queueNext(ended: false)
        case .backward:
            stepResult = bridge.queuePrevious()
        }

        guard case .success(let nextQueue) = stepResult else {
            stopAfterFailure(toastText: "「\(failedTrack.title)」暂无法播放")
            return
        }

        if direction == .forward && nextQueue.atEnd {
            let text = autoSkipCount > 1
                ? "已跳过 \(autoSkipCount) 首不可播曲目，队列已播放完毕"
                : "「\(failedTrack.title)」暂无法播放，已到达队列末尾"
            stopAfterFailure(toastText: text)
            return
        }

        guard let nextTrack = nextQueue.current else {
            stopAfterFailure(toastText: "「\(failedTrack.title)」暂无法播放")
            return
        }

        let nextSlot = QueueSlot(index: nextQueue.currentIndex, key: nextTrack.key)
        if autoSkipVisited.contains(nextSlot) {
            queue = nextQueue
            let text: String
            if direction == .backward && nextSlot.index == failedIndex {
                text = "「\(failedTrack.title)」暂无法播放，已到达队列开头"
            } else {
                text = "队列中所有曲目均暂无法播放"
            }
            stopAfterFailure(toastText: text)
            return
        }

        engine.stop()
        queue = nextQueue
        let arrowText = direction == .backward ? "上一首" : "下一首"
        showToast("「\(failedTrack.title)」暂无法播放，已自动跳到\(arrowText)", icon: "forward.end.fill")
        startCurrent(autoplay: true, skipDirection: direction, preserveSkipState: true)
    }

    func togglePlayPause() {
        guard let current = queue.current else {
            if let first = library.playlists.first, !first.tracks.isEmpty {
                playPlaylist(first)
            }
            return
        }
        if isResolving && wantsPlayback {
            pause()
            return
        }
        if engine.itemKey == current.key && playbackError == nil {
            if engine.isPlaying {
                pause()
            } else {
                resume()
            }
        } else {
            startCurrent(autoplay: true)
        }
    }

    func resume() {
        guard let current = queue.current else { return }
        wantsPlayback = true
        if engine.itemKey == current.key && playbackError == nil {
            engine.play()
            pushNowPlaying(track: currentTrack ?? current, elapsed: engine.currentTime, playing: true)
        } else {
            startCurrent(autoplay: true)
        }
    }

    func pause() {
        wantsPlayback = false
        resetAutoSkip()
        engine.pause()
        if let current = currentTrack {
            pushNowPlaying(track: current, elapsed: engine.currentTime, playing: false)
        }
    }

    func seek(to seconds: Double) {
        engine.seek(to: seconds)
        if let current = currentTrack {
            pushNowPlaying(track: current, elapsed: engine.currentTime, playing: engine.isPlaying)
        }
    }

    func next() {
        let shouldAutoplay = engine.isPlaying || wantsPlayback
        guard case .success(let q) = bridge.queueNext(ended: false) else { return }
        if q.atEnd {
            showToast("已经播放到队列末尾", icon: "forward.end.fill")
            return
        }
        let changed = q.currentIndex != queue.currentIndex || q.current?.key != queue.current?.key
        queue = q
        if changed {
            startCurrent(autoplay: shouldAutoplay, skipDirection: .forward)
        }
    }

    func previous() {
        if engine.currentTime > 3, engine.itemKey == queue.current?.key {
            seek(to: 0)
            return
        }
        let shouldAutoplay = engine.isPlaying || wantsPlayback
        guard case .success(let q) = bridge.queuePrevious() else { return }
        let changed = q.currentIndex != queue.currentIndex || q.current?.key != queue.current?.key
        queue = q
        if changed {
            startCurrent(autoplay: shouldAutoplay, skipDirection: .backward)
        } else {
            engine.seek(to: 0)
        }
    }

    func jumpToQueueTrack(_ trackIndex: Int) {
        let shouldAutoplay = engine.isPlaying || wantsPlayback || engine.itemKey == nil
        guard case .success(let q) = bridge.queueJump(index: trackIndex) else { return }
        let changed = q.currentIndex != queue.currentIndex || q.current?.key != queue.current?.key
        queue = q
        if changed {
            startCurrent(autoplay: shouldAutoplay, skipDirection: .forward)
        }
    }

    private func beginAutomaticCrossfade() {
        guard settings.crossfadeEnabled, !isResolving, engine.itemKey == queue.current?.key else { return }
        guard queue.repeatMode != "one" else { return }
        guard case .success(let q) = bridge.queueNext(ended: true) else { return }
        if q.atEnd {
            if queue.shuffle && queue.total > 1 {
                let nextIdx = Int.random(in: 0..<queue.tracks.count)
                if case .success(let wrapped) = bridge.queuePlay(tracks: queue.tracks, startIndex: nextIdx) {
                    queue = wrapped
                    startCurrent(autoplay: true, skipDirection: .forward, crossfadeOverlap: settings.crossfadeDuration)
                }
            }
            return
        }
        let changed = q.currentIndex != queue.currentIndex || q.current?.key != queue.current?.key
        queue = q
        if changed {
            startCurrent(autoplay: true, skipDirection: .forward, crossfadeOverlap: settings.crossfadeDuration)
        }
    }

    private func trackDidEnd() {
        guard !isResolving, engine.itemKey == queue.current?.key else { return }
        if queue.repeatMode == "one" {
            wantsPlayback = true
            engine.replay()
            if let current = currentTrack {
                pushNowPlaying(track: current, elapsed: 0, playing: true)
            }
            return
        }
        guard case .success(let q) = bridge.queueNext(ended: true) else { return }
        if q.atEnd {
            if queue.shuffle && queue.total > 1 {
                let nextIdx = Int.random(in: 0..<queue.tracks.count)
                if case .success(let wrapped) = bridge.queuePlay(tracks: queue.tracks, startIndex: nextIdx) {
                    queue = wrapped
                    startCurrent(autoplay: true, skipDirection: .forward, crossfadeOverlap: 0)
                    return
                }
            }
            wantsPlayback = false
            queue = q
            if let current = currentTrack {
                pushNowPlaying(track: current, elapsed: engine.currentTime, playing: false)
            }
            return
        }
        let changed = q.currentIndex != queue.currentIndex || q.current?.key != queue.current?.key
        queue = q
        if changed {
            startCurrent(autoplay: true, skipDirection: .forward, crossfadeOverlap: 0)
        } else {
            wantsPlayback = true
            engine.replay()
        }
    }

    // MARK: - Lyrics

    /// Fetch synced lyrics for the current track in the background (cached in Rust).
    func loadLyrics(for track: Track) {
        let token = UUID()
        lyricsToken = token
        lyrics = nil
        isLoadingLyrics = true
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runDetached { CoreBridge.shared.fetchLyrics(track) }
            guard self.lyricsToken == token else { return }
            self.isLoadingLyrics = false
            switch result {
            case .success(let response):
                self.lyrics = response
            case .failure(let error):
                self.lyrics = LyricsResult(
                    lines: [],
                    synced: false,
                    source: "",
                    notice: error.message,
                    matchedTitle: nil,
                    matchedArtist: nil
                )
            }
        }
    }

    /// Toggle lyrics in the Now Playing overlay; opens the overlay when needed.
    func toggleLyrics() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            showsLyrics.toggle()
            if showsLyrics && !isNowPlayingPresented && queue.current != nil {
                isNowPlayingPresented = true
            }
        }
    }

    // MARK: - Now Playing metadata

    func pushNowPlaying(track: Track, elapsed: Double, playing: Bool) {
        let token = UUID()
        nowPlayingArtworkToken = token
        let duration = engine.duration > 0 && engine.itemKey == track.key ? engine.duration : track.durationSeconds
        let cached = ArtworkStore.shared.cachedImage(for: track, maxPixel: 512)
        NowPlayingCenter.shared.update(
            track: track,
            duration: duration,
            elapsed: elapsed,
            isPlaying: playing,
            artwork: cached,
            isFavorite: isFavorite(track),
            shuffle: queue.shuffle,
            repeatMode: queue.repeatMode,
            queueIndex: queue.currentIndex,
            queueCount: queue.total
        )
        guard cached == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            if let image = await ArtworkStore.shared.image(for: track, maxPixel: 512) {
                guard self.nowPlayingArtworkToken == token,
                      self.queue.current?.sameIdentity(as: track) ?? false else { return }
                let dur = self.engine.duration > 0 ? self.engine.duration : track.durationSeconds
                NowPlayingCenter.shared.update(
                    track: track,
                    duration: dur,
                    elapsed: self.engine.currentTime,
                    isPlaying: self.engine.isPlaying,
                    artwork: image,
                    isFavorite: self.isFavorite(track),
                    shuffle: self.queue.shuffle,
                    repeatMode: self.queue.repeatMode,
                    queueIndex: self.queue.currentIndex,
                    queueCount: self.queue.total
                )
            }
        }
    }

    func syncNowPlayingCommandStates() {
        let fav = currentTrack.map { isFavorite($0) } ?? false
        NowPlayingCenter.shared.updateCommandStates(
            isFavorite: fav,
            shuffle: queue.shuffle,
            repeatMode: queue.repeatMode
        )
    }

    // MARK: - Queue editing

    func playNext(_ track: Track) {
        let t = bestTrack(for: track)
        guard case .success(let q) = bridge.queuePlayNext(t) else { return }
        let wasIdle = queue.current == nil
        queue = q
        showToast("将在下一首播放", icon: "text.line.first.and.arrowtriangle.forward")
        if wasIdle { pushNowPlaying(track: t, elapsed: 0, playing: false) }
        prefetchUpcoming()
    }

    func enqueue(_ track: Track) {
        let t = bestTrack(for: track)
        guard case .success(let q) = bridge.queueEnqueue(t) else { return }
        let wasIdle = queue.current == nil
        queue = q
        showToast("已添加到播放队列", icon: "text.append")
        if wasIdle { pushNowPlaying(track: t, elapsed: 0, playing: false) }
        prefetchUpcoming()
    }

    func removeQueueTrack(at index: Int) {
        let oldKey = queue.current?.key
        let oldIndex = queue.currentIndex
        let shouldAutoplay = engine.isPlaying || wantsPlayback
        guard case .success(let q) = bridge.queueRemove(index: index) else { return }
        queue = q
        if q.current == nil {
            resetPlayback()
        } else if q.currentIndex != oldIndex || q.current?.key != oldKey {
            startCurrent(autoplay: shouldAutoplay)
        }
        prefetchUpcoming()
    }

    /// Cancels any in-flight resolve/lyric loads and clears playback state.
    /// Bumping the tokens prevents a late resolve result from starting audio
    /// after the queue has been cleared or emptied.
    private func resetPlayback() {
        loadToken = UUID()
        beatToken = UUID()
        wantsPlayback = false
        resetAutoSkip()
        pendingTrackKey = nil
        isResolving = false
        lyricsToken = UUID()
        lyrics = nil
        isLoadingLyrics = false
        nowPlayingArtworkToken = UUID()
        engine.stop()
        resolved = nil
        waveform = []
        beatAnalysis = nil
        playbackError = nil
        NowPlayingCenter.shared.clear()
    }

    func moveUpcoming(from: Int, to: Int) {
        guard from != to else { return }
        guard case .success(let q) = bridge.queueMoveUpcoming(from: from, to: to) else { return }
        queue = q
        prefetchUpcoming()
    }

    func toggleShuffle() {
        let newValue = !queue.shuffle
        if newValue && queue.repeatMode != "off",
           case .success(let cleared) = bridge.queueSetRepeat("off")
        {
            queue = cleared
        }
        guard case .success(let q) = bridge.queueSetShuffle(newValue) else { return }
        queue = q
        syncNowPlayingCommandStates()
        showToast(
            newValue ? settings.t("随机播放已开启", "Shuffle On") : settings.t("随机播放已关闭", "Shuffle Off"),
            icon: "shuffle"
        )
        prefetchUpcoming()
    }

    func cycleRepeat() {
        let nextMode: String
        switch queue.repeatMode {
        case "off": nextMode = "all"
        case "all": nextMode = "one"
        default: nextMode = "off"
        }
        // Keep Shuffle and Sequential/Repeat modes mutually exclusive.
        if nextMode != "off" && queue.shuffle,
           case .success(let unshuffled) = bridge.queueSetShuffle(false)
        {
            queue = unshuffled
        }
        guard case .success(let q) = bridge.queueSetRepeat(nextMode) else { return }
        queue = q
        syncNowPlayingCommandStates()
        let label: String
        switch nextMode {
        case "all": label = settings.t("列表循环", "Repeat All")
        case "one": label = settings.t("单曲循环", "Repeat One")
        default: label = settings.t("顺序播放", "Repeat Off")
        }
        showToast(label, icon: nextMode == "one" ? "repeat.1" : "repeat")
    }

    func clearQueue() {
        guard case .success(let q) = bridge.queueClear() else { return }
        queue = q
        resetPlayback()
        showToast("播放队列已清空", icon: "trash")
    }

    // MARK: - Library actions

    func refreshLibrary() {
        if case .success(let state) = bridge.libraryState() {
            applyFullLibrary(state)
        }
    }

    func createPlaylist(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch bridge.createPlaylist(name: name) {
        case .success(let created):
            replacePlaylistInLibrary(created)
            withAnimation(.easeInOut(duration: 0.22)) { destination = .playlist(created.id) }
            showToast("已创建歌单「\(name)」", icon: "plus.circle.fill")
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func deletePlaylist(id: String) {
        guard let target = playlist(withId: id) else { return }
        switch bridge.deletePlaylist(id: id) {
        case .success:
            libraryMutationEpoch += 1
            library.playlists.removeAll { $0.id == id }
#if os(iOS)
            homeNavPath.removeAll { $0 == .playlist(id) }
            libraryNavPath.removeAll { $0 == .playlist(id) }
            searchNavPath.removeAll { $0 == .playlist(id) }
            iPadDetailNavPath.removeAll { $0 == .playlist(id) }
            if mobileTab == .playlist(id) {
                mobileTab = .allPlaylists
                destination = .allPlaylists
            } else if destination == .playlist(id) {
                destination = .home
            }
#else
            if destination == .playlist(id) {
                withAnimation(.easeInOut(duration: 0.22)) { destination = .home }
            }
#endif
            showToast("已删除歌单「\(target.name)」", icon: "trash.fill")
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func renamePlaylist(id: String, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch bridge.renamePlaylist(id: id, name: name) {
        case .success(let updated):
            replacePlaylistInLibrary(updated)
            showToast("歌单已重命名", icon: "pencil")
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func toggleFavorite(_ track: Track) {
        let t = bestTrack(for: track)
        let wasFavorite = isFavorite(track)
        switch bridge.toggleFavorite(t) {
        case .success(let res):
            favorites = res.favorites
            syncNowPlayingCommandStates()
            showToast(
                wasFavorite ? settings.t("已取消喜爱", "Removed from Favorites") : settings.t("已添加到喜爱", "Added to Favorites"),
                icon: wasFavorite ? "star" : "star.fill"
            )
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func addToPlaylist(_ track: Track, playlistId: String) {
        guard let target = playlist(withId: playlistId) else { return }
        let before = target.tracks.count
        let t = bestTrack(for: track)
        switch bridge.addTracks(playlistId: playlistId, tracks: [t]) {
        case .success(let updated):
            replacePlaylistInLibrary(updated)
            let after = updated.tracks.count
            if after > before {
                showToast("已添加到「\(target.name)」", icon: "text.badge.plus")
            } else {
                showToast("「\(target.name)」里已经有这首歌了", icon: "info.circle.fill")
            }
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func removeTrackFromPlaylist(playlistId: String, trackKey: String) {
        switch bridge.removeTrack(playlistId: playlistId, trackKey: trackKey) {
        case .success(let updated):
            replacePlaylistInLibrary(updated)
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func moveTrackInPlaylist(playlistId: String, fromKey: String, toKey: String) {
        guard let playlist = playlist(withId: playlistId),
              let from = playlist.tracks.firstIndex(where: { $0.key == fromKey }),
              let to = playlist.tracks.firstIndex(where: { $0.key == toKey }),
              from != to else { return }
        switch bridge.moveTrack(playlistId: playlistId, from: from, to: to) {
        case .success(let updated):
            replacePlaylistInLibrary(updated)
        case .failure(let error):
            showToast(error.message, icon: "exclamationmark.triangle.fill")
        }
    }

    func recordPlay(_ track: Track) {
        recordPlayGeneration += 1
        let generation = recordPlayGeneration
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                CoreBridge.shared.recordPlay(track)
            }.value
            guard let self, generation == self.recordPlayGeneration, case .success(let res) = result else { return }
            if self.recent != res.recent {
                self.recent = res.recent
            }
        }
    }

    // MARK: - Search

    func submitSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchQuery = q
        runSearch(q)
    }

    func selectPlatform(_ platform: SearchPlatform) {
        guard platform != searchPlatform else { return }
        searchPlatform = platform
        if !submittedQuery.isEmpty {
            runSearch(submittedQuery)
        } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            submitSearch()
        }
    }

    func useSuggestion(_ text: String) {
        searchQuery = text
        submitSearch()
    }

    func clearSearch() {
        searchGeneration += 1
        searchQuery = ""
        submittedQuery = ""
        searchResults = []
        searchNotice = nil
        searchError = nil
        isSearching = false
    }

    func runSearch(_ rawQuery: String) {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchGeneration += 1
        let generation = searchGeneration
        submittedQuery = q
        isSearching = true
        searchError = nil
        searchNotice = nil
        searchResults = []
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runDetached {
                CoreBridge.shared.search(source: "all", query: q, limit: 24)
            }
            guard generation == self.searchGeneration else { return }
            self.isSearching = false
            switch result {
            case .success(let response):
                self.searchResults = response.tracks
                self.searchNotice = response.notice
                if response.tracks.isEmpty {
                    self.searchError = "没有找到相关歌曲，换个关键词试试"
                }
            case .failure(let error):
                self.searchError = error.message
            }
        }
    }

    // MARK: - Import

    func performImport(mode: String, payload: String, source: String?, name: String?) async -> Result<ImportResponse, CoreError> {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ImportRequest(
            mode: mode,
            payload: payload,
            source: source,
            name: (trimmedName?.isEmpty ?? true) ? nil : trimmedName
        )
        let result = await runDetached { CoreBridge.shared.importPlaylist(request) }
        if case .success(let response) = result {
            replacePlaylistInLibrary(response.playlist)
            if response.missed.isEmpty {
                importMissed[response.playlist.id] = nil
            } else {
                importMissed[response.playlist.id] = response.missed
                // Keep only a bounded number of playlists' missed lists in memory.
                let keys = Array(importMissed.keys)
                for key in keys where importMissed.count > 8 {
                    if key != response.playlist.id {
                        importMissed[key] = nil
                    }
                }
            }
            withAnimation(.easeInOut(duration: 0.22)) {
                destination = .playlist(response.playlist.id)
            }
            var text = "已导入「\(response.playlist.name)」共 \(response.playlist.tracks.count) 首"
            if !response.missed.isEmpty {
                text += "，\(response.missed.count) 首未匹配（详情见歌单顶部说明）"
            } else if let note = response.notice, !note.isEmpty {
                text = note
            }
            // Truncate only the toast text length; full detail stays on the playlist page.
            let toastText = text.count > 140 ? String(text.prefix(140)) + "…" : text
            showToast(toastText, icon: response.missed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
        }
        return result
    }

    // MARK: - Cache

    func refreshCacheStats() {
        cacheStatsGeneration += 1
        let generation = cacheStatsGeneration
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                CoreBridge.shared.cacheStats()
            }.value
            guard let self, generation == self.cacheStatsGeneration else { return }
            if case .success(let stats) = result {
                self.cacheStats = stats
            }
        }
    }

    func clearCache(_ what: String) {
        guard !isClearingCache else { return }
        isClearingCache = true
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runDetached { CoreBridge.shared.cacheClear(what: what) }
            self.isClearingCache = false
            switch result {
            case .success(let stats):
                self.cacheStats = stats
                if what == "audio" || what == "all" {
                    self.prefetchDoneKeys.removeAll()
                    self.prefetchUpcoming()
                }
                let label: String
                switch what {
                case "audio": label = "音频缓存"
                case "covers": label = "封面缓存"
                case "catalog": label = "曲库索引"
                default: label = "全部缓存"
                }
                self.showToast("已清理\(label)", icon: "sparkles")
            case .failure(let error):
                self.showToast(error.message, icon: "exclamationmark.triangle.fill")
            }
        }
    }
}
