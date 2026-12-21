const historyPath = "~/Library/Application Support/Claude/plan-usage-history.json"
const legacyPath = "~/Library/Application Support/Taskbar/ClaudeUsage.json"
const windows = [
  [300, "5h", "five_hour", "fh"],
  [10080, "7d", "seven_day", "sd"]
]
const valid = n => Number.isFinite(n) && n >= 0 && n <= 100

function read(path) {
  try {
    return taskbar.fs.readJSON(path)
  } catch {
    return null
  }
}

taskbar.extension({
  name: "Claude",
  description: "Reads local Claude usage history and Claude Code status line samples.",
  icon: "logo:claude",
  permissions: ["files:read:" + historyPath, "files:read:" + legacyPath],
  refresh: "1m",

  onHook(input) {
    const readings = []
    const now = Date.now() / 1000
    for (const [minutes, label, key] of windows) {
      const limit = input?.rate_limits?.[key]
      if (
        valid(limit?.used_percentage) &&
        Number.isFinite(limit.resets_at) &&
        limit.resets_at > now
      )
        readings.push({
          percent: limit.used_percentage,
          minutes,
          resetsAt: limit.resets_at,
          observedAt: now,
          label
        })
    }
    if (!readings.length) return ""
    taskbar.hook.save(readings)
    return "Claude " + readings[0].label + " usage: " + Math.round(readings[0].percent) + "%"
  },

  render() {
    /** @type {TaskbarItem['style']} */
    const style = { iconSize: 14, size: 12, spacing: 9, weight: "regular", opacity: 0.6 }
    taskbar.fs.watch(historyPath)
    const hook = taskbar.hook.read()
    if (!hook) taskbar.fs.watch(legacyPath)
    const code = hook || read(legacyPath)
    const history = read(historyPath)
    let latest
    if (history?.version === 2 && Array.isArray(history.samples)) {
      for (const sample of history.samples)
        if (Number.isFinite(sample?.t) && (!latest || latest.t < sample.t)) latest = sample
    }
    const now = Date.now() / 1000
    const readings = []
    for (const [minutes, label, , key] of windows) {
      let entry =
        Array.isArray(code) &&
        code.find(
          r => r?.minutes === minutes && valid(r.percent) && Number.isFinite(r.resetsAt)
        )
      const observedAt = latest?.t / 1000
      const percent = latest?.u?.[key]
      if (
        valid(percent) &&
        observedAt <= now &&
        now - observedAt < 3600 &&
        !(entry && entry.resetsAt <= now && entry.resetsAt > observedAt) &&
        (!entry || entry.observedAt > now || entry.observedAt < observedAt)
      )
        entry = { minutes, percent, observedAt }
      if (
        !entry ||
        !(entry.observedAt <= now && now - entry.observedAt < 3600) ||
        entry.resetsAt <= now
      )
        continue
      const stale = now - entry.observedAt >= 900
      const text = (stale ? "~" : "") + Math.round(entry.percent) + "%"
      const source = entry.resetsAt ? "Claude Code" : "Desktop"
      const reset = entry.resetsAt
        ? " · Resets " + new Date(entry.resetsAt * 1000).toLocaleString()
        : ""
      const detail =
        label +
        " usage: " +
        text +
        reset +
        " · " +
        source +
        " at " +
        new Date(entry.observedAt * 1000).toLocaleTimeString()
      readings.push({ ...entry, stale, text, detail })
    }
    if (!readings.length)
      return {
        style,
        text: "–",
        tooltip: "No recent usage. Open Claude or use an interactive Claude Code session."
      }
    const detail = readings.map(r => r.detail).join("\n")
    taskbar.publish({ ...readings[0], detail })
    const refreshAt =
      Math.min(
        ...readings.map(r =>
          Math.min(r.resetsAt || Infinity, r.observedAt + (r.stale ? 3600 : 900))
        )
      ) * 1000
    return { style, refreshAt, text: readings[0].text, tooltip: "Claude\n" + detail }
  }
})
