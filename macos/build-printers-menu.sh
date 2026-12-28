#!/usr/bin/env bash
# Build the SnapCon Printers menu-bar helper as an LSUIElement .app.
# Must run on macOS with the Xcode command-line tools (swiftc, codesign).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/macos/PrintersMenu.swift"
PLIST="$ROOT/macos/Info.plist"
OUT_DIR="${1:-$ROOT/macos/dist}"
APP="$OUT_DIR/SnapCon Printers.app"
BIN="$APP/Contents/MacOS/SnapConPrinters"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "The Printers menu helper builds only on macOS." >&2
  exit 1
fi
if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc is required. Install Xcode command-line tools: xcode-select --install" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$PLIST" "$APP/Contents/Info.plist"
swiftc -O -framework AppKit -o "$BIN" "$SRC"
chmod +x "$BIN"
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$APP" >/dev/null
fi
echo "Built $APP"
