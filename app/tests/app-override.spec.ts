import { spawnSync } from 'node:child_process'
import { existsSync, statSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { expect, repositoryRoot, test } from './support/playhouse'
import { openTask } from './support/transcript'
import { openNewTaskConversation, repositoryFixture, searchInput } from './support/repositories'

/**
 * The launcher's app override (PlayhouseUITests+Cases01): scripts/check-app-launch-contract.py
 * runs the launch validator against a copy of the real built app (PLAYHOUSE_BIN's bundle) with
 * this profile's data folder and every incompatible variant it must refuse, after the window
 * saved a draft; the window opened again on the same profile still has the draft.
 */

// case-contract: test_app_override_rejects_incompatible_bundles | Explicit app overrides reject obsolete compatibility metadata, foreign worktree or bridge identities, test IDs that do not match the current worktree, and nonisolated test data before launching; the current app preserves a saved draft across restart.
test('test_app_override_rejects_incompatible_bundles', async ({ playhouse }) => {
  test.setTimeout(300_000)
  // Saving the untitled draft would start a title-generation turn; a fixture answers it, so the
  // machine's Codex never writes diagnostics while the check compares them.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const fixture = repositoryFixture(playhouse)
  playhouse.cli('settings', 'set-parent', fixture.parent)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await openNewTaskConversation(page)
  if (!(await page.getByTestId('conversation-repository-search').count())) await page.getByTestId('add-conversation-repository-button').click()
  await searchInput(page).click()
  await page.keyboard.type('primary')
  await page.getByTestId('conversation-repository-suggestion-primary').click()
  await expect(page.getByTestId('conversation-repository-badge-primary')).toBeVisible({ timeout: 10_000 })
  const taskID = (playhouse.tasks().find(task => task.title === 'Untitled task') ?? playhouse.tasks()[0]).id
  // saveNewTaskPromptAndReturnToBoard: named first, so Back doesn't name it from the draft.
  playhouse.cli('task', 'rename', taskID, '--title', 'Protected store')
  await page.getByTestId('message-composer').click()
  await page.keyboard.type('Protected draft')
  await expect.poll(() => playhouse.cli('task', 'get', taskID).savedPrompt, { timeout: 10_000 }).toBe('Protected draft')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await app.close()
  playhouse.apps.splice(playhouse.apps.indexOf(app), 1)

  // The bridge daemon outlives the window; let work it already accepted finish logging before
  // the check snapshots diagnostics.
  const diagnostics = join(playhouse.dataDirectory, 'Diagnostics.jsonl')
  const size = () => existsSync(diagnostics) ? statSync(diagnostics).size : -1
  let settled = size(), since = Date.now()
  await expect.poll(() => {
    const now = size()
    if (now !== settled) { settled = now; since = Date.now() }
    return Date.now() - since >= 3_000
  }, { timeout: 20_000, message: 'Bridge diagnostics should settle after the window quits.' }).toBe(true)
  // A macOS build is its app bundle; a Linux build is the folder holding the CLI and daemon.
  const bundle = process.platform === 'darwin' ? dirname(dirname(process.env.PLAYHOUSE_BIN!)) : process.env.PLAYHOUSE_BIN!
  const check = spawnSync('python3', [join(repositoryRoot, 'scripts/check-app-launch-contract.py'), bundle, repositoryRoot, playhouse.dataDirectory], {
    encoding: 'utf8', timeout: 240_000
  })
  expect(check.status, check.stdout + check.stderr).toBe(0)

  app = await playhouse.launch()
  page = await app.firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await openTask(page, 'Protected store')
  await expect(page.getByTestId('message-composer')).toHaveAttribute('data-accessibility-value', 'Protected draft', { timeout: 10_000 })
})
