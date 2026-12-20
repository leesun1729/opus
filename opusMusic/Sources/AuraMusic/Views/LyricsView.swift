import SwiftUI

/// Apple Music–style animated lyrics:
/// - the active line is centered and scrolls automatically as playback advances
/// - the active line fills left-to-right like karaoke, even between engine ticks
/// - past lines dim slightly, upcoming lines stay readable
/// - tapping any line seeks playback to that timestamp
struct LyricsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track

    @AuraState private var currentIndex: Int = -1
    @AuraState private var anchorTime: Double = 0
    @AuraState private var anchorDate: Date = .now

    private var result: LyricsResult? { model.lyrics }
    private var lines: [LyricLine] { result?.lines ?? [] }
    private var motionEnabled: Bool { settings.lyricsMotionEnabled && !reduceMotion }
    private var translationEnabled: Bool { settings.lyricsTranslationEnabled }

    var body: some View {
        Group {
            if model.isLoadingLyrics && lines.isEmpty {
                loadingState
            } else if lines.isEmpty {
                emptyState
            } else {
                lyricsContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .onAppear {
            anchorTime = model.engine.currentTime
            anchorDate = .now
            currentIndex = index(for: model.engine.currentTime)
        }
        .onChange(of: model.engine.currentTime) { _, newTime in
            anchorTime = newTime
            anchorDate = .now
            let idx = index(for: newTime)
            if idx != currentIndex {
                withAnimation(motionEnabled ? .spring(response: 0.55, dampingFraction: 0.88) : nil) {
                    currentIndex = idx
                }
            }
        }
        .onChange(of: model.engine.itemKey) { _, _ in
            anchorTime = model.engine.currentTime
            anchorDate = .now
            currentIndex = index(for: model.engine.currentTime)
        }
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(Color.white)
            Text("正在匹配歌词…")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.62))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(alignment: .center, spacing: 10) {
            Spacer(minLength: 0)
            VStack(alignment: .center, spacing: 10) {
                Text("暂无同步歌词")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.86))
                if let notice = result?.notice, !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.52))
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("这首歌没有匹配到 LRC 歌词，可继续欣赏音乐，或点击底部歌词按钮在歌词与歌曲信息之间切换。")
                    .font(.aura(12))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var lyricsContent: some View {
        ScrollViewReader { proxy in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !model.engine.isPlaying || !motionEnabled)) { context in
                let time = effectiveTime(context.date)
                let idx = index(for: time)
                let progress = motionEnabled ? self.progress(for: idx, at: time) : (idx >= 0 ? 1 : 0)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .center, spacing: 20) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            LyricLineView(
                                line: line,
                                isCurrent: index == idx,
                                isPast: idx >= 0 && index < idx,
                                progress: index == idx ? progress : 0,
                                motionEnabled: motionEnabled,
                                showsTranslation: translationEnabled
                            )
                            .id(index)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.seek(to: line.timeSeconds)
                            }
                        }
                    }
                    .padding(.vertical, 150)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                // Fade only the top edge under the title bar. The bottom edge
                // stays fully unmasked so upcoming lines near the lower rim
                // are not dimmed or hidden by a gradient cover.
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.16),
                            .init(color: .black, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .onAppear {
                currentIndex = index(for: model.engine.currentTime)
                scroll(proxy, to: currentIndex, animated: false)
            }
            .onChange(of: currentIndex) { _, idx in
                scroll(proxy, to: idx, animated: motionEnabled)
            }
            .onChange(of: lines) { _, _ in
                anchorTime = model.engine.currentTime
                anchorDate = .now
                let idx = index(for: model.engine.currentTime)
                currentIndex = idx
                scroll(proxy, to: idx, animated: false)
            }
        }
    }

    // MARK: - Timing helpers

    /// Smooth clock between the engine's 0.2s ticks while playing.
    private func effectiveTime(_ date: Date) -> Double {
        let live = model.engine.itemKey == track.key && model.engine.isPlaying
        guard live else { return model.engine.currentTime }
        let advanced = anchorTime + max(0, date.timeIntervalSince(anchorDate))
        let cap = model.engine.duration > 0 ? model.engine.duration : .greatestFiniteMagnitude
        return min(advanced, cap)
    }

    /// Index of the active line (last line whose timestamp has passed).
    private func index(for time: Double) -> Int {
        guard !lines.isEmpty else { return -1 }
        let ms = Int(time * 1000.0) + 60
        var low = 0
        var high = lines.count - 1
        var answer = -1
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].timeMs <= ms {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    /// 0...1 fill progress of the current line, estimated from text length so
    /// the karaoke sweep finishes with the phrase instead of the whole gap.
    private func progress(for index: Int, at time: Double) -> Double {
        guard index >= 0, index < lines.count else { return 0 }
        let line = lines[index]
        let start = line.timeSeconds
        let nextStart = line.endMs.map { Double($0) / 1000.0 } ?? (start + 4.0)
        let gap = max(0.4, nextStart - start)
        let chars = Double(max(1, line.text.count))
        let sung = min(gap, max(1.6, chars * 0.36 + 0.7))
        let end = start + sung
        guard end > start else { return time >= start ? 1 : 0 }
        return min(1, max(0, (time - start) / (end - start)))
    }

    private func scroll(_ proxy: ScrollViewProxy, to index: Int, animated: Bool) {
        guard !lines.isEmpty else { return }
        let target = max(0, min(index, lines.count - 1))
        if animated {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                proxy.scrollTo(target, anchor: .center)
            }
        } else {
            DispatchQueue.main.async {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }
}

private struct LyricLineView: View {
    let line: LyricLine
    let isCurrent: Bool
    let isPast: Bool
    let progress: Double
    let motionEnabled: Bool
    let showsTranslation: Bool

    @AuraState private var hovering = false

    /// Opacity for the unfilled portion of the line. Only applied to the text
    /// color (never as a second outer opacity) so the karaoke fill stays pure white.
    private var baseOpacity: Double {
        let base: Double
        if isCurrent {
            base = 0.42
        } else if isPast {
            base = 0.36
        } else {
            base = 0.74
        }
        if hovering && !isCurrent {
            return min(0.90, base + 0.18)
        }
        return base
    }

    private var translationOpacity: Double {
        if isCurrent { return 0.84 }
        let base = isPast ? 0.32 : 0.62
        return hovering ? min(0.84, base + 0.20) : base
    }

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            mainText
            if showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(translationOpacity))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(motionEnabled ? .easeInOut(duration: 0.3) : nil, value: isCurrent)
        .animation(motionEnabled ? .easeOut(duration: 0.12) : nil, value: hovering)
    }

    private var mainText: some View {
        ZStack(alignment: .leading) {
            Text(line.text)
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(Color.white.opacity(baseOpacity))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .blur(radius: isCurrent ? 0 : 0.35)

            if isCurrent {
                if !motionEnabled || progress >= 0.999 {
                    highlighted
                } else if progress > 0.001 {
                    highlighted.mask(fillMask)
                }
            }
        }
        .scaleEffect(isCurrent && motionEnabled ? 1.03 : 1.0, anchor: .center)
        .animation(motionEnabled ? .spring(response: 0.45, dampingFraction: 0.85) : nil, value: isCurrent)
    }

    private var highlighted: some View {
        Text(line.text)
            .font(.system(size: 27, weight: .bold))
            .foregroundStyle(Color.white)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: Color.white.opacity(0.32), radius: 10)
            .shadow(color: Color.black.opacity(0.30), radius: 8, y: 2)
    }

    /// Soft left-to-right wipe revealing the fully lit current line.
    private var fillMask: some View {
        GeometryReader { geo in
            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white, location: max(0, progress - 0.07)),
                    .init(color: .clear, location: min(1, max(progress, 0.0001))),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
