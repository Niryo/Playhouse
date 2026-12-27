// Reads and drives the installed Electron app's board window over the debugging port it was
// opened with, for scripts/linux/test-electron-update-installation.sh and its installed cases
// (electron-installed-cases/; the GTK cases use accessible-window.py). Elements are found by their
// data-testid, the native identifier.
// Usage: node electron-window.mjs PORT COMMAND ...
//   read ID            the element's visible text (or, when it has none, its aria-label) once it is
//                      visible (within 20 seconds)
//   click ID [X Y]     clicks it once it is there (at X,Y within it when given, as a reader clicks a
//                      card near its title)
//   describe ID        JSON {text, label, help, value, enabled, bounds: [x, y, width, height],
//                      viewport: [width, height]} of the first visible match, or null at once
//   count ID           how many visible elements carry the identifier
//   absent ID [S]      waits up to S seconds (default 10) until no visible element carries it
//   type ID TEXT       clicks a text control, selects its text and types TEXT ('' clears it)
//   capture PATH [ID]  a screenshot of the window, or of the element
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const require = createRequire(import.meta.url)
const { chromium } = require(join(dirname(fileURLToPath(import.meta.url)), 'playwright-core'))
const [port, command, ...rest] = process.argv.slice(2)
const commands = ['read', 'click', 'describe', 'count', 'absent', 'type', 'capture']
if (!/^\d+$/.test(port ?? '') || !commands.includes(command)) {
  console.error(`Usage: node electron-window.mjs PORT ${commands.join(' | ')} ...`)
  process.exit(2)
}
const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`, { timeout: 20000 })
try {
  const pages = browser.contexts().flatMap(context => context.pages())
  const page = pages.find(candidate => candidate.url().endsWith('/renderer/index.html')) ?? pages[0]
  if (!page) throw Error('The app has no window')
  const element = id => page.locator(`[data-testid="${id}"]`).first()
  const visible = id => page.locator(`[data-testid="${id}"]:visible`)
  if (command === 'read') {
    const target = element(rest[0])
    await target.waitFor({ state: 'visible', timeout: 20000 })
    // A card's identifier is on its empty overlay button, named only by aria-label.
    const text = (await target.innerText()).trim()
    console.log(text || ((await target.getAttribute('aria-label')) ?? '').trim())
  } else if (command === 'click') {
    const [id, x, y] = rest
    const position = x !== undefined && y !== undefined ? { x: Number(x), y: Number(y) } : undefined
    await element(id).click({ timeout: 20000, position })
  } else if (command === 'describe') {
    const matches = visible(rest[0])
    if (await matches.count() === 0) {
      console.log('null')
    } else {
      const target = matches.first()
      const box = await target.boundingBox()
      const description = await target.evaluate(node => ({
        text: (node.innerText ?? '').trim(),
        label: node.getAttribute('aria-label'),
        help: node.getAttribute('title'),
        value: node.getAttribute('data-accessibility-value'),
        enabled: !(node.disabled || node.getAttribute('aria-disabled') === 'true'),
        viewport: [window.innerWidth, window.innerHeight]
      }))
      description.bounds = box ? [box.x, box.y, box.width, box.height].map(Math.round) : null
      console.log(JSON.stringify(description))
    }
  } else if (command === 'count') {
    console.log(await visible(rest[0]).count())
  } else if (command === 'absent') {
    const deadline = Date.now() + Number(rest[1] ?? 10) * 1000
    while (await visible(rest[0]).count() > 0) {
      if (Date.now() > deadline) throw Error(`${rest[0]} is still shown`)
      await page.waitForTimeout(200)
    }
  } else if (command === 'type') {
    const [id, text] = rest
    await element(id).click({ timeout: 20000 })
    await page.keyboard.press('Control+a')
    if (text) await page.keyboard.type(text, { delay: 12 })
    else await page.keyboard.press('Backspace')
  } else {
    const [path, id] = rest
    if (id) await element(id).screenshot({ path, timeout: 20000 })
    else await page.screenshot({ path })
  }
} finally {
  // Disconnects; the app keeps running.
  await browser.close()
}
