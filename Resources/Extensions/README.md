# Your Taskbar extension

Open this folder in your editor. The counter already works. You only need Taskbar and a text editor. There is no build or install step.

## Try it

1. Open **Taskbar Settings > Extensions**. Find the name you chose, click **Show Source** to review the code, then enable it.
2. Click the counter on the bar. Right-click it and choose **Reset**. Under **Options and console**, try changing the label and clicking **Apply Settings**.
3. Edit [index.js](index.js). Change the tooltip inside `render()`, save, then hover over the counter. Taskbar checks for edits about once a second.
4. To move the button, open **Settings > Layout**. Use **Options and console** for additional displays and Presentation Mode.

## Build with an AI agent

Start a session in this folder and paste the following prompt. Replace the battery example with your idea.

> Read README.md, taskbar.d.ts and index.js here. Replace the counter in index.js with a battery indicator that turns red below 20% and opens Battery settings when clicked. Handle Macs without a battery. Declare the access it uses, explain how to test it and leave enabling it to me.

The three files are enough to get started offline. If your agent has the Taskbar MCP server configured, it can also call `taskbar_extension_guide` for the installed app's current API.

## How it works

Taskbar loads only `index.js` in this folder. Keep the folder under `~/.config/taskbar/extensions/` with its `.taskbar` suffix. Its path identifies the extension. Change `name` in the script to rename the button without changing the path.

[taskbar.d.ts](taskbar.d.ts) lists every API, return type and permission label. The first line of `index.js` points editors to that file. Keep the runtime code in one UTF-8 JavaScript file up to 128 KB.

- Call `taskbar.extension({...})` once. The top level runs even when disabled so Taskbar can read the definition. Put data access and actions inside callbacks.
- Return text or an icon from `render()`. You can add a tooltip, color, badge, popover and right-click menu. Use SF Symbol names for icons.
- Use `refresh` for periodic updates, from `"1s"` to `"24h"`. Each invocation gets a fresh JavaScriptCore context and eight seconds to finish. There are no imports, Node.js, DOM, timers, shell or direct file access.
- `onClick()` and `onMenu(id)` run before the next render. To open a URL or system setting, call the corresponding API inside one of these handlers.
- Use `taskbar.settings` for user-editable strings and `taskbar.storage` for persistent strings (16 KB per extension). Keep secrets out of settings, storage and logs.
- List every access in `permissions`. The counter declares `"storage"`. Battery status uses `"system:battery"`, and opening Battery settings uses `"settings:battery"`. HTTPS JSON requests use `"network:example.com"` with the actual hostname.

## Troubleshooting and sharing

Check the extension row for errors. Use `console.log(...)` and **Options and console** for diagnostics. Compare **Requested** with **Observed** after testing each action. These labels are informational. Only run code you trust. Disable the extension before letting someone else or an agent rewrite it.

To share it, copy this whole folder. The recipient can put it directly in their extensions directory, review the script and enable it.

To remove it, open **Settings > Extensions**, click the trash icon beside **Show Source** and confirm **Move to Trash**. This moves the whole project folder, including any extra files. Taskbar keeps script settings and stored data. Layout and visibility reset. Restore the folder to its original location and enable it again to resume.
