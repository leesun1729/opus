# Opus for iOS & iPadOS

Universal iPhone & iPad target sharing 100% of `opusCore` (Rust) and the Apple Music–inspired SwiftUI interface with macOS `opusMusic`.

## Highlights

- **iPhone (`compact`)**:
  - Apple Music–style 3-tab floating Liquid Glass bottom navigation bar (`主页` · `资料库` · `搜索`) and floating mini player pill.
  - Full discovery home feed (editorial portrait carousels, 3-row recommendations shelf, synced NetEase / Kugou playlists) and unified Library Hub (`最近添加` / `艺人` / `专辑` / `歌曲` / `喜爱歌曲` / `最近播放` / `播放列表`).
  - Swipe-down portrait Now Playing with full-height AMLL word-by-word lyrics or centered translucent vinyl + real-time beat ripples, native AirPlay route picker, account login modal (QR / Web / Cookie), and Files-app `.fileImporter` playlist import.
- **iPad (`regular`)**:
  - Grouped Apple Music sidebar (`主页`, `搜索`, collapsible `资料库` and `播放列表` with local + synced cloud playlists) and floating Liquid Glass playback capsule.
  - Responsive multi-column grids, landscape dual-column Now Playing (symmetric artwork + AMLL lyrics) and centered vinyl mode, with automatic Split View / Slide Over adaptation.
- **System Integration**:
  - `AVAudioSession` background audio playback, audio route change & interruption handling, Lock Screen / Control Center `MPNowPlayingInfoCenter`, native light/dark/system appearance sync, and automatic WebKit suspension in background.

## Build & Run (Xcode 26+)

1. Install Xcode 26+ from the App Store and select it:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
2. Build `CAuraCore.xcframework` (arm64 device + arm64 Simulator) and package offline AMLL resources:
   ```bash
   ./scripts/build-ios.sh release
   ```
   (Pass `--sim` to also compile the iOS Simulator target from the command line.)
3. Open `opusIOS/opusIOS.xcodeproj` in Xcode, choose your Development Team under **Signing & Capabilities** for device builds, select an iPhone or iPad destination, and press **Run (`⌘R`)**.

To regenerate the Xcode project from `project.yml`, run `xcodegen generate` inside `opusIOS/`.
