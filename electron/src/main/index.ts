import { createHash } from 'node:crypto'
import { app, BrowserWindow, ipcMain, Menu, nativeImage, session } from 'electron'
import { join, resolve } from 'node:path'
import { mkdirSync, readFileSync, realpathSync, renameSync, writeFileSync } from 'node:fs'
import { profile } from '../../profile.mjs'
import { tmpdir } from 'node:os'
import { pathToFileURL } from 'node:url'
import { bridge } from './bridge'
import type { SymbolImage } from '../api'

const appData = app.getPath('appData')
const directory = app.isPackaged ? join(appData, 'Playhouse Electron') :
  process.env.PLAYHOUSE_ELECTRON_PROFILE || join(tmpdir(), 'playhouse-electron-' + createHash('sha256').update(app.getAppPath()).digest('hex').slice(0, 16))
mkdirSync(directory, { recursive: true, mode: 0o700 })
const root = realpathSync(directory)
app.setPath('userData', join(root, 'chromium'))
const bin = app.isPackaged ? (process.platform === 'darwin' ?
  join(process.resourcesPath, '../MacOS') : join(process.resourcesPath, 'bin')) : process.env.PLAYHOUSE_BIN
if (!bin) throw Error('Set PLAYHOUSE_BIN to the directory containing the Swift CLI and daemon')
const daemon = bridge(resolve(bin), profile(root, app.isPackaged, appData))
// PLAYHOUSE_ATOM_SNAPSHOTS=1 opens the atom snapshot canvas (capture-atoms.mjs) in place of the
// board; a packaged app has no canvas and ignores it.
const snapshots = !app.isPackaged && process.env.PLAYHOUSE_ATOM_SNAPSHOTS === '1'
const page = join(__dirname, snapshots ? '../renderer/snapshot.html' : '../renderer/index.html')
const pageURL = pathToFileURL(page).href

/**
 * Electron's own presentation preferences, kept in the profile beside Chromium's state as the
 * native app keeps them in its defaults (Debug ▸ Highlight Native Atoms is `highlightNativeAtoms`).
 */
const preferencesFile = join(root, 'electron-preferences.json')
type Preferences = { highlightNativeAtoms: boolean }
function readPreferences(): Preferences {
  try {
    const value = JSON.parse(readFileSync(preferencesFile, 'utf8'))
    return { highlightNativeAtoms: value?.highlightNativeAtoms === true }
  } catch {
    return { highlightNativeAtoms: false }
  }
}
let preferences = readPreferences()
function savePreferences(next: Preferences) {
  preferences = next
  writeFileSync(preferencesFile + '.new', JSON.stringify(next), { mode: 0o600 })
  renameSync(preferencesFile + '.new', preferencesFile)
}

function createWindow(hash: string, options: Electron.BrowserWindowConstructorOptions) {
  const win = new BrowserWindow({
    ...options,
    webPreferences: {
      sandbox: true, contextIsolation: true, nodeIntegration: false,
      preload: join(__dirname, '../preload/index.js')
    }
  })
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', event => event.preventDefault())
  void win.loadFile(page, hash ? { hash } : undefined)
  return win
}

function openWindow() {
  return createWindow('', { width: 1100, height: 720, minWidth: 640, minHeight: 400 })
}

/** Plugins ▸ Plugin Catalog: one window listing every atom with its catalog page. */
let catalog: BrowserWindow | undefined
function openCatalog() {
  if (catalog && !catalog.isDestroyed()) {
    catalog.focus()
    return catalog
  }
  catalog = createWindow('catalog', { title: 'Plugin Catalog', width: 1000, height: 760, minWidth: 720, minHeight: 480 })
  return catalog
}

/** The SF Symbol named `name` as a template image, at its natural size (macOS only). */
const symbols = new Map<string, SymbolImage | null>()
function symbol(name: string): SymbolImage | null {
  if (process.platform !== 'darwin' || typeof name !== 'string' || !/^[a-z0-9.]{1,120}$/.test(name)) return null
  if (!symbols.has(name)) {
    const image = nativeImage.createFromNamedImage(name)
    const size = image.getSize()
    // The symbol is vector artwork: draw it at three times its natural size, so it stays sharp as
    // a mask at large sizes and at 2x.
    const sharp = image.isEmpty() ? image : image.resize({ height: size.height * 3, quality: 'best' })
    symbols.set(name, image.isEmpty() ? null : { url: sharp.toDataURL(), width: size.width, height: size.height })
  }
  return symbols.get(name) ?? null
}

function setHighlight(enabled: boolean) {
  savePreferences({ ...preferences, highlightNativeAtoms: enabled })
  const item = Menu.getApplicationMenu()?.getMenuItemById('highlight-native-atoms')
  if (item) item.checked = enabled
  for (const win of BrowserWindow.getAllWindows()) win.webContents.send('highlight', enabled)
}

// Colors are authored in sRGB, as the native appearance's; without this Chromium composites in the
// display's profile (Display P3), which washes translucent colored fills out against the native ones.
app.commandLine.appendSwitch('force-color-profile', 'srgb')

app.whenReady().then(() => {
  session.defaultSession.setPermissionRequestHandler((_contents, _permission, reply) => reply(false))
  function authorize(event: Electron.IpcMainInvokeEvent) {
    const url = event.senderFrame?.url.split('#')[0]
    if (event.senderFrame !== event.sender.mainFrame || url !== pageURL) throw Error('Unauthorized frame')
  }
  ipcMain.handle('create', (event, title, prompt) => {
    authorize(event)
    return daemon.create(title, prompt)
  })
  ipcMain.handle('tasks', event => {
    authorize(event)
    return daemon.tasks()
  })
  ipcMain.handle('settings', event => {
    authorize(event)
    return daemon.settings()
  })
  ipcMain.handle('symbol', (event, name) => {
    authorize(event)
    return symbol(name)
  })
  ipcMain.handle('render-catalog', (event, name, events) => {
    authorize(event)
    return daemon.renderCatalog(name, events)
  })
  ipcMain.handle('highlight', event => {
    authorize(event)
    return preferences.highlightNativeAtoms
  })
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(process.platform === 'darwin' ? [{ role: 'appMenu' as const }] : []),
    { label: 'File', submenu: [
      { id: 'new-window', label: 'New Window', accelerator: 'CmdOrCtrl+N', click: openWindow },
      { role: 'close' }, { role: 'quit' }
    ] },
    // Select All is scoped to the view the reader is in (renderer/design/selection.ts), as in the
    // native app, rather than selecting the whole window's text.
    { label: 'Edit', submenu: [
      { role: 'undo' }, { role: 'redo' }, { type: 'separator' },
      { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'delete' }, { type: 'separator' },
      { id: 'select-all', label: 'Select All', accelerator: 'CmdOrCtrl+A',
        click: (_item, window) => { if (window instanceof BrowserWindow) window.webContents.send('select-all') } }
    ] },
    { label: 'Plugins', submenu: [
      { id: 'plugin-catalog', label: 'Plugin Catalog', click: openCatalog }
    ] },
    { label: 'Debug', submenu: [
      { id: 'highlight-native-atoms', label: 'Highlight Native Atoms', type: 'checkbox', checked: preferences.highlightNativeAtoms,
        click: item => setHighlight(item.checked) }
    ] },
    { role: 'windowMenu' }
  ]))
  void daemon.watch(() => {
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('changed')
  })
  openWindow()
  app.on('activate', () => { if (!BrowserWindow.getAllWindows().length) openWindow() })
})
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit() })
