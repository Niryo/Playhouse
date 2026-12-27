import type { ElectronApplication, Page } from '@playwright/test'
import {
  boardFixture, captureDirectory, captureElement, captureWindow, expect, seedBusyBoard, seedInitialTasks, seedSchedules, sizeWindow, test,
  type Playhouse
} from './support/playhouse'
import { accentMean, accentShare, decodePNG, pixelAt } from './support/pixels'
import { openTask, returnToBoard, revealWholeTranscript, scrollView } from './support/transcript'
import { showSettingsSurfaces } from './support/settings'

const CASE = 'test_whole_screen_appearance'

/** Whether the display fits the 1680 × 900 reference canvas, as the native case's isReferenceDisplay. */
async function isReferenceDisplay(app: ElectronApplication) {
  const size = await app.evaluate(({ screen }) => screen.getPrimaryDisplay().size)
  return size.width >= 1880 && size.height >= 1100
}

/** Saves the theme through the settings manager and waits for the window to show it. */
async function applyTheme(playhouse: Playhouse, page: Page, theme: 'dark' | 'light') {
  expect(playhouse.cli<{ appearance: string }>('settings', 'set-appearance', theme).appearance).toBe(theme)
  // Returning to the window refetches settings, as the native app reads them when it shows Settings.
  await expect.poll(async () => {
    await page.evaluate(() => window.dispatchEvent(new Event('visibilitychange')))
    return page.evaluate(() => document.documentElement.style.colorScheme)
  }, { timeout: 10_000 }).toBe(theme)
}

async function assertCanvas(page: Page, theme: 'dark' | 'light') {
  const gray = theme === 'dark' ? 30 : 255
  const accuracy = theme === 'dark' ? 16 : 8
  const canvas = decodePNG(await page.getByTestId('board-columns-scroll-view').screenshot({ scale: 'css' }))
  for (const channel of pixelAt(canvas, 0.02, 0.5)) expect(Math.abs(channel - gray)).toBeLessThanOrEqual(accuracy)
}

// case-contract: test_whole_screen_appearance | Dark and light appearance persist through the settings manager; an invalid appearance is refused without changing the saved theme. In both themes the app shows the same fixture on the board, in a task conversation and in standalone chat, and opens the Skills page, task repository popover, Settings, its Theme menu and its folder chooser; Settings labels its Theme pop-up from the far, leading edge of the pop-up's row and draws the on Sounds switch in the accent color. The Skills, Rules, and MCP tabs fit on one line. The board card has one 14-point inset. Text keeps macOS's line breaks, so the card title Document the export options and the sidebar's Monitors entry each fit on one line, and a card shows the creation date the CLI reports as a medium date in the user's locale, US English when none is set. In dark appearance it then seeds the shared board of the screen fixtures, a task in every column with an open epic, two labels and long titles, whose labels, open epic and daily and weekly schedules persist through the CLI, and shows that board, whose New Task bezel takes the board's tint (the workspace's #007ACC, not the system accent), the Done archive, the Scheduled Tasks popover empty and with both schedules, the Monitors popover, the task card menu, the Rename and Labels sheets, the Add to Epic picker, the Token Stats modal, the Plugins and Debug menus, the Chat row's hover hint Open the standalone chat (⇧⌘C, Shift+Ctrl+C on Linux), a Claude transcript's pending question and, once answered, the transcript from its first message with the markdown answer and inline tool calls, a running turn's Stop button with its glyph centered, New Task, whose closed provider pull-down is drawn in the board's tint, with its provider and model pickers, the Plugin Catalog and the Skills page's Rules and MCP tabs. Every menu, popover and hover hint is drawn with nothing black around its shape, the Scheduled Tasks popover points at its row with an arrow outlined like its border, the task card menu opens with its top leading corner at the pointer and each row leads with its icon before a title read from the leading edge; the Plugins and Debug menus open below their titles with their whole width on the screen (inside the window on Linux, which opens them from its app bar), the Plugins menu's Add Plugin Mode and Plugin Catalog titles start at one inset, and every built-in plugin row (Changes, Pull request mode, Pull requests, Agents info, Scheduled Tasks, Built-in Commands) leads with the icon plugin list reports, each one the app bundles a Linux glyph for; and the Chat row's hover hint opens just below the pointer with its leading edge a little before it, inside the window's leading edge. The desktop's own theme changes none of this: the Plugins and Debug menus' titles share one height, drawn in the appearance's label color on Linux, whose app bar draws them, and on Linux, under a desktop GTK theme unlike GTK's own, the board, Settings, its Theme menu and the repository popover show none of the theme's colors.
test('test_whole_screen_appearance', async ({ playhouse }) => {
  test.setTimeout(600_000)
  // The capture folder marks that this case ran, so the comparison fails when a small display
  // left it without captures instead of skipping as for a run that did not select the case.
  captureDirectory(CASE)
  const initial = seedInitialTasks(playhouse)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui')
  // The native case's Codex fixture, whose account the sidebar's Agents info section shows.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible()
  const reference = await isReferenceDisplay(app)
  if (reference) await sizeWindow(app, page)
  const capture = async (surface: string, theme: string) => {
    if (reference) await captureWindow(page, CASE, `screen-${surface}-${theme}`)
  }

  for (const theme of ['dark', 'light'] as const) {
    await applyTheme(playhouse, page, theme)
    // Settings, its Theme menu and its folder chooser (support/settings.ts).
    await showSettingsSurfaces(app, page, playhouse, theme, surface => capture(surface, theme))
    const card = page.getByTestId(`task-card-${initial.review}`)
    await expect(card).toBeVisible()
    const cardTitle = page.getByTestId(`task-title-${initial.review}`)
    const [cardBox, titleBox] = [await card.boundingBox(), await cardTitle.boundingBox()]
    expect(Math.abs(titleBox!.x - cardBox!.x - 14), 'The task title has one card inset.').toBeLessThanOrEqual(2)
    await assertCanvas(page, theme)
    await capture('board', theme)
    const documentTitle = page.getByTestId(`task-title-${initial.document}`)
    await expect(documentTitle).toBeVisible()
    expect((await documentTitle.boundingBox())!.height, 'The card title Document the export options fits on one line.')
      .toBeLessThanOrEqual(24)
    expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe(theme)
    // The task's conversation in this appearance.
    const reviewTitle = boardFixture().initial.find(task => task.key === 'review')!.title
    await openTask(page, reviewTitle)
    await expect(page.getByTestId('message-composer')).toBeVisible()
    await capture('task-conversation', theme)
    await returnToBoard(page)
  }
  // An invalid appearance is refused without changing the saved theme.
  expect(playhouse.cliFailure('settings', 'set-appearance', 'sepia').code).toBe('invalid_argument')
  expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe('light')

  // Dark appearance with the shared busy board of the screen fixtures.
  await applyTheme(playhouse, page, 'dark')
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

  const card = page.getByTestId(`task-card-${ids.profile}`)
  await expect(card).toBeVisible()
  await capture('board-busy', 'dark')
  const newTask = page.getByTestId('new-task-button')
  if (reference) {
    await captureElement(card, CASE, 'element-task-card-dark')
    await captureElement(newTask, CASE, 'element-new-task-button-dark')
    await captureElement(page.getByTestId(`task-card-${initial.document}`), CASE, 'element-backlog-card-dark')
    await captureElement(page.getByTestId(`task-card-${ids.wording}`), CASE, 'element-waiting-card-dark')
    // The Codex account in the sidebar's Agents info section, shortened in the middle.
    const account = page.getByTestId('agents-info-codex-account')
    await expect(account).toHaveAttribute('aria-label', 'codex-fixture@example.com Plus', { timeout: 30_000 })
    await captureElement(account, CASE, 'element-agents-account-dark')
  }
  const bezel = decodePNG(await newTask.screenshot({ scale: 'css' }))
  expect(accentShare(bezel), "New Task's bezel is the board's tint.").toBeGreaterThan(0.4)
  expect(Math.abs((accentMean(bezel)?.[2] ?? 0) - 204),
    "The board's tint is the workspace's blue (#007ACC), not the system accent.").toBeLessThanOrEqual(15)

  // Token Stats for a task with no recorded tokens, opened from the card's context menu.
  await card.click({ button: 'right' })
  await page.getByTestId('token-stats-task-menu-item').click()
  const tokenStatsEmpty = page.getByTestId('token-stats-empty')
  await expect(tokenStatsEmpty).toBeVisible({ timeout: 10_000 })
  await page.waitForFunction(() => document.getAnimations().every(animation => animation.playState !== 'running'))
  await capture('token-stats', 'dark')
  await page.getByTestId('close-token-stats-button').click()
  await expect(tokenStatsEmpty).toHaveCount(0, { timeout: 5_000 })

  // The daily and weekly schedules persist through the CLI.
  seedSchedules(playhouse, ids)
  const scheduled = playhouse.cli<{ tasks: { id: string }[] }>('schedule', 'list').tasks
  expect(scheduled.map(task => task.id).sort()).toEqual(fixture.schedules.map(schedule => ids[schedule.task]).sort())
  for (const schedule of fixture.schedules) {
    const record = JSON.stringify(scheduled.find(task => task.id === ids[schedule.task]))
    expect(record, `The ${schedule.title} schedule persists.`).toContain(schedule.title)
  }
  expect(playhouse.cli<{ appearance: string }>('settings', 'get').appearance).toBe('dark')

  // A transcript: a user message, the agent's markdown and tool calls, then its question, which
  // is answered; the whole conversation then reads from its first message. The native case sends
  // both messages and answers the question from the composer and its question form (Electron 09);
  // the CLI does here, and the question's own screen (screen-transcript-dark) waits for that form.
  const transcript = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Summarize the release checklist', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  playhouse.cli('conversation', 'send', transcript, '--message', 'Please show-tool-calls-inline.')
  const question = playhouse.startCLI({}, 'conversation', 'send', transcript, '--message', 'Ask a structured question.')
  let pending: { id: string } | undefined
  await expect.poll(() => (pending = playhouse.cli<any>('conversation', 'history', transcript).pendingUserInputRequest) !== undefined,
    { timeout: 30_000, message: 'The structured question waits for its answer.' }).toBe(true)
  await openTask(page, 'Summarize the release checklist')
  const bubble = page.locator('[data-testid^="user-message-"][aria-label="Ask a structured question."]')
  await expect(bubble, "The question's bubble shows.").toBeVisible({ timeout: 10_000 })
  if (reference) await captureElement(bubble, CASE, 'element-user-bubble-dark')
  expect(playhouse.cli<{ accepted: boolean }>('conversation', 'answer-user-input', transcript, pending!.id, '--answer', 'question-1=Blue').accepted).toBe(true)
  expect((await question.finish(60_000)).status, 'The answered question ends the turn.').toBe(0)
  // Throws with the shown count when the whole transcript does not load.
  await revealWholeTranscript(page)
  const firstMessage = page.locator('[data-testid^="user-message-"][aria-label="Please show-tool-calls-inline."]')
  await expect.poll(async () => {
    await scrollView(page).evaluate(element => { element.scrollTop = 0 })
    return (await firstMessage.count()) > 0 && (await firstMessage.boundingBox()) !== null
  }, { timeout: 10_000, message: 'The transcript shows its first message at the top.' }).toBe(true)
  await capture('transcript-history', 'dark')
  await returnToBoard(page)
})
