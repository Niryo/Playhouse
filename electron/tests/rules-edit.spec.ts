import { existsSync, lstatSync, readFileSync, readlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  choosePopUp, clickRuleMenuItem, expectToggle, hintDetail, isListed, openPanel, openRuleActions, openRulesPage, repoRuleID, rowBadge, rowProviders,
  ruleCatalog, rulesByID, rulesClaudeConfig, rulesManaged, ruleToggle
} from './support/rules'
import { clickDialogButton, codexHome, createSkillsTask, jumpToSection, makeSkillRepository, realPath, skillsHome, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * Creating, editing, deleting, turning off and linking rules (PlayhouseUITests+Cases28). Every
 * change goes through the daemon's RuleCatalogManager, which writes the same files whichever
 * provider the task uses, so one representative task covers both agents; each change is read
 * back from disk and from a fresh CLI process.
 */

const read = (path: string) => readFileSync(path, 'utf8')
const isLink = (path: string) => { try { return lstatSync(path).isSymbolicLink() } catch { return false } }

const MANAGE = 'test_rules_create_update_and_delete_on_disk'

// case-contract: test_rules_create_update_and_delete_on_disk | New Rule writes the shared AGENTS.md (the chosen task worktree's, or ~/.agents/AGENTS.md for a global rule) or, given a name, a topic file in .claude/rules (the worktree's, or Claude's global rules folder) whose paths frontmatter lists the globs given; empty instructions, an invalid name, globs without a name, the managed scope, and an existing file are rejected with nothing written, and the source checkout is left alone. Clicking a rule opens its editor on the whole file with a Markdown preview, and saving writes the file exactly as typed; empty instructions and a rules-folder file whose frontmatter never closes are rejected while keeping the file. The managed CLAUDE.md opens read-only without Save and can be neither edited nor deleted. Deleting a rule removes its file from disk, and every change is visible to a fresh CLI process and on the page.
test('test_rules_create_update_and_delete_on_disk', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const repository = makeSkillRepository(playhouse, 'rules-manage-repo', {})
  writeFile(join(rulesManaged(playhouse), 'CLAUDE.md'), '# Company policy\n')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-rules-manage')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Rules manage', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  const sharedFile = join(skillsHome(playhouse), '.agents/AGENTS.md')
  await openTask(page, 'Rules manage')
  await openRulesPage(page)

  await openPanel(page, 'new-rule-panel', page.getByTestId('new-rule-button'))
  const panelBox = (await page.getByTestId('new-rule-panel').boundingBox())!, card = (await page.getByTestId('skills-page').boundingBox())!
  expect(panelBox.width, 'The New Rule panel fits the narrow modal.').toBeLessThanOrEqual(card.width + 1)
  await page.getByTestId('new-rule-create').click()
  await expect(page.getByTestId('new-rule-error'), 'Empty instructions are rejected in the panel.').toBeVisible({ timeout: 5_000 })
  expect(existsSync(sharedFile), 'A rejected rule writes nothing.').toBe(false)
  await attachScreenshot(page, MANAGE, 'New Rule rejects empty instructions')
  await expect(page.getByTestId('new-rule-body')).toHaveCSS('resize', 'none')
  expect((await page.getByTestId('new-rule-body').boundingBox())!.width).toBeGreaterThan((await page.getByTestId('new-rule-panel').boundingBox())!.width * 0.75)
  await page.getByTestId('new-rule-body').fill('Answer briefly.')
  await page.getByTestId('new-rule-create').click()
  await expect(page.getByTestId('new-rule-panel'), 'Creating closes the panel.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('rule-row-~/.agents/AGENTS.md'), 'The new global rule shows on the Global tab.').toBeVisible({ timeout: 10_000 })
  expect(read(sharedFile), 'A global rule is ~/.agents/AGENTS.md.').toBe('Answer briefly.\n')

  await page.getByTestId('rules-search').fill('no-rule-matches-this')
  await expect(page.getByTestId('rule-row-~/.agents/AGENTS.md')).toHaveCount(0, { timeout: 5_000 })
  await openPanel(page, 'new-rule-panel', page.getByTestId('new-rule-button'))
  await choosePopUp(page, 'new-rule-scope', 'rules-manage-repo')
  await expect(page.getByTestId('new-rule-name'), 'Shared instructions need no name.').toHaveCount(0)
  await page.getByTestId('new-rule-body').fill('Run the linter.')
  await page.getByTestId('new-rule-create').click()
  await expect(page.getByTestId('new-rule-panel')).toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('rule-row-rules-manage-repo:AGENTS.md'),
    'The repository\'s AGENTS.md shows on the Repo tab: creating a rule clears a search that would hide it.').toBeVisible({ timeout: 10_000 })
  expect(read(join(worktree, 'AGENTS.md')), "Shared instructions in a repository are its worktree's AGENTS.md.").toBe('Run the linter.\n')

  await openPanel(page, 'new-rule-panel', page.getByTestId('new-rule-button'))
  await page.getByTestId('new-rule-form-topic').click()
  await choosePopUp(page, 'new-rule-scope', 'rules-manage-repo')
  await page.getByTestId('new-rule-name').fill('api-style')
  await page.getByTestId('new-rule-paths').fill('src/**/*.ts, lib/**')
  await page.getByTestId('new-rule-body').fill('Validate every input.')
  await expect(page.getByTestId('new-rule-target')).toHaveText("Saved as the repository's .claude/rules; Playhouse shares it with Codex.")
  await attachScreenshot(page, MANAGE, 'New Rule panel for a path-scoped topic rule')
  await page.getByTestId('new-rule-create').click()
  await expect(page.getByTestId('new-rule-panel')).toHaveCount(0, { timeout: 10_000 })
  const topicKey = 'rules-manage-repo:.claude/rules/api-style.md'
  await expect(page.getByTestId(`rule-row-${topicKey}`), 'The topic rule shows in the Repo section.').toBeVisible({ timeout: 10_000 })
  expect(await isListed(page, `rule-row-${topicKey}`, 'rules-group-repo')).toBe(true)
  await expect(await hintDetail(page, `rule-paths-${topicKey}`)).toHaveText('src/**/*.ts, lib/**')
  await attachScreenshot(page, MANAGE, 'A new path-scoped topic rule shows its globs')
  const topicFile = join(worktree, '.claude/rules/api-style.md')
  expect(read(topicFile)).toBe('---\npaths:\n  - "src/**/*.ts"\n  - "lib/**"\n---\n\nValidate every input.\n')
  expect(existsSync(join(repository, '.claude')), 'The source checkout is left alone.').toBe(false)

  await openPanel(page, 'new-rule-panel', page.getByTestId('new-rule-button'))
  await page.getByTestId('new-rule-form-topic').click()
  await page.getByTestId('new-rule-name').fill('global-topic')
  await page.getByTestId('new-rule-body').fill('Global topic.')
  await page.getByTestId('new-rule-create').click()
  await expect(page.getByTestId('new-rule-panel')).toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('rule-row-~/.claude/rules/global-topic.md'), 'A global topic rule shows in the Global section.').toBeVisible({ timeout: 10_000 })
  expect(await isListed(page, 'rule-row-~/.claude/rules/global-topic.md', 'rules-group-global')).toBe(true)
  expect(read(join(rulesClaudeConfig(playhouse), 'rules/global-topic.md')), "A named global rule goes in Claude's rules folder.").toBe('Global topic.\n')
  await hintDetail(page, 'rule-summary-~/.claude/rules/global-topic.md').catch(() => {})
  await expect(page.getByTestId('rule-paths-~/.claude/rules/global-topic.md'), 'A topic rule without globs always loads.').toHaveCount(0)
  await jumpToSection(page, 'rules', 'repo')
  for (const args of [
    ['--scope', 'repo', '--root', repository, '--name', 'Bad Name', '--body', 'Text.'],
    ['--scope', 'repo', '--root', repository, '--path', 'src/**', '--body', 'Scoped without a name.'],
    ['--scope', 'managed', '--body', 'Not allowed.']
  ]) {
    const failure = playhouse.cliFailure('rules', 'create', '--task', task.id, ...args)
    expect([failure.status, failure.code], `rules create ${args.join(' ')} is rejected.`).toEqual([2, 'invalid_argument'])
  }
  const again = playhouse.cliFailure('rules', 'create', '--task', task.id, '--scope', 'global', '--body', 'Again.')
  expect([again.status, again.code]).toEqual([1, 'already_exists'])
  expect(read(sharedFile), 'An existing rule file is left alone.').toBe('Answer briefly.\n')

  await jumpToSection(page, 'rules', 'global')
  await openPanel(page, 'rule-editor-panel', page.getByTestId('rule-row-~/.agents/AGENTS.md').getByText('~/.agents/AGENTS.md'))
  const editor = page.getByTestId('rule-editor')
  await expect(editor, 'The editor opens the whole file.').toHaveValue('Answer briefly.\n')
  await editor.fill('  \n')
  await page.getByTestId('rule-editor-save').click()
  await expect(page.getByTestId('rule-editor-error'), 'Empty instructions are rejected in the editor.').toBeVisible({ timeout: 5_000 })
  expect(read(sharedFile), 'A rejected edit keeps the file.').toBe('Answer briefly.\n')
  const edited = '# Personal rules\n\n- Answer briefly.\n- Cite files.\n'
  await editor.fill(edited)
  await page.getByTestId('rule-editor-tab-picker-preview').click()
  await expect(page.getByTestId('rule-editor-preview').getByText('Personal rules'), 'The preview renders the heading.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, MANAGE, 'Rule editor previews the edited Markdown')
  await page.getByTestId('rule-editor-save').click()
  await expect(page.getByTestId('rule-editor-panel'), 'Saving closes the editor.').toHaveCount(0, { timeout: 10_000 })
  expect(read(sharedFile), 'Saving writes the file exactly as typed.').toBe(edited)
  await expect(await hintDetail(page, 'rule-summary-~/.agents/AGENTS.md')).toHaveText('Personal rules', { timeout: 10_000 })
  const unclosed = join(playhouse.dataDirectory, 'rule-unclosed.md')
  writeFileSync(unclosed, '---\npaths:\n  - src/**\nNo closing line.\n')
  const rejected = playhouse.cliFailure('rules', 'update', '--task', task.id, '--rule', repoRuleID(playhouse, repository, '.claude/rules/api-style.md'), '--content-file', unclosed)
  expect([rejected.status, rejected.code]).toEqual([2, 'invalid_argument'])
  expect(read(topicFile), 'A rejected edit keeps the file.').toContain('Validate every input.')

  await jumpToSection(page, 'rules', 'managed')
  const managedRow = page.getByTestId('rule-row-managed:claude/CLAUDE.md')
  await expect(managedRow).toBeVisible({ timeout: 5_000 })
  await openPanel(page, 'rule-editor-panel', managedRow.getByTestId('rule-name-managed:claude/CLAUDE.md'))
  await expect(page.getByTestId('rule-editor-save'), 'The managed CLAUDE.md opens read-only, without Save.').toHaveCount(0)
  const managedEditor = page.getByTestId('rule-editor')
  await managedEditor.click()
  await page.keyboard.type('Typed into a read-only file.')
  await expect(managedEditor, "The managed CLAUDE.md can't be edited.").toHaveValue('# Company policy\n')
  await expect(page.getByTestId('rule-editor-panel').getByText('Your organization manages this file, so it is read-only.')).toBeVisible()
  const pathBox = (await page.getByTestId('rule-editor-location').boundingBox())!
  const tabBox = (await page.getByTestId('rule-editor-tab-picker').boundingBox())!
  expect(pathBox.x + pathBox.width).toBeLessThanOrEqual(tabBox.x)
  expect(await page.getByTestId('rule-editor-location').evaluate(path => path.scrollWidth <= path.clientWidth)).toBe(true)
  const documentBox = (await page.getByTestId('rule-editor').boundingBox())!
  const editorPanel = (await page.getByTestId('rule-editor-panel').boundingBox())!
  expect(documentBox.width).toBeGreaterThan(editorPanel.width * 0.75)
  expect(documentBox.height).toBeGreaterThan(editorPanel.height * 0.45)
  // A managed path can occupy many lines. Measure unused space below its last line.
  const gap = documentBox.y - Math.max(pathBox.y + pathBox.height, tabBox.y + tabBox.height)
  expect(gap).toBeGreaterThanOrEqual(0)
  expect(gap).toBeLessThanOrEqual(32)
  expect(await page.getByTestId('rule-editor').evaluate(area => getComputedStyle(area.parentElement!).boxShadow)).toContain('inset')
  await attachScreenshot(page, MANAGE, 'The managed CLAUDE.md opens read-only')
  await page.getByTestId('rule-editor-cancel').click()
  await expect(page.getByTestId('rule-editor-panel')).toHaveCount(0, { timeout: 5_000 })
  const managedKey = 'managed:claude/CLAUDE.md'
  const menu = await openRuleActions(page, managedKey)
  await expect(menu.getByText('Delete…'), 'The managed CLAUDE.md offers no Delete.').toHaveCount(0)
  await expect(page.getByTestId(`rule-delete-${managedKey}`)).toHaveCount(0)
  await expect(menu.getByText('Make Available Outside Playhouse…'), 'The managed CLAUDE.md offers no link.').toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0)
  await expect(page.getByTestId('skills-page'), "Escape closes only the menu.").toBeVisible()
  const managedDelete = playhouse.cliFailure('rules', 'delete', '--task', task.id, '--rule', managedKey)
  expect([managedDelete.status, managedDelete.code]).toEqual([2, 'invalid_argument'])
  expect(read(join(rulesManaged(playhouse), 'CLAUDE.md'))).toBe('# Company policy\n')

  await jumpToSection(page, 'rules', 'repo')
  await clickRuleMenuItem(page, topicKey, `rule-delete-${topicKey}`)
  await clickDialogButton(page, 'confirm-delete-rule')
  await expect(page.getByTestId(`rule-row-${topicKey}`), 'Deleting removes the rule from the page.').toHaveCount(0, { timeout: 10_000 })
  expect(existsSync(topicFile), 'Deleting removes the rule file from disk.').toBe(false)
  await expect(page.getByTestId('rule-row-rules-manage-repo:AGENTS.md'), 'Other rules stay.').toHaveCount(1)
  const fresh = rulesByID(ruleCatalog(playhouse, task.id))
  expect(fresh[repoRuleID(playhouse, repository, '.claude/rules/api-style.md')]).toBeUndefined()
  expect(fresh['global:agents/AGENTS.md']).toBeDefined()
})

const LINKS = 'test_rules_enable_state_and_outside_links_persist'

// case-contract: test_rules_enable_state_and_outside_links_persist | A lone AGENTS.md that both CLIs already read on their own shows Both CLIs rather than Linked, since nothing links to it. Turning a rule off is stored by Playhouse rather than in either provider's settings, survives fresh CLI processes and reopening the page, and can be turned back on; the managed CLAUDE.md can't be turned off. A turned-off rule Codex reads itself, such as the working repository's AGENTS.md, still lists Codex and the page says Codex still reads it, while a rule only Playhouse shares, such as ~/.agents/AGENTS.md, reaches neither agent. Making ~/.agents/AGENTS.md available outside Playhouse writes absolute symlinks as Codex's AGENTS.md and Claude's CLAUDE.md, after which it is one Linked rule read natively by both; a repository CLAUDE.md gets a relative AGENTS.md symlink beside it. An existing file at a link path is left untouched and the request fails with already_exists without writing any link, a rule Codex has no place for can't be linked, and removing the outside link deletes only the symlinks.
test('test_rules_enable_state_and_outside_links_persist', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const working = makeSkillRepository(playhouse, 'rules-link-repo', { 'AGENTS.md': '# Working rules\n' })
  const other = makeSkillRepository(playhouse, 'rules-link-claude-repo', { 'CLAUDE.md': '# Claude-only rules\n', '.claude/rules/topic.md': 'A topic rule.\n' })
  const sharedFile = join(skillsHome(playhouse), '.agents/AGENTS.md')
  writeFile(sharedFile, '# Personal rules\n')
  writeFile(join(rulesManaged(playhouse), 'CLAUDE.md'), '# Company policy\n')
  const claudeFile = join(rulesClaudeConfig(playhouse), 'CLAUDE.md')
  writeFile(claudeFile, 'Mine, in the way.\n')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-rules-link')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Rules links', [working, other])
  const otherWorktree = task.repositoryWorktrees.find(record => record.repositoryPath === playhouse.stored(other) || record.repositoryPath === other)!.worktreePath as string
  const rule = (id: string) => rulesByID(ruleCatalog(playhouse, task.id))[id]
  await openTask(page, 'Rules links')
  await openRulesPage(page)

  const agents = 'rules-link-repo:AGENTS.md'
  await expect(ruleToggle(page, agents)).toBeVisible({ timeout: 10_000 })
  await expect(await hintDetail(page, `rule-native-${agents}`), 'An AGENTS.md with no CLAUDE.md beside it is read by both CLIs on their own.').toBeVisible()
  await expect(page.getByTestId(`rule-linked-${agents}`), 'A file nothing links to is not shown as Linked.').toHaveCount(0)
  await expectToggle(page, agents, true, 'The rule starts on.')
  await ruleToggle(page, agents).click()
  await expectToggle(page, agents, false, 'The switch flips as soon as it is clicked.', 750)
  await expect.poll(() => rule(repoRuleID(playhouse, working, 'AGENTS.md'))?.enabled, { timeout: 10_000, message: 'Turning a rule off is saved where a fresh CLI process reads it.' }).toBe(false)
  await expect(await hintDetail(page, `rule-always-on-${agents}`), 'The page says Codex still reads the file itself.').toBeVisible({ timeout: 5_000 })
  expect(await rowProviders(page, agents), 'Turning it off stops Claude following it.').toEqual(['codex', 'opencode'])
  await expect(rowBadge(page, agents, 'codex-opencode'), 'Codex and OpenCode still read it themselves.').toHaveAttribute('aria-label', 'Codex and OpenCode')
  expect(existsSync(join(codexHome(playhouse), 'config.toml')), "Codex's config is not written.").toBe(false)
  expect(existsSync(join(rulesClaudeConfig(playhouse), 'settings.json')), "Claude's settings are not written.").toBe(false)
  await attachScreenshot(page, LINKS, 'A rule Codex reads itself, turned off')
  await page.getByTestId('skills-back-button').click()
  await openRulesPage(page)
  await expectToggle(page, agents, false, 'The off state survives reopening the page.')
  await ruleToggle(page, agents).click()
  await expect.poll(() => rule(repoRuleID(playhouse, working, 'AGENTS.md'))?.enabled, { timeout: 10_000 }).toBe(true)

  await jumpToSection(page, 'rules', 'global')
  const shared = '~/.agents/AGENTS.md'
  await expect(ruleToggle(page, shared)).toBeVisible({ timeout: 5_000 })
  await ruleToggle(page, shared).click()
  await expect.poll(() => rowProviders(page, shared), { timeout: 10_000, message: 'A rule only Playhouse shares reaches neither agent once off.' }).toEqual([])
  await hintDetail(page, `rule-location-${shared}`)
  await expect(page.getByTestId(`rule-always-on-${shared}`)).toHaveCount(0)
  await ruleToggle(page, shared).click()
  await expect.poll(() => rowProviders(page, shared), { timeout: 10_000 }).toContain('codex')
  const managedOff = playhouse.cliFailure('rules', 'disable', '--task', task.id, '--rule', 'managed:claude/CLAUDE.md')
  expect([managedOff.status, managedOff.code], "The managed CLAUDE.md can't be turned off.").toEqual([2, 'invalid_argument'])

  await clickRuleMenuItem(page, shared, `rule-link-${shared}`)
  await clickDialogButton(page, 'confirm-link-rule')
  await expect(page.getByTestId('rules-error'), 'A link onto an existing file shows an error.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('rules-error')).toContainText('already exists')
  await attachScreenshot(page, LINKS, 'A blocked outside link shows its error')
  expect(read(claudeFile), 'An existing file is left untouched.').toBe('Mine, in the way.\n')
  const codexLink = join(codexHome(playhouse), 'AGENTS.md')
  expect(existsSync(codexLink) || isLink(codexLink), 'A blocked link writes no link at all.').toBe(false)
  playhouse.cli('rules', 'delete', '--task', task.id, '--rule', 'global:claude/CLAUDE.md')

  await clickRuleMenuItem(page, shared, `rule-link-${shared}`)
  await clickDialogButton(page, 'confirm-link-rule')
  await expect(await hintDetail(page, `rule-linked-${shared}`), 'A linked rule shows as Linked.').toBeVisible({ timeout: 10_000 })
  for (const link of [codexLink, claudeFile]) {
    const destination = readlinkSync(link)
    expect(destination.startsWith('/'), 'A global link is absolute.').toBe(true)
    expect(realPath(destination)).toBe(realPath(sharedFile))
  }
  await expect(page.getByTestId('rules-group-global').locator('[data-testid^="rule-row-"]'), 'The linked files are one rule in the Global section.').toHaveCount(1)
  await expect(page.getByTestId(`rule-shared-${shared}`),
    "Every agent reads the linked rule itself (OpenCode reads Claude Code's global CLAUDE.md link), so Playhouse shares it with none.").toHaveCount(0)
  await attachScreenshot(page, LINKS, '~/.agents/AGENTS.md linked for both CLIs')

  await jumpToSection(page, 'rules', 'repo')
  const otherClaude = 'rules-link-claude-repo:CLAUDE.md'
  await clickRuleMenuItem(page, otherClaude, `rule-link-${otherClaude}`)
  await clickDialogButton(page, 'confirm-link-rule')
  await expect(await hintDetail(page, `rule-linked-${otherClaude}`)).toBeVisible({ timeout: 10_000 })
  expect(readlinkSync(join(otherWorktree, 'AGENTS.md')), 'A repository link is relative, so it can be committed.').toBe('CLAUDE.md')
  await attachScreenshot(page, LINKS, 'A repository CLAUDE.md linked as AGENTS.md')
  const topic = 'rules-link-claude-repo:.claude/rules/topic.md'
  const menu = await openRuleActions(page, topic)
  await expect(menu.getByText('Make Available Outside Playhouse…'), 'A rule Codex has no place for offers no link.').toHaveCount(0)
  await expect(page.getByTestId(`rule-link-${topic}`)).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0)
  expect(existsSync(join(otherWorktree, '.agents')), 'No link is written for it.').toBe(false)
  const topicLink = playhouse.cliFailure('rules', 'link', '--task', task.id, '--rule', repoRuleID(playhouse, other, '.claude/rules/topic.md'))
  expect([topicLink.status, topicLink.code]).toEqual([2, 'invalid_argument'])

  await jumpToSection(page, 'rules', 'global')
  await clickRuleMenuItem(page, shared, `rule-unlink-${shared}`)
  await expect.poll(async () => { await hintDetail(page, `rule-location-${shared}`); return page.getByTestId(`rule-linked-${shared}`).count() }, { timeout: 10_000 }).toBe(0)
  expect(isLink(codexLink), 'Removing the outside link deletes the symlinks.').toBe(false)
  expect(isLink(claudeFile)).toBe(false)
  expect(read(sharedFile), 'The rule itself stays.').toBe('# Personal rules\n')
  const unlinkAgain = playhouse.cliFailure('rules', 'unlink', '--task', task.id, '--rule', 'global:agents/AGENTS.md')
  expect([unlinkAgain.status, unlinkAgain.code]).toEqual([2, 'invalid_argument'])
})
