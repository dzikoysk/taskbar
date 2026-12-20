# Your Taskbar extension

Open this folder in your editor. The counter already works. You only need Taskbar and a text editor. There is no build or install step.

## Try it

1. Open **Taskbar Settings > Extensions**. Find the name you chose, click **Show Source** to review the code, then enable it.
2. Click the counter on the bar. Right-click it and choose **Reset**. Under **Options and console**, try changing the label and clicking **Apply Settings**.
3. Edit [index.js](index.js). Change the tooltip inside `render()`, save, then hover over the counter. Taskbar watches the project for edits.
4. To move the button, open **Settings > Layout**. Use **Options and console** for additional displays and Presentation Mode.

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
const {ui, state} = taskbar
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
      popover: {title: "Progress", children: [
        ui.slider("Done", "adjust", {value}),
        ui.row([ui.caption("This session"), ui.spacer(), ui.button("Reset", "reset")])
      ]}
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

### Access and credentials

See [taskbar.d.ts](taskbar.d.ts) for the full list of APIs and access labels. Review all scripts before enabling. Taskbar asks before granting a local extension privileged access and disables it if that set changes. Standard HTTPS, published values, storage, battery and link labels are informational. A script can send data to any HTTPS host. Granting a process allows a program to run as you, including with arguments chosen by the author.

For an API token declare `settings: {key: {type:"secret", label:"API key"}}`. Enter it in **Options and console** and click **Apply Settings**. This stores the key in Keychain. Inside an async callback use `await taskbar.fetchJSON(url, {headers: {Authorization: "Bearer " + taskbar.secrets.key}})` after checking the key is set. Declare `network:example.com` with the actual hostname. Use `taskbar.http.request` to inspect status and response headers. Taskbar supports HTTPS with no redirects and a 1 MB response limit. Keep secrets out of ordinary settings, storage, source, hook samples, diagnostics and rendered output.

Use exact file paths or a subtree like `files:read:~/Downloads/**`. File creation requires a separate directory write grant. Symlinks may be rejected. Calendar access needs both `calendar:read` and macOS Full Access granted to Taskbar. Events and files use millisecond timestamps. A process handle lasts only for the current invocation. Read stdout with `finish()` (1 MB) or `readLine()` (lines over 64 KB are skipped). The JSON-RPC helper handles sequential line-delimited calls.

### Sharing and troubleshooting

See the [calendar, file browser and credits examples](https://github.com/dzikoysk/taskbar/tree/main/Examples/Extensions). Copy the entire project folder to share it. A recipient can review **Show Source** before enabling. Under **Options and console**, check errors and `console.log` output. Compare **Requested** with **Observed** after testing each action. Crashes, timeouts and child program activity can leave gaps.

Disable the extension before letting someone else or an agent rewrite it. To remove it, use **Move to Trash** in **Settings → Extensions**. This moves the project folder including its extra files. Settings, storage, Keychain entries and hook samples persist. Clear secret fields and apply settings before removal if you want to delete those entries.
