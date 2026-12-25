# Opus for iOS & iPadOS

Universal iPhone + iPad target sharing 100% of `opusCore` (Rust) and SwiftUI views/engines with macOS `opusMusic`.

## Highlights
- **iPhone (`compact`)**: Floating Liquid Glass bottom tab bar (`现在就听` / `搜索` / `资料库` / `设置`), floating mini player bar, swipe-down portrait Now Playing with full-height AMLL word-by-word lyrics or centered translucent audiophile vinyl + beat ripples, native AirPlay route picker, and Files-app `.fileImporter` playlist import.
- **iPad (`regular`)**: Floating Liquid Glass sidebar + responsive multi-column grids, landscape dual-column Now Playing (symmetric album + lyrics) & centered vinyl + beat ripples, automatic Split View / Slide Over adaptation.
- **System integration**: `AVAudioSession` background playback, interruption & headphone-unplug handling, Control Center / Lock Screen `MPNowPlayingInfoCenter`, native iOS light/dark/system appearance sync, and automatic WebKit suspension in background.

## Build & Run (requires Xcode 26+)

1. Install Xcode from the App Store and select it:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
2. Build the Rust `CAuraCore.xcframework` (device + Apple Silicon Simulator) and AMLL lyrics bundle:
   ```bash
   ./scripts/build-ios.sh release
   ```
   (Or run `./scripts/build-ios.sh release --sim` to also compile for iOS Simulator via CLI.)
3. Open `opusIOS/opusIOS.xcodeproj` in Xcode, select your Development Team under **Signing & Capabilities** (for physical devices), choose an iPhone or iPad destination, and press **Run (`⌘R`)**.

If you prefer regenerating the Xcode project from `project.yml`, run `xcodegen generate` inside `opusIOS/`.
