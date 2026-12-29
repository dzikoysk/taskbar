// Run with Playwright and Chrome installed: node Tests/WebsiteChecks.cjs
const assert = require("node:assert/strict")
const path = require("node:path")
const { pathToFileURL } = require("node:url")
const { chromium } = require("playwright")

async function checkDesktop(page, width) {
  await page.setViewportSize({ width, height: 850 })
  await page.goto(pathToFileURL(path.resolve(__dirname, "../docs/index.html")).href)
  const desktop = page.locator("#desktop")
  const clock = desktop.getByRole("button", { name: "Calendar", exact: true })
  const calendar = desktop.locator("#demo-calendar")
  const files = desktop.locator("#quick-files")

  async function checkBounds(panel) {
    const fits = await panel.evaluate(element => {
      const wall = element.closest(".wall").getBoundingClientRect()
      const box = element.getBoundingClientRect()
      return (
        box.left >= wall.left - 1 &&
        box.right <= wall.right + 1 &&
        box.top >= wall.top - 1 &&
        box.bottom <= wall.bottom + 1 &&
        element.scrollWidth <= element.clientWidth &&
        element.scrollHeight <= element.clientHeight
      )
    })
    assert(fits, width + "px: " + panel + " does not fit")
  }

  await checkBounds(desktop.locator("#projects"))
  const fullWindow = page.locator(".files-scene .files-window")
  for (const [win, terminalOpen] of [[desktop.locator("#projects"), false], [fullWindow, true]]) {
    const accented = await win.locator(".files-path").evaluate(bar => {
      const terminal = bar.lastElementChild
      return getComputedStyle(terminal).color !== getComputedStyle(terminal.previousElementSibling).color
    })
    assert.equal(accented, terminalOpen, width + "px: terminal color does not match its state")
  }
  const fits = await fullWindow.evaluate(win => {
    const path = win.querySelector(".files-path")
    return win.scrollWidth <= win.clientWidth && path.scrollWidth <= path.clientWidth
  })
  assert(fits, width + "px: Files toolbar overflows")
  if (width >= 1024) {
    const bounds = await fullWindow.boundingBox()
    assert(bounds.width >= 840 && bounds.height >= 480, "Files preview too small")
  }

  const player = desktop.getByRole("group", { name: "Spotify demo" })
  const heart = player.getByRole("button", { name: "Like track" })
  await player.getByLabel("Pause track").click()
  await player.getByLabel("Play track").click()
  assert.equal(await heart.getAttribute("aria-pressed"), "false")
  if (width > 410) {
    await player.getByLabel("Next track").click()
    assert.equal(await heart.getAttribute("aria-pressed"), "true")
    await heart.click()
    await player.getByLabel("Previous track").click()
    await player.getByLabel("Next track").click()
    assert.equal(await heart.getAttribute("aria-pressed"), "false")
  }
  await heart.click()
  assert.equal(await heart.getAttribute("aria-pressed"), "true")
  assert(await desktop.locator(".strip").evaluate(bar => bar.scrollWidth <= bar.clientWidth), width + "px: bar overflow")

  for (const edge of ["bottom", "top"]) {
    if (edge === "top") await page.click("#position")
    await desktop.locator("#open-files").click()
    await checkBounds(files)
    const centers = await files.locator(".files-path svg:visible").evaluateAll(icons =>
      icons.map(icon => {
        const rect = icon.getBoundingClientRect()
        return rect.top + rect.height / 2
      })
    )
    assert(centers.length >= 2 && Math.max(...centers) - Math.min(...centers) <= 0.5)
    if (edge === "bottom") {
      await files.getByRole("button", { name: "Expand Files" }).click()
      await checkBounds(desktop.locator("#downloads"))
    } else {
      await files.getByRole("button", { name: "Close Files" }).click()
    }
    assert(await files.isHidden())

    await clock.click()
    await checkBounds(calendar)
    const month = calendar.locator("strong")
    const initial = await month.innerText()
    assert.equal(await calendar.locator(".month-days button").count(), 42)
    await calendar.getByRole("button", { name: "Next month" }).click()
    assert.notEqual(await month.innerText(), initial)
    await calendar.getByRole("button", { name: "Previous month" }).click()
    assert.equal(await month.innerText(), initial)
    await calendar.locator(".month-days button:not([aria-current])").first().click()
    assert(await calendar.getByText("No events").isVisible())
    await calendar.getByRole("button", { name: "Today" }).click()
    await calendar.getByRole("button", { name: "Join" }).click()
    assert(await calendar.isHidden())
    assert(await desktop.locator("#demo-meeting").isVisible())
    await page.keyboard.press("Escape")
    assert(await desktop.locator("#demo-meeting").isHidden())
    await clock.click()
    await clock.click()
    assert(await calendar.isHidden())
    await clock.click()
    await desktop.locator("#sound").click()
    assert(await calendar.isHidden())
    await page.keyboard.press("Escape")
  }
}

async function checkGuide(page) {
  await page.goto(pathToFileURL(path.resolve(__dirname, "../docs/guide.html")).href)
  for (const width of [1440, 820, 390, 320]) {
    await page.setViewportSize({ width, height: 850 })
    const section = page.locator("#files")
    const screenshot = section.locator(".menu-example img")
    await screenshot.scrollIntoViewIfNeeded()
    await screenshot.evaluate(image => image.decode())
    assert(await section.evaluate(element => getComputedStyle(element).display === "block"),
      "Homepage grid leaked into the Files guide")
    assert(await section.evaluate(element => element.scrollWidth <= element.clientWidth),
      width + "px: Files guide overflows")
    for (const id of ["finder", "file-menus", "files-window", "files-terminal", "files-git"]) {
      assert(await section.locator("#" + id).isVisible())
    }
  }
  for (const [demo, action, result] of [
    ["progress", "reset", "0%"],
    ["counter", "plus", "4 done"],
    ["chart", "range", "173 pages"]
  ]) {
    await page.click('[data-demo="' + demo + '"]')
    await page.click("#" + action)
    assert.equal(await page.innerText("#indicator"), result)
    const source = page.locator(".source .code:visible code")
    assert.equal(await source.count(), 1)
    assert.match(await source.textContent(), /taskbar.extension\(/)
  }
}

async function main() {
  const browser = await chromium.launch({ channel: "chrome" })
  try {
    const page = await browser.newPage()
    page.setDefaultTimeout(3000)
    const errors = []
    page.on("pageerror", error => errors.push(error.message))
    for (const width of [1440, 1024, 820, 768, 681, 680, 600, 540, 411, 390, 320]) {
      await checkDesktop(page, width)
    }
    await checkGuide(page)
    assert.deepEqual(errors, [])
    console.log(
      "Website: verified track changes, likes, toolbar alignment and calendar interactions on both edges, the Files guide and all three extension demos."
    )
  } finally {
    await browser.close()
  }
}

main().catch(error => {
  console.error(error)
  process.exitCode = 1
})
