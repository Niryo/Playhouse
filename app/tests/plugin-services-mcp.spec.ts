import { existsSync, writeFileSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'
import {
  alive, cliResponse, jsonLines, pluginStateOrEmpty, refocusApp, serviceCodexMcpPluginSource, serviceMcpPluginSource, serviceSlowPluginSource, sleep
} from './support/pluginServices'

/**
 * mcp.call (PlayhouseUITests+Cases33): a fully qualified MCP tool called with no model turn,
 * through Claude Code's mcp_call control request or Codex's mcpServer/tool/call, from the CLI and
 * from an installed plugin's background half on app.focus, whose popover shows what it saved. The
 * provider fixtures (claude-code-fixture.py, codex_fixture_plugin.py) answer the tools from
 * `<executable>.mcp-results` and log each call.
 */

const profile = 'mcp__claude_ai_Slack__slack_read_user_profile', search = 'mcp__claude_ai_Slack__slack_search_public_and_private'
const channel = 'mcp__claude_ai_Slack__slack_read_channel'
const seeded = {
  [profile]: { content: [{ type: 'text', text: 'Nir Yosef' }] },
  [search]: { content: [{ type: 'text', text: 'Dana' }, { type: 'text', text: 'Omri' }], structuredContent: { count: 2 }, isError: false }
}
const code = (response: Record<string, any>) => response.error?.code as string | undefined

const CASE = 'test_plugin_mcp_call_warm_session_and_allowlist'
// case-contract: test_plugin_mcp_call_warm_session_and_allowlist | mcp.call (CLI mcp call, Playhouse.mcp.call) calls a fully qualified MCP tool through Claude Code's mcp_call control request with result_not_for_model and no model turn, answering the tool's {content, structuredContent, isError}; a burst of calls reuses one warm Claude Code session, which shuts down once idle, so the next call starts another. A tool Claude Code can't reach fails as tool_failed with its message, a tool slower than the call's timeout as timeout, a name that isn't mcp__<server>__<tool> is invalid_argument, a Claude Code that doesn't advertise mcp_call_result_not_for_model_v1 or no Claude Code at all is unavailable, and a plugin whose manifest lists mcpTools is refused any other tool as permission_denied, both from the CLI and from its own Playhouse.mcp.call, which sends its plugin id. An installed plugin's background half calls mcp.call on app.focus in the daemon and saves the result in its state, which its popover shows. A task move doesn't wait for a script handler stuck on a slow tool, which still finishes; a handler past the service timeout is given up on with its runtime and reported in diagnostics.
test('test_plugin_mcp_call_warm_session_and_allowlist', async ({ playhouse }) => {
  const executable = playhouse.claudeFixture('claude-fixture-ui-mcp')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  writeFileSync(executable + '.mcp-results', JSON.stringify(seeded))
  // The window starts Claude Code sessions of its own (models, MCP status), so the direct calls'
  // sessions are told apart by the process each call reached.
  const sessions = () => new Set(jsonLines(executable + '.mcp-calls').map(call => call?.pid).filter(pid => typeof pid === 'number')).size
  writeInstalledPlugin(playhouse, 'slack-reader', serviceMcpPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Slack Reader', icon: 'bubble.left', extra: { events: ['app.focus'], mcpTools: [search] } })
  writeInstalledPlugin(playhouse, 'slow-service', serviceSlowPluginSource, { placement: 'composerActions', presentation: 'headless',
    extra: { events: ['task.statusChanged'] } })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'refresh')

  // The window's focus wakes the background half, which calls the tool with no model turn.
  await refocusApp(app)
  await expect.poll(() => pluginStateOrEmpty(playhouse, 'slack-reader').people, { timeout: 30_000, message: "The service saves the tool's result." }).toEqual(['Dana', 'Omri'])
  const entry = el('plugin-entry-slack-reader')
  await expect(entry).toBeVisible({ timeout: 10_000 })
  await entry.click()
  const people = el('mcp-people')
  await expect.poll(async () => (await people.count()) ? pluginText(people) : '', { timeout: 10_000, message: 'The popover shows what the service read.' }).toBe('Dana, Omri')
  await attachScreenshot(page, CASE, 'The popover shows the people its background half read with mcp.call')
  await attachElementScreenshot(el('plugin-surface-slack-reader'), CASE, 'Slack DMs read by mcp.call, with no model turn')
  await page.keyboard.press('Escape')
  const calls = jsonLines(executable + '.mcp-calls')
  expect(calls.at(-1)?.tool).toBe(search)
  expect(calls.at(-1)?.resultNotForModel).toBe(true)
  await expect.poll(() => pluginStateOrEmpty(playhouse, 'slack-reader').denied, { timeout: 15_000,
    message: "Playhouse.mcp.call sends the plugin's id, so its mcpTools refuse an unlisted tool." }).toBe('permission_denied')

  // More calls reuse the warm session.
  const answer = playhouse.cli<Record<string, any>>('mcp', 'call', '--tool', profile, '--arguments', '{"user":"U1"}')
  expect(answer.content?.[0]?.text).toBe('Nir Yosef')
  expect(sessions(), 'A burst of calls starts Claude Code once.').toBe(1)
  expect(existsSync(executable + '.history'), 'No model turn ran.').toBe(false)
  const failed = cliResponse(playhouse, ['mcp', 'call', '--tool', 'mcp__linear__list_issues'])
  expect(failed.status).toBe(1)
  expect(code(failed.response)).toBe('tool_failed')
  expect(failed.response.error?.message ?? '').toContain('MCP server not connected: linear')
  expect(cliResponse(playhouse, ['mcp', 'call', '--tool', 'slack_read']).status).toBe(2)
  const denied = cliResponse(playhouse, ['mcp', 'call', '--tool', profile, '--plugin', 'slack-reader'])
  expect(denied.status).toBe(1)
  expect(code(denied.response), "A plugin's mcpTools catch a tool it didn't list.").toBe('permission_denied')

  // Idle, the session shuts down; the next call starts Claude Code again.
  playhouse.cliWith({ PLAYHOUSE_E2E_MCP_SESSION_IDLE_SECONDS: '1' }, 'mcp', 'call', '--tool', profile)
  const pid = jsonLines(executable + '.mcp-calls').at(-1)?.pid as number
  expect(typeof pid).toBe('number')
  await expect.poll(() => alive(pid), { timeout: 15_000, message: "The idle session's Claude Code exits." }).toBe(false)
  playhouse.cli('mcp', 'call', '--tool', profile)
  expect(sessions(), 'After the idle shutdown, a call starts a new session.').toBe(2)

  // A slow tool: mcp.call's timeout, a move that doesn't wait for script handlers, and the handlers' own timeout.
  writeFileSync(executable + '.mcp-results', JSON.stringify({ [profile]: seeded[profile], [channel]: { content: [{ type: 'text', text: 'hi' }] } }))
  writeFileSync(executable + '.mcp-call-delay', JSON.stringify({ [channel]: 4 }))
  const timedOut = cliResponse(playhouse, ['mcp', 'call', '--tool', channel, '--timeout', '1'])
  expect(timedOut.status).toBe(1)
  expect(code(timedOut.response)).toBe('timeout')
  const moved = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Slow plugin move', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary')).id
  const started = Date.now()
  playhouse.cli('plugin', 'event', 'task.statusChanged', '--payload', JSON.stringify({ taskID: moved, from: 'In Progress', to: 'Review' }))
  expect(Date.now() - started, "A move waits for the built-ins' reactions, not for script handlers.").toBeLessThan(3_000)
  await expect.poll(() => pluginStateOrEmpty(playhouse, 'slow-service').after, { timeout: 30_000, message: 'The slow handler still finishes.' }).toBe('Review')
  playhouse.cliWith({ PLAYHOUSE_E2E_PLUGIN_SERVICE_TIMEOUT_SECONDS: '1' }, 'plugin', 'event', 'task.statusChanged', '--payload', JSON.stringify({ taskID: moved, from: 'Review', to: 'Done' }))
  await expect.poll(() => pluginStateOrEmpty(playhouse, 'slow-service').before, { timeout: 15_000, message: 'The handler starts.' }).toBe('Done')
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'plugin.service.failed' && String(event.errors ?? '').includes("didn't finish within 1 seconds")),
    { timeout: 15_000, message: 'The timed-out handlers are reported in diagnostics.' }).toBe(true)
  await sleep(5_000)
  expect(pluginStateOrEmpty(playhouse, 'slow-service').after, 'A handler past its timeout is given up on, with its runtime.').toBe('Review')

  // A Claude Code that can't call tools directly.
  const unsupported = playhouse.claudeFixture('claude-fixture-ui-no-mcp-call')
  const refused = cliResponse(playhouse, ['mcp', 'call', '--tool', profile], { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: unsupported })
  expect(refused.status).toBe(1)
  expect(code(refused.response)).toBe('unavailable')
  expect(refused.response.error?.message ?? '').toContain("can't call MCP tools directly")
  const none = cliResponse(playhouse, ['mcp', 'call', '--tool', profile], { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: 'none' })
  expect(none.status).toBe(1)
  expect(code(none.response)).toBe('unavailable')
})

const CODEX = 'test_plugin_mcp_call_codex'
// case-contract: test_plugin_mcp_call_codex | mcp.call with provider codex (CLI mcp call --provider codex, Playhouse.mcp.call with {provider: "codex"}) calls the tool through the shared Codex app-server's mcpServer/tool/call on one ephemeral, read-only thread that a burst of calls reuses and that is released (thread/unsubscribe) once idle, with no turn, answering the tool's {content, structuredContent, isError}. A tool Codex can't reach fails as tool_failed with its message, one slower than the call's timeout as timeout, a Codex without mcpServer/tool/call or no Codex at all is unavailable, and a plugin's mcpTools refuse any other tool as permission_denied. A plugin's background half calls it on app.focus and saves the result in its state, which its popover shows.
test('test_plugin_mcp_call_codex', async ({ playhouse }) => {
  const executable = playhouse.codexFixture('ui-mcp')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  writeFileSync(executable + '.mcp-results', JSON.stringify(seeded))
  const lines = (suffix: string): Record<string, any>[] => jsonLines(executable + suffix).filter(line => line && typeof line === 'object')
  writeInstalledPlugin(playhouse, 'codex-reader', serviceCodexMcpPluginSource, { placement: 'mainSidebar', presentation: 'popover',
    name: 'Codex Reader', icon: 'bubble.left', extra: { events: ['app.focus'], mcpTools: [search] } })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'refresh')

  // The window's focus wakes the background half, which calls the tool through Codex with no turn.
  await refocusApp(app)
  await expect.poll(() => pluginStateOrEmpty(playhouse, 'codex-reader').people, { timeout: 30_000, message: "The service saves the Codex tool's result." }).toEqual(['Dana', 'Omri'])
  const entry = el('plugin-entry-codex-reader')
  await expect(entry).toBeVisible({ timeout: 10_000 })
  await entry.click()
  const people = el('mcp-people')
  await expect.poll(async () => (await people.count()) ? pluginText(people) : '', { timeout: 10_000, message: 'The popover shows what the service read.' }).toBe('Dana, Omri')
  await attachScreenshot(page, CODEX, 'The popover shows the people its background half read through Codex')
  await attachElementScreenshot(el('plugin-surface-codex-reader'), CODEX, "Slack DMs read by Codex's mcpServer/tool/call")
  await page.keyboard.press('Escape')
  expect(lines('.mcp-calls').at(-1)?.server).toBe('claude_ai_Slack')
  expect(lines('.mcp-calls').at(-1)?.tool).toBe('slack_search_public_and_private')

  const answer = playhouse.cli<Record<string, any>>('mcp', 'call', '--provider', 'codex', '--tool', profile, '--arguments', '{"user":"U1"}')
  expect(answer.content?.[0]?.text).toBe('Nir Yosef')
  expect(lines('.mcp-calls').at(-1)?.arguments?.user).toBe('U1')
  expect(lines('.ephemeral-threads').length, 'A burst of calls reuses one ephemeral thread.').toBe(1)
  expect(lines('.ephemeral-threads')[0]?.sandbox).toBe('read-only')
  expect(new Set(lines('.mcp-calls').map(call => call.threadId).filter(Boolean)).size).toBe(1)
  expect(existsSync(executable + '.turn-starts'), 'No turn ran.').toBe(false)
  const warm = lines('.ephemeral-threads')[0]?.threadId as string
  expect(warm).toBeTruthy()
  playhouse.cliWith({ PLAYHOUSE_E2E_MCP_SESSION_IDLE_SECONDS: '1' }, 'mcp', 'call', '--provider', 'codex', '--tool', profile)
  await expect.poll(() => lines('.unsubscribed').some(line => line.threadId === warm), { timeout: 15_000, message: 'The idle thread is released.' }).toBe(true)
  playhouse.cli('mcp', 'call', '--provider', 'codex', '--tool', profile)
  expect(lines('.ephemeral-threads').length, 'After the release, a call starts a new thread.').toBe(2)
  const failed = cliResponse(playhouse, ['mcp', 'call', '--provider', 'codex', '--tool', 'mcp__linear__list_issues'])
  expect(failed.status).toBe(1)
  expect(code(failed.response)).toBe('tool_failed')
  expect(failed.response.error?.message ?? '').toContain('MCP server not connected: linear')
  const denied = cliResponse(playhouse, ['mcp', 'call', '--provider', 'codex', '--tool', profile, '--plugin', 'codex-reader'])
  expect(denied.status).toBe(1)
  expect(code(denied.response)).toBe('permission_denied')

  writeFileSync(executable + '.mcp-results', JSON.stringify({ [channel]: { content: [{ type: 'text', text: 'hi' }] } }))
  writeFileSync(executable + '.mcp-call-delay', JSON.stringify({ [channel]: 4 }))
  const timedOut = cliResponse(playhouse, ['mcp', 'call', '--provider', 'codex', '--tool', channel, '--timeout', '1'])
  expect(timedOut.status).toBe(1)
  expect(code(timedOut.response)).toBe('timeout')

  const unsupported = playhouse.codexFixture('ui-no-mcp-call')
  const refused = cliResponse(playhouse, ['mcp', 'call', '--provider', 'codex', '--tool', profile], { PLAYHOUSE_E2E_CODEX_EXECUTABLE: unsupported })
  expect(refused.status).toBe(1)
  expect(code(refused.response)).toBe('unavailable')
  expect(refused.response.error?.message ?? '').toContain("can't call MCP tools directly")
  const none = cliResponse(playhouse, ['mcp', 'call', '--provider', 'codex', '--tool', profile], { PLAYHOUSE_E2E_CODEX_EXECUTABLE: 'none' })
  expect(none.status).toBe(1)
  expect(code(none.response)).toBe('unavailable')
  const gemini = cliResponse(playhouse, ['mcp', 'call', '--provider', 'gemini', '--tool', profile])
  expect(gemini.status).toBe(2)
  expect(code(gemini.response)).toBe('invalid_argument')
})
