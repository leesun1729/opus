import SwiftUI

/// Apple Music–style dynamic lyrics panel powered by AMLL (`DomLyricPlayer`) in a
/// transparent `WKWebView`.
///
/// - Real word-level timings (`LyricLine.words` from TTML / YRC / QRC) drive per-word karaoke
///   sweep, long-syllable emphasis and line spring scrolling inside AMLL.
/// - Lines without word timings fall back to AMLL's non-dynamic LRC rendering.
/// - Tapping a lyric line seeks playback through `AppModel.seek(to:)`.
/// - SwiftUI body never subscribes to `engine.currentTime`; all clock interpolation
///   runs inside the web view.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track
    var fontSize: CGFloat = 38
    var forceDarkStyle: Bool = true

#if DEBUG
    /// Debug-only hook so automated tests can read stats / snapshots from the
    /// live Now Playing lyrics panel without altering release behaviour.
    @MainActor static var debugBridge: AMLLLyricsBridge?
#endif

    private var result: LyricsResult? { model.lyrics }
    private var lines: [LyricLine] { result?.lines ?? [] }
    private var motionEnabled: Bool { settings.lyricsMotionEnabled && !reduceMotion }

    var body: some View {
        Group {
            if model.isLoadingLyrics && lines.isEmpty {
                loadingState
            } else if lines.isEmpty {
                emptyState
            } else {
                AMLLLyricsView(
                    lines: lines,
                    loadID: track.key,
                    lyricsRevision: model.lyricsToken.uuidString,
                    fontSize: fontSize,
                    alignPosition: 0.42,
                    motionEnabled: motionEnabled,
                    translationEnabled: settings.lyricsTranslationEnabled,
                    forceDarkStyle: forceDarkStyle,
                    engine: model.engine,
                    onSeek: { seconds in model.seek(to: seconds) },
                    bridge: {
#if DEBUG
                        return Self.debugBridge
#else
                        return nil
#endif
                    }()
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(forceDarkStyle ? Color.white.opacity(0.75) : Color.auraSecondary)
            Text("正在匹配歌词…")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(forceDarkStyle ? Color.white.opacity(0.72) : Color.auraSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(alignment: .center, spacing: 10) {
            Spacer(minLength: 0)
            VStack(alignment: .center, spacing: 10) {
                Text("暂无同步歌词")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(forceDarkStyle ? Color.white.opacity(0.92) : Color.auraText)
                if let notice = result?.notice, !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(forceDarkStyle ? Color.white.opacity(0.68) : Color.auraSecondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("这首歌没有匹配到同步歌词，可继续欣赏音乐，或点击底部歌词按钮切换黑胶唱片视图。")
                    .font(.aura(12.5))
                    .foregroundStyle(forceDarkStyle ? Color.white.opacity(0.54) : Color.auraTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
