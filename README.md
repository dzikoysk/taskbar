<div align="center">
  <img src="docs/taskbar.svg" width="80" height="80" alt="">
  <h1>Taskbar for macOS</h1>
  <p>A classic taskbar with a separate, labeled button for every window.</p>
  <p><strong>Apple Silicon · macOS 26+</strong></p>
  <p>
    <a href="https://github.com/dzikoysk/taskbar/releases"><strong>Download</strong></a> ·
    <a href="#installation">Installation</a> ·
    <a href="https://taskbar.dzikoysk.net/guide.html">Guide</a> ·
    <a href="Resources/Extensions/README.md">Extensions</a> ·
    <a href="SECURITY.md">Privacy</a> ·
    <a href="https://github.com/sponsors/dzikoysk">Sponsor</a>
  </p>
</div>

![Projects and Downloads in Files, each with its own numbered taskbar button](docs/preview.png)

Switch directly between windows of the same app. Enable Fast Minimize in Behavior to skip the Dock animation for single-window apps. Hover for a preview, drag to reorder, or double-tap **⌘** to find an app.

- **Window numbers** let you press **⌘3** to focus the third window. Enable them in **Behavior**. Numbers follow the order you set.
- **[Media player](https://taskbar.dzikoysk.net/guide.html#media)** shows Spotify artwork and playback controls. Connect Spotify to see and change Liked Songs. [Try the player](https://taskbar.dzikoysk.net/#desktop).
- **Audio mixer** lets you turn down one app, mute another and choose a preferred microphone independently of your headphones. [Try the demo](https://taskbar.dzikoysk.net/#audio).
- **Presentation Mode** shows only selected apps on the bar while you share your screen.
- **Displays and Spaces** each show their own windows. Choose where pins, the clock and other controls appear.
- **[Files](https://taskbar.dzikoysk.net/guide.html#files)** opens recent downloads on the bar. Expand it for tabs, split panes and terminals, or use Finder. [Customize right-click menus](https://taskbar.dzikoysk.net/guide.html#file-menus) separately for files and folders.
- **JavaScript extensions** add controls to Taskbar and Files, provide media players and connect accounts with OAuth. [Git in Files](https://taskbar.dzikoysk.net/guide.html#files-git) is built in. Try the [calendar and usage examples](Examples/Extensions).

## Installation

1. Download the **DMG** from [GitHub Releases](https://github.com/dzikoysk/taskbar/releases) or [build from source](#build-from-source).
2. Open the DMG, drag **Taskbar** to **Applications**, then open it there. If you prefer the ZIP, unzip it and move the app to the same folder.
3. In setup, grant **Accessibility** for window controls and optionally **Screen Recording** for previews. Choose your Dock layout, theme, folder app and login preference.

Right-click the bar and open **Taskbar Settings → Behavior** to redirect Reveal in Finder to Files, restore the Dock or run setup again.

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

Run `make preview-setup` to try the first-launch wizard with fresh preferences. Permission buttons simulate approval. Dock and login changes stay inside the preview.

[Build and release notes](RELEASING.md) · [MIT license](LICENSE)
