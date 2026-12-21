// The previews use local sample data. No extension code runs in the browser.
const indicator = document.querySelector('#indicator')
const panel = document.querySelector('#demo-panel')
const amount = document.querySelector('#amount')
const pages = [7, 11, 6, 14, 8, 18, 12, 9, 15, 8, 13, 12, 22, 18]
let current = 'progress'
let count = 3
let days = 7

function displayPanel(open) {
  panel.hidden = !open
  indicator.setAttribute('aria-expanded', String(open))
}

function updateDemo() {
  const output = document.querySelector('#' + current + ' output')
  if (current === 'progress') {
    output.value = amount.value + '%'
    amount.style.setProperty('--level', output.value)
    indicator.textContent = output.value
  } else if (current === 'counter') {
    output.value = String(count)
    indicator.textContent = count + ' done'
  } else {
    const values = pages.slice(-days)
    const low = Math.min(...values)
    const height = Math.max(...values) - low
    const points = values.map((value, i) =>
      [2 + (i * 276) / (days - 1), 46 - ((value - low) * 44) / height].join(',')
    )
    document.querySelector('#chart polyline').setAttribute('points', points.join(' '))
    output.value = days + ' days'
    document.querySelector('#range').textContent = days === 7 ? 'Show 14 days' : 'Show 7 days'
    indicator.textContent = values.reduce((a, b) => a + b, 0) + ' pages'
  }
}

const choices = document.querySelectorAll('[data-demo]')
for (const choice of choices) {
  choice.addEventListener('click', () => {
    current = choice.dataset.demo
    for (const button of choices) {
      const selected = button === choice
      button.setAttribute('aria-pressed', String(selected))
      document.getElementById(button.dataset.demo).hidden = !selected
    }
    for (const source of document.querySelectorAll('[data-source]')) {
      source.hidden = source.dataset.source !== current
    }
    displayPanel(true)
    updateDemo()
  })
}
indicator.addEventListener('click', () => displayPanel(panel.hidden))
amount.addEventListener('input', updateDemo)
document.querySelector('#reset').addEventListener('click', () => {
  amount.value = '0'
  updateDemo()
})
document.querySelector('#plus').addEventListener('click', () => {
  count++
  updateDemo()
})
document.querySelector('#minus').addEventListener('click', () => {
  count = Math.max(0, count - 1)
  updateDemo()
})
document.querySelector('#range').addEventListener('click', () => {
  days = days === 7 ? 14 : 7
  updateDemo()
})
updateDemo()
