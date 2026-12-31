import type { ElectronApplication, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { alertNamed, attachScreenshot, card, expectTaskIn } from './support/board'
import { expect, fixtureTaskPrompt, openProfile, test, type Playhouse } from './support/playhouse'
import { chooseRepositorySuggestion, openNewTaskConversation, repositoryFixture, saveNewTaskPromptAndReturnToBoard } from './support/repositories'
import { openTask, returnToBoard } from './support/transcript'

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

/** The JSON lines of a Diagnostics.jsonl file; a malformed line fails the case. */
function diagnosticEvents(path: string): Record<string, any>[] {
  return readFileSync(path, 'utf8').split('\n').filter(line => line.trim()).map(line => JSON.parse(line))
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
  const isolated = await openProfile()
  try {
    const failureDirectory = isolated.dataDirectory
    // A directory where the store file belongs, so opening the store fails.
    const store = join(failureDirectory, 'Playhouse-v3.sqlite')
    mkdirSync(store)

    const failed = isolated.cliFailure('task', 'list')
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
  } finally {
    await isolated.close()
  }
  await expectWindowStillOnBoard(app, page, 'The normal Playhouse app should remain open after the isolated CLI failure.')
  await expect(page.getByTestId('board-title'), 'The normal board should remain visible after the isolated CLI failure.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('alertdialog'), 'The isolated failure raises no alert in the window.').toHaveCount(0)
  await attachScreenshot(page, OPEN_FAILURE, 'board-stays-open-after-isolated-store-open-failure')
})

const READ_FAILURE = 'test_persistence_read_failure_records_detailed_error'

// case-contract: test_persistence_read_failure_records_detailed_error | A real task-store read failure against an isolated store with a missing task column returns an error and logs a correlated read ID, error domain/code/userInfo, store path, file/sidecar snapshot, and the exact missing-column message from a read-only schema probe before the CLI/XPC request completes; the paired visible UI case keeps the normal task board open and verifies the same isolated failure record.
test('test_persistence_read_failure_records_detailed_error', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const { app, page } = await launchOnBoard(playhouse)
  const isolated = await openProfile()
  try {
    const failureDirectory = isolated.dataDirectory
    isolated.cli('task', 'create', '--title', 'Missing column read failure',
      '--prompt', fixtureTaskPrompt, '--root', isolated.repository('primary'))
    const store = join(failureDirectory, 'Playhouse-v3.sqlite')
    const corrupt = spawnSync('python3', ['-c', `
import sqlite3, sys
with sqlite3.connect(sys.argv[1], timeout=30) as db:
    db.execute("ALTER TABLE board_tasks DROP COLUMN progressLabel")
`, store], { encoding: 'utf8' })
    expect(corrupt.status, `The isolated test store should lose its progress label column: ${corrupt.stdout}${corrupt.stderr}`).toBe(0)

    const failed = isolated.cliFailure('task', 'list')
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
  } finally {
    await isolated.close()
  }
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
  await chooseRepositorySuggestion(page, 'primary')
  await saveNewTaskPromptAndReturnToBoard(playhouse, page, 'First GRDB task', 'Saved to the new store')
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

// case-contract: test_version_13_tasks_gain_completion_dates | Opening a version 13 board without board_tasks.completedAt adds the column before the first task read. The CLI and the visible board keep the existing Backlog task with its original title and no completion date.
test('test_version_13_tasks_gain_completion_dates', async ({ playhouse }) => {
  const title = 'Before completion dates'
  playhouse.cli('task', 'create', '--title', title, '--prompt', 'Keep this task.')
  playhouse.cli('daemon', 'shutdown')
  const store = join(playhouse.dataDirectory, 'Playhouse-v3.sqlite')
  const downgrade = spawnSync('/usr/bin/sqlite3', [store,
    'BEGIN; ALTER TABLE board_tasks DROP COLUMN completedAt; PRAGMA user_version = 13; COMMIT;'
  ], { encoding: 'utf8' })
  expect(downgrade.status, downgrade.stderr).toBe(0)

  const { page } = await launchOnBoard(playhouse)
  await expectTaskIn(page, title, 'Backlog')
  const result = spawnSync('/usr/bin/sqlite3', ['-readonly', store, 'SELECT completedAt IS NULL FROM board_tasks;'], { encoding: 'utf8' })
  expect(result.status, result.stderr).toBe(0)
  expect(result.stdout.trim()).toBe('1')
  await attachScreenshot(page, 'test_version_13_tasks_gain_completion_dates', 'upgraded-backlog')
})

const LEGACY_ARTIFACTS = 'test_legacy_artifact_store_gains_source_urls'

// case-contract: test_legacy_artifact_store_gains_source_urls | A populated version 12 task store whose conversation_artifacts table lacks sourceURL upgrades when it opens, before any artifact is read, including when several services open it at once. Its artifacts keep every stored value and preview and have no URL, a URL saved afterwards is still there after the store reopens, and deleting a task with a legacy artifact leaves other tasks and their artifacts alone. A store that already gained the column by hand keeps its URLs, and a fresh store saves and reopens one. A failed upgrade reports the exact SQLite error and leaves the stored rows, columns and version as they were, so the next open can finish it. The visible app opens the legacy store on its board, shows the legacy preview with Copy path and a later artifact with Copy URL after a relaunch, and deletes the legacy task while the other task keeps its preview.
test('test_legacy_artifact_store_gains_source_urls', async ({ playhouse }) => {
  const titles = ['Legacy artifact', 'Unrelated task']
  const begin = (task: string, title: string, heading: string, url?: string): string => {
    const declared = playhouse.cli('conversation', 'artifact', 'begin', task, '--title', title, '--format', 'html', ...(url ? ['--url', url] : []))
    writeFileSync(declared.stagingPath, `<h1>${heading}</h1>`)
    playhouse.cli('conversation', 'artifact', 'publish', task, declared.id)
    return declared.id
  }
  const artifacts = (task: string) => playhouse.cli<{ sourceURL?: string }[]>('conversation', 'artifact', 'list', task)
  const tasks = titles.map(title => playhouse.cli('task', 'create', '--title', title, '--prompt', 'Keep this report.').id as string)
  const legacyArtifact = begin(tasks[0], 'Report', 'Legacy report')
  begin(tasks[1], 'Report', 'Unrelated report')
  // Leave the store as version 12 wrote it before artifacts had URLs, with nothing holding it open.
  playhouse.cli('daemon', 'shutdown')
  const downgrade = spawnSync('python3', ['-c', `
import sqlite3, sys
with sqlite3.connect(sys.argv[1], timeout=30) as db:
    db.execute("ALTER TABLE conversation_artifacts DROP COLUMN sourceURL")
    db.execute("PRAGMA user_version = 12")
`, join(playhouse.dataDirectory, 'Playhouse-v3.sqlite')], { encoding: 'utf8' })
  expect(downgrade.status, `The isolated store should lose its artifact URL column: ${downgrade.stderr}`).toBe(0)

  const first = await launchOnBoard(playhouse)
  for (const title of titles) await expect(card(first.page, title), `The upgraded board keeps ${title}.`).toBeVisible({ timeout: 10_000 })
  const preview = (page: Page, heading: string) => page.frameLocator('[data-testid="artifact-preview-html"] iframe').getByText(heading, { exact: true })
  await openTask(first.page, titles[0], { promptCleared: false })
  await expect(first.page.getByTestId(`artifact-tab-${legacyArtifact.toUpperCase()}`)).toBeVisible({ timeout: 10_000 })
  await expect(preview(first.page, 'Legacy report')).toBeVisible({ timeout: 10_000 })
  await expect(first.page.getByTestId('copy-artifact'), 'A legacy artifact has no URL.').toHaveAttribute('aria-label', 'Copy path')
  await attachScreenshot(first.page, LEGACY_ARTIFACTS, 'legacy-artifact-after-the-store-upgrade')

  const url = 'https://example.org/report?version=2'
  const remoteTab = `artifact-tab-${begin(tasks[0], 'Remote', 'Remote report', url).toUpperCase()}`
  await expect(first.page.getByTestId(remoteTab)).toBeVisible({ timeout: 10_000 })
  await first.app.close()
  playhouse.cli('daemon', 'shutdown')
  const { app, page } = await launchOnBoard(playhouse)
  await openTask(page, titles[0], { promptCleared: false })
  await expect(page.getByTestId(remoteTab)).toBeVisible({ timeout: 10_000 })
  await page.getByTestId(remoteTab).click()
  await expect(preview(page, 'Remote report')).toBeVisible({ timeout: 10_000 })
  const copy = page.getByTestId('copy-artifact')
  await expect(copy).toHaveAttribute('aria-label', 'Copy URL')
  await copy.click()
  await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe(url)
  expect(artifacts(tasks[0]).map(artifact => artifact.sourceURL)).toEqual([undefined, url])
  await attachScreenshot(page, LEGACY_ARTIFACTS, 'saved-artifact-url-after-reopening-the-store')

  await returnToBoard(page)
  await card(page, titles[0]).click({ button: 'right' })
  await page.getByTestId('delete-task-menu-item').click()
  const confirm = page.getByTestId('confirm-delete-task-button')
  await expect(confirm).toBeVisible({ timeout: 5_000 })
  await confirm.click()
  await expect.poll(() => playhouse.tasks().map(task => task.id), { timeout: 10_000, message: 'The task with a legacy artifact is deleted.' }).toEqual([tasks[1]])
  await expect(alertNamed(page, "Couldn't delete task")).toHaveCount(0)
  await expect(card(page, titles[0])).toHaveCount(0)
  expect(artifacts(tasks[1])).toHaveLength(1)
  await attachScreenshot(page, LEGACY_ARTIFACTS, 'board-after-deleting-the-legacy-task')
  await openTask(page, titles[1], { promptCleared: false })
  await expect(preview(page, 'Unrelated report'), 'The other task keeps its preview.').toBeVisible({ timeout: 10_000 })
})
