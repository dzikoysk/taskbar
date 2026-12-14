<div align="center">
  <img src="docs/taskbar.svg" width="80" height="80" alt="">
  <h1>Taskbar for macOS</h1>
  <p>A classic taskbar with a separate, labeled button for every window.</p>
  <p><strong>Apple Silicon · macOS 26+</strong></p>
  <p>
    <a href="https://github.com/dzikoysk/taskbar/releases"><strong>Download</strong></a> ·
    <a href="#installation">Installation</a> ·
    <a href="Resources/Extensions/README.md">Extensions</a> ·
    <a href="SECURITY.md">Privacy</a> ·
    <a href="https://github.com/sponsors/dzikoysk">Sponsor</a>
  </p>
</div>

![Two windows with separate buttons on the taskbar](docs/preview.png)

Switch directly between windows of the same app. Hover for a preview, drag to reorder, or double-tap **⌘** to find an app.

- **Window numbers** let you press **⌘3** to focus the third window. Enable them in **Behavior**. Numbers follow the order you set.
- **Audio mixer** lets you turn down one app, mute another and choose a preferred microphone independently of your headphones. [Try the demo](https://taskbar.dzikoysk.net/#audio).
- **Presentation Mode** shows only selected apps on the bar while you share your screen.
- **Multiple displays** each show their own windows. Choose which displays show pins, the clock and other controls.
- **JavaScript extensions** add controls and indicators, including Codex and Claude usage.

## Installation

1. Download the **DMG** from [GitHub Releases](https://github.com/dzikoysk/taskbar/releases) or [build from source](#build-from-source).
2. Open the DMG, drag **Taskbar** to **Applications**, then open it there. If you prefer the ZIP, unzip it and move the app to the same folder.
3. Right-click the bar and choose **Taskbar Settings → Access**. Enable **Accessibility** for window controls and optionally **Screen Recording** for previews. macOS may also ask for system audio access when you adjust an app’s volume.

Taskbar starts at login by default. Change this in **Settings → Behavior**.

> [!IMPORTANT]
> Taskbar is not notarized. If macOS blocks a download you trust, follow [Apple’s instructions](https://support.apple.com/en-us/102445).

## Build from source

Requires Swift 6.2 or newer.

```sh
git clone https://github.com/dzikoysk/taskbar.git
cd taskbar
bash Scripts/build-app.sh
open dist/Taskbar.app
```

For local development, use `make dev` to build, sign and restart the copy in `dist`. `make build` compiles without replacing the app. `make test` runs the automated checks.

[Build and release notes](RELEASING.md) · [MIT license](LICENSE)
