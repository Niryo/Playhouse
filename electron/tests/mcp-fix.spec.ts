import { expectRowActions } from './support/skills'
import { attachScreenshot } from './support/board'
import { mcpClaudeState, mcpCodexConfig, mcpManaged, openMcpPage, repoServerID, writeMcpJSON } from './support/mcp'
import { expect, test } from './support/playhouse'
import { boardTasks } from './support/rules'
import { claudeTurns, codexHome, composerText, createSkillsTask, jumpToSection, makeSkillRepository, realPath, skillsHome, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * Fix with Agent on a conflicting MCP server (PlayhouseUITests+Cases29). The fixing task, its
 * prompt and the conversation that sends it are Playhouse's own (the daemon's MCP manager and the
 * shared task launch), on the source task's provider; a Claude source task stands for both.
 */

const CASE = 'test_mcp_fix_with_agent_starts_task_for_conflicting_servers'

// case-contract: test_mcp_fix_with_agent_starts_task_for_conflicting_servers | A server whose definitions conflict offers a Fix button on its row, which creates a task on the source task's provider whose saved prompt explains how both agents configure MCP servers and lists each server with its problem: repository servers by repository-relative file, to be fixed in the new task's own worktree and committed and pushed, and global servers by absolute file path, to be fixed in place with their folders opened as context folders. The view switches to the new task's conversation, which sends that prompt once and leaves no unsent draft. A server with no problem, a managed server, an unknown server, and a request without a task are rejected without opening a task.
test('test_mcp_fix_with_agent_starts_task_for_conflicting_servers', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'mcp-fix-repo', {
    '.mcp.json': '{"mcpServers": {"repo-clash": {"type": "stdio", "command": "clash-json", "args": [], "env": {}}, "fine": {"type": "stdio", "command": "fine", "args": [], "env": {}}}}',
    '.codex/config.toml': '[mcp_servers.repo-clash]\ncommand = "clash-toml"\n'
  })
  writeMcpJSON(mcpClaudeState(playhouse), { mcpServers: { clash: { type: 'stdio', command: 'clash-a', args: [], env: {} } } })
  writeFile(mcpCodexConfig(playhouse), '[mcp_servers.clash]\ncommand = "clash-b"\n')
  writeMcpJSON(mcpManaged(playhouse), { mcpServers: { company: { type: 'http', url: 'https://mcp.company.example/mcp' } } })
  const executable = playhouse.claudeFixture('claude-fixture-mcp-fix')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const source = createSkillsTask(playhouse, 'MCP fix source', [repository], 'claude')
  const sourceWorktree = source.repositoryWorktrees[0].worktreePath as string
  const tasksBefore = boardTasks(playhouse).length
  for (const [args, status, code] of [
    [['--task', source.id, '--server', repoServerID(playhouse, repository, 'fine')], 2, 'invalid_argument'],
    [['--task', source.id, '--server', 'managed:company'], 2, 'invalid_argument'],
    [['--task', source.id, '--server', 'global:no-such-server'], 3, 'not_found'],
    [['--server', 'global:clash'], 2, 'invalid_argument']
  ] as const) {
    const failure = playhouse.cliFailure('mcp', 'fix', ...args)
    expect([failure.status, failure.code], `mcp fix ${args.join(' ')} is rejected.`).toEqual([status, code])
  }
  expect(boardTasks(playhouse).length, 'A rejected fix opens no task.').toBe(tasksBefore)

  await openTask(page, 'MCP fix source')
  await openMcpPage(page)
  await expect(page.getByTestId('mcp-fix-mcp-fix-repo:repo-clash'), 'A conflicting server offers Fix with Agent.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('mcp-conflict-mcp-fix-repo:repo-clash')).toHaveCount(1)
  await expect(page.getByTestId('mcp-fix-mcp-fix-repo:fine'), 'A server without a problem has nothing to fix.').toHaveCount(0)
  await jumpToSection(page, 'mcp', 'global')
  await expect(page.getByTestId('mcp-fix-clash')).toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'A conflicting global server offers Fix')

  await expectRowActions(page, 'mcp', 'clash')
  await page.getByTestId('mcp-fix-clash').click()
  await expect(page.getByTestId('skills-page'), 'Fixing closes the page.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('task-view-title'), "The view switches to the fixing task's conversation.").toHaveText('Fix MCP server clash', { timeout: 15_000 })
  const single = boardTasks(playhouse).find(task => task.title === 'Fix MCP server clash')
  expect(single, 'The fixing task is on the board.').toBeTruthy()
  expect(single!.repositoryWorktrees ?? [], 'Fixing only global servers needs no repository.').toHaveLength(0)
  expect(new Set(((single!.contextFolders ?? []) as string[]).map(realPath)), 'The folders of the global files are opened to the agent.')
    .toEqual(new Set([realPath(skillsHome(playhouse)), realPath(codexHome(playhouse))]))
  const singlePrompt = single!.savedPrompt as string
  expect(singlePrompt).toContain('not tracked by Git')
  const claudeState = mcpClaudeState(playhouse)
  expect(singlePrompt.includes(claudeState) || singlePrompt.includes(realPath(claudeState)), "A global server is named by its file's absolute path.").toBe(true)
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === singlePrompt),
    { timeout: 20_000, message: 'The fixing task sends its prompt as soon as it opens.' }).toBe(true)

  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'MCP fix source')
  await openMcpPage(page)
  await expect(page.getByTestId('mcp-fix-mcp-fix-repo:repo-clash')).toBeVisible({ timeout: 10_000 })
  await page.getByTestId('mcp-fix-mcp-fix-repo:repo-clash').click()
  await expect(page.getByTestId('task-view-title')).toHaveText('Fix MCP server repo-clash', { timeout: 15_000 })
  const fixing = boardTasks(playhouse).find(task => task.title === 'Fix MCP server repo-clash')
  expect(fixing).toBeTruthy()
  const prompt = fixing!.savedPrompt as string
  expect(fixing!.conversationProvider, "The fixing task uses the source task's provider.").toBe('claude')
  expect(prompt, 'The prompt explains how both agents configure servers.').toContain('Claude Code reads `mcpServers`')
  expect(prompt).toContain('[mcp_servers.<name>]')
  expect(prompt).toContain('commit and push')
  expect(prompt).toContain('`repo-clash` in mcp-fix-repo: `.mcp.json`, `.codex/config.toml`')
  expect(prompt.includes(sourceWorktree), "Repository files are relative, so they point into the fixing task's worktree.").toBe(false)
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === prompt),
    { timeout: 20_000, message: 'The conversation sends the fixing prompt.' }).toBe(true)
  await expect.poll(() => composerText(page), { timeout: 10_000, message: 'The sent prompt leaves the composer, so it cannot be sent twice.' }).toBe('')
  await attachScreenshot(page, CASE, "The server-fixing task's conversation")
  expect(claudeTurns(executable).filter(turn => turn.userText === prompt), 'The fixing prompt is sent exactly once.').toHaveLength(1)
  const started = playhouse.cli('task', 'get', fixing!.id)
  expect(started.hasUnsentDraft).toBe(false)
  const worktree = started.repositoryWorktrees?.[0]
  expect(worktree?.repositoryPath).toBe(playhouse.stored(repository))
  expect(realPath(worktree?.worktreePath ?? '')).not.toBe(realPath(sourceWorktree))
})
