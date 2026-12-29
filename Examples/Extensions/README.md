# Taskbar extension examples

Copy one `.taskbar` folder into `~/.config/taskbar/extensions/`. Open **Taskbar Settings → Extensions**, review **Show Source**, then enable it. To keep editor hints after copying, put [taskbar.d.ts](../../Resources/Extensions/taskbar.d.ts) next to the copied `index.js` and change the reference on its first line to `./taskbar.d.ts`.

- [VLC](VLC.taskbar/index.js) listens for VLC audio activity and adds an Open action to the built-in player. It needs no separate button.
- [Git](Git.taskbar/index.js) shows the active branch automatically. Click **Trust Repository** below the path in Files to remember that checkout path across restarts. Right-click a file and choose **Git → Forget Repository Trust** to revoke it. **Dismiss** hides the prompt for this session. An optional path in **Options** pins and trusts one checkout until you clear it. The branch button refreshes status. Showing the branch on Taskbar is optional. Only use a trusted checkout because Git can run configured filters.
- [Calendar](Calendar.taskbar/index.js) displays a month grid, a daily agenda and Join links. Enable Calendar access in Taskbar first. The example reads all calendars available to Taskbar, independently of the built-in calendar filters.
- [Files](Files.taskbar/index.js) browses Downloads and its subfolders. Open, drag, preview or right-click a file. Drop files from Downloads onto the Pinned page. Press Return in either creation field to create an empty file or folder. It never replaces existing files.
- [Credits](Credits.taskbar/index.js) shows your OpenRouter balance and adds Codex usage if that provider is enabled. Enter your OpenRouter API key under **Options**, then apply settings. It requests the balance every five minutes and when you click Refresh.

The [authoring guide](../../Resources/Extensions/README.md) explains the callbacks, data access, settings and local testing. The bundled [Claude](../../Resources/Extensions/claude.js) and [Codex](../../Resources/Extensions/codex.js) providers are also plain JavaScript.
