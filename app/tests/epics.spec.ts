import type { Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot, card, dragToDone, expectTaskIn } from './support/board'
import { completeTaskWithFixtureAnswers } from './support/turns'
import { clickPointer, onScreenWindowCount } from './support/d-native-steps'
import { expect, test, type Playhouse } from './support/playhouse'
import { appPID, bringToFront, movePointer, screenFrame } from './support/screen'

/**
 * The Backlog's epics (PlayhouseUITests+Cases37: epics): grouping, progress, the epic lists,
 * Add to Epic, done and reopened epics, their colors, and deleting one with or without its tasks.
 */

const cmd = process.platform === 'linux' ? 'Control' : 'Meta'
type Epic = { id: string; title: string; colorIndex: number; color: string; isExpanded: boolean; completedAt?: string; tasks: { id: string }[] }

const epic = (playhouse: Playhouse, id: string) => playhouse.cli<Epic>('epic', 'get', id)
const taskRecord = (playhouse: Playhouse, id: string) => playhouse.cli<Record<string, any>>('task', 'get', id)

/** A right-click on a card; an epic's content covers its card's chrome, inside the same menu trigger. */
async function openCardMenu(page: Page, testID: string) {
  await page.getByTestId(testID).click({ button: 'right', force: true })
}

const GROUPS = 'test_epic_groups_backlog_tasks_and_reports_progress'
// case-contract: test_epic_groups_backlog_tasks_and_reports_progress | An epic groups board tasks under a title and can be renamed (in the window from its right-click menu): tasks join it at creation or later, a task added to another epic leaves its first one, and removed tasks stay on the board as ordinary tasks; every task record names its epic. The epic counts its tasks as waiting (Backlog), in progress (In Progress, Waiting Response, Review or Blocked) and done, keeps started and done tasks as members with their statuses (in the window its in progress and done counts list those titles, and a title opens its task), and saves whether it is open across fresh CLI reads (in the window, opening it from its header leaves the Backlog column where it was, and the header's help tag doesn't come back over the counts the click uncovered while the pointer stays on the header). It can be marked done only once every task is done, which takes it off the epic list (epic list --all still shows it); a task of it leaving Done, a task added to it, or reopening it returns it to the list. Blank titles, unknown epics, removing a task that isn't a member, and marking an unfinished or empty epic done are rejected without changing anything.
test('test_epic_groups_backlog_tasks_and_reports_progress', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('status-transition-ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const titles = ['Design welcome screen', 'Add sample repository picker', 'Write first-run tips', 'Audit onboarding flow']
  const ids = titles.map(title => playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] }))
  const cards = ids.map(id => el(`task-card-${id}`))
  expect(playhouse.cliFailure('epic', 'create', '--title', ' ').code).toBe('invalid_argument')
  const epicID = playhouse.cli<Epic>('epic', 'create', '--title', 'Onboarding', '--task', ids[0], '--task', ids[1], '--task', ids[2]).id
  const epicTasks = el(`epic-tasks-${epicID}`)
  const insideEpic = (index: number) => epicTasks.getByTestId(`task-card-${ids[index]}`)

  // Closed, the epic is just its title: its tasks' cards and its progress header stay inside it.
  const backlog = el('column-backlog')
  const toggle = el(`epic-toggle-${epicID}`)
  await expect(el(`epic-${epicID}`), 'The epic should appear in the Backlog.').toBeVisible({ timeout: 10_000 })
  await expect(toggle, 'The header names the epic and counts its tasks.').toHaveAttribute('aria-label', 'Onboarding, 3 tasks')
  await expect(el(`epic-card-${epicID}`), "The closed epic's card is named by its title.").toHaveAttribute('aria-label', 'Onboarding')
  const waiting = el(`epic-waiting-${epicID}`), started = el(`epic-started-${epicID}`), done = el(`epic-done-${epicID}`)
  await expect(el(`epic-progress-${epicID}`), 'A closed epic shows no progress header.').toHaveCount(0)
  await expect(waiting, 'The counts are inside the open epic only.').toHaveCount(0)
  await expect(el(`epic-actions-${epicID}`), 'The epic has no actions button; its menu is the right-click menu.').toHaveCount(0)
  const tileText = await el(`epic-${epicID}`).innerText()
  expect(tileText.split('\n').some(line => line.trim() === 'EPIC' || line.trim().endsWith('tasks')), `The closed tile shows no EPIC label and no task counter: ${tileText}`).toBe(false)
  for (const hidden of cards.slice(0, 3)) await expect(hidden, 'A closed epic hides its waiting tasks.').toHaveCount(0)
  await expect(card(backlog, titles[3]), 'A task outside the epic stays a Backlog card.').toBeVisible({ timeout: 5_000 })

  // Renamed from its right-click menu, like any card.
  await openCardMenu(page, `epic-card-${epicID}`)
  const renameItem = el(`rename-epic-menu-item-${epicID}`)
  await expect(renameItem, "The epic's right-click menu offers Rename Epic.").toBeVisible({ timeout: 5_000 })
  await renameItem.click()
  const renameField = el('rename-task-title-field')
  await expect(renameField).toBeVisible()
  await renameField.click()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.type('Onboarding revamp')
  await el('save-task-rename-button').click()
  await expect(toggle, 'The renamed title shows on the epic.').toHaveAttribute('aria-label', 'Onboarding revamp, 3 tasks', { timeout: 5_000 })
  expect(epic(playhouse, epicID).title).toBe('Onboarding revamp')

  playhouse.seedTaskStatus('In Progress', [ids[0]])
  playhouse.seedTaskStatus('Blocked', [ids[1]])
  await expectTaskIn(page, titles[0], 'In Progress')
  await expectTaskIn(page, titles[1], 'Blocked')
  const blockedTag = el(`task-epic-tag-${ids[1]}`)
  await expect(blockedTag, "A started task of an epic carries the epic's tag in its column, Blocked too.").toBeVisible({ timeout: 5_000 })
  await expect(blockedTag, 'The tag names the epic by its current title.').toHaveAttribute('aria-label', 'Epic: Onboarding revamp')
  await expect(el(`epic-mark-done-${epicID}`), "An unfinished epic can't be marked done.").toHaveCount(0)
  expect(playhouse.cliFailure('epic', 'done', epicID).code).toBe('invalid_transition')
  await attachScreenshot(page, GROUPS, 'closed-epic')
  await attachElementScreenshot(el(`epic-${epicID}`), GROUPS, 'closed-epic-close-up')

  // The header opens the epic, and the choice is saved: its progress header counts the started
  // tasks as in progress, over its waiting task's card.
  const backlogLeft = (await backlog.boundingBox())!.x
  // On macOS the system pointer clicks the header, since only it raises AppKit's help tag, a window
  // of its own.
  const system = process.platform === 'darwin'
  const pid = await appPID(app)
  let windowsAlone = 0
  if (system) {
    await bringToFront(app)
    movePointer(4, 4)
    await page.waitForTimeout(1_000)
    windowsAlone = onScreenWindowCount(pid)
    const header = await screenFrame(app, toggle)
    const [x, y] = [Math.round(header.x + header.width / 2), Math.round(header.y + header.height / 2)]
    for (const offset of [-12, -6, 0]) movePointer(x + offset, y)
    await expect.poll(() => onScreenWindowCount(pid), { timeout: 10_000, message: "Resting on the header shows its help tag." }).toBeGreaterThan(windowsAlone)
    clickPointer(x, y)
  } else {
    await toggle.click()
  }
  await expect(insideEpic(2), 'Opening the epic shows its waiting task inside it.').toBeVisible({ timeout: 5_000 })
  expect(Math.abs((await backlog.boundingBox())!.x - backlogLeft), 'Opening the epic leaves the Backlog column where it was.').toBeLessThanOrEqual(1)
  if (system) {
    // The pointer rests on the header: its help tag, hidden by the click, stays away from the counts below it.
    await page.waitForTimeout(2_500)
    expect(onScreenWindowCount(pid), "The header's help tag doesn't come back over the epic's counts after the click.").toBe(windowsAlone)
    movePointer(4, 4)
  }
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect.poll(() => epic(playhouse, epicID).isExpanded, { timeout: 5_000, message: 'Opening the epic is saved.' }).toBe(true)
  await expect(el(`epic-progress-${epicID}`), 'The open epic heads its tasks with its progress.').toBeVisible()
  await expect(el(`task-epic-tag-${ids[2]}`), 'A card inside its own epic carries no epic tag.').toHaveCount(0)
  await expect(started).toHaveAttribute('aria-label', '2 in progress', { timeout: 10_000 })
  await expect(waiting).toHaveAttribute('aria-label', '1 waiting')
  await expect(done).toHaveAttribute('aria-label', '0 done')
  await expect(done, 'With no done task there is nothing to list.').toBeDisabled()
  await attachScreenshot(page, GROUPS, 'open-epic-with-its-progress-header-and-waiting-task')
  await attachElementScreenshot(el(`epic-${epicID}`), GROUPS, 'open-epic-close-up')

  // Waiting closes the open epic, and that is saved too; the header opens it again.
  await waiting.click()
  await expect(cards[2], 'Waiting closes the open epic.').toHaveCount(0)
  await expect(epicTasks).toHaveCount(0)
  await expect(waiting).toHaveCount(0)
  await expect.poll(() => epic(playhouse, epicID).isExpanded, { timeout: 5_000 }).toBe(false)
  await toggle.click()
  await expect(insideEpic(2)).toBeVisible({ timeout: 5_000 })

  // In progress lists the started tasks' titles, and a title opens its task.
  await started.click()
  await expect(el('epic-list-started'), 'In progress opens the list of started tasks.').toBeVisible({ timeout: 5_000 })
  await expect(el('epic-list-title'), 'The list is titled In progress.').toHaveText('In progress')
  await expect(el(`epic-list-row-${ids[0]}`)).toBeVisible()
  await expect(el(`epic-list-row-${ids[1]}`)).toBeVisible()
  await expect(el(`epic-list-row-${ids[2]}`), "A waiting task isn't in progress.").toHaveCount(0)
  await attachScreenshot(page, GROUPS, 'in-progress-list-modal')
  await el('epic-list-close').click()
  await expect(el('epic-list-started')).toHaveCount(0)
  await started.click()
  await el(`epic-list-row-${ids[1]}`).click()
  await expect(el('epic-list-started'), 'Opening a task closes the list.').toHaveCount(0)
  await expect(el('task-view-title'), 'A title in the list opens its task.').toHaveText(titles[1], { timeout: 10_000 })
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible()

  // Add to Epic: into another epic, which takes the task out of this one; out of an epic; into a new epic.
  const other = playhouse.cli<Epic>('epic', 'create', '--title', 'Polish').id
  await expect(el(`epic-${other}`)).toBeVisible({ timeout: 5_000 })
  await openCardMenu(page, `task-card-${ids[2]}`)
  await el('move-task-to-epic-menu-item').click()
  await expect(el('epic-picker'), 'Add to Epic opens the epic picker.').toBeVisible({ timeout: 5_000 })
  await expect(el('epic-picker-title'), 'The picker is titled Add to Epic.').toHaveText('Add to Epic')
  await expect(el(`epic-picker-choice-${epicID}`), "The task's own epic can't be chosen again.").toBeDisabled()
  await attachScreenshot(page, GROUPS, 'add-to-epic-picker')
  await el(`epic-picker-choice-${other}`).click()
  await expect.poll(() => taskRecord(playhouse, ids[2]).epicID, { timeout: 5_000, message: 'Choosing another epic moves the task into it.' }).toBe(other)
  await expect(el(`epic-toggle-${epicID}`), 'The task leaves its first epic for the new one.').toHaveAttribute('aria-label', 'Onboarding revamp, 2 tasks', { timeout: 5_000 })
  await expect(el(`epic-toggle-${other}`)).toHaveAttribute('aria-label', 'Polish, 1 task')
  await expect(insideEpic(2), 'The moved task is no longer inside its first epic.').toHaveCount(0)
  await expect(cards[2], 'The moved task is inside the closed second epic, not loose in the Backlog.').toHaveCount(0)
  playhouse.cli('epic', 'add', epicID, '--task', ids[2], '--task', ids[3])
  await expect(insideEpic(3)).toBeVisible({ timeout: 5_000 })
  await expect(insideEpic(2)).toBeVisible()
  await openCardMenu(page, `task-card-${ids[3]}`)
  await el('move-task-to-epic-menu-item').click()
  await expect(el('epic-picker-remove'), 'A task in an epic can be taken out of it.').toBeVisible({ timeout: 5_000 })
  await el('epic-picker-remove').click()
  await expect.poll(() => taskRecord(playhouse, ids[3]).epicID ?? null, { timeout: 5_000, message: 'Remove from Epic takes the task out.' }).toBeNull()
  await expect(insideEpic(3), 'The removed task is a loose Backlog card again.').toHaveCount(0)
  await expect(cards[3]).toBeVisible({ timeout: 5_000 })
  await expect(el(`epic-toggle-${epicID}`)).toHaveAttribute('aria-label', 'Onboarding revamp, 3 tasks')
  expect(playhouse.cliFailure('epic', 'remove', epicID, '--task', ids[3]).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('epic', 'get', crypto.randomUUID().toUpperCase()).code).toBe('not_found')
  expect(playhouse.cliFailure('epic', 'done', other).code).toBe('invalid_transition')
  await openCardMenu(page, `task-card-${ids[3]}`)
  await el('move-task-to-epic-menu-item').click()
  const newTitle = el('epic-picker-new-title')
  await expect(newTitle).toBeVisible({ timeout: 5_000 })
  await newTitle.click()
  await page.keyboard.type('Side project')
  await el('epic-picker-create').click()
  let sideProject: Epic | undefined
  await expect.poll(() => (sideProject = playhouse.cli<Epic[]>('epic', 'list').find(entry => entry.title === 'Side project')) != null,
    { timeout: 5_000, message: 'Create makes a new epic with the task in it.' }).toBe(true)
  expect(sideProject!.tasks.map(task => task.id)).toEqual([ids[3]])
  await expect(el(`epic-${sideProject!.id}`), 'The new epic appears in the Backlog.').toBeVisible({ timeout: 5_000 })
  await expect(cards[3], 'The task is inside the closed new epic, not loose in the Backlog.').toHaveCount(0)

  // Every task done: the green check marks the epic done, which takes it off the Backlog.
  playhouse.seedTaskStatus('Done', ids.slice(0, 3))
  const markDone = el(`epic-mark-done-${epicID}`)
  await expect(markDone, 'A finished epic shows the green check.').toBeVisible({ timeout: 10_000 })
  await expect(el(`epic-finished-${epicID}`)).toHaveText('All 3 tasks done')
  await done.click()
  await expect(el('epic-list-done'), 'Done lists the done tasks.').toBeVisible({ timeout: 5_000 })
  for (const id of ids.slice(0, 3)) await expect(el(`epic-list-row-${id}`)).toBeVisible()
  await attachScreenshot(page, GROUPS, 'done-list-modal')
  await el('epic-list-close').click()
  await expect(el('epic-list-done')).toHaveCount(0)
  await attachElementScreenshot(el(`epic-${epicID}`), GROUPS, 'finished-epic-with-the-green-check')
  await toggle.click()
  await expect(epicTasks, 'The header closes the epic.').toHaveCount(0)
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await expect(markDone, 'The closed finished epic still shows the green check.').toBeVisible()
  await expect.poll(() => epic(playhouse, epicID).isExpanded, { timeout: 5_000, message: 'Closing the epic from its header is saved.' }).toBe(false)
  await markDone.click()
  await expect(el(`epic-${epicID}`), 'A done epic leaves the Backlog.').toHaveCount(0, { timeout: 5_000 })
  expect(epic(playhouse, epicID).completedAt, 'Marking the epic done is saved.').toBeTruthy()
  expect(playhouse.cliFailure('epic', 'done', epicID).code).toBe('invalid_transition')
  expect(playhouse.cli<Epic[]>('epic', 'list', '--all').some(entry => entry.id === epicID)).toBe(true)

  // A follow-up on a done task brings the epic back; finishing the task again shows the check,
  // and the epic stays until it is marked done again. The follow-up is sent from the reopened
  // task's composer and its questions answered in the question form.
  await completeTaskWithFixtureAnswers(playhouse, page, ids[1], 'One more fix.')
  await expect(el(`epic-${epicID}`), 'A task leaving Done returns its epic to the Backlog.').toBeVisible({ timeout: 10_000 })
  expect(epic(playhouse, epicID).completedAt ?? null).toBeNull()
  await expect(toggle, 'The returning epic is closed, as it was left.').toHaveAttribute('data-accessibility-value', 'Collapsed')
  await toggle.click()
  await expect(started, 'The reopened task counts as in progress.').toHaveAttribute('aria-label', '1 in progress', { timeout: 10_000 })
  await expect(done).toHaveAttribute('aria-label', '2 done')
  await dragToDone(page, el(`task-card-${ids[1]}`))
  await expect(markDone, 'Finishing the task again shows the check instead of marking the epic done by itself.').toBeVisible({ timeout: 10_000 })
  expect(epic(playhouse, epicID).completedAt ?? null).toBeNull()
  await markDone.click()
  await expect(el(`epic-${epicID}`)).toHaveCount(0, { timeout: 5_000 })
  playhouse.cli('epic', 'reopen', epicID)
  await expect(el(`epic-${epicID}`), 'A reopened epic returns to the Backlog.').toBeVisible({ timeout: 10_000 })
})

const COLORS = 'test_epic_colors_are_distinct_and_recycled'
// case-contract: test_epic_colors_are_distinct_and_recycled | Each new epic takes the next of the palette's 10 colors that no epic on the Backlog holds, so the Backlog's epics all differ (the window tints each epic in its color, and tags a task of it in every column with the epic's name in that color). Marking an epic done frees its color: once the palette has wrapped, the next new epic takes it. An epic returning to the Backlog keeps its color while it is free, and moves to the next free color when a newer epic took it. With every color on the Backlog taken, a new epic repeats the color after the newest epic's. The card plus opens a new task assigned to that epic.
test('test_epic_colors_are_distinct_and_recycled', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const titles = ['Colored task one', 'Colored task two', 'Colored task three']
  const ids = titles.map(title => playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] }))
  const epics: Epic[] = [
    playhouse.cli<Epic>('epic', 'create', '--title', 'Epic 1', '--task', ids[0]),
    playhouse.cli<Epic>('epic', 'create', '--title', 'Epic 2', '--task', ids[1])
  ]
  for (let index = 3; index <= 10; index++) epics.push(playhouse.cli<Epic>('epic', 'create', '--title', `Epic ${index}`))
  expect(epics.map(entry => entry.colorIndex), 'Each new epic takes the next color.').toEqual([...Array(10).keys()])
  const colors = epics.map(entry => entry.color)
  expect(new Set(colors).size, "The Backlog's epics all have different colors.").toBe(10)
  const epicIDs = epics.map(entry => entry.id)
  const epicColor = (index: number) => el(`epic-card-${epicIDs[index]}`)

  // The window tints each epic in its own color, and tags its started task with it.
  for (let index = 0; index < 3; index++) {
    await expect(el(`epic-${epicIDs[index]}`)).toBeVisible({ timeout: 10_000 })
    await expect(epicColor(index), `Epic ${index + 1} shows its color.`).toHaveAttribute('data-accessibility-value', colors[index])
  }
  playhouse.seedTaskStatus('In Progress', [ids[0]])
  await expectTaskIn(page, titles[0], 'In Progress')
  const firstTag = el(`task-epic-tag-${ids[0]}`)
  await expect(firstTag, "A started task of an epic carries the epic's tag.").toBeVisible({ timeout: 10_000 })
  await expect(firstTag).toHaveAttribute('aria-label', 'Epic: Epic 1')
  // Beyond the native case (which can't read a tag's color): the tag carries its epic's color.
  await expect(firstTag).toHaveAttribute('data-accessibility-value', colors[0])
  await attachScreenshot(page, COLORS, 'epics-in-their-own-colors-and-an-in-progress-task-tagged-with-its-epic')

  // Marking Epic 2 done with its check frees its color, which the next new epic takes.
  playhouse.seedTaskStatus('Done', [ids[1]])
  const markDone = el(`epic-mark-done-${epicIDs[1]}`)
  await expect(markDone).toBeVisible({ timeout: 10_000 })
  await markDone.click()
  await expect(el(`epic-${epicIDs[1]}`), 'The done epic leaves the Backlog.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => epic(playhouse, epicIDs[1]).completedAt ?? null, { timeout: 20_000, message: 'Marking the epic done is saved.' }).not.toBeNull()
  const recycled = playhouse.cli<Epic>('epic', 'create', '--title', 'Recycled', '--task', ids[2])
  expect(recycled.colorIndex, "A done epic's color goes to the next new epic.").toBe(1)
  playhouse.seedTaskStatus('In Progress', [ids[2]])
  const recycledTag = el(`task-epic-tag-${ids[2]}`)
  await expect(recycledTag).toBeVisible({ timeout: 10_000 })
  await expect(recycledTag).toHaveAttribute('aria-label', 'Epic: Recycled')
  await expect(el(`epic-card-${recycled.id}`), 'The new epic shows the recycled color.').toHaveAttribute('data-accessibility-value', colors[1], { timeout: 5_000 })
  await expect(el('empty-state-backlog'), "A Backlog of epics with no waiting task isn't empty.").toHaveCount(0)

  // Epic 2 returns while Recycled holds its color, so it moves to the next free one: Epic 6's, deleted.
  playhouse.cli('epic', 'delete', epicIDs[5])
  expect(playhouse.cli<Epic>('epic', 'reopen', epicIDs[1]).colorIndex).toBe(5)
  await expect(el(`epic-${epicIDs[1]}`), 'The reopened epic returns to the Backlog.').toBeVisible({ timeout: 10_000 })
  await expect(epicColor(1), 'A returning epic whose color was taken shows the next free color.').toHaveAttribute('data-accessibility-value', colors[5], { timeout: 5_000 })
  expect(new Set(playhouse.cli<Epic[]>('epic', 'list').map(entry => entry.color)).size, "The Backlog's epics still all differ.").toBe(10)

  // Epic 1 returns with its own color while nobody took it.
  playhouse.seedTaskStatus('Done', [ids[0]])
  const markFirstDone = el(`epic-mark-done-${epicIDs[0]}`)
  await expect(markFirstDone).toBeVisible({ timeout: 10_000 })
  await markFirstDone.click()
  await expect(el(`epic-${epicIDs[0]}`)).toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => epic(playhouse, epicIDs[0]).completedAt ?? null, { timeout: 20_000, message: 'Marking the epic done is saved.' }).not.toBeNull()
  expect(playhouse.cli<Epic>('epic', 'reopen', epicIDs[0]).colorIndex).toBe(0)
  await expect(el(`epic-${epicIDs[0]}`)).toBeVisible({ timeout: 10_000 })
  await expect(epicColor(0), 'A returning epic keeps its free color.').toHaveAttribute('data-accessibility-value', colors[0], { timeout: 5_000 })

  // Every color is taken, so a new epic repeats the one after the newest epic's (Recycled's).
  expect(playhouse.cli<Epic>('epic', 'create', '--title', 'Crowded').colorIndex).toBe(2)
  const before = epic(playhouse, recycled.id).tasks.length
  await el(`epic-add-task-${recycled.id}`).click()
  await expect(el('task-view-title')).toBeVisible()
  await expect.poll(() => epic(playhouse, recycled.id).tasks.length).toBe(before + 1)
})

const DELETE = 'test_epic_delete_keeps_or_deletes_its_tasks'
// case-contract: test_epic_delete_keeps_or_deletes_its_tasks | Deleting an epic keeps its tasks by default: they stay on the board as ordinary tasks with no epic. Deleting it with its Backlog tasks deletes only Backlog members through the task delete path. Fresh CLI reads find In Progress, Review and Done members at their original statuses with no epic, and tasks outside the epic stay. A member given a repeating schedule is off the board, so its epic neither lists nor counts it until the schedule is removed, and deleting the epic with its Backlog tasks keeps it scheduled, with no epic. An epic marked done without its repeating schedule returns to the Backlog, needing a new Mark Done, once that schedule becomes a task again. Deleting an unknown epic is rejected.
test('test_epic_delete_keeps_or_deletes_its_tasks', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const keptTitles = ['Kept task one', 'Kept task two']
  const memberTitles = ['Backlog member', 'Review member', 'Done member', 'In Progress member']
  const created = Object.fromEntries([...keptTitles, ...memberTitles, 'Bystander task', 'Scheduled member']
    .map(title => [title, playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })]))
  const kept = keptTitles.map(title => created[title])
  const members = memberTitles.map(title => created[title])
  const scheduled = created['Scheduled member']
  const keeping = playhouse.cli<Epic>('epic', 'create', '--title', 'Keep my tasks', '--task', kept[0], '--task', kept[1]).id
  const deleting = playhouse.cli<Epic>('epic', 'create', '--title', 'Delete my tasks', ...[...members, scheduled].flatMap(id => ['--task', id])).id
  playhouse.seedTaskStatus('Review', [members[1]])
  playhouse.seedTaskStatus('Done', [members[2]])
  playhouse.seedTaskStatus('In Progress', [members[3]])
  await expect(el(`epic-${deleting}`)).toBeVisible({ timeout: 10_000 })
  await el(`epic-toggle-${deleting}`).click()
  await expect(el(`epic-done-${deleting}`), 'The done member still counts in its epic.').toHaveAttribute('aria-label', '1 done', { timeout: 10_000 })
  // A member that becomes a repeating schedule leaves the board, and its epic until it is one no more.
  const waiting = el(`epic-waiting-${deleting}`), scheduledCard = el(`task-card-${scheduled}`)
  const expectScheduledMember = async (shown: boolean) => {
    await expect(waiting, 'The epic counts a repeating schedule only once it is a task again.').toHaveAttribute('aria-label', shown ? '2 waiting' : '1 waiting', { timeout: 10_000 })
    await expect(scheduledCard).toHaveCount(shown ? 1 : 0, { timeout: 10_000 })
  }
  const schedule = () => playhouse.cli('schedule', 'set', scheduled, '--prompt', 'Summarize the day.', '--repeat', 'daily', '--time', '09:00', '--title', 'Scheduled member')
  await expectScheduledMember(true)
  schedule()
  await expectScheduledMember(false)
  await attachScreenshot(page, DELETE, 'open-epic-without-its-repeating-schedule')
  playhouse.cli('schedule', 'clear', scheduled)
  await expectScheduledMember(true)
  schedule()
  await expectScheduledMember(false)
  await el(`epic-toggle-${deleting}`).click()
  await expect(el(`epic-tasks-${deleting}`), "The epic closes again, so its card's right-click is the epic's.").toHaveCount(0)
  await expectTaskIn(page, memberTitles[1], 'Review')
  expect(playhouse.cliFailure('epic', 'delete', crypto.randomUUID().toUpperCase()).code).toBe('not_found')

  async function openDelete(epicID: string) {
    await openCardMenu(page, `epic-card-${epicID}`)
    const item = el(`delete-epic-menu-item-${epicID}`)
    await expect(item, "The epic's right-click menu offers Delete Epic.").toBeVisible({ timeout: 5_000 })
    await item.click()
  }

  // Cancel leaves everything as it was.
  await expect(el(`epic-${keeping}`)).toBeVisible({ timeout: 10_000 })
  await openDelete(keeping)
  await expect(el('confirm-delete-epic-keep-tasks-button'), 'Deleting an epic asks what to do with its tasks.').toBeVisible({ timeout: 5_000 })
  await expect(el('confirm-delete-epic-and-tasks-button')).toBeVisible()
  await expect(alertNamed(page, 'Delete this epic?')).toBeVisible()
  await expect(el('cancel-delete-epic-button')).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(alertNamed(page, 'Delete this epic?')).toHaveCount(0)
  await openDelete(keeping)
  await el('cancel-delete-epic-button').click()
  await expect(el(`epic-${keeping}`)).toBeVisible()
  expect(epic(playhouse, keeping).id).toBe(keeping)

  // Keep Tasks: the epic goes and its tasks are ordinary Backlog cards.
  await openDelete(keeping)
  await expect(el('cancel-delete-epic-button')).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(el(`epic-${keeping}`), 'The deleted epic leaves the Backlog.').toHaveCount(0, { timeout: 10_000 })
  for (const [index, id] of kept.entries()) {
    await expectTaskIn(page, keptTitles[index], 'Backlog')
    expect(taskRecord(playhouse, id).epicID ?? null, 'A kept task has no epic.').toBeNull()
  }
  expect(playhouse.cliFailure('epic', 'get', keeping).code).toBe('not_found')

  await openDelete(deleting)
  const deleteBacklog = el('confirm-delete-epic-and-tasks-button')
  await expect(deleteBacklog).toBeVisible({ timeout: 5_000 })
  await expect(deleteBacklog).toHaveText('Delete Epic and Backlog Tasks')
  await attachScreenshot(page, DELETE, 'epic-deletion-offers-to-delete-backlog-tasks')
  await attachElementScreenshot(deleteBacklog, DELETE, 'delete-epic-and-backlog-tasks-button')
  await deleteBacklog.click()
  await expect(el(`epic-${deleting}`)).toHaveCount(0, { timeout: 10_000 })
  expect(playhouse.cliFailure('epic', 'get', deleting).code).toBe('not_found')
  expect(playhouse.cliFailure('task', 'get', members[0]).code).toBe('not_found')
  expect(taskRecord(playhouse, scheduled).schedule?.kind, 'Deleting the Backlog tasks keeps the repeating schedule.').toBe('recurring')
  expect(taskRecord(playhouse, scheduled).epicID ?? null).toBeNull()
  await expect(el(`task-card-${members[0]}`)).toHaveCount(0)
  await expectTaskIn(page, memberTitles[1], 'Review')
  await expectTaskIn(page, memberTitles[3], 'In Progress')
  for (const [offset, status] of ['Review', 'Done', 'In Progress'].entries()) {
    const task = taskRecord(playhouse, members[offset + 1])
    expect(task.status).toBe(status)
    expect(task.epicID ?? null).toBeNull()
  }
  await expectTaskIn(page, 'Bystander task', 'Backlog')
  await el(`task-card-${members[1]}`).scrollIntoViewIfNeeded()
  await attachScreenshot(page, DELETE, 'review-task-remains-after-deleting-its-epic')

  // An epic can be marked done without its repeating schedule; the task returning once the
  // schedule is removed is work again, so the epic returns too and needs a new Mark Done.
  playhouse.cli('schedule', 'clear', scheduled)
  const finished = playhouse.cli<Epic>('epic', 'create', '--title', 'Finish without it', '--task', kept[0], '--task', scheduled).id
  playhouse.seedTaskStatus('Done', [kept[0]])
  schedule()
  const markDone = el(`epic-mark-done-${finished}`)
  await expect(markDone, "A repeating schedule doesn't keep its epic unfinished.").toBeVisible({ timeout: 10_000 })
  await markDone.click()
  await expect(el(`epic-${finished}`), 'A done epic leaves the Backlog.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => epic(playhouse, finished).completedAt ?? null, { timeout: 20_000, message: 'Marking the epic done is saved.' }).not.toBeNull()
  playhouse.cli('schedule', 'clear', scheduled)
  await expect(el(`epic-${finished}`), 'The returning task brings its epic back.').toBeVisible({ timeout: 10_000 })
  await expect(markDone, 'The returned task is unfinished.').toHaveCount(0)
  playhouse.seedTaskStatus('Done', [scheduled])
  await expect(markDone, 'Finishing the returned task offers Mark Done instead of marking the epic done by itself.').toBeVisible({ timeout: 10_000 })
  expect(epic(playhouse, finished).completedAt ?? null).toBeNull()
  await attachScreenshot(page, DELETE, 'reopened-epic-asks-to-be-marked-done-again')
})
