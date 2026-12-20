import AppKit
import SwiftUI

/// Brand gradient + "O" ring + equalizer bars, drawn full-bleed inside whatever
/// square the parent proposes. Used directly by `OpusLogo` and by the offline
/// app-icon generator so the in-app mark and the Dock icon stay identical.
struct OpusBrandMark: View {
    static let barHeights: [CGFloat] = [0.13, 0.225, 0.315, 0.185]

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.16, green: 0.09, blue: 0.52), location: 0.0),
                        .init(color: Color(red: 0.44, green: 0.22, blue: 0.95), location: 0.55),
                        .init(color: Color(red: 0.98, green: 0.31, blue: 0.50), location: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // Cool aurora glow spilling in from the upper-left corner.
                RadialGradient(
                    colors: [
                        Color(red: 0.36, green: 0.88, blue: 1.0).opacity(0.55),
                        Color(red: 0.36, green: 0.88, blue: 1.0).opacity(0.0),
                    ],
                    center: UnitPoint(x: 0.20, y: 0.12),
                    startRadius: 0,
                    endRadius: s * 0.72
                )
                // Warm ember glow in the lower-right corner.
                RadialGradient(
                    colors: [
                        Color(red: 1.0, green: 0.62, blue: 0.35).opacity(0.30),
                        Color(red: 1.0, green: 0.62, blue: 0.35).opacity(0.0),
                    ],
                    center: UnitPoint(x: 0.86, y: 0.94),
                    startRadius: 0,
                    endRadius: s * 0.62
                )
                Circle()
                    .strokeBorder(Color.white.opacity(0.96), lineWidth: s * 0.072)
                    .frame(width: s * 0.54, height: s * 0.54)
                HStack(alignment: .center, spacing: s * 0.046) {
                    ForEach(Array(Self.barHeights.enumerated()), id: \.offset) { _, height in
                        Capsule(style: .continuous)
                            .fill(Color.white)
                            .frame(width: s * 0.058, height: s * height)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Unified opus logo: the Apple Music red-pink note tile, shipped as a
/// template-independent PNG so the in-app mark matches the Dock icon. The
/// vector mark remains as a graceful fallback for unbundled `swift run` builds.
struct OpusLogo: View {
    var size: CGFloat = 30
    /// `nil` uses the standard squircle corner radius (22.3% of `size`).
    var cornerRadius: CGFloat? = nil

    var body: some View {
        let radius = cornerRadius ?? size * 0.223
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image = Self.appleMusicIcon {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
            } else {
                OpusBrandMark()
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(0.16), lineWidth: max(0.5, size * 0.014))
        )
    }

    /// Loaded from the assembled bundle (scripts/build.sh copies the PNG into
    /// Contents/Resources). Kept as a computed lookup so a bundle can be
    /// replaced or tested with a different icon without stale static state.
    private static var appleMusicIcon: NSImage? {
        guard let url = Bundle.main.url(forResource: "AppleMusicIcon", withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}
