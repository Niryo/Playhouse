import { rmSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import type { Page } from '@playwright/test'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import {
  activityDetails, disclosure, disclosureValue, expandLatestWorkedFor, frame, labelOf, messageWithText, openToolCallGroup,
  revealAllMessages, reveal, scrollTranscriptUntilExists, textOf, thinking, touch, turnIsActive, valueOf, waitForFile
} from './support/transcript-tools'

/** Types a message in the composer once it can take it, then presses Send for a new turn. */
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

/**
 * assertEarlierTurnToolCallsRenderInline (PlayhouseUITestSupport01): a tool-call turn and a later
 * turn, then the earlier turn shows each call inline after the message written before it, each
 * shell call on one line that expands to its IN and OUT blocks.
 */
async function assertEarlierTurnToolCallsRenderInline(playhouse: Playhouse, caseID: string, provider: 'claude' | 'codex',
  executableName: string, callIDs: string[], summaries: string[], turnLine: string) {
  test.setTimeout(240_000)
  const display = provider === 'claude' ? 'Claude' : 'Codex'
  if (provider === 'claude') playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture(executableName)
  else playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture(executableName.replace(/^codex-fixture-/, ''))
  const title = `${display} timeline tools`
  const introText = "I'll check the repository status first."
  const middleText = 'The status is clean. Next I\'ll list the files and run the check.'

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), '--provider', provider)
  const taskID = playhouse.taskID(title)
  await openTask(page, title)
  const row = (id: string) => page.getByTestId(`conversation-tool-call-${id}`)
  for (const [index, message] of ['Please show-tool-calls-inline.', 'Please reply simply.'].entries()) {
    await sendFromComposer(page, message)
    await expect.poll(() => {
      const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages ?? []
      const user = messages.map(entry => entry.role === 'user' && entry.text === message).lastIndexOf(true)
      if (user < 0) return false
      return messages.slice(user + 1).some(entry => entry.role === 'assistant' && entry.phase === 'final_answer') &&
        !turnIsActive(playhouse, taskID, provider)
    }, { timeout: 40_000, message: `The ${display} fixture turn ${index + 1} should finish with an answer.` }).toBe(true)
    if (index === 0) {
      // While the turn ran, each call showed after its message; the window folds them into
      // Worked for with the turn's progress once it applies the finished turn.
      await expect.poll(async () => {
        for (const id of callIDs) if (await row(id).count()) return false
        return true
      }, { timeout: 10_000, message: 'While its turn is the latest, a call stays in Worked for instead of rendering inline.' }).toBe(true)
    }
  }

  expect(await revealAllMessages(page), 'The earlier turn should load as the reader scrolls up.').toBe(true)
  const groupID = `conversation-tool-group-${callIDs[1]}`
  const group = page.getByTestId(groupID)
  expect(await scrollTranscriptUntilExists(page, group)).toBe(true)
  await expect(group).toHaveText('3 tool calls')
  expect(await valueOf(group)).toBe('collapsed')
  for (const id of callIDs.slice(1)) await expect(row(id)).toHaveCount(0)
  await openToolCallGroup(page, groupID)
  const rows = callIDs.map(row)
  for (const [index, call] of rows.entries()) {
    expect(await scrollTranscriptUntilExists(page, call), `The earlier turn's call should render inline: conversation-tool-call-${callIDs[index]}`).toBe(true)
  }
  const intro = messageWithText(page, introText)
  const middle = messageWithText(page, middleText)
  await reveal(rows[0])
  expect((await intro.count()) > 0 && (await middle.count()) > 0, 'The commentary on either side of the calls should render as messages.').toBe(true)
  const top = async (locator: typeof intro) => (await frame(locator))!.y
  expect(await top(intro), 'The first call should follow the message written before it.').toBeLessThan(await top(rows[0]))
  expect(await top(rows[0]), 'The first call should come before the next message.').toBeLessThan(await top(middle))
  for (let index = 1; index < rows.length; index++) {
    expect(await top(rows[index - 1]), 'Calls should render in the order they ran.').toBeLessThan(await top(rows[index]))
  }
  expect(await top(middle), 'Later calls should follow the second message.').toBeLessThan(await top(rows[1]))

  const firstLabel = await labelOf(rows[0])
  expect(firstLabel.includes('Bash') && firstLabel.includes('Completed'), firstLabel).toBe(true)
  expect(await textOf(page.getByTestId(`conversation-tool-call-name-${callIDs[0]}`))).toContain('Bash')
  // A shell call collapses to one line: its name and the start of its command, nothing else.
  const statusCommand = page.getByTestId(`conversation-tool-call-command-${callIDs[0]}`)
  expect(await textOf(statusCommand), 'The collapsed row should show the start of the command.').toContain('git status --short && echo fixture-status-done')
  expect((await frame(rows[0]))!.height, 'A collapsed shell call should take a single line.').toBeLessThan(40)
  for (const hidden of ['summary', 'input', 'output']) {
    await expect(page.getByTestId(`conversation-tool-call-${hidden}-${callIDs[0]}`), `A collapsed shell call hides its ${hidden}.`).toHaveCount(0)
  }
  expect(await labelOf(rows[2]), `A failing command should render as failed: ${await labelOf(rows[2])}`).toContain('Failed')
  expect(await textOf(page.getByTestId(`conversation-tool-call-command-${callIDs[2]}`))).toContain('exit 3')
  await expect(page.getByTestId(`conversation-tool-call-input-${callIDs[3]}`), "An MCP call's arguments must stay private.").toHaveCount(0)
  await expect(page.getByTestId(`conversation-tool-call-output-${callIDs[3]}`), "An MCP call's raw result must stay private.").toHaveCount(0)
  for (const privateText of ['timeline-private-argument', 'timeline-private-result']) {
    expect(await rows[3].locator(`[aria-label*="${privateText}"], [data-accessibility-value*="${privateText}"]`).count(),
      'The MCP row must not show its private arguments or result.').toBe(0)
    expect(await rows[3].innerText()).not.toContain(privateText)
    expect(await labelOf(rows[3])).not.toContain(privateText)
  }
  await attachScreenshot(page, caseID, `${display} earlier turn tool calls inline`)

  // Expanding a shell call shows its purpose and full IN and OUT blocks, even a short one.
  await reveal(rows[0])
  await page.getByTestId(`conversation-tool-call-toggle-${callIDs[0]}`).click()
  const statusInput = page.getByTestId(`conversation-tool-call-input-${callIDs[0]}`)
  await expect(statusInput, 'Expanding a shell call should show its IN block.').toBeAttached({ timeout: 5_000 })
  await expect(statusCommand, 'The expanded row replaces the one-line preview with the full blocks.').toHaveCount(0)
  expect(await textOf(page.getByTestId(`conversation-tool-call-summary-${callIDs[0]}`))).toContain(summaries[0])
  expect(await textOf(statusInput), 'The IN block should show the exact command.').toContain('git status --short && echo fixture-status-done')
  expect(await textOf(page.getByTestId(`conversation-tool-call-output-${callIDs[0]}`)), 'The OUT block should show what the command returned.')
    .toContain('fixture-status-done')

  // A command longer than the row and spanning two lines still collapses to one line: only its
  // first line, cut at the row's edge, with an ellipsis marking the line that follows.
  const listingOutput = page.getByTestId(`conversation-tool-call-output-${callIDs[1]}`)
  const listingCommand = page.getByTestId(`conversation-tool-call-command-${callIDs[1]}`)
  await reveal(rows[1])
  const collapsedHeight = (await frame(rows[1]))!.height
  expect(collapsedHeight, 'A long multi-line command should still collapse to a single line.').toBeLessThan(40)
  const commandBox = (await frame(listingCommand))!, rowBox = (await frame(rows[1]))!
  expect(commandBox.x + commandBox.width, "The preview is cut at the row's edge instead of overflowing it.").toBeLessThanOrEqual(rowBox.x + rowBox.width + 1)
  const listingPreview = (await listingCommand.innerText()).trim()
  expect(listingPreview.startsWith('ls -1 -- . # lists every fixture file') && listingPreview.endsWith('…'),
    `The preview should start with the command's first line and end with an ellipsis: ${listingPreview}`).toBe(true)
  expect(listingPreview, "The preview should not include the command's second line.").not.toContain('fixture-listing-done')
  await expect(listingOutput, 'A collapsed shell call hides its output.').toHaveCount(0)
  await attachScreenshot(page, caseID, `${display} shell calls collapsed to one line`)
  const toggle = page.getByTestId(`conversation-tool-call-toggle-${callIDs[1]}`)
  await expect(toggle, 'A shell call can expand.').toBeAttached({ timeout: 5_000 })
  await toggle.click()
  await expect.poll(async () => (await listingOutput.count()) > 0 && (await frame(rows[1]))!.height > collapsedHeight + 10,
    { timeout: 5_000, message: 'Expanding should show the full output.' }).toBe(true)
  expect(await textOf(page.getByTestId(`conversation-tool-call-input-${callIDs[1]}`)), 'The expanded IN block shows every line of the command.')
    .toContain('fixture-listing-done')
  expect(await textOf(listingOutput), 'The expanded output is not clipped.').toContain('fixture-four.txt')
  await reveal(rows[1])
  await attachScreenshot(page, caseID, `${display} tool call output expanded`)
  await toggle.click()
  await expect.poll(async () => (await listingOutput.count()) === 0 && (await listingCommand.count()) > 0,
    { timeout: 5_000, message: 'Collapsing returns the shell call to its one-line preview.' }).toBe(true)

  const orderedItem = (text: string) => page.locator('[data-testid^="assistant-markdown-ordered-list-item-"]').filter({ hasText: text }).first()
  const firstStep = orderedItem('git status --short was clean.')
  await expect(firstStep, 'A numbered list right under a paragraph line should render as list items, with its inline code text unchanged.')
    .toBeAttached({ timeout: 5_000 })
  expect(await firstStep.innerText(), 'The list item should not be merged into the paragraph above it.').not.toContain('Here is what ran')
  await expect(orderedItem('The check exited with code 3.'), 'The second numbered item should render as its own list item.').toBeAttached()
  const bulletItem = page.locator('[data-testid^="assistant-markdown-list-item-"]').filter({ hasText: 'Inline code is tinted' }).first()
  await expect(bulletItem, "The answer's bullets should render as list items.").toBeAttached()
  await reveal(bulletItem)
  await reveal(firstStep)
  // The answer's turn line reads the fixture turn's recorded usage from the daemon, formatted as
  // native ConversationTokenUsage.line. Its own case, with the counter's Token Stats, is
  // test_task_reply_shows_turn_token_usage (Electron 12).
  const history: any[] = playhouse.cli('conversation', 'history', taskID).messages ?? []
  const answer = history.find(entry => entry.role === 'assistant' && entry.turnTokenUsage && String(entry.text ?? '').includes('Here is what ran'))
  expect(answer, "History records the answer's turn usage.").toBeTruthy()
  const answerTokens = page.getByTestId(`message-token-usage-${answer.id}`)
  await reveal(answerTokens)
  await expect(answerTokens, "The turn line reads the turn's total, then fresh / cached input, then output.").toHaveText(turnLine)
  await attachScreenshot(page, caseID, `${display} answer with inline code and lists`)

  await returnToBoard(page)
  await openTask(page, title)
  expect(await revealAllMessages(page), 'The reopened conversation should load the earlier turn as the reader scrolls up.').toBe(true)
  expect(await scrollTranscriptUntilExists(page, row(callIDs[0])), "The earlier turn's calls should still render inline after reopening the task.").toBe(true)
  expect(await textOf(page.getByTestId(`conversation-tool-call-command-${callIDs[0]}`))).toContain('git status --short')
  expect(await scrollTranscriptUntilExists(page, group)).toBe(true)
  expect(await valueOf(group), 'Reopening the task starts with the group collapsed.').toBe('collapsed')
}

// case-contract: test_claude_earlier_turn_tool_calls_render_inline | A Claude Code fixture turn that writes commentary, runs shell commands (one failing) and an MCP call, then answers keeps each call in Playhouse's own transcript placed after the message written before it. Once a later turn starts, CLI/XPC history still returns the earlier turn's calls as timeline activities, apart from the latest turn's activities: each shell call carries its stated purpose, its exact command and the output it returned, the failing call reports failed, and the MCP call exposes neither its arguments nor its raw result. A history page returns only the calls placed on its own messages, so the newest page carries none of them and the page before it carries them all. While its turn is the latest, a call stays in Worked for and is not shown inline. Once a later turn starts, the visible conversation shows a single earlier call inline and three consecutive calls in a collapsed group after the second message. Expanding the group reveals each earlier call in order, each shell call as one line with the tool's name and the start of its command, a command longer than the row or spanning several lines cut to its first line with an ellipsis, which expands to its purpose and full IN and OUT blocks; the MCP row has no IN or OUT block, the turn's answer renders a numbered list written right under a paragraph line as separate items whose inline code text is unchanged, and the group is collapsed again after reopening the task.
test('test_claude_earlier_turn_tool_calls_render_inline', async ({ playhouse }) => {
  await assertEarlierTurnToolCallsRenderInline(playhouse, 'test_claude_earlier_turn_tool_calls_render_inline',
    'claude', 'claude-fixture-timeline-tools',
    ['toolu_timeline_status', 'toolu_timeline_list', 'toolu_timeline_fail', 'toolu_timeline_mcp'],
    ['Check repository status', 'List fixture files'], '1.6K tokens (input 1.1K / 300, output 200)')
})

// case-contract: test_codex_earlier_turn_tool_calls_render_inline | A Codex app-server fixture thread whose earlier turn reports commentary, command executions (one failing) and an MCP call between its messages keeps those items in their place in history: once a later turn starts, CLI/XPC history returns each earlier call as a timeline activity placed after the message the thread listed before it, with its working directory, exact command and aggregated output, the failing command reports failed, and the MCP call exposes neither its arguments nor its raw result. Commentary on either side of a call stays a separate message instead of merging across it. A history page returns only the calls placed on its own messages, so the newest page carries none of them and the page before it carries them all. While its turn is the latest, a call stays in Worked for and is not shown inline. Once a later turn starts, the visible conversation shows a single earlier call inline and three consecutive calls in a collapsed group after the second message. Expanding the group reveals each earlier call in order, each shell call as one line with the tool's name and the start of its command, a command longer than the row or spanning several lines cut to its first line with an ellipsis, which expands to its working directory and full IN and OUT blocks; the MCP row has no IN or OUT block, the turn's answer renders a numbered list written right under a paragraph line as separate items whose inline code text is unchanged, and the group is collapsed again after reopening the task.
test('test_codex_earlier_turn_tool_calls_render_inline', async ({ playhouse }) => {
  await assertEarlierTurnToolCallsRenderInline(playhouse, 'test_codex_earlier_turn_tool_calls_render_inline',
    'codex', 'codex-fixture-unique-turns-timeline-tool-calls',
    ['item_timeline_status', 'item_timeline_list', 'item_timeline_fail', 'item_timeline_mcp'],
    ['in /tmp/playhouse-fixture', 'in /tmp/playhouse-fixture'], '1.1K tokens (input 650 / 250, output 150)')
})

// case-contract: test_claude_running_turn_shows_tool_calls_after_their_messages | A Claude Code fixture turn that writes commentary, runs a shell call, writes more commentary and then runs further calls streams every update of each call with the message it follows, the same message Playhouse's transcript records, and CLI/XPC history read while the turn is still the latest returns each call with that message. Working for starts expanded and a Thinking spinner appears while a tool is running. The spinner remains visible after tools finish until the answer arrives. While the turn runs, the first call stays on its own line below its message. The next call also starts on its own line below the second message. A second call after that same message replaces both rows with a collapsed 2 tool calls disclosure. Expanding it reveals the original rows in order, with the second still running after the delay for showing a standalone process, and collapsing hides both again. Once the turn finishes, Worked for folds closed; opening it shows a collapsed 3 tool calls group, which reveals all three calls when expanded. A fresh CLI/XPC read retains the individual calls in order with the same message anchors.
test('test_claude_running_turn_shows_tool_calls_after_their_messages', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const CASE = 'test_claude_running_turn_shows_tool_calls_after_their_messages'
  const executable = playhouse.claudeFixture('claude-fixture-timeline-tools')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  // The fixture holds its turn after the call that followed its second message.
  const ready = `${executable}.timeline-tools-ready`, release = `${executable}.timeline-tools-release`
  const groupReady = `${executable}.timeline-tools-group-ready`, groupRelease = `${executable}.timeline-tools-group-release`
  const toolsFinished = `${executable}.timeline-tools-finished-ready`, answerRelease = `${executable}.timeline-tools-finished-release`
  for (const name of ['timeline-tools', 'timeline-tools-group', 'timeline-tools-finished']) touch(`${executable}.${name}-pause`, 'hold\n')
  const callIDs = ['toolu_timeline_status', 'toolu_timeline_list', 'toolu_timeline_fail', 'toolu_timeline_mcp']
  const title = 'Running turn tool calls'
  try {
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), '--provider', 'claude')
    const taskID = playhouse.taskID(title)
    await openTask(page, title)
    await sendFromComposer(page, 'Please show-tool-calls-inline.')
    await waitForFile(ready, 30_000, 'The fixture should hold its turn after listing the files.')

    const intro = messageWithText(page, "I'll check the repository status first.")
    const middle = messageWithText(page, "The status is clean. Next I'll list the files and run the check.")
    const statusRow = page.getByTestId(`conversation-tool-call-${callIDs[0]}`)
    const listRow = page.getByTestId(`conversation-tool-call-${callIDs[1]}`)
    await expect(listRow, "A running turn's call should show after the message it followed.").toBeAttached({ timeout: 10_000 })
    expect((await statusRow.count()) > 0 && (await intro.count()) > 0 && (await middle.count()) > 0,
      "The running turn's messages and its first call should be shown.").toBe(true)
    // Each call joined its message's rows while it ran and settles there.
    for (const call of [statusRow, listRow]) {
      await expect.poll(() => labelOf(call), { timeout: 10_000, message: 'The call should settle to Completed in place.' }).toContain('Completed')
    }
    await reveal(listRow)
    const top = async (locator: typeof intro) => (await frame(locator))!.y
    expect(await top(intro), 'The first call should render below the message written before it.').toBeLessThan(await top(statusRow))
    expect(await top(statusRow), 'The first call should render above the next message.').toBeLessThan(await top(middle))
    expect(await top(middle), 'A call made after a progress message should render below it, not above it in Working for.').toBeLessThan(await top(listRow))
    expect(await disclosureValue(page), 'Working for starts expanded for tool calls.').toBe('Expanded, down chevron')
    for (const id of callIDs.slice(0, 2)) {
      await expect(page.getByTestId(`codex-activity-row-${id}`), `A call shown after its message should not also be listed in Working for: ${id}`).toHaveCount(0)
    }
    await attachScreenshot(page, CASE, "Running turn shows each call after its message")
    await attachScreenshot(page, CASE, "Running turn's calls between its messages")

    const group = page.getByTestId(`conversation-tool-group-${callIDs[1]}`)
    await expect(group, 'A single call keeps its own row.').toHaveCount(0)
    touch(release, 'release\n')
    await waitForFile(groupReady, 10_000, 'The fixture should start the second consecutive call.')
    await expect(group).toBeAttached({ timeout: 10_000 })
    await expect(group).toHaveText('2 tool calls')
    expect(await valueOf(group)).toBe('collapsed')
    await expect(listRow).toHaveCount(0)
    await expect(page.getByTestId(`conversation-tool-call-${callIDs[2]}`)).toHaveCount(0)
    expect(await statusRow.count(), 'Commentary separates the first call from the group.').toBeGreaterThan(0)
    await reveal(group)
    await attachScreenshot(page, CASE, 'Consecutive tool calls collapsed')
    await attachElementScreenshot(group, CASE, 'Two tool calls')
    await group.click()
    await expect(listRow).toBeAttached({ timeout: 5_000 })
    const secondRow = page.getByTestId(`conversation-tool-call-${callIDs[2]}`)
    await expect(secondRow).toBeAttached({ timeout: 5_000 })
    expect(await top(listRow)).toBeLessThan(await top(secondRow))
    // The delay before a running call may take the standalone process row (activeProcessSettleDelay).
    await page.waitForTimeout(1_200)
    expect((await secondRow.count()) > 0 && (await labelOf(secondRow)).includes('In progress')).toBe(true)
    await expect(thinking(page), 'The loader stays visible while a tool runs.').toBeAttached({ timeout: 5_000 })
    expect(await valueOf(group)).toBe('expanded')
    await expect(page.getByTestId(`codex-activity-row-${callIDs[2]}`), 'The running call stays in the group.').toHaveCount(0)
    await reveal(secondRow)
    await attachScreenshot(page, CASE, 'Consecutive tool calls expanded')
    await reveal(group)
    await group.click()
    await expect.poll(async () => (await listRow.count()) + (await secondRow.count()), { timeout: 5_000 }).toBe(0)
    touch(groupRelease, 'release\n')
    await waitForFile(toolsFinished, 10_000, 'The fixture should finish its tools before the answer.')
    await expect(group).toHaveText('3 tool calls')
    await group.click()
    await expect(secondRow).toHaveAttribute('aria-label', /Failed/)
    await expect(page.getByTestId(`conversation-tool-call-${callIDs[3]}`)).toHaveAttribute('aria-label', /Completed/)
    await expect(page.getByTestId('codex-working-duration')).toHaveText(/^Working for/)
    await group.click()
    await expect(secondRow).toHaveCount(0)
    await expect(thinking(page).locator('[data-atom="Spinner"]')).toBeVisible()
    await attachScreenshot(page, CASE, "Thinking after tools finish before the answer")
    touch(answerRelease, 'release\n')
    await expect.poll(() => {
      const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages ?? []
      const session = playhouse.cli('task', 'get', taskID).claudeSessionID
      if (typeof session !== 'string') return false
      return messages.some(message => message.phase === 'final_answer') &&
        !(playhouse.cli('conversation', 'runtime').activeThreadIDs ?? []).includes(session)
    }, { timeout: 40_000, message: 'The fixture turn should finish with an answer.' }).toBe(true)
    // The finished turn folds its progress, and the calls with it, into Worked for.
    await expect.poll(async () => {
      for (const id of callIDs) if (await page.getByTestId(`conversation-tool-call-${id}`).count()) return false
      return true
    }, { timeout: 10_000, message: 'Once the turn finishes, its calls leave the transcript.' }).toBe(true)
    await expect(group, 'The inline group leaves with its calls when the turn settles.').toHaveCount(0)
    await expect(thinking(page)).toHaveCount(0, { timeout: 5_000 })
    await expect.poll(() => disclosureValue(page), { timeout: 5_000, message: 'The final answer folds Worked for closed.' }).toBe('Collapsed, right chevron')
    expect(await expandLatestWorkedFor(page), 'The finished turn should offer its Worked for list.').toBe(true)
    const workedGroup = page.getByTestId(`codex-activity-tool-group-${callIDs[1]}`)
    await expect(workedGroup).toBeAttached({ timeout: 5_000 })
    await expect(workedGroup).toHaveText('3 tool calls')
    expect(await valueOf(workedGroup)).toBe('collapsed')
    await reveal(disclosure(page))
    await attachScreenshot(page, CASE, 'Worked for open with tool calls collapsed')
    await attachElementScreenshot(workedGroup, CASE, 'Collapsed finished tool group')
    await openToolCallGroup(page, `codex-activity-tool-group-${callIDs[1]}`)
    for (const id of callIDs) {
      await expect(activityDetails(page).getByTestId(`codex-activity-row-${id}`), `Worked for should list the finished turn's call ${id}.`)
        .toBeAttached({ timeout: 5_000 })
    }
    await attachScreenshot(page, CASE, 'Finished turn folds its calls into Worked for')
  } finally {
    for (const file of [release, groupRelease, answerRelease]) touch(file, 'release\n')
    rmSync(`${executable}.timeline-tools-pause`, { force: true })
  }
})
