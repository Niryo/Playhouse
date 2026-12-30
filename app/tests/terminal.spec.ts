import { mkdirSync, realpathSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { git } from './support/git'
import { decodePNG } from './support/pixels'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { settleFixturePrompt } from './support/transcript'

/**
 * The task terminal (PlayhouseUITests+Cases24): the sidebar's command row and its terminal
 * button, the panel that floats over the conversation's right edge, a shell per created worktree
 * (run by node-pty in the main process and drawn by xterm.js), its Clear Dark and Clear Light
 * colors, the resizable width that is remembered, exit and Restart, the missing-worktree error
 * with Try Again, and the split for a task with several repositories. The launch comes from the
 * daemon's `task terminal`, the CLI's; no provider is involved.
 */

type Worktree = { repositoryPath: string; worktreePath: string; isPending: boolean }

function repository(playhouse: Playhouse, name: string): string {
  const directory = join(playhouse.root, 'fixtures', name)
  mkdirSync(directory, { recursive: true })
  writeFileSync(join(directory, 'README.md'), `${name}\n`)
  git(directory, 'init', '--initial-branch=main')
  git(directory, 'config', 'user.name', 'Playhouse UI Test')
  git(directory, 'config', 'user.email', 'playhouse-ui-test@example.invalid')
  git(directory, 'add', 'README.md')
  git(directory, 'commit', '-m', 'Baseline')
  return directory
}

const worktrees = (playhouse: Playhouse, taskID: string) => (playhouse.cli('task', 'get', taskID).repositoryWorktrees ?? []) as Worktree[]
const createTask = (playhouse: Playhouse, title: string) => playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt).id
function addRepository(playhouse: Playhouse, taskID: string, repository: string): Worktree {
  const added = playhouse.cli<{ repositoryWorktrees: Worktree[] }>('task', 'repository', 'add', taskID, '--repo', repository)
  return added.repositoryWorktrees.find(record => record.repositoryPath === playhouse.stored(repository))!
}

async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
  await card(page, title).click({ position: { x: 24, y: 20 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

/** The shell's output as the lines it wrote (the view's accessibility value natively). */
const terminalText = (terminal: Locator) => terminal.evaluate(element => (element as HTMLElement & { logicalText(): string }).logicalText())
/** terminalNumber(after:in:): the digits after `prefix` in the shell's output, up to the `;` the commands print. */
async function terminalNumber(terminal: Locator, prefix: string): Promise<string | undefined> {
  const text = await terminalText(terminal)
  const escaped = prefix.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
  return new RegExp(`${escaped}(\\d+);`).exec(text)?.[1]
}

/** Types a command line into a pane's shell. */
async function run(page: Page, terminal: Locator, command: string) {
  await terminal.click()
  await page.keyboard.type(command)
  await page.keyboard.press('Enter')
}

/** screenshotContains(srgb:in:): whether any pixel of the element is within `tolerance` of the color. */
async function contains(terminal: Locator, [r, g, b]: [number, number, number], tolerance = 6): Promise<boolean> {
  const bitmap = decodePNG(await terminal.screenshot({ animations: 'disabled' }))
  for (let index = 0; index < bitmap.rgba.length; index += 4) {
    if (Math.abs(bitmap.rgba[index] - r) <= tolerance && Math.abs(bitmap.rgba[index + 1] - g) <= tolerance &&
      Math.abs(bitmap.rgba[index + 2] - b) <= tolerance) return true
  }
  return false
}

const box = async (locator: Locator) => (await locator.boundingBox())!
/** The shell processes among `pids` that are still running. */
const running = (pids: (string | undefined)[]) => pids.map(Number).filter(pid => { try { process.kill(pid, 0); return true } catch { return false } })

/** The column count the shell's pty reports, which follows the pane's size. */
async function shellColumns(page: Page, terminal: Locator, tag: string): Promise<number> {
  await run(page, terminal, `printf '${tag}=%s;\\n' "$(tput cols)"`)
  await expect.poll(() => terminalNumber(terminal, `${tag}=`), { timeout: 10_000 }).toBeDefined()
  return Number(await terminalNumber(terminal, `${tag}=`))
}

const OPENS = 'test_task_terminal_opens_shell_in_task_worktree'
// case-contract: test_task_terminal_opens_shell_in_task_worktree | Each task's sidebar ends in a command row whose buttons sit at its right edge; it holds a terminal button. Above the row, the Changes section fills the column, so its empty notice sits centred between the section's header and the row. The terminal only ever opens in the task's created repository worktree, never in its source repository or a context folder, and never creates a worktree itself: while the task's worktree is still pending, or the task has no repository, the button is disabled and the CLI reports terminal_unavailable without creating the worktree, and the button enables in the open conversation once the worktree is created. The CLI reports how the terminal starts: the account's executable login shell with -l in that worktree, with TERM=xterm-256color and PLAYHOUSE_TASK_ID set, and the same answer on a fresh CLI/XPC connection; running that shell in that folder prints the worktree path and the task ID. Clicking the button slides a terminal panel in from the window's right edge, floating over the conversation's right side without moving or resizing the conversation, whose shell runs in the task's worktree with the task ID in its environment and which uses macOS Terminal's Clear Dark ANSI palette (such as its blue, distinct from the emulator's own default) on a solid black background, switching to the Clear Light profile's white background and blue when the app's appearance turns light and back when it returns to dark; hiding the panel keeps the same shell, so reopening it reaches the same process. Hovering the panel's left border shows the left-right resize cursor, and dragging it resizes the panel against the right edge, between a 320-point minimum and leaving 260 points of conversation uncovered, without resizing the conversation, and reopening the panel keeps the dragged width. Typing exit shows that the shell exited, and Restart starts a new shell, with a different process, in the same worktree. A task whose worktree no longer exists reports terminal_unavailable from the CLI, and the panel shows that error with a Try Again action that opens the shell once the worktree is back; an unknown task ID and the standalone chat's ID are not_found, and the standalone chat offers no terminal button.
test('test_task_terminal_opens_shell_in_task_worktree', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const source = repository(playhouse, 'terminal-repository')
  const second = repository(playhouse, 'terminal-second-repository')

  // A task whose worktree is created: a titled task prepares it as soon as its repository is added.
  const taskID = createTask(playhouse, 'Terminal Task')
  const record = addRepository(playhouse, taskID, source)
  expect(record.isPending).toBe(false)
  const worktree = record.worktreePath
  const launch = playhouse.cli('task', 'terminal', taskID)
  // The record may keep /private where the launch drops it for /tmp and /var, so both are resolved.
  expect(realpathSync(launch.directory), 'The terminal launches in the task worktree.').toBe(realpathSync(worktree))
  expect(launch.environment.PLAYHOUSE_TASK_ID).toBe(taskID)
  expect(launch.environment.TERM).toBe('xterm-256color')
  expect(launch.arguments).toEqual(['-l'])
  expect(playhouse.cli('task', 'terminal', taskID), 'A fresh CLI connection reports the same launch.').toEqual(launch)

  // A task whose worktree is still pending: named and created only when the task starts.
  const pendingTaskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Pending Terminal Task', '--prompt', fixtureTaskPrompt, '--repo', source).id
  expect(worktrees(playhouse, pendingTaskID)[0]?.isPending, 'A repository given at creation stays pending until the task starts.').toBe(true)
  expect(playhouse.cliFailure('task', 'terminal', pendingTaskID)).toMatchObject({ code: 'terminal_unavailable' })
  expect(worktrees(playhouse, pendingTaskID)[0]?.isPending, 'Asking for a terminal does not create the worktree.').toBe(true)
  const folder = join(playhouse.root, 'fixtures', 'terminal-folder')
  mkdirSync(folder, { recursive: true })
  playhouse.cli('task', 'create', '--title', 'No Repository Terminal', '--prompt', fixtureTaskPrompt, '--root', folder)
  expect(playhouse.cliFailure('task', 'terminal', playhouse.taskID('No Repository Terminal'))).toMatchObject({ code: 'terminal_unavailable' })
  expect(playhouse.cliFailure('task', 'terminal', '00000000-0000-0000-0000-000000000000')).toMatchObject({ code: 'not_found' })

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  const toggle = el('toggle-terminal-button')

  await openTask(page, 'Pending Terminal Task')
  await expect(toggle).toBeVisible({ timeout: 10_000 })
  await expect(toggle, "The terminal button stays disabled until the task's worktree is created.").toBeDisabled()
  await toggle.click({ force: true })
  await expect(el('task-terminal-panel'), 'A disabled button opens no panel.').toHaveCount(0)
  expect(worktrees(playhouse, pendingTaskID)[0].isPending, 'Clicking it does not create the worktree.').toBe(true)
  await attachScreenshot(page, OPENS, "Terminal button disabled until the task's worktree exists")
  // Creating the worktree, as a task's start does, enables the button in the open conversation.
  addRepository(playhouse, pendingTaskID, second)
  await expect(toggle, 'The button enables once the worktree exists.').toBeEnabled({ timeout: 10_000 })

  await openTask(page, 'No Repository Terminal')
  await expect(toggle).toBeVisible({ timeout: 10_000 })
  await expect(toggle, 'A task with no repository has no worktree, so no terminal.').toBeDisabled()

  await openTask(page, 'Terminal Task')
  const sidebar = el('task-sidebar')
  const commandRow = el('sidebar-command-row')
  await expect(toggle).toBeEnabled({ timeout: 10_000 })
  await expect(commandRow).toBeVisible()
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Hidden')
  await expect(el('task-terminal-panel'), 'The terminal stays hidden until the button opens it.').toHaveCount(0)
  await expect(commandRow.getByTestId('toggle-terminal-button'), 'The terminal button belongs to the command row.').toBeVisible()
  await expect(el('workspace-changes-empty')).toBeVisible({ timeout: 10_000 })
  const toggleBox = await box(toggle), sidebarBox = await box(sidebar)
  const emptyBox = await box(el('workspace-changes-empty')), headerBox = await box(el('workspace-changes-section-header'))
  expect(toggleBox.y, 'The command row sits below the Changes list.').toBeGreaterThan(emptyBox.y + emptyBox.height)
  // The section fills the column down to the command row, so its notice sits in the middle of that room.
  expect(Math.abs(emptyBox.y + emptyBox.height / 2 - (headerBox.y + headerBox.height + toggleBox.y) / 2),
    'The Changes notice is centred between the section header and the command row.').toBeLessThanOrEqual(30)
  expect(Math.abs(toggleBox.y + toggleBox.height - (sidebarBox.y + sidebarBox.height)), 'The command row is the sidebar\'s bottom row.').toBeLessThanOrEqual(10)
  expect(Math.abs(toggleBox.x + toggleBox.width - (sidebarBox.x + sidebarBox.width)), 'Command row buttons align to the right.').toBeLessThanOrEqual(14)
  expect(toggleBox.x, 'The terminal button sits on the right half of the sidebar.').toBeGreaterThan(sidebarBox.x + sidebarBox.width / 2)
  await attachScreenshot(page, OPENS, 'Sidebar command row with the terminal button on the right')

  const windowWidth = await page.evaluate(() => innerWidth)
  // The whole conversation area, not its centered empty state.
  const conversation = el('conversation-history')
  await expect(el('empty-conversation')).toBeVisible()
  const before = await box(conversation)
  expect(before.x + before.width, 'Before the panel opens, the conversation reaches into the space the panel will take.')
    .toBeGreaterThan(windowWidth - 470)
  // An empty conversation still fills the window: its area starts under the header and the composer ends at the bottom.
  const windowHeight = await page.evaluate(() => innerHeight)
  const composerBox = await box(el('chat-composer'))
  expect(before.y, 'The conversation starts under the header.').toBeLessThanOrEqual(110)
  expect(before.y + before.height, 'The conversation reaches down to its composer.').toBeGreaterThan(composerBox.y - 60)
  expect(composerBox.y + composerBox.height, 'The composer sits at the bottom of the window.').toBeGreaterThan(windowHeight - 60)
  await toggle.click()
  const panel = el('task-terminal-panel')
  await expect(panel).toBeVisible({ timeout: 5_000 })
  const terminal = el('task-terminal-view')
  await expect(terminal).toBeVisible({ timeout: 10_000 })
  await expect(el('task-terminal-split'), 'A single-repository task opens one shell, not a split.').toHaveCount(0)
  await expect(el('task-terminal-pane-name'), 'A lone shell has no per-repository header.').toHaveCount(0)
  await expect.poll(async () => { const b = await box(panel); return Math.abs(b.x + b.width - windowWidth) }, { timeout: 5_000, message: "The panel settles against the window's right edge." })
    .toBeLessThanOrEqual(2)
  const panelBox = await box(panel)
  expect(panelBox.x, 'The panel opens on the right, leaving the sidebar in place.').toBeGreaterThan(sidebarBox.x + sidebarBox.width)
  expect(panelBox.x, "The panel floats over the conversation's right side.").toBeLessThan(before.x + before.width)
  const opened = await box(conversation)
  expect(Math.abs(opened.x - before.x), 'Opening the terminal does not move the conversation.').toBeLessThanOrEqual(1)
  expect(Math.abs(opened.width - before.width), 'Opening the terminal does not resize the conversation.').toBeLessThanOrEqual(1)
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Shown')
  await expect(el('task-terminal-title')).toHaveText('Terminal')
  // Opening the panel is a request to type in it.
  await expect.poll(() => page.evaluate(() => document.activeElement?.closest('[data-testid="task-terminal-view"]') !== null),
    { timeout: 5_000, message: 'Opening the terminal focuses its shell.' }).toBe(true)

  expect(worktree, 'The terminal never opens in the source repository.').not.toBe(playhouse.stored(source))
  // `pwd -P` keeps the /private prefix that the stored paths drop for /tmp and /var.
  const resolvedWorktree = realpathSync(worktree)
  await run(page, terminal, `cd . && printf 'dir=%s task=%s pid=%s;\\n' "$(pwd -P)" "$PLAYHOUSE_TASK_ID" "$$"`)
  const expectedPrefix = `dir=${resolvedWorktree} task=${taskID} pid=`
  await expect.poll(() => terminalNumber(terminal, expectedPrefix), { timeout: 20_000, message: 'The shell runs in the task worktree with the task ID.' })
    .toBeDefined()
  const shellPID = (await terminalNumber(terminal, expectedPrefix))!
  // The GTK theme the app pins for itself on Linux stays out of the shell, which starts the user's own apps.
  await run(page, terminal, `printf 'gtk-theme=%s;\\n' "\${GTK_THEME:+1}0"`)
  await expect.poll(() => terminalNumber(terminal, 'gtk-theme='), { timeout: 10_000, message: "The shell has no GTK_THEME of the app's." }).toBe('0')
  // Clear Dark's ANSI blue #6D96B4 (xterm.js's own is #2472C8) on a solid black background.
  await run(page, terminal, `printf '\\033[44m%24s\\033[0m\\n' ''`)
  await expect.poll(() => contains(terminal, [0x6D, 0x96, 0xB4]), { timeout: 10_000, message: "ANSI blue renders in Clear Dark's blue." }).toBe(true)
  expect(await contains(terminal, [0x24, 0x72, 0xC8]), "The emulator's own default blue is replaced.").toBe(false)
  expect(await contains(terminal, [0, 0, 0], 3), 'The terminal uses a black background.').toBe(true)
  await attachScreenshot(page, OPENS, 'Terminal slid in from the right, running in the task worktree')
  await attachElementScreenshot(panel, OPENS, 'The terminal panel in Clear Dark')

  playhouse.cli('settings', 'set-appearance', 'light')
  // The open window follows the change by itself: the daemon tells it a setting changed.
  const theme = () => page.evaluate(() => document.documentElement.dataset.theme)
  await expect.poll(theme, { timeout: 10_000, message: 'The window turns light.' }).toBe('light')
  await expect.poll(() => contains(terminal, [0x56, 0x85, 0xA8]), { timeout: 10_000, message: "Light appearance draws ANSI blue in Clear Light's blue." })
    .toBe(true).finally(() => attachElementScreenshot(panel, OPENS, 'The terminal panel in Clear Light'))
  await expect.poll(() => contains(terminal, [0, 0, 0], 3), { timeout: 10_000, message: "Clear Light's background replaces the black one." }).toBe(false)
  expect(await contains(terminal, [0xFF, 0xFF, 0xFF], 8), 'Clear Light uses a white background.').toBe(true)
  await attachScreenshot(page, OPENS, 'Terminal in light appearance uses the Clear Light profile')
  playhouse.cli('settings', 'set-appearance', 'dark')
  await expect.poll(theme, { timeout: 10_000, message: 'The window turns dark again.' }).toBe('dark')
  await expect.poll(() => contains(terminal, [0, 0, 0], 3), { timeout: 10_000, message: 'Returning to dark appearance restores the black background.' }).toBe(true)

  // Copy: a word selected in the shell's screen goes to the clipboard with the platform's copy keys.
  await run(page, terminal, `printf 'copyable-%s\\n' word`)
  await expect.poll(() => terminalText(terminal), { timeout: 10_000 }).toContain('\ncopyable-word')
  await app.evaluate(({ clipboard }) => clipboard.writeText('before copy'))
  // Double-clicking a word selects it, as in Terminal.
  // xterm.js takes the mouse on its screen layer over the rows, so the double-click goes to the row's spot on screen.
  const wordRow = await box(terminal.locator('.xterm-rows > div').filter({ hasText: /^copyable-word\s*$/ }).last())
  if (process.platform === 'darwin') {
    const advance = await terminal.locator('.xterm-rows > div').filter({ hasText: /^copyable-word\s*$/ }).last().evaluate(row => {
      const word = document.createTreeWalker(row, NodeFilter.SHOW_TEXT).nextNode()!, range = document.createRange()
      range.setStart(word, 0)
      range.setEnd(word, 'copyable-word'.length)
      return range.getBoundingClientRect().width / 'copyable-word'.length
    })
    expect(Math.abs(advance - 7.42), `The shell's cells were measured in SF Mono at 12 points, whose advance is 7.42 points and not the fallback's 7.2: ${advance}.`).toBeLessThanOrEqual(0.1)
  }
  await page.mouse.dblclick(wordRow.x + 24, wordRow.y + wordRow.height / 2)
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+C' : 'Control+Shift+C')
  await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText()), { timeout: 5_000, message: 'Copy puts the selected text on the clipboard.' })
    .toBe('copyable-word')

  await el('close-terminal-button').click()
  await expect(panel, 'Hide slides the panel away.').toHaveCount(0, { timeout: 5_000 })
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Hidden')
  await toggle.click()
  await expect(terminal).toBeVisible({ timeout: 5_000 })
  await run(page, terminal, `printf 'again=%s;\\n' "$$"`)
  await expect.poll(() => terminalNumber(terminal, 'again='), { timeout: 20_000, message: 'Reopening the panel reaches the same shell.' }).toBe(shellPID)
  await attachScreenshot(page, OPENS, 'Reopened terminal keeps the same shell session')

  // Dragging the left border resizes the panel, within limits, and the width is remembered.
  const handle = el('terminal-resize-handle')
  await expect(handle).toBeVisible({ timeout: 5_000 })
  let handleBox = await box(handle)
  expect(Math.abs(handleBox.x + handleBox.width / 2 - (await box(panel)).x), "The resize handle is the panel's left border.").toBeLessThanOrEqual(6)
  expect(await handle.evaluate(element => getComputedStyle(element).cursor), "Hovering the terminal's border shows the resize cursor.").toBe('col-resize')
  async function drag(dx: number) {
    // The panel slides in when it opens; the drag starts once it rests against the right edge.
    await expect.poll(async () => { const resting = await box(panel); return Math.abs(resting.x + resting.width - windowWidth) }, { timeout: 5_000 })
      .toBeLessThanOrEqual(2)
    handleBox = await box(handle)
    const x = handleBox.x + handleBox.width / 2, y = handleBox.y + handleBox.height / 2
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x + dx / 2, y, { steps: 4 })
    await page.mouse.move(x + dx, y, { steps: 4 })
    await page.mouse.up()
  }
  const widthBefore = (await box(panel)).width
  const conversationBeforeResize = await box(conversation)
  await drag(-50)
  await expect.poll(async () => Math.abs((await box(panel)).width - (widthBefore + 50)), { timeout: 5_000, message: 'Dragging left widens the panel.' })
    .toBeLessThanOrEqual(6)
  const widenedBox = await box(panel)
  expect(Math.abs(widenedBox.x + widenedBox.width - windowWidth), 'The panel stays against the right edge.').toBeLessThanOrEqual(2)
  expect(Math.abs((await box(conversation)).width - conversationBeforeResize.width), 'Resizing does not resize the conversation.').toBeLessThanOrEqual(1)
  const widened = widenedBox.width
  const wideColumns = await shellColumns(page, terminal, 'wide')
  await attachScreenshot(page, OPENS, 'Terminal widened by dragging its left border')
  await el('close-terminal-button').click()
  await expect(panel).toHaveCount(0, { timeout: 5_000 })
  await toggle.click()
  await expect.poll(async () => Math.abs((await box(panel)).width - widened), { timeout: 5_000, message: 'Reopening keeps the dragged width.' })
    .toBeLessThanOrEqual(2)
  await drag(900)
  await expect.poll(async () => Math.abs((await box(panel)).width - 320), { timeout: 5_000, message: 'The panel stops at its minimum width.' })
    .toBeLessThanOrEqual(3)
  const narrowColumns = await shellColumns(page, terminal, 'narrow')
  expect(narrowColumns, 'Narrowing the panel resizes the shell: its pty reports fewer columns.').toBeLessThan(wideColumns)
  expect(narrowColumns, 'The 320-point panel holds a few dozen columns.').toBeGreaterThanOrEqual(20)
  expect(wideColumns - narrowColumns, 'The column change follows the dragged width.').toBeGreaterThanOrEqual(10)
  await drag(-3000)
  await expect.poll(async () => Math.abs((await box(panel)).x - (sidebarBox.x + sidebarBox.width + 1 + 260)),
    { timeout: 5_000, message: 'The panel stops where 260 points of conversation stay uncovered.' }).toBeLessThanOrEqual(4)
  await expect(terminal).toBeVisible()

  await run(page, terminal, 'exit')
  const exitStatus = el('task-terminal-exit-status')
  await expect(exitStatus, 'Exiting the shell is reported in the panel.').toBeVisible({ timeout: 10_000 })
  expect(await exitStatus.textContent()).toMatch(/^Shell exited/)
  await attachScreenshot(page, OPENS, 'Terminal reports the shell exited and offers Restart')
  await el('restart-terminal-button').click()
  await expect(exitStatus, 'Restart clears the exit report.').toHaveCount(0, { timeout: 5_000 })
  await expect(terminal).toBeVisible({ timeout: 5_000 })
  await run(page, terminal, `printf 'dir=%s task=%s pid=%s;\\n' "$(pwd -P)" "$PLAYHOUSE_TASK_ID" "$$"`)
  await expect.poll(() => terminalNumber(terminal, expectedPrefix), { timeout: 20_000, message: 'The restarted shell runs in the task worktree.' }).toBeDefined()
  const restartedPID = await terminalNumber(terminal, expectedPrefix)
  expect(restartedPID, 'Restart starts a new shell process.').not.toBe(shellPID)
  expect(running([shellPID]), 'The exited shell is gone.').toEqual([])
  await toggle.click()
  await expect(panel, 'The sidebar button also hides the panel.').toHaveCount(0, { timeout: 5_000 })

  // A worktree that is missing shows an error with Try Again, which recovers once it is back.
  await page.getByTestId('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  // The terminal falls back to a task's next existing worktree, so every one is moved aside.
  const pendingWorktrees = worktrees(playhouse, pendingTaskID).map(item => item.worktreePath)
  expect(pendingWorktrees).toHaveLength(2)
  for (const path of pendingWorktrees) renameSync(path, `${path}-moved`)
  expect(playhouse.cliFailure('task', 'terminal', pendingTaskID)).toMatchObject({ code: 'terminal_unavailable' })
  await openTask(page, 'Pending Terminal Task')
  await expect(toggle).toBeEnabled({ timeout: 10_000 })
  await toggle.click()
  await expect(el('task-terminal-error')).toBeVisible({ timeout: 10_000 })
  await expect(el('task-terminal-error-message')).toContainText('no longer exists')
  await expect(terminal, 'No shell starts without the worktree.').toHaveCount(0)
  await attachScreenshot(page, OPENS, 'Terminal panel reports a missing worktree and offers Try Again')
  for (const path of pendingWorktrees) renameSync(`${path}-moved`, path)
  await el('retry-terminal-button').click()
  // The task has two repositories, so Try Again opens one pane per worktree; the first is its first repository's.
  const retried = terminal.first()
  await expect(terminal, 'Try Again opens a shell for each worktree once they are back.').toHaveCount(2, { timeout: 10_000 })
  await expect(retried, 'Try Again starts a shell once the worktree is back.').toBeVisible({ timeout: 10_000 })
  await expect(el('task-terminal-error')).toHaveCount(0)
  const pendingWorktree = realpathSync(pendingWorktrees[0])
  expect(pendingWorktrees[0]).not.toBe(playhouse.stored(source))
  await run(page, retried, `printf 'dir=%s pid=%s;\\n' "$(pwd -P)" "$$"`)
  await expect.poll(() => terminalNumber(retried, `dir=${pendingWorktree} pid=`), { timeout: 20_000, message: "The retried shell runs in the task's worktree." })
    .toBeDefined()
  const retriedPID = await terminalNumber(retried, `dir=${pendingWorktree} pid=`)
  await attachScreenshot(page, OPENS, 'Try Again opens the shell once the worktree is back')

  await page.getByTestId('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  // Closing the conversation ends its shells: no shell of either task keeps running.
  await expect.poll(() => running([restartedPID, retriedPID]), { timeout: 10_000, message: 'Leaving the conversation ends its shells.' }).toEqual([])
  await el('chat-sidebar-button').click()
  await expect(el('chat-sidebar')).toBeVisible({ timeout: 10_000 })
  await expect(el('message-composer'), 'The standalone chat opens with its composer.').toBeVisible({ timeout: 10_000 })
  await expect(toggle, 'The standalone chat has no task sidebar, so no terminal button.').toHaveCount(0)
  const chatID = playhouse.cli('chat', 'open').id as string
  expect(playhouse.cliFailure('task', 'terminal', chatID), "The standalone chat's ID is not a task with a terminal.").toMatchObject({ code: 'not_found' })
})

const SPLIT = 'test_task_terminal_splits_per_repository_worktree'
// case-contract: test_task_terminal_splits_per_repository_worktree | A task with more than one created repository worktree opens its terminal as a split view with one shell per worktree. The CLI reports one pane per created worktree, in the task's repository order, each naming its source repository's folder and opening in that repository's worktree, never in a source repository, and the launch's directory is the first pane's; a single-repository task reports exactly one pane, and a worktree that no longer exists is left out while the others still open. In the app, opening the terminal for a two-repository task stacks one terminal pane per worktree in the panel, the first above the second, each headed by its repository's name and each shell running in its own worktree as a different process; hiding and reopening the panel keeps both shells. Exiting one pane's shell offers Restart only in that pane while the other shell keeps running, and Restart starts a new shell in that pane's worktree. A repository added to the task while its shells run gets its own pane when the panel is next opened, while the existing shells keep running.
test('test_task_terminal_splits_per_repository_worktree', async ({ playhouse }) => {
  const repositories = ['split-web', 'split-api', 'split-docs'].map(name => repository(playhouse, name))
  const taskID = createTask(playhouse, 'Split Terminal Task')
  const paths: string[] = []
  for (const source of repositories.slice(0, 2)) {
    const record = addRepository(playhouse, taskID, source)
    expect(record.isPending).toBe(false)
    paths.push(realpathSync(record.worktreePath))
  }
  const launch = playhouse.cli('task', 'terminal', taskID)
  expect(launch.panes.map((pane: { name: string }) => pane.name)).toEqual(['split-web', 'split-api'])
  expect(launch.directory).toBe(launch.panes[0].directory)

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  await openTask(page, 'Split Terminal Task')
  const toggle = el('toggle-terminal-button')
  await expect(toggle).toBeEnabled({ timeout: 10_000 })
  await toggle.click()
  const panel = el('task-terminal-panel')
  await expect(panel).toBeVisible({ timeout: 5_000 })
  await expect(el('task-terminal-split'), 'A two-repository task opens a split terminal.').toBeVisible({ timeout: 10_000 })
  const panes = page.getByTestId('task-terminal-pane')
  await expect(panes, 'One pane per worktree.').toHaveCount(2, { timeout: 10_000 })
  const pane = (index: number) => panes.nth(index)
  const inPane = (index: number, testID: string) => pane(index).getByTestId(testID)
  for (const [index, name] of ['split-web', 'split-api'].entries()) {
    await expect(inPane(index, 'task-terminal-pane-name'), "Each pane is headed by its repository's name.").toHaveText(name)
  }
  const [top, bottom] = [await box(pane(0)), await box(pane(1))]
  expect(top.y + top.height, "The first worktree's shell sits above the second's.").toBeLessThanOrEqual(bottom.y + 2)
  expect(Math.abs(top.width - bottom.width), "The panes share the panel's width.").toBeLessThanOrEqual(2)
  expect(top.height).toBeGreaterThanOrEqual(80)
  expect(bottom.height).toBeGreaterThanOrEqual(80)

  async function shellPID(index: number, worktree: string, tag: string): Promise<string | undefined> {
    const terminal = inPane(index, 'task-terminal-view')
    await expect(terminal).toBeVisible({ timeout: 10_000 })
    await run(page, terminal, `printf '${tag}=%s pid=%s;\\n' "$(pwd -P)" "$$"`)
    const prefix = `${tag}=${worktree} pid=`
    await expect.poll(() => terminalNumber(terminal, prefix), { timeout: 20_000 }).toBeDefined()
    return terminalNumber(terminal, prefix)
  }
  const webPID = await shellPID(0, paths[0], 'web')
  const apiPID = await shellPID(1, paths[1], 'api')
  expect(webPID, "The first pane's shell runs in the first worktree.").toBeDefined()
  expect(apiPID, "The second pane's shell runs in the second worktree.").toBeDefined()
  expect(webPID, 'Each pane runs its own shell.').not.toBe(apiPID)
  await attachScreenshot(page, SPLIT, 'Two-repository task opens a split terminal, one shell per worktree')

  await el('close-terminal-button').click()
  await expect(panel).toHaveCount(0, { timeout: 5_000 })
  await toggle.click()
  await expect(panes).toHaveCount(2, { timeout: 10_000 })
  expect(await shellPID(0, paths[0], 'webagain'), 'Reopening keeps the first shell.').toBe(webPID)
  expect(await shellPID(1, paths[1], 'apiagain'), 'Reopening keeps the second shell.').toBe(apiPID)

  // Exiting one shell offers Restart only in its own pane; the other keeps running.
  await run(page, inPane(1, 'task-terminal-view'), 'exit')
  await expect(inPane(1, 'task-terminal-exit-status'), 'The exited pane reports its shell exited.').toBeVisible({ timeout: 10_000 })
  await expect(el('task-terminal-exit-status'), 'The other pane\'s shell is unaffected.').toHaveCount(1)
  await expect(el('restart-terminal-button'), 'Only the exited pane offers Restart.').toHaveCount(1)
  await expect(inPane(1, 'restart-terminal-button'), 'Restart sits in the exited pane.').toBeVisible()
  await expect(inPane(0, 'restart-terminal-button'), 'The running pane offers no Restart.').toHaveCount(0)
  expect(await shellPID(0, paths[0], 'webstill'), 'The first shell keeps running.').toBe(webPID)
  await attachScreenshot(page, SPLIT, 'One pane\'s shell exited; Restart is offered only there')
  await inPane(1, 'restart-terminal-button').click()
  await expect(el('task-terminal-exit-status'), "Restart clears that pane's exit report.").toHaveCount(0, { timeout: 5_000 })
  const restartedPID = await shellPID(1, paths[1], 'apinew')
  expect(restartedPID, "Restart opens a shell in that pane's worktree.").toBeDefined()
  expect(restartedPID, 'Restart starts a new shell process.').not.toBe(apiPID)
  expect(await shellPID(0, paths[0], 'webafter'), 'Restarting one pane leaves the other shell running.').toBe(webPID)

  // A repository added while the shells run gets its own pane the next time the panel opens.
  const docs = addRepository(playhouse, taskID, repositories[2])
  const docsWorktree = realpathSync(docs.worktreePath)
  await el('close-terminal-button').click()
  await expect(panel).toHaveCount(0, { timeout: 5_000 })
  await toggle.click()
  await expect(panes, "The added repository's worktree gets a pane.").toHaveCount(3, { timeout: 10_000 })
  await expect(inPane(2, 'task-terminal-pane-name')).toHaveText('split-docs')
  expect(await shellPID(2, docsWorktree, 'docs'), "The new pane's shell runs in the added worktree.").toBeDefined()
  expect(await shellPID(0, paths[0], 'webkept'), 'Existing shells keep running.').toBe(webPID)
  expect(await shellPID(1, paths[1], 'apikept')).toBe(restartedPID)
  await attachScreenshot(page, SPLIT, 'A repository added later gets its own pane in the split')

  // Closing the window's conversation ends its shells (the native session ends with the view).
  const docsPID = await shellPID(2, docsWorktree, 'docsend')
  expect(running([apiPID]), "The exited pane's first shell is gone.").toEqual([])
  await page.getByTestId('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => running([webPID, restartedPID, docsPID]), { timeout: 10_000, message: 'Leaving the conversation ends its shells.' }).toEqual([])
})
