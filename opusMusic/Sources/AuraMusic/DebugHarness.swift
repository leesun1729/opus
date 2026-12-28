#if os(macOS) && (DEBUG || AURA_BENCH)
import AppKit
import Foundation
import CoreGraphics
import SwiftUI

/// Debug-only scripted scenarios used to visually smoke-test the UI from the
/// command line (`AURA_DEMO=<scenario>` when running a debug build).
@MainActor
extension AppModel {
    func runDemoScenario(_ scenario: String) async {
        func log(_ message: String) {
            print("[DEMO] \(message)")
            fflush(stdout)
        }

        // In demo mode `startup()` is skipped, so `isBootstrapping` (initially
        // true) would otherwise stay true for the full 60s wait cap.
        isBootstrapping = false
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

        case "promo_record":
            let outDir = ProcessInfo.processInfo.environment["AURA_PROMO_OUT"] ?? "/tmp/opus-promo-rec"
            try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
            func cgRectString(_ window: NSWindow) -> String {
                let f = window.frame
                let screenH = NSScreen.screens.first?.frame.height ?? 1080
                let cgY = Int((screenH - f.maxY).rounded())
                return "\(Int(f.minX.rounded())),\(cgY),\(Int(f.width.rounded())),\(Int(f.height.rounded()))"
            }
            func snap(_ window: NSWindow, _ filename: String) async {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                let reqURL = URL(fileURLWithPath: outDir).appendingPathComponent(".cap_req")
                let doneURL = URL(fileURLWithPath: outDir).appendingPathComponent(".cap_done")
                try? FileManager.default.removeItem(at: doneURL)
                let payload = "\(filename)|\(window.windowNumber)|\(cgRectString(window))"
                try? payload.write(to: reqURL, atomically: true, encoding: .utf8)
                log("promo_record snap \(payload)")
                for _ in 0..<150 {
                    if FileManager.default.fileExists(atPath: doneURL.path) { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            func startRec(_ window: NSWindow, _ filename: String, duration: Double) {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                let reqURL = URL(fileURLWithPath: outDir).appendingPathComponent(".rec_req")
                let doneURL = URL(fileURLWithPath: outDir).appendingPathComponent(".rec_done")
                try? FileManager.default.removeItem(at: doneURL)
                let payload = String(format: "%@|%.1f|%@", filename, duration, cgRectString(window))
                try? payload.write(to: reqURL, atomically: true, encoding: .utf8)
                log("promo_record rec_start \(payload)")
            }
            func waitRecDone() async {
                let doneURL = URL(fileURLWithPath: outDir).appendingPathComponent(".rec_done")
                for _ in 0..<240 {
                    if FileManager.default.fileExists(atPath: doneURL.path) { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                log("promo_record rec_done")
            }
            func smoothScrollDown(_ window: NSWindow, pixels: CGFloat, steps: Int = 60, stepNs: UInt64 = 38_000_000) async {
                guard let root = window.contentView else { return }
                let scrolls = debugSubviews(of: root).compactMap { $0 as? NSScrollView }
                guard let target = scrolls.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
                      let doc = target.documentView else { return }
                let startY = target.contentView.bounds.origin.y
                let maxY = max(0, doc.bounds.height - target.contentView.bounds.height)
                let endY = min(maxY, startY + pixels)
                for i in 1...steps {
                    let u = Double(i) / Double(steps)
                    let eased = u < 0.5 ? 2.0 * u * u : 1.0 - pow(-2.0 * u + 2.0, 2.0) / 2.0
                    let y = startY + (endY - startY) * CGFloat(eased)
                    target.contentView.scroll(to: NSPoint(x: 0, y: y))
                    target.reflectScrolledClipView(target.contentView)
                    try? await Task.sleep(nanoseconds: stepNs)
                }
            }

            var mainWin: NSWindow?
            for _ in 0..<60 {
                mainWin = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain })
                if mainWin != nil { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let win = mainWin else {
                log("promo_record FAILED no main window")
                fflush(stdout)
                NSApp.terminate(nil)
                break
            }
            win.setContentSize(NSSize(width: 1360, height: 860))
            win.center()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            let savedVolume = engine.volume
            engine.volume = 0 // mute in memory only — never mutate persisted settings
            // Wait for discovery & synced cloud playlists from the user's real account
            if discovery.recommendedPlaylists.isEmpty && discovery.recommendedSongs.isEmpty {
                await refreshDiscoveryAsync(showFeedback: false)
            }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let syncedCandidates = orderedSyncedCloudPlaylists
            log("promo_record real_account synced=\(syncedCandidates.count) recPlaylists=\(discovery.recommendedPlaylists.count) recSongs=\(discovery.recommendedSongs.count) local=\(library.playlists.count)")

            // Choose a rich playlist with a cover image (prefer user's real synced cloud playlist!)
            let plCandidate = syncedCandidates.first(where: { !$0.normalizedCoverUrl.isEmpty && $0.trackCount >= 8 })
                ?? syncedCandidates.first(where: { !$0.normalizedCoverUrl.isEmpty })
                ?? discovery.recommendedPlaylists.first(where: { !$0.normalizedCoverUrl.isEmpty })
            var trackPool: [Track] = discovery.dailySongs + discovery.recommendedSongs
            if let pl = plCandidate {
                loadRemotePlaylistIfNeeded(pl)
                for _ in 0..<60 {
                    if let d = remotePlaylistCache[pl.routeKey], !d.tracks.isEmpty {
                        trackPool = d.tracks + trackPool
                        break
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }
            for lp in library.playlists { trackPool += lp.tracks }

            let onlyAMLL = ProcessInfo.processInfo.environment["AURA_PROMO_ONLY_AMLL"] == "1"
            if !onlyAMLL {
                // Clip 1: Home Light -> Dark -> Real Ambient Cloud Playlist + Smooth Scroll (6.5s)
                isNowPlayingPresented = false
                destination = .home
                NSApp.appearance = NSAppearance(named: .aqua)
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                await snap(win, "mac_home_light.png")

                CGWarpMouseCursorPosition(CGPoint(x: 8, y: 8))
                startRec(win, "raw_mac_home_ambient.mov", duration: 6.5)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                NSApp.appearance = NSAppearance(named: .darkAqua)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await snap(win, "mac_home_dark.png")
                if let pl = plCandidate {
                    destination = .remotePlaylist(pl)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    await smoothScrollDown(win, pixels: 420, steps: 50, stepNs: 40_000_000)
                    await snap(win, "mac_playlist.png")
                }
                await waitRecDone()
            }

            // Pick a live track with word-timed AMLL lyrics (prefer dense chorus lines!)
            var chosenTrack: Track?
            var chosenStartSec: Double?
            for candidate in trackPool.prefix(10) {
                playContext([candidate], startingAt: 0)
                await waitForResolution()
                await waitForLyrics()
                let lines = lyrics?.lines ?? []
                let lineCount = lines.count
                let hasWords = lines.contains(where: { $0.words.count >= 6 })
                log("promo_record candidate=\(candidate.title) lines=\(lineCount) hasDenseWords=\(hasWords) resolved=\(resolved != nil)")
                if resolved != nil && lineCount >= 10 && hasWords {
                    // Search for the densest consecutive 3-line chorus window
                    var bestK: Int?
                    var bestScore = Double.greatestFiniteMagnitude
                    for k in 0..<(lines.count - 3) {
                        let a = lines[k], b = lines[k + 1], c = lines[k + 2]
                        let okLen = a.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 6
                            && b.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 6
                            && c.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 6
                        let okWords = a.words.count >= 6 && b.words.count >= 6 && c.words.count >= 6
                        let span = c.timeSeconds - a.timeSeconds
                        if okLen && okWords && span >= 3.0 && span <= 9.5 {
                            let earlyPenalty = a.timeSeconds < 15.0 ? 10.0 : 0.0
                            let score = span + earlyPenalty
                            if score < bestScore {
                                bestScore = score
                                bestK = k
                            }
                        }
                    }
                    if let k = bestK {
                        chosenTrack = candidate
                        chosenStartSec = max(0, lines[k].timeSeconds - 0.35)
                        log("promo_record picked_chorus k=\(k) t0=\(String(format: "%.2f", lines[k].timeSeconds)) span=\(String(format: "%.2f", lines[k+2].timeSeconds - lines[k].timeSeconds)) l0=\(lines[k].text) | l1=\(lines[k+1].text) | l2=\(lines[k+2].text)")
                        break
                    }
                    if chosenTrack == nil {
                        chosenTrack = candidate
                    }
                }
            }

            if let _ = chosenTrack {
                let startSec: Double
                if let picked = chosenStartSec {
                    startSec = picked
                } else if let lines = lyrics?.lines, let rich = lines.first(where: { $0.words.count >= 6 && $0.timeSeconds >= 15.0 }) {
                    startSec = max(0, rich.timeSeconds - 0.35)
                } else {
                    startSec = max(12.0, engine.duration * 0.28)
                }
                engine.volume = 0
                showsLyrics = true
                isNowPlayingPresented = true
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                engine.seek(to: startSec)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                engine.play()
                try? await Task.sleep(nanoseconds: 350_000_000)

                // Move cursor outside the recorded window rect so no stray arrow appears
                CGWarpMouseCursorPosition(CGPoint(x: 8, y: 8))

                // Clip 2: Live 60fps AMLL word-by-word lyrics (8.0s)
                startRec(win, "raw_mac_amll_live.mov", duration: 8.0)
                try? await Task.sleep(nanoseconds: 2_800_000_000)
                await snap(win, "mac_lyrics.png")
                await waitRecDone()

                if !onlyAMLL {
                    // Clip 3: Live transition Lyrics -> Vinyl Mode + spinning disc & live beat ripples (6.5s)
                    CGWarpMouseCursorPosition(CGPoint(x: 8, y: 8))
                    startRec(win, "raw_mac_vinyl_ripples.mov", duration: 6.5)
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    showsLyrics = false
                    try? await Task.sleep(nanoseconds: 2_600_000_000)
                    await snap(win, "mac_vinyl.png")
                    await waitRecDone()
                }
            } else {
                log("promo_record WARNING no resolved lyric track found")
            }

            pause()
            engine.volume = savedVolume
            NSApp.appearance = nil
            log("promo_record DONE")
            fflush(stdout)
            NSApp.terminate(nil)

        case "promo_capture":
            let outDir = ProcessInfo.processInfo.environment["AURA_PROMO_OUT"] ?? "/tmp/opus-promo-mac/shots"
            try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
            func snap(_ window: NSWindow, _ filename: String) async {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                let winNum = window.windowNumber
                let f = window.frame
                let screenH = NSScreen.screens.first?.frame.height ?? 1080
                let cgY = Int((screenH - f.maxY).rounded())
                let rectStr = "\(Int(f.minX.rounded())),\(cgY),\(Int(f.width.rounded())),\(Int(f.height.rounded()))"
                let reqURL = URL(fileURLWithPath: outDir).appendingPathComponent(".cap_req")
                let doneURL = URL(fileURLWithPath: outDir).appendingPathComponent(".cap_done")
                try? FileManager.default.removeItem(at: doneURL)
                let payload = "\(filename)|\(winNum)|\(rectStr)"
                try? payload.write(to: reqURL, atomically: true, encoding: .utf8)
                log("promo_capture request \(payload)")
                for _ in 0..<150 {
                    if FileManager.default.fileExists(atPath: doneURL.path) { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                let path = URL(fileURLWithPath: outDir).appendingPathComponent(filename).path
                let exists = FileManager.default.fileExists(atPath: path)
                let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? Int) ?? 0
                log("promo_capture \(filename) ok=\(exists) bytes=\(size)")
            }
            var mainWin: NSWindow?
            for _ in 0..<40 {
                mainWin = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain })
                if mainWin != nil { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let win = mainWin else {
                log("promo_capture FAILED no main window")
                fflush(stdout)
                NSApp.terminate(nil)
                break
            }
            win.setContentSize(NSSize(width: 1360, height: 860))
            win.center()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            engine.volume = 0
            settings.playbackVolume = 0
            if discovery.recommendedPlaylists.isEmpty && discovery.recommendedSongs.isEmpty {
                await refreshDiscoveryAsync(showFeedback: false)
            }
            log("promo_capture discovery playlists=\(discovery.recommendedPlaylists.count) songs=\(discovery.recommendedSongs.count) daily=\(discovery.dailySongs.count)")

            // 1) mac_home_light.png
            isNowPlayingPresented = false
            destination = .home
            NSApp.appearance = NSAppearance(named: .aqua)
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            await snap(win, "mac_home_light.png")

            // 2) mac_home_dark.png
            NSApp.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await snap(win, "mac_home_dark.png")

            // 3) mac_playlist.png
            var featuredTracks: [Track] = discovery.recommendedSongs + discovery.dailySongs
            let playlistCandidate = discovery.recommendedPlaylists.first(where: { !$0.normalizedCoverUrl.isEmpty }) ?? discovery.recommendedPlaylists.first
            if let pl = playlistCandidate {
                destination = .remotePlaylist(pl)
                loadRemotePlaylistIfNeeded(pl)
                for _ in 0..<80 {
                    if let detail = remotePlaylistCache[pl.routeKey], !detail.tracks.isEmpty {
                        featuredTracks = detail.tracks + featuredTracks
                        break
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await snap(win, "mac_playlist.png")
            }

            // 4) Pick a public track with good lyrics for mac_lyrics.png & mac_vinyl.png
            var chosenTrack: Track?
            for candidate in featuredTracks.prefix(6) {
                playContext([candidate], startingAt: 0)
                await waitForResolution()
                await waitForLyrics()
                let lineCount = lyrics?.lines.count ?? 0
                let hasWords = lyrics?.lines.contains(where: { $0.words.count >= 2 }) ?? false
                log("promo_capture candidate=\(candidate.title) lines=\(lineCount) hasWords=\(hasWords) resolved=\(resolved != nil)")
                if lineCount >= 8 && hasWords {
                    chosenTrack = candidate
                    break
                }
                if chosenTrack == nil && lineCount >= 6 {
                    chosenTrack = candidate
                }
            }
            if let _ = chosenTrack {
                let targetIdx = max(0, min((lyrics?.lines.count ?? 1) - 1, (lyrics?.lines.count ?? 1) / 3))
                if let lines = lyrics?.lines, !lines.isEmpty {
                    let t = lines[targetIdx].timeSeconds + 0.45
                    engine.seek(to: t)
                } else {
                    engine.seek(to: max(1, engine.duration * 0.32))
                }
                showsLyrics = true
                isNowPlayingPresented = true
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await snap(win, "mac_lyrics.png")

                // 5) mac_vinyl.png
                showsLyrics = false
                isNowPlayingPresented = true
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                await snap(win, "mac_vinyl.png")
            } else {
                log("promo_capture WARNING no lyric track found")
            }

            pause()
            NSApp.appearance = nil
            log("promo_capture DONE")
            fflush(stdout)
            NSApp.terminate(nil)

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
            searchQuery = "周杰伦"
            submitSearch()
            await waitForSearch()
            log("stage search count=\(searchResults.count)")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "search_lx":
            destination = .search
            searchQuery = ProcessInfo.processInfo.environment["AURA_SEARCH_QUERY"] ?? "周杰伦 晴天"
            submitSearch()
            await waitForSearch()
            log("stage search_lx count=\(searchResults.count) first=\(searchResults.first?.title ?? "-")")
            try? await Task.sleep(nanoseconds: 10_000_000_000)

        case "search_qq":
            destination = .search
            searchQuery = ProcessInfo.processInfo.environment["AURA_SEARCH_QUERY"] ?? "周杰伦 晴天"
            submitSearch()
            await waitForSearch()
            log("stage search_qq count=\(searchResults.count) first=\(searchResults.first?.title ?? "-")")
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

        case "repeat_loop":
            func makeShortWav(_ name: String, seconds: UInt32) -> URL {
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
            let w1 = makeShortWav("opus-loop-1.wav", seconds: 1)
            let w2 = makeShortWav("opus-loop-2.wav", seconds: 1)
            let t1 = Track(id: w1.path, source: "local", title: "Loop One", artist: "Test", durationMs: 1000, localPath: w1.path)
            let t2 = Track(id: w2.path, source: "local", title: "Loop Two", artist: "Test", durationMs: 1000, localPath: w2.path)
            let initialRepeat = queue.repeatMode
            log("repeat_default_mode=\(initialRepeat)")

            // Start on the LAST track of a 2-item queue with default repeat mode.
            playContext([t1, t2], startingAt: 1)
            var wrapped = false
            for _ in 0..<160 {
                if queue.currentIndex == 0 && engine.itemKey == t1.key && engine.isPlaying {
                    wrapped = true
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            log("repeat_wraps_to_first=\(wrapped) currentIdx=\(queue.currentIndex ?? -1) title=\(queue.current?.title ?? "-") playing=\(engine.isPlaying)")

            // Explicitly switch to "off" and verify natural end stops at last track.
            cycleRepeat() // all -> one
            cycleRepeat() // one -> off (if started from all)
            if queue.repeatMode != "off" {
                if queue.repeatMode == "one" { cycleRepeat() } // one -> off
            }
            log("repeat_set_off_mode=\(queue.repeatMode)")
            playContext([t1, t2], startingAt: 1)
            var stoppedAtEnd = false
            for _ in 0..<160 {
                if !engine.isPlaying && !wantsPlayback && queue.currentIndex == 1 {
                    stoppedAtEnd = true
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            log("repeat_off_stops_at_end=\(stoppedAtEnd) idx=\(queue.currentIndex ?? -1) playing=\(engine.isPlaying)")
            try? FileManager.default.removeItem(at: w1)
            try? FileManager.default.removeItem(at: w2)
            fflush(stdout)
            NSApp.terminate(nil)

        case "import_verify":
            let url = ProcessInfo.processInfo.environment["AURA_IMPORT_URL"] ?? "https://y.qq.com/n/ryqq/playlist/7061860252"
            let result = await performImport(mode: "link", payload: url, source: nil, name: nil)
            switch result {
            case .success(let response):
                let pid = response.playlist.id
                let inLibraryAfterImport = playlist(withId: pid)?.tracks.count ?? -1
                log("import_verify initial responseTracks=\(response.playlist.tracks.count) inLibrary=\(inLibraryAfterImport) note=\(response.playlist.note ?? "-")")
                // Trigger favorite + concurrent play records that previously overwrote `library`.
                if let first = response.playlist.tracks.first {
                    toggleFavorite(first)
                    recordPlay(first)
                }
                if response.playlist.tracks.count > 1 {
                    toggleFavorite(response.playlist.tracks[1])
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let after = playlist(withId: pid)?.tracks.count ?? -1
                let favCount = favorites.count
                log("import_verify afterConcurrentMutations playlistTracks=\(after) favorites=\(favCount) pass=\(after == response.playlist.tracks.count)")
                var coversLoaded = 0
                var dims: [String] = []
                for t in response.playlist.tracks.prefix(3) {
                    if let img = await ArtworkStore.shared.image(for: t, maxPixel: 128),
                       let rep = img.representations.first {
                        coversLoaded += 1
                        dims.append("\(rep.pixelsWide)x\(rep.pixelsHigh)")
                    }
                }
                log("import_verify covers_loaded=\(coversLoaded)/3 dims=\(dims.joined(separator: ",")) cachedNow=\(ArtworkStore.shared.cachedImage(for: response.playlist.tracks[0], maxPixel: 128) != nil)")
            case .failure(let error):
                log("import_verify FAILED \(error.message)")
            }
            fflush(stdout)
            NSApp.terminate(nil)

        case "amll_verify":
            await runAmllVerification(log: log)
            fflush(stdout)
            NSApp.terminate(nil)

        case "amll_live":
            await runAmllLiveVerification(log: log)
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
        for _ in 0..<250 {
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

    // MARK: - AMLL verification scenarios (debug only)

    private func writeSilentWav(name: String, seconds: UInt32) -> URL {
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

    private func amllWordChunks(at startMs: Int, _ chunks: [(String, Int, Int)], translation: String? = nil) -> LyricLine {
        let words = chunks.map { LyricWord(startMs: startMs + $0.1, endMs: startMs + $0.1 + $0.2, text: $0.0) }
        let endMs = words.map { $0.endMs }.max() ?? (startMs + 2000)
        return LyricLine(timeMs: startMs, endMs: endMs, text: words.map(\.text).joined(), translation: translation, words: words)
    }

    private func posDouble(_ format: String, _ value: Double) -> String {
        String(format: format, locale: Locale(identifier: "en_US_POSIX"), value)
    }

    // MARK: - AMLL verification helpers

    private struct WebKitProcInfo {
        let pid: Int32
        let kind: String
        let rssMB: Double
    }

    private static func listWebKitProcesses() -> [WebKitProcInfo] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,rss=,comm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var out: [WebKitProcInfo] = []
        for line in text.split(separator: "\n") {
            let str = String(line)
            guard str.contains("XPCServices/com.apple.WebKit.") else { continue }
            let parts = str.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = Int32(parts[0]), let rssKB = Double(parts[1]) else { continue }
            let path = String(parts[2])
            let kind: String
            if path.contains("WebContent.EnhancedSecurity") { kind = "WebContent.ES" }
            else if path.contains("WebContent") { kind = "WebContent" }
            else if path.contains("GPU") { kind = "GPU" }
            else if path.contains("Networking") { kind = "Networking" }
            else { kind = "Other" }
            out.append(WebKitProcInfo(pid: pid, kind: kind, rssMB: rssKB / 1024.0))
        }
        return out
    }

    private static func webKitCpuNs(_ pid: Int32) -> UInt64 {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<rusage_info_v4>.size, alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<rusage_info_v4>.size)
        let typed = UnsafeMutablePointer<rusage_info_t?>(OpaquePointer(raw))
        let rc = proc_pid_rusage(pid, Int32(RUSAGE_INFO_V4), typed)
        guard rc == 0 else { return 0 }
        let info = raw.load(as: rusage_info_v4.self)
        return info.ri_user_time + info.ri_system_time
    }

    /// Sums RSS and CPU time for WebKit XPC processes spawned after `baselinePids`.
    private func webKitFootprint(baselinePids: Set<Int32>) -> String {
        let mine = Self.listWebKitProcesses().filter { !baselinePids.contains($0.pid) }
        var byKind: [String: Double] = [:]
        var total = 0.0
        for p in mine {
            byKind[p.kind, default: 0] += p.rssMB
            total += p.rssMB
        }
        let detail = byKind.keys.sorted().map { k in "\(k)=\(String(format: "%.1f", byKind[k]!))MB" }.joined(separator: " ")
        return String(format: "totalRssMB=%.1f procs=%d [%@]", total, mine.count, detail)
    }

    private func webKitRssAndCpu(baselinePids: Set<Int32>) -> (rssMB: Double, cpuNs: UInt64, pids: [Int32]) {
        let mine = Self.listWebKitProcesses().filter { !baselinePids.contains($0.pid) }
        var rss = 0.0
        var cpu: UInt64 = 0
        for p in mine {
            rss += p.rssMB
            cpu += Self.webKitCpuNs(p.pid)
        }
        return (rss, cpu, mine.map(\.pid))
    }

    private func amllEvalJSON(_ bridge: AMLLLyricsBridge, _ js: String) async -> [String: Any]? {
        guard let str = await bridge.runScript?(js) as? String,
              let data = str.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func amllLoadCount(_ bridge: AMLLLyricsBridge) async -> Int {
        let v = await bridge.runScript?("window.AuraAMLL ? window.AuraAMLL.getStats().loadCount : 0")
        return (v as? NSNumber)?.intValue ?? 0
    }

    /// Deterministic frame stepping via JS `stepBatch` (no real rAF running).
    private func stepAmllRange(bridge: AMLLLyricsBridge, fromMs: Double, toMs: Double, stepMs: Double = 1000.0 / 60.0, playing: Bool = true) async {
        guard toMs > fromMs else {
            _ = await bridge.runScript?("window.AuraAMLL.renderFrame(\(posDouble("%.2f", toMs)),16,true,\(playing ? "true" : "false"));")
            return
        }
        let n = max(1, Int(((toMs - fromMs) / stepMs).rounded(.up)))
        let js = "window.AuraAMLL.stepBatch(\(posDouble("%.3f", fromMs)),\(n),\(posDouble("%.6f", stepMs)),\(playing ? "true" : "false"),true,false);"
        _ = await bridge.runScript?(js)
    }

    /// Runs `batches` batches of `batchFrames` frames each via JS `stepBatch` and
    /// reports per-frame JS cost distribution plus Swift-side wall clock per frame
    /// (which includes all IPC/round-trip overhead amortized across the batch).
    private func measureAmllBatches(
        bridge: AMLLLyricsBridge,
        label: String,
        startMs: Double,
        spanMs: Double,
        batchFrames: Int = 120,
        stepMs: Double = 1000.0 / 60.0,
        flushLayout: Bool,
        log: (String) -> Void
    ) async {
        guard let run = bridge.runScript else { return }
        // Warmup over the target region so springs, DOM groups, masks and WAAPI timelines exist.
        let warmEnd = min(startMs + spanMs, startMs + 4_000)
        await stepAmllRange(bridge: bridge, fromMs: max(0, startMs - 800), toMs: warmEnd, stepMs: stepMs, playing: true)

        let fl = flushLayout ? "true" : "false"
        let stepStr = posDouble("%.7f", stepMs)
        var means: [Double] = []
        var wallMeans: [Double] = []
        var maxFrameMs: [Double] = []
        let totalFrames = Int(spanMs / stepMs)
        let batchCount = max(1, totalFrames / batchFrames)
        let cursorStart = startMs

        for b in 0..<batchCount {
            let t = cursorStart + Double(b * batchFrames) * stepMs
            let seek = b == 0 ? "true" : "false"
            let js = """
            (function() {
                var r = window.AuraAMLL.stepBatch(\(posDouble("%.4f", t)), \(batchFrames), \(stepStr), true, \(seek), \(fl));
                return JSON.stringify(r);
            })()
            """
            let w0 = CACurrentMediaTime()
            guard let s = await run(js) as? String,
                  let data = s.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let wallMs = (CACurrentMediaTime() - w0) * 1000.0
            let per = (obj["perFrameMs"] as? NSNumber)?.doubleValue ?? 0
            let mx = (obj["maxFrameMs"] as? NSNumber)?.doubleValue ?? 0
            means.append(per)
            wallMeans.append(wallMs / Double(batchFrames))
            maxFrameMs.append(mx)
        }
        guard !means.isEmpty else {
            log("\(label) NO_SAMPLES")
            return
        }
        let sorted = means.sorted()
        let mean = means.reduce(0, +) / Double(means.count)
        let med = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let wallMean = wallMeans.reduce(0, +) / Double(wallMeans.count)
        let wallSorted = wallMeans.sorted()
        let wallP95 = wallSorted[min(wallSorted.count - 1, Int(Double(wallSorted.count) * 0.95))]
        let worstSingle = maxFrameMs.max() ?? 0
        let cpu60 = mean * 60.0 / 10.0
        let cpu120 = mean * 120.0 / 10.0
        let line = String(
            format: "%@ batches=%d framesPerBatch=%d jsMeanMs=%.4f jsMedMs=%.4f jsP95Ms=%.4f wallMeanMs=%.4f wallP95Ms=%.4f maxSingleFrameMs=%.3f estJsCpuPct60Hz=%.2f%% estJsCpuPct120Hz=%.2f%% simSeconds=%.1f flushLayout=%@",
            label, batchCount, batchFrames, mean, med, p95, wallMean, wallP95, worstSingle, cpu60, cpu120, spanMs / 1000.0, fl
        )
        log(line)
    }

    private func amllDomDigest(_ bridge: AMLLLyricsBridge) async -> String {
        let js = """
        (function() {
            var root = document.querySelector('.amll-lyric-player');
            var kids = root ? root.children.length : -1;
            var spans = root ? root.querySelectorAll('span').length : 0;
            var glow = 0;
            if (root) {
                var all = root.querySelectorAll('*');
                for (var j = 0; j < all.length; j++) {
                    var ts = getComputedStyle(all[j]).textShadow;
                    if (ts && ts !== 'none') glow++;
                }
            }
            var bgEls = root ? root.querySelectorAll('[class*="lyricBgLine"]').length : 0;
            var duetEls = root ? root.querySelectorAll('[class*="lyricDuetLine"]').length : 0;
            var transEls = root ? root.querySelectorAll('[data-amll-role="translation"]') : [];
            var transVisible = 0;
            for (var t = 0; t < transEls.length; t++) {
                if (getComputedStyle(transEls[t]).display !== 'none' && (transEls[t].textContent || '').length > 0) transVisible++;
            }
            var romanEls = root ? root.querySelectorAll('[data-amll-role="romanization"]') : [];
            var romanVisible = 0;
            for (var r = 0; r < romanEls.length; r++) {
                if (getComputedStyle(romanEls[r]).display !== 'none' && (romanEls[r].textContent || '').length > 0) romanVisible++;
            }
            var stats = window.AuraAMLL.getStats();
            return JSON.stringify({ wrappersInDom: kids, spans: spans, glowNodes: glow, bgLines: bgEls, duetLines: duetEls, transVisible: transVisible, romanVisible: romanVisible, currentMs: Math.round(stats.currentMediaMs), lastError: stats.lastError });
        })()
        """
        if let str = await bridge.runScript?(js) as? String { return str }
        return "{}"
    }

    private func waitForAmllLoaded(bridge: AMLLLyricsBridge, expectedLines: Int, minLoadCount: Int = 0) async -> Bool {
        for _ in 0..<120 {
            if let obj = await amllEvalJSON(bridge, "(function(){var s=window.AuraAMLL.getStats(); return JSON.stringify({n: s.rawLinesCount, lc: s.loadCount});})()") {
                let n = (obj["n"] as? NSNumber)?.intValue ?? -1
                let lc = (obj["lc"] as? NSNumber)?.intValue ?? 0
                if n == expectedLines && lc > minLoadCount {
                    return true
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    private func freezeAmllAt(bridge: AMLLLyricsBridge, tMs: Double, fromMs: Double) async {
        await stepAmllRange(bridge: bridge, fromMs: fromMs, toMs: max(fromMs + 10, tMs), playing: true)
        let tStr = posDouble("%.2f", tMs)
        _ = await bridge.runScript?("window.AuraAMLL.freezeFrame(\(tStr));")
        try? await Task.sleep(nanoseconds: 120_000_000)
        _ = await bridge.runScript?("window.AuraAMLL.freezeFrame(\(tStr));")
        try? await Task.sleep(nanoseconds: 60_000_000)
    }

    private static func demoFootprintMB() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) / 1_048_576 : 0
    }

    private func isConsoleLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    private func runAmllVerification(log: @escaping (String) -> Void) async {
        settings.lyricsMotionEnabled = true
        settings.lyricsTranslationEnabled = true

        let shotsDir = ProcessInfo.processInfo.environment["AURA_AMLL_SHOTS_DIR"] ?? "/tmp/opus-amll-shots"
        let baselinePids = Set(Self.listWebKitProcesses().map(\.pid))
        log("amll_console_locked=\(isConsoleLocked()) amll_app_rss_before_mb=\(Self.demoMemoryMB()) \(webKitFootprint(baselinePids: baselinePids))")

        let l0 = amllWordChunks(at: 1000, [("午后", 0, 480), ("的风", 480, 480), ("轻轻", 960, 480), ("吹过", 1440, 520), ("窗边", 1960, 640)], translation: "The afternoon breeze drifts past the window")
        let bg1 = amllWordChunks(at: 2150, [("（轻轻", 0, 500), ("的", 500, 350), ("回声", 850, 650), ("）", 1500, 300)], translation: nil)
        var l1 = amllWordChunks(at: 5200, [("Time ", 0, 460), ("slows ", 460, 520), ("down ", 980, 580), ("when ", 1560, 380), ("you ", 1940, 420), ("are ", 2360, 420), ("here", 2780, 900)], translation: "时间在你身边慢了下来")
        l1.romanization = "Time slows down when you are here"
        // Line with a 3-second held word "刻" from 13150ms to 16150ms (peak at 14650ms).
        let l2 = amllWordChunks(at: 9500, [
            ("让", 0, 450), ("歌声", 450, 700), ("停留", 1150, 650), ("在", 1800, 350),
            ("这", 2150, 400), ("一", 2550, 500), ("秒", 3050, 600), ("刻", 3650, 3000), ("里", 6650, 700),
        ], translation: "Let the singing linger in this very second")
        var l3 = amllWordChunks(at: 18000, [("把回忆", 0, 700), ("写成", 700, 550), ("温柔的", 1250, 700), ("歌", 1950, 1400)], translation: "Write memories into a gentle song")
        l3.isDuet = true
        let l4 = amllWordChunks(at: 23000, [("Every ", 0, 520), ("heartbeat ", 520, 700), ("sings ", 1220, 500), ("along", 1720, 1100)], translation: "每一次心跳都跟着唱和")

        var fixture = [l0, bg1, l1, l2, l3, l4]
        let bank: [[(String, Int, Int)]] = [
            [("晚风", 0, 520), ("吹散", 520, 500), ("了白", 1020, 560), ("天的", 1580, 480), ("疲惫", 2060, 800)],
            [("星光", 0, 500), ("落在", 500, 480), ("熟悉", 980, 550), ("的街", 1530, 600), ("角", 2130, 700)],
            [("时间", 0, 480), ("把回", 480, 600), ("忆", 1080, 900), ("酿成", 1980, 600), ("歌", 2580, 900)],
        ]
        var cursorMs = 30_000
        var idx = 0
        while cursorMs < 260_000 {
            fixture.append(amllWordChunks(at: cursorMs, bank[idx % bank.count], translation: "Translation sample \(idx + 1)"))
            cursorMs += 3_800
            idx += 1
        }

        let wav = writeSilentWav(name: "opus-amll-verify.wav", seconds: 320)
        let track = Track(
            id: wav.path, source: "local", title: "AMLL Fixture Song", artist: "Opus Demo",
            album: "AMLL Test", durationMs: 320_000, localPath: wav.path
        )

        let bridge = AMLLLyricsBridge()
        LyricsPanel.debugBridge = bridge

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 840),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        hostWindow.title = "AMLL Verification Host"
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = NSHostingView(rootView: AMLLVerifyHostRoot(model: self, settings: settings, track: track))
        hostWindow.setContentSize(NSSize(width: 1280, height: 840))
        hostWindow.makeKeyAndOrderFront(nil)

        playContext([track], startingAt: 0)
        try? await Task.sleep(nanoseconds: 800_000_000)
        lyricsToken = UUID()
        lyrics = LyricsResult(lines: fixture, synced: true, source: "fixture-yrc", notice: nil, matchedTitle: track.title, matchedArtist: track.artist)
        isLoadingLyrics = false
        pause()

        let ready = await waitForAmllLoaded(bridge: bridge, expectedLines: fixture.count)
        log("amll_verify panelReady=\(ready) lineCount=\(fixture.count) appFootprintMB=\(Self.demoFootprintMB()) webkit=[\(webKitFootprint(baselinePids: baselinePids))]")

        if ready {
            _ = await bridge.runScript?("window.AuraAMLL.setManualMode(true); window.AuraAMLL.renderFrame(500,16,true,true);")
            try? await Task.sleep(nanoseconds: 300_000_000)

            // Perf A: JS-only per frame, 60fps step, 30s simulated span.
            await measureAmllBatches(bridge: bridge, label: "amll_perf_yrc_js_60fps", startMs: 500, spanMs: 30_000, batchFrames: 100, stepMs: 1000.0 / 60.0, flushLayout: false, log: log)
            // Perf B: JS + forced layout flush per frame, 60fps step, 30s.
            await measureAmllBatches(bridge: bridge, label: "amll_perf_yrc_js_layout_60fps", startMs: 500, spanMs: 30_000, batchFrames: 100, stepMs: 1000.0 / 60.0, flushLayout: true, log: log)
            // Perf C: JS-only at 120fps step (8.33ms), 30s simulated span.
            await measureAmllBatches(bridge: bridge, label: "amll_perf_yrc_js_120fps", startMs: 500, spanMs: 30_000, batchFrames: 200, stepMs: 1000.0 / 120.0, flushLayout: false, log: log)
            log("amll_digest_yrc \(await amllDomDigest(bridge)) appFootprintAfterPerfMB=\(Self.demoFootprintMB())")

            await freezeAmllAt(bridge: bridge, tMs: 2_150, fromMs: 500)
            var ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("01_word_sweep.png")) ?? false
            log("amll_snapshot 01_word_sweep ok=\(ok) digest=\(await amllDomDigest(bridge))")

            await freezeAmllAt(bridge: bridge, tMs: 14_650, fromMs: 13_000)
            ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("02_long_note_glow.png")) ?? false
            log("amll_snapshot 02_long_note_glow ok=\(ok)")

            await freezeAmllAt(bridge: bridge, tMs: 6_800, fromMs: 4_800)
            ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("03_romanization_english.png")) ?? false
            log("amll_snapshot 03_romanization ok=\(ok) digest=\(await amllDomDigest(bridge))")

            await freezeAmllAt(bridge: bridge, tMs: 18_700, fromMs: 17_200)
            ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("04_duet_right_align.png")) ?? false
            log("amll_snapshot 04_duet_right_align ok=\(ok) digest=\(await amllDomDigest(bridge))")

            await freezeAmllAt(bridge: bridge, tMs: 2_500, fromMs: 1_200)
            ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("05_background_vocal.png")) ?? false
            log("amll_snapshot 05_background_vocal ok=\(ok) appFootprintAfterShotsMB=\(Self.demoFootprintMB())")

            settings.lyricsTranslationEnabled = false
            var transHiddenVerified = false
            for _ in 0..<30 {
                let hidden = await bridge.runScript?("(function(){var els = document.querySelectorAll('[data-amll-role=\"translation\"]'); var nonEmpty=0; for (var i=0;i<els.length;i++) { if ((els[i].textContent||'').length > 0) { nonEmpty++; if (getComputedStyle(els[i]).display !== 'none') return false; } } return nonEmpty > 0; })()") as? Bool ?? false
                if hidden { transHiddenVerified = true; break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            log("amll_translation_hidden_verified=\(transHiddenVerified)")
            await freezeAmllAt(bridge: bridge, tMs: 23_500, fromMs: 23_000)
            ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("06_translation_hidden.png")) ?? false
            log("amll_snapshot 06_translation_hidden ok=\(ok)")
            settings.lyricsTranslationEnabled = true
            try? await Task.sleep(nanoseconds: 500_000_000)

            // Click-to-seek E2E: mount line at 5200ms in DOM first, then click its wrapper.
            _ = await bridge.runScript?("window.AuraAMLL.setClock({ms:4700,isPlaying:false,rate:1,isSeek:true}); window.AuraAMLL.renderFrame(4750,16,true,false);")
            try? await Task.sleep(nanoseconds: 200_000_000)
            let clicked = await bridge.runScript?("(function(){var root = document.querySelector('.amll-lyric-player'); if (!root) return false; var all = root.querySelectorAll('[class*=\"lyricLineWrapper\"]'); for (var i=0;i<all.length;i++) { if (all[i].textContent && all[i].textContent.indexOf('Time slows') >= 0) { var inner = all[i].querySelector('[data-amll-role=\"main\"]') || all[i]; inner.dispatchEvent(new MouseEvent('click', {bubbles:true, cancelable:true, view:window})); return true; } } return false; })()") as? Bool ?? false
            var seekOk = false
            var observedSec = -1.0
            for _ in 0..<30 {
                let live = engine.clockSnapshot().time
                if abs(live - 5.2) < 0.2 {
                    seekOk = true
                    observedSec = live
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            _ = await bridge.runScript?("window.AuraAMLL.renderFrame(5210,16,true,false);")
            let jsMediaMs = ((await bridge.runScript?("window.AuraAMLL.getStats().currentMediaMs") as? NSNumber)?.doubleValue) ?? -1
            log("amll_click_seek dispatched=\(clicked) engineSeekPass=\(seekOk) expectedSec=5.2 actualSec=\(posDouble("%.3f", observedSec)) jsPlayerMs=\(Int(jsMediaMs))")

            // LRC-only fallback (words = []): use distinct text so DOM content change is verified too.
            let plain = fixture.map { line -> LyricLine in
                var l = LyricLine(timeMs: line.timeMs, endMs: line.endMs, text: line.text + " · LRC", translation: line.translation, words: [])
                l.isBg = line.isBg
                l.isDuet = line.isDuet
                return l
            }
            let lcBeforeLRC = await amllLoadCount(bridge)
            lyricsToken = UUID()
            lyrics = LyricsResult(lines: plain, synced: true, source: "fixture-lrc", notice: nil, matchedTitle: track.title, matchedArtist: track.artist)
            let lrcLoaded = await waitForAmllLoaded(bridge: bridge, expectedLines: plain.count, minLoadCount: lcBeforeLRC)
            try? await Task.sleep(nanoseconds: 300_000_000)
            log("amll_lrc_loaded=\(lrcLoaded) lcBefore=\(lcBeforeLRC) lcAfter=\(await amllLoadCount(bridge))")
            await measureAmllBatches(bridge: bridge, label: "amll_perf_lrc_js_60fps", startMs: 500, spanMs: 20_000, batchFrames: 100, stepMs: 1000.0 / 60.0, flushLayout: false, log: log)
            await measureAmllBatches(bridge: bridge, label: "amll_perf_lrc_js_layout_60fps", startMs: 500, spanMs: 20_000, batchFrames: 100, stepMs: 1000.0 / 60.0, flushLayout: true, log: log)
            log("amll_digest_lrc \(await amllDomDigest(bridge))")
            await freezeAmllAt(bridge: bridge, tMs: 6_000, fromMs: 4_800)
            ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("07_lrc_fallback.png")) ?? false
            log("amll_snapshot 07_lrc_fallback ok=\(ok)")

            // Reload YRC and run a brief REAL rAF window (may be throttled under console lock).
            let lcBeforeReload = await amllLoadCount(bridge)
            lyricsToken = UUID()
            lyrics = LyricsResult(lines: fixture, synced: true, source: "fixture-yrc", notice: nil, matchedTitle: track.title, matchedArtist: track.artist)
            _ = await waitForAmllLoaded(bridge: bridge, expectedLines: fixture.count, minLoadCount: lcBeforeReload)
            _ = await bridge.runScript?("window.AuraAMLL.setManualMode(false); window.__rafStop=false; window.__rafProbe=0; window.__rafStart=performance.now(); (function loop(){ if (window.__rafStop) return; window.__rafProbe++; requestAnimationFrame(loop); })(); window.AuraAMLL.resetStats(); window.AuraAMLL.setClock({ms:6000,isPlaying:true,rate:1,isSeek:true});")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let rafStats = await amllEvalJSON(bridge, "(function(){var s=window.AuraAMLL.getStats(); return JSON.stringify({rafFrames: window.__rafProbe, wallMs: performance.now()-window.__rafStart, frames: s.frames, medianFps: s.medianFps, avgDeltaMs: s.avgDeltaMs, isPlaying: s.isPlaying, lastError: s.lastError});})()")
            log("amll_real_raf_probe (console_locked=\(isConsoleLocked())) \(String(describing: rafStats))")

            _ = await bridge.runScript?("window.__rafStop=true; window.AuraAMLL.setManualMode(true);")

            // Exact microsecond-timed runs: 1 JS call per 2000 frames, timed by Swift CACurrentMediaTime.
            var exactMeans: [Double] = []
            var exactTotalsMs: [Double] = []
            for i in 0..<15 {
                let t = 2_000.0 + Double(i) * 4_000.0
                let t0 = CACurrentMediaTime()
                _ = await bridge.runScript?("window.AuraAMLL.stepBatch(\(posDouble("%.2f", t)), 2000, \(posDouble("%.8f", 1000.0/60.0)), true, true, false);")
                let dtMs = (CACurrentMediaTime() - t0) * 1000.0
                exactMeans.append(dtMs / 2000.0)
                exactTotalsMs.append(dtMs)
            }
            let exSorted = exactMeans.sorted()
            let exMean = exactMeans.reduce(0, +) / Double(exactMeans.count)
            log(String(format: "amll_perf_exact_2000frame_swiftclock runs=%d totalFrames=%d meanPerFrameMs=%.4f minBatchMeanMs=%.4f p95BatchMeanMs=%.4f maxBatchMeanMs=%.4f medianBatchTotalMs=%.3f", exactMeans.count, exactMeans.count * 2000, exMean, exSorted.first ?? 0, exSorted[exSorted.count * 95 / 100], exSorted.last ?? 0, exactTotalsMs.sorted()[exactTotalsMs.count / 2]))

            // Sustained REAL wall-time playback via 16.67ms timer (rAF is suspended on locked screen).
            // Measures steady-state WebContent RSS / CPU% without time compression.
            let beforeSustained = webKitRssAndCpu(baselinePids: baselinePids)
            let wallS0 = CACurrentMediaTime()
            _ = await bridge.runScript?("(function(){ if (window.__sustTimer) clearInterval(window.__sustTimer); window.__sustMs = 4000; window.__sustFrames = 0; window.__sustLast = performance.now(); window.__sustSumDt = 0; window.__sustMaxFrameWorkMs = 0; window.__sustTimer = setInterval(function(){ var now = performance.now(); var dt = now - window.__sustLast; window.__sustLast = now; var t0 = performance.now(); window.AuraAMLL.renderFrame(window.__sustMs, dt, false, true); var t1 = performance.now(); var work = t1 - t0; if (work > window.__sustMaxFrameWorkMs) window.__sustMaxFrameWorkMs = work; window.__sustSumDt += dt; window.__sustMs += dt; window.__sustFrames++; }, 16); })();")
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            _ = await bridge.runScript?("if (window.__sustTimer) { clearInterval(window.__sustTimer); window.__sustTimer = null; }")
            let wallS1 = CACurrentMediaTime() - wallS0
            let afterSustained = webKitRssAndCpu(baselinePids: baselinePids)
            let sStats = await amllEvalJSON(bridge, "(function(){return JSON.stringify({frames: window.__sustFrames, avgTickIntervalMs: window.__sustSumDt/Math.max(1,window.__sustFrames), maxWorkMs: window.__sustMaxFrameWorkMs, endMediaMs: window.AuraAMLL.getCurrentTime ? 0 : window.AuraAMLL.getStats().currentMediaMs});})()")
            let sustainedCpuPct = wallS1 > 0 ? Double(afterSustained.cpuNs >= beforeSustained.cpuNs ? afterSustained.cpuNs - beforeSustained.cpuNs : 0) / (wallS1 * 1e9) * 100.0 : 0
            log(String(format: "amll_sustained_12s_wallclock wallSec=%.2f webkitRssBeforeMB=%.1f webkitRssAfterMB=%.1f rssDeltaMB=%.1f webkitAllCpuPct=%.2f%% appRssMB=%llu stats=%@", wallS1, beforeSustained.rssMB, afterSustained.rssMB, afterSustained.rssMB - beforeSustained.rssMB, sustainedCpuPct, Self.demoMemoryMB(), String(describing: sStats)))

            let finalErr = (await bridge.runScript?("window.AuraAMLL.getStats().lastError") as? String) ?? "?"
            log("amll_js_last_error=[\(finalErr)]")
        }

        let rssBeforeClose = webKitRssAndCpu(baselinePids: baselinePids)
        pause()
        hostWindow.contentView = nil
        hostWindow.close()
        LyricsPanel.debugBridge = nil
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let rssAfterClose = webKitRssAndCpu(baselinePids: baselinePids)
        log(String(format: "amll_cleanup appFootprintMB=%llu appRssMB=%llu webkitBeforeCloseRssMB=%.1f webkitAfterCloseRssMB=%.1f webkitPids=%@", Self.demoFootprintMB(), Self.demoMemoryMB(), rssBeforeClose.rssMB, rssAfterClose.rssMB, "\(rssAfterClose.pids)"))
        try? FileManager.default.removeItem(at: wav)
        log("amll_verify DONE")
    }

    private func runAmllLiveVerification(log: @escaping (String) -> Void) async {
        settings.lyricsMotionEnabled = true
        settings.lyricsTranslationEnabled = true

        let shotsDir = ProcessInfo.processInfo.environment["AURA_AMLL_SHOTS_DIR"] ?? "/tmp/opus-amll-live-shots"
        let baselinePids = Set(Self.listWebKitProcesses().map(\.pid))
        log("amll_live console_locked=\(isConsoleLocked()) appRssStartMB=\(Self.demoMemoryMB()) \(webKitFootprint(baselinePids: baselinePids))")

        let queries: [(source: String, query: String, label: String)] = [
            ("netease", "周杰伦 晴天", "live_ttml_qingtian"),
            ("netease", "林俊杰 江南", "live_jiangnan"),
            ("netease", "YOASOBI アイドル", "live_idol_jp"),
            ("netease", "Taylor Swift Cruel Summer", "live_cruelsummer_en"),
            ("qq", "陈奕迅 孤勇者", "live_qq_guyongzhe"),
        ]

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 840),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        hostWindow.title = "AMLL Live Lyrics Host"
        hostWindow.isReleasedWhenClosed = false

        for (source, query, label) in queries {
            let searchResult = await runDetached {
                CoreBridge.shared.search(source: source, query: query, limit: 8)
            }
            guard case .success(let sr) = searchResult, !sr.tracks.isEmpty else {
                log("\(label) search failed")
                continue
            }

            let bridge = AMLLLyricsBridge()
            LyricsPanel.debugBridge = bridge
            var chosen: (Track, LyricsResult)? = nil

            for candidate in sr.tracks.prefix(3) {
                hostWindow.contentView = NSHostingView(rootView: AMLLVerifyHostRoot(model: self, settings: settings, track: candidate, showArtwork: true))
                hostWindow.setContentSize(NSSize(width: 1280, height: 840))
                hostWindow.makeKeyAndOrderFront(nil)

                playContext([candidate], startingAt: 0)
                await waitForLyrics()
                if lyrics == nil || isLoadingLyrics {
                    loadLyrics(for: candidate)
                    await waitForLyrics()
                }
                let wCount = lyrics?.lines.reduce(0) { $0 + $1.words.count } ?? 0
                log("\(label) candidate=\(candidate.title) id=\(candidate.id) resolved=\(resolved != nil) isResolving=\(isResolving) lines=\(lyrics?.lines.count ?? 0) words=\(wCount) source=\(lyrics?.source ?? "-")")
                if let res = lyrics, wCount > 10 {
                    chosen = (candidate, res)
                    if resolved == nil {
                        await waitForResolution()
                    }
                    if resolved != nil { break }
                    if let _ = chosen { break }
                }
            }

            guard let (track, res) = chosen else {
                log("\(label) could not find word-timed lyrics")
                continue
            }

            // Wait for audio resolution if still in flight (for live playback clock test).
            await waitForResolution()
            pause()

            let lines = res.lines
            let totalWords = lines.reduce(0) { $0 + $1.words.count }
            let romanCount = lines.filter { !($0.romanization ?? "").isEmpty }.count
            let bgCount = lines.filter { $0.isBg == true }.count
            let transCount = lines.filter { !($0.translation ?? "").isEmpty }.count
            let duetCount = lines.filter { $0.isDuet == true }.count
            var longNoteMidMs: Double? = nil
            for line in lines {
                for w in line.words where (w.endMs - w.startMs) >= 600 && (w.endMs - w.startMs) <= 6000 {
                    longNoteMidMs = Double(w.startMs + (w.endMs - w.startMs) / 2)
                    break
                }
                if longNoteMidMs != nil { break }
            }

            let lcBefore = await amllLoadCount(bridge)
            let ready = await waitForAmllLoaded(bridge: bridge, expectedLines: lines.count, minLoadCount: max(0, lcBefore - 1))
            log("\(label) panelReady=\(ready) track=\(track.title) matched=\(res.matchedTitle ?? "-") source=\(res.source) lines=\(lines.count) words=\(totalWords) trans=\(transCount) roman=\(romanCount) bg=\(bgCount) duet=\(duetCount) appRssMB=\(Self.demoMemoryMB()) webkit=[\(webKitFootprint(baselinePids: baselinePids))]")

            if ready {
                let baseMs = Double((lines.first { $0.timeMs > 30_000 && $0.words.count >= 3 && $0.isBg != true } ?? lines[min(lines.count - 1, 3)]).timeMs)
                _ = await bridge.runScript?("window.AuraAMLL.setManualMode(true);")
                await measureAmllBatches(bridge: bridge, label: "\(label)_perf_js_60fps", startMs: baseMs, spanMs: 30_000, batchFrames: 100, stepMs: 1000.0 / 60.0, flushLayout: false, log: log)
                await measureAmllBatches(bridge: bridge, label: "\(label)_perf_js_layout_60fps", startMs: baseMs, spanMs: 30_000, batchFrames: 100, stepMs: 1000.0 / 60.0, flushLayout: true, log: log)
                log("\(label)_digest \(await amllDomDigest(bridge))")

                await freezeAmllAt(bridge: bridge, tMs: baseMs + 1_100, fromMs: baseMs - 200)
                var ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("\(label)_A_word_sweep.png")) ?? false
                log("\(label)_snapshot A_word_sweep tMs=\(Int(baseMs + 1_100)) ok=\(ok) digest=\(await amllDomDigest(bridge))")

                if let ln = longNoteMidMs {
                    await freezeAmllAt(bridge: bridge, tMs: ln, fromMs: max(0, ln - 1_400))
                    ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("\(label)_B_long_note.png")) ?? false
                    log("\(label)_snapshot B_long_note tMs=\(Int(ln)) ok=\(ok)")
                }

                if let bgLine = lines.first(where: { $0.isBg == true && $0.timeMs > 15_000 }) {
                    await freezeAmllAt(bridge: bridge, tMs: Double(bgLine.timeMs) + 200, fromMs: max(0, Double(bgLine.timeMs) - 1_400))
                    ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("\(label)_D_bg_vocal.png")) ?? false
                    log("\(label)_snapshot D_bg_vocal tMs=\(bgLine.timeMs + 200) ok=\(ok) bgText=\(bgLine.text)")
                }

                if romanCount > 0, let rLine = lines.first(where: { !($0.romanization ?? "").isEmpty && $0.timeMs > 20_000 }) {
                    await freezeAmllAt(bridge: bridge, tMs: Double(rLine.timeMs) + 500, fromMs: max(0, Double(rLine.timeMs) - 900))
                    ok = await bridge.takeSnapshot?(URL(fileURLWithPath: shotsDir).appendingPathComponent("\(label)_C_romanization.png")) ?? false
                    log("\(label)_snapshot C_romanization tMs=\(rLine.timeMs + 500) ok=\(ok) romanText=\(rLine.romanization ?? "")")
                }

                // Live playback clock sync + RPC frequency test (real AVPlayer clock if resolved).
                if resolved != nil {
                    let before: (count: Int, avgMs: Double, maxMs: Double) = bridge.rpcMetrics?() ?? (0, 0, 0)
                    let cpu0 = webKitRssAndCpu(baselinePids: baselinePids).cpuNs
                    let wall0 = CACurrentMediaTime()
                    _ = await bridge.runScript?("window.AuraAMLL.setManualMode(false); window.AuraAMLL.resetStats();")
                    engine.play()
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    pause()
                    let wallDt = CACurrentMediaTime() - wall0
                    let cpu1 = webKitRssAndCpu(baselinePids: baselinePids).cpuNs
                    let after: (count: Int, avgMs: Double, maxMs: Double) = bridge.rpcMetrics?() ?? (0, 0, 0)
                    let rpcCount = after.count - before.count
                    let liveTime = engine.clockSnapshot().time
                    let webMs = ((await bridge.runScript?("window.AuraAMLL.getStats().computedMediaMsNow") as? NSNumber)?.doubleValue) ?? -1
                    let cpuPct = wallDt > 0 ? Double(cpu1 >= cpu0 ? cpu1 - cpu0 : 0) / (wallDt * 1e9) * 100.0 : 0
                    log(String(format: "%@_live_playback wallSec=%.2f engineSec=%.2f webMs=%.0f clockDeltaMs=%.1f clockRpcTotal=%d clockRpcPerSec=%.2f clockRpcAvgMs=%.2f webContentCpuPct=%.2f%% (console_locked=%@)", label, wallDt, liveTime, webMs, abs(liveTime * 1000.0 - webMs), rpcCount, wallDt > 0 ? Double(rpcCount) / wallDt : 0, after.avgMs, cpuPct, isConsoleLocked() ? "true" : "false"))
                } else {
                    log("\(label)_live_playback skipped (audio resolve failed: \(playbackError ?? "unknown"))")
                }

                log("\(label)_js_last_error=[\((await bridge.runScript?("window.AuraAMLL.getStats().lastError") as? String) ?? "?")]")
            }

            pause()
            hostWindow.contentView = nil
            LyricsPanel.debugBridge = nil
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }

        hostWindow.close()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        log("amll_live DONE appRssEndMB=\(Self.demoMemoryMB()) finalWebKit=[\(webKitFootprint(baselinePids: baselinePids))]")
    }
}

private struct AMLLVerifyHostRoot: View {
    let model: AppModel
    let settings: AppSettings
    let track: Track
    var showArtwork: Bool = false
    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 16) {
                if showArtwork {
                    ArtworkView(track: track, size: 360, cornerRadius: 22, shadow: true)
                        .frame(width: 360, height: 360)
                } else {
                    ArtworkPlaceholder(seed: track.title, cornerRadius: 24)
                        .frame(width: 380, height: 380)
                }
                Text(track.title).font(.system(size: 24, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(track.artist).font(.system(size: 17)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
            }
            .frame(width: 400)
            LyricsPanel(track: track)
                .frame(width: 660, height: 760)
        }
        .padding(32)
        .frame(width: 1280, height: 840)
        .background(
            LinearGradient(
                colors: [Color(red: 0.2, green: 0.1, blue: 0.24), Color(red: 0.06, green: 0.05, blue: 0.1)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
        .environment(model)
        .environment(settings)
    }
}

#endif
