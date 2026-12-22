#!/usr/bin/env bash
# Builds a signed, notarized DMG of Takt for a GitHub release.
#
# Needs:
#   - a "Developer ID Application" certificate in your keychain
#   - DEVELOPMENT_TEAM set in Config/Local.xcconfig
#   - a notarytool keychain profile, created once with:
#       xcrun notarytool store-credentials takt-notary --apple-id YOU --team-id TEAMID
#
# Usage: scripts/release.sh 0.2.0 [notary-profile]
#
# There is no in-app updater: the app stays network-free. "Check for updates"
# opens the GitHub Releases page in the browser.
set -euo pipefail

VERSION="${1:?Version, e.g. 0.2.0}"
PROFILE="${2:-takt-notary}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release/$VERSION"
ARCHIVE="$OUT/Takt.xcarchive"
EXPORT="$OUT/export"
DMG="$OUT/Takt-$VERSION.dmg"

TEAM="$(awk -F= '/^DEVELOPMENT_TEAM/ {gsub(/ /, "", $2); print $2}' "$ROOT/Config/Local.xcconfig" 2>/dev/null || true)"
if [[ -z "$TEAM" || "$TEAM" == "YOUR_TEAM_ID" ]]; then
  echo "Set DEVELOPMENT_TEAM in Config/Local.xcconfig first." >&2
  exit 1
fi

rm -rf "$OUT"
mkdir -p "$OUT"
cd "$ROOT"

echo "==> Generating project"
xcodegen generate

echo "==> Archiving $VERSION"
xcodebuild -project Takt.xcodeproj -scheme Takt -configuration Release \
  -archivePath "$ARCHIVE" \
  MARKETING_VERSION="$VERSION" \
  archive

echo "==> Exporting with Developer ID"
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -exportPath "$EXPORT"

APP="$EXPORT/Takt.app"

echo "==> Verifying isolation"
"$ROOT/scripts/verify-isolation.sh" "$APP"

echo "==> Building DMG"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Takt $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
codesign --sign "Developer ID Application" --timestamp "$DMG"

echo "==> Notarizing (this takes a few minutes)"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "==> Done"
shasum -a 256 "$DMG"
echo "Upload $DMG to a new GitHub release tagged v$VERSION."
