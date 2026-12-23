#!/bin/bash
# Build FluidCursor.app for macOS (Apple Silicon / Intel, macOS 14+).
# Usage: mac/build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build-mac"
APP="$OUT/FluidCursor.app"
BIN="$APP/Contents/MacOS/FluidCursor"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>FluidCursor</string>
    <key>CFBundleDisplayName</key>
    <string>FluidCursor</string>
    <key>CFBundleIdentifier</key>
    <string>com.fluidcursor.mac</string>
    <key>CFBundleVersion</key>
    <string>1.5.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.5.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>FluidCursor</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

clang++ -std=c++23 -O2 -fobjc-arc -mmacosx-version-min=14.0 \
    -Wall -Wno-unused-function \
    -I"$ROOT/src" -I"$ROOT/mac" \
    "$ROOT/src/config.cpp" \
    "$ROOT/src/motion_engine.cpp" \
    "$ROOT/mac/renderer.mm" \
    "$ROOT/mac/platform.mm" \
    "$ROOT/mac/main.mm" \
    -framework Cocoa -framework Metal -framework QuartzCore \
    -framework ApplicationServices -framework Carbon \
    -o "$BIN"

# Keep the project's default config next to the build for reference.
cp -f "$ROOT/config.json" "$OUT/config.json" 2>/dev/null || true

echo "Built: $APP"
