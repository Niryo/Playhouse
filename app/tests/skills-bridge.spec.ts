import { existsSync, readdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { attachScreenshot } from './support/board'
import { git } from './support/git'
import { expect, test } from './support/playhouse'
import {
  addedDirectories, answerFixtureQuestionsIfAsked, claudeTurns, clickSkillMenuItem, codexHome, composerText, createSkillsTask, expectSkillOff, expectSkillOn,
  makeSkillRepository, openSkillsPage, readJSON, realPath, send, settle, skillManifest, skillsHome, writeSkill
} from './support/skills'
import { openTask } from './support/transcript'

/**
 * The skills bridge (PlayhouseUITests+Cases27): a Claude launch sees the .agents/skills folders
 * Claude Code does not read natively through a Playhouse-owned --add-dir wrapper, and a Codex
 * thread sees the .claude/skills folders through extra skill roots and a per-thread skills config,
 * with skills turned off on the Skills page left out and a skill used from the page reaching the
 * provider unchanged.
 *
 * The bridge is provider specific (Claude Code's launch flags and settings, Codex's app-server
 * extra roots, thread config and structured skill inputs), so each provider has its own case.
 */

// case-contract: test_skills_bridge_claude_launch_sees_agents_skills | A Claude turn sees the skills Claude Code does not read natively: Playhouse passes a Playhouse-owned --add-dir wrapper whose .claude/skills links to the task worktree's and the global .agents/skills folders, leaves skills Claude already reads out of the wrapper, and turns disabled skills off for that run with --settings skillOverrides, without writing to the repository or Claude's settings. Using a skill from the Skills page puts /skill-name at the start of the composer and the message reaches Claude Code unchanged. The resumed second turn gets the same wrapper, and turning the skill back on drops the override.
test('test_skills_bridge_claude_launch_sees_agents_skills', async ({ playhouse }) => {
  const caseID = 'test_skills_bridge_claude_launch_sees_agents_skills'
  const repository = makeSkillRepository(playhouse, 'skills-claude-repo', {
    '.agents/skills/repo-agents/SKILL.md': skillManifest('repo-agents', 'Bridged to Claude'),
    '.claude/skills/repo-claude/SKILL.md': skillManifest('repo-claude', 'Claude reads this natively'),
    '.claude/skills/repo-off/SKILL.md': skillManifest('repo-off', 'Turned off in Playhouse')
  })
  writeSkill(join(skillsHome(playhouse), '.agents/skills'), 'global-agents', 'Global skill bridged to Claude')
  const executable = playhouse.claudeFixture('claude-fixture-skills-bridge')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Claude skills', [repository], 'claude')
  const worktree = task.repositoryWorktrees[0].worktreePath as string

  await openTask(page, 'Claude skills')
  await openSkillsPage(page)
  await expect(page.getByTestId('skill-row-repo-off')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'repo-off', 'skill-toggle-repo-off')
  await expectSkillOff(page, 'repo-off', 'Disable turns repo-off off.')
  await page.getByTestId('skills-anchor-builtin').click()
  await expect(page.getByTestId('skill-row-simplify'), "Claude Code's built-ins load in the Built-in section.").toBeVisible({ timeout: 20_000 })
  await clickSkillMenuItem(page, 'simplify', 'skill-toggle-simplify')
  await expectSkillOff(page, 'simplify', 'Disable turns the built-in simplify off.')
  await page.getByTestId('skills-anchor-repo').click()
  await clickSkillMenuItem(page, 'repo-agents', 'skill-use-repo-agents')
  await expect(page.getByTestId('skills-page'), 'Use returns to the conversation.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => composerText(page), { message: 'Use puts /skill-name at the start of the composer.', timeout: 5_000 }).toBe('/repo-agents ')
  await page.keyboard.type('Tell me a story.')
  await attachScreenshot(page, caseID, 'Composer with a skill inserted from the Skills page')
  await send(page)
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === '/repo-agents Tell me a story.'),
    { timeout: 20_000, message: 'The skill invocation reaches Claude Code unchanged.' }).toBe(true)
  const first = claudeTurns(executable).find(turn => turn.userText === '/repo-agents Tell me a story.')!
  const args = first.arguments ?? []
  const directories = addedDirectories(first)
  expect(directories, `One Playhouse wrapper should be added: ${args}`).toHaveLength(1)
  const wrapper = directories[0]
  expect(realPath(dirname(wrapper))).toBe(realPath(join(playhouse.dataDirectory, 'skill-bridge/claude')))
  const links = join(wrapper, '.claude/skills')
  expect(readdirSync(links).sort(), 'Only skills Claude does not read natively are bridged.').toEqual(['global-agents', 'repo-agents'])
  expect(realPath(join(links, 'repo-agents'))).toBe(realPath(join(worktree, '.agents/skills/repo-agents')))
  const settingsIndex = args.indexOf('--settings')
  expect(settingsIndex, 'The turn passes --settings.').toBeGreaterThanOrEqual(0)
  expect(JSON.parse(args[settingsIndex + 1]), 'Disabled repository and Claude built-in skills are turned off for this run.')
    .toEqual({ skillOverrides: { 'repo-off': 'off', simplify: 'off' } })
  expect([...(first.skills ?? [])].sort()).toEqual(['global-agents', 'repo-agents', 'repo-claude'])
  expect(git(worktree, 'status', '--porcelain'), 'The worktree is not written to.').toBe('')
  await expect.poll(() => playhouse.cli('task', 'get', task.id).status, { timeout: 20_000 }).toBe('Review')

  await openSkillsPage(page)
  await clickSkillMenuItem(page, 'repo-off', 'skill-toggle-repo-off')
  await expectSkillOn(page, 'repo-off', 'Enable turns repo-off back on.')
  await page.getByTestId('skills-anchor-builtin').click()
  await expect(page.getByTestId('skill-row-simplify')).toBeVisible({ timeout: 20_000 })
  await clickSkillMenuItem(page, 'simplify', 'skill-toggle-simplify')
  await expectSkillOn(page, 'simplify', 'Enable turns simplify back on.')
  await page.getByTestId('skills-back-button').click()
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type('Tell me a story again.')
  await send(page)
  await expect.poll(() => claudeTurns(executable).some(turn => turn.userText === 'Tell me a story again.'), { timeout: 20_000 }).toBe(true)
  const second = claudeTurns(executable).filter(turn => turn.userText === 'Tell me a story again.').pop()!
  expect(second.resumed, 'The second turn resumes the Claude session.').toBe(true)
  expect(addedDirectories(second).map(realPath), 'A resumed turn gets the same wrapper.').toEqual([realPath(wrapper)])
  expect(second.arguments ?? [], 'Turning the skill back on drops the override.').not.toContain('--settings')
  expect(second.skills ?? []).toContain('repo-off')
  await attachScreenshot(page, caseID, 'Resumed Claude turn after turning the skills back on')
})

// case-contract: test_skills_bridge_codex_thread_sees_claude_skills | A Codex turn sees the skills Codex does not read natively: Playhouse gives the shared app-server extra skill roots made of Playhouse-owned wrapper folders that link to the task worktree's and the global .claude/skills folders, leaves the cwd repository's .agents/skills to Codex, and starts the thread with a per-thread skills config that disables both the task's disabled skills and other tasks' bridged skills, without writing Codex's config.toml. Using a skill from the Skills page puts /skill-name in the composer, and the turn sends Codex a structured skill input naming that skill's SKILL.md alongside the text; a later turn without a skill sends none.
test('test_skills_bridge_codex_thread_sees_claude_skills', async ({ playhouse }) => {
  const caseID = 'test_skills_bridge_codex_thread_sees_claude_skills'
  const codex = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  const history = () => readJSON(codex + '.history') ?? {}
  const other = makeSkillRepository(playhouse, 'skills-other-repo', {
    '.claude/skills/other-claude/SKILL.md': skillManifest('other-claude', 'Belongs to another task')
  })
  const repository = makeSkillRepository(playhouse, 'skills-codex-repo', {
    '.claude/skills/repo-claude/SKILL.md': skillManifest('repo-claude', 'Bridged to Codex'),
    '.agents/skills/repo-agents/SKILL.md': skillManifest('repo-agents', 'Codex reads this natively'),
    '.agents/skills/repo-off/SKILL.md': skillManifest('repo-off', 'Turned off in Playhouse')
  })
  writeSkill(join(skillsHome(playhouse), '.claude/skills'), 'global-claude', 'Global skill bridged to Codex')
  // The Skills page reads Claude Code's built-ins from a provider session.
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-skills-codex')
  // The profile has its own daemon, so stopping it below leaves every other run's alone.
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  const otherID = playhouse.createTaskFixture('Other skills task', { roots: [other] })
  const otherBridge = playhouse.cli('skills', 'bridge', '--task', otherID)
  const otherWrapper = dirname(otherBridge.codexLinks[0].link)
  const task = createSkillsTask(playhouse, 'Codex skills', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string

  await openTask(page, 'Codex skills')
  await openSkillsPage(page)
  await expect(page.getByTestId('skill-row-repo-off')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'repo-off', 'skill-toggle-repo-off')
  await expectSkillOff(page, 'repo-off', 'Disable turns repo-off off.')
  await clickSkillMenuItem(page, 'repo-claude', 'skill-use-repo-claude')
  await expect.poll(() => composerText(page), { message: 'Use puts /skill-name in the composer.', timeout: 5_000 }).toBe('/repo-claude ')
  await page.keyboard.type('Complete this task.')
  await send(page)
  await expect.poll(() => history().userMessage, { timeout: 20_000 }).toBe('/repo-claude Complete this task.')
  const sent = history()
  const skillInputs = sent.skillInputs as Record<string, string>[]
  expect(skillInputs).toHaveLength(1)
  expect(skillInputs[0].type).toBe('skill')
  expect(skillInputs[0].name).toBe('repo-claude')
  expect(skillInputs[0].path, "Codex receives a structured skill input naming the skill's SKILL.md.")
    .toBe(realPath(join(worktree, '.claude/skills/repo-claude/SKILL.md')))
  const bridge = playhouse.cli('skills', 'bridge', '--task', task.id)
  const ownWrapper = dirname(bridge.codexLinks[0].link)
  expect(readdirSync(ownWrapper).filter(name => !name.startsWith('.')).sort(), "The cwd repository's .agents skills stay native to Codex.")
    .toEqual(['global-claude', 'repo-claude'])
  expect(new Set(((sent.skillExtraRoots ?? []) as string[]).map(realPath)), "The shared app-server gets every task's wrapper as an extra root.")
    .toEqual(new Set([ownWrapper, otherWrapper].map(realPath)))
  const disabledPaths = (config: Record<string, any>) => new Set(((config?.skills?.config ?? []) as Record<string, any>[])
    .filter(entry => entry.enabled === false).map(entry => realPath(entry.path)))
  const disabled = disabledPaths(sent.threadStartConfig)
  expect(disabled.has(realPath(join(otherWrapper, 'other-claude/SKILL.md'))), "Another task's bridged skill is hidden.").toBe(true)
  expect(disabled.has(realPath(join(worktree, '.agents/skills/repo-off/SKILL.md'))), 'A disabled native skill is turned off.').toBe(true)
  expect([...disabled].some(path => path.startsWith(realPath(ownWrapper))), "The thread's own bridged skills stay on.").toBe(false)
  expect(existsSync(join(codexHome(playhouse), 'config.toml')), "Codex's config.toml is not written.").toBe(false)
  await attachScreenshot(page, caseID, 'Codex turn started with a skill from the Skills page')
  await answerFixtureQuestionsIfAsked(page)
  await settle(playhouse, task.id)

  // A restarted app-server loads the thread again, and must get the bridge again.
  const callsBefore = Number(history().skillExtraRootsCalls ?? 0)
  // Stopping the bridge daemon also ends its app-server; the next send starts both again.
  const daemonPID = Number(playhouse.cli('status').processID)
  expect(daemonPID, 'The daemon reports its process.').toBeGreaterThan(0)
  process.kill(daemonPID, 'SIGKILL')
  await expect.poll(() => { try { process.kill(daemonPID, 0); return true } catch { return false } },
    { timeout: 10_000, message: 'The stopped daemon should exit.' }).toBe(false)
  page = await (await playhouse.launch()).firstWindow()
  await openTask(page, 'Codex skills')
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 20_000 })
  await composer.click()
  await page.keyboard.type('Complete this task again.')
  await send(page)
  await expect.poll(() => history().userMessage, { timeout: 30_000 }).toBe('Complete this task again.')
  const resumed = history()
  expect((resumed.skillInputs ?? []) as unknown[], 'A turn that names no skill sends none.').toHaveLength(0)
  expect(Number(resumed.skillExtraRootsCalls ?? 0), 'The fresh app-server gets the extra skill roots again.').toBeGreaterThan(callsBefore)
  expect(disabledPaths(resumed.threadResumeConfig), 'The resumed thread gets the same per-thread skill config.').toEqual(disabled)
  await answerFixtureQuestionsIfAsked(page)
})

