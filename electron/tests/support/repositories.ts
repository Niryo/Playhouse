import type { Locator, Page } from '@playwright/test'
import { existsSync, mkdirSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { git } from './git'
import { holdLock, type HeldLock } from './locks'
import { decodePNG, pixel } from './pixels'
import { expect, type Playhouse } from './playhouse'

/**
 * The native UI cases' repository fixture (scripts/prepare-e2e-fixture.py, loaded by
 * WorkspaceFixture) inside the profile: the suggestion folder `suggested-parent` with primary (and
 * its ignored nested repository), group/secondary, alternate-parent/alternate, changes, a plain
 * custom folder and a symlink to a repository outside it, plus an empty Git repository beside it.
 * Every path is given as the daemon reports it (Playhouse.stored), so the CLI's answers and the
 * picker's rows compare with it directly.
 */
export type RepositoryFixture = {
  root: string; parent: string; primary: string; secondary: string; alternate: string; alternateParent: string
  custom: string; changes: string; nested: string; linkedOutside: string; existingWorktree: string; emptyGitRepository: string
}

function createRepository(repository: string, files: Record<string, string>) {
  mkdirSync(repository, { recursive: true })
  for (const [name, contents] of Object.entries(files)) writeFileSync(join(repository, name), contents)
  git(repository, 'init', '--initial-branch=main')
  git(repository, 'config', 'user.name', 'Playhouse Bridge Test')
  git(repository, 'config', 'user.email', 'playhouse-bridge-test@example.invalid')
  git(repository, 'add', '.')
  git(repository, 'commit', '-m', 'Create clean Playhouse bridge test fixture')
  const branchSource = git(repository, 'commit-tree', 'main^{tree}', '-p', 'main', '-m', 'Create distinct branch-from fixture commit').trim()
  git(repository, 'update-ref', 'refs/heads/branch-source', branchSource)
  expect(git(repository, 'status', '--porcelain'), `Fixture repository ${repository} is clean after its commit.`).toBe('')
}

/** Builds the fixture once per profile (its folder is inside the profile, which close() removes). */
export function repositoryFixture(playhouse: Playhouse): RepositoryFixture {
  const root = join(playhouse.root, 'fixtures', 'workspace')
  const parent = join(root, 'suggested-parent')
  const paths = {
    root, parent,
    primary: join(parent, 'primary'),
    nested: join(parent, 'primary', 'nested'),
    secondary: join(parent, 'group', 'secondary'),
    alternateParent: join(parent, 'alternate-parent'),
    alternate: join(parent, 'alternate-parent', 'alternate'),
    custom: join(parent, 'custom-folder'),
    changes: join(parent, 'changes'),
    linkedOutside: join(parent, 'linked-outside'),
    existingWorktree: join(root, 'existing-worktree'),
    emptyGitRepository: join(root, 'empty-git-repo')
  }
  if (!existsSync(parent)) {
    const external = join(root, 'outside-parent', 'linked-outside')
    mkdirSync(parent, { recursive: true })
    createRepository(paths.primary, { '.gitignore': 'nested/\n', 'playhouse-primary.txt': 'Primary baseline.\n' })
    git(paths.primary, 'worktree', 'add', '-b', 'ui-existing-worktree', paths.existingWorktree, 'main')
    createRepository(paths.nested, { 'nested-note.txt': 'Nested baseline.\n' })
    createRepository(paths.secondary, { 'playhouse-secondary.txt': 'Secondary baseline.\n' })
    createRepository(external, { 'external-note.txt': 'Outside baseline.\n' })
    createRepository(paths.alternate, { 'alternate-note.txt': 'Alternate baseline.\n' })
    createRepository(paths.changes, {
      'staged.txt': 'Staged baseline.\n', 'shared.txt': 'Shared baseline.\n', 'working.txt': 'Working baseline.\n',
      'deleted.txt': 'Deleted baseline.\n', 'staged-deleted.txt': 'Staged deletion baseline.\n', 'syntax.json': '{"value":"baseline"}\n'
    })
    mkdirSync(paths.emptyGitRepository, { recursive: true })
    git(paths.emptyGitRepository, 'init', '--initial-branch=main')
    mkdirSync(paths.custom, { recursive: true })
    writeFileSync(join(paths.custom, 'playhouse-custom.txt'), 'Custom folder baseline.\n')
    const unavailable = join(parent, 'unavailable-folder')
    mkdirSync(unavailable, { recursive: true })
    writeFileSync(join(unavailable, 'availability-note.txt'), 'Temporarily unavailable folder baseline.\n')
    symlinkSync(external, paths.linkedOutside, 'dir')
  }
  return Object.fromEntries(Object.entries(paths).map(([key, path]) => [key, playhouse.stored(path)])) as RepositoryFixture
}

/**
 * RepositoryAllocationLockBarrier: holds the repository's allocation lock from another process.
 * The lock is named by the FNV-1a hash of the canonical path (RepositoryAllocationLock.fileName),
 * which resolves symbolic links and, as Foundation does, drops the /private of /private/var.
 */
export function holdRepositoryAllocationLock(playhouse: Playhouse, repository: string): Promise<HeldLock> {
  const canonical = playhouse.stored(realpathSync(repository))
  let hash = 14695981039346656037n
  for (const byte of Buffer.from(canonical, 'utf8')) hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 1099511628211n)
  return holdLock(join(playhouse.dataDirectory, 'repository-allocation-locks', `${hash.toString(16).padStart(16, '0')}.lock`))
}

/** The task's attached source repositories, in order (the native attachedPaths). */
export const attachedPaths = (playhouse: Playhouse, taskID: string): string[] =>
  ((playhouse.cli('task', 'get', taskID).repositoryWorktrees ?? []) as { repositoryPath: string }[]).map(record => record.repositoryPath)

/** settings get's lastSelectedRepositories. */
export const lastSelectedRepositories = (playhouse: Playhouse): string[] | undefined =>
  playhouse.cli('settings', 'get').lastSelectedRepositories

/** assertLastSelectedRepositories: the selection is written after the chip shows, so wait for it. */
export async function expectLastSelectedRepositories(playhouse: Playhouse, expected: string[]) {
  await expect.poll(() => lastSelectedRepositories(playhouse), { timeout: 10_000, message: `lastSelectedRepositories should become ${expected}.` })
    .toEqual(expected)
}

/** board list's newest task (tasksFromBoardList().first). */
export function newestBoardTask(playhouse: Playhouse): Record<string, any> {
  const tasks = playhouse.cli<{ tasks: Record<string, any>[] }>('board', 'list').tasks
  expect(tasks.length, 'The board lists the new task.').toBeGreaterThan(0)
  return tasks[0]
}

/** The search field's input; its test ID names the field around it. */
export const searchInput = (page: Page) => page.getByTestId('conversation-repository-search').locator('input')

/** replaceText: selects the field's text and types over it (an empty text clears it). */
export async function replaceText(page: Page, field: Locator, text: string) {
  await field.click()
  await page.keyboard.press('ControlOrMeta+a')
  if (text) await page.keyboard.type(text)
  else await page.keyboard.press('Backspace')
}

/** openNewTaskConversation: New Task opens an empty conversation, picker closed, composer focused. */
export async function openNewTaskConversation(page: Page) {
  await expect(page.getByTestId('new-task-button')).toBeEnabled({ timeout: 15_000 })
  await page.getByTestId('new-task-button').click()
  await expect(page.getByTestId('empty-conversation'), 'New Task should create and open an empty conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-search'), 'A new conversation should keep its repository picker closed.').toHaveCount(0)
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'A new conversation should focus the chat composer.').toBeFocused({ timeout: 10_000 })
  await page.keyboard.type('x')
  await expect(composer, 'The chat composer should receive keyboard input immediately.').toHaveText('x')
  await page.keyboard.press('Backspace')
  await expect(composer, 'The focus check should leave the new composer empty.').toHaveText('')
  await expect(page.getByTestId('create-task-button'), 'Direct creation should not show the New Task sheet.').toHaveCount(0)
}

/** chooseRepositorySuggestion: picks a repository in the conversation's picker, opening it when closed. */
export async function chooseRepositorySuggestion(page: Page, name: string) {
  if (!(await page.getByTestId('conversation-repository-search').count())) await page.getByTestId('add-conversation-repository-button').click()
  await expect(page.getByTestId('conversation-repository-search'), 'The conversation picker should be open before choosing a repository.').toBeVisible({ timeout: 5_000 })
  await searchInput(page).click()
  await page.keyboard.type(name)
  await page.getByTestId(`conversation-repository-suggestion-${name}`).click({ timeout: 10_000 })
  await expect(page.getByTestId(`conversation-repository-badge-${name}`), 'The selected repository should appear in the conversation header.').toBeVisible({ timeout: 10_000 })
}

/**
 * saveNewTaskPromptAndReturnToBoard: types the new task's prompt and goes Back at once, which must
 * save it. The task is renamed first, so Back doesn't start naming it from the draft.
 */
export async function saveNewTaskPromptAndReturnToBoard(playhouse: Playhouse, page: Page, title: string, prompt: string): Promise<string> {
  const taskID = playhouse.tasks()[0].id
  playhouse.cli('task', 'rename', taskID, '--title', title)
  await page.getByTestId('message-composer').click()
  await page.keyboard.type(prompt)
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title'), 'Returning to the board should preserve the automatically saved prompt.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => playhouse.cli('task', 'get', taskID).savedPrompt, { timeout: 10_000, message: 'Going Back right after typing keeps the prompt.' }).toBe(prompt)
  await expect(page.getByRole('button', { name: title, exact: true }), 'The created task should be visible with its deterministic test title.').toBeVisible({ timeout: 10_000 })
  return taskID
}

/**
 * repositoryTitleHasColor: more than three of the heading's pixels in the appearance's title color,
 * orange in dark and indigo in light.
 */
export async function titleHasColor(title: Locator, appearance: 'dark' | 'light'): Promise<boolean> {
  const bitmap = decodePNG(await title.screenshot({ scale: 'css', animations: 'disabled' }))
  let matching = 0
  for (let y = 0; y < bitmap.height; y++) {
    for (let x = 0; x < bitmap.width; x++) {
      const [r, g, b] = pixel(bitmap, x, y).map(channel => channel / 255)
      const match = appearance === 'dark'
        ? r > 0.65 && g > 0.25 && r > g * 1.3 && b < 0.25
        : b > r * 1.5 && b > g * 1.2 && g > 0.18
      if (match) matching++
    }
  }
  return matching > 3
}

/** Waits for the heading to take the appearance's color, which the open window follows by itself. */
export async function expectTitleColor(page: Page, title: Locator, appearance: 'dark' | 'light', message: string) {
  await expect.poll(() => titleHasColor(title, appearance), { timeout: 10_000, message }).toBe(true)
}

/** How many of a capture's pixels are drawn in the accent blue (the native accentPixels). */
export function accentPixels(png: Buffer): number {
  const bitmap = decodePNG(png)
  let count = 0
  for (let y = 0; y < bitmap.height; y++)
    for (let x = 0; x < bitmap.width; x++) {
      const [r, , b] = pixel(bitmap, x, y)
      if ((b - r) / 255 > 0.3) count++
    }
  return count
}

/** How far two captures of the same element differ, per color channel, 0…1 (the native meanDifference). */
export function meanDifference(first: Buffer, second: Buffer): number {
  const a = decodePNG(first), b = decodePNG(second)
  const width = Math.min(a.width, b.width), height = Math.min(a.height, b.height)
  let total = 0
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++) {
      const left = pixel(a, x, y), right = pixel(b, x, y)
      for (let channel = 0; channel < 3; channel++) total += Math.abs(left[channel] - right[channel]) / 255
    }
  return total / Math.max(1, width * height * 3)
}
