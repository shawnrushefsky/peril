#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/dist/Peril.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building Peril (release)..."
cd "$ROOT_DIR"
swift build -c release ${SWIFT_BUILD_FLAGS:-}

BIN_PATH="$ROOT_DIR/.build/release/Peril"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Built binary not found at $BIN_PATH"
  exit 1
fi

echo "Packaging $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/Peril"
chmod +x "$MACOS_DIR/Peril"

# Bundle pre-translated offline trivia bank, app icon, & any SwiftPM resource bundles
if [[ -f "$ROOT_DIR/Sources/PerilApp/Resources/bundled_trivia_bank.json" ]]; then
  cp "$ROOT_DIR/Sources/PerilApp/Resources/bundled_trivia_bank.json" "$RESOURCES_DIR/bundled_trivia_bank.json"
fi
if [[ -f "$ROOT_DIR/Sources/PerilApp/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Sources/PerilApp/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
if [[ -f "$ROOT_DIR/Sources/PerilApp/Resources/app_icon_180.png" ]]; then
  cp "$ROOT_DIR/Sources/PerilApp/Resources/app_icon_180.png" "$RESOURCES_DIR/app_icon_180.png"
fi
for b in "$ROOT_DIR"/.build/release/*.bundle; do
  if [[ -d "$b" ]]; then
    cp -R "$b" "$RESOURCES_DIR/"
  fi
done

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Peril</string>
    <key>CFBundleIdentifier</key>
    <string>com.peril.trivia.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Peril</string>
    <key>CFBundleDisplayName</key>
    <string>PERIL!</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Peril runs a local Wi-Fi server so couch players can connect with their phones as buzzers and microphones.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Peril uses your Mac microphone when you speak a custom trivia board prompt directly in the host console.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Peril can optionally use macOS on-device speech recognition to transcribe player voice answers locally.</string>
</dict>
</plist>
EOF

# Ad-hoc sign so macOS Gatekeeper / local network permissions behave cleanly
codesign --force --deep --sign - "$APP_DIR" 2>/dev/null || true

echo "Done! Launch with: open \"$APP_DIR\""
