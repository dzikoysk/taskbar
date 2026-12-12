taskbar.extension({
  name: "Codex",
  description: "Runs the signed-in Codex CLI every two minutes. It may contact OpenAI.",
  icon: "codex",
  permissions: ["usage:codex"],
  refresh: "2m",
  render() {
    const usage = taskbar.usage.codex()
    if (!usage) return { text: "–", tooltip: "Codex CLI usage unavailable" }
    return { text: Math.round(usage.percent) + "%", tooltip: "Codex " + usage.detail }
  }
})
