#!/usr/bin/env bash
# Builds and tests Takt without an Apple developer account, then verifies the
# isolation promises. Run it before every push: nothing runs on GitHub.
#
# The app group and keychain entitlements need a provisioning profile, which
# xcodebuild insists on even for ad-hoc signing. So this builds unsigned and
# signs ad hoc afterwards, with the entitlements from Support/.
#
# The result is for checking, not for running: macOS refuses to launch an
# ad-hoc app with these entitlements. To run Takt, set your team (see README).
#
# Usage: scripts/build-adhoc.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DERIVED="$ROOT/build/adhoc"
LOG="$DERIVED/xcodebuild.log"
APP="$DERIVED/Build/Products/Debug/Takt.app"
AGENT="$APP/Contents/Library/LoginItems/TaktAgent.app"
VISION="$AGENT/Contents/XPCServices/TaktVision.xpc"
mkdir -p "$DERIVED"

echo "==> Generating project"
xcodegen generate

echo "==> Building and testing (log: $LOG)"
if ! xcodebuild -project Takt.xcodeproj -scheme Takt -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= \
  build test > "$LOG" 2>&1; then
  grep -E "error:|✘|\*\* (BUILD|TEST)" "$LOG" >&2 || tail -50 "$LOG" >&2
  exit 1
fi
grep -E "Test run with|\*\* (BUILD|TEST)" "$LOG"

echo "==> Signing ad hoc"
sign() {
  local entitlements="$DERIVED/$(basename "$2")"
  # No team, so the identifier prefixes are empty.
  sed -E 's/\$\((Team|App)IdentifierPrefix\)//g' "$2" > "$entitlements"
  codesign --force --sign - --options runtime --entitlements "$entitlements" "$1"
}
# Debug builds may carry loose dylibs, which count as nested code.
find "$APP" -name '*.dylib' -exec codesign --force --sign - --options runtime {} \;
# Innermost first: each signature seals what is inside it.
sign "$VISION" Support/VisionService/TaktVision.entitlements
sign "$AGENT" Support/Agent/TaktAgent.entitlements
sign "$APP" Support/App/Takt.entitlements

echo "==> Verifying isolation"
scripts/verify-isolation.sh "$APP"
