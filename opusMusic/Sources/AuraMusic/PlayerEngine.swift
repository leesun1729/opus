import AVFoundation
import Foundation
import Observation

extension Notification.Name {
    /// Posted on every explicit seek (`PlayerEngine.seek`) so web lyrics jump immediately.
    static let auraPlayerDidSeek = Notification.Name("opus.playerDidSeek")
}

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
#if os(iOS)
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeChangeObserver: NSObjectProtocol?
#endif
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
        // Playback always uses local cached files; waiting to minimize stalling
        // only adds avoidable startup delay for local AVPlayerItems.
        player.automaticallyWaitsToMinimizeStalling = false
        PlatformAudioSession.configureForPlayback()

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated {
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
#if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.pause()
                case .ended:
                    if let optionsRaw,
                       AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                        PlatformAudioSession.activateIfNeeded()
                        self.play()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let reasonRaw,
                      AVAudioSession.RouteChangeReason(rawValue: reasonRaw) == .oldDeviceUnavailable else { return }
                self.pause()
            }
        }
#endif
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
            PlatformAudioSession.activateIfNeeded()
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
        PlatformAudioSession.activateIfNeeded()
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
        NotificationCenter.default.post(name: .auraPlayerDidSeek, object: NSNumber(value: clamped))
    }

    /// Exact live AVPlayer clock for syncing external lyric renderers (not the
    /// 5 Hz cached `currentTime` property).
    func clockSnapshot() -> (time: Double, isPlaying: Bool, rate: Double) {
        guard player.currentItem != nil else { return (0, false, 1) }
        let seconds = player.currentTime().seconds
        let t = seconds.isFinite && seconds >= 0 ? seconds : currentTime
        let r = Double(player.rate)
        return (t, r > 0.001, r > 0.001 ? r : 1.0)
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
            let changed = abs(currentTime - seconds) >= 0.01
            if !changed && !isPlaying {
                return
            }
            if changed {
                currentTime = seconds
            }
        } else if !isPlaying {
            return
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
