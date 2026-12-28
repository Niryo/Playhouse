import type { ElectronApplication, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { attachScreenshot, card, expectTaskIn } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openNewTaskConversation, repositoryFixture, searchInput } from './support/repositories'
import { openTask } from './support/transcript'

/**
 * Task-store persistence (PlayhouseUITests+Cases02): open and read failures of an isolated store
 * logged in detail while the window stays on its own board, the DEBUG test identity refusing a
 * data directory outside the temporary area or a linked store, and a data directory holding only
 * SwiftData stores of earlier releases opening as an empty GRDB store. The CLI is the profile's
 * app-bundled CLI with a DEBUG test identity (dev-bin.mjs), so it reaches the same daemon the
 * window uses, with another PLAYHOUSE_DATA_DIRECTORY for the isolated stores, as the native runCLI
 * passes extraEnvironment.
 */

/** The environment that points a CLI request at another data directory than the window's. */
function isolatedStore(directory: string): NodeJS.ProcessEnv {
  return {
    PLAYHOUSE_DATA_DIRECTORY: directory,
    // The profile's managed worktree root sits inside its own data directory (profile.mjs); keep
    // the isolated store's inside its directory too.
    PLAYHOUSE_E2E_WORKTREE_DIRECTORY: join(directory, 'task-worktrees')
  }
}

/** The JSON lines of a Diagnostics.jsonl file. */
function diagnosticEvents(path: string): Record<string, any>[] {
  return readFileSync(path, 'utf8').split('\n').filter(line => line.trim()).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

/** launchApp: the window opens on its board. */
async function launchOnBoard(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** app.state == .runningForeground: the window is still open and shows its board. */
async function expectWindowStillOnBoard(app: ElectronApplication, page: Page, message: string) {
  expect(page.isClosed(), message).toBe(false)
  const window = await app.browserWindow(page)
  try {
    await expect.poll(() => window.evaluate(win => !win.isDestroyed() && win.isVisible() && win.isFocused()), { message }).toBe(true)
  } finally {
    await window.dispose()
  }
}

const OPEN_FAILURE = 'test_persistence_store_open_failure_records_detailed_error'

// case-contract: test_persistence_store_open_failure_records_detailed_error | A real task-store open failure against an isolated invalid store path returns an error and durably logs the phase, exact underlying error domain/code/userInfo, resolved store path, file/sidecar snapshot, and read-only schema probe failure; the paired visible UI case keeps Playhouse open on its normal board while the same isolated CLI/XPC request fails and verifies the persisted diagnostic.
test('test_persistence_store_open_failure_records_detailed_error', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const { app, page } = await launchOnBoard(playhouse)
  const failureDirectory = join(playhouse.dataDirectory, 'invalid-store-open')
  mkdirSync(failureDirectory)
  // A directory where the store file belongs, so opening the store fails.
  const store = join(failureDirectory, 'Playhouse-v3.sqlite')
  mkdirSync(store)

  const failed = playhouse.cliFailureWith(isolatedStore(failureDirectory), 'task', 'list')
  expect(failed.ok, 'The bridge explicitly reports the isolated store failure.').toBe(false)
  expect(failed.status, 'The isolated store open failure exits with status 1.').toBe(1)
  const diagnosticPath = join(failureDirectory, 'Diagnostics.jsonl')
  expect(existsSync(diagnosticPath), 'The failure is logged durably in the isolated data directory.').toBe(true)
  const failedOpen = diagnosticEvents(diagnosticPath).find(event => event.event === 'persistence.store.open.failed')
  expect(failedOpen, 'The store open failure is logged.').toBeTruthy()
  expect(failedOpen!.phase).toBe('model-container-open')
  expect(playhouse.stored(failedOpen!.storePath)).toBe(playhouse.stored(store))
  expect(failedOpen!.storeFileExists).toBe('true')
  expect(typeof failedOpen!.storeWALExists).toBe('string')
  expect(typeof failedOpen!.storeSHMExists).toBe('string')
  expect(typeof failedOpen!.errorDescription).toBe('string')
  expect(typeof failedOpen!.error0Domain).toBe('string')
  expect(typeof failedOpen!.error0Code).toBe('string')
  expect(typeof failedOpen!.error0UserInfoKeys).toBe('string')
  expect(typeof failedOpen!.error0UserInfoKeyCount).toBe('string')
  expect(typeof failedOpen!.error0UserInfo).toBe('string')
  expect(failedOpen!.schemaProbeResult).toBe('open-failed')
  expect(typeof failedOpen!.schemaProbeSQLiteMessage).toBe('string')
  await expectWindowStillOnBoard(app, page, 'The normal Playhouse app should remain open after the isolated CLI failure.')
  await expect(page.getByTestId('board-title'), 'The normal board should remain visible after the isolated CLI failure.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('alertdialog'), 'The isolated failure raises no alert in the window.').toHaveCount(0)
  await attachScreenshot(page, OPEN_FAILURE, 'board-stays-open-after-isolated-store-open-failure')
})

const READ_FAILURE = 'test_persistence_read_failure_records_detailed_error'

// case-contract: test_persistence_read_failure_records_detailed_error | A real task-store read failure against an isolated store with a missing task column returns an error and logs a correlated read ID, error domain/code/userInfo, store path, file/sidecar snapshot, and the exact missing-column message from a read-only schema probe before the CLI/XPC request completes; the paired visible UI case keeps the normal task board open and verifies the same isolated failure record.
test('test_persistence_read_failure_records_detailed_error', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const { app, page } = await launchOnBoard(playhouse)
  const failureDirectory = join(playhouse.dataDirectory, 'fetch-failure')
  mkdirSync(failureDirectory)
  playhouse.cliWith(isolatedStore(failureDirectory), 'task', 'create', '--title', 'Missing column read failure',
    '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary'))
  const store = join(failureDirectory, 'Playhouse-v3.sqlite')
  const corrupt = spawnSync('python3', ['-c', `
import sqlite3, sys
with sqlite3.connect(sys.argv[1], timeout=30) as db:
    db.execute("ALTER TABLE board_tasks DROP COLUMN progressLabel")
`, store], { encoding: 'utf8' })
  expect(corrupt.status, `The isolated test store should lose its progress label column: ${corrupt.stdout}${corrupt.stderr}`).toBe(0)

  const failed = playhouse.cliFailureWith(isolatedStore(failureDirectory), 'task', 'list')
  expect(failed.ok, 'The bridge explicitly reports the isolated store failure.').toBe(false)
  expect(failed.status, 'The isolated store read failure exits with status 1.').toBe(1)
  const events = diagnosticEvents(join(failureDirectory, 'Diagnostics.jsonl'))
  const failedRead = events.find(event => event.event === 'persistence.read.failed' && event.operation === 'BoardTaskManager.list')
  expect(failedRead, 'The failed board read is logged before the request completes.').toBeTruthy()
  const readID = failedRead!.readID
  expect(typeof readID === 'string' && readID.length > 0, 'The failed read has a read ID.').toBe(true)
  expect(playhouse.stored(failedRead!.storePath)).toBe(playhouse.stored(store))
  expect(failedRead!.storeFileExists).toBe('true')
  expect(typeof failedRead!.storeWALExists).toBe('string')
  expect(typeof failedRead!.storeSHMExists).toBe('string')
  expect(typeof failedRead!.errorDescription).toBe('string')
  expect(typeof failedRead!.error0Domain).toBe('string')
  expect(typeof failedRead!.error0Code).toBe('string')
  expect(typeof failedRead!.error0UserInfoKeys).toBe('string')
  expect(typeof failedRead!.error0UserInfoKeyCount).toBe('string')
  expect(typeof failedRead!.error0UserInfo).toBe('string')
  expect(failedRead!.schemaProbeResult).toBe('prepare-failed')
  expect(failedRead!.schemaProbeSQLiteCode).toBe('1')
  expect(String(failedRead!.schemaProbeSQLiteMessage)).toContain('no such column')
  expect(String(failedRead!.schemaProbeSQLiteMessage)).toContain('progressLabel')
  expect(events.some(event => event.event === 'persistence.read.started' && event.readID === readID
    && playhouse.stored(String(event.storePath)) === playhouse.stored(store)), 'The error should correlate to its started store read.').toBe(true)
  await expectWindowStillOnBoard(app, page, 'The normal app should stay open while the isolated bridge store fails.')
  await expect(page.getByTestId('board-title'), 'The normal app board should stay available while the isolated bridge store fails.').toBeVisible({ timeout: 5_000 })
  // The window's own store is untouched: its board still lists no task from the isolated store.
  await expect(card(page, 'Missing column read failure'), "The isolated store's task never reaches the window's board.").toHaveCount(0)
  await attachScreenshot(page, READ_FAILURE, 'board-stays-open-after-isolated-store-read-failure')
})

const GUARD = 'test_test_bundle_rejects_unisolated_data_directory'
const GUARD_OWNER = 'Playhouse bridge guard test (v1).\n'

/**
 * The Electron test profile runs a DEBUG test identity (dev-bin.mjs gives each profile its own
 * `.e2e.electron-…` bundle ID), and Swift accepts that identity's data directory only under the
 * temporary directory (profile.mjs creates it there). A request from the profile's CLI that names
 * a data directory outside it, or a linked store inside it, is refused before either store opens,
 * while the window keeps working on its own isolated store.
 */
// case-contract: test_test_bundle_rejects_unisolated_data_directory | A test-built Playhouse service rejects a data directory outside the temporary test area and a linked store inside it before creating or opening either store; the visible app remains on its isolated board and can still read its tasks.
test('test_test_bundle_rejects_unisolated_data_directory', async ({ playhouse }) => {
  const { page } = await launchOnBoard(playhouse)
  expect(playhouse.electronID, 'The Electron test profile runs a DEBUG test identity.').toContain('.e2e.electron-')
  const title = 'Isolated board remains available'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt).id as string
  await expectTaskIn(page, title, 'Backlog')

  const unsafe = join(homedir(), `Playhouse-bridge-guard-${randomUUID()}`)
  expect(existsSync(unsafe)).toBe(false)
  expect(unsafe.startsWith('/tmp/') || unsafe.startsWith('/var/tmp/')).toBe(false)
  mkdirSync(unsafe)
  const marker = join(unsafe, '.playhouse-test-owner')
  writeFileSync(marker, GUARD_OWNER)
  try {
    const denied = playhouse.cliFailureWith(isolatedStore(unsafe), 'board', 'list')
    expect(denied.status).toBe(1)
    expect({ code: denied.code, message: denied.message }).toEqual({
      code: 'operation_failed', message: 'A Playhouse test bundle requires an isolated temporary data directory.'
    })
    expect(existsSync(join(unsafe, 'Playhouse-v3.sqlite')), 'The refused directory gets no store.').toBe(false)
    const linked = join(playhouse.dataDirectory, 'linked-store')
    mkdirSync(linked)
    symlinkSync(join(unsafe, 'Playhouse-v3.sqlite'), join(linked, 'Playhouse-v3.sqlite'))
    const linkedDenied = playhouse.cliFailureWith(isolatedStore(linked), 'board', 'list')
    expect(linkedDenied.status).toBe(1)
    expect({ code: linkedDenied.code, message: linkedDenied.message }).toEqual({
      code: 'operation_failed', message: 'A Playhouse test bundle cannot open a linked task store.'
    })
    expect(existsSync(join(unsafe, 'Playhouse-v3.sqlite')), 'The linked store is never created.').toBe(false)
  } finally {
    // Remove only a guard folder this case created and marked.
    expect(readFileSync(marker, 'utf8'), 'Refusing to remove a guard fixture without its ownership marker.').toBe(GUARD_OWNER)
    rmSync(unsafe, { recursive: true, force: true })
  }
  expect(playhouse.cli('task', 'get', taskID).title).toBe(title)
  await expectTaskIn(page, title, 'Backlog')
  await attachScreenshot(page, GUARD, 'isolated-board-after-refused-data-directories')
})

const LEGACY = 'test_legacy_swiftdata_store_is_left_untouched'

// case-contract: test_legacy_swiftdata_store_is_left_untouched | A data directory holding only SwiftData stores of earlier releases (Playhouse-v2.store with its WAL and the older Playhouse.store) opens as an empty GRDB task store: CLI/XPC reads list no tasks, a new task saves to Playhouse-v3.sqlite, the SwiftData files stay byte-for-byte unchanged and no import snapshot is written; the visible app opens such a directory on an empty board and saves a new task there.
test('test_legacy_swiftdata_store_is_left_untouched', async ({ playhouse }) => {
  const legacyFiles: [string, string][] = [
    [join(playhouse.dataDirectory, 'Playhouse-v2.store'), 'SwiftData store of an earlier release'],
    [join(playhouse.dataDirectory, 'Playhouse-v2.store-wal'), 'Its write-ahead log'],
    [join(playhouse.dataDirectory, 'Playhouse.store'), 'The older SwiftData store']
  ]
  // Written before anything opens the profile's data directory, as the native case does before launchApp.
  for (const [path, contents] of legacyFiles) writeFileSync(path, contents)
  const fixture = repositoryFixture(playhouse)
  const { page } = await launchOnBoard(playhouse)
  playhouse.cli('settings', 'set-parent', fixture.parent)
  expect(playhouse.tasks(), 'A directory holding only SwiftData stores opens with no tasks.').toEqual([])
  expect(existsSync(join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'))).toBe(true)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 5_000 })
  await expect(page.locator('[data-testid^="task-card-"]'), 'The visible board shows no task cards.').toHaveCount(0)
  await attachScreenshot(page, LEGACY, 'empty-board-beside-swiftdata-stores')

  await openNewTaskConversation(page)
  // chooseRepositorySuggestion("primary")
  if (!(await page.getByTestId('conversation-repository-search').count())) await page.getByTestId('add-conversation-repository-button').click()
  await expect(page.getByTestId('conversation-repository-search'), 'The conversation picker should be open before choosing a repository.').toBeVisible({ timeout: 5_000 })
  await searchInput(page).click()
  await page.keyboard.type('primary')
  await page.getByTestId('conversation-repository-suggestion-primary').click()
  await expect(page.getByTestId('conversation-repository-badge-primary'), 'The selected repository should appear in the conversation header.').toBeVisible({ timeout: 10_000 })
  // saveNewTaskPromptAndReturnToBoard: named first, so Back doesn't name it from the draft.
  const taskID = playhouse.tasks()[0].id
  playhouse.cli('task', 'rename', taskID, '--title', 'First GRDB task')
  await page.getByTestId('message-composer').click()
  await page.keyboard.type('Saved to the new store')
  await expect.poll(() => playhouse.cli('task', 'get', taskID).savedPrompt, { timeout: 10_000 }).toBe('Saved to the new store')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title'), 'Returning to the board should preserve the automatically saved prompt.').toBeVisible({ timeout: 10_000 })
  await expect(card(page, 'First GRDB task'), 'The created task should be visible with its deterministic test title.').toBeVisible({ timeout: 10_000 })
  expect(playhouse.tasks().map(task => task.title)).toEqual(['First GRDB task'])
  const saved = spawnSync('python3', ['-c', `
import pathlib, sqlite3, sys
with sqlite3.connect(pathlib.Path(sys.argv[1]).as_uri() + "?mode=ro", uri=True) as db:
    for title, in db.execute("SELECT title FROM board_tasks"):
        print(title)
`, join(playhouse.dataDirectory, 'Playhouse-v3.sqlite')], { encoding: 'utf8' })
  expect(saved.status, saved.stderr).toBe(0)
  expect(saved.stdout.trim(), 'The new task is saved in the GRDB store.').toBe('First GRDB task')
  await attachScreenshot(page, LEGACY, 'new-task-on-the-grdb-board')
  await openTask(page, 'First GRDB task')
  await expect(page.getByTestId('message-composer')).toHaveText('Saved to the new store')
  for (const [path, contents] of legacyFiles) expect(readFileSync(path, 'utf8'), `${path} stays as it was.`).toBe(contents)
  expect(readdirSync(playhouse.dataDirectory).filter(name => name.startsWith('.store-migration-') || name.startsWith('.swiftdata-')),
    'No import snapshot is written.').toEqual([])
})
