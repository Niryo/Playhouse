import { existsSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { transcriptMessage } from './support/transcript-live'
import {
  createOpenCodeTask, killDaemon, makeSkillRepository, openTaskFromAnywhere, rawCLIWith, skillManifest, skillsCodexHome, skillsHome,
  useOpenCodeFixture, waitForOpenCodeTurn, writeSkill, writeText
} from './support/transcript-opencode'

/**
 * What OpenCode reads itself, as the Skills, Rules and MCP catalogs mark it, and the token map
 * read from an OpenCode session's messages (PlayhouseUITests+Cases36).
 *
 * The Skills and MCP pages are Electron 13's, the plugin editor (and so its composer's provider
 * menu) Electron 13's too, and the Token Stats modal is not ported yet, so the catalogs and the token
 * map those surfaces show are asserted through the same CLI reads the paired CLI case makes, and
 * each window step is listed as outstanding. The token map's turn is sent from the composer, as
 * natively.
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

// case-contract: test_opencode_catalog_marks_what_opencode_cannot_use | The Skills, Rules and MCP pages mark OpenCode only on what it finds itself, since Playhouse passes its one shared server nothing. For a task on two repositories: the working repository's committed skill is every agent's; a skill committed in the second repository is Claude's and Codex's only, noting that OpenCode reads skills only from the task's working folder; a private skill is Claude's and Codex's only, noting that OpenCode reads only the repository's and the home folder's skills; a Codex-only global skill is Claude's and Codex's only, while global .agents and .claude skills are every agent's; and a working-folder skill turned off in Playhouse still lists OpenCode, noting that OpenCode still uses it. The repositories' .mcp.json servers are Claude's and Codex's only. The working repository's AGENTS.md reaches OpenCode, which still reads it when it is turned off, while ~/.agents/AGENTS.md, which Playhouse shares with Claude and Codex, doesn't; a CLAUDE.md reaches OpenCode only in the working folder with no AGENTS.md beside it, and the global CLAUDE.md only until OpenCode's own global AGENTS.md exists. A plugin editor can't run on OpenCode: one authored with OpenCode as its provider starts on Codex, and switching it to OpenCode is refused, saying plugin editors need Claude or Codex. In the window, the Skills page shows the two-agent mark and the note in each skill's hint and every agent's mark on the global .agents and .claude skills, the MCP page shows the two-agent mark, and a plugin editor's provider menu, once it lists the installed providers, doesn't offer OpenCode or its install.
test('test_opencode_catalog_marks_what_opencode_cannot_use', async ({ playhouse }) => {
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
  // OpenCode and Codex are installed and Claude isn't, as natively, so the plugin editor's menu
  // (outstanding below) would offer to add Claude.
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
  // OUTSTANDING (the Skills page is Electron 13's): the native case opens it and reads each row's
  // skill-provider-<name> mark and skill-location-<name> hint, capturing
  // opencode-16-second-repository-skill-hint, -private-skill-hint, -codex-only-skill-hint,
  // -turned-off-skill-hint and opencode-16-skills-page. The providers and notes those marks and
  // hints show are the catalog's, read here as the paired CLI case reads them.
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

  // OUTSTANDING (the MCP page is Electron 13's): the native case reads mcp-provider-oc-catalog-first:oc-first-server
  // and mcp-provider-oc-catalog-second:oc-second-server and captures opencode-17-mcp-row-claude-and-codex
  // and opencode-17-mcp-page. The providers those marks show are the catalog's, read here.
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
  // OUTSTANDING (the Plugins menu's Edit… and the plugin editor are Electron 13's: the Electron
  // window cannot open a plugin editor's conversation, so its composer's provider menu, including
  // the conversation-provider-install-* rows the native menu offers, lands with that port). The
  // native case turns plugin mode on (`plugin mode --on`), opens
  // "OC Plugin — Main sidebar (Unsaved)" ▸ Edit…, waits until conversation-provider-menu offers
  // conversation-provider-install-claude, checks conversation-provider-codex is offered and neither
  // conversation-provider-opencode nor conversation-provider-install-opencode is, and captures
  // opencode-18-plugin-editor-provider-menu.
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

  // OUTSTANDING (the Token Stats modal is not ported to Electron yet): the native case goes back to
  // the board, opens the task's Token Stats, checks the wasters section's
  // token-stats-waster-0-label reads "read" and its Show opens raw-input-text-label "read" whose
  // raw-input-text-line-1 holds "fixture build log line 0000: compiled module 0", checks the
  // overhead section lists "System prompt, tool definitions and other context OpenCode does not
  // return" and token-stats-agent-opencode/<child>, opens token-stats-raw-input-button, picks
  // raw-input-scope-request and reads raw-input-request-number "Request 3 of 3",
  // raw-input-request-exactness "Reconstructed" and a raw-input-request-note starting
  // "Reconstructed: OpenCode resends the session's messages", with its four screenshots. What the
  // modal shows is the token map the CLI reads below.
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
