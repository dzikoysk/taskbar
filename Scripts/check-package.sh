#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --updates ) ]]; then
    echo "Usage: bash Scripts/check-package.sh [--updates]" >&2
    exit 1
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/Taskbar package.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
cp -R "$root"/{LICENSE,Package.swift,Package.resolved,Resources,Scripts,Sources} .
export TASKBAR_SIGN_IDENTITY=-
unset TASKBAR_DISTRIBUTION_IDENTITY
app=dist/Taskbar.app

expect_failure() {
    if bash Scripts/build-app.sh "$@" > "$work/log" 2>&1; then
        printf 'Build unexpectedly succeeded: %s\n' "$*" >&2
        exit 1
    fi
}

expect_failure --distribution
grep -q 'TASKBAR_DISTRIBUTION_IDENTITY' "$work/log"
[[ ! -e dist ]]
mkdir -p "$app"
touch "$app/keep"
expect_failure
grep -q 'occupied by a different app' "$work/log"
[[ -f "$app/keep" ]]
mv "$app" unrelated.app
ln -s ../unrelated.app "$app"
expect_failure
grep -q 'symbolic link' "$work/log"
unlink "$app"

bash Scripts/build-app.sh
[[ "$(plutil -extract TaskbarDevelopment raw -o - "$app/Contents/Info.plist")" == true ]]
cmp LICENSE "$app/Contents/Resources/Taskbar-LICENSE.txt"
files="$app/Contents/Helpers/Files.app"
cmp .build/checkouts/SwiftTerm/LICENSE "$files/Contents/Resources/SwiftTerm-LICENSE.txt"
codesign --verify --strict "$files"
[[ "$(plutil -extract CFBundleIdentifier raw -o - "$files/Contents/Info.plist")" == io.taskbar.files ]]
[[ -x "$files/Contents/MacOS/Files" && -s "$files/Contents/Resources/Files.icns" ]]
[[ "$(plutil -extract CFBundleVersion raw -o - "$files/Contents/Info.plist")" == "$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")" ]]
diff -qr -x .DS_Store Resources/TrayIcons "$app/Contents/Resources/TrayIcons"
if LC_ALL=C grep -aFq -e "$work/" -e "$(pwd -P)/" -e "/Users/" "$app/Contents/MacOS/Taskbar" "$files/Contents/MacOS/Files"; then
    echo "Found the build directory in the executable." >&2
    exit 1
fi
codesign --verify --strict "$app"
signature="$(codesign -dvv "$app" 2>&1)"
grep -q 'Identifier=io.taskbar.app' <<<"$signature"
grep -q 'Signature=adhoc' <<<"$signature"
grep -q 'runtime' <<<"$signature"
codesign -d --xml --entitlements - "$app" > "$work/entitlements.plist" 2>/dev/null
diff <(plutil -convert xml1 -o - Resources/Taskbar.entitlements) <(plutil -convert xml1 -o - "$work/entitlements.plist")
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.personal-information.calendars' "$work/entitlements.plist")" == true ]]
[[ -n "$(plutil -extract NSCalendarsFullAccessUsageDescription raw -o - "$app/Contents/Info.plist")" ]]
[[ -s "$app/Contents/Resources/Taskbar.icns" ]]
binary="$app/Contents/MacOS/Taskbar"
[[ "$(lipo -archs "$binary")" == arm64 ]]
status="$(printf '{}' | "$binary" --claude-statusline)"
[[ -z "$status" ]]
for resource in runtime.js codex.js claude.js git.js spotify.js starter.js taskbar.d.ts README.md; do
    cmp "Resources/Extensions/$resource" "$app/Contents/Resources/Extensions/$resource"
done
fixture='{"source":"taskbar.extension({name:\"Test\",render(){return {text:\"Ready\"}}})","action":"render","storage":{},"settings":{},"id":"","grants":[],"secrets":{},"published":{},"state":{},"payload":"","windows":"[]","visible":false}'
printf '%s' "$fixture" | "$binary" --extension-worker | grep -q '"text":"Ready"'
python3 -I Scripts/check-agent.py "$binary"
hash="$(shasum -a 256 "$binary")"
mkdir dist/.publishing
expect_failure
grep -q 'Another build is publishing' "$work/log"
rmdir dist/.publishing
mv Resources/Taskbar.entitlements invalid.entitlements
expect_failure
[[ "$hash" == "$(shasum -a 256 "$binary")" ]]
codesign --verify --strict "$app"
[[ -z "$(find dist -name '.package.*')" ]]
echo "Package checks passed. Verified clean build, signing, resources and failure recovery."

if [[ "${1:-}" == --updates ]]; then
    mv invalid.entitlements Resources/Taskbar.entitlements
    cp "$root"/.build/Sparkle-*.tar.xz .build/ 2>/dev/null || true
    bash Scripts/build-app.sh --updates
    codesign --verify --deep --strict "$app"
    if plutil -extract TaskbarDevelopment raw -o - "$app/Contents/Info.plist" &>/dev/null; then exit 1; fi
    [[ -s "$app/Contents/Resources/Sparkle-LICENSE.txt" ]]
    [[ -x "$app/Contents/MacOS/TaskbarUpdater" ]]
    [[ "$(plutil -extract SURequireSignedFeed raw -o - "$app/Contents/Info.plist")" == true ]]
    [[ "$(plutil -extract SUVerifyUpdateBeforeExtraction raw -o - "$app/Contents/Info.plist")" == true ]]
    [[ "$(plutil -extract SUEnableAutomaticChecks raw -o - "$app/Contents/Info.plist")" == false ]]
    [[ "$(plutil -extract SUAutomaticallyUpdate raw -o - "$app/Contents/Info.plist")" == false ]]
    [[ "$(plutil -extract SUPublicEDKey raw -o - "$app/Contents/Info.plist" | base64 -D | wc -c)" -eq 32 ]]
    "$app/Contents/MacOS/TaskbarUpdater" </dev/null
    if bash Scripts/release-signature.sh verify "$app" > "$work/log" 2>&1; then
        echo "Release verification accepted an ad hoc build." >&2
        exit 1
    fi
    # Exercise release preflight without accessing a signing key.
    printf '\n' >> Resources/Extensions/runtime.js
    if bash Scripts/release.sh stable > "$work/log" 2>&1; then exit 1; fi
    grep -q 'stale extension resources' "$work/log"
    cp "$app/Contents/Resources/Extensions/runtime.js" Resources/Extensions/runtime.js
    plutil -replace CFBundleVersion -string 999999999 Resources/Info.plist
    if bash Scripts/release.sh stable > "$work/log" 2>&1; then exit 1; fi
    grep -q 'Stale app version' "$work/log"
    echo "Verified release rejection for stale extension files and build numbers."
    if otool -L "$binary" | grep -q Sparkle; then exit 1; fi
    echo "Verified opt-in defaults, updater startup, signatures and framework isolation."
fi
