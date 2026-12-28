import { existsSync, readFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { openTask, scrollView } from './support/transcript'
import { frame, scrollTranscriptUntilExists } from './support/transcript-history'
import { transcriptContains, transcriptMessage, waitForStableFrame } from './support/transcript-live'
import { noTurnIsRunning } from './support/transcript-tools'
import { useDefaultParent } from './support/panels'
import { sendFromComposer } from './support/turns'

/**
 * The task agent's todos beside its conversation (TaskTodosOverlay).
 *
 * Turns are sent from the composer, and the held one is steered with Command-Return, as the native
 * case does. The checkmark's centring is measured on the marker's box rather than sampled from a
 * bitmap.
 */

const CASE = 'test_task_todos_float_beside_the_conversation'
const todoTag = '<playhouse-todo-state>'

// case-contract: test_task_todos_float_beside_the_conversation | A task's agent keeps todos, checkpoints of its work, with `task todo`: Playhouse's task instructions (the same text Claude and Codex get) tell it to break multi-step work into small todos, work them one at a time, complete each when done, cancel unneeded ones, list them before finishing and skip them for small work, and once they use todos to keep at least one open while still working, unset a todo they go back to instead of leaving everything checked, add one for new work before completing the last open one and complete the last only when the work is finished, just before reporting the outcome, expect task outcome completed to be rejected while any todo is pending or in progress, start a todo (mark it in progress) when they begin it and unset one they set aside unfinished, giving the add, start, complete, cancel, unset and list commands. A Claude agent following them adds three todos in one call, completes the first and cancels the second, and those commands show in the conversation history as timeline tool rows like any other call, while the text written before and after them still reads as one answer. `task todo add` numbers new todos after the last one (1, 2, 3…), several per call; complete and cancel set a todo's status in place (completed, cancelled), start marks a todo in progress in place until it is completed, cancelled or unset (starting a completed one moves it to the bottom, in progress), and unset makes a completed or cancelled todo pending again and moves it to the bottom of the list with its number (an in-progress one turns pending in place and a pending one stays put), a leading # being accepted; each answers with every todo, and `task todo list` and `task get` list them in order across fresh CLI reads. A blank or overlong title, more todos than a task holds (50), a todo number the task lacks or that isn't a number, a missing --title and an unknown task are rejected without changing the todos, the old `task todo reopen` is refused as undeclared, and a Done task's todos can't change. In the window, the task's conversation shows its todos as a bare, spaced list with no panel or header floating at the transcript's leading edge, centered on its height, counting done ones (completed or cancelled) against all, each row valued by its status with cancelled ones crossed out and an in-progress one's circle a spinner, and the transcript's messages make room for it instead of running under it; it stays in place while the transcript scrolls and follows todo changes the CLI makes while the task is open, showing an unset todo pending at the bottom, a started todo in progress, an unset in-progress todo pending again in place, and an in-progress todo checked once completed, and orders done todos above the rest (pending or in progress), each in list order, so a todo cancelled below pending ones moves up above them. It shows at most 12 todos: past that, done todos (never in-progress ones) drop off the top, only as many as needed, so no undone todo drops while a done one shows, and an "N more" count below the last one shown counts the rest, so completing the top todos reveals the bottom ones until none wait. It is still there after a relaunch, and a task with no todos shows no list. Board turns receive a hidden snapshot of the current todo IDs, titles and statuses. A turn without todos, a standalone chat turn and an active steer have no snapshot. An optimized queued follow-up gets the updated status and no earlier snapshot in its seed. The transcript shows the actual messages, and long lists summarize completed and cancelled todos by count while keeping the open rows.
test('test_task_todos_float_beside_the_conversation', async ({ playhouse }) => {
  test.setTimeout(420_000) // Six Claude turns, a relaunch and a dozen todo states.
  const executable = playhouse.claudeFixture('claude-fixture-ui-todos')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  useDefaultParent(playhouse)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  const historyPath = executable + '.history'
  function input(ending: string): string | undefined {
    if (!existsSync(historyPath)) return undefined
    let turns: any[] = []
    try { turns = JSON.parse(readFileSync(historyPath, 'utf8')).turns ?? [] } catch {}
    return turns.map(turn => turn.userText).filter((text): text is string => typeof text === 'string').reverse().find(text => text.endsWith(ending))
  }
  const title = 'Todo checkpoints'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--provider', 'claude').id
  await openTask(page, title)
  const card = () => page.getByTestId('conversation-todos')
  const row = (number: number) => page.getByTestId(`conversation-todo-${number}`)
  await expect(page.getByTestId('message-composer'), 'The composer should accept a message.').toBeVisible({ timeout: 15_000 })
  await expect(card(), 'A task with no todos shows no todo list.').toHaveCount(0)

  // The window's Stop is gone too, so the next message starts a turn rather than steering this one.
  const settled = async () => noTurnIsRunning(playhouse) && (await page.getByTestId('pause-response-button').count()) === 0
  async function send(text: string) {
    await sendFromComposer(page, text)
    await expect.poll(async () => input(text) !== undefined && await settled(), {
      timeout: 30_000, message: `The Claude turn "${text}" should run and finish.`
    }).toBe(true)
  }
  // A row reads as "<status>: <title>"; the list counts the done ones.
  const statuses: Record<string, string> = { 'To do': 'pending', 'In progress': 'in_progress', Completed: 'completed', Cancelled: 'cancelled' }
  async function rowStatus(number: number): Promise<string | undefined> {
    if (!(await row(number).count())) return undefined
    const label = (await row(number).getAttribute('aria-label')) ?? ''
    return statuses[label.split(': ')[0]]
  }
  const label = async (number: number) => (await row(number).getAttribute('aria-label')) ?? ''
  async function counts(done: number, total: number) {
    return (await card().count()) > 0 && (await card().getAttribute('aria-label')) === `Todos, ${done} of ${total} done`
  }
  const box = async (number: number) => (await row(number).boundingBox())!
  const cardBox = async () => (await card().boundingBox())!

  // The agent adds three todos, completes the first and crosses out the second.
  await send('Keep todo checkpoints for this work.')
  expect(input('Keep todo checkpoints for this work.')!.includes(todoTag)).toBe(false)
  await expect.poll(() => counts(2, 3), { timeout: 15_000, message: 'The agent\'s todos float beside the conversation.' }).toBe(true)
  expect([await rowStatus(1), await rowStatus(2), await rowStatus(3)]).toEqual(['completed', 'cancelled', 'pending'])
  expect(await label(2)).toBe('Cancelled: Rewrite the parser')
  const transcript = scrollView(page)
  const transcriptBox = (await transcript.boundingBox())!
  let listBox = await cardBox()
  expect(listBox.x - transcriptBox.x, "The list sits at the transcript's leading edge.").toBeLessThan(40)
  expect(Math.abs(listBox.y + listBox.height / 2 - (transcriptBox.y + transcriptBox.height / 2)), "The list is centered on the transcript's height.").toBeLessThan(40)
  const firstReply = page.locator('[data-testid^="assistant-message-"]').first()
  const firstPrompt = page.locator('[data-testid^="user-message-"]').first()
  await expect(firstReply).toBeAttached({ timeout: 5_000 })
  expect(await waitForStableFrame(firstReply) && await waitForStableFrame(card())).toBe(true)
  listBox = await cardBox()
  expect((await firstReply.boundingBox())!.x, "The agent's reply starts right of the list, not under it.").toBeGreaterThanOrEqual(listBox.x + listBox.width)
  expect((await firstPrompt.boundingBox())!.x, 'The prompt starts right of the list, not under it.').toBeGreaterThanOrEqual(listBox.x + listBox.width)
  // The list and its first row are read in one frame: the list re-centers whenever the composer
  // changes height (the settled turn's suggested prompt), which would shift two separate reads.
  const first = await card().evaluate(list => {
    const frame = list.getBoundingClientRect(), row = list.querySelector('[data-testid="conversation-todo-1"]')!.getBoundingClientRect()
    return { dx: row.x - frame.x, dy: row.y - frame.y }
  })
  expect(Math.abs(first.dy), 'The first todo starts the list: no title or panel above it.').toBeLessThanOrEqual(2)
  expect(Math.abs(first.dx), "The todos start at the list's edge: no panel around them.").toBeLessThanOrEqual(2)
  await attachScreenshot(page, CASE, "The agent's todos float beside the conversation")
  await attachElementScreenshot(card(), CASE, 'Todos: one completed, one crossed out, one pending')

  // A standalone chat turn carries no todo snapshot.
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const chatID: string = playhouse.cli('chat', 'open').id
  const chatText = 'Say hello in the chat.'
  playhouse.cli('conversation', 'send', chatID, '--message', chatText)
  expect(input(chatText)!.includes(todoTag)).toBe(false)

  playhouse.cli('conversation', 'context-mode', taskID, 'set', 'optimized')
  const heldText = 'Hold for a steer during the todo check.'
  const queuedText = 'Check the current todo status.'
  await sendFromComposer(page, heldText)
  await expect.poll(() => existsSync(executable + '.steer-ready'), { timeout: 30_000 }).toBe(true)
  playhouse.cli('conversation', 'queue', taskID, '--message', queuedText)
  playhouse.cli('task', 'todo', 'start', taskID, '3')
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The held message has left the composer.').toHaveText('', { timeout: 5_000 })
  await composer.click()
  await page.keyboard.type('Keep going.')
  await expect(composer).toHaveText('Keep going.', { timeout: 5_000 })
  await page.keyboard.press(`${process.platform === 'darwin' ? 'Meta' : 'Control'}+Enter`)
  await expect.poll(async () => input(queuedText) !== undefined && await settled(), { timeout: 45_000 }).toBe(true)
  const heldInput = input(heldText)!
  for (const line of ['#1 [completed] "Read the fixture"', '#2 [cancelled] "Rewrite the parser"', '#3 [pending] "Run the checks"']) {
    expect(heldInput.includes(line)).toBe(true)
  }
  const parts = input(queuedText)!.split('</playhouse-handoff-context>')
  expect(parts.length).toBe(2)
  expect(parts[0].includes(todoTag)).toBe(false)
  expect(parts[1].includes('#3 [in_progress] "Run the checks"')).toBe(true)
  for (const text of [heldText, 'Keep going.', 'STEERED: Keep going.', queuedText]) {
    expect(await revealMessage(page, text), `The transcript shows exactly ${text}`).toBe(true)
  }
  expect(await transcriptContains(page, todoTag), 'The todo state stays out of message bubbles.').toBe(false)
  expect(await revealMessage(page, queuedText)).toBe(true)
  await attachScreenshot(page, CASE, 'Queued follow-up with the updated todo beside the transcript')
  playhouse.cli('task', 'todo', 'unset', taskID, '3')
  playhouse.cli('conversation', 'context-mode', taskID, 'set', 'full')
  for (let turn = 2; turn <= 5; turn++) await send(`long history turn ${turn}`)

  // The list stays put while the transcript scrolls under it.
  const lastReply = page.locator('[data-testid^="assistant-message-"]').last()
  await expect.poll(() => waitForStableFrame(lastReply, 2_000), { timeout: 20_000, message: "The long turns' last reply settles." }).toBe(true)
  // The settled turn's suggested prompt joins the composer and shortens the transcript the list
  // is centered on, so the resting place is measured once it shows.
  await expect(page.getByTestId('prompt-suggestion-chip'), 'The settled turn offers its suggested prompt.').toBeVisible({ timeout: 20_000 })
  expect(await waitForStableFrame(card())).toBe(true)
  const pinned = await cardBox()
  await transcript.evaluate(element => { element.scrollTop = element.scrollHeight })
  const scrolledFrom = await transcript.evaluate(element => element.scrollTop)
  for (let step = 0; step < 6; step++) {
    await page.mouse.move(transcriptBox.x + transcriptBox.width / 2, transcriptBox.y + transcriptBox.height / 2)
    await page.mouse.wheel(0, -120)
    await page.waitForTimeout(50)
  }
  await expect.poll(() => transcript.evaluate(element => element.scrollTop), { timeout: 5_000, message: 'The transcript scrolls.' }).toBeLessThan(scrolledFrom - 200)
  expect(await waitForStableFrame(card())).toBe(true)
  expect(await cardBox(), "The todo list doesn't move with the transcript.").toEqual(pinned)
  await attachScreenshot(page, CASE, 'The todo list stays in place over a scrolled transcript')

  // It follows todo changes the CLI makes while the task is open.
  playhouse.cli('task', 'todo', 'add', taskID, '--title', 'Ship it')
  playhouse.cli('task', 'todo', 'unset', taskID, '2')
  await expect.poll(async () => await counts(1, 4) && await rowStatus(4) === 'pending' && await rowStatus(2) === 'pending', {
    timeout: 10_000, message: 'The list follows todos changed while the task is open.'
  }).toBe(true)
  // An unset todo is pending again at the bottom of the list, below the one added after it.
  expect(await waitForStableFrame(card())).toBe(true)
  expect(await label(2)).toBe('To do: Rewrite the parser')
  const below = async (lower: number, upper: number) => (await box(lower)).y > (await box(upper)).y + (await box(upper)).height
  expect(await below(2, 4), 'The unset todo moves to the bottom.').toBe(true)
  expect(await below(4, 3)).toBe(true)
  const unset = await box(2), whole = await cardBox()
  expect(Math.abs(unset.y + unset.height - (whole.y + whole.height)), "The unset todo is the list's last row.").toBeLessThanOrEqual(2)
  await attachElementScreenshot(card(), CASE, 'The unset todo is pending again at the bottom of the list')
  playhouse.cli('task', 'todo', 'cancel', taskID, '2')
  await expect.poll(async () => await counts(2, 4) && await rowStatus(2) === 'cancelled', { timeout: 10_000 }).toBe(true)
  // Done todos sit above pending ones: the cancelled todo moves up from the bottom, below todo 1.
  expect(await waitForStableFrame(card())).toBe(true)
  expect(await below(2, 1)).toBe(true)
  expect(await below(3, 2), 'The cancelled todo moves above the pending ones.').toBe(true)
  expect(await below(4, 3)).toBe(true)
  await attachElementScreenshot(card(), CASE, 'Done todos sit above the pending ones')

  // Starting a todo turns its circle into a spinner until it is unset or completed; an
  // in-progress todo isn't done and stays in place.
  playhouse.cli('task', 'todo', 'start', taskID, '4')
  await expect.poll(async () => await counts(2, 4) && await rowStatus(4) === 'in_progress', { timeout: 10_000, message: 'The started todo shows in progress.' }).toBe(true)
  expect(await label(4)).toBe('In progress: Ship it')
  await expect(row(4).locator('[data-atom="Spinner"]'), "The started todo's circle is a spinner.").toHaveCount(1)
  expect(await waitForStableFrame(card())).toBe(true)
  expect(await below(3, 2)).toBe(true)
  expect(await below(4, 3), 'The in-progress todo stays below the done ones.').toBe(true)
  await attachScreenshot(page, CASE, 'A started todo shows a spinner in place of its circle')
  await attachElementScreenshot(card(), CASE, "The started todo's circle is a spinner")
  playhouse.cli('task', 'todo', 'unset', taskID, '4')
  await expect.poll(async () => await counts(2, 4) && await rowStatus(4) === 'pending', { timeout: 10_000, message: 'Unsetting it shows its circle again.' }).toBe(true)
  expect(await waitForStableFrame(card())).toBe(true)
  expect(await below(4, 3), 'The unset todo stays in place.').toBe(true)
  expect(await below(3, 2), 'The cancelled todo stays above the undone ones.').toBe(true)
  await attachElementScreenshot(card(), CASE, 'Unsetting the in-progress todo shows its empty circle again')
  // Todo 3 stays in progress until the 12-todo window below completes it.
  playhouse.cli('task', 'todo', 'start', taskID, '3')
  await expect.poll(async () => await counts(2, 4) && await rowStatus(3) === 'in_progress', { timeout: 10_000 }).toBe(true)

  await expect(page.getByTestId('conversation-todos-toggle'), 'The list has no header to fold it.').toHaveCount(0)

  // Past 12 todos it shows the first 12 it has room for and counts the rest below them.
  const more = async () => (await page.getByTestId('conversation-todos-more').count()) ? await page.getByTestId('conversation-todos-more').textContent() : undefined
  async function shows(from: number, to: number) {
    for (let number = 1; number <= 16; number++) {
      if (((await rowStatus(number)) !== undefined) !== (number >= from && number <= to)) return false
    }
    return true
  }
  const wrappedTitle = 'Review the completed work and verify the results before sharing the final report'
  playhouse.cli('task', 'todo', 'add', taskID, '--title', wrappedTitle, ...Array.from({ length: 11 }, (_, index) => ['--title', `Step ${index + 6}`]).flat())
  await send('long history turn 6')
  const summary = input('long history turn 6')!
  expect(summary.includes('Completed: 1. Cancelled: 1.')).toBe(true)
  expect(summary.includes('#16 [pending] "Step 16"')).toBe(true)
  expect(summary.includes('[completed]')).toBe(false)
  expect(summary.includes('[cancelled]')).toBe(false)
  await expect.poll(async () => await counts(2, 16) && await shows(3, 14) && await more() === '2 more', {
    timeout: 10_000, message: 'Done todos 1 and 2 make room, todos 3 to 14 show and 2 more wait below.'
  }).toBe(true)
  expect(await rowStatus(3), "An in-progress todo doesn't drop off the top like a done one.").toBe('in_progress')
  expect(await waitForStableFrame(card())).toBe(true)
  const moreBox = (await page.getByTestId('conversation-todos-more').boundingBox())!
  const last = await box(14)
  expect(moreBox.y, 'The count sits below the last todo shown.').toBeGreaterThan(last.y + last.height)
  const previous = await box(13)
  expect(last.y - (previous.y + previous.height), 'The todos have room between them.').toBeGreaterThanOrEqual(14)
  await attachScreenshot(page, CASE, 'Twelve todos float beside the conversation with two more below')
  await attachElementScreenshot(card(), CASE, 'Twelve todos show and two more wait below')

  // Finishing the top todos reveals the bottom ones.
  playhouse.cli('task', 'todo', 'complete', taskID, '3')
  await expect.poll(async () => await counts(3, 16) && await shows(4, 15) && await more() === '1 more', {
    timeout: 10_000, message: 'Completing the in-progress todo 3 checks it, and it makes room for todo 15.'
  }).toBe(true)
  await attachElementScreenshot(card(), CASE, 'Completing the top todo reveals the next one below')
  playhouse.cli('task', 'todo', 'complete', taskID, '4')
  await expect.poll(async () => await counts(4, 16) && await shows(5, 16) && await more() === undefined, {
    timeout: 10_000, message: 'Completing todo 4 reveals the last todo.'
  }).toBe(true)
  await attachElementScreenshot(card(), CASE, 'Every remaining todo shows once the top ones are done')

  // The todos are still there after a relaunch.
  await app.close()
  app = await playhouse.launch()
  page = await app.firstWindow()
  await openTask(page, title)
  await expect.poll(async () => await counts(4, 16) && await shows(5, 16), { timeout: 15_000, message: 'The todos persist across a relaunch.' }).toBe(true)
  expect(await rowStatus(5)).toBe('pending')
  await attachScreenshot(page, CASE, 'The todos after a relaunch')

  // A todo started after the relaunch spins until it is completed, then shows its check.
  playhouse.cli('task', 'todo', 'start', taskID, '5')
  await expect.poll(async () => await counts(4, 16) && await rowStatus(5) === 'in_progress', { timeout: 10_000, message: 'Todo 5 shows in progress.' }).toBe(true)
  playhouse.cli('task', 'todo', 'complete', taskID, '5')
  await expect.poll(async () => await counts(5, 16) && await shows(5, 16) && await rowStatus(5) === 'completed', {
    timeout: 10_000, message: 'Completing the in-progress todo checks it in place.'
  }).toBe(true)
  expect(await label(5)).toBe(`Completed: ${wrappedTitle}`)
  expect(await waitForStableFrame(card())).toBe(true)
  expect((await box(5)).height, 'The completed title wraps.').toBeGreaterThan((await box(6)).height)
  // The white disc is the row's first 14 points, centred on the wrapped title.
  const disc = (await frame(row(5).getByTestId('conversation-todo-check')))!
  const wrapped = await box(5)
  expect(Math.abs(disc.y + disc.height / 2 - (wrapped.y + wrapped.height / 2)), 'The checkmark is centered on the wrapped title.').toBeLessThanOrEqual(2)
  expect(disc.width).toBeCloseTo(14, 0)
  await attachScreenshot(page, CASE, 'Completed checkmark centered on a wrapped todo title')
  await attachElementScreenshot(card(), CASE, 'Centered checkmark in the todo list')
})

/** revealOptimizedTranscriptMessage: scrolls the virtualized transcript until the message with this exact text shows. */
async function revealMessage(page: Page, text: string): Promise<boolean> {
  return scrollTranscriptUntilExists(page, transcriptMessage(page, text))
}
