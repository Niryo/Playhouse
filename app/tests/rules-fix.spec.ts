import { expectRowActions } from './support/skills'
import { dirname, join } from 'node:path'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { boardTasks, openRulesPage, repoRuleID, rulesClaudeConfig, rulesManaged } from './support/rules'
import { claudeTurns, composerText, createSkillsTask, jumpToSection, makeSkillRepository, realPath, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * Fix with Agent on a broken rule (PlayhouseUITests+Cases28): the daemon's rules.fix creates the
 * fixing task on the source task's provider, and the window opens it and sends its prompt once.
 * The fixing task's turn goes through the same ConversationManager for every provider, so the
 * Claude fixture stands for both.
 */

const CASE = 'test_rules_fix_with_agent_starts_task_for_problem_rules'

// case-contract: test_rules_fix_with_agent_starts_task_for_problem_rules | A rule with a problem offers a Fix button on its row, which creates a task on the source task's provider whose saved prompt explains how both agents read rules and lists each rule with its problem: repository rules by repository-relative path, to be fixed in the new task's own worktree and committed and pushed, and global rules by absolute path, to be fixed in place with their folder opened as a context folder, and fixing only global rules needs no repository. The view switches to the new task's conversation, which sends that prompt once and leaves no unsent draft. A rule with no problem, the managed rule, an unknown rule, and a request without a task are rejected without opening a task.
test('test_rules_fix_with_agent_starts_task_for_problem_rules', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const repository = makeSkillRepository(playhouse, 'rules-fix-repo', { 'AGENTS.md': '# Fine rules\n', 'CLAUDE.md': '# Claude notes\n@docs/missing.md\n' })
  const broken = join(rulesClaudeConfig(playhouse), 'rules/broken.md')
  writeFile(broken, '---\npaths:\n  - src/**\nThe frontmatter never closes.\n')
  writeFile(join(rulesManaged(playhouse), 'CLAUDE.md'), '# Company policy\n')
  const executable = playhouse.claudeFixture('claude-fixture-rules-fix')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const source = createSkillsTask(playhouse, 'Rules fix source', [repository], 'claude')
  const sourceWorktree = source.repositoryWorktrees[0].worktreePath as string
  const before = boardTasks(playhouse).length
  for (const [args, status, code] of [
    [['--task', source.id, '--rule', repoRuleID(playhouse, repository, 'AGENTS.md')], 2, 'invalid_argument'],
    [['--task', source.id, '--rule', 'managed:claude/CLAUDE.md'], 2, 'invalid_argument'],
    [['--task', source.id, '--rule', 'global:no-such-rule'], 3, 'not_found'],
    [['--rule', 'global:claude/rules/broken.md'], 2, 'invalid_argument']
  ] as const) {
    const failure = playhouse.cliFailure('rules', 'fix', ...args)
    expect([failure.status, failure.code], `rules fix ${args.join(' ')} is rejected.`).toEqual([status, code])
  }
  expect(boardTasks(playhouse).length, 'A rejected fix opens no task.').toBe(before)

  await openTask(page, 'Rules fix source')
  await openRulesPage(page)
  await expect(page.getByTestId('rule-fix-rules-fix-repo:CLAUDE.md'), 'A rule with a problem offers Fix with Agent.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('rule-fix-rules-fix-repo:AGENTS.md'), 'A rule without a problem has nothing to fix.').toHaveCount(0)
  await jumpToSection(page, 'rules', 'global')
  await expect(page.getByTestId('rule-fix-~/.claude/rules/broken.md')).toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'A broken global rule offers Fix')

  await expectRowActions(page, 'rule', '~/.claude/rules/broken.md')
  await page.getByTestId('rule-fix-~/.claude/rules/broken.md').click()
  await expect(page.getByTestId('skills-page'), 'Fixing closes the page.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('task-view-title'), "The view switches to the fixing task's conversation.").toHaveText('Fix rule ~/.claude/rules/broken.md', { timeout: 15_000 })
  const single = boardTasks(playhouse).find(task => task.title === 'Fix rule ~/.claude/rules/broken.md')!
  expect(single, 'The fixing task is on the board.').toBeDefined()
  const singleRecord = playhouse.cli('task', 'get', single.id)
  expect(singleRecord.repositoryWorktrees ?? [], 'Fixing only global rules needs no repository.').toHaveLength(0)
  expect(((singleRecord.contextFolders ?? []) as string[]).map(realPath), "The global rule's folder is opened to the agent.").toEqual([realPath(dirname(broken))])
  const singlePrompt = singleRecord.savedPrompt as string
  expect(singlePrompt).toContain('not tracked by Git')
  expect(singlePrompt.includes(broken) || singlePrompt.includes(realPath(broken)) || singlePrompt.includes(playhouse.stored(broken)), 'A global rule is named by its absolute path.').toBe(true)
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === singlePrompt), { timeout: 20_000, message: 'The fixing task sends its prompt as soon as it opens.' }).toBe(true)

  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'Rules fix source')
  await openRulesPage(page)
  await expect(page.getByTestId('rule-fix-rules-fix-repo:CLAUDE.md')).toBeVisible({ timeout: 10_000 })
  await page.getByTestId('rule-fix-rules-fix-repo:CLAUDE.md').click()
  await expect(page.getByTestId('task-view-title')).toHaveText('Fix rule CLAUDE.md', { timeout: 15_000 })
  const fixing = boardTasks(playhouse).find(task => task.title === 'Fix rule CLAUDE.md')!
  const record = playhouse.cli('task', 'get', fixing.id)
  const prompt = record.savedPrompt as string
  expect(record.conversationProvider, "The fixing task uses the source task's provider.").toBe('claude')
  expect(prompt, 'The prompt explains how both agents read rules.').toContain('Codex reads AGENTS.md')
  expect(prompt).toContain('commit and push')
  expect(prompt).toContain('`CLAUDE.md` in rules-fix-repo')
  expect(prompt).toContain('@docs/missing.md')
  expect(prompt.includes(sourceWorktree), "Repository paths are relative, so they point into the fixing task's worktree.").toBe(false)
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === prompt), { timeout: 20_000, message: 'The conversation sends the fixing prompt.' }).toBe(true)
  await expect.poll(() => composerText(page), { timeout: 10_000, message: 'The sent prompt leaves the composer, so it cannot be sent twice.' }).toBe('')
  await attachScreenshot(page, CASE, "The rule-fixing task's conversation")
  expect(claudeTurns(executable).filter(turn => turn.userText === prompt), 'The fixing prompt is sent exactly once.').toHaveLength(1)
  const started = playhouse.cli('task', 'get', fixing.id)
  expect(started.hasUnsentDraft).toBe(false)
  const worktree = started.repositoryWorktrees[0]
  expect(worktree.repositoryPath).toBe(playhouse.stored(repository))
  const turn = claudeTurns(executable).find(each => each.userText === prompt) as { cwd?: string }
  expect(realPath(turn.cwd ?? ''), "The turn runs in the fixing task's worktree.").toBe(realPath(worktree.worktreePath))
  expect(realPath(worktree.worktreePath)).not.toBe(realPath(sourceWorktree))
})
