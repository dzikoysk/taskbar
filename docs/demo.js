// The desktop, hover thumbnail and interactive Files example share the same chrome.
const glyphs = {
  expand: 'M8 3H3v5m0-5 5 5m4 4 5 5m-5 0h5v-5',
  down: 'M3 7l7 7 7-7',
  home: 'M2 9l8-7 8 7M4 8v9h5v-6h2v6h5V8',
  recent: 'M18 10a8 8 0 1 1-16 0 8 8 0 1 1 16 0M10 5v5H6',
  download: 'M18 10a8 8 0 1 1-16 0 8 8 0 1 1 16 0M10 5v9m-4-4 4 4 4-4',
  apps: 'M3 3h5v5H3zM12 3h5v5h-5zM3 12h5v5H3zM12 12h5v5h-5z',
  panes: 'M2 3h16v14H2zM8 3v14',
  preview: 'M2 3h16v14H2zM13 3v14',
  folder: 'M2 5h6l2 2h8v10H2zM2 9h16',
  plus: 'M3 10h14M10 3v14',
  terminal: 'M2 4h16v12H2zM5 8l2 2-2 2m4 0h4',
  search: 'M11 11l6 6M13 8a5 5 0 1 1-10 0 5 5 0 0 1 10 0',
  back: 'M12 4l-6 6 6 6',
  forward: 'M8 4l6 6-6 6',
  up: 'M4 10l6-6 6 6M10 4v13',
  refresh: 'M14 6a6 6 0 1 0 2 5M14 2v4h-4',
  settings: 'M2 5h8m4 0h4M2 10h3m4 0h9M2 15h8m4 0h4M10 3h4v4h-4zM5 8h4v4H5zM10 13h4v4h-4z',
  branch:
    'M6 4v10m0-4q8 0 8-4M8 15a2 2 0 1 1-4 0 2 2 0 1 1 4 0M16 4a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
  copy: 'M5 6V3h8v10h-2M3 7h7v10H3z',
  pin: 'M6 3h8l-1 6 3 3H4l3-3zM10 12v6',
  star: 'M10 2l2.4 5 5.6.7-4.1 4 .9 5.8-4.8-2.8-4.8 2.8.9-5.8-4.1-4L7.6 7z'
}
function symbol(name) {
  return `<svg aria-hidden="true" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" stroke-linecap="round"><path d="${glyphs[name]}"/></svg>`
}
function makeSidebar(name) {
  const sidebar = document.createElement('div')
  sidebar.className = 'files-sidebar'
  sidebar.innerHTML = `
    <span class="${name === 'Recent' ? 'current' : ''}">${symbol('recent')}Recent</span><span>${symbol('pin')}Pinned</span>
    <small>Locations</small>
    <span>${symbol('home')}Home</span><span>${symbol('panes')}Desktop</span>
    <span>${symbol('folder')}Documents</span><span class="${name === 'Downloads' ? 'current' : ''}">${symbol('download')}Downloads</span>
    ${name === 'Recent' ? '' : '<span>' + symbol('apps') + 'Applications</span>'}
    <span>${symbol('pin')}Projects</span>`
  return sidebar
}
for (const win of document.querySelectorAll('.files-window[data-folder]')) {
  const name = win.dataset.folder
  const project = name === 'Coast'
  win.insertAdjacentHTML(
    'afterbegin',
    `
    <div class="titlebar">${name} — Files</div>
    <div class="files-tabs">${symbol('panes')}<span>${symbol('folder')} ${name}</span>
      ${symbol('plus')}${symbol('panes')}${symbol('preview')}${symbol('settings')}</div>
    <div class="files-path">${symbol('back')}${symbol('forward')}${symbol('up')}
      <div>~ › ${project ? 'Projects › ' : ''}<b>${name}</b>
      ${project ? '<span>' + symbol('branch') + ' main · 2</span>' : ''}${symbol('copy')}</div>
      ${symbol('plus')}${symbol('refresh')}${symbol('search')}${symbol('terminal')}</div>`
  )
  const sidebar = makeSidebar(name)
  win.querySelector('.files-tabs').after(sidebar)
  const list = win.querySelector('.file-list')
  if (list) {
    list.insertAdjacentHTML(
      'afterbegin',
      `<div>Name (${list.childElementCount}) ˄<span>Modified</span><span>Size</span></div>`
    )
  }
}

const desktop = document.querySelector('#desktop')
const drawer = document.querySelector('#drawer')
const launcher = document.querySelector('#launcher')
const sound = document.querySelector('#sound')
const mixer = document.querySelector('#demo-mixer')
const reveal = document.querySelector('#reveal')
const preview = document.querySelector('#preview')
const thumbnail = preview.querySelector('.thumbnail')
const buttons = [...document.querySelectorAll('.tasks button')]
const slots = document.querySelector('#slots')
const windows = [...document.querySelectorAll('.windows .window')]
const byId = id => document.getElementById(id)
let order = ['terminal', 'projects']
let saved = []
const quickFiles = byId('quick-files')
quickFiles.prepend(makeSidebar('Recent'))
quickFiles
  .querySelector('.files-path')
  .insertAdjacentHTML('afterbegin', symbol('back') + symbol('forward') + symbol('up'))
quickFiles
  .querySelector('strong')
  .insertAdjacentHTML('afterend', symbol('refresh') + symbol('search') + symbol('settings'))
const meeting = byId('demo-meeting')
const badge = desktop.querySelector('.meeting-badge')
const filesButton = byId('open-files')
const calendar = byId('demo-calendar')
const clock = byId('clock')
const panels = new Map([
  [quickFiles, filesButton],
  [meeting, badge],
  [calendar, clock],
  [drawer, launcher],
  [mixer, sound]
])

function showPanel(target) {
  hidePreview()
  for (const [panel, trigger] of panels) {
    panel.hidden = panel !== target
    trigger.setAttribute('aria-expanded', String(panel === target))
  }
  if (target === drawer) {
    search.value = ''
    filterApps()
    search.focus({ preventScroll: true })
  }
}

for (const [panel, trigger] of panels) {
  trigger.addEventListener('click', event => {
    showPanel(panel.hidden ? panel : null)
    if (!panel.hidden && event.detail === 0 && panel !== drawer) {
      const first = panel.querySelector('[aria-pressed=true]') ?? panel.querySelector('button')
      first?.focus({ preventScroll: true })
    }
  })
}

document.addEventListener('click', event => {
  if (![...panels.keys()].some(panel => !panel.hidden)) return
  const path = event.composedPath()
  for (const [panel, trigger] of panels) {
    if (path.includes(panel) || path.includes(trigger)) return
  }
  if (quickFiles.hidden) showPanel(null)
})
document.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return
  for (const [panel, trigger] of panels) {
    if (!panel.hidden) trigger.focus({ preventScroll: true })
  }
  showPanel(null)
})

const expand = quickFiles.querySelector('[aria-label="Expand Files"]')
const collapse = quickFiles.querySelector('[aria-label="Close Files"]')
expand.innerHTML = symbol('expand')
collapse.innerHTML = symbol('down')
collapse.onclick = () => showPanel(null)
expand.onclick = () => {
  buttons.find(button => button.dataset.window === 'downloads').hidden = false
  activate('downloads')
}
meeting.addEventListener('click', event => {
  if (!event.target.matches('button')) return
  showPanel(null)
  if (event.target.dataset.action !== 'close') badge.hidden = true
  if (event.detail === 0) clock.focus({ preventScroll: true })
})

// All dates are local sample data. The demo never reads a visitor's calendars.
function setupCalendar() {
  const today = new Date()
  const dateLabel = new Intl.DateTimeFormat('en-GB', { dateStyle: 'full' })
  const monthLabel = new Intl.DateTimeFormat('en-GB', { month: 'long', year: 'numeric' })
  const grid = calendar.querySelector('.month-days')
  const agenda = calendar.querySelector('.demo-agenda')
  const join = agenda.querySelector('button')
  const previous = calendar.querySelector('[aria-label="Previous month"]')
  const next = calendar.querySelector('[aria-label="Next month"]')
  previous.innerHTML = symbol('back')
  next.innerHTML = symbol('forward')
  let selected = today

  function select(date) {
    selected = date
    const year = date.getFullYear()
    const month = date.getMonth()
    const offset = (new Date(year, month, 1).getDay() + 6) % 7
    calendar.querySelector('strong').textContent = monthLabel.format(date)
    const days = []
    for (let i = 0; i < 42; i++) {
      const day = new Date(year, month, i + 1 - offset)
      const button = document.createElement('button')
      button.textContent = day.getDate()
      button.setAttribute('aria-label', dateLabel.format(day))
      button.setAttribute('aria-pressed', String(day.toDateString() === date.toDateString()))
      if (day.toDateString() === today.toDateString())
        button.setAttribute('aria-current', 'date')
      if (day.getMonth() !== month) button.classList.add('adjacent')
      button.onclick = () => {
        select(day)
        grid.querySelector('[aria-pressed=true]').focus({ preventScroll: true })
      }
      days.push(button)
    }
    grid.replaceChildren(...days)
    const isToday = date.toDateString() === today.toDateString()
    agenda.querySelector('b').textContent = isToday ? 'Today' : dateLabel.format(date)
    agenda.querySelector('div').hidden = !isToday
    agenda.querySelector(':scope > small').hidden = isToday
  }

  previous.onclick = () => select(new Date(selected.getFullYear(), selected.getMonth() - 1, 1))
  next.onclick = () => select(new Date(selected.getFullYear(), selected.getMonth() + 1, 1))
  calendar.querySelector('.today').onclick = () => select(today)
  join.onclick = event => {
    showPanel(meeting)
    if (event.detail === 0)
      meeting.querySelector('[data-action=close]').focus({ preventScroll: true })
  }
  select(today)
}
setupCalendar()
let previewId
let timeout

function hidePreview() {
  clearTimeout(timeout)
  preview.hidden = true
}

const search = drawer.querySelector('input')
const apps = byId('app-list')
function filterApps() {
  const match = search.value.trim().toLowerCase()
  for (const row of apps.children) row.hidden = !row.textContent.toLowerCase().includes(match)
  const first = apps.querySelector('div:not([hidden])')
  drawer.querySelector('small').hidden = !!first
  highlight(first)
}
function highlight(row) {
  for (const app of apps.children) app.classList.toggle('highlighted', row === app)
}
search.addEventListener('input', filterApps)
search.addEventListener('keydown', event => {
  const rows = [...apps.children].filter(row => !row.hidden)
  const index = rows.findIndex(row => row.classList.contains('highlighted'))
  if (event.key === 'Enter') {
    event.preventDefault()
    rows[index]?.querySelector('button').click()
  }
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault()
    const step = event.key === 'ArrowDown' ? 1 : -1
    highlight(rows[index + step] ?? rows[index])
  }
})
function update() {
  showPanel(null)
  for (const win of windows) {
    const index = order.indexOf(win.id)
    win.hidden = index === -1
    win.classList.toggle('front', win.id === order.at(-1))
    win.style.zIndex = index + 1
  }
  let number = 0
  for (const [index, button] of buttons.entries()) {
    const shortcut = slots.children[index]
    shortcut.hidden = button.hidden
    if (button.hidden) continue
    button.dataset.number = ++number
    const id = button.dataset.window
    shortcut.textContent = '⌘' + number
    shortcut.title = 'Switch to ' + button.getAttribute('aria-label')
    shortcut.setAttribute('aria-label', 'Command ' + number + ', ' + shortcut.title)
    shortcut.setAttribute('aria-pressed', String(order.at(-1) === id))
    button.classList.toggle('min', !order.includes(id))
    button.setAttribute('aria-pressed', String(order.at(-1) === id))
  }
  reveal.title = saved.length ? 'Restore windows' : 'Show desktop'
  reveal.setAttribute('aria-label', reveal.title)
}

function activate(id, toggle = false) {
  const minimizing = toggle && order.at(-1) === id
  saved = []
  order = order.filter(item => item !== id)
  if (!minimizing) order.push(id)
  update()
}

function showPreview(button) {
  if (button.hidden || [...panels.keys()].some(panel => !panel.hidden)) return
  previewId = button.dataset.window
  const label = button.textContent.trim()
  const copy = byId(previewId).cloneNode(true)
  copy.removeAttribute('id')
  copy.hidden = false
  copy.setAttribute('aria-hidden', 'true')
  thumbnail.replaceChildren(copy)
  thumbnail.setAttribute('aria-label', 'Switch to ' + label)
  preview
    .querySelector('strong')
    .replaceChildren(button.querySelector('i').cloneNode(true), label)
  preview.hidden = false
  const center =
    button.getBoundingClientRect().left -
    desktop.getBoundingClientRect().left +
    button.offsetWidth / 2
  preview.style.left =
    Math.max(
      6,
      Math.min(center - preview.offsetWidth / 2, desktop.clientWidth - preview.offsetWidth - 6)
    ) + 'px'
}

function scheduleDismissal() {
  clearTimeout(timeout)
  timeout = setTimeout(hidePreview, 240)
}

for (const button of buttons) {
  const id = button.dataset.window
  button.setAttribute('aria-label', button.textContent.trim())
  button.addEventListener('click', () => activate(id, true))
  const shortcut = document.createElement('button')
  shortcut.type = 'button'
  shortcut.addEventListener('click', () => {
    takeOver()
    activate(id)
  })
  slots.append(shortcut)
  byId(id).addEventListener('click', () => activate(id))
  button.addEventListener('pointerenter', event => {
    if (event.pointerType !== 'mouse') return
    hidePreview()
    timeout = setTimeout(() => showPreview(button), 320)
  })
  button.addEventListener('pointerleave', scheduleDismissal)
  const entry = button.cloneNode(true)
  entry.removeAttribute('data-window')
  entry.removeAttribute('aria-pressed')
  entry.addEventListener('click', () => {
    button.hidden = false
    activate(id)
    button.focus({ preventScroll: true })
  })
  const row = document.createElement('div')
  row.append(entry)
  for (const [name, action] of [
    ['pin', 'Pin'],
    ['star', 'Favorite']
  ]) {
    const control = document.createElement('button')
    control.innerHTML = symbol(name)
    control.setAttribute('aria-label', action + ' ' + entry.textContent)
    control.setAttribute('aria-pressed', 'false')
    control.onclick = () => {
      const active = control.getAttribute('aria-pressed') !== 'true'
      control.setAttribute('aria-pressed', String(active))
      if (name === 'pin') {
        row.classList.toggle('pinned', active)
        sortApps()
      }
    }
    row.append(control)
  }
  apps.append(row)
}
function sortApps() {
  const rows = [...apps.children].sort(
    (a, b) =>
      Number(b.classList.contains('pinned')) - Number(a.classList.contains('pinned')) ||
      a.textContent.localeCompare(b.textContent)
  )
  apps.append(...rows)
  filterApps()
}
sortApps()
preview.addEventListener('pointerenter', () => clearTimeout(timeout))
preview.addEventListener('pointerleave', scheduleDismissal)
thumbnail.addEventListener('click', () => activate(previewId))
preview.querySelector('.preview-head button').addEventListener('click', () => {
  buttons.find(button => button.dataset.window === previewId).hidden = true
  order = order.filter(id => id !== previewId)
  saved = saved.filter(id => id !== previewId)
  update()
})
reveal.addEventListener('click', toggleDesktop)
function toggleDesktop() {
  const previous = order
  order = saved
  saved = previous
  update()
}
const themes = document.querySelectorAll('#themes [data-theme]')
const custom = document.querySelector('#themes [data-theme=custom]')
const picker = byId('color-picker')
const spectrum = byId('spectrum')
const hue = byId('hue')
const hex = byId('hex')
let saturation, brightness

function placePicker() {
  if (!picker.showPopover || !picker.matches(':popover-open')) return
  const rect = custom.getBoundingClientRect()
  if (rect.bottom < 0 || rect.top > innerHeight) return picker.hidePopover()
  const above = rect.bottom + picker.offsetHeight + 8 > innerHeight
  const top = above ? rect.top - picker.offsetHeight - 6 : rect.bottom + 6
  picker.style.top = Math.max(4, top) + 'px'
  picker.style.left = Math.max(4, rect.right - picker.offsetWidth) + 'px'
}
picker.addEventListener('toggle', placePicker)
window.addEventListener('resize', placePicker)
window.addEventListener('scroll', placePicker, { passive: true })

function paintColor() {
  // The square fades from white to the chosen hue, then down to black.
  const h = Number(hue.value) / 60
  const rgb = [5, 3, 1].map(offset => {
    const k = (h + offset) % 6
    const amount = Math.max(0, Math.min(k, 4 - k, 1))
    return Math.round(255 * brightness * (1 - saturation * amount))
  })
  const color = '#' + rgb.map(c => c.toString(16).padStart(2, '0')).join('')
  const [r, g, b] = rgb.map(byte => {
    const c = byte / 255
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
  })
  const luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
  desktop.style.setProperty('--custom-bar', color)
  desktop.style.setProperty('--custom-ink', luminance > 0.179 ? 'black' : 'white')
  picker.style.setProperty('--chosen', color)
  spectrum.style.setProperty('--x', saturation * 100 + '%')
  spectrum.style.setProperty('--y', (1 - brightness) * 100 + '%')
  spectrum.style.setProperty('--hue', hue.value)
  hex.value = color
}

function readHex() {
  if (!/^#?[0-9a-f]{6}$/i.test(hex.value)) return
  const [r, g, b] = hex.value.match(/[0-9a-f]{2}/gi).map(pair => parseInt(pair, 16))
  const max = Math.max(r, g, b)
  const delta = max - Math.min(r, g, b)
  if (delta) {
    const sector =
      max === r ? (g - b) / delta : max === g ? 2 + (b - r) / delta : 4 + (r - g) / delta
    hue.value = (sector * 60 + 360) % 360
  }
  saturation = max ? delta / max : 0
  brightness = max / 255
  paintColor()
}
function chooseColor(event) {
  const box = spectrum.getBoundingClientRect()
  saturation = Math.min(1, Math.max(0, (event.clientX - box.left) / box.width))
  brightness = 1 - Math.min(1, Math.max(0, (event.clientY - box.top) / box.height))
  paintColor()
}
spectrum.addEventListener('pointerdown', event => {
  spectrum.setPointerCapture(event.pointerId)
  chooseColor(event)
})
spectrum.addEventListener('pointermove', event => {
  if (spectrum.hasPointerCapture(event.pointerId)) chooseColor(event)
})
hue.addEventListener('input', paintColor)
hex.addEventListener('input', readHex)
hex.addEventListener('blur', paintColor)
hex.addEventListener('keydown', event => {
  if (event.key === 'Enter') picker.hidePopover()
})
readHex()
for (const theme of themes) {
  if (theme === custom && !picker.showPopover) continue
  theme.hidden = false
  theme.addEventListener('click', () => {
    desktop.dataset.theme = theme.dataset.theme
    document.querySelector('#themes span').textContent = theme.title
    for (const option of themes) {
      option.setAttribute('aria-pressed', String(option === theme))
    }
  })
}
slots.hidden = false
update()

const positionButton = byId('position')
positionButton.hidden = false
positionButton.addEventListener('click', () => {
  takeOver()
  hidePreview()
  const atTop = desktop.classList.toggle('at-top')
  positionButton.textContent = atTop ? 'Move bar to bottom' : 'Move bar to top'
})

const play = byId('play')
const pointer = byId('pointer')
const instruction = byId('instruction')
const idleHint = instruction.textContent
let step = 0
let timer

function pointAt(element) {
  const frame = desktop.getBoundingClientRect()
  const target = element.getBoundingClientRect()
  const x = target.left - frame.left + target.width / 2
  const y = target.top - frame.top + target.height / 2
  pointer.style.transform = 'translate(' + x + 'px, ' + (y - 5) + 'px)'
}

const playbackRate = 2
const scenes = [
  [1100, 'Each folder has its own button', () => pointAt(buttons[1])],
  [1700, 'Switch directly to Downloads', () => activate('downloads')],
  [850, 'Hover to preview a window', () => pointAt(buttons[2])],
  [1900, 'Peek at Terminal without switching', () => showPreview(buttons[2])],
  [1600, 'Click to bring Terminal forward', () => activate('terminal')],
  [1500, 'Click again to minimize it', () => activate('terminal', true)],
  [
    1800,
    'Press ⌘3 to restore Terminal',
    () => {
      pointer.setAttribute('hidden', '')
      activate('terminal')
    }
  ],
  [
    800,
    'Open the volume mixer',
    () => {
      pointer.removeAttribute('hidden')
      pointAt(sound)
    }
  ],
  [2200, 'Set a different volume for each app', () => showPanel(mixer)],
  [
    850,
    'Use the far right edge to show the desktop',
    () => {
      pointer.removeAttribute('hidden')
      showPanel(null)
      pointAt(reveal)
    }
  ],
  [1700, 'Show desktop', toggleDesktop],
  [1200, 'Restore your windows', toggleDesktop],
  [850, 'Return to Projects', () => pointAt(buttons[0])],
  [950, 'Return to Projects', () => activate('projects')]
]
function stop() {
  desktop.style.removeProperty('--playback-rate')
  clearTimeout(timer)
  step = 0
  pointer.setAttribute('hidden', '')
  play.textContent = 'Play demo'
  play.classList.remove('playing')
  instruction.textContent = idleHint
  hidePreview()
}
function advance() {
  if (step === scenes.length) return stop()
  const [duration, caption, action] = scenes[step++]
  instruction.textContent = caption
  action()
  timer = setTimeout(advance, duration / playbackRate)
}
play.hidden = false
play.addEventListener('click', () => {
  if (play.classList.contains('playing')) {
    clearTimeout(timer)
    play.textContent = 'Resume'
    play.classList.remove('playing')
    return
  }
  if (!step) {
    for (const button of buttons) button.hidden = false
    badge.hidden = false
    order = ['terminal', 'projects']
    saved = []
    update()
    pointer.removeAttribute('hidden')
    pointAt(buttons[0])
    pointer.getBoundingClientRect()
  }
  desktop.style.setProperty('--playback-rate', playbackRate)
  play.textContent = 'Pause'
  play.classList.add('playing')
  advance()
})
function takeOver() {
  if (step) stop()
}
desktop.addEventListener('pointerdown', takeOver, true)
desktop.addEventListener('focusin', takeOver)
desktop.addEventListener('pointermove', takeOver)
document.addEventListener('keydown', event => {
  if (event.key === 'Escape') takeOver()
})
document.addEventListener('visibilitychange', () => {
  if (document.hidden) takeOver()
})

// Both examples are local simulations. No audio or hardware access is requested.
function buildMixer(panel) {
  panel.innerHTML = `
    <div class="mix-tabs" role="group" aria-label="Mixer view">
      <button aria-pressed="true">Applications</button><button aria-pressed="false">Devices</button>
    </div>
    <div class="levels"></div>
    <div class="devices" hidden><small>Select a device to use it now. Star a default for startup and reconnects.</small></div>
    <div class="mix-footer"><a href="guide.html#mixer">Sound Settings…</a><button>Reset app volumes</button></div>`
  const reset = panel.querySelector('.mix-footer button')
  const levels = panel.querySelector('.levels')
  const devices = panel.querySelector('.devices')
  const tabs = panel.querySelectorAll('.mix-tabs button')
  tabs.forEach((tab, index) =>
    tab.addEventListener('click', () => {
      levels.hidden = index === 1
      devices.hidden = index === 0
      reset.textContent = index ? 'Reset device rules' : 'Reset app volumes'
      tabs.forEach(button => button.setAttribute('aria-pressed', String(button === tab)))
    })
  )
  const outputName = document.createElement('small')
  for (const [name, value, mark] of [
    ['General', 72],
    ['Spotify', 32, '♫'],
    ['FaceTime', 95, '●'],
    ['Safari', 56, '↗']
  ]) {
    const row = document.createElement('div')
    row.className = 'mix-level'
    row.innerHTML = `<strong>${name}</strong>
      <button aria-label="Mute ${name}" aria-pressed="false"></button>
      <input type="range" min="0" max="100" value="${value}" aria-label="${name} volume">
      <output>${value}%</output>`
    if (mark) {
      const icon = document.createElement('i')
      icon.textContent = mark
      icon.setAttribute('aria-hidden', 'true')
      row.querySelector('strong').prepend(icon)
    } else row.querySelector('strong').append(outputName)
    const mute = row.querySelector('button')
    mute.append(sound.querySelector('svg').cloneNode(true))
    const slider = row.querySelector('input')
    const paint = muted => {
      mute.setAttribute('aria-pressed', String(muted))
      row.style.setProperty('--level', (muted ? 0 : slider.value) + '%')
      row.querySelector('output').textContent = (muted ? 0 : slider.value) + '%'
      slider.setAttribute('aria-valuetext', slider.value + '%')
    }
    mute.addEventListener('click', () => paint(mute.getAttribute('aria-pressed') !== 'true'))
    slider.addEventListener('input', () => paint(false))
    paint(false)
    reset.addEventListener('click', () => {
      if (!levels.hidden && mark) {
        slider.value = 100
        paint(false)
      }
    })
    levels.append(row)
  }
  for (const [side, names] of [
    ['Output', ['Bluetooth headphones', 'MacBook speakers']],
    ['Input', ['MacBook microphone', 'Headset microphone']]
  ]) {
    const group = document.createElement('div')
    group.innerHTML = `<strong>${side}</strong>`
    let current = 0,
      favorite = 0,
      disabled = -1
    const rows = names.map((name, index) => {
      const row = document.createElement('div')
      row.className = 'mix-device'
      row.innerHTML = `<button>${name}</button><button></button><button></button>`
      const [select, star, toggle] = row.children
      select.onclick = () => {
        current = index
        refresh()
      }
      star.onclick = () => {
        favorite = favorite === index ? -1 : index
        refresh()
      }
      toggle.onclick = () => {
        disabled = disabled === index ? -1 : index
        if (current === disabled) current = 1 - index
        if (favorite === disabled) favorite = -1
        refresh()
      }
      group.append(row)
      return row
    })
    function refresh() {
      if (side === 'Output') outputName.textContent = names[current]
      rows.forEach((row, index) => {
        const [select, star, toggle] = row.children
        select.setAttribute('aria-pressed', String(current === index))
        star.setAttribute('aria-pressed', String(favorite === index))
        star.textContent = favorite === index ? '★' : '☆'
        star.title = 'Preferred ' + side.toLowerCase() + ' · ' + names[index]
        star.setAttribute('aria-label', star.title)
        select.disabled = star.disabled = disabled === index
        toggle.disabled = disabled !== -1 && disabled !== index
        const exclusive = side === 'Output'
        toggle.textContent = disabled === index ? 'Enable' : exclusive ? 'Disable' : 'Avoid'
        select.textContent = names[index]
        if (select.disabled) {
          const note = document.createElement('small')
          note.textContent = exclusive ? 'Disabled while Taskbar runs' : 'Avoided · not locked'
          select.append(note)
        }
        toggle.setAttribute('aria-label', toggle.textContent + ' ' + names[index])
      })
    }
    refresh()
    reset.addEventListener('click', () => {
      if (!devices.hidden) {
        favorite = disabled = -1
        refresh()
      }
    })
    devices.append(group)
  }
}
buildMixer(mixer)
const sampleMixer = byId('sample-mixer')
buildMixer(sampleMixer)
sampleMixer.hidden = false
sound.hidden = false
document.querySelector('.mix-tray').prepend(sound.querySelector('svg').cloneNode(true))
const samples = document.querySelectorAll('.files-grid button')
for (const sample of samples) {
  sample.addEventListener('click', () => {
    byId('preview-file').textContent = sample.firstChild.textContent.trim()
    for (const button of samples) {
      button.setAttribute('aria-pressed', String(sample === button))
      document.getElementById(button.getAttribute('aria-controls')).hidden = button !== sample
    }
  })
}

// The demo keeps likes per track and never contacts Spotify.
function setupPlayer(player) {
  const songs = [
    { title: 'Mira · Low Tide', hue: 0, liked: false },
    { title: 'Kite · Afterglow', hue: 105, liked: true },
    { title: 'Arlo · Drift', hue: 220, liked: false }
  ]
  const [previous, playback, next, like] = player.querySelectorAll('button')
  const title = player.querySelector('.song')
  const cover = player.querySelector('.album')
  const playbackIcon = playback.querySelector('path')
  const pause = playbackIcon.getAttribute('d')
  let index = 0
  let playing = true

  function render() {
    const song = songs[index]
    title.textContent = song.title
    player.title = song.title
    cover.style.filter = 'hue-rotate(' + song.hue + 'deg)'
    playbackIcon.setAttribute('d', playing ? pause : 'M3 2l11 6-11 6Z')
    playback.setAttribute('aria-label', playing ? 'Pause track' : 'Play track')
    like.setAttribute('aria-pressed', String(song.liked))
  }

  function skip(delta) {
    index = (index + delta + songs.length) % songs.length
    playing = true
    render()
  }

  previous.onclick = () => skip(-1)
  next.onclick = () => skip(1)
  playback.onclick = () => {
    playing = !playing
    render()
  }
  like.onclick = () => {
    songs[index].liked = !songs[index].liked
    render()
  }
  render()
  player.hidden = false
}

setupPlayer(desktop.querySelector('.demo-player'))
