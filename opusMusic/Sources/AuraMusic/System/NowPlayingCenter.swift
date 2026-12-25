import Foundation
import MediaPlayer

/// Bridges playback state to the system Now Playing panel and media keys.
@MainActor
final class NowPlayingCenter {
    static let shared = NowPlayingCenter()

    private let infoCenter = MPNowPlayingInfoCenter.default()
    private var lastElapsedPush: TimeInterval = 0

    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSeek: ((Double) -> Void)?

    private init() {
        configureCommands()
    }

    private func configureCommands() {
        let rc = MPRemoteCommandCenter.shared()

        rc.playCommand.isEnabled = true
        rc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPlay?() }
            return .success
        }

        rc.pauseCommand.isEnabled = true
        rc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPause?() }
            return .success
        }

        rc.togglePlayPauseCommand.isEnabled = true
        rc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onToggle?() }
            return .success
        }

        rc.nextTrackCommand.isEnabled = true
        rc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onNext?() }
            return .success
        }

        rc.previousTrackCommand.isEnabled = true
        rc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPrevious?() }
            return .success
        }

        rc.changePlaybackPositionCommand.isEnabled = true
        rc.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor [weak self] in self?.onSeek?(position) }
            return .success
        }
    }

    /// Push a fresh track / state into Control Center and the Now Playing widget.
    func update(track: Track, duration: Double, elapsed: Double, isPlaying: Bool, artwork: PlatformImage?) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist.isEmpty ? track.sourceLabel : track.artist,
            MPMediaItemPropertyAlbumTitle: track.album.isEmpty ? "Opus" : track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let artwork {
            let size = artwork.size
            let mpArtwork = MPMediaItemArtwork(boundsSize: size) { _ in artwork }
            info[MPMediaItemPropertyArtwork] = mpArtwork
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused
        lastElapsedPush = Date().timeIntervalSince1970
    }

    /// Lightweight elapsed-time refresh, throttled to roughly once per second.
    func updateElapsed(_ elapsed: Double, rate: Double, duration: Double, force: Bool = false) {
        let now = Date().timeIntervalSince1970
        guard force || now - lastElapsedPush > 0.9 else { return }
        lastElapsedPush = now
        var info = infoCenter.nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        infoCenter.nowPlayingInfo = info
    }

    func clear() {
        infoCenter.nowPlayingInfo = nil
        infoCenter.playbackState = .stopped
    }
}
