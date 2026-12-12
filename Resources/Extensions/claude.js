taskbar.extension({
  name: "Claude",
  description: "Reads local Claude usage history and optional Claude Code status line data.",
  icon: "claude",
  permissions: ["usage:claude"],
  refresh: "10s",
  render() {
    const usage = taskbar.usage.claude()
    if (!usage) return { text: "–", tooltip: "Open Claude’s Usage settings or use Claude Code to update the reading." }
    return { text: Math.round(usage.percent) + "%", tooltip: "Claude " + usage.detail }
  }
})
