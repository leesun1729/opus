#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import SwiftUI

@main
struct AuraMusicApp: App {
#if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
#elseif canImport(UIKit)
    @UIApplicationDelegateAdaptor(IOSAppDelegate.self) private var appDelegate
#endif
    @AuraState private var model = AppModel()

    var body: some Scene {
#if os(macOS)
        Window("Opus", id: "main") {
            RootView()
                .environment(model)
                .environment(model.settings)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1260, height: 830)
        .windowResizability(.contentMinSize)
        .commands {
            AuraCommands(model: model)
        }
#else
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.settings)
        }
#endif
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        AppSettings.currentAppearanceMode().applyToAppKit()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.currentAppearanceMode().applyToAppKit()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The player is owned by the app, not by the window, so close can keep
        // AVPlayer (and the menu-bar transport) running in the background.
        let keepPlaying = AppSettings.bool(
            forKey: AppSettings.closeWindowKeepsPlayingKey,
            default: AppSettings.defaultCloseWindowKeepsPlaying
        )
        return !keepPlaying
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowCoordinator.shared.reopen() }
        return true
    }
}

/// Bridges AppKit lifecycle events (Dock click) and menu commands to the
/// SwiftUI `openWindow` action registered by the live root view. The player
/// model lives at App scope, so destroying the window never stops playback.
@MainActor
final class WindowCoordinator {
    static let shared = WindowCoordinator()
    private var openMainWindow: (() -> Void)?

    func register(_ action: @escaping () -> Void) {
        openMainWindow = action
    }

    func reopen() {
        NSApp.unhide(nil)
        if let window = NSApp.windows.first(where: {
            !($0 is NSPanel) && !$0.isSheet && $0.canBecomeMain
                && ($0.isVisible || $0.isMiniaturized)
                && $0.identifier?.rawValue != "NSStatusBarWindow"
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettings(for model: AppModel) {
        model.isNowPlayingPresented = false
        model.isQueuePresented = false
        model.destination = .settings
        reopen()
    }
}

struct AuraCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}

        CommandMenu("播放") {
            Button("播放 / 暂停") {
                model.togglePlayPause()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])

            Button("下一首") {
                model.next()
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)

            Button("上一首") {
                model.previous()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)

            Divider()

            Button("随机播放") {
                model.toggleShuffle()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Button("切换循环模式") {
                model.cycleRepeat()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Divider()

            Button("打开 / 收起正在播放") {
                guard model.queue.current != nil else { return }
                withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                    model.isNowPlayingPresented.toggle()
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("显示 / 隐藏播放队列") {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    model.isQueuePresented.toggle()
                }
            }
            .keyboardShortcut("q", modifiers: [.command, .option])

            Button("显示 / 隐藏歌词") {
                model.toggleLyrics()
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])

            Button("喜爱当前歌曲") {
                if let track = model.currentTrack {
                    model.toggleFavorite(track)
                }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
        }

        CommandMenu("前往") {
            Button("主页") {
                model.navigate(to: .home)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("搜索") {
                model.navigate(to: .search)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("喜爱歌曲") {
                model.navigate(to: .favorites)
            }
            .keyboardShortcut("3", modifiers: .command)

            Button("最近播放") {
                model.navigate(to: .recent)
            }
            .keyboardShortcut("4", modifiers: .command)

            Divider()

            Button("管理账号…") {
                model.isAccountSheetPresented = true
            }

            Button("导入歌单…") {
                model.isImportPresented = true
            }
            .keyboardShortcut("i", modifiers: .command)
        }

        CommandGroup(replacing: .help) {
            Button("Opus 使用说明") {
                model.showToast("Opus · 无损音质与逐字歌词音乐播放器", icon: "questionmark.circle")
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                WindowCoordinator.shared.showSettings(for: model)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}
#elseif canImport(UIKit)
final class IOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PlatformAudioSession.configureForPlayback()
        application.beginReceivingRemoteControlEvents()
        Task { @MainActor in
            AppSettings.currentAppearanceMode().applyToAppKit()
        }
        return true
    }
}
#endif
