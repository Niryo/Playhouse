import { existsSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { attachRegionScreenshot } from './support/chatPages'
import { openMcpPage, rowProviders as mcpRowProviders } from './support/mcp'
import { clickPluginAction } from './support/pluginMenus'
import { expect, test } from './support/playhouse'
import { openSkillsPage, revealHint } from './support/skills'
import { transcriptMessage } from './support/transcript-live'
import { expectText, openTokenStats, showSection, textOf } from './support/usage'
import {
  createOpenCodeTask, killDaemon, makeSkillRepository, openTaskFromAnywhere, rawCLIWith, skillManifest, skillsCodexHome, skillsHome,
  useOpenCodeFixture, waitForOpenCodeTurn, writeSkill, writeText
} from './support/transcript-opencode'

/**
 * What OpenCode reads itself, as the Skills, Rules and MCP catalogs mark it, and the token map
 * read from an OpenCode session's messages (PlayhouseUITests+Cases36).
 *
 * The token map's turn is sent from the composer and its map read in the Token Stats modal, as
 * natively, and through the same CLI reads the paired CLI case makes.
 */

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

const CATALOG = 'test_opencode_catalog_marks_what_opencode_cannot_use'

/** The agents a skill row's provider mark names (`-both` for every agent), as the native rowProviders reads them. */
async function skillProviders(page: Page, name: string): Promise<string[]> {
  const row = page.getByTestId(`skill-row-${name}`)
  await expect(row, `skill-row-${name} is listed.`).toBeVisible({ timeout: 10_000 })
  const base = `skill-provider-${name}-`
  const marks = await row.locator(`[data-testid^="${base}"]`).evaluateAll(elements => elements.map(element => element.getAttribute('data-testid') ?? ''))
  if (marks.length === 0) return []
  const suffix = marks[0].slice(base.length)
  return suffix === 'both' ? ['claude', 'codex', 'opencode'] : suffix.split('-').sort()
}

/** revealSkillHint: rests on the skill's row until its hint shows, then returns the hint. */
const revealSkillHint = (page: Page, name: string) => revealHint(page, `skill-hint-${name}`, `skill-row-${name}`)

/** The text a skill's hint shows where it is defined, with any OpenCode note (accessibleLabelOrValue). */
async function skillLocation(page: Page, name: string): Promise<string> {
  const location = page.getByTestId(`skill-location-${name}`)
  await expect(location).toBeVisible({ timeout: 5_000 })
  return `${(await location.getAttribute('aria-label')) ?? ''} ${(await location.textContent()) ?? ''}`
}

// case-contract: test_opencode_catalog_marks_what_opencode_cannot_use | The Skills, Rules and MCP pages mark OpenCode only on what it finds itself, since Playhouse passes its one shared server nothing. For a task on two repositories: the working repository's committed skill is every agent's; a skill committed in the second repository is Claude's and Codex's only, noting that OpenCode reads skills only from the task's working folder; a private skill is Claude's and Codex's only, noting that OpenCode reads only the repository's and the home folder's skills; a Codex-only global skill is Claude's and Codex's only, while global .agents and .claude skills are every agent's; and a working-folder skill turned off in Playhouse still lists OpenCode, noting that OpenCode still uses it. The repositories' .mcp.json servers are Claude's and Codex's only. The working repository's AGENTS.md reaches OpenCode, which still reads it when it is turned off, while ~/.agents/AGENTS.md, which Playhouse shares with Claude and Codex, doesn't; a CLAUDE.md reaches OpenCode only in the working folder with no AGENTS.md beside it, and the global CLAUDE.md only until OpenCode's own global AGENTS.md exists. A plugin editor can't run on OpenCode: one authored with OpenCode as its provider starts on Codex, and switching it to OpenCode is refused, saying plugin editors need Claude or Codex. In the window, the Skills page shows the two-agent mark and the note in each skill's hint and every agent's mark on the global .agents and .claude skills, the MCP page shows the two-agent mark, and a plugin editor's provider menu, once it lists the installed providers, doesn't offer OpenCode or its install.
test('test_opencode_catalog_marks_what_opencode_cannot_use', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const first = makeSkillRepository(playhouse, 'oc-catalog-first', {
    '.agents/skills/oc-first-skill/SKILL.md': skillManifest('oc-first-skill', 'Committed in the working repository'),
    '.claude/skills/oc-first-off/SKILL.md': skillManifest('oc-first-off', 'Turned off in Playhouse'),
    'AGENTS.md': 'Working repository rules.\n',
    'CLAUDE.md': 'Claude rules beside AGENTS.md.\n',
    '.mcp.json': '{"mcpServers": {"oc-first-server": {"type": "stdio", "command": "first"}}}'
  })
  const second = makeSkillRepository(playhouse, 'oc-catalog-second', {
    '.claude/skills/oc-second-skill/SKILL.md': skillManifest('oc-second-skill', 'Committed in the second repository'),
    'CLAUDE.md': "The second repository's rules.\n",
    '.mcp.json': '{"mcpServers": {"oc-second-server": {"type": "stdio", "command": "second"}}}'
  })
  const home = skillsHome(playhouse)
  writeSkill(join(skillsCodexHome(playhouse), 'skills'), 'oc-codex-only', 'A Codex-only global skill')
  writeSkill(join(home, '.agents/skills'), 'oc-global-agents', 'A global .agents skill')
  writeSkill(join(home, '.claude/skills'), 'oc-global-claude', 'A global .claude skill')
  writeText(join(home, '.claude/CLAUDE.md'), 'Global Claude rules.\n')
  writeText(join(home, '.agents/AGENTS.md'), 'Shared global rules.\n')
  // OpenCode and Codex are installed and Claude isn't, so the plugin editor's menu offers Add
  // Claude only once the daemon has reported what's installed.
  useOpenCodeFixture(playhouse, 'opencode-fixture-ui-catalog')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui-catalog')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = 'none'
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode catalog', [first, second])
  playhouse.cli('skills', 'create', '--task', taskID, '--scope', 'private', '--root', first, '--name', 'oc-private', '--description', 'Private to the first repository')
  const byName = (entries: any[] | undefined): Record<string, any> => Object.fromEntries((entries ?? []).map(entry => [entry.name, entry]))
  const catalog = playhouse.cli('skills', 'list', '--task', taskID)
  const offID = byName(catalog.repositories?.[0]?.skills)['oc-first-off']?.id
  expect(offID, 'The working repository lists the skill to turn off.').toBeTruthy()
  playhouse.cli('skills', 'disable', '--task', taskID, '--skill', offID)

  await openTaskFromAnywhere(page, 'OpenCode catalog')
  await attachScreenshot(page, CATALOG, 'opencode-16-catalog-task')
  await openSkillsPage(page)
  expect(await skillProviders(page, 'oc-first-skill'), "The working repository's skill keeps every agent.").toEqual(['claude', 'codex', 'opencode'])
  await revealSkillHint(page, 'oc-first-skill')
  expect(await skillLocation(page, 'oc-first-skill'), 'A skill every agent uses has no OpenCode note.').not.toContain('OpenCode')
  expect(await skillProviders(page, 'oc-global-agents'), 'OpenCode reads global .agents skills itself.').toEqual(['claude', 'codex', 'opencode'])
  expect(await skillProviders(page, 'oc-global-claude'), "OpenCode reads Claude Code's global skills itself.").toEqual(['claude', 'codex', 'opencode'])
  expect(await skillProviders(page, 'oc-second-skill'), "The second repository's skill is Claude's and Codex's only.").toEqual(['claude', 'codex'])
  const secondHint = await revealSkillHint(page, 'oc-second-skill')
  expect(await skillLocation(page, 'oc-second-skill'), 'The hint says why.').toContain("Not on OpenCode: it reads skills only from the task's working folder")
  await attachElementScreenshot(secondHint, CATALOG, 'opencode-16-second-repository-skill-hint')
  expect(await skillProviders(page, 'oc-private'), "A private skill is Claude's and Codex's only.").toEqual(['claude', 'codex'])
  const privateHint = await revealSkillHint(page, 'oc-private')
  expect(await skillLocation(page, 'oc-private'), 'The hint says why.').toContain('reads only skills in the repository and your home folder')
  await attachElementScreenshot(privateHint, CATALOG, 'opencode-16-private-skill-hint')
  expect(await skillProviders(page, 'oc-codex-only'), "A Codex-only global skill is Claude's and Codex's only.").toEqual(['claude', 'codex'])
  const codexHint = await revealSkillHint(page, 'oc-codex-only')
  expect(await skillLocation(page, 'oc-codex-only'), 'The hint says why.').toContain("doesn't read Codex's skill folder")
  await attachElementScreenshot(codexHint, CATALOG, 'opencode-16-codex-only-skill-hint')
  expect(await skillProviders(page, 'oc-first-off'), 'OpenCode still uses a skill it finds itself.').toContain('opencode')
  const offHint = await revealSkillHint(page, 'oc-first-off')
  expect(await skillLocation(page, 'oc-first-off'), 'The hint says OpenCode still uses it.').toContain('OpenCode still uses it')
  await attachElementScreenshot(offHint, CATALOG, 'opencode-16-turned-off-skill-hint')
  await attachScreenshot(page, CATALOG, 'opencode-16-skills-page')
  await page.mouse.move(2, 2)
  await expect(offHint).toBeHidden()
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
  // The catalog the page shows, as the paired CLI case reads it.
  const skills = playhouse.cli('skills', 'list', '--task', taskID)
  const firstSkills = byName(skills.repositories?.[0]?.skills)
  const secondSkills = byName(skills.repositories?.[1]?.skills)
  const globalSkills = byName(skills.global)
  expect(firstSkills['oc-first-skill']?.providers, 'The working repository\'s skill keeps every agent.').toEqual(['claude', 'codex', 'opencode'])
  expect(String(firstSkills['oc-first-skill']?.providerNote ?? ''), 'A skill every agent uses has no OpenCode note.').not.toContain('OpenCode')
  expect(globalSkills['oc-global-agents']?.providers, 'OpenCode reads global .agents skills itself.').toEqual(['claude', 'codex', 'opencode'])
  expect(globalSkills['oc-global-claude']?.providers, "OpenCode reads Claude Code's global skills itself.").toEqual(['claude', 'codex', 'opencode'])
  expect(secondSkills['oc-second-skill']?.providers, "The second repository's skill is Claude's and Codex's only.").toEqual(['claude', 'codex'])
  expect(String(secondSkills['oc-second-skill']?.providerNote ?? ''), 'The hint says why.').toContain("reads skills only from the task's working folder")
  expect(firstSkills['oc-private']?.providers, "A private skill is Claude's and Codex's only.").toEqual(['claude', 'codex'])
  expect(String(firstSkills['oc-private']?.providerNote ?? ''), 'The hint says why.').toContain('reads only skills in the repository and your home folder')
  expect(globalSkills['oc-codex-only']?.providers, "A Codex-only global skill is Claude's and Codex's only.").toEqual(['claude', 'codex'])
  expect(String(globalSkills['oc-codex-only']?.providerNote ?? ''), 'The hint says why.').toContain("doesn't read Codex's skill folder")
  expect(firstSkills['oc-first-off']?.providers ?? [], 'OpenCode still uses a skill it finds itself.').toContain('opencode')
  expect(String(firstSkills['oc-first-off']?.providerNote ?? ''), 'The hint says OpenCode still uses it.').toContain('OpenCode still uses it')

  await openMcpPage(page)
  expect(await mcpRowProviders(page, 'oc-catalog-first:oc-first-server'), "OpenCode doesn't read .mcp.json.").toEqual(['claude', 'codex'])
  expect(await mcpRowProviders(page, 'oc-catalog-second:oc-second-server')).toEqual(['claude', 'codex'])
  await attachElementScreenshot(page.getByTestId('mcp-row-oc-catalog-first:oc-first-server'), CATALOG, 'opencode-17-mcp-row-claude-and-codex')
  await attachScreenshot(page, CATALOG, 'opencode-17-mcp-page')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
  const servers = byName((playhouse.cli('mcp', 'list', '--task', taskID).repositories ?? []).flatMap((section: any) => section.servers ?? []))
  expect(servers['oc-first-server']?.providers, "OpenCode doesn't read .mcp.json.").toEqual(['claude', 'codex'])
  expect(servers['oc-second-server']?.providers).toEqual(['claude', 'codex'])

  const rules = playhouse.cli('rules', 'list', '--task', taskID)
  const workingRules: any[] = rules.repositories?.[0]?.rules ?? []
  const agents = workingRules.find(rule => rule.name === 'AGENTS.md')
  expect(agents, 'The working repository lists its AGENTS.md.').toBeTruthy()
  expect(agents.providers ?? []).toContain('opencode')
  expect(agents.sharedWith ?? [], 'OpenCode reads AGENTS.md itself.').not.toContain('opencode')
  const shared = (rules.global ?? []).find((rule: any) => String(rule.name ?? '').endsWith('.agents/AGENTS.md'))
  expect(shared?.providers, 'Playhouse shares ~/.agents/AGENTS.md with Claude and Codex only.').toEqual(['claude', 'codex'])
  const providers = (list: any[] | undefined, name: string): string[] => (list ?? []).find(rule => String(rule.name ?? '').endsWith(name))?.providers ?? []
  expect(providers(workingRules, 'CLAUDE.md'), 'OpenCode reads AGENTS.md, not a CLAUDE.md beside it.').not.toContain('opencode')
  expect(providers(rules.repositories?.[1]?.rules, 'CLAUDE.md'), 'OpenCode reads rules only from the working folder.').not.toContain('opencode')
  const aloneID = createOpenCodeTask(playhouse, 'OpenCode catalog second alone', [second])
  const aloneRules = playhouse.cli('rules', 'list', '--task', aloneID)
  expect(providers(aloneRules.repositories?.[0]?.rules, 'CLAUDE.md'), "OpenCode reads the working folder's CLAUDE.md when it has no AGENTS.md.").toContain('opencode')
  expect(providers(rules.global, '.claude/CLAUDE.md'), "OpenCode reads Claude Code's global CLAUDE.md.").toContain('opencode')
  writeText(join(home, '.config/opencode/AGENTS.md'), "OpenCode's own global rules.\n")
  const replaced = playhouse.cli('rules', 'list', '--task', taskID)
  expect(providers(replaced.global, '.claude/CLAUDE.md'), "OpenCode's own global AGENTS.md replaces CLAUDE.md for it.").not.toContain('opencode')
  playhouse.cli('rules', 'disable', '--task', taskID, '--rule', agents.id)
  const disabledRules = playhouse.cli('rules', 'list', '--task', taskID)
  const disabled = (disabledRules.repositories?.[0]?.rules ?? []).find((rule: any) => rule.name === 'AGENTS.md')
  expect(disabled?.alwaysOnFor ?? [], 'OpenCode still reads a turned-off AGENTS.md.').toContain('opencode')

  // A plugin editor isn't offered OpenCode.
  const authored = playhouse.cli('plugin', 'author', '--placement', 'mainSidebar', '--name', 'OC Plugin', '--presentation', 'popover', '--provider', 'opencode')
  const editor = authored.task
  expect(editor?.conversationProvider, 'A plugin editor asked for on OpenCode starts on Codex.').toBe('codex')
  const editorID: string = editor.id
  const refused = rawCLIWith(playhouse, {}, 'conversation', 'provider', editorID, 'set', 'opencode')
  expect(refused.status, refused.text).toBe(2)
  expect(refused.text).toContain("Plugin editors can't use OpenCode")
  const sessions = playhouse.cli('plugin', 'sessions')
  expect((sessions.sessions ?? []).find((entry: any) => entry.id === editorID)?.conversationProvider, 'The refused switch leaves the editor on Codex.').toBe('codex')
  playhouse.cli('plugin', 'mode', '--on')
  await clickPluginAction(app as ElectronApplication, 'OC Plugin \u2014 Main sidebar (Unsaved)', 'Edit\u2026')
  const providerMenu = page.getByTestId('conversation-provider-menu')
  await expect(providerMenu, "The plugin editor's composer has a provider menu.").toBeVisible({ timeout: 15_000 })
  // Add Claude shows only once the daemon has reported what's installed.
  const menuItem = (id: string) => page.getByRole('menu').getByTestId(id)
  const addClaude = menuItem('conversation-provider-install-claude')
  await expect.poll(async () => {
    if (await page.getByRole('menu').count() === 0) {
      if (!(await providerMenu.isEnabled())) return false
      await providerMenu.click()
    }
    if (await addClaude.waitFor({ state: 'visible', timeout: 2_000 }).then(() => true, () => false)) return true
    await page.keyboard.press('Escape')
    return false
  }, { timeout: 30_000, message: 'The menu lists the installed providers and offers to add Claude.' }).toBe(true)
  const codexItem = menuItem('conversation-provider-codex')
  await expect(codexItem, 'The menu offers Codex.').toBeVisible()
  await expect(menuItem('conversation-provider-opencode'), "A plugin editor's provider menu doesn't offer the installed OpenCode.").toHaveCount(0)
  await expect(menuItem('conversation-provider-install-opencode'), 'Nor does it offer to install OpenCode.').toHaveCount(0)
  await attachRegionScreenshot(page, CATALOG, [codexItem, addClaude], 'opencode-18-plugin-editor-provider-menu')
  await page.keyboard.press('Escape')
})

const TOKENS = 'test_opencode_token_map_reads_session_messages'

// case-contract: test_opencode_token_map_reads_session_messages | An OpenCode task with no turn has no token map. After an OpenCode turn that reads a long build log and runs an explore subagent, the token map reads the messages OpenCode's server lists for the task's session and the subagent's child session, which the turn wrote beside the store before it finished: each assistant message is a request that was sent every message before it, the build log the read tool returned is the largest item, OpenCode's system prompt and tool definitions, which its server doesn't return, are one hidden-overhead item sent with every request and measured at about the 2,000 tokens the fixture bills for them, the final transcript's tokens equal the last request's reported input, and the subagent's child session is its own agent. With --turn, the turn's map holds its three main requests and the subagent's one, and its summary lists 4 model calls. The raw input's single-request scope labels each request reconstructed, its items add up to the input OpenCode reported with the earlier request's share as cache read, the log's full text reads back exactly as OpenCode returned it, and the JSON export holds the messages the request was sent. The map still reads after the daemon restarts with OpenCode gone, and deleting the task removes the messages it saved. The Token Stats modal shows the build log as the largest waster and opens its full text, lists the hidden overhead and the subagent, and the raw input's latest request reads as reconstructed.
test('test_opencode_token_map_reads_session_messages', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-token-map')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode token map', [playhouse.repository('primary')])
  const empty = playhouse.cli('task', 'token-waste', taskID)
  expect(empty.available, 'A task with no OpenCode turn has no token map.').toBe(false)
  await openTaskFromAnywhere(page, 'OpenCode token map')
  await sendFromComposer(page, '[[token-map]] Map the tokens.')
  const turn = await waitForOpenCodeTurn(playhouse, page, executable, '[[token-map]]')
  await expect(transcriptMessage(page, 'OpenCode fixture mapped its tokens.')).toBeAttached({ timeout: 15_000 })
  await attachScreenshot(page, TOKENS, 'OpenCode token map turn')
  const child: string = turn.child
  const log: string = turn.log
  expect(child, 'The fixture names the subagent child session.').toBeTruthy()
  expect(log, 'The fixture records the build log it returned.').toBeTruthy()
  const sessionID: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
  expect(sessionID).toBeTruthy()
  const logs = join(playhouse.dataDirectory, 'opencode-request-logs')
  expect(existsSync(join(logs, `${sessionID}.jsonl`)), "The turn wrote its session's messages beside the store.").toBe(true)

  // Token Stats on the board: the build log is the largest waster and opens its full text, the
  // overhead lists OpenCode's hidden system prompt and the subagent, and the latest request reads
  // as reconstructed.
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await openTokenStats(page, 'OpenCode token map')
  await showSection(page, 'wasters')
  await expectText(page, 'token-stats-waster-0-label', 'read')
  await attachScreenshot(page, TOKENS, 'OpenCode wasters rank the build log first')
  await page.getByTestId('token-stats-waster-0-show').click()
  await expectText(page, 'raw-input-text-label', 'read')
  const firstLine = page.getByTestId('raw-input-text-line-1')
  await expect(firstLine, "The build log's full text opens from its waster row.").toBeVisible({ timeout: 10_000 })
  expect(await textOf(firstLine), 'The first line is the log exactly as OpenCode returned it.').toContain('fixture build log line 0000: compiled module 0')
  await attachScreenshot(page, TOKENS, 'Showing the OpenCode waster opens the build log')
  await page.getByTestId('close-raw-input-button').click()
  await showSection(page, 'overhead')
  await expect(page.getByTestId('token-stats').getByText('System prompt, tool definitions and other context OpenCode does not return').first(),
    "OpenCode's system prompt and tools show as one hidden-overhead line.").toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId(`token-stats-agent-opencode/${child}`), "The subagent's child session is its own agent.").toBeAttached({ timeout: 5_000 })
  await attachScreenshot(page, TOKENS, 'OpenCode overhead lists the hidden system prompt and the subagent')
  await page.getByTestId('token-stats-raw-input-button').click()
  const requestScope = page.getByTestId('raw-input-scope-request')
  await expect(requestScope).toBeVisible({ timeout: 10_000 })
  await requestScope.click()
  await expectText(page, 'raw-input-request-number', 'Request 3 of 3')
  await expectText(page, 'raw-input-request-exactness', 'Reconstructed')
  expect(await textOf(page.getByTestId('raw-input-request-note')), 'The view says how the OpenCode request was rebuilt.')
    .toMatch(/^Reconstructed: OpenCode resends the session's messages/)
  await attachScreenshot(page, TOKENS, 'An OpenCode request rebuilt from the session\'s messages')
  await page.getByTestId('close-raw-input-button').click()
  await page.getByTestId('close-token-stats-button').click()
  await expect(page.getByTestId('token-stats')).toHaveCount(0, { timeout: 5_000 })

  const report = playhouse.cli('task', 'token-waste', taskID)
  const agents: any[] = report.agents ?? []
  expect(agents.map(agent => agent.id)).toEqual(['opencode', `opencode/${child}`])
  expect(agents[0]?.requests).toBe(3)
  const hidden = (report.overhead ?? []).find((item: any) => item.kind === 'hiddenOverhead')
  expect(hidden, 'OpenCode\'s system prompt and tools are one hidden-overhead item.').toBeTruthy()
  expect(hidden.everyRequest).toBe(true)
  const hiddenTokens = Number(hidden.tokens ?? 0)
  expect(hiddenTokens >= 1_900 && hiddenTokens <= 2_100, `The hidden overhead is about what the fixture bills: ${JSON.stringify(hidden)}`).toBe(true)
  const topItem = report.wasters?.[0]?.item
  expect(Number.isInteger(topItem), 'The largest waster names its item.').toBe(true)
  const text = playhouse.cli('task', 'raw-input-text', taskID, '--item', String(topItem), '--length', '100000')
  expect(text.text, 'The log reads back exactly as OpenCode returned it.').toBe(log)
  const rawPage = playhouse.cli('task', 'raw-input', taskID, '--scope', 'request')
  const request = rawPage.request
  expect(request, 'The raw input has a single-request scope.').toBeTruthy()
  expect(request.itemTokens, 'The items add up to the input OpenCode reported.').toBe(request.contextTokens)
  const exported = playhouse.cli('task', 'raw-input-export', taskID, '--request', '1', '--format', 'json')
  expect(exported.text).toBe('{\n  "messages" : [\n    "[[token-map]] Map the tokens."\n  ]\n}')
  const history = playhouse.cli('conversation', 'history', taskID)
  const turnID = (history.messages ?? []).find((message: any) => message.role === 'user' && message.text === '[[token-map]] Map the tokens.')?.turnID
  expect(turnID, "The turn's question has its turn.").toBeTruthy()
  const scoped = playhouse.cli('task', 'token-waste', taskID, '--turn', turnID)
  expect((scoped.agents ?? []).map((agent: any) => agent.requests), "The turn's three main requests and its subagent's one.").toEqual([3, 1])
  const turnUsage = playhouse.cli('task', 'token-usage', taskID, '--turn', turnID)
  expect(turnUsage.callUsage?.totalCalls).toBe(4)

  // The written messages outlive the daemon and OpenCode's server: the native case quits the app
  // and kills the daemon, then reads the map with OpenCode gone.
  await app.close()
  await killDaemon(playhouse)
  const gone = playhouse.cliWith({ PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: 'none' }, 'task', 'token-waste', taskID)
  expect((gone.agents ?? []).length, 'The map still reads with OpenCode gone.').toBe(2)
  playhouse.cli('task', 'delete', taskID)
  const saved = [join(logs, `${sessionID}.jsonl`), join(logs, `${sessionID}.subagent.${child}.jsonl`)]
  expect(saved.some(path => existsSync(path)), 'Deleting the task removes the messages it saved.').toBe(false)
})
