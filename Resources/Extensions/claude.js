taskbar.extension({
  name: "Claude",
  description: "Reads local Claude usage history and optional Claude Code status line data.",
  icon: "claude",
  permissions: ["usage:claude"],
  refresh: "10s",
  render() {
    const usage = taskbar.usage.claude()
    if (!usage) return { text: "–", tooltip: "No recent usage. Open Claude in the macOS menu bar or use an interactive Claude Code session." }
    return { text: (usage.stale ? "~" : "") + Math.round(usage.percent) + "%", tooltip: "Claude\n" + usage.detail }
  }
})
