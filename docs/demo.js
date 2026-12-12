const desktop = document.querySelector('#desktop')
const drawer = document.querySelector('#drawer')
const launcher = document.querySelector('#launcher')
const reveal = document.querySelector('#reveal')
const preview = document.querySelector('#preview')
const thumbnail = preview.querySelector('.thumbnail')
const buttons = [...document.querySelectorAll('.tasks button')]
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
  if (open) hidePreview()
}

function update() {
  hidePreview()
  showDrawer(false)
  for (const win of windows) {
    const index = order.indexOf(win.id)
    win.hidden = index === -1
    win.classList.toggle('front', win.id === order.at(-1))
    win.style.zIndex = index + 1
  }
  for (const button of buttons) {
    const id = button.dataset.window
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
  if (!drawer.hidden || button.hidden) return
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
  if (!event.target.closest('#launcher, #drawer')) showDrawer(false)
})
document.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return
  if (!drawer.hidden) launcher.focus({preventScroll:true})
  showDrawer(false)
  hidePreview()
})
for (const theme of document.querySelectorAll('#themes button')) {
  theme.addEventListener('click', () => {
    desktop.dataset.theme = theme.dataset.theme
    document.querySelector('#themes span').textContent = theme.title
    for (const option of document.querySelectorAll('#themes button')) {
      option.setAttribute('aria-pressed', String(option === theme))
    }
  })
}
update()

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
  [850, 'Use the far right edge to show the desktop', () => pointAt(reveal)],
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
