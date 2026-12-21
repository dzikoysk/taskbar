#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
channel="${1:-stable}"
if [[ $# -gt 2 || ( "$channel" != stable && "$channel" != beta ) ]]; then
    echo "Usage: bash Scripts/release.sh [stable|beta] [release-notes.md]" >&2
    exit 1
fi

work="$(mktemp -d "$root/dist/.release.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
app="$work/Taskbar.app"
ditto "$root/dist/Taskbar.app" "$app"
info="$app/Contents/Info.plist"
read_info() { plutil -extract "$1" raw -o - "$info"; }
codesign --verify --deep --strict "$app"
[[ "$(read_info CFBundleIdentifier)" == io.taskbar.app ]]
[[ -x "$app/Contents/MacOS/TaskbarUpdater" ]] || { echo "Build with --updates first." >&2; exit 1; }
cmp LICENSE "$app/Contents/Resources/Taskbar-LICENSE.txt"
cmp .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Helpers/Files.app/Contents/Resources/SwiftTerm-LICENSE.txt"
for executable in "$app"/Contents/MacOS/* "$app"/Contents/Helpers/Files.app/Contents/MacOS/Files; do
    if LC_ALL=C grep -aFq -e '/Users/' -e "$root/" "$executable"; then
        echo "Local path in packaged executable. Rebuild before releasing." >&2
        exit 1
    fi
done
version="$(read_info CFBundleShortVersionString)"
build="$(read_info CFBundleVersion)"
for key in CFBundleVersion CFBundleShortVersionString; do
    [[ "$(read_info "$key")" == "$(plutil -extract "$key" raw -o - Resources/Info.plist)" ]] || {
        echo "Stale app version. Rebuild with --updates." >&2
        exit 1
    }
done
diff -qr -x .DS_Store Resources/TrayIcons "$app/Contents/Resources/TrayIcons" || {
    echo "Missing or stale tray icons. Rebuild with --updates." >&2
    exit 1
}
diff -qr -x .DS_Store Resources/Extensions "$app/Contents/Resources/Extensions" || {
    echo "Missing or stale extension resources. Rebuild with --updates." >&2
    exit 1
}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || {
    echo 'Use a numeric x.y.z version and a positive integer build.' >&2
    exit 1
}
base="https://github.com/dzikoysk/taskbar/releases"
[[ "$(read_info SUFeedURL)" == "$base/latest/download/appcast.xml" ]]
[[ "$(read_info TaskbarBetaFeedURL)" == "$base/download/beta/appcast.xml" ]]
for setting in SUVerifyUpdateBeforeExtraction SURequireSignedFeed; do
    [[ "$(read_info "$setting")" == true ]]
done
tag="v$version"
args=(--maximum-deltas 0 --embed-release-notes)
if [[ "$channel" == beta ]]; then
    tag=beta
    args+=(--channel beta)
fi

dest="$root/dist/releases/$version-$build-$channel"
[[ ! -e "$dest" ]] || { echo "Already packaged $dest. Increment the build." >&2; exit 1; }
bash Scripts/sparkle.sh "$work/sparkle"
tools="$work/sparkle/bin"
account=io.taskbar.app.updates
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(read_info SUPublicEDKey)" ]] || {
    echo "No matching Taskbar signing key in Keychain." >&2
    exit 1
}
bash Scripts/release-signature.sh sign "$app"
name="Taskbar-$version-$build-macOS-arm64"
mkdir "$work/assets"
ditto -c -k --keepParent "$app" "$work/assets/$name.zip"
if [[ $# == 2 ]]; then
    cp "$2" "$work/assets/$name.md"
fi
"$tools/generate_appcast" --account "$account" "${args[@]}" \
    --download-url-prefix "$base/download/$tag/" --link "$base/tag/$tag" \
    "$work/assets"
cd "$work/assets"
"$tools/sign_update" --account "$account" --verify appcast.xml
grep -Fq "url=\"$base/download/$tag/$name.zip\"" appcast.xml
[[ "$(xmllint --xpath 'string(/rss/channel/item/*[local-name()="version"])' appcast.xml)" == "$build" ]]
signature="$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' appcast.xml)"
[[ -n "$signature" ]]
"$tools/sign_update" --account "$account" --verify "$name.zip" "$signature"
shasum -a 256 "$name.zip" > "$name.zip.sha256"
mkdir -p "$root/dist/releases"
mkdir "$dest"
mv "$name.zip" "$name.zip.sha256" appcast.xml "$dest/"
printf 'Verified %s assets for GitHub tag %s in %s\nNothing uploaded.\n' "$channel" "$tag" "$dest"
