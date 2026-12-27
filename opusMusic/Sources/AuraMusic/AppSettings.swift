#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation
import Observation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans
    case en

    var id: String { rawValue }

    func title(isEnglish: Bool) -> String {
        switch self {
        case .system: return isEnglish ? "System" : "跟随系统"
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "globe"
        case .zhHans: return "character.book.closed"
        case .en: return "a.circle"
        }
    }

    var resolvesToEnglish: Bool {
        switch self {
        case .en: return true
        case .zhHans: return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            return preferred.hasPrefix("en")
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        title(isEnglish: false)
    }

    func title(isEnglish: Bool) -> String {
        switch self {
        case .system: return isEnglish ? "System" : "跟随系统"
        case .light: return isEnglish ? "Light" : "浅色"
        case .dark: return isEnglish ? "Dark" : "深色"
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

/// User preferences persisted in `UserDefaults`.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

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
    nonisolated static let languageKey = "opus.language"
    nonisolated static let crossfadeEnabledKey = "opus.crossfadeEnabled"
    nonisolated static let crossfadeDurationKey = "opus.crossfadeDuration"

    static let defaultCloseWindowKeepsPlaying = true
    static let defaultImmersiveFullScreenEnabled = true
    static let defaultBeatRipplesEnabled = true
    static let defaultLyricsMotionEnabled = true
    static let defaultLyricsTranslationEnabled = true
    static let defaultPlaybackVolume = 0.78
    nonisolated static let defaultAppearanceMode = AppearanceMode.system
    nonisolated static let defaultLanguage = AppLanguage.system
    static let defaultCrossfadeEnabled = true
    static let defaultCrossfadeDuration = 4.0

    @ObservationIgnored private let defaults: UserDefaults

    var closeWindowKeepsPlaying: Bool {
        didSet { defaults.set(closeWindowKeepsPlaying, forKey: Self.closeWindowKeepsPlayingKey) }
    }

    var immersiveFullScreenEnabled: Bool {
        didSet { defaults.set(immersiveFullScreenEnabled, forKey: Self.immersiveFullScreenEnabledKey) }
    }

    var beatRipplesEnabled: Bool {
        didSet { defaults.set(beatRipplesEnabled, forKey: Self.beatRipplesEnabledKey) }
    }

    var lyricsMotionEnabled: Bool {
        didSet { defaults.set(lyricsMotionEnabled, forKey: Self.lyricsMotionEnabledKey) }
    }

    var lyricsTranslationEnabled: Bool {
        didSet { defaults.set(lyricsTranslationEnabled, forKey: Self.lyricsTranslationEnabledKey) }
    }

    var playbackVolume: Double {
        didSet { defaults.set(min(1, max(0, playbackVolume)), forKey: Self.playbackVolumeKey) }
    }

    var appearanceMode: AppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey)
            appearanceMode.applyToAppKit()
        }
    }

    var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Self.languageKey)
        }
    }

    var crossfadeEnabled: Bool {
        didSet { defaults.set(crossfadeEnabled, forKey: Self.crossfadeEnabledKey) }
    }

    var crossfadeDuration: Double {
        didSet { defaults.set(min(12, max(1, crossfadeDuration)), forKey: Self.crossfadeDurationKey) }
    }

    static let hiddenRemotePlaylistKeysKey = "aura.hiddenRemotePlaylistKeys"
    var hiddenRemotePlaylistKeys: Set<String> {
        didSet { defaults.set(Array(hiddenRemotePlaylistKeys), forKey: Self.hiddenRemotePlaylistKeysKey) }
    }

    nonisolated static let syncedCloudPlaylistOrderKey = "opus.syncedCloudPlaylistOrder"
    var syncedCloudPlaylistOrder: [String] {
        didSet { defaults.set(syncedCloudPlaylistOrder, forKey: Self.syncedCloudPlaylistOrderKey) }
    }

    /// True when the active language preference resolves to English.
    var isEnglish: Bool {
        language.resolvesToEnglish
    }

    /// Instant runtime bilingual helper so switching language updates all SwiftUI views immediately.
    func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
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
        let storedLang = store.string(forKey: Self.languageKey) ?? ""
        language = AppLanguage(rawValue: storedLang) ?? Self.defaultLanguage
        crossfadeEnabled = Self.bool(forKey: Self.crossfadeEnabledKey, default: Self.defaultCrossfadeEnabled, in: store)
        let storedCrossfade = store.object(forKey: Self.crossfadeDurationKey) as? Double ?? Self.defaultCrossfadeDuration
        crossfadeDuration = min(12, max(1, storedCrossfade))
        let storedHidden = store.stringArray(forKey: Self.hiddenRemotePlaylistKeysKey) ?? []
        hiddenRemotePlaylistKeys = Set(storedHidden)
        syncedCloudPlaylistOrder = store.stringArray(forKey: Self.syncedCloudPlaylistOrderKey) ?? []
    }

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
        language = Self.defaultLanguage
        crossfadeEnabled = Self.defaultCrossfadeEnabled
        crossfadeDuration = Self.defaultCrossfadeDuration
    }
}
