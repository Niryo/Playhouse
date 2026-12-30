import { writeFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask } from './support/transcript'
import { useOpenCodeFixture } from './support/transcript-opencode'

/**
 * A usage limit's automatic continue (PlayhouseUITests+Cases37): the Blocked header says when the
 * task continues, the draft typed meanwhile stays in the composer, and the tick's continue shows as
 * an automatic message from Playhouse. As the native cases do, the draft is typed into the composer,
 * which saves it as the task's unsent prompt as it changes, and the limited turns are sent with the CLI.
 */

const continueMessage = 'Playhouse: the usage limit has reset. Continue the task from where you stopped.'
const usageLimitDraft = 'My own draft, typed while the task waited.'

type TaskRecord = Record<string, any> & { status: string; statusMessage?: string; limitContinueAt?: string; savedPrompt?: string }
const record = (playhouse: Playhouse, id: string) => playhouse.cli<TaskRecord>('task', 'get', id)
/** scheduleISO: seconds, no fraction. */
const iso = (date: Date) => date.toISOString().replace(/\.\d{3}Z$/, 'Z')
const tick = (playhouse: Playhouse, environment: NodeJS.ProcessEnv, now: Date) =>
  playhouse.cliWith<{ continued?: string[]; skipped?: string[] }>(environment, 'schedule', 'tick', '--now', iso(now))

/** The daemon's local clock: the profile's time zone. */
const zone = (playhouse: Playhouse) => playhouse.env.TZ || 'UTC'
const dayKey = (date: Date, timeZone: string) => new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(date)

/** usageLimitStatus: the Blocked status line for a continue at `continueAt`, in the daemon's local clock. */
function usageLimitStatus(playhouse: Playhouse, continueAt: Date): string {
  const timeZone = zone(playhouse)
  const time = new Intl.DateTimeFormat('en-GB', { timeZone, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(continueAt)
  const now = new Date()
  let when: string
  if (dayKey(continueAt, timeZone) === dayKey(now, timeZone)) when = `at ${time}`
  else if (dayKey(continueAt, timeZone) === dayKey(new Date(now.getTime() + 86_400_000), timeZone)) when = `tomorrow at ${time}`
  else {
    const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone, weekday: 'short', day: 'numeric', month: 'short' })
      .formatToParts(continueAt).map(part => [part.type, part.value]))
    when = `on ${parts.weekday} ${parts.day} ${parts.month} at ${time}`
  }
  return `Usage limit reached. Continues automatically ${when}.`
}

/** automaticPlayhouseMessage: the automatic message bubble with `text`. */
const automaticMessage = (page: Page, text: string) => page.locator(`[data-testid^="playhouse-message-"][aria-label="${text.replace(/"/g, '\\"')}"]`).first()

const statusLine = (page: Page) => page.getByTestId('task-status-message')
const composerOf = (page: Page) => page.getByTestId('message-composer')
/** The composer's text (its value): the editor's whole document, which CodeMirror keeps as its accessibility value. */
const composerText = async (page: Page) => (await composerOf(page).getAttribute('data-accessibility-value')) ?? ''

/** replaceComposerText: clicks into the composer and replaces its text by typing. */
async function replaceComposerText(page: Page, text: string) {
  const composer = composerOf(page)
  await expect(composer, 'The task shows its composer.').toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type(text)
}
const statusText = async (page: Page) => (await statusLine(page).count()) ? ((await statusLine(page).textContent()) ?? '').trim() : ''

/**
 * assertUsageLimitContinuesInWindow: the usage limit blocks the task with a continue, the window's
 * header says when, the typed draft stays, and the due tick's continue appears as Playhouse's
 * automatic message while the draft is still in the composer.
 */
async function expectContinuesInWindow(playhouse: Playhouse, page: Page, caseID: string, taskID: string, title: string,
  environment: NodeJS.ProcessEnv, sendLimited: () => void, expectedContinueAt?: Date) {
  sendLimited()
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 30_000, message: 'The usage limit blocks the task.' }).toBe('Blocked')
  const blocked = record(playhouse, taskID)
  expect(blocked.limitContinueAt, 'The task holds its automatic continue.').toBeTruthy()
  const continueAt = new Date(blocked.limitContinueAt!)
  if (expectedContinueAt) {
    expect(Math.abs(continueAt.getTime() - expectedContinueAt.getTime()), 'The continue is a minute after the reset of the window that blocks.').toBeLessThanOrEqual(1_000)
  }
  expect(blocked.schedule, 'The continue is not a schedule the user set.').toBeFalsy()

  await openTask(page, title)
  const expectedStatus = usageLimitStatus(playhouse, continueAt)
  expect(blocked.statusMessage, 'The status line says a minute after the reset, in the local clock.').toBe(expectedStatus)
  await expect.poll(() => statusText(page), { timeout: 15_000, message: `The Blocked header says when the task continues: ${expectedStatus}` }).toBe(expectedStatus)
  await replaceComposerText(page, usageLimitDraft)
  await expect.poll(() => record(playhouse, taskID).savedPrompt, { timeout: 10_000, message: 'The typed draft is saved.' }).toBe(usageLimitDraft)
  expect(await page.getByTestId('schedule-task-button').getAttribute('data-accessibility-value'), "The continue doesn't show as the composer's schedule.").toBe('Off')
  await attachScreenshot(page, caseID, 'blocked-by-the-usage-limit-with-the-time-it-continues-and-the-users-draft')
  await attachElementScreenshot(statusLine(page), caseID, 'status-line-with-the-automatic-continue-time')

  const early = tick(playhouse, environment, new Date(continueAt.getTime() - 600_000))
  expect(early.continued ?? [], 'Nothing continues before the limit resets.').toHaveLength(0)
  const due = tick(playhouse, environment, new Date(continueAt.getTime() + 120_000))
  expect(due.continued, 'The due continue fires.').toEqual([taskID])

  const automatic = automaticMessage(page, continueMessage)
  await expect(automatic, 'The conversation shows the continue as an automatic message.').toBeAttached({ timeout: 30_000 })
  const messageID = ((await automatic.getAttribute('data-testid')) ?? '').slice('playhouse-message-'.length)
  // The row is drawn again as the transcript reloads around the new turn, so its label is waited for.
  await expect(page.getByTestId(`playhouse-message-label-${messageID}`), "The continue's own bubble is labeled as sent by Playhouse.")
    .toContainText('Automatic message from Playhouse', { timeout: 5_000 })
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 60_000, message: 'The continued turn finishes.' })
    .toMatch(/^(Review|Waiting Response)$/)
  await expect.poll(() => composerText(page), { timeout: 5_000, message: 'The draft is still in the composer.' }).toBe(usageLimitDraft)
  const continued = record(playhouse, taskID)
  expect(continued.savedPrompt).toBe(usageLimitDraft)
  expect(continued.limitContinueAt, 'Firing clears the continue.').toBeFalsy()
  const later = tick(playhouse, environment, new Date(continueAt.getTime() + 600_000))
  expect(later.continued ?? [], 'A later tick sends nothing more.').toHaveLength(0)
  await attachScreenshot(page, caseID, 'the-automatic-continue-ran-with-the-draft-still-in-the-composer')
  await attachElementScreenshot(automatic, caseID, 'automatic-continue-message-from-playhouse')
}

/** The task a usage limit case works on, with its prompt cleared, as the native cases create it. */
function createTask(playhouse: Playhouse, title: string, provider: string): string {
  const id = playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), '--provider', provider).id
  playhouse.cli('task', 'draft', id, '--text', '')
  return id
}

/** A rejection by the 5-hour session window while the weekly window, which resets later, still has capacity. */
const claudeSessionLimitInfo = (sessionResetsAt: number, weeklyResetsAt: number) => ({
  status: 'rejected', rateLimitType: 'five_hour', resetsAt: sessionResetsAt, utilization: 1.0,
  unifiedWindows: {
    five_hour: { utilization: 1.0, resetsAt: sessionResetsAt, status: 'rejected', surpassedThreshold: 1 },
    seven_day: { utilization: 0.62, resetsAt: weeklyResetsAt, status: 'allowed_warning', surpassedThreshold: 0.5 }
  }
})

/** A send the usage limit stops: the CLI exits 1. */
function sendLimited(playhouse: Playhouse, environment: NodeJS.ProcessEnv, taskID: string, message: string) {
  expect(playhouse.cliFailureWith(environment, 'conversation', 'send', taskID, '--message', message).status).toBe(1)
}

const CLAUDE = 'test_claude_usage_limit_auto_continues'
// case-contract: test_claude_usage_limit_auto_continues | A Claude turn that Claude Code rejects for the plan's usage limit (a rejected rate_limit_event naming the 5-hour session window as the limiting one, whose per-window breakdown also shows a weekly window with capacity that resets days later, then an error result) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the blocking session window's reset, not the weekly window's, shown as limitContinueAt in task get. It is not a user schedule: schedule list leaves it out and the task has no schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the same session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
test('test_claude_usage_limit_auto_continues', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-usage-limit')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME = '1'
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Claude usage limit'
  const taskID = createTask(playhouse, title, 'claude')
  // The 5-hour session window blocks; the weekly one, which resets days later, still has capacity.
  const sessionResetsAt = Math.floor(Date.now() / 1000) + 7200
  const weeklyResetsAt = sessionResetsAt + 6 * 86_400
  await expectContinuesInWindow(playhouse, page, CLAUDE, taskID, title, {}, () => {
    // No limit phrase in the result: only the rejected rate_limit_event marks it a usage limit.
    writeFileSync(executable + '.usage-limit', JSON.stringify({
      resetsAt: sessionResetsAt, result: "Claude Code couldn't complete the request.",
      rateLimitInfo: claudeSessionLimitInfo(sessionResetsAt, weeklyResetsAt)
    }))
    sendLimited(playhouse, {}, taskID, 'Refactor the parser.')
    expect(JSON.stringify(playhouse.cli('schedule', 'list')), 'Schedule list leaves the continue out.').not.toContain(taskID)
  }, new Date((sessionResetsAt + 60) * 1000))
  expect(playhouse.claudePrompts(executable).some(prompt => prompt.includes(continueMessage)), 'The continue reaches Claude.').toBe(true)
})

const CODEX = 'test_codex_usage_limit_auto_continues'
// case-contract: test_codex_usage_limit_auto_continues | A Codex turn that stops on the plan's usage limit (a non-retried error notification and a failed turn/completed carrying codexErrorInfo usageLimitExceeded, whose message says "try again at" a clock time) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after that time, read from the message. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message on the task's Codex thread, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. A continue whose turn can't start (Codex is gone when it fires) leaves the task Blocked saying the automatic continue couldn't start, with no continue pending and the draft untouched. A turn the limit stops while no daemon follows it is blocked, with a continue a minute after the reset, by the daemon that reattaches to it. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer, and after a continue that can't start the header says so.
test('test_codex_usage_limit_auto_continues', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('ui-usage-limit-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Codex usage limit'
  const taskID = createTask(playhouse, title, 'codex')
  // "try again at" a clock time in the daemon's local clock, two hours from now.
  const clock = (date: Date) => new Intl.DateTimeFormat('en-US', { timeZone: zone(playhouse), hour: 'numeric', minute: '2-digit', hour12: true }).format(date)
  await expectContinuesInWindow(playhouse, page, CODEX, taskID, title, {}, () => {
    // No limit phrase in the message: only codexErrorInfo marks it a usage limit.
    writeFileSync(executable + '.usage-limit', `Upgrade to Pro or try again at ${clock(new Date(Date.now() + 7_200_000))}.`)
    sendLimited(playhouse, {}, taskID, 'Refactor the parser.')
  })

  // A continue whose turn can't start (Codex is gone when it fires) says so in the header.
  writeFileSync(executable + '.usage-limit', 'Upgrade to Pro or try again at 11:59 PM.')
  sendLimited(playhouse, {}, taskID, 'Keep going.')
  const pending = record(playhouse, taskID).limitContinueAt
  expect(pending).toBeTruthy()
  const continueAt = new Date(pending!)
  await expect.poll(() => statusText(page), { timeout: 15_000 }).toBe(usageLimitStatus(playhouse, continueAt))
  const fired = tick(playhouse, { PLAYHOUSE_E2E_CODEX_EXECUTABLE: 'none' }, new Date(continueAt.getTime() + 120_000))
  expect(fired.continued).toEqual([taskID])
  await expect.poll(() => statusText(page), { timeout: 30_000, message: 'The header stops promising a continue that couldn\'t start.' })
    .toMatch(/^Usage limit reached\. The automatic continue couldn't start: /)
  const failed = record(playhouse, taskID)
  expect(failed.status).toBe('Blocked')
  expect(failed.limitContinueAt, 'No continue is pending after it failed.').toBeFalsy()
  expect(failed.savedPrompt, 'The draft is untouched.').toBe(usageLimitDraft)
  await expect.poll(() => composerText(page), { timeout: 5_000, message: 'The draft is still in the composer.' }).toBe(usageLimitDraft)
  await attachElementScreenshot(statusLine(page), CODEX, 'status-line-after-an-automatic-continue-couldnt-start')
})

const OPENCODE = 'test_opencode_usage_limit_auto_continues'
// case-contract: test_opencode_usage_limit_auto_continues | An OpenCode turn whose model request fails with a 429 rate limit (session.execution.failed with a Retry-After header of two hours) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the header's reset. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the task's OpenCode session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
test('test_opencode_usage_limit_auto_continues', async ({ playhouse }) => {
  test.setTimeout(180_000)
  useOpenCodeFixture(playhouse, 'opencode-fixture-ui-usage-limit')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'OpenCode usage limit'
  const taskID = createTask(playhouse, title, 'opencode')
  await expectContinuesInWindow(playhouse, page, OPENCODE, taskID, title, {}, () => {
    sendLimited(playhouse, {}, taskID, '[[usage-limit]] Refactor the parser.')
  })
})

const SKIP = 'test_usage_limit_continue_skips_unblocked_task'
// case-contract: test_usage_limit_continue_skips_unblocked_task | A usage limit whose reset Playhouse can't learn (a Claude limit message with no reset, no rate_limit_event and no usage snapshot) leaves the task Blocked with the provider's own message and no continue. With a known reset, a turn the user sends meanwhile, here after switching the model, clears the pending continue, and a tick after the reset sends nothing. When the user instead moves the Blocked task (to Review), the continue still comes due but the task is no longer Blocked by that limit, so the tick reports it skipped, clears it, and sends no turn. In the window the Blocked task first shows the provider's message; after the limit with a reset it shows when it continues, and once the user has continued on another model the status line no longer mentions the automatic continue and the tick adds no automatic message.
test('test_usage_limit_continue_skips_unblocked_task', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-usage-limit-skip')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME = '1'
  const writeLimit = (resetsAt: number | null, result: string) => writeFileSync(executable + '.usage-limit', JSON.stringify({ resetsAt, result }))
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Usage limit skip'
  const taskID = createTask(playhouse, title, 'claude')
  const automatic = page.locator('[data-testid^="playhouse-message-"]')

  // No reset anywhere: the provider's own message, and no continue.
  writeLimit(null, "You've hit your limit")
  sendLimited(playhouse, {}, taskID, 'Start the work.')
  await openTask(page, title)
  await expect.poll(() => statusText(page), { timeout: 15_000, message: "Without a reset the header shows the provider's message." }).toBe("You've hit your limit")
  expect(record(playhouse, taskID).limitContinueAt, "Without a reset Playhouse doesn't continue on its own.").toBeFalsy()
  await attachScreenshot(page, SKIP, 'usage-limit-without-a-known-reset')
  await attachElementScreenshot(statusLine(page), SKIP, 'status-line-with-the-providers-message')

  // A known reset, then the user continues on another model.
  writeLimit(Math.floor(Date.now() / 1000) + 3600, "You've hit your limit · resets 3pm")
  sendLimited(playhouse, {}, taskID, 'Try again.')
  const pending = record(playhouse, taskID).limitContinueAt
  expect(pending).toBeTruthy()
  const continueAt = new Date(pending!)
  const expectedStatus = usageLimitStatus(playhouse, continueAt)
  await expect.poll(() => statusText(page), { timeout: 15_000, message: `With a reset the header says when the task continues: ${expectedStatus}` }).toBe(expectedStatus)
  await attachScreenshot(page, SKIP, 'usage-limit-with-the-automatic-continue-time')
  await attachElementScreenshot(statusLine(page), SKIP, 'status-line-with-the-automatic-continue-time')
  playhouse.cli('conversation', 'model', taskID, 'set', 'sonnet')
  playhouse.cli('conversation', 'send', taskID, '--message', 'Continue on Sonnet.')
  await expect.poll(async () => (await statusText(page)).includes('Continues automatically'), { timeout: 15_000,
    message: 'Once the user continued, the status line no longer mentions the automatic continue.' }).toBe(false)
  expect(record(playhouse, taskID).limitContinueAt, "The user's own turn clears the pending continue.").toBeFalsy()
  const prompts = playhouse.claudePrompts(executable).length
  const late = tick(playhouse, {}, new Date(continueAt.getTime() + 120_000))
  expect(late.continued ?? [], 'Nothing is left to continue.').toHaveLength(0)
  expect(late.skipped ?? []).toHaveLength(0)
  await page.waitForTimeout(2_000)
  expect(playhouse.claudePrompts(executable).length, 'No second turn is sent.').toBe(prompts)
  await expect(automatic, 'The tick adds no automatic message.').toHaveCount(0)
  await attachScreenshot(page, SKIP, 'continued-on-another-model-with-no-automatic-continue')

  // A continue still recorded when the task left that Blocked status is skipped.
  writeLimit(Math.floor(Date.now() / 1000) + 3600, "You've hit your limit · resets 3pm")
  sendLimited(playhouse, {}, taskID, 'One more step.')
  const second = record(playhouse, taskID).limitContinueAt
  expect(second).toBeTruthy()
  playhouse.cli('task', 'move', taskID, 'Review')
  expect(record(playhouse, taskID).limitContinueAt, 'Moving the task leaves the continue for the tick to judge.').toBeTruthy()
  const skippedPrompts = playhouse.claudePrompts(executable).length
  const skipped = tick(playhouse, {}, new Date(new Date(second!).getTime() + 120_000))
  expect(skipped.skipped, 'A task no longer Blocked by the limit is skipped.').toEqual([taskID])
  expect(skipped.continued ?? []).toHaveLength(0)
  const after = record(playhouse, taskID)
  expect(after.status).toBe('Review')
  expect(after.limitContinueAt, 'A skipped continue is cleared.').toBeFalsy()
  await page.waitForTimeout(2_000)
  expect(playhouse.claudePrompts(executable).length, 'A skipped continue sends no turn.').toBe(skippedPrompts)
  await expect(automatic, 'A skipped continue adds no automatic message.').toHaveCount(0)
})
