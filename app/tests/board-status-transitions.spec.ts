import { existsSync, writeFileSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot, card, columnPurpleness, expectTaskIn, largestLuminanceChange, luminance } from './support/board'
import { expect, test } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { transcriptMessage } from './support/transcript-live'
import { setPlanMode } from './support/turns'

const CASE = 'test_task_status_transitions_and_rejects_unknown_status'
const cmd = process.platform === 'linux' ? 'Control' : 'Meta'

// case-contract: test_task_status_transitions_and_rejects_unknown_status | With both pairs populated, the board keeps Blocked above Backlog and Waiting Response above In Progress, washes only the Waiting Response column in its purple tint (its pixels read purple where the other columns read neutral), allows vertical scrolling to reach lower backlog tasks, leaves Review as its own column, hides empty status sections, removes Done from the columns, and rejects manual changes to Codex-owned task status; ⌘F reveals and focuses a prominent board search that filters task cards by title as text changes, while close restores all cards. Answering a question without an explicit completed outcome leaves the task in Waiting Response. Task card titles use slightly expanded letter spacing and line spacing. The board's columns stay clickable where they draw after a sideways scroll followed by a new card, without needing a window resize. The board's scroller stays hidden until the pointer is over the board, then shows at a subdued opacity while the pointer rests there, and hides again once the pointer leaves; holding its knob makes it clearly more opaque than the same knob hovered, and releasing returns it to the subdued opacity. Each board column is built from plugin atoms: the empty In Progress and Review columns show their empty state while the populated Backlog does not, and the Backlog's Add button opens a new task conversation. While the Backlog is still empty, its Add button sits inside its empty state and not in its header, holding still with no pulsing ring around it (its surroundings' pixels don't change over time); once the Backlog has a task, the Add button returns to the header row beside its count.
test('test_task_status_transitions_and_rejects_unknown_status', async ({ playhouse }) => {
  test.setTimeout(240_000)
  // The window's own turns (the Waiting layout's Plan question) run the status-transition fixture.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('status-transition-ui')
  const primary = playhouse.repository('primary')
  const alternate = playhouse.repository('alternate')
  const secondary = playhouse.repository('secondary')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  // The empty Backlog points at creating a task: its Add button sits in its empty state rather
  // than in its header, and holds still.
  const emptyBacklog = page.getByTestId('empty-state-backlog')
  const addTask = page.getByTestId('add-backlog-task-button')
  await expect(emptyBacklog, 'An empty Backlog shows its empty state.').toBeVisible({ timeout: 15_000 })
  await expect(addTask).toBeVisible()
  const emptyBox = (await emptyBacklog.boundingBox())!
  let addBox = (await addTask.boundingBox())!
  expect(addBox.x >= emptyBox.x && addBox.y >= emptyBox.y && addBox.x + addBox.width <= emptyBox.x + emptyBox.width &&
    addBox.y + addBox.height <= emptyBox.y + emptyBox.height, 'The empty Backlog\'s Add button sits in its empty state.').toBe(true)
  const countBox = (await page.getByTestId('column-count-backlog').boundingBox())!
  expect(addBox.y, 'The empty Backlog\'s header has no Add button.').toBeGreaterThan(countBox.y + countBox.height)
  await expect(addTask, 'The empty Backlog has exactly one Add button.').toHaveCount(1)
  // Its label is its help, so the New Task title shows only in its width.
  const titleWidth = await page.evaluate(() => {
    const context = document.createElement('canvas').getContext('2d')!
    context.font = `600 11px ${getComputedStyle(document.body).fontFamily}`
    return context.measureText('New Task').width
  })
  expect(addBox.width, 'The empty state\'s Add button is wide enough for its icon and New Task title.').toBeGreaterThan(titleWidth + 12)
  await page.getByTestId('column-heading-backlog').hover()
  await page.waitForTimeout(500)
  // The ring around the button: a pulse would swell out into it.
  const ring = { x: addBox.x - 10, y: addBox.y - 10, width: addBox.width + 20, height: addBox.height + 20 }
  const frames: number[][] = []
  // Another worker can take focus. macOS changes the accent color when that happens, and Chromium
  // redraws the button's edge a device pixel over once that color's transition ends, so only frames
  // outside it compare. Any other animation, such as a pulse, still counts as movement.
  const look = () => addTask.evaluate(button => ({
    inactive: document.documentElement.hasAttribute('data-inactive'),
    recoloring: button.getAnimations().some(animation => animation instanceof CSSTransition && animation.transitionProperty === 'background-color')
  }))
  let previous = await look()
  for (let attempt = 0; frames.length < 5 && attempt < 30; attempt++) {
    const before = await look()
    const frame = await luminance(page, ring)
    const after = await look()
    if (before.inactive !== previous.inactive || before.recoloring || after.recoloring || after.inactive !== before.inactive) frames.length = 0
    else frames.push(frame)
    previous = after
    await page.waitForTimeout(230)
  }
  expect(frames, 'Compare five consecutive frames with the same window focus and no accent transition.').toHaveLength(5)
  const emptyChange = Math.max(...frames.slice(1).map((frame, index) => largestLuminanceChange(frames[index], frame)))
  await attachScreenshot(page, CASE, 'empty-board-new-task-in-backlog-empty-state')
  await attachElementScreenshot(emptyBacklog, CASE, 'empty-backlog-without-pulsing-ring')
  expect(emptyChange, 'The empty Backlog\'s Add button should hold still, with no pulsing ring.').toBeLessThan(0.03)

  playhouse.createTaskFixture('Status transitions', { roots: [primary] })
  await expect(emptyBacklog, 'A Backlog with a task has no empty state.').toBeHidden({ timeout: 5_000 })
  await expect(addTask).toBeVisible()
  addBox = (await addTask.boundingBox())!
  const headerCount = (await page.getByTestId('column-count-backlog').boundingBox())!
  expect(Math.abs(addBox.y + addBox.height / 2 - (headerCount.y + headerCount.height / 2)), 'The Add button returns to the header beside the count.')
    .toBeLessThanOrEqual(4)
  await attachScreenshot(page, CASE, 'board-with-a-task-backlog-add-in-header')

  // Card titles use slightly expanded letter spacing and line spacing.
  const searchableID = playhouse.createTaskFixture('Searchable board card', { roots: [alternate] })
  const titleText = page.getByTestId(`task-title-${searchableID}`).getByText('Searchable board card', { exact: true })
  await expect(titleText, 'The task card should expose its rendered title text.').toBeVisible()
  const tracked = await titleText.evaluate(element => {
    const style = getComputedStyle(element)
    const context = document.createElement('canvas').getContext('2d')!
    context.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`
    return { width: element.getBoundingClientRect().width, untracked: context.measureText(element.textContent ?? '').width }
  })
  expect(tracked.width, 'The title\'s rendered width should reflect the added letter spacing.').toBeGreaterThan(tracked.untracked + 2)
  // Native keeps the spacing between the lines only, so the text's own box has none outside them.
  const lineBox = (element: Element) => {
    const range = document.createRange()
    range.selectNodeContents(element)
    const lines = new Set([...range.getClientRects()].filter(rect => rect.width > 0).map(rect => Math.round(rect.top))).size
    return { lines, height: element.getBoundingClientRect().height }
  }
  const single = await titleText.evaluate(lineBox)
  expect(single.lines, 'The short title should take one line.').toBe(1)
  expect(Math.abs(single.height - 16), `A one-line title should be 16 points tall, as native draws it, not ${single.height}.`).toBeLessThan(0.5)
  const wrappedTitle = 'Task card title spacing increases between wrapped lines'
  const wrappedID = playhouse.createTaskFixture(wrappedTitle, { roots: [alternate] })
  const wrapped = page.getByTestId(`task-title-${wrappedID}`).getByText(wrappedTitle, { exact: true })
  await expect(wrapped).toBeVisible()
  const spacing = await wrapped.evaluate(element => {
    const style = getComputedStyle(element)
    const probe = document.createElement('span')
    Object.assign(probe.style, {
      position: 'absolute', visibility: 'hidden', display: 'block', width: `${element.getBoundingClientRect().width}px`,
      font: `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`, letterSpacing: style.letterSpacing, lineHeight: 'normal'
    })
    probe.textContent = element.textContent
    document.body.append(probe)
    const baseline = probe.getBoundingClientRect().height
    probe.remove()
    return { height: element.getBoundingClientRect().height, baseline }
  })
  expect(spacing.height, 'Wrapped task titles should have visible spacing between lines.').toBeGreaterThan(spacing.baseline + 1)
  const several = await wrapped.evaluate(lineBox)
  expect(several.lines, 'The long title should wrap.').toBeGreaterThan(1)
  expect(Math.abs(several.height - (16 * several.lines + 2 * (several.lines - 1))),
    `A wrapped title should add 2 points between its ${several.lines} lines and none outside them, not be ${several.height} points tall.`).toBeLessThan(0.5)

  // Board search: keyboard only, above the columns, filtering by title.
  await expect(page.getByTestId('board-search-field'), 'Board search should stay hidden until requested.').toHaveCount(0)
  await expect(page.getByTestId('task-count'), 'The top bar should not show a task counter.').toHaveCount(0)
  await expect(page.getByTestId('board-search-button'), 'The top bar should not show a search button; search is keyboard-only.').toHaveCount(0)
  await page.keyboard.press(`${cmd}+KeyF`)
  const boardSearch = page.getByTestId('board-search-field')
  await expect(boardSearch, 'Command+F should reveal the prominent board search.').toBeVisible()
  await expect(boardSearch.locator('input'), 'Command+F focuses the board search.').toBeFocused()
  const bar = (await page.getByTestId('board-search-bar').boundingBox())!
  const viewport = page.getByTestId('board-columns-scroll-view')
  expect(bar.y + bar.height, 'Board search should sit above the task columns.').toBeLessThan((await viewport.boundingBox())!.y)
  await page.keyboard.type('Searchable')
  await expect(card(page, 'Searchable board card')).toBeVisible()
  await expect(card(page, 'Status transitions'), 'Nonmatching task cards should be filtered out.').toHaveCount(0)
  await expect(page.getByTestId('board-search-match-count')).toHaveText('1 matches')
  await attachScreenshot(page, CASE, 'board-search-filtering-cards')
  await page.getByTestId('close-board-search-button').click()
  await expect(page.getByTestId('board-search-field')).toHaveCount(0)
  await expect(card(page, 'Status transitions')).toBeVisible()
  await expect(card(page, 'Searchable board card')).toBeVisible()

  for (const column of ['backlog', 'in-progress', 'review']) await expect(page.getByTestId(`column-heading-${column}`), `Missing ${column} board column.`).toBeVisible()
  await expect(page.getByTestId('column-heading-done'), 'Done tasks should live in the archive, not a board column.').toHaveCount(0)
  await expect(page.getByTestId('column-heading-waiting-response'), 'Waiting Response should be hidden when no tasks are waiting.').toHaveCount(0)
  const inProgressColumn = page.getByTestId('column-in-progress')
  const reviewColumn = page.getByTestId('column-review')
  const box = async (locator: typeof viewport) => (await locator.boundingBox())!
  expect((await box(inProgressColumn)).x + (await box(inProgressColumn)).width, 'Review should remain a separate column after the stacked pair.')
    .toBeLessThan((await box(reviewColumn)).x)
  const area = await box(viewport)
  expect((await box(inProgressColumn)).y + (await box(inProgressColumn)).height, 'In Progress should fit inside the visible board area.').toBeLessThanOrEqual(area.y + area.height)
  expect((await box(reviewColumn)).y + (await box(reviewColumn)).height, 'Review should fit inside the visible board area.').toBeLessThanOrEqual(area.y + area.height)
  await expect(page.getByTestId('column-heading-blocked'), 'The blocked section should be hidden when no tasks are blocked.').toHaveCount(0)
  await expect(page.getByTestId('blocked-waiting-indicator')).toHaveCount(0)
  await expect(page.getByTestId('column-heading-ready')).toHaveCount(0)
  await expect(page.getByTestId('empty-state-in-progress'), 'An empty column shows its empty state.').toBeVisible()
  await expect(page.getByTestId('empty-state-review'), 'An empty Review column shows its empty state.').toBeVisible()
  await expect(page.getByTestId('empty-state-backlog'), 'A column with tasks has no empty state.').toHaveCount(0)
  await expect(page.getByTestId('add-backlog-task-button'), 'Only the Backlog column has an Add button.').toHaveCount(1)
  await expectTaskIn(page, 'Status transitions', 'Backlog')

  // Codex owns every other status change.
  const statusTaskID = playhouse.taskID('Status transitions')
  expect(playhouse.cliFailure('task', 'move', statusTaskID, 'Unknown').code).toBe('invalid_argument')
  for (const status of ['In Progress', 'Blocked', 'Waiting Response', 'Review', 'Done', 'Backlog']) {
    const failure = playhouse.cliFailure('task', 'move', statusTaskID, status)
    expect(failure.status).toBe(2)
    expect(failure.code).toBe('invalid_argument')
  }
  expect(playhouse.cli('task', 'get', statusTaskID).status).toBe('Backlog')
  await expectTaskIn(page, 'Status transitions', 'Backlog')

  // A Blocked task: the turn asks an empty question.
  const blockedTaskID = playhouse.cli('task', 'create', '--title', 'Blocked layout', '--prompt', 'Fixture task description.', '--root', secondary).id
  const empty = playhouse.codexFixture('empty')
  expect(playhouse.cliFailureWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: empty }, 'conversation', 'send', blockedTaskID, '--message', 'Please ask your questions.').code)
    .toBe('operation_failed')
  expect(playhouse.cli('task', 'get', blockedTaskID).status).toBe('Blocked')

  // An In Progress task: a turn held open until released.
  const activeTaskID = playhouse.createTaskFixture('In Progress layout', { roots: [alternate] })
  const active = playhouse.codexFixture('progress-hold-release')
  const activeTurn = playhouse.startCLI({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: active }, 'conversation', 'send', activeTaskID, '--message', 'Work on this task.')
  await expect.poll(() => existsSync(`${active}.turn-active`), { timeout: 15_000 }).toBe(true)
  expect(playhouse.cli('task', 'get', activeTaskID).status).toBe('In Progress')

  // A Waiting Response task: a Plan mode question it waits on, sent from the composer.
  const waitingTaskID = playhouse.createTaskFixture('Waiting layout', { roots: [secondary] })
  await openTask(page, 'Waiting layout')
  await setPlanMode(page, true)
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type('Please share your plan.')
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await send.click()
  await expect(page.getByTestId('ai-question-form-title'), 'The Plan mode question holds the turn open.').toBeVisible({ timeout: 30_000 })
  await expect.poll(() => playhouse.cli('task', 'get', waitingTaskID).status, { timeout: 5_000 }).toBe('Waiting Response')
  await returnToBoard(page)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 5_000 })

  await expectTaskIn(page, 'Blocked layout', 'Blocked')
  await expectTaskIn(page, 'Status transitions', 'Backlog')
  await expectTaskIn(page, 'Waiting layout', 'Waiting Response')
  await expectTaskIn(page, 'In Progress layout', 'In Progress')
  await expect(page.getByTestId('column-heading-blocked')).toBeVisible()
  await expect(page.getByTestId('column-heading-waiting-response')).toBeVisible()
  await expect(page.getByTestId('blocked-waiting-indicator')).toBeVisible()
  const blockedColumn = page.getByTestId('column-blocked')
  const backlogColumn = page.getByTestId('column-backlog')
  const waitingColumn = page.getByTestId('column-waiting-response')
  const tint = await columnPurpleness(waitingColumn, viewport)
  for (const key of ['blocked', 'backlog', 'in-progress']) {
    const neutral = await columnPurpleness(page.getByTestId(`column-${key}`), viewport)
    expect(tint, `Only the Waiting Response column is washed purple, not ${key} (${tint} vs ${neutral}).`).toBeGreaterThan(neutral + 0.012)
  }
  expect((await box(blockedColumn)).y + (await box(blockedColumn)).height, 'Blocked should remain stacked above Backlog.').toBeLessThan((await box(backlogColumn)).y)
  expect((await box(waitingColumn)).y + (await box(waitingColumn)).height, 'Waiting Response should remain stacked above In Progress.').toBeLessThan((await box(inProgressColumn)).y)
  for (const top of [blockedColumn, waitingColumn]) expect((await box(top)).y).toBeGreaterThanOrEqual(area.y)
  // Lower backlog tasks are reached by scrolling the board; each column starts in view.
  for (const bottom of [backlogColumn, inProgressColumn, reviewColumn]) expect((await box(bottom)).y).toBeLessThan(area.y + area.height)
  expect((await box(inProgressColumn)).x + (await box(inProgressColumn)).width, 'Review should remain a separate column after the stacked pair.')
    .toBeLessThan((await box(reviewColumn)).x)
  await expect(page.getByTestId('column-heading-done'), 'Done tasks should remain outside the board columns.').toHaveCount(0)
  expect(playhouse.cli('task', 'get', activeTaskID).status).toBe('In Progress')
  await attachScreenshot(page, CASE, 'blocked-and-waiting-stacks-with-active-columns-and-review')

  await page.getByTestId(`task-card-${blockedTaskID}`).click({ button: 'right' })
  await expect(page.getByTestId('rename-task-menu-item'), 'Stacked columns should retain full task-card actions.').toBeVisible()
  await expect(page.getByTestId('delete-task-menu-item')).toBeVisible()
  await attachScreenshot(page, CASE, 'stacked-column-card-context-menu')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('rename-task-menu-item')).toBeHidden()

  // Answering without an explicit completed outcome leaves the task in Waiting Response.
  await openTask(page, 'Waiting layout')
  await expect(page.getByTestId('ai-question-form-title')).toBeVisible({ timeout: 5_000 })
  const blue = page.locator('[data-testid^="ai-question-option-"]').filter({ hasText: 'Blue' }).first()
  await expect(blue, 'The color question offers Blue.').toBeVisible({ timeout: 5_000 })
  await blue.scrollIntoViewIfNeeded()
  await blue.click()
  await expect(blue, 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  const token = page.getByTestId('ai-question-answer-token').locator('input')
  await expect(token).toBeVisible({ timeout: 5_000 })
  await token.click()
  await expect(token).toBeFocused({ timeout: 2_000 })
  await page.keyboard.type('fixture-secret')
  await page.getByTestId('submit-ai-answers-button').click()
  await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.'), 'The answered turn completes.').toBeAttached({ timeout: 10_000 })
  await expect.poll(() => playhouse.cli('task', 'get', waitingTaskID).status, { timeout: 15_000, message: 'The answered turn ends in Waiting Response.' }).toBe('Waiting Response')
  await returnToBoard(page)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, 'Waiting layout', 'Waiting Response')

  // This task exists for board layout, so it settles explicitly.
  expect(playhouse.cli('task', 'outcome', activeTaskID, 'waiting-response').outcome).toBe('waiting-response')
  writeFileSync(`${active}.turn-release`, 'Release the active turn.\n')
  const released = await activeTurn.finish(30_000)
  expect(released.status, `The In Progress fixture turn should complete: ${released.stdout} ${released.stderr}`).toBe(0)
  expect(released.response.ok).toBe(true)
  expect(playhouse.cli('task', 'get', activeTaskID).status).toBe('Waiting Response')
  await expectTaskIn(page, 'In Progress layout', 'Waiting Response')

  // Vertical scrolling reaches lower Backlog tasks; reversing at the edge moves at once.
  for (let index = 1; index <= 12; index++) playhouse.createTaskFixture(`Backlog scroll ${index}`, { roots: [primary] })
  const lowest = card(page, 'Backlog scroll 1')
  await expect(page.getByRole('button', { name: 'Backlog scroll 12', exact: true })).toBeVisible()
  const inView = async (locator: typeof viewport) => {
    const element = await locator.boundingBox(), visible = await box(viewport)
    return element != null && element.y >= visible.y && element.y + element.height <= visible.y + visible.height
  }
  expect(await inView(lowest), 'The final backlog task should begin below the board viewport.').toBe(false)
  await viewport.hover({ position: { x: 200, y: 200 } })
  for (let step = 0; step < 20 && !(await inView(lowest)); step++) await page.mouse.wheel(0, 300)
  await expect.poll(() => inView(lowest), { message: 'Vertical board scrolling should make lower backlog tasks reachable.' }).toBe(true)
  await page.mouse.wheel(0, 1200)
  await expect.poll(() => viewport.evaluate(element => element.scrollTop + element.clientHeight >= element.scrollHeight - 1)).toBe(true)
  const atEdge = (await box(lowest)).y
  await page.mouse.wheel(0, -120)
  await expect.poll(async () => (await box(lowest)).y, { message: 'The first reverse wheel input should move the board away from its edge.' })
    .toBeGreaterThan(atEdge + 4)

  // A sideways nudge followed by a new card leaves the columns clickable where they draw.
  const newest = card(page, 'Backlog scroll 12')
  for (let step = 0; step < 20 && !(await inView(newest)); step++) await page.mouse.wheel(0, -300)
  await expect.poll(() => inView(newest), { message: 'Scrolling up should return to the top of the backlog.' }).toBe(true)
  const drawnBacklogX = (await box(backlogColumn)).x
  expect(drawnBacklogX, 'The columns should sit right of the sidebar.').toBeGreaterThan(40)
  await page.mouse.wheel(-120, 0)
  await page.mouse.wheel(120, 0)
  playhouse.createTaskFixture('Backlog after nudge', { roots: [primary] })
  const nudged = card(page, 'Backlog after nudge')
  await expect.poll(() => inView(nudged), { message: 'The new backlog card should appear at the top of the column.' }).toBe(true)
  await expect.poll(async () => Math.abs((await box(backlogColumn)).x - drawnBacklogX), { timeout: 3_000 }).toBeLessThanOrEqual(4)
  await attachScreenshot(page, CASE, 'board-after-sideways-nudge-and-new-card')
  const nudgedBox = await box(nudged)
  await page.mouse.click(drawnBacklogX + (nudgedBox.x + nudgedBox.width - (await box(backlogColumn)).x) - 12, nudgedBox.y + nudgedBox.height / 2)
  await expect(page.getByTestId('task-view-title'), 'Clicking the card where it draws should open the task.').toBeVisible({ timeout: 10_000 })
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible()

  // The board's scroller: hidden until the pointer is over the board, subdued while it rests
  // there, opaque while its knob is held, subdued again once released.
  const scroller = viewport.locator('xpath=..').locator('.track.v')
  const opacity = () => scroller.evaluate(element => Number(getComputedStyle(element).opacity))
  await page.getByTestId('board-title').hover()
  await expect.poll(opacity, { message: 'The board scroller is hidden while the pointer is elsewhere.' }).toBeLessThan(0.05)
  await viewport.hover({ position: { x: 300, y: 300 } })
  await expect.poll(opacity, { message: 'Hovering the board shows its scroller, subdued.' }).toBeGreaterThan(0.3)
  const hovered = await opacity()
  expect(hovered).toBeLessThan(0.7)
  const knob = scroller.locator('.knob')
  const knobBox = (await knob.boundingBox())!
  await page.mouse.move(knobBox.x + knobBox.width / 2, knobBox.y + knobBox.height / 2)
  await page.mouse.down()
  await page.mouse.move(knobBox.x + knobBox.width / 2, knobBox.y + knobBox.height / 2 + 40, { steps: 5 })
  await expect.poll(opacity, { message: 'A held knob should be clearly more opaque than the same knob hovered.' }).toBeGreaterThan(hovered * 1.5)
  await attachScreenshot(page, CASE, 'board-scroller-knob-held')
  await page.mouse.up()
  await expect.poll(opacity, { message: 'Releasing the knob should return it to the subdued opacity.' }).toBeLessThan(0.7)
  await page.getByTestId('board-title').hover()
  await expect.poll(opacity, { message: 'The scroller hides again once the pointer leaves the board.' }).toBeLessThan(0.05)

  // The Backlog's Add button opens a new task conversation.
  await viewport.hover({ position: { x: 300, y: 300 } })
  await viewport.evaluate(element => { element.scrollTop = 0 })
  const tasksBeforeAdd = playhouse.tasks().map(task => task.id)
  await page.getByTestId('add-backlog-task-button').click()
  await expect(page.getByTestId('empty-conversation'), 'The Backlog\'s Add button should open a new task conversation.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => playhouse.tasks().filter(task => !tasksBeforeAdd.includes(task.id)).map(task => task.status),
    { timeout: 10_000, message: 'The Add button persists one new Backlog task for the conversation it opens.' }).toEqual(['Backlog'])
})
