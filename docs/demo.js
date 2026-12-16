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
let previewId
let timeout

function hidePreview() {
  clearTimeout(timeout)
  preview.hidden = true
}

function showDrawer(open) {
  drawer.hidden = !open
  launcher.setAttribute('aria-expanded', String(open))
  if (open) {
    hidePreview()
    showMixer(false)
  }
}

function showMixer(open) {
  mixer.hidden = !open
  sound.setAttribute('aria-expanded', String(open))
  if (open) {
    hidePreview()
    showDrawer(false)
  }
}

function update() {
  showMixer(false)
  hidePreview()
  showDrawer(false)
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
  if (!drawer.hidden || !mixer.hidden || button.hidden) return
  previewId = button.dataset.window
  const label = button.textContent.trim()
  const copy = byId(previewId).cloneNode(true)
  copy.removeAttribute('id')
  copy.hidden = false
  copy.setAttribute('aria-hidden', 'true')
  thumbnail.replaceChildren(copy)
  thumbnail.setAttribute('aria-label', 'Switch to ' + label)
  preview.querySelector('strong').textContent = label
  preview.hidden = false
  const center = button.getBoundingClientRect().left - desktop.getBoundingClientRect().left + button.offsetWidth / 2
  preview.style.left = Math.max(6, Math.min(center - preview.offsetWidth / 2, desktop.clientWidth - preview.offsetWidth - 6)) + 'px'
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
    button.focus({preventScroll:true})
  })
  drawer.append(entry)
}
preview.addEventListener('pointerenter', () => clearTimeout(timeout))
preview.addEventListener('pointerleave', scheduleDismissal)
thumbnail.addEventListener('click', () => activate(previewId))
preview.querySelector('.preview-head button').addEventListener('click', () => {
  buttons.find(button => button.dataset.window === previewId).hidden = true
  order = order.filter(id => id !== previewId)
  saved = saved.filter(id => id !== previewId)
  update()
})
launcher.addEventListener('click', () => showDrawer(drawer.hidden))
reveal.addEventListener('click', toggleDesktop)
function toggleDesktop() {
  const previous = order
  order = saved
  saved = previous
  update()
}
document.addEventListener('click', event => {
  if (!event.target.closest('#sound, #demo-mixer')) showMixer(false)
  if (!event.target.closest('#launcher, #drawer')) showDrawer(false)
})
document.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return
  if (!mixer.hidden) sound.focus({preventScroll:true})
  showMixer(false)
  if (!drawer.hidden) launcher.focus({preventScroll:true})
  showDrawer(false)
  hidePreview()
})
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
window.addEventListener('scroll', placePicker, {passive:true})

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
    return c <= .04045 ? c / 12.92 : ((c + .055) / 1.055) ** 2.4
  })
  const luminance = .2126 * r + .7152 * g + .0722 * b
  desktop.style.setProperty('--custom-bar', color)
  desktop.style.setProperty('--custom-ink', luminance > .179 ? 'black' : 'white')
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
    const sector = max === r ? (g - b) / delta : max === g ? 2 + (b - r) / delta : 4 + (r - g) / delta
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

const scenes = [
  [1100, 'Each folder has its own button', () => pointAt(buttons[1])],
  [1700, 'Switch directly to Downloads', () => activate('downloads')],
  [850, 'Hover to preview a window', () => pointAt(buttons[3])],
  [1900, 'Peek at Notes without switching', () => showPreview(buttons[3])],
  [1600, 'Click to bring Notes forward', () => activate('notes')],
  [1500, 'Click again to minimize it', () => activate('notes', true)],
  [1800, 'Press ⌘3 to focus the third window', () => {
    pointer.setAttribute('hidden', '')
    activate('terminal')
  }],
  [800, 'Open the volume mixer', () => {
    pointer.removeAttribute('hidden')
    pointAt(sound)
  }],
  [2200, 'Set a different volume for each app', () => showMixer(true)],
  [850, 'Use the far right edge to show the desktop', () => {
    pointer.removeAttribute('hidden')
    showMixer(false)
    pointAt(reveal)
  }],
  [1700, 'Show desktop', toggleDesktop],
  [1200, 'Restore your windows', toggleDesktop],
  [850, 'Return to Projects', () => pointAt(buttons[0])],
  [950, 'Return to Projects', () => activate('projects')]
]
function stop() {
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
  timer = setTimeout(advance, duration)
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
    order = ['terminal', 'projects']
    saved = []
    update()
    pointer.removeAttribute('hidden')
    pointAt(buttons[0])
    pointer.getBoundingClientRect()
  }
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
document.addEventListener('keydown', event => { if (event.key === 'Escape') takeOver() })
document.addEventListener('visibilitychange', () => { if (document.hidden) takeOver() })

// Both examples are local simulations. No audio or hardware access is requested.
function buildMixer(panel) {
  panel.innerHTML = `
    <div class="mix-tabs" role="group" aria-label="Mixer view">
      <button aria-pressed="true">Applications</button><button aria-pressed="false">Devices</button>
    </div>
    <div class="levels"></div>
    <div class="devices" hidden></div>`
  const levels = panel.querySelector('.levels')
  const devices = panel.querySelector('.devices')
  const tabs = panel.querySelectorAll('.mix-tabs button')
  tabs.forEach((tab, index) => tab.addEventListener('click', () => {
    levels.hidden = index === 1
    devices.hidden = index === 0
    tabs.forEach(button => button.setAttribute('aria-pressed', String(button === tab)))
  }))
  const outputName = document.createElement('small')
  for (const [name, value, mark] of [['General', 72], ['Spotify', 32, '♫'], ['FaceTime', 95, '●'], ['Safari', 56, '↗']]) {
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
    levels.append(row)
  }
  for (const [side, names] of [['Output', ['Bluetooth headphones', 'MacBook speakers']], ['Input', ['MacBook microphone', 'Headset microphone']]]) {
    const group = document.createElement('div')
    group.innerHTML = `<strong>${side}</strong>`
    let current = 0, favorite = 0, disabled = -1
    const rows = names.map((name, index) => {
      const row = document.createElement('div')
      row.className = 'mix-device'
      row.innerHTML = `<button>${name}</button><button></button><button></button>`
      const [select, star, toggle] = row.children
      select.onclick = () => { current = index; refresh() }
      star.onclick = () => { favorite = favorite === index ? -1 : index; refresh() }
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
        toggle.textContent = disabled === index ? 'Enable' : 'Disable'
        toggle.setAttribute('aria-label', toggle.textContent + ' ' + names[index])
      })
    }
    refresh()
    devices.append(group)
  }
}
buildMixer(mixer)
const sampleMixer = byId('sample-mixer')
buildMixer(sampleMixer)
sampleMixer.hidden = false
sound.hidden = false
document.querySelector('.mix-tray').prepend(sound.querySelector('svg').cloneNode(true))
sound.addEventListener('click', event => {
  showMixer(mixer.hidden)
  if (event.detail === 0 && !mixer.hidden) {
    mixer.querySelector('.mix-tabs [aria-pressed=true]').focus({preventScroll:true})
  }
})
