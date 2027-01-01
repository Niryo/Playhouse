import { git } from './support/git'
import { mkdtempSync, realpathSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { conversationTurnLock, holdLock } from './support/locks'
import { expect, test, type Playhouse } from './support/playhouse'
import {
  accentPixels, attachedPaths, expectLastSelectedRepositories, expectTitleColor, holdRepositoryAllocationLock, lastSelectedRepositories,
  meanDifference, newestBoardTask, openNewTaskConversation, replaceText, repositoryFixture, searchInput, type RepositoryFixture
} from './support/repositories'
import { settleFixturePrompt } from './support/transcript'

/**
 * The task header's repositories (PlayhouseUITests+Cases07 and +Cases08): the Add repository
 * picker's suggestions, keyboard, Add and Replace, the empty conversation's repository heading,
 * and a new task restoring the saved repository selection. Every change goes through the
 * daemon's task repository operations, the CLI's; the first case's closing message send runs
 * the Codex fixture from the composer.
 */

/** launchApp(defaultParent:): the suggestion folder is saved before the window opens. */
async function launch(playhouse: Playhouse, fixture: RepositoryFixture): Promise<Page> {
  expect(playhouse.cli('settings', 'set-parent', fixture.parent)).toBeTruthy()
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  return page
}

/** openTask(named:): the board card opens its conversation. */
async function openTask(page: Page, title: string) {
  await card(page, title).click()
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

/** Opens the header's picker and types into its search (the native search(_:)). */
async function search(page: Page, text: string) {
  await page.getByTestId('add-conversation-repository-button').click()
  const field = page.getByTestId('conversation-repository-search')
  await expect(field).toBeVisible({ timeout: 5_000 })
  await searchInput(page).click()
  await page.keyboard.type(text)
}

const box = async (locator: Locator) => {
  const found = await locator.boundingBox()
  expect(found, `${await locator.getAttribute('data-testid')} has a frame.`).toBeTruthy()
  return found!
}
const maxX = (frame: { x: number; width: number }) => frame.x + frame.width
const maxY = (frame: { y: number; height: number }) => frame.y + frame.height
const midX = (frame: { x: number; width: number }) => frame.x + frame.width / 2
const midY = (frame: { y: number; height: number }) => frame.y + frame.height / 2
/** A Button atom's `selected` (the native isSelected). */
const isSelected = async (locator: Locator) => await locator.count() > 0 && await locator.getAttribute('aria-pressed') === 'true'
const settle = (page: Page, milliseconds: number) => page.waitForTimeout(milliseconds)
/** isHittable: the element is what a click at its center reaches, not something drawn over it. */
const isHittable = async (locator: Locator) => await locator.count() > 0 && await locator.evaluate(element => {
  const frame = element.getBoundingClientRect()
  const hit = document.elementFromPoint(frame.x + frame.width / 2, frame.y + frame.height / 2)
  return frame.width > 0 && frame.height > 0 && hit !== null && element.contains(hit)
})

/** Whether the pointer is on the button, and the fill its hover capsule (or the button) draws. */
const hoverFill = (control: Locator) => control.evaluate(element => {
  const surface = element.querySelector('.emphasis') ?? element
  const style = getComputedStyle(surface)
  return { hovered: element.matches(':hover'), fill: `${style.backgroundColor} ${style.transform}` }
})

/** Names what takes a click at the element's centre, so a failed isHittable tells a covered control from a hidden one. */
const hitAt = (locator: Locator) => locator.evaluate(element => {
  const frame = element.getBoundingClientRect()
  const hit = document.elementFromPoint(frame.x + frame.width / 2, frame.y + frame.height / 2)
  // The widths from the element up to the picker, to tell a row overflowing the picker from a covered one.
  const chain: string[] = []
  for (let node: Element | null = element; node && chain.length < 14; node = node.parentElement) {
    const style = getComputedStyle(node), box = node.getBoundingClientRect()
    chain.push(`${node.getAttribute('data-atom') ?? node.tagName.toLowerCase()}.${node.className.toString().split(' ')[1] ?? ''}@${Math.round(box.x)}+${Math.round(box.width)}[${style.display},${style.flex},${style.minWidth},${style.maxWidth},${style.width},${style.alignSelf}]`)
    if (node.getAttribute('data-testid') === 'conversation-repository-picker') break
  }
  return (hit ? `${hit.tagName.toLowerCase()} ${hit.getAttribute('data-testid') ?? hit.getAttribute('aria-label') ?? hit.className} (frame ${Math.round(frame.width)}x${Math.round(frame.height)})` : 'nothing') +
    `; viewport ${innerWidth}; ${chain.join(' < ')}`
}).catch(() => 'a missing element')

const ADDS = 'test_conversation_repository_picker_adds_repository_worktree'
// case-contract: test_conversation_repository_picker_adds_repository_worktree | Repository suggestions can be filtered and navigated with Up/Down, and Enter selects the highlighted repository; UI selection during an active turn attaches the repository at once, so its chip shows while the turn runs, as a pending auto branch whose worktree waits for a later turn. While the conversation is empty, a prominent theme-colored heading names all selected repositories and updates as repository APIs add or replace context; compact repository labels remain in the header without a duplicate repository summary. Dark and light themes use distinct prominent title colors, the supporting model prompt sits below with generous spacing, and the generic Start a conversation heading is absent. Additional context folders remain identifiable. The task repository API remains available during an active turn, prepares a managed worktree inside the app data directory's task-worktrees folder, updates saved repository selection, replaces repository context safely, and the paired UI shows API additions/removals. The main assistant is instructed to list repositories through Playhouse, inspect listed source paths read-only without attaching them, and add repositories only when it needs a task worktree for changes or commits.
test('test_conversation_repository_picker_adds_repository_worktree', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const fixture = repositoryFixture(playhouse)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const page = await launch(playhouse, fixture)
  const el = (id: string) => page.getByTestId(id)
  const taskID = playhouse.cli('task', 'create', '--title', 'Header repository picker', '--prompt', 'Fixture task description.', '--root', fixture.primary).id as string
  await openTask(page, 'Header repository picker')
  await el('add-conversation-repository-button').click()
  const search = searchInput(page)
  await expect(el('conversation-repository-search')).toBeVisible({ timeout: 5_000 })
  await search.click()
  await page.keyboard.type('suggested-parent')
  await expect(el('conversation-repository-suggestion-alternate')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-suggestion-changes')).toBeVisible()
  await expect(el('conversation-repository-suggestion-secondary')).toBeVisible()
  const suggestionPaths = playhouse.cli('workspace', 'suggest', '--parent', fixture.parent).repositories as string[]
  const primaryIndex = suggestionPaths.indexOf(fixture.primary)
  expect(primaryIndex, 'The primary repository should follow another suggestion so both arrow directions can be tested.').toBeGreaterThan(0)
  for (let step = 0; step < primaryIndex; step++) await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowUp')
  await page.keyboard.press('ArrowDown')
  await expect(el('conversation-repository-suggestion-primary')).toBeVisible({ timeout: 10_000 })
  const conversationReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, taskID))
  try {
    await page.keyboard.press('Enter')
    const badge = el('conversation-repository-badge-primary')
    await expect(badge, "The selected repository's chip should show while the conversation turn still holds its reservation.").toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, ADDS, 'repository-chip-shown-while-the-turn-reservation-is-held')
    await attachElementScreenshot(el('add-conversation-repository-button'), ADDS, 'task-header-github-button-with-plus-badge')
    await attachElementScreenshot(el('conversation-header'), ADDS, 'repository-chip-close-up-while-the-turn-reservation-is-held')
    const attachedDuringTurn = playhouse.cli('task', 'get', taskID).repositoryWorktrees as Record<string, any>[]
    expect(attachedDuringTurn, 'The selected repository should be attached without waiting for the turn.').toHaveLength(1)
    expect(attachedDuringTurn[0].isPending, "A repository added during a turn should wait as pending for a later turn's worktree.").toBe(true)
    expect(attachedDuringTurn[0].worktreePath, 'No worktree should be created while the turn runs.').toBe(fixture.primary)
  } finally {
    await conversationReservation.release()
  }

  const badge = el('conversation-repository-badge-primary')
  const emptyTitle = el('empty-conversation-repository-title')
  await expect(emptyTitle, 'The prominent empty-conversation title should identify the selected repository.').toHaveAttribute('aria-label', 'primary')
  await expectTitleColor(page, emptyTitle, 'dark', 'Dark appearance should render an orange repository title.')
  // The provider's prompt (its conversation symbol) sits well below the heading.
  const conversationIcon = el('empty-conversation').locator('[data-icon="bubble.left.and.bubble.right"]')
  await expect(conversationIcon).toBeVisible({ timeout: 5_000 })
  expect((await box(conversationIcon)).y - maxY(await box(emptyTitle)), 'The conversation prompt should have breathing room below the repository title.').toBeGreaterThan(40)
  await expect(page.getByText('Start a conversation', { exact: true }), 'The redundant Start a conversation heading should be removed.').toHaveCount(0)
  await expect(el('working-folders-summary'), 'Selected repositories already appear in the title and compact header labels.').toHaveCount(0)
  expect(playhouse.cli('settings', 'set-appearance', 'light').appearance).toBe('light')
  await expectTitleColor(page, emptyTitle, 'light', 'Light appearance should render an indigo repository title.')
  await attachElementScreenshot(el('empty-conversation'), ADDS, 'light-repository-title')
  expect(playhouse.cli('settings', 'set-appearance', 'dark').appearance).toBe('dark')
  await expectTitleColor(page, emptyTitle, 'dark', 'Changing appearance should update the title color.')
  const title = el('task-view-title')
  await expect(title).toBeVisible({ timeout: 5_000 })
  expect((await box(badge)).x, 'Repository badges should appear to the right of the task title.').toBeGreaterThan(maxX(await box(title)))
  // The badges sit beside the title, centered on the header's title and status lines together.
  const status = el('task-header-status')
  await expect(status).toBeVisible({ timeout: 5_000 })
  const headerMidY = async () => ((await box(title)).y + maxY(await box(status))) / 2
  expect(Math.abs(midY(await box(badge)) - await headerMidY()), 'Repository badges should be vertically centered in the task header.').toBeLessThan(4)

  const record = playhouse.cli('task', 'get', playhouse.taskID('Header repository picker'))
  const primary = (record.repositoryWorktrees as Record<string, any>[]).find(item => item.repositoryPath === fixture.primary)!
  expect(primary).toBeTruthy()
  expect(primary.worktreePath).toBe(fixture.primary)
  expect(primary.isPending).toBe(true)
  expect(primary.branch).toBe('auto')
  expect(record.workspaceRoots).toEqual([fixture.primary])
  expect(record.contextFolders).toEqual([])
  const branch = primary.branch as string
  // Selecting the repository ran no Git; opening its settings works the defaults out.
  expect(primary.branchFrom).toBe('')
  expect(primary.mergeTarget ?? null).toBeNull()
  await badge.click()
  const branchValue = el('conversation-repository-branch-value')
  const branchFromValue = el('conversation-repository-branch-from-value')
  const mergeTargetValue = el('conversation-repository-merge-target-value')
  await expect(branchValue).toBeVisible({ timeout: 5_000 })
  await expect(branchFromValue).toBeVisible({ timeout: 5_000 })
  await expect(mergeTargetValue).toBeVisible({ timeout: 5_000 })
  const repositoryValue = (key: string) => (playhouse.cli('task', 'get', taskID).repositoryWorktrees as Record<string, any>[])
    .find(item => item.repositoryPath === fixture.primary)?.[key]
  await expect.poll(() => repositoryValue('branchFrom'), { timeout: 10_000 }).toBe('main')
  await expect.poll(() => repositoryValue('mergeTarget'), { timeout: 10_000 }).toBe('main')
  await expect(branchValue).toHaveAttribute('aria-label', branch)
  await expect(branchFromValue).toHaveAttribute('aria-label', 'main', { timeout: 5_000 })
  await expect(mergeTargetValue).toHaveAttribute('aria-label', 'main')
  await expect(page.getByText('Branch name', { exact: true })).toBeVisible()
  await expect(page.getByText('Branch from', { exact: true })).toBeVisible()
  await expect(page.getByText('Merge to', { exact: true })).toBeVisible()
  await expect(el('conversation-repository-branch-edit')).toBeVisible()
  await expect(el('conversation-repository-branch-from-edit')).toBeVisible()
  await expect(el('conversation-repository-merge-target-edit')).toBeVisible()
  await attachScreenshot(page, ADDS, 'repository-settings-with-worked-out-defaults')

  const apiReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, taskID))
  try {
    const apiRepositories = playhouse.cli('task', 'repository', 'add', taskID, '--repo', fixture.secondary).repositoryWorktrees as Record<string, any>[]
    expect(apiRepositories).toHaveLength(2)
    const secondary = apiRepositories.find(item => item.repositoryPath === fixture.secondary)!
    expect(secondary).toBeTruthy()
    expect(secondary.isPending, 'The AI-facing API should return an editable worktree.').toBe(false)
    const managedWorktree = playhouse.stored(secondary.worktreePath as string)
    expect(managedWorktree).not.toBe(fixture.secondary)
    expect(managedWorktree.startsWith(playhouse.stored(`${playhouse.dataDirectory}/task-worktrees`))).toBe(true)
    await expect(el('conversation-repository-badge-secondary'), 'Repository additions made through the AI API should appear in the open task header.').toBeVisible({ timeout: 10_000 })
    await expect(emptyTitle, 'The prominent title should update when the API adds a repository.').toHaveAttribute('aria-label', 'primary · secondary')
    await expect(el('working-folders-summary'), 'Repository worktrees should not be repeated in a separate working-folders line.').toHaveCount(0)
    expect(lastSelectedRepositories(playhouse)).toEqual([fixture.primary, fixture.secondary])
    await attachScreenshot(page, ADDS, 'api-added-repository-in-the-header')
    const replaced = playhouse.cli('task', 'repository', 'replace', taskID, '--repo', fixture.secondary).repositoryWorktrees as Record<string, any>[]
    expect(replaced.map(item => item.repositoryPath)).toEqual([fixture.secondary])
    await expect(el('conversation-repository-badge-secondary')).toBeVisible()
    await expect(el('conversation-repository-badge-primary'), 'API replacement should immediately remove the old repository badge.').toHaveCount(0, { timeout: 5_000 })
    await expect(emptyTitle, 'The title should track the active repository context.').toHaveAttribute('aria-label', 'secondary')
    expect(lastSelectedRepositories(playhouse)).toEqual([fixture.secondary])
  } finally {
    await apiReservation.release()
  }
  // The badges stay beside the title and centered in the fixed header.
  const remaining = el('conversation-repository-badge-secondary')
  expect((await box(remaining)).x, 'Repository badges should remain beside the task title.').toBeGreaterThan(maxX(await box(title)))
  expect(Math.abs(midY(await box(remaining)) - await headerMidY()), 'Repository badges should stay vertically centered in the fixed task header.').toBeLessThan(4)
  await attachScreenshot(page, ADDS, 'api-replaced-repository-in-the-header')

  // Sending from the composer gives the conversation messages: the heading leaves the timeline
  // while the compact badges stay beside the title, centered in the fixed header.
  const prompt = 'Start working in the selected repositories.'
  const composer = el('message-composer')
  await expect(composer).toBeVisible({ timeout: 5_000 })
  await composer.click()
  await page.keyboard.type(prompt)
  await el('send-message-button').click()
  await expect(el('conversation-scroll-view').getByText(prompt, { exact: true }).first(), 'The sent prompt shows in the transcript.').toBeVisible({ timeout: 10_000 })
  await expect(emptyTitle, 'The prominent repository title should leave the timeline once the conversation has messages.').toHaveCount(0)
  await expect(page.getByText('Start a conversation', { exact: true })).toHaveCount(0)
  const badgeAfterSend = el('conversation-repository-badge-secondary')
  await expect(badgeAfterSend, 'Compact repository badges should remain in the fixed task header after the timeline scrolls.').toBeVisible()
  expect((await box(badgeAfterSend)).x, 'Repository badges should remain beside the task title after a message is sent.').toBeGreaterThan(maxX(await box(title)))
  expect(Math.abs(midY(await box(badgeAfterSend)) - await headerMidY()), 'Repository badges should stay vertically centered after the timeline scrolls.').toBeLessThan(4)
  await attachScreenshot(page, ADDS, 'repository-badges-stay-in-the-header-after-a-message')
})

const BUTTONS = 'test_conversation_repository_picker_add_and_replace_buttons'
// case-contract: test_conversation_repository_picker_add_and_replace_buttons | Each repository row in the header's Add repository picker adds the repository alongside the selected ones when the row or its plus button is clicked, and its Replace button removes every selected repository and attaches only that one; the task repository API reaches the same add and replace results, adding an attached repository again gives it another worktree on its own branch, and the saved repository selection follows. The catalog's shared Overlay atom contains both actions and reveals them on hover; the UI keeps them visible over the row and buttons and hides them on exit. Both buttons sit clear of the list's overlay scroller and each shows a hover highlight while the pointer is on it. From the keyboard, Up and Down highlight a row and show its buttons without the pointer, Right highlights its Replace button and then its Add button, Left steps back, and Return replaces while Replace is highlighted and adds otherwise. Right and Left reach the first row's buttons as soon as the picker lists rows, before any Up or Down.
test('test_conversation_repository_picker_add_and_replace_buttons', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const fixture = repositoryFixture(playhouse)
  const page = await launch(playhouse, fixture)
  const el = (id: string) => page.getByTestId(id)
  const taskID = playhouse.cli('task', 'create', '--title', 'Picker add and replace', '--prompt', 'Fixture task description.', '--root', fixture.primary).id as string
  await openTask(page, 'Picker add and replace')
  const searchField = el('conversation-repository-search')
  const field = searchInput(page)

  // The plus button adds the first repository.
  await search(page, 'primary')
  const primaryRow = el('conversation-repository-suggestion-primary')
  await expect(primaryRow).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-suggestion-primary-add'), 'The row buttons show only while hovering it.').toHaveCount(0)
  // Right reaches the first row's buttons right away, before any Up or Down. Without attached
  // repositories there is no Replace, so Right goes from the row to Add.
  await searchField.hover()
  const primaryAddButton = el('conversation-repository-suggestion-primary-add')
  await page.keyboard.press('ArrowRight')
  await expect.poll(() => isSelected(primaryAddButton), { timeout: 5_000, message: "Right should highlight the first row's Add before any Up or Down." }).toBe(true)
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'right-highlights-the-first-rows-add-right-after-searching')
  await expect(field, 'Right should not edit the search.').toHaveValue('primary')
  // Editing the search hides the row's buttons again.
  await page.keyboard.press('Backspace')
  await page.keyboard.type('y')
  await expect(primaryRow).toBeVisible({ timeout: 10_000 })
  await expect(primaryAddButton, "Editing the search leaves the row's buttons hidden.").toHaveCount(0, { timeout: 5_000 })
  await page.keyboard.press('ArrowDown')
  await expect(primaryAddButton, "Down should show the row's buttons without hovering it.").toBeVisible({ timeout: 5_000 })
  expect(await isSelected(primaryAddButton), 'Down highlights the row itself.').toBe(false)
  await page.keyboard.press('ArrowRight')
  await expect.poll(() => isSelected(primaryAddButton), { timeout: 5_000, message: 'Right should highlight Add when there is no Replace.' }).toBe(true)
  await expect(el('conversation-repository-suggestion-primary-replace')).toHaveCount(0)
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'without-repositories-right-highlights-add')
  await page.keyboard.press('ArrowLeft')
  await expect.poll(() => isSelected(primaryAddButton), { timeout: 5_000, message: 'Left should step back to the row.' }).toBe(false)
  await primaryRow.hover()
  const primaryAdd = el('conversation-repository-suggestion-primary-add')
  await expect(primaryAdd).toBeVisible({ timeout: 5_000 })
  expect(await isHittable(primaryAdd), `Hovering the row should reveal its plus button. The centre is over ${await hitAt(primaryAdd)}.`).toBe(true)
  // The row's text stops 64 points (plus its 7-point padding) before its trailing edge, where the hover buttons sit.
  const rowFrame = await box(primaryRow), addFrame = await box(primaryAdd)
  expect(maxX(rowFrame) - addFrame.x, 'The plus button should sit in the space the row\'s text leaves clear.').toBeLessThanOrEqual(71)
  // Glyph positions, since a capped text's frame stays put while its text moves inside it.
  const starts = await primaryRow.locator('[data-atom=Text]').evaluateAll(texts => texts.map(text => {
    const range = document.createRange()
    range.selectNodeContents(text)
    return Math.min(...[...range.getClientRects()].map(line => line.left))
  }))
  expect(starts.length, 'The row shows its name and its path.').toBe(2)
  for (const start of starts) expect(Math.abs(start - rowFrame.x - 7), "The name and the path both start at the row's 7-point padding.").toBeLessThanOrEqual(1)
  // The list's overlay scroller covers about the last 15 points of each row.
  expect(maxX(rowFrame) - maxX(addFrame), "The plus button should sit clear of the list's scroller.").toBeGreaterThanOrEqual(15)
  await attachScreenshot(page, BUTTONS, 'hovered-repository-row-shows-its-plus-button')
  await expect(el('conversation-repository-suggestion-primary-replace'), 'Replace is offered only once the task has repositories.').toHaveCount(0)
  await primaryAdd.click()
  await expect(el('conversation-repository-badge-primary')).toBeVisible({ timeout: 10_000 })

  // From the keyboard, Up and Down move the highlight between rows, each showing its buttons in turn.
  await search(page, 'suggested-parent')
  const suggestionRowIDs = () => page.locator('[data-testid^="conversation-repository-suggestion-"]').evaluateAll(elements => elements
    .map(element => ({ id: element.getAttribute('data-testid')!, y: element.getBoundingClientRect().y }))
    .filter(({ id }) => !['-add', '-replace', '-parent'].some(suffix => id.endsWith(suffix)))
    .sort((a, b) => a.y - b.y)
    .map(({ id }) => id))
  await expect.poll(async () => (await suggestionRowIDs()).length, { timeout: 10_000, message: "The folder's path should match several repositories." }).toBeGreaterThanOrEqual(2)
  const rowIDs = (await suggestionRowIDs()).slice(0, 2)
  const showsButtons = async (id: string) => await el(`${id}-replace`).count() > 0 && await el(`${id}-add`).count() > 0
  await searchField.hover()
  expect(await showsButtons(rowIDs[0]) || await showsButtons(rowIDs[1])).toBe(false)
  await page.keyboard.press('ArrowDown')
  await expect.poll(async () => await showsButtons(rowIDs[1]) && await el(`${rowIDs[0]}-add`).count() === 0, {
    timeout: 5_000, message: "Down should show the next row's buttons and hide the first row's."
  }).toBe(true)
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'down-moves-the-keyboard-highlight-to-the-second-row')
  await page.keyboard.press('ArrowUp')
  await expect.poll(async () => await showsButtons(rowIDs[0]) && await el(`${rowIDs[1]}-add`).count() === 0, {
    timeout: 5_000, message: 'Up should move the buttons back to the first row.'
  }).toBe(true)
  const firstReplace = el(`${rowIDs[0]}-replace`)
  const restingReplace = await firstReplace.screenshot({ animations: 'disabled' })
  await page.keyboard.press('ArrowRight')
  await expect.poll(() => isSelected(firstReplace), { timeout: 5_000, message: "Right should highlight the row's Replace." }).toBe(true)
  await settle(page, 300)
  expect(accentPixels(await firstReplace.screenshot({ animations: 'disabled' })), "The keyboard's Replace should draw its icon in the accent color.")
    .toBeGreaterThan(accentPixels(restingReplace) + 4)
  await page.keyboard.press('ArrowDown')
  await expect.poll(async () => await showsButtons(rowIDs[1]) && !await isSelected(el(`${rowIDs[1]}-replace`)) && !await isSelected(el(`${rowIDs[1]}-add`)), {
    timeout: 5_000, message: 'Down should highlight the next row itself, not a button.'
  }).toBe(true)
  // Return on a highlighted Add adds that repository alongside the selected ones.
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('changes')
  const changesAdd = el('conversation-repository-suggestion-changes-add')
  await expect(el('conversation-repository-suggestion-changes')).toBeVisible({ timeout: 10_000 })
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowRight')
  await expect.poll(() => isSelected(changesAdd), { timeout: 5_000, message: 'Right twice should highlight Add.' }).toBe(true)
  await settle(page, 300)
  const changesReplace = el('conversation-repository-suggestion-changes-replace')
  expect(accentPixels(await changesAdd.screenshot({ animations: 'disabled' })), "The keyboard's Add should draw its icon in the accent color, and Replace should not.")
    .toBeGreaterThan(accentPixels(await changesReplace.screenshot({ animations: 'disabled' })) + 4)
  await page.keyboard.press('Enter')
  await expect(el('conversation-repository-badge-changes')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-badge-primary'), 'Return on Add keeps the other selected repositories.').toBeVisible()
  await expect.poll(() => new Set(attachedPaths(playhouse, taskID)), { timeout: 10_000, message: 'Return on Add should attach changes alongside primary.' })
    .toEqual(new Set([fixture.primary, fixture.changes]))
  const records = playhouse.cli<{ repositoryWorktrees: { repositoryPath: string; worktreePath: string }[] }>('task', 'get', taskID)
  const checkout = records.repositoryWorktrees.find(record => record.repositoryPath === fixture.changes)!.worktreePath
  const files = Array.from({ length: 7 }, (_, i) => join(checkout, `picker-${i}.txt`))
  for (const path of files) writeFileSync(path, 'Changed in picker fixture', { flag: 'wx' })

  // The row itself adds alongside.
  await search(page, 'secondary')
  const secondaryRow = el('conversation-repository-suggestion-secondary')
  await expect(secondaryRow).toBeVisible({ timeout: 10_000 })
  await secondaryRow.hover()
  await expect(el('conversation-repository-suggestion-secondary-replace')).toBeVisible({ timeout: 5_000 })
  const secondaryAdd = el('conversation-repository-suggestion-secondary-add')
  const secondaryReplace = el('conversation-repository-suggestion-secondary-replace')
  await expect(secondaryAdd).toBeVisible()
  // Moving onto the revealed controls must not cause the row to lose hover.
  for (const target of [secondaryRow, secondaryAdd, secondaryReplace]) {
    await target.hover()
    for (let check = 0; check < 5; check++) {
      await settle(page, 200)
      // On a virtual screen a tooltip window can take the pointer from the page; then nothing is
      // hovered at all and the pointer is put back. Buttons hidden under a still-hovered row fail.
      if (!(await isHittable(secondaryReplace) && await isHittable(secondaryAdd)) && await page.evaluate(() => document.querySelectorAll(':hover').length === 0)) {
        await target.hover()
        await settle(page, 200)
      }
      expect(await isHittable(secondaryReplace) && await isHittable(secondaryAdd), 'Row actions must remain visible while the pointer is stationary.').toBe(true)
    }
  }
  await attachScreenshot(page, BUTTONS, 'hovered-repository-row-shows-replace-and-add-once-the-task-has-a-repository')
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'repository-picker-hover-actions')
  // Each button draws a highlight behind its icon only while the pointer is on it.
  for (const [button, other, name] of [[secondaryAdd, secondaryReplace, 'add'], [secondaryReplace, secondaryAdd, 'replace']] as const) {
    // The buttons exist only while the row is hovered, so the row is hovered first to reveal them.
    await secondaryRow.hover()
    await other.hover()
    await settle(page, 400)
    const restingFill = await hoverFill(button)
    const resting = await button.screenshot()
    // Re-reveal the row's buttons if the capture let the row's hover go.
    if (await button.count() === 0) await secondaryRow.hover()
    await button.hover()
    await settle(page, 400)
    // In the VM a capture can drop the page's hover before it draws, so the highlight is read as
    // the pointer arrives, and the pixels are compared only when that read finds no change.
    const hoveredFill = await hoverFill(button)
    if (!hoveredFill.hovered || hoveredFill.fill === restingFill.fill) {
      expect(meanDifference(resting, await button.screenshot()), `conversation-repository-suggestion-secondary-${name} should show a hover highlight.`).toBeGreaterThan(0.02)
    }
    await attachElementScreenshot(el('conversation-repository-list'), BUTTONS, `hovering-secondary-${name}-highlights-it`)
  }
  await searchField.hover()
  await expect(secondaryAdd, 'Actions should disappear after leaving the row.').toHaveCount(0, { timeout: 5_000 })
  await expect(secondaryReplace, 'Actions should disappear after leaving the row.').toHaveCount(0)
  await secondaryRow.hover()
  await expect(secondaryAdd).toBeVisible({ timeout: 5_000 })
  await secondaryRow.click()
  await expect(el('conversation-repository-badge-secondary')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-badge-primary'), 'Adding keeps the other selected repositories.').toBeVisible()
  expect(new Set(attachedPaths(playhouse, taskID))).toEqual(new Set([fixture.primary, fixture.changes, fixture.secondary]))
  await expect(page.locator('[data-testid^="workspace-change-unviewed-picker-"]')).toHaveCount(7, { timeout: 15000 })
  await expect(page.getByTestId('conversation-provider-menu')).toHaveAttribute('aria-label', 'Provider: Codex')
  await attachScreenshot(page, BUTTONS, 'clicking-the-row-added-secondary-alongside-primary')
  for (const path of files) unlinkSync(path)

  // Adding an attached repository again gives it another worktree, which shares the repository's one chip.
  const again = playhouse.cli('task', 'repository', 'add', taskID, '--repo', fixture.secondary).repositoryWorktrees as Record<string, any>[]
  expect(again.filter(item => item.repositoryPath === fixture.secondary)).toHaveLength(2)
  const secondaryBranches = again.filter(item => item.repositoryPath === fixture.secondary).map(item => item.branch as string)
  expect(new Set(secondaryBranches).size, 'Each worktree of a repository has its own branch.').toBe(2)
  const chipBadges = page.locator('[data-testid^="conversation-repository-badge-"]')
  expect(attachedPaths(playhouse, taskID)).toHaveLength(4)
  // The secondary chip's settings gain a branch menu once the header holds both worktrees.
  const secondaryBadge = el('conversation-repository-badge-secondary')
  await secondaryBadge.click()
  await expect(el('conversation-repository-worktree-menu'), 'The one secondary chip holds both worktrees.').toBeVisible({ timeout: 10_000 })
  await page.keyboard.press('Escape')
  await expect(el('conversation-repository-worktree-menu')).toHaveCount(0, { timeout: 5_000 })
  await expect(chipBadges, 'Both secondary worktrees share the repository\'s one chip.').toHaveCount(3)
  await expect(secondaryBadge, 'The chip names no branch.').toHaveAccessibleName('secondary')
  await attachScreenshot(page, BUTTONS, 'two-secondary-worktrees-share-one-secondary-chip')
  await attachElementScreenshot(el('conversation-repository-chip-secondary'), BUTTONS, 'the-secondary-chip-for-both-worktrees')
  for (const branch of secondaryBranches) {
    await expect(el(`conversation-repository-badge-secondary-${branch}`), 'No chip per worktree.').toHaveCount(0)
  }

  // From the keyboard: Down shows the row's buttons without the pointer, Right and Left step
  // through Replace and Add, and Return on Replace removes every selected repository.
  await search(page, 'alternate')
  const alternateRow = el('conversation-repository-suggestion-alternate')
  await expect(alternateRow).toBeVisible({ timeout: 10_000 })
  const alternateReplace = el('conversation-repository-suggestion-alternate-replace')
  const alternateAdd = el('conversation-repository-suggestion-alternate-add')
  await searchField.hover()
  await expect(alternateReplace, 'The row buttons stay hidden until the keyboard or the pointer reaches the row.').toHaveCount(0)
  // Right reaches Replace as soon as the picker opens, before any Up or Down.
  await page.keyboard.press('ArrowRight')
  await expect.poll(async () => await isSelected(alternateReplace) && !await isSelected(alternateAdd), {
    timeout: 5_000, message: "Right should highlight the first row's Replace before any Up or Down."
  }).toBe(true)
  await attachScreenshot(page, BUTTONS, 'right-highlights-replace-right-after-the-picker-opens')
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'picker-with-replace-highlighted-right-after-opening')
  const keyboardSelection = async () => [await isSelected(alternateReplace), await isSelected(alternateAdd)]
  await page.keyboard.press('ArrowLeft')
  await expect.poll(keyboardSelection, { timeout: 5_000, message: 'Left should step back to the row.' }).toEqual([false, false])
  await page.keyboard.press('ArrowDown')
  await expect(alternateReplace, "Down should show the highlighted row's buttons without hovering it.").toBeVisible({ timeout: 5_000 })
  await expect(alternateAdd).toBeVisible()
  expect(await isHittable(alternateReplace) && await isHittable(alternateAdd)).toBe(true)
  expect(maxX(await box(alternateRow)) - (await box(alternateReplace)).x, "Replace and plus should both sit in the space the row's text leaves clear.").toBeLessThanOrEqual(71)
  expect(await keyboardSelection(), 'Down highlights the row itself.').toEqual([false, false])
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'keyboard-highlighted-row-shows-replace-and-add')
  await page.keyboard.press('ArrowRight')
  await expect.poll(keyboardSelection, { timeout: 5_000, message: 'Right should highlight Replace.' }).toEqual([true, false])
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'right-highlights-replace')
  await page.keyboard.press('ArrowRight')
  await expect.poll(keyboardSelection, { timeout: 5_000, message: 'Right again should highlight Add.' }).toEqual([false, true])
  await attachElementScreenshot(el('conversation-repository-picker'), BUTTONS, 'right-again-highlights-add')
  await page.keyboard.press('ArrowLeft')
  await expect.poll(keyboardSelection, { timeout: 5_000, message: 'Left should step back to Replace.' }).toEqual([true, false])
  await page.keyboard.press('ArrowLeft')
  await expect.poll(keyboardSelection, { timeout: 5_000, message: 'Left from Replace should highlight the row.' }).toEqual([false, false])
  await page.keyboard.press('ArrowRight')
  await expect.poll(keyboardSelection, { timeout: 5_000 }).toEqual([true, false])
  await page.keyboard.press('Enter')
  await expect(el('conversation-repository-badge-alternate')).toBeVisible({ timeout: 10_000 })
  // Replace removes the worktrees one by one.
  await expect.poll(() => attachedPaths(playhouse, taskID).map(path => path.split('/').pop()), {
    timeout: 15_000, message: 'Replace should leave only alternate attached.'
  }).toEqual(['alternate'])
  for (const name of ['primary', 'secondary', 'changes']) {
    await expect(el(`conversation-repository-badge-${name}`), 'Replace should remove the previous repository badges.').toHaveCount(0, { timeout: 10_000 })
  }
  await attachScreenshot(page, BUTTONS, 'replace-left-only-alternate-attached')
  // Clicking a hovered row's Replace removes every selected repository too.
  await search(page, 'primary')
  await expect(primaryRow).toBeVisible({ timeout: 10_000 })
  await primaryRow.hover()
  const primaryReplace = el('conversation-repository-suggestion-primary-replace')
  await expect(primaryReplace).toBeVisible({ timeout: 5_000 })
  await primaryReplace.hover()
  await attachScreenshot(page, BUTTONS, 'hovering-replace-on-primary')
  await primaryReplace.click()
  await expect.poll(() => attachedPaths(playhouse, taskID), { timeout: 15_000, message: 'Replace should leave only primary attached.' }).toEqual([fixture.primary])
  await expect(el('conversation-repository-badge-alternate')).toHaveCount(0, { timeout: 10_000 })
})

const SUGGESTIONS = 'test_repository_suggestions_skip_nested_repositories_and_symlinks'
// case-contract: test_repository_suggestions_skip_nested_repositories_and_symlinks | The configured-root workspace repos list API returns top-level Git repositories while excluding nested repositories and symlink targets. The conversation picker shows those suggestions, filters by repository name or parent path, and reports no matches for non-repository folders.
test('test_repository_suggestions_skip_nested_repositories_and_symlinks', async ({ playhouse }) => {
  const fixture = repositoryFixture(playhouse)
  const page = await launch(playhouse, fixture)
  const el = (id: string) => page.getByTestId(id)
  const configuredRoot = fixture.parent
  playhouse.cli('settings', 'set-parent', configuredRoot)
  const listed = playhouse.cli('workspace', 'repos', 'list')
  const expectedRepositories = [fixture.primary, fixture.secondary, fixture.alternate, fixture.changes].sort()
  expect(listed.root).toBe(configuredRoot)
  expect(listed.repositories).toEqual(expectedRepositories)
  expect(listed.repositories).not.toContain(fixture.nested)
  expect(listed.repositories).not.toContain(fixture.linkedOutside)
  expect(playhouse.cli('workspace', 'suggest', '--parent', fixture.parent).repositories).toEqual(expectedRepositories)

  await openNewTaskConversation(page)
  await el('add-conversation-repository-button').click()
  const search = searchInput(page)
  await expect(el('conversation-repository-suggestion-primary')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-suggestion-nested'), 'Nested Git folders should not be suggested.').toHaveCount(0)
  await expect(el('conversation-repository-suggestion-linked-outside'), 'Symlink targets should not be suggested.').toHaveCount(0)
  await attachScreenshot(page, SUGGESTIONS, 'repository-suggestions-exclude-nested-and-symlinked-folders')
  await replaceText(page, search, 'primary')
  await expect(el('conversation-repository-suggestion-primary')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-suggestion-secondary'), 'Search should filter suggestions by repository name.').toHaveCount(0)
  await replaceText(page, search, 'linked-outside')
  await expect(el('conversation-repository-empty')).toHaveText('No matching repositories.', { timeout: 5_000 })
  await replaceText(page, search, 'group')
  await expect(el('conversation-repository-suggestion-secondary'), 'A path-only query should find a repository inside a matching parent folder.').toBeVisible({ timeout: 5_000 })
  await expect(el('conversation-repository-suggestion-primary')).toHaveCount(0)
  await replaceText(page, search, 'changes')
  await expect(el('conversation-repository-suggestion-changes')).toBeVisible()
  await attachElementScreenshot(el('conversation-repository-picker'), SUGGESTIONS, 'picker-filtered-by-name')
  await el('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
})

const REMEMBERS = 'test_new_task_remembers_last_selected_repositories'
// case-contract: test_new_task_remembers_last_selected_repositories | The CLI reads and writes ordered last-selected repositories across fresh XPC connections; repository batches prepare managed worktrees in order, use task-title-derived branches and main/main merge settings, and set the active task roots to those worktrees. The selected source repository list remains saved and applies to subsequent tasks. Invalid repository paths are rejected without changing the saved preference. In the UI, a new conversation automatically attaches saved repositories in order while the picker stays closed and the composer remains focused; while they are still attaching, its empty-state heading already names them and offers no add-repository prompt, and attaching them runs no Git, leaving their branch-from and merge target undecided. Opening the picker and choosing another suggestion adds it to the ordered context and saved selection for subsequent conversations. Each saved selection also feeds a newest-first recent repository history of up to twenty repositories that keeps repositories after they are removed from the selection; the task repository recent command lists those that still exist and are not attached to the task, and rejects an unknown task. In the UI, attached repositories appear as large chips carrying a remove badge and the header shows no suggestion chips; removing a repository through its badge makes the add-repository picker list it under Recent in a row spanning the list width before anything is typed, clicking it adds it back to the task and saved selection, and typing a query replaces the recent list with the regular search suggestions.
test('test_new_task_remembers_last_selected_repositories', async ({ playhouse }) => {
  test.setTimeout(180_000)
  // A long fixture path would fill the row even with content-sized buttons.
  const root = realpathSync(mkdtempSync('/tmp/ph-'))
  try {
    const fixture = repositoryFixture(playhouse)
    const primary = join(root, 'primary')
    git(root, 'clone', fixture.primary, primary)
    await checkRememberedRepositories(playhouse, { ...fixture, primary })
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

async function checkRememberedRepositories(playhouse: Playhouse, fixture: RepositoryFixture) {
  const page = await launch(playhouse, fixture)
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('settings', 'set-last-repositories', '--repo', fixture.secondary, '--repo', fixture.primary)

  // Holding the repository's allocation lock keeps the saved repositories attaching, so the
  // heading is seen while they are still on their way rather than after they landed.
  const allocationLock = await holdRepositoryAllocationLock(playhouse, fixture.secondary)
  const heading = el('empty-conversation-repository-title')
  // Polling the final heading misses brief empty states before and after attachment.
  const history = await page.evaluateHandle(() => {
    const titles = new Set<string>()
    const observer = new MutationObserver(() => {
      const title = document.querySelector('[data-testid="empty-conversation-repository-title"]')
      if (title) titles.add(title.textContent ?? '')
      if (document.querySelector('[data-testid="empty-conversation-add-repository-button"]')) titles.add('Add repository')
    })
    observer.observe(document.body, { subtree: true, childList: true, characterData: true })
    return { observer, titles }
  })
  try {
    await openNewTaskConversation(page)
    await expect(el('conversation-repository-search'), 'Saved repositories should apply without opening the picker.').toHaveCount(0)
    expect(newestBoardTask(playhouse).repositoryWorktrees ?? [], 'The saved repositories should still be attaching.').toHaveLength(0)
    await expect(heading).toBeVisible({ timeout: 5_000 })
    await expect(heading, 'While the saved repositories attach, the heading names them instead of No repository selected.')
      .toHaveAttribute('aria-label', 'secondary · primary')
    await expect(el('empty-conversation-add-repository-button'), 'No add-repository prompt while the saved repositories attach.').toHaveCount(0)
    await attachScreenshot(page, REMEMBERS, 'a-new-task-names-its-saved-repositories-while-they-attach')
  } finally {
    await allocationLock.release()
  }
  await expect(el('conversation-repository-badge-secondary')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-badge-primary')).toBeVisible({ timeout: 10_000 })
  await expect(heading).toHaveAttribute('aria-label', 'secondary · primary')
  expect(await history.evaluate(({ observer, titles }) => {
    observer.disconnect()
    return [...titles]
  })).toEqual(['secondary · primary'])
  await history.dispose()
  const firstTask = newestBoardTask(playhouse)
  const firstTaskID = firstTask.id as string
  const firstRepositories = firstTask.repositoryWorktrees as Record<string, any>[]
  expect(firstTask.workspaceRoots).toEqual([fixture.secondary, fixture.primary])
  expect(firstRepositories.map(item => item.repositoryPath)).toEqual([fixture.secondary, fixture.primary])
  expect(firstRepositories.map(item => item.branch)).toEqual(['auto', 'auto'])
  // Attaching ran no Git: the defaults wait until a chip opens or the task starts.
  expect(firstRepositories.map(item => item.branchFrom)).toEqual(['', ''])
  expect(firstRepositories.map(item => item.mergeTarget ?? null)).toEqual([null, null])
  await expectLastSelectedRepositories(playhouse, [fixture.secondary, fixture.primary])
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => playhouse.cliFailure('task', 'get', firstTaskID).code, { timeout: 10_000 }).toBe('not_found')
  expect(playhouse.cliFailure('task', 'get', firstTaskID).status).toBe(3)

  await openNewTaskConversation(page)
  await expect(el('conversation-repository-badge-secondary')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-badge-primary')).toBeVisible()
  await el('add-conversation-repository-button').click()
  const overrideSearch = searchInput(page)
  await expect(el('conversation-repository-search')).toBeVisible({ timeout: 5_000 })
  await replaceText(page, overrideSearch, 'alternate')
  await expect(el('conversation-repository-suggestion-alternate')).toBeVisible({ timeout: 10_000 })
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('Enter')
  await expect(el('conversation-repository-badge-alternate')).toBeVisible({ timeout: 10_000 })
  const expandedSelection = [fixture.secondary, fixture.primary, fixture.alternate]
  await expectLastSelectedRepositories(playhouse, expandedSelection)

  const quickAddTaskID = newestBoardTask(playhouse).id as string
  const alternateBadge = el('conversation-repository-badge-alternate')
  const primaryBadge = el('conversation-repository-badge-primary')
  const alternateRemove = el('remove-conversation-repository-alternate')
  await expect(el('conversation-recent-repositories'), 'The header should not show recent suggestion chips.').toHaveCount(0)
  await expect(alternateRemove, 'Each attached repository chip should carry its own remove badge.').toBeVisible()
  const badgeFrame = await box(alternateBadge), removeFrame = await box(alternateRemove)
  expect(badgeFrame.height, 'Attached repository chips should be prominent.').toBeGreaterThanOrEqual(28)
  // #173 enlarged the badge to a 20 pt target; it is still a corner badge, not a full button.
  expect(removeFrame.width, 'The remove badge should be an easy target.').toBeGreaterThanOrEqual(20)
  expect(removeFrame.width, 'The remove badge should stay a small corner badge.').toBeLessThanOrEqual(22)
  expect(midX(removeFrame), "The remove badge should sit on the chip's trailing corner.").toBeGreaterThan(midX(badgeFrame))
  expect(midY(removeFrame), "The remove badge should sit on the chip's top corner.").toBeLessThan(midY(badgeFrame))
  await attachScreenshot(page, REMEMBERS, 'attached-repositories-as-large-chips-with-remove-badges')
  await alternateRemove.click()
  await expect(alternateBadge, 'The remove badge should detach the repository.').toHaveCount(0, { timeout: 10_000 })
  await el('remove-conversation-repository-primary').click()
  await expect(primaryBadge).toHaveCount(0, { timeout: 10_000 })
  await expect(el('conversation-recent-repositories'), 'Removed repositories should not reappear as header chips.').toHaveCount(0)
  await expectLastSelectedRepositories(playhouse, [fixture.secondary])
  expect(playhouse.cli('task', 'repository', 'recent', quickAddTaskID).repositories).toEqual([fixture.primary, fixture.alternate])

  await el('add-conversation-repository-button').click()
  const recentSearch = searchInput(page)
  await expect(el('conversation-repository-search')).toBeVisible({ timeout: 5_000 })
  const recentHeader = el('conversation-repository-recent-header')
  const recentPrimary = el('conversation-repository-recent-primary')
  const recentAlternate = el('conversation-repository-recent-alternate')
  await expect(recentHeader, 'Before typing, the picker should list recent repositories.').toBeVisible({ timeout: 5_000 })
  await expect(recentPrimary).toBeVisible()
  await expect(recentAlternate).toBeVisible()
  // Read both widths in one frame so the popover's opening scale applies equally.
  await expect.poll(() => recentPrimary.evaluate(row => {
    const list = row.closest('[data-testid="conversation-repository-list"]')!
    return row.getBoundingClientRect().width - list.getBoundingClientRect().width
  })).toBeCloseTo(0, 0)
  await attachElementScreenshot(el('conversation-repository-picker'), REMEMBERS, 'recent-row-width')
  expect((await box(recentPrimary)).y, 'Recent repositories should be ordered newest first.').toBeLessThan((await box(recentAlternate)).y)
  await expect(el('conversation-repository-recent-secondary'), 'An attached repository is not offered again.').toHaveCount(0)
  await expect(el('conversation-repository-suggestion-changes'), 'The search suggestions wait until something is typed.').toHaveCount(0)
  await attachScreenshot(page, REMEMBERS, 'add-repository-picker-lists-recent-repositories-before-typing')
  await replaceText(page, recentSearch, 'alt')
  await expect(el('conversation-repository-suggestion-alternate'), 'Typing should switch to the regular search suggestions.').toBeVisible({ timeout: 5_000 })
  await expect(recentHeader, 'Typing should replace the recent list.').toHaveCount(0)
  await expect(recentAlternate).toHaveCount(0)
  await attachScreenshot(page, REMEMBERS, 'typing-switches-the-picker-to-search-suggestions')
  await replaceText(page, recentSearch, '')
  await expect(recentPrimary, 'Clearing the search should bring the recent list back.').toBeVisible({ timeout: 5_000 })
  await recentPrimary.click()
  await expect(primaryBadge, 'Clicking a recent repository should add it immediately.').toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-search'), 'Adding a recent repository should close the picker.').toHaveCount(0, { timeout: 5_000 })
  await el('add-conversation-repository-button').click()
  await expect(recentAlternate).toBeVisible({ timeout: 5_000 })
  await expect(recentPrimary, 'A re-added repository leaves the recent list.').toHaveCount(0)
  await recentAlternate.click()
  await expect(alternateBadge, 'Clicking a recent repository should add it immediately.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, REMEMBERS, 'recent-repositories-re-added-as-attached-chips')
  // The badge appears before the saved selection is written, so wait for the write.
  await expectLastSelectedRepositories(playhouse, expandedSelection)
  expect(newestBoardTask(playhouse).workspaceRoots).toEqual(expandedSelection)
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })

  await openNewTaskConversation(page)
  await expect(el('conversation-repository-search')).toHaveCount(0)
  await expect(el('conversation-repository-badge-secondary')).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-badge-primary')).toBeVisible()
  await expect(el('conversation-repository-badge-alternate')).toBeVisible({ timeout: 10_000 })
  expect(newestBoardTask(playhouse).workspaceRoots).toEqual(expandedSelection)
  await attachScreenshot(page, REMEMBERS, 'new-conversation-restores-and-remembers-repository-choices')
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
}

const ATOMIC = 'test_new_task_repository_restore_is_atomic_on_invalid_default'
// case-contract: test_new_task_repository_restore_is_atomic_on_invalid_default | Applying an ordered repository batch with a valid repository followed by an empty Git repository fails without mutation: the CLI reports invalid_argument and fresh reads show no repository attachments or workspace roots; New Task automatically applies saved repositories; an invalid batch shows an error, attaches neither repository, keeps roots empty, preserves the saved order, and leaves the picker closed by default.
test('test_new_task_repository_restore_is_atomic_on_invalid_default', async ({ playhouse }) => {
  const fixture = repositoryFixture(playhouse)
  const page = await launch(playhouse, fixture)
  const el = (id: string) => page.getByTestId(id)
  const savedDefaults = [fixture.primary, fixture.emptyGitRepository]
  playhouse.cli('settings', 'set-last-repositories', '--repo', savedDefaults[0], '--repo', savedDefaults[1])
  // preferenceUpdate["ok"]: cli() fails the test unless the update succeeds; it also saved the order.
  expect(lastSelectedRepositories(playhouse), 'The saved repository defaults should be updated.').toEqual(savedDefaults)

  await openNewTaskConversation(page)
  await expect(el('codex-chat-error'), 'The failed saved-repository batch should display an error.').toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-repository-search'), 'A failed default restore should not open the repository picker.').toHaveCount(0)
  await expect(el('conversation-repository-badge-primary'), 'The first valid repository must not remain attached after the batch fails.').toHaveCount(0)
  await expect(el('conversation-repository-badge-empty-git-repo')).toHaveCount(0)
  await attachScreenshot(page, ATOMIC, 'failed-repository-restore-shows-its-error')

  const taskID = newestBoardTask(playhouse).id as string
  const freshTask = playhouse.cli('task', 'get', taskID)
  expect(freshTask.workspaceRoots, 'The failed batch must leave the task without roots.').toEqual([])
  expect(freshTask.repositoryWorktrees ?? [], 'The failed batch must leave the task without repository attachments.').toHaveLength(0)
  expect(lastSelectedRepositories(playhouse), "A failed restore must preserve the user's ordered repository defaults.").toEqual(savedDefaults)

  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
})
