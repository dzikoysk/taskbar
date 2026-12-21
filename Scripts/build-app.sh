#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$root"

if [[ "$(uname -m)" != arm64 ]]; then
    printf '%s\n' "Taskbar requires Apple Silicon." >&2
    exit 1
fi

output="$root/dist"
identity="${TASKBAR_SIGN_IDENTITY:-}"
identity_file="$HOME/Library/Application Support/Taskbar/signing-identity.sha1"
timestamp=--timestamp=none
updates=false
dev=false
if [[ $# == 1 && "$1" == --dev ]]; then
    dev=true
    shift
fi
if [[ $# == 1 && "$1" == --updates ]]; then
    updates=true
    shift
fi
if [[ $# == 1 && "$1" == --distribution ]]; then
    identity="${TASKBAR_DISTRIBUTION_IDENTITY:-}"
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        printf '%s\n' "Set TASKBAR_DISTRIBUTION_IDENTITY to a Developer ID Application certificate fingerprint." >&2
        exit 1
    fi
    output="$root/dist/distribution"
    timestamp=--timestamp
elif [[ $# != 0 ]]; then
    printf '%s\n' 'Usage: bash Scripts/build-app.sh [--dev | --updates | --distribution]' >&2
    exit 2
elif [[ -z "$identity" && -f "$identity_file" ]]; then
    identity="$(cat "$identity_file")"
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        printf 'Invalid signing certificate fingerprint in %s\n' "$identity_file" >&2
        exit 1
    fi
fi

target="$output/Taskbar.app"
check_output() {
    if [[ -L "$root/dist" || -L "$output" || -L "$target" ]]; then
        printf '%s\n' "Refusing to replace a symbolic link in the build output." >&2
        exit 1
    fi
    if [[ -e "$target" ]]; then
        previous_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null || true)"
        if [[ "$previous_id" != io.taskbar.app ]]; then
            printf '%s\n' "The output path is occupied by a different app: $target" >&2
            exit 1
        fi
    fi
}
check_output
swift build --configuration release --arch arm64 -Xswiftc -DTASKBAR_BUNDLE
binary_dir="$(swift build --configuration release --arch arm64 --show-bin-path)"
check_output
mkdir -p "$output"
stage="$(mktemp -d "$output/.package.XXXXXXXX")"
app="$stage/Taskbar.app"
previous="$stage/Previous.app"

publishing=false
cleanup() {
    if [[ -d "$previous" && ! -e "$target" ]]; then
        if ! mv -- "$previous" "$target"; then
            printf '%s\n' "Could not restore the previous build. It remains at $previous" >&2
            rmdir "$output/.publishing"
            return
        fi
    fi
    if $publishing; then rmdir "$output/.publishing"; fi
    rm -rf -- "$stage"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swift Scripts/Icon.swift "$stage/Taskbar.iconset"
iconutil --convert icns --output "$app/Contents/Resources/Taskbar.icns" "$stage/Taskbar.iconset"
install -m 755 "$binary_dir/Taskbar" "$app/Contents/MacOS/Taskbar"
# Remove local source and object paths before signing the packaged executable.
strip -S "$app/Contents/MacOS/Taskbar"
install -m 644 "$root/Resources/Info.plist" "$app/Contents/Info.plist"
if [[ "$timestamp" == --timestamp=none ]] && ! $updates; then
    plutil -insert TaskbarDevelopment -bool true "$app/Contents/Info.plist"
fi
bash Scripts/build-files.sh "$app" "${identity:--}" "$timestamp" "$binary_dir"
install -m 644 LICENSE "$app/Contents/Resources/Taskbar-LICENSE.txt"
mkdir "$app/Contents/Resources/TrayIcons"
install -m 644 Resources/TrayIcons/* "$app/Contents/Resources/TrayIcons/"
mkdir "$app/Contents/Resources/Extensions"
install -m 644 Resources/Extensions/* "$app/Contents/Resources/Extensions/"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" == io.taskbar.app ]]
if $updates; then
    bash Scripts/sparkle.sh "$stage/sparkle"
    mkdir "$app/Contents/Frameworks"
    mv "$stage/sparkle/Sparkle.framework" "$app/Contents/Frameworks/"
    cp "$stage/sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
    /usr/libexec/PlistBuddy -c 'Merge Resources/Updates.plist' "$app/Contents/Info.plist"
    helper="$app/Contents/MacOS/TaskbarUpdater"
    swiftc -swift-version 6 -O -target arm64-apple-macosx26.0 -parse-as-library \
        -F "$app/Contents/Frameworks" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
        Sources/Taskbar/UpdateRequest.swift Scripts/Updater.swift -o "$helper"
    codesign --force --sign - "$helper"
fi
codesign --force --sign "${identity:--}" --options runtime "$timestamp" \
    --entitlements "$root/Resources/Taskbar.entitlements" "$app"
codesign --verify --deep --strict "$app"
if [[ "$timestamp" == --timestamp ]]; then
    signature="$(codesign -dvv "$app" 2>&1)"
    if ! grep -q '^Authority=Developer ID Application:' <<<"$signature" || ! grep -q '^Timestamp=' <<<"$signature"; then
        printf '%s\n' "A timestamped Developer ID Application signature is required." >&2
        exit 1
    fi
fi

if ! mkdir "$output/.publishing"; then
    printf '%s\n' "Another build is publishing to $output." >&2
    exit 1
fi
publishing=true
check_output
if [[ -e "$target" ]]; then
    if [[ $# == 0 && -z "${TASKBAR_SIGN_IDENTITY:-}" ]]; then
        # Never silently replace a stable signing identity with a different one.
        old_signature="$(codesign -dv "$target" 2>&1)"
        if ! grep -q '^Signature=adhoc$' <<<"$old_signature"; then
            requirement="$(codesign -dr- "$target" 2>&1 | sed -n 's/^.*designated => //p')"
            if [[ -z "$requirement" ]] || ! codesign --verify -R="$requirement" "$app"; then
                printf '%s\n' "The new build does not match the installed signing identity. Keeping the current app." >&2
                exit 1
            fi
        fi
    fi
fi
previous_state="$(swift Scripts/PrepareReplacement.swift "$target" "$dev")"
if [[ -e "$target" ]]; then
    mv -- "$target" "$previous"
fi
mv -- "$app" "$target"
if $dev && ! open -gn "$target"; then
    mv -- "$target" "$app"
    if [[ -d "$previous" ]]; then
        mv -- "$previous" "$target"
        if [[ "$previous_state" == stopped ]]; then open -gn "$target"; fi
    fi
    printf '%s\n' "Could not launch the development build." >&2
    exit 1
fi
printf '%s\n' "$target"
