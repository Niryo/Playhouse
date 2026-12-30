import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  byName, clickDialogButton, clickSkillMenuItem, codexHome, createSkillsTask, jumpToSection, makeSkillRepository, openSkillsPage, replaceText,
  restPointerOffList, revealHint, skillCatalog, skillManifest, skillsHome, writeSkill
} from './support/skills'
import { openTask } from './support/transcript'

/**
 * Creating, editing, moving and deleting skills on disk (PlayhouseUITests+Cases26): the New Skill
 * and editor panels, their Preview tabs, Command-S, the actions menu's moves and Delete, and the
 * CLI's structured edits. Skill files are Playhouse-owned (SkillCatalogManager), the same for
 * every provider; the Claude fixture only supplies the built-ins' session.
 */

const CASE = 'test_skills_create_update_move_and_delete_on_disk'
const read = (path: string) => readFileSync(path, 'utf8')
const mod = process.platform === 'darwin' ? 'Meta' : 'Control'

// case-contract: test_skills_create_update_move_and_delete_on_disk | Creating a skill writes SKILL.md with name and description frontmatter into the open Agent Skills layout, ~/.agents/skills for a global skill or the chosen task worktree's .agents/skills for a repository skill; invalid names, a missing description, a duplicate name, and the built-in scope are rejected with nothing written. Editing saves the new SKILL.md exactly as written, keeping frontmatter Playhouse does not parse, and rejects a renamed or description-less frontmatter while keeping the file. Clicking a skill row opens the editor modal straight on its whole SKILL.md, frontmatter included, with no structured header form, and its Preview tab shows that Markdown rendered with the frontmatter as a table; saving there with Command-S (Ctrl+S on Linux), which the Save button's hover hint names, writes the edited file, a description-less edit is rejected in the editor while keeping the file, and after the editor closes the page still answers clicks. A structured CLI edit rewrites the header (reading a YAML list as one field), removes an emptied field, keeps frontmatter Playhouse does not edit, and rejects an unknown field or an empty description while keeping the file. Clicking a built-in skill with a folder opens it read-only, without Save. New Skill asks only for a name, a description, and instructions it can preview, and a header field given to the CLI's create is written into the new SKILL.md. Moving a skill between a repository and the global gallery moves its folder and rejects a move onto an existing name. Deleting removes the folder from disk, built-in skills are read-only, and every change is visible to a fresh CLI process and on the Skills page.
test('test_skills_create_update_move_and_delete_on_disk', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const repository = makeSkillRepository(playhouse, 'skills-manage-repo', {})
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-skills-manage')
  writeSkill(join(codexHome(playhouse), 'skills/.system'), 'codex-system-skill', 'Bundled with Codex')
  const task = createSkillsTask(playhouse, 'Skills manage', [repository])
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  const globalFolder = join(skillsHome(playhouse), '.agents/skills')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const element = (id: string) => page.getByTestId(id)
  const cliFails = (status: number, code: string, ...args: string[]) => {
    const failure = playhouse.cliFailure(...args)
    expect(failure.status, `${args.join(' ')} exits ${status}.`).toBe(status)
    expect(failure.code, `${args.join(' ')} is refused as ${code}.`).toBe(code)
  }
  await openTask(page, 'Skills manage')
  await openSkillsPage(page)

  // New Skill: an invalid name is refused in the panel and nothing is written.
  await element('new-skill-button').click()
  const name = element('new-skill-name')
  await expect(name, 'New Skill should open its sheet.').toBeVisible({ timeout: 5_000 })
  expect((await element('new-skill-panel').boundingBox())!.width, 'The New Skill panel fits the narrow modal.')
    .toBeLessThanOrEqual((await element('skills-page').boundingBox())!.width + 1)
  await replaceText(page, name, 'Release Notes')
  await replaceText(page, element('new-skill-description'), 'Draft release notes')
  await element('new-skill-create').click()
  await expect(element('new-skill-error'), 'An invalid name shows an error in the sheet.').toBeVisible({ timeout: 5_000 })
  expect(existsSync(globalFolder), 'A rejected skill writes nothing.').toBe(false)
  await attachScreenshot(page, CASE, 'New Skill sheet rejects an invalid name')
  await replaceText(page, name, 'release-notes')
  await expect(page.getByTestId('new-skill-body')).toHaveCSS('resize', 'none')
  expect((await page.getByTestId('new-skill-body').boundingBox())!.width).toBeGreaterThan((await page.getByTestId('new-skill-panel').boundingBox())!.width * 0.75)
  await replaceText(page, element('new-skill-body'), 'Summarize merged changes.')
  await element('new-skill-create').click()
  await expect(element('new-skill-name'), 'Creating closes the sheet.').toHaveCount(0, { timeout: 10_000 })
  await expect(element('skills-group-global').getByTestId('skill-row-release-notes'), 'The new skill shows in the Global section.').toBeVisible({ timeout: 10_000 })
  await expect(element('skills-group-global'), 'Creating a global skill leaves its Global section in view.').toBeInViewport()
  const manifest = join(globalFolder, 'release-notes/SKILL.md')
  const created = '---\nname: release-notes\ndescription: "Draft release notes"\n---\n\nSummarize merged changes.\n'
  expect(read(manifest)).toBe(created)
  cliFails(1, 'already_exists', 'skills', 'create', '--task', task.id, '--scope', 'global', '--name', 'release-notes', '--description', 'Again')
  cliFails(2, 'invalid_argument', 'skills', 'create', '--task', task.id, '--scope', 'global', '--name', 'release-notes')
  cliFails(2, 'invalid_argument', 'skills', 'create', '--task', task.id, '--scope', 'builtin', '--name', 'other', '--description', 'Built-in')

  // Clicking the row opens the whole SKILL.md, with an Edit | Preview picker and no structured form.
  const row = element('skill-text-release-notes')
  await restPointerOffList(page)
  await row.click()
  const editor = element('skill-editor')
  await expect(element('skill-editor-panel'), 'Clicking a skill opens its editor modal.').toBeVisible({ timeout: 5_000 })
  await expect(element('skill-editor-name'), "The editor is titled with the skill's name.").toHaveText('release-notes')
  await expect(editor, 'The editor opens the whole SKILL.md, frontmatter included.').toHaveValue(created)
  const documentBox = (await page.getByTestId('skill-editor').boundingBox())!
  const editorPanel = (await page.getByTestId('skill-editor-panel').boundingBox())!
  expect(documentBox.width).toBeGreaterThan(editorPanel.width * 0.75)
  expect(documentBox.height).toBeGreaterThan(editorPanel.height * 0.45)
  expect(documentBox.y - editorPanel.y).toBeLessThan(editorPanel.height * 0.35)
  expect(await page.getByTestId('skill-editor').evaluate(area => getComputedStyle(area.parentElement!).boxShadow)).toContain('inset')
  for (const structured of ['skill-editor-description', 'skill-editor-field-license', 'skill-editor-field-compatibility', 'skill-editor-field-allowed-tools']) {
    await expect(element(structured), `The editor has no structured header field ${structured}.`).toHaveCount(0)
  }
  await attachScreenshot(page, CASE, 'The skill editor opens SKILL.md for editing')
  await element('skill-editor-tab-picker-preview').click()
  const preview = element('skill-editor-preview')
  await expect(preview, 'The Preview tab shows the Markdown rendered.').toBeVisible({ timeout: 5_000 })
  await expect(editor, 'The Preview tab replaces the text editor.').toHaveCount(0)
  await expect(element('skill-editor-preview-frontmatter'), 'The preview shows the frontmatter as a table of its entries.').toContainText('release-notes')
  await expect(preview, 'The preview renders the instructions.').toContainText('Summarize merged changes.')
  await expect(preview, 'The preview does not show the raw frontmatter fences.').not.toContainText('---')
  await attachScreenshot(page, CASE, "The skill editor's Preview tab renders the Markdown")
  await element('skill-editor-tab-picker-edit').click()
  await expect(editor).toBeVisible({ timeout: 5_000 })
  await replaceText(page, editor, '---\nname: release-notes\n---\n\nNo description.\n')
  await element('skill-editor-save').click()
  await expect(element('skill-editor-error'), 'A description-less SKILL.md is rejected in the editor.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'The skill editor rejects a SKILL.md without a description')
  expect(read(manifest), 'A rejected edit keeps the file.').toBe(created)

  // Cancel discards the edit, and the page still answers clicks once the editor is gone.
  await element('skill-editor-cancel').click()
  await expect(element('skill-editor-panel'), 'Cancel closes the editor.').toHaveCount(0, { timeout: 5_000 })
  expect(read(manifest), 'Cancel discards the edit.').toBe(created)
  await row.click()
  await expect(element('skill-editor-panel'), 'A click on the skill row opens the editor again after it was closed.').toBeVisible({ timeout: 5_000 })
  await expect(editor, 'The reopened editor shows the file, not the discarded edit.').toHaveValue(created)
  const edited = '---\nname: release-notes\ndescription: Draft concise release notes\nmetadata:\n  owner: docs\n---\n\n# Release notes\n\n- Group changes by area.\n'
  await replaceText(page, editor, edited)
  await element('skill-editor-tab-picker-preview').click()
  await expect(element('skill-editor-preview').getByRole('heading', { name: 'Release notes' }), 'The preview renders a heading.').toBeVisible({ timeout: 5_000 })
  await expect(element('skill-editor-preview').getByRole('listitem'), 'The preview renders a list item.').toContainText('Group changes by area.')
  await attachScreenshot(page, CASE, 'Previewing an edited skill before saving')
  const saveKeys = process.platform === 'darwin' ? '⌘S' : 'Ctrl+S'
  await expect(element('skill-editor-save'), "The Save button's hover hint names Command-S.").toHaveAttribute('title', `Save SKILL.md (${saveKeys})`)
  await page.keyboard.press(`${mod}+KeyS`)
  await expect(element('skill-editor-panel'), 'Saving closes the editor.').toHaveCount(0, { timeout: 10_000 })
  await revealHint(page, 'skill-hint-release-notes', 'skill-row-release-notes')
  await expect(element('skill-description-release-notes'), 'The hint shows the saved description.').toHaveText('Draft concise release notes', { timeout: 10_000 })
  expect(read(manifest), 'Saving writes the file exactly as edited, keeping frontmatter Playhouse does not parse.').toBe(edited)
  const renamed = join(playhouse.dataDirectory, 'skill-edit-renamed.md')
  writeFileSync(renamed, skillManifest('other-name', 'Renamed'))
  cliFails(2, 'invalid_argument', 'skills', 'update', '--task', task.id, '--skill', 'global:release-notes', '--content-file', renamed)
  expect(read(manifest), 'A rejected edit keeps the file.').toBe(edited)

  // The CLI's structured edit still reads and rewrites the header fields.
  writeFileSync(manifest, '---\nname: release-notes\ndescription: Draft concise release notes\nallowed-tools:\n  - Read\n  - Bash\nmetadata:\n  owner: docs\n---\n\nGroup changes by area.\n')
  const parsed = playhouse.cli<Record<string, any>>('skills', 'get', '--task', task.id, '--skill', 'global:release-notes')
  expect(parsed.manifest?.fields, 'A YAML list reads as one field.').toEqual({ 'allowed-tools': 'Read, Bash' })
  playhouse.cli('skills', 'update', '--task', task.id, '--skill', 'global:release-notes', '--description', 'Draft release notes by area',
    '--field', 'license=MIT', '--field', 'allowed-tools=', '--body', 'List each change under its area.')
  expect(read(manifest), 'A structured edit rewrites the header, removes an emptied field, and keeps unknown keys.')
    .toBe('---\nname: release-notes\ndescription: "Draft release notes by area"\nlicense: "MIT"\nmetadata:\n  owner: docs\n---\n\nList each change under its area.\n')
  cliFails(2, 'invalid_argument', 'skills', 'update', '--task', task.id, '--skill', 'global:release-notes', '--field', 'model=opus')
  cliFails(2, 'invalid_argument', 'skills', 'update', '--task', task.id, '--skill', 'global:release-notes', '--description', '  ')
  expect(read(manifest), 'A rejected structured edit keeps the file.').toContain('List each change under its area.')
  playhouse.cli('skills', 'create', '--task', task.id, '--scope', 'global', '--name', 'fielded', '--description', 'Has header fields',
    '--field', 'compatibility=Needs git', '--body', 'Steps.')
  expect(read(join(globalFolder, 'fielded/SKILL.md')), "A header field given to the CLI's create is written into SKILL.md.")
    .toBe('---\nname: fielded\ndescription: "Has header fields"\ncompatibility: "Needs git"\n---\n\nSteps.\n')
  playhouse.cli('skills', 'delete', '--task', task.id, '--skill', 'global:fielded')
  expect(existsSync(join(globalFolder, 'fielded'))).toBe(false)
  await restPointerOffList(page)
  await row.click()
  await expect(element('skill-editor'), 'The editor shows a CLI edit as it is on disk.').toHaveValue(/license: "MIT"/, { timeout: 5_000 })
  await element('skill-editor-cancel').click()
  await expect(element('skill-editor-panel'), 'Cancel closes the reopened editor.').toHaveCount(0, { timeout: 5_000 })

  // A repository skill, with its instructions previewed, then moved between the repository and Global.
  await element('new-skill-button').click()
  await expect(element('new-skill-name')).toBeVisible({ timeout: 5_000 })
  await replaceText(page, element('new-skill-name'), 'repo-new')
  await replaceText(page, element('new-skill-description'), 'Repository only')
  await expect(page.locator('[data-testid="new-skill-field-compatibility"], [data-testid="new-skill-field-license"]'), 'New Skill has no structured header fields.').toHaveCount(0)
  await replaceText(page, element('new-skill-body'), '## Steps\n\n1. Check the repository.')
  await element('new-skill-tab-picker-preview').click()
  await expect(element('new-skill-preview').getByRole('heading', { name: 'Steps' }), 'New Skill previews its instructions as Markdown.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'New Skill asks for a name, a description, and instructions')
  await element('new-skill-scope').locator('.ph-segmented-popup').click()
  const repositoryOption = page.getByRole('menuitemcheckbox', { name: 'skills-manage-repo', exact: true })
  await expect(repositoryOption, 'Save to should offer the task\'s repository.').toBeVisible({ timeout: 5_000 })
  await repositoryOption.click()
  await element('new-skill-create').click()
  await expect(element('new-skill-name')).toHaveCount(0, { timeout: 10_000 })
  const repoManifest = join(worktree, '.agents/skills/repo-new/SKILL.md')
  expect(existsSync(repoManifest), 'A repository skill is written into the chosen task worktree.').toBe(true)
  expect(existsSync(join(repository, '.agents')), 'The source checkout is left alone.').toBe(false)
  expect(read(repoManifest), 'New Skill writes the name, description, and instructions into SKILL.md.')
    .toBe('---\nname: repo-new\ndescription: "Repository only"\n---\n\n## Steps\n\n1. Check the repository.\n')
  await expect(element('skills-group-repo').getByTestId('skill-row-repo-new')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'repo-new', 'skill-move-global-repo-new')
  await expect(element('skills-group-global').getByTestId('skill-row-repo-new'), 'A moved skill leaves the Repo section for Global.').toHaveCount(1, { timeout: 10_000 })
  await expect(element('skills-group-repo').getByTestId('skill-row-repo-new')).toHaveCount(0)
  expect(existsSync(join(globalFolder, 'repo-new/SKILL.md'))).toBe(true)
  expect(existsSync(join(worktree, '.agents/skills/repo-new'))).toBe(false)
  cliFails(2, 'invalid_argument', 'skills', 'move', '--task', task.id, '--skill', 'global:repo-new', '--scope', 'global')
  await clickSkillMenuItem(page, 'repo-new', 'skill-move-repo-repo-new-skills-manage-repo')
  await expect.poll(() => existsSync(repoManifest), { message: 'A global skill moves into the chosen worktree.', timeout: 10_000 }).toBe(true)
  expect(existsSync(join(globalFolder, 'repo-new'))).toBe(false)
  await expect(element('skills-group-repo').getByTestId('skill-row-repo-new')).toHaveCount(1, { timeout: 10_000 })
  await clickSkillMenuItem(page, 'repo-new', 'skill-move-global-repo-new')
  await expect.poll(() => existsSync(join(globalFolder, 'repo-new/SKILL.md')), { timeout: 10_000 }).toBe(true)
  writeSkill(join(worktree, '.claude/skills'), 'release-notes', 'A repository skill with the same name')
  cliFails(1, 'already_exists', 'skills', 'move', '--task', task.id, '--skill', 'global:release-notes', '--scope', 'repo', '--root', repository)
  expect(existsSync(manifest), 'A rejected move leaves the skill in place.').toBe(true)

  // Delete asks first, then removes the folder.
  await expect(element('skills-group-global').getByTestId('skill-row-repo-new')).toHaveCount(1, { timeout: 10_000 })
  await clickSkillMenuItem(page, 'repo-new', 'skill-delete-repo-new')
  await expect(element('confirm-delete-skill')).toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('alertdialog'), 'The confirmation names the skill.').toContainText('Delete repo-new?')
  await attachScreenshot(page, CASE, 'Delete skill confirmation')
  await clickDialogButton(page, 'confirm-delete-skill')
  await expect(element('skill-row-repo-new'), 'A deleted skill leaves the page.').toHaveCount(0, { timeout: 10_000 })
  expect(existsSync(join(globalFolder, 'repo-new')), 'Deleting removes the folder from disk.').toBe(false)
  await attachScreenshot(page, CASE, 'Global section after deleting a skill')
  const fresh = skillCatalog(playhouse, task.id)
  expect(Object.keys(byName(fresh.global)).sort()).toEqual(['release-notes'])
  expect(byName(fresh.global)['release-notes']?.description).toBe('Draft release notes by area')

  // A built-in skill is read-only.
  await restPointerOffList(page)
  await jumpToSection(page, 'skills', 'builtin')
  await expect(element('skill-row-codex-system-skill')).toBeVisible({ timeout: 10_000 })
  await restPointerOffList(page)
  await element('skill-actions-codex-system-skill').click()
  await expect(page.getByRole('menuitem', { name: 'Reveal in Finder' }), "The built-in's actions menu should open.").toBeVisible({ timeout: 5_000 })
  for (const title of ['Edit…', 'Delete…', 'Move to Global']) {
    await expect(page.getByRole('menuitem', { name: title, exact: true }), `A built-in skill is read-only, so its menu has no ${title}.`).toHaveCount(0)
  }
  await page.keyboard.press('Escape')
  await expect(page.locator('.ph-ctl-menu')).toHaveCount(0)
  await expect(element('skills-page'), "Escape closes the menu, not the page.").toBeVisible()
  await element('skill-text-codex-system-skill').click()
  await expect(element('skill-editor-panel'), 'Clicking a built-in skill shows it.').toBeVisible({ timeout: 5_000 })
  const builtinText = await element('skill-editor').inputValue()
  expect(builtinText, 'A built-in skill shows its SKILL.md.').toContain('Bundled with Codex')
  await element('skill-editor').click()
  await page.keyboard.type('typed')
  await expect(element('skill-editor'), "A built-in skill's SKILL.md cannot be edited.").toHaveValue(builtinText)
  await expect(element('skill-editor-save'), 'A built-in skill cannot be saved.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'A built-in skill opens read-only')
  await element('skill-editor-cancel').click()
  await expect(element('skill-editor-panel')).toHaveCount(0, { timeout: 5_000 })
  cliFails(2, 'invalid_argument', 'skills', 'delete', '--task', task.id, '--skill', 'builtin:codex:codex-system-skill')
  expect(existsSync(join(codexHome(playhouse), 'skills/.system/codex-system-skill'))).toBe(true)
})
