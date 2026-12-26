import { spawnSync } from 'node:child_process'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { completeHeldCodexTurn, expectHoverEmphasis, expectText, open, textOf } from './support/usage'

/**
 * The task card's token counter and the Token Stats modal's overview (PlayhouseUITests+Cases25):
 * real Claude Code and Codex app-server fixture turns, read back through the daemon's
 * `task token-usage` and the window.
 */

const CLAUDE = 'test_task_token_usage_records_claude_turn_breakdown'
const CODEX = 'test_task_token_usage_records_codex_turn_breakdown'

function createClaudeTask(playhouse: Playhouse, title: string): string {
  return playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
}

// case-contract: test_task_token_usage_records_claude_turn_breakdown | A task starts with no recorded tokens, and its Token Stats modal says so plainly with no totals shown. Running a real Claude Code fixture turn parses that turn's reported usage into Playhouse's four buckets, adds them to the task's running totals, and records a per-turn row naming the provider and the tools, skills and MCP servers that ran in it. A second turn adds to the totals and appends its own row rather than replacing the first, and the per-tool rollup counts the turns each tool took part in. Call-level accounting spans the main agent and its subagents: an empty task's `callUsage` reports itself unavailable, and after a turn it reports exact model-call, total-sent, output and final-transcript figures read from the session files (counting each message ID once, ignoring repeated and zero-usage lines, and including the subagent's own file), which a second turn adds to rather than replaces. A Claude turn whose session files cannot be read still counts its calls live from the stream. The task card replaces its old dot with a compact live counter of total sent, which is hidden while that total is still zero, whose tooltip names the sent total, call count and final transcript size, and both the Token Stats context-menu item and a click on the counter itself, a button that highlights on hover, open a modal labelling 'Final transcript size' and 'Total sent (incl. subagents)' beside the call and output counts, the per-tool rollup and the per-turn breakdown. Excluding cache reads (uncached input + cache write + output, subagent included) is 855 per turn, doubling after a second turn, and also reaches the live stream when the session files cannot be read; an empty task reports it unavailable. A task saved before the cache split existed (call usage without the split, plus turn-level buckets) still loads, reports its call counts and total sent, omits the per-call excluding-cache figures, and falls back to the turn buckets minus cache reads (170 for 100 input, 50 output, 400 cache read and 20 cache write); its modal hides the Excluding cache reads headline. The modal also labels 'Excluding cache reads (incl. subagents)' with its main-agent and subagent split.
test('test_task_token_usage_records_claude_turn_breakdown', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui-token-usage')
  const { app, page } = await open(playhouse)
  const taskID = createClaudeTask(playhouse, 'Token usage task')
  const taskCard = card(page, 'Token usage task')
  await expect(taskCard).toBeVisible({ timeout: 10_000 })
  const counter = page.getByTestId(`task-token-usage-counter-${taskID}`)
  await expect(counter, 'A task with no recorded tokens should hide its card counter.').toHaveCount(0)
  await attachScreenshot(page, CLAUDE, 'task-card-hides-its-counter-before-any-tokens-are-recorded')
  const emptySummary = playhouse.cli('task', 'token-usage', taskID)
  expect(emptySummary.callUsage?.available).toBe(false)
  expect(emptySummary.callUsage?.totalTokensExcludingCacheReads).toBeUndefined()
  expect(emptySummary.tokensExcludingCacheReads).toBe(0)

  await taskCard.click({ button: 'right' })
  await page.getByTestId('token-stats-task-menu-item').click()
  const emptyState = page.getByTestId('token-stats-empty')
  await expect(emptyState, 'Token Stats should say plainly that nothing has been recorded yet.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('token-stats-total'), 'An empty task should show no totals.').toHaveCount(0)
  await attachScreenshot(page, CLAUDE, 'token-stats-modal-before-any-turns-have-run')
  await page.getByTestId('close-token-stats-button').click()
  await expect(emptyState).toHaveCount(0, { timeout: 5_000 })

  // "Tell me a story." reports a task outcome, so each turn ends in exactly one result message.
  playhouse.cli('conversation', 'send', taskID, '--message', 'Tell me a story.')
  playhouse.cli('conversation', 'send', taskID, '--message', 'Tell me a story.')
  // Two fixture turns, each with two main-agent calls (sending 550 and 650) and two subagent
  // calls (300 and 340): 8 calls, 3,680 sent, final context 650.
  await expect.poll(() => textOf(counter), { timeout: 15_000, message: 'The counter should report everything sent, subagents included, across both turns.' })
    .toBe('3.7K tokens sent · 8 calls · 650 final transcript')
  await expect(counter, 'The tooltip names the sent total, call count and final transcript size.')
    .toHaveAttribute('title', '3.7K tokens sent · 8 calls · 650 final transcript. Click for Token Stats')
  await attachScreenshot(page, CLAUDE, 'task-card-shows-its-live-token-counter-beside-the-time')
  await attachElementScreenshot(taskCard, CLAUDE, 'task-card-token-counter')

  // The counter is a button: its hit area is padded well past the 10pt text, hovering highlights
  // it, and clicking its edge (not the text) opens Token Stats.
  const counterBox = (await counter.boundingBox())!
  expect(counterBox.height, "The counter's hit area should be taller than its small text.").toBeGreaterThanOrEqual(20)
  await expectHoverEmphasis(page, counter)
  await attachScreenshot(page, CLAUDE, 'token-counter-highlights-on-hover')
  await counter.click({ position: { x: counterBox.width * 0.06, y: counterBox.height / 2 } })

  const total = page.getByTestId('token-stats-total')
  await expectText(page, 'token-stats-total', '3,200')
  await expectText(page, 'token-stats-final-transcript', '650')
  await expectText(page, 'token-stats-total-sent', '3,680')
  // Per turn, uncached input + cache write + output: 360 main + 495 subagent.
  await expectText(page, 'token-stats-excluding-cache', '1,710')
  await expectText(page, 'token-stats-excluding-cache-split', 'Excluding cache reads: 720 main agent · 990 subagents')
  await expectText(page, 'token-stats-total-calls', '8 model calls · 4 main, 4 across 2 subagents')
  await expectText(page, 'token-stats-output', 'Output 170')
  const modal = page.getByTestId('token-stats')
  for (const label of ['Final transcript size', 'Total sent (incl. subagents)', 'Excluding cache reads (incl. subagents)'])
    await expect(modal.getByText(label, { exact: true }), `The modal labels ${label}.`).toBeVisible()
  await expect(page.getByTestId('token-stats-tool-Bash'), 'The rollup should name the tool the turns ran.').toBeAttached()
  await expect(page.locator('[data-testid^="token-stats-turn-"]'), 'Each recorded turn should have its own row.').toHaveCount(2)
  await attachScreenshot(page, CLAUDE, 'token-stats-modal-breaks-usage-down-by-tool-and-by-turn')
  await page.getByTestId('close-token-stats-button').click()
  await expect(total, 'Token Stats should close again.').toHaveCount(0, { timeout: 5_000 })

  const summary = playhouse.cli('task', 'token-usage', taskID)
  expect(summary.totalTokens).toBe(3_200)
  expect(summary.turns?.length).toBe(2)
  const calls = summary.callUsage
  expect(calls.totalCalls).toBe(8)
  expect(calls.totalSentTokens).toBe(3_680)
  expect(calls.totalTokensExcludingCacheReads).toBe(1_710)
  expect(summary.tokensExcludingCacheReads).toBe(1_710)

  // A task saved before the cache split existed: call usage without the split plus turn buckets.
  const legacyTitle = 'Legacy token usage task'
  const legacyID = createClaudeTask(playhouse, legacyTitle)
  const legacySnapshots = '{"claude:legacy":{"provider":"claude","updatedAt":800000000,"main":{"calls":2,"sentTokens":1200,"outputTokens":60,"lastContextTokens":650},"subagents":{"old":{"calls":1,"sentTokens":300,"outputTokens":10,"lastContextTokens":300}}}}'
  // The window and the daemon hold the store open, so both close before the store is seeded; the
  // relaunched window starts a fresh daemon that reads the seeded row instead of a cached task.
  await app.close()
  playhouse.cli('daemon', 'shutdown')
  const seed = spawnSync('/usr/bin/sqlite3', [join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'),
    `UPDATE board_tasks SET callUsageSnapshotsData = CAST('${legacySnapshots}' AS BLOB), totalInputTokens = 100, totalOutputTokens = 50, totalCacheReadTokens = 400, totalCacheCreationTokens = 20 WHERE title = '${legacyTitle}'`],
  { encoding: 'utf8' })
  expect(seed.status, `Seeding the pre-split task should succeed: ${seed.stderr}`).toBe(0)
  const relaunched = await open(playhouse)
  const legacySummary = playhouse.cli('task', 'token-usage', legacyID)
  const legacyCalls = legacySummary.callUsage
  expect(legacyCalls.available).toBe(true)
  expect(legacyCalls.totalSentTokens).toBe(1_500)
  expect(legacyCalls.totalTokensExcludingCacheReads, 'Without the split there is no per-call figure.').toBeUndefined()
  expect(legacySummary.tokensExcludingCacheReads, 'The fallback is the turn buckets minus cache reads.').toBe(170)
  const legacyCard = card(relaunched.page, legacyTitle)
  await expect(legacyCard).toBeVisible({ timeout: 10_000 })
  await legacyCard.click({ button: 'right' })
  await relaunched.page.getByTestId('token-stats-task-menu-item').click()
  await expectText(relaunched.page, 'token-stats-total-sent', '1,500')
  await expect(relaunched.page.getByTestId('token-stats-excluding-cache'), 'A pre-split task hides the Excluding cache reads headline.').toHaveCount(0)
  await attachScreenshot(relaunched.page, CLAUDE, 'token-stats-modal-for-a-task-saved-before-the-cache-split')
  // Done is the modal's default button, so Return closes it.
  await relaunched.page.keyboard.press('Enter')
  await expect(relaunched.page.getByTestId('token-stats-total-sent'), 'Return pressed Done and closed Token Stats.').toHaveCount(0, { timeout: 5_000 })
  expect(calls.finalTranscriptTokens).toBe(650)
  expect(calls.subagents?.count).toBe(2)
})

// case-contract: test_task_token_usage_records_codex_turn_breakdown | A Codex app-server fixture turn's usage reaches the same per-task totals and per-turn breakdown through Codex's own wire shape, mapping its cached-input bucket onto Playhouse's cache-read bucket and leaving cache-write at zero. The recorded turn row names Codex as its provider, Codex's input count includes its cached tokens, so the input bucket excludes them rather than counting them twice. Per-call usage notifications streamed before the turn ends, including those of a subagent thread that names its parent, reach the same call-level accounting once each (a repeated notification is ignored), and the Token Stats modal shows those Codex totals, call counts and final transcript size in the app. Excluding cache reads, the figure counts each call's uncached input plus cache write plus output, main thread and subagent alike (780), and the modal shows it with its main-agent and subagent split.
test('test_task_token_usage_records_codex_turn_breakdown', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('token-usage')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await open(playhouse)
  const taskID = playhouse.createTaskFixture('Codex token usage', { roots: [playhouse.repository('primary')] })
  const taskCard = card(page, 'Codex token usage')
  await expect(taskCard).toBeVisible({ timeout: 10_000 })

  await completeHeldCodexTurn(playhouse, executable, taskID, 'Complete this task.')

  // One Codex fixture turn: 3 calls (two main sending 700 and 900, one subagent sending 300),
  // 1,900 sent, and a final transcript of 900.
  const counter = page.getByTestId(`task-token-usage-counter-${taskID}`)
  await expect.poll(() => textOf(counter), { timeout: 15_000, message: "A Codex turn's per-call usage, subagent included, should reach the card's counter." })
    .toBe('1.9K tokens sent · 3 calls · 900 final transcript')

  await taskCard.click({ button: 'right' })
  await page.getByTestId('token-stats-task-menu-item').click()
  await expectText(page, 'token-stats-total', '1,050')
  await expectText(page, 'token-stats-final-transcript', '900')
  await expectText(page, 'token-stats-total-sent', '1,900')
  // Codex's input includes cached tokens: main (200+30)+(300+40), subagent 200+10.
  await expectText(page, 'token-stats-excluding-cache', '780')
  await expectText(page, 'token-stats-excluding-cache-split', 'Excluding cache reads: 570 main agent · 210 subagents')
  await expectText(page, 'token-stats-total-calls', '3 model calls · 2 main, 1 across 1 subagent')
  await attachScreenshot(page, CODEX, 'token-stats-modal-shows-a-codex-turns-usage')
  await page.getByTestId('close-token-stats-button').click()

  const summary = playhouse.cli('task', 'token-usage', taskID)
  const usage = summary.usage
  expect(usage.cacheReadTokens, "Codex's cached input maps onto the cache-read bucket.").toBe(250)
  expect(usage.cacheCreationTokens, 'Codex reports no cache-write bucket.').toBe(0)
  expect(summary.turns?.[0]?.provider).toBe('codex')
  expect(usage.inputTokens, "Codex's input count includes its cached tokens, which are not counted twice.").toBe(650)
  const calls = summary.callUsage
  expect(calls.totalCalls).toBe(3)
  expect(calls.totalSentTokens).toBe(1_900)
  expect(calls.totalTokensExcludingCacheReads).toBe(780)
  expect(summary.tokensExcludingCacheReads).toBe(780)
  expect(calls.totalOutputTokens).toBe(80)
  expect(calls.finalTranscriptTokens).toBe(900)
  expect(calls.subagents?.calls).toBe(1)
})
