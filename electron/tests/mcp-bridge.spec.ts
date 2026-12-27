import type { Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { git } from './support/git'
import { expectToggle, hintDetail, mcpClaudeState, mcpCodexConfig, mcpToggle, openMcpPage, readText, rowProviders, writeMcpJSON } from './support/mcp'
import { expect, test } from './support/playhouse'
import {
  answerFixtureQuestionsIfAsked, claudeTurns, createSkillsTask, jumpToSection, makeSkillRepository, readJSON, restPointerOffList, send, settle, writeFile
} from './support/skills'
import { openTask } from './support/transcript'

/**
 * The MCP bridge (PlayhouseUITests+Cases29): a Claude launch gets the servers Claude Code does not
 * read itself through --mcp-config and --settings, and a Codex thread gets the ones Codex does not
 * read through its thread config, with servers turned off on the page left out or turned off.
 * The bridge is provider specific (Claude Code's launch flags, Codex's thread config and resume),
 * so each provider has its own case.
 */

/** Leaves the page and sends a message from the composer. */
async function sendMessage(page: Page, text: string) {
  await restPointerOffList(page)
  await page.getByTestId('skills-back-button').click()
  await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 20_000 })
  await composer.click()
  await page.keyboard.type(text)
  await send(page)
}

const flagJSON = (args: string[], flag: string): Record<string, any> => {
  const index = args.indexOf(flag)
  expect(index, `The launch passes ${flag}.`).toBeGreaterThanOrEqual(0)
  return JSON.parse(args[index + 1])
}

// case-contract: test_mcp_bridge_claude_launch_passes_shared_servers | A Claude turn starts the servers Claude Code does not read itself: its --mcp-config carries Codex's own global servers (with env_vars passed as ${NAME}), the working repository's .codex/config.toml servers, and the other task repository's .mcp.json servers, but not the servers Claude Code already reads or ones turned off on the page. Its --settings starts the working repository's .mcp.json servers that are on with enabledMcpjsonServers and skips turned-off ones with disabledMcpjsonServers, without writing to the repository or either provider's configuration. The resumed second turn carries the same servers, and turning a server back on adds it.
test('test_mcp_bridge_claude_launch_passes_shared_servers', async ({ playhouse }) => {
  const CASE = 'test_mcp_bridge_claude_launch_passes_shared_servers'
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'mcp-claude-repo', {
    '.mcp.json': '{"mcpServers": {"repo-tool": {"type": "stdio", "command": "repo-tool", "args": [], "env": {}}, "repo-off": {"type": "stdio", "command": "repo-off", "args": [], "env": {}}}}',
    '.codex/config.toml': '[mcp_servers.repo-codex]\ncommand = "repo-codex"\nargs = ["--serve"]\n'
  })
  const extra = makeSkillRepository(playhouse, 'mcp-claude-extra', {
    '.mcp.json': '{"mcpServers": {"extra-api": {"type": "http", "url": "https://extra.example.com/mcp"}}}'
  })
  const claudeState = mcpClaudeState(playhouse), codexConfig = mcpCodexConfig(playhouse)
  writeMcpJSON(claudeState, { mcpServers: { 'claude-tool': { type: 'stdio', command: 'claude-tool', args: [], env: {} } } })
  writeFile(codexConfig, '[mcp_servers.codex-tool]\ncommand = "codex-tool"\nenv_vars = ["CODEX_KEY"]\n\n[mcp_servers.codex-off]\ncommand = "codex-off"\n')
  const beforeClaude = readText(claudeState), beforeCodex = readText(codexConfig)
  const executable = playhouse.claudeFixture('claude-fixture-mcp-bridge')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Claude MCP', [repository, extra], 'claude')
  const worktree = task.repositoryWorktrees.find(each => each.repositoryPath === playhouse.stored(repository))?.worktreePath as string
  expect(worktree, 'The working repository has a worktree.').toBeTruthy()
  await openTask(page, 'Claude MCP')
  await openMcpPage(page)
  const repoOff = 'mcp-claude-repo:repo-off'
  await expect(mcpToggle(page, repoOff)).toBeVisible({ timeout: 10_000 })
  await mcpToggle(page, repoOff).click()
  await expectToggle(page, repoOff, false, 'The repository server turns off.')
  await expect(await hintDetail(page, 'mcp-shared-mcp-claude-extra:extra-api')).toHaveText('Playhouse passes it to Claude and Codex.')
  await expect(await hintDetail(page, 'mcp-shared-mcp-claude-repo:repo-codex')).toHaveText('Playhouse passes it to Claude and Codex.')
  await restPointerOffList(page)
  await jumpToSection(page, 'mcp', 'global')
  await expect(mcpToggle(page, 'codex-off')).toBeVisible({ timeout: 5_000 })
  await mcpToggle(page, 'codex-off').click()
  await expectToggle(page, 'codex-off', false, 'The Codex server turns off.')
  await expect(await hintDetail(page, 'mcp-shared-codex-tool')).toHaveText('Playhouse passes it to Claude.')
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, 'Servers a Claude turn will start, with one turned off')
  await sendMessage(page, 'Use the tools.')
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === 'Use the tools.'), { timeout: 20_000 }).toBe(true)
  const first = claudeTurns(executable).find(turn => turn.userText === 'Use the tools.')!
  const servers = flagJSON(first.arguments ?? [], '--mcp-config').mcpServers ?? {}
  expect(Object.keys(servers).sort(), "Claude gets the servers it does not read itself, without the ones it reads or ones turned off.")
    .toEqual(['codex-tool', 'extra-api', 'repo-codex'])
  expect(servers['codex-tool']?.env).toEqual({ CODEX_KEY: '${CODEX_KEY}' })
  expect(servers['extra-api']?.url).toBe('https://extra.example.com/mcp')
  const settings = flagJSON(first.arguments ?? [], '--settings')
  expect(settings.enabledMcpjsonServers, "The working repository's .mcp.json server that is on starts.").toEqual(['repo-tool'])
  expect(settings.disabledMcpjsonServers, 'A turned-off .mcp.json server is skipped for this run.').toEqual(['repo-off'])
  expect(readText(claudeState), "Claude Code's configuration is not written.").toBe(beforeClaude)
  expect(readText(codexConfig), "Codex's configuration is not written.").toBe(beforeCodex)
  expect(git(worktree, 'status', '--porcelain'), 'The worktree is not written to.').toBe('')
  await settle(playhouse, task.id)

  await openMcpPage(page)
  await jumpToSection(page, 'mcp', 'global')
  await expect(mcpToggle(page, 'codex-off')).toBeVisible({ timeout: 5_000 })
  await mcpToggle(page, 'codex-off').click()
  await expectToggle(page, 'codex-off', true, 'The Codex server turns back on.')
  await sendMessage(page, 'Use them again.')
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === 'Use them again.'), { timeout: 20_000 }).toBe(true)
  const second = claudeTurns(executable).filter(turn => turn.userText === 'Use them again.').pop()!
  expect(second.resumed, 'The second turn resumes the Claude session.').toBe(true)
  expect(Object.keys(flagJSON(second.arguments ?? [], '--mcp-config').mcpServers ?? {}).sort(), 'Turning a server back on adds it.')
    .toEqual(['codex-off', 'codex-tool', 'extra-api', 'repo-codex'])
})

// case-contract: test_mcp_bridge_codex_thread_gets_shared_servers | A Codex turn starts the servers Codex does not read itself: the thread's mcp_servers config carries the working repository's .mcp.json servers and Claude Code's own global servers, translated so ${NAME} environment references become env_vars and an Authorization bearer token becomes bearer_token_env_var, leaves out an SSE server Codex can't run and the servers Codex already reads, and turns off a server Codex may read itself (from its config.toml or the working repository's .codex/config.toml) that is turned off on the page with enabled = false, without writing Codex's config.toml. Turning servers on or off on the page resumes the thread on its next turn with the new mcp_servers config.
test('test_mcp_bridge_codex_thread_gets_shared_servers', async ({ playhouse }) => {
  const CASE = 'test_mcp_bridge_codex_thread_gets_shared_servers'
  test.setTimeout(300_000)
  const codex = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  const history = (): Record<string, any> => readJSON(codex + '.history') ?? {}
  const repository = makeSkillRepository(playhouse, 'mcp-codex-repo', {
    '.mcp.json': '{"mcpServers": {"repo-tool": {"type": "stdio", "command": "repo-tool", "args": ["--serve"], "env": {"REPO_TOKEN": "${REPO_TOKEN}", "MODE": "fast"}}, "repo-sse": {"type": "sse", "url": "https://sse.example.com/mcp"}}}',
    '.codex/config.toml': '[mcp_servers.repo-codex-off]\ncommand = "repo-codex-off"\n'
  })
  const codexConfig = mcpCodexConfig(playhouse)
  writeMcpJSON(mcpClaudeState(playhouse), { mcpServers: {
    'claude-remote': { type: 'http', url: 'https://remote.example.com/mcp', headers: { Authorization: 'Bearer ${REMOTE_TOKEN}', 'X-Team': 'core' } }
  } })
  writeFile(codexConfig, '[mcp_servers.codex-tool]\ncommand = "codex-tool"\n\n[mcp_servers.codex-off]\ncommand = "codex-off"\n')
  const beforeCodex = readText(codexConfig)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-mcp-codex')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Codex MCP', [repository])

  await openTask(page, 'Codex MCP')
  await openMcpPage(page)
  const sse = 'mcp-codex-repo:repo-sse'
  await expect(page.getByTestId(`mcp-row-${sse}`)).toBeVisible({ timeout: 10_000 })
  expect(await rowProviders(page, sse), "Codex can't run an SSE server.").not.toContain('codex')
  const repoCodexOff = 'mcp-codex-repo:repo-codex-off'
  await expect(mcpToggle(page, repoCodexOff)).toHaveCount(1)
  await mcpToggle(page, repoCodexOff).click()
  await expectToggle(page, repoCodexOff, false, "The repository's Codex server turns off.")
  await jumpToSection(page, 'mcp', 'global')
  await expect(mcpToggle(page, 'codex-off')).toBeVisible({ timeout: 5_000 })
  await mcpToggle(page, 'codex-off').click()
  await expectToggle(page, 'codex-off', false, 'The Codex server turns off.')
  await expect(await hintDetail(page, 'mcp-shared-claude-remote')).toHaveText('Playhouse passes it to Codex.')
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, 'Servers a Codex turn will start, with one turned off')
  await sendMessage(page, 'Use the tools.')
  await expect.poll(() => history().userMessage, { timeout: 20_000 }).toBe('Use the tools.')
  const servers = history().threadStartConfig?.mcp_servers ?? {}
  expect(Object.keys(servers).sort(), 'Codex gets the servers it does not read itself, without an SSE server or the ones it reads.')
    .toEqual(['claude-remote', 'codex-off', 'repo-codex-off', 'repo-tool'])
  expect(servers['repo-tool']?.env_vars, '${NAME} references become env_vars.').toEqual(['REPO_TOKEN'])
  expect(servers['repo-tool']?.env).toEqual({ MODE: 'fast' })
  expect(servers['claude-remote']?.bearer_token_env_var, 'A bearer token becomes bearer_token_env_var.').toBe('REMOTE_TOKEN')
  expect(servers['claude-remote']?.http_headers).toEqual({ 'X-Team': 'core' })
  expect(servers['codex-off']?.enabled, 'A Codex server turned off on the page is turned off for the thread.').toBe(false)
  expect(servers['codex-off']?.command).toBe('codex-off')
  expect(servers['repo-codex-off']?.enabled, "A turned-off server in the working repository's .codex/config.toml is turned off for the thread.").toBe(false)
  expect(readText(codexConfig), "Codex's config.toml is not written.").toBe(beforeCodex)
  await answerFixtureQuestionsIfAsked(page)
  await settle(playhouse, task.id)

  const resumesBefore = Number(history().threadResumeCount ?? 0)
  await openMcpPage(page)
  await jumpToSection(page, 'mcp', 'global')
  await expect(mcpToggle(page, 'codex-off')).toBeVisible({ timeout: 5_000 })
  await mcpToggle(page, 'codex-off').click()
  await expectToggle(page, 'codex-off', true, 'The Codex server turns back on.')
  await jumpToSection(page, 'mcp', 'repo')
  const repoTool = 'mcp-codex-repo:repo-tool'
  await expect(mcpToggle(page, repoTool)).toBeVisible({ timeout: 5_000 })
  await mcpToggle(page, repoTool).click()
  await expectToggle(page, repoTool, false, 'The repository server turns off.')
  await sendMessage(page, 'Use them again.')
  await expect.poll(() => history().userMessage, { timeout: 20_000 }).toBe('Use them again.')
  expect(Number(history().threadResumeCount ?? 0), 'Changing the servers resumes the thread.').toBeGreaterThan(resumesBefore)
  expect(Object.keys(history().threadResumeConfig?.mcp_servers ?? {}).sort(), 'The resumed thread gets the new servers.').toEqual(['claude-remote', 'repo-codex-off'])
  await answerFixtureQuestionsIfAsked(page)
})
