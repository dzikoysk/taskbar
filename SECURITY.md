# Security and privacy

Taskbar runs as a macOS menu bar app outside the App Sandbox. It has no built-in telemetry or remote control service. Review the source and signing identity before granting access to other windows.

## Updates and trust

The GitHub build is distributed without Apple Developer ID or notarization. Verify the source of the first download separately. A checksum downloaded from the same location can detect corruption but does not authenticate the publisher. If in doubt, build from reviewed source. The default source build omits Sparkle.

In builds with updates, manual checks and optional daily checks contact GitHub Releases and its download hosts. GitHub receives normal request metadata such as your IP address and the app version. Taskbar supplies no GitHub token, window list, screenshots or usage readings. Background checks and automatic installation start off. Review them in **Settings > Updates**.

The main app keeps its hardened runtime. A separate ad hoc signed helper runs Sparkle without the main app's entitlements. It uses standard input for a fixed set of update preferences and manual checks. Sparkle verifies the signed feed and verifies the archive before extraction with the public key in the installed app. Keep the two signing keys private. See [release procedures](RELEASING.md) for the trust model and recovery limits.

## macOS permissions

- **Accessibility** allows Taskbar to read window titles, geometry and focus, inspect Dock badges and control windows. Window fitting can resize the active window. Show Desktop acts on eligible visible windows across displays. Exclusion is a display preference. Taskbar still discovers excluded apps and window fitting and Show Desktop can still affect them.
- **Calendars** is optional. macOS requires Full Access to read events. The built-in agenda reads events when enabled. It checks links, locations and notes locally for meeting URLs. It saves calendar identifiers and preferences, never event content. Clicking Join opens the meeting link in your default handler. Extensions approved for `calendar:read` can independently read all accessible calendars, including event descriptions and locations. Calendar filters apply only to the built-in agenda.
- **Spaces** uses read-only, undocumented macOS functions to match Accessibility windows to WindowServer IDs and active desktops. If the functions are missing, Taskbar falls back to the windows reported by Accessibility and discards pending desktop restores when Spaces change.
- **Keyboard shortcuts** use passive local and global event monitors to detect a double tap of Command or Control. Enabling window numbers replaces those monitors with a session event tap that checks key codes and modifiers. It consumes assigned Command-number sequences so the focused app does not also act on them. Taskbar does not read typed text, log keystrokes or replay events. To stop shortcut monitoring, turn off both **Open Applications** and **Window numbers** in **Settings > Behavior**.
- **Screen & System Audio Recording** allows Taskbar to prepare individual window thumbnails while windows are visible and refresh them on hover. Hovering over a minimized window without a saved image also requests a still image. The preview feature captures no audio. The in-memory cache has a 32 MiB cost limit. Taskbar keeps a missing window's identity for up to three seconds to reconnect its preview after a brief gap in the app's window list. Turning thumbnails off clears the cache. A saved preview can show older content.
- **Audio mixer** uses Core Audio process taps for apps you mute or turn down. Audio is processed in memory and never saved or transmitted. The mixer stores app identifiers, levels, device identifiers and preferences locally. Reset app volumes to clear the saved levels and stop the taps. Device controls change macOS defaults and may take exclusive access to an idle endpoint until you enable it or quit. These controls do not capture microphone samples or guarantee privacy.
- **Automation** is used to send playback commands to a running Spotify process when you click its controls. Dock controls ask System Events for the current position and auto-hide setting only on request. Before changing the Dock, Taskbar saves those two values in local preferences so you can restore them in Behavior.

Review permissions in **System Settings > Privacy & Security**. The build script neither grants these permissions nor changes Keychain trust.

## Local data

Taskbar stores preferences, app identifiers and sometimes application paths in the `io.taskbar.app` defaults domain. The launcher scans running apps, `/Applications`, `~/Applications` and `/System/Applications`. App rules use bundle identifiers where possible. Different copies of an app may share an identifier.

Files is bundled inside Taskbar and runs as a separate app. The window and popup share pinned paths, Recent folders and hidden file preferences through Taskbar’s local preferences. macOS can request folder access separately for Files. Presentation Mode does not hide an open Files window. Quit Files before removing Taskbar and remove the optional shortcut in ~/Applications if you created it.

The optional “Reveal in Finder” redirect sets the current user’s macOS `NSFileViewer` preference. Supporting apps send the selected file path to Files. Taskbar does not monitor or close Finder windows for this feature. Disable the redirect before uninstalling to restore your previous viewer.

Files uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for local interactive terminals. Opening a terminal runs your zsh login scripts and commands with your account’s permissions. Browsing does not change an existing shell’s working directory. Hiding a terminal keeps its processes alive. Files asks before closing live sessions. Scrollback stays in memory. Your shell and programs can save their own history and logs.

The usage integrations are optional and off by default.

- Codex runs the first executable found at `~/.local/bin/codex`, `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`, `/usr/bin/codex` or `/bin/codex`. Enable this only if you trust that installation. Taskbar launches it directly with `app-server --listen stdio://` and requests account rate limits about every two minutes. The CLI uses its own configuration and credentials and may contact OpenAI. Taskbar has no need to read a credential file. Disabling the indicator stops polling.
- Claude reads percentage samples and timestamps from `~/Library/Application Support/Claude/plan-usage-history.json` when available. This desktop file format can change. If multiple accounts share the history, the most recent sample may belong to a different account.
- If configured separately in Claude Code, the status line command receives Claude Code's JSON on standard input and saves only usage percentages, window lengths, reset times and observation times in `~/Library/Application Support/Taskbar/Hooks/`. Turning off the indicator stops Taskbar reading the file. To stop the writer, remove the command in Claude Code settings.

To uninstall, restore the Dock in Behavior if desired, quit Taskbar, revoke its permissions, remove the optional status line command, then remove the app. You can also remove Taskbar's defaults and its own Application Support folder. Keep your local signing fingerprint if you plan to rebuild.

## JavaScript extensions

The optional `--mcp` server communicates over standard input and output. Its only tool, `taskbar_extension_guide`, returns the bundled API, example and development instructions. It does not expose installed scripts, settings, usage readings or window data. Taskbar does not register itself with AI clients. A coding agent's own file and terminal permissions are separate.

Only put trusted scripts in `~/.config/taskbar/extensions/`. Taskbar loads top-level `.js` files and the `index.js` inside each direct `.taskbar` project folder. Taskbar evaluates top-level JavaScript to read each definition, including disabled scripts, with data and action APIs unavailable during inspection. Enabling a script runs its handlers. Changes to an enabled file reload automatically. Replacing a file at the same path can keep its enabled state. Disable it before replacing it with someone else's code.

A project's optional `manifest.json` can load additional sibling scripts before its entry point. Each invocation runs in a separate JavaScriptCore worker for up to eight seconds, or twenty with process access. Treat extensions as trusted code. They can send data to any HTTPS host. **Process access allows running a program with your account's permissions and arguments chosen by the script.** A program can reach beyond the script's declared file or network access.

**Requested** lists declarations. Local extensions need approval for privileged requests, including filesystem paths, calendar events, window data, shortcuts, clipboard, notifications, app controls and Keychain fields. Changing these requests disables the extension until enabled again. Ordinary storage, battery, HTTPS, published data and link labels are informational. **Observed** lists API calls from completed runs. It cannot cover all effects of a program, a crash or a timeout. Presentation Mode hides extensions by default and leaves background work running.

Ordinary settings and storage are plaintext preferences keyed by extension ID. Secret settings use separate Keychain entries per extension ID and field. Scripts with access can read and transmit these values. Clear secrets in extension options and apply changes before removing a script. Settings, storage, Keychain entries and plaintext hook samples persist after removal. Restoring the same path can reuse them. Console messages stay in memory. All extensions can read published values. Keep private data out of logs, hooks and published values.

## Reporting problems

Use a private maintainer contact for sensitive reports. Include the Taskbar build, macOS version, relevant feature and steps using synthetic windows. Avoid posting private window titles, screenshots of real accounts, usage histories, credentials, Keychain material or Claude Code input.
