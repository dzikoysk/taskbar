/// <reference path="../../../Resources/Extensions/taskbar.d.ts" />
const root = "~/Downloads"
const { ui, state, fs } = taskbar
const pins = () => JSON.parse(taskbar.storage.get("pins") || "[]")

function navigate(path) {
  state.set("folder", path)
  state.set("error", "")
  state.set("filter", "")
  state.set("offset", 0)
}

taskbar.extension({
  name: "Download browser",
  icon: "folder",
  permissions: [
    "files:read:~/Downloads/**",
    "files:write:~/Downloads/**",
    "clipboard:write",
    "storage"
  ],

  onAction(id, path) {
    const folder = state.get("folder", root)
    const offset = state.get("offset", 0)
    if (id === "folder") navigate(folder + "/" + path.split("/").pop())
    if (id === "home") navigate(root)
    if (id === "up") navigate(folder.slice(0, folder.lastIndexOf("/")) || root)
    if (id === "open") fs.open(path)
    if (id === "reveal") fs.reveal(path)
    if (id === "copy") taskbar.clipboard.write(path)
    if (id === "drop")
      taskbar.storage.set("pins", JSON.stringify([...new Set([...path, ...pins()])]))
    if (id === "pin") {
      const paths = pins()
      taskbar.storage.set(
        "pins",
        JSON.stringify(paths.includes(path) ? paths.filter(p => p !== path) : [path, ...paths])
      )
    }
    if (id === "filter") {
      state.set("filter", path)
      state.set("offset", 0)
    }
    if (id === "next") state.set("offset", offset + 20)
    if (id === "prev") state.set("offset", Math.max(offset - 20, 0))
    if (id === "pinned") navigate("")
    if (id === "new" || id === "mkdir") {
      try {
        if (id === "new") fs.createFile(folder, path)
        else fs.createFolder(folder, path)
        state.set("error", "")
      } catch (error) {
        state.set("error", String(error))
      }
    }
  },

  render() {
    const popover = { width: 430, children: [] }
    if (!taskbar.visible) return { popover }
    const folder = state.get("folder", root)
    const filter = state.get("filter", "")
    const paths = pins()
    const rows = [
      ui.row([
        ui.button("Downloads", "home"),
        ui.button("Pinned", "pinned"),
        ui.spacer(),
        ...(folder && folder !== root ? [ui.button("Up", "up")] : [])
      ]),
      ui.caption(folder || "Pinned"),
      ui.input(filter, "filter", { placeholder: "Filter and press Return" })
    ]
    if (!folder) rows.push(ui.drop("Drop files from Downloads to pin them", "drop"))
    try {
      if (folder) fs.watch(folder)
      const all = folder
        ? fs
            .list(folder)
            .sort(
              (a, b) => Number(b.directory) - Number(a.directory) || b.modified - a.modified
            )
        : paths.map(path => ({ path, name: path.split("/").pop() }))
      const results = all.filter(f => f.name.toLowerCase().includes(filter.toLowerCase()))
      const offset = Math.min(
        state.get("offset", 0),
        Math.max(0, Math.ceil(results.length / 20) - 1) * 20
      )
      for (const f of results.slice(offset, offset + 20))
        rows.push(
          ui.file(f.path, f.directory ? "folder" : "open", {
            menu: [
              { id: "copy", title: "Copy Path" },
              { id: "pin", title: paths.includes(f.path) ? "Unpin" : "Pin" },
              { id: "reveal", title: "Reveal in Finder" }
            ]
          })
        )
      if (!results.length) rows.push(ui.caption("No files"))
      if (results.length > 20)
        rows.push(
          ui.row([
            ...(offset ? [ui.button("Previous", "prev")] : []),
            ui.spacer(),
            ...(offset + 20 < results.length ? [ui.button("Next", "next")] : [])
          ])
        )
      if (folder)
        rows.push(
          ui.divider(),
          ui.row([
            ui.input("", "new", { placeholder: "New file name ↵" }),
            ui.input("", "mkdir", { placeholder: "New folder name ↵" })
          ])
        )
      if (state.get("error")) rows.push(ui.caption(state.get("error"), { color: "red" }))
    } catch (error) {
      rows.push(ui.caption(String(error)))
    }
    return { popover: { ...popover, children: rows } }
  }
})
