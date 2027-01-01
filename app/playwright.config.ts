import { defineConfig } from '@playwright/test'
import { readdirSync, readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

// Each test opens its own isolated profile and real daemon, so cases run in parallel safely.
// Select cases by their shared contract ID: pnpm test:ui -g test_whole_screen_appearance
const artifacts = resolve(process.env.PLAYHOUSE_ELECTRON_ARTIFACTS || join(__dirname, 'test-results', 'artifacts'))
// Benchmarks (bench_*) are not parity cases. They are left out of a run unless selected by name, so
// a full run executes every case it lists and reports no skipped test.
const selected = (process.env.PLAYHOUSE_ELECTRON_SELECTED_CASES ?? '').split('|').filter(Boolean)
const benchmarks = ['conversation-benchmark.spec.ts']
// The update cases install macOS .app bundles, so only macOS runs them. On Linux the installed
// playhouse-electron .deb updates through the package installer and APT, and each of these cases has
// its own installed-package port there: scripts/test-linux-electron-update-docker.sh
// (scripts/linux/electron-installed-cases/).
const macOSOnly = process.platform === 'darwin' ? [] : ['updates.spec.ts', 'updates-own-app.spec.ts']
// Live provider cases (live_*) use this machine's signed-in Claude Code or Codex, so only
// scripts/test-live-ui.sh runs them.
const live = process.env.PLAYHOUSE_RUN_LIVE_INTEGRATION === '1' ? [] : ['live-providers.spec.ts']
const ignored = [...live, ...(selected.some(name => name.startsWith('bench_')) ? [] : benchmarks), ...macOSOnly]
// Cases annotated app-focus run alone (tests/support/focusLock.ts). Spread among the others, each one
// first idles every worker until the cases already running end, so they run one after another once
// the rest are done. A case this misses still takes the lock; it only waits longer for it.
const testDir = join(__dirname, 'tests')
const focusCases = readdirSync(testDir).filter(name => name.endsWith('.spec.ts')).flatMap(name =>
  [...readFileSync(join(testDir, name), 'utf8').matchAll(/^test\('(\w+)', \{ annotation: \{ type: 'app-focus' \} \}/gm)].map(match => match[1]))
const focus = new RegExp(`\\b(${focusCases.join('|')})$`)
export default defineConfig({
  testDir,
  testMatch: '**/*.spec.ts',
  testIgnore: ignored.map(name => `**/${name}`),
  timeout: 180_000,
  workers: Number(process.env.PLAYHOUSE_ELECTRON_WORKERS || 2),
  projects: [{ name: 'shared', grepInvert: focus }, { name: 'app-focus', grep: focus, workers: 1 }],
  forbidOnly: true,
  retries: 0,
  outputDir: join(artifacts, 'playwright-output'),
  reporter: [['list'], ['json', { outputFile: join(artifacts, 'results.json') }]],
  use: { testIdAttribute: 'data-testid', trace: 'retain-on-failure', screenshot: 'off' }
})
