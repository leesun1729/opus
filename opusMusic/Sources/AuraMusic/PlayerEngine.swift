import AVFoundation
import Foundation
import Observation

/// Owns the AVPlayer and exposes observable transport state.
@MainActor
@Observable
final class PlayerEngine {
    enum LoadState: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var currentItemId: ObjectIdentifier?
    @ObservationIgnored private var tickObservers: [UUID: (Double, Double) -> Void] = [:]

    @ObservationIgnored var onTrackEnded: (() -> Void)?
    @ObservationIgnored var onTick: ((Double, Double) -> Void)?
    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored var onReadyToPlay: (() -> Void)?
    @ObservationIgnored var onVolumeChanged: ((Double) -> Void)?

    private(set) var itemKey: String?
    private(set) var loadState: LoadState = .idle
    var isPlaying: Bool = false
    var currentTime: Double = 0
    var duration: Double = 0
    var volume: Double = 0.78 { didSet { applyVolume(); onVolumeChanged?(volume) } }
    var isMuted: Bool = false { didSet { applyVolume() } }

    init() {
        player.actionAtItemEnd = .pause
        player.volume = Float(volume)
        player.automaticallyWaitsToMinimizeStalling = true

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                self?.tick(seconds)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let itemId = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self, let itemId, itemId == self.currentItemId else { return }
                self.handleTrackEnded()
            }
        }

        failureObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let itemId = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            let text = message ?? "播放意外中断"
            Task { @MainActor [weak self] in
                guard let self, let itemId, itemId == self.currentItemId else { return }
                self.loadState = .failed(text)
                self.isPlaying = false
                self.onFailure?(text)
            }
        }
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
    }

    // MARK: - Playback clock subscribers

    /// A lightweight 5 Hz clock for views that should not invalidate their whole
    /// body whenever `currentTime` changes (notably the lyrics sheet).
    func addTickObserver(_ observer: @escaping (Double, Double) -> Void) -> UUID {
        let token = UUID()
        tickObservers[token] = observer
        return token
    }

    func removeTickObserver(_ token: UUID) {
        tickObservers.removeValue(forKey: token)
    }

    // MARK: - Loading

    func load(url: URL, key: String, autoplay: Bool, durationHint: Double) {
        itemObservation = nil
        let item = AVPlayerItem(url: url)
        let itemId = ObjectIdentifier(item)
        currentItemId = itemId
        itemKey = key
        currentTime = 0
        duration = durationHint > 0 ? durationHint : 0
        loadState = .loading

        itemObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let rawStatus = observed.status.rawValue
            let seconds = observed.duration.seconds
            let errorText = observed.error?.localizedDescription ?? ""
            Task { @MainActor [weak self] in
                guard let self, itemId == self.currentItemId else { return }
                self.itemStatusChanged(rawStatus: rawStatus, itemDuration: seconds, errorText: errorText)
            }
        }

        player.replaceCurrentItem(with: item)
        if autoplay {
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        pushTick()
    }

    private func itemStatusChanged(rawStatus: Int, itemDuration: Double, errorText: String) {
        switch rawStatus {
        case AVPlayerItem.Status.failed.rawValue:
            let text = errorText.isEmpty ? "无法解码该音频" : errorText
            loadState = .failed(text)
            isPlaying = false
            onFailure?(text)
        case AVPlayerItem.Status.readyToPlay.rawValue:
            loadState = .ready
            if itemDuration.isFinite && itemDuration > 0 {
                duration = itemDuration
            }
            onReadyToPlay?()
        default:
            break
        }
    }

    // MARK: - Transport

    func play() {
        guard player.currentItem != nil else { return }
        if duration > 0, currentTime >= duration - 0.05 {
            currentTime = 0
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
        isPlaying = true
        pushTick()
    }

    func pause() {
        player.pause()
        isPlaying = false
        pushTick()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        guard player.currentItem != nil else { return }
        let upper = duration > 0 ? duration : seconds
        let clamped = min(max(0, seconds), upper)
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        pushTick()
    }

    func replay() {
        seek(to: 0)
        play()
    }

    func stop() {
        itemObservation = nil
        currentItemId = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        itemKey = nil
        loadState = .idle
        currentTime = 0
        duration = 0
        pushTick()
    }

    // MARK: - Internals

    private func tick(_ seconds: Double) {
        guard player.currentItem != nil else { return }
        if seconds.isFinite && seconds >= 0 {
            currentTime = seconds
        }
        pushTick()
    }

    private func pushTick() {
        onTick?(currentTime, duration)
        // Copy before calling out so an observer may safely remove itself.
        for observer in Array(tickObservers.values) {
            observer(currentTime, duration)
        }
    }

    private func handleTrackEnded() {
        isPlaying = false
        if duration > 0 { currentTime = duration }
        pushTick()
        onTrackEnded?()
    }

    private func applyVolume() {
        player.isMuted = isMuted
        player.volume = Float(max(0, min(1, volume)))
    }
}
