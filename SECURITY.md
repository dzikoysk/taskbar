# Security and privacy

Taskbar runs as a macOS menu bar app outside the App Sandbox. It has no built-in telemetry, updater or remote control service. Build from a source tree you trust. Review the code and the signing identity before granting a locally built application access to other windows.

## macOS permissions

- **Accessibility** allows Taskbar to read window titles, geometry and focus, inspect Dock badges and control windows. Window fitting can resize the active window. Show Desktop acts on eligible visible windows across displays. Exclusion is a display preference. Taskbar still discovers excluded apps and window fitting and Show Desktop can still affect them.
- **Keyboard shortcuts** use passive local and global event monitors for a solo Command tap. Enabling window numbers replaces those monitors with a session event tap that checks key codes and modifiers. It consumes assigned Command-number sequences so the focused app does not also act on them. Taskbar does not read typed text, log keystrokes or replay events. To stop shortcut monitoring, turn off both **Open Applications with Command** and **Window numbers** in **Settings > Behavior**.
- **Screen & System Audio Recording** allows Taskbar to prepare individual window thumbnails while windows are visible and refresh them on hover. The preview code captures still images without recording audio. It keeps an in-memory cache with limits of 48 images and 32 MiB. Turning thumbnails off clears the cache. A saved preview can show older content.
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
