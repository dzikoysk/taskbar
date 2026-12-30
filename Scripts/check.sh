#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$root"
swift build --arch arm64
bin="$(swift build --arch arm64 --show-bin-path)"
python3 -I Scripts/check-agent.py "$bin/Taskbar"
checks="$(mktemp -d "$root/.build/checks.XXXXXXXX")"
trap 'rm -rf -- "$checks"' EXIT
swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path "$root/.build/window-checks-cache" \
    -I "$bin/Modules" "$bin/libFilesTerminal.a" \
    Sources/Taskbar/{FileBrowser,FileChanges,FilesLauncher}.swift Sources/Files/Workspace.swift Tests/FileBrowserChecks.swift -o "$checks/file-browser"
"$checks/file-browser"

swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path "$root/.build/window-checks-cache" \
    Sources/Files/FileContent.swift Tests/FilesPanelChecks.swift \
    -o "$checks/files-panels"
"$checks/files-panels"

swiftc \
    -swift-version 6 \
    -target arm64-apple-macosx26.0 \
    -module-cache-path "$root/.build/window-checks-cache" \
    Sources/Taskbar/DisplayLayout.swift \
    Sources/Taskbar/WindowInventory.swift \
    Sources/Taskbar/WindowSpaces.swift \
    Sources/Taskbar/WindowSlots.swift \
    Sources/Taskbar/PreviewWindowMatch.swift \
    Sources/Taskbar/PreviewCache.swift \
    Sources/Taskbar/FileChanges.swift \
    Tests/DisplayLayoutChecks.swift \
    Tests/WindowInventoryChecks.swift \
    Tests/PreviewCacheChecks.swift \
    Tests/WindowSlotChecks.swift \
    -o "$checks/window-checks"
"$checks/window-checks"

swiftc -swift-version 6 -target arm64-apple-macosx26.0 \
    -module-cache-path "$root/.build/window-checks-cache" \
    -D TASKBAR_EXTENSION_CHECK Sources/Taskbar/{FilesExtensions,FilesLauncher,FileBrowser,FileChanges,SoundOutput,MixerDevices,MixerTap,AudioMixer,MediaSources,MediaEvents}.swift Sources/Taskbar/Extension{API,Bridge,Guide,Hook,Process,OAuth,Store,System,Worker}.swift Tests/UsageChecks.swift Tests/PluginAPIChecks.swift \
    Tests/ExtensionChecks.swift -o "$checks/extension-checks"
"$checks/extension-checks"

swiftc -swift-version 6 -target arm64-apple-macosx26.0 -parse-as-library \
    Sources/Taskbar/{SoundOutput,MixerDevices,MixerTap,AudioMixer,MediaSources}.swift Tests/MixerChecks.swift -o "$checks/mixer-checks"
"$checks/mixer-checks"

if [[ "${1:-}" == --desktop ]]; then
    swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path "$root/.build/window-checks-cache" \
        -I "$bin/Modules" "$bin/libFilesTerminal.a" Sources/Taskbar/{FileBrowser,FileChanges,ShelfComponents}.swift \
        Sources/Files/{Workspace,TerminalPanel}.swift Tests/TerminalChecks.swift -o "$checks/terminal"
    "$checks/terminal"
    # The media player resolves running apps by bundle identifier.
    desktop="$checks/DesktopChecks.app/Contents"
    mkdir -p "$desktop/MacOS" "$desktop/Resources"
    plutil -create xml1 "$desktop/Info.plist"
    plutil -insert CFBundleExecutable -string DesktopChecks "$desktop/Info.plist"
    plutil -insert CFBundleIdentifier -string io.taskbar.desktopchecks "$desktop/Info.plist"
    cp -R Resources/Extensions Resources/TrayIcons "$desktop/Resources/"
    swiftc \
        -swift-version 6 \
        -D TASKBAR_DESKTOP_CHECK \
        -target arm64-apple-macosx26.0 \
        -module-cache-path "$root/.build/window-checks-cache" \
        Sources/Taskbar/*.swift \
        Tests/DesktopChecks.swift \
        -o "$desktop/MacOS/DesktopChecks"
    codesign -s - "$checks/DesktopChecks.app"
    "$desktop/MacOS/DesktopChecks" --window-actions
    "$desktop/MacOS/DesktopChecks"

    probe="$checks/RestartProbe.app/Contents"
    mkdir -p "$probe/MacOS"
    cp Resources/Info.plist "$probe/Info.plist"
    plutil -replace CFBundleIdentifier -string io.taskbar.restartprobe "$probe/Info.plist"
    plutil -replace CFBundleExecutable -string RestartProbe "$probe/Info.plist"
    plutil -replace CFBundleName -string RestartProbe "$probe/Info.plist"
    swiftc -swift-version 6 -target arm64-apple-macosx26.0 -parse-as-library \
        Sources/Taskbar/AppRestart.swift Tests/RestartProbe.swift -o "$probe/MacOS/RestartProbe"
    codesign -s - "$checks/RestartProbe.app"
    touch "$checks/events"
    "$probe/MacOS/RestartProbe"
    for _ in {1..60}; do
        if [[ $(grep -c '^stop ' "$checks/events") == 2 ]]; then break; fi
        sleep 0.25
    done
    awk '
        NR == 1 { original = $2 }
        $1 == "launch" && NR > 1 { replacement = $2 }
        $1 == "stop" && $2 == original { stopped = 1 }
        $1 == "ready" && $2 == replacement { readyAfterStop = stopped }
        END { exit !(NR == 6 && original != replacement && readyAfterStop && $1 == "stop" && $2 == replacement) }
    ' "$checks/events" || { cat "$checks/events"; exit 1; }
    echo "Restart: one replacement started after the original finished cleanup."
fi
