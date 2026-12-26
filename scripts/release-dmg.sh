#!/usr/bin/env bash
set -euo pipefail

# Build, Developer-ID sign (inside-out with Hardened Runtime for Sparkle 2), notarize, staple,
# and pack a distributable Peril.dmg (plus optional Sparkle EdDSA signature for appcast.xml).
#
# Prerequisites (one-time after Apple Developer Program approval):
#   1. Install a "Developer ID Application" certificate in Xcode -> Settings -> Accounts -> Manage Certificates.
#   2. Store notarytool credentials once:
#        xcrun notarytool store-credentials "peril-notary" \
#          --apple-id "you@example.com" \
#          --team-id "YOUR_TEAM_ID" \
#          --password "xxxx-xxxx-xxxx-xxxx"
#   3. Generate your Sparkle EdDSA signing key once (stores private key in macOS Keychain, prints SUPublicEDKey):
#        $(find .build/artifacts -name generate_keys | head -n 1)
#
# Usage:
#   APP_VERSION="1.0.0" APP_BUILD="1" \
#   SPARKLE_PUBLIC_ED_KEY="YOUR_BASE64_PUBLIC_KEY" \
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="peril-notary" \
#     ./scripts/release-dmg.sh --universal
#
# Optional flags:
#   --universal   Build a Universal 2 (arm64 + x86_64) binary instead of native arch only
#   --skip-notary Build & sign DMG without submitting to Apple notarytool (for local testing)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/Peril.app"
DMG_PATH="$DIST_DIR/Peril.dmg"
STAGE_DIR="$DIST_DIR/dmg-stage"
ENTITLEMENTS="$ROOT_DIR/scripts/entitlements.plist"

UNIVERSAL=false
SKIP_NOTARY=false
SKIP_BUILD=false
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
    --skip-notary) SKIP_NOTARY=true ;;
    --skip-build) SKIP_BUILD=true ;;
    -h|--help)
      sed -n '3,26p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

KEYCHAIN_ARGS=()
NOTARY_KEYCHAIN_ARGS=()
if [[ -n "${KEYCHAIN_PATH:-}" ]]; then
  KEYCHAIN_ARGS=(--keychain "$KEYCHAIN_PATH")
  NOTARY_KEYCHAIN_ARGS=(--keychain "$KEYCHAIN_PATH")
fi

# Auto-detect Developer ID Application identity if not explicitly set
if [[ -z "${DEVELOPER_ID:-}" ]]; then
  if [[ -n "${KEYCHAIN_PATH:-}" ]]; then
    DEVELOPER_ID="$(security find-identity -v -p codesigning "$KEYCHAIN_PATH" | grep "Developer ID Application:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  else
    DEVELOPER_ID="$(security find-identity -v -p codesigning | grep "Developer ID Application:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  fi
fi

if [[ -z "${DEVELOPER_ID:-}" ]]; then
  echo "Error: No 'Developer ID Application' signing certificate found in Keychain." >&2
  echo "Enroll at https://developer.apple.com/programs/enroll/ and create a Developer ID Application cert in Xcode -> Settings -> Accounts." >&2
  exit 1
fi

NOTARY_PROFILE="${NOTARY_PROFILE:-peril-notary}"
echo "==> Signing identity: $DEVELOPER_ID"

cd "$ROOT_DIR"

if [[ "$SKIP_BUILD" == true ]]; then
  echo "==> Reusing pre-built app bundle at $APP_DIR (--skip-build)..."
  if [[ ! -d "$APP_DIR" ]]; then
    echo "Error: $APP_DIR not found for --skip-build." >&2
    exit 1
  fi
elif [[ "$UNIVERSAL" == true ]]; then
  echo "==> Building Universal 2 (arm64 + x86_64) release binary..."
  swift build -c release --disable-keychain --arch arm64 ${SWIFT_BUILD_FLAGS:-}
  ARM64_BIN_DIR="$(swift build -c release --disable-keychain --arch arm64 --show-bin-path ${SWIFT_BUILD_FLAGS:-})"
  ARM64_BIN="$ARM64_BIN_DIR/Peril"

  swift build -c release --disable-keychain --arch x86_64 ${SWIFT_BUILD_FLAGS:-}
  X86_BIN_DIR="$(swift build -c release --disable-keychain --arch x86_64 --show-bin-path ${SWIFT_BUILD_FLAGS:-})"
  X86_BIN="$X86_BIN_DIR/Peril"

  if [[ ! -f "$ARM64_BIN" || ! -f "$X86_BIN" ]]; then
    echo "Error: Missing architecture slice(s): arm64=$ARM64_BIN x86_64=$X86_BIN" >&2
    exit 1
  fi
  mkdir -p "$DIST_DIR"
  UNI_BIN="$DIST_DIR/Peril-universal"
  lipo -create "$ARM64_BIN" "$X86_BIN" -output "$UNI_BIN"
  lipo -info "$UNI_BIN"
  PERIL_BIN_PATH="$UNI_BIN" PERIL_RESOURCE_BIN_DIR="$ARM64_BIN_DIR" "$ROOT_DIR/scripts/build-app.sh"
  rm -f "$UNI_BIN"
else
  echo "==> Building native release app bundle..."
  "$ROOT_DIR/scripts/build-app.sh"
fi

echo "==> Signing embedded frameworks and Peril.app inside-out (Hardened Runtime)..."
SPK_FW="$APP_DIR/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPK_FW" ]]; then
  SPK="$SPK_FW/Versions/B"
  if [[ -d "$SPK/XPCServices/Installer.xpc" ]]; then
    codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$SPK/XPCServices/Installer.xpc"
  fi
  if [[ -d "$SPK/XPCServices/Downloader.xpc" ]]; then
    codesign --force --options runtime --timestamp --preserve-metadata=entitlements ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$SPK/XPCServices/Downloader.xpc"
  fi
  if [[ -d "$SPK/Updater.app" ]]; then
    codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$SPK/Updater.app"
  fi
  if [[ -f "$SPK/Autoupdate" ]]; then
    codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$SPK/Autoupdate"
  fi
  codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$SPK_FW"
fi

WEBRTC_FW="$APP_DIR/Contents/Frameworks/WebRTC.framework"
if [[ -d "$WEBRTC_FW" ]]; then
  codesign --force --options runtime --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$WEBRTC_FW"
fi

codesign --force --options runtime --timestamp \
  --entitlements "$ENTITLEMENTS" \
  ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} \
  --sign "$DEVELOPER_ID" \
  "$APP_DIR"

echo "==> Verifying app signature..."
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "==> Creating $DMG_PATH..."
rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"
ditto "$APP_DIR" "$STAGE_DIR/Peril.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
  -volname "PERIL!" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"

echo "==> Signing $DMG_PATH..."
codesign --force --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$DMG_PATH"

if [[ "$SKIP_NOTARY" == false ]]; then
  echo "==> Submitting $DMG_PATH to Apple notarization service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" ${NOTARY_KEYCHAIN_ARGS[@]+"${NOTARY_KEYCHAIN_ARGS[@]}"} --wait

  echo "==> Stapling notarization ticket to $DMG_PATH and $APP_DIR..."
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
  xcrun stapler staple "$APP_DIR" || true
  xcrun stapler validate "$APP_DIR" || true

  echo "==> Gatekeeper assessment:"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG_PATH" || true
  spctl --assess --type execute --verbose=2 "$APP_DIR" || true
else
  echo "==> Skipped notarization (--skip-notary)."
fi

SIGN_UPDATE="$(find "$ROOT_DIR/.build/artifacts" -type f -path "*/bin/sign_update" 2>/dev/null | head -n 1 || true)"
if [[ -n "$SIGN_UPDATE" && -x "$SIGN_UPDATE" ]]; then
  echo "==> Sparkle EdDSA signature for site/public/appcast.xml:"
  DMG_LENGTH="$(stat -f%z "$DMG_PATH")"
  ED_SIG=""
  if [[ -n "${SPARKLE_PRIVATE_ED_KEY:-}" ]]; then
    ED_SIG="$(printf '%s' "$SPARKLE_PRIVATE_ED_KEY" | "$SIGN_UPDATE" --ed-key-file - -p "$DMG_PATH")"
  else
    ED_SIG="$("$SIGN_UPDATE" -p "$DMG_PATH" || true)"
  fi
  if [[ -n "$ED_SIG" ]]; then
    echo "sparkle:edSignature=\"${ED_SIG}\" length=\"${DMG_LENGTH}\""
    cat > "$DIST_DIR/sparkle-signature.env" << EOF
SPARKLE_ED_SIGNATURE=${ED_SIG}
SPARKLE_DMG_LENGTH=${DMG_LENGTH}
EOF
  fi
fi

echo ""
echo "Release DMG ready: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
echo "Next steps:"
echo "  1. Upload to GitHub Releases: gh release create v${APP_VERSION:-1.0.0} \"$DMG_PATH\" --title \"PERIL! v${APP_VERSION:-1.0.0}\""
echo "  2. Update site/public/appcast.xml with the enclosure URL + Sparkle EdDSA signature above and run: (cd site && wrangler deploy)"
