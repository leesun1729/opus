#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation
import Observation


enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

#if os(macOS)
    nonisolated var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// Applies the appearance through `NSApp.appearance` as the single source of
    /// truth. Avoid pairing this with SwiftUI's `.preferredColorScheme(_:)`: on
    /// macOS, returning `.preferredColorScheme` from `.light`/`.dark` back to
    /// `nil` leaves `@Environment(\.colorScheme)` stuck on the previous scheme
    /// instead of syncing with the system appearance.
    @MainActor
    func applyToAppKit() {
        let app = NSApp ?? NSApplication.shared
        app.appearance = nsAppearance
        for window in app.windows where window.identifier?.rawValue != "NSStatusBarWindow" {
            if window.appearance != nil {
                window.appearance = nil
            }
        }
        Self.syncDockIcon(for: app)
    }

    @MainActor private static let dockIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }()

    /// Uses the official bright glass tile with dark glyph in both appearances.
    /// Dark Mode changes the surrounding UI, not this logo; never swap in the
    /// inverted artwork or a dark tile for the Dock icon.
    @MainActor
    static func syncDockIcon(for app: NSApplication? = nil) {
        let resolvedApp = app ?? NSApp ?? NSApplication.shared
        if let icon = dockIcon {
            resolvedApp.applicationIconImage = icon
        }
    }
#elseif canImport(UIKit)
    nonisolated var uiUserInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor
    func applyToAppKit() {
        let style = uiUserInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
#endif
}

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
    nonisolated static let immersiveFullScreenEnabledKey = "opus.immersiveFullScreenEnabled"
    nonisolated static let beatRipplesEnabledKey = "opus.beatRipplesEnabled"
    nonisolated static let lyricsMotionEnabledKey = "opus.lyricsMotionEnabled"
    nonisolated static let lyricsTranslationEnabledKey = "opus.lyricsTranslationEnabled"
    nonisolated static let playbackVolumeKey = "opus.playbackVolume"
    nonisolated static let appearanceModeKey = "opus.appearanceMode"

    static let defaultCloseWindowKeepsPlaying = true
    static let defaultImmersiveFullScreenEnabled = true
    static let defaultBeatRipplesEnabled = true
    static let defaultLyricsMotionEnabled = true
    static let defaultLyricsTranslationEnabled = true
    static let defaultPlaybackVolume = 0.78
    nonisolated static let defaultAppearanceMode = AppearanceMode.system

    @ObservationIgnored private let defaults: UserDefaults

    /// Closing the last window keeps the process (and AVPlayer) alive.
    var closeWindowKeepsPlaying: Bool {
        didSet { defaults.set(closeWindowKeepsPlaying, forKey: Self.closeWindowKeepsPlayingKey) }
    }

    /// Automatically hides Now Playing controls after mouse inactivity in fullscreen.
    var immersiveFullScreenEnabled: Bool {
        didSet { defaults.set(immersiveFullScreenEnabled, forKey: Self.immersiveFullScreenEnabledKey) }
    }

    /// Renders audio-reactive concentric beat ripples behind the vinyl centerpiece.
    var beatRipplesEnabled: Bool {
        didSet { defaults.set(beatRipplesEnabled, forKey: Self.beatRipplesEnabledKey) }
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

    var appearanceMode: AppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey)
            appearanceMode.applyToAppKit()
        }
    }

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? Self.currentDefaults()
        self.defaults = store
        closeWindowKeepsPlaying = Self.bool(forKey: Self.closeWindowKeepsPlayingKey, default: Self.defaultCloseWindowKeepsPlaying, in: store)
        immersiveFullScreenEnabled = Self.bool(forKey: Self.immersiveFullScreenEnabledKey, default: Self.defaultImmersiveFullScreenEnabled, in: store)
        beatRipplesEnabled = Self.bool(forKey: Self.beatRipplesEnabledKey, default: Self.defaultBeatRipplesEnabled, in: store)
        lyricsMotionEnabled = Self.bool(forKey: Self.lyricsMotionEnabledKey, default: Self.defaultLyricsMotionEnabled, in: store)
        lyricsTranslationEnabled = Self.bool(forKey: Self.lyricsTranslationEnabledKey, default: Self.defaultLyricsTranslationEnabled, in: store)
        let storedVolume = store.object(forKey: Self.playbackVolumeKey) as? Double ?? Self.defaultPlaybackVolume
        playbackVolume = min(1, max(0, storedVolume))
        let storedAppearance = store.string(forKey: Self.appearanceModeKey) ?? ""
        appearanceMode = AppearanceMode(rawValue: storedAppearance) ?? Self.defaultAppearanceMode
    }

    /// `UserDefaults.bool(forKey:)` collapses an absent key into `false`; keep
    /// the intended defaults by checking for an explicit stored value first.
    nonisolated static func bool(forKey key: String, default fallback: Bool, in defaults: UserDefaults? = nil) -> Bool {
        let store = defaults ?? Self.currentDefaults()
        guard store.object(forKey: key) != nil else { return fallback }
        return store.bool(forKey: key)
    }

    nonisolated static func currentAppearanceMode(in defaults: UserDefaults? = nil) -> AppearanceMode {
        let store = defaults ?? currentDefaults()
        let raw = store.string(forKey: appearanceModeKey) ?? ""
        return AppearanceMode(rawValue: raw) ?? defaultAppearanceMode
    }

    @MainActor
    func applyAppearanceNow() {
        appearanceMode.applyToAppKit()
    }

    func restoreDefaults() {
        closeWindowKeepsPlaying = Self.defaultCloseWindowKeepsPlaying
        immersiveFullScreenEnabled = Self.defaultImmersiveFullScreenEnabled
        beatRipplesEnabled = Self.defaultBeatRipplesEnabled
        lyricsMotionEnabled = Self.defaultLyricsMotionEnabled
        lyricsTranslationEnabled = Self.defaultLyricsTranslationEnabled
        playbackVolume = Self.defaultPlaybackVolume
        appearanceMode = Self.defaultAppearanceMode
    }
}
