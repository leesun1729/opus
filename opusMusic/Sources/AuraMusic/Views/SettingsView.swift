import SwiftUI

/// In-window preferences page. Controls edit `AppSettings` directly; every
/// property persists on set, so there is no Apply button and no modal step.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AuraState private var showsResetConfirmation = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 30) {
                header
                playbackSection
                lyricsSection
                storageSection
                aboutSection
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 46)
            .padding(.bottom, 140)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("恢复默认设置？", isPresented: $showsResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) { restoreDefaults() }
        } message: {
            Text("音量、窗口行为、歌词动画和翻译会恢复为初始值。歌单和本地缓存不受影响。")
        }
        .onAppear { model.refreshCacheStats() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 7) {
                Text("PREFERENCES")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(2.0)
                    .foregroundStyle(Color.auraAccentSoft)
                Text("设置")
                    .font(.system(size: 38, weight: .heavy))
                    .foregroundStyle(Color.auraText)
                Text("调整播放、歌词与本地存储。更改会立即生效并自动保存。")
                    .font(.aura(13.5))
                    .foregroundStyle(Color.auraSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Label("自动保存", systemImage: "checkmark.circle.fill")
                .font(.aura(11.5, .semibold))
                .foregroundStyle(Color.auraText.opacity(0.72))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .auraGlassCapsule(tint: Color.white.opacity(0.035))
                .padding(.top, 6)
                .accessibilityLabel("设置自动保存")
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Color.auraText)
    }

    // MARK: - Playback

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("播放与窗口")
            VStack(spacing: 0) {
                SettingsToggleRow(
                    symbol: "rectangle.on.rectangle",
                    tint: .auraAccent,
                    title: "关闭窗口后继续播放",
                    detail: "关闭最后一个窗口后，音乐仍在后台播放。点按程序坞中的 opus 图标可重新打开窗口。",
                    isOn: boolBinding(\.closeWindowKeepsPlaying)
                )
                SettingsRowDivider()
                SettingsVolumeRow(volume: volumeBinding)
            }
            .auraGlass(cornerRadius: 22, tint: Color.white.opacity(0.018))
            .auraHairline(cornerRadius: 22)
        }
    }

    // MARK: - Lyrics

    private var lyricsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("动态歌词")
            VStack(spacing: 0) {
                SettingsLyricsPreview()
                    .frame(height: 224)
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
                SettingsRowDivider()
                    .padding(.horizontal, 18)
                SettingsToggleRow(
                    symbol: "waveform",
                    tint: .auraPink,
                    title: "歌词动态效果",
                    detail: "当前一句从左到右扫光并轻微放大，其他句子保持静止。关闭后歌词仍会随进度逐行高亮。",
                    isOn: boolBinding(\.lyricsMotionEnabled)
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    symbol: "text.bubble.fill",
                    tint: .auraPurple,
                    title: "显示歌词翻译",
                    detail: "当歌词源提供译文时，在对应原句下方显示译文。",
                    isOn: boolBinding(\.lyricsTranslationEnabled)
                )
            }
            .auraGlass(cornerRadius: 22, tint: Color.white.opacity(0.018))
            .auraHairline(cornerRadius: 22)

            if reduceMotion {
                Label("已遵循系统「减弱动态效果」，扫光与缩放已停用；逐行高亮仍可使用。", systemImage: "accessibility")
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        let stats = model.cacheStats
        let audioBytes = stats?.audioBytes ?? 0
        let coverBytes = stats?.coverBytes ?? 0
        let total = audioBytes + coverBytes
        let files = (stats?.audioFiles ?? 0) + (stats?.coverFiles ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle("本地存储")
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("缓存占用")
                            .font(.aura(12, .medium))
                            .foregroundStyle(Color.auraSecondary)
                        Text(stats == nil ? "—" : Fmt.bytes(total))
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(Color.auraText)
                            .contentTransition(.numericText())
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 5) {
                        if model.isClearingCache {
                            HStack(spacing: 7) {
                                ProgressView().controlSize(.mini)
                                Text("正在清理…")
                            }
                            .font(.aura(12, .medium))
                            .foregroundStyle(Color.auraAccentSoft)
                        } else {
                            Text("\(files) 个缓存文件")
                                .font(.aura(12.5, .medium))
                                .foregroundStyle(Color.auraText.opacity(0.78))
                        }
                        Text("清理缓存不会移除歌单")
                            .font(.aura(11))
                            .foregroundStyle(Color.auraTertiary)
                    }
                }

                CacheUsageBar(audioBytes: audioBytes, coverBytes: coverBytes)

                HStack(spacing: 22) {
                    StorageLegend(color: .auraAccentSoft, title: "音频缓存", bytes: audioBytes, files: stats?.audioFiles ?? 0)
                    StorageLegend(color: .auraPurple, title: "封面缓存", bytes: coverBytes, files: stats?.coverFiles ?? 0)
                    Spacer(minLength: 0)
                }

                SettingsRowDivider()

                HStack(spacing: 10) {
                    Button {
                        model.clearCache("audio")
                    } label: {
                        Label("清理音频", systemImage: "waveform")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                    .disabled(audioBytes == 0 || model.isClearingCache)
                    .opacity(audioBytes == 0 ? 0.42 : 1)

                    Button {
                        model.clearCache("covers")
                    } label: {
                        Label("清理封面", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                    .disabled(coverBytes == 0 || model.isClearingCache)
                    .opacity(coverBytes == 0 ? 0.42 : 1)

                    Spacer(minLength: 8)

                    Button {
                        model.clearCache("all")
                    } label: {
                        Label("清理全部缓存", systemImage: "trash")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: true))
                    .disabled(total == 0 || model.isClearingCache)
                    .opacity(model.isClearingCache ? 0.55 : 1)
                }

                if let dir = stats?.cacheDir, !dir.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "folder")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(dir)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    .foregroundStyle(Color.auraTertiary)
                    .help(dir)
                }
            }
            .padding(20)
            .auraGlass(cornerRadius: 22, tint: Color.white.opacity(0.018))
            .auraHairline(cornerRadius: 22)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        HStack(spacing: 14) {
            OpusLogo(size: 48)
                .shadow(color: Color.auraAccent.opacity(0.35), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 3) {
                Text("opus")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.auraText)
                Text("版本 \(appVersion) · SwiftUI + Rust / AuraCore")
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
            }
            Spacer(minLength: 12)
            Button {
                showsResetConfirmation = true
            } label: {
                Label("恢复默认设置", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(AccentPillButtonStyle(prominent: false))
            .help("恢复音量、窗口行为和歌词选项的默认值")
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    // MARK: - Bindings & actions

    private func boolBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { settings[keyPath: keyPath] = $0 }
        )
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { model.engine.volume },
            set: { model.engine.volume = min(1, max(0, $0)) }
        )
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
    }

    private func restoreDefaults() {
        withAnimation(.easeInOut(duration: 0.2)) {
            settings.restoreDefaults()
            // `engine.onVolumeChanged` mirrors this write back into AppSettings.
            model.engine.volume = AppSettings.defaultPlaybackVolume
        }
        model.showToast("已恢复默认设置", icon: "arrow.counterclockwise")
    }
}

// MARK: - Settings rows

private struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.auraSeparator)
            .frame(height: 1)
    }
}

private struct SettingsIconTile: View {
    let symbol: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(0.17))
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.7)
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint.opacity(0.96))
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}

private struct SettingsToggleRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            SettingsIconTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.aura(14, .semibold))
                    .foregroundStyle(Color.auraText)
                Text(detail)
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.auraAccent)
                .controlSize(.regular)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

private struct SettingsVolumeRow: View {
    @Binding var volume: Double

    private var percentText: String {
        "\(Int((min(1, max(0, volume)) * 100).rounded()))%"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            SettingsIconTile(
                symbol: volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                tint: .auraBlue
            )
            VStack(alignment: .leading, spacing: 3) {
                Text("播放音量")
                    .font(.aura(14, .semibold))
                    .foregroundStyle(Color.auraText)
                Text("下次打开时沿用上次的音量。")
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 9) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.auraTertiary)
                Slider(value: $volume, in: 0...1)
                    .frame(width: 150)
                    .tint(.auraAccent)
                    .accessibilityLabel("播放音量")
                Text(percentText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.auraText.opacity(0.88))
                    .frame(width: 40, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

// MARK: - Storage bar

private struct CacheUsageBar: View {
    let audioBytes: Int64
    let coverBytes: Int64

    var body: some View {
        GeometryReader { geo in
            let total = audioBytes + coverBytes
            let gap: CGFloat = audioBytes > 0 && coverBytes > 0 ? 3 : 0
            let available = max(0, geo.size.width - gap)
            let audioWidth = total > 0 ? available * CGFloat(audioBytes) / CGFloat(total) : 0
            let coverWidth = total > 0 ? available * CGFloat(coverBytes) / CGFloat(total) : 0
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.07))
                HStack(spacing: gap) {
                    if audioWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(LinearGradient(colors: [.auraAccent, .auraAccentSoft], startPoint: .leading, endPoint: .trailing))
                            .frame(width: audioWidth)
                    }
                    if coverWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(LinearGradient(colors: [.auraPurple, .auraPink], startPoint: .leading, endPoint: .trailing))
                            .frame(width: coverWidth)
                    }
                }
                .frame(height: 8)
            }
            .frame(height: 8)
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("缓存占用：音频 \(Fmt.bytes(audioBytes))，封面 \(Fmt.bytes(coverBytes))")
    }
}

private struct StorageLegend: View {
    let color: Color
    let title: String
    let bytes: Int64
    let files: Int

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.aura(12.5, .medium))
                .foregroundStyle(Color.auraText.opacity(0.82))
            Text(Fmt.bytes(bytes))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.auraText.opacity(0.88))
            Text("· \(files) 项")
                .font(.aura(11.5).monospacedDigit())
                .foregroundStyle(Color.auraTertiary)
        }
    }
}

// MARK: - Animated lyrics preview

/// A self-contained illustrative loop that mirrors the player's line sweep.
/// Its timings are authored for the preview; the real player only uses
/// provider timestamps. Both follow the same motion, translation, and
/// Reduce Motion switches.
private struct SettingsLyricsPreview: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let loop: Double = 13.2
    private static let lines: [LyricLine] = [
        previewLine(at: 0, [
            ("灯光", 0, 450), ("落在", 450, 500), ("旧唱片", 950, 700), ("上", 1650, 600),
        ], translation: "City lights on a worn-out record"),
        previewLine(at: 3_100, [
            ("我们", 0, 380), ("把", 380, 270), ("夜晚", 650, 450),
            ("调成", 1_100, 450), ("单曲", 1_550, 400), ("循环", 1_950, 450),
        ], translation: "We set the night on repeat"),
        previewLine(at: 6_200, [
            ("让", 0, 330), ("这一刻", 330, 650), ("再", 980, 270),
            ("慢", 1_250, 3_000), ("一些", 4_250, 570),
        ], translation: "Let this moment linger"),
    ]

    private static func previewLine(
        at offsetMs: Int,
        _ chunks: [(String, Int, Int)],
        translation: String
    ) -> LyricLine {
        let words = chunks.map { chunk in
            LyricWord(startMs: offsetMs + chunk.1, endMs: offsetMs + chunk.1 + chunk.2, text: chunk.0)
        }
        let endMs = words.map { $0.endMs }.max() ?? (offsetMs + 2_250)
        return LyricLine(
            timeMs: offsetMs,
            endMs: endMs,
            text: chunks.map { $0.0 }.joined(),
            translation: translation,
            words: words
        )
    }

    private var animates: Bool { settings.lyricsMotionEnabled && !reduceMotion }

    var body: some View {
        HStack(alignment: .center, spacing: 26) {
            OpusLogo(size: 102, cornerRadius: 23)
                .shadow(color: Color.auraAccent.opacity(0.45), radius: 26, y: 12)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 17) {
                HStack(spacing: 10) {
                    Text(animates ? "动态歌词预览" : "静态歌词预览")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(1.35)
                        .foregroundStyle(Color.white.opacity(0.56))
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Image(systemName: animates ? "waveform" : "pause.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(animates ? "扫光 · 逐行高亮" : "静止显示")
                            .font(.aura(10.5, .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.78))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule(style: .continuous).fill(Color.white.opacity(0.08)))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
                }
                lyricsClock
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(previewBackdrop)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.8)
                .allowsHitTesting(false)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("歌词效果预览：\(Self.lines.map(\.text).joined(separator: "；"))。\(animates ? "整行扫光与当前行放大已开启" : "静态显示")。")
    }

    private var previewBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.25, green: 0.075, blue: 0.13),
                    Color(red: 0.12, green: 0.075, blue: 0.20),
                    Color(red: 0.045, green: 0.04, blue: 0.075),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.auraAccent.opacity(0.38), .clear],
                center: UnitPoint(x: 0.12, y: 0.48),
                startRadius: 4,
                endRadius: 250
            )
            RadialGradient(
                colors: [Color.auraPurple.opacity(0.22), .clear],
                center: UnitPoint(x: 0.94, y: 0.92),
                startRadius: 4,
                endRadius: 260
            )
        }
    }

    @ViewBuilder
    private var lyricsClock: some View {
        if animates {
            // Only this subtree refreshes; artwork, heading, and backdrop stay
            // put, and the renderer itself has no timers or subscriptions.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let elapsed = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: Self.loop)
                lineStack(elapsed: elapsed)
            }
        } else {
            lineStack(elapsed: 1.35)
        }
    }

    private func lineStack(elapsed: Double) -> some View {
        let active: Int = elapsed >= 6.2 ? 2 : (elapsed >= 3.1 ? 1 : 0)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Self.lines.indices, id: \.self) { index in
                let line = Self.lines[index]
                let isActive = index == active
                SettingsPreviewLine(
                    line: line,
                    isCurrent: isActive,
                    isPast: index < active,
                    progress: isActive ? progress(for: line, at: elapsed) : 0,
                    animates: animates,
                    showsTranslation: settings.lyricsTranslationEnabled
                )
            }
        }
        .animation(animates ? .spring(response: 0.55, dampingFraction: 0.88) : nil, value: active)
    }

    /// Same estimated whole-line sweep the player uses for classic LRC.
    private func progress(for line: LyricLine, at elapsed: Double) -> Double {
        let start = line.timeSeconds
        let nextStart = line.endMs.map { Double($0) / 1000.0 } ?? (start + 4.0)
        let gap = max(0.4, nextStart - start)
        let chars = Double(max(1, line.text.count))
        let sung = min(gap, max(1.6, chars * 0.36 + 0.7))
        let end = start + sung
        guard end > start else { return elapsed >= start ? 1 : 0 }
        return min(1, max(0, (elapsed - start) / (end - start)))
    }
}

private struct SettingsPreviewLine: View {
    let line: LyricLine
    let isCurrent: Bool
    let isPast: Bool
    let progress: Double
    let animates: Bool
    let showsTranslation: Bool

    private var baseOpacity: Double {
        if isCurrent { return 0.42 }
        return isPast ? 0.36 : 0.74
    }

    private var translationOpacity: Double {
        if isCurrent { return 0.84 }
        return isPast ? 0.32 : 0.62
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            mainText
            if showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(translationOpacity))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mainText: some View {
        ZStack(alignment: .leading) {
            Text(line.text)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Color.white.opacity(baseOpacity))
                .lineLimit(1)
                .blur(radius: isCurrent ? 0 : 0.35)

            if isCurrent {
                if !animates || progress >= 0.999 {
                    highlighted
                } else if progress > 0.001 {
                    highlighted.mask(fillMask)
                }
            }
        }
        .scaleEffect(isCurrent && animates ? 1.03 : 1.0, anchor: .leading)
        .animation(animates ? .spring(response: 0.45, dampingFraction: 0.85) : nil, value: isCurrent)
    }

    private var highlighted: some View {
        Text(line.text)
            .font(.system(size: 19, weight: .bold))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .shadow(color: Color.white.opacity(0.32), radius: 7)
            .shadow(color: Color.black.opacity(0.30), radius: 5, y: 2)
    }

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
