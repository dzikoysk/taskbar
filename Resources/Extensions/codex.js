taskbar.extension({
  name: "Codex",
  description: "Checks the signed-in Codex CLI every two minutes.",
  icon: "logo:codex",
  permissions: ["process:codex"],
  refresh: "2m",

  render() {
    /** @type {TaskbarItem['style']} */
    const style = { iconSize: 12, size: 12, spacing: 9, weight: "regular" }
    let child
    try {
      child = taskbar.process.spawn("codex", ["app-server", "--listen", "stdio://"])
      const rpc = taskbar.jsonrpc.connect(child)
      if (!rpc.request("initialize", { clientInfo: { name: "taskbar", version: "1.0" } }))
        throw Error("Initialization failed")
      rpc.notify("initialized")
      const limit = rpc.request("account/rateLimits/read")?.rateLimits?.primary
      const percent = limit?.usedPercent,
        minutes = limit?.windowDurationMins,
        resetsAt = limit?.resetsAt
      if (
        !Number.isFinite(percent) ||
        percent < 0 ||
        percent > 100 ||
        !(minutes > 0) ||
        (resetsAt != null && resetsAt * 1000 <= Date.now())
      )
        throw Error("Missing current limit")
      const text = Math.round(percent) + "%"
      const window =
        minutes === 10080 ? "7d" : minutes % 60 ? minutes + "m" : minutes / 60 + "h"
      const detail = window + " usage: " + text
      taskbar.publish({ percent, minutes, resetsAt, detail })
      return {
        style,
        text,
        refreshAt: resetsAt ? resetsAt * 1000 : undefined,
        tooltip: "Codex " + detail
      }
    } catch {
      return { style, text: "–", tooltip: "Codex CLI usage unavailable" }
    } finally {
      child?.terminate()
    }
  }
})
