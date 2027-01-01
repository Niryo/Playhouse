import { expectRowActions } from './support/skills'
import type { Page } from '@playwright/test'
import { existsSync, lstatSync, mkdirSync, readFileSync, readlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import {
  byName, clickDialogButton, clickSkillMenuItem, codexHome, createSkillsTask, expectSkillOff, expectSkillOn, jumpToSection, makeSkillRepository,
  openSkillsPage, realPath, restPointerOffList, revealHint, skillCatalog, skillManifest, skillsHome, writeSkill
} from './support/skills'
import { openTask } from './support/transcript'

/**
 * Turning skills on and off, outside links, selecting several skills, and Fix with Agent
 * (PlayhouseUITests+Cases27). The page's state and the fixing task are Playhouse-owned
 * (SkillCatalogManager and TaskManager through the daemon), the same for every provider; the
 * fixing turn runs on the Claude fixture, the source task's provider.
 */

const lines = (path: string) => existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean).length : 0
const isLink = (path: string) => { try { return lstatSync(path).isSymbolicLink() } catch { return false } }
const boardTasks = (playhouse: Playhouse) => playhouse.cli<{ tasks: Record<string, any>[] }>('board', 'list').tasks

function cliFails(playhouse: Playhouse, status: number, code: string, ...args: string[]) {
  const failure = playhouse.cliFailure(...args)
  expect(failure.status, `${args.join(' ')} exits ${status}.`).toBe(status)
  expect(failure.code, `${args.join(' ')} is refused as ${code}.`).toBe(code)
}

/** A press and hold on a skill's text, which starts selecting. */
async function pressAndHold(page: Page, name: string) {
  await restPointerOffList(page)
  const target = page.getByTestId(`skill-text-${name}`)
  await target.scrollIntoViewIfNeeded()
  await target.hover({ position: { x: 20, y: 6 } })
  await page.mouse.down()
  await page.waitForTimeout(1_000)
  await page.mouse.up()
}

const selectionCount = (page: Page) => page.getByTestId('skills-selection-count')

// case-contract: test_skills_enable_state_and_outside_links_persist | Turning a skill off is stored by Playhouse rather than in either provider's settings, survives fresh CLI processes and reopening the Skills page, and can be turned back on. The row's actions menu has Disable, or Enable for a skill that is off, which takes effect as soon as it is chosen; a skill that is off shows grayed out, its menu's Use is disabled, and the row still responds, and turning a skill on disk on or off never starts a Claude Code session. Making a skill available outside Playhouse writes a real symlink into the other provider's layout (an absolute link in Claude's global skills folder, a relative link inside the repository), after which the skill shows as Linked; an existing file at the link path is left untouched and the request fails with already_exists, removing the outside link deletes only the symlink and keeps the skill, and a skill without a link cannot be unlinked.
test('test_skills_enable_state_and_outside_links_persist', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const CASE = 'test_skills_enable_state_and_outside_links_persist'
  const repository = makeSkillRepository(playhouse, 'skills-link-repo', {
    '.agents/skills/repo-agents/SKILL.md': skillManifest('repo-agents', 'Repository agents skill')
  })
  writeSkill(join(skillsHome(playhouse), '.agents/skills'), 'global-agents', 'Global agents skill')
  writeSkill(join(skillsHome(playhouse), '.agents/skills'), 'blocked', 'Its link path is taken')
  const claude = playhouse.claudeFixture('claude-fixture-skills-link')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const sessions = () => lines(claude + '.sessions')
  const claudeSkills = join(skillsHome(playhouse), '.claude/skills')
  mkdirSync(claudeSkills, { recursive: true })
  writeFileSync(join(claudeSkills, 'blocked'), 'Not a skill, just a file in the way.\n')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const element = (id: string) => page.getByTestId(id)
  // The window reads Claude's plan usage once at launch, in a session of its own; count from after it.
  await expect.poll(() => existsSync(claude + '.usage-reads'), { message: "Launch reads Claude's plan usage.", timeout: 30_000 }).toBe(true)
  const sessionsAtLaunch = sessions()
  const task = createSkillsTask(playhouse, 'Skills links', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  const globalSkill = (name: string) => byName(skillCatalog(playhouse, task.id).global)[name]
  await openTask(page, 'Skills links')
  await openSkillsPage(page)
  await jumpToSection(page, 'skills', 'global').catch(() => {})

  await expect(element('skill-row-global-agents')).toBeVisible({ timeout: 10_000 })
  await expectSkillOn(page, 'global-agents', 'A skill starts on.')
  await expect(element('skill-row-global-agents').getByRole('switch'), 'A row has no switch; its menu turns it on or off.').toHaveCount(0)
  await expect.poll(sessions, { message: "Opening the Skills page reads Claude Code's built-ins.", timeout: 20_000 }).toBeGreaterThan(sessionsAtLaunch)
  const sessionsBeforeToggle = sessions()
  await clickSkillMenuItem(page, 'global-agents', 'skill-toggle-global-agents')
  await expectSkillOff(page, 'global-agents', 'Disable takes effect as soon as it is chosen.')
  await expect.poll(() => globalSkill('global-agents')?.enabled, { message: 'Turning a skill off is saved where a fresh CLI process reads it.', timeout: 10_000 }).toBe(false)
  await page.waitForTimeout(3_000)
  expect(sessions(), 'Turning a skill on disk off must not start a Claude Code session.').toBe(sessionsBeforeToggle)
  expect(existsSync(join(codexHome(playhouse), 'config.toml')), "Codex's config is not written.").toBe(false)
  expect(existsSync(join(skillsHome(playhouse), '.claude/settings.json')), "Claude's settings are not written.").toBe(false)
  await element('skills-back-button').click()
  await expect(element('skills-page')).toHaveCount(0)
  await openSkillsPage(page)
  await expect(element('skill-row-global-agents')).toBeVisible({ timeout: 10_000 })
  await expectSkillOff(page, 'global-agents', 'The off state survives reopening the Skills page.')
  await expect.poll(() => element('skill-row-global-agents').evaluate(row => {
    for (let node: Element | null = row; node; node = node.parentElement) if (Number(getComputedStyle(node).opacity) < 0.9) return true
    return false
  }), { message: 'A skill that is off shows grayed out.' }).toBe(true)
  await attachScreenshot(page, CASE, 'A skill turned off in the Global section, grayed out')
  // A grayed-out skill still responds: its menu opens, with Use disabled and Enable offered.
  await restPointerOffList(page)
  await element('skill-actions-global-agents').click()
  const disabledUse = element('skill-use-global-agents')
  await expect(disabledUse, 'A skill that is off still opens its menu.').toBeVisible({ timeout: 5_000 })
  await expect(disabledUse, "A skill that is off can't be used.").toHaveAttribute('data-disabled', /.*/)
  await expect(page.getByRole('menuitem', { name: 'Enable', exact: true }), 'A skill that is off offers Enable.').toBeVisible()
  await attachScreenshot(page, CASE, 'The menu of a skill that is off: Use disabled, Enable offered')
  await page.keyboard.press('Escape')
  await expect(disabledUse).toHaveCount(0, { timeout: 5_000 })
  await expect(element('skills-page'), 'Escape closes the menu, not the page.').toBeVisible()
  const sessionsBeforeTurningOn = sessions()
  await clickSkillMenuItem(page, 'global-agents', 'skill-toggle-global-agents')
  await expectSkillOn(page, 'global-agents', 'Enable takes effect at once.')
  await expect.poll(() => globalSkill('global-agents')?.enabled, { timeout: 10_000 }).toBe(true)
  await page.waitForTimeout(3_000)
  expect(sessions(), 'Turning a skill on disk back on must not start a Claude Code session.').toBe(sessionsBeforeTurningOn)

  // An outside link: an absolute symlink in Claude's global skills folder.
  await clickSkillMenuItem(page, 'global-agents', 'skill-link-global-agents')
  await expect(element('confirm-link-skill')).toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('alertdialog')).toContainText('Make global-agents available outside Playhouse?')
  await attachScreenshot(page, CASE, 'Make available outside Playhouse confirmation')
  await clickDialogButton(page, 'confirm-link-skill')
  const link = join(claudeSkills, 'global-agents')
  await expect.poll(() => isLink(link), { timeout: 10_000 }).toBe(true)
  await revealHint(page, 'skill-hint-global-agents', 'skill-row-global-agents')
  await expect(element('skill-linked-global-agents'), "A linked skill's hint shows Linked.").toBeVisible({ timeout: 10_000 })
  expect(realPath(readlinkSync(link))).toBe(realPath(join(skillsHome(playhouse), '.agents/skills/global-agents')))
  await attachScreenshot(page, CASE, 'A global skill linked for use outside Playhouse')

  await clickSkillMenuItem(page, 'blocked', 'skill-link-blocked')
  await clickDialogButton(page, 'confirm-link-skill')
  await expect(element('skills-error'), 'A link onto an existing file shows an error.').toBeVisible({ timeout: 10_000 })
  await expect(element('skills-error'), 'The error names the existing file.').toContainText('already exists')
  await attachScreenshot(page, CASE, 'A blocked outside link shows its error')
  expect(readFileSync(join(claudeSkills, 'blocked'), 'utf8')).toBe('Not a skill, just a file in the way.\n')
  cliFails(playhouse, 1, 'already_exists', 'skills', 'link', '--task', task.id, '--skill', 'global:blocked')

  // A repository link is relative, so it can be committed.
  await restPointerOffList(page)
  await jumpToSection(page, 'skills', 'repo').catch(() => {})
  await clickSkillMenuItem(page, 'repo-agents', 'skill-link-repo-agents')
  await expect(page.getByRole('alertdialog'), 'A repository link says it can be committed.').toContainText('Commit it to share it with teammates.')
  await clickDialogButton(page, 'confirm-link-skill')
  const repoLink = join(worktree, '.claude/skills/repo-agents')
  await expect.poll(() => isLink(repoLink), { timeout: 10_000 }).toBe(true)
  await revealHint(page, 'skill-hint-repo-agents', 'skill-row-repo-agents')
  await expect(element('skill-linked-repo-agents')).toBeVisible({ timeout: 10_000 })
  expect(readlinkSync(repoLink), 'A repository link is relative, so it can be committed.').toBe('../../.agents/skills/repo-agents')

  await clickSkillMenuItem(page, 'global-agents', 'skill-unlink-global-agents')
  await expect.poll(() => isLink(link), { timeout: 10_000 }).toBe(false)
  await revealHint(page, 'skill-hint-global-agents', 'skill-row-global-agents')
  await expect(element('skill-linked-global-agents'), 'The hint no longer shows Linked.').toHaveCount(0, { timeout: 10_000 })
  expect(existsSync(link), 'Removing the outside link deletes only the symlink.').toBe(false)
  expect(existsSync(join(skillsHome(playhouse), '.agents/skills/global-agents/SKILL.md'))).toBe(true)
  cliFails(playhouse, 2, 'invalid_argument', 'skills', 'unlink', '--task', task.id, '--skill', 'global:global-agents')
})

// case-contract: test_skills_select_many_and_delete_together | Pressing and holding a skill row starts selecting skills, with no separate Select button: each editable row shows a checkbox that a click toggles, built-in skills show none and cannot be selected, and the header shows how many are selected with Fix, Delete, and Done. Deleting the selection after one confirmation removes every selected skill folder, repository and global alike, from disk, leaves unselected skills in place, forgets a deleted skill's off state, and ends selecting. A batch that includes a read-only or unknown skill deletes nothing and fails with invalid_argument or not_found.
test('test_skills_select_many_and_delete_together', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const CASE = 'test_skills_select_many_and_delete_together'
  const repository = makeSkillRepository(playhouse, 'skills-select-repo', {
    '.agents/skills/repo-one/SKILL.md': skillManifest('repo-one', 'First repository skill'),
    '.agents/skills/repo-keep/SKILL.md': skillManifest('repo-keep', 'Stays after the bulk delete')
  })
  const globalFolder = join(skillsHome(playhouse), '.agents/skills')
  for (const name of ['global-one', 'global-two']) writeSkill(globalFolder, name, `Global skill ${name}`)
  writeSkill(join(codexHome(playhouse), 'skills/.system'), 'codex-system-skill', 'Bundled with Codex')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-skills-select')
  const task = createSkillsTask(playhouse, 'Skills select', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  playhouse.cli('skills', 'disable', '--task', task.id, '--skill', 'global:global-two')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const element = (id: string) => page.getByTestId(id)
  await openTask(page, 'Skills select')
  await openSkillsPage(page)

  // There is no Select button: a press and hold is how selecting starts, and Done leaves it.
  await expect(element('new-skill-button')).toBeVisible({ timeout: 5_000 })
  await expect(element('skills-select-button'), 'The header has no Select button.').toHaveCount(0)
  await restPointerOffList(page)
  await element('skill-actions-repo-one').click()
  await expect(page.getByRole('menuitem', { name: 'Delete…' }), 'The actions menu should open.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('menuitem', { name: 'Select', exact: true }), 'The actions menu has no Select item.').toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(page.locator('.ph-ctl-menu')).toHaveCount(0)
  await pressAndHold(page, 'repo-one')
  await expect(element('skill-select-repo-one'), 'Selecting shows a checkbox on each row.').toBeVisible({ timeout: 5_000 })
  await expect(element('skill-editor-panel'), 'A press and hold selects rather than opening the editor.').toHaveCount(0)
  await element('skills-selection-done').click()
  await expect(element('skill-select-repo-one'), 'Done stops selecting.').toHaveCount(0, { timeout: 5_000 })
  await expect(element('skill-actions-repo-one'), 'Rows show their controls again.').toBeVisible()

  await pressAndHold(page, 'repo-one')
  await expect(selectionCount(page), 'Pressing and holding a skill starts selecting.').toBeVisible({ timeout: 5_000 })
  const selectedColor = await element('skill-row-repo-one').evaluate(row => getComputedStyle(row).backgroundColor)
  expect(selectedColor).not.toBe(await element('skill-row-repo-keep').evaluate(row => getComputedStyle(row).backgroundColor))
  expect(selectedColor).not.toBe('rgba(0, 0, 0, 0)')
  await expect(selectionCount(page), 'The pressed skill is selected.').toHaveText('1 selected')
  await expect(element('skill-select-repo-one'), "The pressed skill's checkbox is checked.").toHaveAttribute('aria-label', 'Selected')
  await expect(element('skill-select-repo-keep')).toHaveAttribute('aria-label', 'Not selected')
  await expect(element('skill-actions-repo-one'), "Selecting hides a row's own controls.").toHaveCount(0)
  await expect(element('skills-fix-selected'), 'The selection offers Fix.').toBeVisible()
  await expect(element('skills-delete-selected'), 'The selection offers Delete.').toBeVisible()
  const card = (await element('skills-page').boundingBox())!
  const count = (await selectionCount(page).boundingBox())!, done = (await element('skills-selection-done').boundingBox())!
  expect(count.x, "The selection's row fits the narrow card.").toBeGreaterThanOrEqual(card.x)
  expect(done.x + done.width, "The selection's row fits the narrow card.").toBeLessThanOrEqual(card.x + card.width)
  await attachElementScreenshot(element('skills-page'), CASE, 'Selecting in the narrow Skills modal')
  await element('skill-text-global-one').click()
  await element('skill-text-global-two').click()
  await expect(selectionCount(page), 'A click selects a skill, across sections.').toHaveText('3 selected', { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Several skills selected for one action')
  await jumpToSection(page, 'skills', 'builtin')
  await expect(element('skill-row-codex-system-skill')).toBeVisible({ timeout: 10_000 })
  await expect(element('skill-select-codex-system-skill'), 'A built-in skill shows no checkbox.').toHaveCount(0)
  await element('skill-text-codex-system-skill').click()
  await expect(selectionCount(page), 'A built-in skill cannot be selected.').toHaveText('3 selected')
  await element('skill-text-global-two').click()
  await expect(selectionCount(page), 'Clicking a selected skill deselects it.').toHaveText('2 selected', { timeout: 5_000 })
  await expect(element('skill-select-global-two')).toHaveAttribute('aria-label', 'Not selected')
  await element('skill-text-global-two').click()
  await expect(selectionCount(page)).toHaveText('3 selected', { timeout: 5_000 })

  cliFails(playhouse, 2, 'invalid_argument', 'skills', 'delete', '--task', task.id, '--skill', 'global:global-one', '--skill', 'builtin:codex:codex-system-skill')
  cliFails(playhouse, 3, 'not_found', 'skills', 'delete', '--task', task.id, '--skill', 'global:global-one', '--skill', 'global:no-such-skill')
  expect(existsSync(join(globalFolder, 'global-one')), 'A rejected batch deletes nothing.').toBe(true)

  await element('skills-delete-selected').click()
  await expect(element('confirm-delete-skill')).toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('alertdialog'), 'One confirmation names how many skills go.').toContainText('Delete 3 skills?')
  await attachScreenshot(page, CASE, 'Delete several skills confirmation')
  await clickDialogButton(page, 'confirm-delete-skill')
  await expect(element('skill-row-global-one'), 'Deleted skills leave the page.').toHaveCount(0, { timeout: 10_000 })
  await expect(element('skill-row-global-two')).toHaveCount(0)
  await expect(element('new-skill-button'), 'Deleting the selection ends selecting.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Global section after deleting several skills')
  expect(existsSync(join(globalFolder, 'global-one'))).toBe(false)
  expect(existsSync(join(globalFolder, 'global-two'))).toBe(false)
  expect(existsSync(join(worktree, '.agents/skills/repo-one')), 'A repository skill in the selection is deleted from the worktree.').toBe(false)
  expect(existsSync(join(worktree, '.agents/skills/repo-keep/SKILL.md')), 'Unselected skills stay.').toBe(true)
  await expect(element('skill-row-repo-keep')).toBeVisible({ timeout: 5_000 })
  await expect(element('skill-row-repo-one')).toHaveCount(0)
  const fresh = skillCatalog(playhouse, task.id)
  expect(fresh.global).toHaveLength(0)
  expect(Object.keys(byName(fresh.repositories[0]?.skills)).sort()).toEqual(['repo-keep'])
  writeSkill(globalFolder, 'global-two', 'Recreated with the same name')
  expect(byName(skillCatalog(playhouse, task.id).global)['global-two']?.enabled, 'Deleting a skill forgets that it was turned off.').toBe(true)
})

// case-contract: test_skills_fix_with_agent_starts_task_for_repo_and_global_skills | A conflicting or invalid skill offers a Fix button on its row (and in the selection bar while selecting), and several selected skills can be fixed in one task. Fixing creates a task, on the source task's provider, whose saved prompt teaches the agent the skill format and lists each skill with its problem: repository skills by repository-relative path, to be fixed in the new task's own worktree of the source repository and committed and pushed like any code change, and global skills by absolute path, to be fixed in place with nothing to commit; the global skill folders are opened to the agent as context folders, and fixing only global skills needs no repository. The view switches to the new task's conversation, which sends that prompt as its own composer draft, leaving the composer empty and no unsent draft behind, so the turn runs in the new task's worktree with the global folders reachable. A skill with no problem, a built-in skill, an unknown skill, and a request without a task are rejected without opening a task.
test('test_skills_fix_with_agent_starts_task_for_repo_and_global_skills', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(400_000)
  const CASE = 'test_skills_fix_with_agent_starts_task_for_repo_and_global_skills'
  const repository = makeSkillRepository(playhouse, 'skills-fix-repo', {
    '.agents/skills/repo-dup/SKILL.md': skillManifest('repo-dup', 'The agents copy'),
    '.claude/skills/repo-dup/SKILL.md': skillManifest('repo-dup', 'A different Claude copy'),
    '.agents/skills/repo-ok/SKILL.md': skillManifest('repo-ok', 'Nothing to fix')
  })
  writeSkill(join(skillsHome(playhouse), '.agents/skills'), 'global-dup', 'The global agents copy')
  writeSkill(join(skillsHome(playhouse), '.claude/skills'), 'global-dup', 'The global Claude copy')
  const broken = join(skillsHome(playhouse), '.agents/skills/global-broken')
  mkdirSync(broken, { recursive: true })
  writeFileSync(join(broken, 'SKILL.md'), 'No frontmatter here.\n')
  writeSkill(join(codexHome(playhouse), 'skills/.system'), 'codex-system-skill', 'Bundled with Codex')
  const executable = playhouse.claudeFixture('claude-fixture-skills-fix')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const turns = () => playhouse.claudeTurns(executable).filter(turn => turn.userText) as ({ userText: string; arguments: string[]; cwd?: string })[]
  const source = createSkillsTask(playhouse, 'Skills fix source', [repository], 'claude')
  const sourceWorktree = source.repositoryWorktrees[0].worktreePath as string
  const sourceRepository = source.repositoryWorktrees[0].repositoryPath as string
  const tasksBefore = boardTasks(playhouse).length
  cliFails(playhouse, 2, 'invalid_argument', 'skills', 'fix', '--task', source.id, '--skill', `repo:${sourceRepository}#repo-ok`)
  cliFails(playhouse, 2, 'invalid_argument', 'skills', 'fix', '--task', source.id, '--skill', 'builtin:codex:codex-system-skill')
  cliFails(playhouse, 3, 'not_found', 'skills', 'fix', '--task', source.id, '--skill', 'global:no-such-skill')
  cliFails(playhouse, 2, 'invalid_argument', 'skills', 'fix', '--skill', 'global:global-dup')
  expect(boardTasks(playhouse).length, 'A rejected fix opens no task.').toBe(tasksBefore)

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const element = (id: string) => page.getByTestId(id)
  await openTask(page, 'Skills fix source')
  await openSkillsPage(page)
  await expect(element('skill-fix-repo-dup'), 'A conflicting skill offers Fix with Agent.').toBeVisible({ timeout: 10_000 })
  await expect(element('skill-fix-repo-ok'), 'A skill without a problem has nothing to fix.').toHaveCount(0)
  await expect(element('skill-fix-global-dup')).toBeVisible({ timeout: 5_000 })
  await expect(element('skill-fix-global-broken'), 'An invalid skill offers Fix with Agent too.').toBeVisible()
  await expectRowActions(page, 'skill', 'global-dup')
  await attachScreenshot(page, CASE, 'Conflicting and invalid skills offer Fix with Agent')

  // One skill, from its row: a global skill is fixed in place, with no repository.
  await restPointerOffList(page)
  await element('skill-fix-global-dup').click()
  await expect(element('skills-page'), 'Fixing closes the Skills page.').toHaveCount(0, { timeout: 10_000 })
  await expect(element('task-view-title'), "The view switches to the fixing task's conversation.").toHaveText('Fix skill global-dup', { timeout: 15_000 })
  const single = boardTasks(playhouse).find(task => task.title === 'Fix skill global-dup')!
  expect(single, 'Fix opens a task.').toBeTruthy()
  expect(single.repositoryWorktrees ?? [], 'Fixing only global skills needs no repository.').toHaveLength(0)
  await expect.poll(() => turns().some(turn => turn.userText.includes('`global-dup`')), { message: 'The fixing task sends its prompt as soon as it opens.', timeout: 20_000 }).toBe(true)
  expect(single.savedPrompt as string).not.toContain('commit and push')

  // Several skills, selected across sections, fixed in one task.
  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'Skills fix source')
  await openSkillsPage(page)
  await expect(element('skill-row-repo-dup')).toBeVisible({ timeout: 10_000 })
  await pressAndHold(page, 'repo-dup')
  await expect(selectionCount(page)).toHaveText('1 selected', { timeout: 5_000 })
  await element('skill-text-global-dup').click()
  await element('skill-text-global-broken').click()
  await expect(selectionCount(page)).toHaveText('3 selected', { timeout: 5_000 })
  await expect(element('skills-fix-selected'), 'The selection bar offers Fix.').toBeEnabled()
  await attachScreenshot(page, CASE, 'Several broken skills selected to fix in one task')
  if (process.platform === 'darwin') for (const action of ['fix-selected', 'delete-selected', 'selection-done']) {
    await expect(element('skills-' + action)).toHaveCSS('color', /rgb\(0, (122, 204|134, 227)\)/)
  }
  await element('skills-fix-selected').click()
  // The selection is sent in the gallery's order: repositories, then global skills by name.
  const title = 'Fix skills repo-dup, global-broken, global-dup'
  await expect(element('task-view-title'), "The view switches to the new task's conversation.").toHaveText(title, { timeout: 15_000 })
  const fixing = boardTasks(playhouse).find(task => task.title === title)!
  const prompt = fixing.savedPrompt as string
  expect(fixing.conversationProvider, "The fixing task uses the source task's provider.").toBe('claude')
  expect(prompt).toContain('commit and push')
  expect(prompt).toContain('`repo-dup` in skills-fix-repo: `.agents/skills/repo-dup`, `.claude/skills/repo-dup`')
  expect(prompt, "Repository paths are relative, so they point into the fixing task's worktree.").not.toContain(sourceWorktree)
  expect(prompt).toContain('not tracked by Git: fix them directly in place')
  expect(prompt).toContain('`global-broken`')
  expect(prompt).not.toContain('repo-ok')
  expect(new Set(((fixing.contextFolders as string[]) ?? []).map(realPath)), 'Global skill folders are opened to the agent.')
    .toEqual(new Set(['.agents/skills', '.claude/skills'].map(folder => realPath(join(skillsHome(playhouse), folder)))))
  await expect.poll(() => turns().some(turn => turn.userText === prompt), { message: 'The conversation sends the fixing prompt.', timeout: 20_000 }).toBe(true)
  await expect(page.locator('[data-testid^="user-message-"]').first(), "The prompt shows in the new task's conversation.").toBeVisible({ timeout: 10_000 })
  await expect.poll(() => element('message-composer').evaluate(element => (element.textContent ?? '').trim()), {
    message: 'The sent prompt leaves the composer, so it cannot be sent twice.', timeout: 10_000
  }).toBe('')
  await attachScreenshot(page, CASE, "The fixing task's conversation after Fix with Agent")
  const turn = turns().find(each => each.userText === prompt)!
  const started = playhouse.cli<Record<string, any>>('task', 'get', fixing.id)
  expect(started.hasUnsentDraft, 'The sent prompt leaves no unsent draft behind.').toBe(false)
  expect(turns().filter(each => each.userText === prompt), 'The fixing prompt is sent exactly once.').toHaveLength(1)
  const worktree = started.repositoryWorktrees?.[0]
  expect(playhouse.stored(worktree?.repositoryPath)).toBe(playhouse.stored(sourceRepository))
  expect(worktree?.isPending, "Starting the fix creates the task's own worktree.").toBe(false)
  expect(realPath(worktree.worktreePath)).not.toBe(realPath(sourceWorktree))
  expect(realPath(turn.cwd ?? ''), "The turn runs in the fixing task's worktree.").toBe(realPath(worktree.worktreePath))
  const directories = new Set(turn.arguments.flatMap((argument, index) => argument === '--add-dir' ? [realPath(turn.arguments[index + 1])] : []))
  for (const folder of ['.agents/skills', '.claude/skills']) {
    expect(directories.has(realPath(join(skillsHome(playhouse), folder))), `Claude Code can reach the global ${folder} folder.`).toBe(true)
  }
})
