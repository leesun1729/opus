import AppKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Namespace private var artworkNamespace
    @AuraState private var keyMonitor: Any?

    var body: some View {
        ZStack(alignment: .topLeading) {
            AmbientBackground(accent: accentColor)

            HStack(spacing: 0) {
                SidebarView()
                    .padding(.leading, 12)
                    .padding(.vertical, 12)
                mainArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if model.isNowPlayingPresented {
                NowPlayingView(artworkNamespace: artworkNamespace)
                    .transition(.opacity)
                    .zIndex(10)
            }

            if model.isQueuePresented {
                QueuePanel()
                    .padding(.top, 14)
                    .padding(.trailing, 14)
                    .padding(.bottom, model.isNowPlayingPresented ? 18 : 100)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(20)
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .preferredColorScheme(.dark)
        .background(WindowConfigurator())
        .sheet(isPresented: Binding(get: { model.isImportPresented }, set: { model.isImportPresented = $0 })) {
            ImportPlaylistSheet()
                .environment(model)
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                ToastOverlay(toast: toast)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { model.dismissToast() }
                    .zIndex(40)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: model.toast)
        .onAppear {
            WindowCoordinator.shared.register { openWindow(id: "main") }
            installKeyMonitor()
        }
        .onDisappear { removeKeyMonitor() }
    }

    private var accentColor: Color {
        switch model.destination {
        case .home: return .auraAccent
        case .search: return .auraBlue
        case .favorites: return .auraPink
        case .recent: return .auraPurple
        case .playlist: return .auraAccent
        case .settings: return .auraAccent
        }
    }

    private var mainArea: some View {
        ZStack(alignment: .bottom) {
            contentView
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !model.isNowPlayingPresented {
                PlayerBarView(artworkNamespace: artworkNamespace)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
            }
        }
        .clipped()
    }

    @ViewBuilder
    private var contentView: some View {
        switch model.destination {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .favorites:
            FavoritesView()
        case .recent:
            RecentView()
        case .playlist(let id):
            PlaylistView(playlistId: id)
        case .settings:
            SettingsView()
        }
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKey(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard !model.isImportPresented else { return event }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return event }
        let editingText = NSApp.keyWindow?.firstResponder is NSTextView

        if event.keyCode == 49 { // Space
            guard !editingText else { return event }
            model.togglePlayPause()
            return nil
        }
        if event.keyCode == 53 { // Escape
            guard !editingText else { return event }
            if model.isQueuePresented {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    model.isQueuePresented = false
                }
                return nil
            }
            if model.isNowPlayingPresented {
                withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                    model.isNowPlayingPresented = false
                }
                return nil
            }
        }
        return event
    }
}

struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = NSColor(calibratedRed: 0.035, green: 0.03, blue: 0.045, alpha: 1)
            window.isMovableByWindowBackground = false
            window.minSize = NSSize(width: 1040, height: 680)
#if DEBUG
            if let raw = ProcessInfo.processInfo.environment["AURA_WINDOW_SIZE"] {
                let parts = raw.lowercased().split(separator: "x").compactMap { Double($0) }
                if parts.count == 2, parts[0] >= 1040, parts[1] >= 680 {
                    window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                    window.center()
                    return
                }
            }
#endif
            if window.frame.width < 1100 {
                window.setContentSize(NSSize(width: 1260, height: 830))
                window.center()
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
