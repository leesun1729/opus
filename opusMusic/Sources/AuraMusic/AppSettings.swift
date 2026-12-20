import Foundation
import Observation

/// User preferences persisted in `UserDefaults`. The AppDelegate reads the
/// window-closing preference directly, so these keys are shared constants.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    /// Tests launch a second debug instance with an isolated preference domain.
    /// Normal builds always use the app's standard UserDefaults.
    nonisolated private static func currentDefaults() -> UserDefaults {
#if DEBUG
        if let suite = ProcessInfo.processInfo.environment["AURA_PREFS_SUITE"],
           !suite.isEmpty, let isolated = UserDefaults(suiteName: suite) {
            return isolated
        }
#endif
        return .standard
    }

    nonisolated static let closeWindowKeepsPlayingKey = "opus.closeWindowKeepsPlaying"
    nonisolated static let lyricsMotionEnabledKey = "opus.lyricsMotionEnabled"
    nonisolated static let lyricsTranslationEnabledKey = "opus.lyricsTranslationEnabled"
    nonisolated static let playbackVolumeKey = "opus.playbackVolume"

    static let defaultCloseWindowKeepsPlaying = true
    static let defaultLyricsMotionEnabled = true
    static let defaultLyricsTranslationEnabled = true
    static let defaultPlaybackVolume = 0.78

    @ObservationIgnored private let defaults: UserDefaults

    /// Closing the last window keeps the process (and AVPlayer) alive.
    var closeWindowKeepsPlaying: Bool {
        didSet { defaults.set(closeWindowKeepsPlaying, forKey: Self.closeWindowKeepsPlayingKey) }
    }

    /// Enables the karaoke sweep and spatial line transitions in lyrics.
    var lyricsMotionEnabled: Bool {
        didSet { defaults.set(lyricsMotionEnabled, forKey: Self.lyricsMotionEnabledKey) }
    }

    /// Shows a matched translation under the original lyric line.
    var lyricsTranslationEnabled: Bool {
        didSet { defaults.set(lyricsTranslationEnabled, forKey: Self.lyricsTranslationEnabledKey) }
    }

    /// Mirrors `PlayerEngine.volume` so the next launch starts at the same level.
    var playbackVolume: Double {
        didSet { defaults.set(min(1, max(0, playbackVolume)), forKey: Self.playbackVolumeKey) }
    }

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? Self.currentDefaults()
        self.defaults = store
        closeWindowKeepsPlaying = Self.bool(forKey: Self.closeWindowKeepsPlayingKey, default: Self.defaultCloseWindowKeepsPlaying, in: store)
        lyricsMotionEnabled = Self.bool(forKey: Self.lyricsMotionEnabledKey, default: Self.defaultLyricsMotionEnabled, in: store)
        lyricsTranslationEnabled = Self.bool(forKey: Self.lyricsTranslationEnabledKey, default: Self.defaultLyricsTranslationEnabled, in: store)
        let storedVolume = store.object(forKey: Self.playbackVolumeKey) as? Double ?? Self.defaultPlaybackVolume
        playbackVolume = min(1, max(0, storedVolume))
    }

    /// `UserDefaults.bool(forKey:)` collapses an absent key into `false`; keep
    /// the intended defaults by checking for an explicit stored value first.
    nonisolated static func bool(forKey key: String, default fallback: Bool, in defaults: UserDefaults? = nil) -> Bool {
        let store = defaults ?? Self.currentDefaults()
        guard store.object(forKey: key) != nil else { return fallback }
        return store.bool(forKey: key)
    }

    func restoreDefaults() {
        closeWindowKeepsPlaying = Self.defaultCloseWindowKeepsPlaying
        lyricsMotionEnabled = Self.defaultLyricsMotionEnabled
        lyricsTranslationEnabled = Self.defaultLyricsTranslationEnabled
        playbackVolume = Self.defaultPlaybackVolume
    }
}
