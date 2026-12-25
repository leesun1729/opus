import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum Destination: Hashable {
        case home
        case search
        case favorites
        case recent
        case playlist(String)
        case settings
    }

    enum SearchPlatform: String, CaseIterable, Identifiable {
        case bilibili
        case netease
        case qq
        case kugou
        case kuwo
        case migu

        var id: String { rawValue }

        /// Compact label used in the segmented platform picker.
        var title: String {
            switch self {
            case .bilibili: return "Bilibili"
            case .netease: return "网易云"
            case .qq: return "QQ"
            case .kugou: return "酷狗"
            case .kuwo: return "酷我"
            case .migu: return "咪咕"
            }
        }

        var fullName: String {
            switch self {
            case .bilibili: return "Bilibili"
            case .netease: return "网易云音乐"
            case .qq: return "QQ音乐"
            case .kugou: return "酷狗音乐"
            case .kuwo: return "酷我音乐"
            case .migu: return "咪咕音乐"
            }
        }

        var symbol: String {
            switch self {
            case .bilibili: return "play.tv.fill"
            case .netease: return "music.note.list"
            case .qq: return "music.note"
            case .kugou: return "music.quarternote.3"
            case .kuwo: return "waveform"
            case .migu: return "dot.radiowaves.left.and.right"
            }
        }

        var placeholder: String {
            self == .bilibili ? "搜索歌曲、歌手、MV…" : "搜索\(fullName)曲库…"
        }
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
        didSet { rebuildPlaylistTrackIndex() }
    }
    /// Kept separate from `library` so `recordPlay` and favorite toggles do not
    /// invalidate playlist/sidebar views, and never clobber concurrent edits.
    var favorites: [Track] = [] {
        didSet {
            // Favorites are queried by every visible row. Keep an O(1) lookup
            // index instead of scanning the whole favorites array per row.
            let next = Set(favorites.map(\.key))
            if next != favoriteKeys { favoriteKeys = next }
        }
    }
    var recent: [Track] = []
    private var favoriteKeys: Set<String> = []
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
    var isFullScreen = false
    var toast: ToastMessage?

    // Cache
    var cacheStats: CacheStats?
    var isClearingCache = false

    // Search
    var searchPlatform: SearchPlatform = .bilibili
    var searchQuery: String = ""
    var submittedQuery: String = ""
    var searchResults: [Track] = []
    var searchNotice: String?
    var isSearching = false
    var searchError: String?

    // MARK: - Init

    init() {
        engine.volume = min(1, max(0, settings.playbackVolume))
        engine.onVolumeChanged = { [weak self] value in
            guard let self else { return }
            let clamped = min(1, max(0, value))
            if self.settings.playbackVolume != clamped {
                self.settings.playbackVolume = clamped
            }
        }
        engine.onTrackEnded = { [weak self] in self?.trackDidEnd() }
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

        if case .success(let state) = bridge.libraryState() {
            library = state
            favorites = state.favorites
            recent = state.recent
        }
        rebuildPlaylistTrackIndex()
        favoriteKeys = Set(favorites.map(\.key))
        if case .success(let q) = bridge.queueState() {
            queue = q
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
        let result = await runDetached { CoreBridge.shared.bootstrap() }
        if case .success(let state) = result {
            applyFullLibrary(state, mergeOnlyIfMutatedSince: epochAtStart)
        }
        isBootstrapping = false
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
            let _ = await Task.detached(priority: .utility) {
                CoreBridge.shared.resolve(target)
            }.value
            guard let self else { return }
            // Remember failures too so a bad source does not retry in a loop;
            // an explicit play can still resolve it again.
            self.prefetchDoneKeys.insert(key)
            self.prefetchKey = nil
            self.prefetchTask = nil
            // Queue edits may have changed the upcoming track while we worked.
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
        if !queue.shuffle, case .success(let q) = bridge.queueSetShuffle(true) {
            queue = q
        }
        playContext(tracks, startingAt: start)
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
        preserveSkipState: Bool = false
    ) {
        guard let track = queue.current else { return }
        if !preserveSkipState {
            resetAutoSkip()
        }
        if autoplay {
            wantsPlayback = true
        }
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
                    durationHint: durationSec
                )
                self.pushNowPlaying(track: playable, elapsed: 0, playing: shouldPlay)
                self.recordPlay(playable)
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
            stopAfterFailure(toastText: "「\(failedTrack.title)」暂无可用音源")
            return
        }
        if autoSkipCount >= Self.maxConsecutiveAutoSkips {
            stopAfterFailure(toastText: "连续 \(autoSkipCount) 首曲目暂无音源，已暂停播放")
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
            stopAfterFailure(toastText: "「\(failedTrack.title)」暂无可用音源")
            return
        }

        if direction == .forward && nextQueue.atEnd {
            let text = autoSkipCount > 1
                ? "已跳过 \(autoSkipCount) 首无音源曲目，队列已播放完毕"
                : "「\(failedTrack.title)」暂无音源，已到达队列末尾"
            stopAfterFailure(toastText: text)
            return
        }

        guard let nextTrack = nextQueue.current else {
            stopAfterFailure(toastText: "「\(failedTrack.title)」暂无可用音源")
            return
        }

        let nextSlot = QueueSlot(index: nextQueue.currentIndex, key: nextTrack.key)
        if autoSkipVisited.contains(nextSlot) {
            queue = nextQueue
            let text: String
            if direction == .backward && nextSlot.index == failedIndex {
                text = "「\(failedTrack.title)」暂无音源，已到达队列开头"
            } else {
                text = "队列中所有曲目均暂无可用音源"
            }
            stopAfterFailure(toastText: text)
            return
        }

        engine.stop()
        queue = nextQueue
        let arrowText = direction == .backward ? "上一首" : "下一首"
        showToast("「\(failedTrack.title)」暂无音源，已自动跳到\(arrowText)", icon: "forward.end.fill")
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
            startCurrent(autoplay: true, skipDirection: .forward)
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
            artwork: cached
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
                    artwork: image
                )
            }
        }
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
        guard case .success(let q) = bridge.queueSetShuffle(newValue) else { return }
        queue = q
        showToast(newValue ? "随机播放已开启" : "随机播放已关闭", icon: "shuffle")
        prefetchUpcoming()
    }

    func cycleRepeat() {
        let nextMode: String
        switch queue.repeatMode {
        case "off": nextMode = "all"
        case "all": nextMode = "one"
        default: nextMode = "off"
        }
        guard case .success(let q) = bridge.queueSetRepeat(nextMode) else { return }
        queue = q
        let label: String
        switch nextMode {
        case "all": label = "列表循环"
        case "one": label = "单曲循环"
        default: label = "重复播放已关闭"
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
            if destination == .playlist(id) {
                withAnimation(.easeInOut(duration: 0.22)) { destination = .home }
            }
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
            showToast(wasFavorite ? "已取消收藏" : "已添加到收藏", icon: wasFavorite ? "heart" : "heart.fill")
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
        let platform = searchPlatform
        submittedQuery = q
        isSearching = true
        searchError = nil
        searchNotice = nil
        searchResults = []
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runDetached {
                CoreBridge.shared.search(source: platform.rawValue, query: q, limit: 24)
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
