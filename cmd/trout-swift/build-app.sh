#!/bin/bash
# Build a self-contained Trout.app bundle for macOS.
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP="dist/Trout.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Trout" "$APP/Contents/MacOS/Trout"

if [ -f "AppIcon.icns" ]; then
    cp "AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Bundle the local voice sidecar when it has been built. The app also finds
# trout-voice via TROUT_VOICE_BIN, PATH, or a source checkout, but bundling it
# keeps the .app portable.
VOICE_BIN="../../voice/.build/release/trout-voice"
if [ -x "$VOICE_BIN" ]; then
    cp "$VOICE_BIN" "$APP/Contents/MacOS/trout-voice"
    if [ -d "../../voice/.build/release/FluidAudio_LuxTtsG2pResources.bundle" ]; then
        cp -R "../../voice/.build/release/FluidAudio_LuxTtsG2pResources.bundle" "$APP/Contents/MacOS/"
    fi
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Trout</string>
    <key>CFBundleDisplayName</key>
    <string>Trout</string>
    <key>CFBundleIdentifier</key>
    <string>com.psipheron.trout</string>
    <key>CFBundleExecutable</key>
    <string>Trout</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Trout uses the microphone for on-device voice dictation through its local trout-voice helper.</string>
    <key>NSHumanReadableCopyright</key>
    <string>Trout</string>
</dict>
</plist>
PLIST

echo "Built $APP"
