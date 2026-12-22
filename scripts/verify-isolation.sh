#!/usr/bin/env bash
# Proves the isolation promises from the README against a built Takt.app:
#   - no binary carries any network entitlement
#   - every binary is sandboxed and uses the hardened runtime
#   - each binary holds exactly the entitlements it is allowed to have
#   - the bundle signature is valid
# Usage: scripts/verify-isolation.sh path/to/Takt.app
set -euo pipefail

APP="${1:?Path to Takt.app}"
AGENT="$APP/Contents/Library/LoginItems/TaktAgent.app"
VISION="$AGENT/Contents/XPCServices/TaktVision.xpc"
fail=0

# Allowed entitlement keys per binary. Anything else fails the check.
APP_ALLOWED=(
  com.apple.security.app-sandbox
  com.apple.security.application-groups
  com.apple.security.files.user-selected.read-write
  com.apple.security.files.bookmarks.app-scope
  keychain-access-groups
  com.apple.application-identifier
  com.apple.developer.team-identifier
  com.apple.security.get-task-allow
)
AGENT_ALLOWED=(
  com.apple.security.app-sandbox
  com.apple.security.application-groups
  com.apple.security.device.camera
  com.apple.security.device.usb
  com.apple.security.device.bluetooth
  keychain-access-groups
  com.apple.application-identifier
  com.apple.developer.team-identifier
  com.apple.security.get-task-allow
)
VISION_ALLOWED=(
  com.apple.security.app-sandbox
  com.apple.security.device.camera
  com.apple.application-identifier
  com.apple.developer.team-identifier
  com.apple.security.get-task-allow
)

entitlement_keys() {
  codesign -d --entitlements - --xml "$1" 2>/dev/null \
    | plutil -convert xml1 -o - - 2>/dev/null \
    | sed -n 's:.*<key>\(.*\)</key>.*:\1:p' || true
}

check() {
  local name="$1" path="$2"; shift 2
  local allowed=("$@")
  if [[ ! -e "$path" ]]; then
    echo "FAIL  $name: not found at $path"; fail=1; return
  fi

  local keys
  keys="$(entitlement_keys "$path")"

  if grep -q "^com.apple.security.network" <<<"$keys"; then
    echo "FAIL  $name: network entitlement present"; fail=1
  else
    echo "ok    $name: no network entitlement"
  fi

  if grep -qx "com.apple.security.app-sandbox" <<<"$keys"; then
    echo "ok    $name: sandboxed"
  else
    echo "FAIL  $name: not sandboxed"; fail=1
  fi

  local key extra=0
  while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    # Entitlement values are booleans or string arrays, so every <key> is top level.
    if ! printf '%s\n' "${allowed[@]}" | grep -qx "$key"; then
      echo "FAIL  $name: unexpected entitlement $key"; fail=1; extra=1
    fi
  done <<<"$keys"
  [[ $extra -eq 0 ]] && echo "ok    $name: only allowed entitlements"

  # Captured first: `codesign | grep -q` can fail under pipefail (SIGPIPE).
  local info
  info="$(codesign -d --verbose=2 "$path" 2>&1 || true)"
  if grep -q "flags=.*runtime" <<<"$info"; then
    echo "ok    $name: hardened runtime"
  else
    echo "FAIL  $name: hardened runtime missing"; fail=1
  fi
}

check "Takt (main app)" "$APP" "${APP_ALLOWED[@]}"
check "TaktAgent" "$AGENT" "${AGENT_ALLOWED[@]}"
check "TaktVision" "$VISION" "${VISION_ALLOWED[@]}"

if codesign --verify --deep --strict "$APP" 2>/dev/null; then
  echo "ok    signature valid"
else
  echo "FAIL  signature"; fail=1
fi

cat <<'EOF'

Manual steps (see docs/architecture.md, checklist):
  2. Run LuLu or Little Snitch for a week: expect zero connection attempts.
  3. Console: filter "Sandbox" + "takt" for unexpected denials.
  4. Export everything as JSON and read it: only window metrics and your own entries.
  5. System Settings > Privacy: only TaktAgent appears under Input Monitoring and Camera.
EOF
exit $fail
