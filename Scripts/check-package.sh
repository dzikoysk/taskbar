#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/Taskbar package.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
cp -R "$root"/{Package.swift,Resources,Scripts,Sources} .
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
codesign --verify --strict "$app"
signature="$(codesign -dvv "$app" 2>&1)"
grep -q 'Identifier=io.taskbar.app' <<<"$signature"
grep -q 'Signature=adhoc' <<<"$signature"
grep -q 'runtime' <<<"$signature"
codesign -d --xml --entitlements - "$app" > "$work/entitlements.plist" 2>/dev/null
diff <(plutil -convert xml1 -o - Resources/Taskbar.entitlements) <(plutil -convert xml1 -o - "$work/entitlements.plist")
[[ -s "$app/Contents/Resources/Taskbar.icns" ]]
binary="$app/Contents/MacOS/Taskbar"
[[ "$(lipo -archs "$binary")" == arm64 ]]
status="$(printf '{}' | "$binary" --claude-statusline)"
[[ -z "$status" ]]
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
