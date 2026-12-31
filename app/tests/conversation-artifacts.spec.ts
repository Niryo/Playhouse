import { copyFileSync, existsSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { decodePNG, pixel } from './support/pixels'
import { captureDirectory, expect, repositoryRoot, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { openTask, returnToBoard } from './support/transcript'
import { rawCLI } from './support/transcript-live'
import { sendFromComposer } from './support/turns'

/**
 * The conversation's artifact sidebar (TaskConversationArtifacts).
 *
 * The native case samples screen captures for the sidebar's slide and reads the overview tab's
 * place with text recognition; here the tab's frame is sampled on each painted frame while the
 * sidebar moves, and the slide is paused at the first intermediate frame to capture it. Every other
 * assertion is the native one.
 */

const CASE = 'test_conversation_artifact_previews'

// case-contract: test_conversation_artifact_previews | Agent declarations create ordered tabs scoped to one conversation. A declared deliverable shows Generating during its turn. Published PDF, self-contained HTML, and MP4 previews preserve their tabs, and a replacement refreshes the existing tab. Missing, invalid, linked, or cross-conversation publications fail without replacing a valid preview. The pane opens below a full-width conversation header, with tabs and a close button in its first row. Closing a tab keeps its artifact, and showing the sidebar again brings closed tabs back. Opening or resizing it preserves the header width. The sidebar controls name their actions, and the pane closes and reopens at the right edge, sliding in both directions on macOS. Published artifacts remain available after reopening or restarting.
test('test_conversation_artifact_previews', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('artifacts-serial-success-wait')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const release = executable + '.resolve-continue'
  const parent = useDefaultParent(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const title = 'Artifact previews'
  const task = playhouse.createTaskFixture(title, { roots: [join(parent, 'primary')] })
  try {
    await openTask(page, title)
    const composer = page.getByTestId('message-composer')
    await expect(composer).toBeVisible({ timeout: 10_000 })
    await sendFromComposer(page, 'Create my artifact previews.')
    await expect.poll(() => existsSync(executable + '.resolve-ready'), { timeout: 20_000 }).toBe(true)

    const remote = 'https://example.org/report.pdf?version=2'
    function declare(format: string, name: string, url?: string): { id: string; path: string } {
      const result = playhouse.cli('conversation', 'artifact', 'begin', task, '--title', name, '--format', format, ...(url ? ['--url', url] : []))
      return { id: result.id, path: result.stagingPath }
    }
    const publish = (id: string) => playhouse.cli('conversation', 'artifact', 'publish', task, id)
    const header = page.getByTestId('conversation-header')
    await expect(header).toBeVisible({ timeout: 5_000 })
    const box = async (locator: Locator) => (await locator.boundingBox())!
    const headerWidth = (await box(header)).width
    const html = declare('html', 'Overview')
    const pane = page.getByTestId('artifact-pane')
    await expect.poll(async () => (await pane.count()) > 0 && Math.abs(right(await box(pane)) - right(await box(header))) <= 2, { timeout: 10_000 }).toBe(true)
    await settle(page)
    const paneBox = await box(pane), headerBox = await box(header)
    expect(paneBox.x + 2).toBeGreaterThanOrEqual(right(await box(composer)))
    expect(paneBox.y + 2).toBeGreaterThanOrEqual(headerBox.y + headerBox.height)
    expect(Math.abs(right(paneBox) - right(headerBox))).toBeLessThanOrEqual(2)
    expect(Math.abs(headerBox.width - headerWidth)).toBeLessThanOrEqual(2)
    const status = page.getByTestId('artifact-status-message')
    const showsStatus = (text: string, timeout = 10_000) =>
      expect.poll(async () => (await status.count()) > 0 && ((await status.getAttribute('data-accessibility-value')) === text || (await status.textContent()) === text), { timeout }).toBe(true)
    await showsStatus('Generating…')
    const tabStrip = page.getByTestId('artifact-tab-strip')
    await expect(tabStrip).toBeVisible({ timeout: 5_000 })
    expect((await box(tabStrip)).height).toBeLessThanOrEqual(36)
    expect(Math.abs((await box(tabStrip)).y - (await box(pane)).y)).toBeLessThanOrEqual(4)
    await attachScreenshot(page, CASE, 'Artifact generating')
    writeFileSync(html.path, '<body style="background:#9b350e;color:white"><h1>Artifact overview</h1>')
    publish(html.id)
    const preview = (text: string) => page.frameLocator('[data-testid="artifact-preview-html"] iframe').getByText(text, { exact: true })
    await expect(preview('Artifact overview')).toBeVisible({ timeout: 10_000 })
    const pdf = declare('pdf', 'Report', remote)
    const video = declare('mp4', 'Demo')
    for (const [artifact, format] of [[pdf, 'pdf'], [video, 'mp4']] as const) {
      copyFileSync(join(repositoryRoot, 'scripts/fixtures', `artifact-preview.${format}`), artifact.path)
      publish(artifact.id)
    }
    const tabs = [html.id, pdf.id, video.id].map(id => page.getByTestId(`artifact-tab-${id.toUpperCase()}`))
    for (const tab of tabs) await expect(tab).toBeVisible({ timeout: 10_000 })
    expect((await box(tabs[0])).x).toBeLessThan((await box(tabs[1])).x)
    expect((await box(tabs[1])).x).toBeLessThan((await box(tabs[2])).x)
    await expect(preview('Artifact overview'), 'New tabs preserve the current selection.').toBeVisible()
    writeFileSync(html.path + '.new', '<body style="background:#701c86;color:white"><h1>Updated artifact overview</h1>')
    renameSync(html.path + '.new', html.path)
    const updated = publish(html.id)
    await expect(preview('Updated artifact overview')).toBeVisible({ timeout: 10_000 })
    writeFileSync(html.path + '.new', 'invalid preview')
    renameSync(html.path + '.new', html.path)
    const rejected = rawCLI(playhouse, 'conversation', 'artifact', 'publish', task, html.id)
    expect(rejected.response.ok).toBe(false)
    await expect(preview('Updated artifact overview')).toBeVisible()
    await attachScreenshot(page, CASE, 'Artifact HTML preview and tabs')
    const overviewTabWidth = (await box(tabs[0])).width

    const copy = page.getByTestId('copy-artifact')
    await copy.click()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe(updated.previewPath)
    await tabs[2].click()
    await page.getByTestId('close-artifact').click()
    await expect(tabs[2]).toHaveCount(0)
    await expect(copy, 'Closing the last tab selects the one before it, not the first.').toHaveAttribute('aria-label', 'Copy URL')
    await tabs[0].click()
    await page.getByTestId('close-artifact').click()
    await expect(tabs[0]).toHaveCount(0)
    await expect(copy, 'Closing the first tab selects the next one.').toHaveAttribute('aria-label', 'Copy URL')
    await copy.click()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe(remote)
    await attachScreenshot(page, CASE, 'Remote report after close')
    await expect(page.getByTestId('reopen-artifact'), 'Closing a tab adds no reopen button.').toHaveCount(0)
    await page.getByTestId('close-artifact').click()
    await expect(pane, 'Closing the only open tab hides the sidebar.').toHaveCount(0)
    await page.getByTestId('show-artifacts').click()
    for (const tab of tabs) await expect(tab, 'Showing the sidebar brings back closed tabs.').toBeVisible({ timeout: 5_000 })
    await settle(page)
    await attachScreenshot(page, CASE, 'Closed tabs back after showing the sidebar')
    await tabs[0].click()
    await expect(preview('Updated artifact overview')).toBeVisible()
    const handle = page.getByTestId('artifact-resize')
    const width = (await box(pane)).width
    const start = await box(handle)
    await page.mouse.move(start.x + start.width / 2, start.y + start.height / 2)
    await page.mouse.down()
    await page.mouse.move(start.x + start.width / 2 + 35, start.y + start.height / 2, { steps: 4 })
    await page.mouse.move(start.x + start.width / 2 + 70, start.y + start.height / 2, { steps: 4 })
    await page.mouse.up()
    await expect.poll(async () => (await box(pane)).width, { timeout: 5_000 }).toBeLessThan(width - 20)
    expect(Math.abs((await box(header)).width - headerWidth)).toBeLessThanOrEqual(2)
    async function showsColor([r, g, b]: [number, number, number]) {
      await expect.poll(async () => {
        const bitmap = decodePNG(await pane.screenshot({ scale: 'css' }))
        let matching = 0
        for (let y = 0; y < bitmap.height; y += 4) {
          for (let x = 0; x < bitmap.width; x += 4) {
            const [pr, pg, pb] = pixel(bitmap, x, y)
            if (Math.abs(pr / 255 - r) < 0.08 && Math.abs(pg / 255 - g) < 0.08 && Math.abs(pb / 255 - b) < 0.08) matching++
          }
        }
        return matching
      }, { timeout: 12_000, message: 'The pane should draw the fixture’s content.' }).toBeGreaterThan(120)
    }
    await tabs[1].click()
    await showsColor([0.19, 0.35, 0.46])
    expect(await pane.locator('canvas').first().evaluate(canvas => getComputedStyle(canvas.parentElement!).backgroundColor)).not.toBe('rgb(58, 58, 58)')
    const pdfPage = pane.locator('canvas').first()
    expect(await pdfPage.evaluate(canvas => {
      const page = canvas.getBoundingClientRect(), frame = canvas.parentElement!.getBoundingClientRect()
      return Math.abs(page.top - frame.top - (frame.bottom - page.bottom))
    })).toBeLessThanOrEqual(1)
    await attachScreenshot(page, CASE, 'Artifact PDF preview')
    await page.getByTestId(`artifact-tab-${video.id.toUpperCase()}`).click()
    // The video draws once its first frame decodes, which a loaded VM can take a while to do.
    const player = pane.locator('video')
    const playerState = () => player.evaluate((element: HTMLVideoElement) =>
      `readyState ${element.readyState}, networkState ${element.networkState}, error ${element.error?.code ?? 'none'}, size ${element.videoWidth}x${element.videoHeight}`)
    await expect.poll(() => player.evaluate((element: HTMLVideoElement) => element.readyState >= 2 && element.videoWidth > 0), {
      timeout: 30_000, message: 'The video preview should decode its first frame.',
    }).toBe(true).catch(async error => { throw new Error(`${error.message}\nVideo: ${await playerState()}`) })
    // The encoded first frame’s center rectangle decodes to sRGB (139, 216, 195).
    await showsColor([139 / 255, 216 / 255, 195 / 255])
    await expect(player).toHaveJSProperty('controls', false)
    await attachScreenshot(page, CASE, 'Artifact video preview')
    await player.hover()
    await expect(player).toHaveJSProperty('controls', true)
    await attachScreenshot(page, CASE, 'Artifact video hover')
    await player.focus()
    await page.keyboard.press('Space')
    await expect.poll(() => player.evaluate((video: HTMLVideoElement) => video.currentTime)).toBeGreaterThan(0)
    await attachScreenshot(page, CASE, 'Artifact video playback')

    await tabs[0].click()
    const overview = preview('Updated artifact overview')
    await expect(overview).toBeVisible({ timeout: 10_000 })
    await settle(page)
    const settledTab = (await box(tabs[0])).x
    /**
     * Clicks the button and samples the overview tab's place on each painted frame until the
     * sidebar is partway, where its slide is paused for the capture, then lets it finish.
     */
    async function clickAndCheckSidebarSlide(button: Locator, name: string) {
      const tabID = `artifact-tab-${html.id.toUpperCase()}`
      const sampling = page.evaluate(({ id, resting }) => new Promise<{ positions: number[]; paused: boolean }>(resolve => {
        const positions: number[] = []
        const started = performance.now()
        const step = () => {
          const tab = document.querySelector(`[data-testid="${id}"]`)
          if (tab) {
            const x = tab.getBoundingClientRect().x
            positions.push(x)
            const slides = document.getAnimations().filter(animation => animation.playState === 'running'
              && animation.effect instanceof KeyframeEffect && animation.effect.target?.contains(tab))
            if (x > resting + 14 && x < innerWidth - 40 && slides.length) {
              for (const slide of slides) slide.pause()
              resolve({ positions, paused: true })
              return
            }
          }
          if (performance.now() - started < 2_000) requestAnimationFrame(step)
          else resolve({ positions, paused: false })
        }
        requestAnimationFrame(step)
      }), { id: tabID, resting: settledTab })
      await button.click()
      const { positions, paused } = await sampling
      expect(positions.some(position => position > settledTab + 14),
        `${name} should show an intermediate frame at the right edge. Resting x: ${settledTab}. Tab positions: ${positions.join(', ')}.`).toBe(true)
      expect(paused, `${name} is paused partway for its capture.`).toBe(true)
      await page.screenshot({ path: join(captureDirectory(CASE), `${name}.png`) })
      await page.evaluate(() => { for (const animation of document.getAnimations()) if (animation.playState === 'paused') animation.play() })
    }
    const hideSidebar = page.getByTestId('hide-artifacts')
    await expect(hideSidebar).toHaveAttribute('aria-label', 'Hide artifacts sidebar')
    await attachElementScreenshot(hideSidebar, CASE, 'Hide artifacts chevron')
    await clickAndCheckSidebarSlide(hideSidebar, 'Artifacts sidebar sliding closed')
    const showSidebar = page.getByTestId('show-artifacts')
    await expect.poll(async () => (await showSidebar.count()) > 0 && (await pane.count()) === 0, { timeout: 5_000 }).toBe(true)
    await expect(showSidebar).toHaveAttribute('aria-label', 'Show artifacts sidebar')
    expect(Math.abs((await box(header)).width - headerWidth)).toBeLessThanOrEqual(2)
    await attachScreenshot(page, CASE, 'Artifacts sidebar closed')
    await attachElementScreenshot(showSidebar, CASE, 'Show artifacts handle')
    const unfinished = declare('pdf', 'Unfinished quarterly appendix')
    await page.waitForTimeout(800)
    expect(await pane.count(), 'A later declaration does not reopen a sidebar the reader hid.').toBe(0)
    await clickAndCheckSidebarSlide(showSidebar, 'Artifacts sidebar sliding open')
    await expect.poll(async () => (await pane.count()) > 0 && (await showSidebar.count()) === 0
      && Math.abs(right(await box(pane)) - right(await box(header))) <= 2, { timeout: 5_000 }).toBe(true)
    expect(Math.abs((await box(header)).width - headerWidth)).toBeLessThanOrEqual(2)
    await expect(overview).toBeVisible({ timeout: 10_000 })
    await attachScreenshot(page, CASE, 'Artifacts sidebar reopened')
    const unfinishedTab = page.getByTestId(`artifact-tab-${unfinished.id.toUpperCase()}`)
    await expect(unfinishedTab).toBeVisible({ timeout: 5_000 })
    expect(Math.abs((await box(tabs[0])).width - overviewTabWidth), 'Tabs that do not fit keep their width.').toBeLessThanOrEqual(1)
    expect(right(await box(unfinishedTab)), 'Four tabs overflow the narrowed strip.').toBeGreaterThan(right(await box(tabStrip)))
    const overviewTabX = (await box(tabs[0])).x
    await tabStrip.hover()
    await page.mouse.wheel(400, 0)
    await expect.poll(async () => (await box(tabs[0])).x < overviewTabX - 10 && right(await box(unfinishedTab)) <= right(await box(tabStrip)) + 1,
      { timeout: 5_000, message: 'The strip scrolls to the tabs that do not fit.' }).toBe(true)
    await attachScreenshot(page, CASE, 'Artifact tabs scrolled')
    await unfinishedTab.click()
    await showsStatus('Generating…', 5_000)

    writeFileSync(release, '')
    await showsStatus('Preview unavailable')
    await returnToBoard(page)
    await openTask(page, title)
    await expect(page.getByTestId('artifact-pane')).toBeVisible({ timeout: 10_000 })
    await page.getByTestId(`artifact-tab-${html.id.toUpperCase()}`).click()
    await expect(preview('Updated artifact overview')).toBeVisible({ timeout: 10_000 })
    // The preview is a sandboxed frame that runs no script and loads nothing from outside it.
    await expect(page.locator('[data-testid="artifact-preview-html"] iframe')).toHaveAttribute('sandbox', '')
  } finally {
    writeFileSync(release, '')
  }
})

const right = (box: { x: number; width: number }) => box.x + box.width

/** Waits two painted frames and any running transition, so frames are read at rest. */
async function settle(page: Page) {
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  await page.waitForFunction(() => document.getAnimations().every(animation => animation.playState !== 'running' || animation.effect?.getTiming().iterations === Infinity))
}
