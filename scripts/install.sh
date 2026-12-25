#!/usr/bin/env bash
set -euo pipefail

# One-command build, self-sign, and install script for PERIL! on macOS 14+.
# Designed for both humans and AI coding agents.
#
# Usage:
#   ./scripts/install.sh [--test] [--open] [--no-install] [--dest /Applications/Peril.app]

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEST_APP="/Applications/Peril.app"
RUN_TESTS=false
OPEN_AFTER=false
NO_INSTALL=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --test)
      RUN_TESTS=true
      shift
      ;;
    --open)
      OPEN_AFTER=true
      shift
      ;;
    --no-install)
      NO_INSTALL=true
      shift
      ;;
    --dest)
      DEST_APP="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '3,9p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

echo "==> Checking macOS prerequisites..."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Peril is a native macOS app (macOS 14+ required)." >&2
  exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [[ "$MACOS_MAJOR" -lt 14 ]]; then
  echo "Error: macOS 14 (Sonoma) or newer is required (found $(sw_vers -productVersion))." >&2
  exit 1
fi

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
  echo "" >&2
  echo "Error: Apple Xcode Command Line Tools (Swift compiler) are not installed yet." >&2
  echo "Note: You do NOT need the full Xcode app — only the lightweight Command Line Tools." >&2
  echo "" >&2
  echo "Triggering Apple's installer dialog now (or run: xcode-select --install)..." >&2
  xcode-select --install >/dev/null 2>&1 || true
  echo "1. Click 'Install' in the macOS popup window (takes ~2-5 minutes)." >&2
  echo "2. Once it finishes, re-run: ./scripts/install.sh --test --open" >&2
  exit 2
fi

if ! swift --version >/dev/null 2>&1; then
  echo "Error: Swift failed to run. If full Xcode is installed, you may need to accept its license:" >&2
  echo "  sudo xcodebuild -license accept" >&2
  exit 1
fi

echo "    macOS $(sw_vers -productVersion) ($(uname -m)) • $(swift --version | head -n1)"

if ! command -v openssl >/dev/null 2>&1 && [[ ! -x /opt/homebrew/bin/openssl ]] && [[ ! -x /usr/local/bin/openssl ]]; then
  echo "    [warn] openssl not found; HTTPS phone mic mode needs openssl (brew install openssl)."
fi

# Auto-detect restricted/sandboxed agent terminals where user Library caches aren't writable
if [[ -z "${SWIFT_BUILD_FLAGS:-}" ]]; then
  if ! (mkdir -p "$HOME/Library/org.swift.swiftpm" && touch "$HOME/Library/org.swift.swiftpm/.peril-write-test" && rm -f "$HOME/Library/org.swift.swiftpm/.peril-write-test") 2>/dev/null; then
    echo "    Detected sandboxed terminal; redirecting SwiftPM & Clang caches to /tmp."
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/peril-clang-cache}"
    export SWIFT_BUILD_FLAGS="--disable-sandbox --cache-path /tmp/peril-spm-cache"
  fi
fi

cd "$ROOT_DIR"

if [[ "$RUN_TESTS" == "true" ]]; then
  echo "==> Running unit tests..."
  swift test --disable-keychain ${SWIFT_BUILD_FLAGS:-}
fi

echo "==> Building & ad-hoc self-signing Peril.app..."
chmod +x "$ROOT_DIR/scripts/build-app.sh"
"$ROOT_DIR/scripts/build-app.sh"

BUILT_APP="$ROOT_DIR/dist/Peril.app"
echo "==> Verifying local self-signature..."
codesign --verify --deep --strict "$BUILT_APP"

if [[ "$NO_INSTALL" == "true" ]]; then
  echo ""
  echo "Build complete (skipped install): $BUILT_APP"
  echo "Launch with: open \"$BUILT_APP\""
  exit 0
fi

# Fallback to ~/Applications if /Applications is not writable
DEST_DIR="$(dirname "$DEST_APP")"
if [[ ! -w "$DEST_DIR" ]]; then
  echo "    Note: $DEST_DIR is not writable without sudo; installing to $HOME/Applications/Peril.app instead."
  DEST_APP="$HOME/Applications/Peril.app"
  mkdir -p "$HOME/Applications"
fi

# Quit any running Peril instance before replacing the bundle
if pgrep -x "Peril" >/dev/null 2>&1; then
  echo "==> Closing running Peril instance..."
  osascript -e 'tell application "Peril" to quit' >/dev/null 2>&1 || true
  sleep 1
fi

echo "==> Installing to $DEST_APP..."
rm -rf "$DEST_APP"
ditto "$BUILT_APP" "$DEST_APP"
xattr -cr "$DEST_APP" 2>/dev/null || true

echo ""
echo "Installed PERIL! to: $DEST_APP"
echo "User settings, API keys & caches persist in: ~/Library/Application Support/Peril/"
echo "Launch with: open \"$DEST_APP\""

if [[ "$OPEN_AFTER" == "true" ]]; then
  open "$DEST_APP"
fi
