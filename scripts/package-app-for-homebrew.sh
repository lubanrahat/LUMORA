#!/bin/bash
#
# package-app-for-homebrew.sh — create the LUMORA.zip artifact consumed by the
# Homebrew cask.
#
# Usage:
#   scripts/package-app-for-homebrew.sh <path-to-LUMORA.app> [output-directory]
#
# The archive contains exactly one top-level app bundle:
#
#   LUMORA.zip
#   └── LUMORA.app/
#
# Set REQUIRE_DEVELOPER_ID=1 to refuse ad-hoc builds. The notarization and
# release scripts set this automatically.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="${1:-}"
OUT_DIR="${2:-$ROOT/dist}"

if [[ -z "$APP_PATH" ]]; then
    echo "usage: $0 <path-to-LUMORA.app> [output-directory]" >&2
    exit 2
fi

if [[ "$APP_PATH" != /* ]]; then
    APP_PATH="$PWD/$APP_PATH"
fi
APP_PATH="${APP_PATH%/}"

if [[ "$(basename "$APP_PATH")" != "LUMORA.app" ]]; then
    echo "error: expected a bundle named LUMORA.app, got $(basename "$APP_PATH")" >&2
    exit 1
fi

if [[ ! -d "$APP_PATH/Contents" ]]; then
    echo "error: $APP_PATH is not an app bundle" >&2
    exit 1
fi

PLIST="$APP_PATH/Contents/Info.plist"
if [[ ! -f "$PLIST" ]]; then
    echo "error: missing $PLIST" >&2
    exit 1
fi

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
BUNDLE_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$PLIST")"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")"

if [[ "$BUNDLE_ID" != "com.lumora.mac" ]]; then
    echo "error: unexpected bundle identifier '$BUNDLE_ID' (expected com.lumora.mac)" >&2
    exit 1
fi

if [[ "$BUNDLE_NAME" != "LUMORA" ]]; then
    echo "error: unexpected CFBundleName '$BUNDLE_NAME' (expected LUMORA)" >&2
    exit 1
fi

if [[ "$EXECUTABLE" != "LUMORA" ]]; then
    echo "error: unexpected CFBundleExecutable '$EXECUTABLE' (expected LUMORA)" >&2
    exit 1
fi

if [[ ! -x "$APP_PATH/Contents/MacOS/$EXECUTABLE" ]]; then
    echo "error: missing executable $APP_PATH/Contents/MacOS/$EXECUTABLE" >&2
    exit 1
fi

if ! codesign --verify --deep --strict --verbose=2 "$APP_PATH" >/dev/null 2>&1; then
    echo "error: $APP_PATH does not have a valid code signature" >&2
    exit 1
fi

if [[ "${REQUIRE_DEVELOPER_ID:-0}" == "1" ]]; then
    if ! codesign -dv --verbose=4 "$APP_PATH" 2>&1 | grep -Fq "Authority=Developer ID Application"; then
        echo "error: public packaging requires a Developer ID signature" >&2
        exit 1
    fi
fi

mkdir -p "$OUT_DIR"
ZIP="$OUT_DIR/LUMORA.zip"
CHECKSUM="$ZIP.sha256"

rm -f "$ZIP" "$CHECKSUM"

# ditto preserves extended attributes, resource forks, and the bundle metadata
# that Homebrew and macOS expect. --keepParent places LUMORA.app at the root.
/usr/bin/ditto -c -k --keepParent "$APP_PATH" "$ZIP"

if [[ ! -s "$ZIP" ]]; then
    echo "error: archive was not created" >&2
    exit 1
fi

# The root may contain only LUMORA.app and, when macOS stores resource forks,
# the standard __MACOSX metadata directory.
if /usr/bin/unzip -Z1 "$ZIP" | awk -F/ 'NF { print $1 }' | sort -u \
    | grep -vxE 'LUMORA\.app|__MACOSX' | grep -q .; then
    echo "error: archive contains an unexpected top-level entry" >&2
    /usr/bin/unzip -Z1 "$ZIP" | awk -F/ 'NF { print $1 }' | sort -u >&2
    exit 1
fi

if ! /usr/bin/unzip -Z1 "$ZIP" | grep -q '^LUMORA\.app/'; then
    echo "error: archive does not contain LUMORA.app at its root" >&2
    exit 1
fi

if ! /usr/bin/unzip -tq "$ZIP" >/dev/null 2>&1; then
    echo "error: archive failed integrity validation" >&2
    exit 1
fi

SHA256="$(/usr/bin/shasum -a 256 "$ZIP" | awk '{ print $1 }')"
printf '%s  %s\n' "$SHA256" "LUMORA.zip" > "$CHECKSUM"

echo "Archive:  $ZIP"
echo "SHA-256:  $SHA256"
echo "Checksum: $CHECKSUM"
