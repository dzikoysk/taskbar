# Taskbar

A native taskbar for Apple Silicon Macs running macOS 26 or later. Each window gets its own button, including windows from the same app. The buttons shrink as more windows open. The active window has a highlighted background.

![Interactive demo showing the compact Taskbar with separate Projects and Downloads windows](docs/preview.png)

The [interactive demo](docs/index.html) and [user guide](docs/guide.html) are static pages. Open `docs/index.html` in a browser to try the demo locally.

## Build and run

Install Apple's command line tools with Swift 6.2 or newer. Taskbar uses system frameworks and has no third-party package dependencies.

```sh
bash Scripts/build-app.sh
open dist/Taskbar.app
```

Open **Window access unavailable** on the bar to enable Accessibility. Open **Taskbar Settings > Access** to review permissions. Screen Recording is optional and enables thumbnail previews. You can still use the app launcher and pinned shortcuts without window access.

Right-click the taskbar background or use the window icon in the macOS menu bar to open **Taskbar Settings**. The menu bar also has **Quit Taskbar**.

## Use the bar

| Action | Result |
| --- | --- |
| Click a window | Switch to it, minimize the active window or restore a dimmed one. |
| Drag a button | Change its position for this session. Move Left and Move Right also work in the context menu. |
| Right-click a window | Close it, quit its app or change how the app appears. |
| Hover over a window | Move onto the preview to keep it open. The X closes that window. Spotify previews include playback controls. |
| Tap either Command key alone | Search applications. Use Up, Down and Return to launch a result. Escape closes the drawer. |
| Hold Command, type a window number and release Command | Bring that window forward, including minimized windows. Enable window numbers in Behavior first. |
| Right-click the main bar background | Open Quick Access. Finder, Activity Monitor and System Settings are included by default. |
| Click the right edge | Minimize eligible visible windows. Click again to restore the windows Taskbar minimized. |

The launcher lists pinned and Quick Access apps first, then other apps alphabetically. The pin adds a tray shortcut and the star adds a Quick Access entry. Red dots reflect macOS Dock badges. An unread message inside an app may have no Dock badge.

## Settings

- **Appearance** controls the color theme and the main bar's launcher, pinned shortcuts, sound, clock and Show Desktop button.
- **Applications** lets you search installed apps, manage pins and filter to customized apps. You can also change the display mode from a window, tray icon or launcher result.
- **Behavior** controls the Command launcher, window numbers, automatic window fitting, thumbnails and optional usage indicators.
- **Access** explains which features use each macOS permission.

| App mode | What appears |
| --- | --- |
| Show windows | One button per window and any shortcuts you pinned. |
| Always as icon | One shortcut on the main bar, even when the app is closed or ordinary pins are hidden. |
| Exclude from taskbar | No buttons, previews, shortcuts or launcher results. Use Settings to restore the app and its previous pins. |

### Window numbers

Choose **Settings > Behavior > Window numbers**. **While holding ⌘** reveals the numbers when you press Command. **Always** keeps them visible. **Off** is the default and leaves Command-number shortcuts with the active app.

Numbers follow the buttons from left to right, starting on the main display. Drag a button to change its number. Pins and icon-only apps do not count. For window 12, hold Command, type 1 then 2, and release Command. Assigned numbers take precedence over app shortcuts, including browser tab selection.

### Multiple displays

Each display shows its own windows. The launcher, pins, usage and system controls follow the main display selected in **System Settings > Displays**. A window spanning displays goes to the display with the most overlap. A minimized window stays on its last display while connected. With only the laptop screen available, it takes over the full bar.

## Usage indicators

Both integrations start off. Turn them on separately in **Behavior**. Hover over the percentage for details. A dash means no current reading is available.

- **Codex** uses the signed-in Codex CLI's app-server. Check the [executable locations and data flow](SECURITY.md) before enabling it.
- **Claude** reads local Claude desktop usage history, when available, and optional Claude Code status line data. It prefers five-hour usage and falls back to seven-day usage. Desktop readings are snapshots. Check the tooltip for the last observation time. Opening Usage in Claude can refresh its local history.

For [Claude Code's status line](https://code.claude.com/docs/en/statusline), merge this entry into your user settings with the real executable path. Preserve any existing status line configuration you want to keep.

```json
{
  "statusLine": {
    "type": "command",
    "command": "'/absolute/path/Taskbar.app/Contents/MacOS/Taskbar' --claude-statusline"
  }
}
```

The command runs independently of the tray switch. Remove it from Claude Code settings if you stop using the integration or move the app.

## Limits

Taskbar relies on the windows each app exposes through Accessibility. Spaces, full-screen apps, protected content and windows with ambiguous identities can limit switching and previews. A window minimized before Taskbar captured it may have only an icon and title until restored.

The bar sits above a visible Dock. macOS controls the usable desktop area. Taskbar can shorten a focused window that fills the desktop if its app allows resizing. A bottom-right Quick Note hot corner can overlap Show Desktop. You can change it under **System Settings > Desktop & Dock > Hot Corners**.

## Rebuilding and checks

Quit the running copy before rebuilding. To keep a consistent signing identity, put its 40-character certificate fingerprint in `~/Library/Application Support/Taskbar/signing-identity.sha1`. The private key remains in Keychain. Without an identity the script uses ad hoc signing on a fresh install. An explicit `TASKBAR_SIGN_IDENTITY` overrides the saved identity, including `-` for ad hoc signing. Changing identities or rebuilding an ad hoc app can require renewed permissions.

If access stops working, confirm the path of your running copy. In **Privacy & Security**, refresh only that copy's entry in the affected permission list and reopen Taskbar. A Keychain prompt during packaging controls access to the signing key separately.

```sh
bash Scripts/check.sh
bash Scripts/check.sh --desktop
bash Scripts/check-package.sh
```

The first command builds and tests routing, window identity, layout, preview matching and usage parsing. The desktop variant adds temporary panels and exercises settings, shortcuts and the launcher on a logged-in Mac. The package check builds in an isolated directory using ad hoc signing and tests recovery from errors.

See [Security and privacy](SECURITY.md) and [Release checks](RELEASING.md) before distributing a build.

## Website

The site runs directly from `docs/`. To publish it with [GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site), choose **Settings → Pages → Deploy from a branch**, select **main** and **/docs**, then save. No build command or custom domain is required.
