#!/usr/bin/env bash
set -euo pipefail

# Build, Developer-ID sign (Hardened Runtime), notarize, staple, and pack a distributable Peril.dmg.
#
# Prerequisites (one-time after Apple Developer Program approval):
#   1. Install a "Developer ID Application" certificate in Xcode -> Settings -> Accounts -> Manage Certificates.
#   2. Store notarytool credentials once:
#        xcrun notarytool store-credentials "peril-notary" \
#          --apple-id "you@example.com" \
#          --team-id "YOUR_TEAM_ID" \
#          --password "xxxx-xxxx-xxxx-xxxx"
#
# Usage:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="peril-notary" \
#     ./scripts/release-dmg.sh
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
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
    --skip-notary) SKIP_NOTARY=true ;;
    -h|--help)
      sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

# Auto-detect Developer ID Application identity if not explicitly set
if [[ -z "${DEVELOPER_ID:-}" ]]; then
  DEVELOPER_ID="$(security find-identity -v -p codesigning | grep "Developer ID Application:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi

if [[ -z "${DEVELOPER_ID:-}" ]]; then
  echo "Error: No 'Developer ID Application' signing certificate found in Keychain." >&2
  echo "Enroll at https://developer.apple.com/programs/enroll/ and create a Developer ID Application cert in Xcode -> Settings -> Accounts." >&2
  exit 1
fi

NOTARY_PROFILE="${NOTARY_PROFILE:-peril-notary}"
echo "==> Signing identity: $DEVELOPER_ID"

cd "$ROOT_DIR"

if [[ "$UNIVERSAL" == true ]]; then
  echo "==> Building Universal 2 (arm64 + x86_64) release binary..."
  swift build -c release --arch arm64 --arch x86_64 ${SWIFT_BUILD_FLAGS:-}
  UNI_BIN="$ROOT_DIR/.build/apple/Products/Release/Peril"
  "$ROOT_DIR/scripts/build-app.sh"
  if [[ -f "$UNI_BIN" ]]; then
    cp "$UNI_BIN" "$APP_DIR/Contents/MacOS/Peril"
    chmod +x "$APP_DIR/Contents/MacOS/Peril"
  fi
else
  echo "==> Building native release app bundle..."
  "$ROOT_DIR/scripts/build-app.sh"
fi

echo "==> Signing Peril.app with Developer ID + Hardened Runtime..."
codesign --force --deep --options runtime --timestamp \
  --entitlements "$ENTITLEMENTS" \
  --sign "$DEVELOPER_ID" \
  "$APP_DIR"

echo "==> Verifying app signature..."
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "==> Creating $DMG_PATH..."
rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"
cp -R "$APP_DIR" "$STAGE_DIR/Peril.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
  -volname "PERIL!" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"

echo "==> Signing $DMG_PATH..."
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG_PATH"

if [[ "$SKIP_NOTARY" == false ]]; then
  echo "==> Submitting $DMG_PATH to Apple notarization service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait

  echo "==> Stapling notarization ticket to $DMG_PATH..."
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"

  echo "==> Gatekeeper assessment:"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG_PATH" || true
else
  echo "==> Skipped notarization (--skip-notary)."
fi

echo ""
echo "Release DMG ready: $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
echo "Next steps:"
echo "  - Upload to GitHub Releases: gh release create v1.0.0 \"$DMG_PATH\" --title \"PERIL! v1.0.0\""
echo "  - Or host directly via Cloudflare R2 and link from https://whatisperil.tv/"
