import AVFoundation
import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#elseif canImport(UIKit)
import AVKit
import UIKit
typealias PlatformImage = UIImage
#endif

extension PlatformImage {
    nonisolated static func from(cgImage: CGImage) -> PlatformImage {
#if os(macOS)
        NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
#else
        UIImage(cgImage: cgImage)
#endif
    }

    nonisolated static func from(contentsOf url: URL) -> PlatformImage? {
#if os(macOS)
        NSImage(contentsOf: url)
#else
        UIImage(contentsOfFile: url.path)
#endif
    }

    nonisolated static func from(data: Data) -> PlatformImage? {
#if os(macOS)
        NSImage(data: data)
#else
        UIImage(data: data)
#endif
    }

    var underlyingCGImage: CGImage? {
#if os(macOS)
        cgImage(forProposedRect: nil, context: nil, hints: nil)
#else
        cgImage
#endif
    }

    var estimatedPixelCost: Int {
        if let cg = underlyingCGImage {
            return max(4096, cg.width * cg.height * 4)
        }
        return max(4096, Int(size.width * size.height * 4))
    }
}

extension Image {
    init(platformImage: PlatformImage) {
#if os(macOS)
        self.init(nsImage: platformImage)
#else
        self.init(uiImage: platformImage)
#endif
    }
}

/// Dynamic semantic color that adapts immediately to system, light, and dark
/// appearance on both macOS (AppKit) and iOS/iPadOS (UIKit).
func adaptiveRGBA(
    light: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
    dark: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
) -> Color {
#if os(macOS)
    let lightColor = NSColor(calibratedRed: light.r, green: light.g, blue: light.b, alpha: light.a)
    let darkColor = NSColor(calibratedRed: dark.r, green: dark.g, blue: dark.b, alpha: dark.a)
    return Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark ? darkColor : lightColor
    }))
#else
    return Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: dark.r, green: dark.g, blue: dark.b, alpha: dark.a)
        }
        return UIColor(red: light.r, green: light.g, blue: light.b, alpha: light.a)
    })
#endif
}

func adaptiveWhite(lightWhite: CGFloat, lightAlpha: CGFloat, darkWhite: CGFloat, darkAlpha: CGFloat) -> Color {
    adaptiveRGBA(
        light: (lightWhite, lightWhite, lightWhite, lightAlpha),
        dark: (darkWhite, darkWhite, darkWhite, darkAlpha)
    )
}

enum PlatformPasteboard {
    @MainActor
    static func copy(_ text: String) {
#if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
#else
        UIPasteboard.general.string = text
#endif
    }
}

enum PlatformScreen {
    @MainActor
    static var backingScale: CGFloat {
#if os(macOS)
        NSScreen.main?.backingScaleFactor ?? 2.0
#else
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                return windowScene.screen.scale
            }
        }
        return 3.0
#endif
    }

    static var scaleDidChangeNotification: Notification.Name {
#if os(macOS)
        NSApplication.didChangeScreenParametersNotification
#else
        UIScene.didActivateNotification
#endif
    }
}

enum PlatformAudioSession {
    @MainActor
    static func configureForPlayback() {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // `.longFormAudio` tells iOS to present Opus natively in Dynamic Island
        // and the Lock Screen Now Playing widget alongside Apple Music.
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? session.setActive(true)
#endif
    }

    @MainActor
    static func activateIfNeeded() {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? session.setActive(true)
#endif
    }
}

extension View {
    @ViewBuilder
    func platformExitCommand(_ action: @escaping () -> Void) -> some View {
#if os(macOS)
        self.onExitCommand(perform: action)
#else
        self
#endif
    }

    @ViewBuilder
    func platformPlainMenuStyle() -> some View {
#if os(macOS)
        self
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
#else
        self.buttonStyle(.plain)
#endif
    }
}

#if os(iOS)
/// Native AirPlay / Bluetooth output route picker for iPhone and iPad.
struct AirPlayRoutePickerView: UIViewRepresentable {
    var tintColor: UIColor = .label
    var activeTintColor: UIColor = UIColor(red: 0.98, green: 0.20, blue: 0.36, alpha: 1)

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: .zero)
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
#endif

enum PlatformKeyboard {
    @MainActor
    static func dismiss() {
#if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
#endif
    }
}
