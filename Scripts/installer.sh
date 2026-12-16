#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
archive="${1:?Usage: bash Scripts/installer.sh dist/releases/.../Taskbar-....zip}"
tool=.build/dmg-env/bin/dmgbuild
[[ -x "$tool" ]] || { echo "Install dmgbuild as described in RELEASING.md." >&2; exit 1; }
[[ -f "$archive" && "$archive" == *.zip ]]
name="$(basename "$archive" .zip)"
dest="$(dirname "$archive")"
[[ ! -e "$dest/$name.dmg" && ! -e "$dest/$name.dmg.sha256" ]]
(cd "$dest" && shasum -a 256 -c "$name.zip.sha256")
work="$(mktemp -d "$PWD/.build/installer.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
ditto -x -k "$archive" "$work"
app="$work/Taskbar.app"
bash Scripts/release-signature.sh verify "$app"
swift Scripts/Installer.swift "$work"
"$tool" -s Scripts/installer.py -Dapp="$app" -Dbackground="$work/background.png" Taskbar "$work/$name.dmg"
hdiutil verify "$work/$name.dmg"
(cd "$work" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
mv "$work/$name.dmg" "$work/$name.dmg.sha256" "$dest/"
