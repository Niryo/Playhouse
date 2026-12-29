import type { Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { holdLock } from './support/locks'
import { expect, test, type Playhouse } from './support/playhouse'
import { packagedTestApp } from './support/updates'
import { settleFixturePrompt } from './support/transcript'

/**
 * Scheduled and recurring tasks (PlayhouseUITests+Cases24: schedules): the composer's schedule
 * button, hint and Send in schedule mode, the board's clock badge, ticks, and the Scheduled Tasks
 * popover. Scheduling and firing go through the shared board manager and ConversationManager.send,
 * so one representative provider (Claude, through its protocol fixture) covers them, as the
 * native cases do. Where the native case sends by hand, this one sends from the composer too.
 */

const cmd = process.platform === 'linux' ? 'Control' : 'Meta'
type Schedule = { kind: string; scheduledAt?: string; prompt?: string; paused?: boolean; lastRunTaskID?: string; recurrence?: { preset: string; hour: number; minute: number } }
type Record = { id: string; title: string; status: string; savedPrompt?: string; hasUnsentDraft?: boolean; schedule?: Schedule; claudeSessionID?: string;
  codexThreadID?: string; scheduleSourceTaskID?: string; contextFolders?: string[]; statusMessage?: string }

/** ISO 8601 with seconds and no fraction, as the native scheduleISO. */
const iso = (date: Date) => date.toISOString().replace(/\.\d{3}Z$/, 'Z')
const record = (playhouse: Playhouse, id: string) => playhouse.cli<Record>('task', 'get', id)
const scheduledAt = (playhouse: Playhouse, id: string) => {
  const at = record(playhouse, id).schedule?.scheduledAt
  return at ? new Date(at) : undefined
}
const createClaudeTask = (playhouse: Playhouse, title: string, provider = true) => playhouse.cli<{ id: string }>(
  'task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), ...(provider ? ['--provider', 'claude'] : [])).id
const tick = (playhouse: Playhouse, now?: Date) =>
  playhouse.cli<{ fired: { taskID: string }[]; dropped?: { taskID: string }[] }>('schedule', 'tick', ...(now ? ['--now', iso(now)] : []))
/** A one-time schedule time on the 15th of June next year, so stepping its month up can't wrap. */
const stepSafeScheduleDate = () => new Date(new Date().getFullYear() + 1, 5, 15, 10)

async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
  await card(page, title).click()
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

async function replaceComposerText(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The task should open its composer.').toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.type(text)
}

async function openScheduleHint(page: Page) {
  const button = page.getByTestId('schedule-task-button')
  await expect(button, 'The composer should offer the schedule button beside Send.').toBeVisible({ timeout: 10_000 })
  await button.click()
  const hint = page.getByTestId('schedule-hint')
  await expect(hint, 'The schedule button should open its hint.').toBeVisible({ timeout: 5_000 })
  return hint
}

/** moveScheduledTimeInHint: steps the one-time date picker's first part (the month) up; returns the new summary. */
async function moveScheduledTimeInHint(page: Page) {
  await openScheduleHint(page)
  const summary = page.getByTestId('schedule-summary')
  const original = await summary.innerText()
  const picker = page.getByTestId('schedule-date-picker')
  await expect(picker, 'A one-time schedule shows its date picker.').toBeVisible({ timeout: 5_000 })
  await expect(picker.getByRole('group', { name: 'Calendar' })).toBeHidden()
  await picker.getByRole('spinbutton').first().click()
  await expect(picker.getByRole('group', { name: 'Calendar' })).toBeVisible()
  await attachScreenshot(page, EDIT, 'Schedule date calendar')
  await page.keyboard.press('ArrowUp')
  await expect(summary, "Stepping the date picker changes the hint's time.").not.toHaveText(original, { timeout: 5_000 })
  const stepped = await summary.innerText()
  const calendar = picker.getByRole('group', { name: 'Calendar' })
  await calendar.getByRole('button', { name: 'Next month' }).click()
  await calendar.getByRole('button', { name: '15', exact: true }).click()
  await expect(summary).not.toHaveText(stepped)
  await expect(calendar).toBeHidden()
  const selected = await summary.innerText()
  await picker.getByRole('spinbutton').first().click()
  // August next year back to the December before this year.
  for (let step = 0; step < 20; step++) await calendar.getByRole('button', { name: 'Previous month' }).click()
  await expect(calendar.getByRole('button', { name: '15', exact: true })).toBeDisabled()
  await picker.getByRole('spinbutton').last().click()
  await calendar.getByRole('button', { name: '15', exact: true }).click()
  await expect(summary).toHaveText(selected)
  return summary.innerText()
}

async function openScheduledTasksPopover(page: Page) {
  const entry = page.getByTestId('plugin-entry-scheduled-tasks')
  await expect(entry, "The board's sidebar shows the Scheduled Tasks button.").toBeVisible({ timeout: 10_000 })
  await entry.click()
  const surface = page.getByTestId('plugin-surface-scheduled-tasks')
  await expect(surface, 'The Scheduled Tasks button opens its popover.').toBeVisible({ timeout: 10_000 })
  const entryBox = (await entry.boundingBox())!
  await expect.poll(async () => entryBox.x + entryBox.width <= (await surface.boundingBox())!.x + 1,
    { timeout: 5_000, message: 'The popover opens beside the sidebar button, not over the board.' }).toBe(true)
}

async function closeScheduledTasksPopover(page: Page) {
  const surface = page.getByTestId('plugin-surface-scheduled-tasks')
  if (!(await surface.isVisible())) return
  await page.keyboard.press('Escape')
  await expect(surface, 'Escape closes the Scheduled Tasks popover.').toHaveCount(0, { timeout: 5_000 })
}

async function clickScheduledTaskMenuItem(page: Page, taskID: string, item: string) {
  const actions = page.getByTestId(`scheduled-task-actions-${taskID}`)
  await expect(actions, 'The scheduled task row should have an actions menu.').toBeVisible({ timeout: 10_000 })
  await actions.click()
  await page.getByTestId(item).click()
}

/** closeScheduleHintAndReturnToPage: Escape closes an open hint, then Back returns to the board. */
async function closeScheduleHintAndReturnToPage(page: Page) {
  const hint = page.getByTestId('schedule-hint')
  if (await hint.isVisible()) {
    await page.keyboard.press('Escape')
    await expect(hint, 'Escape dismisses the schedule hint.').toHaveCount(0, { timeout: 5_000 })
  }
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await openScheduledTasksPopover(page)
}

/**
 * Forgets one key of this profile's path-named preferences suite, as the native case runs
 * `defaults delete`; Linux Foundation keeps the suite as <suite>.plist.
 */
function forgetPreference(playhouse: Playhouse, key: string) {
  const suite = join(playhouse.root, 'preferences')
  if (process.platform === 'darwin') {
    spawnSync('/usr/bin/defaults', ['delete', suite, key])
    return
  }
  const result = spawnSync('python3', ['-I', '-c', `
import os, plistlib, sys, tempfile
path = sys.argv[1] + ".plist"
try:
    with open(path, "rb") as source:
        preferences = plistlib.load(source)
except FileNotFoundError:
    preferences = {}
preferences.pop(sys.argv[2], None)
staging = tempfile.NamedTemporaryFile(dir=os.path.dirname(path), delete=False)
plistlib.dump(preferences, staging)
staging.close()
os.replace(staging.name, path)
`, suite, key], { encoding: 'utf8' })
  expect(result.status, result.stderr).toBe(0)
}

const ONCE = 'test_schedule_one_time_task_fires_when_due'
// case-contract: test_schedule_one_time_task_fires_when_due | A task whose conversation hasn't started is scheduled once (the composer's schedule hint, or schedule set --once); scheduling saves the prompt as the schedule's own payload without starting a turn, keeps the task in Backlog with a clock badge, and lists it in schedule list. A task with its own title keeps it, while an untitled task scheduled once (from the composer or schedule set) shows Generating title… and is then named from its prompt by the provider's title turn, as a first send would, without starting a conversation turn. Removing the schedule in the hint before Send turns the clock button off and returns Send to sending. A time in the past or a blank prompt is rejected with invalid_argument. A tick before the time does nothing; a tick 30 minutes after it, inside the one-hour grace period, sends the scheduled prompt to the provider, clears the schedule, and the task follows the ordinary board lifecycle. A second tick doesn't run it again. An existing conversation still shows scheduling, offers one-time messages only, preserves its lifecycle state, keeps the scheduled message in the composer as its unsent draft while Send returns to sending, and sends the due message, including edits made to that draft since it was scheduled, to that same task and conversation, preserving its Claude session or Codex thread identifier; once it is sent, the draft is cleared from storage and from the open composer. The app bundle carries the scheduler LaunchAgent (<bundle-id>.scheduler.plist running playhouse-cli schedule tick every 60 seconds), and a plain tick on the real clock fires a schedule that has come due.
test('test_schedule_one_time_task_fires_when_due', async ({ playhouse }) => {
  // The packaged test build is made here when no earlier case made it.
  test.setTimeout(900_000)
  const claude = playhouse.claudeFixture('claude-fixture-ui-schedule-once')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const taskID = createClaudeTask(playhouse, 'Scheduled once')
  await openTask(page, 'Scheduled once')
  await replaceComposerText(page, 'Tell me a story.')
  const send = el('send-message-button')
  await expect(send, 'Send sends until a schedule is set.').toHaveAttribute('aria-label', 'Send message')
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  const scheduleButton = el('schedule-task-button')
  await expect(scheduleButton).toHaveAttribute('data-accessibility-value', 'Off')

  await openScheduleHint(page)
  await expect(el('schedule-date-picker'), 'A one-time schedule picks a date and time.').toBeVisible()
  await expect(el('schedule-title-field'), 'Only a recurring schedule asks for a title.').toHaveCount(0)
  await attachScreenshot(page, ONCE, 'schedule-hint-for-a-one-time-run')
  await el('schedule-done-button').click()
  await expect(el('schedule-hint')).toHaveCount(0)
  await expect(send, 'Send switches to schedule mode once the hint is done.').toHaveAttribute('aria-label', 'Schedule task', { timeout: 5_000 })
  await expect(scheduleButton).toHaveAttribute('data-accessibility-value', 'On')
  expect(record(playhouse, taskID).schedule, 'Nothing is saved until Send confirms the schedule.').toBeUndefined()
  await attachScreenshot(page, ONCE, 'send-in-schedule-mode-with-the-schedule-button-on')

  await openScheduleHint(page)
  await el('schedule-remove-button').click()
  await expect(el('schedule-hint')).toHaveCount(0)
  await expect(send, 'Removing the schedule returns Send to sending.').toHaveAttribute('aria-label', 'Send message', { timeout: 5_000 })
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  await expect(scheduleButton).toHaveAttribute('data-accessibility-value', 'Off')
  await attachScreenshot(page, ONCE, 'removing-the-schedule-turns-the-clock-off-and-send-back-to-sending')
  await openScheduleHint(page)
  await el('schedule-done-button').click()
  await expect(send).toHaveAttribute('aria-label', 'Schedule task', { timeout: 5_000 })

  await send.click()
  await expect(el('board-title'), 'Scheduling returns to the board.').toBeVisible({ timeout: 10_000 })
  const badge = el(`task-schedule-badge-${taskID}`)
  await expect(badge, 'A one-time scheduled task stays on the board with a clock badge.').toBeVisible({ timeout: 10_000 })
  const scheduled = record(playhouse, taskID)
  expect(scheduled.status).toBe('Backlog')
  expect(scheduled.schedule?.kind).toBe('once')
  expect(scheduled.schedule?.prompt).toBe('Tell me a story.')
  expect(playhouse.claudePrompts(claude), 'Scheduling starts no turn.').toEqual([])
  expect(scheduled.title, "Scheduling keeps a task's own title.").toBe('Scheduled once')
  await attachScreenshot(page, ONCE, 'board-shows-the-scheduled-task-with-its-clock-badge')

  // An untitled task scheduled from the composer is named from its prompt, as a first send would.
  const untitledID = createClaudeTask(playhouse, 'Untitled task')
  await openTask(page, 'Untitled task')
  await replaceComposerText(page, 'Summarize the release notes.')
  await openScheduleHint(page)
  await el('schedule-done-button').click()
  await expect(send).toHaveAttribute('aria-label', 'Schedule task', { timeout: 5_000 })
  await send.click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await expect(el(`task-schedule-badge-${untitledID}`)).toBeVisible({ timeout: 10_000 })
  const untitledCard = el(`task-card-${untitledID}`)
  await expect(untitledCard, "The scheduled task's own card shows its generated title.").toHaveAttribute('aria-label', 'Generated Claude title', { timeout: 20_000 })
  const named = record(playhouse, untitledID)
  expect(named.title).toBe('Generated Claude title')
  expect(named.schedule?.prompt).toBe('Summarize the release notes.')
  expect(named.status).toBe('Backlog')
  expect(playhouse.claudePrompts(claude).filter(prompt => !prompt.startsWith('Write a concise task title')), 'Naming the task starts no conversation turn.').toEqual([])
  const titlePrompts = playhouse.claudePrompts(claude).filter(prompt => prompt.startsWith('Write a concise task title'))
  expect(titlePrompts.length, 'The task is named by exactly one title turn.').toBe(1)
  expect(titlePrompts[0].endsWith('Summarize the release notes.'), 'The title is generated from the scheduled prompt.').toBe(true)
  expect(titlePrompts[0], "The title isn't generated from the task's description.").not.toContain('Fixture task description.')
  await attachScreenshot(page, ONCE, 'board-shows-the-scheduled-task-with-its-generated-title')
  await attachElementScreenshot(untitledCard, ONCE, 'scheduled-task-card-with-its-generated-title')
  playhouse.cli('schedule', 'clear', untitledID)

  expect(playhouse.cliFailure('schedule', 'set', taskID, '--prompt', 'Tell me a story.', '--once', iso(new Date(Date.now() - 300_000))).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('schedule', 'set', taskID, '--prompt', '  ', '--once', iso(new Date(Date.now() + 7_200_000))).code).toBe('invalid_argument')
  const fireAt = new Date(scheduled.schedule!.scheduledAt!)
  expect(tick(playhouse, new Date(fireAt.getTime() - 600_000)).fired.length, 'Nothing runs before its time.').toBe(0)
  expect(tick(playhouse, new Date(fireAt.getTime() + 1_800_000)).fired.map(run => run.taskID), 'A run 30 minutes late is inside the grace period.').toEqual([taskID])
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 60_000, message: 'The fired task follows the ordinary board lifecycle.' }).toBe('Review')
  await expect(badge, 'Firing clears the schedule badge.').toHaveCount(0, { timeout: 10_000 })
  const originalSessionID = record(playhouse, taskID).claudeSessionID
  expect(originalSessionID).toBeTruthy()
  expect(playhouse.claudePrompts(claude), 'The scheduled prompt reaches the provider.').toContain('Tell me a story.')
  await attachScreenshot(page, ONCE, 'the-scheduled-task-ran-and-moved-on-the-board')
  expect(tick(playhouse, new Date(fireAt.getTime() + 2_400_000)).fired.length, 'A run happens once.').toBe(0)
  await openTask(page, 'Scheduled once')
  await expect(el('schedule-task-button'), 'An existing conversation keeps the schedule control.').toBeVisible({ timeout: 10_000 })
  await replaceComposerText(page, 'Send a scheduled follow-up.')
  await openScheduleHint(page)
  await expect(el('schedule-one-time-only')).toBeVisible()
  await expect(el('schedule-kind-picker'), 'An existing conversation only offers one-time messages.').toHaveCount(0)
  await expect(el('schedule-date-picker'), 'An existing conversation can choose the delivery time.').toBeVisible()
  await attachScreenshot(page, ONCE, 'one-time-scheduling-in-an-existing-conversation')
  await attachElementScreenshot(el('schedule-hint'), ONCE, 'one-time-schedule-hint-detail')
  await el('schedule-done-button').click()
  await expect(send).toHaveAttribute('aria-label', 'Schedule message', { timeout: 5_000 })
  await send.click()
  await expect.poll(() => record(playhouse, taskID).schedule?.prompt, { timeout: 10_000 }).toBe('Send a scheduled follow-up.')
  const followUpSchedule = record(playhouse, taskID).schedule!
  expect(record(playhouse, taskID).status, 'Scheduling keeps the existing task state.').toBe('Review')
  const composer = el('message-composer')
  await expect(send, 'After scheduling a message, Send sends again.').toHaveAttribute('aria-label', 'Send message', { timeout: 5_000 })
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  await expect(composer, 'The scheduled message stays in the composer.').toHaveText('Send a scheduled follow-up.')
  await expect.poll(() => record(playhouse, taskID).savedPrompt, { timeout: 10_000, message: 'The scheduled message is saved as the draft.' }).toBe('Send a scheduled follow-up.')
  await expect(el('schedule-task-button')).toHaveAttribute('data-accessibility-value', 'On')
  await attachScreenshot(page, ONCE, 'existing-conversation-with-a-scheduled-follow-up')
  await attachElementScreenshot(composer, ONCE, 'scheduled-follow-up-waits-in-the-composer')
  // The message waits in the composer, so an edit made there is what gets sent.
  await replaceComposerText(page, 'Send an edited scheduled follow-up.')
  await expect.poll(() => record(playhouse, taskID).savedPrompt, { timeout: 10_000, message: 'The edit is saved as the draft.' }).toBe('Send an edited scheduled follow-up.')
  const followUpAt = new Date(followUpSchedule.scheduledAt!)
  expect(tick(playhouse, new Date(followUpAt.getTime() + 600_000)).fired.map(run => run.taskID), 'The message runs in the original conversation.').toEqual([taskID])
  await expect.poll(() => playhouse.claudePrompts(claude).includes('Send an edited scheduled follow-up.'), { timeout: 30_000, message: 'The edited message is sent.' }).toBe(true)
  expect(playhouse.claudePrompts(claude), "The text from before the edit isn't sent.").not.toContain('Send a scheduled follow-up.')
  const delivered = record(playhouse, taskID)
  expect(delivered.claudeSessionID, 'The follow-up stays in the original Claude session.').toBe(originalSessionID)
  await expect(page.locator('[data-testid^="user-message-"]').and(page.getByRole('group', { name: 'Send an edited scheduled follow-up.', exact: true })).first(),
    'The scheduled follow-up appears in the existing conversation transcript.').toBeAttached({ timeout: 10_000 })
  expect(delivered.schedule, 'The one-time schedule clears after it fires.').toBeUndefined()
  await expect(composer, 'Sending the scheduled message clears it from the composer.').toHaveText('', { timeout: 10_000 })
  await expect.poll(() => record(playhouse, taskID).hasUnsentDraft, { timeout: 10_000, message: 'The sent message is no longer a draft.' }).toBe(false)
  await attachScreenshot(page, ONCE, 'scheduled-follow-up-delivered-in-the-existing-conversation')
  await attachElementScreenshot(composer, ONCE, 'composer-empty-after-the-scheduled-message-was-sent')
  // The packaged app carries the scheduler LaunchAgent, which fires schedules while it is closed. It is macOS's; Linux uses a systemd timer.
  if (process.platform === 'darwin') {
    const contents = join(packagedTestApp(), 'Contents')
    const property = (path: string) => {
      const read = spawnSync('plutil', ['-convert', 'json', '-o', '-', path], { encoding: 'utf8' })
      expect(read.status, `${path} is a readable property list: ${read.stderr}`).toBe(0)
      return JSON.parse(read.stdout)
    }
    const bundleIdentifier = property(join(contents, 'Info.plist')).CFBundleIdentifier
    const agent = property(join(contents, `Library/LaunchAgents/${bundleIdentifier}.scheduler.plist`))
    expect(agent.Label).toBe(`${bundleIdentifier}.scheduler`)
    expect(agent.BundleProgram).toBe('Contents/MacOS/playhouse-cli')
    expect(agent.ProgramArguments).toEqual(['playhouse-cli', 'schedule', 'tick'])
    expect(agent.StartInterval, 'The agent ticks every minute while the app is closed.').toBe(60)
    expect(existsSync(join(contents, agent.BundleProgram.replace('Contents/', ''))), 'The agent runs the bundled CLI.').toBe(true)
  }

  const soonID = createClaudeTask(playhouse, 'Due on the real clock')
  const soon = new Date(Date.now() + 3_000)
  playhouse.cli('schedule', 'set', soonID, '--prompt', 'Tell me a story.', '--once', iso(soon))
  await page.waitForTimeout(Math.max(0, soon.getTime() - Date.now()) + 1_000)
  expect(tick(playhouse).fired.map(run => run.taskID), 'A plain tick uses the real clock.').toEqual([soonID])
  await expect.poll(() => record(playhouse, soonID).status, { timeout: 60_000 }).toBe('Review')
})

const MISSED = 'test_schedule_missed_beyond_grace_is_blocked'
// case-contract: test_schedule_missed_beyond_grace_is_blocked | A scheduled run more than one hour late is not started. A one-time task lands in Blocked with a 'Missed scheduled run' message and its prompt kept as an unsent draft, and sending that draft starts it. A recurring schedule ticked a week late creates exactly one Blocked run task linked to its schedule, skips the older missed occurrences, and moves its next run into the future. A due run whose provider can't start lands in Blocked saying the scheduled run couldn't start, with its prompt kept as the draft.
test('test_schedule_missed_beyond_grace_is_blocked', async ({ playhouse }) => {
  const claude = playhouse.claudeFixture('claude-fixture-ui-schedule-missed')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const blocked = el('column-blocked')
  const taskID = createClaudeTask(playhouse, 'Missed once')
  const fireAt = new Date(Date.now() + 3_600_000)
  playhouse.cli('schedule', 'set', taskID, '--prompt', 'Tell me a story.', '--once', iso(fireAt))
  const late = tick(playhouse, new Date(fireAt.getTime() + 7_200_000))
  expect(late.dropped?.map(run => run.taskID)).toEqual([taskID])
  const message = el(`task-status-message-${taskID}`)
  await expect(message, "The missed task shows why it's blocked.").toBeVisible({ timeout: 10_000 })
  await expect(message).toHaveText(/^Missed scheduled run/)
  await expect(blocked.getByTestId(`task-card-${taskID}`), 'A missed run lands in Blocked.').toBeVisible({ timeout: 10_000 })
  expect(playhouse.claudePrompts(claude), 'A missed run starts no turn.').toEqual([])
  await attachScreenshot(page, MISSED, 'a-missed-one-time-run-waits-in-blocked')

  await openTask(page, 'Missed once')
  const composer = el('message-composer')
  await expect(composer, 'The missed prompt waits in the composer.').toHaveText('Tell me a story.', { timeout: 10_000 })
  await attachScreenshot(page, MISSED, 'the-missed-prompt-waits-in-the-composer')
  await el('send-message-button').click()
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 60_000, message: 'Sending the draft runs the task.' }).toBe('Review')
  expect(playhouse.claudePrompts(claude)).toContain('Tell me a story.')

  await el('back-to-board-button').click()
  const templateID = createClaudeTask(playhouse, 'Weekly template')
  const template = playhouse.cli<Record>('schedule', 'set', templateID, '--prompt', 'Tell me a story.', '--repeat', 'weekly', '--weekday', 'mon', '--time', '09:00', '--title', 'Weekly report')
  const nextRun = new Date(template.schedule!.scheduledAt!)
  const weekLate = new Date(nextRun.getTime() + 7 * 86_400_000 + 7_200_000)
  const dropped = tick(playhouse, weekLate).dropped ?? []
  expect(dropped.length, 'Missed occurrences collapse into one run.').toBe(1)
  const runID = dropped[0].taskID
  await expect(blocked.getByTestId(`task-card-${runID}`), 'The missed recurring run is a Blocked board task.').toBeVisible({ timeout: 10_000 })
  const run = record(playhouse, runID)
  expect(run.title).toBe('Weekly report')
  expect(run.scheduleSourceTaskID).toBe(templateID)
  expect(run.savedPrompt, 'The missed run keeps the prompt as its draft.').toBe('Tell me a story.')
  expect(run.hasUnsentDraft).toBe(true)
  expect(scheduledAt(playhouse, templateID)!.getTime(), 'The next run moves into the future.').toBeGreaterThan(weekLate.getTime())
  await attachScreenshot(page, MISSED, 'a-recurring-run-missed-by-a-week-lands-once-in-blocked')

  const failingID = createClaudeTask(playhouse, 'Provider missing')
  const failingAt = new Date(Date.now() + 3_600_000)
  playhouse.cli('schedule', 'set', failingID, '--prompt', 'Tell me a story.', '--once', iso(failingAt))
  const unstarted = playhouse.cliWith<{ fired: { taskID: string }[] }>({ PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: 'none' },
    'schedule', 'tick', '--now', iso(new Date(failingAt.getTime() + 300_000)))
  expect(unstarted.fired.map(entry => entry.taskID)).toEqual([failingID])
  const failedMessage = el(`task-status-message-${failingID}`)
  await expect(failedMessage, 'A run whose provider can\'t start says so on its Blocked card.').toHaveText(/^The scheduled run couldn't start/, { timeout: 30_000 })
  await expect(blocked.getByTestId(`task-card-${failingID}`)).toBeVisible()
  const failed = record(playhouse, failingID)
  expect(failed.savedPrompt).toBe('Tell me a story.')
  expect(failed.hasUnsentDraft, 'The prompt waits as the draft for a retry.').toBe(true)
  await attachScreenshot(page, MISSED, 'a-scheduled-run-that-couldnt-start-waits-in-blocked')
})

const RECURRING = 'test_schedule_recurring_template_hidden_and_spawns_runs'
// case-contract: test_schedule_recurring_template_hidden_and_spawns_runs | A recurring schedule needs a title, and a weekday when it repeats weekly; once confirmed, its template is absent from the board and task list but listed by schedule list and in the Scheduled Tasks popover. A due tick creates a new board task with the schedule's title and context folders, linked by scheduleSourceTaskID, sends the prompt, records the run on the template and advances its next run by one day. The popover reflects pause and resume while the store write is blocked, and separate CLI reads see the new state after each save. A paused schedule doesn't fire, Run now starts a run immediately, and clearing the schedule turns the template into an ordinary Backlog task. A run saves no pull request mode of its own: it takes the one the pull-request-mode plugin keeps for its schedule (a Manual schedule's run reaches Review in Manual mode), and once that is changed to PR a later run reaches Review in PR mode. Saving PR for the tasks saved while PR was the default (once, at a first launch since Manual became the default) leaves such a run with no mode of its own, still inheriting its schedule's, while a run whose schedule was deleted gets PR saved as its own. `task pr mode` reads a run with no mode of its own through its schedule's (a schedule set to green reads green on its run), and `task pr mode <run> set manual` saves Manual as the run's own, overriding its schedule's. The template's last run is the latest run, and the Scheduled Tasks popover's Open Last Run closes the popover and opens that run, so going back from it returns to the board.
test('test_schedule_recurring_template_hidden_and_spawns_runs', async ({ playhouse }) => {
  const claude = playhouse.claudeFixture('claude-fixture-ui-schedule-recurring')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const templateID = createClaudeTask(playhouse, 'Recurring template')
  await openTask(page, 'Recurring template')
  await replaceComposerText(page, 'Tell me a story.')
  await openScheduleHint(page)
  await el('schedule-kind-picker').getByRole('radio', { name: 'Recurring' }).click()
  const title = el('schedule-title-field')
  await expect(title, 'A recurring schedule asks for a title.').toBeVisible({ timeout: 5_000 })
  await expect(el('schedule-repeat-picker')).toBeVisible()
  await title.click()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.press('Backspace')
  await expect(el('schedule-done-button'), 'A recurring schedule needs a title.').toBeDisabled()
  await page.keyboard.type('Daily standup')
  await expect(el('schedule-done-button')).toBeEnabled({ timeout: 5_000 })
  await attachScreenshot(page, RECURRING, 'schedule-hint-for-a-recurring-task-with-its-title')
  await el('schedule-done-button').click()
  const send = el('send-message-button')
  await expect(send).toHaveAttribute('aria-label', 'Schedule task', { timeout: 5_000 })
  await send.click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => record(playhouse, templateID).schedule?.kind, { timeout: 10_000 }).toBe('recurring')
  await page.waitForTimeout(1_000)
  await expect(el(`task-card-${templateID}`), "A recurring template isn't a board task.").toHaveCount(0)
  expect(playhouse.cli<{ tasks: { id: string }[] }>('task', 'list').tasks.some(task => task.id === templateID), "A recurring template isn't in task list.").toBe(false)
  await attachScreenshot(page, RECURRING, 'board-after-scheduling-a-recurring-task-shows-no-template-card')
  expect(playhouse.cliFailure('schedule', 'set', templateID, '--prompt', 'Tell me a story.', '--repeat', 'weekly', '--title', 'Standup').code).toBe('invalid_argument')

  await openScheduledTasksPopover(page)
  const surface = el('plugin-surface-scheduled-tasks')
  expect(Math.abs((await surface.boundingBox())!.width - 400), 'Scheduled Tasks is a popover, not a page over the board.').toBeLessThanOrEqual(30)
  await expect(el('board-title'), 'The board stays in view behind the popover.').toBeVisible()
  // isHittable: the popover doesn't cover the board's title (trial checks it without pressing).
  await el('board-title').click({ trial: true, timeout: 5_000 })
  const row = el(`scheduled-task-row-${templateID}`)
  await expect(row).toBeVisible({ timeout: 10_000 })
  await expect(el(`scheduled-task-title-${templateID}`)).toHaveText('Daily standup')
  await expect(el(`scheduled-task-summary-${templateID}`)).toHaveText(/^Every day at 09:00/)
  await attachScreenshot(page, RECURRING, 'scheduled-tasks-popover-lists-the-recurring-task')
  await attachElementScreenshot(surface, RECURRING, 'scheduled-tasks-popover-detail')

  const firstRun = scheduledAt(playhouse, templateID)!
  // A run has no mode of its own: the pull-request-mode plugin gives it the one its schedule was given.
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', templateID, '--value', '"manual"')
  const reviewModes = (taskID: string) => playhouse.diagnostics()
    .filter(event => event.event === 'plugin.pull_request_mode.review' && event.taskID === taskID).map(event => event.mode as string)
  const savedMode = (taskID: string) => playhouse.cli<{ state: { [key: string]: unknown } }>('plugin', 'state', '--id', 'pull-request-mode').state?.[taskID]
  const runID = tick(playhouse, new Date(firstRun.getTime() + 600_000)).fired[0].taskID
  expect(runID, 'Each run is a new task.').not.toBe(templateID)
  await expect.poll(() => record(playhouse, runID).status, { timeout: 60_000 }).toBe('Review')
  const run = record(playhouse, runID)
  expect(run.title).toBe('Daily standup')
  expect(run.scheduleSourceTaskID).toBe(templateID)
  expect(run.contextFolders, "A run takes the schedule's context folders.").toEqual(record(playhouse, templateID).contextFolders)
  expect(playhouse.claudePrompts(claude)).toContain('Tell me a story.')
  expect(savedMode(runID), 'A run saves no mode of its own.').toBeUndefined()
  await expect.poll(() => reviewModes(runID), { timeout: 15_000, message: "The run reached Review in its schedule's Manual mode." }).toEqual(['manual'])
  // Saving PR for the tasks saved while PR was the default (the bridge's once-only pass, which
  // runs again once its flag is forgotten) leaves a run whose schedule exists inheriting its
  // schedule's mode.
  const pinPasses = () => playhouse.diagnostics().filter(event => event.event === 'plugin.pull_request_mode.pinned').length
  const pinPassesBefore = pinPasses()
  forgetPreference(playhouse, 'existingTaskPullRequestModesPinned')
  expect(savedMode(runID), 'A run whose schedule exists keeps no mode of its own.').toBeUndefined()
  expect(savedMode(templateID), "A schedule's chosen mode is kept.").toBe('manual')
  await expect.poll(pinPasses, { timeout: 5_000, message: 'Saving PR for existing tasks ran again once its flag was forgotten.' }).toBe(pinPassesBefore + 1)
  // task pr mode reads a run's mode through its schedule's, and saves a choice for the run,
  // Manual included, as the run's own, so it overrides its schedule's.
  const cliMode = (taskID: string) => playhouse.cli<{ mode: string }>('task', 'pr', 'mode', taskID).mode
  expect(cliMode(runID)).toBe('manual')
  playhouse.cli('task', 'pr', 'mode', templateID, 'set', 'green')
  expect(cliMode(runID), "A run with no mode of its own reads its schedule's.").toBe('green')
  playhouse.cli('task', 'pr', 'mode', runID, 'set', 'manual')
  expect(savedMode(runID), "A run keeps Manual as its own, overriding its schedule's.").toBe('manual')
  expect(cliMode(runID)).toBe('manual')
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', runID, '--value', 'null')
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', templateID, '--value', '"manual"')
  const advanced = scheduledAt(playhouse, templateID)!
  expect(Math.abs(advanced.getTime() - firstRun.getTime() - 86_400_000), 'A daily schedule advances by one day.').toBeLessThanOrEqual(3_600_000)

  const active = el(`scheduled-task-active-${templateID}`)
  const summary = el(`scheduled-task-summary-${templateID}`)
  await expect(active).toBeVisible({ timeout: 5_000 })
  const storeWrite = join(playhouse.dataDirectory, 'store-write.lock')
  let barrier = await holdLock(storeWrite)
  try {
    await active.click()
    await expect(summary, 'Pausing updates the row while the store write is blocked.').toHaveText(/Paused$/, { timeout: 5_000 })
    await expect(active).toHaveAttribute('aria-checked', 'false')
  } finally {
    await barrier.release()
  }
  await expect.poll(() => record(playhouse, templateID).schedule?.paused, { timeout: 10_000, message: "The row's switch pauses the schedule." }).toBe(true)
  await attachScreenshot(page, RECURRING, 'scheduled-tasks-popover-with-schedule-paused')
  await attachElementScreenshot(row, RECURRING, 'paused-schedule-row')
  const nextRun = scheduledAt(playhouse, templateID)!
  expect(tick(playhouse, new Date(nextRun.getTime() + 600_000)).fired.length, "A paused schedule doesn't fire.").toBe(0)
  barrier = await holdLock(storeWrite)
  try {
    await active.click()
    await expect(summary, 'Resuming updates the row while the store write is blocked.').toContainText(' · Next ', { timeout: 5_000 })
    await expect(active).toHaveAttribute('aria-checked', 'true')
  } finally {
    await barrier.release()
  }
  await expect.poll(() => record(playhouse, templateID).schedule?.paused, { timeout: 10_000 }).toBe(false)
  await attachScreenshot(page, RECURRING, 'scheduled-tasks-popover-with-schedule-active')
  await attachElementScreenshot(row, RECURRING, 'active-schedule-row')

  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', templateID, '--value', '"pr"')
  await clickScheduledTaskMenuItem(page, templateID, `scheduled-task-run-now-${templateID}`)
  let secondRunID: string | undefined
  await expect.poll(() => {
    const runs = playhouse.cli<{ tasks: Record[] }>('task', 'list').tasks.filter(task => task.scheduleSourceTaskID === templateID)
    secondRunID = runs.find(task => task.id !== runID)?.id
    return runs.length
  }, { timeout: 20_000, message: 'Run Now starts another run.' }).toBe(2)
  await expect.poll(() => reviewModes(secondRunID!), { timeout: 60_000, message: 'With the schedule set to PR, a run is in PR mode.' }).toEqual(['pr'])

  await closeScheduledTasksPopover(page)
  await expect(el(`task-card-${runID}`), 'A run is followed on the board.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, RECURRING, 'recurring-runs-appear-on-the-board-as-ordinary-tasks')

  // Open Last Run closes the popover for the run, an ordinary task.
  await expect.poll(() => record(playhouse, templateID).schedule?.lastRunTaskID, { timeout: 10_000 }).toBe(secondRunID)
  await openScheduledTasksPopover(page)
  await clickScheduledTaskMenuItem(page, templateID, `scheduled-task-last-run-${templateID}`)
  await expect(el('task-view-title'), 'Open Last Run opens the run.').toHaveText('Daily standup', { timeout: 15_000 })
  await expect(el('message-composer'), "The run's conversation is open.").toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'The popover closed for the run.').toHaveCount(0)
  await attachScreenshot(page, RECURRING, 'open-last-run-opens-the-schedules-latest-run')
  await el('back-to-board-button').click()
  await expect(el('back-to-board-button'), 'Going back leaves the run.').toHaveCount(0, { timeout: 10_000 })
  await expect(el(`task-card-${secondRunID}`), 'Going back from the run returns to the board.').toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'The popover stays closed after the run.').toHaveCount(0)
  playhouse.cli('schedule', 'clear', templateID)
  await expect(el(`task-card-${templateID}`), 'Clearing the schedule puts the task on the board.').toBeVisible({ timeout: 10_000 })
  expect(playhouse.cli<{ deleted: boolean }>('task', 'delete', templateID).deleted).toBe(true)
  await expect(el(`task-card-${templateID}`), 'The deleted schedule leaves the board.').toHaveCount(0, { timeout: 10_000 })
  // A run whose schedule is gone was in PR mode while PR was the default, so it gets PR saved as its own.
  forgetPreference(playhouse, 'existingTaskPullRequestModesPinned')
  expect(savedMode(runID), 'A run whose schedule was deleted gets PR saved as its own.').toBe('pr')
  await expect.poll(pinPasses, { timeout: 5_000, message: 'Saving PR for existing tasks ran again once its flag was forgotten.' }).toBe(pinPassesBefore + 2)
})

const EDIT = 'test_scheduled_task_edit_and_page_management'
// case-contract: test_scheduled_task_edit_and_page_management | At launch the board's first frame already shows the Scheduled Tasks sidebar button: the window reads the plugins, and the usage the sidebar's bottom sections show, before it builds the board, and the sidebar records what it showed when it first appeared (board.sidebar.shown lists the main sidebar's plugins, Scheduled Tasks among them); plugin list from a freshly started daemon reports the Scheduled Tasks plugin, enabled, at the main sidebar as a popover. The Scheduled Tasks sidebar button opens the Scheduled Tasks popover beside it, over the board, with its content in the popover's first frame and the window staying active while it shows, whose New Task (header, or the button in the empty popover) closes the popover and opens a task conversation with the schedule hint already open on Recurring; opening a scheduled task from it closes it too, so going back returns to the bare board. Opening a scheduled task shows its confirmed prompt with the schedule button on and Send in schedule mode, and its hint shows the saved repeat, day and time; changing its title and repeat in the hint and confirming with Send persists across fresh CLI reads, keeps the time, and starts no turn. Deleting a schedule removes it from schedule list and from the popover. Done in the hint of a task that is already scheduled once saves the moved time at once, without Send, keeping its prompt, Backlog state and Send's schedule mode, starting no turn, and the hint reopens on that time; schedule set without --prompt likewise moves a scheduled task while keeping its prompt and mode, and still rejects a task with no schedule with invalid_argument. Remove in the hint clears a saved schedule as well, turning the clock off and keeping the prompt in the composer, and schedule set rejects --mode, --model or --image without --prompt with invalid_argument. An existing conversation's scheduled message is moved the same way, keeping its prompt, the composer draft and the task's Review state; after it is scheduled, and after the conversation is reopened, the message stays in the composer as its draft and Send sends again while the clock stays on and the hint shows the saved time. Clearing an existing conversation's scheduled message sends nothing; in the hint, Remove leaves the message in the composer, and a composer draft already there is kept. Sending a one-time scheduled task by hand ends its schedule, so a later tick sends nothing more; a recurring template rejects a send with invalid_transition; and clearing a schedule keeps its prompt as the task's draft.
test('test_scheduled_task_edit_and_page_management', async ({ playhouse }) => {
  const claude = playhouse.claudeFixture('claude-fixture-ui-schedule-edit')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  // The native case launches with the repository suggestions folder set (launchApp(defaultParent:)); a send needs it.
  playhouse.cli('settings', 'set-parent', dirname(playhouse.repository()))
  // New Task makes the template with the default provider: Claude, the representative provider whose fixture is installed.
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const plugins = playhouse.cli<{ id: string; enabled: boolean; mount?: string; presentation?: string }[] | { plugins: { id: string; enabled: boolean }[] }>('plugin', 'list')
  const pluginList = Array.isArray(plugins) ? plugins : plugins.plugins
  expect(pluginList.find(plugin => plugin.id === 'scheduled-tasks')?.enabled, 'plugin list reports the Scheduled Tasks plugin, enabled.').toBe(true)
  await openScheduledTasksPopover(page)
  await expect(el('scheduled-tasks-empty'), 'An empty popover says so plainly.').toBeVisible()
  await expect(el('scheduled-tasks-empty-new-task-button'), 'The empty popover offers New Task.').toBeVisible()
  await attachScreenshot(page, EDIT, 'scheduled-tasks-popover-with-no-schedules')

  // The empty-state button and the header button both open the same conversation with the hint on Recurring.
  await el('scheduled-tasks-empty-new-task-button').click()
  await expect(el('schedule-hint'), 'The empty-state New Task opens the conversation with the schedule hint open.').toBeVisible({ timeout: 10_000 })
  await expect(el('schedule-title-field'), 'The empty-state New Task starts on Recurring.').toBeVisible({ timeout: 5_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'New Task closes the popover.').toHaveCount(0)
  await attachScreenshot(page, EDIT, 'empty-state-new-task-opens-the-schedule-hint')
  await closeScheduleHintAndReturnToPage(page)

  await el('scheduled-new-task-button').click()
  await expect(el('schedule-hint'), 'New Task opens the conversation with the schedule hint open.').toBeVisible({ timeout: 10_000 })
  const title = el('schedule-title-field')
  await expect(title, 'The hint starts on Recurring.').toBeVisible({ timeout: 5_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'The header New Task closes the popover.').toHaveCount(0)
  await attachScreenshot(page, EDIT, 'new-task-from-the-popover-opens-with-the-schedule-hint')
  await title.click()
  await page.keyboard.type('Morning summary')
  await el('schedule-done-button').click()
  await expect(el('schedule-hint')).toHaveCount(0)
  await replaceComposerText(page, 'Summarize the week.')
  const send = el('send-message-button')
  await expect(send).toHaveAttribute('aria-label', 'Schedule task', { timeout: 5_000 })
  await send.click()

  await expect(el('board-title'), 'Scheduling the new task returns to the board.').toBeVisible({ timeout: 10_000 })
  await openScheduledTasksPopover(page)
  await expect(page.locator('[data-testid^="scheduled-task-row-"]').first(), 'The reopened popover lists the new schedule.').toBeVisible({ timeout: 10_000 })
  const listed = playhouse.cli<{ tasks: Record[] }>('schedule', 'list').tasks
  expect(listed.length).toBe(1)
  const taskID = listed[0].id
  expect(listed[0].title).toBe('Morning summary')

  // A non-default schedule, so reopening proves the hint loads what was saved.
  playhouse.cli('schedule', 'set', taskID, '--prompt', 'Summarize the week.', '--repeat', 'weekly', '--weekday', 'fri', '--time', '17:15', '--title', 'Morning summary')
  await expect(el(`scheduled-task-summary-${taskID}`)).toHaveText(/^Fridays at 17:15/, { timeout: 10_000 })
  await el(`scheduled-task-open-${taskID}`).click()
  const composer = el('message-composer')
  await expect(composer, 'Editing shows the confirmed prompt.').toHaveText('Summarize the week.', { timeout: 10_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'Opening a schedule closes the popover.').toHaveCount(0)
  await expect(el('schedule-task-button')).toHaveAttribute('data-accessibility-value', 'On')
  await expect(send, 'Send stays in schedule mode while editing.').toHaveAttribute('aria-label', 'Schedule task')
  await attachScreenshot(page, EDIT, 'editing-a-scheduled-task-keeps-send-in-schedule-mode')
  await openScheduleHint(page)
  await expect(title).toHaveValue('Morning summary')
  await expect(el('schedule-summary'), 'The hint shows the saved repeat, day and time.').toHaveText(/^Fridays at 17:15/)
  await title.click()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.type('Weekday summary')
  await el('schedule-repeat-picker').click()
  await page.getByRole('menuitemcheckbox', { name: 'Weekdays' }).or(page.getByRole('menuitem', { name: 'Weekdays' })).first().click()
  await expect(el('schedule-summary')).toHaveText(/^Weekdays at 17:15/, { timeout: 5_000 })
  await attachScreenshot(page, EDIT, 'hint-edited-to-a-new-title-and-repeat')
  await el('schedule-done-button').click()
  await expect(el('schedule-hint')).toHaveCount(0)
  const agentSyncs = () => playhouse.diagnostics().filter(event => event.event === 'scheduler.agent.sync' && event.command === 'schedule.set').length
  const syncsBefore = agentSyncs()
  await send.click()
  await expect.poll(() => record(playhouse, taskID).title, { timeout: 10_000, message: 'Confirming with Send saves the edit.' }).toBe('Weekday summary')
  // The daemon rechecks the scheduler login item after the window's schedule change, so the
  // schedule runs while the app is closed with no native board to register it.
  await expect.poll(agentSyncs, { timeout: 5_000, message: 'Saving a schedule rechecks the scheduler agent.' }).toBeGreaterThan(syncsBefore)
  const edited = record(playhouse, taskID)
  expect(edited.schedule?.recurrence?.preset).toBe('weekdays')
  expect(edited.schedule?.recurrence?.hour, 'The edit keeps the time.').toBe(17)
  expect(edited.schedule?.recurrence?.minute).toBe(15)
  expect(edited.claudeSessionID ?? null).toBeNull()
  expect(edited.codexThreadID ?? null, 'Editing a schedule starts no turn.').toBeNull()
  if (await el('back-to-board-button').isVisible()) await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await openScheduledTasksPopover(page)
  await expect(el(`scheduled-task-title-${taskID}`)).toHaveText('Weekday summary', { timeout: 10_000 })
  // The Login Items notice shows only while macOS waits for approval; a test build has no login item.
  await expect(el('scheduled-tasks-login-items-button')).toHaveCount(0)
  await attachScreenshot(page, EDIT, 'scheduled-tasks-popover-after-editing-the-title-and-repeat')

  const templateSend = playhouse.cliFailure('conversation', 'send', taskID, '--message', 'Run the template.')
  expect(templateSend.code, `A recurring template rejects a send: ${templateSend.message}`).toBe('invalid_transition')
  expect(playhouse.claudePrompts(claude), 'A recurring template never runs itself.').toEqual([])

  await clickScheduledTaskMenuItem(page, taskID, `scheduled-task-delete-${taskID}`)
  const confirm = el('plugin-confirm-button')
  await expect(confirm, 'Delete asks with the plugin confirmation dialog.').toBeVisible({ timeout: 5_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'The popover stays open while Delete asks.').toBeVisible()
  const modal = page.getByRole('alertdialog')
  const backdrop = page.locator('.ph-popover .ph-alert-backdrop')
  await expect(backdrop).toBeVisible()
  await expect(el('plugin-confirm-cancel')).toBeFocused()
  const bounds = (await backdrop.boundingBox())!, dialog = (await modal.boundingBox())!
  expect(Math.abs(dialog.x + dialog.width / 2 - bounds.x - bounds.width / 2)).toBeLessThan(1)
  expect(Math.abs(dialog.y + dialog.height / 2 - bounds.y - bounds.height / 2)).toBeLessThan(1)
  await expect(backdrop).toHaveCSS('background-color', 'rgba(22, 23, 24, 0.61)')
  expect(bounds.width).toBe(400)
  expect(bounds.height).toBe(460)
  await confirm.click({ trial: true })
  await attachScreenshot(page, EDIT, 'delete-asks-inside-the-scheduled-tasks-popover')
  await confirm.click()
  await expect(el(`scheduled-task-row-${taskID}`), 'Deleting removes the row.').toHaveCount(0, { timeout: 10_000 })
  await expect(el('plugin-surface-scheduled-tasks'), 'The popover stays open through the confirmation dialog.').toBeVisible()
  expect(playhouse.cli<{ tasks: unknown[] }>('schedule', 'list').tasks.length).toBe(0)
  await expect(el('scheduled-tasks-empty')).toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, EDIT, 'scheduled-tasks-popover-after-deleting-the-schedule')
  await el('scheduled-tasks-empty-new-task-button').click()
  await expect(el('schedule-hint'), 'The empty-state New Task still opens the schedule hint on an empty popover.').toBeVisible({ timeout: 10_000 })
  await expect(el('schedule-title-field'), 'The empty-state New Task starts on Recurring after a deletion too.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, EDIT, 'empty-popover-new-task-after-deleting-the-schedule')
  await closeScheduleHintAndReturnToPage(page)
  await el('scheduled-new-task-button').click()
  await expect(el('schedule-hint'), 'The header New Task still opens the schedule hint on an empty popover.').toBeVisible({ timeout: 10_000 })
  await expect(el('schedule-title-field'), 'The header New Task starts on Recurring after a deletion too.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, EDIT, 'header-new-task-after-deleting-the-schedule-opens-the-schedule-hint')
  await closeScheduleHintAndReturnToPage(page)

  // A one-time schedule removed in the hint: Send runs the task now and ends the schedule.
  const onceID = createClaudeTask(playhouse, 'Sent by hand')
  const onceAt = new Date(Date.now() + 3_600_000)
  playhouse.cli('schedule', 'set', onceID, '--prompt', 'Tell me a story.', '--once', iso(stepSafeScheduleDate()))
  const onceRow = el(`scheduled-task-open-${onceID}`)
  await expect(onceRow, 'The popover lists the new one-time schedule.').toBeVisible({ timeout: 10_000 })
  await onceRow.click()
  await expect(composer).toHaveText('Tell me a story.', { timeout: 10_000 })
  // Done on an already scheduled task saves the edited time at once, without Send.
  const savedAt = scheduledAt(playhouse, onceID)!
  const movedAt = await moveScheduledTimeInHint(page)
  await attachScreenshot(page, EDIT, 'hint-edited-to-a-later-time-for-a-scheduled-task')
  await attachElementScreenshot(el('schedule-hint'), EDIT, 'edited-schedule-hint-detail')
  await el('schedule-done-button').click()
  await expect(el('schedule-hint')).toHaveCount(0)
  await expect.poll(() => (scheduledAt(playhouse, onceID)?.getTime() ?? 0) > savedAt.getTime(), { timeout: 10_000, message: 'Done saves the edited time without Send.' }).toBe(true)
  const moved = record(playhouse, onceID)
  expect(moved.schedule?.prompt, 'Rescheduling keeps the scheduled prompt.').toBe('Tell me a story.')
  expect(moved.status).toBe('Backlog')
  expect(playhouse.claudePrompts(claude), 'Rescheduling starts no turn.').toEqual([])
  await expect(send, 'Send stays in schedule mode after Done.').toHaveAttribute('aria-label', 'Schedule task')
  await openScheduleHint(page)
  await expect(el('schedule-summary'), 'The hint reopens on the saved time.').toHaveText(movedAt)
  await attachScreenshot(page, EDIT, 'reopened-hint-shows-the-rescheduled-time')
  // Remove clears the saved schedule too, so the clock goes off with Send.
  await el('schedule-remove-button').click()
  await expect(send).toHaveAttribute('aria-label', 'Send message', { timeout: 5_000 })
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  await expect.poll(() => record(playhouse, onceID).schedule ?? null, { timeout: 10_000, message: 'Remove clears the saved schedule.' }).toBeNull()
  await expect(el('schedule-task-button'), 'Removing a saved schedule turns the clock off.').toHaveAttribute('data-accessibility-value', 'Off')
  await expect(composer, 'Removing keeps the prompt in the composer.').toHaveText('Tell me a story.')
  await send.click()
  await expect.poll(() => record(playhouse, onceID).status, { timeout: 60_000, message: 'Send runs the task now.' }).toBe('Review')
  expect(record(playhouse, onceID).schedule, 'A task run after Remove has no schedule.').toBeUndefined()
  const sent = playhouse.claudePrompts(claude).length
  expect(tick(playhouse, new Date(onceAt.getTime() + 300_000)).fired.length, 'A removed schedule sends nothing on a later tick.').toBe(0)
  expect(playhouse.claudePrompts(claude).length).toBe(sent)

  // An existing conversation's scheduled message waits in the composer as its draft, is moved
  // from the hint without restating it, and Send sends again.
  await replaceComposerText(page, 'Send a scheduled follow-up.')
  await openScheduleHint(page)
  await el('schedule-done-button').click()
  await expect(send).toHaveAttribute('aria-label', 'Schedule message', { timeout: 5_000 })
  await send.click()
  await expect.poll(() => record(playhouse, onceID).schedule?.prompt, { timeout: 10_000 }).toBe('Send a scheduled follow-up.')
  await expect(send, 'After scheduling a message, Send sends again.').toHaveAttribute('aria-label', 'Send message', { timeout: 5_000 })
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  await expect(composer, 'The scheduled message stays in the composer.').toHaveText('Send a scheduled follow-up.')
  // A mid-month time again, then reopen so the conversation loads the saved schedule.
  playhouse.cli('schedule', 'set', onceID, '--prompt', 'Send a scheduled follow-up.', '--once', iso(stepSafeScheduleDate()))
  const followUpAt = scheduledAt(playhouse, onceID)!
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await openTask(page, 'Sent by hand')
  await expect(send, 'A reopened conversation with a scheduled message still sends.').toHaveAttribute('aria-label', 'Send message', { timeout: 10_000 })
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  await expect(el('schedule-task-button'), 'The clock shows the conversation has a scheduled message.').toHaveAttribute('data-accessibility-value', 'On')
  await expect(composer, 'The reopened composer shows the scheduled message as its draft.').toHaveText('Send a scheduled follow-up.', { timeout: 10_000 })
  await attachScreenshot(page, EDIT, 'reopened-conversation-with-a-scheduled-message-still-sends')
  await attachElementScreenshot(el('schedule-task-button'), EDIT, 'clock-on-for-the-scheduled-message')
  await attachElementScreenshot(composer, EDIT, 'scheduled-message-waits-in-the-reopened-composer')
  await attachElementScreenshot(send, EDIT, 'send-still-sends')
  const movedFollowUp = await moveScheduledTimeInHint(page)
  await el('schedule-done-button').click()
  await expect(el('schedule-hint')).toHaveCount(0)
  await expect.poll(() => (scheduledAt(playhouse, onceID)?.getTime() ?? 0) > followUpAt.getTime(), { timeout: 10_000, message: 'Done moves the scheduled message.' }).toBe(true)
  const movedTask = record(playhouse, onceID)
  expect(movedTask.schedule?.prompt, 'Moving a scheduled message keeps its prompt.').toBe('Send a scheduled follow-up.')
  expect(movedTask.status).toBe('Review')
  expect(movedTask.savedPrompt, 'Moving a scheduled message keeps it as the draft.').toBe('Send a scheduled follow-up.')
  await expect(composer).toHaveText('Send a scheduled follow-up.')
  await expect(send, 'Moving a scheduled message leaves Send sending.').toHaveAttribute('aria-label', 'Send message')
  await expect(send, 'Send sends the typed message.').toBeEnabled()
  await expect(el('schedule-task-button')).toHaveAttribute('data-accessibility-value', 'On')
  expect(playhouse.claudePrompts(claude).length, 'Moving a scheduled message sends nothing.').toBe(sent)
  await openScheduleHint(page)
  await expect(el('schedule-summary'), "The hint shows the scheduled message's saved time.").toHaveText(movedFollowUp)
  await attachScreenshot(page, EDIT, 'existing-conversation-hint-shows-the-moved-scheduled-message')
  await attachElementScreenshot(el('schedule-hint'), EDIT, 'moved-scheduled-message-hint-detail')
  // Remove cancels the scheduled message and leaves it in the composer.
  await el('schedule-remove-button').click()
  await expect.poll(() => record(playhouse, onceID).schedule ?? null, { timeout: 10_000, message: 'Remove cancels the scheduled message.' }).toBeNull()
  await expect(composer, 'The cancelled message stays in the composer.').toHaveText('Send a scheduled follow-up.', { timeout: 5_000 })
  await expect(el('schedule-task-button')).toHaveAttribute('data-accessibility-value', 'Off')
  expect(playhouse.claudePrompts(claude).length, 'Cancelling a scheduled message sends nothing.').toBe(sent)
  // With a draft typed in the composer, Remove keeps that draft rather than restoring the
  // cancelled message, both on screen and in storage.
  await replaceComposerText(page, 'A typed draft to keep.')
  playhouse.cli('schedule', 'set', onceID, '--prompt', 'Send a scheduled follow-up.', '--once', iso(stepSafeScheduleDate()))
  await expect(el('schedule-task-button')).toHaveAttribute('data-accessibility-value', 'On', { timeout: 10_000 })
  await openScheduleHint(page)
  await el('schedule-remove-button').click()
  await expect.poll(() => record(playhouse, onceID).schedule ?? null, { timeout: 10_000, message: 'Remove cancels the scheduled message.' }).toBeNull()
  await expect(composer, 'Remove keeps a typed draft in the composer.').toHaveText('A typed draft to keep.')
  await expect.poll(() => record(playhouse, onceID).savedPrompt, { timeout: 10_000, message: 'Remove keeps a typed draft as the saved draft.' }).toBe('A typed draft to keep.')
  expect(playhouse.claudePrompts(claude).length, 'Cancelling a scheduled message sends nothing.').toBe(sent)
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await openTask(page, 'Sent by hand')
  await expect(composer, 'The kept draft is still there after reopening.').toHaveText('A typed draft to keep.', { timeout: 10_000 })
  await attachElementScreenshot(composer, EDIT, 'remove-kept-the-typed-draft')

  const clearedID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Cleared schedule', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary')).id
  playhouse.cli('schedule', 'set', clearedID, '--prompt', 'Keep this prompt.', '--once', iso(onceAt))
  const cleared = playhouse.cli<Record>('schedule', 'clear', clearedID)
  expect(cleared.savedPrompt, 'Clearing a schedule keeps its prompt as the draft.').toBe('Keep this prompt.')
  expect(cleared.hasUnsentDraft).toBe(true)
  if (await el('back-to-board-button').isVisible()) await el('back-to-board-button').click()
  await expect(el('plugin-surface-scheduled-tasks'), 'A task opened from the Scheduled Tasks popover returns to the bare board.').toHaveCount(0)
  await expect(el('board-title'), 'The board should show before opening the cleared-schedule task.').toBeVisible({ timeout: 10_000 })
  await openTask(page, 'Cleared schedule')
  await expect(el('message-composer'), 'Clearing a schedule keeps its prompt as the composer draft.').toHaveText('Keep this prompt.', { timeout: 10_000 })
  await attachScreenshot(page, EDIT, 'cleared-schedule-keeps-its-prompt-as-the-composer-draft')
  await el('back-to-board-button').click()
})
