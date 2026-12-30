import type { Locator, Page } from '@playwright/test'
import { rmSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { fixtureTurnCount, noTurnIsRunning, transcriptContains } from './support/transcript-live'
import { disclosure, disclosureValue, exists, labelOf, openToolCallGroup, reveal, scrollTranscriptUntilExists, touch } from './support/transcript-tools'
import { sendFromComposer } from './support/turns'

/**
 * Claude Code's image resize notes (Electron 09): port of
 * PlayhouseUITests+Cases26.test_claude_image_resize_notes_attach_to_their_tool_calls with the same
 * Claude fixture (claude-fixture-ui-resize-notes, RESIZE_NOTE_READS in claude-code-fixture.py).
 * Each Read call's row carries its note as a caption, on the running turn, in the finished turn's
 * Worked for list, inline after a later turn and after reopening, and in the agent's read-only window.
 */

const CASE = 'test_claude_image_resize_notes_attach_to_their_tool_calls'

// Match RESIZE_NOTE_READS and UNMATCHED_RESIZE_NOTE in scripts/fixtures/claude-code-fixture.py.
const notes: Record<string, string> = {
  toolu_resize_board: '[Image: original 2560x1640, displayed at 2404x1540. Multiply coordinates by 1.06 to map to original image.]',
  toolu_resize_detail: '[Image: original 3000x1800, displayed at 2473x1484. Multiply coordinates by 1.21 to map to original image.]'
}
const captions: Record<string, string> = {
  toolu_resize_board: 'Image resized 2560×1640 → 2404×1540 (×1.06)',
  toolu_resize_detail: 'Image resized 3000×1800 → 2473×1484 (×1.21)'
}
const unmatched = '[Image: original 4000x3000, displayed at 2000x1500. Multiply coordinates by 2.00 to map to original image.]'
const shortNotice = '[Your previous response had no visible output. Please continue and produce a user-visible response.]'

/** Automatic messages: identifier BEGINSWITH playhouse-message-label-. */
const automaticMessageCount = (page: Page) => page.locator('[data-testid^="playhouse-message-label-"]').count()

/** assertCaptions: each Read call shows its own caption, and no note's raw text is a bubble or row text. */
async function expectCaptions(page: Page, prefix: string, state: string) {
  for (const [id, caption] of Object.entries(captions)) {
    const note = page.getByTestId(`${prefix}-${id}`)
    expect(await scrollTranscriptUntilExists(page, note), `${state}: the Read call ${id} shows its resize note.`).toBe(true)
    await expect(note, `${state}: each call shows its own caption.`).toHaveText(caption)
  }
  for (const note of Object.values(notes)) {
    expect(await transcriptContains(page, note), `${state}: the note's raw text is no bubble or row text: ${note}`).toBe(false)
  }
}

/** assertAutomaticMessageBubble: the newest history message containing `text` is an automatic message from `sender`. */
async function expectAutomaticMessageBubble(page: Page, playhouse: Playhouse, taskID: string, text: string, sender: string) {
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const sent = messages.filter(message => message.role === 'user' && String(message.text ?? '').includes(text)).at(-1)
  expect(sent, `History should hold the automatic message containing: ${text}`).toBeTruthy()
  const bubble = page.getByTestId(`playhouse-message-${sent.id}`)
  expect(await scrollTranscriptUntilExists(page, bubble), 'The message renders as an automatic message.').toBe(true)
  const label = page.getByTestId(`playhouse-message-label-${sent.id}`)
  await expect(label, 'The automatic message carries its label.').toBeAttached({ timeout: 5_000 })
  await expect(label, `The label says the message is automatic from ${sender}.`).toContainText(`Automatic message from ${sender}`)
  await expect(page.getByTestId(`user-message-${sent.id}`), "An automatic message is not rendered as the user's own bubble.").toHaveCount(0)
}

/** openLatestCalls: the finished turn's Worked for list, opened, with the Read group expanded. */
async function openLatestCalls(page: Page) {
  const control = disclosure(page)
  await expect.poll(async () => (await control.count()) > 0 && (await labelOf(control)).startsWith('Worked for'), {
    timeout: 15_000, message: 'The finished turn offers its Worked for list.'
  }).toBe(true)
  // The live turn's open list folds closed when its answer arrives; open it again.
  for (let attempt = 0; attempt < 2 && await disclosureValue(page) !== 'Expanded, down chevron'; attempt++) {
    expect(await scrollTranscriptUntilExists(page, control)).toBe(true)
    await reveal(control)
    await control.first().click()
    await expect.poll(() => disclosureValue(page), { timeout: 5_000 }).toBe('Expanded, down chevron').catch(() => {})
  }
  expect(await disclosureValue(page), "The finished turn's Worked for list opens.").toBe('Expanded, down chevron')
  await openGroupIfShown(page, 'codex-activity-tool-group-toolu_resize_board')
}

async function openGroupIfShown(page: Page, testID: string) {
  if (await page.getByTestId(testID).waitFor({ state: 'attached', timeout: 3_000 }).then(() => true, () => false)) await openToolCallGroup(page, testID)
}

// case-contract: test_claude_image_resize_notes_attach_to_their_tool_calls | When Claude Code shrinks the images two parallel Read calls return, each synthetic resize note it adds right after that call's tool_result is recorded on that call, matched by the sizes the tool_result reports, not as an automatic message: the streamed activity updates, fresh CLI/XPC history, a read after the daemon restarts and the presentation read carry each note as its own call's resultNote, and no message holds a matched note. A resize note that doesn't directly follow a tool_result with its sizes still streams and stays in history as an automatic message from Claude Code, so it is never dropped. An agent's own Read in its sidechain file keeps its resize note, linked to the tool_result line by parentUuid, as that call's resultNote in the agent's history, which holds no message for it. A later turn's non-image Claude Code notice is still recorded and shown as an automatic message from Claude Code, and the earlier calls keep their notes. In the transcript each Read row shows its own caption (Image resized 2560×1640 → 2404×1540 (×1.06), Image resized 3000×1800 → 2473×1484 (×1.21)) under the call: on the running turn's row as soon as its note streams, in the finished turn's Worked for list, and inline once a later turn follows, with no automatic message bubble for either; the agent's window shows its Read with the caption Image resized 1920×1200 → 1568×980 (×1.22), and reopening the task shows the same captions. Only Claude Code adds such a note to the stream; Codex keeps its resize notice as an internal developer item its app-server never reports, so Claude is the only provider.
test('test_claude_image_resize_notes_attach_to_their_tool_calls', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-resize-notes')
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Resize notes', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  expect(taskID).toBeTruthy()
  // The fixture writes the agent's own work where Claude Code keeps its session files.
  const claudeConfig = join(playhouse.dataDirectory, 'claude-config')
  Object.assign(playhouse.env, { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable, CLAUDE_CONFIG_DIR: claudeConfig, PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR: claudeConfig })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const hold = executable + '.resize-note'
  try {
    // The resize turn, sent from the open task: the first Read's caption shows while the turn still runs.
    await openTask(page, 'Resize notes')
    touch(hold + '-pause')
    await sendFromComposer(page, 'Read the two large screenshots.')
    await expect.poll(() => exists(hold + '-ready'), { timeout: 20_000, message: 'The fixture holds the turn after the first note.' }).toBe(true)
    await openGroupIfShown(page, 'codex-activity-tool-group-toolu_resize_board')
    const liveNote = page.getByTestId('codex-activity-note-toolu_resize_board')
    expect(await scrollTranscriptUntilExists(page, liveNote, 10_000), "The running turn's Read row shows its note as soon as it streams.").toBe(true)
    await expect(liveNote).toHaveText(captions.toolu_resize_board)
    expect(await transcriptContains(page, notes.toolu_resize_board), 'The streamed note is no bubble.').toBe(false)
    expect(await automaticMessageCount(page), 'No automatic message while only the matched note streamed.').toBe(0)
    await attachScreenshot(page, CASE, 'resize-notes-0-live-caption')
    touch(hold + '-release')
    await expect.poll(async () => fixtureTurnCount(executable, 'Read the two large screenshots.') === 1 && await noTurnIsRunning(playhouse, page), {
      timeout: 30_000, message: 'The resize turn should finish once released.'
    }).toBe(true)
    for (const suffix of ['-pause', '-ready', '-release']) rmSync(hold + suffix, { force: true })

    // The finished turn: each Read in the Worked for list carries its own caption.
    await openLatestCalls(page)
    await expectCaptions(page, 'codex-activity-note', 'Worked for')
    // The note no call reported stays the one automatic message from Claude Code.
    await expectAutomaticMessageBubble(page, playhouse, taskID, unmatched, 'Claude Code')
    expect(await automaticMessageCount(page), 'Only the unmatched note is an automatic message; the matched notes have no bubble.').toBe(1)
    await attachScreenshot(page, CASE, 'resize-notes-1-worked-for-captions')
    const workedForRow = page.getByTestId('codex-activity-row-toolu_resize_board')
    expect(await scrollTranscriptUntilExists(page, workedForRow)).toBe(true)
    await attachElementScreenshot(workedForRow, CASE, 'resize-notes-1-board-row-closeup')

    // The agent's window shows its own Read with the note from its sidechain file.
    const agentRow = page.getByTestId('codex-subagent-row-toolu_resize_agent')
    expect(await scrollTranscriptUntilExists(page, agentRow), 'The agent the turn ran is listed.').toBe(true)
    await agentRow.getByTestId('subagent-row-chevron').first().click()
    const panel = page.getByTestId('subagent-conversation-panel')
    await expect(panel, "The agent's arrow opens its window.").toBeVisible({ timeout: 5_000 })
    const agentNote = panel.getByTestId('conversation-tool-call-note-toolu_resize_sub_read')
    await expect(agentNote, "The agent's Read shows its resize note.").toBeVisible({ timeout: 10_000 })
    await expect(agentNote).toHaveText('Image resized 1920×1200 → 1568×980 (×1.22)')
    expect(await panel.getByText('Multiply coordinates by 1.22').count(), "The agent's note is no message in its window.").toBe(0)
    expect(await panel.locator('[aria-label*="Multiply coordinates by 1.22"]').count(), "The agent's note is no message in its window.").toBe(0)
    await attachScreenshot(page, CASE, 'resize-notes-2-agent-window-caption')
    await panel.getByTestId('subagent-back-button').click()
    await expect(panel).toHaveCount(0, { timeout: 5_000 })

    // A later turn's ordinary notice is still a bubble, and the earlier calls render inline with their captions.
    await sendFromComposer(page, 'Hand off with a short Claude Code notice.')
    await expect.poll(async () => fixtureTurnCount(executable, 'Hand off with a short Claude Code notice.') === 1 && await noTurnIsRunning(playhouse, page), {
      timeout: 30_000, message: 'The notice turn should finish.'
    }).toBe(true)
    await expectAutomaticMessageBubble(page, playhouse, taskID, shortNotice, 'Claude Code')
    await openGroupIfShown(page, 'conversation-tool-group-toolu_resize_board')
    await expectCaptions(page, 'conversation-tool-call-note', 'Inline after a later turn')
    await expect.poll(() => automaticMessageCount(page), { timeout: 5_000, message: 'The unmatched note and the later notice are the only automatic messages.' }).toBe(2)
    const boardRow: Locator = page.getByTestId('conversation-tool-call-toolu_resize_board')
    expect(await scrollTranscriptUntilExists(page, boardRow)).toBe(true)
    expect(await labelOf(boardRow), 'The caption sits on the Read call\'s row.').toContain('Read')
    await attachScreenshot(page, CASE, 'resize-notes-3-inline-captions')
    await attachElementScreenshot(boardRow, CASE, 'resize-notes-3-inline-board-row-closeup')

    // Reopening the task shows the same captions.
    await returnToBoard(page)
    await openTask(page, 'Resize notes')
    await openGroupIfShown(page, 'conversation-tool-group-toolu_resize_board')
    await expectCaptions(page, 'conversation-tool-call-note', 'After reopening')
    await attachScreenshot(page, CASE, 'resize-notes-4-captions-after-reopen')
  } finally {
    touch(hold + '-release')
  }
})
