import { createHash } from 'node:crypto'
import { app, BrowserWindow, ipcMain, Menu, session } from 'electron'
import { join, resolve } from 'node:path'
import { mkdirSync, realpathSync } from 'node:fs'
import { profile } from '../../profile.mjs'
import { tmpdir } from 'node:os'
import { pathToFileURL } from 'node:url'
import { bridge } from './bridge'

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
const page = join(__dirname, '../renderer/index.html')

function openWindow() {
  const win = new BrowserWindow({
    width: 1100, height: 720, minWidth: 640, minHeight: 400,
    webPreferences: {
      sandbox: true, contextIsolation: true, nodeIntegration: false,
      preload: join(__dirname, '../preload/index.js')
    }
  })
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', event => event.preventDefault())
  void win.loadFile(page)
}

app.whenReady().then(() => {
  session.defaultSession.setPermissionRequestHandler((_contents, _permission, reply) => reply(false))
  function authorize(event: Electron.IpcMainInvokeEvent) {
    if (event.senderFrame !== event.sender.mainFrame || event.senderFrame.url !== pathToFileURL(page).href)
      throw Error('Unauthorized frame')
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
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(process.platform === 'darwin' ? [{ role: 'appMenu' as const }] : []),
    { label: 'File', submenu: [
      { id: 'new-window', label: 'New Window', accelerator: 'CmdOrCtrl+N', click: openWindow },
      { role: 'close' }, { role: 'quit' }
    ] },
    { role: 'editMenu' }, { role: 'windowMenu' }
  ]))
  void daemon.watch(() => {
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('changed')
  })
  openWindow()
  app.on('activate', () => { if (!BrowserWindow.getAllWindows().length) openWindow() })
})
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit() })
