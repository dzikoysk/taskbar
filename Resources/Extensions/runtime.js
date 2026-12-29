// Each action runs in a fresh JS context. The host owns session state and subscriptions.
((call, settings, action, payload, visible) => {
  let plugin,
    result,
    handlingAction = false,
    published
  const invoke = (name, ...args) => {
    if (
      [
        "open",
        "settings",
        "copy",
        "newFile",
        "newFolder",
        "openFile",
        "reveal",
        "launch",
        "activate"
      ].includes(name) &&
      !handlingAction
    )
      throw new Error("This operation requires a user action")
    const reply = JSON.parse(call(name, JSON.stringify(args)))
    if (reply.error) throw new Error(reply.error)
    return reply.value ?? null
  }
  const parse = (s, fallback = null) => (s == null ? fallback : JSON.parse(s))
  const request = operation => async (url, options = {}) => {
    const response = invoke(operation, url, JSON.stringify(options))
    response.ok = response.status >= 200 && response.status < 300
    response.json = () => JSON.parse(response.body)
    response.text = () => response.body
    return response
  }
  const http = { request: request("http") }
  for (const method of ["get", "post", "put", "patch", "delete"])
    http[method] = (url, options) => http.request(url, { ...options, method })
  const process = {
    spawn(command, args = []) {
      const id = invoke("spawn", command, ...args)
      return {
        write: text => invoke("write", id, text),
        readLine: () => invoke("readLine", id),
        finish: () => invoke("finish", id),
        terminate: () => invoke("terminate", id)
      }
    },
    run(command, args, stdin) {
      const child = process.spawn(command, args)
      if (stdin) child.write(stdin)
      return child.finish()
    }
  }
  const jsonrpc = {
    connect(child) {
      let id = 0
      const send = obj => child.write(JSON.stringify({ jsonrpc: "2.0", ...obj }) + "\n")
      return {
        notify(method, params) {
          send({ method, params })
        },
        request(method, params) {
          send({ method, params, id: ++id })
          for (;;) {
            const line = child.readLine()
            if (line === null) throw new Error("Process closed before replying")
            let reply
            try {
              reply = JSON.parse(line)
            } catch {
              continue
            }
            if (reply.id !== id) continue
            if (reply.error) throw new Error(reply.error.message || "RPC failed")
            return reply.result
          }
        }
      }
    }
  }
  const node = (type, options) => ({ ...options, type })
  const ui = { spacer: () => node("spacer"), divider: () => node("divider") }
  for (const type of ["row", "column", "section", "list", "split", "grid", "sidebar"])
    ui[type] = (children, options) => node(type, { ...options, children })
  for (const type of ["text", "caption", "heading"])
    ui[type] = (text, options) => node(type, { ...options, text: String(text) })
  for (const type of ["progress", "gauge"])
    ui[type] = (value, options) => node(type, { ...options, value })
  for (const type of ["chart", "sparkline"])
    ui[type] = (values, options) => node(type, { ...options, values })
  for (const type of ["icon", "image"])
    ui[type] = (icon, options) => node(type, { ...options, icon })
  for (const type of ["button", "toggle", "slider", "input", "item", "drop"])
    ui[type] = (text, action, options) => node(type, { ...options, text, action })
  ui.file = (path, action, options) => node("file", { ...options, path, action })
  const state = {
    get: (key, fallback) => parse(invoke("state", key), fallback),
    set: (key, value) => invoke("state", key, JSON.stringify(value))
  }
  const readPublished = id => parse(invoke("published", id))
  // Translate a desktop player's notifications into the shared media item.
  // The host binds the transport buttons to a running app at inspection time.
  function playerInfo(info) {
    return { state: info["Player State"], title: info.Name, artist: info.Artist }
  }

  function desktopPlayer({ name, bundleID, eventClass, notification, artworkHost, decode = playerInfo }) {
    const outputDeadline = active => active ? null : Date.now() + 3000
    const audio = "audio:" + bundleID
    const exit = "exit:" + bundleID
    const metadata = "notification:" + notification
    const events = [audio, exit, metadata]
    const controls = ["open", "previous", "playPause", "next"]
    const field = value => typeof value === "string" ? Array.from(value.trim()).slice(0, 256).join("") || undefined : undefined
    return {
      name,
      description: "Show playback in the media player and controls in window previews.",
      mediaTarget: { bundleID, eventClass, artworkHost },
      permissions: [
        "media:provide",
        "media:control:" + bundleID + ":" + eventClass,
        ...events.map(event => "events:" + event)
      ],
      refresh: "24h",
      setup() {
        for (const event of events) taskbar.events.subscribe(event)
      },
      onEvent(event, data) {
        const previous = state.get("track")
        if (event === exit) {
          state.set("active", false)
          state.set("track", null)
        } else if (event === audio) {
          state.set("active", data)
          // Allow a short gap when the app changes its output device.
          if (data && previous?.stopped) state.set("track", null)
          if (previous?.playing) {
            state.set("track", { ...previous, expires: outputDeadline(data) })
          }
        } else if (event === metadata) {
          const track = decode(data)
          if (track.state === "Stopped") {
            // The output stream can stay open between tracks. Only audio events
            // change its state. Keep silence from redisplaying a stopped player.
            state.set("track", { stopped: true })
          } else if (track.state === "Playing" || track.state === "Paused") {
            const playing = track.state === "Playing"
            state.set("track", {
              playing,
              title: field(track.title) ?? (playing ? undefined : previous?.title),
              artist: field(track.artist) ?? (playing ? undefined : previous?.artist),
              expires: playing ? outputDeadline(state.get("active")) : Date.now() + 30000
            })
          }
        }
      },
      render() {
        const track = state.get("track")
        if (track?.expires && track.expires <= Date.now()) {
          state.set("track", { stopped: true })
          return { media: null }
        }
        if (track?.stopped || (!track && !state.get("active"))) return { media: null }
        return {
          media: { playing: track?.playing ?? true, title: track?.title, artist: track?.artist, controls },
          refreshAt: track?.expires
        }
      }
    }
  }

  function usage(id) {
    const value = parse(invoke("usage", id))
    if (
      !value ||
      (value.resetsAt != null && value.resetsAt * 1000 <= Date.now()) ||
      Date.now() / 1000 - value.observedAt >= 3600
    )
      return null
    if (value.observedAt) value.stale = Date.now() / 1000 - value.observedAt >= 900
    return value
  }
  globalThis.console = { log: (...args) => invoke("log", args.map(String).join(" ")) }
  globalThis.taskbar = {
    extension(definition) {
      if (plugin) throw new Error("Register only one extension per file")
      plugin = definition
    },
    settings,
    state,
    ui,
    http,
    oauth: {
      get connected() { return invoke("oauthStatus") != null },
      get scopes() { return invoke("oauthStatus")?.scopes ?? [] },
      get available() { return invoke("oauthStatus")?.available ?? false },
      request: request("oauth")
    },
    process,
    jsonrpc,
    visible,
    closePanel: () => invoke("closePanel"),
    hook: {
      read: () => parse(invoke("hook")),
      save: sample => invoke("hook", JSON.stringify(sample))
    },
    secrets: new Proxy(Object.create(null), { get: (_, key) => invoke("secret", key) }),
    system: { battery: () => invoke("battery"), stats: () => invoke("stats") },
    usage: new Proxy(Object.create(null), { get: (_, id) => () => usage(id) }),
    publish: value => {
      published = JSON.stringify(value)
    },
    published: readPublished,
    storage: {
      get: key => invoke("get", key),
      set: (key, value) => invoke("set", key, value)
    },
    fs: {
      readText: path => invoke("read", path),
      readJSON: path => JSON.parse(invoke("read", path)),
      list: (path, hidden = false) => invoke("list", path, String(hidden)),
      watch: path => invoke("watch", path),
      createFile: (dir, name) => invoke("newFile", dir, name),
      createFolder: (dir, name) => invoke("newFolder", dir, name),
      open: path => invoke("openFile", path),
      reveal: path => invoke("reveal", path)
    },
    media: { desktopPlayer },
    audio: { devices: () => invoke("audio") },
    calendar: {
      calendars: () => invoke("calendar"),
      events: (from, to) => invoke("calendar", String(+from), String(+to))
    },
    events: { subscribe: event => invoke("event", event) },
    files: {
      context: () => JSON.parse(invoke("browser")),
      showTerminal: () => invoke("showTerminal")
    },
    windows: {
      list: () => JSON.parse(invoke("windows")),
      activate: id => invoke("activate", String(id))
    },
    apps: { running: () => invoke("apps"), launch: id => invoke("launch", id) },
    clipboard: { read: () => invoke("clipboard"), write: text => invoke("copy", text) },
    notify: (title, body = "") => invoke("notify", title, body),
    async fetchJSON(url, options) {
      const response = await http.request(url, options)
      if (!response.ok) throw new Error("HTTP " + response.status)
      return response.json()
    },
    openURL: url => invoke("open", url),
    openSettings: pane => invoke("settings", pane)
  }
  const run = async () => {
    if (!plugin || typeof plugin.render !== "function" || !plugin.name?.trim())
      throw new Error("Call taskbar.extension with a name and a render function")
    const { name, description = "", author = "", refresh = "1m", icon = "" } = plugin
    const permissions = [...(plugin.permissions || [])]
    const match = /^(\d+)([smh])$/.exec(refresh)
    if (!match) throw new Error('Use a refresh interval like "10s", "2m" or "1h"')
    const seconds = Number(match[1]) * { s: 1, m: 60, h: 3600 }[match[2]]
    if (seconds < 1 || seconds > 86400) throw new Error("Refresh must be between 1s and 24h")
    const fields = Object.create(null)
    const playerFields = []
    for (const [key, spec] of Object.entries(plugin.settings || {})) {
      const field = typeof spec === "string" ? { type: "string", default: spec } : spec
      if (!["string", "secret", "number", "boolean", "select"].includes(field.type))
        throw new Error("Invalid setting " + key)
      fields[key] = {
        type: field.type,
        label: field.label || key,
        options: field.options,
        min: field.min,
        max: field.max
      }
      if (field.player === true) {
        if (field.type !== "boolean" || !permissions.includes("media:provide"))
          throw new Error("Player settings require a boolean field and media:provide")
        if (field.enabledBy && !playerFields.includes(field.enabledBy))
          throw new Error("enabledBy must name an earlier player setting")
        if (field.gatesSecret && !permissions.includes("secret:" + field.gatesSecret))
          throw new Error("Declare secret:" + field.gatesSecret + " before gating it")
        playerFields.push(key)
        fields[key].help = field.help
        fields[key].enabledBy = field.enabledBy
        fields[key].gatesSecret = field.gatesSecret
      }
      if (field.type === "secret") {
        permissions.push("secret:" + key)
        continue
      }
      fields[key].fallback = String(field.default ?? "")
      const value = settings[key] ?? fields[key].fallback
      settings[key] =
        field.type === "boolean"
          ? value === "true"
          : field.type === "number"
            ? Number(value)
            : value
      if (
        field.type === "number" &&
        (!Number.isFinite(settings[key]) ||
          settings[key] < field.min ||
          settings[key] > field.max)
      )
        throw new Error("Invalid value for " + key)
      if (field.type === "select" && !field.options.includes(settings[key]))
        throw new Error("Invalid choice for " + key)
    }
    if (action === "inspect")
      return {
        name,
        description,
        author,
        permissions: [...new Set(permissions)],
        seconds,
        fields,
        playerFields,
        icon,
        oauth: plugin.oauth,
        mediaTarget: plugin.mediaTarget,
        clickable: typeof plugin.onClick === "function"
      }
    if (action === "hook") return String(await plugin.onHook(JSON.parse(payload)))
    await plugin.setup?.()
    if (action === "click" || action.startsWith("menu:") || action.startsWith("ui:")) {
      handlingAction = true
      try {
        if (action === "click") await plugin.onClick?.()
        else if (action.startsWith("ui:"))
          await plugin.onAction?.(action.slice(3), parse(payload || null))
        else await plugin.onMenu(action.slice(5))
      } finally {
        handlingAction = false
      }
    } else if (action.startsWith("event:")) {
      const event = action.slice(6)
      if (payload) await plugin.onEvent?.(event, parse(payload))
      else await plugin.onEvent?.(event)
    }
    const view = await plugin.render()
    if (
      !view ||
      typeof view !== "object" ||
      !(view.text || view.icon || icon || "media" in view || view.files || view.inline?.length)
    )
      throw new Error("render() must return text, inline content, media, Files tools or an icon")
    if (
      (view.files?.menu?.length || view.files?.toolbar || view.files?.notice) &&
      typeof plugin.onAction !== "function"
    )
      throw new Error("Add onAction(id, path) for Files actions")
    if (view.media?.controls?.length && !plugin.mediaTarget && typeof plugin.onAction !== "function")
      throw new Error("Add onAction(id) for media controls")
    if (view.media?.buttons?.length && typeof plugin.onAction !== "function")
      throw new Error("Add onAction(id) for custom media buttons")
    if (view.menu?.length && typeof plugin.onMenu !== "function")
      throw new Error("Add onMenu(id) for menu items")
    if (view.popover && typeof view.popover === "object") {
      const { title, ...panel } = view.popover
      view.panel = { ...panel, text: title, type: "panel" }
      delete view.popover
    }
    if (
      view.inline &&
      !view.inline.every(node =>
        ["text", "caption", "heading", "icon", "image"].includes(node.type)
      )
    )
      throw new Error("Use text and icons inline. Put interactive controls in a popover.")
    const item = { icon, text: "", tooltip: name, menu: [], ...view, published }
    // Original scripts used bare names for the two bundled logos.
    if (item.icon === "codex" || item.icon === "claude") item.icon = "logo:" + item.icon
    return item
  }
  return {
    run() {
      run()
        .then(value => {
          result = JSON.stringify({ value })
        })
        .catch(error => {
          result = JSON.stringify({
            error: String(error) + (error?.stack ? "\n" + error.stack : "")
          })
        })
    },
    result: () => result
  }
})
