#!/bin/bash
#
# notarize.sh — archive, Developer ID sign, notarize, and staple LUMORA.
#
# Required environment:
#   TEAM_ID          Apple Developer team identifier
#   SIGN_IDENTITY    "Developer ID Application: Name (TEAMID)"
#   NOTARY_PROFILE   notarytool keychain profile (see docs/BUILD.md)
#
# Optional:
#   DEVELOPER_DIR    path to Xcode's Developer directory
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

: "${TEAM_ID:?set TEAM_ID to your Apple Developer team identifier}"
: "${SIGN_IDENTITY:?set SIGN_IDENTITY to your Developer ID Application certificate}"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"

ARCHIVE="$ROOT/build/LUMORA.xcarchive"
EXPORT="$ROOT/build/export"
OPTIONS="$ROOT/build/ExportOptions.plist"
ZIP="$ROOT/build/LUMORA.zip"

mkdir -p "$ROOT/build"
rm -rf "$ARCHIVE" "$EXPORT" "$ZIP"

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

echo "==> Archiving"
xcodebuild archive \
    -project LUMORA.xcodeproj \
    -scheme LUMORA \
    -configuration Release \
    -archivePath "$ARCHIVE" \
    -destination "generic/platform=macOS" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
    CODE_SIGN_STYLE=Manual \
    ENABLE_HARDENED_RUNTIME=YES

echo "==> Exporting"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$EXPORT" \
    -exportOptionsPlist "$OPTIONS"

APP="$EXPORT/LUMORA.app"
if [[ ! -d "$APP" ]]; then
    echo "error: expected $APP" >&2
    exit 1
fi

echo "==> Submitting for notarization"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait

echo "==> Stapling"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> Gatekeeper assessment"
spctl --assess --type execute --verbose=4 "$APP"

echo
echo "Notarized: $APP"
echo "Distribute the app (not the zip used for submission) in a signed disk image or zip."
