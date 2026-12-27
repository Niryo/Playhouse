// Reads and drives the installed Electron app's board window over the debugging port it was
// opened with, for scripts/linux/test-electron-update-installation.sh (the GTK cases use
// accessible-window.py). Elements are found by their data-testid, the native identifier.
// Usage: node electron-window.mjs PORT read ID | click ID | capture PATH [ID]
// read prints the element's visible text (or, when it has none, its aria-label) once it is
// visible (within 20 seconds); click waits for it.
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const require = createRequire(import.meta.url)
const { chromium } = require(join(dirname(fileURLToPath(import.meta.url)), 'playwright-core'))
const [port, command, ...rest] = process.argv.slice(2)
if (!/^\d+$/.test(port ?? '') || !['read', 'click', 'capture'].includes(command)) {
  console.error('Usage: node electron-window.mjs PORT read ID | click ID | capture PATH [ID]')
  process.exit(2)
}
const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`, { timeout: 20000 })
try {
  const pages = browser.contexts().flatMap(context => context.pages())
  const page = pages.find(candidate => candidate.url().endsWith('/renderer/index.html')) ?? pages[0]
  if (!page) throw Error('The app has no window')
  const element = id => page.locator(`[data-testid="${id}"]`).first()
  if (command === 'read') {
    const target = element(rest[0])
    await target.waitFor({ state: 'visible', timeout: 20000 })
    // A card's identifier is on its empty overlay button, named only by aria-label.
    const text = (await target.innerText()).trim()
    console.log(text || ((await target.getAttribute('aria-label')) ?? '').trim())
  } else if (command === 'click') {
    await element(rest[0]).click({ timeout: 20000 })
  } else {
    const [path, id] = rest
    if (id) await element(id).screenshot({ path, timeout: 20000 })
    else await page.screenshot({ path })
  }
} finally {
  // Disconnects; the app keeps running.
  await browser.close()
}
