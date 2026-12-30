import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { execFileSync, spawn } from 'node:child_process'
import { createRequire } from 'node:module'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { captureDirectory, electronRoot, expect, repositoryRoot, test, windowTitle } from './support/playhouse'
import { decodePNG, pixel, pixelAt } from './support/pixels'

const CASE = 'test_service_reports_bridge_version'
const linux = process.platform === 'linux'

async function box(locator: Locator) {
  const frame = await locator.boundingBox()
  expect(frame, 'The element has a frame').toBeTruthy()
  return { ...frame!, maxX: frame!.x + frame!.width, maxY: frame!.y + frame!.height }
}

function near(actual: number, expected: number, accuracy: number, message: string) {
  expect(Math.abs(actual - expected), `${message}: ${actual} vs ${expected}`).toBeLessThanOrEqual(accuracy)
}

function contains(outer: Awaited<ReturnType<typeof box>>, inner: Awaited<ReturnType<typeof box>>) {
  return inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.maxX <= outer.maxX + 0.5 && inner.maxY <= outer.maxY + 0.5
}

function closeTo(actual: number[], expected: number[], accuracy: number, message: string) {
  for (let channel = 0; channel < 3; channel++)
    expect(Math.abs(actual[channel] - expected[channel]), `${message}: ${actual} vs ${expected}`).toBeLessThanOrEqual(accuracy)
}

/** The theater logo's colors at the native case's sample points, against the header behind it. */
async function assertLogoArtwork(page: Page, logo: Locator) {
  const artwork = decodePNG(await logo.screenshot({ scale: 'device', animations: 'disabled' }))
  closeTo(pixelAt(artwork, 0.08, 0.18), [0, 152, 188], 30, 'The left curtain is teal')
  closeTo(pixelAt(artwork, 0.45, 0.46), [0, 152, 188], 30, 'The inner curtain is teal')
  closeTo(pixelAt(artwork, 0.88, 0.16), [104, 61, 238], 30, 'The right curtain is violet')
  closeTo(pixelAt(artwork, 0.5, 0.66), [249, 157, 33], 30, 'The stage is orange')
  // Below the stage the transparent logo shows the header's own color.
  const title = await box(page.getByTestId('board-title'))
  const header = decodePNG(await page.screenshot({ scale: 'device', clip: { x: title.maxX + 4, y: title.y, width: 2, height: 2 } }))
  closeTo(pixelAt(artwork, 0.5, 0.88), pixel(header, 0, 0), 12, 'The logo is transparent below the stage')
}

async function windowCount(app: ElectronApplication) {
  return app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().length)
}

// case-contract: test_service_reports_bridge_version | Playhouse opens one main board window titled with its worktree label; its 32-point title bar shows that title, the board's header starts right below it with no row between them, and the app's own commands (Plugins, Debug and Settings) sit in the macOS menu bar or, on Linux, in that title bar beside the desktop's window buttons, with no window-manager frame around the window. It displays the transparent theater logo in the board header, drawn from the catalog's vector SVG at the header's size, keeps a fixed standard-width (216-point) Kanban sidebar, 8% wider than its previous 200-point width and left of the columns while they scroll, and places its Scheduled Tasks button inside the sidebar below the full logo header. The board's columns start at its top, just below the header instead of centering in a board taller than they are; they center across a board wider than they are and start just right of the sidebar in a narrower one. The Dock AppIcon uses the same foreground artwork on a solid #2C2F36 background, and the bridge reports API version 1.
test('test_service_reports_bridge_version', async ({ playhouse }) => {
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  expect(await windowCount(app), 'Playhouse opens one board window on launch.').toBe(1)
  const logo = page.getByRole('img', { name: 'Playhouse logo' })
  await expect(logo, 'The board header displays the transparent theater logo.').toBeVisible()
  await expect(logo).toHaveAttribute('src', /PlayhouseLogo-[^/]+\.svg$/)
  const logoFrame = await box(logo)
  expect([logoFrame.width, logoFrame.height], 'The logo is drawn at the header\'s 50-point size.').toEqual([50, 50])
  const sidebar = page.getByLabel('Kanban sidebar')
  await expect(sidebar).toBeVisible()
  const sidebarFrame = await box(sidebar)
  near(sidebarFrame.width, 216, 2, 'The Kanban sidebar is 216 points wide')
  const scheduled = page.getByTestId('plugin-entry-scheduled-tasks')
  await expect(scheduled, 'The Scheduled Tasks button is hittable.').toBeEnabled()
  expect(contains(sidebarFrame, await box(scheduled)), 'The Scheduled Tasks button is inside the sidebar.').toBe(true)
  const header = await box(page.getByLabel('Kanban header'))
  expect(sidebarFrame.y, 'The sidebar begins below the full logo header.').toBeGreaterThanOrEqual(header.maxY)
  const backlog = page.getByTestId('column-backlog')
  const review = page.getByTestId('column-review')
  const viewport = page.getByTestId('board-columns-scroll-view')
  await expect(review).toBeVisible()
  expect(sidebarFrame.maxX, 'The sidebar stays left of the board columns.').toBeLessThan((await box(backlog)).x)
  // The window opens wider than the columns, so they center across the board.
  const [board, backlogFrame, reviewFrame] = [await box(viewport), await box(backlog), await box(review)]
  near(backlogFrame.x - board.x, board.maxX - reviewFrame.maxX, 4, 'In a board wider than its columns, they center')
  await page.screenshot({ path: join(captureDirectory(CASE), 'board-columns-centered.png') })

  // At the window's minimum width the board is narrower than its columns, which then scroll.
  await app.evaluate(({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    window.setSize(200, window.getSize()[1])
  })
  await expect.poll(async () => Math.abs((await box(backlog)).x - sidebarFrame.maxX - 31),
    { message: 'In a board narrower than its columns, they start just right of the sidebar.' }).toBeLessThanOrEqual(4)
  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getContentSize()[0]),
    'The window stops at the board\'s 980-point minimum width.').toBe(980)
  expect(await box(sidebar), 'Narrowing the window does not move or resize the sidebar.').toEqual(sidebarFrame)
  const startX = (await box(backlog)).x
  const center = await box(viewport)
  await page.mouse.move(center.x + center.width / 2, center.y + center.height / 2)
  await page.mouse.wheel(240, 0)
  await expect.poll(async () => (await box(backlog)).x, { message: 'The board columns scroll horizontally.' }).toBeLessThan(startX)
  expect(await box(sidebar), 'Scrolling the board columns does not move the sidebar.').toEqual(sidebarFrame)
  await assertLogoArtwork(page, logo)
  await page.mouse.wheel(-240, 0)
  await expect.poll(async () => Math.abs((await box(backlog)).x - startX), { message: 'Scrolling back returns the columns to their start.' })
    .toBeLessThanOrEqual(2)
  // The empty columns are shorter than the board, which would show if they were centered vertically.
  const [boardNow, backlogNow] = [await box(viewport), await box(backlog)]
  expect(boardNow.height, 'The board is taller than its empty columns.').toBeGreaterThan(backlogNow.height + 22 + 28 + 8)
  near(backlogNow.y - sidebarFrame.y, 22, 4, 'The columns start just below the header')
  near(backlogNow.x - sidebarFrame.maxX, 31, 4, 'In a board narrower than its columns, they start just right of the sidebar')
  await page.screenshot({ path: join(captureDirectory(CASE), 'board-columns-beside-sidebar.png') })

  // The header logo is the catalog's vector SVG, transparent around the artwork.
  const logoSet = join(repositoryRoot, 'Playhouse/Assets.xcassets/PlayhouseLogo.imageset')
  const catalog = JSON.parse(readFileSync(join(logoSet, 'Contents.json'), 'utf8'))
  expect(catalog.images.map((image: { filename?: string }) => image.filename).filter(Boolean), 'The in-app logo asset is the SVG alone.')
    .toEqual(['PlayhouseLogo.svg'])
  expect(catalog.properties?.['preserves-vector-representation'], 'The in-app logo asset keeps its vector data.').toBe(true)
  const svg = readFileSync(join(logoSet, 'PlayhouseLogo.svg'), 'utf8')
  expect(svg, 'The in-app logo is vector artwork, not an embedded bitmap.').not.toMatch(/<image\b/)
  const corner = await page.evaluate(async source => {
    const image = new Image()
    image.src = 'data:image/svg+xml;base64,' + btoa(unescape(encodeURIComponent(source)))
    await image.decode()
    const canvas = Object.assign(document.createElement('canvas'), { width: 100, height: 100 })
    const context = canvas.getContext('2d')!
    context.drawImage(image, 0, 0, 100, 100)
    return context.getImageData(0, 0, 1, 1).data[3] / 255
  }, svg)
  expect(corner, 'The in-app logo retains transparency.').toBeLessThan(0.05)
  // The Dock icon's stored values (it has no color profile).
  const icon = decodePNG(readFileSync(join(repositoryRoot, 'Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png')))
  closeTo(pixelAt(icon, 0.2, 0.25), [0, 152, 188], 20, 'AppIcon teal curtain')
  closeTo(pixelAt(icon, 0.82, 0.24), [104, 61, 238], 20, 'AppIcon violet curtain')
  closeTo(pixelAt(icon, 0.5, 0.62), [249, 157, 33], 24, 'AppIcon orange stage')
  closeTo(pixelAt(icon, 0.5, 0.8), [44, 47, 54], 5, 'AppIcon background below the stage')
  closeTo(pixelAt(icon, 0.02, 0.02), [44, 47, 54], 5, 'AppIcon background corner')

  // The window's own 32-point title bar shows the title; the board's header follows it with no row between.
  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getTitle())).toBe(windowTitle)
  const bar = await box(page.getByTestId('window-title-bar'))
  expect(bar.y, 'The title bar spans the window\'s top.').toBe(0)
  near(bar.height, 32, 1, 'The title bar is 32 points tall')
  await expect(page.getByTestId('window-title')).toHaveText(windowTitle)
  expect(contains(bar, await box(page.getByTestId('window-title'))), 'The title sits inside the title bar.').toBe(true)
  near((await box(page.getByLabel('Kanban header'))).y, 32 + 24, 2, 'The board header starts right below the title bar')
  const chrome = await app.evaluate(({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    return { frame: window.getBounds(), content: window.getContentBounds() }
  })
  if (linux) {
    // No window-manager frame: the window manager (Openbox on the runner) reports no frame
    // extents, the content is the whole window, and the title bar holds the app's commands.
    const xid = await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getNativeWindowHandle().readUInt32LE(0))
    const extents = execFileSync('xprop', ['-id', String(xid), '_NET_FRAME_EXTENTS'], { encoding: 'utf8' })
    expect(!extents.includes('=') || extents.includes('= 0, 0, 0, 0'),
      `The window manager draws no frame or title bar around the window: ${extents}`).toBe(true)
    expect(chrome.content, 'No window-manager frame surrounds the window.').toEqual(chrome.frame)
    for (const id of ['debug-menu', 'plugins-menu', 'open-workspace-settings']) {
      const command = page.getByTestId(id)
      await expect(command, `${id} is enabled in the title bar.`).toBeEnabled()
      const frame = await box(command)
      const [midX, midY] = [frame.x + frame.width / 2, frame.y + frame.height / 2]
      expect(midX >= bar.x && midX <= bar.maxX && midY >= bar.y && midY <= bar.maxY, `${id} is centered inside the title bar.`).toBe(true)
    }
    const settings = await box(page.getByTestId('open-workspace-settings'))
    for (const name of ['Minimize', 'Close']) {
      await expect(page.getByRole('button', { name, exact: true }), `${name} is enabled.`).toBeEnabled()
      const button = await box(page.getByRole('button', { name, exact: true }))
      expect(contains(bar, button), `${name} is inside the title bar.`).toBe(true)
      expect(button.x, `${name} follows the app's commands.`).toBeGreaterThanOrEqual(settings.maxX)
    }
    await page.getByTestId('window-title-bar').screenshot({ path: join(captureDirectory(CASE), 'linux-window-title-bar.png') })
    // Double-clicking the bar maximizes the window and again restores it, as a desktop title bar.
    const maximized = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].isMaximized())
    await page.getByTestId('window-title').dblclick()
    await expect.poll(maximized, { message: 'Double-clicking the title bar maximizes the window.' }).toBe(true)
    await page.getByTestId('window-title').dblclick()
    await expect.poll(maximized, { message: 'Double-clicking it again restores the window.' }).toBe(false)
  } else {
    // The traffic lights sit in the window's own title bar, and the app's commands are in the menu bar.
    expect(chrome.content, 'The title bar is the window\'s own, inside its content.').toEqual(chrome.frame)
    const menu = await app.evaluate(({ Menu }) => Menu.getApplicationMenu()!.items.map(item => ({
      label: item.label, items: item.submenu?.items.map(child => child.label) ?? []
    })))
    for (const name of ['Plugins', 'Debug']) expect(menu.map(item => item.label), `The ${name} menu is in the menu bar.`).toContain(name)
    expect(menu[0].items, 'Settings is the app menu\'s command.').toContain('Settings…')
  }

  // Move the window to a known place; it reopens there.
  const position = await app.evaluate(async ({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    window.setPosition(60, 80)
    await new Promise(resolve => setTimeout(resolve, 600))
    return window.getPosition()
  })
  await app.close()
  app = await playhouse.launch()
  page = await app.firstWindow()
  await expect(page.getByTestId('board-title'), 'The board reopens after relaunch.').toBeVisible({ timeout: 15_000 })
  await expect(page.getByLabel('Kanban sidebar'), 'The sidebar remains visible after relaunch.').toBeVisible()
  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getTitle())).toBe(windowTitle)
  // The window reopens at the frame it closed with, as the native window restores its saved frame.
  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getContentSize()[0]),
    'The window reopens at its saved minimum-width frame.').toBe(980)
  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getPosition()),
    'The window reopens where it was.').toEqual(position)
  const status = playhouse.cli<{ service: string; bridgeVersion: number; processID: number }>('status')
  expect(status.service).toBe('Playhouse')
  expect(status.bridgeVersion).toBe(1)
  expect(status.processID, 'The bridge reports the daemon process that answered.').toBeGreaterThan(0)
  expect(() => process.kill(status.processID, 0), 'The reported daemon process is running.').not.toThrow()
  await page.screenshot({ path: join(captureDirectory(CASE), 'board-with-healthy-bridge.png') })
  await page.getByLabel('Kanban sidebar').screenshot({ path: join(captureDirectory(CASE), 'kanban-sidebar.png') })

  // Opening Playhouse again shows the running app's board, as macOS reopens the one native app:
  // the second launch on the same profile exits at once, opens no second app or window, and
  // brings the minimized board back. Another profile is another app (test_worktree_app_profiles_…).
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].minimize())
  await expect.poll(() => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].isMinimized()), { timeout: 5_000 }).toBe(true)
  const second = spawn(createRequire(__filename)('electron') as string, ['.'], {
    cwd: electronRoot, env: { ...playhouse.env, PLAYHOUSE_ELECTRON_PROFILE: playhouse.root }, stdio: 'ignore'
  })
  const exited = await Promise.race([
    new Promise<number | null>(resolve => second.on('exit', code => resolve(code))),
    new Promise<'running'>(resolve => setTimeout(() => resolve('running'), 20_000))
  ])
  if (exited === 'running') second.kill()
  expect(exited, 'A second launch on the same profile quits instead of running beside the first.').toBe(0)
  await expect.poll(() => app.evaluate(({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    return window.isVisible() && !window.isMinimized()
  }), { timeout: 10_000, message: 'Opening the app again restores its board window.' }).toBe(true)
  expect(await windowCount(app), 'Opening the app again opens no second board window.').toBe(1)
  await expect(page.getByTestId('board-title'), 'The restored window still shows the board.').toBeVisible()
})
