#!/usr/bin/env bash
# Build opusCore XCFramework for iOS & iPadOS (device + Apple Silicon Simulator),
# refresh the AMLL lyrics web bundle, and optionally compile the Xcode project.
#
# Usage:
#   scripts/build-ios.sh [release|debug] [--sim|--device]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="release"
XCODE_DEST=""

for arg in "$@"; do
  case "$arg" in
    release|debug) CONFIG="$arg" ;;
    --sim)         XCODE_DEST="sim" ;;
    --device)      XCODE_DEST="device" ;;
    *) echo "usage: scripts/build-ios.sh [release|debug] [--sim|--device]" >&2; exit 2 ;;
  esac
done

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "error: Xcode is required for iOS/iPadOS builds (active developer dir is $(xcode-select -p))." >&2
  echo "Install Xcode from the App Store, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  exit 1
fi

CARGO_FLAGS=""
XCODE_CONFIG="Debug"
if [ "$CONFIG" = "release" ]; then
  CARGO_FLAGS="--release"
  XCODE_CONFIG="Release"
fi

echo "▸ Ensuring Rust iOS targets are installed…"
rustup target add aarch64-apple-ios aarch64-apple-ios-sim >/dev/null

echo "▸ Building Rust core for iOS device (aarch64-apple-ios, $CONFIG)…"
cd "$ROOT/opusCore"
IPHONEOS_DEPLOYMENT_TARGET=26.0 cargo build $CARGO_FLAGS --lib --target aarch64-apple-ios

echo "▸ Building Rust core for iOS simulator (aarch64-apple-ios-sim, $CONFIG)…"
IPHONEOS_DEPLOYMENT_TARGET=26.0 cargo build $CARGO_FLAGS --lib --target aarch64-apple-ios-sim

STAGE="$(mktemp -d)"
trap 'rc=$?; rm -rf "$STAGE"; exit "$rc"' EXIT
HEADERS_DIR="$STAGE/headers"
mkdir -p "$HEADERS_DIR"
cp "$ROOT/opusMusic/Sources/CAuraCore/include/auracore.h" "$HEADERS_DIR/auracore.h"
cat > "$HEADERS_DIR/module.modulemap" <<'EOF'
module CAuraCore {
    header "auracore.h"
    export *
}
EOF

XCFRAMEWORK="$ROOT/opusIOS/Frameworks/CAuraCore.xcframework"
echo "▸ Packaging ${XCFRAMEWORK}…"
rm -rf "$XCFRAMEWORK"
mkdir -p "$(dirname "$XCFRAMEWORK")"
xcodebuild -create-xcframework \
  -library "$ROOT/opusCore/target/aarch64-apple-ios/$CONFIG/libauracore.a" \
  -headers "$HEADERS_DIR" \
  -library "$ROOT/opusCore/target/aarch64-apple-ios-sim/$CONFIG/libauracore.a" \
  -headers "$HEADERS_DIR" \
  -output "$XCFRAMEWORK"

if [ -f "$ROOT/opusMusic/LyricsWeb/package.json" ] && [ -d "$ROOT/opusMusic/LyricsWeb/node_modules" ] && command -v node >/dev/null 2>&1; then
  echo "▸ Building AMLL lyrics web bundle…"
  (cd "$ROOT/opusMusic/LyricsWeb" && node build.mjs)
fi

if [ "$XCODE_DEST" = "sim" ]; then
  echo "▸ Building opusIOS for iOS Simulator ($XCODE_CONFIG)…"
  xcodebuild \
    -project "$ROOT/opusIOS/opusIOS.xcodeproj" \
    -scheme opusIOS \
    -configuration "$XCODE_CONFIG" \
    -destination "generic/platform=iOS Simulator" \
    CODE_SIGNING_ALLOWED=NO \
    build
elif [ "$XCODE_DEST" = "device" ]; then
  echo "▸ Building opusIOS for iOS Device ($XCODE_CONFIG)…"
  xcodebuild \
    -project "$ROOT/opusIOS/opusIOS.xcodeproj" \
    -scheme opusIOS \
    -configuration "$XCODE_CONFIG" \
    -destination "generic/platform=iOS" \
    build
else
  echo "✓ Ready! Open $ROOT/opusIOS/opusIOS.xcodeproj in Xcode and press Run (⌘R) for iPhone or iPad."
fi
