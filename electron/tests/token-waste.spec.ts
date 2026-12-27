import { attachScreenshot, card } from './support/board'
import { expect, test } from './support/playhouse'
import {
  completeHeldCodexTurn, expectText, open, openTokenStats, revealRawInputRow, runClaudeTokenWasteTurn, showSection, textOf
} from './support/usage'

/**
 * Token Stats' token map (PlayhouseUITests+Cases25): the Wasters, Tools & MCP and Overhead
 * sections read from a Claude Code fixture's request log and a Codex fixture's rollout files.
 */

const CLAUDE = 'test_task_token_waste_ranks_claude_items_by_size'
const CODEX = 'test_task_token_waste_ranks_codex_items_by_size'

// case-contract: test_task_token_waste_ranks_claude_items_by_size | A task with no conversation reports its token map unavailable, with no wasters, tools or agents. After a Claude Code fixture turn whose session file logs every request (a shape, blobs, and transcript lines referenced by hash, including a parallel tool call sent as one message), the map reads the main agent and its subagent, and the main agent's final transcript tokens equal its last request's context exactly. The largest item is the MCP tool's 1,000-line log, ranked by the tokens it added, flagged as removed by the compaction, and sharing the tokens of the request it arrived in with its call by characters. The tools rollup ranks that MCP tool first by tokens added, the MCP server rollup counts its defined and called tools and what its definitions cost, the overhead lists the system prompt, each built-in tool definition and the server's definitions as sent with every request, the README read twice is one repeated result, the request that re-sent its context without the prompt cache is the one cache miss, and the compaction is counted. The Token Stats modal shows these in its Wasters, Tools & MCP and Overhead sections.
test('test_task_token_waste_ranks_claude_items_by_size', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const { page, taskID } = await runClaudeTokenWasteTurn(playhouse, 'Claude token waste')
  playhouse.cli('task', 'create', '--title', 'No conversation yet', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude')
  await expect(card(page, 'No conversation yet')).toBeVisible({ timeout: 10_000 })
  await openTokenStats(page, 'No conversation yet')
  await showSection(page, 'wasters')
  await expect(page.getByTestId('token-stats-map-unavailable'), 'A task with no conversation has nothing to map.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('token-stats-raw-input-button'), 'There is no raw input to open yet.').toBeDisabled()
  await attachScreenshot(page, CLAUDE, 'a-task-with-no-conversation-has-no-token-map-yet')
  await page.getByTestId('close-token-stats-button').click()
  await expect(page.getByTestId('token-stats-map-unavailable')).toHaveCount(0, { timeout: 5_000 })

  await openTokenStats(page, 'Claude token waste')
  await showSection(page, 'wasters')
  await expectText(page, 'token-stats-waster-0-label', 'fixturelogs/query_logs')
  await expect(page.getByTestId('token-stats-waster-0-removed'), 'The compaction removed the log.').toBeVisible({ timeout: 5_000 })
  await expectText(page, 'token-stats-waster-0-requests', '×63')
  const waste = playhouse.cli('task', 'token-waste', taskID)
  const tokensPerCopy = (waste.duplicates?.[0]?.tokensPerCopy as number).toLocaleString('en-US')
  await expectText(page, 'token-stats-duplicate-0-copies', `2 copies of ${tokensPerCopy}`)
  await expectText(page, 'token-stats-cache-miss-0-request', 'Request 34')
  await attachScreenshot(page, CLAUDE, 'wasters-rank-the-mcp-log-first-then-show-the-repeated-read-and-the-cache-miss')

  await showSection(page, 'tools')
  await expectText(page, 'token-stats-measured-tool-fixturelogs/query_logs-total', '18,000')
  await expect(page.getByTestId('token-stats-measured-tool-Bash'), 'Every tool that ran has its own row.').toBeAttached()
  await expectText(page, 'token-stats-server-fixturelogs-total', '18,000')
  await attachScreenshot(page, CLAUDE, 'tools-and-mcp-servers-by-the-tokens-they-added')

  await showSection(page, 'overhead')
  const modal = page.getByTestId('token-stats')
  await expect(modal.getByText('MCP server fixturelogs · 2 tool definitions').first()).toBeVisible({ timeout: 5_000 })
  await expect(modal.getByText('System prompt (part 1)').first()).toBeAttached()
  await expect(page.getByTestId('token-stats-agent-claude/fxw'), "The subagent's file is its own agent.").toBeAttached()
  await attachScreenshot(page, CLAUDE, 'overhead-sent-with-every-request-and-each-agent')
  await page.getByTestId('close-token-stats-button').click()

  const report = playhouse.cli('task', 'token-waste', taskID)
  expect(report.wasters?.[0]?.label).toBe('fixturelogs/query_logs')
  expect(report.tools?.[0]?.totalTokens).toBe(18_000)
})

// case-contract: test_task_token_waste_ranks_codex_items_by_size | A Codex fixture turn whose thread and subagent have rollout files gives the same map from Codex's own format: a request was sent the instructions plus every item before its own output, the final transcript's tokens equal the last request's input exactly after a compaction replaced the history, Codex's unsaved tool definitions appear as one hidden-overhead item sent with every request, encrypted reasoning is shown by its size, the MCP tool's log is the largest item and was removed by the compaction, the repeated README read and the cache miss are reported, and the subagent's thread is its own agent. With --turn, the turn's map places each request in the turn by the rollout's own timestamps: its five main requests with the compaction, its subagent's one request, the log still the largest item, and a summary listing only that turn with its 6 model calls. The raw input's final transcript lists the hidden overhead, the instructions and the replacement history once each without the removed log, and an item's full text, from a tool output or from the replacement history, reads back exactly as Codex saved it, in chunks, with its call named. The single-request scope rebuilds each Codex request from the rollout and labels it reconstructed: the latest request is the final transcript in order, request 4 flags both README reads and both of their outputs as exact duplicates, each request's items add up to the input Codex reported with its cached share as cache read and no cache write, and the JSON export holds the base instructions and the input items exactly as saved. The Token Stats modal shows the Codex wasters, the hidden overhead and the subagent, showing the log opens its full text, and the raw input's single request reads as reconstructed, with request 4's duplicates flagged.
test('test_task_token_waste_ranks_codex_items_by_size', async ({ playhouse }) => {
  test.setTimeout(240_000)
  // The fixture writes its rollout under the profile's CODEX_HOME, which the window's own
  // requests name as the folder to read session files from.
  const executable = playhouse.codexFixture('token-waste')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await open(playhouse)
  const taskID = playhouse.createTaskFixture('Codex token waste', { roots: [playhouse.repository('primary')] })
  await expect(card(page, 'Codex token waste')).toBeVisible({ timeout: 10_000 })
  await completeHeldCodexTurn(playhouse, executable, taskID, 'Show token waste.')
  const threadID = playhouse.cli('task', 'get', taskID).codexThreadID as string
  expect(threadID).toBeTruthy()

  await openTokenStats(page, 'Codex token waste')
  await showSection(page, 'wasters')
  await expectText(page, 'token-stats-waster-0-label', 'fixturelogs/query_logs')
  await expect(page.getByTestId('token-stats-waster-0-removed'), 'The compaction removed the log.').toBeVisible({ timeout: 5_000 })
  await expectText(page, 'token-stats-cache-miss-0-request', 'Request 4')
  await attachScreenshot(page, CODEX, 'codex-wasters-rank-the-mcp-log-first')
  await page.getByTestId('token-stats-waster-0-show').click()
  await expectText(page, 'raw-input-text-label', 'fixturelogs/query_logs')
  const firstLine = page.getByTestId('raw-input-text-line-1')
  await expect(firstLine, "The Codex log's full text opens from its waster row.").toBeVisible({ timeout: 10_000 })
  expect(await textOf(firstLine), 'The first line is the log exactly as Codex saved it.').toContain('2026-11-03T10:00:01Z INFO fixture log line 0001')
  await attachScreenshot(page, CODEX, 'showing-the-codex-waster-opens-the-log-as-codex-saved-it')
  await page.getByTestId('close-raw-input-button').click()
  await showSection(page, 'overhead')
  await expect(page.getByTestId('token-stats').getByText('Tool definitions and other context Codex does not save').first(),
    "Codex's unsaved tool definitions show as one hidden-overhead line.").toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId(`token-stats-agent-codex/${threadID}-subagent`), 'The subagent thread is its own agent.').toBeAttached()
  await attachScreenshot(page, CODEX, 'codex-overhead-includes-the-hidden-tool-definitions-and-the-subagent')

  await page.getByTestId('token-stats-raw-input-button').click()
  const requestScope = page.getByTestId('raw-input-scope-request')
  await expect(requestScope).toBeVisible({ timeout: 10_000 })
  await requestScope.click()
  await expectText(page, 'raw-input-request-number', 'Request 5 of 5')
  await expectText(page, 'raw-input-request-exactness', 'Reconstructed')
  expect(await textOf(page.getByTestId('raw-input-request-note')), 'The view says how the Codex request was rebuilt.')
    .toMatch(/^Reconstructed: Codex resends the whole history/)
  await expectText(page, 'raw-input-request-usage', 'Reported input 4,400 (uncached 500 · cache read 3,900) · items add up to 4,400 · 0 repeated')
  await page.getByTestId('raw-input-request-previous').click()
  await expectText(page, 'raw-input-request-number', 'Request 4 of 5')
  await revealRawInputRow(page, 'raw-input-request-row-11')
  await expectText(page, 'raw-input-request-row-9-repeat', 'Duplicate 1 of 2')
  await expectText(page, 'raw-input-request-row-11-repeat', 'Duplicate 2 of 2 · first at #10')
  await attachScreenshot(page, CODEX, 'a-reconstructed-codex-request-flags-the-readme-read-sent-twice')
  await page.getByTestId('close-raw-input-button').click()
  await page.getByTestId('close-token-stats-button').click()

  const report = playhouse.cli('task', 'token-waste', taskID)
  const overhead = report.overhead as Record<string, unknown>[]
  expect(overhead.some(item => item.kind === 'hiddenOverhead' && item.everyRequest === true)).toBe(true)
  expect(report.agents?.[0]?.finalTranscriptTokens).toBe(4_400)

  // The turn's own Token Stats place each Codex request in it by the rollout's own timestamps.
  const history = playhouse.cli('conversation', 'history', taskID)
  const turnID = (history.messages as Record<string, unknown>[]).find(message => message.role === 'user' && message.text === 'Show token waste.')?.turnID as string
  expect(turnID).toBeTruthy()
  const scoped = playhouse.cli('task', 'token-waste', taskID, '--turn', turnID)
  const scopedAgents = scoped.agents as Record<string, unknown>[]
  expect(scopedAgents.map(agent => agent.requests), 'The turn made five main requests and its subagent\'s one.').toEqual([5, 1])
  expect(scopedAgents.map(agent => agent.compactions)).toEqual([1, 0])
  expect(scoped.wasters?.[0]?.label).toBe('fixturelogs/query_logs')
  const turnUsage = playhouse.cli('task', 'token-usage', taskID, '--turn', turnID)
  expect((turnUsage.turns as Record<string, unknown>[]).map(turn => turn.id)).toEqual([turnID])
  expect(turnUsage.callUsage?.totalCalls).toBe(6)
})
