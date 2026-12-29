// Captures the Electron atom snapshots of scripts/atom-snapshots/catalog-fixtures.json into a
// folder, for comparing a change with the native references while developing:
//
//   PLAYHOUSE_BIN=<native Debug app>/Contents/MacOS node capture-atoms.mjs <output> [fixture-id-prefix...]
//   python3 ../scripts/atom-snapshots/compare.py --manifest <output>/manifest.json \
//     --reference ../scripts/atom-snapshots/macos --candidate <output> --output <output>/comparison
//
// It launches the built app (pnpm build) once per scale in its own temporary profile and daemon,
// as a direct app launch with PLAYHOUSE_ATOM_SNAPSHOTS=1, which opens the snapshot canvas
// (src/renderer/snapshot.html). The Tart and Linux runners call it with --atoms.
import { _electron } from 'playwright'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { development } from './dev-bin.mjs'
import { profile } from './profile.mjs'

// Check local geometry as well as the full-page image. The dimensions here are points
// in the AppKit catalog, independent of the display scale.
async function checkMacFixture(page, fixture) {
  const name = fixture.id.split('.').slice(0, -2).join('.')
  if (name === 'markdown') await page.locator('.code .hl-k').first().waitFor({ timeout: 5000 })
  await page.evaluate(name => {
    const one = selector => {
      const node = document.querySelector(selector)
      if (!node) throw Error(name + ' lacks ' + selector)
      return node
    }
    const rect = selector => one(selector).getBoundingClientRect()
    const near = (actual, target, delta = 1) => {
      if (Math.abs(actual - target) > delta) throw Error(name + ': expected ' + target + 'pt, measured ' + actual)
    }
    if (name === 'button') {
      for (const [id, height] of [['bordered', 26], ['bordered-small', 20], ['prominent', 24], ['large', 28]]) {
        near(rect('[data-testid=button-' + id + ']').height, height, 0.25)
      }
    }
    if (name === 'stack.layers') near(rect('[data-testid=stack-edges-text]').right, rect('[data-testid=stack-edges]').right)
    if (name === 'panel.page') {
      const panel = rect('[data-testid=panel-accent]')
      const login = rect('[data-testid=panel-accent] [data-atom=Text]')
      near(login.x + login.width / 2, panel.x + panel.width / 2)
    }
    if (name === 'scroll') near(rect('[data-testid=scroll-add]').y, 126, 3)
    if (name === 'disclosure.expanded') near(rect('[data-testid=disclosure-first]').x, 12)
    if (name === 'toggle.standard') {
      const knob = rect('.track:not(.on) .knob')
      near(knob.width, 32, 0.5)
      near(knob.height, 20, 0.5)
    }
    if (name === 'text' || name === 'textfield') {
      const field = one(name === 'text' ? '[data-testid=text-selectable]' : 'textarea')
      const face = getComputedStyle(field).fontFamily
      if (!face.startsWith('"System SF Mono"') || !document.fonts.check('13px "System SF Mono"')) {
        throw Error('Missing SF Mono on ' + name + ': ' + face)
      }
    }
    if (name === 'markdown') {
      const items = [...document.querySelectorAll('.list li')]
      near(items[1].getBoundingClientRect().y - items[0].getBoundingClientRect().y, 24)
      const keyword = getComputedStyle(one('.code .hl-k')).color
      if (keyword === getComputedStyle(one('.code')).color) throw Error('Swift code has no keyword colour')
    }
  }, name)
}

const here = dirname(fileURLToPath(import.meta.url))
const [output, ...prefixes] = process.argv.slice(2)
if (!output || !process.env.PLAYHOUSE_BIN) {
  console.error('Usage: PLAYHOUSE_BIN=<dir> node capture-atoms.mjs <output> [fixture-id-prefix...]')
  process.exit(2)
}
const manifest = JSON.parse(readFileSync(join(here, '../scripts/atom-snapshots/catalog-fixtures.json'), 'utf8'))
const fixtures = manifest.fixtures.filter(fixture => !prefixes.length || prefixes.some(prefix => fixture.id.startsWith(prefix)))
const out = resolve(output)
mkdirSync(out, { recursive: true })
// Every selected fixture, compared in advisory mode, for the shared comparator.
writeFileSync(join(out, 'manifest.json'), JSON.stringify({
  fixtures: fixtures.map(({ id }) => ({ id, comparison: 'advisory', reason: 'Electron development capture.', platforms: ['macos', 'linux'] }))
}, null, 1))

const root = realpathSync(mkdtempSync(join(tmpdir(), 'ph-electron-atoms-')))
const tools = development(root)
const { env } = profile(root, false, undefined, tools)
try {
  for (const scale of [1, 2]) {
    const batch = fixtures.filter(fixture => fixture.scale === scale)
    if (!batch.length) continue
    const app = await _electron.launch({
      args: ['.', `--force-device-scale-factor=${scale}`], cwd: here,
      env: { ...env, PLAYHOUSE_ELECTRON_PROFILE: root, PLAYHOUSE_ATOM_SNAPSHOTS: '1', TZ: 'UTC', LANG: 'en_US.UTF-8' }
    })
    try {
      const page = await app.firstWindow()
      page.on('pageerror', error => console.error(error))
      await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1200, 1000))
      await page.waitForFunction(() => 'phSnapshot' in window)
      for (const fixture of batch) {
        const { errors } = await page.evaluate(value => window.phSnapshot(value), fixture)
        if (errors.length) console.warn(`${fixture.id}: ${errors.join('; ')}`)
        if (process.platform === 'darwin') await checkMacFixture(page, fixture)
        await page.locator(`[data-testid=atom-snapshot-canvas][data-fixture="${fixture.id}"]`)
          .screenshot({ path: join(out, `${fixture.id}.png`), scale: 'device', animations: 'disabled', caret: 'hide' })
        console.log(`captured ${fixture.id}`)
      }
    } finally {
      await app.close()
    }
  }
} finally {
  spawnSync(join(tools.PLAYHOUSE_BIN, 'playhouse-cli'), ['daemon', 'shutdown'], { env })
  rmSync(root, { recursive: true, force: true })
}
