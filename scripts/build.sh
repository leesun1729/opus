#!/usr/bin/env bash
# Build Opus: Rust core → static library → SwiftUI executable → Opus.app bundle.
#
# Usage: scripts/build.sh [release|debug]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
case "$CONFIG" in
  release) CARGO_FLAGS="--release"; SWIFT_CONFIG=release ;;
  debug)   CARGO_FLAGS="";          SWIFT_CONFIG=debug ;;
  *) echo "usage: scripts/build.sh [release|debug]" >&2; exit 2 ;;
esac

echo "▸ Building Rust core (auracore, $CONFIG)…"
cd "$ROOT/opusCore"
cargo build $CARGO_FLAGS --lib --bin aura-cli
TARGET_DIR="$ROOT/opusCore/target/$CONFIG"
cp "$TARGET_DIR/libauracore.a" "$ROOT/opusMusic/Sources/CAuraCore/libauracore.a"

echo "▸ Building SwiftUI app (opusMusic, $SWIFT_CONFIG)…"
cd "$ROOT/opusMusic"
swift build -c "$SWIFT_CONFIG"
BIN_DIR="$(swift build -c "$SWIFT_CONFIG" --show-bin-path)"

APP="$ROOT/dist/Opus.app"
echo "▸ Assembling bundle at ${APP}…"
rm -rf "$APP" "$ROOT/dist/opus.app" "$ROOT/dist/opusMusic.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/AuraMusic" "$APP/Contents/MacOS/Opus"
cp "$ROOT/opusMusic/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/opusMusic/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/opusMusic/Resources/OpusIcon.png" "$APP/Contents/Resources/OpusIcon.png"
if [ -f "$ROOT/opusMusic/LyricsWeb/package.json" ] && [ -d "$ROOT/opusMusic/LyricsWeb/node_modules" ] && command -v node >/dev/null 2>&1; then
  echo "▸ Building AMLL lyrics web bundle…"
  (cd "$ROOT/opusMusic/LyricsWeb" && node build.mjs)
fi
if [ ! -f "$ROOT/opusMusic/Resources/amll/index.html" ]; then
  echo "error: missing prebuilt AMLL resources at opusMusic/Resources/amll" >&2
  exit 1
fi
cp -R "$ROOT/opusMusic/Resources/amll" "$APP/Contents/Resources/amll"
# `aura-cli` stays in opusCore/target for debugging and is intentionally not
# bundled into Opus.app, keeping the distributable app small.
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature so the bundle launches cleanly on the local machine.
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "  (ad-hoc codesign skipped)"

echo "✓ Built $APP"
