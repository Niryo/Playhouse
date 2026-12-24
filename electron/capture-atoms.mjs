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
