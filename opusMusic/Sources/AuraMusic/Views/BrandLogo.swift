import SwiftUI

/// Vector fallback for unbundled `swift run` builds where the bundled artwork
/// cannot be loaded. It keeps the bright glass tile and dark glyph in both
/// appearances, matching the bundled light artwork selected by `OpusLogo`.
struct OpusBrandMark: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 255 / 255, green: 255 / 255, blue: 255 / 255), location: 0.0),
                        .init(color: Color(red: 252 / 255, green: 251 / 255, blue: 252 / 255), location: 0.5),
                        .init(color: Color(red: 247 / 255, green: 245 / 255, blue: 246 / 255), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Image(systemName: "music.note")
                    .font(.system(size: s * 0.56, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(red: 4 / 255, green: 4 / 255, blue: 5 / 255), Color(red: 25 / 255, green: 25 / 255, blue: 27 / 255)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: s * 0.03, y: s * 0.012)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Unified Opus logo using Apple Music's official bright glass tile with the
/// dark glyph (`OpusIcon.png`). It deliberately stays light in Dark Mode: the
/// logo is not inverted when the surrounding interface changes appearance.
/// The artwork comes from Music.app's own icon stack; no strokes or tinted
/// overlays are added, so its highlights and baked shadow stay intact.
struct OpusLogo: View {
    var size: CGFloat = 30
    /// `nil` uses the standard squircle radius (22.3% of `size`). Explicit
    /// radii are used when the logo fills an existing rounded artwork slot.
    var cornerRadius: CGFloat? = nil

    var body: some View {
        let radius = cornerRadius ?? size * 0.223
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Group {
            if let image = Self.icon {
                Image(platformImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
            } else {
                OpusBrandMark()
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
    }

    private static let icon: PlatformImage? = loadBundledIcon(named: "OpusIcon")

    private static func loadBundledIcon(named name: String) -> PlatformImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else {
            return nil
        }
        return PlatformImage.from(contentsOf: url)
    }
}
