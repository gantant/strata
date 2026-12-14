#!/usr/bin/env bash
# Builds Strata.app: one window, the Bloom wallpaper, the colour loop.
#
#   ./build.sh        build
#   ./build.sh run    build, then open
#
# The Metal toolchain comes with full Xcode. If it is not installed, the app
# still runs: RenderEngine compiles the bundled .metal source at launch.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
APP="$ROOT/build/Strata.app"
SHADER_DIR="$ROOT/build/metal"

mkdir -p "$SHADER_DIR"

if xcrun -sdk macosx metal --version >/dev/null 2>&1; then
    echo "▸ Compiling Metal shaders"
    xcrun -sdk macosx metal -O -ffast-math \
        -c Sources/StrataCore/Shaders/Strata.metal \
        -o "$SHADER_DIR/Strata.air"
    xcrun -sdk macosx metallib "$SHADER_DIR/Strata.air" -o "$SHADER_DIR/default.metallib"
else
    echo "▸ Metal toolchain not installed — shaders compile at launch"
    rm -f "$SHADER_DIR/default.metallib"
fi

echo "▸ Building Swift ($CONFIG)"
swift build -c "$CONFIG"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"

echo "▸ Assembling app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH/Strata" "$APP/Contents/MacOS/Strata"
cp Support/Info.plist "$APP/Contents/Info.plist"
if [[ -f "$SHADER_DIR/default.metallib" ]]; then
    cp "$SHADER_DIR/default.metallib" "$APP/Contents/Resources/default.metallib"
fi
for bundle in "$BIN_PATH"/*.bundle; do
    [[ -e "$bundle" ]] && cp -R "$bundle" "$APP/Contents/Resources/"
done
if [[ -f "Support/AppIcon.icns" ]]; then
    cp "Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

echo "▸ Signing (ad-hoc, for local use only)"
xattr -cr "$APP" 2>/dev/null || true
codesign --force --deep --sign - --identifier studio.strata.wallpapers "$APP"
if codesign --verify --deep --strict "$APP"; then
    echo "  signature valid, sealed resources verified"
else
    echo "  signature check FAILED" >&2
    exit 1
fi

echo "▸ Built $APP"
echo "  Notarization needs a paid Apple Developer account. It is not required to"
echo "  run this app on your own Mac. If you copy it to another Mac and macOS"
echo "  blocks it, right-click the app and choose Open, or run:"
echo "    xattr -dr com.apple.quarantine \"$APP\""

if [[ "${1:-}" == "run" ]]; then
    open "$APP"
fi
