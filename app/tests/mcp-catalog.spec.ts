import { attachElementScreenshot, attachScreenshot } from './support/board'
import {
  closeEditor, hintDetail, mcpCatalog, mcpClaudeState, mcpCodexConfig, mcpManaged, mcpServersByID, openMcpPage, openServer, repoServerID,
  revealMcpHint, rowBadge, rowProviders, writeMcpJSON
} from './support/mcp'
import { expect, test } from './support/playhouse'
import { assertModalLayout, assertRowFitsModal, isListed } from './support/rules'
import { createSkillsTask, jumpToSection, makeSkillRepository, restPointerOffList, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * The MCP tab's catalog (PlayhouseUITests+Cases29): each task repository's servers, the user's
 * global servers in both CLIs' files and the managed file, in one sectioned list whose rows show
 * only their name and agents, with the details in a hover hint. The catalog is Playhouse-owned:
 * the daemon's MCP catalog manager reads the files for every provider alike.
 */

const CASE = 'test_mcp_catalog_lists_repo_global_and_managed_servers'

// case-contract: test_mcp_catalog_lists_repo_global_and_managed_servers | The Skills page, titled Skills, Rules & MCP, switches to its MCP list with a Skills | Rules | MCP picker. MCP lists, in one sectioned list whose Repo, Global and Managed anchors scroll it to their sections, each task repository's servers from its worktree's .mcp.json and .codex/config.toml (keyed by the source repository and the server's name), the user's global servers from Claude Code's ~/.claude.json and Codex's config.toml, and the organization's managed-mcp.json. Each server row shows only its name led by one icon for the agents that start it in Playhouse sessions (the Claude logo for Claude only, the Codex logo for Codex only, a green check for every agent, and an outlined check naming the agents for some, such as Codex and OpenCode, which Playhouse passes nothing and which uses only the skills, rules and MCP servers it finds itself in the task's working folder and home folder), without hovering, and its other details show in a hint left of the row while the pointer rests on it, which carries no provider icon: each server shows its command or URL and only the names of its environment variables and headers, never their values, and names the agents that start it on their own and the ones Playhouse passes it to: a .mcp.json server is Claude's own and passed to Codex, a server defined the same way in both global files is one entry both CLIs start, a server only one CLI defines is passed to the other, an SSE server or one with a working folder reaches only the agent that can run it with the reason shown, a server Codex's config.toml turns off reaches neither, a server written inline in config.toml is listed but not editable, two global definitions that differ are flagged as a conflict, and the managed server is Claude's only and read-only. A repository without servers shows an empty state and an unreadable configuration file is reported. Reading a server returns its full definition, and an unknown server is not_found.
test('test_mcp_catalog_lists_repo_global_and_managed_servers', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const working = makeSkillRepository(playhouse, 'mcp-catalog-repo', {
    '.mcp.json': '{"mcpServers": {"repo-docs": {"type": "stdio", "command": "node", "args": ["docs.js"], "env": {"DOCS_TOKEN": "${DOCS_TOKEN}", "DOCS_MODE": "secret-mode-value"}}, "repo-sse": {"type": "sse", "url": "https://sse.example.com/mcp"}}}',
    '.codex/config.toml': '[mcp_servers.repo-codex]\ncommand = "python3"\nargs = ["serve.py"]\n'
  })
  const other = makeSkillRepository(playhouse, 'mcp-other-repo', {
    '.mcp.json': '{"mcpServers": {"other-api": {"type": "http", "url": "https://api.example.com/mcp", "headers": {"Authorization": "Bearer ${API_TOKEN}"}}}}',
    '.codex/config.toml': '[mcp_servers.broken\ncommand = \n'
  })
  const empty = makeSkillRepository(playhouse, 'mcp-empty-repo', {})
  writeMcpJSON(mcpClaudeState(playhouse), {
    numStartups: 5, mcpServers: {
      shared: { type: 'stdio', command: 'npx', args: ['-y', 'shared-server'], env: {} },
      'claude-only': { type: 'http', url: 'https://claude.example.com/mcp', headers: { 'X-Team': 'core-secret-team' } },
      clash: { type: 'stdio', command: 'clash-a', args: [], env: {} }
    }
  })
  writeFile(mcpCodexConfig(playhouse), [
    'model = "gpt-6-luna"', '',
    '[mcp_servers]', 'inline-tool = { command = "inline-tool" }', '',
    '[mcp_servers.shared]', 'command = "npx"', 'args = ["-y", "shared-server"]', '',
    '[mcp_servers.codex-only]', 'command = "uvx"', 'args = ["codex-tool"]', 'env_vars = ["CODEX_TOOL_KEY"]', '',
    '[mcp_servers.clash]', 'command = "clash-b"', '',
    '[mcp_servers.folder-tool]', 'command = "./tool"', 'cwd = "."', '',
    '[mcp_servers.off-tool]', 'command = "off-tool"', 'enabled = false', ''
  ].join('\n'))
  writeMcpJSON(mcpManaged(playhouse), { mcpServers: { company: { type: 'http', url: 'https://mcp.company.example/mcp' } } })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-mcp-catalog')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'MCP catalog', [working, other, empty])
  await openTask(page, 'MCP catalog')
  await openMcpPage(page)

  for (const name of ['mcp-catalog-repo', 'mcp-other-repo', 'mcp-empty-repo']) {
    await expect(page.getByTestId(`mcp-repo-section-${name}`), `${name} has a section.`).toBeVisible({ timeout: 10_000 })
  }
  await expect(page.getByTestId('mcp-empty-mcp-empty-repo'), 'A repository without servers shows an empty state.').toBeVisible()
  await expect(page.getByTestId('mcp-file-problem'), 'An unreadable config file is reported.').toBeVisible()
  expect(await page.getByTestId('mcp-file-problem').evaluate(node => node.scrollWidth <= node.clientWidth)).toBe(true)
  await expect(page.getByTestId('mcp-file-problem')).toContainText('.codex/config.toml')
  const docs = 'mcp-catalog-repo:repo-docs'
  await expect(page.getByTestId(`mcp-row-${docs}`)).toBeVisible()
  for (const detail of [`mcp-summary-${docs}`, `mcp-env-${docs}`, `mcp-shared-${docs}`]) {
    await expect(page.getByTestId(detail), `A server row shows only its name and agents until the pointer rests on it (${detail}).`).toHaveCount(0)
  }
  await expect(page.getByText('node docs.js'), "The server's command waits for its hint.").toHaveCount(0)
  await expect(await hintDetail(page, `mcp-summary-${docs}`), 'A server shows its command.').toHaveText('node docs.js')
  await attachElementScreenshot(await revealMcpHint(page, docs), CASE, 'Resting on a server shows its details in a hint')
  const hintBox = await (await revealMcpHint(page, docs)).boundingBox()
  const rowBox = await page.getByTestId(`mcp-row-${docs}`).boundingBox()
  expect(hintBox!.x + hintBox!.width, 'The hint shows left of the row.').toBeLessThan(rowBox!.x + rowBox!.width / 2)
  await attachScreenshot(page, CASE, 'Resting on a server shows its details in a hint left of the modal')
  await expect(await hintDetail(page, `mcp-env-${docs}`), 'Only the names of its environment variables are shown.').toHaveText('Environment: DOCS_MODE, DOCS_TOKEN')
  await expect(page.getByText('secret-mode-value'), 'Values are never shown.').toHaveCount(0)
  expect(await rowProviders(page, docs), "The agents that start it show on its row; OpenCode reads only its own opencode.json.").toEqual(['claude', 'codex'])
  await expect(rowBadge(page, docs, 'claude-codex'), 'An outlined check names the agents that start it.').toHaveAttribute('aria-label', 'Claude and Codex')
  await expect((await revealMcpHint(page, docs)).locator('[data-testid^="mcp-provider-"]'), 'The agents show on the row, not in the hint.').toHaveCount(0)
  await expect(await hintDetail(page, `mcp-shared-${docs}`), ".mcp.json is Claude's own.").toHaveText('Playhouse passes it to Codex.')
  const sse = 'mcp-catalog-repo:repo-sse'
  expect(await rowProviders(page, sse), "Codex can't run an SSE server.").toEqual(['claude'])
  await expect(rowBadge(page, sse, 'claude'), 'A Claude-only server shows the Claude logo.').toHaveAttribute('aria-label', 'Claude only')
  await expect(await hintDetail(page, `mcp-limitation-${sse}`)).toContainText('SSE')
  await expect(page.getByTestId('mcp-row-mcp-catalog-repo:repo-codex'), "The worktree's .codex/config.toml servers are listed.").toHaveCount(1)
  await expect(await hintDetail(page, 'mcp-shared-mcp-other-repo:other-api'), "Neither agent reads another task repository's servers on its own.")
    .toHaveText('Playhouse passes it to Claude and Codex.')
  await expect(await hintDetail(page, 'mcp-env-mcp-other-repo:other-api')).toHaveText('Headers: Authorization')
  await restPointerOffList(page)
  await assertModalLayout(page, 'mcp-search', 'new-mcp-server-button', 'mcp-tab-picker')
  await assertRowFitsModal(page, `mcp-row-${docs}`, `mcp-name-${docs}`)
  await restPointerOffList(page)
  await expect(page.locator('[data-testid^="mcp-hint-"]'), 'Leaving the list closes its hints.').toHaveCount(0, { timeout: 5_000 })
  await attachScreenshot(page, CASE, "MCP list with each repository's servers")
  await attachElementScreenshot(page.getByTestId('skills-page'), CASE, 'MCP rows led by one provider icon in the narrow modal')

  const search = page.getByTestId('mcp-search')
  await search.fill('docs.js')
  await expect(page.getByTestId(`mcp-row-${sse}`), "Search hides servers that don't match.").toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId(`mcp-row-${docs}`), 'Search keeps a server whose command matches.').toHaveCount(1)
  await expect(page.getByTestId('mcp-empty-mcp-other-repo'), 'A repository with servers but no match shows its empty state.').toHaveText('No matching servers.')
  await expect(page.getByTestId('mcp-empty-mcp-empty-repo'), 'A repository without servers still says so while searching.').toHaveText('No MCP servers in mcp-empty-repo.')
  await attachScreenshot(page, CASE, 'MCP search keeps the matching server')
  await search.fill('REPO-CODEX')
  await expect(page.getByTestId('mcp-row-mcp-catalog-repo:repo-codex'), "Search matches a server's name, ignoring case.").toHaveCount(1, { timeout: 5_000 })
  await expect(page.getByTestId(`mcp-row-${docs}`)).toHaveCount(0, { timeout: 5_000 })
  await search.fill('no-server-matches-this')
  await expect(page.getByTestId('mcp-empty-mcp-catalog-repo'), 'A search with no match shows its empty state.').toHaveText('No matching servers.', { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'MCP search with no matching server')
  await search.fill('')
  await expect(page.getByTestId(`mcp-row-${sse}`), 'Clearing the search shows every server again.').toHaveCount(1, { timeout: 5_000 })
  await expect(page.getByTestId('mcp-empty-mcp-other-repo')).toHaveCount(0)

  await jumpToSection(page, 'mcp', 'global')
  await expect(page.getByTestId('mcp-row-shared')).toBeVisible({ timeout: 5_000 })
  expect(await isListed(page, 'mcp-row-shared', 'mcp-group-global'), "The Global anchor's section lists the global servers.").toBe(true)
  expect(await isListed(page, `mcp-row-${docs}`, 'mcp-group-global'), 'Repository servers stay in the Repo section.').toBe(false)
  expect(await isListed(page, `mcp-row-${docs}`, 'mcp-group-repo'), 'Jumping keeps the Repo section in the list.').toBe(true)
  await search.fill('shared-server')
  await expect(page.getByTestId('mcp-row-claude-only'), 'Search filters the Global section too.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId('mcp-row-shared'), 'The global server whose command matches stays.').toHaveCount(1)
  await search.fill('no-server-matches-this')
  await expect(page.getByTestId('mcp-empty-global'), 'A Global search with no match shows its empty state.').toHaveText('No matching servers.', { timeout: 5_000 })
  await search.fill('')
  await expect(page.getByTestId('mcp-row-claude-only'), 'Clearing the search shows every global server again.').toHaveCount(1, { timeout: 5_000 })
  await jumpToSection(page, 'mcp', 'global')
  await expect(await hintDetail(page, 'mcp-native-shared'), 'A server both global files define the same way is one entry both CLIs start.').toBeVisible()
  await expect(page.getByTestId('mcp-shared-shared'), 'Claude Code and Codex each read it themselves, and Playhouse passes OpenCode nothing.').toHaveCount(0)
  await expect(page.getByTestId('mcp-conflict-clash'), 'Two global definitions that differ are a conflict.').toHaveCount(1)
  await expect(await hintDetail(page, 'mcp-issue-clash')).toContainText('differently')
  await expect(await hintDetail(page, 'mcp-shared-claude-only')).toHaveText('Playhouse passes it to Codex.')
  await expect(await hintDetail(page, 'mcp-shared-codex-only')).toHaveText('Playhouse passes it to Claude.')
  expect(await rowProviders(page, 'folder-tool'), "Claude Code can't run a server with a working folder.").not.toContain('claude')
  await expect(await hintDetail(page, 'mcp-limitation-folder-tool')).toContainText('working folder')
  expect(await rowProviders(page, 'off-tool'), "A server Codex's config turns off reaches neither agent.").toEqual([])
  await expect(await hintDetail(page, 'mcp-limitation-off-tool')).toContainText('enabled = false')
  await expect(page.getByTestId('mcp-row-inline-tool'), 'An inline config.toml server is listed.').toHaveCount(1)
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, 'MCP Global section')
  // The inline server is last on a long list, below the visible part of the page.
  await openServer(page, 'inline-tool')
  await expect(page.getByTestId('mcp-editor-save'), 'An inline config.toml server opens without Save.').toHaveCount(0)
  await expect(page.getByTestId('mcp-editor-read-only'), 'The editor says why it is read-only.').toContainText('inline')
  await attachScreenshot(page, CASE, 'An inline config.toml server opens read-only')
  await closeEditor(page)
  await restPointerOffList(page)
  await page.getByTestId('mcp-actions-inline-tool').click()
  const menu = page.locator('.ph-ctl-menu')
  await expect(menu.getByText('View…', { exact: true }), 'An inline server offers View rather than Edit.').toBeVisible({ timeout: 5_000 })
  await expect(menu.getByText('Delete…', { exact: true }), 'An inline server offers no Delete or link.').toHaveCount(0)
  await expect(menu.getByText('Make Available Outside Playhouse…', { exact: true })).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0, { timeout: 5_000 })

  await jumpToSection(page, 'mcp', 'managed')
  const managed = 'managed:company'
  await expect(page.getByTestId(`mcp-row-${managed}`), 'The managed server is listed.').toBeVisible({ timeout: 5_000 })
  expect(await isListed(page, `mcp-row-${managed}`, 'mcp-group-managed'), 'The managed server is in the Managed section.').toBe(true)
  expect(await rowProviders(page, managed), "The managed server is Claude's only.").toEqual(['claude'])
  await expect(page.getByTestId(`mcp-toggle-${managed}`), "The managed server can't be turned off.").toHaveCount(0)
  await attachScreenshot(page, CASE, 'MCP Managed section')

  const byID = mcpServersByID(mcpCatalog(playhouse, task.id))
  expect(byID[repoServerID(playhouse, working, 'repo-docs')]?.nativeProviders).toEqual(['claude'])
  expect(byID['global:shared']?.availableOutsidePlayhouse).toBe(true)
  expect(byID['global:inline-tool']?.locations?.[0]?.editable, 'An inline config.toml server is not editable.').toBe(false)
  expect(byID['managed:company']?.editable).toBe(false)
  const detail = playhouse.cli('mcp', 'get', '--task', task.id, '--server', 'global:claude-only')
  expect(detail.config?.headers, 'Reading a server returns its full definition.').toEqual({ 'X-Team': 'core-secret-team' })
  const unknown = playhouse.cliFailure('mcp', 'get', '--task', task.id, '--server', 'global:no-such-server')
  expect([unknown.status, unknown.code], 'An unknown server is not_found.').toEqual([3, 'not_found'])

  await page.getByTestId('skills-back-button').click()
  await expect(page.getByTestId('skills-page'), 'Back returns to the conversation.').toHaveCount(0, { timeout: 5_000 })
})
