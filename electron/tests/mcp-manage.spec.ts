import { existsSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import {
  closeEditor, clickMcpMenuItem, expectToggle, hintDetail, mcpCatalog, mcpClaudeState, mcpCodexConfig, mcpManaged, mcpServersByID, mcpToggle, openMcpPage,
  openServer, readMcpJSON, readText, repoServerID, rowProviders, writeMcpJSON
} from './support/mcp'
import { expect, test } from './support/playhouse'
import { choosePopUp, isListed, openPanel } from './support/rules'
import { clickDialogButton, createSkillsTask, jumpToSection, makeSkillRepository, replaceText, restPointerOffList, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * Managing MCP servers from the page (PlayhouseUITests+Cases29): New Server, editing, deleting,
 * turning servers off and linking them into the other CLI's file. Every write goes through the
 * daemon's MCP manager, which writes both providers' files the same way whichever provider the
 * task uses, so one Claude task stands for both.
 */

// case-contract: test_mcp_create_update_and_delete_in_both_configs | New Server writes a global server straight into both Claude Code's ~/.claude.json mcpServers and Codex's config.toml [mcp_servers] table, with ${NAME} environment references written as Codex env_vars and every other setting, comment and server in both files kept; a repository server goes into the chosen task worktree's .mcp.json and the source checkout is left alone. An invalid name, a missing command, an SSE server, a URL that is not http, an environment reference Codex can't pass through, the managed scope, and an existing name are rejected with nothing written. Clicking a server opens its editor, and saving rewrites it in every file that defines it while keeping each provider's own keys, such as Codex's startup_timeout_sec and Claude's oauth; an invalid edit and an edit to a server written inline in config.toml are rejected while keeping the files. Deleting a server removes it from every file that defines it, and every change is visible to a fresh CLI process and on the page. Right after a create closes its panel, one click on New Server opens it again.
test('test_mcp_create_update_and_delete_in_both_configs', async ({ playhouse }) => {
  const CASE = 'test_mcp_create_update_and_delete_in_both_configs'
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'mcp-manage-repo', {})
  const claudeState = mcpClaudeState(playhouse), codexConfig = mcpCodexConfig(playhouse)
  writeMcpJSON(claudeState, { numStartups: 7, mcpServers: { legacy: { type: 'http', url: 'https://legacy.example.com/mcp', oauth: { clientId: 'abc' } } } })
  writeFile(codexConfig, [
    '# my settings', 'model = "gpt-6-luna"', '',
    '[mcp_servers]', 'inline-tool = { command = "inline-tool" }', '',
    '[mcp_servers.legacy]', 'url = "https://legacy.example.com/mcp"', 'startup_timeout_sec = 45', '',
    '[profiles.fast]', 'model = "gpt-6-mini"', ''
  ].join('\n'))
  writeMcpJSON(mcpManaged(playhouse), { mcpServers: { company: { type: 'http', url: 'https://mcp.company.example/mcp' } } })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-mcp-manage')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'MCP manage', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  await openTask(page, 'MCP manage')
  await openMcpPage(page)

  await openPanel(page, 'mcp-editor-panel', page.getByTestId('new-mcp-server-button'))
  const [panelBox, cardBox] = [await page.getByTestId('mcp-editor-panel').boundingBox(), await page.getByTestId('skills-page').boundingBox()]
  expect(panelBox!.width, 'The New Server panel fits the narrow modal.').toBeLessThanOrEqual(cardBox!.width + 1)
  await expect(page.getByTestId('mcp-editor-args')).toHaveCSS('resize', 'none')
  expect((await page.getByTestId('mcp-editor-args').boundingBox())!.width).toBeGreaterThan((await page.getByTestId('mcp-editor-panel').boundingBox())!.width * 0.75)
  const commandRect = (await page.getByTestId('mcp-editor-command').boundingBox())!
  expect(commandRect.width).toBeGreaterThan(panelBox!.width * 0.75)
  expect(commandRect.y - panelBox!.y).toBeLessThan(panelBox!.height / 2)
  expect((await page.getByTestId('mcp-editor-args').boundingBox())!.height).toBeGreaterThanOrEqual(80)
  await page.getByTestId('mcp-editor-name').fill('bad name')
  await page.getByTestId('mcp-editor-command').fill('npx')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-error'), 'An invalid name is rejected in the panel.').toBeVisible({ timeout: 5_000 })
  expect(readMcpJSON(claudeState).mcpServers?.['bad name'], 'A rejected server writes nothing.').toBeUndefined()
  await attachScreenshot(page, CASE, 'New Server rejects an invalid name')
  await replaceText(page, page.getByTestId('mcp-editor-name'), 'notes')
  await replaceText(page, page.getByTestId('mcp-editor-command'), '')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-error'), 'A missing command is rejected in the panel.').toContainText('command', { timeout: 5_000 })
  expect(readMcpJSON(claudeState).mcpServers?.notes, 'A rejected server writes nothing.').toBeUndefined()
  await replaceText(page, page.getByTestId('mcp-editor-command'), 'npx')
  await page.getByTestId('mcp-editor-args').fill('-y\nnotes-server')
  await page.getByTestId('mcp-editor-env').fill('NOTES_TOKEN=${NOTES_TOKEN}\nMODE=fast')
  await expect(page.getByTestId('mcp-editor-target'), 'A global server is saved for both CLIs.').toContainText('config.toml')
  await attachScreenshot(page, CASE, 'New Server panel for a global local command')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-panel'), 'Creating closes the panel.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('mcp-row-notes'), 'The new global server shows in the Global section.').toBeVisible({ timeout: 10_000 })
  expect(await isListed(page, 'mcp-row-notes', 'mcp-group-global')).toBe(true)
  await expect(await hintDetail(page, 'mcp-native-notes'), "A new global server is in both CLIs' configuration.").toBeVisible()
  const state = readMcpJSON(claudeState)
  const notes = state.mcpServers?.notes
  expect(notes?.command).toBe('npx')
  expect(notes?.args).toEqual(['-y', 'notes-server'])
  expect(notes?.env).toEqual({ NOTES_TOKEN: '${NOTES_TOKEN}', MODE: 'fast' })
  expect(state.numStartups, "Claude Code's other state is kept.").toBe(7)
  const codexText = readText(codexConfig)
  for (const line of ['# my settings', '[mcp_servers.notes]', 'command = "npx"', 'args = ["-y", "notes-server"]', 'env_vars = ["NOTES_TOKEN"]',
    '[mcp_servers.notes.env]', 'MODE = "fast"', '[profiles.fast]']) {
    expect(codexText.includes(line), `Codex's config.toml has ${line}.`).toBe(true)
  }
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, 'A new global server both CLIs start')

  await page.getByTestId('mcp-search').fill('no-server-matches-this')
  await expect(page.getByTestId('mcp-empty-global')).toHaveText('No matching servers.', { timeout: 5_000 })
  await openPanel(page, 'mcp-editor-panel', page.getByTestId('new-mcp-server-button'))
  await choosePopUp(page, 'mcp-editor-scope', 'mcp-manage-repo')
  await page.getByTestId('mcp-editor-kind-Remote HTTP').click()
  await page.getByTestId('mcp-editor-name').fill('repo-search')
  await page.getByTestId('mcp-editor-url').fill('https://search.example.com/mcp')
  await expect(page.getByTestId('mcp-editor-target')).toContainText('.mcp.json')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-panel')).toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('mcp-row-mcp-manage-repo:repo-search'),
    'The repository server shows in the Repo section: creating a server clears a search that would hide it.').toBeVisible({ timeout: 10_000 })
  expect(await isListed(page, 'mcp-row-mcp-manage-repo:repo-search', 'mcp-group-repo')).toBe(true)
  await expect(await hintDetail(page, 'mcp-shared-mcp-manage-repo:repo-search')).toHaveText('Playhouse passes it to Codex.')
  expect(readMcpJSON(join(worktree, '.mcp.json')).mcpServers?.['repo-search']?.url).toBe('https://search.example.com/mcp')
  expect(existsSync(join(repository, '.mcp.json')), 'The source checkout is left alone.').toBe(false)

  const beforeRejected = [readText(claudeState), readText(codexConfig)]
  for (const args of [
    ['--scope', 'global', '--name', 'no-command', '--command', ''],
    ['--scope', 'global', '--name', 'events', '--config-json', '{"transport": "sse", "url": "https://sse.example.com"}'],
    ['--scope', 'global', '--name', 'ftp-server', '--url', 'ftp://files.example.com'],
    ['--scope', 'global', '--name', 'renamed-env', '--command', 'npx', '--env', 'TOKEN=${OTHER_TOKEN}'],
    ['--scope', 'managed', '--name', 'company-two', '--command', 'npx']
  ]) {
    const failure = playhouse.cliFailure('mcp', 'create', '--task', task.id, ...args)
    expect([failure.status, failure.code], `mcp create ${args.join(' ')} is rejected.`).toEqual([2, 'invalid_argument'])
  }
  const existing = playhouse.cliFailure('mcp', 'create', '--task', task.id, '--scope', 'global', '--name', 'notes', '--command', 'npx')
  expect([existing.status, existing.code], 'An existing name is rejected.').toEqual([1, 'already_exists'])
  expect(readText(claudeState), "A rejected server writes nothing to Claude Code's file.").toBe(beforeRejected[0])
  expect(readText(codexConfig), "A rejected server writes nothing to Codex's file.").toBe(beforeRejected[1])

  await restPointerOffList(page)
  await jumpToSection(page, 'mcp', 'global')
  await openServer(page, 'legacy')
  const url = page.getByTestId('mcp-editor-url')
  await expect(url, "The editor opens the server's definition.").toHaveValue('https://legacy.example.com/mcp')
  await replaceText(page, url, 'ftp://legacy.example.com')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-error'), 'An invalid edit is rejected in the editor.').toBeVisible({ timeout: 5_000 })
  expect(readText(codexConfig).includes('url = "https://legacy.example.com/mcp"'), 'A rejected edit keeps the files.').toBe(true)
  await replaceText(page, url, 'https://legacy.example.com/v2')
  await attachScreenshot(page, CASE, 'Editing a global server')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-panel'), 'Saving closes the editor.').toHaveCount(0, { timeout: 10_000 })
  await expect(await hintDetail(page, 'mcp-summary-legacy')).toHaveText('https://legacy.example.com/v2', { timeout: 10_000 })
  const legacy = readMcpJSON(claudeState).mcpServers?.legacy
  expect(legacy?.url).toBe('https://legacy.example.com/v2')
  expect(legacy?.oauth, "Claude's own keys are kept.").toEqual({ clientId: 'abc' })
  const editedCodex = readText(codexConfig)
  expect(editedCodex.includes('url = "https://legacy.example.com/v2"'), "An edit reaches Codex's config.toml.").toBe(true)
  expect(editedCodex.includes('startup_timeout_sec = 45'), "Codex's own keys are kept.").toBe(true)
  const beforeInline = readText(codexConfig)
  const inline = playhouse.cliFailure('mcp', 'update', '--task', task.id, '--server', 'global:inline-tool', '--command', 'inline-tool-2')
  expect([inline.status, inline.code]).toEqual([2, 'invalid_argument'])
  expect(inline.message ?? '').toContain('inline')
  expect(readText(codexConfig), 'An edit to an inline server keeps the file.').toBe(beforeInline)

  await restPointerOffList(page)
  await jumpToSection(page, 'mcp', 'managed')
  await openServer(page, 'managed:company')
  await expect(page.getByTestId('mcp-editor-save'), 'The managed server opens read-only, without Save.').toHaveCount(0)
  await closeEditor(page)

  await jumpToSection(page, 'mcp', 'global')
  await clickMcpMenuItem(page, 'notes', 'mcp-delete-notes')
  await clickDialogButton(page, 'confirm-delete-mcp')
  await expect(page.getByTestId('mcp-row-notes'), 'Deleting removes the server from the page.').toHaveCount(0, { timeout: 10_000 })
  expect(readMcpJSON(claudeState).mcpServers?.notes, "Deleting removes the server from Claude Code's file.").toBeUndefined()
  const afterDelete = readText(codexConfig)
  expect(afterDelete.includes('[mcp_servers.notes'), "Deleting removes the server from Codex's file.").toBe(false)
  expect(afterDelete.includes('# my settings')).toBe(true)
  await attachScreenshot(page, CASE, 'A deleted server is gone from both files')
  const fresh = mcpServersByID(mcpCatalog(playhouse, task.id))
  expect(fresh['global:notes']).toBeUndefined()
  expect(fresh[repoServerID(playhouse, repository, 'repo-search')]).toBeDefined()

  // Right after a create closes its panel, one click on New Server opens it again.
  await openPanel(page, 'mcp-editor-panel', page.getByTestId('new-mcp-server-button'))
  await page.getByTestId('mcp-editor-name').fill('again')
  await page.getByTestId('mcp-editor-command').fill('again-tool')
  await page.getByTestId('mcp-editor-save').click()
  await expect(page.getByTestId('mcp-editor-panel')).toHaveCount(0, { timeout: 10_000 })
  await page.getByTestId('new-mcp-server-button').click()
  await expect(page.getByTestId('mcp-editor-panel'), 'One click on New Server right after a create opens it again.').toBeVisible({ timeout: 5_000 })
  await closeEditor(page)
})

// case-contract: test_mcp_enable_state_and_link_persist | Turning a server off is stored by Playhouse rather than in either provider's configuration, survives fresh CLI processes and reopening the page, and can be turned back on; the managed server can't be turned off. A turned-off server in Claude Code's own configuration still lists Claude and the page says Claude still starts it, so turning it off applies to Codex only, while a turned-off server only Codex defines reaches neither agent. Make Available Outside Playhouse writes a Claude-only global server into Codex's config.toml, a Codex-only one into Claude Code's ~/.claude.json, and a repository .mcp.json server into the worktree's .codex/config.toml, after which each is one entry both CLIs start; a conflicting server can't be linked and nothing is written.
test('test_mcp_enable_state_and_link_persist', async ({ playhouse }) => {
  const CASE = 'test_mcp_enable_state_and_link_persist'
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'mcp-link-repo', {
    '.mcp.json': '{"mcpServers": {"repo-tool": {"type": "stdio", "command": "repo-tool", "args": [], "env": {}}}}'
  })
  const claudeState = mcpClaudeState(playhouse), codexConfig = mcpCodexConfig(playhouse)
  writeMcpJSON(claudeState, { mcpServers: {
    'claude-tool': { type: 'stdio', command: 'claude-tool', args: ['--serve'], env: {} },
    clash: { type: 'stdio', command: 'clash-a', args: [], env: {} }
  } })
  writeFile(codexConfig, '[mcp_servers.codex-tool]\ncommand = "codex-tool"\nenv_vars = ["CODEX_KEY"]\n\n[mcp_servers.clash]\ncommand = "clash-b"\n')
  writeMcpJSON(mcpManaged(playhouse), { mcpServers: { company: { type: 'http', url: 'https://mcp.company.example/mcp' } } })
  const beforeClaude = readText(claudeState), beforeCodex = readText(codexConfig)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-mcp-link')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'MCP links', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  const server = (id: string) => mcpServersByID(mcpCatalog(playhouse, task.id))[id]
  await openTask(page, 'MCP links')
  await openMcpPage(page)
  await jumpToSection(page, 'mcp', 'global')

  await expect(mcpToggle(page, 'claude-tool')).toBeVisible({ timeout: 10_000 })
  await expectToggle(page, 'claude-tool', true, 'The server starts on.')
  await mcpToggle(page, 'claude-tool').click()
  await expectToggle(page, 'claude-tool', false, 'The switch flips as soon as it is clicked.', 750)
  await expect.poll(() => server('global:claude-tool')?.enabled, { timeout: 10_000, message: 'Turning a server off is saved where a fresh CLI process reads it.' }).toBe(false)
  await expect(await hintDetail(page, 'mcp-always-on-claude-tool'), 'The page says Claude still starts it itself.').toBeVisible({ timeout: 5_000 })
  expect(await rowProviders(page, 'claude-tool'), 'Turning it off stops Codex getting it.').toEqual(['claude'])
  expect(readText(claudeState), "Claude Code's configuration is not written.").toBe(beforeClaude)
  expect(readText(codexConfig), "Codex's configuration is not written.").toBe(beforeCodex)
  await attachScreenshot(page, CASE, 'A server Claude starts itself, turned off')
  await restPointerOffList(page)
  await page.getByTestId('skills-back-button').click()
  await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
  await openMcpPage(page)
  await jumpToSection(page, 'mcp', 'global')
  await expectToggle(page, 'claude-tool', false, 'The off state survives reopening the page.')
  await mcpToggle(page, 'claude-tool').click()
  await expect.poll(() => server('global:claude-tool')?.enabled, { timeout: 10_000 }).toBe(true)

  await mcpToggle(page, 'codex-tool').click()
  await expect.poll(() => rowProviders(page, 'codex-tool'), { timeout: 10_000, message: 'A server only Codex defines reaches neither agent once off.' }).toEqual([])
  await revealHintOf(page, 'codex-tool')
  await expect(page.getByTestId('mcp-always-on-codex-tool')).toHaveCount(0)
  await restPointerOffList(page)
  await mcpToggle(page, 'codex-tool').click()
  await expect.poll(() => rowProviders(page, 'codex-tool'), { timeout: 10_000 }).toContain('claude')
  const managed = playhouse.cliFailure('mcp', 'disable', '--task', task.id, '--server', 'managed:company')
  expect([managed.status, managed.code], "The managed server can't be turned off.").toEqual([2, 'invalid_argument'])

  await restPointerOffList(page)
  await page.getByTestId('mcp-actions-clash').click()
  const menu = page.locator('.ph-ctl-menu')
  await expect(menu.getByText('Reveal in Finder', { exact: true })).toBeVisible({ timeout: 5_000 })
  await expect(menu.getByText('Make Available Outside Playhouse…', { exact: true }), "A conflicting server can't be linked.").toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0, { timeout: 5_000 })
  const clash = playhouse.cliFailure('mcp', 'link', '--task', task.id, '--server', 'global:clash')
  expect([clash.status, clash.code]).toEqual([2, 'invalid_argument'])
  expect(readText(codexConfig), 'Nothing is written for it.').toBe(beforeCodex)

  await clickMcpMenuItem(page, 'claude-tool', 'mcp-link-claude-tool')
  await clickDialogButton(page, 'confirm-link-mcp')
  await expect.poll(async () => (await hintDetail(page, 'mcp-native-claude-tool')).count(), { timeout: 10_000, message: 'A linked server is one entry both CLIs start.' }).toBe(1)
  const linkedCodex = readText(codexConfig)
  expect(linkedCodex.includes('[mcp_servers.claude-tool]') && linkedCodex.includes('args = ["--serve"]'), "A Claude-only server is written into Codex's config.toml.").toBe(true)
  await attachScreenshot(page, CASE, "A Claude server linked into Codex's config")
  await clickMcpMenuItem(page, 'codex-tool', 'mcp-link-codex-tool')
  await clickDialogButton(page, 'confirm-link-mcp')
  await expect.poll(async () => (await hintDetail(page, 'mcp-native-codex-tool')).count(), { timeout: 10_000 }).toBe(1)
  expect(readMcpJSON(claudeState).mcpServers?.['codex-tool']?.env, "A Codex-only server is written into Claude Code's file.").toEqual({ CODEX_KEY: '${CODEX_KEY}' })

  await restPointerOffList(page)
  await jumpToSection(page, 'mcp', 'repo')
  const repoTool = 'mcp-link-repo:repo-tool'
  await clickMcpMenuItem(page, repoTool, `mcp-link-${repoTool}`)
  await clickDialogButton(page, 'confirm-link-mcp')
  await expect.poll(async () => (await hintDetail(page, `mcp-native-${repoTool}`)).count(), { timeout: 10_000 }).toBe(1)
  expect(readText(join(worktree, '.codex/config.toml')).includes('[mcp_servers.repo-tool]'), "A repository server is written into the worktree's .codex/config.toml.").toBe(true)
  expect(existsSync(join(repository, '.codex')), 'The source checkout is left alone.').toBe(false)
  await attachScreenshot(page, CASE, 'A repository server linked for both CLIs')
})

async function revealHintOf(page: import('@playwright/test').Page, key: string) {
  await hintDetail(page, `mcp-summary-${key}`)
}
