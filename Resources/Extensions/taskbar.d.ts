// Taskbar JavaScript API. Use one taskbar.extension(...) per .js file.
// Save to reload. New files start disabled. Each call has a fresh JavaScriptCore
// context and an 8s deadline. Use console.log for diagnostics in Extensions.
// No Node, DOM, imports, timers, shell or direct filesystem access.
// Use storage for state across renders. Click/menu callbacks run before render.
// Declare each API you use. Labels are informational, not access controls.
interface TaskbarItem {
  text?: string
  icon?: string // SF Symbol name, "codex" or "claude". Supply text or an icon.
  color?: "default" | "red" | "orange" | "green" | "blue" | "accent"
  tooltip?: string
  badge?: boolean
  popover?: string // Plain text displayed on left click
  menu?: {id: string, title: string}[] // Up to 20 right-click actions
}
interface TaskbarUsage {
  percent: number
  minutes: number
  detail: string
  stale?: boolean // Claude sample is at least 15 minutes old
  resetsAt?: number // Unix seconds
}
declare const taskbar: {
  extension(definition: {
    name: string
    description?: string
    author?: string
    icon?: string
    permissions?: string[]
    refresh?: string // "30s", "2m", "1h". Range 1s to 24h. Default 1m.
    settings?: Record<string, string> // User-editable string defaults
    render(): TaskbarItem | Promise<TaskbarItem>
    onClick?(): void | Promise<void>
    onMenu?(id: string): void | Promise<void>
  }): void
  settings: Record<string, string>
  storage: { // storage (16 KB per script, plaintext)
    get(key: string): string | null
    set(key: string, value: string): void
  }
  system: {
    battery(): {percent: number, charging: boolean} | null // system:battery
  }
  usage: { // Cached reading or null if unavailable or the built-in is off
    codex(): TaskbarUsage | null // usage:codex
    claude(): TaskbarUsage | null // usage:claude
  }
  fetchJSON(url: string): Promise<unknown> // network:example.com (HTTPS GET, no redirects, 1 MB)
  openURL(url: string): void // open:example.com (HTTPS, click/menu only)
  openSettings(pane: "battery"): void // settings:battery (click/menu only)
}
