import SwiftUI

extension Color {
    /// Apple Music signature crimson-red accent (#FA233B light / #FA2D48 dark).
    static let auraAccent = Color(red: 250 / 255, green: 35 / 255, blue: 59 / 255)
    static let auraAccentSoft = adaptiveRGBA(
        light: (250 / 255, 35 / 255, 59 / 255, 1),
        dark: (255 / 255, 55 / 255, 95 / 255, 1)
    )
    static let auraPink = Color(red: 250 / 255, green: 88 / 255, blue: 106 / 255)
    static let auraPurple = Color(red: 0.47, green: 0.33, blue: 0.96)
    static let auraBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    /// Crisp Apple Music surface palette: pure white in Light Mode, obsidian black in Dark Mode.
    static let auraBgTop = adaptiveRGBA(
        light: (1.0, 1.0, 1.0, 1),
        dark: (0.045, 0.045, 0.055, 1)
    )
    static let auraBgBottom = adaptiveRGBA(
        light: (0.985, 0.985, 0.992, 1),
        dark: (0.015, 0.015, 0.020, 1)
    )

    static let auraText = adaptiveRGBA(
        light: (0.07, 0.07, 0.09, 0.96),
        dark: (1, 1, 1, 0.96)
    )
    static let auraSecondary = adaptiveWhite(lightWhite: 0, lightAlpha: 0.56, darkWhite: 1, darkAlpha: 0.58)
    static let auraTertiary = adaptiveWhite(lightWhite: 0, lightAlpha: 0.38, darkWhite: 1, darkAlpha: 0.36)
    static let auraHover = adaptiveWhite(lightWhite: 0, lightAlpha: 0.045, darkWhite: 1, darkAlpha: 0.07)
    static let auraSelection = adaptiveWhite(lightWhite: 0, lightAlpha: 0.075, darkWhite: 1, darkAlpha: 0.12)
    static let auraSeparator = adaptiveWhite(lightWhite: 0, lightAlpha: 0.08, darkWhite: 1, darkAlpha: 0.09)
    static let auraStroke = adaptiveWhite(lightWhite: 0, lightAlpha: 0.075, darkWhite: 1, darkAlpha: 0.10)
    static let auraSurface = adaptiveRGBA(
        light: (0.955, 0.955, 0.968, 1),
        dark: (0.11, 0.11, 0.12, 1)
    )
    static let auraGlassTint = Color.clear
    static let auraCardGlassTint = Color.clear
    static let auraInputBg = adaptiveRGBA(
        light: (0.935, 0.935, 0.95, 1),
        dark: (0.13, 0.13, 0.145, 1)
    )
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

/// Crisp Apple Music editorial canvas: pure bright surface in Light Mode and
/// deep obsidian canvas in Dark Mode with only a whisper of ambient depth.
struct AmbientBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var accent: Color? = nil
    var intensity: Double = 1.0

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.auraBgTop, .auraBgBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            if colorScheme == .dark {
                RadialGradient(
                    colors: [(accent ?? .auraAccent).opacity(0.08 * intensity), .clear],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 680
                )
            }
        }
        .ignoresSafeArea()
    }
}

/// Apple Music–faithful animated fluid album-artwork mesh backdrop.
///
/// Renders multiple slowly drifting, rotated layers of the pre-blurred album
/// cover with rich saturation and contrast-safe dark scrim so white typography,
/// frosted glass controls, and luminous AMLL karaoke lyrics stay vivid and
/// legible in both Light Mode and Dark Mode (matching Apple Music macOS & iOS).
struct ArtworkBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let image: PlatformImage?
    var isPlaying: Bool = true

    private var shouldAnimate: Bool { isPlaying && !reduceMotion }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.055, blue: 0.08)

            if let image {
                TimelineView(.animation(paused: !shouldAnimate)) { context in
                    let t = shouldAnimate ? context.date.timeIntervalSinceReferenceDate : 0.0
                    let driftA = sin(t * 0.14) * 52
                    let driftB = cos(t * 0.11) * 44
                    let rotA = sin(t * 0.07) * 14
                    let rotB = cos(t * 0.09) * 18

                    ZStack {
                        // Primary saturated album wash filling the full viewport
                        Color.clear
                            .overlay {
                                Image(platformImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .scaleEffect(1.32)
                                    .rotationEffect(.degrees(rotA))
                                    .offset(x: driftA * 0.45, y: driftB * 0.35)
                                    .saturation(1.65)
                                    .brightness(-0.08)
                            }
                            .clipped()

                        // Counter-rotating luminous color orb for organic Apple Music fluid flow
                        Color.clear
                            .overlay {
                                Image(platformImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .scaleEffect(1.55)
                                    .rotationEffect(.degrees(135 + rotB))
                                    .offset(x: -driftB * 0.65, y: driftA * 0.55)
                                    .saturation(1.85)
                                    .opacity(0.46)
                                    .blendMode(.screen)
                            }
                            .clipped()

                        // Deep chromatic base anchor
                        Color.clear
                            .overlay {
                                Image(platformImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .scaleEffect(1.42)
                                    .rotationEffect(.degrees(-70 + rotA * 0.6))
                                    .offset(x: driftB * 0.3, y: -driftA * 0.4)
                                    .saturation(1.5)
                                    .opacity(0.38)
                                    .blendMode(.multiply)
                            }
                            .clipped()
                    }
                    .drawingGroup()
                }

                // Contrast-preserving atmospheric scrim ensuring pure-white controls
                // & lyrics remain crisp even on predominantly white album sleeves.
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.38), location: 0.0),
                        .init(color: Color.black.opacity(0.24), location: 0.35),
                        .init(color: Color.black.opacity(0.32), location: 0.70),
                        .init(color: Color.black.opacity(0.56), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.30, green: 0.11, blue: 0.22),
                        Color(red: 0.12, green: 0.08, blue: 0.18),
                        Color(red: 0.05, green: 0.05, blue: 0.09),
                    ],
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
    /// System-native Liquid Glass surface that follows macOS/iOS transparency preferences.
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
        @Environment(\.coverPagePalette) private var coverPalette
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        var onDarkSurface: Bool = false
        @AuraState private var hovering = false

        var body: some View {
            configuration.label
                .font(.aura(14, .semibold))
                .foregroundStyle(labelColor)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background {
                    if let palette = coverPalette {
                        Capsule(style: .continuous)
                            .fill(prominent ? palette.playButtonBackground : palette.controlFill.opacity(hovering ? 1.0 : 0.90))
                    } else if prominent {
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
                        .strokeBorder(strokeColor, lineWidth: 0.6)
                )
                .shadow(color: shadowColor, radius: 14, y: 6)
                .scaleEffect(configuration.isPressed ? 0.96 : (hovering ? 1.03 : 1.0))
                .opacity(configuration.isPressed ? 0.9 : 1)
                .onHover { hovering = $0 }
                .animation(.spring(response: 0.25, dampingFraction: 0.72), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }

        private var labelColor: Color {
            if let palette = coverPalette {
                return prominent ? palette.playButtonForeground : palette.primaryText
            }
            return prominent || onDarkSurface ? Color.white : Color.auraText
        }

        private var strokeColor: Color {
            if let palette = coverPalette {
                return prominent ? Color.clear : palette.separator
            }
            return prominent || onDarkSurface ? Color.white.opacity(0.24) : Color.auraStroke
        }

        private var shadowColor: Color {
            guard prominent else { return .clear }
            if coverPalette != nil { return Color.black.opacity(0.18) }
            return Color.auraAccent.opacity(0.35)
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
        @Environment(\.coverPagePalette) private var coverPalette
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let active: Bool
        @AuraState private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(
                    coverPalette.map { active ? $0.primaryText : $0.primaryText.opacity(hovering ? 1 : 0.86) }
                        ?? (active ? Color.auraAccentSoft : Color.auraText.opacity(hovering ? 1 : 0.82))
                )
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(
                            coverPalette.map { $0.controlFill.opacity(configuration.isPressed ? 1.0 : (hovering ? 0.95 : 0.75)) }
                                ?? Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.08 : 0))
                        )
                )
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(.easeOut(duration: 0.14), value: hovering)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}
