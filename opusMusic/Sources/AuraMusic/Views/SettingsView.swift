import SwiftUI

/// In-window preferences page. Controls edit `AppSettings` directly; every
/// property persists on set, so there is no Apply button and no modal step.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @AuraState private var showsResetConfirmation = false

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 30) {
                header
                appearanceSection
                playbackSection
                lyricsSection
                storageSection
                aboutSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isCompact ? 18 : 34)
            .padding(.top, isCompact ? 18 : 34)
            .padding(.bottom, isCompact ? 172 : 140)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("恢复默认设置？", isPresented: $showsResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) { restoreDefaults() }
        } message: {
            Text("外观、音量、窗口行为、歌词动画和翻译会恢复为初始值。歌单和本地缓存不受影响。")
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
                Text("调整外观、播放、歌词与本地存储。更改会立即生效并自动保存。")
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
                .auraGlassCapsule(tint: Color.auraSurface)
                .padding(.top, 6)
                .accessibilityLabel("设置自动保存")
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Color.auraText)
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("外观")
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ForEach(AppearanceMode.allCases) { mode in
                        AppearanceModeCard(mode: mode, selected: settings.appearanceMode == mode) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                settings.appearanceMode = mode
                            }
                        }
                    }
                }
                Text("默认跟随 macOS 系统外观自动切换；选择浅色或深色后会立即应用到整个窗口、弹窗与歌词配色。")
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .auraGlass(cornerRadius: 22, tint: Color.auraCardGlassTint)
            .auraHairline(cornerRadius: 22)
        }
    }

    // MARK: - Playback

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("播放与窗口")
            VStack(spacing: 0) {
#if os(macOS)
                SettingsToggleRow(
                    symbol: "rectangle.on.rectangle",
                    tint: .auraAccent,
                    title: "关闭窗口后继续播放",
                    detail: "关闭最后一个窗口后，音乐仍在后台播放。点按程序坞中的 Opus 图标可重新打开窗口。",
                    isOn: boolBinding(\.closeWindowKeepsPlaying)
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    symbol: "viewfinder",
                    tint: .auraPurple,
                    title: "全屏沉浸模式",
                    detail: "按 F 进入全屏播放页且鼠标无操作 3 秒后，自动隐藏按钮与光标；移动鼠标或退出全屏即刻恢复。",
                    isOn: boolBinding(\.immersiveFullScreenEnabled)
                )
                SettingsRowDivider()
#endif
                SettingsToggleRow(
                    symbol: "water.waves",
                    tint: .auraBlue,
                    title: "黑胶节拍水波纹",
                    detail: "隐藏歌词进入黑胶页面时，随音频低频鼓点从中心向外扩散水波纹；关闭后仅保留柔和背景。",
                    isOn: boolBinding(\.beatRipplesEnabled)
                )
#if os(macOS)
                SettingsRowDivider()
                SettingsVolumeRow(volume: volumeBinding)
#endif
            }
            .auraGlass(cornerRadius: 22, tint: Color.auraCardGlassTint)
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
                    detail: "逐词/逐字跟随真实词时间扫光，长音带放大与辉光，非焦点行带柔和模糊。关闭后仅按进度静态高亮。",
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
            .auraGlass(cornerRadius: 22, tint: Color.auraCardGlassTint)
            .auraHairline(cornerRadius: 22)

            if reduceMotion {
                Label("已遵循系统「减弱动态效果」，弹簧动画与缩放已停用；逐行高亮仍可使用。", systemImage: "accessibility")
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

                if isCompact {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                model.clearCache("audio")
                            } label: {
                                Label("清理音频", systemImage: "waveform")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(AccentPillButtonStyle(prominent: false))
                            .disabled(audioBytes == 0 || model.isClearingCache)
                            .opacity(audioBytes == 0 ? 0.42 : 1)

                            Button {
                                model.clearCache("covers")
                            } label: {
                                Label("清理封面", systemImage: "photo.on.rectangle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(AccentPillButtonStyle(prominent: false))
                            .disabled(coverBytes == 0 || model.isClearingCache)
                            .opacity(coverBytes == 0 ? 0.42 : 1)
                        }

                        Button {
                            model.clearCache("all")
                        } label: {
                            Label("清理全部缓存", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: true))
                        .disabled(total == 0 || model.isClearingCache)
                        .opacity(model.isClearingCache ? 0.55 : 1)
                    }
                } else {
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
            .auraGlass(cornerRadius: 22, tint: Color.auraCardGlassTint)
            .auraHairline(cornerRadius: 22)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        HStack(spacing: 14) {
            OpusLogo(size: 48)
                .shadow(color: Color.auraAccent.opacity(0.35), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 3) {
                Text("Opus")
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
            .help("恢复外观、音量、窗口行为和歌词选项的默认值")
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

private struct AppearanceModeCard: View {
    let mode: AppearanceMode
    let selected: Bool
    let action: () -> Void

    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? Color.auraAccentSoft : Color.auraSecondary)
                Text(mode.title)
                    .font(.aura(13, .semibold))
                    .foregroundStyle(selected ? Color.auraAccentSoft : Color.auraText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? Color.auraAccent.opacity(0.14) : (hovering ? Color.primary.opacity(0.05) : Color.primary.opacity(0.025)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color.auraAccent.opacity(0.55) : Color.auraStroke, lineWidth: selected ? 1.2 : 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    .fill(Color.primary.opacity(0.08))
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

/// Self-contained looping preview rendered by the exact same AMLL engine and
/// `WKWebView` bridge used in the Now Playing lyrics panel. The sample includes
/// a 3-second held syllable to demonstrate AMLL's long-note emphasis and glow.
private struct SettingsLyricsPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

    private var isDark: Bool { colorScheme == .dark }
    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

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
        previewLine(at: 11_000, [
            ("把", 0, 360), ("此刻", 360, 520), ("留给", 880, 620), ("明天", 1_500, 600),
        ], translation: "Keep this moment for tomorrow"),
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
        HStack(alignment: .center, spacing: isCompact ? 0 : 22) {
            if !isCompact {
                OpusLogo(size: 102, cornerRadius: 23)
                    .shadow(color: Color.auraAccent.opacity(0.45), radius: 26, y: 12)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(animates ? "AMLL 动态歌词预览" : "静态歌词预览")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(1.35)
                        .foregroundStyle(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.58))
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Image(systemName: animates ? "sparkles" : "pause.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(animates ? "逐词扫光 · 长音辉光" : "静态高亮")
                            .font(.aura(10.5, .semibold))
                    }
                    .foregroundStyle(isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.72))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.07)))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.6))
                }
                AMLLLyricsView(
                    lines: Self.lines,
                    loadID: "settings-preview",
                    lyricsRevision: "static-preview-v1",
                    fontSize: 19,
                    alignPosition: 0.48,
                    motionEnabled: animates,
                    translationEnabled: settings.lyricsTranslationEnabled,
                    isActive: !model.isNowPlayingPresented,
                    previewLoopMs: animates ? Int(Self.loop * 1_000) : 0,
                    staticTimeMs: animates ? nil : 6_900
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(previewBackdrop)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.auraStroke, lineWidth: 0.8)
                .allowsHitTesting(false)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("歌词效果预览：\(Self.lines.map(\.text).joined(separator: "；"))。\(animates ? "AMLL 逐词动效已开启" : "静态显示")。")
    }

    private var previewBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: isDark ? [
                    Color(red: 0.25, green: 0.075, blue: 0.13),
                    Color(red: 0.12, green: 0.075, blue: 0.20),
                    Color(red: 0.045, green: 0.04, blue: 0.075),
                ] : [
                    Color(red: 0.97, green: 0.88, blue: 0.91),
                    Color(red: 0.93, green: 0.90, blue: 0.98),
                    Color(red: 0.90, green: 0.91, blue: 0.97),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.auraAccent.opacity(isDark ? 0.38 : 0.20), .clear],
                center: UnitPoint(x: 0.12, y: 0.48),
                startRadius: 4,
                endRadius: 250
            )
            RadialGradient(
                colors: [Color.auraPurple.opacity(isDark ? 0.22 : 0.14), .clear],
                center: UnitPoint(x: 0.94, y: 0.92),
                startRadius: 4,
                endRadius: 260
            )
        }
    }
}
