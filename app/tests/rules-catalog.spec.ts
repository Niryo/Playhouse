import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  assertModalLayout, assertRowFitsModal, hintDetail, isListed, openRulesPage, repoRuleID, revealRuleHint, rowBadge, rowProviders, ruleCatalog,
  rulesByID, rulesClaudeConfig, rulesManaged
} from './support/rules'
import { codexHome, createSkillsTask, jumpToSection, makeSkillRepository, restPointerOffList, skillsHome, writeFile } from './support/skills'
import { openTask } from './support/transcript'

/**
 * The Rules tab's catalog (PlayhouseUITests+Cases28): each task repository's instruction files,
 * the user's global rules and the managed CLAUDE.md, in one sectioned list whose rows show only
 * their name and agents, with the details in a hover hint. The catalog is Playhouse-owned: the
 * daemon's RuleCatalogManager reads the files for every provider alike.
 */

const CASE = 'test_rules_catalog_lists_repo_global_and_managed_rules'

// case-contract: test_rules_catalog_lists_repo_global_and_managed_rules | The Skills page, titled Skills, Rules & MCP, switches to its Rules list with a Skills | Rules | MCP picker. Rules lists, in one sectioned list whose Repo, Global and Managed anchors scroll it to their sections, each task repository's instruction files from its worktree (AGENTS.override.md, AGENTS.md, CLAUDE.md, .claude/CLAUDE.md, CLAUDE.local.md, and every .md file under .claude/rules, keyed by the source repository and the file's path), the user's global rules (~/.agents/AGENTS.md, Codex's AGENTS.md, and Claude's CLAUDE.md and rules folder), and the organization's managed CLAUDE.md. Each rule row shows only its name led by one icon for the agents that follow it (the Claude logo for Claude only, the Codex logo for Codex only, a green check for every agent, and an outlined check naming the agents for some, such as Codex and OpenCode, which Playhouse passes nothing and which uses only the skills, rules and MCP servers it finds itself in the task's working folder and home folder), without hovering, and its other details show in a hint while the pointer rests on it, which carries no provider icon: each rule names the agents that follow it in Playhouse sessions and the ones that read it natively: a repository AGENTS.md beside a CLAUDE.md is followed by both but read natively only by Codex, ~/.agents/AGENTS.md is read natively by neither yet shared with both, a CLAUDE.md symlinked to AGENTS.md is one Linked rule read natively by both, AGENTS.override.md is Codex's own and leaves the AGENTS.md beside it to Claude, a .claude/rules file shows its paths globs, the managed CLAUDE.md is Claude's only and read-only, and an @import of a missing file is flagged as a problem. A repository without rules shows an empty state. Reading a rule returns its file exactly, and an unknown rule is not_found.
test('test_rules_catalog_lists_repo_global_and_managed_rules', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const working = makeSkillRepository(playhouse, 'rules-catalog-repo', {
    'AGENTS.md': '# Repository conventions\nUse tabs.\n',
    'CLAUDE.md': '# Claude notes\n@docs/missing.md\n',
    '.claude/CLAUDE.md': 'Claude folder notes.\n',
    'CLAUDE.local.md': 'My sandbox URL.\n',
    '.claude/rules/api.md': '---\npaths:\n  - "src/api/**"\n---\n\n# API rules\nValidate input.\n',
    '.claude/rules/style/naming.md': 'Name things plainly.\n'
  })
  const linked = makeSkillRepository(playhouse, 'rules-linked-repo', { 'AGENTS.md': '# Linked rules\nShared by both.\n' }, { 'CLAUDE.md': 'AGENTS.md' })
  const override = makeSkillRepository(playhouse, 'rules-override-repo', { 'AGENTS.md': '# Team rules\n', 'AGENTS.override.md': '# Codex override\n' })
  const empty = makeSkillRepository(playhouse, 'rules-empty-repo', {})
  writeFile(join(skillsHome(playhouse), '.agents/AGENTS.md'), '# Personal rules\nBe brief.\n')
  writeFile(join(codexHome(playhouse), 'AGENTS.md'), '# Codex home rules\n')
  writeFile(join(rulesClaudeConfig(playhouse), 'CLAUDE.md'), '# Claude home rules\n')
  writeFile(join(rulesClaudeConfig(playhouse), 'rules/global-style.md'), 'Prefer small functions.\n')
  writeFile(join(rulesManaged(playhouse), 'CLAUDE.md'), '# Company policy\n')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-rules-catalog')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Rules catalog', [working, linked, override, empty])
  await openTask(page, 'Rules catalog')
  await openRulesPage(page)

  for (const name of ['rules-catalog-repo', 'rules-linked-repo', 'rules-override-repo', 'rules-empty-repo']) {
    await expect(page.getByTestId(`rules-repo-section-${name}`), `${name} has a section.`).toBeVisible({ timeout: 10_000 })
  }
  await expect(page.getByTestId('rules-empty-rules-empty-repo'), 'A repository without rules shows an empty state.').toBeVisible()
  for (const name of ['AGENTS.md', 'CLAUDE.md', '.claude/CLAUDE.md', 'CLAUDE.local.md', '.claude/rules/api.md', '.claude/rules/style/naming.md']) {
    await expect(page.getByTestId(`rule-row-rules-catalog-repo:${name}`), `${name} is listed.`).toHaveCount(1)
  }
  const agents = 'rules-catalog-repo:AGENTS.md'
  for (const detail of [`rule-summary-${agents}`, `rule-shared-${agents}`, 'rule-paths-rules-catalog-repo:.claude/rules/api.md']) {
    await expect(page.getByTestId(detail), `A rule row shows only its name and agents until the pointer rests on it (${detail}).`).toHaveCount(0)
  }
  await expect(page.getByText('Repository conventions'), "The rule's summary waits for its hint.").toHaveCount(0)
  expect(await rowProviders(page, agents), "Both agents follow the repository's AGENTS.md, marked on its row.").toEqual(['claude', 'codex', 'opencode'])
  const hint = await revealRuleHint(page, agents)
  await expect(hint.locator('[data-testid^="rule-provider-"]'), 'The agents show on the row, not in the hint.').toHaveCount(0)
  await expect(await hintDetail(page, `rule-shared-${agents}`), 'Claude Code skips AGENTS.md beside a CLAUDE.md on its own, so Playhouse shares it.')
    .toHaveText('Playhouse shares it with Claude.')
  await expect(await hintDetail(page, `rule-summary-${agents}`)).toHaveText('Repository conventions')
  await attachElementScreenshot(await revealRuleHint(page, agents), CASE, 'Resting on a rule shows its details in a hint')
  await expect(page.getByTestId('rule-problem-rules-catalog-repo:CLAUDE.md'), 'An import of a missing file is a problem.').toHaveCount(1)
  await expect(await hintDetail(page, 'rule-issue-rules-catalog-repo:CLAUDE.md')).toContainText('@docs/missing.md')
  await expect(await hintDetail(page, 'rule-paths-rules-catalog-repo:.claude/rules/api.md'), 'A .claude/rules file shows its paths globs.').toHaveText('src/api/**')
  await expect(await hintDetail(page, 'rule-linked-rules-linked-repo:AGENTS.md'), 'A CLAUDE.md symlinked to AGENTS.md is one Linked rule.').toBeVisible()
  await expect(page.getByTestId('rule-row-rules-linked-repo:CLAUDE.md'), 'The symlink is not listed separately.').toHaveCount(0)
  expect(await rowProviders(page, 'rules-override-repo:AGENTS.override.md'), "AGENTS.override.md is Codex's own.").toEqual(['codex'])
  await expect(rowBadge(page, 'rules-override-repo:AGENTS.override.md', 'codex'), 'A Codex-only rule shows the Codex logo.').toHaveAttribute('aria-label', 'Codex only')
  expect(await rowProviders(page, 'rules-override-repo:AGENTS.md'), "Codex reads the override instead of AGENTS.md, and OpenCode reads only the working folder's rules.")
    .toEqual(['claude'])
  await expect(rowBadge(page, 'rules-override-repo:AGENTS.md', 'claude')).toHaveAttribute('aria-label', 'Claude only')
  expect(await rowProviders(page, 'rules-catalog-repo:CLAUDE.md'), 'OpenCode reads AGENTS.md instead of the CLAUDE.md beside it.').toEqual(['claude', 'codex'])
  await expect(rowBadge(page, 'rules-catalog-repo:CLAUDE.md', 'claude-codex'), 'A rule some agents follow names them on an outlined check.')
    .toHaveAttribute('aria-label', 'Claude and Codex')
  await assertModalLayout(page, 'rules-search', 'new-rule-button', 'rules-tab-picker')
  // A broken rule's row carries the most controls: its icon, problem mark, Fix, switch and menu.
  await assertRowFitsModal(page, 'rule-row-rules-catalog-repo:CLAUDE.md', 'rule-name-rules-catalog-repo:CLAUDE.md')
  await assertRowFitsModal(page, `rule-row-${agents}`, `rule-name-${agents}`)
  await restPointerOffList(page)
  await expect(page.locator('[data-testid^="rule-hint-"]'), 'Leaving the list closes its hints.').toHaveCount(0, { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Rules list with each repository\'s rule files')
  await attachElementScreenshot(page.getByTestId('skills-page'), CASE, 'Rules rows led by one provider icon in the narrow modal')

  const search = page.getByTestId('rules-search')
  await search.fill('CONVENTIONS')
  await expect(page.getByTestId('rule-row-rules-catalog-repo:CLAUDE.md'), "Search hides rules that don't match.").toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId(`rule-row-${agents}`), 'Search keeps a rule whose summary matches, ignoring case.').toHaveCount(1)
  await expect(page.getByTestId('rules-empty-rules-linked-repo'), 'A repository with rules but no match shows its empty state.').toHaveText('No matching rules.')
  await expect(page.getByTestId('rules-empty-rules-empty-repo'), 'A repository without rules still says so while searching.').toHaveText('No rules in rules-empty-repo.')
  await attachScreenshot(page, CASE, 'Rules search keeps the matching rule')
  await search.fill('naming')
  await expect(page.getByTestId('rule-row-rules-catalog-repo:.claude/rules/style/naming.md'), "Search matches a rule's path.").toHaveCount(1, { timeout: 5_000 })
  await expect(page.getByTestId(`rule-row-${agents}`)).toHaveCount(0, { timeout: 5_000 })
  await search.fill('no-rule-matches-this')
  await expect(page.getByTestId('rules-empty-rules-catalog-repo'), 'A search with no match shows its empty state.').toHaveText('No matching rules.', { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Rules search with no matching rule')
  await search.fill('')
  await expect(page.getByTestId('rule-row-rules-catalog-repo:CLAUDE.md'), 'Clearing the search shows every rule again.').toHaveCount(1, { timeout: 5_000 })
  await expect(page.getByTestId('rules-empty-rules-linked-repo')).toHaveCount(0)

  await jumpToSection(page, 'rules', 'global')
  const shared = '~/.agents/AGENTS.md'
  await expect(page.getByTestId(`rule-row-${shared}`)).toBeVisible({ timeout: 5_000 })
  expect(await isListed(page, `rule-row-${shared}`, 'rules-group-global'), "The Global anchor's section lists the global rules.").toBe(true)
  expect(await isListed(page, `rule-row-${agents}`, 'rules-group-global'), 'Repository rules stay in the Repo section.').toBe(false)
  expect(await isListed(page, `rule-row-${agents}`, 'rules-group-repo'), 'Jumping keeps the Repo section in the list.').toBe(true)
  await search.fill('personal')
  await expect(page.getByTestId('rule-row-~/.claude/CLAUDE.md'), 'Search filters the Global section too.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId(`rule-row-${shared}`), 'The global rule whose summary matches stays.').toHaveCount(1)
  await search.fill('no-rule-matches-this')
  await expect(page.getByTestId('rules-empty-global'), 'A Global search with no match shows its empty state.').toHaveText('No matching rules.', { timeout: 5_000 })
  await search.fill('')
  await expect(page.getByTestId('rule-row-~/.claude/CLAUDE.md'), 'Clearing the search shows every global rule again.').toHaveCount(1, { timeout: 5_000 })
  await jumpToSection(page, 'rules', 'global')
  await expect(await hintDetail(page, `rule-shared-${shared}`), 'Neither CLI reads ~/.agents/AGENTS.md on its own, and Playhouse passes OpenCode nothing.')
    .toHaveText('Playhouse shares it with Claude and Codex.')
  for (const [name, providers] of [['~/.claude/CLAUDE.md', ['claude', 'codex', 'opencode']], ['~/.claude/rules/global-style.md', ['claude', 'codex']]] as const) {
    await expect(page.getByTestId(`rule-row-${name}`), `${name} is a global rule.`).toHaveCount(1)
    expect(await rowProviders(page, name), "OpenCode reads Claude Code's global CLAUDE.md itself, not its rules folder.").toEqual([...providers])
  }
  await expect(page.getByTestId('rule-row-global:codex/AGENTS.md'), "Codex's global AGENTS.md is listed.").toHaveCount(1)
  await expect(await hintDetail(page, 'rule-shared-global:codex/AGENTS.md')).toHaveText('Playhouse shares it with Claude.')
  await attachScreenshot(page, CASE, 'Rules Global section')

  // Back to the top first, so the Managed anchor has to move the list.
  await jumpToSection(page, 'rules', 'repo')
  await jumpToSection(page, 'rules', 'managed')
  const managedRow = page.getByTestId('rule-row-managed:claude/CLAUDE.md')
  await expect(managedRow, 'The managed CLAUDE.md is listed.').toBeVisible({ timeout: 5_000 })
  expect(await isListed(page, 'rule-row-managed:claude/CLAUDE.md', 'rules-group-managed'), 'The managed CLAUDE.md is in the Managed section.').toBe(true)
  expect(await isListed(page, `rule-row-${shared}`, 'rules-group-managed'), 'Global rules stay in their own section.').toBe(false)
  expect(await isListed(page, `rule-row-${shared}`, 'rules-group-global') && await isListed(page, `rule-row-${agents}`, 'rules-group-repo'), 'Every section stays in the list.').toBe(true)
  await expect(managedRow.locator('[data-testid^="rule-toggle-"]'), "The managed CLAUDE.md can't be turned off.").toHaveCount(0)
  expect(await rowProviders(page, 'managed:claude/CLAUDE.md'), "The managed CLAUDE.md is Claude's only.").toEqual(['claude'])
  await attachScreenshot(page, CASE, "Rules Managed section with the managed rule's hint")
  await attachElementScreenshot(await revealRuleHint(page, 'managed:claude/CLAUDE.md'), CASE, "The managed rule's hint")

  const byID = rulesByID(ruleCatalog(playhouse, task.id))
  expect(byID[repoRuleID(playhouse, working, 'AGENTS.md')]?.nativeProviders).toEqual(['codex', 'opencode'])
  expect(byID['global:agents/AGENTS.md']?.nativeProviders).toEqual([])
  expect(byID['global:agents/AGENTS.md']?.providers).toEqual(['claude', 'codex'])
  expect(byID[repoRuleID(playhouse, linked, 'AGENTS.md')]?.availableOutsidePlayhouse).toBe(true)
  expect(byID['managed:claude/CLAUDE.md']?.editable).toBe(false)
  const detail = playhouse.cli('rules', 'get', '--task', task.id, '--rule', repoRuleID(playhouse, working, 'AGENTS.md'))
  expect(detail.content, 'Reading a rule returns its file exactly.').toBe('# Repository conventions\nUse tabs.\n')
  const unknown = playhouse.cliFailure('rules', 'get', '--task', task.id, '--rule', 'global:no-such-rule')
  expect([unknown.status, unknown.code], 'An unknown rule is not_found.').toEqual([3, 'not_found'])

  await page.getByTestId('skills-back-button').click()
  await expect(page.getByTestId('skills-page'), 'Back returns to the conversation.').toHaveCount(0, { timeout: 5_000 })
})
