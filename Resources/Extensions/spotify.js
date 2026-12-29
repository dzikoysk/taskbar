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
    taskbar.state.set("saved", null)
  }

  const cover = typeof artwork === "string" && /^https:\/\/i\.scdn\.co\/image\/[a-f0-9]+$/i.test(artwork)
  return { id, artwork: cover ? artwork : sameTrack ? previous.artwork : undefined }
}

function needsCheck(id) {
  return taskbar.oauth.scopes.includes("user-library-read") && taskbar.state.get("checked") !== id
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
  // Older connections can save tracks but cannot tell us what is already liked.
  if (!error && taskbar.state.get("checked") !== id) {
    return {
      id: "save:" + id,
      icon: "plus.circle",
      label: "Save to Liked Songs. Reconnect Spotify in Settings → Extensions to see saved status."
    }
  }
  return {
    id: (saved ? "remove:" : "save:") + id,
    icon: error ? "exclamationmark.triangle" : saved ? "heart.fill" : "heart",
    accent: !error && saved && taskbar.settings.accentLikes,
    label: error || (saved ? "Remove from Liked Songs" : "Save to Spotify")
  }
}

async function libraryRequest(id, action) {
  const limited = "Spotify is busy. Retry later."
  if (taskbar.state.get("retryAfter") > Date.now()) return limited
  if (!taskbar.oauth.available) return "Could not refresh Spotify access. Retry or reconnect in Extensions."

  const check = action === "check"
  const path = check ? "/contains" : ""
  const method = check ? "get" : action === "remove" ? "delete" : "put"
  try {
    const result = await taskbar.oauth.request("https://api.spotify.com/v1/me/library" + path + "?uris=" + encodeURIComponent(id), {
      method,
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
    taskbar.state.set("checked", id)
    taskbar.state.set("saved", saved ? id : null)
    return null
  } catch {
    return "Could not reach Spotify. Retry"
  }
}

function likesEnabled() {
  return taskbar.settings.likes && taskbar.oauth.scopes.includes("user-library-modify")
}

let automaticLookup = true

taskbar.extension({
  ...player,
  oauth: {
    authorizationURL: "https://accounts.spotify.com/authorize",
    tokenURL: "https://accounts.spotify.com/api/token",
    apiHost: "api.spotify.com",
    scopes: ["user-library-modify", "user-library-read"],
    dashboardURL: "https://developer.spotify.com/dashboard",
    instructions: "For Liked Songs, create a personal Web API app with Spotify Premium. Playback works without signing in.",
    preserveState: ["track", "active", "spotify"],
    enabledBy: "likes"
  },
  settings: {
    likes: {
      type: "boolean", player: true, default: true,
      label: "Show Spotify likes", help: "Show the heart and check Liked Songs when Spotify is connected."
    },
    accentLikes: {
      type: "boolean", player: true, default: false, enabledBy: "likes",
      label: "Accent liked songs", help: "Use the Taskbar accent color for the filled heart."
    }
  },
  permissions: [...player.permissions, "media:artwork:" + artworkHost],

  onEvent(event, data) {
    automaticLookup = false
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
    const connected = likesEnabled()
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
        if (automaticLookup) {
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
    automaticLookup = false
    if (!likesEnabled()) return
    const id = taskbar.state.get("spotify")?.id
    if (!id || action !== "media:button:" + saveButton(id).id) return
    const operation = action.split(":")[2]
    taskbar.state.set("saveError", await libraryRequest(id, operation))
  }
})
