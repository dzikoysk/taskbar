/// <reference path="./taskbar.d.ts" />
// For an interactive panel example and access rules, see README.md.
// Save this file to reload. Click the indicator to count, right-click to reset.

taskbar.extension({
  name: "Counter",
  description: "My first Taskbar extension",
  icon: "plus.circle",
  permissions: ["storage"],
  settings: { label: "Count" },
  refresh: "1m",

  render() {
    const count = Number(taskbar.storage.get("count") || "0")
    return {
      text: taskbar.settings.label + " " + count,
      tooltip: "Click to increment",
      menu: [{ id: "reset", title: "Reset counter" }]
    }
  },

  onClick() {
    const next = Number(taskbar.storage.get("count") || "0") + 1
    taskbar.storage.set("count", String(next))
    console.log("Count", next)
  },

  onMenu(id) {
    if (id === "reset") taskbar.storage.set("count", "0")
  }
})
