import { writeFileSync } from 'node:fs'
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import type { Locator } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { openCatalog, selectAtom } from './support/catalog'
import { decodePNG, pixelAt, type Bitmap } from './support/pixels'
import { expect, test } from './support/playhouse'
import { pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'

/**
 * The Image atom (PlayhouseUITests+Cases31): an installed page plugin's pictures from a loopback
 * http server and the plugin's folder, loaded once by Electron main and cached by the window, and
 * the Plugin Catalog's Image page. No provider takes part.
 */

/** PluginFetchServer.avatarPNG: a 16 by 8 PNG, its left half red and its right half blue. */
const avatarPNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAIAAAB/FOjAAAAAGElEQVR42mN46uGLFdkl38WKGEY10EIDAHRHvgHbOOZdAAAAAElFTkSuQmCC', 'base64')

const listen = (server: Server) => new Promise<number>((resolve, reject) => {
  server.once('error', reject)
  server.listen(0, '127.0.0.1', () => resolve((server.address() as AddressInfo).port))
})

/** The picture server (PluginFetchServer's avatar routes), both marked no-store, counting requests. */
async function startPictureServer() {
  const counts = new Map<string, number>()
  const server = createServer((request, response) => {
    const path = request.url ?? '/'
    counts.set(path, (counts.get(path) ?? 0) + 1)
    if (path === '/avatar.png') response.writeHead(200, { 'Content-Type': 'image/png', 'Cache-Control': 'no-store', Connection: 'close' }).end(avatarPNG)
    else if (path === '/not-an-image.png') response.writeHead(200, { 'Content-Type': 'image/png', 'Cache-Control': 'no-store', Connection: 'close' }).end('not a picture')
    else response.writeHead(404, { Connection: 'close' }).end()
  })
  const port = await listen(server)
  const probe = createServer()
  const closedPort = await listen(probe)
  await new Promise<void>(resolve => probe.close(() => resolve()))
  return {
    base: `http://127.0.0.1:${port}`, closed: `http://127.0.0.1:${closedPort}`, requests: (path: string) => counts.get(path) ?? 0,
    close: () => new Promise<void>(resolve => { server.closeAllConnections(); server.close(() => resolve()) })
  }
}

const imageSource = `function Avatars() {
  var copies = React.useState(1);
  var avatars = [];
  for (var index = 1; index <= copies[0]; index++) {
    avatars.push(h(Image, { key: index, url: BASE + "/avatar.png", size: 48, circle: true, label: "Avatar " + index, testID: "image-remote-" + index }));
  }
  return h(Stack, { spacing: 12, align: "leading", group: true, testID: "image-plugin" },
    h(Stack, { axis: "h", spacing: 12 }, avatars),
    h(Button, { style: "bordered", testID: "image-add-copy", onPress: function () { copies[1](copies[0] + 1); } }, h(Text, null, "Add a copy")),
    h(Text, { size: 11, testID: "image-copies" }, "Copies: ", String(copies[0])),
    h(Image, { url: FILE, width: 64, height: 32, cornerRadius: 8, label: "Picture from disk", testID: "image-file" }),
    h(Image, { url: BASE + "/avatar.png", size: 24, testID: "image-decorative" }),
    h(Stack, { axis: "h", spacing: 12 },
      h(Image, { url: BASE + "/not-an-image.png", size: 48, placeholder: "person.crop.circle", label: "Not a picture", testID: "image-broken" }),
      h(Image, { url: CLOSED + "/avatar.png", size: 48, placeholder: "person.crop.circle", label: "Unreachable picture", testID: "image-refused" })));
}
Playhouse.render(h(Avatars));
`

const red = [229, 72, 77], blue = [62, 99, 221]
const capture = async (locator: Locator) => decodePNG(await locator.screenshot({ scale: 'css', animations: 'disabled' }))
const nearIn = (bitmap: Bitmap, x: number, y: number, expected: number[]) => pixelAt(bitmap, x, y).every((channel, index) => Math.abs(channel - expected[index]) <= 30)
const near = async (locator: Locator, x: number, y: number, expected: number[]) => nearIn(await capture(locator), x, y, expected)
async function showsPicture(locator: Locator) {
  if (!await locator.isVisible()) return false
  const bitmap = await capture(locator)
  return nearIn(bitmap, 0.3, 0.5, red) && nearIn(bitmap, 0.7, 0.5, blue)
}
async function showsNoPicture(locator: Locator) {
  const bitmap = await capture(locator)
  return [0.3, 0.5, 0.7].every(x => !nearIn(bitmap, x, 0.5, red) && !nearIn(bitmap, x, 0.5, blue))
}
/** The placeholder symbol: a share of the middle's pixels clearly darker or lighter than the faint fill above it. */
async function drawsSymbol(locator: Locator) {
  const bitmap = await capture(locator)
  const luminance = (x: number, y: number) => { const [r, g, b] = pixelAt(bitmap, x / bitmap.width, y / bitmap.height); return (0.3 * r + 0.59 * g + 0.11 * b) / 255 }
  const fill = luminance(Math.floor(bitmap.width / 2), Math.floor(bitmap.height / 8))
  let marked = 0, total = 0
  for (let y = Math.floor(bitmap.height / 4); y < bitmap.height * 3 / 4; y += 2) {
    for (let x = Math.floor(bitmap.width / 4); x < bitmap.width * 3 / 4; x += 2) {
      total++
      if (Math.abs(luminance(x, y) - fill) > 0.15) marked++
    }
  }
  return total > 0 && marked / total > 0.03
}
const box = async (locator: Locator) => (await locator.boundingBox())!
const sleep = (milliseconds: number) => new Promise(resolve => setTimeout(resolve, milliseconds))

const CASE = 'test_plugin_image_atom_loads_caches_and_falls_back'
// case-contract: test_plugin_image_atom_loads_caches_and_falls_back | An Image atom shows a picture its window loads natively from its url. An installed page plugin's circular 48-point Image of a PNG served over http from 127.0.0.1 draws the picture's red and blue halves clipped to a circle and is one accessibility element with its label, a 64 by 32 file:// Image draws the same PNG from the plugin's folder with its corners rounded, an unlabeled Image of the same URL is decorative (hidden from accessibility), and an Image whose URL answers with something that isn't a picture, or whose server refuses the connection, draws its placeholder symbol instead, with no plugin error. The window loads the served picture once: the copies mounted together share one request, and a second copy mounted by a re-render (the readout reads Copies: 2) and the page closed and opened again draw it with no further request to the server, which marks it no-store; the failed URL isn't asked for again at once either. The Plugin Catalog's Image page draws a data:image picture filled (covering its 64-point square, cropped), fitted (letterboxed inside it), clipped to a circle and with rounded corners, shows the failing URL's placeholder symbol, and keeps its unlabeled Image out of accessibility. `plugin render` reports the plugin's Image nodes and their props (url, size, width and height, circle, cornerRadius, contentMode, placeholder, label) without loading any picture, the added copy is one commit that creates one Image and changes the readout, and the catalog page renders without errors. An Image url that isn't an absolute https, http, file or data:image URL (ftp, a relative path, a data URL of text, an https URL with no host), a missing url, a mistyped size, circle or contentMode, a child, or an event is reported in errors with exit 1, naming the prop and what is wrong.
test('test_plugin_image_atom_loads_caches_and_falls_back', async ({ playhouse }) => {
  const server = await startPictureServer()
  try {
    const folder = writeInstalledPlugin(playhouse, 'avatars', undefined, { placement: 'mainSidebar', presentation: 'page', name: 'Avatars', icon: 'person.2' })
    const picture = join(folder, 'avatar.png')
    writeFileSync(picture, avatarPNG)
    writeFileSync(join(folder, 'index.js'), `var BASE = "${server.base}";\nvar CLOSED = "${server.closed}";\nvar FILE = "${pathToFileURL(picture).href}";\n${imageSource}`)
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    const plugins = refreshPlugins(playhouse)
    expect(plugins.filter(plugin => plugin.builtIn !== true).map(plugin => plugin.valid), `A plugin of Images is valid: ${JSON.stringify(plugins)}`).toEqual([true])

    const entry = page.getByTestId('plugin-entry-avatars')
    await expect(entry).toBeVisible({ timeout: 15_000 })
    await entry.click()
    let surface = page.getByTestId('plugin-surface-avatars')
    await expect(surface, 'The Avatars plugin opens.').toBeVisible({ timeout: 10_000 })
    const avatar = surface.getByTestId('image-remote-1')
    await expect(avatar, 'A labeled Image is one accessibility element.').toBeVisible({ timeout: 10_000 })
    await expect(avatar).toHaveAttribute('role', 'img')
    await expect(avatar).toHaveAttribute('aria-label', 'Avatar 1')
    await expect.poll(async () => { const frame = await box(avatar); return [Math.round(frame.width), Math.round(frame.height)] }).toEqual([48, 48])
    await expect.poll(() => showsPicture(avatar), { timeout: 15_000, message: 'The window loads the served PNG over http.' }).toBe(true)
    expect(await near(avatar, 0.06, 0.06, red) || await near(avatar, 0.94, 0.06, blue), 'circle clips the picture\'s corners.').toBe(false)
    expect(server.requests('/avatar.png'), 'The served picture is requested once.').toBe(1)

    const onDisk = surface.getByTestId('image-file')
    await expect(onDisk).toBeVisible({ timeout: 10_000 })
    const diskFrame = await box(onDisk)
    expect(Math.abs(diskFrame.width - 64)).toBeLessThanOrEqual(1)
    expect(Math.abs(diskFrame.height - 32)).toBeLessThanOrEqual(1)
    await expect.poll(() => showsPicture(onDisk), { timeout: 10_000, message: "A file:// Image draws the PNG from the plugin's folder." }).toBe(true)
    expect(await near(onDisk, 0.01, 0.02, red), "cornerRadius rounds the picture's corners.").toBe(false)
    await expect(surface.getByTestId('image-decorative'), 'An Image without a label is decorative: hidden from accessibility.').toHaveAttribute('aria-hidden', 'true')
    await expect(surface.getByRole('img', { name: /Avatar|Picture|picture/ })).toHaveCount(4)

    const broken = surface.getByTestId('image-broken'), refused = surface.getByTestId('image-refused')
    await expect(broken, "The Images that can't load are still shown.").toBeVisible({ timeout: 10_000 })
    await expect(refused).toBeVisible()
    await expect.poll(() => server.requests('/not-an-image.png'), { timeout: 10_000, message: "The window asked for the URL that isn't a picture." }).toBe(1)
    await expect(broken).toHaveAttribute('data-state', 'failed', { timeout: 10_000 })
    await expect(refused).toHaveAttribute('data-state', 'failed', { timeout: 10_000 })
    await sleep(2_000)
    expect(await showsNoPicture(broken) && await showsNoPicture(refused), "A response that isn't a picture, and a refused connection, leave the placeholder.").toBe(true)
    expect(await drawsSymbol(broken) && await drawsSymbol(refused), 'The failed Images draw their placeholder symbol.').toBe(true)
    await expect(page.getByTestId('plugin-error'), 'A failed load is not a plugin error.').toHaveCount(0)
    await expect(page.getByTestId('plugin-node-error'), 'A failed load is not a node error.').toHaveCount(0)
    await expect(page.getByTestId('kanban-header')).toBeHidden()
    await expect.poll(() => page.evaluate(() => {
      const title = document.querySelector('[data-testid="window-title-bar"]')!
      const sheet = document.querySelector('.board [data-atom="Page"] .clip.presented')!
      return sheet.getBoundingClientRect().top - title.getBoundingClientRect().bottom
    })).toBe(0)
    await attachScreenshot(page, CASE, 'Image atoms: an http avatar clipped to a circle, a file picture and two placeholders')
    await attachElementScreenshot(surface.getByTestId('image-plugin'), CASE, 'Image atoms close up: avatar, file picture and placeholders')

    await surface.getByTestId('image-add-copy').click()
    const copy = surface.getByTestId('image-remote-2')
    await expect(copy, 'The re-render mounts a second copy.').toBeVisible({ timeout: 10_000 })
    expect(await pluginText(surface.getByTestId('image-copies'))).toBe('Copies: 2')
    await expect.poll(() => showsPicture(copy), { timeout: 10_000, message: 'The copy draws the cached picture.' }).toBe(true)
    expect(await showsPicture(avatar), 'The first copy keeps its picture through the re-render.').toBe(true)
    expect(server.requests('/avatar.png'), 'Neither the re-render nor the new copy loads the picture again.').toBe(1)
    await attachScreenshot(page, CASE, 'Image atoms after a second copy of the avatar mounted from the cache')
    await attachElementScreenshot(surface.getByTestId('image-plugin'), CASE, 'Image atoms close up: two copies of the cached avatar')

    await page.getByTestId('plugin-surface-close').click()
    await expect(surface, 'The page closes.').toBeHidden({ timeout: 10_000 })
    await entry.click()
    surface = page.getByTestId('plugin-surface-avatars')
    await expect(surface, 'The page opens again.').toBeVisible({ timeout: 10_000 })
    const reopened = surface.getByTestId('image-remote-1')
    await expect(reopened).toBeVisible({ timeout: 10_000 })
    await expect.poll(() => showsPicture(reopened), { timeout: 10_000, message: 'The reopened page draws the picture.' }).toBe(true)
    expect(server.requests('/avatar.png'), 'Reopening the page loads nothing again; the server marked it no-store, so the memory cache answered.').toBe(1)
    await sleep(2_000)
    expect(server.requests('/not-an-image.png'), "A failed load is remembered, so reopening doesn't ask again at once.").toBe(1)

    const catalog = await openCatalog(app)
    await selectAtom(catalog, 'Image')
    const [filled, fitted, round] = ['image-fill', 'image-fit', 'image-circle'].map(id => catalog.getByTestId(id))
    await expect(filled, "The catalog's Image page shows its Images.").toBeVisible({ timeout: 10_000 })
    await expect(fitted).toBeVisible()
    await expect(round).toBeVisible()
    await expect(catalog.getByTestId('plugin-error'), 'The Image page renders without a plugin error.').toHaveCount(0)
    expect(Math.abs((await box(filled)).width - 64)).toBeLessThanOrEqual(1)
    await expect.poll(async () => await showsPicture(filled) && await showsPicture(fitted) && await showsPicture(round),
      { timeout: 10_000, message: 'The data:image picture draws.' }).toBe(true)
    expect(await near(filled, 0.3, 0.08, red), "fill covers the square, cropping the picture's sides.").toBe(true)
    expect(await near(fitted, 0.3, 0.08, red), 'fit letterboxes the 2:1 picture inside the square.').toBe(false)
    expect(await near(round, 0.06, 0.06, red), 'circle clips the corners.').toBe(false)
    const rounded = catalog.getByTestId('image-rounded'), failed = catalog.getByTestId('image-failed')
    expect(await showsPicture(rounded) && !await near(rounded, 0.02, 0.02, red), 'cornerRadius rounds the corners.').toBe(true)
    await expect(failed).toHaveAttribute('data-state', 'failed', { timeout: 15_000 })
    await expect.poll(async () => await drawsSymbol(failed) && await showsNoPicture(failed), { timeout: 10_000, message: 'A URL that fails shows its placeholder symbol.' }).toBe(true)
    await expect(catalog.getByTestId('image-decorative-catalog'), 'The unlabeled Image is decorative.').toHaveAttribute('aria-hidden', 'true')
    await attachScreenshot(catalog, CASE, 'Plugin Catalog — Image page: fill, fit, circle, rounded and a failed URL')
    await attachElementScreenshot(catalog.getByTestId('image-page'), CASE, 'Plugin Catalog — Image page close up')
  } finally {
    await server.close()
  }
})
