import SwiftUI

struct PlayerBarView: View {
    @Environment(AppModel.self) private var model
    let artworkNamespace: Namespace.ID

    var body: some View {
        if let track = model.currentTrack {
            barContent(track)
        }
    }

    private func barContent(_ track: Track) -> some View {
        let duration = displayDuration(track)
        return HStack(spacing: 16) {
            leftGroup(track)
                .frame(width: 288, alignment: .leading)

            centerGroup(track, duration: duration)
                .frame(maxWidth: .infinity)

            rightGroup
                .frame(width: 240, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .frame(height: 74)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.35), radius: 22, x: 0, y: 10)
    }

    private func displayDuration(_ track: Track) -> Double {
        if model.engine.itemKey == track.key && model.engine.duration > 0 {
            return model.engine.duration
        }
        if let resolved = model.resolved, resolved.track.key == track.key {
            return Double(resolved.durationMs) / 1000.0
        }
        return track.durationSeconds
    }

    private func leftGroup(_ track: Track) -> some View {
        Button {
            withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                model.isNowPlayingPresented = true
            }
        } label: {
            HStack(spacing: 12) {
                ArtworkView(track: track, size: 48, cornerRadius: 10, shadow: true)
                    .matchedGeometryEffect(id: "nowPlayingArtwork", in: artworkNamespace)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(track.title)
                            .font(.aura(13, .semibold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        if track.preview || model.resolved?.preview == true {
                            PreviewBadge()
                        }
                    }
                    Text(track.artist.isEmpty ? track.sourceLabel : track.artist)
                        .font(.aura(12))
                        .foregroundStyle(Color.auraSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开正在播放")
    }

    private func centerGroup(_ track: Track, duration: Double) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 14) {
                IconButton(symbol: "shuffle", size: 28, active: model.queue.shuffle, help: model.queue.shuffle ? "关闭随机播放" : "开启随机播放") {
                    model.toggleShuffle()
                }
                IconButton(symbol: "backward.fill", size: 30, help: "上一首") {
                    model.previous()
                }
                Button {
                    model.togglePlayPause()
                } label: {
                    ZStack {
                        if model.pendingTrackKey == track.key {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Color.auraText)
                        } else {
                            Image(systemName: model.isPlaying(track) ? "pause.fill" : "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.auraText)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.tint(Color.white.opacity(0.06)).interactive(), in: .circle)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .scaleEffect(model.pendingTrackKey == track.key ? 0.96 : 1)
                .animation(.easeOut(duration: 0.15), value: model.pendingTrackKey)
                .help(model.engine.isPlaying ? "暂停" : "播放")
                IconButton(symbol: "forward.fill", size: 30, help: "下一首") {
                    model.next()
                }
                IconButton(symbol: model.queue.repeatMode == "one" ? "repeat.1" : "repeat", size: 28, active: model.queue.repeatMode != "off", help: "切换循环模式") {
                    model.cycleRepeat()
                }
            }
            HStack(spacing: 8) {
                Text(Fmt.seconds(model.engine.itemKey == track.key ? model.engine.currentTime : 0))
                    .font(.aura(10.5, .medium).monospacedDigit())
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .frame(width: 44, alignment: .trailing)
                Scrubber(value: model.engine.itemKey == track.key ? model.engine.currentTime : 0, duration: duration) { seconds in
                    model.seek(to: seconds)
                }
                Text(Fmt.seconds(duration))
                    .font(.aura(10.5, .medium).monospacedDigit())
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .frame(width: 44, alignment: .leading)
            }
        }
    }

    private var rightGroup: some View {
        HStack(spacing: 8) {
            IconButton(symbol: "list.bullet", size: 30, active: model.isQueuePresented, help: "播放队列") {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    model.isQueuePresented.toggle()
                }
            }
            Button {
                model.engine.isMuted.toggle()
            } label: {
                Image(systemName: model.engine.isMuted || model.engine.volume <= 0.001 ? "speaker.slash.fill" : (model.engine.volume < 0.34 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.auraSecondary)
                    .frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .help(model.engine.isMuted ? "取消静音" : "静音")

            Slider(value: Binding(get: { model.engine.isMuted ? 0 : model.engine.volume }, set: { newValue in
                model.engine.isMuted = false
                model.engine.volume = newValue
            }), in: 0...1)
            .controlSize(.mini)
            .tint(Color.auraAccentSoft)
            .frame(maxWidth: 96)
            .help("音量")
        }
    }
}