import SwiftUI

struct PreviewBadge: View {
    var body: some View {
        Text("试听")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(Color.auraWarningText)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(Color(red: 1.0, green: 0.62, blue: 0.2).opacity(0.18)))
            .overlay(Capsule(style: .continuous).strokeBorder(Color(red: 1.0, green: 0.7, blue: 0.3).opacity(0.35), lineWidth: 0.5))
    }
}

struct TransportButton: View {
    let symbol: String
    var size: CGFloat = 46
    var symbolSize: CGFloat? = nil
    var prominent: Bool = false
    var help: String = ""
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            label
        }
        .buttonStyle(.plain)
        .help(help)
        .scaleEffect(hovering ? 1.06 : 1.0)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var label: some View {
        let base = Image(systemName: symbol)
            .font(.system(size: symbolSize ?? size * 0.4, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Color.auraText)
            .symbolRenderingMode(.hierarchical)
            .frame(width: size, height: size)
        if prominent {
            base.background {
                Circle()
                    .fill(LinearGradient.auraAccentGradient)
                    .shadow(color: Color.auraAccent.opacity(0.45), radius: 16, y: 7)
            }
        } else {
            base.glassEffect(.regular.tint(hovering ? Color.auraHover : nil).interactive(), in: .circle)
        }
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 30
    var active: Bool = false
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(HoverCircleButtonStyle(size: size, active: active))
        .help(help)
    }
}

/// Unified Apple Music 26 Favorite Star button used across track rows,
/// home shelves, floating player bar, and Now Playing screen.
struct FavoriteStarButton: View {
    @Environment(\.coverPagePalette) private var coverPalette

    enum Style {
        case row
        case glassPill
        case darkCircle
        case bareDark
    }

    let isFavorite: Bool
    var style: Style = .row
    var size: CGFloat = 28
    var helpText: String = ""
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(backgroundShape)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(OptionalHoverModifier(enabled: style != .row, hovering: $hovering))
        .help(helpText)
    }

    private var iconSize: CGFloat {
        switch style {
        case .row: return 13
        case .glassPill: return 12.5
        case .darkCircle: return 14
        case .bareDark: return 18
        }
    }

    private var foregroundColor: Color {
        switch style {
        case .row:
            if let palette = coverPalette {
                return isFavorite ? palette.primaryText : palette.iconColor
            }
            return isFavorite ? Color.auraText : Color.auraSecondary.opacity(hovering ? 1.0 : 0.72)
        case .glassPill:
            return isFavorite ? Color.auraText : Color.auraText.opacity(hovering ? 0.96 : 0.68)
        case .darkCircle:
            return isFavorite ? Color.white : Color.white.opacity(hovering ? 1.0 : 0.84)
        case .bareDark:
            return isFavorite ? Color.white : Color.white.opacity(hovering ? 1.0 : 0.80)
        }
    }

    @ViewBuilder
    private var backgroundShape: some View {
        switch style {
        case .row:
            Circle()
                .fill(Color.primary.opacity(hovering ? 0.08 : 0))
        case .glassPill:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.08 : 0))
        case .darkCircle:
            Circle()
                .fill(Color.white.opacity(hovering ? 0.24 : 0.16))
        case .bareDark:
            Color.clear
        }
    }
}

private struct OptionalHoverModifier: ViewModifier {
    let enabled: Bool
    @Binding var hovering: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onHover { hovering = $0 }
        } else {
            content
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 84, height: 84)
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(LinearGradient.auraAccentGradient)
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.aura(18, .semibold))
                    .foregroundStyle(Color.auraText)
                Text(message)
                    .font(.aura(13))
                    .foregroundStyle(Color.auraSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(AccentPillButtonStyle(prominent: true))
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 50)
        .frame(maxWidth: .infinity)
    }
}

struct ToastOverlay: View {
    let toast: AppModel.ToastMessage

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: toast.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.auraAccentSoft)
            Text(toast.text)
                .font(.aura(13, .medium))
                .foregroundStyle(Color.auraText)
                .lineLimit(2)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.4), radius: 22, y: 10)
        .padding(.horizontal, 30)
    }
}
