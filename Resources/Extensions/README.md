# Your Taskbar extension

Open this folder in your editor. The counter already works. You only need Taskbar and a text editor. There is no build or install step.

## Try it

1. Open **Taskbar Settings > Extensions**. Find the name you chose, click **Show Source** to review the code, then enable it.
2. Click the counter on the bar. Right-click it and choose **Reset**. Under **Options**, try changing the label and clicking **Apply Settings**.
3. Edit [index.js](index.js). Change the tooltip inside `render()`, save, then hover over the counter. Taskbar watches the project for edits.
4. To move the button, open **Settings > Layout**. Use **Options** for additional displays and Presentation Mode.

## Build with an AI agent

Start a session in this folder and paste the following prompt. Replace the battery example with your idea.

> Read README.md, taskbar.d.ts and index.js here. Replace the counter in index.js with a battery indicator that turns red below 20% and opens Battery settings when clicked. Handle Macs without a battery. Declare the access it uses, explain how to test it and leave enabling it to me.

The three files are enough to get started offline. If your agent has the Taskbar MCP server configured, it can also call `taskbar_extension_guide` for the installed app's current API.

## How it works

Keep the folder under `~/.config/taskbar/extensions/` with its `.taskbar` suffix. Its path identifies the extension. Change `name` in the script to rename the button. To split up a project, add a `manifest.json` containing `{"scripts":["helpers.js","views.js"]}`. Taskbar loads those sibling files in order before `index.js`, sharing one scope. Keep the combined JavaScript under 128 KB.

Call `taskbar.extension({...})` once. Taskbar evaluates top-level code even when disabled to inspect the definition. Put data access and side effects in callbacks. Each invocation gets a new JavaScriptCore context. There are no imports, Node.js, DOM or timers. The deadline is eight seconds, or twenty with process access. The returned view must fit in 128 KB.

### Build a panel

Replace the counter with this example. A button sends its action ID to JavaScript. Taskbar then calls `render()` again and updates the open panel.

```js
const { ui, state } = taskbar
taskbar.extension({
  name: "Progress",
  icon: "checkmark.circle",

  onAction(id, value) {
    state.set("fraction", id === "reset" ? 0 : value)
  },

  render() {
    const value = state.get("fraction", 0)
    return {
      text: Math.round(value * 100) + "%",
      popover: {
        title: "Progress",
        children: [
          ui.slider("Done", "adjust", { value }),
          ui.row([
            ui.caption("This session"),
            ui.spacer(),
            ui.button("Reset", "reset")
          ])
        ]
      }
    }
  }
})
```

Use a symbol name, a bundled logo such as `logo:github`, or a local `./icon.svg` or `./icon.png` up to 1 MB. Set `style: {template:false}` for original colors. Use `inline` for several labels and icons. A string popover still works. A panel sizes to its content and scrolls past its height limit.

### State and events

- Each invocation calls `setup()`, then the relevant action or event handler, then `render()`. A click calls `onClick`, a menu selection calls `onMenu`, and panel controls call `onAction`. Use these interaction handlers for opening URLs, launching apps, activating windows, writing the clipboard and creating files.
- Keep session JSON in `taskbar.state` and persistent strings in `taskbar.storage` (16 KB, plaintext, declare `storage`). Saving settings, disabling, reloading or quitting clears session state. Use `refresh` from `"1s"` to `"24h"` or return an earlier `refreshAt` in Unix milliseconds.
- To receive changes, call `taskbar.events.subscribe("calendar")` in setup and declare `events:calendar`. For global shortcuts, use `shortcut:ctrl+alt+g` with modifiers in ctrl, alt, shift, cmd order. Include Control or Command. These observe other apps without suppressing their shortcuts and may need Accessibility.
- A rich popover triggers `show` and `hide`. Skip expensive work until `taskbar.visible` is true. Call `taskbar.fs.watch(path)` each render to subscribe to changes. Watch a folder for changes to its immediate entries. The fallback can also trigger a refresh.
- Publish a JSON value with `taskbar.publish(value)` each render. All enabled extensions can read it. Use `taskbar.published("local.Example.taskbar/index.js")` and declare `published:local.Example.taskbar/index.js`. For bundled providers use the filename without `.js`. Readers refresh on changes. Never publish secrets.
- To receive a JSON document over stdin, pipe it to the app executable with `--extension-hook local.Example.taskbar/index.js`. The enabled script's `onHook(input)` returns a line of text. Use `taskbar.hook.save(sample)` inside that callback to save up to 16 KB of plaintext JSON. Read the latest sample with `taskbar.hook.read()` during render. Hook input is limited to 1 MB. Hook callbacks run separately without normal settings or privileged grants.

### Provide a media source

Declare `media:provide` to use the built-in player. A provider has one source identified by its extension ID. Its name comes from the manifest. Taskbar draws the player and handles source priority, pins and display placement. The provider has no separate tray button.

Keep playback discovery in the provider. Taskbar only shows sessions that an enabled extension publishes. For a source without a desktop target, publish the current title and supported controls, route actions to that same session, and return `{ media: null }` when it disappears. An audio activity event alone cannot identify a playing tab.

For a macOS app with a playback notification and standard Apple event commands, use `taskbar.extension(taskbar.media.desktopPlayer(options))`. See the bundled [Spotify extension](spotify.js) for a working example. Supply the app name, bundle ID, four-character Apple event class and exact notification name. The helper reads `Player State`, `Name` and `Artist` by default. For other formats, supply a `decode(info)` function that returns `Playing`, `Paused` or `Stopped` in its `state` field. Other states are ignored.

This helper declares the audio, notification and app exit subscriptions, plus `media:provide` and `media:control:<bundle ID>:<event class>`. Taskbar sends only previous, play/pause and next commands to the running app on a user click. The same buttons appear in window previews even while the app is idle. Desktop controls go directly to the running app and bypass the script’s `onAction` handler. The helper keeps a paused track available for 30 seconds. Use a custom provider below for apps with a different control protocol.

Subscribe in `setup()` and declare the exact matching permission. For example, `audio:org.videolan.vlc` needs `events:audio:org.videolan.vlc`. The first event reports current output activity. Changes arrive as a boolean in `onEvent(name, data)`. An active stream can include silence.

When a player publishes distributed notifications, subscribe to `notification:<exact name>` with `events:notification:<exact name>`. Taskbar passes the flat string, number and boolean fields from the notification. There is no initial notification. Treat every field as untrusted. Never execute its contents. Validate IDs and restrict artwork to known hosts and paths. Taskbar queues notifications in order while an extension is busy. It skips consecutive pending duplicates and drops the oldest pending notification when the queue reaches 32 entries.

Keep the translated track in `taskbar.state` and return it from `render()`. For example, a provider with playback support could return

```js
return {
  media: {
    title: "Morning episode",
    artist: "Example podcast",
    playing: true,
    buttons: [{ id: "save", icon: "heart", label: "Save episode" }],
    controls: ["open", "previous", "playPause", "next"]
  }
}
```

Return `{ media: null }` when stopped. A paused track uses `playing: false`. Title and artist are optional, up to 256 characters each. Only advertise actions your provider can perform. For custom providers without a desktop target, clicking the title sends `onAction("media:open", null)`. The other actions use `media:previous`, `media:playPause` and `media:next`. The provider handles these through the app’s own API with separately declared permissions. Neither the audio event nor the provider grant controls another app.

Add up to four custom buttons with unique IDs, SF Symbol names and accessible labels. A click calls `onAction("media:button:save", null)` for the example above, including when you use a desktop target. For a track-specific action, include the track ID in the button ID and check it against the current track when handling the click.

Media providers can put boolean settings in both **Layout → Media player** and their own **Options**. These switches apply immediately and preserve playback state. Set `accent: true` on a media button to use the taskbar accent color.

```js
// Pass this object as settings in taskbar.extension().
const settings = {
  showStar: { type: "boolean", player: true, label: "Show star", default: true },
  tintStar: { type: "boolean", player: true, label: "Accent favorites", default: false, enabledBy: "showStar" }
}
// In render(), after building the track
if (taskbar.settings.showStar) {
  track.buttons = [{ id: "star", icon: "star", label: "Favorite", accent: taskbar.settings.tintStar }]
}
```

Use `help` for a tooltip. `enabledBy` names an earlier player switch and disables editing while that switch is off. Check the parent setting in your script too. To withhold a secret when a switch is off, set `gatesSecret` to its key and declare `secret:<key>` in permissions. Use `oauth.enabledBy` for a connected account.

For cover art, declare `media:artwork:images.example.com` and set `media.artwork` to an HTTPS URL on that exact host. Taskbar loads JPEG or PNG files up to 1 MB without redirects while album covers are enabled (the default). Keep the normal icon as a fallback. For desktop players like [Spotify](spotify.js) that expose the Apple event properties `current track` (`pTrk`) and `artwork url` (`aUrl`), pass `artworkHost` to `desktopPlayer` and declare the same host permission. When no direct URL is supplied, Taskbar queries the running player for the cover. The script never receives the result.

### Extend Files

Taskbar hosts the script. Keep it running alongside the Files app bundled with the same copy of Taskbar. Enable `files:context` to receive the active pane’s folder, selection, tab and split state. This exposes paths even when Files is in the background. File contents, programs and clipboard access have separate grants.

```js
taskbar.extension({
  name: "Pane tools",
  permissions: ["files:context", "clipboard:write"],

  render() {
    const pane = taskbar.files.context()
    if (!pane?.directory) return { files: {} }
    return {
      files: {
        toolbar: { id: "terminal", title: "Terminal", icon: "terminal" },
        menu: [{ id: "copy", title: "Copy file name" }],
        preview: pane.selection?.split("/").pop()
      }
    }
  },

  onAction(id, path) {
    if (id === "terminal") taskbar.files.showTerminal()
    if (id === "copy") taskbar.clipboard.write(path.split("/").pop())
  }
})
```

- Navigation, selection, tab and pane changes trigger `onEvent("browser")` and a render. Rapid changes are combined. A disconnected window returns `null`. Use `refresh` or file watches for external changes.
- Returning only `files` keeps the extension off the bar. Add `text` or `icon` to show a tray item too. Extensions only customize the full Files window. Users can move or hide **Extension menus** independently for files and folders in **View options → Context Menu**. Toolbar buttons and notices stay available even when the row menu is hidden.
- Set `toolbar.placement` to `"path"` for an accent-colored action after the active folder. It hides during search and path editing. The default toolbar position is in the tab strip.
- Toolbar and notice actions send `null`. If a render includes buttons or row actions, define `onAction(id, path)`. Right-clicking an active-pane row sends its absolute path, which can differ from the selected path. Use unique action IDs. A Files click can show the pane terminal without sending keystrokes or replacing its session.
- A `notice` appears below the path. Supply text and two actions, including a dismiss action. Handle each ID in `onAction` and omit the notice in later renders when dismissed.
- Use `location` for a sidebar folder, `decorations` for short row labels keyed by absolute path with optional `color` and `tooltip`, `preview` for four lines above the normal inspector and `titleSuffix` for the window title. The first title suffix in extension order wins. Keep the whole render under 128 KB. Combined Files contributions share 1 MB.
- The Git example in `Examples/Extensions/Git.taskbar` shows the branch automatically. Click **Trust Repository** in Files to save the exact checkout path in local plugin storage. This includes any future checkout at that path. Right-click a row and choose **Git → Forget Repository Trust** to revoke it. **Dismiss** lasts until the session ends. The optional sidebar checkout stays trusted until you clear its path in Options. Click the branch to refresh. Right-click a row to copy the branch or a relative path. The count includes deleted entries. Green A marks added or untracked files, orange M marks modifications, blue R marks renames and red ! marks conflicts. A folder dot prioritizes conflicts, then modifications, renames and additions. Hover a badge for staging details or folder counts. Only configure repositories you trust. Git can execute filters defined in your configuration.

### Connect an OAuth account

Declare one OAuth provider per extension. Taskbar adds **Connect**, **Reconnect** and **Disconnect** in **Settings → Extensions → Options**. Copy the redirect URI shown there into the provider’s desktop app registration. Omit `clientID` if users register their own apps. Never include a client secret.

```js
taskbar.extension({
  name: "Reader",
  oauth: {
    authorizationURL: "https://login.example.org/authorize",
    tokenURL: "https://login.example.org/token",
    apiHost: "api.example.org",
    scopes: ["read"],
    clientID: "public-desktop-client"
  },
  async render() {
    if (!taskbar.oauth.connected) return { text: "Connect in Options" }
    if (!taskbar.oauth.available) return { text: "Reconnect in Options" }
    const response = await taskbar.oauth.request("https://api.example.org/unread")
    return { text: response.ok ? String(response.json().count) : "Unavailable" }
  }
})
```

Use a public client that accepts custom redirect schemes, authorization code with S256 PKCE, and form-encoded token requests. The first token response must include a bearer access token, `expires_in` in seconds and a refresh token. Refresh can reuse or rotate that token. Use HTTPS endpoints without query strings or fragments. Optional `dashboardURL` and `instructions` help users register a client. Set `enabledBy` to a boolean setting key to suspend access while it is off. Account changes clear session state by default. List only account-independent keys in `preserveState` to keep data such as the current player title across sign-ins.

Taskbar declares `oauth:<apiHost>` and `network:<apiHost>` automatically. Check `taskbar.oauth.scopes` for granted permissions. The request method takes the same options as `taskbar.http.request` and adds Authorization for the exact HTTPS host on port 443. Redirects are blocked. The API does not expose token strings. Event callbacks and their immediate render receive connection status only. Return a near-future `refreshAt` for a separate render, as in [Spotify](spotify.js).

Disconnect before removing or renaming an extension or changing provider details. The extension path, endpoints, API host, declared client ID and scopes identify the account in Keychain. Disconnect removes local credentials. Revoke access separately with the provider.

### Access and credentials

See [taskbar.d.ts](taskbar.d.ts) for the full list of APIs and access labels. Review all scripts before enabling. Taskbar asks before granting a local extension privileged access and disables it if that set changes. Standard HTTPS, published values, storage, battery and link labels are informational. A script can send data to any HTTPS host. Granting a process allows a program to run as you, including with arguments chosen by the author.

For an API token declare `settings: {key: {type:"secret", label:"API key"}}`. Enter it in **Options** and click **Apply Settings**. This stores the key in Keychain. Inside an async callback use `await taskbar.fetchJSON(url, {headers: {Authorization: "Bearer " + taskbar.secrets.key}})` after checking the key is set. Declare `network:example.com` with the actual hostname. Use `taskbar.http.request` to inspect status and response headers. Taskbar supports HTTPS with no redirects and a 1 MB response limit. Keep secrets out of ordinary settings, storage, source, hook samples, diagnostics and rendered output.

Use exact file paths or a subtree like `files:read:~/Downloads/**`. File creation requires a separate directory write grant. Symlinks may be rejected. Calendar access needs both `calendar:read` and macOS Full Access granted to Taskbar. Events and files use millisecond timestamps. A process handle lasts only for the current invocation. Read stdout with `finish()` (1 MB) or `readLine()` (lines over 64 KB are skipped). The JSON-RPC helper handles sequential line-delimited calls.

### Sharing and troubleshooting

See the [calendar, file browser and credits examples](https://github.com/dzikoysk/taskbar/tree/main/Examples/Extensions). Copy the entire project folder to share it. A recipient can review **Show Source** before enabling. Select the extension to check errors and expand **Console** for `console.log` output. Compare **Requested** with **Observed** after testing each action. Crashes, timeouts and child program activity can leave gaps.

Disable the extension before letting someone else or an agent rewrite it. To remove it, use **Move to Trash** in **Settings → Extensions**. This moves the project folder including its extra files. Settings, storage, Keychain entries and hook samples persist. Clear secret fields and apply settings before removal if you want to delete those entries.
