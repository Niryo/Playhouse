import type { Locator, Page } from '@playwright/test'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, sizeWindow, test } from './support/playhouse'
import {
  byName, codexHome, createSkillsTask, jumpToSection, makeSkillRepository, modalFrames, openSkillsPage, realPath, replaceText, restPointerOffList, revealHint,
  skillCatalog, skillManifest, skillsHome, writeFile, writeSkill
} from './support/skills'
import { openTask } from './support/transcript'

/**
 * The Skills page's catalog (PlayhouseUITests+Cases26): the Skills button beside the terminal
 * button, the narrow modal card, the Repo, Global and Built-in sections with their anchors,
 * hints, provider icons, flags, search and collapsing, and the catalog the CLI reports.
 *
 * The page is Playhouse-owned: the window reads the catalog through the daemon's skills.list,
 * the same SkillCatalogManager the CLI runs, for every provider; Claude Code's built-ins come
 * from the Claude fixture's session.
 */

const CASE = 'test_skills_catalog_lists_repo_global_and_builtin_skills'

async function box(locator: Locator) {
  await expect(locator, `${locator} is shown.`).toBeVisible({ timeout: 5_000 })
  const value = await locator.boundingBox()
  expect(value, `${locator} is laid out.`).not.toBeNull()
  return value!
}

const cursor = (locator: Locator) => locator.evaluate(element => {
  // The control's own cursor, or the nearest one an ancestor sets.
  for (let node: Element | null = element; node; node = node.parentElement) {
    const value = getComputedStyle(node).cursor
    if (value !== 'auto') return value
  }
  return 'auto'
})

async function expectHint(page: Page, name: string) {
  return revealHint(page, `skill-hint-${name}`, `skill-row-${name}`)
}

// case-contract: test_skills_catalog_lists_repo_global_and_builtin_skills | The Skills page opens from the Skills button beside the terminal button at the bottom of the task sidebar (the composer has no Skills button there; with the sidebar collapsed, its rail keeps that one Skills button and it opens the page) as a modal card centered over the task, a narrow column 403 points wide and nearly as tall as the window, over a dimmed backdrop, and its close button returns to the conversation. Opened from the composer's Skills button in a standalone chat, which has no task sidebar, its backdrop covers the board beside the main sidebar, from the chat's leading edge to the window's, rather than only the chat, leaving the main sidebar uncovered, the card centers in that board, and closing it keeps the chat open. It lists, in one sectioned list whose Repo, Global and Built-in anchors scroll it to their sections, the task's repository skills per repository (from each worktree's .agents/skills and .claude/skills, keyed by the source repository), the user's global skills (~/.agents/skills, Claude's skills folder, and Codex's legacy skills folder), and built-in skills (Codex's bundled .system skills, claude.ai-synced skills, and Claude Code's built-ins read from a provider session), whose section starts collapsed until its header or anchor expands it. The header shows the Skills | Rules | MCP tabs after the page's icon. Every control on the page shows the pointing hand while the pointer rests on it, the ones AppKit draws included: the close button, the Skills | Rules | MCP tabs, the bordered New Skill button, the anchors, a section's header and a skill row that opens on click, which the rendered page marks with its pointer, while the page's title keeps the arrow. Each section's header has an info icon whose hover hint (not a tooltip) opens below it and explains the section. Each skill row shows only its name led by one icon for the agents that can use it (the Claude logo for Claude only, the Codex logo for Codex only, a green check for every agent, and an outlined check naming the agents for some, such as Codex and OpenCode, which Playhouse passes nothing and which uses only the skills, rules and MCP servers it finds itself in the task's working folder and home folder), on the name's line left of the name and without hovering, and its other details show in a hint left of the row while the pointer rests on it, which carries no provider icon: each user skill's row shows it usable by both Claude and Codex and its hint shows its description; a skill linked into both layouts is one Linked entry, two different skills with the same name in one repository are flagged right of the name as a conflict, a SKILL.md without valid frontmatter is flagged invalid and usable by neither provider, a repository without skills shows an empty state, and built-ins name only the provider they ship with. Reading a skill returns its SKILL.md, and an unknown skill is not_found. An empty .bucket marker file that claude.ai leaves beside a synced bucket folder is skipped, so it neither lists a skill nor fails the catalog.
test('test_skills_catalog_lists_repo_global_and_builtin_skills', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'skills-catalog-repo', {
    '.agents/skills/repo-agents/SKILL.md': skillManifest('repo-agents', 'Agents layout repository skill'),
    '.claude/skills/repo-claude/SKILL.md': skillManifest('repo-claude', 'Claude layout repository skill'),
    '.agents/skills/repo-shared/SKILL.md': skillManifest('repo-shared', 'Shared into both layouts by a link'),
    '.agents/skills/repo-dup/SKILL.md': skillManifest('repo-dup', 'The agents copy'),
    '.claude/skills/repo-dup/SKILL.md': skillManifest('repo-dup', 'A different Claude copy'),
    '.agents/skills/repo-broken/SKILL.md': 'This skill has no frontmatter.\n'
  }, { '.claude/skills/repo-shared': '../../.agents/skills/repo-shared' })
  const empty = makeSkillRepository(playhouse, 'skills-empty-repo', {})
  writeSkill(join(skillsHome(playhouse), '.agents/skills'), 'global-agents', 'Global agents skill')
  writeSkill(join(skillsHome(playhouse), '.claude/skills'), 'global-claude', 'Global Claude skill')
  writeSkill(join(codexHome(playhouse), 'skills'), 'codex-legacy', 'Codex legacy user skill')
  writeSkill(join(codexHome(playhouse), 'skills/.system'), 'codex-system-skill', 'Bundled with Codex')
  writeSkill(join(skillsHome(playhouse), '.claude/skills/synced/bucket-one'), 'synced-skill', 'Synced from claude.ai')
  writeFileSync(join(skillsHome(playhouse), '.claude/skills/synced/.bucket-one'), '')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-skills-catalog')
  const task = createSkillsTask(playhouse, 'Skills catalog', [repository, empty])
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const element = (id: string) => page.getByTestId(id)
  await sizeWindow(app, page, [1440, 900])
  await openTask(page, 'Skills catalog')

  // The Skills button shares the sidebar's bottom row with the terminal button; the composer has none.
  await expect(element('composer-attach-button'), 'The composer leads with its attach button.').toBeVisible({ timeout: 15_000 })
  const skillsButton = element('open-skills-button'), terminalButton = element('toggle-terminal-button')
  await expect(skillsButton, 'The task sidebar shows the Skills button.').toBeVisible({ timeout: 15_000 })
  await expect(terminalButton).toBeVisible()
  await expect(skillsButton, 'With a task sidebar, the composer has no Skills button of its own.').toHaveCount(1)
  const [skillsBox, terminalBox, composerBox] = [await box(skillsButton), await box(terminalButton), await box(element('message-composer'))]
  expect(Math.abs((skillsBox.y + skillsBox.height / 2) - (terminalBox.y + terminalBox.height / 2)), 'The Skills button shares the bottom row with the terminal button.').toBeLessThanOrEqual(2)
  expect(skillsBox.x + skillsBox.width, 'The Skills button sits just before the terminal button.').toBeLessThan(terminalBox.x + 1)
  expect(terminalBox.x - (skillsBox.x + skillsBox.width), 'The two buttons sit side by side.').toBeLessThan(12)
  expect(skillsBox.y, "The Skills button sits at the sidebar's bottom.").toBeGreaterThan(composerBox.y - 100)
  await attachElementScreenshot(element('sidebar-command-row'), CASE, 'The Skills button beside the terminal button')

  await openSkillsPage(page)
  const window = await page.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await expect.poll(async () => {
    const card = await box(element('skills-page'))
    return Math.abs(card.width - 403) < 2 && card.width < composerBox.width - 100 && Math.abs(card.x + card.width / 2 - window.width / 2) < 2
      && card.y > 0 && card.y + card.height < window.height - 20
  }, { message: 'The Skills page settles as a narrow modal card, centered over the task.' }).toBe(true)
  expect((await box(element('skills-page'))).height, 'The modal is nearly as tall as the window.').toBeGreaterThan(Math.min(760, window.height * 0.7))
  // assertSkillsModalLayout: the header's icon, tabs and close button, then the search beside New Skill, then the anchors.
  const [title, close, tabs, field, newButton, anchors, card] = await modalFrames(page, [
    'skills-title', 'skills-back-button', 'skills-kind-picker', 'skills-search', 'new-skill-button', 'skills-tab-picker', 'skills-page'
  ])
  const midY = (frame: { y: number; height: number }) => frame.y + frame.height / 2
  expect(Math.abs(midY(close) - midY(title)), 'The close button sits level with the icon in the header.').toBeLessThanOrEqual(4)
  expect(Math.abs(midY(tabs) - midY(title)), "The tabs sit in the header, beside its icon.").toBeLessThanOrEqual(4)
  expect(tabs.x, "The tabs follow the header's icon.").toBeGreaterThanOrEqual(title.x + title.width)
  expect(tabs.x + tabs.width, "The close button stays at the header's end.").toBeLessThanOrEqual(close.x)
  expect(field.y, 'The search row sits below the header.').toBeGreaterThanOrEqual(tabs.y + tabs.height)
  expect(Math.abs(midY(field) - midY(newButton)), 'The search and its New button share one row.').toBeLessThanOrEqual(8)
  expect(title.x, "The header's icon stays inside the card.").toBeGreaterThanOrEqual(card.x)
  expect(close.x + close.width, 'The close button stays inside the card.').toBeLessThanOrEqual(card.x + card.width + 1)
  expect(field.x - card.x, "The search starts at its row's start.").toBeLessThan(60)
  expect(newButton.x - (field.x + field.width), 'The search reaches its New button.').toBeLessThan(24)
  expect(field.width, 'The search fills its row.').toBeGreaterThan(card.width * 0.4)
  expect(newButton.x + newButton.width, 'The New button fits inside the card.').toBeLessThanOrEqual(card.x + card.width)
  expect(anchors.y, 'The anchors sit on their own row below the search.').toBeGreaterThanOrEqual(field.y + field.height)

  await expect(element('skills-repo-section-skills-catalog-repo')).toBeVisible({ timeout: 10_000 })
  // Every control shows the pointing hand; the page's title keeps the arrow.
  for (const [id, name] of [['skills-back-button', 'The close button'], ['skills-kind-picker-rules', 'The Skills | Rules | MCP tabs'],
    ['new-skill-button', 'The bordered New Skill button'], ['skills-anchor-repo', 'The Repo anchor'], ['skills-collapse-repo', "The Repo section's header"],
    ['skill-text-repo-agents', 'A skill row that opens on click']]) {
    expect(await cursor(element(id)), `${name} should show the pointing hand.`).toBe('pointer')
  }
  expect(await cursor(element('skills-title')), "The page's title keeps the arrow.").not.toBe('pointer')
  await restPointerOffList(page)
  await attachElementScreenshot(element('skills-page'), CASE, 'The narrow 403-point Skills modal')
  await expect(element('skills-repo-section-skills-empty-repo')).toBeVisible()
  await expect(element('skills-empty-skills-empty-repo'), 'A repository without skills shows an empty state.').toBeVisible()
  for (const name of ['repo-agents', 'repo-claude', 'repo-shared']) {
    await expect(element(`skill-row-${name}`), `${name} should be listed.`).toBeVisible({ timeout: 5_000 })
    await expect(element('skills-group-repo').getByTestId(`skill-row-${name}`), `${name} is under Repo.`).toHaveCount(1)
  }
  await expect(element('skill-description-repo-agents'), 'A row shows only its name until the pointer rests on it.').toHaveCount(0)
  const both = element('skill-row-repo-agents').getByTestId('skill-provider-repo-agents-both')
  await expect(both, 'A skill both agents can use shows one green icon on its row without the hint.').toBeVisible()
  await expect(both).toHaveAttribute('aria-label', 'Claude, Codex and OpenCode')
  await expect(element('skill-row-repo-agents').locator('[data-testid="skill-provider-repo-agents-claude"], [data-testid="skill-provider-repo-agents-codex"]'),
    'No separate Claude or Codex label.').toHaveCount(0)
  const [icon, nameBox] = [await box(both), await box(element('skill-name-repo-agents'))]
  expect(icon.x + icon.width, 'The icon leads the name.').toBeLessThan(nameBox.x)
  expect(Math.abs(midY(icon) - midY(nameBox)), "The icon shares the name's line.").toBeLessThan(4)
  expect(icon.width, 'The provider icon is small.').toBeLessThan(16)
  await expect(element('skills-collapse-builtin'), 'Built-in starts collapsed.').toHaveAttribute('data-accessibility-value', 'Collapsed')
  await expect(element('skill-row-codex-system-skill'), 'A collapsed section hides its skills.').toHaveCount(0)
  await expect(element('skills-collapse-repo')).toHaveAttribute('data-accessibility-value', 'Expanded')
  await restPointerOffList(page)
  await attachScreenshot(page, CASE, 'Skills modal lists every section in one compact list')

  // Each section's info icon explains it in a hover hint below the icon, not a tooltip.
  await expect(element('skills-intro-repo-hint'), 'The Repo intro stays hidden until the pointer rests on its icon.').toHaveCount(0)
  await expect(element('skills-intro-repo'), 'The info icon carries no tooltip.').not.toHaveAttribute('title', /.+/)
  const introHint = await revealHint(page, 'skills-intro-repo-hint', 'skills-intro-repo')
  await expect(introHint, 'The hint explains the Repo section.').toHaveText(/^Skills in the task's repositories/)
  expect((await box(introHint)).y, 'The hint opens below the icon.').toBeGreaterThan((await box(element('skills-intro-repo'))).y + (await box(element('skills-intro-repo'))).height - 1)
  await attachScreenshot(page, CASE, "Resting on Repo's info icon shows its intro")
  await element('skills-title').hover()
  await expect(introHint, 'The intro closes when the pointer leaves its icon.').toHaveCount(0, { timeout: 3_000 })
  const hints = page.locator('[data-testid^="skill-hint-"]')
  for (const name of ['repo-agents', 'repo-claude', 'repo-shared']) {
    await expectHint(page, name)
    await expect(hints, `One hint at a time: resting on ${name} closes the last row's hint.`).toHaveCount(1, { timeout: 3_000 })
    await expect(element(`skill-row-${name}`).getByTestId(`skill-provider-${name}-both`), `${name} should be usable by Claude and Codex.`).toHaveCount(1)
    await expect(element(`skill-hint-${name}`).locator('[data-testid^="skill-provider-"]'), `${name}'s agents show on its row, not in its hint.`).toHaveCount(0)
    if (name === 'repo-shared') await expect(element('skill-linked-repo-shared'), 'A skill linked into both layouts is one Linked entry.').toBeVisible()
  }
  await expect(element('skill-hint-repo-agents'), "Earlier rows' hints closed when the pointer moved on.").toHaveCount(0)
  await expect(element('skill-hint-repo-claude')).toHaveCount(0)
  const [sharedHint, sharedRow] = [await box(element('skill-hint-repo-shared')), await box(element('skill-row-repo-shared'))]
  expect(sharedHint.x + sharedHint.width, 'The hint shows left of the row.').toBeLessThan(sharedRow.x + sharedRow.width / 2)
  await attachScreenshot(page, CASE, 'Moving to another row swaps the hint')
  await expectHint(page, 'repo-agents')
  await expect(element('skill-description-repo-agents')).toHaveText('Agents layout repository skill')
  await expect(element('skill-text-repo-agents'), "The description is also the row's accessibility hint.").toHaveAttribute('aria-description', 'Agents layout repository skill')
  await expect(element('skill-linked-repo-agents')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'Resting on a skill shows its details in a hint')
  await attachElementScreenshot(element('skill-hint-repo-agents'), CASE, "The repo-agents skill's hint")
  await element('skills-title').hover()
  await expect(element('skill-hint-repo-agents'), 'The hint closes when the pointer leaves its row.').toHaveCount(0, { timeout: 3_000 })
  await expect(element('skill-row-repo-shared'), 'A skill in both layouts is listed once.').toHaveCount(1)
  await expect(element('skill-conflict-repo-dup'), 'Two different skills with one name are a conflict.').toBeVisible()
  const [dupIcon, dupName, dupFlag] = await Promise.all(['skill-provider-repo-dup-both', 'skill-name-repo-dup', 'skill-conflict-repo-dup'].map(id => box(element(id))))
  expect(dupIcon.x + dupIcon.width, "The provider icon leads a conflicting skill's name.").toBeLessThan(dupName.x)
  expect(dupFlag.x, 'Its warning stays right of the name.').toBeGreaterThan(dupName.x + dupName.width)
  await expect(element('skill-invalid-repo-broken'), 'A SKILL.md without frontmatter is invalid.').toBeVisible()
  // A broken skill's row carries the most controls: its warning, Fix and menu, and still fits the card.
  for (const name of ['repo-dup', 'repo-broken']) {
    const [pageBox, rowBox, label] = [await box(element('skills-page')), await box(element(`skill-row-${name}`)), await box(element(`skill-name-${name}`))]
    expect(rowBox.x, `skill-row-${name} starts inside the card.`).toBeGreaterThanOrEqual(pageBox.x - 1)
    expect(rowBox.x + rowBox.width, `skill-row-${name} ends inside the card.`).toBeLessThanOrEqual(pageBox.x + pageBox.width + 1)
    expect(label.x, `${name} shows inside its row.`).toBeGreaterThanOrEqual(rowBox.x - 1)
    expect(label.width, `${name} keeps room to show in the narrow card.`).toBeGreaterThan(40)
  }
  await expectHint(page, 'repo-broken')
  await expect(element('skill-location-repo-broken')).toBeVisible()
  await expect(element('skill-row-repo-broken').locator('[data-testid^="skill-provider-"]'),
    'An invalid skill is usable by neither provider, so it shows no provider icon.').toHaveCount(0)

  const search = element('skills-search')
  await replaceText(page, search, 'layout repository')
  await expect(element('skill-row-repo-shared'), "Search hides skills that don't match.").toHaveCount(0, { timeout: 5_000 })
  await expect(element('skill-row-repo-agents'), 'Search keeps skills whose description matches.').toBeVisible()
  await expect(element('skill-row-repo-claude')).toBeVisible()
  await replaceText(page, search, 'no-skill-matches-this')
  await expect(element('skills-empty-skills-catalog-repo'), 'A search with no match shows its empty state.').toHaveText('No matching skills.', { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Skills search with no matching skill')
  await replaceText(page, search, '')
  await expect(element('skill-row-repo-shared'), 'Clearing the search shows every skill again.').toBeVisible({ timeout: 5_000 })

  // Global sits near the list's end; a shorter window makes the list overflow so its anchor scrolls.
  const fullListHeight = (await box(element('skills-list'))).height
  await sizeWindow(app, page, [1440, 640])
  await expect.poll(async () => (await box(element('skills-list'))).height, { message: 'Shortening the window should shorten the skills list.' })
    .toBeLessThan(fullListHeight - 120)
  await restPointerOffList(page)
  await jumpToSection(page, 'skills', 'global')
  await expect(element('skill-row-repo-agents'), 'Jumping keeps the other sections in the list.').toHaveCount(1)
  for (const name of ['global-agents', 'global-claude', 'codex-legacy']) {
    await expect(element('skills-group-global').getByTestId(`skill-row-${name}`), `${name} is under Global.`).toHaveCount(1, { timeout: 5_000 })
    await expectHint(page, name)
    if (name === 'codex-legacy') {
      await expect(element('skill-row-codex-legacy').getByTestId('skill-provider-codex-legacy-claude-codex'), "A Codex-folder skill isn't OpenCode's.")
        .toHaveAttribute('aria-label', 'Claude and Codex')
      await expect(element('skill-location-codex-legacy'), "The hint says why OpenCode doesn't use it.").toContainText("Not on OpenCode: it doesn't read Codex's skill folder")
      await attachElementScreenshot(element('skill-hint-codex-legacy'), CASE, "A Codex-folder skill is Claude's and Codex's only")
    } else {
      await expect(element(`skill-row-${name}`).getByTestId(`skill-provider-${name}-both`), `OpenCode reads ${name} itself, so every agent uses it.`).toHaveCount(1)
    }
  }
  await expect(element('skills-group-global').getByTestId('skill-row-synced-skill'), "claude.ai's synced skills are built-in, not global.").toHaveCount(0)
  await attachScreenshot(page, CASE, 'The Global anchor scrolls to the Global section')

  await restPointerOffList(page)
  await jumpToSection(page, 'skills', 'builtin')
  await expect(element('skill-row-codex-system-skill'), 'The Built-in anchor expands the collapsed section.').toBeVisible({ timeout: 5_000 })
  await expect(element('skills-collapse-builtin')).toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect(element('skills-group-builtin').getByTestId('skill-row-codex-system-skill')).toHaveCount(1)
  await expect(element('skills-group-global').getByTestId('skill-row-global-agents'), 'Jumping keeps the Global section in the list.').toHaveCount(1)
  expect(await hints.count(), 'Scrolling to a section never leaves stacked hints behind.').toBeLessThanOrEqual(1)
  await expectHint(page, 'codex-system-skill')
  await expect(element('skill-row-codex-system-skill').getByTestId('skill-provider-codex-system-skill-codex'), 'A Codex-only skill shows the Codex logo.')
    .toHaveAttribute('aria-label', 'Codex only')
  await expect(element('skill-provider-codex-system-skill-both'), 'A built-in names only the provider it ships with.').toHaveCount(0)
  await expectHint(page, 'synced-skill')
  await expect(element('skill-row-synced-skill').getByTestId('skill-provider-synced-skill-claude'), 'A Claude-only skill shows the Claude logo.')
    .toHaveAttribute('aria-label', 'Claude only')
  await expect(element('skill-row-simplify'), "Claude Code's built-ins load from its own session.").toBeVisible({ timeout: 20_000 })
  await expectHint(page, 'simplify')
  await expect(element('skill-row-simplify').getByTestId('skill-provider-simplify-claude')).toHaveCount(1)
  await attachScreenshot(page, CASE, 'The Built-in section')
  await restPointerOffList(page)
  const collapseBuiltin = element('skills-collapse-builtin')
  await collapseBuiltin.click()
  await expect(element('skill-row-simplify'), "Built-in's header collapses it again.").toHaveCount(0, { timeout: 5_000 })
  await expect(collapseBuiltin).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await collapseBuiltin.click()
  await expect(element('skill-row-simplify'), "Built-in's header expands it.").toBeVisible({ timeout: 5_000 })
  await jumpToSection(page, 'skills', 'builtin')
  await jumpToSection(page, 'skills', 'repo')

  // The catalog the CLI reports.
  const catalog = skillCatalog(playhouse, task.id, true)
  const sections = catalog.repositories as Record<string, any>[]
  expect(sections.map(section => section.name)).toEqual(['skills-catalog-repo', 'skills-empty-repo'])
  expect(playhouse.stored(sections[0].repositoryPath), 'Repository skills are keyed by the source repository.').toBe(playhouse.stored(repository))
  expect(realPath(sections[0].rootPath), 'Skills are read from the task worktree.').not.toBe(realPath(repository))
  const repoSkills = byName(sections[0].skills)
  expect(repoSkills['repo-dup']?.conflict).toBe(true)
  expect(repoSkills['repo-shared']?.availableOutsidePlayhouse).toBe(true)
  expect(repoSkills['repo-broken']?.providers).toEqual([])
  expect(byName(catalog.builtin).simplify?.providers).toEqual(['claude'])
  const detail = playhouse.cli<Record<string, any>>('skills', 'get', '--task', task.id, '--skill', `repo:${sections[0].repositoryPath}#repo-agents`)
  expect(detail.content).toBe(skillManifest('repo-agents', 'Agents layout repository skill'))
  const missing = playhouse.cliFailure('skills', 'get', '--task', task.id, '--skill', 'global:no-such-skill')
  expect(missing.status).toBe(3)
  expect(missing.code).toBe('not_found')

  await element('skills-back-button').click()
  await expect(element('skills-page'), 'Close returns to the conversation.').toHaveCount(0, { timeout: 5_000 })
  await expect(element('message-composer')).toBeVisible({ timeout: 5_000 })

  // With the task sidebar collapsed, its rail keeps the Skills button.
  await element('hide-task-sidebar-button').click()
  const rail = element('task-sidebar-collapsed')
  await expect(rail, 'The task sidebar collapses to a rail.').toBeVisible({ timeout: 5_000 })
  await expect(rail.getByTestId('open-skills-button'), 'The collapsed rail keeps the Skills button.').toBeVisible({ timeout: 5_000 })
  await expect(element('open-skills-button'), "The rail's Skills button is the only one.").toHaveCount(1)
  await attachElementScreenshot(rail, CASE, 'The Skills button on the collapsed sidebar rail')
  await openSkillsPage(page)
  // Escape is the close button's shortcut.
  await page.keyboard.press('Escape')
  await expect(element('skills-page'), 'Close (Esc) returns to the conversation.').toHaveCount(0, { timeout: 5_000 })
  await element('show-task-sidebar-button').click()
  await expect(element('hide-task-sidebar-button'), 'The sidebar opens again.').toBeVisible({ timeout: 5_000 })

  await element('back-to-board-button').click()
  await element('chat-sidebar-button').click()
  const chat = element('chat-sidebar')
  await chat.getByTestId('open-skills-button').click()
  const modal = element('skills-page')
  await expect(modal).toBeVisible()
  const boardWidth = await page.evaluate(() => innerWidth)
  const left = (await chat.boundingBox())!.x
  await expect.poll(async () => {
    const box = (await modal.boundingBox())!
    return Math.abs(box.x + box.width / 2 - (left + boardWidth) / 2)
  }).toBeLessThan(2)
  await attachScreenshot(page, CASE, 'Skills above standalone chat and board')
  const resize = element('chat-sidebar-resize-handle')
  await expect(resize).toHaveCount(0)
  expect(Math.abs((await modal.boundingBox())!.width - 403)).toBeLessThanOrEqual(1)
  const backdrop = modal.locator('..')
  const backdropBox = (await backdrop.boundingBox())!
  expect(backdropBox.x).toBeCloseTo(left, 0)
  expect(backdropBox.x + backdropBox.width).toBeCloseTo(boardWidth, 0)
  await expect(backdrop).not.toHaveCSS('background-color', 'rgba(0, 0, 0, 0)')
  await page.keyboard.press('Escape')
  await expect(modal).toHaveCount(0)
  await expect(resize).toBeVisible()
  await expect(chat.getByTestId('message-composer')).toBeVisible()
})
