import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { replaceText, repositoryFixture, searchInput } from './support/repositories'
import { setPlanMode } from './support/turns'

/**
 * Start Implementing without a repository (PlayhouseUITests+Cases19): a rootless task plans, then
 * the handoff stays disabled with its reason and a No repository warning that opens the header's
 * picker; adding a repository enables it in the still-open conversation, and the implementation
 * turn runs in the repository's new worktree. The handoff is composed by Playhouse before the send
 * both providers share, so the Codex fixture represents both, as natively.
 */

type Row = Record<string, any>

const fixtureTurns = (executable: string): Row[] => {
  const path = `${executable}.history`
  if (!existsSync(path)) return []
  let history: Row = {}
  try { history = JSON.parse(readFileSync(path, 'utf8')) } catch { return [] }
  return ((history.turns ?? []) as Row[]).filter(turn => !String(turn.userMessage ?? '').toLowerCase().includes('playhouse internal outcome nudge:'))
}
const messages = (playhouse: Playhouse, taskID: string): Row[] => playhouse.cli('conversation', 'history', taskID).messages ?? []
const resolved = (path: string) => { try { return realpathSync(path) } catch { return path } }

const CASE = 'test_start_implementing_explains_missing_repository'
// case-contract: test_start_implementing_explains_missing_repository | A task with neither a repository nor a working folder can still plan, but once the plan exists its Start Implementing button is disabled and explains why: its tooltip and accessibility value read "Add a repository to this task to start implementing.", and a visible No repository warning beside it carries the same reason and opens the repository picker. Bridge state for the planned task has no workspace roots and no repository worktrees. Adding a repository gives the task a workspace root; in the still-open conversation the warning disappears and Start Implementing enables without reopening the task, then switches to Code mode and starts an implementation turn recorded after the plan turn, which runs in the task's created repository worktree as its only workspace root.
test('test_start_implementing_explains_missing_repository', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.codexFixture('plan-handoff-markdown')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const taskID = playhouse.cli('task', 'create', '--title', 'Plan without repository', '--prompt', fixtureTaskPrompt).id as string
  const turnModes = () => fixtureTurns(executable).map(turn => turn.conversationMode).filter(Boolean)
  playhouse.cli('settings', 'set-parent', fixture.parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  await card(page, 'Plan without repository').click({ position: { x: 16, y: 12 } })
  await expect(el('task-view-title')).toHaveText('Plan without repository', { timeout: 10_000 })

  await setPlanMode(page, true)
  const composer = el('message-composer')
  await composer.click()
  await page.keyboard.type('Plan the task.')
  await el('send-message-button').click()

  const reason = 'Add a repository to this task to start implementing.'
  const startImplementing = el('start-implementing-button')
  const warning = el('start-implementing-unavailable-reason')
  await expect(startImplementing, 'Planning works without a repository, so the handoff appears once the plan turn ends.').toBeVisible({ timeout: 30_000 })
  await expect.poll(() => messages(playhouse, taskID).some(message => message.role === 'assistant' && message.phase === 'final_answer'), {
    timeout: 30_000, message: 'The plan turn completes without a repository or folder.'
  }).toBe(true)
  expect(turnModes(), 'The plan turn ran in Plan mode.').toEqual(['plan'])
  await expect(startImplementing, 'Implementing needs somewhere to change, so the handoff stays disabled.').toBeDisabled()
  await expect(startImplementing, 'The button\'s accessibility explains why it is unavailable.').toHaveAttribute('data-accessibility-value', reason)
  await expect(warning, 'The reason is visible without hovering.').toBeVisible({ timeout: 5_000 })
  await expect(warning).toHaveAccessibleName('No repository')
  await expect(warning, 'The warning carries the same reason as the button.').toHaveAttribute('data-accessibility-value', reason)
  const [buttonBox, warningBox] = [(await startImplementing.boundingBox())!, (await warning.boundingBox())!]
  expect(Math.abs((warningBox.y + warningBox.height / 2) - (buttonBox.y + buttonBox.height / 2)), 'The warning sits beside the button in the composer toolbar.').toBeLessThan(4)
  // assertNativeHelpText: the button's hover help is its reason.
  await expect(startImplementing).toHaveAttribute('title', reason)
  const task = playhouse.cli('task', 'get', taskID)
  expect(task.workspaceRoots ?? [], 'The task has no workspace root to implement in.').toEqual([])
  expect(task.repositoryWorktrees ?? []).toHaveLength(0)
  await attachScreenshot(page, CASE, 'start-implementing-explains-the-missing-repository')
  await attachElementScreenshot(el('chat-composer'), CASE, 'the-no-repository-warning-beside-start-implementing')

  // The warning is the way to fix it: it opens the header's repository picker.
  await warning.click()
  await expect(el('conversation-repository-search'), 'The warning opens the repository picker.').toBeVisible({ timeout: 5_000 })
  await replaceText(page, searchInput(page), 'primary')
  await expect(el('conversation-repository-suggestion-primary')).toBeVisible({ timeout: 10_000 })
  await el('conversation-repository-suggestion-primary').click()
  await expect(el('conversation-repository-badge-primary'), 'The selected repository should appear in the conversation header.').toBeVisible({ timeout: 10_000 })
  // The header picker adds the repository as the task's root; its worktree is named and created
  // by the next send, so the handoff below is what creates it.
  await expect.poll(() => {
    const record = playhouse.cli('task', 'get', taskID)
    const repositories = ((record.repositoryWorktrees ?? []) as Row[]).map(worktree => worktree.repositoryPath)
    return JSON.stringify(repositories) === JSON.stringify([fixture.primary]) && (record.workspaceRoots ?? []).length > 0
  }, { timeout: 20_000, message: 'Adding the repository gives the task a workspace root.' }).toBe(true)
  await expect(warning, 'The open conversation drops the warning without reopening.').toHaveCount(0, { timeout: 10_000 })
  await expect(startImplementing, 'The open conversation enables the handoff without reopening.').toBeEnabled({ timeout: 10_000 })
  await expect(startImplementing).toHaveAttribute('data-accessibility-value', 'Available')
  await attachScreenshot(page, CASE, 'start-implementing-enabled-once-a-repository-is-added')

  await startImplementing.click()
  await expect(el('conversation-plan-button'), 'Starting implementation switches the composer to Code mode (Plan off).')
    .toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
  await expect.poll(() => {
    // The fixture reuses one user item ID per thread, so the handoff's user item replaces the
    // plan's in history; the fixture's own turn log below records their order.
    const history = messages(playhouse, taskID)
    const handoffIndex = history.findIndex(message => message.role === 'user' && message.text === 'Start implementing the plan.')
    const finalIndex = history.map(message => message.role === 'assistant' && message.phase === 'final_answer').lastIndexOf(true)
    return handoffIndex >= 0 && finalIndex > handoffIndex
  }, { timeout: 30_000, message: 'The handoff starts an implementation turn that answers.' }).toBe(true)
  await expect.poll(turnModes, { timeout: 30_000, message: 'The handoff turn runs in Code mode after the plan turn.' }).toEqual(['plan', 'default'])
  let last: Row = {}
  await expect.poll(() => {
    last = playhouse.cli('task', 'get', taskID)
    const worktree = (last.repositoryWorktrees ?? [])[0]
    if (!worktree || worktree.isPending !== false || resolved(worktree.worktreePath) === resolved(fixture.primary)) return false
    return JSON.stringify(((last.workspaceRoots ?? []) as string[]).map(resolved)) === JSON.stringify([resolved(worktree.worktreePath)])
  }, { timeout: 20_000, message: `The implementation turn runs in the task's created worktree: ${JSON.stringify(last.repositoryWorktrees)} roots ${JSON.stringify(last.workspaceRoots)}` }).toBe(true)
  await attachScreenshot(page, CASE, 'the-implementation-turn-ran-in-the-new-worktree')
})
