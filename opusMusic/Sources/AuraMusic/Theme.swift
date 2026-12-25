import SwiftUI

extension Color {
    /// Apple Music–style vibrant red-pink accent.
    static let auraAccent = Color(red: 0.98, green: 0.20, blue: 0.36)
    static let auraAccentSoft = adaptiveRGBA(
        light: (0.86, 0.14, 0.28, 1),
        dark: (1.0, 0.34, 0.48, 1)
    )
    static let auraPink = Color(red: 0.98, green: 0.26, blue: 0.56)
    static let auraPurple = Color(red: 0.47, green: 0.33, blue: 0.96)
    static let auraBlue = Color(red: 0.24, green: 0.52, blue: 1.0)

    static let auraBgTop = adaptiveRGBA(
        light: (0.968, 0.958, 0.972, 1),
        dark: (0.085, 0.08, 0.105, 1)
    )
    static let auraBgBottom = adaptiveRGBA(
        light: (0.915, 0.905, 0.932, 1),
        dark: (0.035, 0.03, 0.045, 1)
    )

    static let auraText = adaptiveRGBA(
        light: (0.10, 0.09, 0.13, 0.92),
        dark: (1, 1, 1, 0.96)
    )
    static let auraSecondary = adaptiveWhite(lightWhite: 0, lightAlpha: 0.60, darkWhite: 1, darkAlpha: 0.58)
    static let auraTertiary = adaptiveWhite(lightWhite: 0, lightAlpha: 0.42, darkWhite: 1, darkAlpha: 0.38)
    static let auraHover = adaptiveWhite(lightWhite: 0, lightAlpha: 0.05, darkWhite: 1, darkAlpha: 0.065)
    static let auraSelection = adaptiveWhite(lightWhite: 0, lightAlpha: 0.075, darkWhite: 1, darkAlpha: 0.11)
    static let auraSeparator = adaptiveWhite(lightWhite: 0, lightAlpha: 0.08, darkWhite: 1, darkAlpha: 0.075)
    static let auraStroke = adaptiveWhite(lightWhite: 0, lightAlpha: 0.08, darkWhite: 1, darkAlpha: 0.08)
    static let auraSurface = adaptiveWhite(lightWhite: 1, lightAlpha: 0.62, darkWhite: 1, darkAlpha: 0.05)
    static let auraGlassTint = adaptiveWhite(lightWhite: 1, lightAlpha: 0.55, darkWhite: 0, darkAlpha: 0.16)
    static let auraCardGlassTint = adaptiveWhite(lightWhite: 1, lightAlpha: 0.55, darkWhite: 1, darkAlpha: 0.018)
    static let auraInputBg = adaptiveWhite(lightWhite: 1, lightAlpha: 0.88, darkWhite: 0, darkAlpha: 0.28)
    static let auraWarningText = adaptiveRGBA(
        light: (0.72, 0.40, 0.04, 1),
        dark: (1.0, 0.82, 0.45, 1)
    )
    static let auraErrorText = adaptiveRGBA(
        light: (0.78, 0.12, 0.18, 1),
        dark: (1.0, 0.55, 0.55, 1)
    )
    static let auraErrorBannerText = adaptiveRGBA(
        light: (0.72, 0.12, 0.16, 1),
        dark: (1.0, 0.78, 0.78, 1)
    )
    static let auraPopoverBg = adaptiveRGBA(
        light: (0.985, 0.98, 0.99, 1),
        dark: (0.10, 0.09, 0.13, 1)
    )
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
    @Environment(\.colorScheme) private var colorScheme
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
                colors: [(accent ?? .auraAccent).opacity((colorScheme == .dark ? 0.20 : 0.14) * intensity), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 760
            )
            RadialGradient(
                colors: [Color.auraPurple.opacity((colorScheme == .dark ? 0.15 : 0.09) * intensity), .clear],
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
    @Environment(\.colorScheme) private var colorScheme
    let image: PlatformImage?

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack {
            (isDark ? Color(red: 0.045, green: 0.04, blue: 0.06) : Color(red: 0.95, green: 0.935, blue: 0.96))
            if let image {
                Color.clear
                    .overlay {
                        // Image is already pre-blurred in ArtworkStore so the GPU
                        // only performs a single bilinear texture sample per pixel.
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(1.12)
                            .saturation(isDark ? 1.4 : 1.2)
                            .brightness(isDark ? -0.04 : 0.06)
                            .opacity(isDark ? 0.92 : 0.55)
                    }
                    .clipped()
                if isDark {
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
                    // Pastel white veil lets dark lyrics and controls stay legible over artwork tint.
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.74), location: 0.0),
                            .init(color: Color.white.opacity(0.80), location: 0.35),
                            .init(color: Color.white.opacity(0.84), location: 0.70),
                            .init(color: Color.white.opacity(0.90), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            } else {
                LinearGradient(
                    colors: isDark
                        ? [Color(red: 0.26, green: 0.12, blue: 0.22), Color(red: 0.07, green: 0.05, blue: 0.10)]
                        : [Color(red: 0.96, green: 0.90, blue: 0.93), Color(red: 0.92, green: 0.91, blue: 0.97)],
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
                .strokeBorder(Color.auraStroke, lineWidth: 0.6)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Button styles

/// Pill button used for primary actions (Play, Import…) with our own paint.
struct AccentPillButtonStyle: ButtonStyle {
    var prominent: Bool = true
    var onDarkSurface: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        AccentPillBody(configuration: configuration, prominent: prominent, onDarkSurface: onDarkSurface)
    }

    private struct AccentPillBody: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        var onDarkSurface: Bool = false
        @AuraState private var hovering = false

        var body: some View {
            configuration.label
                .font(.aura(14, .semibold))
                .foregroundStyle(prominent || onDarkSurface ? Color.white : Color.auraText)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background {
                    if prominent {
                        Capsule(style: .continuous)
                            .fill(LinearGradient.auraAccentGradient)
                    } else if onDarkSurface {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(hovering ? 0.24 : 0.16))
                    } else {
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(hovering ? 0.12 : 0.065))
                    }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(prominent || onDarkSurface ? Color.white.opacity(0.24) : Color.auraStroke, lineWidth: 0.6)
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
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.08 : 0)))
                )
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(.easeOut(duration: 0.14), value: hovering)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}
