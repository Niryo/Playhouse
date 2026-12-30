import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { appPID, captureScreen, movePointer, systemUI, type Rect } from './support/screen'
import type { Page } from '@playwright/test'
import { join } from 'node:path'
import { clickMenuItem, openCatalog, selectAtom } from './support/catalog'
import { captureDirectory, expect, test } from './support/playhouse'
import { attachSettings, closeSettings, openSettings, settingsPage } from './support/settings'

const CASE = 'test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints'
const linux = process.platform === 'linux'
/** Command, which Control replaces on Linux; macOS's Control beside Command is Super there. */
const cmd = linux ? 'Control' : 'Meta'
const ctrlBesideCmd = linux ? 'Meta' : 'Control'
/** The hint's keys as each platform's menus name them (AtomShortcut.display). */
const keys = (mac: string, gtk: string) => linux ? gtk : mac

// HelpTag frames observed by XCTest on the 1920×1200 Tart display.
// Hide Chat and Send have no matching native attachment.
const nativeWidths: Record<string, number> = {
  'new-task-button': 137, 'chat-sidebar-button': 189, 'done-archive-button': 182,
  'conversation-plan-button': 201, 'add-conversation-repository-button': 139,
  'schedule-done-button': 314, 'hide-task-sidebar-button': 117, 'open-skills-button': 154,
  'skills-back-button': 73, 'back-to-board-button': 121, 'toggle-terminal-button': 241,
  'pause-response-button': 158, 'button-shortcut': 202
}

/** A button's hover hint, which reads exactly its help and its shortcut. */
async function expectHint(pid: number, page: Page, testID: string, text: string) {
  await expect(page.getByTestId(testID), `${testID}'s hover hint names its shortcut.`).toHaveAttribute('title', text)
  if (process.platform !== 'darwin') return

  // AppKit draws help tags outside the renderer. Use the active window's origin
  // (the catalog has its own window) and keep only the help tag.
  await page.bringToFront()
  const button = page.getByTestId(testID)
  await button.scrollIntoViewIfNeeded()

  const tags = () => systemUI<Rect[]>('help-windows', pid)
  movePointer(1, 1)
  await page.waitForTimeout(500)
  const { x, y } = await button.evaluate(element => {
    const rect = element.getBoundingClientRect()
    return {
      x: Math.round(screenX + rect.left + rect.width / 2),
      y: Math.round(screenY + outerHeight - innerHeight + rect.top + rect.height / 2)
    }
  })
  await expect.poll(tags).toHaveLength(0)
  movePointer(x - 18, y)
  movePointer(x - 4, y)
  movePointer(x, y)
  try {
    const nearby = () => tags().find(box => Math.abs(box.y - y) < 80 && x >= box.x - 32 && x <= box.x + box.width + 32)
    await expect.poll(nearby, { timeout: 5000, intervals: [100, 150, 200], message: text }).toBeDefined()
    await page.waitForTimeout(300)
    const box = nearby()
    expect(box, 'The help tag must stay visible through capture.').toBeDefined()
    expect(Math.abs(box!.height - 18), text).toBeLessThanOrEqual(1)
    const width = text.startsWith('Hide the standalone chat') ? undefined : nativeWidths[testID]
    if (width) expect(Math.abs(box!.width - width), text).toBeLessThanOrEqual(1)
    captureScreen(box!, join(captureDirectory(CASE), `hover-${testID}-${text.split(' ')[0]}.png`))
  } finally {
    movePointer(1, 1)
  }
}

/** Captures the window once its transitions have finished, so overlays show fully drawn. */
async function capture(page: Page, name: string) {
  // Svelte starts an intro on the frame after the element mounts, so let two frames pass first.
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  await page.waitForFunction(() => document.getAnimations()
    .every(animation => animation.playState !== 'running' || animation.effect?.getTiming().iterations === Infinity))
  await page.screenshot({ path: join(captureDirectory(CASE), name) })
}

// case-contract: test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints | Important buttons have keyboard shortcuts that press them, and every button with a shortcut names it at the end of its hover hint, which reads exactly that text, keys and modifiers included. On the board, Command-N opens a new task, which the CLI lists as Untitled task, Shift-Command-C opens and closes the standalone chat and Shift-Command-D opens and closes the Done archive, and their hover hints read Create a new task (⌘N), Open the standalone chat (⇧⌘C) and Browse completed tasks (⇧⌘D). On Linux, Control takes Command's place in both the keys and the hints, which name them as GTK does (Ctrl+N, Shift+Ctrl+C, Shift+Ctrl+D), and macOS's Control beside Command is Super (Ctrl+Super+S). In the new task, Shift-Command-P turns Plan mode on and off (hint Plan before making changes (⇧⌘P)), Shift-Command-R opens the Add repository picker (hint Add a repository (⇧⌘R)), the schedule hint's Done button names Return, its default-action key (Use this schedule; Send then schedules the task (Return)), Control-Command-S hides and shows the task sidebar (hint Hide sidebar (⌃⌘S)), Shift-Command-K opens the Skills page (hint Skills, Rules & MCP (⇧⌘K)), whose close button, a Button atom with the cancel shortcut, reads Close (Esc) and, opened from a focused composer, closes it on Escape, after which typing still goes to the composer, and Command-[ returns to the board (hint Back to Kanban (⌘[)). In a Codex task with a repository worktree, Control-` opens the terminal (hint Open a terminal in this task's worktree (⌃`)) and hides it again while the shell has focus, and Command-. stops a running turn (hint Pause Codex response (⌘.)), which then offers Send and leaves the task Waiting Response. A Button atom's shortcut prop takes default, cancel, or cmd, ctrl or option with any other modifiers and a key, joined by +: the Plugin Catalog's Button page has a Shortcut button that Shift-Command-B presses (Pressed 1 times) and whose hover hint reads Shift-Command-B presses it (⇧⌘B); `plugin render` reports that button's shortcut prop and runs its onPress, renders default, cancel and key combinations (cmd+shift+b, ctrl+option+t, option+`, cmd+], cmd+;, ctrl+return, cmd++) without errors, and reports in errors with exit 1, naming the shortcut, an invalid shortcut (empty, a modifier with no key, an unknown or repeated modifier, a key that is neither one character nor a key name, or a key with no cmd, ctrl or option, such as n, shift+n or return, which would take it from typing) and one Playhouse uses itself, whatever the order of its modifiers (cmd+n, shift+cmd+d, ctrl+`, or the menu bar's cmd+q). Diagnostics identify the Stop shortcut and join it to the daemon command, record the Plugin Catalog menu press and atom dispatch, and record CLI command outcomes.
test('test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const work = playhouse.cli<{ id: string; title: string }>('task', 'create', '--title', 'Shortcut work', '--prompt', 'Shortcut work.',
    '--provider', 'codex')
  const fixture = playhouse.codexFixture('hold-interrupt')
  if (!linux) {
    for (const marker of ['ready', 'received', 'release']) rmSync(`${fixture}.interrupt-${marker}`, { force: true })
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = fixture
    playhouse.cli('task', 'repository', 'add', work.id, '--repo', playhouse.repository())
  }
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const pid = await appPID(app)
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId(`task-card-${work.id}`)).toBeVisible({ timeout: 15_000 })
  const minimumWidth = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getMinimumSize()[0])

  // On the board: the hints, Shift-Command-D for the Done archive and Command-N for a new task.
  await expectHint(pid, page, 'new-task-button', `Create a new task (${keys('⌘N', 'Ctrl+N')})`)
  await expectHint(pid, page, 'chat-sidebar-button', `Open the standalone chat (${keys('⇧⌘C', 'Shift+Ctrl+C')})`)
  await expectHint(pid, page, 'done-archive-button', `Browse completed tasks (${keys('⇧⌘D', 'Shift+Ctrl+D')})`)
  await page.keyboard.press(`Shift+${cmd}+KeyD`)
  await expect(page.getByTestId('done-archive-title'), 'Shift-Command-D opens the Done archive.').toBeVisible()
  await capture(page, 'done-archive-opened.png')
  await page.keyboard.press(`Shift+${cmd}+KeyD`)
  await expect(page.getByTestId('done-archive-title'), 'Shift-Command-D closes the Done archive.').toBeHidden()
  await page.keyboard.press(`${cmd}+KeyN`)
  await expect(page.getByTestId('back-to-board-button'), 'Command-N opens a new task.').toBeVisible()
  await expect.poll(() => playhouse.tasks().map(task => task.title).sort(), { message: 'The CLI lists the new task as Untitled task.' })
    .toEqual(['Shortcut work', 'Untitled task'])
  const untitled = playhouse.tasks().find(task => task.title === 'Untitled task')!
  expect(untitled.status).toBe('Backlog')
  await expect(page.getByTestId('message-composer'), 'A new task focuses its composer.').toBeFocused()
  // The board behind the conversation stays mounted but is hidden and takes no input.
  await expect(page.getByTestId('board-title')).toBeHidden()
  await expect(page.getByTestId(`task-card-${work.id}`)).toHaveCount(1)

  if (!linux) {
    const plan = page.getByTestId('conversation-plan-button')
    await expectHint(pid, page, 'conversation-plan-button', 'Plan before making changes (⇧⌘P)')
    for (const state of ['On', 'Off']) {
      await page.keyboard.press('Shift+Meta+KeyP')
      await expect(plan).toHaveAttribute('data-accessibility-value', state)
    }
  }
  // In the new task: Shift-Command-R opens the Add repository picker and Escape closes it.
  await expect(page.getByTestId('add-conversation-repository-button')).toBeVisible({ timeout: 5_000 })
  await expectHint(pid, page, 'add-conversation-repository-button', `Add a repository (${keys('⇧⌘R', 'Shift+Ctrl+R')})`)
  await page.keyboard.press(`Shift+${cmd}+KeyR`)
  const repositorySearch = page.getByTestId('conversation-repository-search')
  await expect(repositorySearch, 'Shift-Command-R opens the Add repository picker.').toBeVisible({ timeout: 5_000 })
  await capture(page, 'repository-picker-opened.png')
  await page.keyboard.press('Escape')
  await expect(repositorySearch, 'Escape closes the picker.').toBeHidden({ timeout: 5_000 })

  if (!linux) {
    await page.getByTestId('schedule-task-button').click()
    await expectHint(pid, page, 'schedule-done-button', 'Use this schedule; Send then schedules the task (Return)')
    await page.keyboard.press('Escape')
    await expect(page.getByTestId('schedule-hint')).toBeHidden()
  }
  // In the new task: the task sidebar, the Skills page and Back.
  await expectHint(pid, page, 'hide-task-sidebar-button', `Hide sidebar (${keys('⌃⌘S', 'Ctrl+Super+S')})`)
  await page.keyboard.press(`${ctrlBesideCmd}+${cmd}+KeyS`)
  await expect(page.getByTestId('task-sidebar-collapsed'), 'Control-Command-S hides the task sidebar.').toBeVisible()
  await expect(page.getByTestId('task-sidebar')).toBeHidden()
  await capture(page, 'task-sidebar-hidden.png')
  await page.keyboard.press(`${ctrlBesideCmd}+${cmd}+KeyS`)
  await expect(page.getByTestId('task-sidebar'), 'Control-Command-S shows the task sidebar again.').toBeVisible()
  await expectHint(pid, page, 'open-skills-button', `Skills, Rules & MCP (${keys('⇧⌘K', 'Shift+Ctrl+K')})`)
  const composer = page.getByTestId('message-composer')
  await composer.click()
  await page.keyboard.press(`Shift+${cmd}+KeyK`)
  const close = page.getByTestId('skills-back-button')
  await expect(close, 'Shift-Command-K opens the Skills page.').toBeVisible()
  await expect.poll(() => page.getByTestId('skills-page').evaluate(card => getComputedStyle(card.parentElement!).opacity),
    { message: 'The Skills page fades fully in over the conversation.' }).toBe('1')
  await expectHint(pid, page, 'skills-back-button', 'Close (Esc)')
  await capture(page, 'skills-page-over-new-task.png')
  await page.keyboard.press('Escape')
  await expect(close, 'Escape closes the Skills page.').toBeHidden()
  await page.keyboard.type('q')
  await expect(composer, 'Typing still goes to the composer after Escape.').toHaveText('q')
  await page.keyboard.press('Backspace')
  await expect(composer).toHaveText('')
  await expectHint(pid, page, 'back-to-board-button', `Back to Kanban (${keys('⌘[', 'Ctrl+[')})`)
  await page.keyboard.press(`${cmd}+BracketLeft`)
  await expect(page.getByTestId('new-task-button'), 'Command-[ returns to the board.').toBeVisible()
  await expect(page.getByTestId('back-to-board-button')).toBeHidden()
  // Back silently discards the new task nobody added work to.
  await expect.poll(() => playhouse.tasks().map(task => task.title)).toEqual(['Shortcut work'])

  // Back-state restoration: the board behind a conversation stays live and comes back as it was.
  await app.evaluate(({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    window.setSize(200, window.getSize()[1])
  })
  const scroller = page.getByTestId('board-columns-scroll-view')
  await expect.poll(() => scroller.evaluate(element => element.scrollWidth > element.clientWidth),
    { message: 'At the minimum width the columns scroll.' }).toBe(true)
  await scroller.evaluate(element => { element.scrollLeft = 120 })
  // Keyboard navigation: Tab moves from the sidebar's last entry through the Backlog header's Add
  // button to the first card, and Return opens it.
  // Installing the Codex fixture can add account actions below Monitors.
  await expect(page.getByTestId('monitors-sidebar')).toBeVisible()
  const lastControl = page.getByTestId('kanban-sidebar').locator('button:enabled:visible:not([tabindex="-1"])').last()
  await lastControl.focus()
  await expect(lastControl).toBeFocused()
  await page.keyboard.press('Tab')
  await expect(page.getByTestId('add-backlog-task-button'), 'Tab reaches the Backlog header\'s Add button after the sidebar.').toBeFocused()
  await page.keyboard.press('Tab')
  const card = page.getByTestId(`task-card-${work.id}`)
  await expect(card, 'Tab then reaches the first task card.').toBeFocused()
  await page.keyboard.press('Enter')
  await expect(page.getByTestId('conversation-title'), 'Return opens the focused card\'s task.').toHaveText('Shortcut work')
  if (!linux) {
    await expectHint(pid, page, 'toggle-terminal-button', "Open a terminal in this task's worktree (⌃`)")
    await page.keyboard.press('Control+Backquote')
    await expect(page.getByTestId('task-terminal-view')).toBeVisible()
    await page.getByTestId('task-terminal-view').click()
    await page.keyboard.press('Control+Backquote')
    await expect(page.getByTestId('task-terminal-panel')).toBeHidden()
    await page.getByTestId('message-composer').click()
    await page.keyboard.type('Hold until stopped by a shortcut.')
    await expectHint(pid, page, 'send-message-button', 'Send message')
    await page.keyboard.press('Enter')
    try {
      await expect.poll(() => existsSync(fixture + '.interrupt-ready'), { timeout: 20_000 }).toBe(true)
      await expectHint(pid, page, 'pause-response-button', 'Pause Codex response (⌘.)')
      await page.keyboard.press('Meta+Period')
      await expect.poll(() => existsSync(fixture + '.interrupt-received'), { timeout: 10_000 }).toBe(true)
    } finally {
      writeFileSync(fixture + '.interrupt-release', 'acknowledge interrupt')
    }
    await expect(page.getByTestId('pause-response-button')).toHaveCount(0)
  }
  // While covered the board is inert, its shortcuts are off and it still follows the store.
  expect(await scroller.evaluate(element => element.closest('[inert]') !== null), 'The covered board is inert.').toBe(true)
  expect(await scroller.evaluate(element => element.closest('[aria-hidden="true"]') !== null),
    'The covered board is hidden from assistive technology.').toBe(true)
  await page.keyboard.press(`Shift+${cmd}+KeyD`)
  const added = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Added while covered', '--prompt', 'Added.')
  await expect(page.getByTestId(`task-card-${added.id}`), 'The covered board stays live.').toHaveCount(1, { timeout: 20_000 })
  await expect(page.getByTestId(`task-card-${added.id}`)).toBeHidden()
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('new-task-button')).toBeVisible()
  await expect(page.getByTestId('done-archive-title'), 'Shift-Command-D did nothing while the board was covered.').toBeHidden()
  expect(await scroller.evaluate(element => element.scrollLeft), 'Back keeps the board\'s scroll position.').toBe(120)
  await expect(card, 'Back returns focus to the card that opened the task.').toBeFocused()
  await expect(page.getByTestId(`task-card-${added.id}`)).toBeVisible()
  await capture(page, 'board-restored-after-back.png')

  // Shift-Command-C opens the standalone chat, which a task covers and Back shows again.
  await page.keyboard.press(`Shift+${cmd}+KeyC`)
  await expect(page.getByTestId('chat-sidebar'), 'Shift-Command-C opens the standalone chat.').toBeVisible()
  await expectHint(pid, page, 'chat-sidebar-button', `Hide the standalone chat (${keys('⇧⌘C', 'Shift+Ctrl+C')})`)
  // The open chat widens the window's minimum width by its panel, as the native window's.
  await expect.poll(() => minimumWidth(), { message: 'The open chat raises the minimum width by its panel.' }).toBe(980 + 217 + 460)
  await card.focus()
  await page.keyboard.press('Enter')
  await expect(page.getByTestId('conversation-title')).toHaveText('Shortcut work')
  await expect(page.getByTestId('chat-sidebar'), 'The task covers the open chat.').toBeHidden()
  await page.keyboard.press(`${cmd}+BracketLeft`)
  await expect(page.getByTestId('chat-sidebar'), 'Back shows the standalone chat again.').toBeVisible()
  await capture(page, 'chat-restored-after-back.png')
  await page.keyboard.press(`Shift+${cmd}+KeyC`)
  await expect(page.getByTestId('chat-sidebar'), 'Shift-Command-C closes the standalone chat.').toBeHidden()
  await expect.poll(() => minimumWidth(), { message: 'Closing the chat restores the minimum width.' }).toBe(980)

  // The Linux title bar's Settings button opens Settings over the board like a task: the board is
  // inert and its shortcuts are off, and Escape returns focus.
  if (linux) {
    await expectHint(pid, page, 'open-workspace-settings', 'Open Settings (Ctrl+,)')
    await clickMenuItem(app, 'settings')
    const settings = page.getByTestId('workspace-settings-page')
    await expect(settings, 'Settings opens over the board.').toBeVisible()
    await expect(page.getByTestId('close-workspace-settings'), 'Settings focuses its Back button.').toBeFocused()
    expect(await scroller.evaluate(element => element.closest('[inert]') !== null), 'The board under Settings is inert.').toBe(true)
    expect(await scroller.evaluate(element => element.closest('[aria-hidden="true"]') !== null)).toBe(true)
    await capture(page, 'settings-over-board.png')
    await page.keyboard.press(`Shift+${cmd}+KeyD`)
    await page.keyboard.press('Escape')
    await expect(settings, 'Escape closes Settings.').toBeHidden()
    await expect(page.getByTestId('done-archive-title'), 'Shift-Command-D did nothing under Settings.').toBeHidden()
    await expect(page.getByTestId('open-workspace-settings'), 'Closing Settings returns focus to what opened it.').toBeFocused()
    await page.keyboard.press('Control+Comma')
    await expect(settings, 'Control-comma opens Settings on Linux.').toBeVisible()
    await page.getByTestId('close-workspace-settings').click()
    await expect(settings, 'Back closes Settings.').toBeHidden()
  } else {
    // The macOS menu bar's Settings… opens one window of its own: the board stays live behind it with
    // its shortcuts, Settings… again brings the same window forward, and Escape leaves it open.
    const settings = await openSettings(app, page)
    expect(await scroller.evaluate(element => element.closest('[inert], [aria-hidden="true"]') === null), 'The board behind Settings stays live.').toBe(true)
    await attachSettings(app, settings, CASE, 'settings-window-over-board')
    await page.keyboard.press(`Shift+${cmd}+KeyD`)
    await expect(page.getByTestId('done-archive-title'), 'Shift-Command-D still opens the archive behind Settings.').toBeVisible()
    await page.keyboard.press(`Shift+${cmd}+KeyD`)
    await expect(page.getByTestId('done-archive-title')).toBeHidden()
    expect(await openSettings(app, page), 'Settings… again shows the same window.').toBe(settings)
    expect(app.windows().length, 'There is one Settings window.').toBe(2)
    await settings.keyboard.press('Escape')
    await expect(settingsPage(settings), 'Escape leaves the Settings window open.').toBeVisible()
    await closeSettings(app, settings)
    await expect(page.getByTestId('board-title'), 'Closing Settings leaves the board open.').toBeVisible()
  }

  // The Plugin Catalog's Button page: Shift-Command-B presses its Shortcut button.
  const catalog = await openCatalog(app)
  await selectAtom(catalog, 'Button')
  await expect(catalog.getByTestId('button-press-count')).toHaveText('Pressed 0 times')
  await expectHint(pid, catalog, 'button-shortcut', `Shift-Command-B presses it (${keys('⇧⌘B', 'Shift+Ctrl+B')})`)
  await catalog.keyboard.press(`Shift+${cmd}+KeyB`)
  await expect(catalog.getByTestId('button-press-count'), 'Shift-Command-B presses the Shortcut button.').toHaveText('Pressed 1 times')
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#catalog'))?.close())
  await expect.poll(() => app.windows().length).toBe(1)
})
