import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { captureDirectory, expect, openProfile, test, type Playhouse } from './support/playhouse'

// The Electron part of the native case, migrated from smoke.mjs: two concurrent isolated
// profiles, each with two windows on its own real store. The native launcher's checkout rules
// (scripts/run.sh) stay in the CLI and macOS UI cases; see the parity matrix's outstanding note.
async function isolatedProfile(playhouse: Playhouse, name: string) {
  let app = await playhouse.launch()
  const first = await app.firstWindow()
  first.on('pageerror', error => console.error(name, error))
  await first.getByRole('status').filter({ hasText: /^$/ }).waitFor({ state: 'attached', timeout: 10_000 })
  expect(await first.evaluate(() => typeof (window as unknown as { require?: unknown }).require)).toBe('undefined')
  const prefs = await app.evaluate(({ BrowserWindow }) =>
    // getLastWebPreferences is public at runtime but missing from Electron's typings.
    (BrowserWindow.getAllWindows()[0].webContents as unknown as { getLastWebPreferences(): Electron.WebPreferences })
      .getLastWebPreferences())
  expect(prefs?.sandbox && prefs?.contextIsolation && !prefs?.nodeIntegration).toBe(true)
  expect(playhouse.tasks()).toEqual([])
  // The bridge belongs to this profile's own identity, and its log file and managed worktree
  // root sit inside its data directory.
  expect(playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME).toBe(playhouse.electronID + '.bridge')
  expect(playhouse.worktreeDirectory.startsWith(playhouse.dataDirectory + '/')).toBe(true)
  expect(playhouse.env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY).toBe(playhouse.worktreeDirectory)
  let pid = playhouse.cli<{ processID: number }>('status').processID
  expect(existsSync(playhouse.socket)).toBe(true)
  const next = app.waitForEvent('window')
  await app.evaluate(({ Menu }) => Menu.getApplicationMenu()!.getMenuItemById('new-window')!.click())
  const second = await next
  const create = (title: string) => playhouse.cli('task', 'create', '--title', title, '--prompt', title)
  const card = (page: typeof first) => page.getByRole('button', { name, exact: true })
  // New Task opens the new pending task; Back saves its composer draft as the task's unsent prompt.
  const title = 'Untitled task'
  const draft = 'Keep this draft after restart.'
  await first.getByRole('button', { name: /New Task/ }).click()
  await first.getByTestId('message-composer').fill(draft)
  await first.getByTestId('back-to-board-button').click()
  await second.getByText(title).waitFor({ timeout: 6000 })
  expect(playhouse.tasks().find(task => task.title === title)?.status).toBe('Backlog')
  create(name)
  await card(first).click({ timeout: 6000 })
  await card(second).waitFor({ timeout: 6000 })
  // Each window navigates on its own: the first shows the task, the second still shows the board.
  await expect(second.getByTestId('back-to-board-button')).toBeHidden()
  await expect(first.getByTestId('conversation-title')).toHaveText(name)
  expect(existsSync(join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'))).toBe(true)
  await first.getByTestId('back-to-board-button').click()
  process.kill(pid, 'SIGKILL')
  // No CLI call here: only Electron may have relaunched the daemon.
  await first.waitForFunction(async () => {
    try { return (await window.playhouse.tasks()).length === 2 }
    catch { return false }
  }, null, { timeout: 12_000, polling: 300 })
  const old = pid
  pid = playhouse.cli<{ processID: number }>('status').processID
  expect(pid).not.toBe(old)
  create('After restart')
  for (const page of [first, second]) await page.getByText('After restart').waitFor({ timeout: 6000 })
  await first.screenshot({ path: join(captureDirectory('test_worktree_app_profiles_isolate_identity_and_store'), `${name}.png`) })
  await app.close()
  app = await playhouse.launch()
  const reopened = await app.firstWindow()
  await card(reopened).waitFor({ timeout: 8000 })
  // The whole card is one button, as natively; its title passes the click to it.
  await reopened.getByRole('button', { name: title, exact: true }).click()
  // A saved conversation (the draft) remains visible after an app restart.
  expect(await reopened.getByTestId('message-composer').textContent()).toBe(draft)
  const paths = readFileSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'), 'utf8')
    .trim().split('\n').map(line => JSON.parse(line).storePath).filter(Boolean)
  expect(paths).toContain(join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'))
  expect(paths.every((path: string) => realpathSync(path).startsWith(playhouse.dataDirectory + '/'))).toBe(true)
  expect(existsSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'))).toBe(true)
  // The identity is stable: resolving the same profile again gives the same bridge and store.
  const { profile } = await import('../profile.mjs')
  const again = profile(playhouse.root, false, undefined, { PLAYHOUSE_ELECTRON_ID: playhouse.electronID })
  expect([again.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, again.socket, again.request.dataDirectory])
    .toEqual([playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, playhouse.socket, playhouse.dataDirectory])
  expect(playhouse.tasks().map(task => task.title).sort()).toEqual([name, title, 'After restart'].sort())
}

// case-contract: test_worktree_app_profiles_isolate_identity_and_store | The primary and linked source worktrees resolve to stable, distinct app and XPC identities, build paths, data stores, logs, and managed worktree roots, with each log file and worktree root inside its data directory. The run.sh launch resolver replaces a PLAYHOUSE_DATA_DIRECTORY inherited from another Playhouse app's profile directory with the launching worktree's own and rejects any other foreign data directory, and run.sh drops PLAYHOUSE_BRIDGE_SERVICE_NAME and PLAYHOUSE_BRIDGE_SOCKET_PATH inherited from another Playhouse app, saying so, while keeping the launching worktree's own bridge. run.sh keeps this worktree's running app open during its build and stops this worktree's app and bridge daemon only once, after the build and right before it opens the app, so a daemon started from the previous build during the build cannot serve the new app. A saved conversation remains visible after an app restart.
test('test_worktree_app_profiles_isolate_identity_and_store', async () => {
  const profiles = await Promise.all([openProfile(), openProfile()])
  try {
    // Two profiles run at once with distinct identities, sockets and stores.
    expect(new Set(profiles.map(profile => profile.env.PLAYHOUSE_BRIDGE_SERVICE_NAME)).size).toBe(2)
    expect(new Set(profiles.map(profile => profile.socket)).size).toBe(2)
    expect(new Set(profiles.map(profile => profile.dataDirectory)).size).toBe(2)
    await Promise.all(profiles.map((profile, index) => isolatedProfile(profile, ['Alpha', 'Beta'][index])))
  } finally {
    await Promise.all(profiles.map(profile => profile.close()))
  }
})
