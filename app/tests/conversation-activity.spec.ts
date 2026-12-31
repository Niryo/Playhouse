import { realpathSync, rmSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { agentWindow, closeAgentWindow, expectReadOnlyAgentWindow } from './support/b-conversation'
import { expect, test } from './support/playhouse'
import { openTask, returnToBoard, scrollView, wheel } from './support/transcript'
import {
  activityDetails, disclosure, disclosureValue, expandActivityDetails, frame, labelOf, openToolCallGroup, reveal,
  scrollTranscriptUntilExists, textOf, thinking, touch, valueOf, waitForFile
} from './support/transcript-tools'

/** The transcript row of a sent message (transcriptMessage: a group labelled with its text). */
const sentMessage = (page: Page, text: string) => page.locator('[data-testid^="user-message-"]').filter({ hasText: text }).first()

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

/** The composer's Stop control is gone: the window has seen the turn end. */
async function expectTurnEnded(page: Page, message: string, timeout = 30_000) {
  await expect(page.getByTestId('pause-response-button'), message).toHaveCount(0, { timeout })
}

/** Whether a frame lies inside another, as CGRect.contains does. */
const inside = (inner: { x: number; y: number; width: number; height: number }, outer: { x: number; y: number; width: number; height: number }) =>
  inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.x + inner.width <= outer.x + outer.width + 0.5 &&
  inner.y + inner.height <= outer.y + outer.height + 0.5

// case-contract: test_conversation_shows_mcp_and_dynamic_tool_activity | MCP and dynamic tool lifecycle updates coalesce by stable item ID into distinct visible conversation rows; each call reports its start and measured duration, and completed durations persist through history reload. While a tool call holds the sent turn active, the transcript never shows blank space: the submitted user message is in view, or, once the turn's activity has outgrown the viewport and the transcript follows it, the message sits above the latest live activity, which is in view. The three MCP and dynamic calls start together in a collapsed group with the fixture's setup call. After the reader expands it, the long running command joins the group and the group stays expanded. The command stays inside the group while running and as it completes. The conversation header has no live activity line while responding. Working for starts expanded, with tool groups collapsed, including after reopening the task mid-turn. A Thinking spinner is visible while tools are running, whether the section is collapsed or open, and disappears when the turn settles. Every in-flight call is readable from mid-turn history. A collapse the reader performs mid-turn is honored and survives the activity updates that follow, and the final answer folds the section into a collapsed Worked for. The expanded Working for list shows each call's live duration; each finished call is one line until the reader expands it, which reveals its detail and completed duration, and collapsing returns it to one line. In-progress, completed, and failed statuses, server/tool identity, and safe result summaries render without duplicate rows in the live turn and in history reloaded from Playhouse's store. Arguments and raw result text are never exposed. Reopening the settled turn shows the settled call count before expansion, and the deferred history read carries only the group summary for those calls.
test('test_conversation_shows_mcp_and_dynamic_tool_activity', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const CASE = 'test_conversation_shows_mcp_and_dynamic_tool_activity'
  const fixture = playhouse.codexFixture('tool-activity')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = fixture
  // Hold the long command until the reader opens the group.
  const commandStart = `${fixture}.tool-command-start`
  for (const suffix of ['-ready', '-release']) rmSync(commandStart + suffix, { force: true })
  touch(`${commandStart}-pause`, 'hold\n')
  const toolReady = `${fixture}.tool-ready`, toolReleaseLatest = `${fixture}.tool-release-latest`, toolRelease = `${fixture}.tool-release`
  try {
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    playhouse.cli('task', 'create', '--title', 'Tool activity', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'))
    const taskID = playhouse.taskID('Tool activity')
    await openTask(page, 'Tool activity')
    await sendFromComposer(page, 'Show tool activity.')

    const groupID = 'codex-activity-tool-group-item_playhouse_subagent'
    const group = page.getByTestId(groupID)
    const latestActiveRow = page.getByTestId('codex-activity-row-item_fixture_active_long_command')
    await waitForFile(`${commandStart}-ready`, 20_000, 'The other tool calls should have started.')
    await expect.poll(async () => await disclosureValue(page) === 'Expanded, down chevron' && (await thinking(page).count()) > 0,
      { timeout: 10_000, message: 'Running tools should show Thinking alongside the expanded work disclosure.' }).toBe(true)
    await expect.poll(async () => (await group.count()) > 0 && (await group.innerText()).trim() === '4 tool calls',
      { timeout: 15_000, message: 'The setup call and all three MCP and dynamic calls should be grouped.' }).toBe(true)
    expect(await valueOf(group)).toBe('collapsed')
    await reveal(group)
    await attachScreenshot(page, CASE, 'Working for open with tool calls collapsed')
    await attachElementScreenshot(group, CASE, 'Collapsed running tool group')
    await openToolCallGroup(page, groupID)
    touch(`${commandStart}-release`, 'release\n')
    await waitForFile(toolReady, 20_000, 'The fixture should pause after the tool start notifications.')
    await expect(group).toHaveText('5 tool calls', { timeout: 5_000 })
    expect(await valueOf(group), 'An incoming call should leave the group expanded.').toBe('expanded')
    await expect(latestActiveRow).toBeAttached({ timeout: 5_000 })
    await expect(page.getByTestId('current-activity-indicator'), 'The conversation header should not show a live activity line while responding.').toHaveCount(0)
    // The open Working for list can outgrow the viewport, and then the transcript follows the
    // live activity. Either way the viewport must show the turn, never blank space.
    const message = sentMessage(page, 'Show tool activity.')
    await expect.poll(async () => {
      const viewport = await frame(scrollView(page))
      if (!viewport || !(await message.count())) return false
      const sent = await frame(message)
      if (sent && inside(sent, viewport)) return true
      const latest = await frame(latestActiveRow)
      return !!sent && !!latest && sent.y + sent.height <= latest.y && inside(latest, viewport)
    }, { timeout: 5_000, message: 'While the sent turn is still held active, the transcript must show the submitted message, or the latest live activity below it, instead of blank space.' }).toBe(true)
    expect((await frame(latestActiveRow))!.height, 'The long active command should remain a single truncated line.').toBeLessThan(45)
    expect(await disclosureValue(page)).toBe('Expanded, down chevron')
    await expect(activityDetails(page), 'Expanding Working for should list its tool activity.').toBeAttached({ timeout: 5_000 })
    await expect(page.getByTestId('codex-activity-row-item_fixture_mcp_call')).toBeAttached({ timeout: 10_000 })
    expect(await thinking(page).count(), 'Opening Working for should leave the live loader visible.').toBeGreaterThan(0)
    await expect(thinking(page).first().locator('[data-atom="Spinner"]')).toBeVisible()
    await attachScreenshot(page, CASE, 'Expanded tool activity with Thinking')

    // Activity rows stay one line until expanded; their details and durations are shown in the
    // expanded row, so reading them expands it.
    async function rowText(id: string): Promise<string> {
      const toggle = page.getByTestId(`codex-activity-toggle-${id}`)
      if (await toggle.count() && await valueOf(toggle) === 'collapsed') {
        await reveal(toggle)
        await toggle.click()
        await expect(page.getByTestId(`codex-activity-duration-${id}`), `Expanding ${id} shows its duration.`).toBeAttached({ timeout: 5_000 })
      }
      const detail = page.getByTestId(`codex-activity-detail-${id}`), duration = page.getByTestId(`codex-activity-duration-${id}`)
      return [await labelOf(page.getByTestId(`codex-activity-row-${id}`)),
        (await detail.count()) ? await detail.innerText() : '', (await duration.count()) ? await duration.innerText() : ''].join(' ')
    }
    const positiveDuration = (value: string) => /Duration · [1-9][0-9]* ms/.test(value)
    const positiveRunningDuration = (value: string) => /Running · [1-9][0-9]* ms/.test(value)
    const detailsRow = (id: string) => activityDetails(page).getByTestId(`codex-activity-row-${id}`)
    const mcpRow = detailsRow('item_fixture_mcp_call')
    const dynamicRow = detailsRow('item_fixture_dynamic_call')
    const legacyDynamicRow = detailsRow('item_fixture_dynamic_legacy')
    const commandRow = detailsRow('item_fixture_active_long_command')
    await expect(mcpRow, 'Older MCP calls should remain inside expanded Working for.').toBeAttached({ timeout: 10_000 })
    await expect(dynamicRow, 'Older dynamic calls should remain inside expanded Working for.').toBeAttached({ timeout: 10_000 })
    await expect(legacyDynamicRow, 'The legacy dynamic call should remain inside expanded Working for.').toBeAttached({ timeout: 10_000 })
    expect(await commandRow.count(), 'The active command stays inside its group.').toBeGreaterThan(0)
    expect(await labelOf(latestActiveRow)).toContain('In progress')
    for (const identifier of ['item_fixture_mcp_call', 'item_fixture_dynamic_call']) {
      const liveDuration = activityDetails(page).getByTestId(`codex-activity-duration-${identifier}`)
      expect(await liveDuration.count(), `Expanded Working for should show a live duration for ${identifier}.`).toBeGreaterThan(0)
      const shown = await liveDuration.innerText()
      expect(positiveRunningDuration(shown),
        `The live duration for ${identifier} should contain positive elapsed time in milliseconds: ${shown}`).toBe(true)
    }
    expect(await labelOf(mcpRow)).toContain('In progress')
    expect(await labelOf(dynamicRow)).toContain('In progress')
    // Leaving and reopening the task mid-turn lands on the same open section, with this turn's
    // calls still readable and "Working for" still counting from when the turn started.
    const workingSeconds = async () => {
      const shown = await page.getByTestId('codex-working-duration').innerText()
      const parts = [...shown.matchAll(/(\d+)(s|m)/g)]
      return parts.length ? parts.reduce((sum, part) => sum + Number(part[1]) * (part[2] === 'm' ? 60 : 1), 0) : -1
    }
    await expect.poll(workingSeconds, { timeout: 20_000, message: 'The running turn counts up.' }).toBeGreaterThanOrEqual(5)
    const secondsBeforeLeaving = await workingSeconds()
    await page.getByTestId('back-to-board-button').click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
    await openTask(page, 'Tool activity')
    await expect(disclosure(page)).toBeAttached({ timeout: 20_000 })
    await expect(page.getByTestId('codex-working-duration')).toBeAttached({ timeout: 10_000 })
    expect(await workingSeconds(), 'Reopening the task keeps counting from when the turn started.').toBeGreaterThanOrEqual(secondsBeforeLeaving)
    await expect.poll(() => disclosureValue(page), { timeout: 15_000 }).toBe('Expanded, down chevron')
    await expect(thinking(page), 'The reopened live turn should still show Thinking.').toBeAttached({ timeout: 10_000 })
    await expect(group).toBeAttached({ timeout: 10_000 })
    expect(await valueOf(group)).toBe('collapsed')
    await openToolCallGroup(page, groupID)
    await expect(mcpRow, 'Reopening mid-turn should still show in-flight calls inside Working for.').toBeAttached({ timeout: 10_000 })
    await expect(dynamicRow).toBeAttached({ timeout: 5_000 })
    await expect(legacyDynamicRow).toBeAttached({ timeout: 5_000 })
    expect(await labelOf(mcpRow), 'A reopened in-flight call should still read as in progress.').toContain('In progress')
    await expect(commandRow, 'The reopened window should still show the latest active call in its group.').toBeAttached({ timeout: 10_000 })
    // The open section is a default, not a lock: a reader can fold it mid-turn, and it must stay
    // folded across the activity updates that follow.
    await reveal(disclosure(page))
    await disclosure(page).click()
    await expect(activityDetails(page), 'Collapsing mid-turn should hide this turn\'s activity rows.').toHaveCount(0, { timeout: 5_000 })
    await expect(page.getByTestId('codex-activity-row-item_fixture_mcp_call')).toHaveCount(0)
    await expect(page.getByTestId('codex-activity-row-item_fixture_dynamic_call')).toHaveCount(0)
    expect(await thinking(page).count(), 'Thinking stays visible when Working for is manually collapsed.').toBeGreaterThan(0)
    await attachScreenshot(page, CASE, 'A reader can fold the section while the turn runs')
    touch(toolReleaseLatest, 'Finish the newest call first.\n')
    await waitForFile(`${fixture}.tool-active-command-completed`, 10_000, 'The newest command should complete.')
    expect(await disclosureValue(page), 'An activity update arriving mid-turn must not reopen a section the reader folded.').toBe('Collapsed, right chevron')
    await expect(activityDetails(page), "The reader's mid-turn collapse should survive the completing command.").toHaveCount(0)
    await disclosure(page).click()
    await expect(activityDetails(page), 'Expanded Working for should contain tool activity rows.').toBeAttached({ timeout: 5_000 })
    await expect(commandRow, 'A completed command should move inside Working for.').toBeAttached({ timeout: 10_000 })
    expect(await labelOf(commandRow), 'The command should read Completed once the section is reopened.').toContain('Completed')
    for (const id of ['item_fixture_mcp_call', 'item_fixture_dynamic_call', 'item_fixture_dynamic_legacy']) {
      await expect(page.getByTestId(`codex-activity-row-${id}`)).toHaveCount(1)
    }
    touch(toolRelease, 'Release tool completions.\n')
    const activityRowShows = async (id: string, status: string) =>
      (await page.locator(`[data-testid="codex-activity-row-${id}"][aria-label*="${status}"]`).count()) > 0
    // The final answer folds the turn's activity into a collapsed Worked for; open it once settled.
    await expect(page.getByTestId('codex-worked-duration'), 'The turn should settle into Worked for.').toBeAttached({ timeout: 30_000 })
    await expect.poll(() => disclosureValue(page), { timeout: 5_000, message: 'The final answer should fold the section into a collapsed Worked for.' })
      .toBe('Collapsed, right chevron')
    await expect(thinking(page), 'Thinking should stop when the turn settles.').toHaveCount(0, { timeout: 5_000 })
    await expect(activityDetails(page), "A collapsed Worked for hides the turn's activity rows.").toHaveCount(0)
    await attachScreenshot(page, CASE, 'Worked for closes when the final answer arrives')
    expect(await expandActivityDetails(page), 'The settled Worked for opens.').toBe(true)
    await expect.poll(async () => {
      const shown = await activityRowShows('item_fixture_mcp_call', 'Completed') && await activityRowShows('item_fixture_dynamic_call', 'Failed') &&
        await activityRowShows('item_fixture_dynamic_legacy', 'Completed')
      // Expanded rows can extend below the visible transcript.
      if (!shown) await wheel(page, 200)
      return shown
    }, { timeout: 30_000, message: 'Lifecycle completions should update the existing rows.' }).toBe(true)
    await expectTurnEnded(page, 'The settled turn ends in the window.')
    // A finished row is one line; expanding it shows its detail and duration.
    expect((await frame(dynamicRow))!.height, 'A collapsed tool row is a single line.').toBeLessThan(45)
    await expect(page.getByTestId('codex-activity-detail-item_fixture_dynamic_call'), 'A collapsed row hides its detail.').toHaveCount(0)
    await expect(page.getByTestId('codex-activity-duration-item_fixture_dynamic_call'), 'A collapsed row hides its duration.').toHaveCount(0)
    const dynamicToggle = page.getByTestId('codex-activity-toggle-item_fixture_dynamic_call')
    expect(await valueOf(dynamicToggle)).toBe('collapsed')
    await reveal(dynamicRow)
    await attachElementScreenshot(dynamicRow, CASE, 'Collapsed tool row is one line')
    await dynamicToggle.click()
    const dynamicDetail = page.getByTestId('codex-activity-detail-item_fixture_dynamic_call')
    await expect(dynamicDetail, 'Expanding a row shows its detail.').toBeAttached({ timeout: 5_000 })
    expect(await textOf(dynamicDetail)).toContain('Tool call failed')
    await expect(page.getByTestId('codex-activity-duration-item_fixture_dynamic_call'), 'Expanding a row shows its duration.').toHaveText('Duration · 37 ms')
    expect((await frame(dynamicRow))!.height, 'The expanded row grows past one line.').toBeGreaterThan(45)
    await attachElementScreenshot(dynamicRow, CASE, 'Expanded tool row shows its detail and duration')
    await dynamicToggle.click()
    await expect.poll(async () => (await dynamicDetail.count()) === 0 && (await frame(dynamicRow))!.height < 45,
      { timeout: 5_000, message: 'Collapsing returns the row to one line.' }).toBe(true)

    async function expectCompletedRows(mcp: Locator, dynamic: Locator, legacy: Locator, reloaded: boolean) {
      expect(await labelOf(mcp)).toContain('MCP · lookup')
      if (reloaded) expect(await labelOf(mcp)).toContain('Completed')
      expect(await rowText('item_fixture_mcp_call')).toContain('fixture-server')
      expect(await rowText('item_fixture_mcp_call')).toContain('Returned 1 result item')
      expect(positiveDuration(await rowText('item_fixture_mcp_call')), reloaded
        ? 'The positive MCP duration must survive history reload in milliseconds.'
        : 'The completed MCP call should display its positive measured duration in milliseconds.').toBe(true)
      if (reloaded) {
        expect(await labelOf(dynamic)).toContain('Tool · summarize')
        expect(await labelOf(dynamic)).toContain('Failed')
      }
      expect(await rowText('item_fixture_dynamic_call')).toContain('Tool call failed')
      expect(await rowText('item_fixture_dynamic_call'), reloaded ? 'Optional duration should survive history reload and render.' : undefined).toContain('Duration · 37 ms')
      if (!reloaded) expect(await labelOf(dynamic)).toContain('Tool · summarize')
      expect(await labelOf(legacy)).toContain('Tool · legacySummary')
      if (reloaded) expect(await labelOf(legacy)).toContain('Completed')
      expect(await rowText('item_fixture_dynamic_legacy')).toContain('Returned 1 result item')
      expect(positiveDuration(await rowText('item_fixture_dynamic_legacy')), reloaded
        ? 'The positive legacy tool duration must survive history reload in milliseconds.'
        : 'The completed legacy call should display its positive measured duration in milliseconds.').toBe(true)
      const rendered = [await labelOf(mcp), await rowText('item_fixture_mcp_call'), await labelOf(dynamic), await rowText('item_fixture_dynamic_call'),
        await labelOf(legacy), await rowText('item_fixture_dynamic_legacy')].join(' ')
      expect(rendered).not.toContain('RAW_ARGUMENT_SECRET')
      expect(rendered).not.toContain('RAW_RESULT_SECRET')
    }
    await expectCompletedRows(mcpRow, dynamicRow, legacyDynamicRow, false)
    for (const id of ['item_fixture_mcp_call', 'item_fixture_dynamic_call', 'item_fixture_dynamic_legacy']) {
      await expect(page.getByTestId(`codex-activity-row-${id}`)).toHaveCount(1)
    }

    const history = playhouse.cli('conversation', 'history', taskID)
    const savedActivities: any[] = history.activities ?? []
    expect(savedActivities.filter(activity => activity.id === 'item_fixture_mcp_call').length).toBe(1)
    expect(savedActivities.filter(activity => activity.id === 'item_fixture_dynamic_call').length).toBe(1)
    await returnToBoard(page)
    await openTask(page, 'Tool activity')
    await expect.poll(() => disclosureValue(page), { timeout: 15_000, message: 'The reopened settled turn shows a collapsed Worked for.' })
      .toBe('Collapsed, right chevron')
    expect(await expandActivityDetails(page), 'The reopened Worked for opens.').toBe(true)
    await expect(activityDetails(page)).toBeAttached({ timeout: 5_000 })
    await expect(group).toBeAttached({ timeout: 5_000 })
    const setup = savedActivities.find(activity => activity.id === 'item_playhouse_subagent')
    expect(setup).toBeTruthy()
    const count = savedActivities.filter(activity => activity.afterMessageID === setup.afterMessageID && activity.turnID === setup.turnID &&
      activity.childThreadID === undefined && activity.isContextCompaction !== true).length
    await expect(group).toHaveText(`${count} tool calls`)
    await expect(page.getByTestId('codex-activity-row-item_fixture_mcp_call')).toHaveCount(0)
    await openToolCallGroup(page, groupID)
    await expect(mcpRow, 'Completed MCP activity should remain in Working for after history reload.').toBeAttached({ timeout: 20_000 })
    await expect(dynamicRow, 'Failed dynamic activity should remain after history reload.').toBeAttached({ timeout: 10_000 })
    await expect(legacyDynamicRow, 'Legacy dynamic activity should remain after history reload.').toBeAttached({ timeout: 10_000 })
    await expectCompletedRows(mcpRow, dynamicRow, legacyDynamicRow, true)
  } finally {
    touch(`${commandStart}-release`, 'release\n')
    rmSync(`${commandStart}-pause`, { force: true })
    touch(toolReleaseLatest, 'Release newest tool after assertion failure.\n')
    touch(toolRelease, 'Release tool completions after assertion failure.\n')
  }
})

// case-contract: test_long_command_activity_title_is_previewed | A tool call whose command is long keeps its whole command: the streamed activity and fresh CLI/XPC history carry its title as Running followed by every line of a heredoc or every character of a long single-line command, and a short command's title is recorded unchanged. While the heredoc still runs, its live command row shows only the title's first line ending in an ellipsis, with no expand control. In the transcript's Worked for list a long title shows its first line, cut to 160 characters and ending in an ellipsis, and every row is one line with an expand control whose accessibility label names expanding the activity; expanding reveals all of the command and collapsing restores the one-line preview, while the row's accessibility label keeps the full title. A short command's row shows its whole title on one line with the same control and its duration hidden until expanded, and reopening the task shows the long title collapsed again. The preview is Playhouse-owned presentation in the activity row both providers share, and both build a command's title as Running followed by the whole command, so Claude is the representative provider.
test('test_long_command_activity_title_is_previewed', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_long_command_activity_title_is_previewed'
  const executable = playhouse.claudeFixture('claude-fixture-ui-long-command')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const taskID = playhouse.cli('task', 'create', '--title', 'Long command title', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const prompt = 'Write the release notes with one long heredoc.'
  // Matches LONG_HEREDOC_COMMAND's first line and LONG_SINGLE_LINE_COMMAND in scripts/fixtures/claude-code-fixture.py.
  const heredocPreview = "Running cat > /tmp/playhouse-fixture-release-notes.md <<'NOTES'…"
  const lastLine = 'Release note line 120: this change keeps a long command readable without laying all of it out.'
  const singleLineTitle = 'Running echo ' + Array.from({ length: 40 }, (_, index) => `release-note-${String(index + 1).padStart(3, '0')}`).join(' ')
  const singleLinePreview = singleLineTitle.slice(0, 160).trim() + '…'

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  async function openWorkedFor() {
    await expect(disclosure(page), 'The finished turn offers its Worked for list.').toBeAttached({ timeout: 20_000 })
    if (await disclosureValue(page) !== 'Expanded, down chevron') {
      await reveal(disclosure(page))
      await disclosure(page).click()
    }
    await expect.poll(() => disclosureValue(page), { timeout: 10_000, message: 'Worked for opens.' }).toBe('Expanded, down chevron')
  }
  await openTask(page, 'Long command title')
  const longRow = page.getByTestId('codex-activity-row-toolu_long_heredoc')
  const longTitle = page.getByTestId('codex-activity-title-toolu_long_heredoc')
  const toggle = page.getByTestId('codex-activity-toggle-toolu_long_heredoc')

  // While the heredoc runs it is the live command row, which shows only its preview.
  const hold = `${executable}.long-command`
  touch(`${hold}-pause`)
  await sendFromComposer(page, prompt)
  try {
    await waitForFile(`${hold}-ready`, 20_000, 'The fixture holds the turn while the heredoc runs.')
    await expect(longTitle, 'The running heredoc shows as the live command row.').toBeAttached({ timeout: 10_000 })
    // It takes the live row once it has run for a moment; Working for lists it until then.
    await expect.poll(async () => (await toggle.count()) === 0 && (await labelOf(longRow)).includes(lastLine),
      { timeout: 5_000, message: 'The running heredoc moves to the live command row.' }).toBe(true)
    expect(await textOf(longTitle), `The live row shows the command's first line with an ellipsis: ${await textOf(longTitle)}`).toContain(heredocPreview)
    expect(await textOf(longTitle), "The live row shows none of the heredoc's body.").not.toContain('Release note line')
    await expect(toggle, 'The live command row has no expand control.').toHaveCount(0)
    expect(await labelOf(longRow), "The live row's accessibility label keeps the whole command.").toContain(lastLine)
    expect(await longTitle.evaluate(element => element.clientWidth >= element.scrollWidth)).toBe(true)
    await attachScreenshot(page, CASE, 'long-command-1-live-row-preview')
    await attachElementScreenshot(longRow, CASE, 'long-command-1-live-row-closeup')
    touch(`${hold}-release`)
    await expect.poll(() => playhouse.claudePrompts(executable).filter(text => text.includes(prompt) && !text.startsWith('Classify the latest user message')).length === 1 &&
      (playhouse.cli('conversation', 'runtime').turns?.length ?? 0) === 0,
    { timeout: 30_000, message: 'The turn should finish once released.' }).toBe(true)
    await expectTurnEnded(page, 'The turn should finish once released.')
  } finally {
    touch(`${hold}-release`)
  }
  for (const suffix of ['-pause', '-ready', '-release']) rmSync(hold + suffix, { force: true })

  await openWorkedFor()
  await openToolCallGroup(page, 'codex-activity-tool-group-toolu_long_heredoc')
  expect(await scrollTranscriptUntilExists(page, longTitle), "The long command's row is listed under Worked for.").toBe(true)
  await expect(toggle, 'A long title offers an expand control.').toBeAttached({ timeout: 5_000 })
  expect(await textOf(longTitle), `The collapsed title is the command's first line ending in an ellipsis: ${await textOf(longTitle)}`).toContain(heredocPreview)
  expect(await textOf(longTitle), "The collapsed title shows none of the heredoc's body.").not.toContain('Release note line')
  expect(await toggle.getAttribute('aria-label')).toBe('Expand activity to show all text')
  expect(await valueOf(toggle)).toBe('collapsed')
  expect(await labelOf(longRow), "The row's accessibility label keeps the whole command.").toContain(lastLine)
  const collapsedHeight = (await frame(longRow))!.height
  expect(collapsedHeight, 'The collapsed row is a single line.').toBeLessThan(45)

  // A long single-line command is cut at 160 characters.
  const singleTitle = page.getByTestId('codex-activity-title-toolu_long_single_line')
  const singleToggle = page.getByTestId('codex-activity-toggle-toolu_long_single_line')
  await expect(singleTitle, "The single-line command's row is listed under Worked for.").toBeAttached({ timeout: 5_000 })
  expect(await textOf(singleTitle), `The title is cut to its first 160 characters: ${await textOf(singleTitle)}`).toContain(singleLinePreview)
  expect(await textOf(singleTitle), "The collapsed title stops before the line's end.").not.toContain('release-note-040')
  expect(await singleToggle.count(), 'A long single-line title offers an expand control.').toBeGreaterThan(0)
  const singleRow = page.getByTestId('codex-activity-row-toolu_long_single_line')
  const singleCollapsedHeight = (await frame(singleRow))!.height
  expect(singleCollapsedHeight, 'A title wider than the row is cut to one line.').toBeLessThan(45)

  // A short command's row shows its whole title on one line.
  const shortRow = page.getByTestId('codex-activity-row-toolu_short_command')
  const shortTitle = page.getByTestId('codex-activity-title-toolu_short_command')
  await expect(shortTitle, "The short command's row is listed under Worked for.").toBeAttached({ timeout: 5_000 })
  expect(await textOf(shortTitle)).toContain('Running echo release notes checked')
  expect(await textOf(shortTitle), 'A title that fits shows without an ellipsis.').not.toContain('…')
  expect((await frame(shortRow))!.height, "The short command's row is a single line.").toBeLessThan(45)
  expect(await page.getByTestId('codex-activity-toggle-toolu_short_command').count(), 'Every row offers an expand control for its details.').toBeGreaterThan(0)
  await expect(page.getByTestId('codex-activity-duration-toolu_short_command'), 'A collapsed row hides its duration.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'long-command-2-collapsed-previews')
  await attachElementScreenshot(longRow, CASE, 'long-command-2-collapsed-heredoc-row')
  await attachElementScreenshot(shortRow, CASE, 'long-command-2-short-row-one-line')

  await singleToggle.click()
  await expect.poll(async () => await valueOf(singleToggle) === 'expanded' && (await textOf(singleTitle)).includes('release-note-040'),
    { timeout: 5_000, message: 'Expanding the single-line title reveals the end of the line.' }).toBe(true)
  expect((await frame(singleRow))!.height, 'The expanded title wraps past one line.').toBeGreaterThan(singleCollapsedHeight)
  await singleToggle.click()
  await expect.poll(async () => await valueOf(singleToggle) === 'collapsed' && (await textOf(singleTitle)).includes(singleLinePreview), { timeout: 5_000 }).toBe(true)
  expect((await frame(singleRow))!.height, 'Collapsing returns the title to one line.').toBeLessThan(45)

  await toggle.click()
  await expect.poll(async () => await valueOf(toggle) === 'expanded' && (await textOf(longTitle)).includes(lastLine),
    { timeout: 5_000, message: 'Expanding reveals every line of the command.' }).toBe(true)
  expect(await toggle.getAttribute('aria-label')).toBe('Collapse activity')
  expect(await longTitle.innerText(), 'The expanded title has no ellipsis.').not.toContain('…')
  expect((await frame(longRow))!.height, "The expanded row shows the heredoc's lines.").toBeGreaterThan(collapsedHeight + 500)
  await reveal(toggle)
  await attachScreenshot(page, CASE, 'long-command-3-expanded')
  await attachElementScreenshot(toggle, CASE, 'long-command-3-collapse-control')

  await toggle.click()
  await expect.poll(async () => await valueOf(toggle) === 'collapsed' && (await textOf(longTitle)).includes(heredocPreview),
    { timeout: 5_000, message: 'Collapsing restores the preview.' }).toBe(true)
  expect(await toggle.getAttribute('aria-label')).toBe('Expand activity to show all text')
  expect((await frame(longRow))!.height, 'The collapsed row returns to its preview height.').toBeLessThan(collapsedHeight + 2)

  // Reopening the task, left expanded, starts the title collapsed again.
  await toggle.click()
  await expect.poll(() => valueOf(toggle), { timeout: 5_000 }).toBe('expanded')
  await returnToBoard(page)
  await openTask(page, 'Long command title')
  await openWorkedFor()
  await openToolCallGroup(page, 'codex-activity-tool-group-toolu_long_heredoc')
  expect(await scrollTranscriptUntilExists(page, longTitle), 'The reopened task lists the long command again.').toBe(true)
  await expect(toggle).toBeAttached({ timeout: 5_000 })
  expect(await valueOf(toggle), 'A reopened task shows the long title collapsed.').toBe('collapsed')
  expect(await textOf(longTitle)).toContain(heredocPreview)
  await attachScreenshot(page, CASE, 'long-command-4-collapsed-after-reopen')
  await attachElementScreenshot(longRow, CASE, 'long-command-4-collapsed-row-after-reopen')
})

// case-contract: test_conversation_shows_context_compaction | contextCompaction item/started and item/completed coalesce into one concise timeline event; missing summaries ignore malformed opaque payload fields and never render their data, and the event survives a fresh history reload from Playhouse's transcript store with correct prompt/response ordering. While the compaction runs, its row shows a running time that moves every second and a note that new messages wait until it finishes; both go away when it ends.
test('test_conversation_shows_context_compaction', async ({ playhouse }) => {
  test.setTimeout(120_000)
  const CASE = 'test_conversation_shows_context_compaction'
  const executable = playhouse.codexFixture('context-compaction')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  playhouse.cli('task', 'create', '--title', 'Context compaction', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'))
  const taskID = playhouse.taskID('Context compaction')
  await openTask(page, 'Context compaction')
  await sendFromComposer(page, 'Compact the context.')
  const ready = `${executable}.compaction-ready`, release = `${executable}.compaction-release`
  const rowID = 'context-compaction-row-item_playhouse_compaction'
  const sentinelShown = () => page.getByText('COMPACTION_OPAQUE_SENTINEL').count()
  try {
    await waitForFile(ready, 20_000, 'The fixture should hold the running compaction.')
    const row = page.getByTestId(rowID)
    await expect(row).toBeAttached({ timeout: 10_000 })
    expect(await labelOf(row)).toContain('In progress')
    await expect(row).toHaveCount(1)
    expect(await textOf(row)).not.toContain('COMPACTION_OPAQUE_SENTINEL')
    expect(await sentinelShown()).toBe(0)
    const elapsed = page.getByTestId('context-compaction-elapsed-item_playhouse_compaction')
    await expect(elapsed, 'A running compaction shows how long it has run.').toBeAttached({ timeout: 5_000 })
    const firstElapsed = await elapsed.innerText()
    expect(firstElapsed.endsWith('s'), `The running time reads in seconds: ${firstElapsed}`).toBe(true)
    await expect.poll(async () => (await elapsed.count()) ? await elapsed.innerText() : firstElapsed,
      { timeout: 5_000, message: 'The running time moves while the compaction runs.' }).not.toBe(firstElapsed)
    const note = page.getByTestId('context-compaction-note-item_playhouse_compaction')
    expect(await textOf(note)).toContain('New messages wait until it finishes.')
    await attachScreenshot(page, CASE, 'Codex context compaction timer and queue note')
    await attachElementScreenshot(row, CASE, 'Codex compaction row with elapsed timer')
    touch(release, 'Release context compaction.\n')
    const completedRow = page.locator(`[data-testid="${rowID}"][aria-label*="Completed"]`)
    await expect(completedRow).toBeAttached({ timeout: 20_000 })
    // The turn's end reloads the transcript; wait for the reloaded state before counting rows.
    await expect(page.getByTestId(rowID), 'The completed compaction should remain exactly one row after the transcript reloads.').toHaveCount(1, { timeout: 5_000 })
    await expect(elapsed, 'A finished compaction shows no running time.').toHaveCount(0)
    await expect(note, 'A finished compaction holds no message back.').toHaveCount(0)
    expect(await textOf(row)).not.toContain('COMPACTION_OPAQUE_SENTINEL')
    expect(await sentinelShown()).toBe(0)
    const finalMessage = page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'Context compaction completed.' }).first()
    await expect(finalMessage).toBeAttached({ timeout: 10_000 })
    // Each read re-resolves the rows, as an XCUI frame query does: the turn's end reloads them.
    await expect.poll(async () => {
      const [rowFrame, finalFrame] = [await frame(row), await frame(finalMessage)]
      return !!rowFrame && !!finalFrame && rowFrame.y < finalFrame.y
    }, { timeout: 10_000, message: 'The compaction row is drawn above the answer written after it.' }).toBe(true)
    await expectTurnEnded(page, 'The compacting turn ends in the window.')
    const history = playhouse.cli('conversation', 'history', taskID)
    expect((history.activities ?? []).filter((activity: any) => activity.isContextCompaction === true).length).toBe(1)
    await returnToBoard(page)
    await openTask(page, 'Context compaction')
    const reloaded = page.getByTestId(rowID)
    await expect(reloaded).toBeAttached({ timeout: 20_000 })
    expect(await labelOf(reloaded)).toContain('Completed')
    await expect(reloaded).toHaveCount(1)
    expect(await textOf(reloaded)).not.toContain('COMPACTION_OPAQUE_SENTINEL')
    expect(await sentinelShown()).toBe(0)
    const reloadedFinal = page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'Context compaction completed.' }).first()
    expect((await frame(reloaded))!.y).toBeLessThan((await frame(reloadedFinal))!.y)
  } finally {
    touch(release, 'Release compaction after assertion failure.\n')
  }
})

// case-contract: test_conversation_shows_subagent_delegation | During a parent turn, Working for renders open and active agents appear as individual named rows, each with an arrow that opens it, outside it, with available path/model/reasoning metadata and started-working wording; a mid-turn collapse the reader performs is honored. When the final answer arrives, Worked for folds closed; opening it shows the finished agents folded into one collapsed row naming how many agents ran, alongside other Codex activity, and expanding that row reveals every agent row, each still clickable. The UI fixture pauses after the final answer to verify this before turn completion while Stop response remains available. Completed, interrupted, and unknown states survive history reload and remain inspectable after reopening. The child thread opens as read-only through thread/read, thread/turns/list, and thread/items/list without editable controls or thread/resume, and diagnostics retain safe RPC outcomes while excluding conversation text, command output, and diffs. Multiple Codex message deltas and command-output deltas are summarized per item with counts and byte totals, flushed at turn completion, and excluded from individual notification records; lifecycle notifications remain individually logged, and diagnostics exclude conversation text, command output, and diffs. A fresh `conversation subagent-history` read returns the completed child's stored conversation content.
test('test_conversation_shows_subagent_delegation', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_conversation_shows_subagent_delegation'
  const fixtureCopy = playhouse.codexFixture('subagent')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = fixtureCopy
  const finalAnswerPause = `${fixtureCopy}.final-answer-pause`
  const finalAnswerReady = `${fixtureCopy}.final-answer-ready`
  const finalAnswerRelease = `${fixtureCopy}.final-answer-release`
  const subagentReady = `${fixtureCopy}.subagent-ready`, subagentRelease = `${fixtureCopy}.subagent-release`
  for (const file of [finalAnswerReady, finalAnswerRelease]) rmSync(file, { force: true })
  touch(finalAnswerPause, 'Pause final answer until the UI checks the collapsed disclosure.\n')
  const prompt = 'Delegate this task.'
  const childIDs = ['00000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000004']
  const childRow = (id: string) => page.getByTestId(`codex-subagent-row-${id}`)
  const transcriptContains = async (text: string) => (await scrollView(page).getByText(text).count()) > 0
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  try {
    playhouse.cli('task', 'create', '--title', 'Subagent delegation', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'))
    const taskID = playhouse.taskID('Subagent delegation')
    await openTask(page, 'Subagent delegation')
    await sendFromComposer(page, prompt)

    await waitForFile(subagentReady, 20_000, 'The fixture should expose the active child interval before completion.')
    await expect(disclosure(page), 'Active child work should appear in conversation activity.').toBeAttached({ timeout: 10_000 })
    // Every activity in flight here renders outside the section, so the open section has nothing
    // inside it yet; its state is the chevron, not content.
    await expect.poll(() => disclosureValue(page), { timeout: 10_000, message: 'A turn in flight should show its work instead of hiding it behind Working for.' })
      .toBe('Expanded, down chevron')
    const activeChild = childRow(childIDs[0])
    await expect(activeChild, 'The running child should appear as a clickable timeline row beside the open Codex activity.').toBeAttached({ timeout: 10_000 })
    expect(await activityDetails(page).getByTestId(`codex-subagent-row-${childIDs[0]}`).count(), 'Active agents should not be nested inside Working for.').toBe(0)
    expect(await labelOf(activeChild)).toContain('Sandbox review')
    expect(await labelOf(activeChild)).toContain('started working')
    const agentIcon = activeChild.getByRole('img', { name: 'Sandbox review agent icon' })
    await expect(agentIcon, 'The requested robot icon should render in the child timeline row.').toBeAttached({ timeout: 5_000 })
    await assertSubagentIconArtwork(page, agentIcon.locator('img'))
    const secondChild = childRow(childIDs[1])
    await expect(secondChild, 'Every active agent should remain visible outside the Codex activity section.').toBeAttached({ timeout: 5_000 })
    // The open section is a default, not a lock: folding it mid-turn sticks.
    await reveal(disclosure(page))
    await disclosure(page).click()
    await expect.poll(() => disclosureValue(page), { timeout: 5_000, message: 'A reader should still be able to fold the open section while the turn runs.' })
      .toBe('Collapsed, right chevron')
    // Folding the section is what proves the active agents render outside it.
    expect((await activeChild.count()) > 0 && (await secondChild.count()) > 0, 'Active agents render outside the section, so folding it must not hide them.').toBe(true)
    await disclosure(page).click()
    await expect.poll(() => disclosureValue(page), { timeout: 5_000, message: 'Reopening the section mid-turn should restore the open chevron.' })
      .toBe('Expanded, down chevron')
    await expect(childRow(childIDs[0]), 'The interacted update should update the single timeline row instead of creating a duplicate.').toHaveCount(1)
    const metadata = await textOf(activeChild)
    expect(metadata).toContain('/agents/Sandbox review')
    expect(metadata).toContain('gpt-6-sol')
    expect(metadata).toContain('high')
    expect(await labelOf(secondChild), 'Underscored agent names should render with spaces and sentence capitalization.').toContain('Some agent')
    expect(await labelOf(secondChild)).toContain('started working')
    const secondMetadata = await textOf(secondChild)
    expect(secondMetadata).toContain('/agents/some_agent')
    expect(secondMetadata, 'Optional child model metadata may be absent.').not.toContain('gpt-')
    expect(await page.locator('[data-testid="subagent-row-chevron"][aria-label*="Some agent"]').count(), 'Each agent row should show an arrow that opens it.').toBeGreaterThan(0)
    // The running agent's row opens its own conversation, read only.
    await reveal(activeChild)
    await activeChild.click()
    await expect(agentWindow(page), "The running agent's row opens its conversation.").toBeVisible({ timeout: 5_000 })
    touch(subagentRelease, 'Release child to finish and answer read-only inspection requests.\n')
    await expect(page.getByTestId('subagent-back-button')).toBeVisible()
    await expectReadOnlyAgentWindow(page)
    await expect(agentWindow(page).getByText('found the required profile').first(), 'The child view should render its stored conversation content.')
      .toBeVisible({ timeout: 20_000 })
    await closeAgentWindow(page)
    await waitForFile(finalAnswerReady, 20_000, 'The fixture should pause after the final answer appears but before the turn completes.')
    await expect.poll(async () => (await page.getByTestId('codex-worked-duration').count()) > 0 &&
      await disclosureValue(page) === 'Collapsed, right chevron' && await transcriptContains('The subagent inspected the project structure'),
    { timeout: 10_000, message: 'The final answer should immediately fold the section into a collapsed Worked for.' }).toBe(true)
    await expect(page.getByTestId('pause-response-button'), 'The final-answer transition should be checked while the turn is still responding.')
      .toHaveAttribute('aria-label', 'Stop response')
    for (const childID of childIDs) {
      await expect(childRow(childID), 'Agent rows should move inside the collapsed Worked for as soon as the final answer arrives.').toHaveCount(0)
    }
    await reveal(disclosure(page))
    await attachScreenshot(page, CASE, 'Worked for folds when the final answer arrives')
    // Before the turn completes, the open section already folds the finished agents into one row.
    const agentGroup = page.locator('[data-testid^="codex-activity-agent-group-"]').first()
    expect(await expandActivityDetails(page), 'Worked for opens at the final answer.').toBe(true)
    expect(await scrollTranscriptUntilExists(page, agentGroup), 'Worked for should fold the finished agents into one group at the final answer.').toBe(true)
    await expect(agentGroup).toHaveText('3 agents')
    expect(await valueOf(agentGroup)).toBe('collapsed')
    for (const childID of childIDs) await expect(childRow(childID), 'The collapsed agent group hides each agent row at the final answer.').toHaveCount(0)
    const agentGroupID = (await agentGroup.getAttribute('data-testid'))!
    await openToolCallGroup(page, agentGroupID)
    for (const childID of childIDs) {
      await expect(childRow(childID), `The agent group reveals each agent row at the final answer: ${childID}`).toBeAttached({ timeout: 5_000 })
    }
    // Fold both again, so the completed turn shows how the final answer left them.
    await reveal(agentGroup)
    await agentGroup.click()
    await expect.poll(() => valueOf(agentGroup), { timeout: 5_000 }).toBe('collapsed')
    await reveal(disclosure(page))
    await disclosure(page).click()
    await expect.poll(() => disclosureValue(page), { timeout: 5_000 }).toBe('Collapsed, right chevron')
    touch(finalAnswerRelease, 'Allow the parent turn to complete.\n')
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 20_000,
      message: 'The visible composer turn should finish and persist the task status.' }).toBe('Waiting Response')
    await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'codex.rpc.response.succeeded' && event.method === 'turn/start'),
      { timeout: 5_000, message: 'Codex diagnostics should be flushed before checking turn and notification details.' }).toBe(true)
    const codexDiagnostics = playhouse.diagnostics()
    const deltaSummaries = codexDiagnostics.filter(event => event.event === 'codex.notification.summary')
    expect(deltaSummaries.length, 'Streamed Codex deltas should be summarized rather than logged individually.').toBeGreaterThan(0)
    const messageSummary = deltaSummaries.find(event => event.method === 'item/agentMessage/delta')
    expect(messageSummary).toBeTruthy()
    expect(Number(messageSummary!.notificationCount ?? 0)).toBeGreaterThanOrEqual(2)
    expect(Number(messageSummary!.payloadBytes ?? 0)).toBeGreaterThan(0)
    expect(messageSummary!.flushReason).toBe('turn_completed')
    const outputSummary = deltaSummaries.find(event => event.method === 'item/commandExecution/outputDelta')
    expect(outputSummary).toBeTruthy()
    expect(Number(outputSummary!.notificationCount ?? 0)).toBe(2)
    expect(Number(outputSummary!.payloadBytes ?? 0)).toBeGreaterThan(0)
    expect(outputSummary!.flushReason).toBe('turn_completed')
    expect(codexDiagnostics.some(event => event.event === 'codex.notification' &&
      ['item/agentMessage/delta', 'item/plan/delta', 'item/commandExecution/outputDelta'].includes(event.method ?? '')),
    'High-volume delta notifications should not each occupy a diagnostics record.').toBe(false)
    expect(codexDiagnostics.some(event => event.event === 'codex.rpc.request.started' && event.method === 'turn/start')).toBe(true)
    expect(codexDiagnostics.some(event => event.event === 'codex.rpc.response.succeeded' && event.method === 'turn/start')).toBe(true)
    const commandDiagnostic = codexDiagnostics.find(event => event.event === 'codex.notification' && event.method === 'item/completed' &&
      event.itemType === 'commandExecution')
    expect(commandDiagnostic).toBeTruthy()
    expect(commandDiagnostic!.command).toBe('git status --short')
    expect(typeof commandDiagnostic!.workingDirectory).toBe('string')
    expect(realpathSync(commandDiagnostic!.workingDirectory)).toBe(realpathSync(playhouse.repository('primary')))
    expect(Number(commandDiagnostic!.outputBytes ?? 0)).toBeGreaterThan(0)
    const fileDiagnostic = codexDiagnostics.find(event => event.event === 'codex.notification' && event.method === 'item/completed' &&
      event.itemType === 'fileChange')
    expect(fileDiagnostic).toBeTruthy()
    expect(fileDiagnostic!.changedPathCount).toBe('1')
    expect(fileDiagnostic!.changedPaths).toBe('README.md')
    expect(fileDiagnostic!.changeKinds).toBe('update')
    const serialized = JSON.stringify(codexDiagnostics)
    for (const secret of ['CODEX_OUTPUT_NOT_LOGGED', 'CODEX_DIFF_NOT_LOGGED', 'CODEX_STREAMED_OUTPUT_NOT_LOGGED']) expect(serialized).not.toContain(secret)
    expect(serialized, 'Diagnostics must not store the conversation text.').not.toContain(prompt)

    await expect(disclosure(page), 'A delegated task should appear in conversation activity.').toBeAttached({ timeout: 20_000 })
    await expect(page.getByTestId('codex-worked-duration'), 'The completed turn should use the Worked for disclosure.').toBeAttached()
    expect(await disclosureValue(page), 'The final answer should arrive with Worked for collapsed.').toBe('Collapsed, right chevron')
    expect(await transcriptContains('The subagent inspected the project structure'), 'The final answer should remain visible while agent details are collapsed.').toBe(true)
    for (const childID of childIDs) await expect(childRow(childID), 'Agent rows should be hidden inside the collapsed Worked for disclosure.').toHaveCount(0)
    expect(await expandActivityDetails(page), 'Worked for opens.').toBe(true)
    // The finished agents fold into one row naming how many ran, like a run of tool calls.
    expect(await scrollTranscriptUntilExists(page, agentGroup), 'Worked for should fold the finished agents into one group.').toBe(true)
    await expect(agentGroup).toHaveText('3 agents')
    expect(await valueOf(agentGroup)).toBe('collapsed')
    for (const childID of childIDs) await expect(childRow(childID), 'The collapsed agent group hides each agent row.').toHaveCount(0)
    await reveal(agentGroup)
    await attachScreenshot(page, CASE, 'Worked for folds finished agents into one group')
    await attachElementScreenshot(agentGroup, CASE, 'Collapsed agent group')
    await openToolCallGroup(page, agentGroupID)
    for (const childID of childIDs) {
      await expect(childRow(childID), `Expanding the agent group reveals each agent row: ${childID}`).toBeAttached({ timeout: 5_000 })
    }
    await attachScreenshot(page, CASE, 'Expanded agent group lists every agent')
    await openToolCallGroup(page, 'codex-activity-tool-group-item_playhouse_subagent')
    const activityRow = page.getByTestId('codex-activity-row-item_playhouse_subagent')
    expect(await scrollTranscriptUntilExists(page, activityRow), 'The delegation row should remain available above the last message.').toBe(true)
    expect(await labelOf(activityRow)).toContain('Task delegated to subagent')
    expect(await labelOf(activityRow)).toContain('Completed')
    await expect(activityDetails(page).getByText('Agents used', { exact: true })).toBeAttached()
    expect(await labelOf(childRow(childIDs[0]))).toContain('finished working')
    expect(await labelOf(childRow(childIDs[1]))).toContain('was interrupted')
    expect(await childRow(childIDs[2]).count(), 'An unknown child kind should remain inspectable.').toBeGreaterThan(0)
    const activityDetail = page.getByTestId('codex-activity-detail-item_playhouse_subagent')
    await expect(activityDetail, 'The collapsed row hides its detail.').toHaveCount(0)
    await page.getByTestId('codex-activity-toggle-item_playhouse_subagent').click()
    await expect(activityDetail).toBeAttached({ timeout: 5_000 })
    expect(await textOf(activityDetail)).toContain('Inspect the project structure and report relevant files.')
    const childThreadID = childIDs[0]
    for (const method of ['thread/read', 'thread/turns/list', 'thread/items/list']) {
      expect(codexDiagnostics.some(event => event.event === 'codex.rpc.request.started' && event.method === method &&
        event['parameter.threadId'] === childThreadID), `Child inspection should call ${method} for the child thread.`).toBe(true)
    }
    expect(codexDiagnostics.some(event => event.event === 'codex.rpc.request.started' && event.method === 'thread/resume' &&
      event['parameter.threadId'] === childThreadID), 'Inspecting a child thread must not resume it.').toBe(false)

    await reveal(childRow(childThreadID))
    await childRow(childThreadID).click()
    await expect(agentWindow(page), 'An expanded finished agent row should open its conversation.').toBeVisible({ timeout: 5_000 })
    // Reopening the finished child must restore its transcript in the read-only panel.
    await expect(agentWindow(page).getByText('found the required profile').first()).toBeVisible({ timeout: 20_000 })
    await expectReadOnlyAgentWindow(page)
    await closeAgentWindow(page)

    await page.getByTestId('back-to-board-button').click()
    await expect(page.getByTestId('board-title'), 'The task should close before checking its saved conversation history.').toBeVisible({ timeout: 10_000 })
    await openTask(page, 'Subagent delegation')
    await expect(disclosure(page)).toBeAttached({ timeout: 10_000 })
    await expect(page.getByTestId('codex-worked-duration'), 'The reopened final answer should retain the Worked for disclosure.').toBeAttached()
    await expect.poll(() => disclosureValue(page), { timeout: 10_000, message: 'The reopened Worked for is collapsed.' }).toBe('Collapsed, right chevron')
    for (const childID of childIDs) await expect(childRow(childID), 'Agent rows should remain collapsed inside Worked for after reopening.').toHaveCount(0)
    expect(await expandActivityDetails(page), 'The reopened Worked for opens.').toBe(true)
    expect(await scrollTranscriptUntilExists(page, agentGroup), 'The reopened Worked for keeps the agent group.').toBe(true)
    await expect(agentGroup).toHaveText('3 agents')
    expect(await valueOf(agentGroup), 'Reopening the task starts with the agent group collapsed.').toBe('collapsed')
    await openToolCallGroup(page, agentGroupID)
    await expect(childRow(childIDs[0])).toBeAttached({ timeout: 5_000 })
    expect(await labelOf(childRow(childIDs[0])), 'The completed child should remain inspectable after reopening the task.').toContain('finished working')
    expect(await labelOf(childRow(childIDs[1])), 'The interrupted child should remain inspectable after reopening the task.').toContain('was interrupted')
    expect(await childRow(childIDs[2]).count(), 'The unknown child kind should remain inspectable after reopening the task.').toBeGreaterThan(0)
    const reopenedHistory = playhouse.cli('conversation', 'history', taskID)
    const sandboxActivity = (reopenedHistory.activities ?? []).find((activity: any) => activity.childThreadID === childIDs[0])
    expect(sandboxActivity).toBeTruthy()
    const inspected = playhouse.cli('conversation', 'subagent-history', taskID, '--activity', JSON.stringify(sandboxActivity))
    expect((inspected.messages ?? []).some((message: any) => String(message.text ?? '').includes('found the required profile')),
      "A fresh read-only subagent inspection should return the child conversation's stored content.").toBe(true)
    await attachScreenshot(page, CASE, 'Conversation shows and opens a subagent')
  } finally {
    touch(subagentRelease, 'Release active child fixture.\n')
    touch(finalAnswerRelease, 'Release the final answer fixture.\n')
    rmSync(finalAnswerPause, { force: true })
  }
})

/**
 * assertSubagentIconArtwork: samples the rendered robot artwork (the SubagentIcon asset) at the
 * native case's positions: a white head and face, a blue eye and a dark slate outline.
 */
async function assertSubagentIconArtwork(page: Page, icon: Locator) {
  await expect.poll(async () => (await icon.evaluate(image => (image as HTMLImageElement).complete && (image as HTMLImageElement).naturalWidth > 0)),
    { timeout: 5_000, message: 'The subagent icon artwork should load.' }).toBe(true)
  await attachElementScreenshot(icon, 'test_conversation_shows_subagent_delegation', 'Subagent icon artwork sample')
  // The screenshot covers the whole device pixels the icon touches, so a row resting at a
  // fractional offset adds a pixel row; samples are placed relative to the icon's own box.
  const box = (await icon.boundingBox())!
  const png = (await icon.screenshot()).toString('base64')
  const samples = await page.evaluate(async ({ encoded, box }) => {
    const bytes = Uint8Array.from(atob(encoded), character => character.charCodeAt(0))
    const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/png' }))
    const canvas = document.createElement('canvas')
    canvas.width = bitmap.width
    canvas.height = bitmap.height
    const context = canvas.getContext('2d')!
    context.drawImage(bitmap, 0, 0)
    const pixel = (x: number, y: number) => {
      const [r, g, b] = context.getImageData(Math.min(canvas.width - 1, Math.max(0, x)), Math.min(canvas.height - 1, Math.max(0, y)), 1, 1).data
      return [r / 255, g / 255, b / 255]
    }
    const scale = canvas.width / (Math.ceil(box.x + box.width) - Math.floor(box.x))
    const point = (nx: number, ny: number) => [Math.floor((box.x - Math.floor(box.x) + box.width * nx) * scale),
      Math.floor((box.y - Math.floor(box.y) + box.height * ny) * scale)]
    const at = (nx: number, ny: number) => pixel(point(nx, ny)[0], point(nx, ny)[1])
    // The outline is a few pixels wide: the darkest slate pixel near the sample point.
    const darkestSlate = (nx: number, ny: number, radius = 2) => {
      const [cx, cy] = point(nx, ny)
      const candidates: number[][] = []
      for (let dx = -radius; dx <= radius; dx++) for (let dy = -radius; dy <= radius; dy++) candidates.push(pixel(cx + dx, cy + dy))
      return candidates.filter(([r, , b]) => b > r * 1.15).sort((a, b) => Math.max(...a) - Math.max(...b))[0] ?? null
    }
    return { head: at(0.5125, 0.2125), leftEye: at(0.3625, 0.4875), face: at(0.5125, 0.5125), outline: darkestSlate(0.2125, 0.7875) }
  }, { encoded: png, box })
  for (const [part, color] of [['head', samples.head], ['face', samples.face]] as const) {
    expect(Math.min(...color), `The robot's ${part} should render white at its expected position: ${color}`).toBeGreaterThan(0.8)
  }
  expect(samples.leftEye[2], `A blue eye should appear at the expected left-eye position: ${samples.leftEye}`).toBeGreaterThan(samples.leftEye[0] * 1.4)
  expect(samples.outline, 'The lower-left outline should retain the icon\'s slate color.').not.toBeNull()
  expect(Math.max(...samples.outline!), 'The lower-left outline should be dark.').toBeLessThan(0.6)
}
