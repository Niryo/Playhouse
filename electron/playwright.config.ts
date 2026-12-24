import { defineConfig } from '@playwright/test'
import { join, resolve } from 'node:path'

// Each test opens its own isolated profile and real daemon, so cases run in parallel safely.
// Select cases by their shared contract ID: pnpm test:ui -g test_whole_screen_appearance
const artifacts = resolve(process.env.PLAYHOUSE_ELECTRON_ARTIFACTS || join(__dirname, 'test-results', 'artifacts'))
export default defineConfig({
  testDir: 'tests',
  testMatch: '**/*.spec.ts',
  timeout: 180_000,
  workers: Number(process.env.PLAYHOUSE_ELECTRON_WORKERS || 2),
  forbidOnly: true,
  retries: 0,
  outputDir: join(artifacts, 'playwright-output'),
  reporter: [['list'], ['json', { outputFile: join(artifacts, 'results.json') }]],
  use: { testIdAttribute: 'data-testid', trace: 'retain-on-failure', screenshot: 'off' }
})
