// Taskbar JavaScript API. Register once in index.js or a standalone .js file.
// Optional manifest.json {"scripts":["helpers.js"]} loads siblings in order before index.js.
// Each invocation has a fresh JavaScriptCore context. No Node, DOM, timers or imports.
// Declare access labels in permissions. Only run trusted code. See README.md for details.
type TaskbarResult<T> = T | Promise<T>
type TaskbarColor = "default" | "secondary" | "accent" | "red" | "orange" | "green" | "blue" | `#${string}`
type TaskbarWeight = "regular" | "medium" | "semibold" | "bold"
interface TaskbarMenuItem { id: string; title: string }
interface TaskbarOptions {
  text?: string
  icon?: string // SF Symbol, logo:github or project-relative ./icon.svg or ./icon.png
  template?: boolean // tint icon with foreground
  color?: TaskbarColor
  size?: number
  weight?: TaskbarWeight
  spacing?: number
  columns?: number // grid
  height?: number // charts
  width?: number // minimum width for trailing numeric labels
  placeholder?: string // input
  value?: number // toggle or selected item 0/1, slider 0..1
  menu?: TaskbarMenuItem[] // file context menu, passes path
}
interface TaskbarNode extends TaskbarOptions {
  type: string
  children?: TaskbarNode[]
  action?: string
  values?: number[]
  path?: string
}
type TaskbarGroup = (children: TaskbarNode[], options?: TaskbarOptions) => TaskbarNode
type TaskbarLabel = (label: string, options?: TaskbarOptions) => TaskbarNode
type TaskbarControl = (label: string, action: string, options?: TaskbarOptions) => TaskbarNode
interface TaskbarUI {
  row: TaskbarGroup
  column: TaskbarGroup
  split: TaskbarGroup
  sidebar: TaskbarGroup
  list: TaskbarGroup
  grid: TaskbarGroup
  section: TaskbarGroup
  text: TaskbarLabel
  heading: TaskbarLabel
  caption: TaskbarLabel
  icon: TaskbarLabel
  image: TaskbarLabel
  button: TaskbarControl
  item: TaskbarControl
  toggle: TaskbarControl
  slider: TaskbarControl
  input: TaskbarControl
  drop: TaskbarControl // sends an array of dropped paths within read grants
  file(path: string, action: string, options?: TaskbarOptions): TaskbarNode // Quick Look and drag out
  progress(fraction: number, options?: TaskbarOptions): TaskbarNode
  gauge(fraction: number, options?: TaskbarOptions): TaskbarNode
  chart(values: number[], options?: TaskbarOptions): TaskbarNode
  sparkline(values: number[], options?: TaskbarOptions): TaskbarNode
  spacer(): TaskbarNode
  divider(): TaskbarNode
}
interface FilesContext {
  page: "folder" | "recent" | "pinned"
  directory?: string // absolute folder path
  selection?: string // absolute selected path
  folder?: boolean // whether the selection is a folder
  tab: string // opaque tab ID
  tabs: number
  pane: "left" | "right"
  split: boolean
}
/** IDs must be unique across the toolbar, notice and menu. Handle all of them in onAction. */
interface FilesAction { id: string; title: string; icon?: string }
interface FilesTools {
  notice?: {text: string; action: FilesAction; dismiss: FilesAction} // below the path, both call onAction(id, null)
  toolbar?: FilesAction & {placement?: "path"} // beside the folder when set, otherwise in the tab strip
  menu?: FilesAction[] // onAction(id, clickedPath), up to 16 items, clickedPath may differ from selection
  decorations?: Record<string, {text: string; color?: "green" | "orange" | "blue" | "red" | "accent"; tooltip?: string}> // absolute path keys
  location?: {title: string; path: string} // sidebar shortcut to an absolute folder
  titleSuffix?: string
  preview?: string // plain text above the native preview
}
interface TaskbarTrack {
  playing: boolean
  title?: string
  artist?: string
  artwork?: string // HTTPS JPEG or PNG. Declare media:artwork:<host>.
  buttons?: {id: string; icon: string; label: string; accent?: boolean}[] // Up to four SF Symbols. onAction("media:button:" + id, null)
  controls?: ("open" | "previous" | "playPause" | "next")[] // onAction("media:" + control, null)
}
interface TaskbarItem {
  media?: TaskbarTrack | null // media:provide uses the shared player instead of a separate button
  files?: FilesTools // files:context. Return {files:{}} for no visible controls.
  text?: string
  icon?: string
  inline?: TaskbarNode[] // compact text and icons
  style?: { size?: number; weight?: TaskbarWeight; opacity?: number; template?: boolean; iconSize?: number; spacing?: number }
  color?: TaskbarColor
  tooltip?: string
  badge?: boolean
  popover?: string | {title?: string; width?: number; height?: number; spacing?: number; children: TaskbarNode[]}
  menu?: TaskbarMenuItem[]
  refreshAt?: number // Unix milliseconds, earlier than the regular refresh
}
type TaskbarField = string | ({label?: string} & (
  {type: "string"; default?: string} | {type: "number"; default: number; min?: number; max?: number} |
  {type: "secret"} | {type: "select"; default: string; options: string[]} |
  {type: "boolean"; default: boolean; player?: boolean; help?: string; enabledBy?: string; gatesSecret?: string}
))
/** Public OAuth client using authorization code + PKCE. Taskbar supplies the redirect URI. */
interface TaskbarOAuthProvider {
  authorizationURL: string
  tokenURL: string
  apiHost: string
  /** Session keys independent of the signed-in user, retained when the account changes. */
  preserveState?: string[]
  scopes: string[]
  /** Omit to let the user register their own client in Options. */
  clientID?: string
  dashboardURL?: string
  instructions?: string
  /** A boolean setting that controls access without disconnecting the account. */
  enabledBy?: string
}
interface TaskbarRequest {
  method?: "GET" | "POST" | "PUT" | "PATCH" | "DELETE"
  headers?: Record<string, string>
  timeout?: number // seconds, 0.1 to 6
  body?: string
}
interface TaskbarResponse {
  ok: boolean
  status: number
  headers: Record<string, string>
  body: string
  text(): string
  json<T = any>(): T
}
type TaskbarHTTP = (url: string, options?: TaskbarRequest) => Promise<TaskbarResponse>
interface TaskbarExit { stdout: string; status: number }
interface TaskbarProcess {
  write(text: string): void
  readLine(): string | null
  finish(): TaskbarExit
  terminate(): void
}
interface TaskbarUsage {
  percent: number
  minutes: number
  detail: string
  stale?: boolean
  resetsAt?: number // seconds
  observedAt?: number // seconds
}
interface TaskbarFile {
  name: string; path: string; directory: boolean; modified: number; added: number; size: number
}
interface TaskbarEvent {
  id: string; title: string; calendar: string; start: number; end: number // Unix milliseconds
  allDay: boolean; url: string; location: string; notes: string
}
type TaskbarSubscription = `exit:${string}` | `audio:${string}` | `notification:${string}` | "apps" | "windows" | "day" | "calendar" | "wake" | "space" | `shortcut:${string}`
declare const taskbar: {
  media: {
    /** Use with taskbar.extension(). Commands go only to a running app on a user click. */
    desktopPlayer(options: {
      name: string
      bundleID: string
      eventClass: string // four-character class for Prev, PlPs and Next
      notification: string
      artworkHost?: string // Current track artwork URL (pTrk/aUrl). Declare media:artwork:<host>.
      /** Defaults to the Player State, Name and Artist fields. */
      decode?(info: Record<string, string | boolean | number>): {
        state: unknown // "Playing", "Paused" or "Stopped"
        title?: unknown
        artist?: unknown
      }
    }): Parameters<typeof taskbar.extension>[0]
  }
  extension(definition: {
    name: string
    description?: string
    author?: string
    icon?: string
    permissions?: string[]
    oauth?: TaskbarOAuthProvider
    refresh?: string // 1s to 24h, default 1m
    settings?: Record<string, TaskbarField>
    setup?(): TaskbarResult<void> // before each event, interaction or render
    render(): TaskbarResult<TaskbarItem>
    onClick?(): TaskbarResult<void>
    onMenu?(id: string): TaskbarResult<void>
    onAction?(id: string, value: any): TaskbarResult<void> // boolean, number, submitted text, file path or null
    onEvent?(name: TaskbarSubscription | "browser" | "files" | "show" | "hide", data?: boolean | Record<string, string | number | boolean> | null): TaskbarResult<void>
    onHook?(input: any): TaskbarResult<string> // --extension-hook <id>, JSON on stdin
  }): void
  closePanel(): void // interaction only
  visible: boolean // rich panel open
  ui: TaskbarUI
  settings: Record<string, any> // typed defaults, excludes secrets
  secrets: Record<string, string | null> // Keychain, secret:<field> added automatically
  state: {get<T = any>(key: string, fallback?: T): T; set(key: string, value: unknown): void} // session JSON
  storage: {get(key: string): string | null; set(key: string, value: string): void} // storage, 16 KB plaintext
  hook: {read<T = any>(): T | null; save(sample: unknown): void} // save only inside onHook
  publish(value: unknown): void // JSON visible to all other scripts until next render
  published<T = any>(id: string): T | null // published:<id>, e.g. local.My.taskbar/index.js
  /** @deprecated Use published(id) for data from any enabled provider. */
  usage: Record<string, () => TaskbarUsage | null>
  events: {subscribe(event: TaskbarSubscription): void} // events:<event>, e.g. events:shortcut:ctrl+alt+g
  oauth: {
    readonly connected: boolean
    readonly scopes: string[]
    /** False during event delivery. Schedule a render with refreshAt to make a request. */
    readonly available: boolean
    /** HTTPS to apiHost only. Taskbar adds the bearer header. */
    request: TaskbarHTTP
  }
  http: { request: TaskbarHTTP; get: TaskbarHTTP; post: TaskbarHTTP; put: TaskbarHTTP; patch: TaskbarHTTP; delete: TaskbarHTTP }
  fetchJSON<T = any>(url: string, options?: TaskbarRequest): Promise<T> // network:example.com, HTTPS, 1 MB, no redirects
  openURL(url: string): void // open:example.com, HTTPS, interaction only
  openSettings(pane: "battery"): void // settings:battery, interaction only
  fs: { // files:read:~/Downloads/** or exact path, files:write:<dir> for creation
    list(path: string, hidden?: boolean): TaskbarFile[]
    readText(path: string): string
    readJSON<T = any>(path: string): T
    watch(path: string): void // subscribe on each render
    createFile(dir: string, name: string): string // interaction only, never overwrites
    createFolder(dir: string, name: string): string
    open(path: string): void
    reveal(path: string): void
  }
  process: { // process:<command> grants execution with your account's permissions
    spawn(command: string, args?: string[]): TaskbarProcess
    run(command: string, args?: string[], stdin?: string): TaskbarExit
  }
  jsonrpc: {connect(child: TaskbarProcess): {
    notify(method: string, params?: unknown): void
    request<T = any>(method: string, params?: unknown): T
  }}
  calendar: { // calendar:read and macOS Calendar Full Access
    calendars(): {id: string; title: string; source: string}[]
    events(from: Date | number, to: Date | number): TaskbarEvent[] // up to 366 days
  }
  system: {
    battery(): {percent: number; charging: boolean} | null // system:battery
    stats(): { // system:stats, bytes, seconds, CPU ticks, 1/5/15 minute load
      memory: number; freeMemory: number; cores: number; uptime: number
      load: number[]; cpuTicks: number[]; diskFree: number; diskSize: number
      network: {name: string; received: number; sent: number}[]
    }
  }
  files: { // files:context. Full Files window only. Pane changes trigger onEvent("browser") and render().
    context(): FilesContext | null // null while disconnected
    showTerminal(): void // Only during a Files toolbar, notice or row action. Never sends input.
  }
  windows: {
    list(): {id: string; app: string; title: string; pid: number; focused: boolean; minimized: boolean}[] // windows:read
    activate(id: string): void // windows:activate
  }
  apps: {
    running(): {id: string; name: string}[] // apps:read
    launch(bundleID: string): void // apps:launch
  }
  clipboard: {read(): string | null; write(text: string): void} // clipboard:read, clipboard:write
  audio: {devices(): {id: string; name: string; side: string; current: boolean}[]} // audio:read
  notify(title: string, body?: string): void // notifications
}
