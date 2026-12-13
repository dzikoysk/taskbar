<div align="center">
  <img src="docs/taskbar.svg" width="80" height="80" alt="">
  <h1>Taskbar for macOS</h1>
  <p>A classic taskbar for Mac. One labeled button per window, even when they belong to the same app.</p>
  <p>
    <a href="https://github.com/dzikoysk/taskbar/releases"><strong>GitHub Releases</strong></a> ·
    <a href="#installation">Installation</a> ·
    <a href="#shortcuts">Shortcuts</a> ·
    <a href="#build-from-source">Build from source</a> ·
    <a href="SECURITY.md">Privacy</a>
  </p>
  <p><strong>Apple Silicon</strong> · macOS 26 or later</p>
</div>

![Taskbar showing separate buttons for Projects, Downloads, Terminal and Notes](docs/preview.png)

Open two Finder windows and switch straight to the folder you want. Drag a button to reorder it, hover to preview the window, or give each window a keyboard shortcut that follows its position.

## Installation

1. Open [GitHub Releases](https://github.com/dzikoysk/taskbar/releases) and download the latest stable `Taskbar-…-macOS-arm64.zip` asset. If there are no releases yet, [build from source](#build-from-source).
2. Unzip the download, move **Taskbar.app** to **Applications** and open it.
3. Taskbar turns on **Launch at login** the first time you open it from Applications. Change it in **Taskbar Settings > Behavior**. If macOS asks for approval, click **Open Login Items** there and enable Taskbar.
4. Right-click an empty part of the bar and choose **Taskbar Settings > Access**. Enable **Accessibility** to list and control windows. **Screen Recording** is optional for thumbnail previews.

> [!IMPORTANT]
> Taskbar is distributed without Apple Developer ID or notarization. macOS may block the first launch. Only if you trust the download and have verified its source, follow [Apple's instructions for opening an unidentified app](https://support.apple.com/en-us/102445). Stop if macOS reports malware or a damaged app.

**Where are the controls?** Use the window icon in the macOS menu bar to open Applications, Settings, check for updates or quit. Taskbar leaves your Dock settings alone. For a single bar, enable automatic Dock hiding in System Settings.

## Shortcuts

| Action | What happens |
| --- | --- |
| Double-tap **⌘** | Search apps, then use **↑**, **↓** and **Return**. Choose Control or Off in Behavior. |
| Hold **⌘**, type **3**, release **⌘** | Focus the third window. Enable window numbers in Behavior first. |
| Click a window button | Switch to it, minimize the active window or restore a dimmed one. |
| Hover over a button | Move onto the preview to keep it open. The X closes that window. Spotify previews include playback controls. |
| Right-click a window | Close it, quit its app or change how the app appears. |
| Right-click empty space | Open Quick Access with Finder, Activity Monitor and System Settings. |
| Click the right edge | Show the desktop. Click again to restore the windows Taskbar minimized. |

## Make it yours

- **Window numbers** follow the current order, starting on the main display. Drag to renumber. For window 12, hold ⌘ while typing both digits. Assigned numbers override app shortcuts, including browser tab selection. Choose Always, While holding ⌘ or Off. When the launcher also uses ⌘, the hint delay defaults to 180 ms. You can type immediately.
- **Pins** go on the right. Star an app for Quick Access. Both groups appear first in search. Red dots reflect the app's macOS Dock badge.
- **App rules** let you show individual windows, keep an app as one icon, or exclude it from the bar and search. Restore excluded apps in Settings > Applications.
- **Presentation Mode** shows only apps you check under Settings > Applications > Present. Right-click the bar to switch modes. Show Desktop still minimizes all eligible windows. While presenting, the next click restores only selected apps, including their previously minimized windows. Switching modes alone leaves open windows, the Dock and macOS notifications visible.
- **Displays** each show their own windows. The clock, launcher and pinned apps follow the main display. A window spanning displays goes to the display with the most overlap.
- **Appearance** includes four presets, custom colors and optional Glass. Reduce Transparency keeps the bar solid.
- **Layout** lets you drag controls to either side of the window list. Show Desktop keeps its spot at the far right.

### Write a JavaScript extension

In **Settings > Extensions > New Extension**, give your project a name. Taskbar opens a folder containing a working counter in `index.js`, [a getting started guide](Resources/Extensions/README.md) and `taskbar.d.ts` for editor hints. Open the folder in your editor or AI agent, review the script and enable it in Extensions. Save changes to reload.

Single files work too. Save this as `~/.config/taskbar/extensions/clock.js` and enable it in Extensions.

```js
taskbar.extension({
  name: "UTC clock",
  icon: "globe",
  refresh: "10s",
  render() {
    return { text: new Date().toISOString().slice(11, 16) + " UTC" }
  }
})
```

Save to reload. Click **Show Source** to inspect any extension in Settings, including the built-in Codex and Claude indicators.

**Building with an AI agent?** In **Settings > Extensions > Agent Setup**, choose **Copy Agent Prompt**. Paste it into a fresh local session and finish the sentence with what you want to build. For a chat without terminal access, **Copy AI Instructions** includes the [API definitions](Resources/Extensions/taskbar.d.ts) and a [working example](Resources/Extensions/starter.js).

For repeat use, **Agent Setup > Copy MCP Config** gives you a JSON entry to merge into your client's `mcpServers`. This starts Taskbar with `--mcp` over stdio. Ask your agent to call `taskbar_extension_guide` before writing an extension. This read-only tool returns the same instructions without exposing your installed scripts or settings.

Only use trusted scripts. Access labels show declared and observed API calls. They do not enforce permissions. See [extension privacy](SECURITY.md#javascript-extensions).

## Updates

Release builds use [Sparkle](https://sparkle-project.org/). Choose **Check for Updates** in the menu bar, or opt into daily checks in **Settings > Updates**. Automatic installation is a separate choice. Both start off. Stable is the default channel.

Sparkle checks the signed release feed and verifies the download before unpacking it. macOS may ask for Accessibility and Screen Recording again after an upgrade. Updates need public GitHub release assets. A private repository requires manual sharing. The regular source build stays under your control and links to Releases instead.

<details>
<summary>Optional Codex and Claude usage indicators</summary>

Both built-in extensions start off. Turn them on separately in **Settings > Extensions**. Hover over the percentage for details. A dash means no current reading is available.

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

</details>

<details>
<summary>Window and preview limitations</summary>

Taskbar relies on the windows each app exposes through Accessibility. Spaces, full-screen apps, protected content and windows with ambiguous identities can limit switching and previews.

Minimized windows use the last thumbnail saved in memory. If no thumbnail is available, hovering asks macOS for an image without bringing the window forward. If macOS cannot provide one, use **Restore window to refresh preview**. Quitting Taskbar or turning thumbnails off clears saved images.

The bar sits above a visible Dock. macOS controls the usable desktop area. Taskbar can shorten a focused window that fills the desktop if its app allows resizing. A bottom-right Quick Note hot corner can overlap Show Desktop. You can change it under **System Settings > Desktop & Dock > Hot Corners**.

</details>

## Build from source

Install the Apple Command Line Tools with Swift 6.2 or newer. The default build uses only system frameworks.

```sh
git clone https://github.com/dzikoysk/taskbar.git
cd taskbar
bash Scripts/build-app.sh
open dist/Taskbar.app
```

For a build with the updater, use `bash Scripts/build-app.sh --updates`. This downloads and verifies Sparkle. An installed update can replace local modifications. See the [release guide](RELEASING.md) to prepare your own builds.

<details>
<summary>Signing, development checks and the website</summary>

## Rebuilding and checks

Quit the running copy before rebuilding. To keep a consistent signing identity, put its 40-character certificate fingerprint in `~/Library/Application Support/Taskbar/signing-identity.sha1`. The private key remains in Keychain. Without an identity the script uses ad hoc signing on a fresh install. An explicit `TASKBAR_SIGN_IDENTITY` overrides the saved identity, including `-` for ad hoc signing. Changing identities or rebuilding an ad hoc app can require renewed permissions.

If access stops working, confirm the path of your running copy. In **Privacy & Security**, refresh only that copy's entry in the affected permission list and reopen Taskbar. A Keychain prompt during packaging controls access to the signing key separately.

```sh
bash Scripts/check.sh
bash Scripts/check.sh --desktop
bash Scripts/check-package.sh
bash Scripts/check-package.sh --updates
```

The first command builds and tests routing, window identity, layout, preview matching and usage parsing. The desktop variant adds temporary panels and exercises settings, shortcuts and the launcher on a logged-in Mac. The package check builds in an isolated directory using ad hoc signing and tests recovery from errors.

See [Security and privacy](SECURITY.md) and [Release checks](RELEASING.md) before distributing a build.

## Website

Open `docs/index.html` in your browser for the interactive demo and `docs/guide.html` for the user guide.

The site runs directly from `docs/`. To publish it with [GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site), choose **Settings → Pages → Deploy from a branch**, select **main** and **/docs**, then save. No build command or custom domain is required.

</details>
