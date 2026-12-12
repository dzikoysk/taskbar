const links = [...document.querySelectorAll('aside a:not(.toc)')]
const sections = links.map(link => document.querySelector(link.hash))
function highlightSection() {
  const end = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 2
  const index = end ? links.length - 1 : Math.max(0, sections.findLastIndex(section => section.getBoundingClientRect().top <= 90))
  for (const [i, link] of links.entries()) {
    if (i === index) link.setAttribute('aria-current', 'location')
    else link.removeAttribute('aria-current')
  }
}
window.addEventListener('scroll', highlightSection, {passive:true})
window.addEventListener('resize', highlightSection)
highlightSection()

for (const block of document.querySelectorAll('.code')) {
  const code = block.querySelector('code')
  const button = document.createElement('button')
  button.type = 'button'
  button.textContent = 'Copy'
  button.setAttribute('aria-live', 'polite')
  block.append(button)
  button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(code.textContent)
      button.textContent = 'Copied'
    } catch {
      const selection = window.getSelection()
      selection.selectAllChildren(code)
      button.textContent = 'Selected'
    }
    setTimeout(() => { button.textContent = 'Copy' }, 1800)
  })
}
