#!/bin/bash
#
# notarize.sh — build, Developer ID sign, notarize, staple, verify, and package
# LUMORA for public distribution.
#
# Required environment (one identity and one notarization method):
#   APPLE_TEAM_ID                      Apple Developer team identifier
#   DEVELOPER_ID_APPLICATION           Full identity, for example:
#                                      "Developer ID Application: Name (TEAMID)"
#
#   NOTARY_PROFILE                     notarytool keychain profile
#   --- or ---
#   APPLE_ID                           Apple ID for notarytool
#   APPLE_APP_SPECIFIC_PASSWORD        App-specific password for that Apple ID
#
# Optional:
#   VERSION                            Marketing version override (defaults to
#                                      MARKETING_VERSION in the Xcode project)
#   BUILD_NUMBER                       CFBundleVersion override
#   ARCHS                              Defaults to "arm64 x86_64"
#   DEVELOPER_DIR                      Xcode Developer directory
#
# The script does not contain credentials and never prints passwords.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

log()  { printf '==> %s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

TEAM_ID="${APPLE_TEAM_ID:-${TEAM_ID:-}}"
SIGN_IDENTITY="${DEVELOPER_ID_APPLICATION:-${SIGN_IDENTITY:-}}"
APPLE_ID="${APPLE_ID:-}"
APPLE_PASSWORD="${APPLE_APP_SPECIFIC_PASSWORD:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
VERSION="${VERSION:-}"
BUILD_NUMBER="${BUILD_NUMBER:-}"
ARCHS="${ARCHS:-arm64 x86_64}"

[[ -n "$TEAM_ID" ]] || fail "set APPLE_TEAM_ID (or TEAM_ID) to your Apple Developer team identifier"
[[ -n "$SIGN_IDENTITY" ]] || fail "set DEVELOPER_ID_APPLICATION (or SIGN_IDENTITY) to the full Developer ID identity"

if [[ -z "$NOTARY_PROFILE" ]]; then
    [[ -n "$APPLE_ID" ]] || fail "set NOTARY_PROFILE, or set APPLE_ID and APPLE_APP_SPECIFIC_PASSWORD"
    [[ -n "$APPLE_PASSWORD" ]] || fail "set NOTARY_PROFILE, or set APPLE_ID and APPLE_APP_SPECIFIC_PASSWORD"
fi

if ! security find-identity -v -p codesigning | grep -Fq -- "$SIGN_IDENTITY"; then
    fail "Developer ID identity not found in the keychain: $SIGN_IDENTITY"
fi

if [[ -z "$VERSION" ]]; then
    VERSION="$(
        xcodebuild \
            -project LUMORA.xcodeproj \
            -scheme LUMORA \
            -configuration Release \
            -showBuildSettings 2>/dev/null \
        | awk -F' = ' '/^[[:space:]]*MARKETING_VERSION = / { print $2; exit }'
    )"
fi
[[ -n "$VERSION" ]] || fail "could not determine MARKETING_VERSION; set VERSION"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || fail "invalid VERSION: $VERSION"

if [[ -z "$BUILD_NUMBER" ]]; then
    BUILD_NUMBER="$(
        xcodebuild \
            -project LUMORA.xcodeproj \
            -scheme LUMORA \
            -configuration Release \
            -showBuildSettings 2>/dev/null \
        | awk -F' = ' '/^[[:space:]]*CURRENT_PROJECT_VERSION = / { print $2; exit }'
    )"
fi
[[ -n "$BUILD_NUMBER" ]] || BUILD_NUMBER="1"

ARCHIVE="$ROOT/build/LUMORA.xcarchive"
EXPORT="$ROOT/build/export"
OPTIONS="$ROOT/build/ExportOptions.plist"
APP="$EXPORT/LUMORA.app"
PRE_NOTARY_ZIP="$ROOT/build/LUMORA-notarization.zip"

log "Preparing clean build directories"
rm -rf "$ARCHIVE" "$EXPORT" "$PRE_NOTARY_ZIP"
mkdir -p "$ROOT/build" "$EXPORT"

cat > "$OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>$TEAM_ID</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>Developer ID Application</string>
    <key>destination</key>
    <string>export</string>
</dict>
</plist>
PLIST

log "Archiving signed Release build (version $VERSION, build $BUILD_NUMBER)"
xcodebuild archive \
    -project LUMORA.xcodeproj \
    -scheme LUMORA \
    -configuration Release \
    -archivePath "$ARCHIVE" \
    -destination "generic/platform=macOS" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    CODE_SIGN_IDENTITY="Developer ID Application" \
    CODE_SIGN_STYLE=Manual \
    ENABLE_HARDENED_RUNTIME=YES \
    OTHER_CODE_SIGN_FLAGS="--timestamp" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    ARCHS="$ARCHS" \
    ONLY_ACTIVE_ARCH=NO

log "Exporting Developer ID app"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$EXPORT" \
    -exportOptionsPlist "$OPTIONS"

[[ -d "$APP" ]] || fail "expected app at $APP"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" == "com.lumora.mac" ]] \
    || fail "unexpected bundle identifier in exported app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" == "$VERSION" ]] \
    || fail "exported app version does not match $VERSION"

log "Verifying signature, hardened runtime, and architecture"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv --verbose=4 "$APP" 2>&1 | grep -Fq "Authority=Developer ID Application" \
    || fail "app is not signed by a Developer ID Application certificate"
if codesign -dv --verbose=4 "$APP" 2>&1 | grep -q "flags=.*adhoc"; then
    fail "app is ad-hoc signed; public releases require a Developer ID"
fi
codesign -dv --verbose=4 "$APP" 2>&1 | grep -Fq "(runtime)" \
    || fail "hardened runtime is not enabled on the exported app"
ARCH_INFO="$(/usr/bin/lipo -info "$APP/Contents/MacOS/LUMORA")"
for arch in $ARCHS; do
    [[ "$ARCH_INFO" == *"$arch"* ]] || fail "missing $arch slice: $ARCH_INFO"
done

log "Creating pre-notarization archive"
/usr/bin/ditto -c -k --keepParent "$APP" "$PRE_NOTARY_ZIP"

NOTARY_ARGS=()
if [[ -n "$NOTARY_PROFILE" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
else
    NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$APPLE_PASSWORD")
fi

log "Submitting to Apple notary service"
set +e
SUBMIT_JSON="$(xcrun notarytool submit "$PRE_NOTARY_ZIP" "${NOTARY_ARGS[@]}" --wait --output-format json)"
SUBMIT_EXIT=$?
set -e
printf '%s\n' "$SUBMIT_JSON"

SUBMISSION_ID="$(printf '%s' "$SUBMIT_JSON" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id", ""))' 2>/dev/null || true)"
NOTARY_STATUS="$(printf '%s' "$SUBMIT_JSON" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status", ""))' 2>/dev/null || true)"
[[ -n "$SUBMISSION_ID" ]] || fail "could not parse notarization submission id"
if [[ "$SUBMIT_EXIT" -ne 0 ]]; then
    xcrun notarytool log "$SUBMISSION_ID" "${NOTARY_ARGS[@]}" || true
    fail "notarytool submit failed with exit $SUBMIT_EXIT"
fi
if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    xcrun notarytool log "$SUBMISSION_ID" "${NOTARY_ARGS[@]}" || true
    fail "notarization was not accepted (status: ${NOTARY_STATUS:-unknown})"
fi

log "Stapling and validating notarization ticket"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

log "Gatekeeper assessment"
spctl --assess --type execute --verbose=4 "$APP"

log "Packaging Homebrew artifact"
REQUIRE_DEVELOPER_ID=1 "$ROOT/scripts/package-app-for-homebrew.sh" "$APP" "$ROOT/dist"

SHA256="$(awk '{ print $1 }' "$ROOT/dist/LUMORA.zip.sha256")"

echo
echo "Signed, notarized, stapled, and packaged:"
echo "  App:      $APP"
echo "  Archive:  $ROOT/dist/LUMORA.zip"
echo "  SHA-256:  $SHA256"
echo "  Version:  $VERSION ($BUILD_NUMBER)"
