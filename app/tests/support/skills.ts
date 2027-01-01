import type { Locator, Page } from '@playwright/test'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { git } from './git'
import { expect, type Playhouse } from './playhouse'

/**
 * The Skills, Rules & MCP page's helpers, as PlayhouseUITestSupport01's: fixture skills and
 * repositories in the case's data directory, a task whose repositories have their worktrees,
 * the catalog the CLI reports, and opening the page, its tabs, hints, menus and dialogs.
 */

/** The modal animates and catalog updates replace controls. Measure one complete frame. */
export async function modalFrames(page: Page, ids: string[]) {
  for (const id of ids) await expect(page.getByTestId(id)).toBeVisible()
  let frames: { x: number; y: number; width: number; height: number }[] = []
  await expect.poll(async () => {
    frames = await page.evaluate(names => names.flatMap(name => {
      const nodes = document.querySelectorAll<HTMLElement>(`[data-testid="${CSS.escape(name)}"]`)
      if (nodes.length !== 1 || !nodes[0].checkVisibility()) return []
      const { x, y, width, height } = nodes[0].getBoundingClientRect()
      return width && height ? [{ x, y, width, height }] : []
    }), ids)
    return frames.length
  }, { message: `All modal controls have layout together: ${ids.join(', ')}` }).toBe(ids.length)
  return frames
}

export const skillManifest = (name: string, description: string, body = 'Follow these steps.') =>
  `---\nname: ${name}\ndescription: ${description}\n---\n\n${body}\n`

/** The test bundle's own skill homes (PlayhouseBridgeRuntime: `<data>/skills-home`, CODEX_HOME). */
export const skillsHome = (playhouse: Playhouse) => join(playhouse.dataDirectory, 'skills-home')
export const codexHome = (playhouse: Playhouse) => join(playhouse.dataDirectory, 'codex-home')

export function writeFile(path: string, text: string) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text)
}

export function writeSkill(folder: string, name: string, description: string) {
  writeFile(join(folder, name, 'SKILL.md'), skillManifest(name, description))
}

/** A committed repository in the case's data directory, so a task worktree checks its skills out. */
export function makeSkillRepository(playhouse: Playhouse, name: string, files: Record<string, string>, links: Record<string, string> = {}): string {
  const repository = join(playhouse.dataDirectory, name)
  mkdirSync(repository, { recursive: true })
  git(repository, 'init', '-q', '-b', 'main')
  writeFile(join(repository, 'README.md'), `# ${name}\n`)
  for (const [relative, text] of Object.entries(files)) writeFile(join(repository, relative), text)
  for (const [relative, target] of Object.entries(links)) {
    mkdirSync(dirname(join(repository, relative)), { recursive: true })
    symlinkSync(target, join(repository, relative))
  }
  git(repository, 'add', '-A')
  git(repository, '-c', 'user.name=Playhouse Test', '-c', 'user.email=playhouse@example.com', 'commit', '-q', '-m', 'Skills fixture')
  return repository
}

/** A task whose repositories already have their managed worktrees; returns `task repository add-batch`'s result. */
export function createSkillsTask(playhouse: Playhouse, title: string, repositories: string[], provider?: string): { id: string; repositoryWorktrees: Record<string, any>[] } & Record<string, any> {
  const created = playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', 'Fixture task description.', ...(provider ? ['--provider', provider] : []))
  const added = playhouse.cli<Record<string, any>>('task', 'repository', 'add-batch', created.id, ...repositories.flatMap(path => ['--repo', path]))
  const records = added.repositoryWorktrees as Record<string, any>[]
  expect(records.every(record => record.isPending === false), 'Every repository has its worktree.').toBe(true)
  return { ...added, id: created.id, repositoryWorktrees: records }
}

export function skillCatalog(playhouse: Playhouse, taskID?: string, includeBundled = false): Record<string, any> {
  return playhouse.cli('skills', 'list', ...(taskID ? ['--task', taskID] : []), ...(includeBundled ? ['--include-bundled', 'true'] : []))
}

export const byName = (records: unknown): Record<string, Record<string, any>> =>
  Object.fromEntries(((records as Record<string, any>[] | undefined) ?? []).map(record => [record.name, record]))

export const realPath = (path: string) => realpathSync(path)

/** The store folder Playhouse keeps a repository's private skills in. */
export function privateSkillStore(playhouse: Playhouse, repository: string): string {
  const digest = createHash('sha256').update(repository).digest().subarray(0, 6).toString('hex')
  return join(playhouse.dataDirectory, 'private-skills', `${basename(repository)}-${digest}`)
}

/** Opens the page from the task sidebar's Skills button and waits for its list. */
export async function openSkillsPage(page: Page) {
  const button = page.getByTestId('open-skills-button').first()
  await expect(button, 'The task sidebar shows the Skills button.').toBeVisible({ timeout: 15_000 })
  await button.click()
  await expect(page.getByTestId('skills-page'), 'The Skills button opens the Skills page.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('skills-loading'), 'The Skills page finishes loading.').toHaveCount(0, { timeout: 10_000 })
}

/** Chooses Skills, Rules or MCP in the header. */
export async function selectKind(page: Page, kind: 'skills' | 'rules' | 'mcp') {
  await page.getByTestId(`skills-kind-picker-${kind}`).click()
}

/** Clicks an anchor and waits until it scrolled its group to the list's top (or as far as it goes). */
export async function jumpToSection(page: Page, kind: 'skills' | 'rules' | 'mcp', group: string) {
  const section = page.getByTestId(`${kind}-group-${group}`), list = page.getByTestId(`${kind}-list`)
  await page.getByTestId(`${kind}-anchor-${group}`).click()
  await expect.poll(async () => {
    const [a, b] = [await section.boundingBox(), await list.boundingBox()]
    if (!a || !b) return false
    const offset = a.y - b.y
    return Math.abs(offset) < 40 || (offset >= -1 && a.y + a.height <= b.y + b.height + 1)
  }, { message: `The ${group} anchor scrolls ${kind}-list to its section.`, timeout: 5_000 }).toBe(true)
}

/** Rests the pointer on a row so its hover hint shows, then returns the hint. */
export async function revealHint(page: Page, hintID: string, rowID: string): Promise<Locator> {
  const hint = page.getByTestId(hintID), row = page.getByTestId(rowID)
  await expect(row, `${rowID} is listed.`).toBeVisible({ timeout: 10_000 })
  for (let attempt = 0; attempt < 4; attempt++) {
    // A list still settling (the built-ins arriving, a panel closing) can move or redraw the row;
    // the next attempt finds it again.
    // Near a row's start (its name, not its menu), or the middle of something small such as an info icon.
    const frame = await row.boundingBox().catch(() => null)
    const position = frame && frame.width > 60 ? { x: 30, y: Math.min(8, frame.height / 2) } : undefined
    const rested = await row.hover({ position, timeout: 5_000 }).then(() => true, () => false)
    if (rested && await hint.waitFor({ state: 'visible', timeout: 3_000 }).then(() => true, () => false)) return hint
    await page.getByTestId('skills-title').hover()
  }
  await expect(hint, `Resting on ${rowID} shows its hint.`).toBeVisible()
  return hint
}

/** Moves the pointer off the list, so no hint covers what a click or screenshot needs. */
export async function restPointerOffList(page: Page) {
  await page.getByTestId('skills-title').hover()
  await expect(page.locator('.ph-popover, [data-atom="Popover"][data-open]').filter({ visible: true })).toHaveCount(0, { timeout: 5_000 }).catch(() => {})
}

/** Opens a row's actions menu and chooses an item by its identifier. */
export async function clickMenuItem(page: Page, actionsID: string, itemID: string) {
  await restPointerOffList(page)
  const actions = page.getByTestId(actionsID)
  await expect(actions, `${actionsID} is shown.`).toBeVisible({ timeout: 10_000 })
  await actions.click()
  const item = page.getByTestId(itemID)
  await expect(item, `The actions menu offers ${itemID}.`).toBeVisible({ timeout: 5_000 })
  await item.click()
}

export const clickSkillMenuItem = (page: Page, skill: string, itemID: string) => clickMenuItem(page, `skill-actions-${skill}`, itemID)

export async function clickDialogButton(page: Page, testID: string) {
  const button = page.getByTestId(testID)
  await expect(button, `The dialog offers ${testID}.`).toBeVisible({ timeout: 5_000 })
  await button.click()
}

/** A skill that is on labels its text with its name; one that is off adds ", off". */
export const skillText = (page: Page, name: string) => page.getByTestId(`skill-text-${name}`)
export const expectSkillOn = (page: Page, name: string, message: string) => expect(skillText(page, name), message).toHaveAttribute('aria-label', name)
export const expectSkillOff = (page: Page, name: string, message: string) => expect(skillText(page, name), message).toHaveAttribute('aria-label', `${name}, off`)

/** The plain text area of a panel's document. */
export const documentEditor = (page: Page, testID: string) => page.getByTestId(testID)

/** Replaces a text field's or text area's contents as a reader would. */
export async function replaceText(page: Page, locator: Locator, text: string) {
  await locator.click()
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+A' : 'Control+A')
  if (text) await page.keyboard.insertText(text)
  else await page.keyboard.press('Backspace')
}

// MARK: Provider turns (the bridge and private skill cases)

/** A JSON file a provider fixture writes, or undefined while it is missing or half written. */
export function readJSON(path: string): Record<string, any> | undefined {
  if (!existsSync(path)) return undefined
  try { return JSON.parse(readFileSync(path, 'utf8')) } catch { return undefined }
}

export type ClaudeTurn = { userText?: string; arguments?: string[]; skills?: string[]; resumed?: boolean }

/** The Claude fixture's recorded turns that carried a message (`<executable>.history`). */
export function claudeTurns(executable: string): ClaudeTurn[] {
  return ((readJSON(executable + '.history')?.turns ?? []) as ClaudeTurn[]).filter(turn => !!turn.userText)
}

/** The folders a Claude launch added with --add-dir. */
export function addedDirectories(turn: ClaudeTurn): string[] {
  const args = turn.arguments ?? []
  return args.flatMap((arg, index) => arg === '--add-dir' ? [args[index + 1]] : [])
}

/** Waits until the task's turn settled: its status is anything but In Progress. */
export async function settle(playhouse: Playhouse, taskID: string, timeout = 30_000) {
  await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout, message: 'The turn should settle.' }).not.toBe('In Progress')
}

/** The composer's text exactly, trailing space included. */
export const composerText = (page: Page) => page.getByTestId('message-composer').evaluate(element => element.textContent ?? '')

/** Presses Send once it is enabled. */
export async function send(page: Page) {
  const button = page.getByTestId('send-message-button')
  await expect(button).toBeEnabled({ timeout: 10_000 })
  await button.click()
}

/** Answers the Codex fixture's questions (Blue, and fixture-secret in its token field), when it asks them. */
export async function answerFixtureQuestionsIfAsked(page: Page) {
  const form = page.getByTestId('ai-question-form-title')
  if (!await form.waitFor({ state: 'visible', timeout: 10_000 }).then(() => true, () => false)) return
  const blue = page.locator('[data-testid^="ai-question-option-"]').filter({ hasText: 'Blue' }).first()
  // The form can still be laying out as it appears; a click waits for the option to settle.
  await blue.click({ timeout: 10_000 })
  await expect(blue, 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 5_000 })
  const token = page.getByTestId('ai-question-answer-token').locator('input')
  await token.click({ timeout: 10_000 })
  await page.keyboard.type('fixture-secret')
  await page.getByTestId('submit-ai-answers-button').click()
  await expect(form, 'The answered question form closes.').toHaveCount(0, { timeout: 10_000 })
}

/** The action group ends at the row's 12pt inset. Each neighbour is one 8pt stack gap away. */
export async function expectRowActions(page: Page, kind: 'skill' | 'rule' | 'mcp', key: string) {
  if (process.platform !== 'darwin') return
  const row = page.getByTestId(`${kind}-row-${key}`)
  await expect(row).toBeVisible()
  const box = (await row.boundingBox())!
  let edge = box.x + box.width
  for (const id of kind === 'skill' ? ['actions', 'fix'] : ['actions', 'toggle', 'fix']) {
    const control = row.getByTestId(`${kind}-${id}-${key}`)
    await expect(control).toBeVisible()
    const frame = (await control.boundingBox())!
    const gap = edge - frame.x - frame.width
    expect(Math.abs(gap - (id === 'actions' ? 12 : 8)), `${kind} ${id} gap: ${gap}`).toBeLessThanOrEqual(3)
    edge = frame.x
  }
}
