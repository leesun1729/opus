import AppKit
import SwiftUI

struct PreviewBadge: View {
    var body: some View {
        Text("试听")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.45))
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
            base.glassEffect(.regular.tint(hovering ? Color.white.opacity(0.08) : nil).interactive(), in: .circle)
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
                    .fill(Color.white.opacity(0.05))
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
