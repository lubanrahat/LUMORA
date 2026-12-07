#!/bin/bash
#
# build-release.sh — build an optimized LUMORA.app locally.
#
# The result is ad-hoc signed and intended for the machine that built it.
# For public distribution, use scripts/notarize.sh with a Developer ID.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

PRODUCTS="$ROOT/.build/Build/Products/Release"
DEST="$ROOT/build/export"

echo "==> Building Release"
xcodebuild \
    -project LUMORA.xcodeproj \
    -scheme LUMORA \
    -configuration Release \
    -derivedDataPath "$ROOT/.build" \
    build

if [[ ! -d "$PRODUCTS/LUMORA.app" ]]; then
    echo "error: LUMORA.app was not produced at $PRODUCTS" >&2
    exit 1
fi

echo "==> Staging app"
mkdir -p "$DEST"
rm -rf "$DEST/LUMORA.app"
ditto "$PRODUCTS/LUMORA.app" "$DEST/LUMORA.app"

echo "==> Verifying signature"
codesign --verify --deep --strict --verbose=2 "$DEST/LUMORA.app" || {
    echo "warning: the ad-hoc signature did not verify; rebuild in Xcode if this persists" >&2
}

echo
echo "Built: $DEST/LUMORA.app"
echo "Run it with: open \"$DEST/LUMORA.app\""
