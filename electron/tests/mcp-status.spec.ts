import { appendFileSync, rmSync, writeFileSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { labelOf, logged, mcpClaudeState, mcpCodexConfig, openMcpPage, writeMcpJSON } from './support/mcp'
import { expect, test } from './support/playhouse'
import { assertRowFitsModal, isListed } from './support/rules'
import { createSkillsTask, jumpToSection, makeSkillRepository, restPointerOffList, selectKind, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * MCP sign-in status and sign-in (PlayhouseUITests+Cases29). Each provider is asked on its own
 * protocol (Claude Code's mcp_status and mcp_authenticate, Codex's mcpServerStatus and
 * mcpServer/oauth/login), so both cases drive a Claude fixture and a Codex fixture together and
 * assert each provider's answers, badges and sign-in separately.
 */

// case-contract: test_mcp_status_reports_sign_in_per_provider | Opening the MCP page asks both agents on its own, with no button to press, which servers they start and which need a sign-in, showing Checking sign-in… while they answer and asking again whenever the page is opened, with their last answer shown at once until the new one arrives: Claude Code, asked with the task's own MCP bridge, reports each server including the ones Playhouse passes it, and Codex reports its own; a server that needs a sign-in shows a Sign in badge with the Claude or Codex logo on its row (labelled Sign in for Claude or Sign in for Codex), and the claude.ai connectors and plugin servers Claude Code starts that no file defines are listed under Also started by Claude Code in the Managed section, a connector that needs a sign-in with the same badge. Asking for one provider only asks that provider. An agent that can't be asked is reported by name on the page while the other agent's answer is still shown. The agents are asked at the same time and each server on its own, and each server's status shows as soon as it is known (mcp status --progress true streams each answer as an mcp_status_provider event naming the servers still being probed), while a server still being probed shows a loader on its row labelled Checking <server> with <agent>: Codex probes each server its configuration defines with its own request, four at a time, so a fifth starts only when one answers, and codex-tool's answer shows while slow codex-remote is still probed; Claude Code answers at once, reporting a server that is still connecting as pending, connects four servers at a time and is asked again until the pending one has settled, which keeps a loader on its row until then; Claude Code's badges appear while Codex is still checking. A Codex server that can't be checked is named in the page's error while the other servers' statuses still show, and a Codex that can't list its servers is asked for all of them at once. A check asked for while the same one is running, such as the page reopened before Codex answered, joins it and gets what already arrived, so Claude Code and each Codex server are asked once, and a check after it finished asks again.
test('test_mcp_status_reports_sign_in_per_provider', async ({ playhouse }) => {
  const CASE = 'test_mcp_status_reports_sign_in_per_provider'
  test.setTimeout(360_000)
  const codex = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  const codexStatus = codex + '.mcp-status', codexStatusFail = codex + '.mcp-status-fail-codex-remote', codexConfigReadFail = codex + '.config-read-fail'
  const codexDelay = codex + '.mcp-status-delay', codexHold = codex + '.mcp-status-hold-codex-remote', codexLog = codex + '.mcp-status-log'
  for (const path of [codexStatusFail, codexConfigReadFail, codexDelay, codexHold, codexLog]) rmSync(path, { force: true })
  const repository = makeSkillRepository(playhouse, 'mcp-status-repo', {})
  writeMcpJSON(mcpClaudeState(playhouse), { mcpServers: { 'claude-remote': { type: 'http', url: 'https://remote.example.com/mcp' } } })
  writeFile(mcpCodexConfig(playhouse), '[mcp_servers.codex-remote]\nurl = "https://codex.example.com/mcp"\n\n[mcp_servers.codex-tool]\ncommand = "codex-tool"\n')
  const claude = playhouse.claudeFixture('claude-fixture-mcp-status')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  writeMcpJSON(claude + '.mcp-status', [
    { name: 'claude-remote', status: 'needs-auth' }, { name: 'claude.ai Notes', status: 'needs-auth' }, { name: 'plugin:kit:helper', status: 'connected' }
  ])
  writeMcpJSON(codexStatus, [
    { name: 'codex-remote', authStatus: 'notLoggedIn', tools: {} }, { name: 'codex-tool', authStatus: 'unsupported', tools: {} }
  ])
  // Claude Code answers slowly, so the page can be seen while it is still checking, and
  // plugin:kit:helper is still connecting; Codex answers codex-tool at once while
  // codex-remote, slow to start, holds its answer until the page was reopened.
  const claudeDelay = claude + '.mcp-status-delay'
  writeFileSync(claudeDelay, '4\n')
  const claudePending = claude + '.mcp-status-pending-plugin:kit:helper'
  writeFileSync(claudePending, 'Still connecting.\n')
  writeFileSync(codexHold, 'Hold codex-remote.\n')
  /** Each Codex server probed, and each Claude Code process asked (its first answer). */
  const asked = (log: string) => logged(log).filter(entry => (entry.answer ?? 1) === 1).length
  const claudeLog = claude + '.mcp-status-log'
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'MCP status', [repository], 'claude')
  const byID = (id: string) => page.getByTestId(id)
  await openTask(page, 'MCP status')
  await openMcpPage(page)
  await expect(byID('mcp-checking-status'), 'The page shows it is checking as soon as it opens.').toBeVisible({ timeout: 10_000 })
  await expect(byID('mcp-checking-status')).toHaveAttribute('aria-label', 'Checking sign-in…')
  await expect(byID('mcp-signin-claude-remote-claude'), 'No badge shows before the agents have answered.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'Checking sign-in while the agents answer')
  await expect(byID('mcp-check-status'), 'There is no button to press: the page checks on its own.').toHaveCount(0)
  await jumpToSection(page, 'mcp', 'global')
  await expect(byID('mcp-row-claude-remote')).toBeVisible({ timeout: 10_000 })
  // Each server is probed on its own: codex-tool's answer shows while codex-remote still has a loader.
  await expect(byID('mcp-probing-codex-remote'), 'A server Codex is still probing shows a loader.').toBeVisible({ timeout: 10_000 })
  expect(await labelOf(byID('mcp-probing-codex-remote'))).toContain('Checking codex-remote with Codex')
  await expect(byID('mcp-probing-codex-tool'), 'A server that has answered has no loader.').toHaveCount(0, { timeout: 10_000 })
  await expect(byID('mcp-signin-claude-remote-claude'), "A server Claude can't start without a sign-in is marked as soon as the page has asked.")
    .toBeVisible({ timeout: 30_000 })
  await expect(byID('mcp-checking-status'), "Claude Code's answer shows while Codex is still checking.").toHaveCount(1)
  await expect(byID('mcp-probing-codex-remote'), "Codex hasn't answered for codex-remote yet.").toHaveCount(1)
  await expect(byID('mcp-signin-codex-remote-codex')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'Each server shows its status as it answers')
  await attachElementScreenshot(byID('skills-page'), CASE, 'A loader on the server Codex is still probing')
  // A server Claude Code is still connecting shows a loader until it has settled.
  await jumpToSection(page, 'mcp', 'managed')
  await expect(byID('mcp-connector-probing-plugin:kit:helper'), 'A server Claude Code is still connecting shows a loader.').toBeVisible({ timeout: 5_000 })
  await expect(byID('mcp-connector-signin-claude.ai Notes'), 'The connectors that have settled already show.').toHaveCount(1)
  await attachScreenshot(page, CASE, 'A server Claude Code is still connecting')
  await attachElementScreenshot(byID('skills-page'), CASE, 'A loader on the server Claude Code is still connecting')
  rmSync(claudePending)
  await expect(byID('mcp-connector-probing-plugin:kit:helper'), 'The loader goes once the server has settled.').toHaveCount(0, { timeout: 15_000 })
  await expect(byID('mcp-connector-plugin:kit:helper')).toHaveCount(1)
  // Leaving the page and coming back while Codex is still answering shows what has
  // arrived at once and joins the check that is running instead of asking Codex again.
  await selectKind(page, 'skills')
  await selectKind(page, 'mcp')
  await expect(byID('mcp-page')).toBeVisible({ timeout: 10_000 })
  await jumpToSection(page, 'mcp', 'global')
  await expect(byID('mcp-signin-claude-remote-claude'), "Coming back shows Claude Code's answer at once.").toBeVisible({ timeout: 3_000 })
  await expect(byID('mcp-checking-status'), 'The page is still checking.').toHaveCount(1)
  await expect(byID('mcp-probing-codex-remote'), 'Coming back joins the probe of codex-remote that is still running.').toHaveCount(1)
  rmSync(codexHold)
  await expect(byID('mcp-signin-codex-remote-codex'), "A server Codex can't start without a sign-in is marked.").toBeVisible({ timeout: 30_000 })
  await expect(byID('mcp-probing-codex-remote'), 'Its loader goes once Codex has answered.').toHaveCount(0, { timeout: 10_000 })
  expect(asked(codexLog), "Codex probed each server once: coming back while it was answering didn't ask again.").toBe(2)
  await expect.poll(() => asked(claudeLog), { timeout: 10_000, message: 'Claude Code, which had answered, is asked again.' }).toBe(2)
  await expect(byID('mcp-signin-codex-tool-codex'), 'A server that needs no sign-in is not marked.').toHaveCount(0)
  // The narrow card keeps a row's sign-in badge, a provider logo and "Sign in", inside it beside the name.
  for (const [server, provider] of [['claude-remote', 'Claude'], ['codex-remote', 'Codex']]) {
    const badge = await byID(`mcp-signin-${server}-${provider.toLowerCase()}`).boundingBox()
    const row = await byID(`mcp-row-${server}`).boundingBox()
    expect(badge!.x + badge!.width, `${server}'s sign-in badge fits inside its row.`).toBeLessThanOrEqual(row!.x + row!.width + 1)
    expect(await labelOf(byID(`mcp-signin-${server}-${provider.toLowerCase()}`)), 'The short badge still names its agent to assistive tech.')
      .toContain(`Sign in for ${provider}`)
    await assertRowFitsModal(page, `mcp-row-${server}`, `mcp-name-${server}`)
  }
  await attachElementScreenshot(byID('skills-page'), CASE, 'Sign-in badges in the narrow MCP modal')
  await expect(byID('mcp-checking-status'), 'The check finishes.').toHaveCount(0, { timeout: 30_000 })
  await expect(byID('mcp-error'), 'Both agents answered.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'Opening the page marks servers that need a sign-in')
  await jumpToSection(page, 'mcp', 'managed')
  await expect(byID('mcp-connector-claude.ai Notes'), 'A claude.ai connector is listed.').toBeVisible({ timeout: 5_000 })
  expect(await isListed(page, 'mcp-connector-claude.ai Notes', 'mcp-group-managed'), 'Connectors are listed in the Managed section.').toBe(true)
  const connectorSignIn = byID('mcp-connector-signin-claude.ai Notes')
  await expect(connectorSignIn, 'A connector that needs a sign-in has the same badge.').toBeVisible()
  await expect(connectorSignIn, 'The badge is a button, not a label.').toBeEnabled()
  // A claude.ai connector is signed in to on claude.ai: the click opens its settings (a test build never opens a browser).
  await connectorSignIn.click()
  await expect(byID('mcp-error'), "Clicking a connector's badge starts no sign-in that could fail.").toHaveCount(0)
  await expect(connectorSignIn, 'The badge stays: it signs in on claude.ai, not here.').toBeEnabled()
  await expect(byID('mcp-connector-plugin:kit:helper'), 'A plugin server is listed.').toHaveCount(1)
  await expect(byID('mcp-connector-signin-plugin:kit:helper'), 'A signed-in plugin server has no sign-in badge.').toHaveCount(0)
  await expect(byID('mcp-connector-claude-remote'), 'A server a file defines is not repeated.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'Servers Claude Code starts on its own')
  const search = byID('mcp-search')
  await search.fill('notes')
  await expect(byID('mcp-connector-plugin:kit:helper'), 'Search filters the servers Claude Code starts on its own.').toHaveCount(0, { timeout: 5_000 })
  await expect(byID('mcp-connector-claude.ai Notes'), 'A connector whose name matches stays, ignoring case.').toHaveCount(1)
  await search.fill('')
  await expect(byID('mcp-connector-plugin:kit:helper'), 'Clearing the search shows every connector again.').toHaveCount(1, { timeout: 5_000 })

  // Opening the page again asks again, now with Codex unable to check codex-remote (slowly,
  // so the page can be seen showing the last answer while it checks).
  writeFileSync(codexStatusFail, 'Fail the status request.\n')
  writeFileSync(codexDelay, '6\n')
  await selectKind(page, 'skills')
  await selectKind(page, 'mcp')
  await expect(byID('mcp-page')).toBeVisible({ timeout: 10_000 })
  await expect(byID('mcp-checking-status'), 'Opening the page checks again.').toBeVisible({ timeout: 10_000 })
  await jumpToSection(page, 'mcp', 'global')
  await expect(byID('mcp-signin-codex-remote-codex'), 'The last answer shows at once while the page checks again.').toHaveCount(1)
  await expect(byID('mcp-signin-claude-remote-claude')).toHaveCount(1)
  await expect(byID('mcp-checking-status'), 'The page is still checking.').toHaveCount(1)
  await attachScreenshot(page, CASE, 'Opening the page again shows the last answer while it checks')
  await expect(byID('mcp-error'), "An agent that can't be asked is reported by name.").toContainText('Codex', { timeout: 30_000 })
  await expect(byID('mcp-signin-claude-remote-claude'), "The other agent's answer is still shown.").toHaveCount(1)
  await expect(byID('mcp-signin-codex-remote-codex'), "Codex's earlier answer is not kept as if it were current.").toHaveCount(0)
  await expect(byID('mcp-error'), "The server that couldn't be checked is named.").toContainText("Couldn't check codex-remote")
  await expect(page.locator('[data-testid="mcp-probing-codex-tool"], [data-testid="mcp-probing-codex-remote"]'), 'Nothing is still being probed.').toHaveCount(0)
  await attachScreenshot(page, CASE, "Opening the page when Codex can't be asked")
  rmSync(codexStatusFail)
  rmSync(claudeDelay)
  rmSync(codexDelay)

  const report = playhouse.cli('mcp', 'status', '--task', task.id)
  expect(Object.keys(report.errors ?? {})).toHaveLength(0)
  const codexOnly = playhouse.cli('mcp', 'status', '--task', task.id, '--provider', 'codex')
  expect(codexOnly.claude ?? [], "Asking for Codex alone doesn't ask Claude Code.").toHaveLength(0)
  expect((codexOnly.codex ?? []).some((each: any) => each.name === 'codex-remote' && each.needsSignIn === true)).toBe(true)
  const claudeOnly = playhouse.cli('mcp', 'status', '--task', task.id, '--provider', 'claude')
  expect(claudeOnly.codex ?? [], "Asking for Claude alone doesn't ask Codex.").toHaveLength(0)
  expect((claudeOnly.claude ?? []).some((each: any) => each.name === 'claude-remote' && each.needsSignIn === true)).toBe(true)
  for (const args of [['--provider', 'gemini'], ['--task', task.id, '--progress', 'maybe']]) {
    const failure = playhouse.cliFailure('mcp', 'status', ...args)
    expect([failure.status, failure.code], `mcp status ${args.join(' ')} is rejected.`).toEqual([2, 'invalid_argument'])
  }
  expect((report.claude ?? []).some((each: any) => each.name === 'codex-tool' && each.status === 'connected'), 'Claude is asked with the servers Playhouse passes it.').toBe(true)
  writeFileSync(codexConfigReadFail, "Can't list servers.\n")
  const whole = playhouse.cli('mcp', 'status', '--task', task.id, '--provider', 'codex')
  expect(new Set((whole.codex ?? []).map((each: any) => each.name)), "A Codex that can't list its servers is asked for all of them at once.")
    .toEqual(new Set(['codex-remote', 'codex-tool']))
  rmSync(codexConfigReadFail)
  rmSync(codexStatus)
  const noCodex = playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: 'none' }, 'mcp', 'status', '--task', task.id)
  expect(noCodex.errors?.codex, "An agent that can't be asked is reported by name.").toBeDefined()
  expect((noCodex.claude ?? []).some((each: any) => each.name === 'claude-remote'), "The other agent's answer is still shown.").toBe(true)
})

// case-contract: test_mcp_authenticate_signs_in_each_provider | The Sign in badge with the Claude or Codex logo on a server (labelled Sign in for Claude or Sign in for Codex) is the button that signs in: it asks that agent to start the OAuth sign-in of that one server (Claude Code's mcp_authenticate, Codex's mcpServer/oauth/login) and returns the authorization link, which the page opens in the browser (a test build only records it, and never opens one) while the badge reads Waiting… (labelled Waiting for sign-in…). A server both agents have shows one Sign in button per agent on the same row, each just that agent's logo so the name keeps room in the narrow card (labelled the same way): each starts only its own agent's sign-in, waiting on one leaves the other clickable, and each badge clears on its own once that agent is signed in. The agent finishes the sign-in when the browser redirects back to it, and the page then checks again by itself and the badge goes away; waiting for it through the CLI keeps the bridge running and returns signed in. Starting one agent's sign-in never asks the other agent, a sign-in nobody finishes times out with a message that names the server, and waiting for a sign-in that was never started or was already reported with either agent, an unknown provider, and a blank server name are rejected or reported without starting anything.
test('test_mcp_authenticate_signs_in_each_provider', async ({ playhouse }) => {
  const CASE = 'test_mcp_authenticate_signs_in_each_provider'
  test.setTimeout(300_000)
  const codex = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  for (const suffix of ['.mcp-status', '.mcp-callback', '.mcp-login']) rmSync(codex + suffix, { force: true })
  const repository = makeSkillRepository(playhouse, 'mcp-auth-repo', {})
  writeMcpJSON(mcpClaudeState(playhouse), { mcpServers: {
    'shared-remote': { type: 'http', url: 'https://remote.example.com/mcp' }, 'claude-other': { type: 'http', url: 'https://other.example.com/mcp' }
  } })
  writeFile(mcpCodexConfig(playhouse), '[mcp_servers.shared-remote]\nurl = "https://remote.example.com/mcp"\n\n[mcp_servers.codex-remote]\nurl = "https://codex.example.com/mcp"\n\n[mcp_servers.codex-other]\nurl = "https://codex-other.example.com/mcp"\n')
  const claude = playhouse.claudeFixture('claude-fixture-mcp-auth')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  writeMcpJSON(claude + '.mcp-status', [{ name: 'shared-remote', status: 'needs-auth' }, { name: 'claude-other', status: 'needs-auth' }])
  writeMcpJSON(codex + '.mcp-status', [
    { name: 'shared-remote', authStatus: 'notLoggedIn', tools: {} },
    { name: 'codex-remote', authStatus: 'notLoggedIn', tools: {} }, { name: 'codex-other', authStatus: 'notLoggedIn', tools: {} }
  ])
  /** The browser's redirect back to the agent, which the fixture reads from a file of server names. */
  const redirect = (name: string, path: string) => appendFileSync(path, name + '\n')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'MCP authenticate', [repository], 'claude')
  const byID = (id: string) => page.getByTestId(id)
  await openTask(page, 'MCP authenticate')
  await openMcpPage(page)
  await jumpToSection(page, 'mcp', 'global')

  const claudeBadge = byID('mcp-signin-shared-remote-claude')
  await expect(claudeBadge, 'The sign-in badges show up without pressing anything.').toBeVisible({ timeout: 30_000 })
  // Codex answers each server on its own, so its badges may follow Claude Code's.
  await expect(byID('mcp-signin-codex-remote-codex')).toBeVisible({ timeout: 10_000 })
  const sharedCodexBadge = byID('mcp-signin-shared-remote-codex')
  await expect(sharedCodexBadge, 'A server both agents have gets a sign-in button for each of them on the same row.').toBeVisible({ timeout: 10_000 })
  await expect(byID('mcp-row-shared-remote')).toHaveCount(1)
  const [shared, lone] = [await sharedCodexBadge.boundingBox(), await byID('mcp-signin-codex-remote-codex').boundingBox()]
  expect(shared!.width, 'A row with a badge for each agent shows just the logos, narrower than a lone Sign in badge.').toBeLessThan(lone!.width)
  // Two sign-in badges, a switch and a menu make this the most crowded row; it still fits the narrow card.
  await assertRowFitsModal(page, 'mcp-row-shared-remote', 'mcp-name-shared-remote')
  await attachElementScreenshot(byID('skills-page'), CASE, 'A server both agents have needs a sign-in for each of them')

  // A real click at the badge's position: it starts the sign-in rather than opening the server's editor.
  await claudeBadge.click()
  await expect.poll(() => labelOf(claudeBadge), { timeout: 15_000, message: 'The badge reads Waiting for sign-in… while Claude Code waits for the browser.' })
    .toContain('Waiting for sign-in')
  await expect(byID('mcp-editor-panel'), "Clicking the badge doesn't open the server's editor.").toHaveCount(0)
  await expect(sharedCodexBadge, "Codex's button on the same server stays available while Claude's waits.").toBeEnabled()
  expect(await labelOf(sharedCodexBadge)).toContain('Sign in for Codex')
  await expect.poll(() => logged(claude + '.mcp-authenticate'), { timeout: 20_000, message: 'Claude Code is asked to sign in to that server only.' })
    .toEqual([{ serverName: 'shared-remote' }])
  expect(logged(codex + '.mcp-login'), "Claude's sign-in doesn't ask Codex.").toEqual([])
  await expect(byID('mcp-signin-codex-remote-codex'), "The other agent's badge is unchanged.").toHaveCount(1)
  await expect(claudeBadge, "A sign-in that is waiting can't be started twice.").toBeDisabled()
  await assertRowFitsModal(page, 'mcp-row-shared-remote', 'mcp-name-shared-remote')
  await attachScreenshot(page, CASE, 'Claude sign-in waiting for the browser')
  redirect('shared-remote', claude + '.mcp-callback')
  await expect(byID('mcp-signin-shared-remote-claude'), 'Once the browser has redirected back, the badge goes away.').toHaveCount(0, { timeout: 30_000 })
  await expect(byID('mcp-error')).toHaveCount(0)
  await expect(byID('mcp-signin-codex-remote-codex')).toHaveCount(1)
  await expect(sharedCodexBadge, "Signing in for Claude doesn't sign the same server in for Codex.").toHaveCount(1)
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, "Claude sign-in finished; the same server still needs Codex's")

  const codexBadge = byID('mcp-signin-codex-remote-codex')
  await codexBadge.click()
  await expect.poll(() => labelOf(codexBadge), { timeout: 15_000 }).toContain('Waiting for sign-in')
  await expect.poll(() => logged(codex + '.mcp-login'), { timeout: 20_000, message: 'Codex is asked to sign in to that server only.' }).toEqual([{ name: 'codex-remote' }])
  expect(logged(claude + '.mcp-authenticate'), "Codex's sign-in doesn't ask Claude Code.").toEqual([{ serverName: 'shared-remote' }])
  await attachScreenshot(page, CASE, 'Codex sign-in waiting for the browser')
  redirect('codex-remote', codex + '.mcp-callback')
  await expect(byID('mcp-signin-codex-remote-codex'), 'The Codex badge goes away too.').toHaveCount(0, { timeout: 30_000 })
  await expect(byID('mcp-error')).toHaveCount(0)
  await expect(byID('mcp-signin-claude-other-claude'), 'Other servers still need theirs.').toHaveCount(1)
  await expect(byID('mcp-signin-codex-other-codex')).toHaveCount(1)
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, 'Both sign-ins finished')

  const quick = { PLAYHOUSE_E2E_MCP_LOGIN_TIMEOUT_SECONDS: '2' }
  const mcp = (environment: NodeJS.ProcessEnv, ...args: string[]) => playhouse.cliWith(environment, 'mcp', ...args, '--task', task.id)
  const started = mcp(quick, 'authenticate', '--provider', 'claude', '--name', 'claude-other')
  expect(started.authorizationUrl).toBe('https://auth.example.test/claude/authorize?server=claude-other')
  const timedOut = mcp(quick, 'authenticate-wait', '--provider', 'claude', '--name', 'claude-other')
  expect(timedOut.signedIn, "A sign-in nobody finishes doesn't sign in.").toBe(false)
  expect(timedOut.error ?? '').toContain('claude-other')
  expect(timedOut.error ?? '').toContain('in time')
  const codexStarted = mcp({}, 'authenticate', '--provider', 'codex', '--name', 'codex-other')
  expect(codexStarted.authorizationUrl).toBe('https://auth.example.test/codex/authorize?server=codex-other')
  const codexTimedOut = mcp(quick, 'authenticate-wait', '--provider', 'codex', '--name', 'codex-other')
  expect(codexTimedOut.signedIn).toBe(false)
  expect(codexTimedOut.error ?? '').toContain('codex-other')
  const never = mcp({}, 'authenticate-wait', '--provider', 'claude', '--name', 'never-started')
  expect(never.signedIn, 'Waiting for a sign-in that was never started reports it.').toBe(false)
  expect(never.error ?? '').toContain('No sign-in')
  for (const [provider, name] of [['claude', 'shared-remote'], ['codex', 'codex-remote']]) {
    const reported = mcp({}, 'authenticate-wait', '--provider', provider, '--name', name)
    expect(reported.signedIn, 'A finished sign-in is reported once; waiting again finds none in progress.').toBe(false)
    expect(reported.error ?? '').toContain('No sign-in')
  }
  for (const [provider, name] of [['gemini', 'shared-remote'], ['claude', '']]) {
    const failure = playhouse.cliFailure('mcp', 'authenticate', '--provider', provider, '--name', name, '--task', task.id)
    expect([failure.status, failure.code], `mcp authenticate --provider ${provider} --name "${name}" is rejected.`).toEqual([2, 'invalid_argument'])
  }
  expect(logged(claude + '.mcp-authenticate').pop(), 'A rejected request starts nothing.').toEqual({ serverName: 'claude-other' })
})
