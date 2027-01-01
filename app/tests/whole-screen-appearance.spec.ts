import { refocusApp } from './support/pluginServices'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { existsSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  boardFixture, captureDirectory, captureElement, captureWindow, expect, seedBusyBoard, seedInitialTasks, seedSchedules, sizeWindow, test,
  type Playhouse
} from './support/playhouse'
import { accentMean, accentShare, decodePNG, pixelAt } from './support/pixels'
import { clickStop, openTask, returnToBoard, revealWholeTranscript, wheel } from './support/transcript'
import { closeSettings, openSettings, showFolderChooser, showSettingsSurfaces } from './support/settings'
import { openCatalog } from './support/catalog'
import { expectConversationFillsPanel } from './support/conversationLayout'
import { openNewTaskConversation } from './support/repositories'
import { openSkillsPage, selectKind } from './support/skills'
import { openRulesPage } from './support/rules'
import { relaunch } from './support/transcript-resume'
import { sendFromComposer } from './support/turns'
import {
  appMenus, chooseMenuItem, bringToFront, captureScreen, changedBox, contentBounds, helpTagBox, movePointer,
  pageRegion, popupPixels, pressCommandKey, pressEscape, screenFrame, type Rect
} from './support/screen'
import { desktopThemePixels, desktopThemeProbe, titleInk } from './support/x11'

const CASE = 'test_whole_screen_appearance'
const linux = process.platform === 'linux'
/** The Plugin Catalog window's size in the native capture, where AppKit doesn't open it at its default 1000 × 760. */
const nativeCatalogSize = { width: 1114, height: 680 }

/** Whether the display fits the 1680 × 900 reference canvas, as the native case's isReferenceDisplay. */
async function isReferenceDisplay(app: ElectronApplication) {
  const size = await app.evaluate(({ screen }) => screen.getPrimaryDisplay().size)
  return size.width >= 1880 && size.height >= 1100
}

/** Saves the theme through the settings manager and waits for the window and Settings to show it. */
async function applyTheme(app: ElectronApplication, playhouse: Playhouse, page: Page, theme: 'dark' | 'light') {
  expect(playhouse.cli<{ appearance: string }>('settings', 'set-appearance', theme).appearance).toBe(theme)
  await expect.poll(() => page.evaluate(() => document.documentElement.style.colorScheme), {
    timeout: 10_000, message: 'The open window follows the saved appearance by itself.'
  }).toBe(theme)
  const settings = await openSettings(app, page)
  await expect(settings.getByTestId('appearance-picker'), 'Settings shows the saved theme.')
    .toHaveAttribute('data-accessibility-value', theme === 'dark' ? 'Dark' : 'Light', { timeout: 10_000 })
  await closeSettings(app, settings)
}

async function assertCanvas(page: Page, theme: 'dark' | 'light') {
  const gray = theme === 'dark' ? 30 : 255
  const accuracy = theme === 'dark' ? 16 : 8
  const canvas = decodePNG(await page.getByTestId('board-columns-scroll-view').screenshot({ scale: 'css' }))
  for (const channel of pixelAt(canvas, 0.02, 0.5)) expect(Math.abs(channel - gray)).toBeLessThanOrEqual(accuracy)
}

/** The native settle(): the pointer rests on the window's top edge and nothing animates. */
async function settle(page: Page) {
  await page.mouse.move(840, 4)
  await page.waitForTimeout(300)
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  await page.waitForFunction(() => document.getAnimations()
    .every(animation => animation.playState !== 'running' || animation.effect?.getTiming().iterations === Infinity))
}

type Box = { x: number; y: number; width: number; height: number; right: number; bottom: number; midX: number; midY: number }
async function frame(locator: Locator): Promise<Box> {
  const found = await locator.boundingBox()
  expect(found, `${locator} has a frame`).toBeTruthy()
  const { x, y, width, height } = found!
  return { x, y, width, height, right: x + width, bottom: y + height, midX: x + width / 2, midY: y + height / 2 }
}

/** Where an element's near-white pixels center, in fractions of its size (the native brightCentroid). */
function brightCentroid(png: Buffer): { x: number; y: number } | undefined {
  const bitmap = decodePNG(png)
  let [sumX, sumY, count] = [0, 0, 0]
  for (let y = 0; y < bitmap.height; y++)
    for (let x = 0; x < bitmap.width; x++) {
      const index = (y * bitmap.width + x) * 4
      if (Math.min(bitmap.rgba[index], bitmap.rgba[index + 1], bitmap.rgba[index + 2]) < 225) continue
      sumX += x + 0.5; sumY += y + 0.5; count++
    }
  return count ? { x: sumX / count / bitmap.width, y: sumY / count / bitmap.height } : undefined
}

/** No corner of a menu, popover or help tag is black: outside its rounded shape it shows what lies behind it. */
function expectNoBlackCorners(corners: number[], popup: string) {
  expect(corners.length > 0 && corners.every(corner => corner >= 12), `${popup} draws nothing black around its shape: corners ${corners}`).toBe(true)
}

// It drives the menu bar, the system pointer and the folder chooser, so no other app may take the front meanwhile.
// case-contract: test_whole_screen_appearance | Dark and light appearance persist through the settings manager; an invalid appearance is refused without changing the saved theme, and an open window follows a saved change by itself. In both themes the app shows the same fixture on the board, in a task conversation and in standalone chat, and opens the Skills page, task repository popover, Settings, its Theme menu and its folder chooser; Settings labels its Theme pop-up from the far, leading edge of the pop-up's row and draws the on Sounds switch in the accent color. In both themes Settings opens without a focus ring and Tab navigation shows one. Pointer-opened model rows and sheet controls keep focus without a ring, and keyboard navigation shows the ring and returns focus on Escape from the model picker. The Skills, Rules, and MCP tabs fit on one line. The board card has one 14-point inset. Text keeps macOS's line breaks, so the card title Document the export options and the sidebar's Monitors entry each fit on one line, and a card shows the creation date the CLI reports as a medium date in the user's locale, US English when none is set. In dark appearance it then seeds the shared board of the screen fixtures, a task in every column with an open epic, two labels and long titles, whose labels, open epic and daily and weekly schedules persist through the CLI, and shows that board, whose New Task bezel takes the board's tint (the workspace's #007ACC, not the system accent), the Done archive, the Scheduled Tasks popover empty and with both schedules, the Monitors popover, the task card menu, the Rename and Labels sheets, the Add to Epic picker, the Token Stats modal, the Plugins and Debug menus, the Chat row's hover hint Open the standalone chat (⇧⌘C, Shift+Ctrl+C on Linux), a Claude transcript's pending question and, once answered, the transcript from its first message with the markdown answer and inline tool calls, a running turn's Stop button with its glyph centered, New Task, whose closed provider pull-down is drawn in the board's tint, with its provider and model pickers, the Plugin Catalog and the Skills page's Rules and MCP tabs. Every menu, popover and hover hint is drawn with nothing black around its shape, the Scheduled Tasks popover points at its row with an arrow outlined like its border, the task card menu opens with its top leading corner at the pointer and each row leads with its icon before a title read from the leading edge; the Plugins and Debug menus open below their titles with their whole width on the screen (inside the window on Linux, which opens them from its app bar), the Plugins menu's Add Plugin Mode and Plugin Catalog titles start at one inset, and every built-in plugin row (Changes, Pull request mode, Pull requests, Agents info, Scheduled Tasks, Built-in Commands) leads with the icon plugin list reports, each one the app bundles a Linux glyph for; and the Chat row's hover hint opens just below the pointer with its leading edge a little before it, inside the window's leading edge. The desktop's own theme changes none of this: the Plugins and Debug menus' titles share one height, drawn in the appearance's label color on Linux, whose app bar draws them, and on Linux, under a desktop GTK theme unlike GTK's own, the board, Settings, its Theme menu and the repository popover show none of the theme's colors. The Done archive offers no pull request for a done task without a repository, a task given a repeating schedule leaves the board and its epic, and the Scheduled Tasks popover shows each next run on the 24-hour clock, as its rule does.
test('test_whole_screen_appearance', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(900_000)
  // The capture folder marks that this case ran, so the comparison fails when a small display
  // left it without captures instead of skipping as for a run that did not select the case.
  const captures = captureDirectory(CASE)
  const initial = seedInitialTasks(playhouse)
  const claude = playhouse.claudeFixture('claude-fixture-ui')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  // The native case's Codex fixture, whose account the sidebar's Agents info section shows.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // On Linux the desktop names a GTK theme unlike GTK's own; the app must not take any of its colors.
  if (linux) Object.assign(playhouse.env, desktopThemeProbe(playhouse.root))
  const lifecycleWarnings: string[] = []
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  page.on('console', message => {
    if (/app-focus listeners|derived_inert/.test(message.text())) lifecycleWarnings.push(message.text())
  })
  await expect(page.getByTestId('board-title')).toBeVisible()
  const reference = await isReferenceDisplay(app)
  if (reference) await sizeWindow(app, page)
  /** On Linux, that the window shows none of the desktop theme's colors now. */
  const expectNoDesktopTheme = async (surface: string, theme: string) => {
    if (!linux) return
    const shown = desktopThemePixels(captureScreen(await contentBounds(app)))
    expect(shown, `${surface} in ${theme} shows none of the desktop theme's colors.`).toBeLessThanOrEqual(4)
  }
  function checkChrome(bitmap: ReturnType<typeof captureScreen>, theme: string, active: boolean) {
    const scale = bitmap.width / 1680
    const dark = theme === 'dark'
    const at = (x: number, y: number) => pixelAt(bitmap, x * scale / bitmap.width, y * scale / bitmap.height)
    const controls = [16, 39, 62].map(x => at(x, 16))
    if (active) {
      expect(controls[0][0] - controls[0][1]).toBeGreaterThan(100)
      expect(controls[1][1] - controls[1][2]).toBeGreaterThan(100)
      expect(controls[2][1] - controls[2][0]).toBeGreaterThan(80)
    } else {
      for (const light of controls) {
        expect(Math.max(...light) - Math.min(...light)).toBeLessThan(20)
        expect(Math.abs(light[0] - at(500, 16)[0])).toBeGreaterThan(15)
      }
    }
    const ink = []
    for (let y = 6; y < 26; y++) for (let x = 86; x < 210; x++) ink.push(at(x, y)[0])
    // Full-resolution native window attachments. The downscaled PNGs have different ink extrema.
    const native = dark ? (active ? 159 : 100) : (active ? 76 : 191)
    expect(Math.abs((dark ? Math.max(...ink) : Math.min(...ink)) - native)).toBeLessThan(18)
  }
  async function expectSpread(control: Locator) {
    const geometry = await control.evaluate(element => {
      let row = element.parentElement
      while (row && !row.querySelector(':scope > [data-atom="Spacer"]')) row = row.parentElement
      if (!row?.parentElement) throw Error('No enclosing Spacer row')
      const parent = row.parentElement
      const styles = getComputedStyle(parent)
      const end = Array.from(row.children).filter(child => child.hasAttribute('data-atom')).at(-1)!
      const inset = row.getBoundingClientRect().right - end.getBoundingClientRect().right
      return { inset, row: row.getBoundingClientRect().width, offered: parent.clientWidth -
        parseFloat(styles.paddingLeft) - parseFloat(styles.paddingRight) }
    })
    expect(geometry.inset, JSON.stringify(geometry)).toBeLessThanOrEqual(18)
    expect(geometry.row, JSON.stringify(geometry)).toBeGreaterThanOrEqual(geometry.offered - 2)
  }
  const capture = async (surface: string, theme: string) => {
    if (['settings', 'theme-menu', 'board', 'repository-popover'].includes(surface)) await expectNoDesktopTheme(surface, theme)
    if (!linux && surface.startsWith('skills')) {
      const infos = page.locator('[data-testid*="intro-"] [data-icon="info.circle"]:visible')
      const visible = await infos.all()
      expect(visible.length).toBeGreaterThan(0)
      for (const info of visible) await expectSpread(info)
    }
    if (!reference) return
    if (!linux && surface === 'settings') {
      checkChrome(captureScreen(await contentBounds(app), join(captures, `window-inactive-${theme}.png`), 'display'), theme, false)
    }
    // macOS's Settings is a window over the board, so it is read from the screen with the board's.
    if (!linux && ['settings', 'theme-menu'].includes(surface)) captureScreen(await contentBounds(app), join(captures, `screen-${surface}-${theme}.png`))
    else await captureWindow(page, CASE, `screen-${surface}-${theme}`)
  }
  /** A capture of the window's content from the screen, for what the system draws over it (the folder chooser). */
  const captureScreenWindow = async (surface: string, theme: string) => {
    await expectNoDesktopTheme(surface, theme)
    const shown = captureScreen(await contentBounds(app), reference ? join(captures, `screen-${surface}-${theme}.png`) : undefined)
    // GTK draws its folder chooser in the saved appearance too, not the desktop theme's.
    if (linux) {
      const chooser = pixelAt(shown, 0.5, 0.6)
      expect(theme === 'dark' ? Math.max(...chooser) < 110 : Math.min(...chooser) > 200, `The folder chooser is drawn in ${theme}: ${chooser}`).toBe(true)
    }
  }
  const crop = async (locator: Locator, name: string) => {
    if (!reference) return
    if (linux) return void await captureElement(locator, CASE, `${name}-dark`)
    // Locator screenshots round both edges outward. Use the control's measured
    // point size so a fractional origin does not add an extra row or column.
    await locator.scrollIntoViewIfNeeded()
    const rect = await frame(locator)
    await page.screenshot({
      path: join(captures, `${name}-dark.png`), scale: 'css', animations: 'disabled', caret: 'hide',
      clip: { x: Math.round(rect.x), y: Math.round(rect.y), width: Math.round(rect.width), height: Math.round(rect.height) }
    })
  }
  const reviewTitle = boardFixture().initial.find(task => task.key === 'review')!.title

  for (const theme of ['dark', 'light'] as const) {
    await applyTheme(app, playhouse, page, theme)
    // Settings and its Theme menu (support/settings.ts); its folder chooser comes last, below.
    await showSettingsSurfaces(app, page, playhouse, theme, surface => capture(surface, theme),
      linux ? undefined : surface => captureScreenWindow(surface, theme))
    expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe(theme)
    const card = page.getByTestId(`task-card-${initial.review}`)
    await expect(card).toBeVisible()
    const cardTitle = page.getByTestId(`task-title-${initial.review}`)
    const [cardBox, titleBox] = [await card.boundingBox(), await cardTitle.boundingBox()]
    expect(Math.abs(titleBox!.x - cardBox!.x - 14), 'The task title has one card inset.').toBeLessThanOrEqual(2)
    await assertCanvas(page, theme)
    if (!linux) {
      for (const badge of await page.locator('[data-testid^="column-count-"]:visible').all()) await expectSpread(badge)
    }
    await capture('board', theme)
    if (!linux && reference) {
      const bounds = await contentBounds(app)
      const board = captureScreen(bounds, join(captures, `window-active-${theme}.png`), 'display')
      checkChrome(board, theme, true)
      const target = theme === 'dark' ? [35, 41, 43] : [255, 255, 255]
      for (const y of [10, 31]) {
        const pixel = pixelAt(board, 0.6, y / bounds.height)
        target.forEach((value, channel) => expect(Math.abs(pixel[channel] - value)).toBeLessThanOrEqual(4))
      }
    }
    // Linux's title bar draws the menus' titles in the appearance's label color, whatever the desktop's theme.
    if (linux) for (const id of ['plugins-menu', 'debug-menu']) {
      const ink = titleInk(decodePNG(await page.getByTestId(id).screenshot({ scale: 'css' })))
      expect(Math.max(...ink) - Math.min(...ink) <= 40 && (theme === 'dark' ? Math.min(...ink) >= 170 : Math.max(...ink) <= 90),
        `The ${id} title is drawn in the ${theme} label color: ${ink}`).toBe(true)
    }
    // Text keeps one line where macOS's metrics give it one, and a card shows its creation date
    // as a medium date in the user's locale (US English here, as the run sets none).
    const documentTitle = page.getByTestId(`task-title-${initial.document}`)
    await expect(documentTitle).toBeVisible()
    expect((await documentTitle.boundingBox())!.height, 'The card title Document the export options fits on one line.')
      .toBeLessThanOrEqual(24)
    const monitors = page.getByTestId('monitors-sidebar')
    await expect(monitors).toBeVisible({ timeout: 5_000 })
    expect((await monitors.boundingBox())!.height, "The sidebar's Monitors entry fits on one line.").toBeLessThanOrEqual(40)
    const createdAt = playhouse.cli<{ createdAt?: string }>('task', 'get', initial.document).createdAt
    expect(createdAt, 'The task records when it was created.').toBeTruthy()
    const medium = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: playhouse.env.TZ }).format(new Date(createdAt!))
    await expect(page.getByTestId(`task-created-time-${initial.document}`), 'The card shows its creation date as a medium date.').toHaveText(medium)

    await openTask(page, reviewTitle)
    await expect(page.getByTestId('message-composer')).toBeVisible()
    await settle(page)
    const sidebar = (await page.getByTestId('task-sidebar').boundingBox())!
    const changesTitle = (await page.getByTestId('workspace-changes-title').boundingBox())!
    expect(Math.abs(changesTitle.y + changesTitle.height / 2 - 104)).toBeLessThan(3)
    const emptyChanges = (await page.getByTestId('workspace-changes-empty').boundingBox())!
    expect(Math.abs(emptyChanges.x + emptyChanges.width / 2 - sidebar.x - sidebar.width / 2)).toBeLessThan(2)
    expect(Math.abs(emptyChanges.y + emptyChanges.height / 2 - 493)).toBeLessThan(5)
    await capture('task-conversation', theme)
    await expectConversationFillsPanel(page, `The empty conversation in ${theme}`, 'empty')
    const modelButton = page.getByTestId('model-picker-menu')
    await modelButton.click()
    const modelRow = page.getByTestId('model-picker-popover').getByRole('button').first()
    await expect(modelRow).toBeFocused()
    await expect(modelRow).toHaveCSS('outline-style', 'none')
    await page.keyboard.press('Escape')
    await expect(modelButton).toBeFocused()
    await expect(modelButton).toHaveCSS('outline-style', 'solid')
    // The task's repository popover.
    const repository = page.getByTestId('conversation-repository-badge-primary')
    await expect(repository).toBeVisible({ timeout: 10_000 })
    await repository.click()
    const branchFrom = page.getByTestId('conversation-repository-branch-from-value')
    await expect(branchFrom, 'The repository popover shows the branch it starts from.').toHaveAttribute('aria-label', 'main', { timeout: 10_000 })
    await settle(page)
    await expect(page.getByTestId('conversation-repository-branch-value')).toHaveAttribute('data-shown-text', 'auto')
    if (!linux) {
      const settingsBounds = (await branchFrom.locator('xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ph-popover ")][1]').boundingBox())!
      expect(Math.abs(settingsBounds.x - 1307)).toBeLessThan(3)
      expect(Math.abs(settingsBounds.y - 96)).toBeLessThan(3)
    }
    await capture('repository-popover', theme)
    await page.keyboard.press('Escape')
    await expect(branchFrom).toHaveCount(0, { timeout: 5_000 })
    // The Skills page, whose Skills, Rules and MCP tabs fit on one line.
    await openSkillsPage(page)
    const kinds = page.getByTestId('skills-kind-picker')
    await expect(kinds).toBeVisible()
    expect((await kinds.boundingBox())!.width).toBeLessThan(195)
    expect((await kinds.boundingBox())!.height, 'The Skills, Rules, and MCP labels fit on one line.').toBeLessThanOrEqual(34)
    await settle(page)
    await capture('skills', theme)
    await page.getByTestId('skills-back-button').click()
    await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
    await returnToBoard(page)
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
    expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe(theme)
  }

  // The standalone chat in each theme, after both have shown every surface above.
  for (const theme of ['dark', 'light'] as const) {
    await applyTheme(app, playhouse, page, theme)
    await page.getByTestId('chat-sidebar-button').click()
    const chat = page.getByTestId('chat-sidebar')
    await expect(chat, 'The Chat row opens the standalone chat.').toBeVisible({ timeout: 10_000 })
    await settle(page)
    for (const id of ['conversation-plan-button', 'conversation-goal-button', 'conversation-provider-menu', 'composer-send-in-parallel-button']) {
      await expect(page.getByTestId('chat-sidebar').getByTestId(id)).toBeVisible()
    }
    const attach = (await chat.getByTestId('composer-attach-button').boundingBox())!
    const provider = (await chat.getByTestId('conversation-provider-menu').boundingBox())!
    const skills = (await chat.getByTestId('open-skills-button').boundingBox())!
    expect(skills.x).toBeGreaterThanOrEqual(attach.x + attach.width)
    expect(provider.y).toBeGreaterThan(attach.y + attach.height)
    const empty = (await chat.getByTestId('conversation-scroll-view').boundingBox())!
    const prompt = (await chat.getByTestId('model-prompt').boundingBox())!
    // Native centers the icon and prompt inside 280 points with 38-point insets.
    expect(Math.abs(prompt.y - (empty.y + 38 + 140 + 14))).toBeLessThan(12)
    expect(Math.abs(prompt.x + prompt.width / 2 - empty.x - empty.width / 2)).toBeLessThan(2)
    await capture('standalone-chat', theme)
    await page.getByTestId('chat-sidebar-button').click()
    await expect(chat).toHaveCount(0, { timeout: 5_000 })
    if (reference) await sizeWindow(app, page)
    expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe(theme)
  }
  // An invalid appearance is refused without changing the saved theme.
  expect(playhouse.cliFailure('settings', 'set-appearance', 'sepia').code).toBe('invalid_argument')
  expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe('light')

  // Dark appearance with the shared busy board of the screen fixtures.
  await applyTheme(app, playhouse, page, 'dark')
  const { ids, epic } = seedBusyBoard(playhouse)
  const fixture = boardFixture()
  const tasks = playhouse.tasks()
  // Every task the fixture leaves without a status stays in Backlog.
  const placed = new Set(fixture.statuses.flatMap(entry => entry.tasks))
  const backlog = Object.keys(ids).filter(key => !placed.has(key))
  expect(backlog.length).toBeGreaterThan(0)
  for (const key of backlog) {
    expect(tasks.find(task => task.id === ids[key])?.status).toBe('Backlog')
    await expect(page.getByTestId('column-backlog').getByTestId(`task-card-${ids[key]}`)).toBeVisible()
  }
  for (const { status, tasks: keys } of fixture.statuses) {
    for (const key of keys) expect(tasks.find(task => task.id === ids[key])?.status).toBe(status)
    if (status === 'Done') continue
    const column = page.getByTestId(`column-${status.toLowerCase().replaceAll(' ', '-')}`)
    for (const key of keys) await expect(column.getByTestId(`task-card-${ids[key]}`)).toBeVisible()
  }
  // The labels and the open epic persist through the CLI.
  const labels = playhouse.cli<{ name: string; tasks: { id: string }[] }[]>('label', 'list')
  for (const label of fixture.labels) {
    const stored = labels.find(candidate => candidate.name === label.name)
    expect(stored, `The ${label.name} label persists.`).toBeTruthy()
    expect(stored!.tasks.map(task => task.id).sort()).toEqual(label.tasks.map(key => ids[key]).sort())
  }
  const stored = playhouse.cli<{ title: string; isExpanded: boolean; tasks: { id: string }[] }>('epic', 'get', epic)
  expect(stored.title).toBe(fixture.epic.title)
  expect(stored.isExpanded).toBe(fixture.epic.expanded)
  expect(stored.tasks.map(task => task.id).sort()).toEqual(fixture.epic.tasks.map(key => ids[key]).sort())
  await assertCanvas(page, 'dark')
  await expect(page.getByTestId(`epic-progress-${epic}`), 'The open epic heads its tasks with its progress.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId(`task-label-tag-${ids.spacing}-0`), 'The labels tag their cards.').toBeVisible({ timeout: 10_000 })

  const card = page.getByTestId(`task-card-${ids.profile}`)
  await expect(card).toBeVisible()
  await settle(page)
  await capture('board-busy', 'dark')
  const newTask = page.getByTestId('new-task-button')
  await crop(card, 'element-task-card')
  await crop(newTask, 'element-new-task-button')
  await crop(page.getByTestId('chat-sidebar-button'), 'element-chat-row')
  if (!linux) {
    const archive = await page.getByTestId('done-archive-button').boundingBox()
    expect(archive?.width).toBe(54)
    expect(archive?.height).toBe(38)
    const glyph = await frame(page.getByTestId('done-archive-button').locator('[data-icon="archivebox"]'))
    expect(glyph.y + glyph.height / 2 - archive!.y).toBeCloseTo(19.5, 1)
    await expect(newTask).toHaveCSS('border-radius', '5px')
    await expect(newTask).toHaveCSS('font-variation-settings', /wght.*560/)
  }
  await crop(page.getByTestId('done-archive-button'), 'element-done-archive-icon')
  // A Backlog card, whose Send arrow keeps its place without heightening its time row; the
  // Waiting Response card, opaque over its column's tint; and the Codex account, shortened in the middle.
  await crop(page.getByTestId(`task-card-${initial.document}`), 'element-backlog-card')
  if (!linux) {
    const waiting = (await page.getByTestId(`task-card-${ids.wording}`).boundingBox())!
    const date = (await page.getByTestId(`task-created-time-${ids.wording}`).boundingBox())!
    expect(waiting.width).toBe(236)
    expect(Math.abs(date.y + date.height / 2 - waiting.y - 65)).toBeLessThan(1)
    const chatRow = (await page.getByTestId('chat-sidebar-button').boundingBox())!
    expect(chatRow.height).toBe(34)
    expect(Math.abs(chatRow.y + chatRow.height / 2 - 157)).toBeLessThan(2)
  }
  await crop(page.getByTestId(`task-card-${ids.wording}`), 'element-waiting-card')
  const account = page.getByTestId('agents-info-codex-account')
  await expect(account).toHaveAttribute('aria-label', 'codex-fixture@example.com Plus', { timeout: 30_000 })
  if (!linux) {
    await expect(account).toHaveAttribute('data-shown-text', 'codex-fixture…ple.com Plus')
    await expect(account).toHaveCSS('letter-spacing', '-0.075px')
    await expect(page.getByTestId(`task-title-${ids.wording}`).locator('[data-atom="Text"]')).toHaveCSS('translate', '0.5px')
    const lines = await page.getByTestId(`task-title-${ids.wording}`).evaluate(title => {
      const node = title.querySelector('[data-atom="Text"]')!.firstChild!
      const words = new Map<number, string[]>()
      for (const match of node.textContent!.matchAll(/\S+/g)) {
        const range = document.createRange()
        range.setStart(node, match.index!)
        range.setEnd(node, match.index! + match[0].length)
        const y = range.getBoundingClientRect().top
        words.set(y, [...(words.get(y) ?? []), match[0]])
      }
      return Array.from(words.values(), line => line.join(' '))
    })
    expect(lines).toEqual(['Confirm the release', 'notes wording'])
  }
  await crop(account, 'element-agents-account')
  const bezel = decodePNG(await newTask.screenshot({ scale: 'css' }))
  expect(accentShare(bezel), "New Task's bezel is the board's tint.").toBeGreaterThan(0.4)
  expect(Math.abs((accentMean(bezel)?.[2] ?? 0) - 204),
    "The board's tint is the workspace's blue (#007ACC), not the system accent.").toBeLessThanOrEqual(15)

  // The task card's menu and the sheets it opens: it opens with its top leading corner at the
  // pointer, each row leads with its icon before a title read from the leading edge, and nothing
  // around it is drawn black.
  const rightClickCard = async (item: string) => {
    await settle(page)
    await card.click({ button: 'right' })
    const row = page.getByTestId(item)
    await expect(row, `The task card menu offers ${item}.`).toBeVisible({ timeout: 5_000 })
    return row
  }
  const rename = await rightClickCard('rename-task-menu-item')
  const menu = page.locator('.ph-card-menu')
  await page.waitForFunction(() => document.getAnimations().every(animation => animation.playState !== 'running'))
  const [menuBox, pointer, renameBox] = [await frame(menu), await frame(card), await frame(rename)]
  expect(Math.abs(menuBox.x - pointer.midX), `The card menu ${JSON.stringify(menuBox)} opens at the pointer ${pointer.midX}.`).toBeLessThanOrEqual(10)
  expect(Math.abs(menuBox.y - pointer.midY), `The card menu ${JSON.stringify(menuBox)} opens at the pointer ${pointer.midY}.`).toBeLessThanOrEqual(10)
  const renameRow = popupPixels(await pageRegion(page, menuBox), [[renameBox.y - menuBox.y, renameBox.bottom - menuBox.y]])
  expectNoBlackCorners(renameRow.corners, 'The task card menu')
  const renameInk = renameRow.runs[0] ?? []
  expect(renameInk.length >= 2 && renameInk[0] >= 10 && renameInk[0] <= 28 && renameInk[1] >= 32 && renameInk[1] <= 48,
    `The Rename row shows its icon 10–28 points in, then its title 32–48 points in: ${renameInk}`).toBe(true)
  expect(menuBox.width).toBeLessThan(145)
  const starts = await menu.locator('.ph-card-menu-item').evaluateAll(rows => rows.map(row => {
    const range = document.createRange()
    range.selectNodeContents(row.lastChild!)
    return range.getBoundingClientRect().left
  }))
  expect(new Set(starts).size).toBe(1)
  await expect(menu.locator('[data-destructive]')).toHaveCSS('color', await menu.evaluate(node => getComputedStyle(node).color))
  await expect(rename.locator('.menu-icon')).toHaveCSS('color', 'rgb(0, 122, 204)')
  await expect(menu).toHaveCSS('border-radius', '12px')
  await expect(menu).toHaveCSS('box-shadow', /inset/)
  await crop(menu, 'task-context-menu')
  // Native captures the full row, including both gutters outside the highlight.
  if (reference) await page.screenshot({
    path: join(captures, 'element-menu-row-dark.png'), scale: 'css', animations: 'disabled', caret: 'hide',
    clip: { x: menuBox.x, width: menuBox.width, y: renameBox.y, height: renameBox.height }
  })
  await rename.click()
  const renameField = page.getByTestId('rename-task-title-field')
  await expect(renameField).toBeVisible({ timeout: 5_000 })
  await settle(page)
  if (!linux) {
    const save = page.getByTestId('save-task-rename-button')
    await expectSpread(save)
    await expect(save).toHaveCSS('background-color', 'rgb(0, 122, 204)')
  }
  const checkSheet = async () => {
    const sheet = page.locator('.ph-modal')
    await expect(sheet).toHaveCSS('background-color', 'rgb(36, 40, 42)')
    await expect(sheet).toHaveCSS('box-shadow', /inset/)
    await expect(page.locator('.ph-modal-backdrop')).toHaveCSS('background-color', 'rgba(22, 23, 24, 0.61)')
    await expect(sheet.locator('input:focus, button:focus')).toHaveCount(1)
    await expect(sheet.locator('input:focus, button:focus')).toHaveCSS('outline-style', 'none')
    expect(await sheet.locator('.field:focus-within').evaluateAll(fields =>
      fields.some(field => getComputedStyle(field).boxShadow.includes('3.5px')))).toBe(false)
    await expect(sheet).toHaveCSS('border-radius', '24px')
    await expect(sheet.locator('input:focus, button:focus')).toHaveCount(1)
  }
  await checkSheet()
  await capture('rename-sheet', 'dark')
  await page.keyboard.type('Replacement')
  const editing = page.locator('.ph-modal input:focus')
  await expect(editing).toHaveValue('Replacement')
  await editing.click()
  await page.keyboard.type(' two words')
  await expect(editing).toHaveCSS('outline-style', 'none')
  await page.keyboard.press('Tab')
  await expect(page.locator('.ph-modal :focus')).toHaveCSS('outline-style', 'solid')
  await page.keyboard.press('Escape')
  await expect(renameField).toHaveCount(0, { timeout: 5_000 })
  await (await rightClickCard('edit-task-labels-menu-item')).click()
  const labelsSheet = page.getByTestId('task-labels')
  await expect(labelsSheet).toBeVisible({ timeout: 5_000 })
  await settle(page)
  await checkSheet()
  await capture('labels-sheet', 'dark')
  await page.getByTestId('task-labels-close').click()
  await expect(labelsSheet).toHaveCount(0, { timeout: 5_000 })
  await (await rightClickCard('move-task-to-epic-menu-item')).click()
  const epicPicker = page.getByTestId('epic-picker')
  await expect(epicPicker).toBeVisible({ timeout: 5_000 })
  await settle(page)
  await checkSheet()
  await capture('add-to-epic', 'dark')
  await page.getByTestId('epic-picker-close').click()
  await expect(epicPicker).toHaveCount(0, { timeout: 5_000 })
  // Token Stats for a task with no recorded tokens.
  await (await rightClickCard('token-stats-task-menu-item')).click()
  const tokenStatsEmpty = page.getByTestId('token-stats-empty')
  await expect(tokenStatsEmpty).toBeVisible({ timeout: 10_000 })
  await settle(page)
  await checkSheet()
  await capture('token-stats', 'dark')
  await page.getByTestId('close-token-stats-button').click()
  await expect(tokenStatsEmpty).toHaveCount(0, { timeout: 5_000 })

  // The board's panels and popovers: the Done archive.
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${ids.colors}`), 'The archive lists the done task.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('done-archive-panel')).toBeVisible()
  await expect(page.getByTestId(`done-archive-create-pr-${ids.colors}`), 'A done task without a repository offers no pull request.').toHaveCount(0)
  await settle(page)
  await capture('done-archive', 'dark')
  await page.getByTestId('close-done-archive-button').click()
  await expect(page.getByTestId('done-archive-panel')).toHaveCount(0, { timeout: 5_000 })

  // The Scheduled Tasks popover, empty and then with both schedules.
  const entry = page.getByTestId('plugin-entry-scheduled-tasks')
  const schedules = page.getByTestId('plugin-surface-scheduled-tasks')
  const openSchedules = async () => {
    await expect(entry, "The board's sidebar shows the Scheduled Tasks button.").toBeVisible({ timeout: 10_000 })
    await entry.click()
    await expect(schedules, 'The Scheduled Tasks button opens its popover.').toBeVisible({ timeout: 10_000 })
  }
  const closeSchedules = async () => {
    await page.keyboard.press('Escape')
    await expect(schedules, 'Escape closes the Scheduled Tasks popover.').toHaveCount(0, { timeout: 5_000 })
  }
  await openSchedules()
  await expect(page.getByTestId('scheduled-tasks-empty')).toBeVisible({ timeout: 10_000 })
  await settle(page)
  const scheduledEntry = (await entry.boundingBox())!, schedulePane = (await schedules.boundingBox())!
  expect(scheduledEntry.y + scheduledEntry.height / 2).toBeGreaterThan(schedulePane.y)
  expect(scheduledEntry.y + scheduledEntry.height / 2).toBeLessThan(schedulePane.y + schedulePane.height)
  if (!linux) {
    const emptyTitle = (await schedules.getByText('No scheduled tasks', { exact: true }).boundingBox())!
    expect(Math.abs(emptyTitle.y + emptyTitle.height / 2 - 188)).toBeLessThan(3)
    expect(Math.abs(schedulePane.y + schedulePane.height - 427)).toBeLessThan(3)
  }
  await capture('scheduled-popover-empty', 'dark')
  // Its lower corners and the window beside its arrow show what lies under it, never black.
  const popover = page.locator('.ph-popover').filter({ has: schedules })
  expectNoBlackCorners(popupPixels(await pageRegion(page, await frame(popover))).corners.slice(2), 'The Scheduled Tasks popover')
  // Its arrow points at the row, outlined like its border, just past the row's trailing edge.
  const entryBox = await frame(entry)
  const arrow = popupPixels(await pageRegion(page, { x: entryBox.right + 1, y: entryBox.midY - 4, width: 8, height: 9 })).peak
  expect(arrow, "The Scheduled Tasks popover's arrow points at its row, outlined.").toBeGreaterThanOrEqual(60)
  // The arrow keeps the popover's body off the row.
  const surfaceBox = await frame(schedules)
  expect(surfaceBox.x - entryBox.right, `The Scheduled Tasks popover's arrow keeps its body off the row: ${JSON.stringify(surfaceBox)} beside ${JSON.stringify(entryBox)}.`)
    .toBeGreaterThanOrEqual(12)
  const besideArrow: number[] = []
  for (const top of [entryBox.midY - 13, entryBox.midY + 9])
    besideArrow.push(popupPixels(await pageRegion(page, { x: entryBox.right + 2, y: top, width: 4, height: 4 })).peak)
  expectNoBlackCorners(besideArrow, 'The Scheduled Tasks popover beside its arrow')
  await closeSchedules()
  // The daily and weekly schedules persist through the CLI.
  seedSchedules(playhouse, ids)
  const scheduled = playhouse.cli<{ tasks: { id: string }[] }>('schedule', 'list').tasks
  expect(scheduled.map(task => task.id).sort()).toEqual(fixture.schedules.map(schedule => ids[schedule.task]).sort())
  for (const schedule of fixture.schedules) {
    const record = JSON.stringify(scheduled.find(task => task.id === ids[schedule.task]))
    expect(record, `The ${schedule.title} schedule persists.`).toContain(schedule.title)
  }
  await openSchedules()
  for (const schedule of fixture.schedules)
    await expect(page.getByTestId(`scheduled-task-row-${ids[schedule.task]}`), `The popover lists the ${schedule.title} schedule.`).toBeVisible({ timeout: 10_000 })
  // Each next run reads on the 24-hour clock, as the rule before it does.
  for (const schedule of fixture.schedules)
    await expect(page.getByTestId(`scheduled-task-summary-${ids[schedule.task]}`)).toHaveText(new RegExp(`at ${schedule.time} · Next .* ${schedule.time}$`))
  // Repeating schedules are off the board, and off the epic one of them was in.
  await expect(page.getByTestId(`epic-waiting-${epic}`), 'The epic counts only the task it still shows.').toHaveAttribute('aria-label', '1 waiting', { timeout: 10_000 })
  for (const schedule of fixture.schedules)
    await expect(page.getByTestId(`task-card-${ids[schedule.task]}`), 'A repeating schedule has no card.').toHaveCount(0)
  await settle(page)
  if (!linux) await expectSpread(page.getByTestId('scheduled-new-task-button'))
  await capture('scheduled-popover', 'dark')
  await closeSchedules()

  // The Monitors popover.
  await page.getByTestId('monitors-sidebar').click()
  await expect(page.getByTestId('monitor-new'), 'The Monitors entry opens its popover.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('monitors-empty')).toBeVisible({ timeout: 5_000 })
  await settle(page)
  await capture('monitors-popover', 'dark')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('monitor-new')).toHaveCount(0, { timeout: 5_000 })
  expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe('dark')

  // The menu bar's Plugins and Debug menus, AppKit menus read through the Accessibility API as the native
  // case reads them through its accessibility tree; on Linux, the title bar's. Their titles share one height.
  await bringToFront(app)
  const menus = await appMenus(app, page)
  const [pluginsTitle, debugTitle] = await menus.titles(['Plugins', 'Debug'])
  expect(Math.abs(pluginsTitle.height - debugTitle.height), `The Plugins and Debug titles share one height: ${JSON.stringify([pluginsTitle, debugTitle])}`)
    .toBeLessThanOrEqual(2)
  const within = menus.within
  if (!linux) {
    for (const title of ['Playhouse', 'File', 'Edit', 'View', 'Window', 'Help']) {
      const opened = await menus.open(title)
      try {
        const names = opened.rows.map(item => item.name)
        if (title === 'Edit') expect(names).toContain('Search Tasks')
        if (title === 'View') expect(names.some(name => name?.includes('Full Screen'))).toBe(true)
        if (reference) {
          writeFileSync(join(captures, title + '.json'), JSON.stringify(names))
          captureScreen(opened.menu, join(captures, title + '.png'))
        }
      } finally {
        pressEscape()
      }
      await expect.poll(() => menus.isOpen()).toBe(false)
    }
    await bringToFront(app)
    for (const activate of [() => chooseMenuItem(app, ['Edit', 'Search Tasks']), () => page.keyboard.press('Meta+f')]) {
      await activate()
      await expect(page.getByTestId('board-search-field').locator('input')).toBeFocused()
      await page.getByTestId('close-board-search-button').click()
    }
  }
  for (const [title, row] of [['Plugins', 'Plugin Catalog'], ['Debug', 'Highlight Native Atoms']] as const) {
    const opened = await menus.open(title)
    try {
      if (!linux && title === 'Debug') expect(opened.rows.map(item => item.name)).toContain('Import Conversation…')
      expect(opened.rows.some(candidate => candidate.name === row), `The ${title} menu offers ${row}: ${opened.rows.map(candidate => candidate.name)}`).toBe(true)
      expect(await menus.isOpen(), `The ${title} menu is on the screen.`).toBe(true)
      // It opens below its title with its whole width on the screen, and nothing around it is drawn black.
      const menuFrame = opened.menu
      expect(menuFrame.x >= within.x && menuFrame.x + menuFrame.width <= within.x + within.width && menuFrame.y >= opened.title.y + opened.title.height - 2,
        `The ${title} menu ${JSON.stringify(menuFrame)} opens below its title ${JSON.stringify(opened.title)} inside ${JSON.stringify(within)}.`).toBe(true)
      // Keep the original display pixels for matched-scale comparison of AppKit surfaces.
      if (reference && !linux) captureScreen(menuFrame, join(captures, '..', title.toLowerCase() + '-menu-display.png'), 'display')
      const bitmap = captureScreen(menuFrame, reference ? join(captures, `${title.toLowerCase()}-menu-dark.png`) : undefined)
      if (title === 'Plugins') {
        if (!linux && reference) expect(menuFrame.width).toBe(416)
        // Add Plugin Mode and Plugin Catalog read from one inset; every built-in plugin's row leads with its icon, then its title.
        const plugins = ['Changes — Conversation sidebar', 'Pull request mode — Task card', 'Pull requests — Task card',
          'Agents info — Main sidebar bottom', 'Scheduled Tasks — Main sidebar', 'Built-in Commands — Headless (slash commands only)']
        const rows = ['Add Plugin Mode', 'Plugin Catalog', ...plugins].map(name => opened.rows.find(candidate => candidate.name === name))
        expect(rows.every(Boolean), `The Plugins menu lists every built-in plugin: ${opened.rows.map(candidate => candidate.name)}`).toBe(true)
        const pixels = popupPixels(bitmap, rows.map(rowFrame => [rowFrame!.y - menuFrame.y, rowFrame!.y + rowFrame!.height - menuFrame.y] as [number, number]))
        expectNoBlackCorners(pixels.corners, 'The Plugins menu')
        const insets = pixels.runs.slice(0, 2).map(runs => runs[0] ?? -1)
        expect(insets.length === 2 && insets.every(inset => inset >= 12 && inset <= 22) && Math.abs(insets[0] - insets[1]) <= 2,
          `Add Plugin Mode and Plugin Catalog start 12–22 points in, at one inset: ${insets}`).toBe(true)
        plugins.forEach((name, index) => {
          const plugin = pixels.runs[index + 2] ?? []
          expect(plugin.length >= 2 && plugin[0] >= 12 && plugin[0] <= 22 && plugin[1] >= 32 && plugin[1] <= 44,
            `The ${name} plugin row shows its icon 12–22 points in, then its title 32–44 points in: ${plugin}`).toBe(true)
        })
      }
    } finally {
      pressEscape()
    }
    await expect.poll(() => menus.isOpen(), { timeout: 5_000, message: `Escape closes the ${title} menu.` }).toBe(false)
  }

  // The Chat row's hover hint, AppKit's help tag for its title, shown for a real pointer resting on it.
  const chatRow = page.getByTestId('chat-sidebar-button')
  await expect(chatRow, 'The Chat row names its shortcut in its hover hint.').toHaveAttribute('title', linux ? 'Open the standalone chat (Shift+Ctrl+C)' : 'Open the standalone chat (⇧⌘C)')
  await bringToFront(app)
  const rowFrame = await screenFrame(app, chatRow)
  const window = await contentBounds(app)
  const hover = { x: Math.round(rowFrame.x + rowFrame.width * 0.5), y: Math.round(rowFrame.y + rowFrame.height / 2) }
  // Soon after another hint, AppKit shows this one at once, so on macOS the capture without it is taken
  // before the pointer arrives, from below the row, whose hover fill would differ. X11's hint can overlap the row.
  const hintTop = linux ? hover.y : Math.ceil(rowFrame.y + rowFrame.height)
  const hintArea: Rect = { x: window.x, y: hintTop, width: 520, height: hover.y + 90 - hintTop }
  const hoverRow = () => {
    for (const fraction of [0.35, 0.45]) movePointer(Math.round(rowFrame.x + rowFrame.width * fraction), hover.y)
    movePointer(hover.x, hover.y)
  }
  if (linux) hoverRow()
  else movePointer(4, 4)
  await page.waitForTimeout(400)
  const beforeHint = captureScreen(hintArea)
  if (!linux) hoverRow()
  let hintBox: Rect | undefined
  await expect.poll(() => (hintBox = changedBox(beforeHint, captureScreen(hintArea), 16)) !== undefined,
    { timeout: 10_000, intervals: [300], message: "The Chat row's hover hint shows." }).toBe(true)
  await page.waitForTimeout(300)
  hintBox = helpTagBox(beforeHint, captureScreen(hintArea))!
  const tooltip: Rect = { x: hintArea.x + hintBox.x, y: hintArea.y + hintBox.y, width: hintBox.width, height: hintBox.height }
  if (!linux) expect(tooltip.y, 'The capture holds the whole help tag.').toBeGreaterThan(hintTop)
  const hoverSpan = [rowFrame.x + rowFrame.width * 0.35, rowFrame.x + rowFrame.width * 0.65]
  expect(tooltip.x >= window.x && tooltip.y >= hover.y && tooltip.y <= hover.y + 32
    && tooltip.x >= Math.min(hover.x, hoverSpan[0]) - 32 && tooltip.x <= Math.max(hover.x, hoverSpan[1]) + 4,
  `The Chat row's help tag ${JSON.stringify(tooltip)} opens just below and before the pointer ${JSON.stringify(hover)}, inside the window's leading edge.`).toBe(true)
  // GTK's hover hint is square and filled black inside its light border, unlike AppKit's rounded gray one.
  const tooltipPixels = popupPixels(captureScreen(tooltip, reference ? join(captures, 'chat-tooltip-dark.png') : undefined), [], linux ? 0 : 1)
  expectNoBlackCorners(tooltipPixels.corners, "The Chat row's help tag")
  // The native case reads the display's own pixels for this, not averaged ones.
  const tag = captureScreen(tooltip, reference && !linux ? join(captures, '..', 'chat-tooltip-display.png') : undefined, 'display')
  const levels = Array.from({ length: tag.width * tag.height }, (_, index) => Math.max(...tag.rgba.subarray(index * 4, index * 4 + 3))).sort((a, b) => a - b)
  expect(levels[Math.floor(levels.length / 2)], "The Chat row's help tag is dark in dark appearance.").toBeLessThan(110)
  expect(popupPixels(tag).peak, "The Chat row's help tag text is near white.").toBeGreaterThanOrEqual(225)
  if (linux) expect(desktopThemePixels(tag), "The Chat row's help tag shows none of the desktop theme's colors.").toBeLessThanOrEqual(4)
  // The real pointer leaves the window, so it can't hover what the rest of the case shows.
  movePointer(4, 4)

  // A transcript: a user message, the agent's markdown and tool calls, then its question.
  const transcript = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Summarize the release checklist', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, 'Summarize the release checklist')
  await sendFromComposer(page, 'Please show-tool-calls-inline.')
  await expect.poll(() => (playhouse.cli<{ messages?: { role: string; phase?: string }[] }>('conversation', 'history', transcript).messages ?? [])
    .some(message => message.role === 'assistant' && message.phase === 'final_answer'),
  { timeout: 40_000, message: 'The tool-call turn should finish with its answer.' }).toBe(true)
  await expect(page.getByTestId('send-message-button')).toBeVisible({ timeout: 20_000 })
  await sendFromComposer(page, 'Ask a structured question.')
  const question = page.getByTestId('conversation-user-input-request')
  await expect(question, 'The structured question waits for its answer.').toBeVisible({ timeout: 20_000 })
  await settle(page)
  if (!linux) {
    const prompt = question.locator('[data-atom="Markdown"] .prose').first()
    await expect(prompt).toHaveCSS('line-height', '22px')
    const choices = await question.locator('button[data-testid^="ai-question-option-question-1-"]').all()
    const primaryColor = await question.evaluate(element => {
      const probe = document.createElement('span')
      probe.style.color = 'var(--ph-color-primary)'
      element.append(probe)
      const color = getComputedStyle(probe).color
      probe.remove()
      return color
    })
    await expect(question.getByTestId('ai-question-form-title')).toHaveCSS('color', primaryColor)
    await expect(choices[0].locator('[data-atom="Text"]').first()).toHaveCSS('color', primaryColor)
    const [first, second] = await Promise.all(choices.slice(0, 2).map(choice => choice.boundingBox()))
    expect(Math.abs(second!.y - first!.y - 46)).toBeLessThanOrEqual(2)
  }
  await capture('transcript', 'dark')
  await expectConversationFillsPanel(page, 'The transcript', 'messages')
  // The short message's bubble spans the transcript's 620-point message column.
  const bubble = page.locator('[data-testid^="user-message-"][aria-label="Ask a structured question."]')
  await expect(bubble, "The question's bubble shows.").toBeVisible({ timeout: 10_000 })
  expect((await bubble.boundingBox())!.width).toBe(620)
  if (!linux) expect(Math.round((await bubble.boundingBox())!.height)).toBe(73)
  await crop(bubble, 'element-user-bubble')
  // Answering ends the turn; then the whole conversation reads from its first message.
  const blue = page.getByTestId('ai-question-option-question-1-Blue')
  await expect(blue).toBeVisible({ timeout: 5_000 })
  await blue.scrollIntoViewIfNeeded()
  await blue.click()
  await expect(blue, 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  await page.getByTestId('submit-ai-answers-button').click()
  await expect(question, 'Submitting answers the question.').toHaveCount(0, { timeout: 10_000 })
  // Stop is hidden while a question waits, so the provider's runtime tells when the turn ends.
  await expect.poll(() => {
    const session = playhouse.cli<{ claudeSessionID?: string }>('task', 'get', transcript).claudeSessionID
    const active = playhouse.cli<{ activeThreadIDs?: string[] }>('conversation', 'runtime').activeThreadIDs ?? []
    return !!session && !active.includes(session)
  }, { timeout: 30_000, message: 'The answered question ends the turn.' }).toBe(true)
  await expect(page.getByTestId('send-message-button')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('pause-response-button')).toHaveCount(0, { timeout: 10_000 })
  // Throws with the shown count when the whole transcript does not load.
  await revealWholeTranscript(page)
  const firstMessage = page.locator('[data-testid^="user-message-"][aria-label="Please show-tool-calls-inline."]')
  await wheel(page, -40_000)
  await expect(firstMessage, 'The transcript shows its first message at the top.').toBeInViewport({ timeout: 10_000 })
  await settle(page)
  await capture('transcript-history', 'dark')
  await expectConversationFillsPanel(page, 'The whole transcript', 'messages')
  await returnToBoard(page)

  // The composer while a turn runs, with its Stop button.
  writeFileSync(`${claude}.interrupt-hold-seconds`, '120')
  playhouse.cli('task', 'create', '--title', 'Hold the screens turn', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude')
  await openTask(page, 'Hold the screens turn')
  await sendFromComposer(page, 'Hold until stopped.')
  const stop = page.getByTestId('pause-response-button')
  await expect.poll(async () => existsSync(`${claude}.interrupt-ready`) && await stop.isVisible(),
    { timeout: 20_000, message: 'The held turn shows Stop.' }).toBe(true)
  await settle(page)
  await capture('running-turn', 'dark')
  await expectConversationFillsPanel(page, 'The running turn', 'messages')
  await crop(stop, 'element-stop-button')
  const glyph = brightCentroid(await stop.screenshot({ scale: 'css' }))
  expect(glyph, 'The Stop button draws its glyph.').toBeTruthy()
  expect(Math.abs(glyph!.x - 0.5), 'The stop glyph is centered across its button.').toBeLessThanOrEqual(0.1)
  expect(Math.abs(glyph!.y - 0.5), 'The stop glyph is centered down its button.').toBeLessThanOrEqual(0.1)
  await clickStop(stop)
  await expect.poll(() => existsSync(`${claude}.interrupt-received`), { timeout: 10_000, message: 'Stop reaches the held turn.' }).toBe(true)
  writeFileSync(`${claude}.interrupt-release`, '')
  await expect(page.getByTestId('send-message-button'), 'Stop ends the held turn.').toBeVisible({ timeout: 15_000 })
  await returnToBoard(page)

  // New Task, with the composer's provider and model pickers.
  await openNewTaskConversation(page)
  await settle(page)
  await capture('new-task', 'dark')
  await expectConversationFillsPanel(page, 'New Task', 'empty')
  // The provider, the model and Send sit at the toolbar's trailing edge.
  const composerColumn = (await page.getByTestId('chat-composer').boundingBox())!
  const sendFrame = (await page.getByTestId('send-message-button').boundingBox())!
  expect(composerColumn.x + composerColumn.width - sendFrame.x - sendFrame.width, "Send ends at the composer box's trailing edge.").toBeLessThanOrEqual(48)
  // The closed provider pull-down's title and chevron take the board's tint.
  const providerMenu = page.getByTestId('conversation-provider-menu')
  expect(accentShare(decodePNG(await providerMenu.screenshot({ scale: 'css' }))), "The provider pull-down is drawn in the board's tint.").toBeGreaterThan(0.02)
  await providerMenu.click()
  const claudeChoice = page.getByTestId('conversation-provider-claude')
  await expect(claudeChoice).toBeVisible({ timeout: 5_000 })
  await page.waitForFunction(() => document.getAnimations().every(animation => animation.playState !== 'running'))
  expect((await frame(page.getByRole('menu').filter({ has: claudeChoice }))).width).toBeLessThan(160)
  const providerPanel = page.getByRole('menu').filter({ has: claudeChoice })
  await expect(providerPanel).toHaveCSS('border-radius', '10px')
  await expect(providerPanel).toHaveCSS('box-shadow', /inset/)
  await expect(providerPanel.locator('[data-icon="checkmark"]').first()).toHaveCSS('color', 'rgb(0, 122, 204)')
  await crop(page.getByRole('menu').filter({ has: claudeChoice }), 'provider-picker')
  await page.keyboard.press('Escape')
  await expect(claudeChoice).toHaveCount(0, { timeout: 5_000 })
  await page.getByTestId('model-picker-menu').click()
  const effort = page.getByTestId('model-effort-slider')
  await expect(effort).toBeVisible({ timeout: 5_000 })
  await page.waitForFunction(() => document.getAnimations().every(animation => animation.playState !== 'running'))
  // The native crop is the popover's window, which leaves its arrow and shadow 13 points on every side.
  if (!linux) await expectSpread(page.getByTestId('model-picker-popover').locator('[data-icon="checkmark"]').first())
  const picker = await frame(page.getByTestId('model-picker-popover'))
  await expect(page.getByTestId('model-picker-popover').getByRole('separator')).toHaveCSS('height', '1px')
  expect(picker.width).toBe(320)
  expect((await frame(page.getByTestId('model-picker-popover').getByRole('button').first())).height).toBe(32)
  if (!linux) {
    const firstModel = page.getByTestId('model-picker-popover').getByRole('button').first()
    await expect(firstModel).toBeFocused()
    await expect(firstModel).toHaveCSS('outline-style', 'none')
    await expect(firstModel).toHaveCSS('border-top-width', '0px')
    await expect(firstModel).toHaveCSS('box-shadow', 'none')
  }
  const pickerWindow = { x: picker.x - 13, y: picker.y - 13, width: picker.width + 26, height: picker.height + 26 }
  if (reference) await page.screenshot({ path: join(captures, 'model-picker-dark.png'), clip: pickerWindow, scale: 'css', animations: 'disabled', caret: 'hide' })
  await page.keyboard.press('Tab')
  const rows = page.getByTestId('model-picker-popover').getByRole('button')
  await expect(rows.nth(1)).toBeFocused()
  await expect(rows.nth(1)).toHaveCSS('outline-style', 'solid')
  await page.keyboard.press('Escape')
  const trigger = page.getByTestId('model-picker-menu')
  await expect(trigger).toBeFocused()
  await expect(trigger).toHaveCSS('outline-style', 'solid')
  await trigger.click()
  await expect(rows.first()).toHaveCSS('outline-style', 'none')
  await page.getByTestId('model-picker-menu').click()
  await expect(effort).toHaveCount(0, { timeout: 5_000 })
  await returnToBoard(page)

  // The Plugin Catalog, a window of its own as on macOS.
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-atom-Stack')).toBeVisible({ timeout: 10_000 })
  await settle(catalog)
  // The whole window with its title bar, at the size of the native capture (macOS; X11 captures the page).
  if (!linux) {
    await expect(catalog.locator('html')).toHaveCSS('color-scheme', 'light')
    await expect(catalog.locator('nav')).toHaveCSS('background-color', 'rgb(239, 245, 250)')
    const titleBar = catalog.getByTestId('catalog-title-bar')
    await expect(titleBar).toHaveText('Plugin Catalog')
    await expect(titleBar).toHaveCSS('height', '52px')
    await expect(titleBar).toHaveCSS('color', 'rgb(71, 71, 71)')
    const toggle = titleBar.getByRole('button', { name: 'Toggle sidebar' })
    await toggle.click()
    await expect(catalog.locator('nav')).toBeHidden()
    await toggle.click()
    await expect(catalog.locator('nav')).toBeVisible()
    await expect(catalog.locator('nav')).toHaveCSS('scrollbar-width', 'none')
    expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()
      .find(w => w.webContents.getURL().endsWith('#catalog'))!.getSize())).toEqual([1000, 760])
  }
  const catalogFrame = await app.evaluate(({ BrowserWindow }, size) => {
    const window = BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#catalog'))!
    if (size) window.setSize(size.width, size.height)
    window.focus()
    return window.getBounds()
  }, linux ? undefined : nativeCatalogSize)
  if (!linux) expect(catalogFrame).toMatchObject(nativeCatalogSize)
  await settle(catalog)
  if (reference && linux) await catalog.screenshot({ path: join(captures, 'plugin-catalog-dark.png'), scale: 'css', animations: 'disabled', caret: 'hide' })
  else if (reference) captureScreen(catalogFrame, join(captures, 'plugin-catalog-dark.png'))
  await pressCommandKey(app, 'w')
  await expect.poll(() => app.windows().some(window => !window.isClosed() && window.url().endsWith('#catalog')), { timeout: 10_000 }).toBe(false)

  // The Skills page's Rules and MCP tabs, opened from a task as a person does.
  await openTask(page, reviewTitle)
  await openRulesPage(page)
  await settle(page)
  await capture('skills-rules', 'dark')
  await selectKind(page, 'mcp')
  await expect(page.getByTestId('mcp-page')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('mcp-loading')).toHaveCount(0, { timeout: 10_000 })
  await settle(page)
  await capture('skills-mcp', 'dark')
  await page.getByTestId('skills-back-button').click()
  await expect(page.getByTestId('skills-page')).toHaveCount(0, { timeout: 5_000 })
  await returnToBoard(page)

  if (!linux) {
    // Exercise actual activation IPC after repeated board navigation. Leave one
    // subscriber mounted while removing the other, then check both counts.
    const probe = await page.evaluateHandle(() => {
      const bridge = (globalThis.window as unknown as { playhouse: { onAppFocus(fn: () => void): () => void } }).playhouse
      let retained = 0, removed = 0
      const release = bridge.onAppFocus(() => { retained++ })
      const unsubscribe = bridge.onAppFocus(() => { removed++ })
      return { release, unsubscribe, counts: () => [retained, removed] }
    })
    try {
      await refocusApp(app)
      await expect.poll(() => probe.evaluate(value => value.counts())).toEqual([1, 1])
      await probe.evaluate(value => value.unsubscribe())
      await refocusApp(app)
      await expect.poll(() => probe.evaluate(value => value.counts())).toEqual([2, 1])
    } finally {
      await probe.evaluate(value => { value.release(); value.unsubscribe() })
      await probe.dispose()
    }
  }
  expect(lifecycleWarnings, 'Repeated navigation must release focus listeners and pending icon updates.').toEqual([])
  if (!linux) return
  // GTK takes the saved appearance when the app starts.
  for (const theme of ['dark', 'light'] as const) {
    await applyTheme(app, playhouse, page, theme)
    ;({ app, page } = await relaunch(playhouse, app))
    if (reference) await sizeWindow(app, page)
    await showFolderChooser(app, page, playhouse, surface => captureScreenWindow(surface, theme))
    expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe(theme)
  }
})
