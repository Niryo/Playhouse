import type { Page } from '@playwright/test'
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { git } from './support/git'
import { expect, test, type Playhouse } from './support/playhouse'
import {
  addedDirectories, answerFixtureQuestionsIfAsked, claudeTurns, clickSkillMenuItem, codexHome, composerText, createSkillsTask, documentEditor, expectSkillOff, makeSkillRepository,
  openSkillsPage, privateSkillStore, readJSON, realPath, replaceText, revealHint, send, settle, skillCatalog, skillManifest, skillsHome, writeSkill
} from './support/skills'
import { openTask } from './support/transcript'

/**
 * Private skills (PlayhouseUITests+Cases27): a repository skill Playhouse keeps in its own store
 * rather than the repository, listed, edited, converted, moved and deleted from the Skills page,
 * and bridged to Claude Code (a store wrapper passed with --add-dir) and Codex (an extra skill root
 * and a structured skill input) for its repository's tasks only. Claude and Codex reach the store
 * through different provider paths, so the bridge case drives both providers.
 */

/** The task's first repository section's skills, as `skills list` reports them. */
const repositorySkills = (playhouse: Playhouse, taskID: string): Record<string, any>[] =>
  skillCatalog(playhouse, taskID).repositories?.[0]?.skills ?? []

/** assertCLIError: the CLI exits with this status and reports this error code. */
function expectCLIError(playhouse: Playhouse, status: number, code: string, ...args: string[]) {
  const failure = playhouse.cliFailure(...args)
  expect(failure.status, `CLI ${args.join(' ')} exits ${status}`).toBe(status)
  expect(failure.code, `CLI ${args.join(' ')} reports ${code}`).toBe(code)
}

const revealSkillHint = (page: Page, name: string) => revealHint(page, `skill-hint-${name}`, `skill-row-${name}`)
const isOn = (page: Page, testID: string) => page.getByTestId(testID).evaluate(element =>
  element.getAttribute('aria-checked') === 'true' || element.getAttribute('data-state') === 'checked')

// case-contract: test_skills_private_create_list_convert_and_delete | A repository skill created with Private on is written only to Playhouse's private skill store, in a folder keyed by the source repository and laid out as .claude/skills/<name>/SKILL.md, with nothing written to the repository or the task worktree, whose git status stays clean. It is listed under its repository with scope private and a Private badge, every task on that repository sees it from its own worktree, and a task on another repository does not. A private skill cannot take a name that the committed skills of any of the task's repositories, the global skills, or the built-in skills already use, and a committed skill of the same name that appears later in a worktree takes precedence there: the private one is shown as Shadowed and used by neither provider. Editing saves the store's SKILL.md, a private skill cannot be linked outside Playhouse, Convert to Repository Skill moves it into the worktree's .agents/skills as a repository skill ready to commit, Make Private moves a repository skill back into the store and out of the worktree, Make Private to a repository moves a global skill into that repository's store, and Delete removes only its store folder.
test('test_skills_private_create_list_convert_and_delete', async ({ playhouse }) => {
  const caseID = 'test_skills_private_create_list_convert_and_delete'
  const repository = makeSkillRepository(playhouse, 'skills-private-repo', {
    '.agents/skills/committed/SKILL.md': skillManifest('committed', 'A committed repository skill')
  })
  const other = makeSkillRepository(playhouse, 'skills-private-other', {})
  writeSkill(join(skillsHome(playhouse), '.agents/skills'), 'global-taken', 'A global skill')
  // The Skills page reads Claude Code's built-ins from a provider session.
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-skills-private')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Private skills', [repository])
  const taskID = task.id
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  // The daemon keys the store by the repository path it records (the task's repositoryPath).
  const repositoryPath = task.repositoryWorktrees[0].repositoryPath as string
  const store = privateSkillStore(playhouse, repositoryPath)
  const folder = join(store, '.claude/skills/deploy-notes')
  const privateID = `private:${repositoryPath}#deploy-notes`
  const privateRecord = (id = taskID) => repositorySkills(playhouse, id).find(skill => skill.id === privateID)

  await openTask(page, 'Private skills')
  await openSkillsPage(page)

  async function fillNewSkill(name: string, description: string, body?: string) {
    await page.getByTestId('new-skill-button').click()
    await expect(page.getByTestId('new-skill-name'), 'New Skill should open its panel.').toBeVisible({ timeout: 5_000 })
    await page.getByTestId('new-skill-name').locator('input').fill(name)
    await page.getByTestId('new-skill-description').locator('textarea').fill(description)
    if (body != null) await documentEditor(page, 'new-skill-body').fill(body)
    await expect(page.getByTestId('new-skill-private'), 'A global skill has no Private switch.').toHaveCount(0)
    await page.getByTestId('new-skill-scope').locator('.ph-segmented-popup').click()
    const option = page.getByRole('menuitemcheckbox', { name: 'skills-private-repo' })
    await expect(option, "Save to should offer the task's repository.").toBeVisible({ timeout: 5_000 })
    await option.click()
    const privateSwitch = page.getByTestId('new-skill-private')
    await expect(privateSwitch, 'A repository skill offers the Private switch.').toBeVisible({ timeout: 5_000 })
    // The narrow modal fits the switch on its own row below Save to, inside the panel.
    const scope = (await page.getByTestId('new-skill-scope').boundingBox())!
    expect((await privateSwitch.locator('.text').boundingBox())!.x).toBeLessThan((await privateSwitch.locator('.track').boundingBox())!.x)
    const toggle = (await privateSwitch.boundingBox())!
    const panel = (await page.getByTestId('new-skill-panel').boundingBox())!
    expect(toggle.y, 'The Private switch sits below Save to.').toBeGreaterThanOrEqual(scope.y + scope.height - 1)
    expect(toggle.x + toggle.width, 'The Private switch fits inside the panel.').toBeLessThanOrEqual(panel.x + panel.width + 1)
    expect(scope.x + scope.width, 'Save to fits inside the panel.').toBeLessThanOrEqual(panel.x + panel.width + 1)
    if (!await isOn(page, 'new-skill-private')) await privateSwitch.click()
    await expect.poll(() => isOn(page, 'new-skill-private'), { timeout: 5_000 }).toBe(true)
  }

  await fillNewSkill('committed', 'Taken')
  await page.getByTestId('new-skill-create').click()
  await expect(page.getByTestId('new-skill-error'), "A private skill cannot take a committed skill's name.").toBeVisible({ timeout: 5_000 })
  expect(existsSync(store), 'A rejected private skill writes nothing.').toBe(false)
  await page.getByTestId('new-skill-cancel').click()
  await expect(page.getByTestId('new-skill-name')).toHaveCount(0, { timeout: 5_000 })
  expectCLIError(playhouse, 1, 'already_exists', 'skills', 'create', '--task', taskID, '--scope', 'private', '--name', 'global-taken', '--description', 'Taken')
  writeSkill(join(codexHome(playhouse), 'skills/.system'), 'codex-system-skill', 'Bundled with Codex')
  expectCLIError(playhouse, 1, 'already_exists', 'skills', 'create', '--task', taskID, '--scope', 'private', '--name', 'codex-system-skill', '--description', 'Taken')
  const bothID = createSkillsTask(playhouse, 'Private skills two repositories', [repository, other]).id
  expectCLIError(playhouse, 1, 'already_exists', 'skills', 'create', '--task', bothID, '--scope', 'private', '--root', other, '--name', 'committed',
    '--description', 'Taken in the other repository')
  expect(existsSync(store), 'A rejected private skill writes nothing.').toBe(false)

  await fillNewSkill('deploy-notes', 'Write deploy notes', 'List the deploy steps.')
  await expect(page.getByTestId('new-skill-destination-note'), 'The panel explains that nothing is written to the repository.').toHaveText(/^Private:/)
  await attachScreenshot(page, caseID, 'New Skill with Private on for a repository skill')
  await attachElementScreenshot(page.getByTestId('new-skill-panel'), caseID, 'New Skill in the narrow modal: Save to above Private')
  await page.getByTestId('new-skill-create').click()
  await expect(page.getByTestId('new-skill-name'), 'Creating closes the panel.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('skill-row-deploy-notes'), 'The private skill shows in the Repo section.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('skills-group-repo').getByTestId('skill-row-deploy-notes')).toHaveCount(1)
  await expect(page.getByTestId('skills-repo-section-skills-private-repo')).toBeVisible()
  await revealSkillHint(page, 'committed')
  await expect(page.getByTestId('skill-private-committed'), "A committed skill's hint has no Private badge.").toHaveCount(0)
  await revealSkillHint(page, 'deploy-notes')
  await expect(page.getByTestId('skill-private-deploy-notes'), "The private skill's hint has a Private badge.").toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('skill-row-deploy-notes').getByTestId('skill-provider-deploy-notes-claude-codex'),
    'OpenCode reads only skills in the repository and the home folder.').toHaveAttribute('aria-label', 'Claude and Codex')
  const location = page.getByTestId('skill-location-deploy-notes')
  await expect(location, 'The hint names the repository it belongs to.').toHaveText(/^Private to skills-private-repo/)
  await expect(location, "The hint says OpenCode doesn't use it.").toContainText('Not on OpenCode')
  await attachScreenshot(page, caseID, "A private skill's hint with its Private badge")
  expect(readFileSync(join(folder, 'SKILL.md'), 'utf8')).toBe('---\nname: deploy-notes\ndescription: "Write deploy notes"\n---\n\nList the deploy steps.\n')
  expect(readFileSync(join(store, 'repository'), 'utf8').trim()).toBe(repositoryPath)
  expect(git(worktree, 'status', '--porcelain'), 'Creating a private skill writes nothing into the worktree.').toBe('')
  expect(git(repository, 'status', '--porcelain'), 'Creating a private skill writes nothing into the repository.').toBe('')
  const created = privateRecord()!
  expect(created, 'The CLI lists the private skill under its repository.').toBeTruthy()
  expect(created.scope).toBe('private')
  expect(realPath(created.folderPath)).toBe(realPath(folder))
  expect((created.locations as Record<string, any>[]).map(location => location.layout)).toEqual(['playhousePrivate'])
  expectCLIError(playhouse, 1, 'already_exists', 'skills', 'create', '--task', taskID, '--scope', 'private', '--name', 'deploy-notes', '--description', 'Again')

  const againID = createSkillsTask(playhouse, 'Private skills again', [repository]).id
  expect(privateRecord(againID), 'Every task on the repository sees its private skills.').toBeTruthy()
  const otherTaskID = createSkillsTask(playhouse, 'Private skills elsewhere', [other]).id
  expect(repositorySkills(playhouse, otherTaskID), 'A task on another repository does not.').toHaveLength(0)

  await page.getByTestId('skills-title').hover()
  await page.getByTestId('skill-text-deploy-notes').click()
  await expect(page.getByTestId('skill-editor-panel'), 'Clicking the private skill opens its editor.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('skill-editor-location'), "The editor shows the store's SKILL.md.").toContainText('private-skills')
  const edited = skillManifest('deploy-notes', 'Write short deploy notes', 'Name each deployed service.')
  await replaceText(page, documentEditor(page, 'skill-editor'), edited)
  await page.getByTestId('skill-editor-save').click()
  await expect(page.getByTestId('skill-editor-panel'), 'Saving closes the editor.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => readFileSync(join(folder, 'SKILL.md'), 'utf8'), { timeout: 10_000, message: "Editing saves the store's SKILL.md." }).toBe(edited)
  expect(git(worktree, 'status', '--porcelain'), 'Editing a private skill writes nothing into the worktree.').toBe('')
  await page.getByTestId('skill-actions-deploy-notes').click()
  await expect(page.getByRole('menuitem', { name: 'Convert to Repository Skill' }), 'A private skill offers Convert to Repository Skill.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByRole('menuitem', { name: 'Make Available Outside Playhouse…' }), 'A private skill cannot be linked outside Playhouse.').toHaveCount(0)
  await expect(page.getByRole('menuitem', { name: 'Make Private', exact: true }), 'A private skill is not offered a move into its own store.').toHaveCount(0)
  await attachScreenshot(page, caseID, "A private skill's actions menu offers Convert to Repository Skill")
  await page.keyboard.press('Escape')
  await expect(page.locator('.ph-ctl-menu')).toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId('skills-page'), 'Escape closes only the menu.').toBeVisible()
  expectCLIError(playhouse, 2, 'invalid_argument', 'skills', 'link', '--task', taskID, '--skill', privateID)

  // A committed skill of the same name takes precedence in the worktree it appears in.
  writeSkill(join(worktree, '.claude/skills'), 'deploy-notes', 'A committed copy')
  await page.getByTestId('skills-back-button').click()
  await openSkillsPage(page)
  await expect(page.getByTestId('skill-shadowed-deploy-notes'), 'A shadowed private skill is flagged on the page.').toBeVisible({ timeout: 10_000 })
  // Both copies are listed as deploy-notes; rest on the shadowed private one.
  const shadowedRow = page.getByTestId('skill-row-deploy-notes').filter({ has: page.getByTestId('skill-shadowed-deploy-notes') })
  await expect.poll(async () => {
    await shadowedRow.hover({ position: { x: 30, y: 8 } })
    return page.getByTestId('skill-issue-deploy-notes').waitFor({ state: 'visible', timeout: 2_000 }).then(() => true, () => false)
  }, { timeout: 10_000, message: 'Resting on the shadowed private skill shows its hint.' }).toBe(true)
  await expect(page.getByTestId('skill-issue-deploy-notes'), 'The hint explains which skill takes precedence.').toContainText('takes precedence')
  await attachScreenshot(page, caseID, 'A private skill shadowed by a committed skill of the same name')
  const shadowed = privateRecord()!
  expect(shadowed.providers, 'A shadowed private skill is used by neither provider.').toEqual([])
  expect(shadowed.shadowedBy).toBe("skills-private-repo's committed skills")
  expect(privateRecord(againID)?.providers, 'Another worktree without the copy still uses the private skill.').toEqual(['claude', 'codex'])
  rmSync(join(worktree, '.claude'), { recursive: true, force: true })
  // Reopen straight away: the page must be a fresh one that reads the catalog again.
  await page.getByTestId('skills-back-button').click()
  await page.getByTestId('open-skills-button').first().click()
  await expect(page.getByTestId('skills-page'), 'Clicking the Skills button right after closing the page should reopen it.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('skill-shadowed-deploy-notes'),
    'A Skills page reopened right after closing should show the catalog read after the committed copy was removed.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('skill-row-deploy-notes')).toHaveCount(1, { timeout: 10_000 })
  await revealSkillHint(page, 'deploy-notes')
  await expect(page.getByTestId('skill-private-deploy-notes'), 'The no longer shadowed skill is still private.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, caseID, 'Reopened Skills page shows the private skill no longer shadowed')

  await clickSkillMenuItem(page, 'deploy-notes', 'skill-convert-repo-deploy-notes')
  const converted = join(worktree, '.agents/skills/deploy-notes/SKILL.md')
  await expect.poll(() => existsSync(converted), { timeout: 10_000, message: "Converting moves the skill into the worktree's Agent Skills folder." }).toBe(true)
  await expect(page.getByTestId('skill-row-deploy-notes')).toBeVisible({ timeout: 10_000 })
  await expect.poll(async () => {
    await revealSkillHint(page, 'deploy-notes')
    return page.getByTestId('skill-private-deploy-notes').count()
  }, { timeout: 10_000, message: 'The converted skill is a repository skill without the Private badge.' }).toBe(0)
  expect(readFileSync(converted, 'utf8')).toBe(edited)
  expect(existsSync(folder), 'Converting removes the skill from the store.').toBe(false)
  expect(git(worktree, 'status', '--porcelain').trim(), 'The converted skill is ready to commit.').toBe('?? .agents/skills/deploy-notes/')
  expect(repositorySkills(playhouse, taskID).find(skill => skill.name === 'deploy-notes')?.scope).toBe('repo')
  expect(privateRecord(againID), "A converted skill is no longer private to the repository's other tasks.").toBeUndefined()
  await attachScreenshot(page, caseID, 'A private skill converted to a repository skill')

  await clickSkillMenuItem(page, 'deploy-notes', 'skill-make-private-deploy-notes')
  await expect.poll(() => existsSync(join(folder, 'SKILL.md')), { timeout: 10_000 }).toBe(true)
  await expect.poll(async () => {
    await revealSkillHint(page, 'deploy-notes')
    return page.getByTestId('skill-private-deploy-notes').count()
  }, { timeout: 10_000, message: 'Make Private shows the Private badge again.' }).toBe(1)
  expect(readFileSync(join(folder, 'SKILL.md'), 'utf8'), 'Make Private moves the skill back into the store.').toBe(edited)
  expect(git(worktree, 'status', '--porcelain'), 'Make Private takes the skill out of the worktree.').toBe('')
  await attachScreenshot(page, caseID, 'A repository skill made private again')
  expectCLIError(playhouse, 2, 'invalid_argument', 'skills', 'move', '--task', taskID, '--skill', privateID, '--scope', 'private')

  await clickSkillMenuItem(page, 'deploy-notes', 'skill-delete-deploy-notes')
  await page.getByTestId('confirm-delete-skill').click()
  await expect(page.getByTestId('skill-row-deploy-notes'), 'A deleted private skill leaves the page.').toHaveCount(0, { timeout: 10_000 })
  expect(existsSync(folder), "Deleting removes the private skill's store folder.").toBe(false)
  await expect(page.getByTestId('skill-row-committed'), 'Deleting a private skill leaves committed skills alone.').toBeVisible()
  expect(repositorySkills(playhouse, taskID).map(skill => skill.name)).toEqual(['committed'])
  expect(git(worktree, 'status', '--porcelain')).toBe('')

  // A global skill can be made private to one of the task's repositories.
  await page.getByTestId('skills-anchor-global').click()
  await expect(page.getByTestId('skill-row-global-taken')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'global-taken', 'skill-make-private-global-taken-skills-private-repo')
  await expect(page.getByTestId('skills-group-global').getByTestId('skill-row-global-taken'), 'The skill leaves the Global section.').toHaveCount(0, { timeout: 10_000 })
  expect(existsSync(join(store, '.claude/skills/global-taken/SKILL.md')), "The global skill moves into the repository's store.").toBe(true)
  expect(existsSync(join(skillsHome(playhouse), '.agents/skills/global-taken')), 'It leaves the global skills folder.').toBe(false)
  await page.getByTestId('skills-anchor-repo').click()
  await expect(page.getByTestId('skills-group-repo').getByTestId('skill-row-global-taken'), 'It shows under its repository.').toHaveCount(1, { timeout: 10_000 })
  await revealSkillHint(page, 'global-taken')
  await expect(page.getByTestId('skill-private-global-taken'), 'It shows as private under its repository.').toBeVisible({ timeout: 10_000 })
  expect(repositorySkills(playhouse, taskID).map(skill => skill.name).sort()).toEqual(['committed', 'global-taken'])
  expect(git(worktree, 'status', '--porcelain'), 'Making a global skill private writes nothing into the worktree.').toBe('')
  await attachScreenshot(page, caseID, 'A global skill made private to a repository')
})

// case-contract: test_skills_private_bridge_reaches_claude_and_codex_for_its_repository | A turn on a repository with private skills gets them as native skills, and a task on any other repository gets no extra folder, flag, or skill. Claude Code gets one more --add-dir, a Playhouse-owned wrapper named after the repository whose .claude/skills links to the store, so it lists the private skill and a /skill message reaches it unchanged; the link shows later edits, and a turned-off private skill is left out of the next turn without a skillOverrides entry and hidden from Codex threads. In a task with two repositories whose private skills share a name, each repository's wrapper is passed, and the later one is listed and invoked as /<repository>:<name>. Codex gets the repository's private wrapper among the shared app-server's extra skill roots, with other repositories' private skills disabled for its thread, and a /skill message, plain or namespaced, sends a structured skill input naming the private SKILL.md.
test('test_skills_private_bridge_reaches_claude_and_codex_for_its_repository', async ({ playhouse }) => {
  const caseID = 'test_skills_private_bridge_reaches_claude_and_codex_for_its_repository'
  const codex = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  const repository = makeSkillRepository(playhouse, 'skills-private-bridge', {
    '.claude/skills/repo-claude/SKILL.md': skillManifest('repo-claude', 'Claude reads this natively')
  })
  const second = makeSkillRepository(playhouse, 'skills-private-second', {})
  const plain = makeSkillRepository(playhouse, 'skills-private-plain', {})
  const executable = playhouse.claudeFixture('claude-fixture-private-bridge')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const task = createSkillsTask(playhouse, 'Private Claude skills', [repository], 'claude')
  const taskID = task.id
  const worktree = task.repositoryWorktrees[0].worktreePath as string
  const create = (target: string, root: string, name: string, description: string) =>
    playhouse.cli<Record<string, any>>('skills', 'create', '--task', target, '--scope', 'private', '--root', root, '--name', name, '--description', description)
  const release = create(taskID, repository, 'release-check', 'Check a release')
  const shared = create(taskID, repository, 'shared-name', "The first repository's copy")
  const turn = (text: string) => claudeTurns(executable).filter(each => each.userText === text).pop()
  const composer = page.getByTestId('message-composer')
  /** Sends `text`; after Use the composer already holds the command and its focus, so only `typed` is typed. */
  async function sendMessage(text: string, typed?: string) {
    await expect(composer).toBeVisible({ timeout: 15_000 })
    if (typed == null) await composer.click()
    await page.keyboard.type(typed ?? text)
    await send(page)
    await expect.poll(() => turn(text) != null, { timeout: 20_000, message: `${text} should reach Claude Code.` }).toBe(true)
  }

  const plainID = createSkillsTask(playhouse, 'Plain Claude skills', [plain], 'claude').id
  await openTask(page, 'Plain Claude skills')
  await sendMessage('Hello plain.')
  const plainTurn = turn('Hello plain.')!
  expect(addedDirectories(plainTurn), 'A repository without private skills adds no folder.').toEqual([])
  expect(plainTurn.arguments ?? []).not.toContain('--settings')
  expect(plainTurn.skills ?? [], 'A task on another repository does not see the private skill.').not.toContain('release-check')
  await settle(playhouse, plainID)

  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'Private Claude skills')
  await openSkillsPage(page)
  await revealHint(page, 'skill-hint-release-check', 'skill-row-release-check')
  await expect(page.getByTestId('skill-private-release-check')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'release-check', 'skill-use-release-check')
  await expect.poll(() => composerText(page), { timeout: 5_000, message: 'Use puts /skill-name at the start of the composer.' }).toBe('/release-check ')
  await sendMessage('/release-check Run it.', 'Run it.')
  const first = turn('/release-check Run it.')!
  const added = addedDirectories(first)
  expect(added, `One private wrapper should be added: ${first.arguments}`).toHaveLength(1)
  const wrapper = added[0]
  expect(basename(wrapper), 'The wrapper is named after the repository.').toBe('skills-private-bridge')
  expect(realPath(dirname(dirname(wrapper)))).toBe(realPath(join(playhouse.dataDirectory, 'skill-bridge/claude')))
  const links = join(wrapper, '.claude/skills')
  expect(readdirSync(links).sort()).toEqual(['release-check', 'shared-name'])
  expect(realPath(join(links, 'release-check'))).toBe(realPath(release.folderPath))
  expect(first.skills ?? [], 'Claude Code lists the private skill natively.').toContain('release-check')
  expect(git(worktree, 'status', '--porcelain'), 'The worktree is not written to.').toBe('')
  await attachScreenshot(page, caseID, 'Claude turn invoking a private skill from the Skills page')
  await settle(playhouse, taskID)

  const edited = skillManifest('release-check', 'Check a release carefully', 'Compare the changelog.')
  const editFile = join(playhouse.dataDirectory, 'private-skill-edit.md')
  writeFileSync(editFile, edited)
  playhouse.cli('skills', 'update', '--task', taskID, '--skill', release.id, '--content-file', editFile)
  expect(readFileSync(join(links, 'release-check/SKILL.md'), 'utf8'), 'The wrapper shows the edited skill.').toBe(edited)
  const enabledBridge = playhouse.cli('skills', 'bridge', '--task', taskID)
  const oldCodexRelease = (enabledBridge.codexLinks as Record<string, string>[]).find(link => link.name === 'release-check')!.link
  await openSkillsPage(page)
  await expect(page.getByTestId('skill-row-release-check')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'release-check', 'skill-toggle-release-check')
  await expectSkillOff(page, 'release-check', 'Disable turns the private skill off.')
  await page.getByTestId('skills-back-button').click()
  await sendMessage('Run it again.')
  const resumed = turn('Run it again.')!
  expect(resumed.resumed).toBe(true)
  const resumedSkills = resumed.skills ?? []
  expect(resumedSkills, 'A turned-off private skill is left out of the next turn.').not.toContain('release-check')
  expect(resumedSkills.includes('shared-name') && resumedSkills.includes('repo-claude'), 'Turning a private skill off leaves other skills alone.').toBe(true)
  expect(resumed.arguments ?? [], 'A private skill is turned off without a skillOverrides entry.').not.toContain('--settings')
  expect(readdirSync(join(addedDirectories(resumed)[0], '.claude/skills'))).toEqual(['shared-name'])
  await settle(playhouse, taskID)

  const bothID = createSkillsTask(playhouse, 'Two private repositories', [repository, second], 'claude').id
  const namespaced = create(bothID, second, 'shared-name', "The second repository's copy")
  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'Two private repositories')
  await openSkillsPage(page)
  const sharedRows = page.getByTestId('skill-row-shared-name')
  await expect(sharedRows, 'Each repository lists its own shared-name.').toHaveCount(2, { timeout: 10_000 })
  // The later repository's row is the second; resting on it shows its hint.
  await expect.poll(async () => {
    await sharedRows.nth(1).hover({ position: { x: 30, y: 8 } })
    return page.getByTestId('skill-namespaced-shared-name').waitFor({ state: 'visible', timeout: 2_000 }).then(() => true, () => false)
  }, { timeout: 10_000, message: "The later repository's private skill's hint shows its namespaced name." }).toBe(true)
  const namespacedBadge = page.getByTestId('skill-namespaced-shared-name')
  await expect(namespacedBadge, 'The badge shows the namespaced name to type.').toHaveText('/skills-private-second:shared-name')
  expect((await namespacedBadge.boundingBox())!.height, 'The namespaced name sits on one line of its own instead of wrapping beside the chips.').toBeLessThan(30)
  await attachScreenshot(page, caseID, "Two repositories' private skills with the same name, the later one namespaced")
  const sharedNameMenus = page.getByTestId('skill-actions-shared-name')
  await expect(sharedNameMenus, 'Each repository lists its own shared-name.').toHaveCount(2)
  await page.getByTestId('skills-title').hover()
  await sharedNameMenus.nth(1).click()
  const secondUse = page.getByTestId('skill-use-shared-name')
  await expect(secondUse, "The later shared-name's menu offers Use.").toBeVisible({ timeout: 5_000 })
  await secondUse.click()
  await expect.poll(() => composerText(page), { timeout: 5_000, message: 'Use inserts the namespaced name.' }).toBe('/skills-private-second:shared-name ')
  await sendMessage('/skills-private-second:shared-name Go.', 'Go.')
  const bothTurn = turn('/skills-private-second:shared-name Go.')!
  expect(addedDirectories(bothTurn).slice(-2).map(path => basename(path)), "Each repository's private wrapper is passed.")
    .toEqual(['skills-private-bridge', 'skills-private-second'])
  expect(bothTurn.skills ?? [], "Claude Code namespaces the later repository's skill.").toContain('skills-private-second:shared-name')
  const bridged = playhouse.cli('skills', 'bridge', '--task', bothID, '--message', '/skills-private-second:shared-name Go.')
  const invocations = bridged.invocations as Record<string, string>[]
  expect(invocations.map(each => each.name)).toEqual(['shared-name'])
  expect(realPath(invocations[0].path)).toBe(realPath(namespaced.folderPath + '/SKILL.md'))
  const secondLink = (bridged.codexLinks as Record<string, string>[]).find(link => realPath(link.source) === realPath(namespaced.folderPath))!
  expect(secondLink, "The second repository's private skill has a Codex link.").toBeTruthy()
  const secondWrapper = dirname(secondLink.link)
  await settle(playhouse, bothID)

  const codexID = createSkillsTask(playhouse, 'Private Codex skills', [repository]).id
  const codexHistory = () => readJSON(codex + '.history') ?? {}
  await page.getByTestId('back-to-board-button').click()
  await openTask(page, 'Private Codex skills')
  await openSkillsPage(page)
  await revealHint(page, 'skill-hint-shared-name', 'skill-row-shared-name')
  await expect(page.getByTestId('skill-private-shared-name')).toBeVisible({ timeout: 10_000 })
  await clickSkillMenuItem(page, 'shared-name', 'skill-use-shared-name')
  await expect.poll(() => composerText(page), { timeout: 5_000 }).toBe('/shared-name ')
  await page.keyboard.type('Complete this task.')
  await send(page)
  await expect.poll(() => codexHistory().userMessage, { timeout: 20_000 }).toBe('/shared-name Complete this task.')
  const sent = codexHistory()
  const skillInputs = sent.skillInputs as Record<string, string>[]
  expect(skillInputs.map(each => each.name)).toEqual(['shared-name'])
  expect(realPath(skillInputs[0].path), 'Codex receives a structured skill input naming the private SKILL.md.').toBe(realPath(shared.folderPath + '/SKILL.md'))
  const codexBridge = playhouse.cli('skills', 'bridge', '--task', codexID)
  const codexLinks = (codexBridge.codexLinks ?? []) as Record<string, string>[]
  const ownWrapper = dirname(codexLinks.find(link => link.name === 'shared-name')!.link)
  expect(((sent.skillExtraRoots ?? []) as string[]).map(realPath), "The app-server gets the repository's private wrapper as an extra root.")
    .toContain(realPath(ownWrapper))
  const disabled = new Set(((sent.threadStartConfig?.skills?.config ?? []) as Record<string, any>[])
    .filter(entry => entry.enabled === false).map(entry => realPath(entry.path)))
  expect(disabled.has(realPath(join(secondWrapper, 'shared-name/SKILL.md'))), "Another repository's private skill is hidden from this thread.").toBe(true)
  expect(disabled.has(realPath(join(oldCodexRelease, 'SKILL.md'))), 'A turned-off private skill is hidden from the Codex thread.').toBe(true)
  expect(codexLinks.some(link => link.name === 'release-check'), 'A turned-off private skill is left out of the Codex wrapper.').toBe(false)
  expect([...disabled].some(path => path.startsWith(realPath(ownWrapper) + '/')), "The thread's own private skills stay on.").toBe(false)
  expect(existsSync(join(codexHome(playhouse), 'config.toml')), "Codex's config.toml is not written.").toBe(false)
  await attachScreenshot(page, caseID, 'Codex turn invoking a private skill from the Skills page')
  await answerFixtureQuestionsIfAsked(page)
  const plainBridge = playhouse.cli('skills', 'bridge', '--task', plainID, '--message', '/shared-name Go.')
  expect(plainBridge.claudeAddDirectories, 'A repository without private skills adds no folder.').toHaveLength(0)
  expect(plainBridge.codexLinks).toHaveLength(0)
  expect(plainBridge.invocations, "Another repository's private skill cannot be invoked.").toHaveLength(0)
})
