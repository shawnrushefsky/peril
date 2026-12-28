#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${PERIL_APP_DIR:-$ROOT_DIR/dist/Peril.app}"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"

APP_VERSION="${APP_VERSION:-1.0.0}"
APP_BUILD="${APP_BUILD:-1}"
SIGN_IDENTITY="${PERIL_SIGN_IDENTITY:--}"
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-https://whatisperil.tv/appcast.xml}"
LOCAL_PLAYTEST_XML=""
if [[ "${PERIL_LOCAL_PLAYTEST:-0}" == "1" ]]; then
  SPARKLE_FEED_URL=""
  LOCAL_PLAYTEST_XML=$'    <key>PerilLocalPlaytest</key>
    <true/>'
fi
SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-9n+MuAco9DnmNjwJmz7wjdcVfMHOALPdIJoQVCJNu6c=}"

echo "Building Peril (release)..."
cd "$ROOT_DIR"
if [[ -n "${PERIL_BIN_PATH:-}" ]]; then
  BIN_PATH="$PERIL_BIN_PATH"
  echo "Using prebuilt binary: $BIN_PATH"
else
  swift build -c release --disable-keychain ${SWIFT_BUILD_FLAGS:-}
  BIN_PATH="$ROOT_DIR/.build/release/Peril"
fi
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Built binary not found at $BIN_PATH"
  exit 1
fi

echo "Packaging $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"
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
BUNDLE_SEARCH_DIRS=()
if [[ -n "${PERIL_RESOURCE_BIN_DIR:-}" ]]; then
  BUNDLE_SEARCH_DIRS+=("$PERIL_RESOURCE_BIN_DIR")
fi
BUNDLE_SEARCH_DIRS+=(
  "$ROOT_DIR/.build/release"
  "$ROOT_DIR/.build/arm64-apple-macosx/release"
  "$ROOT_DIR/.build/x86_64-apple-macosx/release"
)
for bdir in "${BUNDLE_SEARCH_DIRS[@]}"; do
  for b in "$bdir"/*.bundle; do
    if [[ -d "$b" ]]; then
      bname="$(basename "$b")"
      if [[ ! -d "$RESOURCES_DIR/$bname" ]]; then
        cp -R "$b" "$RESOURCES_DIR/"
      fi
    fi
  done
done

RESOURCE_BUNDLE="$RESOURCES_DIR/Peril_PerilApp.bundle"
for file in Fraunces.ttf Fraunces-OFL.txt; do
  if [[ ! -s "$RESOURCE_BUNDLE/$file" && ! -s "$RESOURCE_BUNDLE/Contents/Resources/$file" ]]; then
    echo "Error: missing $file in the packaged resource bundle." >&2
    exit 1
  fi
done

# Embed Sparkle.framework (preserving symlinks via `ditto`) and ensure @executable_path/../Frameworks rpath
SPARKLE_FW=""
for candidate in \
  "$ROOT_DIR/.build/release/Sparkle.framework" \
  "$ROOT_DIR/.build/arm64-apple-macosx/release/Sparkle.framework" \
  "$ROOT_DIR/.build/x86_64-apple-macosx/release/Sparkle.framework"
do
  if [[ -d "$candidate" ]]; then
    SPARKLE_FW="$candidate"
    break
  fi
done
if [[ -z "$SPARKLE_FW" ]]; then
  SPARKLE_FW="$(find "$ROOT_DIR/.build/artifacts" -type d -path "*/Sparkle.xcframework/macos-*/Sparkle.framework" 2>/dev/null | head -n 1 || true)"
fi
if [[ -n "$SPARKLE_FW" && -d "$SPARKLE_FW" ]]; then
  ditto "$SPARKLE_FW" "$FRAMEWORKS_DIR/Sparkle.framework"
  if ! otool -l "$MACOS_DIR/Peril" | grep -F "@executable_path/../Frameworks" >/dev/null; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/Peril"
  fi
else
  echo "Warning: Sparkle.framework not found under .build/ — Peril may fail to launch if linked dynamically." >&2
fi

# Embed WebRTC.framework (for Direct-LAN P2P WebRTC DataChannel) via `ditto`
WEBRTC_FW=""
for candidate in \
  "$ROOT_DIR/.build/release/WebRTC.framework" \
  "$ROOT_DIR/.build/arm64-apple-macosx/release/WebRTC.framework" \
  "$ROOT_DIR/.build/x86_64-apple-macosx/release/WebRTC.framework"
do
  if [[ -d "$candidate" ]]; then
    WEBRTC_FW="$candidate"
    break
  fi
done
if [[ -z "$WEBRTC_FW" ]]; then
  WEBRTC_FW="$(find "$ROOT_DIR/.build/artifacts" -type d -path "*/WebRTC.xcframework/macos-*/WebRTC.framework" 2>/dev/null | head -n 1 || true)"
fi
if [[ -n "$WEBRTC_FW" && -d "$WEBRTC_FW" ]]; then
  ditto "$WEBRTC_FW" "$FRAMEWORKS_DIR/WebRTC.framework"
  if ! otool -l "$MACOS_DIR/Peril" | grep -F "@executable_path/../Frameworks" >/dev/null; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/Peril"
  fi
else
  echo "Warning: WebRTC.framework not found under .build/ — Peril may fail to launch if linked dynamically." >&2
fi

SPARKLE_KEY_XML=""
if [[ -n "$SPARKLE_PUBLIC_ED_KEY" ]]; then
  SPARKLE_KEY_XML="    <key>SUPublicEDKey</key>
    <string>${SPARKLE_PUBLIC_ED_KEY}</string>"
fi

cat > "$CONTENTS_DIR/Info.plist" << EOF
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
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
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
    <key>SUFeedURL</key>
    <string>${SPARKLE_FEED_URL}</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
${SPARKLE_KEY_XML}
${LOCAL_PLAYTEST_XML}
</dict>
</plist>
EOF

# Sign inside-out so Sparkle's nested XPC services & Updater.app verify cleanly.
# Local playtests can supply the release team's Developer ID to retain macOS permissions across builds.
if [[ -d "$FRAMEWORKS_DIR/Sparkle.framework" ]]; then
  SPK="$FRAMEWORKS_DIR/Sparkle.framework/Versions/B"
  [[ -d "$SPK/XPCServices/Installer.xpc" ]] && codesign --force --sign "$SIGN_IDENTITY" "$SPK/XPCServices/Installer.xpc"
  [[ -d "$SPK/XPCServices/Downloader.xpc" ]] && codesign --force --sign "$SIGN_IDENTITY" "$SPK/XPCServices/Downloader.xpc"
  [[ -d "$SPK/Updater.app" ]] && codesign --force --sign "$SIGN_IDENTITY" "$SPK/Updater.app"
  [[ -f "$SPK/Autoupdate" ]] && codesign --force --sign "$SIGN_IDENTITY" "$SPK/Autoupdate"
  codesign --force --sign "$SIGN_IDENTITY" "$FRAMEWORKS_DIR/Sparkle.framework"
fi
if [[ -d "$FRAMEWORKS_DIR/WebRTC.framework" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" "$FRAMEWORKS_DIR/WebRTC.framework"
fi
codesign --force --sign "$SIGN_IDENTITY" "$APP_DIR"

echo "Done! Launch with: open \"$APP_DIR\""
