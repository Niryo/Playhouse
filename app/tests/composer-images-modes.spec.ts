import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { spawnSync } from 'node:child_process'
import { deflateSync } from 'node:zlib'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { ownsMenuBar, pressCommandKey } from './support/screen'
import { decodePNG, pixel, pixelAt } from './support/pixels'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { attachPanel, chooseInPanel } from './support/systemPanels'
import { openTask, returnToBoard, revealWholeTranscript, scrollView } from './support/transcript'
import { revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'
import { fixtureHistory, noTurnIsRunning, transcriptContains, transcriptMessage } from './support/transcript-live'
import { historyMessages, taskStatus, userMessageContaining } from './support/transcript-turns'

/**
 * The composer's images and modes: images attached, pasted and dropped into the composer, saved
 * with the draft and sent to Codex and Claude; malformed image data refused; Plan mode, its
 * streamed Markdown plan and the Start Implementing handoff (with and without a draft); and the
 * model and effort picker with an unknown mode refused before any turn.
 *
 * The attach button's panel is the system's own, driven by support/systemPanels.ts. Other images reach the editor as a synthetic paste (a ClipboardEvent whose
 * DataTransfer holds image Files) or drop on the `message-composer` element, the paths ChatEditor
 * routes to the same encoding the attach panel uses. Pending thumbnails are named by index (pending-chat-image-<index>), not
 * by the native per-image UUID, so they are matched by prefix and position.
 */

const el = (page: Page, id: string) => page.getByTestId(id)
const ANSWER = 'Answers received: Blue / fixture-secret.'

// MARK: PNG and image helpers

const crcTable = Array.from({ length: 256 }, (_, n) => {
  let c = n
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
  return c >>> 0
})
function crc32(buffer: Buffer): number {
  let c = 0xffffffff
  for (const byte of buffer) c = crcTable[(c ^ byte) & 0xff] ^ (c >>> 8)
  return (c ^ 0xffffffff) >>> 0
}
function pngChunk(type: string, data: Buffer): Buffer {
  const length = Buffer.alloc(4)
  length.writeUInt32BE(data.length)
  const body = Buffer.concat([Buffer.from(type, 'ascii'), data])
  const crc = Buffer.alloc(4)
  crc.writeUInt32BE(crc32(body))
  return Buffer.concat([length, body, crc])
}

/** An 8-bit RGB or RGBA PNG whose pixels `color(x, y)` gives, as NSBitmapImageRep writes the native fixtures. */
function encodePNG(width: number, height: number, channels: 3 | 4, color: (x: number, y: number) => number[]): Buffer {
  const stride = width * channels
  const raw = Buffer.alloc((stride + 1) * height)
  for (let y = 0; y < height; y++) {
    const row = y * (stride + 1)
    for (let x = 0; x < width; x++) {
      const value = color(x, y)
      for (let channel = 0; channel < channels; channel++) raw[row + 1 + x * channels + channel] = value[channel] ?? 255
    }
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(width, 0)
  header.writeUInt32BE(height, 4)
  header[8] = 8
  header[9] = channels === 4 ? 6 : 2
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), pngChunk('IHDR', header),
    pngChunk('IDAT', deflateSync(raw)), pngChunk('IEND', Buffer.alloc(0))])
}

const blue = [51, 115, 242, 255]
const orange = [242, 140, 51, 255]

type Attachment = { name: string; type: string; bytes: Buffer }

/** Pastes files into the composer's editor as a ClipboardEvent, as Command-V with them on the pasteboard would. */
async function pasteFiles(page: Page, files: Attachment[]) {
  await dispatchFiles(page, 'paste', files)
}

/** Drops files on the composer's editor, as dragging them from Finder would. */
async function dropFiles(page: Page, files: Attachment[]) {
  await dispatchFiles(page, 'drop', files)
}

async function dispatchFiles(page: Page, kind: 'paste' | 'drop', files: Attachment[]) {
  const composer = el(page, 'message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await composer.evaluate((element, { kind, files }) => {
    const transfer = new DataTransfer()
    for (const file of files) {
      const binary = atob(file.base64)
      const bytes = new Uint8Array(binary.length)
      for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index)
      transfer.items.add(new File([bytes], file.name, { type: file.type }))
    }
    const event = kind === 'paste'
      ? new ClipboardEvent('paste', { clipboardData: transfer, bubbles: true, cancelable: true })
      : new DragEvent('drop', { dataTransfer: transfer, bubbles: true, cancelable: true })
    element.dispatchEvent(event)
  }, { kind, files: files.map(file => ({ name: file.name, type: file.type, base64: file.bytes.toString('base64') })) })
}

/**
 * Copies a `width` × `height` PNG of seeded random pixels to the system clipboard and pastes it with
 * the keyboard; it is drawn in the app's main process, so the many-megabyte bitmap never crosses the
 * test connection. Returns the PNG's size in bytes.
 */
async function pasteRandomPNG(app: ElectronApplication, page: Page, width: number, height: number, seed: number): Promise<number> {
  const composer = el(page, 'message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  const size = await app.evaluate(async ({ clipboard, ClipboardItem, nativeImage }, { width, height, seed }) => {
    const pixels = Buffer.alloc(width * height * 4, 0xff)
    let state = seed >>> 0
    const next = () => { state = (Math.imul(state, 1_664_525) + 1_013_904_223) >>> 0; return state >>> 24 }
    for (let offset = 0; offset < pixels.length; offset += 4) for (let channel = 0; channel < 3; channel++) pixels[offset + channel] = next()
    const png = nativeImage.createFromBitmap(pixels, { width, height }).toPNG()
    await clipboard.write([new ClipboardItem({ 'image/png': new Blob([new Uint8Array(png)], { type: 'image/png' }) })])
    return png.length
  }, { width, height, seed })
  if (ownsMenuBar()) await pressCommandKey(app, 'v')
  else await page.keyboard.press('ControlOrMeta+V')
  return size
}

/** A JPEG of the PNG, encoded by Electron (Node has no JPEG encoder). */
async function jpegOf(app: ElectronApplication, png: Buffer): Promise<Buffer> {
  const base64 = await app.evaluate(({ nativeImage }, data) => nativeImage.createFromBuffer(Buffer.from(data, 'base64')).toJPEG(80).toString('base64'),
    png.toString('base64'))
  return Buffer.from(base64, 'base64')
}

const draftImages = (playhouse: Playhouse, taskID: string): string[] => playhouse.cli('task', 'get', taskID).draftImageDataURLs ?? []
const clipboard = (app: ElectronApplication) => app.evaluate(({ clipboard }) => clipboard.readText())
const clearClipboard = (app: ElectronApplication) => app.evaluate(({ clipboard }) => clipboard.clear())

// MARK: Composer helpers

/** Types into the composer's CodeMirror editor. */
async function typeInComposer(page: Page, text: string) {
  const composer = el(page, 'message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type(text)
}

/** replaceComposerText: selects everything in the editor and types over it. */
async function replaceComposerText(page: Page, text: string) {
  const composer = el(page, 'message-composer')
  await expect(composer, 'The task should open its composer.').toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type(text)
}

const modeOn = async (page: Page, id: string) => (await el(page, id).getAttribute('data-accessibility-value')) === 'On'

/** setPlanMode: the Plan button turns plan mode on or off. */
async function setPlanMode(page: Page, on: boolean) {
  const plan = el(page, 'conversation-plan-button')
  await expect(plan, 'The composer should show its Plan button.').toBeVisible({ timeout: 10_000 })
  if ((await modeOn(page, 'conversation-plan-button')) !== on) await plan.click()
  await expect(plan, `The Plan button should turn plan mode ${on ? 'on' : 'off'}.`).toHaveAttribute('data-accessibility-value', on ? 'On' : 'Off', { timeout: 5_000 })
}

/** Answers codex-fixture-ui's questions in the question form: Blue, then the secret token. */
async function answerFixtureQuestions(page: Page) {
  await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  const option = el(page, 'conversation-user-input-request').getByRole('button', { name: 'Blue', exact: true })
  await expect(option, 'Question option is missing: Blue').toBeVisible({ timeout: 5_000 })
  await option.scrollIntoViewIfNeeded()
  await option.click()
  await expect(option, 'Clicking the question option should select it: Blue').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  const token = el(page, 'ai-question-answer-token').locator('input')
  await expect(token, 'Text field is missing.').toBeVisible({ timeout: 5_000 })
  await token.click()
  await page.keyboard.type('fixture-secret')
  await el(page, 'submit-ai-answers-button').click()
}

/** isOrangePixel (PlayhouseUITestSupport03): the Plan and Goal buttons' highlight and icon. */
const isOrange = ([r, g, b]: number[]) => r / 255 > 0.45 && r / 255 > g / 255 + 0.08 && g / 255 > b / 255 + 0.08

/** modeHighlightPixels: orange pixels in a Plan or Goal button. */
async function modeHighlightPixels(page: Page, id: string): Promise<number> {
  const bitmap = decodePNG(await el(page, id).screenshot({ scale: 'css', animations: 'disabled' }))
  let count = 0
  for (let y = 0; y < bitmap.height; y++) for (let x = 0; x < bitmap.width; x++) if (isOrange(pixel(bitmap, x, y))) count++
  return count
}

/** modeBackgroundTintFraction: the share of a mode button's pixels carrying its faint orange fill. */
async function modeBackgroundTintFraction(page: Page, id: string): Promise<number> {
  const bitmap = decodePNG(await el(page, id).screenshot({ scale: 'css', animations: 'disabled' }))
  let tinted = 0
  for (let y = 0; y < bitmap.height; y++) {
    for (let x = 0; x < bitmap.width; x++) {
      const [r, , b] = pixel(bitmap, x, y)
      const warmth = (r - b) / 255
      if (warmth > 0.06 && warmth < 0.35) tinted++
    }
  }
  return tinted / Math.max(1, bitmap.width * bitmap.height)
}

/** The Python sqlite3 module runs one statement on a store in the data directory. */
function sqlite(playhouse: Playhouse, database: string, sql: string) {
  const result = spawnSync('python3', ['-I', '-c', `
import sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
db.execute(sys.argv[2])
db.commit()
`, join(playhouse.dataDirectory, database), sql], { encoding: 'utf8' })
  expect(result.status, `Seed the real task row: ${result.stderr}`).toBe(0)
}

// MARK: Image attachments

const IMAGES = 'test_conversation_sends_image_attachments'

// case-contract: test_conversation_sends_image_attachments | Backlog draft images persist through fresh CLI/XPC reads and reopening the conversation, with the preview restored; saving more than 8 draft images fails with invalid_argument and preserves the existing attachment. The composer's attach button, left of the Plan button, opens a file panel limited to images, and the chosen image appears in the composer preview and persists as a draft image until removed; with several images attached, any one, including the first, can be removed by its own remove badge, leaving the others attached and persisted in order; a non-image file picked anyway (through Go to Folder) is refused with an image-only error and adds no draft image. The conversation composer also accepts pasted images, compresses large clipboard images to fit the 10 MB payload limit, sends PNG and JPEG data URLs through CLI/XPC and to Codex using the tagged image URL payload, stores those image URLs with the turn in Playhouse's transcript store, and keeps earlier images visible after a later text turn and history refresh. The provider-neutral conversation present-image API is included in agent instructions, validates and persists agent-produced PNG and JPEG files as assistant messages, and reopening the conversation renders each image visibly. Diagnostics record image MIME and encoded size without storing image payloads. Clicking a composer attachment, a user transcript attachment, or an agent-published assistant image opens the original image in a large viewer, which can be closed with its Close button or by clicking the window outside it to return to the conversation; a published assistant image preserves the original file bytes. Large draft image data survives a fresh read. The viewer opens fitted and immediately accepts mouse-wheel zoom in both directions. Clicking the fitted image leaves its scale unchanged. Wheel zoom keeps the image point under the pointer in place. At higher zoom, horizontal scrolling, dragging the image with the mouse, and dragging the vertical scrollbar pan the image. Dragging the sheet borders resizes the viewport and the fitted image follows it. Reopening restores the fitted view and its initial dimensions.
test('test_conversation_sends_image_attachments', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const imageTaskID = playhouse.createTaskFixture('Image conversation', { roots: [playhouse.repository('primary')] })
  await openTask(page, 'Image conversation')

  const imagePNG = encodePNG(1, 1, 4, () => [0, 0, 0, 0])
  const image = join(playhouse.root, 'chat-image.png')
  writeFileSync(image, imagePNG)
  // A larger, coloured image keeps the attached preview visible in the screenshot.
  const attachPNG = encodePNG(64, 64, 4, () => blue)

  const attachButton = el(page, 'composer-attach-button')
  await expect(attachButton).toBeVisible({ timeout: 10_000 })
  await expect(attachButton).toHaveAttribute('aria-label', 'Attach files')
  const attachBox = (await attachButton.boundingBox())!
  const planBox = (await el(page, 'conversation-plan-button').boundingBox())!
  expect(attachBox.x + attachBox.width, 'The attach button sits left of the Plan button.').toBeLessThanOrEqual(planBox.x + 0.5)
  expect(draftImages(playhouse, imageTaskID), 'The task starts with no draft image.').toEqual([])
  const notesPath = join(playhouse.root, 'notes.txt')
  writeFileSync(notesPath, 'not an image')
  const attachPath = join(playhouse.root, 'attach-image.png')
  writeFileSync(attachPath, attachPNG)
  // The real panel opens; its options are recorded on the way.
  await app.evaluate(({ dialog }) => {
    const open = dialog.showOpenDialog.bind(dialog) as (...options: unknown[]) => Promise<Electron.OpenDialogReturnValue>
    dialog.showOpenDialog = ((...options: unknown[]) => {
      ;(globalThis as { openPanelOptions?: unknown }).openPanelOptions = options.at(-1)
      return open(...options)
    }) as typeof dialog.showOpenDialog
  })
  // The panel lists images only, but its location field can still pick another file; the composer refuses it.
  await chooseInPanel(app, attachPanel, notesPath, () => attachButton.click())
  const limits = await app.evaluate(() => (globalThis as { openPanelOptions?: { filters?: { extensions: string[] }[] } }).openPanelOptions?.filters?.flatMap(filter => filter.extensions) ?? [])
  expect(limits, 'The panel is limited to images.').toEqual(expect.arrayContaining(['png', 'jpg', 'jpeg']))
  expect(limits.filter(extension => ['txt', '*'].includes(extension)), 'The panel offers no other file.').toEqual([])
  await expect(el(page, 'codex-chat-error'), 'Attaching a non-image file shows an error.')
    .toContainText('Only images can be attached', { timeout: 5_000 })
  await expect(el(page, 'codex-chat-error'), 'The error names the refused file.').toContainText('notes.txt is not an image.')
  await expect(el(page, 'pending-chat-images'), 'The refused file adds no preview.').toHaveCount(0)
  expect(draftImages(playhouse, imageTaskID), 'The refused file adds no draft image.').toEqual([])
  // Dropping a non-image on the editor is refused the same way.
  await dropFiles(page, [{ name: 'notes.txt', type: 'text/plain', bytes: Buffer.from('not an image') }])
  await expect(el(page, 'codex-chat-error'), 'A dropped non-image file is refused with a visible error.')
    .toContainText('Only images can be attached for now; notes.txt is not an image.', { timeout: 5_000 })
  expect(draftImages(playhouse, imageTaskID), 'The dropped file adds no draft image.').toEqual([])
  // The attach button reopens the panel; the chosen image joins the draft.
  await chooseInPanel(app, attachPanel, attachPath, () => attachButton.click())
  await expect(el(page, 'pending-chat-images'), 'The chosen image appears in the composer preview.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => draftImages(playhouse, imageTaskID)[0]?.startsWith('data:image/png;base64,') ?? false, {
    timeout: 5_000, message: 'The attached image persists as a draft image.'
  }).toBe(true)
  await attachScreenshot(page, IMAGES, 'Composer: an image attached with the attach button')
  await attachElementScreenshot(el(page, 'chat-composer'), IMAGES, 'Composer close-up: the attach button and the attached image')
  await page.getByRole('button', { name: 'Remove image', exact: true }).first().click()
  await expect(el(page, 'pending-chat-images'), 'Removing the attached image clears the preview.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => draftImages(playhouse, imageTaskID).length, { timeout: 5_000 }).toBe(0)

  // With several images attached, any one can be removed by its own badge. A wide image fills its
  // thumbnail past both sides, and that overflow used to swallow the earlier badge's click.
  const widePNG = encodePNG(1600, 860, 4, x => (Math.floor(x / 160) % 2 === 0 ? orange : blue))
  const pending = page.locator('[data-testid^="pending-chat-image-"]')
  for (const [index, bytes] of [attachPNG, widePNG].entries()) {
    await pasteFiles(page, [{ name: `pasted-${index}.png`, type: 'image/png', bytes }])
    await expect(pending, `Pasted image ${index + 1} should appear in the composer preview.`).toHaveCount(index + 1, { timeout: 5_000 })
  }
  let twoDraftImages: string[] = []
  await expect.poll(() => (twoDraftImages = draftImages(playhouse, imageTaskID)).length, {
    timeout: 5_000, message: 'Both pasted images persist as draft images.'
  }).toBe(2)
  expect(twoDraftImages[0]).not.toBe(twoDraftImages[1])
  await attachScreenshot(page, IMAGES, 'Composer: two images attached, each with its own remove badge')
  await attachElementScreenshot(el(page, 'pending-chat-images'), IMAGES, 'Composer close-up: two attached images before removing the first')
  if (process.platform === 'darwin') await expect(el(page, 'remove-pending-chat-image-0').locator('[data-atom="Icon"]')).toHaveCSS('color', 'rgb(0, 0, 0)')
  await el(page, 'remove-pending-chat-image-0').click()
  await page.waitForTimeout(1_000)
  await expect(el(page, 'chat-image-full-size'), "The first image's remove badge must not open the next image instead.").toHaveCount(0)
  await expect(pending, "The first image's remove badge removes it while another image is attached.").toHaveCount(1, { timeout: 5_000 })
  // Thumbnails are named by index, so which one stayed is read from the persisted draft.
  await expect.poll(() => draftImages(playhouse, imageTaskID), {
    timeout: 5_000, message: 'Removing the first image persists a draft with only the later image.'
  }).toEqual([twoDraftImages[1]])
  await attachElementScreenshot(el(page, 'pending-chat-images'), IMAGES, 'Composer close-up: the later image remains after removing the first')

  const pendingImage = pending.first()
  const thumbnail = (await pendingImage.boundingBox())!
  await pendingImage.click()
  const viewer = el(page, 'chat-image-full-size')
  await expect(viewer, 'Clicking a composer attachment should open its image in the large viewer.').toBeVisible({ timeout: 5_000 })
  const box = async (locator: Locator) => (await locator.boundingBox())!
  // The image's frame once its fitted scale has been applied (it loads, then takes its size).
  const settledBox = async (locator: Locator) => {
    let last = await box(locator)
    await expect.poll(async () => { const next = await box(locator); const same = Math.abs(next.width - last.width) < 0.5 && Math.abs(next.height - last.height) < 0.5; last = next; return same }, { timeout: 5_000 }).toBe(true)
    return last
  }
  const fitted = await settledBox(viewer)
  expect(fitted.width, 'The composer attachment viewer should be larger than its thumbnail.').toBeGreaterThan(thumbnail.width)
  const viewerSheet = el(page, 'chat-image-viewer')
  await expect(viewerSheet, 'The image viewer should present as a sheet.').toHaveAttribute('role', 'dialog')
  const zoomViewport = el(page, 'zoomable-chat-image')
  await expect(zoomViewport).toBeVisible({ timeout: 5_000 })
  const initialSheet = await box(viewerSheet)
  const initialViewport = await box(zoomViewport)
  const zoomLevel = el(page, 'chat-image-zoom-level')
  const fittedZoom = ((await zoomLevel.textContent()) ?? '').trim()
  expect(fittedZoom).not.toBe('')
  await attachScreenshot(page, IMAGES, 'Image viewer - fitted')
  await viewer.click()
  expect(await box(viewer), 'Clicking the image should keep its fitted scale.').toEqual(fitted)
  await expect(viewer, 'Clicking the image keeps the viewer open.').toBeVisible()
  const viewportCenter = { x: initialViewport.x + initialViewport.width / 2, y: initialViewport.y + initialViewport.height / 2 }
  await page.mouse.move(viewportCenter.x, viewportCenter.y)
  await page.mouse.wheel(0, 120)
  await expect.poll(async () => (await box(viewer)).height, { timeout: 5_000, message: 'Wheel down should shrink the image below its fitted size.' }).toBeLessThan(fitted.height - 10)
  await el(page, 'fit-chat-image').click()
  // Zoom in over an off-center point, in the band above the fitted image's middle, so a zoom about
  // the viewport's center or the document's would move it.
  const wheelPoint = { x: initialViewport.x + initialViewport.width * 0.3, y: initialViewport.y + initialViewport.height * 0.3 }
  const fittedAgain = await settledBox(viewer)
  const anchored = { x: (wheelPoint.x - fittedAgain.x) / fittedAgain.width, y: (wheelPoint.y - fittedAgain.y) / fittedAgain.height }
  expect(anchored.x > 0.05 && anchored.x < 0.95 && anchored.y > 0.05 && anchored.y < 0.95, `The wheel point must be over the fitted image: ${JSON.stringify(wheelPoint)} in ${JSON.stringify(fittedAgain)}`).toBe(true)
  await page.mouse.move(wheelPoint.x, wheelPoint.y)
  // Three steps, as the native case's wheel event clamps to, so the zoomed image has room to drag.
  await page.mouse.wheel(0, -360)
  await expect.poll(async () => (await box(viewer)).height, { timeout: 5_000, message: 'Wheel up should enlarge the fitted image.' }).toBeGreaterThan(fitted.height + 10)
  await expect.poll(async () => {
    const image = await box(viewer)
    return Math.max(Math.abs(image.x + image.width * anchored.x - wheelPoint.x), Math.abs(image.y + image.height * anchored.y - wheelPoint.y))
  }, { timeout: 5_000, message: 'Wheel zoom should keep the image point under the pointer in place.' }).toBeLessThanOrEqual(6)
  await attachScreenshot(page, IMAGES, 'Image viewer - wheel zoomed in about the pointer')
  const wheelZoom = ((await zoomLevel.textContent()) ?? '').trim()
  expect(wheelZoom).not.toBe(fittedZoom)
  // Dragging the image moves it with the pointer, as far as its top-left corner.
  const beforeDrag = await box(viewer)
  await page.mouse.move(initialViewport.x + initialViewport.width * 0.1, initialViewport.y + initialViewport.height * 0.1)
  await page.mouse.down()
  await page.mouse.move(initialViewport.x + initialViewport.width * 0.5, initialViewport.y + initialViewport.height * 0.5, { steps: 6 })
  await page.mouse.move(initialViewport.x + initialViewport.width * 0.9, initialViewport.y + initialViewport.height * 0.9, { steps: 6 })
  await page.mouse.up()
  await expect.poll(async () => { const image = await box(viewer); return image.x > beforeDrag.x + 10 && image.y > beforeDrag.y + 10 },
    { timeout: 5_000, message: 'Dragging the zoomed image should pan it with the pointer.' }).toBe(true)
  await expect.poll(async () => { const image = await box(viewer); return Math.max(Math.abs(image.x - initialViewport.x), Math.abs(image.y - initialViewport.y)) },
    { timeout: 5_000, message: "Dragging stops at the image's top-left corner." }).toBeLessThanOrEqual(2)
  const dragged = await box(viewer)
  expect({ width: dragged.width, height: dragged.height }, 'Dragging should pan without changing the zoom.').toEqual({ width: beforeDrag.width, height: beforeDrag.height })
  expect(((await zoomLevel.textContent()) ?? '').trim()).toBe(wheelZoom)
  await expect(viewerSheet, 'Dragging the image must not dismiss the viewer.').toBeVisible()
  await attachScreenshot(page, IMAGES, 'Image viewer - dragged to its top-left corner')
  const zoomed = await box(viewer)
  await page.mouse.wheel(250, 0)
  await expect.poll(async () => (await box(viewer)).x, { timeout: 5_000, message: 'Horizontal scrolling should pan the zoomed image.' }).toBeLessThan(zoomed.x)
  // The viewport's vertical scroll bar pans too: its thumb is dragged, as natively.
  const imageTop = (await box(viewer)).y
  const track = viewerSheet.locator('.track.v')
  await expect(track, 'The scroll bar shows while the pointer is over the image.').toHaveClass(/visible/)
  const thumb = await box(track.locator('.knob'))
  await page.mouse.move(thumb.x + thumb.width / 2, thumb.y + thumb.height / 2)
  await page.mouse.down()
  await page.mouse.move(thumb.x + thumb.width / 2, thumb.y + thumb.height / 2 + 80, { steps: 6 })
  await page.mouse.up()
  await expect.poll(async () => (await box(viewer)).y, { timeout: 5_000, message: 'Dragging the vertical scroll bar should pan the zoomed image.' }).toBeLessThan(imageTop - 10)
  await attachScreenshot(page, IMAGES, 'Image viewer - panned with the vertical scrollbar')
  await page.mouse.move(viewportCenter.x, viewportCenter.y)
  await page.mouse.wheel(0, 120)
  await expect.poll(async () => (await box(viewer)).height, { timeout: 5_000, message: 'Wheel down should reduce the rendered image size.' }).toBeLessThan(zoomed.height - 10)
  await el(page, 'fit-chat-image').click()
  const drag = async (handle: Locator, dx: number, dy: number) => {
    const frame = await box(handle)
    const start = { x: frame.x + frame.width / 2, y: frame.y + frame.height / 2 }
    await page.mouse.move(start.x, start.y)
    await page.mouse.down()
    await page.mouse.move(start.x + dx / 2, start.y + dy / 2, { steps: 4 })
    await page.mouse.move(start.x + dx, start.y + dy, { steps: 4 })
    await page.mouse.up()
  }
  await drag(el(page, 'chat-image-resize-right'), -70, 0)
  await expect.poll(async () => (await box(viewerSheet)).width, { timeout: 5_000, message: 'Dragging the right border should narrow the sheet.' }).toBeLessThan(initialSheet.width - 30)
  await expect.poll(async () => Math.abs((initialSheet.x + initialSheet.width - ((await box(viewerSheet)).x + (await box(viewerSheet)).width)) - 70), {
    timeout: 5_000, message: 'The right edge should track the pointer.' }).toBeLessThanOrEqual(18)
  expect((await box(zoomViewport)).width).toBeLessThan(initialViewport.width - 30)
  expect((await box(viewer)).width).toBeLessThan(fitted.width - 30)
  await drag(el(page, 'chat-image-resize-bottom'), 0, -60)
  await expect.poll(async () => (await box(viewerSheet)).height, { timeout: 5_000, message: 'Dragging the bottom border should make the sheet shorter.' }).toBeLessThan(initialSheet.height - 25)
  await expect.poll(async () => Math.abs((initialSheet.y + initialSheet.height - ((await box(viewerSheet)).y + (await box(viewerSheet)).height)) - 60), {
    timeout: 5_000, message: 'The bottom edge should track the pointer.' }).toBeLessThanOrEqual(18)
  expect((await box(zoomViewport)).height).toBeLessThan(initialViewport.height - 25)
  await attachScreenshot(page, IMAGES, 'Image viewer - resized')
  await el(page, 'close-chat-image-viewer').click()
  await expect(viewer, 'Close dismisses the viewer.').toHaveCount(0, { timeout: 5_000 })
  await pendingImage.click()
  await expect(viewer).toBeVisible({ timeout: 5_000 })
  const reopened = await settledBox(viewer)
  expect({ width: Math.round(reopened.width), height: Math.round(reopened.height) }, 'Reopening the image should start fitted.')
    .toEqual({ width: Math.round(fitted.width), height: Math.round(fitted.height) })
  const reopenedSheet = await box(viewerSheet)
  expect({ width: Math.round(reopenedSheet.width), height: Math.round(reopenedSheet.height) })
    .toEqual({ width: Math.round(initialSheet.width), height: Math.round(initialSheet.height) })
  // A click on the window outside the viewer dismisses it, as the Close button does.
  const windowSize = await page.evaluate(() => [innerWidth, innerHeight])
  const outside = windowSize[1] - (reopenedSheet.y + reopenedSheet.height) > 24
    ? { x: windowSize[0] / 2, y: (reopenedSheet.y + reopenedSheet.height + windowSize[1]) / 2 }
    : { x: reopenedSheet.x / 2, y: reopenedSheet.y + reopenedSheet.height / 2 }
  expect(outside.y > reopenedSheet.y + reopenedSheet.height || outside.x < reopenedSheet.x, 'The outside click point must miss the viewer.').toBe(true)
  await page.mouse.click(outside.x, outside.y)
  await expect(viewer, 'Clicking outside the composer image viewer should close it.').toHaveCount(0, { timeout: 5_000 })
  await expect(pending, 'Dismissing the viewer by an outside click leaves the attachment in place.').toHaveCount(1)

  const freshImageTask = playhouse.cli('task', 'get', imageTaskID)
  const draft: string[] = freshImageTask.draftImageDataURLs
  expect(draft.length, 'The backlog task should persist its unsent image attachment.').toBe(1)
  expect(draft[0].startsWith('data:image/png;base64,')).toBe(true)
  const excessImageArguments = Array.from({ length: 9 }, () => ['--image', image]).flat()
  const rejectedDraft = playhouse.cliFailure('task', 'prompt', imageTaskID, '--text', '', ...excessImageArguments)
  expect(rejectedDraft.status).toBe(2)
  expect(rejectedDraft.code).toBe('invalid_argument')
  expect(draftImages(playhouse, imageTaskID)).toEqual(draft)

  await returnToBoard(page)
  await openTask(page, 'Image conversation')
  await expect(el(page, 'pending-chat-images'), 'Reopening a backlog task should restore its image preview.').toBeVisible({ timeout: 5_000 })
  await typeInComposer(page, 'What is shown in this screenshot?')
  await el(page, 'send-message-button').click()
  await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  let pickedTurn: Record<string, any> = {}
  await expect.poll(() => (pickedTurn = fixtureHistory(executable)).userMessage, {
    timeout: 5_000, message: 'The fixture should persist the sent text before the question response is inspected.'
  }).toBe('What is shown in this screenshot?')
  expect(String(pickedTurn.threadStartDeveloperInstructions ?? '').includes('conversation present-image'),
    'The agent should receive instructions for publishing images into chat.').toBe(true)
  expect(pickedTurn.images?.length, 'The fixture should receive the pasted image alongside the text prompt.').toBe(1)
  const pickedImage: string = pickedTurn.images[0]
  expect(pickedImage.startsWith('data:image/png;base64,'), 'The fixture should receive the image as a data URL.').toBe(true)
  expect(pickedTurn.imageInputs, 'The Codex request should use the tagged image URL payload.').toEqual([{ type: 'image', url: pickedImage }])
  await expect.poll(() => playhouse.diagnostics().length, { timeout: 5_000, message: 'The visible attachment send should leave diagnostics.' }).toBeGreaterThan(0)
  expect(JSON.stringify(playhouse.diagnostics()).includes(pickedImage)).toBe(false)
  await answerFixtureQuestions(page)
  await expect.poll(() => taskStatus(playhouse, imageTaskID), {
    timeout: 10_000, message: 'The first image turn should settle before the follow-up turn starts.'
  }).toBe('Waiting Response')
  // Playhouse names stored messages after its own turns, so read the IDs from the store.
  const firstMessages = historyMessages(playhouse, imageTaskID)
  const imagePromptID: string = firstMessages.find(message => message.role === 'user' && (message.imageDataURLs ?? []).length > 0)?.id
  const firstAnswerID: string = firstMessages.find(message => message.role === 'assistant' && message.text === ANSWER)?.id
  expect(imagePromptID).toBeTruthy()
  expect(firstAnswerID).toBeTruthy()
  const firstAnswer = el(page, `assistant-message-${firstAnswerID}`)
  await expect(firstAnswer).toBeAttached({ timeout: 10_000 })
  await expect(firstAnswer).toHaveAttribute('aria-label', ANSWER)
  await expect(el(page, `user-message-${imagePromptID}`), 'Reloaded history should retain the pasted attachment.').toBeAttached({ timeout: 10_000 })
  await expect(el(page, `chat-image-${imagePromptID}-0`), 'Conversation history should render the pasted image.').toBeAttached({ timeout: 10_000 })

  const followupPrompt = 'Continue using the earlier image as context.'
  // A draft shows Send even while a turn runs, so wait for idle before typing it.
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000, message: 'The first image turn should settle before the follow-up.' }).toBe(true)
  await typeInComposer(page, followupPrompt)
  await expect(el(page, 'send-message-button'), 'The composer should be enabled after the first image turn settles.').toBeEnabled({ timeout: 10_000 })
  await el(page, 'send-message-button').click()
  await answerFixtureQuestions(page)
  await expect(transcriptMessage(page, followupPrompt), 'The follow-up prompt should appear in the conversation.').toBeAttached({ timeout: 10_000 })
  // Visible replies to hidden outcome reminders are assistant rows too, so match the answer itself.
  const followupAnswer = page.locator(`[data-testid^="assistant-message-"]:not([data-testid="assistant-message-${firstAnswerID}"])[aria-label="${ANSWER}"]`).first()
  await expect(followupAnswer, 'The follow-up answer should render as its own assistant message.').toBeAttached({ timeout: 10_000 })
  await revealWholeTranscript(page)
  expect(await scrollTranscriptUntilExists(page, el(page, `chat-image-${imagePromptID}-0`)),
    'Refreshing history after another turn should keep the earlier image visible.').toBe(true)
  const refreshedUserMessages = historyMessages(playhouse, imageTaskID).filter(message => message.role === 'user')
  expect(refreshedUserMessages[0]?.imageDataURLs, 'A fresh CLI/XPC history read should retain the earlier image after a later turn.').toEqual([pickedImage])

  const agentCaption = 'Agent generated screenshot'
  // A wide image makes the viewer's width depend on the window's own width.
  const wideAgentImage = join(playhouse.root, 'agent-wide-image.png')
  writeFileSync(wideAgentImage, encodePNG(1600, 400, 4, () => [0, 0, 0, 0]))
  const agentImage = playhouse.cli('conversation', 'present-image', imageTaskID, '--image', wideAgentImage, '--caption', agentCaption)
  expect(agentImage.role).toBe('assistant')
  expect(agentImage.text).toBe(agentCaption)
  expect(String(agentImage.imageDataURLs?.[0] ?? '').startsWith('data:image/png;base64,')).toBe(true)
  const agentImageID: string = agentImage.id
  const agentJPEG = join(playhouse.root, 'agent-chat-image.jpg')
  writeFileSync(agentJPEG, await jpegOf(app, imagePNG))
  const agentJPEGMessage = playhouse.cli('conversation', 'present-image', imageTaskID, '--image', agentJPEG, '--caption', 'Agent JPEG screenshot')
  expect(String(agentJPEGMessage.imageDataURLs?.[0] ?? '').startsWith('data:image/jpeg;base64,')).toBe(true)
  const agentJPEGID: string = agentJPEGMessage.id

  await returnToBoard(page)
  await openTask(page, 'Image conversation')
  await expect.poll(() => transcriptContains(page, agentCaption), {
    timeout: 10_000, message: 'The agent image caption should appear as an assistant message after reopening.'
  }).toBe(true)
  await el(page, `deferred-chat-image-${agentImageID}`).or(el(page, `chat-image-${agentImageID}-0`)).first().scrollIntoViewIfNeeded()
  await expect(el(page, `chat-image-${agentImageID}-0`), 'The specific agent-published image should render in its assistant message after reopening.').toBeAttached({ timeout: 10_000 })
  await el(page, `deferred-chat-image-${agentJPEGID}`).or(el(page, `chat-image-${agentJPEGID}-0`)).first().scrollIntoViewIfNeeded()
  await expect(el(page, `chat-image-${agentJPEGID}-0`), 'The specific agent-published JPEG should render in its assistant message after reopening.').toBeAttached({ timeout: 10_000 })
  const agentThumbnail = el(page, `chat-image-${agentImageID}-0`)
  expect(await revealInConversation(page, agentThumbnail), 'The agent-published image should scroll into view before it is clicked.').toBe(true)
  const agentThumbnailFrame = (await agentThumbnail.boundingBox())!
  await agentThumbnail.click()
  await expect(viewer, 'Clicking an agent-published assistant image should open it in the large viewer.').toBeVisible({ timeout: 5_000 })
  const agentFull = (await viewer.boundingBox())!
  expect(agentFull.width, 'The viewer should display the assistant image larger than its transcript thumbnail.').toBeGreaterThan(agentThumbnailFrame.width)
  expect(agentFull.width, 'The full-size viewer must stay large enough to be a real preview, not a slightly bigger thumbnail.').toBeGreaterThan(800)
  await el(page, 'close-chat-image-viewer').click()
  await expect(viewer, 'Closing the assistant image viewer should return to the conversation.').toHaveCount(0, { timeout: 5_000 })
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 10_000 })

  rmSync(executable + '.history', { force: true })
  const pastedTaskID = playhouse.createTaskFixture('Pasted image conversation', { roots: [playhouse.repository('primary')] })
  await openTask(page, 'Pasted image conversation')
  // The Edit menu keeps its Paste role enabled for an image-only clipboard.
  const pasteEnabled = await app.evaluate(({ Menu }) => Menu.getApplicationMenu()?.items.find(item => item.label === 'Edit')
    ?.submenu?.items.find(item => item.role === 'paste')?.enabled)
  expect(pasteEnabled, 'The Edit menu must enable Paste for an image-only clipboard.').toBe(true)
  const rawClipboardPNG = await pasteRandomPNG(app, page, 3000, 1500, 0x5EED1234)
  expect(rawClipboardPNG, 'The clipboard source PNG should exceed the encoded payload limit.').toBeGreaterThan(10_000_000)
  await expect(el(page, 'pending-chat-images'), 'Pasting an image should create a composer preview.').toBeVisible({ timeout: 15_000 })
  await el(page, 'send-message-button').click()
  await answerFixtureQuestions(page)
  const pastedAnswer = transcriptMessage(page, ANSWER)
  // Playhouse's outcome nudge can follow at once and push the answer out of the rendered rows.
  const answerShown = await pastedAnswer.waitFor({ state: 'attached', timeout: 10_000 }).then(() => true, () => false)
    || await scrollTranscriptUntilExists(page, pastedAnswer)
  expect(answerShown, "The pasted image's answer should be in the transcript.").toBe(true)
  const pastedPromptID: string = historyMessages(playhouse, pastedTaskID)
    .find(message => message.role === 'user' && (message.imageDataURLs ?? []).length > 0)?.id
  expect(pastedPromptID).toBeTruthy()
  await expect(el(page, `user-message-${pastedPromptID}`), 'History reload should leave the pasted attachment in the conversation.').toBeAttached({ timeout: 10_000 })
  await expect(el(page, `chat-image-${pastedPromptID}-0`), 'Conversation history should render the pasted image itself.').toBeAttached({ timeout: 10_000 })
  // The answer's turn ends with an outcome nudge whose reply reloads the transcript; the
  // thumbnail is clicked once that has settled the task, after scrolling it into view.
  await expect.poll(() => taskStatus(playhouse, pastedTaskID), {
    timeout: 15_000, message: 'The pasted image turn should settle before its thumbnail is opened.'
  }).toBe('Waiting Response')
  const transcriptImage = el(page, `chat-image-${pastedPromptID}-0`)
  expect(await scrollTranscriptUntilExists(page, transcriptImage), 'The pasted image should be in the transcript.').toBe(true)
  expect(await revealInConversation(page, transcriptImage), 'The pasted image should scroll into view before it is clicked.').toBe(true)
  const thumbnailFrame = (await transcriptImage.boundingBox())!
  await transcriptImage.click()
  await expect(viewer, 'Clicking a transcript attachment should open the original image in the large viewer.').toBeVisible({ timeout: 5_000 })
  await expect(viewer).toHaveAttribute('aria-label', 'Full-size attached image')
  expect((await viewer.boundingBox())!.width, 'The viewer should display the image larger than its transcript thumbnail.')
    .toBeGreaterThan(thumbnailFrame.width)
  await el(page, 'close-chat-image-viewer').click()
  await expect(viewer, 'Closing the image viewer should return to the conversation.').toHaveCount(0, { timeout: 5_000 })
  const pastedTurn = fixtureHistory(executable)
  expect(pastedTurn.userMessage, 'The fixture should receive no text for the pasted image-only turn.').toBeNull()
  expect(pastedTurn.images?.length, 'The fixture should receive the pasted image.').toBe(1)
  const pastedImage: string = pastedTurn.images[0]
  expect(pastedImage.startsWith('data:image/jpeg;base64,'), 'An oversized clipboard image should be compressed and reach Codex as JPEG.').toBe(true)
  expect(Buffer.from(pastedImage.split(',', 2)[1], 'base64').length, 'The full-size clipboard image should fit the 10 MB payload limit.').toBeLessThanOrEqual(10_000_000)
  expect(pastedTurn.imageInputs, 'Image-only requests should use the tagged image URL payload.').toEqual([{ type: 'image', url: pastedImage }])
  const imageDiagnostics = playhouse.diagnostics()
  expect(imageDiagnostics.some(event => event.event === 'bridge.request.succeeded' && event.command === 'conversation.send'
    && event['argument.images.0.mime'] === 'image/jpeg'), 'The compressed image-only request should retain JPEG MIME metadata in diagnostics.').toBe(true)
  const serializedImageDiagnostics = JSON.stringify(imageDiagnostics)
  expect(serializedImageDiagnostics.includes(pickedImage)).toBe(false)
  expect(serializedImageDiagnostics.includes(pastedImage)).toBe(false)
  await attachScreenshot(page, IMAGES, 'Chat sends picker text-and-image and pasted image-only messages')
})

const INVALID = 'test_conversation_rejects_invalid_image_attachments'

// case-contract: test_conversation_rejects_invalid_image_attachments | Malformed image data is rejected with a visible composer error and an invalid_argument bridge response, without creating conversation history or advancing task status.
test('test_conversation_rejects_invalid_image_attachments', async ({ playhouse }) => {
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Invalid image conversation', { roots: [playhouse.repository('primary')] })
  await openTask(page, 'Invalid image conversation')
  const invalid = join(playhouse.root, 'invalid-chat-image.png')
  writeFileSync(invalid, 'not an image')
  // Command-V with the malformed bytes on the pasteboard as PNG data.
  await pasteFiles(page, [{ name: 'invalid-chat-image.png', type: 'image/png', bytes: Buffer.from('not an image') }])
  const error = el(page, 'codex-chat-error')
  await expect(error, 'Pasting malformed image bytes should show a visible validation error.').toBeVisible({ timeout: 5_000 })
  expect(((await error.textContent()) ?? '').toLowerCase()).toContain('valid images')
  await expect(el(page, 'pending-chat-images'), 'Malformed image data adds no preview.').toHaveCount(0)
  await expect(el(page, 'send-message-button'), 'An invalid image must not enable send.').toBeDisabled()
  await attachScreenshot(page, INVALID, 'Malformed pasted image shows a composer error')
  await attachElementScreenshot(el(page, 'chat-composer'), INVALID, 'Composer close-up: the invalid image error')

  const bridgeResult = playhouse.cliFailure('conversation', 'send', taskID, '--image', invalid)
  expect(bridgeResult.status).toBe(2)
  expect(bridgeResult.code).toBe('invalid_argument')
  expect(taskStatus(playhouse, taskID)).toBe('Backlog')
  expect(historyMessages(playhouse, taskID).length).toBe(0)
})

const LARGE = 'test_claude_large_image_message_reaches_idle_agent'

// case-contract: test_claude_large_image_message_reaches_idle_agent | A Claude Code agent that has answered initialize and gone idle receives a user message carrying a screenshot larger than its input FIFO's buffer: the send completes with Claude's answer, the agent receives the whole image, the user message keeps that image when history is read over a fresh CLI/XPC connection and when the conversation is reopened, and a later text turn in the same conversation still completes. Claude Code's runtime, like the kqueue-reading fixture, is never woken by one oversized blocking write, so such a message must reach it without freezing the daemon. Codex agents talk over a socket and are not affected.
test('test_claude_large_image_message_reaches_idle_agent', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-large-image')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Claude screenshot', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, 'Claude screenshot')

  // Random pixels barely compress, so the pasted screenshot is far larger than a FIFO's buffer.
  const screenshotPNG = encodePNG(160, 160, 3, () => [Math.floor(Math.random() * 256), Math.floor(Math.random() * 256), Math.floor(Math.random() * 256)])
  await pasteFiles(page, [{ name: 'screenshot.png', type: 'image/png', bytes: screenshotPNG }])
  await expect(el(page, 'pending-chat-images'), 'The pasted screenshot should appear in the composer.').toBeVisible({ timeout: 5_000 })
  await typeInComposer(page, 'Describe this screenshot.')
  await expect(el(page, 'message-composer')).toHaveText('Describe this screenshot.')
  await attachScreenshot(page, LARGE, 'Large screenshot ready to send to an idle Claude agent')
  await el(page, 'send-message-button').click()
  // The send starts a fresh agent that answers initialize and goes idle before the message
  // arrives; a single blocking write of the message would leave every conversation frozen.
  await expect(transcriptMessage(page, 'OK.'), "Claude's answer to the screenshot message should appear.").toBeAttached({ timeout: 20_000 })

  const userMessage = historyMessages(playhouse, taskID).find(message => message.role === 'user' && message.text === 'Describe this screenshot.')
  expect(userMessage).toBeTruthy()
  const messageID: string = userMessage!.id
  const imageURLs: string[] = userMessage!.imageDataURLs ?? []
  expect(imageURLs.length, 'A fresh CLI/XPC read keeps the screenshot on the user message.').toBe(1)
  const encoded = imageURLs[0].split(',', 2)[1] ?? ''
  expect(encoded.length, "The screenshot must not fit in a FIFO's buffer.").toBeGreaterThan(64 * 1024)
  const turns: any[] = fixtureHistory(executable).turns ?? []
  const imageTurn = [...turns].reverse().find(turn => String(turn.userText ?? '').endsWith('Describe this screenshot.'))
  expect(imageTurn, 'Claude Code should record the screenshot turn.').toBeTruthy()
  expect(imageTurn.images?.length).toBe(1)
  expect(imageTurn.images[0].base64Length, 'Claude Code should receive the whole image.').toBe(encoded.length)
  await expect(el(page, `chat-image-${messageID}-0`), 'The sent screenshot should show in the transcript.').toBeAttached({ timeout: 10_000 })
  await expect.poll(async () => (await el(page, `chat-image-${messageID}-0`).boundingBox())?.width).toBe(220)
  expect(await revealInConversation(page, el(page, `chat-image-${messageID}-0`))).toBe(true)
  await attachScreenshot(page, LARGE, 'Claude answered the large screenshot message')

  // Reopen while the screenshot turn is still the latest: a reopened conversation renders from
  // its newest user turn, and older turns page in on scroll.
  await returnToBoard(page)
  await openTask(page, 'Claude screenshot')
  await expect(el(page, `chat-image-${messageID}-0`), 'Reopening the conversation should still show the screenshot.').toBeAttached({ timeout: 10_000 })
  expect(await revealInConversation(page, el(page, `chat-image-${messageID}-0`))).toBe(true)
  await attachScreenshot(page, LARGE, 'Reopened conversation keeps the screenshot')

  await typeInComposer(page, 'Thanks, that is all.')
  await el(page, 'send-message-button').click()
  await expect.poll(() => page.locator('[data-testid^="assistant-message-"][aria-label="OK."]').count(), {
    timeout: 20_000, message: 'A later text turn in the same conversation should still complete.'
  }).toBeGreaterThanOrEqual(2)
  await attachScreenshot(page, LARGE, 'A later text turn completes after the screenshot')
})

// MARK: Plan mode

const PLAN = 'test_plan_mode_renders_markdown_in_conversation'

/**
 * The block texts of the plan's prose run (the native single selectable text view): its heading,
 * paragraphs and list items in order, each with its shown marker ("• ", "1. ").
 */
async function planProse(page: Page): Promise<string[] | undefined> {
  return page.evaluate(() => {
    const prose = [...document.querySelectorAll('[data-testid^="assistant-markdown-prose-"]')]
      .find(element => element.textContent?.includes('Implementation plan'))
    if (!prose) return undefined
    return [...prose.querySelectorAll('[data-testid^="assistant-markdown-"]')].map(element => (element.textContent ?? '').replace(/\s+$/, ''))
  })
}

/** The plan's fenced code block's shown code, or undefined before it renders. */
async function planCode(page: Page): Promise<string | undefined> {
  return page.evaluate(() => {
    const card = [...document.querySelectorAll<HTMLElement>('[data-testid^="assistant-markdown-code-block-"]')]
      .find(element => /^assistant-markdown-code-block-\d+$/.test(element.dataset.testid ?? ''))
    return card?.querySelector('pre')?.textContent?.replace(/\n+$/, '')
  })
}

const orderedItem = (page: Page, text: string) => page.locator('[data-testid^="assistant-markdown-ordered-list-item-"]').filter({ hasText: text }).first()

function fixtureTurns(executable: string): Record<string, any>[] {
  return (fixtureHistory(executable).turns ?? [])
    .filter((turn: any) => !String(turn.userMessage ?? '').toLowerCase().includes('playhouse internal outcome nudge:'))
}

// case-contract: test_plan_mode_renders_markdown_in_conversation | Selecting Plan mode keeps planning active across completed turns and reopening; follow-up instructions start another plan turn, and Start Implementing is hidden until a first message is sent and while the agent waits on answers to its questions, then stays enabled with an empty composer, switches to Code mode, and starts an implementation turn; subsequent composer messages remain Code turns. The plan renders automatically as Markdown with visible spacing, remains selectable and copyable as one complete text view, and CLI events and bridge history preserve the exact plan text and latest implementation handoff. Ordered list items stay on separate lines instead of being merged, including a list that starts on the line right after a paragraph without a blank line, a list that starts at 2 after a heading (rendered as items 2-5 with their real numbers, while a "3. " line inside a paragraph stays prose), and a fenced code block renders as a distinct block with its declared language label and a copy action that places its exact source on the pasteboard. A Markdown pipe table renders as a distinct bordered grid with a header row and data rows instead of raw pipe/dash text, preserving cell content and column alignment and wrapping a long cell onto every line it needs instead of cutting it off with an ellipsis, while CLI/XPC history preserves the exact raw table source text. A table cell's text is selectable: selecting a word in a cell and copying places that word on the pasteboard, and the cell it came from appears unchanged in the CLI/XPC history's raw table source. Multiple plan deltas are summarized per item with count and byte totals at turn completion, with no per-delta notification records and no plan text in diagnostics. While the first plan is still streaming in and fits the viewport, the question that started it stays pinned near the top of the transcript, consistent with the user message preceding its final answer in CLI/XPC history. The plan streams in four held deltas that end inside a paragraph, inside a list item after it, and inside the fenced code block; CLI/XPC events carry exactly those deltas in order, and at each held stage the plan's one prose text view and its code block show exactly the text streamed so far, with nothing repeated or left over from an earlier stage, before the completed plan shows its whole code block. A `>` quote renders as its own quote block without its marker and a `---` line between blocks as a rule rather than text, while history keeps both as raw Markdown.
test('test_plan_mode_renders_markdown_in_conversation', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('markdown')
  for (let stage = 1; stage <= 4; stage++) {
    rmSync(`${executable}.plan-delta-ready-${stage}`, { force: true })
    rmSync(`${executable}.plan-delta-release-${stage}`, { force: true })
  }
  const deltaHold = `${executable}.plan-delta-hold`
  const deltaReady = (stage: number) => `${executable}.plan-delta-ready-${stage}`
  const releaseDelta = (stage: number) => writeFileSync(`${executable}.plan-delta-release-${stage}`, '')
  writeFileSync(deltaHold, '')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const fixtureEnvironment = { PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Plan mode Markdown', { roots: [playhouse.repository('primary')] })
  try {
    await openTask(page, 'Plan mode Markdown')

    const planButton = el(page, 'conversation-plan-button')
    const goalButton = el(page, 'conversation-goal-button')
    await setPlanMode(page, true)

    expect(historyMessages(playhouse, taskID).length, 'The handoff availability check should start with an empty conversation.').toBe(0)
    await expect(el(page, 'message-composer')).toHaveText('')
    const startImplementing = el(page, 'start-implementing-button')
    await page.waitForTimeout(2_000)
    await expect(startImplementing, 'Plan mode should not offer Start Implementing before a first message exists.').toHaveCount(0)

    await expect(goalButton, "A Codex task's composer should show the Goal button.").toBeVisible({ timeout: 5_000 })
    const planFrame = (await planButton.boundingBox())!, goalFrame = (await goalButton.boundingBox())!
    expect(planFrame.x + planFrame.width, 'The Goal button sits right of the Plan button.').toBeLessThan(goalFrame.x + 1)
    expect(await modeHighlightPixels(page, 'conversation-plan-button'), 'The Plan button is highlighted orange while plan mode is on.').toBeGreaterThan(20)
    expect(await modeHighlightPixels(page, 'conversation-goal-button'), 'The Goal button has no orange highlight while it is off.').toBeLessThan(5)
    expect(await modeBackgroundTintFraction(page, 'conversation-plan-button'), "The Plan button's background is tinted orange while on.").toBeGreaterThan(0.25)
    expect(await modeBackgroundTintFraction(page, 'conversation-goal-button'), "The Goal button's background has no orange tint while off.").toBeLessThan(0.05)
    await attachElementScreenshot(el(page, 'chat-composer'), PLAN, 'Composer close-up: Plan mode on')
    await goalButton.click()
    await expect(goalButton, 'The composer should enter Goal mode.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
    await expect(planButton, 'Entering Goal mode should turn plan mode off.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await expect(startImplementing, 'Entering Goal mode should not reveal Start Implementing in an empty conversation.').toHaveCount(0)
    await expect.poll(() => modeHighlightPixels(page, 'conversation-goal-button'), { timeout: 3_000, message: 'The Goal button is highlighted orange while goal entry is on.' }).toBeGreaterThan(20)
    expect(await modeHighlightPixels(page, 'conversation-plan-button'), 'The Plan button loses its highlight when Goal turns on.').toBeLessThan(5)
    expect(await modeBackgroundTintFraction(page, 'conversation-goal-button'), "The Goal button's background is tinted orange while on.").toBeGreaterThan(0.25)
    expect(await modeBackgroundTintFraction(page, 'conversation-plan-button'), "The Plan button's background has no orange tint while off.").toBeLessThan(0.05)
    await attachElementScreenshot(el(page, 'chat-composer'), PLAN, 'Composer close-up: Goal on')
    await goalButton.click()
    await expect(goalButton, 'Clicking the Goal button again should turn goal entry off.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    expect(await modeOn(page, 'conversation-plan-button'), 'Turning Goal off should not turn plan mode on.').toBe(false)
    await expect.poll(() => modeHighlightPixels(page, 'conversation-goal-button'), { timeout: 3_000, message: 'The Goal button loses its highlight when turned off.' }).toBeLessThan(5)
    await goalButton.click()
    await expect(goalButton, 'The Goal button turns goal entry back on.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
    await planButton.click()
    await expect(planButton, 'Plan mode should be selectable again after Goal.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
    await expect(goalButton, 'Turning plan mode on should leave Goal mode.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await planButton.click()
    await expect(planButton, 'Clicking the Plan button again should turn plan mode off.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await planButton.click()
    await expect(planButton, 'Clicking the Plan button once more should turn plan mode back on.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })

    await typeInComposer(page, 'Plan the task.')
    await el(page, 'send-message-button').click()
    const markdownReply = "## Implementation plan\n\nStart with the **workspace model**.\n\nA separate paragraph confirms readable spacing between plan sections.\n\n" +
      Array.from({ length: 29 }, (_, index) => `- Implementation detail ${String(index + 1).padStart(2, '0')}: verify the saved conversation state and rendered result\n`).join('') +
      "- Final verification: confirm the latest message is visible after reopening\n\nTwo numbered steps follow on the very next lines:\n1. First numbered step: capture the baseline state before changes.\n\n2. Second numbered step: apply the fix and confirm there are no regressions.\n\n```javascript\nconsole.log(\"Hello, world!\");\n```\n\n| Step | Status |\n| --- | :---: |\n| Verify fixture | Done |\n| Render table | Pending |\n| Wrap long cell | This status note is deliberately long so that it has to wrap onto several lines inside its column instead of being cut off with an ellipsis, and it keeps going for a while longer so that even a wide window still needs at least three lines to show every word of it |\n\n> A quoted note: keep the fixture deterministic.\n\n---\n\n## Still open\n\n2. Open question two: should the installed app differ from the dev build?\n3. Open question three: when should the app restart?\n4. Open question four: which version numbers do we use?\n5. Open question five: may we use the local test feed?\n\nModel sizes vary a lot in practice, and\n3. 5 billion parameters is a common size."
    const assistantMarkdown = page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'Implementation plan' }).first()
    await expect.poll(() => existsSync(deltaReady(1)), { timeout: 10_000, message: 'The fixture should pause after the first plan delta.' }).toBe(true)
    await expect(assistantMarkdown, 'The first plan delta should appear before the turn completes.').toBeAttached({ timeout: 10_000 })
    // The streamed message can be replaced by its persisted item; read the partial plan once.
    const partialPlan = (await assistantMarkdown.textContent()) ?? ''
    expect(partialPlan.includes('workspace model'), 'The partial plan should show its streamed content.').toBe(true)
    expect(await assistantMarkdown.locator('[data-testid^="assistant-markdown-paragraph-"]').count(),
      'Distinct Markdown paragraphs should retain visible spacing as separate blocks.').toBeGreaterThanOrEqual(2)
    expect(partialPlan.includes('Final verification'), 'The rest of the plan should wait for the fixture release.').toBe(false)
    const planQuestion = transcriptMessage(page, 'Plan the task.')
    await expect(planQuestion).toBeAttached({ timeout: 5_000 })
    await expect.poll(async () => {
      const [question, viewport] = await Promise.all([planQuestion.boundingBox(), scrollView(page).boundingBox()])
      return !!question && !!viewport && question.y >= viewport.y - 4 && question.y <= viewport.y + 120
    }, { timeout: 5_000, message: 'While the partial plan still fits below it, the question that started the turn should stay pinned near the top of the transcript.' }).toBe(true)

    // The streaming plan grows in place: each held stage shows exactly the text streamed so far,
    // ending inside a paragraph, then a list item after it, then the code block.
    const planOpening = ['Implementation plan', 'Start with the workspace model.']
    const fullSecondParagraph = 'A separate paragraph confirms readable spacing between plan sections.'
    const detail = (number: number) => `• Implementation detail ${String(number).padStart(2, '0')}: verify the saved conversation state and rendered result`
    const range = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, index) => from + index)
    const expectStreamedProse = (lines: string[], stage: number) => expect.poll(() => planProse(page), {
      timeout: 10_000, message: `Stage ${stage} should show exactly the plan streamed so far, with nothing repeated or left over from earlier stages.`
    }).toEqual(lines)
    await expectStreamedProse([...planOpening, 'A s'], 1)
    releaseDelta(1)
    await expect.poll(() => existsSync(deltaReady(2)), { timeout: 10_000, message: 'The fixture should pause after the second plan delta.' }).toBe(true)
    await expectStreamedProse([...planOpening, fullSecondParagraph, ...range(1, 10).map(detail), '• Implementation detail 11: verify'], 2)
    await attachScreenshot(page, PLAN, 'Plan grown into its list while streaming')
    releaseDelta(2)
    await expect.poll(() => existsSync(deltaReady(3)), { timeout: 10_000, message: 'The fixture should pause after the third plan delta.' }).toBe(true)
    await expectStreamedProse([...planOpening, fullSecondParagraph, ...range(1, 29).map(detail),
      '• Final verification: confirm the latest message is visible after reopening',
      'Two numbered steps follow on the very next lines:',
      '1. First numbered step: capture the baseline state before changes.',
      '2. Second numbered step: apply the fix and confirm there are no regressions.'], 3)
    await expect.poll(() => planCode(page), { timeout: 10_000, message: 'The code block should show the code streamed so far.' }).toBe('console.log("Hello')
    releaseDelta(3)
    // A long reply's label is a summary; its blocks carry the text.
    await expect.poll(() => transcriptContains(page, 'Final verification'), { timeout: 30_000, message: 'The completed plan should replace the partial plan.' }).toBe(true)
    await expect.poll(() => planCode(page), { timeout: 10_000, message: 'The completed code block should show all of its code.' }).toBe('console.log("Hello, world!");')
    rmSync(deltaHold, { force: true })
    expect(await modeOn(page, 'conversation-plan-button'), 'Plan mode should stay selected after a planning response completes.').toBe(true)
    expect(await transcriptContains(page, '<proposed_plan>'), 'The plan should be shown automatically without its protocol wrapper.').toBe(false)
    expect(await transcriptContains(page, '</proposed_plan>'), 'The closing protocol wrapper should not be visible.').toBe(false)

    await typeInComposer(page, 'Revise the plan to clarify the persistence step.')
    // A follow-up, not a steer: the plan turn has settled in the window.
    await expect(el(page, 'send-message-button')).toHaveAttribute('title', 'Send message', { timeout: 15_000 })
    await el(page, 'send-message-button').click()
    await expect.poll(() => {
      const history = historyMessages(playhouse, taskID, fixtureEnvironment)
      const userIndex = history.findIndex(message => message.role === 'user' && message.text === 'Revise the plan to clarify the persistence step.')
      const finalIndex = history.map(message => message.role === 'assistant' && message.phase === 'final_answer').lastIndexOf(true)
      const modes = fixtureTurns(executable).map(turn => turn.conversationMode)
      return userIndex >= 0 && finalIndex > userIndex && modes.join(',') === 'plan,plan'
    }, { timeout: 30_000, message: 'A follow-up instruction should complete another plan turn.' }).toBe(true)
    expect(await modeOn(page, 'conversation-plan-button'), 'A follow-up plan should leave Plan mode enabled.').toBe(true)

    await returnToBoard(page)
    await openTask(page, 'Plan mode Markdown')
    await expect(planButton).toBeVisible({ timeout: 10_000 })
    expect(await modeOn(page, 'conversation-plan-button'), 'Reopening the task should preserve its planning mode.').toBe(true)
    const reloadedMessages = historyMessages(playhouse, taskID, fixtureEnvironment)
    expect(reloadedMessages.some(message => message.role === 'assistant' && message.text === markdownReply),
      'The exact Markdown source should persist after reopening the plan conversation.').toBe(true)
    // The store records each outcome nudge Playhouse sends after a turn as sent; this fixture
    // completes it without a reply, so only nudges may follow the latest response.
    const nudgePrefix = 'Playhouse internal outcome nudge:'
    const lastReply = reloadedMessages.map(message => message.role === 'assistant').lastIndexOf(true)
    expect(lastReply).toBeGreaterThanOrEqual(0)
    expect(reloadedMessages.slice(lastReply + 1).filter(message => !(message.role === 'user' && String(message.text ?? '').startsWith(nudgePrefix))).length,
      'The latest response should be last in bridge history, followed only by outcome nudges.').toBe(0)
    expect(reloadedMessages.filter(message => message.role === 'user' && !String(message.text ?? '').startsWith(nudgePrefix)).map(message => message.text),
      'Each sent prompt is stored once, in order.').toEqual(['Plan the task.', 'Revise the plan to clarify the persistence step.'])
    const planDiagnostics = playhouse.diagnostics()
    const planSummary = planDiagnostics.find(event => event.event === 'codex.notification.summary' && event.method === 'item/plan/delta')
    expect(planSummary, 'Plan deltas are summarized at turn completion.').toBeTruthy()
    expect(Number(planSummary!.notificationCount ?? 0)).toBeGreaterThanOrEqual(2)
    expect(Number(planSummary!.payloadBytes ?? 0)).toBeGreaterThan(0)
    expect(planSummary!.flushReason).toBe('turn_completed')
    expect(planDiagnostics.some(event => event.event === 'codex.notification' && event.method === 'item/plan/delta')).toBe(false)
    expect(JSON.stringify(planDiagnostics).includes(JSON.stringify(markdownReply).slice(1, -1)), 'Plan text must not be persisted in diagnostics.').toBe(false)
    await expect.poll(() => transcriptContains(page, 'Implementation plan'), { timeout: 10_000, message: 'The completed plan should appear automatically after reopening.' }).toBe(true)
    expect(await transcriptContains(page, 'Start with the workspace model.') && await transcriptContains(page, 'A separate paragraph confirms readable spacing'),
      'Both paragraphs should render after reopening.').toBe(true)
    expect(await transcriptContains(page, '<proposed_plan>'), 'The reloaded plan should hide its opening protocol wrapper.').toBe(false)
    expect(await transcriptContains(page, '</proposed_plan>'), 'The reloaded plan should hide its closing protocol wrapper.').toBe(false)
    await expect.poll(() => planProse(page), { timeout: 5_000, message: 'The plan should render as one selectable Markdown text view.' }).toBeTruthy()
    const sharedProse = ((await planProse(page)) ?? []).join('\n')
    for (const text of ['Start with the workspace model.', 'A separate paragraph confirms readable spacing', 'Implementation detail 01', 'Second numbered step']) {
      expect(sharedProse.includes(text), `The heading, paragraphs, and list items should share one selectable text: ${text}`).toBe(true)
    }
    expect(sharedProse.includes('console.log'), 'A fenced code block should stay in its own card.').toBe(false)
    // The shared text is taller than the viewport; click a line that is on screen.
    const visibleOrderedItem = orderedItem(page, 'First numbered step')
    await expect(visibleOrderedItem).toBeAttached({ timeout: 5_000 })
    expect(await revealInConversation(page, visibleOrderedItem)).toBe(true)
    await visibleOrderedItem.click()
    await page.keyboard.press('ControlOrMeta+a')
    await clearClipboard(app)
    await page.keyboard.press('ControlOrMeta+c')
    await expect.poll(() => clipboard(app), { timeout: 5_000 }).not.toBe('')
    const copiedPlan = await clipboard(app)
    expect(copiedPlan.includes('Implementation plan'), 'Selecting all should include the plan heading.').toBe(true)
    expect(copiedPlan.includes('Implementation detail 01'), 'Selecting all should include the first list item.').toBe(true)
    expect(copiedPlan.includes('Implementation detail 15'), 'Selecting all should include content from the middle of the plan.').toBe(true)
    expect(copiedPlan.includes('Final verification: confirm the latest message is visible after reopening'), 'Selecting all should include the final plan item.').toBe(true)
    expect(copiedPlan.includes('First numbered step'), 'Selecting all should include the first ordered list item.').toBe(true)
    expect(copiedPlan.includes('Second numbered step'), 'Selecting all should include the second ordered list item.').toBe(true)
    expect(copiedPlan.includes('console.log'), "Selecting all should include the fenced code block's content.").toBe(true)

    const firstOrderedItem = orderedItem(page, 'First numbered step')
    await expect(firstOrderedItem, 'The first ordered list item should render as its own block.').toBeAttached({ timeout: 5_000 })
    const firstOrderedText = (await firstOrderedItem.textContent()) ?? ''
    expect(firstOrderedText.includes('Second numbered step'), 'Ordered list items should stay on separate lines instead of being merged.').toBe(false)
    expect(firstOrderedText.includes('Two numbered steps follow'), 'A list right under a paragraph line should not merge into that paragraph.').toBe(false)
    await expect(orderedItem(page, 'Second numbered step'), 'The second ordered list item should render as its own block.').toBeAttached()

    // A list that starts at 2 after a heading renders as its own numbered items 2-5, keeping its
    // numbers, while a "3. 5 billion" line inside a paragraph stays prose.
    const openQuestionTwo = orderedItem(page, 'Open question two')
    await expect(openQuestionTwo, 'A list starting at 2 should render as an ordered list.').toBeAttached({ timeout: 5_000 })
    await revealInConversation(page, openQuestionTwo)
    for (const [number, word] of [[2, 'two'], [3, 'three'], [4, 'four'], [5, 'five']] as const) {
      const item = orderedItem(page, `Open question ${word}`)
      await expect(item, `Question ${number} should render as its own list item.`).toBeAttached({ timeout: 5_000 })
      const text = (await item.textContent()) ?? ''
      expect(text.startsWith(`${number}. `), `The list should keep its real numbers; label=${text}`).toBe(true)
      expect(text.split('Open question').length, 'Each list item should stay on its own line instead of merging with its neighbors.').toBe(2)
    }
    await expect(orderedItem(page, '5 billion parameters'), "A '3. ' line inside a paragraph must stay prose, not a list item.").toHaveCount(0)
    await attachScreenshot(page, PLAN, 'Ordered list starting at 2 in the plan')

    const codeBlockLanguageLabel = page.locator('[data-testid^="assistant-markdown-code-block-language-"]').first()
    await expect(codeBlockLanguageLabel, 'The fenced code block should render with a visible language label.').toBeAttached({ timeout: 5_000 })
    await expect(codeBlockLanguageLabel, "The fenced code block's declared language should be displayed.").toHaveText('Javascript')
    if (process.platform === 'darwin') {
      const string = page.locator('[data-testid^="assistant-markdown-code-block-"] pre .hl-s').first()
      await expect(string).toContainText('Hello')
      await expect(string).toHaveCSS('color', /rgb\((196, 26, 22|152, 195, 121)\)/)
    }
    const codeBlockCopyButton = page.locator('[data-testid^="assistant-markdown-code-block-copy-"]').first()
    await expect(codeBlockCopyButton, 'The fenced code block should render with a copy button.').toBeAttached({ timeout: 5_000 })
    expect(await revealInConversation(page, codeBlockCopyButton), "The code block's copy button should scroll into view.").toBe(true)
    await clearClipboard(app)
    await codeBlockCopyButton.click()
    await expect.poll(() => clipboard(app), {
      timeout: 5_000, message: 'Copying the code block should place its exact source on the pasteboard, not the Markdown fence or surrounding prose.'
    }).toBe('console.log("Hello, world!");')

    const markdownTable = page.locator('.table-card[data-testid^="assistant-markdown-table-"]').first()
    await expect(markdownTable, 'A Markdown pipe table should render as its own grid block.').toBeAttached({ timeout: 5_000 })
    const tableCell = (suffix: string) => markdownTable.locator(`[data-testid^="assistant-markdown-table-"][data-testid$="-${suffix}"]`).first()
    await expect(tableCell('header-0'), "The table's first column header should render in its own header cell.").toHaveText('Step')
    await expect(tableCell('header-1'), "The table's second column header should render in its own header cell.").toHaveText('Status')
    await expect(tableCell('cell-0-0'), "The table's first data row should render its cells in the matching columns.").toHaveText('Verify fixture')
    await expect(tableCell('cell-0-1'), "The table's first data row should render its cells in the matching columns.").toHaveText('Done')
    await expect(tableCell('cell-1-0'), "The table's second data row should render its cells in the matching columns.").toHaveText('Render table')
    await expect(tableCell('cell-1-1'), "The table's second data row should render its cells in the matching columns.").toHaveText('Pending')
    const longCell = tableCell('cell-2-1')
    expect(((await longCell.textContent()) ?? '').startsWith('This status note is deliberately long'), "The table's long cell should render in its own column.").toBe(true)
    // The cell's content box measured in lines shows it shows every line its text needs, and its
    // text is not clipped (no ellipsis, nothing scrolled out of the cell).
    const longCellLayout = await longCell.evaluate(cell => {
      const style = getComputedStyle(cell)
      const fontSize = parseFloat(style.fontSize)
      const lineHeight = style.lineHeight === 'normal' ? fontSize * 1.2 : parseFloat(style.lineHeight)
      const content = cell.clientHeight - parseFloat(style.paddingTop) - parseFloat(style.paddingBottom)
      return { lines: content / lineHeight, clipped: cell.scrollHeight > cell.clientHeight + 1 || style.textOverflow === 'ellipsis' || style.whiteSpace === 'nowrap' }
    })
    expect(longCellLayout.lines, "The long cell's text should need several lines at the rendered column width.").toBeGreaterThan(2.5)
    expect(longCellLayout.clipped, 'A long table cell should wrap onto every line its text needs instead of being cut off with an ellipsis.').toBe(false)
    expect(await transcriptContains(page, '| Verify fixture |'), "The table's raw pipe source should not be shown as text.").toBe(false)
    expect(await transcriptContains(page, '| --- |'), "The table's raw separator row should not be shown as text.").toBe(false)
    await attachScreenshot(page, PLAN, 'Markdown table renders as a bordered grid')

    // A cell's text is selectable: double-clicking its first word selects it for copying.
    const selectableCell = tableCell('cell-0-0')
    expect(await revealInConversation(page, selectableCell), "The table cell should scroll clear of the transcript's top bar.").toBe(true)
    await clearClipboard(app)
    const cellBox = (await selectableCell.boundingBox())!
    await page.mouse.dblclick(cellBox.x + cellBox.width * 0.05 + 2, cellBox.y + cellBox.height / 2)
    await page.keyboard.press('ControlOrMeta+c')
    await expect.poll(async () => (await clipboard(app)).trim(), {
      timeout: 5_000, message: "Double-clicking a table cell's first word and copying should place that word on the pasteboard."
    }).toBe('Verify')
    expect(reloadedMessages.some(message => message.role === 'assistant' && String(message.text ?? '').includes('| Verify fixture | Done |')),
      'The cell it came from appears unchanged in the raw table source.').toBe(true)
    await attachElementScreenshot(markdownTable, PLAN, 'Markdown table cell word selected')

    // After the table, a quote renders as its own block without its marker, and a rule as a rule.
    const quote = page.locator('[data-testid^="assistant-markdown-quote-"]').first()
    await expect(quote, 'A > quote should render as its own quote block.').toBeAttached({ timeout: 5_000 })
    await expect(quote, 'The quote shows its text without the > marker.').toHaveText('A quoted note: keep the fixture deterministic.')
    if (process.platform === 'darwin') {
      await expect(quote).toHaveCSS('line-height', '22px')
      const opacity = await quote.evaluate(node => {
        const context = document.createElement('canvas').getContext('2d')!
        context.fillStyle = getComputedStyle(node, '::before').backgroundColor
        context.fillRect(0, 0, 1, 1)
        return context.getImageData(0, 0, 1, 1).data[3]
      })
      expect(opacity).toBeGreaterThan(30)
      expect(opacity).toBeLessThan(80)
    }
    const rule = page.locator('[data-testid^="assistant-markdown-rule-"]').first()
    await expect(rule, 'A --- line between blocks should render as a rule.').toBeAttached({ timeout: 5_000 })
    expect(await transcriptContains(page, '> A quoted note'), "The quote's raw marker should not be shown as text.").toBe(false)
    expect(await transcriptContains(page, '---'), "The rule's raw dashes should not be shown as text.").toBe(false)
    expect(await revealInConversation(page, quote), 'The rendered quote should be visible for the screenshot.').toBe(true)
    await attachScreenshot(page, PLAN, 'Markdown quote and rule in the plan')
    await attachElementScreenshot(page.locator('[data-testid^="assistant-message-"]').filter({ has: quote }).first(), PLAN, 'Markdown quote bar in the transcript')

    // The reply's last block is the closing paragraph after the table.
    const latestParagraph = page.locator('[data-testid^="assistant-markdown-paragraph-"]').filter({ hasText: '5 billion parameters' }).first()
    // A reopened conversation opens at its newest question, not its end, so the paragraph is scrolled to.
    expect(await scrollTranscriptUntilExists(page, latestParagraph), "The reply's closing paragraph should be reachable below the table.").toBe(true)
    await expect(startImplementing, 'Plan mode should offer a dedicated implementation handoff.').toBeVisible({ timeout: 5_000 })
    await expect(el(page, 'message-composer'), 'The handoff should be available while the composer is empty.').toHaveText('')
    await expect(startImplementing, 'Start Implementing should not require draft text.').toBeEnabled()
    await expect(el(page, 'start-implementing-unavailable-reason'), 'A task with a working folder shows no missing-repository warning.').toHaveCount(0)
    await startImplementing.click()
    await expect(planButton, 'Starting implementation should switch the composer to Code mode (Plan off).').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await expect.poll(() => {
      const history = historyMessages(playhouse, taskID, fixtureEnvironment)
      const userIndex = history.findIndex(message => message.role === 'user' && message.text === 'Start implementing the plan.')
      const finalIndex = history.map(message => message.role === 'assistant' && message.phase === 'final_answer').lastIndexOf(true)
      const modes = fixtureTurns(executable).map(turn => turn.conversationMode)
      return userIndex >= 0 && finalIndex > userIndex && modes.join(',') === 'plan,plan,default'
    }, { timeout: 30_000, message: 'The handoff should start an implementation turn with the plan context.' }).toBe(true)
    await attachScreenshot(page, PLAN, 'Plan mode stays active until implementation starts')
  } finally {
    for (let stage = 1; stage <= 4; stage++) releaseDelta(stage)
    rmSync(deltaHold, { force: true })
  }
})

const HANDOFF = 'test_start_implementing_sends_composer_draft'

// case-contract: test_start_implementing_sends_composer_draft | With a plan in a task that has a working folder, a draft typed in the composer goes with Start Implementing: the click switches to Code mode and starts an implementation turn whose message is "Start implementing the plan." followed by a blank line and the draft, the draft leaves the composer, and the transcript shows the sent draft. CLI/XPC history keeps that exact message after the plan turn, and the provider's turn log records it in a Code-mode turn after the Plan-mode turn. Playhouse composes the handoff before the shared send that both providers take, so one representative provider (Codex) covers the case.
test('test_start_implementing_sends_composer_draft', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('plan-handoff-markdown')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Plan handoff with draft', { roots: [playhouse.repository('primary')] })
  const conversationMessages = () => historyMessages(playhouse, taskID)
  await openTask(page, 'Plan handoff with draft')

  await setPlanMode(page, true)
  const composer = el(page, 'message-composer')
  await typeInComposer(page, 'Plan the task.')
  await el(page, 'send-message-button').click()
  const startImplementing = el(page, 'start-implementing-button')
  await expect(startImplementing, 'The finished plan offers Start Implementing.').toBeEnabled({ timeout: 30_000 })
  await expect.poll(() => conversationMessages().some(message => message.role === 'assistant' && message.phase === 'final_answer'), {
    timeout: 30_000, message: 'The plan turn completes.'
  }).toBe(true)
  expect(fixtureTurns(executable).map(turn => turn.conversationMode).filter(Boolean), 'The plan turn ran in Plan mode.').toEqual(['plan'])

  const instructions = 'Skip the persistence step for now.'
  const handoff = `Start implementing the plan.\n\n${instructions}`
  await replaceComposerText(page, instructions)
  await expect(composer, 'The draft is in the composer before the handoff.').toHaveText(instructions, { timeout: 5_000 })
  expect(await modeOn(page, 'conversation-plan-button'), 'Plan mode is still on before the handoff.').toBe(true)
  await attachScreenshot(page, HANDOFF, 'Draft typed before Start Implementing')
  await attachElementScreenshot(el(page, 'chat-composer'), HANDOFF, 'Draft beside Start Implementing')

  await startImplementing.click()
  await expect(el(page, 'conversation-plan-button'), 'Starting implementation switches the composer to Code mode (Plan off).')
    .toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
  await expect(composer, 'The draft leaves the composer with the handoff.').toHaveText('', { timeout: 5_000 })
  await expect.poll(() => {
    // The fixture reuses one user item ID per thread, so the handoff's user item replaces the
    // plan's in history; the fixture's own turn log below records their order.
    const history = conversationMessages()
    const handoffIndex = history.findIndex(message => message.role === 'user' && message.text === handoff)
    const finalIndex = history.map(message => message.role === 'assistant' && message.phase === 'final_answer').lastIndexOf(true)
    return handoffIndex >= 0 && finalIndex > handoffIndex
  }, { timeout: 30_000, message: 'The handoff and the draft go out as one message that starts an implementation turn.' }).toBe(true)
  await expect.poll(() => fixtureTurns(executable).map(turn => turn.conversationMode).filter(Boolean), {
    timeout: 30_000, message: 'The handoff turn runs in Code mode after the plan turn.'
  }).toEqual(['plan', 'default'])
  const turns = fixtureTurns(executable)
  expect(String(turns[turns.length - 1]?.userMessage ?? '').includes(handoff), 'The provider receives the draft with the handoff.').toBe(true)
  // The sent message sits above the long final answer and the outcome nudge, so the lazy
  // transcript renders it only once it is scrolled near the viewport.
  expect(await scrollTranscriptUntilExists(page, userMessageContaining(page, instructions)), 'The transcript shows the draft in the sent message.').toBe(true)
  await attachScreenshot(page, HANDOFF, 'Start Implementing sent the draft in Code mode')
})

// MARK: Models and modes

const MODES = 'test_conversation_mode_rejects_unknown_mode_without_starting_a_turn'

// case-contract: test_conversation_mode_rejects_unknown_mode_without_starting_a_turn | The composer keeps the committed model and effort stable while the picker is open, then updates when it is dismissed. Its popover lists provider models and includes an accessible discrete effort slider with Low, Medium, High, and Extra High choices, constrained by model-reported effort support when available; the visible opaque white knob has no focus border, the 6-point track is visibly thick, and the slider responds to dragging and keyboard arrows. A saved selection belongs to its conversation, persists through fresh CLI/XPC reads and reopening, and stays isolated between providers; legacy per-conversation selections remain available, while a provider-wide preference supplies the default for conversations without a selection. Effort persists per conversation, and a picker opened before the saved effort loads follows it, so closing it untouched saves nothing else. Malformed model IDs and unsupported efforts are rejected without replacing prior choices. The UI opens a second conversation, changes its model independently, and restores the first conversation's selection; unsupported modes and malformed model IDs are rejected before creating history.
test('test_conversation_mode_rejects_unknown_mode_without_starting_a_turn', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Conversation modes', { roots: [playhouse.repository('primary')] })
  const availableModels: Record<string, any>[] = playhouse.cli('conversation', 'models', taskID).models
  expect(availableModels.length).toBeGreaterThan(0)
  const migratedModelID: string = availableModels[0].id
  const legacyModelHex = Buffer.from(JSON.stringify({ codex: migratedModelID })).toString('hex')
  sqlite(playhouse, 'Playhouse-v3.sqlite', `UPDATE board_tasks SET conversationModelIDsData = X'${legacyModelHex}' WHERE title = 'Conversation modes'`)
  expect(playhouse.cli('conversation', 'model', taskID).modelID, 'The first bridge read should preserve the legacy model for this conversation.').toBe(migratedModelID)

  await openTask(page, 'Conversation modes')
  const modelPicker = el(page, 'model-picker-menu')
  await expect(modelPicker, 'The composer should expose a model returned by Codex.').toBeVisible({ timeout: 5_000 })
  const label = async () => (await modelPicker.getAttribute('aria-label')) ?? ''
  expect(await label(), 'The selected model effort should default to Medium.').toContain('effort: Medium')
  const displayedModelValue = async () => {
    const raw = (await modelPicker.getAttribute('data-accessibility-value')) ?? await label()
    return (raw.split(', effort:')[0] ?? raw).replace('Model: ', '').trim()
  }
  const sameModel = (displayed: string, model: Record<string, any>) =>
    displayed.toLowerCase() === String(model.name ?? '').toLowerCase() || displayed.toLowerCase() === String(model.id ?? '').toLowerCase()
  const available = await expect.poll(async () => {
    const displayed = await displayedModelValue()
    return availableModels.some(model => sameModel(displayed, model))
  }, { timeout: 10_000 }).toBe(true).then(() => true, () => false)
  const shown = await displayedModelValue()
  let selectedModel = availableModels.find(model => sameModel(shown, model))
  if (!selectedModel) {
    expect(!available && shown === 'GPT-6 Luna', `The composer should show a Codex model or its offline fallback; selected='${shown}'.`).toBe(true)
    selectedModel = { name: 'GPT-6 Luna', id: 'gpt-6-luna' }
  }
  const selectedModelName: string = selectedModel.name
  const selectedModelID: string = selectedModel.id
  expect(selectedModelID, 'The visible picker should restore the legacy model saved on this conversation.').toBe(migratedModelID)
  const alternateModel = availableModels.find(model => model.id !== selectedModelID)
  expect(alternateModel, 'The Codex fixture should expose multiple models.').toBeTruthy()
  const alternateID: string = alternateModel!.id
  const alternateName: string = alternateModel!.name ?? alternateID

  /** chooseModelOption: the option is clicked and reports itself selected. */
  const chooseModelOption = async (id: string) => {
    const option = el(page, `model-option-${id}`)
    await expect(option, `The model popover lists model-option-${id}.`).toBeVisible({ timeout: 5_000 })
    await option.click()
    await expect(option, `The click checks model-option-${id}, not a row beside it.`).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
  }
  const effortSlider = el(page, 'model-effort-slider')
  const knob = effortSlider.locator('[role="slider"]')
  const effortTitle = () => knob.getAttribute('aria-valuetext')
  const selectedEffort = () => el(page, 'selected-model-effort').textContent()
  const clickSlider = async (fraction: number) => {
    const box = (await effortSlider.boundingBox())!
    await page.mouse.click(box.x + box.width * fraction, box.y + box.height / 2)
  }
  const expectEffort = (title: string, message: string, committed?: string) => expect.poll(async () =>
    (await selectedEffort()) === title && (await effortTitle()) === title && (committed === undefined || (await label()).includes(`effort: ${committed}`)),
  { timeout: 5_000, message }).toBe(true)
  const savedEffort = () => playhouse.cli('conversation', 'effort', taskID).effort

  await modelPicker.click()
  await chooseModelOption(alternateID)
  expect(sameModel(await displayedModelValue(), selectedModel), 'The composer model label should stay committed while the picker is open.').toBe(true)
  await modelPicker.click()
  await expect.poll(async () => sameModel(await displayedModelValue(), alternateModel!), {
    timeout: 5_000, message: 'Choosing a model should update the composer selection.'
  }).toBe(true)
  await attachElementScreenshot(modelPicker, MODES, 'The conversation model picker shows its committed selection')
  const limitedModel = availableModels.find(model => model.id === 'gpt-6-mini')
  expect(limitedModel?.supportedEfforts).toEqual(['low', 'medium'])

  await modelPicker.click()
  await expect(effortSlider, 'The model popover should expose an effort slider.').toBeVisible({ timeout: 5_000 })
  await expect(knob).toHaveAttribute('aria-label', 'Model effort')
  expect(await effortTitle(), 'The slider should expose its selected effort accessibly.').toBe('Medium')
  const resting = decodePNG(await effortSlider.screenshot({ scale: 'css', animations: 'disabled' }))
  const knobPixel = pixelAt(resting, 0.34, 0.5)
  expect(knobPixel.every(channel => Math.abs(channel - 255) <= 30), `The visible knob is opaque white: ${knobPixel}`).toBe(true)
  // assertTrackThickness: the 6-point accent track fills enough of the slider's rows at 10% across.
  let accentRows = 0
  const x = Math.floor(resting.width * 0.1)
  for (let y = 0; y < resting.height; y++) {
    const [r, , b] = pixel(resting, x, y)
    if (b / 255 > 0.55 && b > r * 1.2) accentRows++
  }
  expect(accentRows / resting.height, 'The 6-point effort track should remain visibly thicker than the previous 4-point track.').toBeGreaterThanOrEqual(0.23)
  await clickSlider(0.34)
  // assertNoBlueFocusOutline: no blue along the slider's top and bottom edges once it has focus.
  const focused = decodePNG(await effortSlider.screenshot({ scale: 'css', animations: 'disabled' }))
  let bluePixels = 0
  for (let step = 1; step <= 9; step++) {
    for (const normalizedY of [0.04, 0.96]) {
      const [r, , b] = pixelAt(focused, step / 10, normalizedY)
      if (b / 255 > 0.55 && b > r * 1.4) bluePixels++
    }
  }
  expect(bluePixels, 'The focused effort slider should not draw a blue focus border.').toBe(0)
  // Inset from the frame's edges, which land outside the control.
  for (const [position, title] of [[0.05, 'Low'], [1 / 3, 'Medium'], [2 / 3, 'High'], [0.95, 'Extra High']] as const) {
    await clickSlider(position)
    await expectEffort(title, `Selecting ${title} should update the visible effort and slider value.`, 'Medium')
  }
  await clickSlider(0.02)
  await expectEffort('Low', 'Clicking the start of the visible effort track should select Low.')
  await clickSlider(2 / 3)
  await expectEffort('High', 'Clicking two-thirds along the visible effort track should select High.')
  const sliderBox = (await effortSlider.boundingBox())!
  await page.mouse.move(sliderBox.x + sliderBox.width * 0.34, sliderBox.y + sliderBox.height / 2)
  await page.mouse.down()
  await page.mouse.move(sliderBox.x + sliderBox.width * 0.67, sliderBox.y + sliderBox.height / 2, { steps: 8 })
  await page.mouse.up()
  await expectEffort('High', 'Dragging the visible knob should move the effort selection.')
  await page.keyboard.press('ArrowRight')
  await expectEffort('Extra High', 'The right arrow key should step the visible effort slider to Extra High.')
  expect(await label(), 'The composer effort should stay committed while the picker is open.').toContain('effort: Medium')
  expect(savedEffort(), 'Effort changes should not persist before the picker is dismissed.').toBe('medium')
  await page.keyboard.press('Escape')
  await expect(effortSlider, 'Escape should dismiss the model popover.').toBeHidden({ timeout: 5_000 })
  await expect.poll(label, { timeout: 5_000, message: 'Dismissing the picker should apply the staged effort.' }).toContain('effort: Extra High')
  await expect.poll(savedEffort, { timeout: 5_000, message: 'Effort changes should persist after the picker is dismissed.' }).toBe('xhigh')

  await modelPicker.click()
  await chooseModelOption('gpt-6-mini')
  expect((await label()).includes(alternateName) && (await label()).includes('effort: Extra High'),
    'The composer should retain its committed model and effort while a restricted model is being previewed.').toBe(true)
  expect(await selectedEffort(), "The staged selection should clamp to the model's supported effort.").toBe('Medium')
  await modelPicker.click()
  await expect.poll(async () => (await label()).includes('GPT-6 Mini') && (await label()).includes('effort: Medium'), {
    timeout: 5_000, message: 'Dismissing after changing to a restricted model should apply its clamped effort.'
  }).toBe(true)
  await expect.poll(savedEffort, { timeout: 5_000, message: 'The clamped effort should persist after the picker is dismissed.' }).toBe('medium')
  await modelPicker.click()
  await expect(effortSlider).toBeVisible({ timeout: 5_000 })
  await clickSlider(0.95)
  await expectEffort('Medium', 'The restricted slider must not select an unsupported High effort.', 'Medium')
  await chooseModelOption(selectedModelID)
  expect(await label(), 'The model label should remain committed until picker dismissal.').toContain('GPT-6 Mini')
  await modelPicker.click()
  await expect.poll(label, { timeout: 5_000 }).toContain(selectedModelName)
  await modelPicker.click()
  await expect(effortSlider).toBeVisible({ timeout: 5_000 })
  await clickSlider(2 / 3)
  await expect.poll(async () => (await selectedEffort()) === 'High' && (await label()).includes('effort: Medium'), { timeout: 5_000 }).toBe(true)
  await modelPicker.click()
  await expect.poll(label, { timeout: 5_000 }).toContain('effort: High')
  await expect.poll(savedEffort, { timeout: 5_000, message: 'The selected effort should persist through a fresh CLI/XPC request.' }).toBe('high')

  await returnToBoard(page)
  await openTask(page, 'Conversation modes')
  await expect(modelPicker).toBeVisible({ timeout: 5_000 })
  await modelPicker.click()
  await expect.poll(selectedEffort, { timeout: 5_000, message: 'Reopening the task should restore its effort selection.' }).toBe('High')
  await modelPicker.click()
  await expect(effortSlider).toBeHidden({ timeout: 5_000 })

  // Opened as soon as it mounts, before the saved effort is read, the picker still follows it, so closing doesn't save the default.
  await returnToBoard(page)
  await page.evaluate(() => {
    const observer = new MutationObserver(() => {
      const picker = document.querySelector<HTMLElement>('[data-testid="model-picker-menu"]')
      if (picker) { observer.disconnect(); picker.click() }
    })
    observer.observe(document.body, { childList: true, subtree: true })
  })
  await openTask(page, 'Conversation modes')
  await expect.poll(selectedEffort, { timeout: 5_000, message: 'A picker opened before the saved effort loads should follow it.' }).toBe('High')
  await modelPicker.click()
  await expect(effortSlider).toBeHidden({ timeout: 5_000 })
  await expect.poll(label, { timeout: 5_000 }).toContain('effort: High')
  expect(savedEffort(), 'Closing an untouched picker should keep the saved effort.').toBe('high')
  await modelPicker.click()
  await chooseModelOption(alternateID)
  await modelPicker.click()
  await expect.poll(label, { timeout: 5_000 }).toContain(alternateName)
  await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, {
    timeout: 5_000, message: 'The committed model should persist through a fresh CLI/XPC request.'
  }).toBe(alternateID)
  await returnToBoard(page)
  await openTask(page, 'Conversation modes')
  await expect(modelPicker).toBeVisible({ timeout: 5_000 })
  await expect.poll(label, { timeout: 5_000, message: 'Reopening the task should restore the last selected model.' }).toContain(alternateName)

  const globalModelTaskID = playhouse.createTaskFixture('Global model selection', { roots: [playhouse.repository('primary')] })
  await returnToBoard(page)
  await openTask(page, 'Global model selection')
  await expect(modelPicker).toBeVisible({ timeout: 5_000 })
  await expect.poll(label, { timeout: 5_000, message: "A conversation without its own choice should start with the provider's remembered default." }).toContain(alternateName)
  await modelPicker.click()
  await chooseModelOption(selectedModelID)
  await modelPicker.click()
  await expect.poll(label, { timeout: 5_000 }).toContain(selectedModelName)
  await attachElementScreenshot(modelPicker, MODES, 'The second conversation shows its own model selection')
  await expect.poll(() => playhouse.cli('conversation', 'model', globalModelTaskID).modelID, {
    timeout: 10_000, message: 'The second conversation should persist its own model choice.'
  }).toBe(selectedModelID)
  await returnToBoard(page)
  await openTask(page, 'Conversation modes')
  await expect(modelPicker).toBeVisible({ timeout: 5_000 })
  await expect.poll(label, { timeout: 5_000, message: "Reopening the first conversation should restore its independent model choice." }).toContain(alternateName)
  await attachElementScreenshot(modelPicker, MODES, "Reopening restores the first conversation's model")

  await setPlanMode(page, true)
  const composer = el(page, 'message-composer')
  await typeInComposer(page, '/plan')
  await expect(el(page, 'slash-command-plan'), 'Typing /plan offers the command.').toBeVisible({ timeout: 5_000 })
  await page.keyboard.press('Enter')
  await expect(composer, 'Choosing /plan removes the typed command.').toHaveText('', { timeout: 5_000 })
  expect(await modeOn(page, 'conversation-plan-button'), 'Choosing /plan should switch modes without sending a message.').toBe(true)

  const rejected = playhouse.cliFailure('conversation', 'send', taskID, '--message', 'Hello', '--mode', 'unsupported')
  expect(rejected.status).toBe(2)
  expect(rejected.code).toBe('invalid_argument')
  const history = playhouse.cli('conversation', 'history', taskID)
  expect((history.messages ?? []).length).toBe(0)
  expect((history.activities ?? []).length).toBe(0)
  await attachScreenshot(page, MODES, 'Plan mode is visible in the conversation composer')
})

