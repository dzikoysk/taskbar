#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$root"
swift build --arch arm64
python3 -I Scripts/check-agent.py "$(swift build --arch arm64 --show-bin-path)/Taskbar"
checks="$(mktemp -d "$root/.build/checks.XXXXXXXX")"
trap 'rm -rf -- "$checks"' EXIT
swiftc \
    -swift-version 6 \
    -target arm64-apple-macosx26.0 \
    -module-cache-path "$root/.build/window-checks-cache" \
    Sources/Taskbar/DisplayLayout.swift \
    Sources/Taskbar/WindowInventory.swift \
    Sources/Taskbar/WindowSlots.swift \
    Sources/Taskbar/PreviewWindowMatch.swift \
    Sources/Taskbar/PreviewCache.swift \
    Sources/Taskbar/ClaudeUsage.swift \
    Sources/Taskbar/CodexUsage.swift \
    Sources/Taskbar/UsageIndicators.swift \
    Tests/UsageChecks.swift \
    Tests/DisplayLayoutChecks.swift \
    Tests/WindowInventoryChecks.swift \
    Tests/PreviewCacheChecks.swift \
    Tests/WindowSlotChecks.swift \
    -o "$checks/window-checks"
"$checks/window-checks"

swiftc -swift-version 6 -target arm64-apple-macosx26.0 \
    -module-cache-path "$root/.build/window-checks-cache" \
    Sources/Taskbar/{ClaudeUsage,CodexUsage,UsageIndicators,ExtensionWorker,ExtensionStore,ExtensionGuide}.swift \
    Tests/ExtensionChecks.swift -o "$checks/extension-checks"
"$checks/extension-checks"

swiftc -swift-version 6 -target arm64-apple-macosx26.0 -parse-as-library \
    Sources/Taskbar/{SoundOutput,MixerDevices,MixerTap,AudioMixer}.swift Tests/MixerChecks.swift -o "$checks/mixer-checks"
"$checks/mixer-checks"

if [[ "${1:-}" == --desktop ]]; then
    swiftc \
        -swift-version 6 \
        -D TASKBAR_DESKTOP_CHECK \
        -target arm64-apple-macosx26.0 \
        -module-cache-path "$root/.build/window-checks-cache" \
        Sources/Taskbar/*.swift \
        Tests/DesktopChecks.swift \
        -o "$checks/desktop-checks"
    "$checks/desktop-checks"
fi
