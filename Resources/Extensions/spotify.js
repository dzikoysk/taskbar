/// <reference path="./taskbar.d.ts" />

const notification = "com.spotify.client.PlaybackStateChanged"
const artworkHost = "i.scdn.co"
const player = taskbar.media.desktopPlayer({
  name: "Spotify",
  bundleID: "com.spotify.client",
  eventClass: "spfy",
  artworkHost,
  notification
})

function readTrack(info) {
  const uri = info["Track ID"]
  const artwork = info["Album Art URL"]
  const id = typeof uri === "string" && /^spotify:track:[A-Za-z0-9]{22}$/.test(uri) ? uri : null
  const previous = taskbar.state.get("spotify")
  const sameTrack = id && id === previous?.id
  if (!sameTrack) {
    taskbar.state.set("saveError", null)
    taskbar.state.set("checked", null)
  }

  const cover = typeof artwork === "string" && /^https:\/\/i\.scdn\.co\/image\/[a-f0-9]+$/i.test(artwork)
  return { id, artwork: cover ? artwork : sameTrack ? previous.artwork : undefined }
}

function needsCheck(id) {
  return taskbar.settings.spotifyRead === "true" && taskbar.state.get("checked") !== id
}

function saveButton(id) {
  const saved = taskbar.state.get("saved") === id
  const error = taskbar.state.get("saveError")
  if (needsCheck(id)) {
    return {
      id: "check:" + id,
      icon: error ? "exclamationmark.triangle" : "ellipsis",
      label: error || "Check Liked Songs"
    }
  }
  return {
    id: (saved ? "remove:" : "save:") + id,
    icon: error ? "exclamationmark.triangle" : saved ? "heart.fill" : "heart",
    label: error || (saved ? "Remove from Liked Songs" : "Save to Spotify")
  }
}

async function libraryRequest(id, action) {
  const limited = "Spotify is busy. Retry later."
  if (taskbar.state.get("retryAfter") > Date.now()) return limited
  const token = taskbar.secrets.token
  if (!token) return "Could not refresh Spotify access. Retry or reconnect in Extensions."

  const check = action === "check"
  const path = check ? "/contains" : ""
  const method = check ? "get" : action === "remove" ? "delete" : "put"
  try {
    const result = await taskbar.http.request("https://api.spotify.com/v1/me/library" + path + "?uris=" + encodeURIComponent(id), {
      method,
      headers: { Authorization: "Bearer " + token },
      timeout: check ? 2 : 5
    })
    if (result.status === 429) {
      const seconds = Number(result.headers?.["retry-after"]) || 30
      taskbar.state.set("retryAfter", Date.now() + seconds * 1000)
      return limited
    }
    if ([401, 403].includes(result.status)) return "Reconnect Spotify in Extensions and allow library access"
    if (!result.ok) return "Could not update Liked Songs. Retry"
    const saved = check ? result.json()?.[0] : action === "save"
    if (typeof saved !== "boolean") return "Could not check Liked Songs. Retry"
    if (check) taskbar.state.set("checked", id)
    taskbar.state.set("saved", saved ? id : null)
    return null
  } catch {
    return "Could not reach Spotify. Retry"
  }
}

taskbar.extension({
  ...player,
  permissions: [...player.permissions, "media:artwork:" + artworkHost, "network:api.spotify.com", "secret:token"],

  onEvent(event, data) {
    player.onEvent(event, data)
    if (event !== "notification:" + notification || !data) return
    const state = data["Player State"]
    if (state !== "Playing" && state !== "Paused") return
    // A pause notification can omit the current track entirely.
    if (state === "Paused" && !data["Track ID"] && !data.Name) return
    taskbar.state.set("spotify", readTrack(data))
  },

  async render() {
    const view = player.render()
    const connected = taskbar.settings.spotifyConnected === "true"
    if (!connected || !view.media) {
      taskbar.state.set("checked", null)
      taskbar.state.set("saved", null)
      taskbar.state.set("saveError", null)
    }
    if (!view.media) {
      taskbar.state.set("spotify", null)
      return view
    }

    const track = taskbar.state.get("spotify")
    if (track?.artwork) view.media.artwork = track.artwork
    if (connected && track?.id) {
      // Publish playback first. The scheduled render checks the settled track.
      if (needsCheck(track.id)) {
        if (taskbar.settings.spotifyLookup === "true") {
          taskbar.state.set("saveError", await libraryRequest(track.id, "check"))
        } else if (!taskbar.state.get("saveError")) {
          view.refreshAt = Math.min(view.refreshAt ?? Infinity, Date.now() + 1000)
        }
      }
      view.media.buttons = [saveButton(track.id)]
    }
    return view
  },

  async onAction(action) {
    if (taskbar.settings.spotifyConnected !== "true") return
    const id = taskbar.state.get("spotify")?.id
    if (!id || action !== "media:button:" + saveButton(id).id) return
    const operation = action.split(":")[2]
    taskbar.state.set("saveError", await libraryRequest(id, operation))
  }
})
