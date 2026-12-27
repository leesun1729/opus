import Foundation
import MediaPlayer

/// Bridges playback state to macOS Control Center / media keys and iOS Lock Screen
/// & Dynamic Island native Now Playing presentation.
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
    var onToggleFavorite: (() -> Void)?
    var onToggleShuffle: (() -> Void)?
    var onCycleRepeat: (() -> Void)?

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

        // Exposes the Favorite Star toggle directly on iOS Lock Screen & Dynamic Island.
        rc.likeCommand.isEnabled = true
        rc.likeCommand.localizedTitle = "喜爱"
        rc.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onToggleFavorite?() }
            return .success
        }

        rc.changeShuffleModeCommand.isEnabled = true
        rc.changeShuffleModeCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onToggleShuffle?() }
            return .success
        }

        rc.changeRepeatModeCommand.isEnabled = true
        rc.changeRepeatModeCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onCycleRepeat?() }
            return .success
        }
    }

    /// Push a fresh track / state into Lock Screen, Dynamic Island, and Control Center.
    func update(
        track: Track,
        duration: Double,
        elapsed: Double,
        isPlaying: Bool,
        artwork: PlatformImage?,
        isFavorite: Bool = false,
        shuffle: Bool = false,
        repeatMode: String = "all",
        queueIndex: Int? = nil,
        queueCount: Int? = nil
    ) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist.isEmpty ? track.sourceLabel : track.artist,
            MPMediaItemPropertyAlbumTitle: track.album.isEmpty ? "Opus" : track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if let queueIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queueIndex
        }
        if let queueCount, queueCount > 0 {
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queueCount
        }
        if let artwork {
            let size = artwork.size
            let mpArtwork = MPMediaItemArtwork(boundsSize: size) { _ in artwork }
            info[MPMediaItemPropertyArtwork] = mpArtwork
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused
        updateCommandStates(isFavorite: isFavorite, shuffle: shuffle, repeatMode: repeatMode)
        lastElapsedPush = Date().timeIntervalSince1970
    }

    func updateCommandStates(isFavorite: Bool, shuffle: Bool, repeatMode: String) {
        let rc = MPRemoteCommandCenter.shared()
        rc.likeCommand.isActive = isFavorite
        rc.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        switch repeatMode {
        case "one": rc.changeRepeatModeCommand.currentRepeatType = .one
        case "all": rc.changeRepeatModeCommand.currentRepeatType = .all
        default: rc.changeRepeatModeCommand.currentRepeatType = .off
        }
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
        infoCenter.playbackState = rate > 0.01 ? .playing : .paused
    }

    func clear() {
        infoCenter.nowPlayingInfo = nil
        infoCenter.playbackState = .stopped
    }
}
