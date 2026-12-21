/// <reference path="../../../Resources/Extensions/taskbar.d.ts" />
const { ui, state } = taskbar

function date() {
  const d = new Date(state.get("day", Date.now()))
  d.setHours(0, 0, 0, 0)
  return d
}

function after(day) {
  const next = new Date(day)
  next.setDate(next.getDate() + 1)
  return next
}

function time(ms) {
  return new Date(ms).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })
}

function meeting(event) {
  const url = [event.url, event.location, event.notes].join(" ")
  return url.match(
    /https:\/\/(?:meet\.google\.com|(?:[a-z0-9-]+\.)?zoom\.us|teams\.microsoft\.com)\/[^\s<>"]+/i
  )?.[0]
}

function agenda(d) {
  return taskbar.calendar
    .events(d, after(d))
    .filter(e => taskbar.settings.allDay || !e.allDay)
    .sort((a, b) => a.start - b.start)
}

taskbar.extension({
  name: "Month & agenda",
  icon: "calendar",
  permissions: [
    "calendar:read",
    "events:calendar",
    "events:day",
    "open:meet.google.com",
    "open:teams.microsoft.com",
    "open:zoom.us"
  ],
  settings: { allDay: { type: "boolean", label: "Show all-day events", default: true } },
  setup() {
    taskbar.events.subscribe("calendar")
    taskbar.events.subscribe("day")
  },

  onEvent(event) {
    if (event === "show" || event === "day") state.set("day", Date.now())
  },

  onAction(id) {
    const d = date()
    if (id === "today") state.set("day", Date.now())
    else if (id === "next" || id === "prev")
      state.set("day", d.setMonth(d.getMonth() + (id === "next" ? 1 : -1), 1))
    else if (id.startsWith("day:")) state.set("day", d.setDate(Number(id.slice(4))))
    else if (id.startsWith("join:")) {
      const match = agenda(d).find(e => "join:" + e.id === id && e.end > Date.now())
      if (match && meeting(match)) {
        taskbar.openURL(meeting(match))
        taskbar.closePanel()
      }
    }
  },

  render() {
    const popover = { width: 356, children: [] }
    if (!taskbar.visible) return { popover, text: String(new Date().getDate()) }
    const d = date()
    const first = new Date(d.getFullYear(), d.getMonth(), 1)
    const length = new Date(d.getFullYear(), d.getMonth() + 1, 0).getDate()
    const days = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"].map(s => ui.caption(s))
    for (let i = 0; i < (first.getDay() + 6) % 7; i++) days.push(ui.text(""))
    for (let i = 1; i <= length; i++)
      days.push(ui.item(String(i), "day:" + i, { value: i === d.getDate() ? 1 : 0 }))
    const rows = [
      ui.row([
        ui.heading(d.toLocaleDateString([], { month: "long", year: "numeric" })),
        ui.spacer(),
        ui.button("‹", "prev"),
        ui.button("Today", "today"),
        ui.button("›", "next")
      ]),
      ui.grid(days, { columns: 7, spacing: 4 }),
      ui.divider(),
      ui.heading(d.toLocaleDateString([], { weekday: "long", day: "numeric", month: "long" }))
    ]
    try {
      const events = agenda(d)
      if (!events.length) rows.push(ui.caption("No events"))
      for (const event of events) {
        const children = [
          ui.column(
            [
              ui.text(event.title),
              ui.caption(
                event.allDay ? "All day" : time(event.start) + " - " + time(event.end)
              )
            ],
            { spacing: 2 }
          )
        ]
        if (event.end > Date.now() && meeting(event))
          children.push(ui.button("Join", "join:" + event.id))
        rows.push(ui.row(children))
      }
    } catch (error) {
      rows.push(ui.caption(String(error)))
    }
    return { text: String(new Date().getDate()), popover: { ...popover, children: rows } }
  }
})
