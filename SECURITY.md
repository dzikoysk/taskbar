# Security and privacy

Taskbar runs as a macOS menu bar app outside the App Sandbox. It has no built-in telemetry or remote control service. Review the source and signing identity before granting access to other windows.

## Updates and trust

The GitHub build is distributed without Apple Developer ID or notarization. Verify the source of the first download separately. A checksum downloaded from the same location can detect corruption but does not authenticate the publisher. If in doubt, build from reviewed source. The default source build omits Sparkle.

In builds with updates, manual checks and optional daily checks contact GitHub Releases and its download hosts. GitHub receives normal request metadata such as your IP address and the app version. Taskbar supplies no GitHub token, window list, screenshots or usage readings. Background checks and automatic installation start off. Review them in **Settings > Updates**.

The main app keeps its hardened runtime. A separate ad hoc signed helper runs Sparkle without the main app's entitlements. It uses standard input for a fixed set of update preferences and manual checks. Sparkle verifies the signed feed and verifies the archive before extraction with the public key in the installed app. Keep the two signing keys private. See [release procedures](RELEASING.md) for the trust model and recovery limits.

## macOS permissions

- **Accessibility** allows Taskbar to read window titles, geometry and focus, inspect Dock badges and control windows. Window fitting can resize the active window. Show Desktop acts on eligible visible windows across displays. Exclusion is a display preference. Taskbar still discovers excluded apps and window fitting and Show Desktop can still affect them.
- **Keyboard shortcuts** use passive local and global event monitors to detect a double tap of Command or Control. Enabling window numbers replaces those monitors with a session event tap that checks key codes and modifiers. It consumes assigned Command-number sequences so the focused app does not also act on them. Taskbar does not read typed text, log keystrokes or replay events. To stop shortcut monitoring, turn off both **Open Applications** and **Window numbers** in **Settings > Behavior**.
- **Screen & System Audio Recording** allows Taskbar to prepare individual window thumbnails while windows are visible and refresh them on hover. Hovering over a minimized window without a saved image also requests a still image. Taskbar records no audio. The in-memory cache has limits of 48 images and 32 MiB. Taskbar keeps a missing window's identity for up to three seconds to reconnect its preview after a brief gap in the app's window list. Turning thumbnails off clears the cache. A saved preview can show older content.
- **Automation** is used to send playback commands to a running Spotify process when you click its controls.

Review permissions in **System Settings > Privacy & Security**. The build script neither grants these permissions nor changes Keychain trust.

## Local data

Taskbar stores preferences, app identifiers and sometimes application paths in the `io.taskbar.app` defaults domain. The launcher scans running apps, `/Applications`, `~/Applications` and `/System/Applications`. App rules use bundle identifiers where possible. Different copies of an app may share an identifier.

The usage integrations are optional and off by default.

- Codex runs the first executable found at `~/.local/bin/codex`, `/opt/homebrew/bin/codex` or `/usr/local/bin/codex`. Enable this only if you trust that installation. Taskbar launches it directly with `app-server --listen stdio://` and requests account rate limits about every two minutes. The CLI uses its own configuration and credentials and may contact OpenAI. Taskbar has no need to read a credential file. Disabling the indicator stops polling.
- Claude reads percentage samples and timestamps from `~/Library/Application Support/Claude/plan-usage-history.json` when available. This desktop file format can change. If multiple accounts share the history, the most recent sample may belong to a different account.
- If configured separately in Claude Code, the status line command receives Claude Code's JSON on standard input and saves only usage percentages, window lengths, reset times and observation times in `~/Library/Application Support/Taskbar/ClaudeUsage.json`. Turning off the indicator stops Taskbar reading the file. To stop the writer, remove the command in Claude Code settings.

To uninstall, quit Taskbar, revoke its permissions, remove the optional status line command, then remove the app. You can also remove Taskbar's defaults and its own Application Support folder. Keep your local signing fingerprint if you plan to rebuild.

## Reporting problems

Use a private maintainer contact for sensitive reports. Include the Taskbar build, macOS version, relevant feature and steps using synthetic windows. Avoid posting private window titles, screenshots of real accounts, usage histories, credentials, Keychain material or Claude Code input.
