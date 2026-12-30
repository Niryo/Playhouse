import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card, dragToDone } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'

/**
 * Task dependencies (PlayhouseUITests+Cases37: dependencies): the task header's Dependencies
 * popover and Add dependencies dialog, automatic starts once every dependency is Done, cycles and
 * removal. Auto-start sends through the shared ConversationManager.send, so one representative
 * provider (Claude, through its protocol fixture) covers it, as the native cases do.
 */

/** The saved description a dependent task starts with (PlayhouseUITests.dependentTaskPrompt). */
const dependentTaskPrompt = 'Start the next step.'
/** The statuses a started task settles in once its fixture turn ends. */
const settledAfterTurn = ['Review', 'Waiting Response']

const createClaudeTask = (playhouse: Playhouse, title: string) => playhouse.cli<{ id: string }>(
  'task', 'create', '--title', title, '--prompt', dependentTaskPrompt, '--root', playhouse.repository('primary'), '--provider', 'claude').id
const record = (playhouse: Playhouse, id: string) => playhouse.cli<Record<string, any>>('task', 'get', id)
const dependencyIDs = (playhouse: Playhouse, id: string) => record(playhouse, id).dependencyIDs as string[]
const settled = (playhouse: Playhouse, id: string) => settledAfterTurn.includes(record(playhouse, id).status)

/** openTask(named:): the board card opens its conversation. */
async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
  await card(page, title).click()
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
}

const STARTS = 'test_task_dependencies_start_the_task_once_all_are_done'
// case-contract: test_task_dependencies_start_the_task_once_all_are_done | task dependency add makes a task wait for other tasks, in the order they were added, skipping one it already waits for; task get lists its dependencyIDs across fresh CLI reads (an empty list for a task with none), and task dependency list names each dependency with its status, the tasks that depend on a task, and whether the task is still waiting. In the window, the Dependencies button beside the task status opens a popover with an empty state or a vertical list of status-colored task links. A link opens its task. Add dependencies opens a dialog that saves multiple selected tasks in selection order, confirmed by fresh CLI reads. While any dependency isn't Done the task stays in Backlog and no turn starts; once the last one moves to Done (by task move, or by dragging its card to Done in the window) the task starts by itself with its saved description, records when its dependencies were met, keeps its dependencies listed and follows the ordinary lifecycle, and the header shows each link as Done. It starts once: a later start-ready starts nothing. A Backlog task given dependencies that are all Done already starts at once. Agents can reach the API: task dependency add, remove and list are in the task and chat agents' help (start-ready is internal and isn't), and the auto-started turn's injected instructions tell its agent that tasks can be sequenced with task dependency. Done tasks disappear from choices while existing links remain. Each Done transition emits task.done once, including after reopening.
test('test_task_dependencies_start_the_task_once_all_are_done', async ({ playhouse }) => {
  const claude = playhouse.claudeFixture('claude-fixture-ui-dependencies')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const link = (id: string) => el(`task-header-dependency-${id}`)
  const first = createClaudeTask(playhouse, 'First step')
  const second = createClaudeTask(playhouse, 'Second step')
  const waiting = createClaudeTask(playhouse, 'Waiting step')
  const finishedCandidate = createClaudeTask(playhouse, 'Finished step')
  playhouse.seedTaskStatus('Done', [finishedCandidate])
  expect(dependencyIDs(playhouse, waiting), 'A task starts with no dependencies.').toEqual([])

  await openTask(page, 'Waiting step')
  const dependencies = el('task-header-dependencies')
  await expect(dependencies).toBeVisible({ timeout: 10_000 })
  await expect(link(first)).toHaveCount(0)
  await expect(dependencies).toHaveText('Dependencies (0)')
  await dependencies.click()
  await expect(el('task-dependencies-empty')).toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, STARTS, 'empty-dependencies-popover')
  await attachElementScreenshot(el('task-dependencies-popover'), STARTS, 'empty-dependencies')
  await el('task-dependencies-add').click()
  const picker = el('task-dependencies-picker')
  await expect(picker).toBeVisible({ timeout: 5_000 })
  const save = el('task-dependencies-save')
  await expect(save).toBeDisabled()
  const firstChoice = el(`task-dependencies-choice-${first}`)
  const secondChoice = el(`task-dependencies-choice-${second}`)
  await expect(firstChoice).toBeVisible({ timeout: 5_000 })
  await expect(el(`task-dependencies-choice-${finishedCandidate}`)).toHaveCount(0)
  await expect(el(`task-dependencies-choice-${waiting}`)).toHaveCount(0)
  await firstChoice.click()
  await secondChoice.click()
  await expect(firstChoice).toHaveAttribute('data-accessibility-value', 'Selected')
  await expect(save).toHaveText('Add dependencies (2)')
  await attachScreenshot(page, STARTS, 'add-dependencies-dialog-with-two-tasks-selected')
  await attachElementScreenshot(picker, STARTS, 'two-tasks-selected')
  await save.click()
  await expect(picker).toHaveCount(0, { timeout: 10_000 })
  expect(dependencyIDs(playhouse, waiting)).toEqual([first, second])

  playhouse.cli('task', 'dependency', 'add', waiting, '--on', first)
  expect(dependencyIDs(playhouse, waiting), 'Adding a dependency the task has is skipped; the order stays.').toEqual([first, second])
  const listed = playhouse.cli<{ tasks: Record<string, any>[] }>('task', 'list').tasks
  expect(listed.find(task => task.id === waiting)?.dependencyIDs, 'task list carries the dependencies too.').toEqual([first, second])
  expect(listed.find(task => task.id === first)?.dependencyIDs).toEqual([])
  expect(playhouse.cli<{ dependents: { id: string }[] }>('task', 'dependency', 'list', first).dependents.map(task => task.id), 'A task lists the tasks that wait for it.').toEqual([waiting])
  expect(record(playhouse, waiting).dependenciesMetAt ?? null).toBeNull()

  // The popover lists the dependencies in order, with their current status.
  await expect(dependencies, "The header shows the task's dependencies.").toBeVisible({ timeout: 10_000 })
  const status = el('task-header-status')
  await expect(status).toBeVisible()
  const statusBox = (await status.boundingBox())!, dependenciesBox = (await dependencies.boundingBox())!
  expect(Math.abs((dependenciesBox.y + dependenciesBox.height / 2) - (statusBox.y + statusBox.height / 2)), "The dependencies sit on the status's row.").toBeLessThan(10)
  expect(dependenciesBox.x, 'The dependencies follow the status.').toBeGreaterThan(statusBox.x + statusBox.width)
  await expect(dependencies).toHaveText('Dependencies (2)')
  await dependencies.click()
  const firstLink = link(first), secondLink = link(second)
  await expect(firstLink, 'Each dependency has its link.').toBeVisible({ timeout: 5_000 })
  await expect(secondLink).toBeVisible()
  await expect(firstLink).toHaveAttribute('aria-label', 'First step')
  await expect(firstLink, "A link carries its task's status.").toHaveAttribute('data-accessibility-value', 'Backlog')
  expect((await firstLink.boundingBox())!.y, 'Links follow the order the dependencies were added.').toBeLessThan((await secondLink.boundingBox())!.y)
  await attachElementScreenshot(el('task-dependencies-popover'), STARTS, 'dependency-links-in-backlog')
  await attachScreenshot(page, STARTS, 'dependencies-popover-with-two-tasks')
  const populatedAdd = el('task-dependencies-add')
  expect((await populatedAdd.boundingBox())!.y).toBeGreaterThan((await secondLink.boundingBox())!.y)
  await populatedAdd.click()
  await expect(el('task-dependencies-no-choices')).toBeVisible({ timeout: 5_000 })
  await expect(el('task-dependencies-no-choices')).toHaveText('No tasks available')
  await el('task-dependencies-picker-close').click()
  await expect(picker).toHaveCount(0, { timeout: 5_000 })
  expect(dependencyIDs(playhouse, waiting)).toEqual([first, second])
  await dependencies.click()
  await expect(firstLink).toBeVisible({ timeout: 5_000 })

  playhouse.seedTaskStatus('Review', [first, second])
  expect(playhouse.cli<{ status: string }>('task', 'move', first, 'Done').status).toBe('Done')
  await expect(firstLink, 'A link follows its task to Done.').toHaveAttribute('data-accessibility-value', 'Done', { timeout: 10_000 })
  await expect(secondLink).toHaveAttribute('data-accessibility-value', 'Review', { timeout: 10_000 })
  const state = playhouse.cli<{ dependencies: { status: string }[]; waiting: boolean }>('task', 'dependency', 'list', waiting)
  expect(state.dependencies.map(dependency => dependency.status)).toEqual(['Done', 'Review'])
  expect(state.waiting, 'One unfinished dependency keeps the task waiting.').toBe(true)
  expect(record(playhouse, waiting).status).toBe('Backlog')
  expect(playhouse.claudePrompts(claude), 'No turn starts while a dependency is unfinished.').toEqual([])
  await attachElementScreenshot(el('task-dependencies-popover'), STARTS, 'dependency-links-colored-done-and-review')

  // Dragging the last dependency to Done in the window starts the waiting task.
  await page.keyboard.press('Escape')
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible()
  await dragToDone(page, el(`task-card-${second}`))
  await expect.poll(() => settled(playhouse, waiting), { timeout: 60_000, message: 'The waiting task starts and follows the ordinary lifecycle.' }).toBe(true)
  expect(playhouse.claudePrompts(claude), 'The task starts with its saved description.').toContain(dependentTaskPrompt)
  const finished = record(playhouse, waiting)
  expect(finished.dependenciesMetAt, 'The task records when its dependencies were met.').toBeTruthy()
  expect(finished.dependencyIDs, 'A started task keeps its dependencies listed.').toEqual([first, second])
  expect(playhouse.cli<{ startedTaskIDs: string[] }>('task', 'dependency', 'start-ready').startedTaskIDs, 'A task starts after its dependencies once.').toEqual([])
  expect(playhouse.claudePrompts(claude).filter(prompt => prompt === dependentTaskPrompt).length).toBe(1)

  await openTask(page, 'Waiting step')
  await expect(dependencies).toBeVisible({ timeout: 10_000 })
  await expect(dependencies).toHaveText('Dependencies (2)')
  await dependencies.click()
  await expect(firstLink, 'Both links show Done.').toHaveAttribute('data-accessibility-value', 'Done', { timeout: 10_000 })
  await expect(secondLink).toHaveAttribute('data-accessibility-value', 'Done', { timeout: 10_000 })
  await attachElementScreenshot(el('task-dependencies-popover'), STARTS, 'dependency-links-after-both-tasks-are-done')
  await attachScreenshot(page, STARTS, 'started-task-header-with-its-done-dependencies')
  await firstLink.click()
  await expect(el('task-view-title'), 'A link opens its task.').toHaveText('First step', { timeout: 10_000 })
  await expect(el('task-dependencies-popover')).toHaveCount(0, { timeout: 5_000 })
  await attachScreenshot(page, STARTS, 'dependency-link-opened-its-task')

  // The agents can reach the API: their help lists it and the started turn's instructions name it.
  for (const audience of ['task', 'chat']) {
    const help = playhouse.cliText('help', '--for', audience)
    for (const line of ['playhouse task dependency add <task-id> --on <task-id> [--on <task-id>...]',
      'playhouse task dependency remove <task-id> --on <task-id> [--on <task-id>...]',
      'playhouse task dependency list <task-id>'])
      expect(help, `The ${audience} agent's help lists ${line}.`).toContain(line)
    expect(help, 'start-ready is internal.').not.toContain('dependency start-ready')
  }
  const startedTurn = playhouse.claudeTurns(claude).find(turn => turn.userText === dependentTaskPrompt)!
  const instructions = startedTurn.arguments[startedTurn.arguments.indexOf('--append-system-prompt') + 1]
  expect(instructions, "The task agent's instructions tell it tasks can be sequenced.").toContain('task dependency')

  const late = createClaudeTask(playhouse, 'Late step')
  await openTask(page, 'Late step')
  await dependencies.click()
  await el('task-dependencies-add').click()
  const activeChoice = el(`task-dependencies-choice-${waiting}`)
  await expect(activeChoice).toBeVisible()
  await expect(firstChoice).toHaveCount(0)
  await expect(secondChoice).toHaveCount(0)
  await el('task-dependencies-search').click()
  await page.keyboard.type('First')
  await expect(el('task-dependencies-search').locator('input')).toHaveValue('First')
  await expect(activeChoice).toHaveCount(0)
  await expect(firstChoice).toHaveCount(0)
  await el('task-dependencies-picker-close').click()
  // Agents can still name a completed prerequisite explicitly and start immediately.
  playhouse.cli('task', 'dependency', 'add', late, '--on', first)
  expect(dependencyIDs(playhouse, late)).toEqual([first])
  await expect.poll(() => settled(playhouse, late), { timeout: 60_000 }).toBe(true)
})

const CYCLES = 'test_task_dependencies_reject_cycles_and_can_be_removed'
// case-contract: test_task_dependencies_reject_cycles_and_can_be_removed | A task can't depend on itself or on a task that depends on it, directly or only through other tasks (a chain C→B→A rejects A depending on C); an unknown task is not_found, and dependency add or remove without --on is rejected; each leaves the dependencies as they were. task dependency remove stops a task waiting for the named tasks, keeping the rest in order, and rejects a task it doesn't wait for; the Dependencies popover drops the removed link and shows an empty state when there are no dependencies. The add dialog reports a cycle and leaves the saved list empty. Removing the last unfinished dependency starts the task when the rest are Done. Deleting a task's last unfinished dependency starts it when the rest are Done. Deleting a task takes it off every task that depended on it. A task whose dependencies are all Done but that has no description is left Blocked saying so, and no turn starts.
test('test_task_dependencies_reject_cycles_and_can_be_removed', async ({ playhouse }) => {
  const claude = playhouse.claudeFixture('claude-fixture-ui-dependency-removal')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const link = (id: string) => el(`task-header-dependency-${id}`)
  const base = createClaudeTask(playhouse, 'Base step')
  const middle = createClaudeTask(playhouse, 'Middle step')
  const top = createClaudeTask(playhouse, 'Top step')
  playhouse.cli('task', 'dependency', 'add', middle, '--on', base)
  playhouse.cli('task', 'dependency', 'add', top, '--on', middle, '--on', base)

  expect(playhouse.cliFailure('task', 'dependency', 'add', base, '--on', base).code).toBe('invalid_argument')
  const cycle = playhouse.cliFailure('task', 'dependency', 'add', base, '--on', top)
  expect(cycle.code).toBe('invalid_argument')
  expect(cycle.message, 'A cycle names the task that already depends on it.').toContain(top)
  // A cycle only a path through other tasks reveals: C waits for B, B for A.
  const chainA = createClaudeTask(playhouse, 'Chain A')
  const chainB = createClaudeTask(playhouse, 'Chain B')
  const chainC = createClaudeTask(playhouse, 'Chain C')
  playhouse.cli('task', 'dependency', 'add', chainB, '--on', chainA)
  playhouse.cli('task', 'dependency', 'add', chainC, '--on', chainB)
  expect(playhouse.cliFailure('task', 'dependency', 'add', chainA, '--on', chainC).code).toBe('invalid_argument')
  expect(dependencyIDs(playhouse, chainA), 'An indirect cycle is rejected without changing anything.').toEqual([])
  expect(playhouse.cliFailure('task', 'dependency', 'add', base, '--on', crypto.randomUUID().toUpperCase()).code).toBe('not_found')
  expect(playhouse.cliFailure('task', 'dependency', 'add', crypto.randomUUID().toUpperCase(), '--on', base).code).toBe('not_found')
  expect(playhouse.cliFailure('task', 'dependency', 'add', base).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('task', 'dependency', 'remove', top).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('task', 'dependency', 'remove', middle, '--on', top).code).toBe('invalid_argument')
  expect(dependencyIDs(playhouse, base), 'Rejected changes add nothing.').toEqual([])
  expect(dependencyIDs(playhouse, middle)).toEqual([base])
  expect(dependencyIDs(playhouse, top)).toEqual([middle, base])

  await openTask(page, 'Base step')
  await expect(el('task-header-status')).toBeVisible({ timeout: 10_000 })
  await el('task-header-dependencies').click()
  await expect(el('task-dependencies-empty')).toBeVisible({ timeout: 5_000 })
  await el('task-dependencies-add').click()
  const topChoice = el(`task-dependencies-choice-${top}`)
  await expect(topChoice).toBeVisible({ timeout: 5_000 })
  await topChoice.click()
  await el('task-dependencies-save').click()
  const error = el('task-dependencies-error')
  await expect(error).toBeVisible({ timeout: 10_000 })
  await expect(error).toContainText('already depends on')
  expect(dependencyIDs(playhouse, base)).toEqual([])
  await attachScreenshot(page, CYCLES, 'add-dependencies-dialog-after-rejecting-a-cycle')
  await attachElementScreenshot(el('task-dependencies-picker'), CYCLES, 'dependency-cycle-error')
  await el('task-dependencies-picker-close').click()
  await expect(el('task-dependencies-picker')).toHaveCount(0, { timeout: 5_000 })
  await openTask(page, 'Top step')
  const dependencies = el('task-header-dependencies')
  await expect(dependencies).toBeVisible({ timeout: 10_000 })
  await dependencies.click()
  await expect(link(middle)).toBeVisible({ timeout: 5_000 })
  await expect(link(base)).toBeVisible()
  await attachElementScreenshot(el('task-dependencies-popover'), CYCLES, 'top-step-depends-on-middle-and-base')

  const removed = playhouse.cli<{ dependencies: { id: string }[] }>('task', 'dependency', 'remove', top, '--on', middle)
  expect(removed.dependencies.map(task => task.id), 'Removing one dependency keeps the rest.').toEqual([base])
  await expect(link(middle), "The header drops the removed dependency's link.").toHaveCount(0, { timeout: 10_000 })
  await expect(link(base)).toBeVisible()
  expect(playhouse.cli<{ dependents: unknown[] }>('task', 'dependency', 'list', middle).dependents.length, 'The removed dependency no longer lists the task.').toBe(0)
  await attachElementScreenshot(el('task-dependencies-popover'), CYCLES, 'header-after-removing-the-middle-dependency')

  // Deleting a dependency takes it off its dependents.
  playhouse.cli('task', 'dependency', 'add', top, '--on', middle)
  const doomed = createClaudeTask(playhouse, 'Doomed step')
  playhouse.cli('task', 'dependency', 'add', top, '--on', doomed)
  await expect(link(doomed)).toBeVisible({ timeout: 10_000 })
  playhouse.cli('task', 'delete', doomed)
  expect(dependencyIDs(playhouse, top), 'A deleted task leaves the tasks that depended on it.').toEqual([base, middle])
  await expect(link(doomed), "The deleted task's link leaves the header.").toHaveCount(0, { timeout: 10_000 })

  // Removing the last unfinished dependency starts the task once the rest are Done.
  playhouse.seedTaskStatus('Review', [base])
  playhouse.cli('task', 'move', base, 'Done')
  await expect.poll(() => settled(playhouse, middle), { timeout: 60_000, message: "Middle waited only for Base, so Base's Done started it." }).toBe(true)
  expect(record(playhouse, middle).dependenciesMetAt).toBeTruthy()
  expect(record(playhouse, top).status, "Top still waits for Middle, which isn't Done.").toBe('Backlog')
  expect(record(playhouse, top).dependenciesMetAt ?? null).toBeNull()
  expect(playhouse.cli<{ startedTaskIDs: string[] }>('task', 'dependency', 'remove', top, '--on', middle).startedTaskIDs, 'Removing the last unfinished dependency starts the task.').toEqual([top])
  await expect.poll(() => settled(playhouse, top), { timeout: 60_000 }).toBe(true)
  await expect(link(middle)).toHaveCount(0, { timeout: 10_000 })
  await expect(link(base)).toHaveAttribute('data-accessibility-value', 'Done', { timeout: 10_000 })
  await attachElementScreenshot(el('task-dependencies-popover'), CYCLES, 'top-step-started-once-its-remaining-dependency-was-done')

  // Deleting a task's last unfinished dependency starts it once the rest are Done.
  const released = createClaudeTask(playhouse, 'Released step')
  const dropped = createClaudeTask(playhouse, 'Dropped step')
  playhouse.cli('task', 'dependency', 'add', released, '--on', base, '--on', dropped)
  expect(record(playhouse, released).status, "Dropped step isn't Done yet.").toBe('Backlog')
  const promptsBeforeDelete = playhouse.claudePrompts(claude).filter(prompt => prompt === dependentTaskPrompt).length
  playhouse.cli('task', 'delete', dropped)
  await expect.poll(() => settled(playhouse, released), { timeout: 60_000, message: 'Deleting the last unfinished dependency starts the task.' }).toBe(true)
  expect(dependencyIDs(playhouse, released), "The deleted task leaves the dependent's list.").toEqual([base])
  expect(playhouse.claudePrompts(claude).filter(prompt => prompt === dependentTaskPrompt).length).toBe(promptsBeforeDelete + 1)

  // A task with no description has nothing to start with.
  const blank = createClaudeTask(playhouse, 'Blank step')
  playhouse.cli('task', 'prompt', blank, '--text', '')
  const promptsBefore = playhouse.claudePrompts(claude).filter(prompt => prompt === dependentTaskPrompt).length
  playhouse.cli('task', 'dependency', 'add', blank, '--on', base)
  const blocked = record(playhouse, blank)
  expect(blocked.status, "A task with no description can't start by itself.").toBe('Blocked')
  expect(blocked.statusMessage).toContain('no description')
  expect(playhouse.claudePrompts(claude).filter(prompt => prompt === dependentTaskPrompt).length, 'No turn starts for it.').toBe(promptsBefore)
  await page.keyboard.press('Escape')
  await openTask(page, 'Blank step')
  const message = el('task-status-message')
  await expect(message, 'The header says why the task is Blocked.').toContainText('no description', { timeout: 15_000 })
  await attachElementScreenshot(message, CYCLES, 'blocked-status-message-naming-the-missing-description')
  await attachScreenshot(page, CYCLES, 'task-with-no-description-left-blocked-after-its-dependencies')
})
