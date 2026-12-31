import { existsSync, writeFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { expectTranscriptEndsWithoutOverscroll, openTask, returnToBoard, scrollMetrics, scrollValue, scrollView, wheel } from './support/transcript'
import {
  conversationRevision, fixtureHistory, fixtureTurnCount, isInView, isOutOfView, latestMessageRow, noTurnIsRunning, renderedFrame,
  replyContaining, transcriptMessage, until, visibleText, windowPageReads
} from './support/transcript-live'

/**
 * Live turns reaching an open transcript: a turn another caller started, shown by a conversation
 * opened after its send (assertTurnProgressReachesReopenedConversation), and a streamed reply the
 * transcript follows at the bottom and stops following once the reader scrolls up.
 *
 * The window sends each message from its composer, as the native cases do; a conversation
 * reopened after the send no longer reads the send's stream and follows the turn through the
 * daemon's conversation watch. The native "other windows" are such a reopened conversation, not a
 * second window.
 */

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}
async function turnProgressReachesReopenedConversation(
  playhouse: Playhouse, caseID: string, provider: 'claude' | 'codex', executableName: string, activityID: string, modelID?: string
) {
  test.setTimeout(240_000)
  const display = provider === 'claude' ? 'Claude' : 'Codex'
  let executable: string
  if (provider === 'claude') {
    executable = playhouse.claudeFixture(executableName)
    playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  } else {
    executable = playhouse.codexFixture(executableName.replace(/^codex-fixture-/, ''))
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  }
  const started = `${executable}.follow-turn-started`, resume = `${executable}.follow-turn-continue`
  const ready = `${executable}.follow-turn-ready`, release = `${executable}.follow-turn-release`
  const title = `${display} followed turn`
  const prompt = 'Please follow-active-turn.'
  const progressText = `${display} is partway through the followed turn.`
  const finalText = `${display} finished the followed turn.`

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', provider).id
  if (modelID) playhouse.cli('conversation', 'model', taskID, 'set', modelID)
  const providerResumeCount = () => Number(fixtureHistory(executable).threadResumeCount ?? 0)
  await openTask(page, title)
  await sendFromComposer(page, prompt)
  try {
    await expect.poll(() => existsSync(started), { timeout: 20_000, message: `The ${display} fixture should hold the turn before any output.` }).toBe(true)
    if (modelID) {
      const turns: any[] = fixtureHistory(executable).turns ?? []
      expect(turns[turns.length - 1]?.modelID, "The window's send should run the turn with the task's selected model.").toBe(modelID)
    }
    await expect(transcriptMessage(page, prompt), 'The sending conversation shows its prompt while the turn runs.').toBeAttached({ timeout: 10_000 })
    // Its reads settle before the count, so only the reopened view's are counted.
    let settledReads = -1
    await expect.poll(() => {
      const reads = windowPageReads(playhouse, taskID)
      const settled = reads === settledReads
      settledReads = reads
      return settled
    }, { timeout: 10_000, intervals: [750], message: "The open view's reads should settle." }).toBe(true)
    // Counted from before the reopened view's first load, which is already a mid-turn read.
    const resumesBeforeReopen = providerResumeCount()
    const pageReadsBeforeReopen = windowPageReads(playhouse, taskID)

    // A reopened conversation is a new view that no longer reads the send's stream.
    await returnToBoard(page)
    await openTask(page, title)
    await expect(transcriptMessage(page, prompt), "The reopened conversation should load the running turn's prompt.").toBeAttached({ timeout: 10_000 })
    await expect.poll(() => windowPageReads(playhouse, taskID) > pageReadsBeforeReopen, { timeout: 10_000, message: 'Reopening should read the newest page.' }).toBe(true)
    expect(await until(() => windowPageReads(playhouse, taskID) > pageReadsBeforeReopen + 1, 3_000),
      'Following the held turn should not read the page the reopen just loaded again.').toBe(false)
    await expect(visibleText(page, progressText), 'No progress exists before the fixture continues.').toHaveCount(0)
    const quietRevision = conversationRevision(playhouse, taskID)

    writeFileSync(resume, 'Show progress.\n')
    await expect.poll(() => existsSync(ready), { timeout: 20_000, message: `The ${display} fixture should hold the turn while its progress is visible.` }).toBe(true)
    await expect(visibleText(page, progressText), "The reopened conversation should show the running turn's commentary without waiting for the turn to end.")
      .toBeAttached({ timeout: 10_000 })
    const runningRow = page.getByTestId(`codex-activity-row-${activityID}`).first()
    await expect(runningRow, 'The reopened conversation should show the running tool row.').toBeAttached({ timeout: 10_000 })
    await expect(runningRow, 'The tool row should still be running while the turn holds.').toHaveAttribute('aria-label', /In progress/)
    expect(existsSync(ready), 'The turn should still be held while its progress shows.').toBe(true)
    await expect(visibleText(page, finalText), 'The final answer must not appear before the turn finishes.').toHaveCount(0)
    await attachScreenshot(page, caseID, `${provider}-reopened-conversation-shows-running-turn-progress`)
    const progressedRevision = conversationRevision(playhouse, taskID)
    expect(progressedRevision, "The running turn's progress should raise the task's conversation revision.").toBeGreaterThan(quietRevision)
    const history = playhouse.cli('conversation', 'history', taskID)
    const texts = (history.messages ?? []).map((message: any) => message.text).filter((text: unknown) => typeof text === 'string')
    expect(texts, "Mid-turn history should hold the running turn's commentary.").toContain(progressText)
    expect(texts, 'Mid-turn history must not hold a final answer yet.').not.toContain(finalText)
    const activity = (history.activities ?? []).find((candidate: any) => candidate.id === activityID)
    expect(activity?.status, 'Mid-turn history should hold the running tool activity.').toBe('inProgress')
    expect(providerResumeCount(), "Following the running turn must read its thread as loaded, not resume it with history's default model.")
      .toBe(resumesBeforeReopen)

    writeFileSync(release, 'Finish the turn.\n')
    await expect(visibleText(page, finalText), 'The reopened conversation should show the final answer once the turn settles.').toBeAttached({ timeout: 30_000 })
    await expect.poll(() => conversationRevision(playhouse, taskID) > progressedRevision, { timeout: 10_000, message: 'The revision should rise again when the turn ends.' }).toBe(true)
    await attachScreenshot(page, caseID, `${provider}-reopened-conversation-shows-the-final-answer`)
  } finally {
    writeFileSync(resume, 'Release after assertion failure.\n')
    writeFileSync(release, 'Release after assertion failure.\n')
  }
}

// case-contract: test_claude_turn_progress_reaches_other_windows_mid_turn | While a Claude Code fixture turn started by another caller is still running, its commentary and tool activity raise the task's conversation revision in the daemon's runtime snapshot, a held turn with no visible output yet leaves that revision unchanged, and mid-turn history, read from Playhouse's own Claude transcript, already returns the prompt, the commentary, and the in-progress tool activity before any final answer. A conversation reopened after its send, and so no longer reading that turn's stream, shows the commentary and the running tool row while the turn is still held, then the final answer once it settles; the revision rises again when the turn ends. Reopening it while the turn holds reads the newest page once: that read, with the task, already holds the running turn's prompt, so following the turn reads no second page.
test('test_claude_turn_progress_reaches_other_windows_mid_turn', async ({ playhouse }) => {
  await turnProgressReachesReopenedConversation(playhouse, 'test_claude_turn_progress_reaches_other_windows_mid_turn',
    'claude', 'claude-fixture-follow-active-turn', 'toolu_follow_active_step')
})

// case-contract: test_codex_turn_progress_reaches_other_windows_mid_turn | While a Codex app-server fixture turn started by another caller is still running, its commentary and tool activity raise the task's conversation revision in the daemon's runtime snapshot, a held turn with no visible output yet leaves that revision unchanged, and mid-turn history, read from Playhouse's own transcript store while the turn holds, already returns the prompt, the commentary, and the in-progress tool activity before any final answer. A conversation reopened after its send, and so no longer reading that turn's stream, shows the commentary and the running tool row while the turn is still held, then the final answer once it settles; the revision rises again when the turn ends. With a non-default model selected, those mid-turn history reads never send thread/resume, since history comes from Playhouse's store. Reopening it while the turn holds reads the newest page once: that read, with the task, already holds the running turn's prompt, so following the turn reads no second page.
test('test_codex_turn_progress_reaches_other_windows_mid_turn', async ({ playhouse }) => {
  await turnProgressReachesReopenedConversation(playhouse, 'test_codex_turn_progress_reaches_other_windows_mid_turn',
    'codex', 'codex-fixture-follow-active-turn', 'item_follow_active_command', 'gpt-6-sol')
})

const FOLLOW = 'test_conversation_follows_latest_streamed_messages'

// case-contract: test_conversation_follows_latest_streamed_messages | While a Claude Code fixture reply streams in held stages below its question, mid-turn CLI/XPC history holds every streamed line before the newest, which Claude may still extend as its answer, once each and in order after the question, with no final line until the reply is released, and the settled turn ends with its final line after every streamed line. In the visible transcript, a reader at the bottom follows the reply: once it outgrows the viewport, the newest streamed line stays in view and the question scrolls away. Scrolling up stops following, so the next stage leaves the reader's position unchanged and its lines out of view; scrolling back to the bottom resumes following, so the next stage's newest line is in view while the turn is still running; reopening the conversation while that turn is still running opens it at that newest line instead of at the question and keeps following, so the next stage's newest line is in view while the turn is still running and the settled turn leaves its final line in view. A short follow-up with a tool call then becomes the newest turn, and the newest history page ends with its question, tool call, and answer after the streamed turn. Scrolled as far down as it goes, the transcript has no blank overscroll: while the held reply outgrows the viewport it ends at its newest line, and the settled reply, whose streamed lines fold into Worked for, and the short follow-up, both once it settles and after the settled conversation is reopened, keep the newest question pinned near the top. Following is shared transcript presentation, so one representative provider covers it.
test('test_conversation_follows_latest_streamed_messages', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.claudeFixture('claude-fixture-stream-follow')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const ready = (stage: number) => `${executable}.stream-follow-ready-${stage}`
  const release = (stage: number) => writeFileSync(`${executable}.stream-follow-release-${stage}`, 'Continue.\n')
  const title = 'Streamed follow turn'
  const prompt = 'Please stream-follow-latest.'

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const line = (number: number) => replyContaining(page, `Streamed follow line ${String(number).padStart(2, '0')}:`)
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const finalLine = replyContaining(page, 'Streamed follow reply finished.')
  await openTask(page, title)
  await expect(page.getByTestId('message-composer')).toBeVisible({ timeout: 10_000 })
  // The opening history load re-pins the newest turn when it lands; sending first lets that
  // pin land after the reply outgrew the viewport, which is not "at the bottom".
  await expect.poll(async () => (await scrollView(page).count()) > 0 && await scrollValue(page) !== 'Loading conversation history', {
    timeout: 15_000, message: 'The conversation should finish loading before the message is sent.'
  }).toBe(true)
  await sendFromComposer(page, prompt)
  const inView = (candidate: ReturnType<typeof line>) => isInView(page, candidate)
  const outOfView = (candidate: ReturnType<typeof line>) => isOutOfView(page, candidate)
  try {
    // At the bottom when the reply starts, the transcript follows it past its question.
    // Claude's newest text is shown once something follows it, so each held stage shows
    // every line but its last.
    await expect.poll(() => existsSync(ready(1)), { timeout: 20_000, message: 'The fixture should hold the first streamed stage.' }).toBe(true)
    await expect(line(19), "The first stage's lines should stream into the transcript.").toBeAttached({ timeout: 10_000 })
    expect(await until(() => inView(line(19)), 5_000), 'Following the bottom should keep the newest streamed line in view.').toBe(true)
    const question = transcriptMessage(page, prompt)
    expect(await outOfView(question), 'A reply taller than the viewport should carry the question out of view while following.').toBe(true)
    await attachScreenshot(page, FOLLOW, 'Following the newest streamed line')

    release(1)
    await expect.poll(() => existsSync(ready(2)), { timeout: 20_000, message: 'The fixture should hold the second streamed stage.' }).toBe(true)
    await expect(line(27)).toBeAttached({ timeout: 10_000 })
    expect(await until(() => inView(line(27)), 5_000), 'Following should continue as later lines arrive.').toBe(true)

    // Scrolling up stops following: the next stage leaves the reader where they were.
    for (let step = 0; step < 10; step++) {
      if (await outOfView(line(27))) break
      await wheel(page, -200)
    }
    expect(await outOfView(line(27)), 'Scrolling up should move the newest line out of view.').toBe(true)
    // The lowest line still in view marks the reader's position; record it once the wheel settles.
    const lowestInView = async () => {
      for (let number = 26; number >= 1; number--) if (await inView(line(number))) return line(number)
      return undefined
    }
    let readingFrame = ''
    await until(async () => {
      const candidate = await lowestInView()
      const frame = JSON.stringify(candidate ? await renderedFrame(candidate) : null)
      const settled = frame === readingFrame
      readingFrame = frame
      return settled
    }, 3_000)
    const readingLine = await lowestInView()
    expect(readingLine, 'Scrolling up should leave earlier lines in view to read.').toBeTruthy()
    const readingTop = (await renderedFrame(readingLine!))!.y
    release(2)
    await expect.poll(() => existsSync(ready(3)), { timeout: 20_000, message: 'The fixture should hold the third streamed stage.' }).toBe(true)
    // The transcript can virtualize the new row while the reader is scrolled up.
    await expect.poll(() => (playhouse.cli('conversation', 'history', taskID).messages ?? [])
      .some((message: any) => String(message.text ?? '').startsWith('Streamed follow line 35:')), {
      timeout: 10_000, message: 'The third stage should reach history while the reader stays above it.'
    }).toBe(true)
    // Give a wrongly resumed follow time to move the viewport before judging it.
    await until(async () => !(await outOfView(line(35))), 2_000)
    expect(await outOfView(line(35)), 'After scrolling up, new lines should arrive below without pulling the reader down.').toBe(true)
    const readingAfter = (await renderedFrame(readingLine!))?.y ?? Number.NaN
    expect(Math.abs(readingAfter - readingTop), 'The line being read should stay where it was while new lines arrive below.').toBeLessThanOrEqual(4)
    await attachScreenshot(page, FOLLOW, 'Scrolled up while the reply keeps streaming')

    // Scrolling back to the bottom resumes following.
    for (let step = 0; step < 30; step++) {
      if (await inView(line(35))) break
      await wheel(page, 300)
    }
    for (let step = 0; step < 3; step++) await wheel(page, 300)
    expect(await inView(line(35)), 'Scrolling down should reach the newest line.').toBe(true)
    release(3)
    await expect.poll(() => existsSync(ready(4)), { timeout: 20_000, message: 'The fixture should hold the fourth streamed stage.' }).toBe(true)
    await expect(line(43), "The fourth stage's lines should stream in.").toBeAttached({ timeout: 10_000 })
    expect(await until(() => inView(line(43)), 5_000),
      'Back at the bottom, following should resume and keep the newest line in view while the turn runs.').toBe(true)
    await attachScreenshot(page, FOLLOW, 'Following resumed at the bottom')
    // The held reply is far taller than the viewport, so its bottom is its newest line.
    // The fixture sends 20 + 8 + 8 + 8 lines before holding stage four.
    await expect(line(44)).toBeAttached()
    await expectTranscriptEndsWithoutOverscroll(page, question, line(44), false)
    // A conversation reopened while its turn is still running opens at the newest line, not
    // at the turn's question, and follows the reply from there.
    await page.getByTestId('back-to-board-button').click()
    await expect(page.getByTestId('board-title'), 'The running conversation should return to the board before reopening.').toBeVisible({ timeout: 10_000 })
    await openTask(page, title)
    expect(await until(() => inView(line(43)), 15_000), 'A conversation reopened mid-turn should open at its newest line.').toBe(true)
    expect(await outOfView(question), 'A conversation reopened mid-turn should open at the end of the reply, past its question.').toBe(true)
    await attachScreenshot(page, FOLLOW, 'Reopened running conversation opens at its newest line')
    // Nothing scrolls from here on: only following keeps the next stage's lines in view.
    release(4)
    await expect.poll(() => existsSync(ready(5)), { timeout: 20_000, message: 'The fixture should hold the fifth streamed stage.' }).toBe(true)
    await expect(line(51), "The fifth stage's lines should stream into the reopened conversation.").toBeAttached({ timeout: 10_000 })
    expect(await until(() => inView(line(51)), 5_000), 'A conversation reopened mid-turn should keep following the reply while it runs.').toBe(true)
    expect(await outOfView(line(35)), 'Following the reopened reply should carry its earlier lines out of view.').toBe(true)
    await attachScreenshot(page, FOLLOW, 'Reopened running conversation keeps following')
    release(5)
    await expect(finalLine, 'The final line should arrive once the reply is released.').toBeAttached({ timeout: 30_000 })
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000, message: "The streamed turn and its outcome reminder should settle." }).toBe(true)
    expect(await until(() => inView(finalLine), 10_000), 'The settled turn should leave its final line in view.').toBe(true)
    // Settling folds the streamed lines into Worked for, so the settled turn fits the
    // viewport again and its question returns to the top.
    await expectTranscriptEndsWithoutOverscroll(page, question, latestMessageRow(playhouse, page, taskID), false)
    await attachScreenshot(page, FOLLOW, 'Scrolled to the bottom of the settled reply')
    // A scroll smaller than the "at the bottom" tolerance is still the reader's: nothing pulls it back.
    const resting = (await scrollMetrics(page)).top
    await wheel(page, -8)
    await page.waitForTimeout(500)
    expect((await scrollMetrics(page)).top, 'A small scroll up from the bottom stays where the reader left it.').toBeLessThan(resting - 4)

    // A follow-up whose turn fits the viewport is pinned to the top, and the space below it
    // is sized from the turn as it settles, tool row and answer included, not from the
    // question alone at the moment it was sent.
    const followUp = 'Summarize the release notes.'
    const closing = page.locator('[role="group"][aria-label*="Tell me if you want the upgrade command."]').first()
    await sendFromComposer(page, followUp)
    await expect.poll(async () => fixtureTurnCount(executable, followUp) > 0 && await noTurnIsRunning(playhouse, page), {
      timeout: 30_000, message: 'The follow-up turn should finish.'
    }).toBe(true)
    await expect(closing, "The follow-up's answer should render.").toBeAttached({ timeout: 10_000 })
    await expectTranscriptEndsWithoutOverscroll(page, transcriptMessage(page, followUp), latestMessageRow(playhouse, page, taskID), false)
    await attachScreenshot(page, FOLLOW, 'Scrolled to the bottom after a short follow-up')

    // Reopening the settled conversation is a fresh view that opens on the newest turn, with
    // the earlier one held back above it; scrolling straight down must reach the same end.
    await returnToBoard(page)
    await openTask(page, title)
    await expect(closing, 'The reopened conversation should show the newest answer.').toBeAttached({ timeout: 10_000 })
    await expectTranscriptEndsWithoutOverscroll(page, transcriptMessage(page, followUp), latestMessageRow(playhouse, page, taskID), false)
    await attachScreenshot(page, FOLLOW, 'Reopened conversation scrolled to the bottom')
  } finally {
    for (let stage = 1; stage <= 5; stage++) if (existsSync(ready(stage))) release(stage)
  }
})
