import type { Page } from '@playwright/test'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { git } from './support/git'
import { expect, test } from './support/playhouse'
import { expectToggle, hintDetail, openRulesPage, rulesClaudeConfig, ruleToggle } from './support/rules'
import { claudeTurns, codexHome, createSkillsTask, makeSkillRepository, readJSON, realPath, send, settle, skillsHome, writeFile } from './support/skills'
import { killDaemon } from './support/transcript-opencode'
import { openTask } from './support/transcript'

/**
 * What a provider's turn carries of the shared rules (PlayhouseUITests+Cases28). The rules reach
 * the two providers through different protocols, so each has its own case: Claude Code through
 * its launch flags (--append-system-prompt, --settings), Codex through its thread's developer
 * instructions, each also checked on a resumed turn and against a bare title turn.
 */

async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type(text)
  await send(page)
}

/** The ways a fixture file's path can be spelled: as built, resolved, and as the daemon stores it (without /private). */
const pathForms = (playhouse: { stored: (path: string) => string }, path: string) =>
  [...new Set([path, realPath(path), playhouse.stored(path), playhouse.stored(realPath(path))])]

const argument = (args: string[], flag: string) => {
  const index = args.indexOf(flag)
  return index >= 0 && index + 1 < args.length ? args[index + 1] : undefined
}

const CLAUDE = 'test_rules_bridge_claude_launch_follows_shared_rules'

// case-contract: test_rules_bridge_claude_launch_follows_shared_rules | A Claude turn follows the rules Claude Code does not read itself: after the task instructions, its appended system prompt carries ~/.agents/AGENTS.md with its @import of another file expanded inline, Codex's global AGENTS.md, and the AGENTS.md of the task's other repository, plus a pointer naming the globs and file of that repository's path-scoped rule; rules Claude reads itself, such as Claude's global CLAUDE.md and the working repository's CLAUDE.md and AGENTS.md, are not repeated. Because the working repository has both AGENTS.md and CLAUDE.md, --settings tells Claude Code to read both, and a rule turned off on the page is excluded for that run with claudeMdExcludes, without writing to the repository or Claude's settings. The resumed second turn carries the same rules, and turning the rule back on drops the exclusion. An untitled task's title turn is bare: its message is only the title prompt and the request, and Claude Code launches with Playhouse's one-line system prompt in place of its own (--system-prompt), no setting sources, MCP servers, slash commands or tools, in default permission mode, with no --append-system-prompt, --settings, --add-dir or --mcp-config and none of the shared rules, while that task's own turn still carries them.
test('test_rules_bridge_claude_launch_follows_shared_rules', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'rules-claude-repo', {
    'AGENTS.md': '# Repo agents\nRepo AGENTS text.\n',
    'CLAUDE.md': '# Claude repo notes\nClaude repo text.\n',
    'CLAUDE.local.md': 'Local text turned off.\n'
  })
  const extra = makeSkillRepository(playhouse, 'rules-claude-extra', {
    'AGENTS.md': 'Extra repo agents text.\n',
    '.claude/rules/extra.md': '---\npaths:\n  - "lib/**"\n---\n\nExtra scoped text.\n'
  })
  writeFile(join(skillsHome(playhouse), '.agents/AGENTS.md'), '# Personal rules\nShared global text.\n@~/notes/imported.md\n')
  writeFile(join(skillsHome(playhouse), 'notes/imported.md'), 'Imported text.\n')
  writeFile(join(codexHome(playhouse), 'AGENTS.md'), 'Codex global text.\n')
  writeFile(join(rulesClaudeConfig(playhouse), 'CLAUDE.md'), 'Claude global text.\n')
  const executable = playhouse.claudeFixture('claude-fixture-rules-bridge')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Claude rules', [repository, extra], 'claude')
  const worktreeOf = (path: string) => task.repositoryWorktrees.find(record => record.repositoryPath === playhouse.stored(path) || record.repositoryPath === path)!.worktreePath as string
  const worktree = worktreeOf(repository), extraWorktree = worktreeOf(extra)
  await openTask(page, 'Claude rules')
  await openRulesPage(page)
  const local = 'rules-claude-repo:CLAUDE.local.md'
  await expect(ruleToggle(page, local)).toBeVisible({ timeout: 10_000 })
  await ruleToggle(page, local).click()
  await expectToggle(page, local, false, 'The rule turns off.')
  await expect(await hintDetail(page, 'rule-shared-rules-claude-extra:AGENTS.md'), "Neither agent loads another task repository's rules on its own.")
    .toHaveText('Playhouse shares it with Claude and Codex.')
  await attachScreenshot(page, CLAUDE, 'Rules a Claude turn will follow, with one turned off')
  await page.getByTestId('skills-back-button').click()
  await sendFromComposer(page, 'Follow the rules.')
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === 'Follow the rules.'), { timeout: 20_000 }).toBe(true)
  const first = claudeTurns(executable).find(turn => turn.userText === 'Follow the rules.')!
  const args = first.arguments ?? []
  const prompt = argument(args, '--append-system-prompt') ?? ''
  for (const text of ['Shared global text.', 'Imported text.', 'Codex global text.', 'Extra repo agents text.', '`lib/**` in rules-claude-extra:']) {
    expect(prompt, `${text} reaches Claude through the system prompt.`).toContain(text)
  }
  const extraRule = join(extraWorktree, '.claude/rules/extra.md')
  expect(pathForms(playhouse, extraRule).some(path => prompt.includes(path)), `The pointer names the path-scoped rule's file (${extraRule}) in: ${prompt}`).toBe(true)
  for (const text of ['Extra scoped text.', 'Claude global text.', 'Claude repo text.', 'Repo AGENTS text.', 'Local text turned off.', '@~/notes/imported.md']) {
    expect(prompt, `${text} should not be added to Claude's system prompt.`).not.toContain(text)
  }
  expect(prompt.indexOf('# Rules Playhouse shares with you'), 'Rules follow the task instructions.').toBeGreaterThan(0)
  const settings = JSON.parse(argument(args, '--settings') ?? '{}')
  expect(((settings.claudeMdExcludes ?? []) as string[]).map(realPath), 'The turned-off rule is excluded for this run.').toEqual([realPath(join(worktree, 'CLAUDE.local.md'))])
  expect(settings.pluginConfigs?.['cc-plugin-agents-md@builtin']?.options, 'Claude Code reads AGENTS.md alongside CLAUDE.md.')
    .toEqual({ instructionFiles: 'claude-md-and-agents-md' })
  expect(git(worktree, 'status', '--porcelain'), 'The worktree is not written to.').toBe('')
  expect(existsSync(join(rulesClaudeConfig(playhouse), 'settings.json')), "Claude's settings are not written.").toBe(false)
  await settle(playhouse, task.id)

  await openRulesPage(page)
  await ruleToggle(page, local).click()
  await expectToggle(page, local, true, 'The rule turns back on.')
  await page.getByTestId('skills-back-button').click()
  await sendFromComposer(page, 'Follow them again.')
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === 'Follow them again.'), { timeout: 20_000 }).toBe(true)
  const second = claudeTurns(executable).filter(turn => turn.userText === 'Follow them again.').at(-1)!
  expect(second.resumed, 'The second turn resumes the Claude session.').toBe(true)
  const resumed = second.arguments ?? []
  expect(argument(resumed, '--append-system-prompt'), 'A resumed turn carries the same rules.').toContain('Shared global text.')
  expect(JSON.parse(argument(resumed, '--settings') ?? '{}').claudeMdExcludes, 'Turning the rule back on drops the exclusion.').toBeUndefined()

  // An untitled task's title turn is bare: only a one-line system prompt, the title prompt and the request.
  await settle(playhouse, task.id)
  await page.getByTestId('back-to-board-button').click()
  // A task with explicit roots names itself from its launch workspace, which carries the shared rules.
  const untitled = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.',
    '--root', repository, '--root', extra, '--provider', 'claude')
  await openTask(page, 'Untitled task')
  await sendFromComposer(page, 'Name this task.')
  await expect.poll(() => playhouse.cli('task', 'get', untitled.id).title, { timeout: 20_000, message: 'The untitled task is named by its title turn.' }).toBe('Generated Claude title')
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === 'Name this task.'), { timeout: 20_000 }).toBe(true)
  const turns = claudeTurns(executable)
  const titleTurn = turns.filter(turn => turn.userText?.startsWith('Write a concise task title')).at(-1)!
  expect(titleTurn.userText, "The title turn's message is only the title prompt and the request.")
    .toBe('Write a concise task title of at most 8 words for this request. Return only the title:\n\nName this task.')
  const titleArgs = titleTurn.arguments ?? []
  expect(argument(titleArgs, '--system-prompt'), "Playhouse's one-line system prompt replaces Claude Code's own.").toBe("Follow the instruction in the user's message.")
  expect(argument(titleArgs, '--setting-sources')).toBe('')
  expect(argument(titleArgs, '--tools')).toBe('')
  expect(argument(titleArgs, '--permission-mode'), 'Plan mode would add its own instructions.').toBe('default')
  for (const flag of ['--strict-mcp-config', '--disable-slash-commands']) expect(titleArgs, flag).toContain(flag)
  for (const flag of ['--append-system-prompt', '--settings', '--add-dir', '--mcp-config']) expect(titleArgs, `The title turn carries no ${flag}.`).not.toContain(flag)
  for (const text of ['Shared global text.', 'Imported text.', 'Codex global text.', 'Extra repo agents text.', '# Rules Playhouse shares with you']) {
    expect(titleArgs.some(arg => arg.includes(text)), `${text} stays out of the title turn.`).toBe(false)
  }
  const named = turns.filter(turn => turn.userText === 'Name this task.').at(-1)!.arguments ?? []
  expect(argument(named, '--append-system-prompt'), "The task's own turn still follows the rules.").toContain('Shared global text.')
})

const CODEX = 'test_rules_bridge_codex_thread_follows_claude_rules'

// case-contract: test_rules_bridge_codex_thread_follows_claude_rules | A Codex turn follows the rules Codex does not read itself: after the task instructions, the thread starts with developer instructions carrying ~/.agents/AGENTS.md, Claude's global CLAUDE.md, and the working repository's CLAUDE.md and always-on .claude/rules files, with CLAUDE.md's @AGENTS.md import left out because Codex already reads that file, and each path-scoped rule as a pointer naming its globs and file rather than its text. The working repository's AGENTS.md and Codex's global AGENTS.md are not repeated, a rule turned off on the page is left out, and Codex's config.toml is not written. A thread resumed on a fresh app-server gets the same rules. An untitled task's title thread is bare: Codex starts it with Playhouse's one-line system prompt as its base instructions, none of the shared rules or any developer instructions, a read-only sandbox, and a config that turns off AGENTS.md project docs, the skills list, the permission, apps, environment and collaboration-mode instructions, and the shell, exec, multi-agent, apps, plugins and hooks features, with no MCP servers passed, while that task's own thread still carries the rules.
test('test_rules_bridge_codex_thread_follows_claude_rules', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const history = () => readJSON(executable + '.history') ?? {}
  const repository = makeSkillRepository(playhouse, 'rules-codex-repo', {
    'AGENTS.md': 'Repo AGENTS text for Codex.\n',
    'CLAUDE.md': '# Claude repo notes\n@AGENTS.md\nClaude repo text for Codex.\n',
    '.claude/rules/testing.md': 'Always run tests.\n',
    '.claude/rules/api.md': '---\npaths:\n  - "src/api/**"\n---\n\nAPI rule text.\n',
    '.claude/rules/off.md': 'Turned off text.\n'
  })
  writeFile(join(skillsHome(playhouse), '.agents/AGENTS.md'), 'Shared global text for Codex.\n')
  writeFile(join(rulesClaudeConfig(playhouse), 'CLAUDE.md'), 'Claude global text for Codex.\n')
  writeFile(join(codexHome(playhouse), 'AGENTS.md'), 'Codex global native text.\n')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-rules-codex')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Codex rules', [repository], 'codex')
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  async function answerQuestionIfAsked() {
    const title = page.getByTestId('ai-question-form-title')
    if (!await title.waitFor({ state: 'visible', timeout: 10_000 }).then(() => true, () => false)) return
    await page.locator('[data-testid^="ai-question-option-"]').filter({ hasText: 'Blue' }).first().click()
    const token = page.getByTestId('ai-question-answer-token').locator('input')
    await token.click()
    await page.keyboard.type('fixture-secret')
    await page.getByTestId('submit-ai-answers-button').click()
  }

  await openTask(page, 'Codex rules')
  await openRulesPage(page)
  const off = 'rules-codex-repo:.claude/rules/off.md'
  await expect(ruleToggle(page, off)).toBeVisible({ timeout: 10_000 })
  await ruleToggle(page, off).click()
  await expectToggle(page, off, false, 'The rule turns off.')
  await expect(await hintDetail(page, 'rule-shared-rules-codex-repo:CLAUDE.md'), "Codex doesn't read CLAUDE.md on its own, so Playhouse shares it.")
    .toHaveText('Playhouse shares it with Codex.')
  await attachScreenshot(page, CODEX, 'Rules a Codex turn will follow, with one turned off')
  await page.getByTestId('skills-back-button').click()
  await sendFromComposer(page, 'Follow the rules.')
  await expect.poll(() => history().userMessage, { timeout: 20_000 }).toBe('Follow the rules.')
  const instructions = history().threadStartDeveloperInstructions as string
  for (const text of ['Shared global text for Codex.', 'Claude global text for Codex.', 'Claude repo text for Codex.', 'Always run tests.', '`src/api/**` in rules-codex-repo:']) {
    expect(instructions, `${text} reaches Codex through the thread's developer instructions.`).toContain(text)
  }
  const apiRule = join(worktree, '.claude/rules/api.md')
  expect(pathForms(playhouse, apiRule).some(path => instructions.includes(path)), `The pointer names the path-scoped rule's file (${apiRule}) in: ${instructions}`).toBe(true)
  for (const text of ['API rule text.', 'Repo AGENTS text for Codex.', 'Codex global native text.', 'Turned off text.', '@AGENTS.md']) {
    expect(instructions, `${text} should not be added to Codex's instructions.`).not.toContain(text)
  }
  const rulesStart = instructions.indexOf('# Rules Playhouse shares with you')
  expect(rulesStart, 'Rules follow the task instructions.').toBeGreaterThan(0)
  expect(existsSync(join(codexHome(playhouse), 'config.toml')), "Codex's config.toml is not written.").toBe(false)
  await answerQuestionIfAsked()
  await settle(playhouse, task.id)

  // Stopping the bridge daemon also ends its app-server; the next send resumes the thread on a fresh one.
  await killDaemon(playhouse)
  page = await (await playhouse.launch()).firstWindow()
  await openTask(page, 'Codex rules')
  await sendFromComposer(page, 'Follow them again.')
  await expect.poll(() => history().userMessage, { timeout: 30_000 }).toBe('Follow them again.')
  const resumed = ((history().threadResumeDeveloperInstructions ?? []) as string[]).at(-1) ?? ''
  const resumedStart = resumed.indexOf('# Rules Playhouse shares with you')
  expect(resumedStart, 'The resumed thread carries the rules.').toBeGreaterThanOrEqual(0)
  expect(resumed.slice(resumedStart), 'The resumed thread gets the same rules.').toBe(instructions.slice(rulesStart))
  await answerQuestionIfAsked()

  // An untitled task's title thread is bare: a one-line system prompt in place of Codex's base
  // instructions, none of these rules, and AGENTS.md, skills and tools turned off.
  await settle(playhouse, task.id)
  // A `-title-` fixture gives each app-server process its own thread ID, as Codex does.
  const titleFixture = playhouse.codexFixture('rules-title-success')
  const threadStarts = () => (existsSync(titleFixture + '.thread-starts') ? readFileSync(titleFixture + '.thread-starts', 'utf8') : '')
    .split('\n').filter(line => line.trim()).flatMap(line => { try { return [JSON.parse(line)] } catch { return [] } })
  const startsBefore = threadStarts().length
  await page.getByTestId('back-to-board-button').click()
  // A task with explicit roots names itself from its launch workspace, which carries the shared rules.
  const untitled = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', 'Fixture task description.', '--root', repository)
  playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: titleFixture }, 'conversation', 'send', untitled.id, '--message', 'Name this task.')
  await expect.poll(() => playhouse.cli('task', 'get', untitled.id).title, { timeout: 20_000, message: 'The untitled task is named by its title thread.' }).toBe('Generated fixture title')
  await expect(page.getByText('Generated fixture title').first(), 'The generated title appears on the board.').toBeVisible({ timeout: 10_000 })
  let starts: Record<string, any>[] = []
  await expect.poll(() => { starts = threadStarts().slice(startsBefore); return starts.some(start => start.baseInstructions === null) },
    { timeout: 20_000, message: 'The untitled task starts its own thread.' }).toBe(true)
  const titleThread = starts.filter(start => start.baseInstructions === "Follow the instruction in the user's message.").at(-1)
  expect(titleThread, 'The title thread starts with the bare system prompt.').toBeDefined()
  expect(titleThread!.developerInstructions, 'No Playhouse instructions or shared rules reach the title thread.').toBeNull()
  expect(titleThread!.sandbox).toBe('read-only')
  const config = titleThread!.config ?? {}
  expect(config.project_doc_max_bytes).toBe(0)
  expect(config.skills?.include_instructions).toBe(false)
  expect(config.mcp_servers).toBeUndefined()
  for (const key of ['include_permissions_instructions', 'include_apps_instructions', 'include_environment_context', 'include_collaboration_mode_instructions']) {
    expect(config[key], key).toBe(false)
  }
  for (const feature of ['shell_tool', 'unified_exec', 'multi_agent', 'apps', 'plugins', 'hooks']) expect(config.features?.[feature], feature).toBe(false)
  const taskThread = starts.filter(start => start.baseInstructions === null).at(-1)!
  expect(taskThread.developerInstructions, "The task's own thread still follows the rules.").toContain('Shared global text for Codex.')
})
