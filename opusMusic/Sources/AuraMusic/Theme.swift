import SwiftUI

extension Color {
    /// Apple Music–style vibrant red-pink accent.
    static let auraAccent = Color(red: 0.98, green: 0.20, blue: 0.36)
    static let auraAccentSoft = Color(red: 1.0, green: 0.34, blue: 0.48)
    static let auraPink = Color(red: 0.98, green: 0.26, blue: 0.56)
    static let auraPurple = Color(red: 0.47, green: 0.33, blue: 0.96)
    static let auraBlue = Color(red: 0.24, green: 0.52, blue: 1.0)

    static let auraBgTop = Color(red: 0.085, green: 0.08, blue: 0.105)
    static let auraBgBottom = Color(red: 0.035, green: 0.03, blue: 0.045)

    static let auraText = Color.white.opacity(0.96)
    static let auraSecondary = Color.white.opacity(0.56)
    static let auraTertiary = Color.white.opacity(0.34)
    static let auraHover = Color.white.opacity(0.065)
    static let auraSelection = Color.white.opacity(0.11)
    static let auraSeparator = Color.white.opacity(0.075)
}

extension LinearGradient {
    static let auraAccentGradient = LinearGradient(
        colors: [.auraAccent, .auraPink],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let auraHeroGradient = LinearGradient(
        colors: [
            Color(red: 0.97, green: 0.26, blue: 0.42),
            Color(red: 0.62, green: 0.18, blue: 0.72),
            Color(red: 0.22, green: 0.18, blue: 0.62),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension Font {
    static func aura(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

// MARK: - Backgrounds

/// Deep dark gradient with soft red/indigo glow, used behind every screen.
struct AmbientBackground: View {
    var accent: Color? = nil
    var intensity: Double = 1.0

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.auraBgTop, .auraBgBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [(accent ?? .auraAccent).opacity(0.20 * intensity), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 760
            )
            RadialGradient(
                colors: [Color.auraPurple.opacity(0.15 * intensity), .clear],
                center: .bottomLeading,
                startRadius: 10,
                endRadius: 700
            )
        }
        .ignoresSafeArea()
    }
}

/// A vivid, full-bleed blurred artwork backdrop in the style of Apple Music's
/// Now Playing screen.
struct ArtworkBackdrop: View {
    let image: NSImage?

    var body: some View {
        ZStack {
            Color(red: 0.045, green: 0.04, blue: 0.06)
            if let image {
                // Use `Color.clear.overlay` so the oversized `scaledToFill` image
                // never participates in layout. Previously the image expanded the
                // root ZStack past the window width, which pushed the top-trailing
                // queue panel partly off-screen whenever Now Playing was visible.
                Color.clear
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(1.5)
                            .blur(radius: 72, opaque: true)
                            .saturation(1.4)
                            .brightness(-0.04)
                            .opacity(0.92)
                    }
                    .clipped()
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.30), location: 0.0),
                        .init(color: Color.black.opacity(0.06), location: 0.32),
                        .init(color: Color.black.opacity(0.16), location: 0.62),
                        .init(color: Color.black.opacity(0.62), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [Color(red: 0.26, green: 0.12, blue: 0.22), Color(red: 0.07, green: 0.05, blue: 0.10)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Glass helpers

extension View {
    /// Applies a Liquid Glass surface with the given corner radius.
    @ViewBuilder
    func auraGlass(cornerRadius: CGFloat = 24, tint: Color? = nil, interactive: Bool = false) -> some View {
        if let tint {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: .rect(cornerRadius: cornerRadius))
        } else {
            self.glassEffect(.regular.interactive(interactive), in: .rect(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder
    func auraGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        if let tint {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: .capsule)
        } else {
            self.glassEffect(.regular.interactive(interactive), in: .capsule)
        }
    }

    @ViewBuilder
    func auraGlassCircle(tint: Color? = nil, interactive: Bool = true) -> some View {
        if let tint {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: .circle)
        } else {
            self.glassEffect(.regular.interactive(interactive), in: .circle)
        }
    }

    /// Subtle hairline that lifts dark surfaces apart.
    func auraHairline(cornerRadius: CGFloat) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.6)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Button styles

/// Pill button used for primary actions (Play, Import…) with our own paint.
struct AccentPillButtonStyle: ButtonStyle {
    var prominent: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        AccentPillBody(configuration: configuration, prominent: prominent)
    }

    private struct AccentPillBody: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @AuraState private var hovering = false

        var body: some View {
            configuration.label
                .font(.aura(14, .semibold))
                .foregroundStyle(prominent ? Color.white : Color.auraText)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background {
                    if prominent {
                        Capsule(style: .continuous)
                            .fill(LinearGradient.auraAccentGradient)
                    } else {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(hovering ? 0.16 : 0.10))
                    }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(prominent ? 0.20 : 0.10), lineWidth: 0.6)
                )
                .shadow(color: prominent ? Color.auraAccent.opacity(0.35) : .clear, radius: 14, y: 6)
                .scaleEffect(configuration.isPressed ? 0.96 : (hovering ? 1.03 : 1.0))
                .opacity(configuration.isPressed ? 0.9 : 1)
                .onHover { hovering = $0 }
                .animation(.spring(response: 0.25, dampingFraction: 0.72), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }
}

/// Plain icon button with a circular hover highlight.
struct HoverCircleButtonStyle: ButtonStyle {
    var size: CGFloat = 30
    var active: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        HoverCircleBody(configuration: configuration, size: size, active: active)
    }

    private struct HoverCircleBody: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let active: Bool
        @AuraState private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(active ? Color.auraAccentSoft : Color.auraText.opacity(hovering ? 1 : 0.82))
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(Color.white.opacity(configuration.isPressed ? 0.18 : (hovering ? 0.10 : 0)))
                )
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(.easeOut(duration: 0.14), value: hovering)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}
