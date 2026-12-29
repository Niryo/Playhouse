import { existsSync, rmSync, writeFileSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard, scrollView } from './support/transcript'
import { fixtureTurnCount, frame, revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'
import { noTurnIsRunning } from './support/transcript-live'

/**
 * assertAutomaticMessageBubble: the newest history message containing `text` renders as an
 * automatic message from `sender`, with its label, and not as the user's own bubble.
 */
async function expectAutomaticMessageBubble(page: Page, playhouse: Playhouse, taskID: string, text: string, sender: string): Promise<Locator> {
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const sent = messages.filter(message => message.role === 'user' && String(message.text ?? '').includes(text)).at(-1)
  expect(sent, `History should hold the automatic message containing: ${text}`).toBeTruthy()
  const bubble = page.getByTestId(`playhouse-message-${sent.id}`)
  await expect(bubble, 'The message renders as an automatic message.').toBeAttached({ timeout: 10_000 })
  const label = page.getByTestId(`playhouse-message-label-${sent.id}`)
  await expect(label, 'The automatic message carries its label.').toBeAttached({ timeout: 5_000 })
  await expect(label, `The label says the message is automatic from ${sender}.`).toContainText(`Automatic message from ${sender}`)
  await expect(page.getByTestId(`user-message-${sent.id}`), "An automatic message is not rendered as the user's own bubble.").toHaveCount(0)
  return bubble
}

/** sendFromComposer: types the message in the composer, then presses an enabled Send that starts a new turn. */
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

/** setPlanMode: the Plan button turns plan mode on or off. */
async function setPlanMode(page: Page, on: boolean) {
  const plan = page.getByTestId('conversation-plan-button')
  await expect(plan, 'The composer should show its Plan button.').toBeVisible({ timeout: 10_000 })
  if ((await plan.getAttribute('data-accessibility-value') === 'On') !== on) await plan.click()
  await expect(plan, `The Plan button should turn plan mode ${on ? 'on' : 'off'}.`).toHaveAttribute('data-accessibility-value', on ? 'On' : 'Off', { timeout: 5_000 })
}

/** relaunchApp: the window closes and opens again on the same profile and daemon. */
async function relaunch(playhouse: Playhouse, app: Awaited<ReturnType<Playhouse['launch']>>) {
  await app.close()
  const next = await playhouse.launch()
  const page = await next.firstWindow()
  page.on('pageerror', error => console.error(error))
  return { app: next, page }
}

// case-contract: test_codex_message_timestamps | Playhouse stores each Codex message with the time it recorded it, and fresh CLI/XPC reads and app restarts show that same stored time. A timestamp in the provider's own thread history has no effect, because history is read only from Playhouse's store.
test('test_codex_message_timestamps', async ({ playhouse }) => {
  const CASE = 'test_codex_message_timestamps'
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const marker = `${executable}.provider-timestamp`
  rmSync(marker, { force: true })
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Codex timestamp UI'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)
  await sendFromComposer(page, 'Check message time.')
  const storedReply = () => (playhouse.cli('conversation', 'history', taskID).messages as any[]).filter(message => message.role === 'assistant').at(-1)
  // The composer's send reaches the daemon asynchronously: the turn has run once its reply is stored.
  await expect.poll(async () => !!storedReply() && await noTurnIsRunning(playhouse, page), { timeout: 20_000, message: 'The turn should settle before its stored time is read.' }).toBe(true)
  const reply = storedReply()
  expect(reply, 'The turn stored a reply.').toBeTruthy()
  const recordedAt = Date.parse(reply.createdAt)
  expect(Number.isNaN(recordedAt), 'The reply carries its stored time.').toBe(false)
  expect(Math.abs(Date.now() - recordedAt), 'The reply carries the time Playhouse stored it.').toBeLessThan(120_000)
  // The stored time as hour and minute in the window's own locale, as the native case formats it.
  const recordedLabel = await page.evaluate(iso => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }), reply.createdAt as string)
  await expect(page.getByTestId(`message-time-${reply.id}`)).toBeAttached({ timeout: 15_000 })

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  const timestamp = page.getByTestId(`message-time-${reply.id}`)
  await expect(timestamp).toBeAttached({ timeout: 10_000 })
  await expect(timestamp, 'A restart shows the stored time.').toHaveText(recordedLabel)
  expect((await timestamp.boundingBox())!.height).toBeLessThanOrEqual(14)
  await attachScreenshot(page, CASE, 'restored-codex-timestamp')
  await attachElementScreenshot(timestamp, CASE, 'restored-codex-timestamp-detail')

  // The provider's own thread history now carries a different time; history never reads it.
  writeFileSync(marker, '')
  expect(storedReply().createdAt).toBe(reply.createdAt)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  const storedTimestamp = page.getByTestId(`message-time-${reply.id}`)
  await expect(storedTimestamp).toBeAttached({ timeout: 10_000 })
  await expect(storedTimestamp, 'A provider-supplied time does not replace the stored one.').toHaveText(recordedLabel)
  await attachScreenshot(page, CASE, 'stored-codex-timestamp-unaffected-by-provider-history')
  rmSync(marker, { force: true })
})

// case-contract: test_claude_long_automatic_notice_is_compact | A Claude Code synthetic notice longer than the automatic message preview stays whole: the streamed steered message and fresh CLI/XPC history carry every line of it under the Claude Code notice marker, between the turn's answer and Claude's reply, and a short notice is recorded unchanged too. In the transcript the long notice renders as an automatic message from Claude Code collapsed to an eight-line preview ending in an ellipsis, with a Show more control whose accessibility label names expanding the automatic message; expanding the streamed notice while its turn still runs reveals all of its text and survives the reload that gives it its history id and the reload after a later turn, and collapsing restores the preview. A short notice shows in full with no control or preview, the user's own prompts never get one, the bubble's accessibility label keeps the full text, and reopening the task shows the long notice collapsed again. The preview is Playhouse-owned presentation shared by every automatic message whatever the provider, and only Claude Code injects a synthetic message inside a turn, so Claude is the representative provider.
test('test_claude_long_automatic_notice_is_compact', async ({ playhouse }) => {
  const CASE = 'test_claude_long_automatic_notice_is_compact'
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-long-notice')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const title = 'Long handoff notice'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const longPrompt = 'Hand off with a long Claude Code notice.'
  const shortPrompt = 'Hand off with a short Claude Code notice.'
  const shortNotice = '[Your previous response had no visible output. Please continue and produce a user-visible response.]'
  const historyMessageID = (predicate: (message: any) => boolean): string => {
    const id = (playhouse.cli('conversation', 'history', taskID).messages as any[]).filter(predicate).at(-1)?.id
    expect(id, 'History holds the message.').toBeTruthy()
    return id
  }
  /** sendTurn: sends from the composer and waits for the fixture's turn to finish. */
  async function sendTurn(prompt: string, count: number) {
    await sendFromComposer(page, prompt)
    await expect.poll(async () => fixtureTurnCount(executable, prompt) === count && await noTurnIsRunning(playhouse, page) &&
      await page.getByTestId('pause-response-button').count() === 0, {
      timeout: 30_000, message: `The turn ${prompt} should finish.`
    }).toBe(true)
  }

  // A short notice, loaded from history: whole, with no preview and no control.
  playhouse.cli('conversation', 'send', taskID, '--message', shortPrompt)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, title)
  const toggles = page.locator('[data-testid^="automatic-message-toggle-"]')
  await expectAutomaticMessageBubble(page, playhouse, taskID, shortNotice, 'Claude Code')
  const shortID = historyMessageID(message => String(message.text ?? '').includes(shortNotice))
  await expect(page.getByTestId(`automatic-message-preview-${shortID}`), 'A notice that fits the preview shows in full, with no misleading ellipsis.')
    .toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId(`automatic-message-toggle-${shortID}`), 'A short notice has no expand control.').toHaveCount(0)

  // A long notice, streamed into the open task while its turn still runs: collapsed to its preview.
  const hold = `${executable}.handoff-notice`
  writeFileSync(`${hold}-pause`, '')
  try {
    await sendFromComposer(page, longPrompt)
    await expect.poll(() => existsSync(`${hold}-ready`), { timeout: 20_000, message: 'The fixture holds the turn after the notice.' }).toBe(true)
    const streamedToggle = toggles.first()
    const streamedPreview = page.locator('[data-testid^="automatic-message-preview-"]').first()
    await expect(streamedToggle, 'The streamed long notice offers an expand control.').toBeAttached({ timeout: 10_000 })
    await expect(streamedPreview, 'The streamed long notice starts collapsed to its preview.').toBeAttached()
    await expect(streamedToggle).toHaveAttribute('aria-label', 'Expand automatic message to show all text')
    await expect(streamedToggle).toHaveAttribute('data-accessibility-value', 'collapsed')
    // Eight 16-point lines with their spacing, never the notice's 25 lines.
    const streamedPreviewBox = (await frame(streamedPreview))!
    expect(streamedPreviewBox.height, `The preview shows several lines: ${JSON.stringify(streamedPreviewBox)}`).toBeGreaterThan(120)
    expect(streamedPreviewBox.height, `The preview stops at eight lines: ${JSON.stringify(streamedPreviewBox)}`).toBeLessThan(240)
    await expect(streamedPreview, 'The preview ends in an ellipsis.').toHaveText(/…$/)
    expect(await revealInConversation(page, streamedPreview)).toBe(true)
    await expect(streamedPreview).toBeInViewport({ ratio: 0.95 })
    await expect(streamedToggle).toBeInViewport()
    await attachScreenshot(page, CASE, 'long-notice-1-collapsed-while-streaming')
    const streamedToggleID = await streamedToggle.getAttribute('data-testid')
    await streamedToggle.click()
    await expect.poll(async () => (await page.locator('[data-testid^="automatic-message-preview-"]').count()) === 0 &&
      (await page.locator(`[data-testid="${streamedToggleID}"]`).getAttribute('data-accessibility-value').catch(() => null)) === 'expanded', {
      timeout: 5_000, message: 'Expanding the streamed notice shows all of it.'
    }).toBe(true)
    await attachScreenshot(page, CASE, 'long-notice-2-expanded-while-streaming')

    // Releasing the turn ends it; the reload gives the notice its history id and keeps it expanded.
    writeFileSync(`${hold}-release`, '')
    await expect.poll(async () => fixtureTurnCount(executable, longPrompt) === 1 && await noTurnIsRunning(playhouse, page), {
      timeout: 30_000, message: 'The long notice turn should finish.'
    }).toBe(true)
    for (const suffix of ['-pause', '-ready', '-release']) rmSync(hold + suffix, { force: true })
    const longBubble = await expectAutomaticMessageBubble(page, playhouse, taskID, 'Handoff context ends here.', 'Claude Code')
    const longID = historyMessageID(message => String(message.text ?? '').includes('Handoff context ends here.'))
    const bubbleLabel = (await longBubble.getAttribute('aria-label')) ?? ''
    expect(bubbleLabel.includes('Handoff context line 01:') && bubbleLabel.includes('Handoff context ends here.'),
      `The bubble's accessibility label keeps the whole notice: ${bubbleLabel}`).toBe(true)
    expect((await scrollView(page).innerText()).includes('Claude Code automatic notice:') ||
      (await page.locator('[aria-label*="Claude Code automatic notice:"]').count()) > 0, "The notice's marker line is never shown.").toBe(false)
    const preview = page.getByTestId(`automatic-message-preview-${longID}`)
    const toggle = page.getByTestId(`automatic-message-toggle-${longID}`)
    await expect(toggle, 'The reloaded notice keeps its control.').toBeAttached({ timeout: 10_000 })
    expect(streamedToggleID, 'The notice was expanded under its streamed id, before history gave it its own.').not.toBe(`automatic-message-toggle-${longID}`)
    await expect(toggle, "Expanding the streamed notice survives the turn's reload.").toHaveAttribute('data-accessibility-value', 'expanded')
    await expect(toggle).toHaveAttribute('aria-label', 'Collapse automatic message')
    await expect(preview).toHaveCount(0)
    const expandedHeight = (await frame(longBubble))!.height
    await attachElementScreenshot(longBubble, CASE, 'long-notice-3-expanded-bubble')

    await toggle.click()
    await expect.poll(async () => (await preview.count()) > 0 && (await toggle.getAttribute('data-accessibility-value')) === 'collapsed', {
      timeout: 5_000, message: 'Collapsing restores the preview.'
    }).toBe(true)
    await expect(toggle).toHaveAttribute('aria-label', 'Expand automatic message to show all text')
    expect((await frame(longBubble))!.height, 'The collapsed notice hides most of its lines.').toBeLessThan(expandedHeight - 250)
    expect((await frame(preview))!.height, 'The preview stops at eight lines.').toBeLessThan(240)
    await attachElementScreenshot(longBubble, CASE, 'long-notice-4-collapsed-bubble')
    await toggle.click()
    await expect.poll(async () => (await preview.count()) === 0 && (await toggle.getAttribute('data-accessibility-value')) === 'expanded', { timeout: 5_000 }).toBe(true)

    // A later turn reloads the transcript; the reader's expansion survives it.
    await sendTurn(shortPrompt, 2)
    const latestPromptID = historyMessageID(message => message.role === 'user' && message.text === shortPrompt)
    await expect(page.getByTestId(`user-message-${latestPromptID}`), "The user's prompt renders as their own bubble.").toBeAttached({ timeout: 10_000 })
    await expect(toggle).toBeAttached({ timeout: 10_000 })
    await expect(toggle, 'The expanded notice stays expanded across the reload.').toHaveAttribute('data-accessibility-value', 'expanded')
    await expect(preview).toHaveCount(0)
    await expect(toggles, 'Only the long notice has a control; prompts and short notices never do.').toHaveCount(1)
    await attachScreenshot(page, CASE, 'long-notice-5-expanded-after-later-turn')

    // Reopening the task, left expanded, starts the notice collapsed again. The reopened
    // transcript lands on the latest turn, so scroll back up to the notice.
    await returnToBoard(page)
    await openTask(page, title)
    expect(await scrollTranscriptUntilExists(page, preview), 'A reopened task shows the long notice collapsed.').toBe(true)
    await expect(toggle).toBeAttached({ timeout: 5_000 })
    await expect(toggle).toHaveAttribute('data-accessibility-value', 'collapsed')
    await attachScreenshot(page, CASE, 'long-notice-6-collapsed-after-reopen')
  } finally {
    writeFileSync(`${hold}-release`, '')
    for (const suffix of ['-pause', '-ready']) rmSync(hold + suffix, { force: true })
  }
})

// case-contract: test_conversation_read_positions_messages_and_tools | conversation outline and conversation read share one numbering of a task's whole conversation: messages take whole-number positions from 1 in order (the user's message, the agent's commentary, its final answer) and each tool call takes a decimal position under the message it followed, such as 2.1. The outline reports totals and, for each turn, its user message, agent message and tool-call counts, its final answer position and whether it ran in Plan mode. read --at returns exactly the listed entries with their kind and text, a range returns messages only unless --include-tools adds the tool calls with their title and status, and --kinds final lists every turn's final answer without the work before it. A position that is not a number, a position past the end, a range whose start follows its end, --at combined with a range, and an unknown kind are each rejected with a clear error.
test('test_conversation_read_positions_messages_and_tools', async ({ playhouse }) => {
  const CASE = 'test_conversation_read_positions_messages_and_tools'
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-conversation-read')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME = '1'
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Conversation positions'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, title)
  const firstMessage = 'Inspect the readme for the positions check.'
  const secondMessage = 'Reply briefly for the positions check.'
  /** waitForOptimizedTurn: the fixture received the message and the task left In Progress. */
  const waitForTurn = (message: string) => expect.poll(() =>
    playhouse.claudeTurns(executable).some(turn => String(turn.userText ?? '').endsWith(message)) &&
    playhouse.cli('task', 'get', taskID).status !== 'In Progress', { timeout: 45_000, message: `The turn for ${message} should finish.` }).toBe(true)
  await setPlanMode(page, true)
  await sendFromComposer(page, firstMessage)
  await waitForTurn(firstMessage)
  await setPlanMode(page, false)
  await sendFromComposer(page, secondMessage)
  await waitForTurn(secondMessage)

  const outline = playhouse.cli('conversation', 'outline', taskID)
  expect(outline.totalTurns, JSON.stringify(outline)).toBe(2)
  const turns: any[] = outline.turns
  expect(turns[0].userPositions).toEqual(['1'])
  expect(turns[0].agentMessages).toBe(1)
  expect(turns[0].toolCalls).toBe(2)
  expect(turns[0].plan).toBe(true)
  expect(turns[0].finalAnswerPositions).toEqual(['3'])
  expect(outline.latestPlanPosition).toBe('3')
  expect(turns[1].userPositions).toEqual(['4'])
  expect(turns[1].plan).toBe(false)
  expect(outline.totalToolCalls).toBe((turns[0].toolCalls ?? 0) + (turns[1].toolCalls ?? 0))
  expect(outline.totalMessages).toBe(Number(turns[1].lastPosition))

  const read = (...args: string[]): any[] => playhouse.cli('conversation', 'read', taskID, ...args).entries
  const picked = read('--at', '1,3')
  expect(picked.map(entry => `${entry.position ?? ''}/${entry.kind ?? ''}`)).toEqual(['1/user', '3/plan'])
  // What read returns is what the transcript shows at those positions.
  for (const entry of picked) {
    const text = String(entry.text)
    expect(text.length).toBeGreaterThan(0)
    const row = entry.kind === 'user'
      ? page.getByRole('group', { name: text, exact: true })
      : page.locator('[data-testid^="assistant-message-"]').and(page.getByRole('group', { name: text }))
    expect(await scrollTranscriptUntilExists(page, row.first()) && await revealInConversation(page, row.first()),
      `The transcript shows the entry read at position ${entry.position}: ${text}`).toBe(true)
  }
  await attachScreenshot(page, CASE, 'the-transcript-entries-conversation-read-returns-at-positions-1-and-3')
  const messages = read('--from', '1', '--to', '3')
  expect(messages.map(entry => entry.position), 'A range holds messages only by default.').toEqual(['1', '2', '3'])
  expect(messages[1].kind).toBe('agent')
  expect(messages[1].text).toBe("I'll inspect the workspace first.")
  const withTools = read('--from', '1', '--to', '3', '--include-tools')
  const tools = withTools.filter(entry => entry.kind === 'tool')
  expect(tools.length).toBe(2)
  expect(tools.map(entry => entry.position), 'The Read call follows the commentary, message 2, and the outcome report follows it.').toEqual(['2.1', '2.2'])
  expect(String(tools[0]?.title ?? '')).toContain('README.md')
  expect(String(tools[0]?.status ?? '')).not.toBe('')
  const positions = withTools.map(entry => entry.position)
  expect(positions.indexOf('2.1')).toBeGreaterThanOrEqual(0)
  expect(positions.indexOf('2.1')).toBeLessThan(positions.indexOf('3'))
  expect(String(read('--at', '2.1')[0]?.title ?? '')).toContain('README.md')
  const finals = read('--kinds', 'final,plan')
  expect(finals.map(entry => entry.position)).toEqual([...(turns[0].finalAnswerPositions ?? []), ...(turns[1].finalAnswerPositions ?? [])])
  expect(new Set(finals.map(entry => entry.kind))).toEqual(new Set(['plan', 'final']))

  for (const [args, code, fragment] of [
    [['--at', 'two'], 'invalid_argument', 'is not a conversation position'],
    [['--at', '999'], 'not_found', 'Nothing is at position 999'],
    [['--from', '999'], 'not_found', 'past the end of the conversation'],
    [['--from', '3', '--to', '1'], 'invalid_argument', 'comes after'],
    [['--at', '1', '--from', '1'], 'invalid_argument', 'choose one'],
    [['--kinds', 'thinking'], 'invalid_argument', 'Unknown entry kind']
  ] as [string[], string, string][]) {
    // The CLI exits 3 when the bridge reports something not found, 2 for invalid input.
    const failed = playhouse.cliFailure('conversation', 'read', taskID, ...args)
    expect(failed.status, args.join(' ')).toBe(code === 'not_found' ? 3 : 2)
    expect(failed.code, args.join(' ')).toBe(code)
    expect(failed.message ?? '', `${args.join(' ')}: ${failed.message}`).toContain(fragment)
  }
})
