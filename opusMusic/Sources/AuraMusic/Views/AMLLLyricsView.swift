#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit

/// Optional debug/test handle attached to an AMLL lyrics web view.
final class AMLLLyricsBridge {
    var takeSnapshot: ((URL) async -> Bool)?
    var fetchStats: (() async -> [String: Any])?
    var resetStats: (() -> Void)?
    var rpcMetrics: (() -> (count: Int, avgMs: Double, maxMs: Double))?
    var loadedLineCount: (() -> Int)?
    var runScript: ((String) async -> Any?)?
}

/// Apple Music–style lyrics powered by official AMLL `DomLyricPlayer` inside a
/// transparent `WKWebView`. SwiftUI only supplies lyric lines and settings; the
/// playback clock advances inside the web page's `requestAnimationFrame` loop
/// anchored by sparse native clock messages, so `LyricsPanel` never rebuilds on ticks.
struct AMLLLyricsView: View {
    @Environment(\.colorScheme) private var colorScheme
    let lines: [LyricLine]
    let loadID: String
    var lyricsRevision: String = ""
    var fontSize: CGFloat = 30
    var alignPosition: Double = 0.42
    var motionEnabled: Bool = true
    var translationEnabled: Bool = true
    var isActive: Bool = true
    var forceDarkStyle: Bool = false
    var engine: PlayerEngine? = nil
    var previewLoopMs: Int = 0
    var staticTimeMs: Int? = nil
    var onSeek: ((Double) -> Void)? = nil
    var bridge: AMLLLyricsBridge? = nil

    var body: some View {
        AMLLWebRepresentable(
            isDark: forceDarkStyle || colorScheme == .dark,
            lines: lines,
            loadID: loadID,
            lyricsRevision: lyricsRevision,
            fontSize: fontSize,
            alignPosition: alignPosition,
            motionEnabled: motionEnabled,
            translationEnabled: translationEnabled,
            isActive: isActive,
            engine: engine,
            previewLoopMs: previewLoopMs,
            staticTimeMs: staticTimeMs,
            onSeek: onSeek,
            bridge: bridge
        )
        .background(Color.clear)
    }
}

private final class AMLLLocalSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "opus-amll"

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let name = url.lastPathComponent.isEmpty ? "index.html" : url.lastPathComponent
        guard ["index.html", "amll.js", "amll.css"].contains(name) else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let dir = Bundle.main.url(forResource: "amll", withExtension: nil, subdirectory: nil)
            ?? Bundle.main.resourceURL?.appendingPathComponent("amll", isDirectory: true)
        guard let dir, let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
              let response = HTTPURLResponse(
                  url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": Self.mimeType(for: name)]
              ) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private static func mimeType(for name: String) -> String {
        if name.hasSuffix(".html") { return "text/html; charset=utf-8" }
        if name.hasSuffix(".js") { return "application/javascript; charset=utf-8" }
        if name.hasSuffix(".css") { return "text/css; charset=utf-8" }
        return "application/octet-stream"
    }
}

#if os(macOS)
private struct AMLLWebRepresentable: NSViewRepresentable {
    let isDark: Bool
    let lines: [LyricLine]
    let loadID: String
    let lyricsRevision: String
    let fontSize: CGFloat
    let alignPosition: Double
    let motionEnabled: Bool
    let translationEnabled: Bool
    let isActive: Bool
    let engine: PlayerEngine?
    let previewLoopMs: Int
    let staticTimeMs: Int?
    let onSeek: ((Double) -> Void)?
    let bridge: AMLLLyricsBridge?

    func makeCoordinator() -> AMLLWebCoordinator {
        AMLLWebCoordinator(engine: engine, bridge: bridge)
    }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.add(AMLLWeakScriptMessageHandler(context.coordinator), name: "amllBridge")
        config.userContentController = ucc
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(context.coordinator.schemeHandler, forURLScheme: AMLLLocalSchemeHandler.scheme)
#if DEBUG
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
#endif

        let webView = WKWebView(frame: container.bounds, configuration: config)
        // macOS transparent background (drawsBackground is KVC-only on macOS).
        webView.wantsLayer = true
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = NSColor.clear
        webView.layer?.backgroundColor = NSColor.clear.cgColor
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        context.coordinator.attach(webView: webView, container: container)
        context.coordinator.updateParams(
            isDark: isDark,
            lines: lines,
            loadID: loadID,
            lyricsRevision: lyricsRevision,
            fontSize: fontSize,
            alignPosition: alignPosition,
            motionEnabled: motionEnabled,
            translationEnabled: translationEnabled,
            isActive: isActive,
            previewLoopMs: previewLoopMs,
            staticTimeMs: staticTimeMs,
            onSeek: onSeek
        )
        context.coordinator.loadPage()
        return container
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.bridge = bridge
        context.coordinator.installBridgeHandlersIfNeeded()
        context.coordinator.attachWindowObserversIfNeeded(for: nsView)
        context.coordinator.updateParams(
            isDark: isDark,
            lines: lines,
            loadID: loadID,
            lyricsRevision: lyricsRevision,
            fontSize: fontSize,
            alignPosition: alignPosition,
            motionEnabled: motionEnabled,
            translationEnabled: translationEnabled,
            isActive: isActive,
            previewLoopMs: previewLoopMs,
            staticTimeMs: staticTimeMs,
            onSeek: onSeek
        )
        context.coordinator.applyState()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: AMLLWebCoordinator) {
        coordinator.teardown()
        if let webView = coordinator.webView, webView.superview === nsView {
            webView.removeFromSuperview()
        }
    }
}
#elseif canImport(UIKit)
private struct AMLLWebRepresentable: UIViewRepresentable {
    let isDark: Bool
    let lines: [LyricLine]
    let loadID: String
    let lyricsRevision: String
    let fontSize: CGFloat
    let alignPosition: Double
    let motionEnabled: Bool
    let translationEnabled: Bool
    let isActive: Bool
    let engine: PlayerEngine?
    let previewLoopMs: Int
    let staticTimeMs: Int?
    let onSeek: ((Double) -> Void)?
    let bridge: AMLLLyricsBridge?

    func makeCoordinator() -> AMLLWebCoordinator {
        AMLLWebCoordinator(engine: engine, bridge: bridge)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: .zero)
        container.isOpaque = false
        container.backgroundColor = .clear

        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.add(AMLLWeakScriptMessageHandler(context.coordinator), name: "amllBridge")
        config.userContentController = ucc
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.allowsInlineMediaPlayback = true
        config.setURLSchemeHandler(context.coordinator.schemeHandler, forURLScheme: AMLLLocalSchemeHandler.scheme)

        let webView = WKWebView(frame: container.bounds, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.underPageBackgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        context.coordinator.attachIOS(webView: webView)
        context.coordinator.updateParams(
            isDark: isDark,
            lines: lines,
            loadID: loadID,
            lyricsRevision: lyricsRevision,
            fontSize: fontSize,
            alignPosition: alignPosition,
            motionEnabled: motionEnabled,
            translationEnabled: translationEnabled,
            isActive: isActive,
            previewLoopMs: previewLoopMs,
            staticTimeMs: staticTimeMs,
            onSeek: onSeek
        )
        context.coordinator.loadPage()
        return container
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.bridge = bridge
        context.coordinator.installBridgeHandlersIfNeeded()
        context.coordinator.updateParams(
            isDark: isDark,
            lines: lines,
            loadID: loadID,
            lyricsRevision: lyricsRevision,
            fontSize: fontSize,
            alignPosition: alignPosition,
            motionEnabled: motionEnabled,
            translationEnabled: translationEnabled,
            isActive: isActive,
            previewLoopMs: previewLoopMs,
            staticTimeMs: staticTimeMs,
            onSeek: onSeek
        )
        context.coordinator.applyState()
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: AMLLWebCoordinator) {
        coordinator.teardown()
        if let webView = coordinator.webView, webView.superview === uiView {
            webView.removeFromSuperview()
        }
    }
}
#endif

private final class AMLLWeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
private final class AMLLWebCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var webView: WKWebView?
    weak var engine: PlayerEngine?
    let schemeHandler = AMLLLocalSchemeHandler()
    var bridge: AMLLLyricsBridge?
    var onSeek: ((Double) -> Void)?

    private var isPageLoaded = false
    private var isTornDown = false
    private var tickToken: UUID?
    private var seekObserver: NSObjectProtocol?
    private var visibilityObservers: [NSObjectProtocol] = []
#if os(macOS)
    private weak var observedWindow: NSWindow?
    private weak var containerView: NSView?
#else
    private var isAppBackgrounded = false
#endif

        private var currentLines: [LyricLine] = []
        private var currentLoadID = ""
        private var currentLyricsRevision = ""
        private var isDark = true
        private var fontSize: CGFloat = 30
        private var alignPosition: Double = 0.42
        private var motionEnabled = true
        private var translationEnabled = true
        private var isActive = true
        private var lastAppliedActive: Bool?
        private var previewLoopMs = 0
        private var staticTimeMs: Int?

        // 0 = live playback, 1 = loop preview, 2 = static preview.
        private var currentModeKind = 0
        private var lastModeKind = -1
        private var lastAppliedLyricsKey = ""
        private var lastAppliedOptionsKey = ""
        private var lastAppliedPreviewLoopMs = -1
        private var lastAppliedStaticTimeMs: Int?

        private var lastSentMediaMs: Double = 0
        private var lastSentPerfTime: Double = 0
        private var lastSentRate: Double = 1
        private var lastSentIsPlaying = false
        private var pendingSeekSeconds: Double?

        private var rpcCount = 0
        private var rpcTotalMs = 0.0
        private var rpcMaxMs = 0.0
        private var lastLoadedLineCount = 0

        init(engine: PlayerEngine?, bridge: AMLLLyricsBridge?) {
            self.engine = engine
            self.bridge = bridge
            super.init()
        }

#if os(macOS)
        func attach(webView: WKWebView, container: NSView) {
            self.webView = webView
            self.containerView = container
            installBridgeHandlersIfNeeded()
            DispatchQueue.main.async { [weak self, weak container] in
                guard let self, let container, !self.isTornDown else { return }
                self.attachWindowObserversIfNeeded(for: container)
            }
        }

        func attachWindowObserversIfNeeded(for view: NSView) {
            guard !isTornDown, let window = view.window, observedWindow !== window else { return }
            removeVisibilityObservers()
            observedWindow = window
            let nc = NotificationCenter.default
            let handler: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncEffectiveActive(force: false)
                }
            }
            visibilityObservers = [
                nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: handler),
                nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main, using: handler),
                nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main, using: handler),
                nc.addObserver(forName: NSApplication.didHideNotification, object: NSApp, queue: .main, using: handler),
                nc.addObserver(forName: NSApplication.didUnhideNotification, object: NSApp, queue: .main, using: handler),
            ]
            syncEffectiveActive(force: false)
        }

        private func removeVisibilityObservers() {
            for observer in visibilityObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            visibilityObservers.removeAll()
            observedWindow = nil
        }

        private var effectiveActive: Bool {
            guard isActive else { return false }
            if NSApp.isHidden { return false }
            if let win = observedWindow ?? containerView?.window {
                if win.isMiniaturized || !win.occlusionState.contains(.visible) {
                    return false
                }
            }
            return true
        }
#elseif canImport(UIKit)
        func attachIOS(webView: WKWebView) {
            self.webView = webView
            installBridgeHandlersIfNeeded()
            removeVisibilityObservers()
            let nc = NotificationCenter.default
            visibilityObservers = [
                nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.isAppBackgrounded = true
                        self?.syncEffectiveActive(force: false)
                    }
                },
                nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.isAppBackgrounded = false
                        self?.syncEffectiveActive(force: false)
                    }
                },
            ]
        }

        private func removeVisibilityObservers() {
            for observer in visibilityObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            visibilityObservers.removeAll()
        }

        private var effectiveActive: Bool {
            isActive && !isAppBackgrounded
        }
#endif

        private func syncEffectiveActive(force: Bool) {
            guard isPageLoaded, !isTornDown, let webView else { return }
            let next = effectiveActive
            guard force || lastAppliedActive != next else { return }
            lastAppliedActive = next
            let flag = next ? "true" : "false"
            webView.evaluateJavaScript("window.AuraAMLL && window.AuraAMLL.setActive(\(flag));", completionHandler: nil)
            if next, currentModeKind == 0 {
                sendClock(isSeek: false)
            }
        }

        func installBridgeHandlersIfNeeded() {
            guard let bridge, bridge.takeSnapshot == nil else { return }
            bridge.takeSnapshot = { [weak self] url in
                await self?.saveSnapshot(to: url) ?? false
            }
            bridge.fetchStats = { [weak self] in
                await self?.fetchWebStats() ?? [:]
            }
            bridge.resetStats = { [weak self] in
                guard let self, self.isPageLoaded, let wv = self.webView else { return }
                wv.evaluateJavaScript("window.AuraAMLL && window.AuraAMLL.resetStats();", completionHandler: nil)
            }
            bridge.rpcMetrics = { [weak self] in
                guard let self, self.rpcCount > 0 else { return (0, 0, 0) }
                return (self.rpcCount, self.rpcTotalMs / Double(self.rpcCount), self.rpcMaxMs)
            }
            bridge.loadedLineCount = { [weak self] in
                self?.lastLoadedLineCount ?? 0
            }
            bridge.runScript = { [weak self] script in
                guard let self, let webView = self.webView, self.isPageLoaded else { return nil }
                do {
                    return try await webView.evaluateJavaScript(script)
                } catch {
                    print("[AMLL][runScript error] \(error.localizedDescription)")
                    fflush(stdout)
                    return nil
                }
            }
        }

        func loadPage() {
            guard let webView, let url = URL(string: "\(AMLLLocalSchemeHandler.scheme)://lyrics/index.html") else { return }
            webView.load(URLRequest(url: url))
        }

        func updateParams(
            isDark: Bool,
            lines: [LyricLine],
            loadID: String,
            lyricsRevision: String,
            fontSize: CGFloat,
            alignPosition: Double,
            motionEnabled: Bool,
            translationEnabled: Bool,
            isActive: Bool,
            previewLoopMs: Int,
            staticTimeMs: Int?,
            onSeek: ((Double) -> Void)?
        ) {
            let oldMode = currentModeKind
            let oldFont = self.fontSize
            self.currentLines = lines
            self.currentLoadID = loadID
            self.currentLyricsRevision = lyricsRevision
            self.isDark = isDark
            self.fontSize = fontSize
            self.alignPosition = alignPosition
            self.motionEnabled = motionEnabled
            self.translationEnabled = translationEnabled
            self.isActive = isActive
            self.previewLoopMs = previewLoopMs
            self.staticTimeMs = staticTimeMs
            self.onSeek = onSeek
            self.currentModeKind = previewLoopMs > 0 ? 1 : (staticTimeMs != nil ? 2 : 0)

            if oldMode != currentModeKind {
                tickCleanupForPreview()
            }
            if currentModeKind == 0 {
                ensureLiveObservers()
            }
            if oldFont != fontSize {
                lastAppliedOptionsKey = ""
            }
        }

        private func ensureLiveObservers() {
            if tickToken == nil, let engine {
                tickToken = engine.addTickObserver { [weak self] _, _ in
                    guard let self, !self.isTornDown else { return }
                    self.engineDidTick()
                }
            }
            if seekObserver == nil {
                seekObserver = NotificationCenter.default.addObserver(
                    forName: .auraPlayerDidSeek,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    let seconds = (note.object as? NSNumber)?.doubleValue
                    MainActor.assumeIsolated {
                        guard let self, !self.isTornDown else { return }
                        self.handleSeek(targetSeconds: seconds)
                    }
                }
            }
        }

        private func tickCleanupForPreview() {
            if currentModeKind != 0 {
                if let token = tickToken {
                    engine?.removeTickObserver(token)
                    tickToken = nil
                }
                if let seekObserver {
                    NotificationCenter.default.removeObserver(seekObserver)
                    self.seekObserver = nil
                }
            }
        }

        func applyState(force: Bool = false) {
            guard isPageLoaded, !isTornDown, let webView else { return }

            let optionsKey = "\(fontSize)|\(alignPosition)|\(motionEnabled)|\(translationEnabled)|\(isDark)"
            if force || optionsKey != lastAppliedOptionsKey {
                lastAppliedOptionsKey = optionsKey
                let motion = motionEnabled ? "true" : "false"
                let trans = translationEnabled ? "true" : "false"
                let darkFlag = isDark ? "true" : "false"
                let alignStr = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), alignPosition)
                webView.evaluateJavaScript(
                    "window.AuraAMLL && window.AuraAMLL.setOptions({fontSize:\(fontSize),alignPosition:\(alignStr),motionEnabled:\(motion),translationEnabled:\(trans),isDark:\(darkFlag)});",
                    completionHandler: nil
                )
            }

            let lyricsKey = "\(currentLoadID)|\(currentLyricsRevision)|\(Self.fastLinesFingerprint(currentLines))"
            if force || lyricsKey != lastAppliedLyricsKey || lastModeKind != currentModeKind {
                lastAppliedLyricsKey = lyricsKey
                lastAppliedOptionsKey = optionsKey
                lastModeKind = currentModeKind
                lastAppliedPreviewLoopMs = -1
                lastAppliedStaticTimeMs = nil
                lastLoadedLineCount = currentLines.count

                var initialMs: Double = 0
                if currentModeKind == 2, let staticTimeMs {
                    initialMs = Double(staticTimeMs)
                } else if currentModeKind == 0 {
                    initialMs = (engine?.clockSnapshot().time ?? 0) * 1000.0
                }
                let payload: [String: Any] = [
                    "lines": currentLines.map { Self.lineDictionary($0) as NSDictionary },
                    "initialTimeMs": NSNumber(value: initialMs),
                ]
                if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
                    let b64 = data.base64EncodedString()
                    let js = "window.AuraAMLL && window.AuraAMLL.loadLyrics(JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(b64)'), function(c){return c.charCodeAt(0);}))));"
                    webView.evaluateJavaScript(js) { [weak self] _, error in
                        guard let self else { return }
                        if let error {
                            print("[AMLL] loadLyrics JS error: \(error.localizedDescription)")
                            fflush(stdout)
                        }
                        DispatchQueue.main.async {
                            self.applyPreviewOrClock(force: true)
                            self.syncEffectiveActive(force: true)
                        }
                    }
                }
            } else {
                applyPreviewOrClock(force: false)
                syncEffectiveActive(force: force)
            }
        }

        /// O(1) structural fingerprint avoiding hashing every word of every
        /// lyric line on each SwiftUI layout pass.
        private static func fastLinesFingerprint(_ lines: [LyricLine]) -> Int {
            var h = Hasher()
            h.combine(lines.count)
            if let first = lines.first {
                h.combine(first.timeMs)
                h.combine(first.text)
                h.combine(first.words.count)
            }
            if lines.count > 1, let last = lines.last {
                h.combine(last.timeMs)
                h.combine(last.text)
                h.combine(last.words.count)
            }
            return h.finalize()
        }

        private static func lineDictionary(_ line: LyricLine) -> [String: Any] {
            var d: [String: Any] = [
                "timeMs": NSNumber(value: line.timeMs),
                "text": line.text,
                "words": line.words.map { w -> NSDictionary in
                    NSDictionary(dictionary: [
                        "startMs": NSNumber(value: w.startMs),
                        "endMs": NSNumber(value: w.endMs),
                        "text": w.text,
                    ])
                },
            ]
            if let endMs = line.endMs { d["endMs"] = NSNumber(value: endMs) }
            if let translation = line.translation, !translation.isEmpty {
                d["translation"] = translation
            }
            if let romanization = line.romanization, !romanization.isEmpty {
                d["romanization"] = romanization
            }
            if let isBg = line.isBg { d["isBg"] = NSNumber(value: isBg) }
            if let isDuet = line.isDuet { d["isDuet"] = NSNumber(value: isDuet) }
            return d
        }

        private func applyPreviewOrClock(force: Bool) {
            guard let webView, isPageLoaded else { return }
            if currentModeKind == 1 {
                if force || previewLoopMs != lastAppliedPreviewLoopMs {
                    lastAppliedPreviewLoopMs = previewLoopMs
                    webView.evaluateJavaScript(
                        "window.AuraAMLL && window.AuraAMLL.setPreview(\(previewLoopMs));",
                        completionHandler: nil
                    )
                }
            } else if currentModeKind == 2, let staticTimeMs {
                if force || staticTimeMs != lastAppliedStaticTimeMs {
                    lastAppliedStaticTimeMs = staticTimeMs
                    webView.evaluateJavaScript(
                        "window.AuraAMLL && window.AuraAMLL.setStaticTime(\(staticTimeMs));",
                        completionHandler: nil
                    )
                }
            } else {
                sendClock(isSeek: force)
            }
        }

        // MARK: - Clock sync

        private func engineDidTick() {
            guard isPageLoaded, currentModeKind == 0 else { return }
            let now = CACurrentMediaTime()
            let snap = engine?.clockSnapshot() ?? (time: 0, isPlaying: false, rate: 1)
            if snap.isPlaying != lastSentIsPlaying {
                sendClock(isSeek: false)
                return
            }
            guard snap.isPlaying else { return }
            let predictedMs = lastSentMediaMs + (now - lastSentPerfTime) * 1000.0 * lastSentRate
            let liveMs = snap.time * 1000.0
            if (abs(liveMs - predictedMs) > 50 && now - lastSentPerfTime >= 0.25)
                || (now - lastSentPerfTime >= 1.5) {
                sendClock(isSeek: false)
            }
        }

        private func sendClock(isSeek: Bool) {
            guard isPageLoaded, !isTornDown, currentModeKind == 0,
                  let webView, let engine else { return }
            var snap = engine.clockSnapshot()
            if isSeek, let target = pendingSeekSeconds {
                snap.time = target
            }
            pendingSeekSeconds = nil
            lastSentMediaMs = snap.time * 1000.0
            lastSentPerfTime = CACurrentMediaTime()
            lastSentRate = snap.rate
            lastSentIsPlaying = snap.isPlaying

            let js = String(
                format: "window.AuraAMLL && window.AuraAMLL.setClock({ms:%.2f,isPlaying:%@,rate:%.4f,isSeek:%@});",
                locale: Locale(identifier: "en_US_POSIX"),
                snap.time * 1000.0,
                snap.isPlaying ? "true" : "false",
                snap.rate,
                isSeek ? "true" : "false"
            )
            let start = CACurrentMediaTime()
            webView.evaluateJavaScript(js) { [weak self] _, _ in
                guard let self else { return }
                let ms = (CACurrentMediaTime() - start) * 1000.0
                self.rpcCount += 1
                self.rpcTotalMs += ms
                if ms > self.rpcMaxMs { self.rpcMaxMs = ms }
            }
        }

        private func handleSeek(targetSeconds: Double?) {
            guard currentModeKind == 0 else { return }
            pendingSeekSeconds = targetSeconds
            sendClock(isSeek: true)
        }

        // MARK: - WKScriptMessageHandler / WKNavigationDelegate

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "amllBridge", let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "bridgeReady":
                isPageLoaded = true
                if currentModeKind == 0 { ensureLiveObservers() }
                lastAppliedLyricsKey = ""
                lastAppliedOptionsKey = ""
                lastModeKind = -1
                applyState(force: true)
            case "seek":
                if currentModeKind == 0, let timeMs = (body["timeMs"] as? NSNumber)?.doubleValue {
                    onSeek?(timeMs / 1000.0)
                }
            case "jsError":
                print("[AMLL][jsError] \(body["message"] ?? "") line=\(body["line"] ?? 0) stack=\(body["stack"] ?? "")")
                fflush(stdout)
            case "jsConsole":
                print("[AMLL][console.error] \(body["msg"] ?? "")")
                fflush(stdout)
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            print("[AMLL] didFailProvisionalNavigation error=\(error.localizedDescription)")
            fflush(stdout)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            print("[AMLL] navigation failed: \(error.localizedDescription)")
            fflush(stdout)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            print("[AMLL] WebContent process terminated; reloading lyrics page")
            fflush(stdout)
            isPageLoaded = false
            lastAppliedLyricsKey = ""
            if let seekObserver {
                NotificationCenter.default.removeObserver(seekObserver)
                self.seekObserver = nil
            }
            loadPage()
        }

        // MARK: - Stats & snapshots for verification

        private func fetchWebStats() async -> [String: Any] {
            guard let webView, isPageLoaded else { return [:] }
            let result = try? await webView.evaluateJavaScript("window.AuraAMLL ? window.AuraAMLL.getStats() : ({})")
            return (result as? [String: Any]) ?? [:]
        }

        private func saveSnapshot(to url: URL) async -> Bool {
#if os(macOS)
            guard let webView, isPageLoaded else { return false }
            let cfg = WKSnapshotConfiguration()
            // Do not wait for a new screen commit (also works when console is locked).
            cfg.afterScreenUpdates = false
            guard let image = try? await webView.takeSnapshot(configuration: cfg) else { return false }
            let rawBright = countBrightPixels(image)
            print("[AMLL] snapshot rawSize=\(Int(image.size.width))x\(Int(image.size.height)) rawBrightPixels=\(rawBright)")
            fflush(stdout)
            guard let png = encodePNGOverDark(image) else { return false }
            let data = png
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                return false
            }
#else
            return false
#endif
        }

#if os(macOS)
        private func countBrightPixels(_ image: NSImage) -> Int {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
            let w = cg.width, h = cg.height
            guard w > 0, h > 0 else { return 0 }
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(
                data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return 0 }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            var bright = 0
            for i in stride(from: 0, to: w * h * 4, by: 4) {
                if Int(buf[i]) + Int(buf[i + 1]) + Int(buf[i + 2]) > 650 { bright += 1 }
            }
            return bright
        }

        /// `takeSnapshot` returns transparent pixels on macOS; lay them over a dark
        /// plum gradient similar to the Now Playing blurred backdrop for viewing.
        private func encodePNGOverDark(_ image: NSImage) -> Data? {
            let size = image.size
            guard size.width > 1, size.height > 1 else { return nil }
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let rect = NSRect(origin: .zero, size: size)
            let gradient = isDark
                ? NSGradient(colors: [
                    NSColor(calibratedRed: 0.16, green: 0.09, blue: 0.20, alpha: 1),
                    NSColor(calibratedRed: 0.08, green: 0.07, blue: 0.13, alpha: 1),
                ])
                : NSGradient(colors: [
                    NSColor(calibratedRed: 0.96, green: 0.90, blue: 0.92, alpha: 1),
                    NSColor(calibratedRed: 0.90, green: 0.91, blue: 0.97, alpha: 1),
                ])
            gradient?.draw(in: rect, angle: -60)
            image.draw(in: rect, from: NSRect(origin: .zero, size: size), operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])
        }
#endif

        func teardown() {
            guard !isTornDown else { return }
            isTornDown = true
            isPageLoaded = false
            removeVisibilityObservers()
            if let token = tickToken {
                engine?.removeTickObserver(token)
                tickToken = nil
            }
            if let seekObserver {
                NotificationCenter.default.removeObserver(seekObserver)
                self.seekObserver = nil
            }
            if let webView {
                webView.evaluateJavaScript("window.AuraAMLL && window.AuraAMLL.destroy();", completionHandler: nil)
                webView.stopLoading()
                webView.loadHTMLString("", baseURL: nil)
                webView.configuration.userContentController.removeScriptMessageHandler(forName: "amllBridge")
                webView.navigationDelegate = nil
            }
            bridge?.takeSnapshot = nil
            bridge?.fetchStats = nil
            bridge?.resetStats = nil
            bridge?.rpcMetrics = nil
            bridge?.loadedLineCount = nil
            bridge?.runScript = nil
        }
}
