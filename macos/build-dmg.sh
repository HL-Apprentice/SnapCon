#!/usr/bin/env bash
# Build a macOS DMG that contains the SnapCon executable and the Printers
# menu-bar helper. Must run on macOS. Does not publish a GitHub Release.
#
# Usage:
#   macos/build-dmg.sh
#   SNAPCON_BIN=dist/SnapCon-macOS-AppleSilicon macos/build-dmg.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
STAGE="$DIST/dmg-stage"
ARCH="$(uname -m)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "A macOS DMG can be produced only on macOS (hdiutil, swiftc, and a native SnapCon binary)." >&2
  exit 1
fi

mkdir -p "$DIST"
bash "$ROOT/macos/build-printers-menu.sh" "$DIST"

if [[ -n "${SNAPCON_BIN:-}" ]]; then
  BIN="$SNAPCON_BIN"
  if [[ "$BIN" != /* ]]; then BIN="$ROOT/$BIN"; fi
elif [[ "$ARCH" == "arm64" ]]; then
  BIN="$DIST/SnapCon-macOS-AppleSilicon"
  if [[ ! -x "$BIN" ]]; then
    (cd "$ROOT" && npx @yao-pkg/pkg . --targets node22-macos-arm64 --output "$BIN")
  fi
else
  BIN="$DIST/SnapCon-macOS-Intel"
  if [[ ! -x "$BIN" ]]; then
    (cd "$ROOT" && npx @yao-pkg/pkg . --targets node22-macos-x64 --output "$BIN")
  fi
fi

if [[ ! -e "$BIN" ]]; then
  echo "SnapCon macOS binary not found at $BIN" >&2
  exit 1
fi

rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$BIN" "$STAGE/SnapCon"
chmod +x "$STAGE/SnapCon"
cp -R "$DIST/SnapCon Printers.app" "$STAGE/SnapCon Printers.app"
cat > "$STAGE/README.txt" <<'EOF'
SnapCon for macOS

1. Copy SnapCon and SnapCon Printers.app into a folder of their own.
2. Right-click SnapCon, then Open, the first time (the build is ad-hoc signed, not notarized).
3. SnapCon starts the dashboard and the Printers menu-bar item.
4. Hover Printers in the menu bar to see every printer card.
   Move the pointer away to close the panel.

The menu helper talks only to SnapCon on this Mac (127.0.0.1).
It does not pause, cancel, start, or upload prints.
EOF

DMG_NAME="SnapCon-macOS-${ARCH}.dmg"
if [[ "$ARCH" == "arm64" ]]; then
  DMG_NAME="SnapCon-macOS-AppleSilicon.dmg"
elif [[ "$ARCH" == "x86_64" ]]; then
  DMG_NAME="SnapCon-macOS-Intel.dmg"
fi
DMG="$DIST/$DMG_NAME"
rm -f "$DMG"
hdiutil create -volname "SnapCon" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
echo "Built $DMG"
