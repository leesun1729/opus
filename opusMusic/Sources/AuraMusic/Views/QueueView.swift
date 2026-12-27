import SwiftUI

struct QueuePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    var isModalSheet: Bool = false

    private func close() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            model.isQueuePresented = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle()
                .fill(Color.auraSeparator)
                .frame(height: 1)
            ScrollView(showsIndicators: false) {
                // Lazy so queues with thousands of songs only build visible rows.
                LazyVStack(alignment: .leading, spacing: 6) {
                    if let current = model.currentTrack {
                        sectionLabel(settings.t("正在播放", "Now Playing"))
                        currentRow(current)
                    }
                    HStack {
                        sectionLabel(settings.t("接下来播放", "Up Next"))
                        Spacer()
                        if !model.queue.upNext.isEmpty {
                            Text(settings.t("\(model.queue.upNext.count) 首", "\(model.queue.upNext.count)"))
                                .font(.aura(11).monospacedDigit())
                                .foregroundStyle(Color.auraTertiary)
                        }
                    }
                    .padding(.top, 12)
                    if model.queue.upNext.isEmpty {
                        VStack(spacing: 7) {
                            Image(systemName: "text.append")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(Color.auraTertiary)
                            Text(settings.t("队列里还没有更多歌曲", "No Upcoming Songs"))
                                .font(.aura(12.5, .medium))
                                .foregroundStyle(Color.auraSecondary)
                            Text(settings.t("在歌曲上右键选择「下一首播放」或「添加到播放队列」", "Right-click any song and choose Play Next or Add to Queue."))
                                .font(.aura(11.5))
                                .foregroundStyle(Color.auraTertiary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 12)
                    } else {
                        ForEach(model.queue.upNext.indices, id: \.self) { position in
                            QueueRow(
                                track: model.queue.upNext[position],
                                position: position,
                                trackIndex: model.queue.upNextIndices[position]
                            )
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            footer
        }
        .frame(width: isModalSheet ? nil : 348)
        .frame(maxWidth: isModalSheet ? .infinity : 348, maxHeight: .infinity, alignment: .top)
        .background {
            if isModalSheet {
                LinearGradient(colors: [.auraBgTop, .auraBgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
        }
        .modifier(QueueGlassChrome(enabled: !isModalSheet))
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.t("待播清单", "Playing Next"))
                    .font(.aura(17, .bold))
                    .foregroundStyle(Color.auraText)
                Text(settings.t("共 \(model.queue.total) 首", "\(model.queue.total) songs"))
                    .font(.aura(11.5))
                    .foregroundStyle(Color.auraSecondary)
            }
            Spacer()
            IconButton(symbol: "xmark", size: 30, help: "关闭队列") {
                close()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.aura(11.5, .semibold))
            .foregroundStyle(Color.auraSecondary)
            .padding(.horizontal, 8)
    }

    private func currentRow(_ track: Track) -> some View {
        HStack(spacing: 10) {
            ArtworkView(track: track, size: 42, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.aura(13, .semibold))
                    .foregroundStyle(Color.auraAccentSoft)
                    .lineLimit(1)
                Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                    .font(.aura(11.5))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            EqualizerBars(isAnimating: model.engine.isPlaying)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var footer: some View {
        HStack {
            Button(settings.t("清空队列", "Clear")) {
                model.clearQueue()
            }
            .buttonStyle(AccentPillButtonStyle(prominent: false))
            .disabled(model.queue.total == 0)
            .opacity(model.queue.total == 0 ? 0.45 : 1)
            Spacer()
            Button(settings.t("完成", "Done")) {
                close()
            }
            .buttonStyle(AccentPillButtonStyle(prominent: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            Rectangle()
                .fill(Color.primary.opacity(0.035))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.auraSeparator).frame(height: 1)
                }
        )
    }
}

private struct QueueRow: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let track: Track
    let position: Int
    let trackIndex: Int

    @AuraState private var hovering = false
    @AuraState private var targeted = false

    private var isFavorite: Bool { model.isFavorite(track) }

    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(track: track, size: 40, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.aura(13, .medium))
                    .foregroundStyle(Color.auraText)
                    .lineLimit(1)
                Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                    .font(.aura(11.5))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isFavorite || hovering {
                FavoriteStarButton(
                    isFavorite: isFavorite,
                    style: .row,
                    size: 24,
                    helpText: isFavorite ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite")
                ) {
                    model.toggleFavorite(track)
                }
            }
            if hovering {
                Button {
                    model.removeQueueTrack(at: trackIndex)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.auraSecondary)
                }
                .buttonStyle(.plain)
                .help(settings.t("从队列移除", "Remove from Queue"))
            } else {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.auraTertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(targeted ? Color.auraAccent.opacity(0.18) : Color.primary.opacity(hovering ? 0.06 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(targeted ? Color.auraAccent.opacity(0.8) : Color.clear, lineWidth: 1.2)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.jumpToQueueTrack(trackIndex)
        }
        .onHover { hovering = $0 }
        .draggable("\(position)")
        .dropDestination(for: String.self) { items, _ in
            guard let first = items.first, let from = Int(first), from != position else { return false }
            withAnimation(.easeInOut(duration: 0.2)) {
                model.moveUpcoming(from: from, to: position)
            }
            return true
        } isTargeted: { isTargeted in
            targeted = isTargeted
        }
        .contextMenu {
            Button {
                model.jumpToQueueTrack(trackIndex)
            } label: {
                Label(settings.t("立即播放", "Play Now"), systemImage: "play.fill")
            }
            Button {
                model.playNext(track)
            } label: {
                Label(settings.t("下一首播放", "Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                model.toggleFavorite(track)
            } label: {
                Label(
                    isFavorite ? settings.t("取消喜爱", "Unfavorite") : settings.t("喜爱歌曲", "Favorite"),
                    systemImage: isFavorite ? "star.slash" : "star"
                )
            }
            Divider()
            Button(role: .destructive) {
                model.removeQueueTrack(at: trackIndex)
            } label: {
                Label(settings.t("从队列移除", "Remove from Queue"), systemImage: "minus.circle")
            }
        }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

private struct QueueGlassChrome: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.auraStroke, lineWidth: 0.7)
                        .allowsHitTesting(false)
                )
                .shadow(color: .black.opacity(0.32), radius: 26, x: 0, y: 14)
        } else {
            content
        }
    }
}