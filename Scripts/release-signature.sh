#!/bin/bash
set -euo pipefail

# Public leaf fingerprint. Pin it in source so another Keychain or an
# identically named certificate cannot silently change the app's identity.
identity=1AFEA1F09479AB1D47ECE4C1D1E3E103079AF9F7
app="${2:?Usage: release-signature.sh sign|verify Taskbar.app}"
case "$1" in
    sign)
        codesign --force --sign "$identity" --options runtime --timestamp=none "$app/Contents/Helpers/Files.app"
        codesign --force --sign "$identity" --options runtime --timestamp=none \
            --entitlements Resources/Taskbar.entitlements "$app"
        ;;
    verify) ;;
    *) exit 2 ;;
esac

requirement="identifier \"io.taskbar.app\" and certificate leaf = H\"$identity\""
codesign --verify --deep --strict "$app"
codesign --verify -R="identifier \"io.taskbar.files\" and certificate leaf = H\"$identity\"" "$app/Contents/Helpers/Files.app"
codesign --verify -R="$requirement" "$app"
# A build-specific designated requirement would break permission continuity.
actual="$(codesign -dr- "$app" 2>&1 | sed -n 's/^.*designated => //p')"
if [[ "$(printf '%s' "$actual" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$requirement" | tr '[:upper:]' '[:lower:]')" ]]; then
    echo "Unexpected Taskbar designated requirement: $actual" >&2
    exit 1
fi
