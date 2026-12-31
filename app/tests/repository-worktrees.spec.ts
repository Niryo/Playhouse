import { spawnSync } from 'node:child_process'
import {
  chmodSync, closeSync, constants, copyFileSync, existsSync, lstatSync, mkdirSync, openSync, readdirSync, readFileSync, renameSync, rmSync,
  writeFileSync, writeSync
} from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachPopoverScreenshot, attachScreenshot, card } from './support/board'
import { attachRegionScreenshot } from './support/chatPages'
import { git } from './support/git'
import { conversationTurnLock, holdLock, taskOperationLock } from './support/locks'
import { expect, fixtureTaskPrompt, repositoryRoot, test, type Playhouse } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'
import { settleFixturePrompt } from './support/transcript'

/**
 * The task header's repositories, worktrees and their settings (PlayhouseUITests+Cases07, 08 and
 * 30): a chip per repository, its settings popover (branch, branch-from, merge target, the
 * worktree menu, Remove worktree and Add worktree), the repository menu overflow and the remove badge, through
 * the daemon's `task repository` operations, with the CLI changes the native cases make between.
 * Turns are sent from the composer and the fixture's questions answered in the conversation
 * (completeTaskWithFixtureAnswers), as the native cases do. Repository settings are shared
 * Playhouse workspace logic, so one representative provider (the Codex fixture) covers them.
 */

type Worktree = Record<string, any> & { repositoryPath: string; worktreePath: string; branch: string; isPending: boolean }

/** worktreeRecords: the task's repository worktrees, read fresh. */
const worktrees = (playhouse: Playhouse, taskID: string) => (playhouse.cli('task', 'get', taskID).repositoryWorktrees ?? []) as Worktree[]
const worktreePaths = (playhouse: Playhouse, taskID: string) => worktrees(playhouse, taskID).map(record => record.worktreePath)
/** repositoryRecord: the task's worktree of a repository, by the path the daemon reports. */
const repositoryRecord = (playhouse: Playhouse, taskID: string, repository: string) =>
  worktrees(playhouse, taskID).find(record => record.repositoryPath === playhouse.stored(repository))
/** waitForRepositoryValue */
const expectRepositoryValue = (playhouse: Playhouse, taskID: string, repository: string, key: string, expected: string, message?: string) =>
  expect.poll(() => repositoryRecord(playhouse, taskID, repository)?.[key], { timeout: 10_000, message }).toBe(expected)
/** setPullRequestMode: the task card pill's `pull-request-mode` plugin state. */
const setPullRequestMode = (playhouse: Playhouse, taskID: string, mode: string) =>
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', JSON.stringify(mode))
const createTask = (playhouse: Playhouse, title: string, ...context: string[]) =>
  playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, ...context).id
const trimmed = (directory: string, ...args: string[]) => git(directory, ...args).trim()

/** The native fixture's custom folder: a plain folder, not a Git repository. */
function customFolder(playhouse: Playhouse): string {
  const custom = join(playhouse.root, 'fixtures', 'custom-folder')
  mkdirSync(custom, { recursive: true })
  writeFileSync(join(custom, 'playhouse-custom.txt'), 'Custom folder baseline.\n')
  return custom
}

/** A fresh owned bare remote inside the profile. */
function bareRemote(playhouse: Playhouse, name: string): string {
  const remote = join(playhouse.dataDirectory, 'fixtures', name)
  expect(existsSync(remote), 'Each case should use a fresh owned bare remote.').toBe(false)
  mkdirSync(remote, { recursive: true })
  git(remote, 'init', '--bare')
  return remote
}

/** openTask(named:): back to the board if a task is open, then the card opens its conversation. */
async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
  // Pressed where the title is: a card's pull request controls can cover its centre.
  await card(page, title).click({ position: { x: 24, y: 20 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

/** replaceText: a TextField atom's input, its text replaced. */
async function replaceText(page: Page, testID: string, text: string) {
  const input = page.getByTestId(testID).locator('input')
  await expect(input).toBeVisible({ timeout: 5_000 })
  await input.fill(text)
}

/** The open repository settings popover (app.popovers.firstMatch). */
async function expectInlineBounds(page: Page, field: ReturnType<Page['getByTestId']>) {
  const popover = (await settingsPopover(page).boundingBox())!
  const box = (await field.boundingBox())!
  expect(box.x).toBeGreaterThanOrEqual(popover.x)
  expect(box.x + box.width).toBeLessThanOrEqual(popover.x + popover.width)
  expect(await page.evaluate(() => [scrollX, document.documentElement.scrollWidth - innerWidth])).toEqual([0, 0])
}

const settingsPopover = (page: Page) => page.locator('.ph-popover').filter({ has: page.getByTestId('conversation-repository-settings-title') })

const sleep = (milliseconds: number) => new Promise(resolve => setTimeout(resolve, milliseconds))

/**
 * assertOrderedRoots (PlayhouseUITestSupport03): the open task's roots that aren't its repository
 * worktrees are named once each, in order, by the working-folders summary, which never repeats a
 * repository's path or name; with no such folders there is no summary.
 */
async function expectOrderedRoots(page: Page, playhouse: Playhouse, paths: string[]) {
  const title = (await page.getByTestId('task-view-title').textContent()) ?? ''
  const repositories = worktrees(playhouse, playhouse.taskID(title)).map(record => record.worktreePath)
  const contextFolders = paths.filter(path => !repositories.includes(path))
  const summary = page.getByTestId('working-folders-summary')
  if (!contextFolders.length) {
    await expect(summary, 'Repository worktrees should not be repeated as additional working folders.').toHaveCount(0)
    return
  }
  await expect(summary, 'Working folder summary is missing.').toBeVisible({ timeout: 10_000 })
  const text = [await summary.getAttribute('aria-label'), await summary.getAttribute('data-accessibility-value')]
    .filter((part): part is string => !!part).join(' ')
  for (const repositoryPath of repositories) {
    expect(text, 'Repository worktrees should not appear in the additional-folder summary.').not.toContain(repositoryPath)
    expect(text, 'Repository labels should not be duplicated in the additional-folder summary.')
      .not.toContain(repositoryPath.split('/').filter(Boolean).pop()!)
  }
  let searchStart = 0
  for (const path of contextFolders) {
    expect(text.split(path).length - 1, `Folder selection should contain each root once. Expected path: ${path}. Accessibility text: ${text}`).toBe(1)
    const index = text.indexOf(path, searchStart)
    expect(index, `Folders are missing or out of order: ${text}`).toBeGreaterThanOrEqual(0)
    searchStart = index + path.length
  }
}

/**
 * GitHoldBarrier: parks the daemon's Git calls for one repository until released, through
 * scripts/fixtures/git-hold.sh staged as `git` first on the daemon's PATH (gitHoldEnvironment,
 * set before the daemon starts, as makeGitHoldEnvironment is passed to the app).
 */
function gitHoldEnvironment(playhouse: Playhouse): string {
  const directory = join(playhouse.root, 'fixtures', 'git-hold')
  mkdirSync(directory, { recursive: true })
  const wrapper = join(directory, 'git')
  copyFileSync(join(repositoryRoot, 'scripts/fixtures/git-hold.sh'), wrapper)
  chmodSync(wrapper, 0o755)
  playhouse.env.PATH = `${directory}:${playhouse.env.PATH ?? '/usr/bin:/bin'}`
  return directory
}

class GitHoldBarrier {
  private readonly hold: string
  private readonly waiting: string
  private released = false
  constructor(directory: string, repository: string) {
    this.hold = join(directory, 'hold')
    this.waiting = join(directory, 'hold.waiting')
    rmSync(this.waiting, { force: true })
    writeFileSync(this.hold, repository)
  }

  /** Returns once the wrapper has parked a call for the repository. */
  async waitForHeldCall(timeout = 15_000) {
    await expect.poll(() => existsSync(this.waiting), { timeout, intervals: [5], message: 'A Git call for the held repository should reach the wrapper.' }).toBe(true)
  }

  release() {
    if (this.released) return
    this.released = true
    rmSync(this.hold, { force: true })
    rmSync(this.waiting, { force: true })
  }
}

/**
 * GitConfigReadBarrier: the repository's .git/config replaced by a FIFO, so the Git call that
 * reads it waits until the barrier writes the original contents.
 */
class GitConfigReadBarrier {
  private readonly config: string
  private readonly backup: string
  private readonly contents: Buffer
  private writer = -1
  private released = false

  constructor(repository: string) {
    this.config = join(repository, '.git', 'config')
    this.backup = join(repository, '.git', `config.playhouse-test-${process.pid}-${Date.now()}`)
    expect(lstatSync(this.config).isFile(), `Expected an owned regular Git config at ${this.config}`).toBe(true)
    this.contents = readFileSync(this.config)
    renameSync(this.config, this.backup)
    const made = spawnSync('mkfifo', ['-m', '600', this.config], { encoding: 'utf8' })
    if (made.status !== 0) {
      renameSync(this.backup, this.config)
      throw Error(`Could not make the config FIFO: ${made.stderr}`)
    }
  }

  private isFIFO() {
    try { return lstatSync(this.config).isFIFO() } catch { return false }
  }

  private openWriter(): boolean {
    try {
      this.writer = openSync(this.config, constants.O_WRONLY | constants.O_NONBLOCK)
      return true
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ENXIO') return false
      throw error
    }
  }

  async waitForReader(timeout = 15_000) {
    const deadline = Date.now() + timeout
    while (Date.now() < deadline) {
      if (this.openWriter()) return
      await sleep(5)
    }
    throw Error(`Git did not open the owned config FIFO: ${this.config}`)
  }

  async release() {
    if (this.released) return
    if (this.writer < 0 && this.isFIFO()) {
      const deadline = Date.now() + 2_000
      while (Date.now() < deadline && !this.openWriter()) await sleep(5)
    }
    if (this.isFIFO()) rmSync(this.config)
    if (existsSync(this.backup)) renameSync(this.backup, this.config)
    this.released = true
    if (this.writer < 0) return
    try {
      writeSync(this.writer, this.contents)
    } finally {
      closeSync(this.writer)
      this.writer = -1
    }
  }
}

const SEVERAL = 'test_task_repository_add_worktree_keeps_several_worktrees_per_repository'
// case-contract: test_task_repository_add_worktree_keeps_several_worktrees_per_repository | `task repository add-worktree` gives a task another worktree of a repository it already has, created at once on its own new branch (the given name, or a fresh one from the task title), and adding an already attached repository again does the same, so one repository can hold several worktrees, each listed with its own path and branch and persisted across fresh reads. A second worktree on a branch the task already uses is rejected and leaves the task unchanged. While a repository has several worktrees, `--repo` alone no longer picks one: remove, renew, edit and pr link fail with an error naming each worktree path and asking for `--worktree`, and `--worktree <path>`, like the Remove worktree button in the repository chip's settings, removes just that worktree and its folder, while `--repo <path> --all-worktrees` (taken with --repo alone), like the chip's remove badge, removes every worktree of the repository, pending or started, and their folders as one change that a worktree with uncommitted changes refuses whole, removing nothing. The task header shows one chip per repository, naming no branch however many worktrees it has: the chip opens the settings of the repository's active worktree (the newest whose pull request is neither merged nor closed, else the newest), and while the repository has several worktrees a branch menu in those settings lists each and shows the chosen one's settings, editable only while it is pending. Past three repositories one count button opens a menu of all chips, each opening its settings from the button or removed by its badge. The next agent turn lists every worktree mapping and is told to open pull requests with task pr create or register them with task pr link, never to switch a worktree's branch, and to use add-worktree for another branch. `task create` can list a repository more than once: each entry is its own pending worktree, chosen from its chip's branch menu, the further automatic ones waiting as auto 2, auto 3 and so on, so each can be edited or removed on its own (with `--worktree-branch` naming it on the CLI), and starting the task gives each its own branch; giving two of them the same branch is rejected as invalid_argument and creates no task.
test('test_task_repository_add_worktree_keeps_several_worktrees_per_repository', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const codex = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  // Started worktrees without a pull request are looked up on GitHub by the card's probe.
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  const changes = playhouse.repository('changes')
  const alternate = playhouse.repository('alternate')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)

  const taskID = createTask(playhouse, 'Several worktrees UI', '--repo', primary)
  await openTask(page, 'Several worktrees UI')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const first = worktrees(playhouse, taskID)[0]
  expect(first).toBeTruthy()
  const firstBranch = first.branch
  const firstPath = first.worktreePath

  // The chip's settings add another worktree of the same repository on a typed branch.
  const badge = el('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 10_000 })
  const worktreeMenu = el('conversation-repository-worktree-menu')
  await badge.click()
  const branchField = el('conversation-repository-new-worktree-branch')
  await expect(branchField).toBeVisible({ timeout: 5_000 })
  await expect(worktreeMenu, 'A repository with one worktree has no branch menu.').toHaveCount(0)
  await replaceText(page, 'conversation-repository-new-worktree-branch', 'second-line')
  await attachScreenshot(page, SEVERAL, 'repository-settings-offer-another-worktree-on-its-own-branch')
  await attachElementScreenshot(settingsPopover(page), SEVERAL, 'the-repository-settings-add-worktree-section')
  await attachPopoverScreenshot(page, settingsPopover(page), SEVERAL, 'the-repository-settings-popover-with-its-arrow-and-edge')
  await el('conversation-repository-add-worktree-button').click()
  await expect.poll(() => worktrees(playhouse, taskID).length, { timeout: 20_000 }).toBe(2)
  const second = worktrees(playhouse, taskID).at(-1)!
  const secondPath = second.worktreePath
  expect(second.branch).toBe('second-line')
  expect(second.isPending, 'An added worktree is created at once.').toBe(false)
  expect(second.repositoryPath).toBe(first.repositoryPath)
  expect(secondPath).not.toBe(firstPath)
  expect(trimmed(secondPath, 'branch', '--show-current')).toBe('second-line')
  // Both worktrees share the repository's one chip, which names no branch.
  const chipBadges = page.locator('[data-testid^="conversation-repository-badge-"]')
  await expect(badge).toBeVisible({ timeout: 5_000 })
  await expect(chipBadges, 'One chip for the repository.').toHaveCount(1)
  await expect(badge, 'The chip names its repository and no branch.').toHaveAccessibleName('primary')
  await expect(el('conversation-repository-badge-primary-second-line')).toHaveCount(0)
  await attachElementScreenshot(el('conversation-repository-chip-primary'), SEVERAL, 'two-worktrees-of-one-repository-share-one-chip')

  // The chip opens its active (newest) worktree, and the branch menu shows any other.
  const branchValue = el('conversation-repository-branch-value')
  await badge.click()
  await expect(branchValue, 'The chip opens the newest worktree\'s settings.').toContainText('second-line', { timeout: 5_000 })
  await expect(worktreeMenu, 'Several worktrees bring the branch menu.').toBeVisible({ timeout: 5_000 })
  await expect(el('conversation-repository-remove-worktree-button')).toBeVisible()
  await expect(branchValue).toHaveAttribute('data-shown-text', 'second-line')
  await attachScreenshot(page, SEVERAL, 'the-repository-settings-with-its-branch-menu')
  await attachElementScreenshot(settingsPopover(page), SEVERAL, 'settings-of-the-active-worktree-with-the-branch-menu')
  await worktreeMenu.click()
  const firstChoice = el(`conversation-repository-worktree-${firstBranch}`)
  await expect(firstChoice).toBeVisible({ timeout: 5_000 })
  await expect(el('conversation-repository-worktree-second-line')).toBeVisible()
  await attachScreenshot(page, SEVERAL, 'the-branch-menu-lists-every-worktree-of-the-repository')
  await attachRegionScreenshot(page, SEVERAL, [firstChoice, el('conversation-repository-worktree-second-line')], 'the-open-branch-menu')
  await firstChoice.click()
  await expect(branchValue, 'Choosing the first branch shows its settings.').toContainText(firstBranch, { timeout: 5_000 })
  await expect(el('conversation-repository-settings-locked'), 'A started worktree\'s settings stay read-only.').toBeVisible()
  await expect(branchValue).toHaveAttribute('data-shown-text', await branchValue.getAttribute('aria-label') ?? '')
  await attachElementScreenshot(settingsPopover(page), SEVERAL, 'the-first-worktree-settings-chosen-from-the-branch-menu')

  // The same branch again is rejected in the window and leaves the task unchanged.
  await expect(branchField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-new-worktree-branch', 'second-line')
  await el('conversation-repository-add-worktree-button').click()
  const error = el('codex-chat-error')
  await expect(error).toBeVisible({ timeout: 10_000 })
  await expect(error).toContainText("already has a worktree on branch 'second-line'")
  expect(worktrees(playhouse, taskID)).toHaveLength(2)
  await page.keyboard.press('Escape')
  const duplicate = playhouse.cliFailure('task', 'repository', 'add-worktree', taskID, '--repo', primary, '--branch', 'second-line')
  expect(duplicate.status).toBe(2)
  expect(duplicate.code).toBe('invalid_argument')

  // Adding the attached repository again is one more worktree, on a fresh branch.
  const third = (playhouse.cli('task', 'repository', 'add', taskID, '--repo', primary).repositoryWorktrees as Worktree[]).at(-1)!
  const thirdBranch = third.branch
  const thirdPath = third.worktreePath
  expect(thirdBranch).not.toBe(firstBranch)
  expect(thirdBranch.startsWith('several-worktrees-ui'), thirdBranch).toBe(true)
  expect(worktreePaths(playhouse, taskID), 'Every worktree persists.').toEqual([firstPath, secondPath, thirdPath])

  for (const command of [
    ['task', 'repository', 'remove', taskID, '--repo', primary],
    ['task', 'repository', 'renew', taskID, '--repo', primary],
    ['task', 'repository', 'edit', taskID, '--repo', primary, '--branch', 'x', '--branch-from', 'main'],
    ['task', 'pr', 'link', taskID, '--repo', primary, '--url', 'https://github.com/playhouse-test/fixture/pull/1']
  ]) {
    const ambiguous = playhouse.cliFailure(...command)
    expect(ambiguous.status).toBe(2)
    expect(ambiguous.code).toBe('invalid_argument')
    const message = ambiguous.message ?? ''
    expect(message.includes('has 3 worktrees on this task') && message.includes('--worktree'), message).toBe(true)
    for (const path of [firstPath, secondPath, thirdPath]) expect(message).toContain(path)
  }
  expect(worktrees(playhouse, taskID), 'Ambiguous commands change nothing.').toHaveLength(3)

  // The settings' Remove worktree removes just the worktree shown: the newest, third one.
  await badge.click()
  await expect(branchValue).toContainText(thirdBranch, { timeout: 5_000 })
  const removeWorktree = el('conversation-repository-remove-worktree-button')
  await expect(removeWorktree).toBeVisible({ timeout: 5_000 })
  await removeWorktree.click()
  await expect.poll(() => worktreePaths(playhouse, taskID), { timeout: 10_000, message: 'Remove worktree removes only the worktree shown.' })
    .toEqual([firstPath, secondPath])
  await expect(branchValue, 'The settings move to the repository\'s remaining active worktree.').toContainText('second-line', { timeout: 10_000 })
  await expect.poll(() => existsSync(thirdPath), { timeout: 20_000, message: 'Removing a worktree removes its folder.' }).toBe(false)
  await page.keyboard.press('Escape')
  await expect(branchField).toHaveCount(0, { timeout: 5_000 })

  // Past three repositories the header shows one menu for all repositories.
  for (const repository of [secondary, changes, alternate]) playhouse.cli('task', 'repository', 'add', taskID, '--repo', repository)
  const overflow = el('conversation-repository-overflow-button')
  await expect(overflow).toBeVisible({ timeout: 10_000 })
  await expect(overflow).toHaveAttribute('aria-label', '4 repositories')
  const overflowFrame = (await overflow.boundingBox())!
  expect(Math.abs(overflowFrame.height - 28), `The count capsule is as tall as a chip: ${JSON.stringify(overflowFrame)}`).toBeLessThanOrEqual(1)
  expect(overflowFrame.width, `The button stays compact: ${JSON.stringify(overflowFrame)}`).toBeLessThan(130)
  await expect(el('conversation-repository-badge-changes')).toHaveCount(0)
  const alternateBadge = el('conversation-repository-badge-alternate')
  await expect(alternateBadge, 'The fourth repository waits behind the count.').toHaveCount(0)
  expect((await el('task-view-title').boundingBox())!.width, 'The title keeps room beside the chips.').toBeGreaterThan(100)
  await attachScreenshot(page, SEVERAL, 'four-repositories')
  await attachElementScreenshot(el('conversation-repository-chips'), SEVERAL, 'repository-count')
  await overflow.click()
  for (const name of ['primary', 'secondary', 'changes', 'alternate']) {
    await expect(el('conversation-repository-badge-' + name)).toBeVisible()
  }
  await expect(alternateBadge).toBeVisible({ timeout: 5_000 })
  await expect(el('remove-conversation-repository-alternate')).toBeVisible()
  await attachScreenshot(page, SEVERAL, 'all-repositories')
  await attachElementScreenshot(el('conversation-repository-overflow-list'), SEVERAL, 'repository-menu')
  await alternateBadge.click()
  const settingsTitle = el('conversation-repository-settings-title')
  await expect(settingsTitle, 'A listed chip opens its settings.').toHaveText('alternate', { timeout: 5_000 })
  await expect(alternateBadge, 'Opening its settings closes the list.').toHaveCount(0)
  const popoverFrame = (await settingsPopover(page).boundingBox())!
  const anchorFrame = (await overflow.boundingBox())!
  expect(Math.abs((popoverFrame.x + popoverFrame.width / 2) - (anchorFrame.x + anchorFrame.width / 2)),
    'The listed chip\'s settings point at the repository button.').toBeLessThan(popoverFrame.width / 2)
  // The drawn arrow follows floating-ui's placement, so its tip, read from the outline as drawn,
  // stands above the body and points at the repository button even when the popover is pushed in from the
  // window's edge.
  const anchorCenter = anchorFrame.x + anchorFrame.width / 2
  await expect.poll(async () => {
    const body = (await settingsPopover(page).boundingBox())!
    const tip = await settingsPopover(page).locator('.ph-popover-edge').evaluate((path: SVGPathElement) => {
      const matrix = path.getScreenCTM()!
      const length = path.getTotalLength()
      let top = { x: 0, y: Infinity }
      for (let at = 0; at <= length; at += 0.5) {
        const point = new DOMPoint(path.getPointAtLength(at).x, path.getPointAtLength(at).y).matrixTransform(matrix)
        if (point.y < top.y) top = { x: point.x, y: point.y }
      }
      return top
    })
    return tip.y < body.y - 8 && Math.abs(tip.x - anchorCenter) < anchorFrame.width / 2
  }, { timeout: 5_000, message: 'The listed chip\'s settings draw their arrow above the body, pointing at the repository button.' }).toBe(true)
  await attachScreenshot(page, SEVERAL, 'a-listed-chip-settings-open-from-the-plus-one-button')
  await attachElementScreenshot(settingsPopover(page), SEVERAL, 'the-listed-alternate-chip-settings')
  await attachPopoverScreenshot(page, settingsPopover(page), SEVERAL, 'the-listed-chip-settings-arrow-points-at-the-plus-one-button')
  await page.keyboard.press('Escape')
  await expect(settingsTitle).toHaveCount(0, { timeout: 5_000 })
  await overflow.click()
  const removeAlternate = el('remove-conversation-repository-alternate')
  await expect(removeAlternate).toBeVisible({ timeout: 5_000 })
  await removeAlternate.click()
  await expect(overflow, 'With three repositories left the repository menu button goes away.').toHaveCount(0, { timeout: 10_000 })
  for (const repository of [secondary, changes]) playhouse.cli('task', 'repository', 'remove', taskID, '--repo', repository)
  await expect.poll(() => worktreePaths(playhouse, taskID), { timeout: 10_000 }).toEqual([firstPath, secondPath])

  await completeTaskWithFixtureAnswers(playhouse, page, taskID, 'Keep going on both lines.')
  const history = JSON.parse(readFileSync(`${codex}.history`, 'utf8'))
  const instructions = [history.threadStartDeveloperInstructions, ...(history.threadResumeDeveloperInstructions ?? [])]
    .filter((text): text is string => typeof text === 'string').join('\n')
  const repositoryPath = first.repositoryPath
  expect(instructions).toContain(`${repositoryPath} -> ${firstPath}`)
  expect(instructions).toContain(`${repositoryPath} -> ${secondPath}`)
  // The rules name the commands; their usage is in the task agent's help, with this task's ID given.
  expect(instructions).toContain('create one with task repository add-worktree and work in its returned worktreePath')
  expect(instructions).toContain('register it right away with task pr link from that worktree\'s branch')
  expect(instructions).toContain(`This task's ID is ${taskID}.`)
  expect(instructions).toContain(`${playhouse.stored(join(playhouse.bin, 'playhouse-cli'))}' help --for task`)
  expect(instructions).toContain('Never switch the branch checked out in a task worktree')

  // A new task can list one repository twice: each gets its own chip and, once started, its own branch.
  const repeatedID = createTask(playhouse, 'Repeated repository UI', '--repo', primary, '--repo', primary, '--repo', primary)
  expect(worktrees(playhouse, repeatedID).map(record => `${record.branch} ${record.isPending}`)).toEqual(['auto true', 'auto 2 true', 'auto 3 true'])
  await openTask(page, 'Repeated repository UI')
  await expect(badge).toBeVisible({ timeout: 10_000 })
  await expect(chipBadges, 'The three pending worktrees share one chip.').toHaveCount(1)
  await attachScreenshot(page, SEVERAL, 'a-new-task-lists-one-repository-three-times-in-one-chip')

  // Each pending worktree is chosen from the branch menu, then edited or removed on its own.
  await badge.click()
  await expect(worktreeMenu).toBeVisible({ timeout: 5_000 })
  await expect(branchValue, 'The newest pending worktree is the active one.').toHaveText('auto 3', { timeout: 5_000 })
  await worktreeMenu.click()
  await expect(el('conversation-repository-worktree-auto')).toBeVisible({ timeout: 5_000 })
  await expect(el('conversation-repository-worktree-auto 3')).toBeVisible()
  await el('conversation-repository-worktree-auto 2').click()
  await expect(branchValue).toHaveText('auto 2', { timeout: 5_000 })
  const pendingBranchEdit = el('conversation-repository-branch-edit')
  await expect(pendingBranchEdit, 'A pending worktree\'s settings stay editable.').toBeVisible({ timeout: 5_000 })
  await pendingBranchEdit.click()
  await replaceText(page, 'conversation-repository-branch', 'repeated-second-ui')
  await el('conversation-repository-branch-save').click()
  await expect.poll(() => worktrees(playhouse, repeatedID).map(record => record.branch), {
    timeout: 10_000, message: 'Saving the chosen worktree\'s branch changes only that worktree.'
  }).toEqual(['auto', 'repeated-second-ui', 'auto 3'])
  await expect(worktreeMenu, 'The menu names the edited branch.').toHaveAttribute('data-accessibility-value', /repeated-second-ui/, { timeout: 5_000 })
  await attachElementScreenshot(settingsPopover(page), SEVERAL, 'the-second-pending-worktree-chosen-and-renamed')
  await worktreeMenu.click()
  await el('conversation-repository-worktree-auto 3').click()
  await expect(branchValue).toHaveText('auto 3', { timeout: 5_000 })
  await el('conversation-repository-remove-worktree-button').click()
  await expect.poll(() => worktrees(playhouse, repeatedID).map(record => record.branch), {
    timeout: 10_000, message: 'Remove worktree removes only the chosen worktree.'
  }).toEqual(['auto', 'repeated-second-ui'])
  await page.keyboard.press('Escape')
  await completeTaskWithFixtureAnswers(playhouse, page, repeatedID)
  const started = worktrees(playhouse, repeatedID)
  const startedBranches = started.map(record => record.branch)
  expect(new Set(startedBranches).size, `Each worktree starts on its own branch: ${startedBranches}`).toBe(2)
  expect(new Set(started.map(record => record.worktreePath)).size).toBe(2)
  for (const record of started) expect(trimmed(record.worktreePath, 'branch', '--show-current')).toBe(record.branch)
  await expect(badge).toBeVisible({ timeout: 10_000 })
  await badge.click()
  await worktreeMenu.click()
  for (const branch of startedBranches) await expect(el(`conversation-repository-worktree-${branch}`)).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, SEVERAL, 'both-started-worktrees-of-the-repeated-repository-in-its-branch-menu')
  await attachRegionScreenshot(page, SEVERAL, startedBranches.map(branch => el(`conversation-repository-worktree-${branch}`)), 'the-started-worktrees-in-the-branch-menu')
  await page.keyboard.press('Escape')
  await page.keyboard.press('Escape')
  await expect(branchValue).toHaveCount(0, { timeout: 5_000 })

  // The chip's remove badge removes every worktree of the repository as one change,
  // refused whole while any of them has uncommitted changes.
  const startedPaths = started.map(record => record.worktreePath)
  const dirty = join(startedPaths[1], 'uncommitted.txt')
  writeFileSync(dirty, 'keep me\n')
  const removePrimary = el('remove-conversation-repository-primary')
  await removePrimary.click()
  const removeError = el('codex-chat-error')
  await expect(removeError).toBeVisible({ timeout: 15_000 })
  await expect(removeError).toContainText('uncommitted changes')
  expect(worktreePaths(playhouse, repeatedID), 'A refused removal removes no worktree.').toEqual(startedPaths)
  await expect(badge).toBeVisible()
  expect(startedPaths.every(path => existsSync(path))).toBe(true)
  await attachScreenshot(page, SEVERAL, 'removing-the-repository-is-refused-while-a-worktree-has-uncommitted-changes')
  rmSync(dirty)
  await removePrimary.click()
  await expect.poll(() => worktrees(playhouse, repeatedID).length, { timeout: 15_000, message: 'The badge removes both worktrees.' }).toBe(0)
  await expect(badge, 'The repository\'s chip goes away.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => startedPaths.every(path => !existsSync(path)), { timeout: 20_000, message: 'Both worktree folders are removed.' }).toBe(true)
  await attachScreenshot(page, SEVERAL, 'the-remove-badge-removed-both-worktrees-of-the-repository')
  const tasksBefore = (playhouse.cli('board', 'list').tasks as unknown[]).length
  const sameBranch = playhouse.cliFailure('task', 'create', '--title', 'Same branch twice UI', '--prompt', fixtureTaskPrompt,
    '--repo', primary, '--repo', primary, '--branch', `${primary}=twice`)
  expect(sameBranch.status).toBe(2)
  expect(sameBranch.code).toBe('invalid_argument')
  expect(sameBranch.message ?? '').toContain('needs its own branch')
  expect((playhouse.cli('board', 'list').tasks as unknown[]).length, 'A rejected create adds no task.').toBe(tasksBefore)
})

const REMOVAL = 'test_task_repository_removal_preserves_state_on_dirty_worktree'
// case-contract: test_task_repository_removal_preserves_state_on_dirty_worktree | Removing one of two pending repositories leaves the remaining repository in task context and remembered settings, while preserving the removed source repository; the next task restores only the remaining remembered repository. Removing a pending repository preserves other context folders; removing a clean managed worktree through the GUI waits for an active turn, while the task repository API removes it from context immediately and defers clean worktree deletion until the turn releases; a bridge service restart preserves the cleanup intent and a fresh request completes removal, while a deferred cleanup whose worktree was deleted before the restart is cleared once, without a failure, and no later request retries it; if the active turn writes files before release, deferred cleanup preserves that worktree and its changes; a dirty worktree rejects removal and preserves its task record and files.
test('test_task_repository_removal_preserves_state_on_dirty_worktree', async ({ playhouse }) => {
  test.setTimeout(420_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  const alternate = playhouse.repository('alternate')
  const custom = customFolder(playhouse)
  // Killing the core also closes the Electron window that owns it.
  let page = await (await playhouse.launch()).firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const back = async () => {
    await el('back-to-board-button').click()
    await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  }
  const sameTask = (event: Record<string, any>, taskID: string) => String(event.taskID).toUpperCase() === taskID.toUpperCase()
  const events = (name: string, taskID: string) => playhouse.diagnostics().filter(event => event.event === name && sameTask(event, taskID))

  const soleTitle = 'Two repository removal through UI'
  const soleID = createTask(playhouse, soleTitle, '--repo', primary, '--repo', secondary)
  await openTask(page, soleTitle)
  await el('remove-conversation-repository-primary').click()
  await expect.poll(() => worktrees(playhouse, soleID).map(record => record.repositoryPath), {
    timeout: 10_000, message: 'Removing one pending repository should preserve the other attachment.'
  }).toEqual([playhouse.stored(secondary)])
  expect(playhouse.cli('task', 'get', soleID).workspaceRoots).toEqual([playhouse.stored(secondary)])
  expect(existsSync(primary)).toBe(true)
  // assertLastSelectedRepositories: the remembered selection is saved after the chips show.
  await expect.poll(() => playhouse.cli('settings', 'get').lastSelectedRepositories, {
    timeout: 10_000, message: 'lastSelectedRepositories should become the remaining repository.'
  }).toEqual([playhouse.stored(secondary)])

  await back()
  await el('new-task-button').click()
  const restoredTitle = el('empty-conversation-repository-title')
  await expect(restoredTitle, 'A new task should restore the remaining remembered repository.').toBeVisible({ timeout: 5_000 })
  // The remembered selection loads after the empty conversation first renders.
  await expect(restoredTitle, 'A new task should restore the remaining remembered repository.').toHaveAttribute('aria-label', 'secondary', { timeout: 5_000 })
  // The title names the saved repositories while they are still being attached, so the
  // header's chip, which shows once one is attached, can follow it a moment later.
  await expect(el('conversation-repository-badge-secondary'), 'The new task attaches the remaining remembered repository.').toBeVisible({ timeout: 5_000 })
  await expect(el('conversation-repository-badge-primary')).toHaveCount(0)
  await attachScreenshot(page, REMOVAL, 'new-task-restores-only-the-repository-that-remains-selected')

  await back()
  const pendingTitle = 'Pending repository removal through UI'
  const pendingID = createTask(playhouse, pendingTitle, '--repo', primary, '--root', custom)
  await openTask(page, pendingTitle)
  await el('remove-conversation-repository-primary').click()
  await expect.poll(() => worktrees(playhouse, pendingID).length, { timeout: 10_000, message: 'Removing a pending repository should update the persisted task.' }).toBe(0)
  const pendingAfterRemoval = playhouse.cli('task', 'get', pendingID)
  expect(pendingAfterRemoval.workspaceRoots).toEqual([playhouse.stored(custom)])
  expect(pendingAfterRemoval.contextFolders).toEqual([playhouse.stored(custom)])
  expect(existsSync(primary), 'The source repository must remain on disk.').toBe(true)

  await back()
  const cleanTitle = 'Clean active repository removal through API'
  const cleanActiveID = createTask(playhouse, cleanTitle, '--repo', alternate, '--root', custom)
  await openTask(page, cleanTitle)
  await completeTaskWithFixtureAnswers(playhouse, page, cleanActiveID)
  const cleanWorktreePath = repositoryRecord(playhouse, cleanActiveID, alternate)!.worktreePath
  const cleanReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, cleanActiveID))
  const reservations = [cleanReservation]
  try {
    playhouse.cli('task', 'repository', 'remove', cleanActiveID, '--repo', alternate)
    expect(existsSync(cleanWorktreePath)).toBe(true)
    // A second deferred cleanup whose worktree is deleted while no daemon runs.
    await back()
    const goneTitle = 'Missing worktree repository removal through API'
    const goneID = createTask(playhouse, goneTitle, '--repo', alternate, '--root', custom)
    await openTask(page, goneTitle)
    await completeTaskWithFixtureAnswers(playhouse, page, goneID)
    const goneWorktreePath = repositoryRecord(playhouse, goneID, alternate)!.worktreePath
    const goneReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, goneID))
    reservations.push(goneReservation)
    playhouse.cli('task', 'repository', 'remove', goneID, '--repo', alternate)
    const lockDirectory = join(playhouse.dataDirectory, 'conversation-turn-locks')
    const goneIntents = () => (existsSync(lockDirectory) ? readdirSync(lockDirectory) : [])
      .filter(name => name.toUpperCase().startsWith(`${goneID}.`.toUpperCase()) && name.endsWith('.repository-removal.json'))
    expect(goneIntents(), 'The removal waiting for the turn should leave its cleanup intent.').toHaveLength(1)
    const cleanupScheduled = events('workspace.repository.deferred_removal_scheduled', cleanActiveID)[0]
    expect(cleanupScheduled, 'The daemon should record the deferred cleanup it scheduled.').toBeTruthy()
    const bridgePID = Number(cleanupScheduled.processID)
    expect(playhouse.cli<{ processID: number }>('status').processID, 'The profile\'s own daemon should have scheduled the cleanup.').toBe(bridgePID)
    try {
      process.kill(bridgePID, 'SIGKILL')
    } catch (error) {
      expect((error as NodeJS.ErrnoException).code, 'The bridge service should either be killed here or already have exited.').toBe('ESRCH')
    }
    await expect.poll(() => {
      try { process.kill(bridgePID, 0); return false } catch { return true }
    }, { timeout: 5_000, message: 'The bridge service should exit before recovery is tested.' }).toBe(true)
    rmSync(goneWorktreePath, { recursive: true, force: true })
    await cleanReservation.release()
    await goneReservation.release()
    page = await (await playhouse.launch()).firstWindow()
    page.on('pageerror', error => console.error(error))
    await expect(el('board-title')).toBeVisible({ timeout: 15_000 })
    playhouse.cli('task', 'get', cleanActiveID)
    await expect.poll(() => existsSync(cleanWorktreePath), {
      timeout: 10_000, message: 'Deferred cleanup should remove an unchanged managed worktree after the turn releases.'
    }).toBe(false)
    // The cleanup whose worktree is gone drops its intent without running git, so no later request retries it.
    await expect.poll(() => events('workspace.repository.deferred_removal_worktree_missing', goneID).length, {
      timeout: 10_000, message: 'A deferred cleanup whose worktree is already gone should be cleared.'
    }).toBeGreaterThan(0)
    expect(goneIntents(), 'The cleared cleanup should leave no intent for later requests to retry.').toEqual([])
    playhouse.cli('task', 'get', goneID)
    expect(events('workspace.repository.deferred_removal_failed', goneID), 'A missing worktree is not a failed cleanup.').toHaveLength(0)
    expect(events('workspace.repository.deferred_removal_worktree_missing', goneID), 'The cleanup is cleared once, and a later request does not retry it.').toHaveLength(1)
  } finally {
    for (const reservation of reservations) await reservation.release()
  }

  const activeTitle = 'Started repository removal through UI'
  const activeID = createTask(playhouse, activeTitle, '--repo', secondary, '--root', custom)
  await openTask(page, activeTitle)
  await completeTaskWithFixtureAnswers(playhouse, page, activeID)
  const worktreePath = repositoryRecord(playhouse, activeID, secondary)!.worktreePath
  const dirtyFile = join(worktreePath, 'repository-removal-dirty.txt')
  writeFileSync(dirtyFile, 'keep this worktree intact\n')

  const removeButton = el('remove-conversation-repository-secondary')
  await removeButton.click()
  await expect(el('codex-chat-error'), 'Dirty worktree removal should report an error in the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(el('codex-chat-error')).toContainText('uncommitted changes')
  expect(repositoryRecord(playhouse, activeID, secondary)?.worktreePath).toBe(worktreePath)
  expect(existsSync(dirtyFile)).toBe(true)
  await attachScreenshot(page, REMOVAL, 'dirty-worktree-removal-is-refused')

  rmSync(dirtyFile)
  await expect(removeButton, 'The repository can be removed after its worktree is clean.').toBeVisible({ timeout: 5_000 })
  const conversationReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, activeID))
  try {
    await removeButton.click()
    await sleep(250)
    expect(repositoryRecord(playhouse, activeID, secondary),
      'Active-conversation removal should detach the repository immediately while deferring worktree cleanup.').toBeUndefined()
    expect(existsSync(worktreePath)).toBe(true)
    const inFlight = join(worktreePath, 'written-during-removal.txt')
    writeFileSync(inFlight, 'preserve edits made before the turn ended\n')
    await conversationReservation.release()
    await expect.poll(() => worktrees(playhouse, activeID).length, { timeout: 10_000, message: 'Repository removal should update the persisted task.' }).toBe(0)
    await expect.poll(() => events('workspace.repository.deferred_removal_kept_dirty', activeID).length, {
      timeout: 10_000, message: 'Deferred cleanup should report that active-turn edits were preserved.'
    }).toBeGreaterThan(0)
    expect(existsSync(inFlight), 'Deferred cleanup must preserve active-turn edits.').toBe(true)
    const activeAfterRemoval = playhouse.cli('task', 'get', activeID)
    expect(activeAfterRemoval.workspaceRoots).toEqual([playhouse.stored(custom)])
    expect(activeAfterRemoval.contextFolders).toEqual([playhouse.stored(custom)])
    expect(existsSync(worktreePath), 'Deferred cleanup must preserve the worktree containing active-turn edits.').toBe(true)
  } finally {
    await conversationReservation.release()
  }

  await back()
  const apiTitle = 'Active API repository removal through UI'
  const apiTaskID = createTask(playhouse, apiTitle, '--repo', primary)
  await openTask(page, apiTitle)
  await completeTaskWithFixtureAnswers(playhouse, page, apiTaskID)
  const apiWorktreePath = repositoryRecord(playhouse, apiTaskID, primary)!.worktreePath
  const apiReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, apiTaskID))
  try {
    await expect(el('conversation-repository-badge-primary'), 'The repository badge shows before its removal.').toBeVisible({ timeout: 10_000 })
    const removed = playhouse.cli('task', 'repository', 'remove', apiTaskID, '--repo', primary)
    expect(removed.repositoryWorktrees).toHaveLength(0)
    // Before the reservation below is released: the badge goes with the record, not with the worktree.
    await expect(el('conversation-repository-badge-primary'), 'API removal should immediately update the visible repository badges.').toHaveCount(0, { timeout: 5_000 })
    expect(existsSync(apiWorktreePath), 'The active turn worktree must remain until its reservation releases.').toBe(true)
    await attachScreenshot(page, REMOVAL, 'api-removal-updates-the-badges-while-the-turn-holds-the-worktree')
    await apiReservation.release()
    await expect.poll(() => existsSync(apiWorktreePath), {
      timeout: 10_000, message: 'API removal should clean up the worktree after the active reservation releases.'
    }).toBe(false)
  } finally {
    await apiReservation.release()
  }
})

const REMOTE_BRANCH = 'test_task_repository_branch_from_fetches_remote_branch'
// case-contract: test_task_repository_branch_from_fetches_remote_branch | A branch-from that exists only on a Git remote and was never fetched is fetched when repository settings are saved, and the pending record stores its remote-tracking branch; a branch-from missing locally and on every remote is rejected without changing the saved settings; a remote that can't be reached reports the fetch failure instead of a missing branch and also keeps the saved settings; starting the task fetches the remote branch again, so its worktree starts from the remote's latest commit even after the remote branch moved ahead, without making the remote branch the task branch's upstream.
test('test_task_repository_branch_from_fetches_remote_branch', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const primary = playhouse.repository('primary')
  const remoteBranch = 'remote-only/branch-from'
  const trackingRef = `refs/remotes/origin/${remoteBranch}`
  const remote = bareRemote(playhouse, 'branch-from-origin.git')
  const remoteCommit = trimmed(primary, 'commit-tree', 'main^{tree}', '-p', 'main', '-m', 'Create remote-only branch-from fixture commit')
  git(primary, 'remote', 'add', 'origin', remote)
  git(primary, 'push', '--quiet', 'origin', 'main', `${remoteCommit}:refs/heads/${remoteBranch}`)
  // Pushing records the remote-tracking ref; drop it so the branch exists only on the remote.
  git(primary, 'update-ref', '-d', trackingRef)
  expect(trimmed(primary, 'for-each-ref', '--format=%(refname)', trackingRef), 'The remote branch must start unfetched.').toBe('')

  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const title = 'Remote branch-from through UI'
  const taskID = createTask(playhouse, title, '--repo', primary, '--merge-target', `${primary}=main`)
  // This case is about the task's base. Manual mode keeps Review from publishing the task
  // branch to the fixture origin and opening a pull request through an unfixtured gh.
  setPullRequestMode(playhouse, taskID, 'manual')
  await openTask(page, title)
  const badge = el('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 5_000 })

  await badge.click()
  await el('conversation-repository-branch-from-edit').click()
  const branchFromField = el('conversation-repository-branch-from')
  const branchFromSave = el('conversation-repository-branch-from-save')
  await expect(branchFromField).toBeVisible({ timeout: 5_000 })
  await expectInlineBounds(page, branchFromField)
  await replaceText(page, 'conversation-repository-branch-from', remoteBranch)
  await attachScreenshot(page, REMOTE_BRANCH, 'branch-from-names-a-branch-that-exists-only-on-the-remote')
  await branchFromSave.click()
  await expectRepositoryValue(playhouse, taskID, primary, 'branchFrom', `origin/${remoteBranch}`)
  expect(trimmed(primary, 'rev-parse', trackingRef)).toBe(remoteCommit)
  expect(trimmed(primary, 'for-each-ref', '--format=%(refname)', `refs/heads/${remoteBranch}`), 'Fetching must not create a local branch.').toBe('')
  await expect(branchFromField, 'A successful save should leave edit mode.').toHaveCount(0, { timeout: 5_000 })

  const branchFromValue = el('conversation-repository-branch-from-value')
  await expect(branchFromValue).toBeVisible({ timeout: 5_000 })
  await expect(branchFromValue).toHaveText(`origin/${remoteBranch}`)
  await attachScreenshot(page, REMOTE_BRANCH, 'remote-branch-from-is-fetched-and-saved-as-its-remote-tracking-branch')

  await el('conversation-repository-branch-from-edit').click()
  await expect(branchFromField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-branch-from', 'missing-everywhere/branch')
  await branchFromSave.click()
  const error = el('codex-chat-error')
  await expect(error, 'A branch-from missing locally and on the remote should be shown in the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(error).toContainText('missing-everywhere/branch')
  await attachScreenshot(page, REMOTE_BRANCH, 'branch-from-missing-locally-and-on-the-remote-is-rejected')
  expect(repositoryRecord(playhouse, taskID, primary)?.branchFrom, 'Rejecting a missing branch-from must preserve the saved value.').toBe(`origin/${remoteBranch}`)
  await expectInlineBounds(page, branchFromField)
  await expect(branchFromField, 'A rejected value should stay open for correction.').toBeVisible()

  git(primary, 'remote', 'set-url', 'origin', join(playhouse.dataDirectory, 'fixtures', 'unreachable-origin.git'))
  await replaceText(page, 'conversation-repository-branch-from', 'unfetched/branch')
  await branchFromSave.click()
  await expect(error, 'A fetch failure should be reported as such, not as a missing branch.')
    .toContainText("couldn't fetch 'unfetched/branch' from origin", { timeout: 10_000 })
  await attachScreenshot(page, REMOTE_BRANCH, 'unreachable-remote-reports-the-fetch-failure')
  git(primary, 'remote', 'set-url', 'origin', remote)
  expect(repositoryRecord(playhouse, taskID, primary)?.branchFrom, 'A failed fetch must preserve the saved value.').toBe(`origin/${remoteBranch}`)
  // Escape first cancels the open field edit (#173), then a second Escape closes the editor.
  await page.keyboard.press('Escape')
  expect(await page.evaluate(() => scrollX)).toBe(0)
  await expect(branchFromField, 'Escape should first cancel the open field edit.').toHaveCount(0, { timeout: 5_000 })
  await expect(branchFromValue, 'Cancelling the field edit should leave the editor open.').toBeVisible()
  await page.keyboard.press('Escape')
  await expect(branchFromValue, 'Dismissing the editor should close it before the turn starts.').toHaveCount(0, { timeout: 5_000 })

  // The remote branch moves ahead after it was fetched; starting must use the newer commit.
  const newerCommit = trimmed(primary, 'commit-tree', 'main^{tree}', '-p', remoteCommit, '-m', 'Advance remote-only branch-from fixture')
  git(primary, 'push', '--quiet', 'origin', `${newerCommit}:refs/heads/${remoteBranch}`)
  git(primary, 'update-ref', trackingRef, remoteCommit)

  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const started = repositoryRecord(playhouse, taskID, primary)!
  expect(started.isPending).toBe(false)
  expect(started.branchFrom).toBe(`origin/${remoteBranch}`)
  expect(trimmed(started.worktreePath, 'rev-parse', 'HEAD')).toBe(newerCommit)
  expect(trimmed(started.worktreePath, 'config', '--default', '', '--get', `branch.${started.branch}.remote`),
    'The remote branch-from must not become the task branch\'s upstream.').toBe('')
  await attachScreenshot(page, REMOTE_BRANCH, 'task-started-from-the-remote-branch-latest-commit')
})

const FRESH_ORIGIN = 'test_task_repository_default_branch_from_uses_fresh_origin'
// case-contract: test_task_repository_default_branch_from_uses_fresh_origin | With no branch-from given, adding a repository runs no Git: the pending record leaves its branch-from and merge target undecided until its chip's settings open (`task repository resolve`) or the task starts. Opening them saves and shows the defaults, and resolving again leaves them as saved, while resolving a repository the task lacks fails as not found. A repository without an origin remote keeps its local default branch, while a repository whose origin has the default branch resolves to origin's remote-tracking branch as the pending branch-from. Starting the task fetches origin first, so the worktree starts from origin's latest commit even when the local default branch and its remote-tracking ref are stale and the local branch holds unpushed commits, without making the remote branch the task branch's upstream. When origin can't be reached at start, the task still starts from the last fetched origin commit.
test('test_task_repository_default_branch_from_uses_fresh_origin', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const primary = playhouse.repository('primary')
  const custom = customFolder(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const badge = page.getByTestId('conversation-repository-badge-primary')
  const branchFromValue = page.getByTestId('conversation-repository-branch-from-value')
  async function showBranchFrom(taskTitle: string, expected: string, screenshot: string) {
    await openTask(page, taskTitle)
    await expect(badge).toBeVisible({ timeout: 5_000 })
    await badge.click()
    await expect(branchFromValue).toBeVisible({ timeout: 5_000 })
    // Opening the chip's settings is what works the default out with Git.
    await expect(branchFromValue, `The chip's settings should show the resolved default ${expected}.`).toHaveText(expected, { timeout: 10_000 })
    await attachScreenshot(page, FRESH_ORIGIN, screenshot)
    await page.keyboard.press('Escape')
    await expect(branchFromValue, 'Dismissing the editor should close it before the turn starts.').toHaveCount(0, { timeout: 5_000 })
  }

  const localTitle = 'Default branch-from without origin'
  const localTaskID = createTask(playhouse, localTitle, '--repo', primary)
  // Adding the repository runs no Git: its defaults wait until the chip opens or the task starts.
  const undecided = repositoryRecord(playhouse, localTaskID, primary)!
  expect(undecided.branchFrom).toBe('')
  expect(undecided.mergeTarget ?? null).toBeNull()
  await showBranchFrom(localTitle, 'main', 'without-an-origin-the-default-branch-from-stays-local')
  await expectRepositoryValue(playhouse, localTaskID, primary, 'branchFrom', 'main')
  await expectRepositoryValue(playhouse, localTaskID, primary, 'mergeTarget', 'main')
  // Reopening shows the saved defaults; a repository the task lacks has none to resolve.
  await showBranchFrom(localTitle, 'main', 'reopened-settings-keep-the-resolved-branch-from')
  const missing = playhouse.cliFailure('task', 'repository', 'resolve', localTaskID, '--repo', custom)
  expect(missing.status).toBe(3)
  expect(missing.code).toBe('not_found')

  const remote = bareRemote(playhouse, 'default-branch-from-origin.git')
  git(primary, 'remote', 'add', 'origin', remote)
  git(primary, 'push', '--quiet', 'origin', 'main')
  const staleTracking = trimmed(primary, 'rev-parse', 'refs/remotes/origin/main')

  const title = 'Default branch-from from origin'
  const taskID = createTask(playhouse, title, '--repo', primary)
  // Publishing on Review would set the branch's upstream itself and hide a tracked base.
  setPullRequestMode(playhouse, taskID, 'manual')
  const pending = repositoryRecord(playhouse, taskID, primary)!
  expect(pending.isPending).toBe(true)
  expect(pending.branchFrom).toBe('')
  await showBranchFrom(title, 'origin/main', 'with-an-origin-the-default-branch-from-is-origin-branch')
  await expectRepositoryValue(playhouse, taskID, primary, 'branchFrom', 'origin/main')

  // Origin moves ahead without this repository fetching, and local main gains an unpushed commit.
  const clone = join(playhouse.root, 'fixtures', 'default-branch-from-clone')
  git(join(playhouse.root, 'fixtures'), 'clone', '--quiet', '--branch', 'main', remote, clone)
  git(clone, 'config', 'user.name', 'Playhouse Electron Test')
  git(clone, 'config', 'user.email', 'playhouse-electron-test@example.invalid')
  writeFileSync(join(clone, 'origin-only.txt'), 'Landed on origin after the task was created.\n')
  git(clone, 'add', 'origin-only.txt')
  git(clone, 'commit', '-m', 'Origin-only commit')
  git(clone, 'push', '--quiet', 'origin', 'main')
  const originHead = trimmed(clone, 'rev-parse', 'HEAD')
  writeFileSync(join(primary, 'local-only.txt'), 'Unpushed local commit.\n')
  git(primary, 'add', 'local-only.txt')
  git(primary, 'commit', '-m', 'Local-only commit')
  const localHead = trimmed(primary, 'rev-parse', 'main')
  expect(trimmed(primary, 'rev-parse', 'refs/remotes/origin/main')).toBe(staleTracking)

  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const started = repositoryRecord(playhouse, taskID, primary)!
  expect(started.isPending).toBe(false)
  expect(started.branchFrom).toBe('origin/main')
  const worktree = started.worktreePath
  expect(trimmed(worktree, 'rev-parse', 'HEAD')).toBe(originHead)
  expect(existsSync(join(worktree, 'origin-only.txt'))).toBe(true)
  expect(existsSync(join(worktree, 'local-only.txt')), 'The local-only commit must not be the task\'s base.').toBe(false)
  expect(trimmed(primary, 'rev-parse', 'refs/remotes/origin/main')).toBe(originHead)
  expect(trimmed(primary, 'rev-parse', 'main'), 'Starting must not move local main.').toBe(localHead)
  expect(trimmed(worktree, 'config', '--default', '', '--get', `branch.${started.branch}.remote`),
    'The origin base must not become the task branch\'s upstream.').toBe('')
  await attachScreenshot(page, FRESH_ORIGIN, 'task-started-from-origin-latest-commit')

  const offlineTitle = 'Default branch-from while offline'
  const offlineID = createTask(playhouse, offlineTitle, '--repo', primary)
  setPullRequestMode(playhouse, offlineID, 'manual')
  // Never opened, so the first send works the default out as the task starts.
  expect(repositoryRecord(playhouse, offlineID, primary)?.branchFrom).toBe('')
  git(primary, 'remote', 'set-url', 'origin', join(playhouse.dataDirectory, 'fixtures', 'unreachable-origin.git'))
  await openTask(page, offlineTitle)
  await completeTaskWithFixtureAnswers(playhouse, page, offlineID)
  const offlineStarted = repositoryRecord(playhouse, offlineID, primary)!
  expect(offlineStarted.isPending).toBe(false)
  expect(offlineStarted.branchFrom).toBe('origin/main')
  expect(trimmed(offlineStarted.worktreePath, 'rev-parse', 'HEAD')).toBe(originHead)
  await attachScreenshot(page, FRESH_ORIGIN, 'offline-start-uses-the-last-fetched-origin-commit')
})

const STALE_EDIT = 'test_task_repository_edit_rejects_stale_validation_after_removal'
// case-contract: test_task_repository_edit_rejects_stale_validation_after_removal | If a pending repository is removed while its settings are being validated, the stale edit is rejected and the newer repository removal and context root remain saved.
test('test_task_repository_edit_rejects_stale_validation_after_removal', async ({ playhouse }) => {
  test.setTimeout(180_000)
  // The window validates the edit with real Git; the staged wrapper parks that call
  // for this repository so the CLI removal can land first.
  const holdDirectory = gitHoldEnvironment(playhouse)
  const primary = playhouse.repository('primary')
  const custom = customFolder(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Concurrent repository edit'
  const taskID = createTask(playhouse, title, '--repo', primary, '--root', custom)
  await openTask(page, title)
  const badge = page.getByTestId('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 5_000 })
  await badge.click()
  // Opening the settings works the defaults out with Git; let that finish so the
  // barrier below holds the save's own Git call.
  await expectRepositoryValue(playhouse, taskID, primary, 'branchFrom', 'main')
  await page.getByTestId('conversation-repository-branch-edit').click()
  await replaceText(page, 'conversation-repository-branch', 'stale-ui-edit')

  const barrier = new GitHoldBarrier(holdDirectory, primary)
  try {
    await page.getByTestId('conversation-repository-branch-save').click()
    await barrier.waitForHeldCall()
    const removed = playhouse.cli('task', 'repository', 'remove', taskID, '--repo', primary)
    expect(removed.repositoryWorktrees).toHaveLength(0)
    expect(removed.workspaceRoots).toEqual([playhouse.stored(custom)])
    expect(removed.contextFolders).toEqual([playhouse.stored(custom)])
  } finally {
    barrier.release()
  }
  const error = page.getByTestId('codex-chat-error')
  await expect(error, 'The stale repository edit should be reported in the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(error).toContainText(/settings changed/i)
  const fresh = playhouse.cli('task', 'get', taskID)
  expect(fresh.repositoryWorktrees ?? []).toHaveLength(0)
  expect(fresh.workspaceRoots).toEqual([playhouse.stored(custom)])
  expect(fresh.contextFolders).toEqual([playhouse.stored(custom)])
  await attachScreenshot(page, STALE_EDIT, 'concurrent-repository-removal-rejects-a-stale-settings-save')
})

const ROOTS = 'test_task_roots_set_get_order_deduplication_and_validation'
// case-contract: test_task_roots_set_get_order_deduplication_and_validation | Root editing preserves order, removes duplicates, rejects an empty list, and waits for an active conversation turn; a stale Git-folder validation is rejected after a newer folder edit, and the newer roots remain saved.
test('test_task_roots_set_get_order_deduplication_and_validation', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  const custom = customFolder(playhouse)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createTask(playhouse, 'Edit roots', '--repo', primary)
  await openTask(page, 'Edit roots')

  const conversationReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, taskID))
  let expectedRoots: string[]
  try {
    const rootsEdit = playhouse.startCLI({}, 'task', 'roots', 'set', taskID, '--root', secondary, '--root', custom, '--root', primary)
    await sleep(250)
    expect(playhouse.cli('task', 'get', taskID).workspaceRoots,
      'Workspace roots should remain unchanged while a conversation turn holds its reservation.').toEqual([playhouse.stored(primary)])
    await conversationReservation.release()
    const finished = await rootsEdit.finish()
    expect(finished.status, `${finished.stdout} ${finished.stderr}`).toBe(0)
    expectedRoots = finished.response.result.workspaceRoots
  } finally {
    await conversationReservation.release()
  }
  expect(playhouse.cli('task', 'get', taskID).workspaceRoots).toEqual(expectedRoots)
  await expect(page.getByTestId('task-view-title')).toHaveText('Edit roots')
  await expectOrderedRoots(page, playhouse, expectedRoots)

  const duplicateRoots = playhouse.cli('task', 'roots', 'set', taskID, '--root', secondary, '--root', secondary, '--root', custom, '--root', primary)
  const rootsAfterCliEdit = duplicateRoots.workspaceRoots as string[]
  expect(playhouse.cli('task', 'roots', 'get', taskID).roots).toEqual(rootsAfterCliEdit)
  const empty = playhouse.cliFailure('task', 'roots', 'set', taskID)
  expect(empty.status).toBe(2)
  expect(empty.code).toBe('invalid_argument')
  expect(playhouse.cli('task', 'roots', 'get', taskID).roots).toEqual(rootsAfterCliEdit)

  const concurrentTitle = 'Concurrent root edit'
  const concurrentID = createTask(playhouse, concurrentTitle, '--repo', primary)
  // relaunchApp
  await app.close()
  playhouse.apps.splice(playhouse.apps.indexOf(app), 1)
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  // A detached HEAD keeps the repository from being recognized without Git, so the
  // stale request is held inside Git while the newer one lands.
  const detached = join(playhouse.root, 'fixtures', `detached-head-${Date.now()}`)
  git(join(playhouse.root, 'fixtures'), 'clone', '--quiet', secondary, detached)
  git(detached, 'checkout', '--quiet', '--detach')
  const barrier = new GitConfigReadBarrier(detached)
  try {
    const staleProcess = playhouse.startCLI({}, 'task', 'roots', 'set', concurrentID, '--root', detached)
    await barrier.waitForReader()

    await openTask(page, concurrentTitle)
    const newerRecord = playhouse.cli('task', 'roots', 'set', concurrentID, '--root', custom)
    expect(newerRecord.workspaceRoots).toEqual([playhouse.stored(custom)])
    expect(newerRecord.contextFolders).toEqual([playhouse.stored(custom)])
    expect(newerRecord.repositoryWorktrees ?? []).toEqual([])
    // The header follows the newer roots: the removed repository's chip goes.
    await expect(page.getByTestId('conversation-repository-badge-primary')).toHaveCount(0, { timeout: 10_000 })
    await expectOrderedRoots(page, playhouse, [playhouse.stored(custom)])

    await barrier.release()
    const stale = await staleProcess.finish()
    expect(stale.status).toBe(1)
    expect(stale.response.error?.code).toBe('invalid_transition')
  } finally {
    await barrier.release()
  }
  const fresh = playhouse.cli('task', 'get', concurrentID)
  expect(fresh.workspaceRoots).toEqual([playhouse.stored(custom)])
  expect(fresh.contextFolders).toEqual([playhouse.stored(custom)])
  expect(fresh.repositoryWorktrees ?? []).toHaveLength(0)
  await attachScreenshot(page, ROOTS, 'edited-ordered-folders-in-task-conversation')
})

const SETTINGS = 'test_task_repository_settings_validate_persist_and_lock_after_start'
// case-contract: test_task_repository_settings_validate_persist_and_lock_after_start | Pending repository branch, merge-from, and merge-to settings wait for an active conversation turn, then persist across fresh CLI/XPC reads; a field saved while the repository's default branch-from and merge target are still being worked out waits for them and saves the typed value alongside the resolved defaults; invalid settings leave prior values intact, and settings are locked after worktree creation. Each setting is edited in place: the pencil beside a value opens an inline field with a checkmark that saves only that field and keeps the editor open on the saved value, and clicking outside the field or pressing Escape dismisses the edit without saving. The settings popover is wider than before with a larger title, and the repository chip's remove button is a larger target.
test('test_task_repository_settings_validate_persist_and_lock_after_start', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const primary = playhouse.repository('primary')
  // The native fixture's distinct branch-source commit, a valid branch-from and merge target.
  git(primary, 'update-ref', 'refs/heads/branch-source', trimmed(primary, 'commit-tree', 'main^{tree}', '-p', 'main', '-m', 'Create distinct branch-from fixture commit'))
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const title = 'Repository settings through UI'
  const taskID = createTask(playhouse, title, '--repo', primary)
  await openTask(page, title)
  const badge = el('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 5_000 })
  const removeBadge = (await el('remove-conversation-repository-primary').boundingBox())!
  expect(removeBadge.width, "The repository chip's remove button should be an easy target.").toBeGreaterThanOrEqual(20)
  expect(removeBadge.height, "The repository chip's remove button should be an easy target.").toBeGreaterThanOrEqual(20)
  await attachScreenshot(page, SETTINGS, 'repository-chip-with-enlarged-remove-button')

  // Opening the settings works the defaults out; holding the task's operation lock keeps them
  // from being saved, so a field saved meanwhile has to wait for them.
  const undecided = repositoryRecord(playhouse, taskID, primary)!
  expect(undecided.branchFrom).toBe('')
  expect(undecided.mergeTarget ?? null).toBeNull()
  const operationLock = await holdLock(taskOperationLock(playhouse.dataDirectory, taskID))
  const error = el('codex-chat-error')
  try {
    await badge.click()
    const branchValue = el('conversation-repository-branch-value')
    await expect(branchValue).toBeVisible({ timeout: 5_000 })
    await expect(el('conversation-repository-branch-edit')).toBeVisible()
    await sleep(500)
    expect(repositoryRecord(playhouse, taskID, primary)?.branchFrom, "The defaults can't be saved while the task's operation lock is held.").toBe('')
    await el('conversation-repository-branch-edit').click()
    await replaceText(page, 'conversation-repository-branch', 'saved-before-defaults')
    await el('conversation-repository-branch-save').click()
    await sleep(250)
    expect(repositoryRecord(playhouse, taskID, primary)?.branch).toBe('auto')
    await expect(error, 'A field saved before the defaults are known must wait for them, not fail.').toHaveCount(0)
  } finally {
    await operationLock.release()
  }
  await expectRepositoryValue(playhouse, taskID, primary, 'branch', 'saved-before-defaults')
  await expectRepositoryValue(playhouse, taskID, primary, 'branchFrom', 'main')
  await expectRepositoryValue(playhouse, taskID, primary, 'mergeTarget', 'main')
  await expect(el('conversation-repository-branch-from-value'), 'The popover should show the resolved branch-from once it is saved.').toHaveText('main', { timeout: 5_000 })
  await expect(el('conversation-repository-branch-value')).toHaveText('saved-before-defaults')
  await expect(error).toHaveCount(0)
  await attachScreenshot(page, SETTINGS, 'a-branch-saved-before-the-defaults-resolved-keeps-them')
  const initialBranch = 'saved-before-defaults'
  const initialBranchFrom = 'main'
  const settingsTitle = el('conversation-repository-settings-title')
  const branchValue = el('conversation-repository-branch-value')
  const branchEdit = el('conversation-repository-branch-edit')
  expect((await settingsPopover(page).boundingBox())!.width, 'The repository settings popover should be roomier than before.').toBeGreaterThanOrEqual(340)
  expect((await settingsTitle.boundingBox())!.height, 'The repository settings title should use a larger font.').toBeGreaterThanOrEqual(17)
  const valueBox = (await branchValue.boundingBox())!, editBox = (await branchEdit.boundingBox())!
  expect(editBox.x - (valueBox.x + valueBox.width), 'The edit pencil should sit right beside its value.').toBeLessThan(6)
  expect(editBox.width, 'The edit pencil should be an easy target.').toBeGreaterThanOrEqual(20)
  await expect(el('save-conversation-repository-button'), 'Per-field checkmarks replace the popover-wide Save button.').toHaveCount(0)
  await expect(el('remove-conversation-repository-button'), 'Removal moved from the popover to the repository chip badge.').toHaveCount(0)
  await attachScreenshot(page, SETTINGS, 'repository-settings-popover-with-pencils-beside-each-value')
  await attachElementScreenshot(settingsPopover(page), SETTINGS, 'repository-branch-value-and-edit-pencil')

  await branchEdit.click()
  const branchField = el('conversation-repository-branch')
  const branchSave = el('conversation-repository-branch-save')
  await expect(branchField).toBeVisible({ timeout: 5_000 })
  await expectInlineBounds(page, branchField)
  await expect(branchSave, 'Editing a value should show a confirmation checkmark.').toBeVisible()
  const fieldBox = (await branchField.boundingBox())!, saveBox = (await branchSave.boundingBox())!
  expect(saveBox.x, "The checkmark should sit inside the field's trailing edge.").toBeGreaterThan(fieldBox.x)
  expect(Math.abs(saveBox.y + saveBox.height / 2 - (fieldBox.y + fieldBox.height / 2)), 'The checkmark should be inside the field.').toBeLessThan(6)
  await expect(el('conversation-repository-branch-from-save'), 'Only the field being edited shows a checkmark.').toHaveCount(0)
  await replaceText(page, 'conversation-repository-branch', 'invalid branch')
  await expectInlineBounds(page, branchField)
  await expectInlineBounds(page, branchSave)
  await attachScreenshot(page, SETTINGS, 'inline-branch-edit-with-its-confirmation-checkmark')
  await attachElementScreenshot(branchField, SETTINGS, 'inline-branch-field-and-confirmation-control')
  await branchSave.click()
  await expect(error, 'Invalid branch settings should be shown in the conversation.').toBeVisible({ timeout: 10_000 })
  expect(repositoryRecord(playhouse, taskID, primary)?.branch).toBe(initialBranch)
  await expect(branchField, 'A rejected value should stay open for correction.').toBeVisible()

  const reservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, taskID))
  try {
    await replaceText(page, 'conversation-repository-branch', 'conversation-edited')
    await branchSave.click()
    await sleep(250)
    expect(repositoryRecord(playhouse, taskID, primary)?.branch,
      'Repository settings should remain unchanged while a conversation turn holds its reservation.').toBe(initialBranch)
  } finally {
    await reservation.release()
  }
  await expectRepositoryValue(playhouse, taskID, primary, 'branch', 'conversation-edited')
  await expect(branchField, 'A confirmed value should leave edit mode.').toHaveCount(0, { timeout: 10_000 })
  await expect(branchValue, 'The editor should stay open on the saved value.').toHaveText('conversation-edited')

  const branchFromField = el('conversation-repository-branch-from')
  const branchFromValue = el('conversation-repository-branch-from-value')
  await el('conversation-repository-branch-from-edit').click()
  await expect(branchFromField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-branch-from', 'discarded-edit')
  // The title lets clicks through to its header row, as the native click at its centre lands outside the field.
  await settingsTitle.click({ force: true })
  await expect(branchFromField, 'Clicking outside the field should dismiss the edit.').toHaveCount(0, { timeout: 5_000 })
  await expect(branchFromValue, 'A dismissed edit must not change the shown value.').toHaveText(initialBranchFrom)
  await sleep(250)
  expect(repositoryRecord(playhouse, taskID, primary)?.branchFrom, 'A dismissed edit must not be saved.').toBe(initialBranchFrom)
  await attachScreenshot(page, SETTINGS, 'clicking-outside-the-field-dismisses-the-edit-unsaved')

  await el('conversation-repository-branch-from-edit').click()
  await expect(branchFromField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-branch-from', 'escaped-edit')
  await page.keyboard.press('Escape')
  await expect(branchFromField, 'Escape should dismiss the edit.').toHaveCount(0, { timeout: 5_000 })
  await expect(branchFromValue, 'An escaped edit must not change the shown value.').toHaveText(initialBranchFrom)
  await sleep(250)
  expect(repositoryRecord(playhouse, taskID, primary)?.branchFrom, 'An escaped edit must not be saved.').toBe(initialBranchFrom)
  await attachScreenshot(page, SETTINGS, 'escape-dismisses-the-edit-unsaved')

  await el('conversation-repository-branch-from-edit').click()
  await expect(branchFromField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-branch-from', 'branch-source')
  await el('conversation-repository-branch-from-save').click()
  await expectRepositoryValue(playhouse, taskID, primary, 'branchFrom', 'branch-source')
  expect(repositoryRecord(playhouse, taskID, primary)?.branch, 'Saving one field must keep the others.').toBe('conversation-edited')
  await expect(branchFromField).toHaveCount(0, { timeout: 5_000 })

  const mergeTargetField = el('conversation-repository-merge-target')
  const mergeTargetSave = el('conversation-repository-merge-target-save')
  await el('conversation-repository-merge-target-edit').click()
  await expect(mergeTargetField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-merge-target', 'branch-source')
  await mergeTargetSave.click()
  await expectRepositoryValue(playhouse, taskID, primary, 'mergeTarget', 'branch-source')
  await expect(mergeTargetField).toHaveCount(0, { timeout: 5_000 })
  await el('conversation-repository-merge-target-edit').click()
  await expect(mergeTargetField).toBeVisible({ timeout: 5_000 })
  await replaceText(page, 'conversation-repository-merge-target', 'missing-local-branch')
  await mergeTargetSave.click()
  await expect(error, 'An invalid merge target should be shown in the conversation.').toBeVisible({ timeout: 10_000 })
  expect(repositoryRecord(playhouse, taskID, primary)?.mergeTarget, 'Rejecting an invalid merge target must preserve the saved value.').toBe('branch-source')
  await replaceText(page, 'conversation-repository-merge-target', 'branch-source')
  await mergeTargetSave.click()
  await expectRepositoryValue(playhouse, taskID, primary, 'mergeTarget', 'branch-source')
  await expect(mergeTargetField, 'A successful save should leave edit mode.').toHaveCount(0, { timeout: 5_000 })
  await attachScreenshot(page, SETTINGS, 'saved-repository-settings-stay-visible-in-the-open-popover')

  // Reopen the popover so the values come from the saved record.
  await el('task-view-title').click()
  await expect(branchValue, 'Clicking outside the popover should close it.').toHaveCount(0, { timeout: 5_000 })
  await badge.click()
  await expect(branchValue).toHaveText('conversation-edited', { timeout: 5_000 })
  await expect(branchFromValue).toHaveText('branch-source')
  await expect(el('conversation-repository-merge-target-value')).toHaveText('branch-source')
  expect(repositoryRecord(playhouse, taskID, primary)?.isPending).toBe(true)
  await page.keyboard.press('Escape')
  await expect(branchValue).toHaveCount(0, { timeout: 5_000 })

  // Manual mode keeps Review from publishing the task branch through an unfixtured gh.
  setPullRequestMode(playhouse, taskID, 'manual')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await expect.poll(() => repositoryRecord(playhouse, taskID, primary)?.isPending, { timeout: 10_000 }).toBe(false)
  await badge.click()
  await expect(el('conversation-repository-settings-locked')).toBeVisible({ timeout: 5_000 })
  await expect(el('conversation-repository-branch-edit')).toHaveCount(0)
  await expect(el('conversation-repository-branch-save')).toHaveCount(0)
  await attachScreenshot(page, SETTINGS, 'repository-settings-locked-after-the-task-starts')
  const locked = playhouse.cliFailure('task', 'repository', 'edit', taskID, '--repo', primary, '--branch', 'changed-after-start',
    '--branch-from', 'branch-source', '--merge-target', 'branch-source')
  expect(locked.code).toBe('invalid_transition')
  const final = repositoryRecord(playhouse, taskID, primary)!
  expect(final.branch).toBe('conversation-edited')
  expect(final.branchFrom).toBe('branch-source')
  expect(final.mergeTarget).toBe('branch-source')
  expect(final.isPending).toBe(false)
})
