#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${1:-release}"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/noAqua.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_DIR/NoAquaApp" "$APP_DIR/Contents/MacOS/noAqua"
cp "$BIN_DIR/noaqua" "$APP_DIR/Contents/Resources/noaqua"
cp "$BIN_DIR/noaqua" "$BUILD_DIR/noaqua"

chmod +x "$APP_DIR/Contents/MacOS/noAqua" "$APP_DIR/Contents/Resources/noaqua" "$BUILD_DIR/noaqua"
chmod +x "$ROOT_DIR/linux/noaqua" "$ROOT_DIR/linux/install.sh"

if [ -f /opt/X11/include/X11/Xlib.h ]; then
    clang -O2 -I/opt/X11/include -L/opt/X11/lib -Wl,-rpath,/opt/X11/lib \
        "$ROOT_DIR/linux/noaqua-x11-bridge.c" -lX11 -lXext -lXtst -lz \
        -o "$BUILD_DIR/noaqua-x11-bridge"
    cp "$BUILD_DIR/noaqua-x11-bridge" "$APP_DIR/Contents/Resources/noaqua-x11-bridge"
    chmod +x "$BUILD_DIR/noaqua-x11-bridge" "$APP_DIR/Contents/Resources/noaqua-x11-bridge"
    codesign --force --sign - "$BUILD_DIR/noaqua-x11-bridge"
    codesign --force --sign - "$APP_DIR/Contents/Resources/noaqua-x11-bridge"
fi

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>noAqua</string>
    <key>CFBundleIdentifier</key>
    <string>dev.noaqua.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>noAqua</string>
    <key>CFBundleDisplayName</key>
    <string>noAqua</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>noAqua captures selected macOS app windows so you can embed and manage them inside your WM/DE canvas.</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>noAqua uses Accessibility to forward clicks and keystrokes into embedded macOS app windows.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
codesign --force --sign - "$BUILD_DIR/noaqua"

echo "Built:"
echo "  $APP_DIR"
echo "  $BUILD_DIR/noaqua"
