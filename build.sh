#!/bin/bash
# Builds Hours.app. There is no Xcode on this machine, so the bundle is
# assembled by hand around the SwiftPM binary.
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
SCRATCH="${SCRATCH_PATH:-${TMPDIR:-/tmp}/hours-build}"
APP="build/Hours.app"

echo "→ swift build -c $CONFIG (scratch: $SCRATCH)"
swift build -c "$CONFIG" --scratch-path "$SCRATCH"

BIN="$SCRATCH/$CONFIG/Hours"
[ -f "$BIN" ] || { echo "binary not found at $BIN"; exit 1; }

echo "→ assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Hours"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "→ ad-hoc signing"
codesign --force --sign - "$APP" 2>&1 | sed 's/^/   /'

echo
echo "Built $(pwd)/$APP"
echo "Run it with:  open '$(pwd)/$APP'"
