#!/bin/bash
set -euo pipefail
app="$1"
files="$app/Contents/Helpers/Files.app"
contents="$files/Contents"
info="$contents/Info.plist"
mkdir -p "$contents/MacOS" "$contents/Resources"
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$contents/Resources/SwiftTerm-LICENSE.txt"
swiftc -I "$4/Modules" "$4/libFilesTerminal.a" -swift-version 6 -O -parse-as-library -target arm64-apple-macosx26.0 \
    Sources/Taskbar/{FilesExtensions,FileBrowser,FileChanges,FilesBrowserView,FilesLauncher,ShelfComponents}.swift \
    Sources/Files/*.swift -o "$contents/MacOS/Files"
strip -S "$contents/MacOS/Files"
install -m 644 Resources/Files.plist "$info"
for key in CFBundleVersion CFBundleShortVersionString LSMinimumSystemVersion; do
    plutil -insert "$key" -string "$(plutil -extract "$key" raw -o - "$app/Contents/Info.plist")" "$info"
done
icons="$(dirname "$app")/Files.iconset"
swift Scripts/Icon.swift "$icons" Files
iconutil --convert icns --output "$contents/Resources/Files.icns" "$icons"
codesign --force --sign "$2" --options runtime "$3" "$files"
