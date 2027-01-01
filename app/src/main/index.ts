import { createHash } from 'node:crypto'
import { app, BrowserWindow, clipboard, dialog, ipcMain, Menu, nativeImage, nativeTheme, protocol, session, screen, shell, systemPreferences, webContents } from 'electron'
import { basename, extname, join, resolve } from 'node:path'
import { readFile } from 'node:fs/promises'
import { encodeAttachments, imageExtensions, maxEncodedFiles } from './attachments'
import { existsSync, mkdirSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { bridgeSocket, profile } from '../../profile.mjs'
import { homedir, tmpdir, version } from 'node:os'
import { pathToFileURL } from 'node:url'
import { spawn as spawnShell } from 'node-pty'
import { bridge } from './bridge'
import { startCore } from './core-host'
import { openOnDesktop, pinGTKTheme } from './gtk-theme'
import { Terminals } from './terminal'
import { registerUsageHandlers } from './usage-ipc'
import { registerSkillsHandlers } from './skills'
import { registerPluginIPC } from './plugins-ipc'
import { loadPictureURL } from './images'
import { LinuxPackageDesktop } from './linux-package'
import { updateActions, Updates } from './updates'
import { watchPaths, watchWorkspace } from './watch'
import {
  minimumSize, parseFrame, parsePosition, restoredBounds, settingsBounds, settingsHeight, trackFrame, windowTitle,
  type SavedFrame, type SavedPosition
} from './window'
import { settingsTabs, type SettingsTab } from '../settingsTabs'
import type { ConversationRuntime, SymbolImage, UpdateAction } from '../api'
import type { AgentUsageReport } from '../agents-types'

/** The core's last turn state, for a window that opens after it changed. */
let latestRuntime: ConversationRuntime | undefined

const appData = app.getPath('appData')
/**
 * A packaged test build (electron-builder.cjs with PLAYHOUSE_ELECTRON_TEST_ID) carries its DEBUG
 * test identity in its package.json. It runs in the temporary profile it is given, as development
 * does, and keeps the bridge service it is given: the update installer reopens it with the data
 * folder and service it ran on (UpdateManager.relaunchEnvironment), and the profile is that data
 * folder's parent. A release has no test identity and ignores these overrides.
 */
function packagedTestIdentity(): string | undefined {
  if (!app.isPackaged) return undefined
  try {
    const id = JSON.parse(readFileSync(join(app.getAppPath(), 'package.json'), 'utf8'))?.playhouse?.testIdentity
    return typeof id === 'string' && id.includes('.e2e.') ? id : undefined
  } catch {
    return undefined
  }
}
const testIdentity = process.env.PLAYHOUSE_TEST_BUILD === '1' ? packagedTestIdentity() : undefined
const packaged = app.isPackaged && !testIdentity
function testProfileDirectory(): string {
  const data = process.env.PLAYHOUSE_DATA_DIRECTORY
  const directory = process.env.PLAYHOUSE_ELECTRON_PROFILE || (data && basename(data) === 'data' ? resolve(data, '..') : undefined)
  if (!directory) throw Error('A Playhouse test build needs PLAYHOUSE_ELECTRON_PROFILE or a PLAYHOUSE_DATA_DIRECTORY named data')
  return directory
}
const directory = packaged ? join(appData, 'Playhouse Electron') : testIdentity ? testProfileDirectory() :
  process.env.PLAYHOUSE_ELECTRON_PROFILE || join(tmpdir(), 'playhouse-electron-' + createHash('sha256').update(app.getAppPath()).digest('hex').slice(0, 16))
mkdirSync(directory, { recursive: true, mode: 0o700 })
const root = realpathSync(directory)

const bin = app.isPackaged ? (process.platform === 'darwin' ?
  join(process.resourcesPath, '../MacOS') : join(process.resourcesPath, 'bin')) : process.env.PLAYHOUSE_BIN
if (!bin) throw Error('Set PLAYHOUSE_BIN to the directory containing the app CLI')
const suiteLaunch = !app.isPackaged && process.argv.includes('--bridge-test') && process.env.PLAYHOUSE_ELECTRON_ID?.includes('.e2e.')
const cliTest = !!testIdentity && process.argv.includes('--from-cli') && process.env.PLAYHOUSE_E2E_CLI_BOOTSTRAP === '1'
const bridgeTest = suiteLaunch || (cliTest && existsSync(join(root, '.bridge-case.lock')))
const appProfile = profile(root, packaged, appData,
  testIdentity ? { ...process.env, PLAYHOUSE_ELECTRON_ID: testIdentity } : process.env, {
    testBuild: testIdentity !== undefined,
    packagePath: app.getAppPath()
  })
app.setPath('userData', join(packaged && process.platform === 'darwin' &&
  appProfile.env.PLAYHOUSE_BRIDGE_SERVICE_NAME.includes('.worktree.') ? appProfile.request.dataDirectory : root, 'chromium'))
if (bridgeTest) {
  const service = process.env.PLAYHOUSE_BRIDGE_SERVICE_NAME
  if (!service || !service.includes('.e2e.') || !root.startsWith(realpathSync('/tmp') + '/') ||
      !existsSync(join(root, '.bridge-case.lock'))) throw Error('Invalid bridge test profile')
  app.setPath('userData', join(root, 'chromium-' + createHash('sha256').update(service).digest('hex').slice(0, 16)))
  appProfile.socket = bridgeSocket(service, process.platform, process.env, process.getuid!())
  appProfile.request = { dataDirectory: root, defaultsSuite: join(root, 'preferences'), worktreeDirectory: join(root, 'task-worktrees') }
  Object.assign(appProfile.env, { PLAYHOUSE_BRIDGE_SERVICE_NAME: service, PLAYHOUSE_BRIDGE_SOCKET_PATH: appProfile.socket,
    PLAYHOUSE_DATA_DIRECTORY: root, PLAYHOUSE_E2E_DEFAULTS_SUITE: appProfile.request.defaultsSuite,
    PLAYHOUSE_E2E_WORKTREE_DIRECTORY: appProfile.request.worktreeDirectory })
  app.dock?.hide()
}
// A test build opens a debugging port its test names, so a test can drive the copy the update
// installer reopened, which no test launched.
if (process.env.PLAYHOUSE_TEST_BUILD === '1') {
  const debuggingPort = Number(process.env.PLAYHOUSE_E2E_REMOTE_DEBUGGING_PORT)
  if (testIdentity && Number.isInteger(debuggingPort) && debuggingPort > 1024 && debuggingPort < 65536) {
    app.commandLine.appendSwitch('remote-debugging-port', String(debuggingPort))
  }
}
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
/** `windowFrame` is the main window's last frame, restored on launch as AppKit restores the native window's. */
/**
 * `taskSidebarCollapsed` and `terminalPanelWidth` mirror the native defaults of the same names (the
 * task sidebar hidden to its rail, the terminal panel's dragged width) but are this app's own, not
 * shared with the native app. `appearance` is the core's setting as last read, for what is drawn
 * before the core answers (gtk-theme.ts).
 */
type Preferences = { highlightNativeAtoms: boolean; windowFrame?: SavedFrame; settingsPosition?: SavedPosition; taskSidebarCollapsed?: boolean; terminalPanelWidth?: number; appearance?: 'dark' | 'light' }
const terminalWidth = (value: unknown) => typeof value === 'number' && Number.isFinite(value) && value >= 100 && value <= 10_000 ? value : undefined
function readPreferences(): Preferences {
  try {
    const value = JSON.parse(readFileSync(preferencesFile, 'utf8'))
    return {
      highlightNativeAtoms: value?.highlightNativeAtoms === true, windowFrame: parseFrame(value?.windowFrame),
      settingsPosition: parsePosition(value?.settingsPosition),
      taskSidebarCollapsed: value?.taskSidebarCollapsed === true, terminalPanelWidth: terminalWidth(value?.terminalPanelWidth),
      appearance: value?.appearance === 'light' ? 'light' : 'dark'
    }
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
// After the profile above, whose environment the core runs with.
pinGTKTheme(preferences.appearance ?? 'dark')

// Published PDF and video artifacts stream to their preview from here (panels.artifactResponse).
protocol.registerSchemesAsPrivileged([{ scheme: 'playhouse-artifact', privileges: { standard: true, secure: true, stream: true, supportFetchAPI: true, corsEnabled: true } }])

const title = windowTitle(process.env, packaged)
app.setName('Playhouse')

/**
 * One app per profile, as macOS runs one native Playhouse per bundle: opening it again (from the
 * Dock, Finder or a second launch) brings the running app's window to the front instead of
 * starting a second app that would watch the same core and repeat its work. The lock is the
 * profile's (Chromium's userData), so worktree profiles still run side by side.
 */
const cliFixture = cliTest || !app.isPackaged && process.argv.includes('--from-cli') &&
  process.env.PLAYHOUSE_E2E_CLI_BOOTSTRAP === '1' && !!appProfile.request.defaultsSuite
const primary = app.requestSingleInstanceLock()
if (!primary) app.quit()
const ready = primary ? startCore(appProfile, resolve(bin)) : Promise.resolve()
const core = bridge(resolve(bin), appProfile, ready)

function createWindow(hash: string, options: Electron.BrowserWindowConstructorOptions) {
  const win = new BrowserWindow({
    // Match --ph-color-window before the page paints.
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#1e1e1e' : '#ffffff',
    ...options,
    webPreferences: {
      sandbox: true, contextIsolation: true, nodeIntegration: false,
      preload: join(__dirname, '../preload/index.js')
    }
  })
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', event => event.preventDefault())
  // An artifact preview's frame shows only what the window put in it: its links go nowhere.
  win.webContents.on('will-frame-navigate', event => {
    if (!event.isMainFrame && !['about:srcdoc', 'about:blank'].includes(event.url) && !event.url.startsWith('playhouse-artifact:')) event.preventDefault()
  })
  // The window keeps its own title rather than the page's <title>.
  win.on('page-title-updated', event => event.preventDefault())
  void win.loadFile(page, hash ? { hash } : undefined)
  return win
}

/**
 * Board windows share the native main window's chrome: no system title bar (the renderer draws the
 * 32-point bar, under the traffic lights on macOS and with the app's commands and window buttons
 * on Linux, where no window-manager frame surrounds it). The first one reopens at its saved frame.
 */
const boards = new Set<BrowserWindow>()
function openWindow() {
  const first = boards.size === 0
  const bounds = first ? restoredBounds(preferences.windowFrame) : { width: 1280, height: 820 }
  const win = createWindow('', {
    ...bounds, title, minWidth: minimumSize.width, minHeight: minimumSize.height, show: false,
    ...(process.platform === 'darwin' ? { titleBarStyle: 'hidden' as const, trafficLightPosition: { x: 9, y: 9 } } : { frame: false })
  })
  boards.add(win)
  // A Settings panel can be key while Chromium still reports focus in the board document.
  win.on('focus', () => win.webContents.send('board-focus', true))
  win.on('blur', () => win.webContents.send('board-focus', false))
  win.on('closed', () => boards.delete(win))
  if (first) {
    if (preferences.windowFrame?.maximized) win.maximize()
    trackFrame(win, frame => {
      if (first && !win.isDestroyed()) savePreferences({ ...preferences, windowFrame: frame })
    })
  }
  win.once('ready-to-show', () => win.show())
  return win
}

/** Plugins ▸ Plugin Catalog: one window listing every atom with its catalog page. */
let catalog: BrowserWindow | undefined
function openCatalog() {
  if (catalog && !catalog.isDestroyed()) {
    catalog.focus()
    return catalog
  }
  catalog = createWindow('catalog', {
    title: 'Plugin Catalog', width: 1000, height: 760, minWidth: 720, minHeight: 480,
    ...(process.platform === 'darwin' ? {
      titleBarStyle: 'hidden' as const, trafficLightPosition: { x: 19, y: 19 }, backgroundColor: '#ffffff'
    } : {})
  })
  return catalog
}

/**
 * Settings… (Command-comma) on macOS: a window of its own over the board, which stays live behind
 * it, as the native Settings scene. It takes the system's window material, which the page leaves
 * uncovered, and reopens where it was last left. On Linux Settings is a page of the board's window
 * (App.svelte), as in the GTK app.
 */
let settingsWindow: BrowserWindow | undefined
function openSettings() {
  if (settingsWindow && !settingsWindow.isDestroyed()) {
    settingsWindow.show()
    return
  }
  const board = BrowserWindow.getFocusedWindow()
  const home = (board ? screen.getDisplayMatching(board.getBounds()) : screen.getPrimaryDisplay()).workArea
  const win = createWindow('settings', {
    ...settingsBounds(preferences.settingsPosition, settingsTabs.general.width, home), title: settingsTabs.general.title, show: false,
    resizable: false, minimizable: false, maximizable: false, fullscreenable: false,
    titleBarStyle: 'hidden', trafficLightPosition: { x: 9, y: 9 },
    vibrancy: 'window', visualEffectState: 'followWindow', backgroundColor: '#00000000'
  })
  settingsWindow = win
  win.on('closed', () => { if (settingsWindow === win) settingsWindow = undefined })
  trackFrame(win, ({ x, y }) => savePreferences({ ...preferences, settingsPosition: { x, y } }))
  win.once('ready-to-show', () => win.show())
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

// On Apple silicon guests the paravirtual Metal surface can block presentation
// for 100–180 ms in CALayerTreeCoordinator::ApplyBackpressure during scrolling.
// Keep GPU compositing on physical Macs. os.version() reads the kernel build.
if (process.platform === 'darwin' && version().endsWith('_ARM64_VMAPPLE')) {
  app.commandLine.appendSwitch('disable-gpu-compositing')
}

// Colors are authored in sRGB, as the native appearance's; without this Chromium composites in the
// display's profile (Display P3), which washes translucent colored fills out against the native ones.
app.commandLine.appendSwitch('force-color-profile', 'srgb')
// The HTML artifact preview is a sandboxed frame with no scripts (allow nothing, CSP default-src
// 'none'), so it gains nothing from a process of its own, and a frame in another process takes
// the pointer from the split handle that drags across it.
app.commandLine.appendSwitch('disable-features', 'IsolateSandboxedIframes')

/**
 * The app's update controller (UpdateController): one for every window, whose state each window's
 * update button and Settings show, and which enables the app menu's Check for Updates….
 */
/**
 * The installed Linux package (/usr/lib/playhouse-electron) updates through the package installer,
 * which this app hands the authorization to from its session (linux-package.ts). Only that
 * package's own application registers with it (LinuxPackageRelease.Package.electron); an AppImage
 * or development build is never offered an update and doesn't report a desktop process.
 */
const linuxPackageApplication = '/usr/lib/playhouse-electron/playhouse-electron'
const linuxPackage = process.platform === 'linux' && packaged && realpathSync(process.execPath) === linuxPackageApplication
  ? new LinuxPackageDesktop()
  : undefined
const updates = new Updates((command, args, progress) => core.update(command, args, progress), state => {
  const item = Menu.getApplicationMenu()?.getMenuItemById('check-for-updates')
  if (item) item.enabled = state.release && !state.working
  for (const win of BrowserWindow.getAllWindows()) win.webContents.send('updates', state)
}, linuxPackage)

/**
 * The installer asks the app running from the bundle it replaces to quit (PlayhouseRelease.
 * quitNotification, posted with the bundle's real path), so it quits by itself rather than being
 * stopped. On Linux the package installer sends SIGTERM, which quits the same way.
 */
function quitWhenTheInstallerAsks() {
  if (process.platform === 'darwin') {
    let bundle = resolve(process.execPath, '../../..')
    try { bundle = realpathSync(bundle) } catch {}
    systemPreferences.subscribeNotification('com.playhouse.app.update.quit', (_event, _info, object) => {
      if (object === bundle) app.quit()
    })
  }
  process.on('SIGTERM', () => app.quit())
}

if (primary && suiteLaunch) {
  process.stdin.resume()
  process.stdin.once('end', () => app.quit())
  void ready.then(() => process.stdout.write('PLAYHOUSE_CORE_READY\n'))
}
if (primary && cliFixture) {
  app.dock?.hide()
  process.on('SIGTERM', () => app.quit())
}
if (primary && !bridgeTest && !cliFixture) app.whenReady().then(() => {
  // Seed prefers-color-scheme before the first renderer paints while the core starts.
  nativeTheme.themeSource = preferences.appearance ?? 'dark'
  // Chromium's own resolver, on by default on macOS only, asks the network's DNS server directly,
  // which macOS can answer with its local network prompt. The system's resolver raises none.
  if (process.platform === 'darwin') app.configureHostResolver({ enableBuiltInResolver: false })
  session.defaultSession.setPermissionRequestHandler((_contents, _permission, reply) => reply(false))
  // Nothing the window shows downloads a file: an artifact's links and media stay in its preview.
  session.defaultSession.on('will-download', event => event.preventDefault())
  protocol.handle('playhouse-artifact', request => core.panels.artifactResponse(request))
  function authorized(event: Electron.IpcMainInvokeEvent | Electron.IpcMainEvent) {
    const url = event.senderFrame?.url.split('#')[0]
    return event.senderFrame === event.sender.mainFrame && url === pageURL
  }
  function authorize(event: Electron.IpcMainInvokeEvent) {
    if (!authorized(event)) throw Error('Unauthorized frame')
  }
  function requireTaskID(taskID: unknown): string {
    if (typeof taskID !== 'string' || !/^[0-9A-Fa-f-]{36}$/.test(taskID)) throw Error('Invalid task')
    return taskID
  }
  const terminals = new Terminals(
    taskID => core.terminalLaunch(taskID),
    (owner, update) => {
      const contents = webContents.fromId(owner)
      if (contents && !contents.isDestroyed()) contents.send('terminal', update)
    },
    spawnShell
  )
  app.on('will-quit', () => terminals.closeAll())
  ipcMain.handle('board-update', (event, cursor) => {
    authorize(event)
    return core.boardUpdate(typeof cursor === 'string' ? cursor : undefined)
  })
  ipcMain.handle('tasks', event => {
    authorize(event)
    return core.tasks()
  })
  ipcMain.handle('done-tasks', (event, offset, limit) => {
    authorize(event)
    return core.doneTasks(offset, limit)
  })
  ipcMain.handle('search-archive', (event, query, scope) => {
    authorize(event)
    return core.searchArchive(query, scope)
  })
  ipcMain.handle('new-task', event => {
    authorize(event)
    return core.newTask()
  })
  // The board's card operations, each through the shared manager the CLI and native board use.
  ipcMain.handle('move-task', (event, taskID, status, options) => {
    authorize(event)
    return core.moveTask(taskID, status, options && typeof options === 'object' ? options : {})
  })
  ipcMain.handle('rename-task', (event, taskID, title) => {
    authorize(event)
    return core.renameTask(taskID, title)
  })
  ipcMain.handle('delete-task', async (event, taskID) => {
    authorize(event)
    const result = await core.deleteTask(taskID)
    // As the native board's delete error, which names the diagnostic log that holds its details.
    if (!result.ok) return { ...result, message: `${result.message}\n\nDiagnostic log: ${join(appProfile.request.dataDirectory, 'Diagnostics.jsonl')}` }
    return result
  })
  // PlayhouseStore.takeLifecycleResetNotice: the dirty managed worktrees the core's one-time
  // lifecycle rollout kept, which the board reports once; reading the notice removes it.
  ipcMain.handle('take-lifecycle-reset-notice', event => {
    authorize(event)
    const notice = join(appProfile.request.dataDirectory, 'task-lifecycle-v2-notice.json')
    try {
      const paths = JSON.parse(readFileSync(notice, 'utf8'))
      rmSync(notice, { force: true })
      return Array.isArray(paths) ? paths.filter((path): path is string => typeof path === 'string') : []
    } catch {
      return []
    }
  })
  ipcMain.handle('start-task', (event, taskID) => {
    authorize(event)
    return core.startTask(taskID)
  })
  ipcMain.handle('epics', event => {
    authorize(event)
    return core.epics()
  })
  ipcMain.handle('labels', event => {
    authorize(event)
    return core.labels()
  })
  // The Monitors popover: every change goes through the core's MonitorManager, the CLI's.
  ipcMain.handle('monitor', (event, operation) => {
    authorize(event)
    return core.monitor(operation)
  })
  ipcMain.handle('scheduler-agent', event => {
    authorize(event)
    return core.schedulerAgent()
  })
  // SMAppService.openSystemSettingsLoginItems: the Login Items pane of System Settings.
  ipcMain.handle('open-login-items', async event => {
    authorize(event)
    if (process.platform === 'darwin') await shell.openExternal('x-apple.systempreferences:com.apple.LoginItems-Settings.extension')
  })
  ipcMain.handle('updates', event => {
    authorize(event)
    return updates.state
  })
  // The update button's, its notice's and Settings' actions, which run on: their outcome reaches
  // every window through 'updates', as the native pill's Task does.
  ipcMain.handle('update-action', (event, action) => {
    authorize(event)
    if (!updateActions.includes(action)) throw Error('Invalid update action')
    void updates.perform(action as UpdateAction)
  })
  ipcMain.handle('home-directory', event => {
    authorize(event)
    return homedir()
  })
  ipcMain.handle('scheduled-tasks', event => {
    authorize(event)
    return core.scheduledTasks()
  })
  ipcMain.handle('task', (event, taskID) => {
    authorize(event)
    return core.task(taskID)
  })
  ipcMain.handle('dependencies', (event, taskID) => {
    authorize(event)
    return core.dependencies(taskID)
  })
  ipcMain.handle('dependency-choices', (event, taskID, search) => {
    authorize(event)
    return core.dependencyChoices(taskID, search)
  })
  ipcMain.handle('organize', (event, operation) => {
    authorize(event)
    return core.organize(operation)
  })
  // The conversation's repositories, folders and pull requests and the cards' pull request controls.
  ipcMain.handle('workspace-settings', event => {
    authorize(event)
    return core.workspaceSettings()
  })
  ipcMain.handle('suggested-repositories', (event, parent) => {
    authorize(event)
    return core.suggestedRepositories(parent)
  })
  ipcMain.handle('recent-repositories', (event, taskID) => {
    authorize(event)
    return core.recentRepositories(taskID)
  })
  ipcMain.handle('workspace', (event, operation) => {
    authorize(event)
    return core.workspace(operation)
  })
  ipcMain.handle('pr-status', (event, taskID) => {
    authorize(event)
    return core.pullRequestStatus(taskID)
  })
  ipcMain.handle('git-folders', (event, paths) => {
    authorize(event)
    if (!Array.isArray(paths) || paths.length > 200) throw Error('Invalid folders')
    return paths.filter(path => typeof path === 'string' && path.startsWith('/') && path.length < 4096 && existsSync(join(path, '.git')))
  })
  ipcMain.handle('pr-modes', event => {
    authorize(event)
    return core.pullRequestModes()
  })
  // The Suggestions from folder panel (SuggestionsFolderPrompt.chooseFolder) that the picker's Change…
  // and Settings' Choose… open, with the native panel's title, message and button.
  ipcMain.handle('choose-folder', async (event, startingAt) => {
    authorize(event)
    const window = BrowserWindow.fromWebContents(event.sender)
    const options: Electron.OpenDialogOptions = {
      properties: ['openDirectory', 'createDirectory'], title: 'Suggestions from', buttonLabel: 'Use This Folder',
      message: 'Choose the folder that holds your Git repositories. Playhouse suggests repositories from it.',
      defaultPath: typeof startingAt === 'string' && startingAt.startsWith('/') ? startingAt : app.getPath('home')
    }
    const result = window ? await dialog.showOpenDialog(window, options) : await dialog.showOpenDialog(options)
    const chosen = result.canceled ? undefined : result.filePaths[0]
    // As the native panel's standardizedFileURL: /private/tmp, /private/var and /private/etc lose /private.
    return chosen ? chosen.replace(/^\/private(?=\/(?:tmp|var|etc)(?:\/|$))/, '') : null
  })
  // A pull request link: https only.
  ipcMain.handle('open-external', async (event, url) => {
    authorize(event)
    if (typeof url !== 'string' || !/^https:\/\/[^\s]+$/.test(url) || url.length > 4096) throw Error('Invalid URL')
    await openOnDesktop(() => shell.openExternal(url))
  })
  ipcMain.handle('save-draft', (event, taskID, prompt) => {
    authorize(event)
    return core.saveDraft(taskID, prompt)
  })
  ipcMain.handle('discard-if-empty', (event, taskID) => {
    authorize(event)
    return core.discardIfEmpty(taskID)
  })
  let updateStarted = false
  ipcMain.handle('window-info', (event, boardMounted) => {
    authorize(event)
    // App.svelte requests window info on mount. A failed preload must never confirm an upgrade.
    if (boardMounted === true && !updateStarted && [...boards].some(board => board.webContents === event.sender)) {
      updateStarted = true
      void updates.start()
    }
    // PluginThrottle.defaultInterval: 20 seconds between pull request probes; tests shorten it.
    const cooldown = Number(process.env.PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS || NaN)
    // PullRequestModeService.pollInterval: three minutes between looks while checks run.
    const poll = Number(process.env.PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS || NaN)
    return {
      title, debug: !app.isPackaged, prPollSeconds: Number.isFinite(poll) && poll > 0 ? poll : 180, prCheckCooldownSeconds: Number.isFinite(cooldown) && cooldown >= 0 ? cooldown : 20,
      // A test that isn't about the folder prompt starts on a usable board without a folder. Like the
      // native app's DEBUG switch for this (PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER), a release ignores it.
      asksForFolder: packaged || process.env.PLAYHOUSE_E2E_SKIP_LAUNCH_FOLDER_PROMPT !== '1'
    }
  })
  // The Linux title bar's window buttons and its double-click, and the board's minimum width,
  // which grows while the standalone chat is open, as the native window's.
  ipcMain.handle('window-control', (event, action) => {
    authorize(event)
    const win = BrowserWindow.fromWebContents(event.sender)
    if (!win) return
    if (action === 'minimize') win.minimize()
    else if (action === 'maximize') win.isMaximized() ? win.unmaximize() : win.maximize()
    else if (action === 'close') win.close()
    else throw Error('Unknown window action')
  })
  ipcMain.handle('minimum-width', (event, width) => {
    authorize(event)
    const win = BrowserWindow.fromWebContents(event.sender)
    if (!win || typeof width !== 'number' || !Number.isFinite(width) || width < minimumSize.width || width > 10_000) return
    win.setMinimumSize(Math.round(width), minimumSize.height)
    const [current, height] = win.getSize()
    if (current < width && !win.isMaximized() && !win.isFullScreen()) win.setSize(Math.round(width), height)
  })
  ipcMain.handle('open-catalog', event => {
    authorize(event)
    openCatalog()
  })
  ipcMain.handle('set-highlight', (event, enabled) => {
    authorize(event)
    if (typeof enabled !== 'boolean') throw Error('Invalid highlight')
    setHighlight(enabled)
  })
  // The task sidebar's Changes section: the core's `task changes` operations, the CLI's.
  ipcMain.handle('changes', (event, taskID) => {
    authorize(event)
    return core.changes(taskID)
  })
  ipcMain.handle('change-diff', (event, taskID, entry) => {
    authorize(event)
    return core.changeDiff(taskID, entry)
  })
  ipcMain.handle('change-operation', (event, operation) => {
    authorize(event)
    return core.changeOperation(operation)
  })
  ipcMain.handle('changes-collapsed', event => {
    authorize(event)
    return core.changesCollapsed()
  })
  ipcMain.handle('set-changes-collapsed', (event, collapsed) => {
    authorize(event)
    return core.setChangesCollapsed(collapsed)
  })
  // Each window's workspace watches, by the token the renderer chose; a closed window's end with it.
  const workspaceWatches = new Map<number, Map<string, () => void>>()
  ipcMain.handle('watch-workspace', async (event, token, roots) => {
    authorize(event)
    if (typeof token !== 'string' || token.length > 64 || !Array.isArray(roots) || roots.length > 50 ||
      !roots.every(root => typeof root === 'string' && root.startsWith('/') && root.length < 4096 && !root.includes('\0'))) throw Error('Invalid watch')
    const contents = event.sender
    let owned = workspaceWatches.get(contents.id)
    if (!owned) {
      owned = new Map()
      workspaceWatches.set(contents.id, owned)
      contents.once('destroyed', () => {
        for (const stop of workspaceWatches.get(contents.id)?.values() ?? []) stop()
        workspaceWatches.delete(contents.id)
      })
    }
    // Registered before the paths are read, so an unwatch that arrives meanwhile cancels this watch.
    const pending = () => {}
    owned.get(token)?.()
    owned.set(token, pending)
    const paths = await watchPaths(roots)
    if (contents.isDestroyed() || owned.get(token) !== pending) return
    owned.set(token, watchWorkspace(paths, () => { if (!contents.isDestroyed()) contents.send('workspace-changed', token) }))
  })
  ipcMain.handle('unwatch-workspace', (event, token) => {
    authorize(event)
    const owned = workspaceWatches.get(event.sender.id)
    owned?.get(token)?.()
    owned?.delete(token)
  })
  // The task terminal: shells run here, never in a renderer; each window owns its own.
  const owners = new Set<number>()
  const own = (contents: Electron.WebContents) => {
    if (owners.has(contents.id)) return
    owners.add(contents.id)
    const id = contents.id
    contents.once('destroyed', () => { owners.delete(id); terminals.closeOwner(id) })
  }
  ipcMain.handle('open-terminal', (event, taskID, size) => {
    authorize(event)
    own(event.sender)
    return terminals.open(event.sender.id, requireTaskID(taskID), size)
  })
  ipcMain.handle('restart-terminal', (event, taskID, paneID) => {
    authorize(event)
    own(event.sender)
    return terminals.restart(event.sender.id, requireTaskID(taskID), typeof paneID === 'string' ? paneID : undefined)
  })
  ipcMain.handle('close-terminal', (event, taskID) => {
    authorize(event)
    terminals.close(event.sender.id, requireTaskID(taskID))
  })
  ipcMain.handle('copy-text', (event, text) => {
    authorize(event)
    if (typeof text !== 'string' || text.length > 10_000_000) throw Error('Invalid text')
    clipboard.writeText(text)
  })
  ipcMain.on('terminal-input', (event, paneID, data) => {
    if (!authorized(event)) return
    terminals.input(event.sender.id, paneID, data)
  })
  ipcMain.on('terminal-resize', (event, paneID, cols, rows) => {
    if (!authorized(event)) return
    terminals.resize(event.sender.id, paneID, cols, rows)
  })
  ipcMain.handle('layout-preferences', event => {
    authorize(event)
    return { taskSidebarCollapsed: preferences.taskSidebarCollapsed === true, terminalPanelWidth: preferences.terminalPanelWidth ?? 460 }
  })
  ipcMain.handle('set-layout-preferences', (event, next) => {
    authorize(event)
    const update: Partial<Preferences> = {}
    if (typeof next?.taskSidebarCollapsed === 'boolean') update.taskSidebarCollapsed = next.taskSidebarCollapsed
    if (next?.terminalPanelWidth !== undefined) {
      const width = terminalWidth(next.terminalPanelWidth)
      if (width === undefined) throw Error('Invalid width')
      update.terminalPanelWidth = Math.round(width)
    }
    savePreferences({ ...preferences, ...update })
  })
  ipcMain.handle('settings', async event => {
    authorize(event)
    const settings = await core.settings()
    // What the system draws for the app (help tags, menus, panels) follows the saved appearance too,
    // not the system's; the window reads the settings again whenever they change. GTK's on Linux
    // follow at the next launch (gtk-theme.ts).
    if (nativeTheme.themeSource !== settings.appearance) nativeTheme.themeSource = settings.appearance
    if (preferences.appearance !== settings.appearance) {
      savePreferences({ ...preferences, appearance: settings.appearance })
      // The window that noticed the change tells the others, so the board and Settings change together.
      for (const win of BrowserWindow.getAllWindows()) if (win.webContents !== event.sender) win.webContents.send('changed')
    }
    return settings
  })
  // Settings: its values, the system prompts and each change (validated in main/settings.ts).
  ipcMain.handle('general-settings', event => {
    authorize(event)
    return core.generalSettings()
  })
  ipcMain.handle('system-prompts', event => {
    authorize(event)
    return core.systemPrompts()
  })
  ipcMain.handle('change-setting', (event, operation) => {
    authorize(event)
    return core.changeSetting(operation)
  })
  // The Settings window takes its tab's title and width, keeping its top left corner, as natively.
  ipcMain.handle('show-settings-tab', (event, tab) => {
    authorize(event)
    if (typeof tab !== 'string' || !Object.hasOwn(settingsTabs, tab)) throw Error('Unknown settings tab')
    if (!settingsWindow || settingsWindow.isDestroyed() || settingsWindow.webContents !== event.sender) return
    const { title, width } = settingsTabs[tab as SettingsTab]
    settingsWindow.setTitle(title)
    if (settingsWindow.getBounds().width !== width) settingsWindow.setBounds({ ...settingsWindow.getBounds(), width, height: settingsHeight }, true)
  })
  // Whether the Tab key reaches every control (System Settings ▸ Keyboard ▸ Keyboard navigation).
  ipcMain.handle('keyboard-navigation', event => {
    authorize(event)
    return process.platform === 'darwin' && (systemPreferences.getUserDefault('AppleKeyboardUIMode', 'integer') & 2) !== 0
  })
  // A pop-up button's menu: the system's own, with its checked item's top left corner at the point.
  ipcMain.handle('pop-up-menu', (event, items, x, y) => {
    authorize(event)
    const window = BrowserWindow.fromWebContents(event.sender)
    if (!window || ![x, y].every(value => typeof value === 'number' && Number.isFinite(value)) || !Array.isArray(items) ||
        items.length === 0 || items.length > 200 || !items.every(item => typeof item?.value === 'string' && typeof item.label === 'string')) throw Error('Invalid menu')
    return new Promise<string | null>(done => {
      const menu = Menu.buildFromTemplate(items.map(item => ({
        label: item.label, type: 'checkbox' as const, checked: item.checked === true, click: () => done(item.value)
      })))
      menu.popup({
        window, x: Math.round(x), y: Math.round(y), positioningItem: Math.max(0, items.findIndex(item => item.checked === true)),
        // The menu can close just before its item's click arrives.
        callback: () => setTimeout(() => done(null), 100)
      })
    })
  })
  ipcMain.handle('symbol', (event, name) => {
    authorize(event)
    return symbol(name)
  })
  ipcMain.handle('render-catalog', (event, name, events) => {
    authorize(event)
    return core.renderCatalog(name, events)
  })
  ipcMain.handle('load-image', (event, url) => {
    authorize(event)
    return loadPictureURL(url)
  })
  ipcMain.handle('highlight', event => {
    authorize(event)
    return preferences.highlightNativeAtoms
  })
  // The conversation's history, read a page at a time from the core's store, as the native window pages it.
  ipcMain.handle('history', (event, taskID, request) => {
    authorize(event)
    return core.history(taskID, request && typeof request === 'object' ? request : {})
  })
  ipcMain.handle('message-images', (event, taskID, messageIDs) => {
    authorize(event)
    return core.messageImages(taskID, messageIDs)
  })
  ipcMain.handle('cached-models', (event, taskID, provider) => {
    authorize(event)
    return core.cachedModels(taskID, provider)
  })
  ipcMain.handle('tool-calls', (event, taskID, group, offset) => {
    authorize(event)
    return core.toolCalls(taskID, group, offset)
  })
  ipcMain.handle('subagent-history', (event, taskID, activity) => {
    authorize(event)
    return core.subagentHistory(taskID, activity)
  })
  // A reply opens any web or mail link (MarkdownDocument's opensAnyLink in the transcript), never a file or app URL.
  ipcMain.handle('open-link', (event, url) => {
    authorize(event)
    if (typeof url !== 'string' || url.length > 8192) return
    let parsed: URL
    try { parsed = new URL(url) } catch { return }
    if (['http:', 'https:', 'mailto:'].includes(parsed.protocol)) void openOnDesktop(() => shell.openExternal(parsed.toString()))
  })
  ipcMain.handle('artifacts', (event, taskID) => {
    authorize(event)
    return core.panels.artifacts(taskID)
  })
  ipcMain.handle('artifact-document', (event, taskID, artifactID) => {
    authorize(event)
    return core.panels.artifactDocument(taskID, artifactID)
  })
  ipcMain.handle('comments', (event, taskID) => { authorize(event); return core.panels.comments(taskID) })
  ipcMain.handle('save-comments', (event, taskID, comments, append) => { authorize(event); return core.panels.saveComments(taskID, comments, append) })
  ipcMain.handle('edit-comment', (event, taskID, commentID, text) => { authorize(event); return core.panels.editComment(taskID, commentID, text) })
  ipcMain.handle('side-chats', (event, taskID) => { authorize(event); return core.panels.sideChats(taskID) })
  // A side chat's reply streams to the window that asked, under the token it chose.
  ipcMain.handle('side-chat', (event, request, token) => {
    authorize(event)
    if (typeof token !== 'string' || token.length > 100) throw Error('Invalid token')
    const contents = event.sender
    return core.panels.sideChat(request, text => { if (!contents.isDestroyed()) contents.send('side-chat-delta', token, text) })
  })
  ipcMain.handle('close-side-chat', (event, taskID, sideChatID) => { authorize(event); return core.panels.closeSideChat(taskID, sideChatID) })
  ipcMain.handle('chat-pages', (event, limit, title) => { authorize(event); return core.panels.chatPages(limit, title) })
  ipcMain.handle('chat-page-turns', event => { authorize(event); return core.panels.chatPageTurns() })
  ipcMain.handle('chat-page', (event, pageID) => { authorize(event); return core.panels.chatPage(pageID) })
  ipcMain.handle('chat-bubbles', event => { authorize(event); return core.panels.chatBubbles() })
  ipcMain.handle('send-chat-bubble', (event, message, pages) => { authorize(event); return core.panels.sendChatBubble(message, pages) })
  ipcMain.handle('close-chat-bubble', (event, bubbleID) => { authorize(event); return core.panels.closeChatBubble(bubbleID) })
  ipcMain.handle('conversation-runtime', event => {
    authorize(event)
    return latestRuntime
  })
  ipcMain.handle('standalone-chat', event => {
    authorize(event)
    return core.standaloneChat()
  })
  // A window follows the running turn of the conversation it shows: each watch is the window's,
  // named by a token the renderer picked, and ends with the window or when the renderer stops it.
  const watches = new Map<Electron.WebContents, Map<string, () => void>>()
  ipcMain.handle('watch-conversation', (event, taskID, token) => {
    authorize(event)
    if (typeof token !== 'string' || !/^[A-Za-z0-9-]{1,64}$/.test(token)) throw Error('Invalid watch')
    const contents = event.sender
    let owned = watches.get(contents)
    if (!owned) {
      const created = new Map<string, () => void>()
      owned = created
      watches.set(contents, created)
      contents.once('destroyed', () => {
        for (const stop of created.values()) stop()
        watches.delete(contents)
      })
    }
    owned.get(token)?.()
    const watch = core.watchConversation(taskID, update => {
      if (!contents.isDestroyed()) contents.send('conversation-event', token, update)
    })
    owned.set(token, watch.stop)
    void watch.watched.then(watched => {
      if (owned.get(token) !== watch.stop) return
      owned.delete(token)
      if (!contents.isDestroyed()) contents.send('conversation-watch-ended', token, watched)
    })
  })
  // The composer's operations and the turns it runs, each through the core's shared managers.
  // A window event the core records under the action that caused it (diagnostics record).
  ipcMain.handle('record-diagnostic', (event, diagnostic, actionID) => {
    authorize(event)
    return core.recordDiagnostic(diagnostic, actionID)
  })
  ipcMain.handle('conversation', (event, operation, token) => {
    authorize(event)
    if (operation?.op !== 'slash.run' || typeof token !== 'string') return core.conversation(operation)
    return core.conversation(operation, (id, question) => new Promise<boolean>(resolve => {
      const finish = (answer: boolean) => {
        clearTimeout(timer)
        ipcMain.removeListener('slash-answer', receive)
        resolve(answer)
      }
      const receive = (reply: Electron.IpcMainEvent, questionID: string, answer: boolean) => {
        if (reply.sender === event.sender && id === questionID) finish(answer === true)
      }
      const timer = setTimeout(() => finish(false), 44_000)
      ipcMain.on('slash-answer', receive)
      if (event.sender.isDestroyed()) finish(false)
      else event.sender.send('slash-confirm-' + token, id, question)
    }))
  })
  const turns = new Map<Electron.WebContents, Map<string, () => void>>()
  ipcMain.handle('run-turn', (event, request, token) => {
    authorize(event)
    if (typeof token !== 'string' || !/^[A-Za-z0-9-]{1,64}$/.test(token)) throw Error('Invalid turn')
    const contents = event.sender
    let owned = turns.get(contents)
    if (!owned) {
      const created = new Map<string, () => void>()
      owned = created
      turns.set(contents, created)
      contents.once('destroyed', () => {
        for (const stop of created.values()) stop()
        turns.delete(contents)
      })
    }
    const turn = core.runTurn(request, update => {
      if (!contents.isDestroyed()) contents.send('turn-event', token, update)
    })
    owned.set(token, turn.stop)
    void turn.done.then(result => {
      owned.delete(token)
      if (!contents.isDestroyed()) contents.send('turn-ended', token, result)
    })
  })
  ipcMain.handle('unwatch-turn', (event, token) => {
    authorize(event)
    turns.get(event.sender)?.get(token)?.()
    turns.get(event.sender)?.delete(token)
  })
  // The attach button's panel: images only, as natively (ConversationComposerFlow.chooseAttachments).
  ipcMain.handle('choose-images', async event => {
    authorize(event)
    const window = BrowserWindow.fromWebContents(event.sender)
    const options: Electron.OpenDialogOptions = {
      title: 'Attach files', buttonLabel: 'Attach', properties: ['openFile', 'multiSelections'],
      filters: [{ name: 'Images', extensions: imageExtensions }]
    }
    const result = window ? await dialog.showOpenDialog(window, options) : await dialog.showOpenDialog(options)
    if (result.canceled) return { images: [], errors: [] }
    return encodeAttachments(await Promise.all(result.filePaths.slice(0, maxEncodedFiles).map(async path => ({
      name: basename(path), bytes: imageExtensions.includes(extname(path).slice(1).toLowerCase()) ? await readFile(path).catch(() => undefined) : undefined
    }))))
  })
  ipcMain.handle('encode-images', (event, files) => {
    authorize(event)
    if (!Array.isArray(files) || files.length > 64) throw Error('Invalid images')
    return encodeAttachments(files.slice(0, maxEncodedFiles).map(file => ({
      name: typeof file?.name === 'string' ? file.name.slice(0, 500) : 'image',
      bytes: file?.bytes instanceof Uint8Array && file.bytes.length <= 200_000_000 ? Buffer.from(file.bytes) : undefined
    })))
  })
  ipcMain.handle('unwatch-conversation', (event, token) => {
    authorize(event)
    const owned = watches.get(event.sender)
    owned?.get(token)?.()
    owned?.delete(token)
  })
  // The native menu bar: the app menu with Settings… (Command-comma), and the app's own Plugins
  // and Debug menus. Linux has no menu bar: its title bar carries Debug, Plugins and Settings
  // (TitleBar.svelte), and these items keep their accelerators. Command-N is New Task, as natively,
  // so New Window has no shortcut.
  // Rebuilt whenever the plugins list or Add Plugin mode changes (plugins-ipc.ts), as the native
  // Plugins menu follows its registry.
  const pluginHost = registerPluginIPC(core, authorize, {
    rebuildMenu: () => buildMenu(),
    boardWindow: () => {
      const focused = BrowserWindow.getFocusedWindow()
      return focused && boards.has(focused) ? focused : [...boards][0]
    }
  })
  // The Linux title bar draws the Plugins menu itself: its rows, and the one chosen.
  ipcMain.handle('plugins-menu', event => { authorize(event); return pluginHost.rows(openCatalog) })
  ipcMain.handle('choose-plugins-menu-item', (event, id: unknown) => {
    authorize(event)
    if (typeof id === 'string') pluginHost.choose(id, openCatalog)
  })
  async function importConversation() {
    const window = BrowserWindow.getFocusedWindow()
    if (!window) return
    const chosen = await dialog.showOpenDialog(window, {
      title: 'Import Conversation', properties: ['openFile', 'showHiddenFiles'],
      defaultPath: join(homedir(), '.claude', 'projects')
    })
    if (chosen.canceled || !chosen.filePaths.length) return
    try {
      const detail = await core.importConversation(chosen.filePaths[0])
      await dialog.showMessageBox({ message: 'Conversation imported', detail })
    } catch (error) {
      dialog.showErrorBox("Couldn't import the conversation", String(error))
    }
  }

  function buildMenu() { Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(process.platform === 'darwin' ? [{ label: 'Playhouse', submenu: [
      { role: 'about' as const },
      // CheckForUpdatesMenuItem: enabled once the build updates itself and nothing is underway.
      { id: 'check-for-updates', label: 'Check for Updates…', toolTip: 'Check GitHub for a newer Playhouse release',
        enabled: updates.state.release && !updates.state.working, click: () => void updates.perform('check') },
      { type: 'separator' as const },
      { id: 'settings', label: 'Settings…', accelerator: 'Cmd+,', click: openSettings },
      { type: 'separator' as const }, { role: 'services' as const }, { type: 'separator' as const },
      { role: 'hide' as const }, { role: 'hideOthers' as const }, { role: 'unhide' as const },
      { type: 'separator' as const }, { role: 'quit' as const }
    ] }] : []),
    { label: 'File', submenu: [
      { id: 'new-window', label: 'New Window', click: openWindow },
      { role: 'close' },
      ...(process.platform === 'darwin' ? [] : [{ role: 'quit' as const }])
    ] },
    // Select All is scoped to the view the reader is in (renderer/design/selection.ts), as in the
    // native app, rather than selecting the whole window's text.
    { label: 'Edit', submenu: [
      { role: 'undo' }, { role: 'redo' }, { type: 'separator' },
      { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'delete' }, { type: 'separator' },
      { id: 'select-all', label: 'Select All', accelerator: 'CmdOrCtrl+A',
        click: (_item, window) => { if (window instanceof BrowserWindow) window.webContents.send('select-all') } },
      { type: 'separator' },
      { id: 'search-tasks', label: 'Search Tasks', accelerator: 'CmdOrCtrl+F',
        click: (_item, window) => { if (window instanceof BrowserWindow) window.webContents.send('search-tasks') } }
    ] },
    { label: 'Plugins', submenu: pluginHost.menu(openCatalog) },
    { label: 'Debug', submenu: [
      ...(process.platform === 'darwin' ? [
        { id: 'import-conversation', label: 'Import Conversation…', click: () => void importConversation() }
      ] : []),
      { id: 'highlight-native-atoms', label: 'Highlight Native Atoms', type: 'checkbox', checked: preferences.highlightNativeAtoms,
        click: item => setHighlight(item.checked) }
    ] },
    ...(process.platform === 'darwin' ? [{ label: 'View', submenu: [{ role: 'togglefullscreen' as const }] }] : []),
    { role: 'windowMenu' },
    ...(process.platform === 'darwin' ? [{ role: 'help' as const, submenu: [] }] : [])
  ])) }
  buildMenu()
  void core.watch(appearance => {
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('changed', appearance)
  })
  void core.watchRuntime(runtime => {
    latestRuntime = runtime
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('conversation-runtime', runtime)
  })
  // The board sidebar's Agents info section (AgentUsageModel): the saved usage is read as the app
  // launches, and a window's board waits up to 1.5 seconds for that read, as the native board does
  // (BoardSidebarLaunch), so the agents' blocks come with its first frame; then the core's usage
  // watch pushes every change, and the app reads every account again once per launch (the
  // plugin's app.launched refresh). Every window gets each report.
  let latestUsage: AgentUsageReport | undefined
  let usageRead: () => void = () => {}
  const firstUsage = new Promise<void>(resolve => { usageRead = resolve })
  const showUsage = (report: AgentUsageReport) => {
    // A read and the watch answer on separate connections, so a slow refresh's report can arrive
    // after a newer pushed one (a failed sign-in, say); the older one must not replace it.
    if (latestUsage && report.generatedAt < latestUsage.generatedAt) return
    latestUsage = report
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('agent-usage', report)
  }
  const refreshUsage = () => core.agentUsage(true).then(showUsage).catch(error => console.warn(String(error)))
  void core.watchAgentUsage(showUsage, usageRead)
  void firstUsage.then(refreshUsage)
  ipcMain.handle('agent-usage', async event => {
    authorize(event)
    await Promise.race([firstUsage, new Promise(resolve => setTimeout(resolve, 1500))])
    return latestUsage ?? null
  })
  // Log in and Switch account, as the plugin runs them: Codex answers with its sign-in page, which
  // opens in the browser; every account is read again afterwards, whether or not it worked.
  ipcMain.handle('agent-account', async (event, action, provider) => {
    authorize(event)
    const result = await core.agentAccount(action, provider)
    const url = result.ok ? result.value.loginURL : undefined
    if (url && /^https?:\/\/[^\s]+$/.test(url)) void openOnDesktop(() => shell.openExternal(url)).catch(error => console.warn(String(error)))
    void refreshUsage()
    return result
  })
  ipcMain.handle('agents-info-plugin', event => {
    authorize(event)
    return core.agentsInfoPlugin()
  })
  ipcMain.handle('set-agents-info-collapsed', (event, collapsed) => {
    authorize(event)
    return core.setAgentsInfoCollapsed(collapsed)
  })
  // Token Stats, the raw input sheet and the cards' usage indicators (usage-ipc.ts).
  registerUsageHandlers(core, authorize)
  // The Skills, Rules & MCP page's catalog commands (skills.ts).
  registerSkillsHandlers(core.skills, authorize)
  // Monitor changes have their own feed (MonitorChanges), so a run or notification rereads only
  // the Monitors list, and the list is never polled.
  void core.watchMonitors(() => {
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('monitors-changed')
  })
  quitWhenTheInstallerAsks()
  const firstBoard = openWindow()
  app.on('will-quit', () => { updates.stop() })
  // The Dock icon reopens the board when no window is open, as the native app's does.
  app.on('activate', () => { if (!boards.size) openWindow() })
  // Opening the app again shows the board it already has: restored, in front and focused.
  app.on('second-instance', () => {
    const existing = [...boards].find(board => !board.isDestroyed())
    // A new board shows itself once it has drawn (ready-to-show); only an existing one is shown here.
    const win = existing ?? openWindow()
    if (win.isMinimized()) win.restore()
    if (existing && !win.isVisible()) win.show()
    if (process.platform === 'darwin') app.focus({ steal: true })
    win.focus()
  })
  // The core's plugin services hear the app launch and come to the front, as the native board
  // tells them (KanbanBoardView): the pull request mode follows Green and Merge tasks in Review.
  const appEvent = (name: 'app.focus' | 'app.launched') => core.appEvent(name).catch(error => console.warn(String(error)))
  void appEvent('app.launched')
  let focused = false
  // Launching brings the app to the front by itself, which is app.launched's news: natively the
  // app is active before the board listens for activations. Only a later return is an app.focus.
  // A launch that never took the focus (the user stayed in another app, or put the window away)
  // stops waiting for it.
  let launching = true
  firstBoard.once('minimize', () => { launching = false })
  firstBoard.once('show', () => setTimeout(() => { launching = false }, 1000))
  let focusedWindow: BrowserWindow | undefined
  let leaving: NodeJS.Timeout | undefined
  app.on('browser-window-focus', (_event, window) => {
    focusedWindow = window
    // Moving between the app's own windows isn't coming back to the app.
    clearTimeout(leaving)
    leaving = undefined
    if (focused) return
    focused = true
    if (launching) { launching = false; return }
    void appEvent('app.focus')
    // The windows' mounted plugin surfaces hear it too (PluginSurfaceView), as `.phOnAppActivation` raises it.
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('app-focus')
  })
  app.on('browser-window-blur', (_event, window) => {
    // Another window of the app already has the focus.
    if (window !== focusedWindow) return
    // No other window of the app took the focus. getFocusedWindow can still name the window losing
    // it here, so only the events decide; otherwise the app would never seem to have left.
    clearTimeout(leaving)
    leaving = setTimeout(() => { leaving = undefined; focused = false }, 100)
  })
})
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit() })
