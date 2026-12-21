/// <reference path="../../../Resources/Extensions/taskbar.d.ts" />
const { ui, state } = taskbar

function provider(icon, name, detail, fraction, value, warning = false) {
  return ui.column(
    [
      ui.row([ui.icon(icon, { size: 15 }), ui.heading(name), ui.spacer(), ui.caption(detail)]),
      ui.row([
        ui.progress(fraction, { color: warning ? "orange" : "accent" }),
        ui.text(value, {
          weight: "semibold",
          color: warning ? "orange" : "default",
          width: 56
        })
      ])
    ],
    { spacing: 6 }
  )
}

async function balance(key) {
  if (state.get("expires", 0) <= Date.now()) {
    const { data } = await taskbar.fetchJSON("https://openrouter.ai/api/v1/credits", {
      headers: { Authorization: "Bearer " + key }
    })
    if (!Number.isFinite(data?.total_credits) || !Number.isFinite(data?.total_usage))
      throw Error("Unexpected credit response")
    state.set("balance", {
      total: data.total_credits,
      left: data.total_credits - data.total_usage
    })
    state.set("expires", Date.now() + 300000)
  }
  return state.get("balance")
}

taskbar.extension({
  name: "AI usage",
  icon: "sparkles",
  permissions: ["network:openrouter.ai", "open:openrouter.ai", "published:codex"],
  refresh: "5m",
  settings: {
    key: { type: "secret", label: "OpenRouter API key" },
    warning: { type: "number", label: "Warn below ($)", min: 0, default: 5 }
  },

  onAction(id) {
    if (id === "credits") taskbar.openURL("https://openrouter.ai/settings/credits")
    if (id === "refresh") state.set("expires", 0)
  },

  async render() {
    const codex = taskbar.published("codex")
    const rows = []
    if (codex) {
      const reset = codex.resetsAt
        ? "Resets " +
          new Date(codex.resetsAt * 1000).toLocaleTimeString([], {
            hour: "2-digit",
            minute: "2-digit"
          })
        : ""
      const period =
        codex.minutes === 10080
          ? "Weekly"
          : codex.minutes && codex.minutes % 60 === 0
            ? codex.minutes / 60 + "h"
            : codex.minutes
              ? codex.minutes + "m"
              : ""
      rows.push(
        provider(
          "logo:codex",
          "Codex",
          [period ? period + " limit" : "Usage", reset].filter(Boolean).join(" · "),
          codex.percent / 100,
          Math.round(codex.percent) + "%"
        ),
        ui.divider()
      )
    }
    const key = taskbar.secrets.key
    let text = "–"
    if (!key) rows.push(ui.caption("Add an OpenRouter key in extension settings."))
    else {
      try {
        const { left, total } = await balance(key)
        text = "$" + left.toFixed(2)
        rows.push(
          provider(
            "creditcard",
            "OpenRouter",
            "Credits remaining",
            total > 0 ? left / total : 0,
            text,
            left < taskbar.settings.warning
          )
        )
      } catch (error) {
        rows.push(ui.caption(String(error), { color: "orange" }))
      }
    }
    rows.push(
      ui.divider(),
      ui.row([
        ui.button("Manage credits", "credits"),
        ui.spacer(),
        ui.button("Refresh", "refresh")
      ])
    )
    return { text, popover: { width: 330, spacing: 10, children: rows } }
  }
})
