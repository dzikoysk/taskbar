/// <reference path="../../../Resources/Extensions/taskbar.d.ts" />

const app = "org.videolan.vlc"
const activity = "audio:org.videolan.vlc"

taskbar.extension({
  name: "VLC",
  description: "Show VLC in the shared player while it has audio output.",
  permissions: ["media:provide", "events:" + activity, "apps:launch"],
  refresh: "24h",

  setup() {
    taskbar.events.subscribe(activity)
  },

  onEvent(name, active) {
    if (name === activity) taskbar.state.set("active", active)
  },

  render() {
    if (!taskbar.state.get("active", false)) return { media: null }
    return { media: { playing: true, controls: ["open"] } }
  },

  onAction(id) {
    if (id === "media:open") taskbar.apps.launch(app)
  }
})
