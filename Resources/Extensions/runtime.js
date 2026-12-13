// The native worker creates a fresh context for each action.
((call, settings, action) => {
  let plugin
  let result
  let handlingAction = false
  const invoke = (name, ...args) => {
    if ((name === "open" || name === "settings") && !handlingAction)
      throw new Error("Open links or settings only inside onClick or onMenu")
    const reply = JSON.parse(call(name, JSON.stringify(args)))
    if (reply.error) throw new Error(reply.error)
    return reply.value ?? null
  }
  globalThis.console = { log: (...args) => invoke("log", args.map(String).join(" ")) }
  globalThis.taskbar = {
    extension(definition) {
      if (plugin) throw new Error("Register only one extension per file")
      plugin = definition
    },
    settings,
    system: { battery: () => invoke("battery") },
    usage: { codex: () => invoke("codex"), claude: () => invoke("claude") },
    storage: {
      get: key => invoke("get", key),
      set: (key, value) => invoke("set", key, value)
    },
    fetchJSON: async url => invoke("fetch", url),
    openURL: url => invoke("open", url),
    openSettings: pane => invoke("settings", pane)
  }
  const run = async () => {
    if (!plugin || typeof plugin.render !== "function" || !plugin.name?.trim())
      throw new Error("Call taskbar.extension with a name and a render function")
    const {name, description = "", author = "", permissions = [], refresh = "1m",
           settings = {}, icon = ""} = plugin
    const match = /^(\d+)([smh])$/.exec(refresh)
    if (!match) throw new Error('Use a refresh interval like "10s", "2m" or "1h"')
    const seconds = Number(match[1]) * ({s: 1, m: 60, h: 3600})[match[2]]
    if (seconds < 1 || seconds > 86400) throw new Error("Refresh must be between 1s and 24h")
    if (action === "inspect")
      return {name, description, author, permissions, seconds, settings, icon, clickable: typeof plugin.onClick === "function"}
    taskbar.settings = {...settings, ...taskbar.settings}
    if (action === "click" || action.startsWith("menu:")) {
      handlingAction = true
      try {
        if (action === "click") await plugin.onClick()
        else await plugin.onMenu(action.slice(5))
      } finally {
        handlingAction = false
      }
    }
    const view = await plugin.render()
    if (!view || typeof view !== "object" || !(view.text || view.icon || icon))
      throw new Error("render() must return text or an icon")
    if (view.menu?.length && typeof plugin.onMenu !== "function") throw new Error("Add onMenu(id) for menu items")
    return {icon, text: "", tooltip: name, menu: [], ...view}
  }
  return {
    run() {
      run().then(value => { result = JSON.stringify({value}) })
        .catch(error => { result = JSON.stringify({error: String(error) + (error?.stack ? "\n" + error.stack : "")}) })
    },
    result: () => result
  }
})
