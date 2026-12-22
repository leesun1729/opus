#if DEBUG || AURA_BENCH
import AppKit
import Foundation

/// Debug-only scripted scenarios used to visually smoke-test the UI from the
/// command line (`AURA_DEMO=<scenario>` when running a debug build).
@MainActor
extension AppModel {
    func runDemoScenario(_ scenario: String) async {
        func log(_ message: String) {
            print("[DEMO] \(message)")
            fflush(stdout)
        }

        var waited = 0
        while isBootstrapping && waited < 600 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        log("ready \(scenario) playlists=\(library.playlists.count)")

        switch scenario {
        case "home":
            log("stage home playlists=\(library.playlists.count)")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "nowplaying":
            guard let playlist = library.playlists.first, !playlist.tracks.isEmpty else { return log("no playlist") }
            playPlaylist(playlist, startingAt: 0)
            await waitForResolution()
            log("resolved preview=\(resolved?.preview ?? false) dur=\(resolved?.durationMs ?? 0) peaks=\(waveform.count)")
            await waitForLyrics()
            log("lyrics lines=\(lyrics?.lines.count ?? 0) synced=\(lyrics?.synced ?? false) source=\(lyrics?.source ?? "-") notice=\(lyrics?.notice ?? "-")")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let lines = lyrics?.lines, !lines.isEmpty {
                let targetIndex = min(lines.count - 1, max(0, lines.count / 3))
                let line = lines[targetIndex]
                engine.seek(to: line.timeSeconds + 0.55)
                log("seek lyric idx=\(targetIndex) t=\(line.timeSeconds) text=\(line.text.prefix(24))")
            } else {
                engine.seek(to: max(1, engine.duration * 0.37))
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            isNowPlayingPresented = true
            log("stage nowplaying t=\(engine.currentTime) playing=\(engine.isPlaying)")
            try? await Task.sleep(nanoseconds: 14_000_000_000)

        case "search":
            destination = .search
            searchPlatform = .bilibili
            searchQuery = "周杰伦"
            submitSearch()
            await waitForSearch()
            log("stage search count=\(searchResults.count)")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "search_lx":
            destination = .search
            searchPlatform = .netease
            searchQuery = ProcessInfo.processInfo.environment["AURA_SEARCH_QUERY"] ?? "周杰伦 晴天"
            submitSearch()
            await waitForSearch()
            log("stage search_lx platform=\(searchPlatform.rawValue) count=\(searchResults.count) first=\(searchResults.first?.title ?? "-")")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "search_qq":
            destination = .search
            searchPlatform = .qq
            searchQuery = ProcessInfo.processInfo.environment["AURA_SEARCH_QUERY"] ?? "周杰伦 晴天"
            submitSearch()
            await waitForSearch()
            log("stage search_qq platform=\(searchPlatform.rawValue) count=\(searchResults.count) first=\(searchResults.first?.title ?? "-")")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "nowplaying_info":
            guard let playlist = library.playlists.first, !playlist.tracks.isEmpty else { return log("no playlist") }
            playPlaylist(playlist, startingAt: 0)
            await waitForResolution()
            await waitForLyrics()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            showsLyrics = false
            isNowPlayingPresented = true
            log("stage nowplaying_info t=\(engine.currentTime) lyrics=\(showsLyrics)")
            try? await Task.sleep(nanoseconds: 14_000_000_000)

        case "import_link":
            let url = ProcessInfo.processInfo.environment["AURA_IMPORT_URL"]
                ?? "https://m.kugou.com/songlist/gcid_3zg9pt6xzoz0af/?src_cid=3zg9pt6xzoz0af&uid=854963268&chl=link&iszlist=1"
            let result = await performImport(mode: "link", payload: url, source: nil, name: nil)
            switch result {
            case .success(let response):
                log("import_link ok source=\(response.playlist.source) tracks=\(response.playlist.tracks.count) missed=\(response.missed.count) notice=\(response.notice ?? "-")")
            case .failure(let error):
                log("import_link failed \(error.message)")
            }
            log("stage import_link")
            try? await Task.sleep(nanoseconds: 12_000_000_000)

        case "queue_np":
            guard let playlist = library.playlists.first else { return log("no playlist") }
            playPlaylist(playlist, startingAt: 0)
            await waitForResolution()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await waitForLyrics()
            log("queue_np lyrics lines=\(lyrics?.lines.count ?? 0) source=\(lyrics?.source ?? "-")")
            isNowPlayingPresented = true
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            isQueuePresented = true
            log("stage queue_np")
            try? await Task.sleep(nanoseconds: 14_000_000_000)

        case "queue":
            guard let playlist = library.playlists.first else { return log("no playlist") }
            playPlaylist(playlist, startingAt: 0)
            await waitForResolution()
            if playlist.tracks.count > 2 { playNext(playlist.tracks[2]) }
            if playlist.tracks.count > 4 { enqueue(playlist.tracks[4]) }
            isQueuePresented = true
            log("stage queue upNext=\(queue.upNext.count)")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "import":
            isImportPresented = true
            log("stage import")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "playlist":
            guard let playlist = library.playlists.first else { return log("no playlist") }
            playPlaylist(playlist, startingAt: 0)
            await waitForResolution()
            destination = .playlist(playlist.id)
            log("stage playlist tracks=\(playlist.tracks.count)")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "favorites":
            guard let playlist = library.playlists.first, !playlist.tracks.isEmpty else { return log("no playlist") }
            toggleFavorite(playlist.tracks[0])
            if playlist.tracks.count > 1 { toggleFavorite(playlist.tracks[1]) }
            playPlaylist(playlist, startingAt: 0)
            await waitForResolution()
            destination = .favorites
            log("stage favorites")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "import_run":
            let result = await performImport(
                mode: "text",
                payload: "1. 周杰伦 晴天\n2. 林俊杰 江南\n3. 陈奕迅 十年",
                source: "bilibili",
                name: "Demo 导入歌单"
            )
            switch result {
            case .success(let response): log("import_run ok tracks=\(response.playlist.tracks.count) missed=\(response.missed.count)")
            case .failure(let error): log("import_run failed \(error.message)")
            }

        case "settings":
            destination = .settings
            log("stage settings keep=\(settings.closeWindowKeepsPlaying) motion=\(settings.lyricsMotionEnabled) translation=\(settings.lyricsTranslationEnabled) volume=\(settings.playbackVolume)")
            if ProcessInfo.processInfo.environment["AURA_SCROLL_BOTTOM"] == "1" {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                // Test-private traversal: bring the lowest section into the
                // viewport without relying on external UI automation.
                if let window = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain }),
                   let root = window.contentView {
                    let scrolls = debugSubviews(of: root).compactMap { $0 as? NSScrollView }
                    log("scrollViews=\(scrolls.count) kinds=\(scrolls.map { String(describing: type(of: $0)) }.joined(separator: ","))")
                    if let target = scrolls.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
                       let document = target.documentView {
                        let maxY = max(0, document.bounds.height - target.contentView.bounds.height)
                        target.contentView.scroll(to: NSPoint(x: 0, y: maxY))
                        target.reflectScrolledClipView(target.contentView)
                        log("scrolled bottom y=\(maxY) doc=\(document.bounds.height) clip=\(target.contentView.bounds.height)")
                    }
                }
            }
            for _ in 0..<45 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                log("settings keep=\(settings.closeWindowKeepsPlaying) motion=\(settings.lyricsMotionEnabled) translation=\(settings.lyricsTranslationEnabled) volume=\(String(format: "%.2f", settings.playbackVolume))")
            }

        case "large_playlist":
            let count = Int(ProcessInfo.processInfo.environment["AURA_LARGE_COUNT"] ?? "") ?? 5_000
            let imported = library.playlists.first { $0.source == "json" || $0.source == "m3u" || $0.source == "m3u8" }
            let created = imported?.createdAt ?? Int64(Date().timeIntervalSince1970)
            let tracks: [Track] = (0..<count).map { index in
                Track(
                    id: "stress-\(index)",
                    source: "local",
                    title: String(format: "Imported Song %05d", index + 1),
                    artist: "Aura Stress Test · Artist \(index % 24 + 1)",
                    album: "Large Imported Playlist",
                    durationMs: 165_000 + (index % 17) * 7_000
                )
            }
            let large = Playlist(
                id: "__debug_large_playlist__",
                name: "Performance · \(count.formatted()) tracks",
                source: "json",
                tracks: tracks,
                createdAt: created
            )
            library.playlists.append(large)
            destination = .playlist(large.id)
            log("stage large_playlist tracks=\(tracks.count)")
            for _ in 0..<35 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                log("large_playlist memoryMB=\(Int(Self.demoMemoryMB()))")
            }

        case "lyrics_demo":
            let demo = await prepareLyricsDemo()
            let env = ProcessInfo.processInfo.environment
            if let rawStart = env["AURA_LYRICS_START"], let start = Double(rawStart) {
                engine.seek(to: start)
                try? await Task.sleep(nanoseconds: 450_000_000)
                log("sought start=\(start) now=\(String(format: "%.2f", engine.currentTime))")
            }
            if env["AURA_LYRICS_PAUSE"] == "1" {
                engine.pause()
                try? await Task.sleep(nanoseconds: 250_000_000)
                log("paused now=\(String(format: "%.2f", engine.currentTime))")
            }
            destination = .home
            showsLyrics = true
            isNowPlayingPresented = true
            log("stage lyrics_demo key=\(demo.key) playing=\(engine.isPlaying) time=\(String(format: "%.2f", engine.currentTime)) lines=\(lyrics?.lines.count ?? 0)")
            // Keep reporting the transport while the test closes and reopens the window.
            for second in 1...50 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let visible = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.count
                log("lyrics_demo second=\(second) playing=\(engine.isPlaying) time=\(String(format: "%.2f", engine.currentTime)) visibleWindows=\(visible)")
            }

        case "window_lifecycle":
            func mainWindows() -> [NSWindow] {
                NSApp.windows.filter { !($0 is NSPanel) && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
            }
            func formattedTime() -> String { String(format: "%.2f", engine.currentTime) }
            let _ = await prepareLyricsDemo()
            destination = .home
            showsLyrics = true
            isNowPlayingPresented = true
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            log("stage window_lifecycle playing=\(engine.isPlaying) time=\(formattedTime()) visible=\(mainWindows().count)")
            guard let firstWindow = mainWindows().first else {
                log("window_lifecycle FAILED no initial window")
                break
            }
            let firstNumber = firstWindow.windowNumber
            firstWindow.performClose(nil)
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            let afterClose = mainWindows()
            let closeTime = engine.currentTime
            log("afterClose visible=\(afterClose.count) playing=\(engine.isPlaying) time=\(formattedTime())")
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            let backgroundTime = engine.currentTime
            log("backgroundStillPlaying playing=\(engine.isPlaying) time=\(formattedTime()) delta=\(String(format: "%.2f", backgroundTime - closeTime))")
            let appDelegate = NSApp.delegate as? AppDelegate
            let terminateAfterClose = appDelegate?.applicationShouldTerminateAfterLastWindowClosed(NSApp)
            log("delegateType=\(NSApp.delegate.map { String(describing: type(of: $0)) } ?? "nil") directCast=\(appDelegate != nil) directTerminate=\(String(describing: terminateAfterClose))")
            let handled = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: !mainWindows().isEmpty) ?? false
            log("dockReopen handled=\(handled)")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let reopened = mainWindows()
            let reopenedNumber = reopened.first?.windowNumber ?? -1
            log("afterReopen visible=\(reopened.count) reusedSameWindow=\(reopenedNumber == firstNumber) playing=\(engine.isPlaying) time=\(formattedTime()) delta=\(String(format: "%.2f", engine.currentTime - backgroundTime))")
            WindowCoordinator.shared.showSettings(for: self)
            try? await Task.sleep(nanoseconds: 900_000_000)
            log("afterShowSettings isSettings=\(destination == .settings) nowPlaying=\(isNowPlayingPresented) queue=\(isQueuePresented) visible=\(mainWindows().count)")
            if let secondWindow = mainWindows().first { secondWindow.performClose(nil) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            log("secondClose visible=\(mainWindows().count) playing=\(engine.isPlaying) time=\(formattedTime())")
            WindowCoordinator.shared.showSettings(for: self)
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            log("settingsFromClosedWindow isSettings=\(destination == .settings) visible=\(mainWindows().count) playing=\(engine.isPlaying) time=\(formattedTime())")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            settings.closeWindowKeepsPlaying = true
            settings.lyricsMotionEnabled = false
            settings.lyricsTranslationEnabled = false
            settings.playbackVolume = 0.37
            engine.volume = 0.37
            try? await Task.sleep(nanoseconds: 350_000_000)
            log("mutated keep=\(settings.closeWindowKeepsPlaying) motion=\(settings.lyricsMotionEnabled) translation=\(settings.lyricsTranslationEnabled) volume=\(String(format: "%.2f", engine.volume))")
            settings.restoreDefaults()
            engine.volume = AppSettings.defaultPlaybackVolume
            try? await Task.sleep(nanoseconds: 350_000_000)
            log("restored keep=\(settings.closeWindowKeepsPlaying) motion=\(settings.lyricsMotionEnabled) translation=\(settings.lyricsTranslationEnabled) volume=\(String(format: "%.2f", engine.volume))")
            try? await Task.sleep(nanoseconds: 2_000_000_000)

        case "window_quit":
            func mainWindow() -> NSWindow? {
                NSApp.windows.first { !($0 is NSPanel) && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
            }
            let _ = await prepareLyricsDemo()
            settings.closeWindowKeepsPlaying = false
            isNowPlayingPresented = true
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let delegate = NSApp.delegate as? AppDelegate
            let shouldTerminate = delegate?.applicationShouldTerminateAfterLastWindowClosed(NSApp) ?? false
            log("stage window_quit shouldTerminateAfterClose=\(shouldTerminate) playing=\(engine.isPlaying) window=\(mainWindow()?.windowNumber ?? -1)")
            mainWindow()?.performClose(nil)
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            log("window_quit stillAliveAfterLastWindowClosed")

        case "prefetch_switch":
            guard let path = ProcessInfo.processInfo.environment["AURA_PREFETCH_TRACKS"],
                  let raw = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let tracks = try? JSONDecoder().decode([Track].self, from: raw),
                  tracks.count >= 2 else { return log("prefetch_switch invalid fixtures") }
            let started = Date()
            playContext(tracks, startingAt: 0)
            while isResolving { try? await Task.sleep(nanoseconds: 20_000_000) }
            let coldMs = Int(Date().timeIntervalSince(started) * 1000)
            log("prefetch cold_ms=\(coldMs) cached=\(resolved?.cached ?? false) quality=\(resolved?.quality ?? "-") preview=\(resolved?.preview ?? true) error=\(playbackError ?? "-")")
            log("prefetch started_key=\(prefetchKey ?? "-") active=\(prefetchTask != nil) target=\(tracks[1].title)")
            let delay = Double(ProcessInfo.processInfo.environment["AURA_PREFETCH_SWITCH_DELAY_MS"] ?? "") ?? -1
            if delay >= 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
            } else {
                let deadline = Date().addingTimeInterval(28)
                while prefetchTask != nil && Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            let remainMs = prefetchTask == nil ? 0 : Int(Date().timeIntervalSince(started) * 1000) - coldMs
            let switchStarted = Date()
            next()
            while isResolving { try? await Task.sleep(nanoseconds: 20_000_000) }
            let switchMs = Int(Date().timeIntervalSince(switchStarted) * 1000)
            log("prefetch switch_ms=\(switchMs) after_cold_ms=\(remainMs) cached=\(resolved?.cached ?? false) quality=\(resolved?.quality ?? "-") preview=\(resolved?.preview ?? true) key=\(resolved?.track.key ?? "-") error=\(playbackError ?? "-")")
            await waitForResolution()
            log("prefetch ready engine_duration=\(String(format: "%.2f", engine.duration))")
            try? await Task.sleep(nanoseconds: 300_000_000)
            log("prefetch next_key=\(prefetchKey ?? "-") active=\(prefetchTask != nil)")
            fflush(stdout)
            NSApp.terminate(nil)

        case "autoskip_failure":
            // Self-contained end-to-end verification of playback auto-skip:
            // missing local files fail deterministically without network access,
            // while silent WAVs exercise real AVPlayer loading & playback.
            func makeSilentWav(_ name: String) -> URL {
                let seconds: UInt32 = 3
                let sampleRate: UInt32 = 8_000
                let dataSize = seconds * sampleRate * 2
                func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
                    var little = value.littleEndian
                    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
                }
                var wav = Data()
                wav.append(contentsOf: Array("RIFF".utf8))
                append(UInt32(36) + dataSize, to: &wav)
                wav.append(contentsOf: Array("WAVEfmt ".utf8))
                append(UInt32(16), to: &wav)
                append(UInt16(1), to: &wav)
                append(UInt16(1), to: &wav)
                append(sampleRate, to: &wav)
                append(sampleRate * 2, to: &wav)
                append(UInt16(2), to: &wav)
                append(UInt16(16), to: &wav)
                wav.append(contentsOf: Array("data".utf8))
                append(dataSize, to: &wav)
                wav.append(Data(count: Int(dataSize)))
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try? wav.write(to: url, options: .atomic)
                return url
            }
            let wav1 = makeSilentWav("opus-autoskip-1.wav")
            let wav2 = makeSilentWav("opus-autoskip-2.wav")
            let bad1 = Track(id: "/nonexistent/opus-missing-1.mp3", source: "local", title: "缺失曲目1", artist: "测试", localPath: "/nonexistent/opus-missing-1.mp3")
            let bad2 = Track(id: "/nonexistent/opus-missing-2.mp3", source: "local", title: "缺失曲目2", artist: "测试", localPath: "/nonexistent/opus-missing-2.mp3")
            let good1 = Track(id: wav1.path, source: "local", title: "正常曲目1", artist: "测试", durationMs: 3000, localPath: wav1.path)
            let good2 = Track(id: wav2.path, source: "local", title: "正常曲目2", artist: "测试", durationMs: 3000, localPath: wav2.path)

            // 1) Forward auto-skip past two unplayable tracks into a valid track.
            playContext([bad1, bad2, good1], startingAt: 0)
            for _ in 0..<80 {
                if !isResolving && engine.isPlaying && queue.currentIndex == 2 && engine.duration > 0 { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            log("autoskip_forward idx=\(queue.currentIndex ?? -1) title=\(queue.current?.title ?? "-") playing=\(engine.isPlaying) error=\(playbackError ?? "-") dur=\(String(format: "%.2f", engine.duration))")

            // 2) Backward auto-skip when pressing Previous lands on an unplayable track.
            playContext([good1, bad1, good2], startingAt: 2)
            for _ in 0..<80 {
                if !isResolving && engine.isPlaying && queue.currentIndex == 2 && engine.duration > 0 { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            previous()
            for _ in 0..<80 {
                if !isResolving && engine.isPlaying && queue.currentIndex == 0 && engine.duration > 0 { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            log("autoskip_backward idx=\(queue.currentIndex ?? -1) title=\(queue.current?.title ?? "-") playing=\(engine.isPlaying) error=\(playbackError ?? "-")")

            // 3) All-unplayable queue with repeat=all must stop cleanly without looping.
            if case .success(let q) = bridge.queueSetRepeat("all") { queue = q }
            playContext([bad1, bad2], startingAt: 0)
            for _ in 0..<80 {
                if !isResolving && playbackError != nil { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            log("autoskip_all_bad idx=\(queue.currentIndex ?? -1) playing=\(engine.isPlaying) wants=\(wantsPlayback) hasError=\(playbackError != nil) toast=\(toast?.text ?? "-")")

            try? FileManager.default.removeItem(at: wav1)
            try? FileManager.default.removeItem(at: wav2)
            fflush(stdout)
            NSApp.terminate(nil)

        default:
            log("unknown scenario")
        }
        log("done")
    }

    private func waitForResolution() async {
        for _ in 0..<450 {
            if !isResolving && resolved != nil { break }
            if !isResolving && playbackError != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // Give AVPlayer a moment to become ready and artwork to arrive.
        for _ in 0..<50 {
            if engine.duration > 0 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func waitForLyrics() async {
        for _ in 0..<150 {
            if !isLoadingLyrics && lyrics != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func waitForSearch() async {
        var idleTicks = 0
        for _ in 0..<400 {
            if isSearching {
                idleTicks = 0
            } else {
                idleTicks += 1
                if idleTicks >= 3 { break }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: - Deterministic visual-test fixtures

    private static func demoMemoryMB() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) / 1_048_576 : 0
    }

    /// A silent, local, 90-second WAV lets the lyrics and window lifecycle be
    /// tested without network access, user library data, or audible output.
    private func debugSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { debugSubviews(of: $0) }
    }

    private func prepareLyricsDemo() async -> Track {
        let seconds = 90
        let sampleRate: UInt32 = 8_000
        let dataSize = UInt32(seconds) * sampleRate * 2
        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize, to: &wav)
        wav.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16), to: &wav)
        append(UInt16(1), to: &wav)
        append(UInt16(1), to: &wav)
        append(sampleRate, to: &wav)
        append(sampleRate * 2, to: &wav)
        append(UInt16(2), to: &wav)
        append(UInt16(16), to: &wav)
        wav.append(contentsOf: Array("data".utf8))
        append(dataSize, to: &wav)
        wav.append(Data(count: Int(dataSize)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opus-lyrics-demo.wav")
        try? wav.write(to: url, options: .atomic)

        let track = Track(
            id: "lyrics-demo",
            source: "local",
            title: "Golden Hour",
            artist: "Aura Sessions",
            album: "Night Drive",
            durationMs: seconds * 1_000,
            localPath: url.path
        )
        var demoQueue = QueueView.empty
        demoQueue.tracks = [track]
        demoQueue.current = track
        demoQueue.currentIndex = 0
        demoQueue.total = 1
        queue = demoQueue
        resolved = ResolveResponse(
            track: track,
            localPath: url.path,
            durationMs: seconds * 1_000,
            preview: false,
            quality: "无损",
            bitrate: nil,
            format: "WAV",
            waveform: nil,
            cached: true,
            notice: nil
        )
        let phrases: [(String, String)] = [
            ("午后微风掠过窗边，把云染成了金色", "An afternoon breeze drifts past the window and paints the clouds gold"),
            ("我们沿着熟悉的长街慢慢走", "We walk slowly down the familiar avenue"),
            ("路口的灯忽明忽暗，像还没说完的话", "The crossing light flickers, like words we have not finished"),
            ("Time slows down when you are here", "有你在身边，时间就慢了下来"),
            ("把这一刻写进歌里，留给明天的自己", "Write this moment into a song for tomorrow"),
            ("晚风吹散了疲惫，也吹亮了远处的星", "The evening wind lifts our tiredness and brightens distant stars"),
            ("如果回忆有声音，它一定像这段旋律", "If memories had a sound, they would sound like this melody"),
            ("Let the chorus carry us home", "让副歌带我们回家"),
            ("穿过人海，我们仍会认出彼此的节奏", "Across the crowd, we still recognize each other's rhythm"),
            ("最后一个和弦落下，夜色温柔地回应", "The final chord falls, and the night answers softly"),
            ("Golden hour, stay a little longer", "金色时刻，请再停留一会儿"),
        ]
        let lines: [LyricLine] = phrases.enumerated().map { index, phrase in
            let start = 800 + index * 5_000
            // Authored fixture timing: CJK characters and English words get their own
            // ranges so the debug player exercises true word-level rendering only.
            let rawTokens = phrase.0.contains(" ")
                ? phrase.0.split(separator: " ").map(String.init)
                : phrase.0.map(String.init)
            var spans = rawTokens.map { max(1, $0.count) }
            // Give the last line a deliberately held closing word. This is an
            // authored harness only; provider word ranges are never altered.
            if index == phrases.count - 1, let last = spans.indices.last { spans[last] *= 5 }
            let total = spans.reduce(0, +)
            let from = Double(start) + 180
            let sung = Double(start + 4_400) - from
            var cursor = from
            var words: [LyricWord] = []
            for (tokenIndex, token) in rawTokens.enumerated() {
                let length = sung * Double(spans[tokenIndex]) / Double(total)
                let text = tokenIndex < rawTokens.count - 1 && phrase.0.contains(" ") ? token + " " : token
                words.append(LyricWord(startMs: Int(cursor.rounded()), endMs: Int((cursor + length).rounded()), text: text))
                cursor += length
            }
            return LyricLine(timeMs: start, endMs: start + 4_600, text: phrase.0, translation: phrase.1, words: words)
        }
        // Invalidate any metadata request kicked off by a persisted queue item
        // at launch; otherwise it can overwrite this authored fixture.
        // AURA_LYRICS_PLAIN strips the authored word spans for the classic-LRC
        // rendering and scroll performance path. This affects only the fixture.
        let plain = ProcessInfo.processInfo.environment["AURA_LYRICS_PLAIN"] == "1"
        var displayedLines = plain
            ? lines.map { LyricLine(timeMs: $0.timeMs, endMs: $0.endMs, text: $0.text, translation: $0.translation, words: []) }
            : lines
        if plain, ProcessInfo.processInfo.environment["AURA_LYRICS_LONG"] == "1", displayedLines.indices.contains(1) {
            // Exercise classic-LRC paragraph wrapping without changing its model.
            displayedLines[1].text = String(repeating: "我们沿着熟悉的长街慢慢走，", count: 5) + "直到星光落下。"
            displayedLines[1].translation = "We walk slowly down the familiar avenue, past the streetlights and evening wind, until the stars come out."
        }
        lyricsToken = UUID()
        lyrics = LyricsResult(
            lines: displayedLines,
            synced: true,
            source: "demo",
            notice: nil,
            matchedTitle: track.title,
            matchedArtist: track.artist
        )
        isLoadingLyrics = false
        engine.load(url: url, key: track.key, autoplay: true, durationHint: Double(seconds))
        try? await Task.sleep(nanoseconds: 200_000_000)
        return track
    }
}
#endif
