import { BrowserWindow, ipcMain, nativeImage, type MenuItemConstructorOptions, type NativeImage, type WebContents } from 'electron'
import type { PluginAction, PluginList, PluginMenuRow, PluginRecord, PluginSurfaceOperation, PluginSurfaceSpec } from '../api'
import type { pluginOperations } from './plugins'

type Plugins = ReturnType<typeof pluginOperations>

/** The titles PluginPlacement and PluginPresentation give the Plugins menu. */
const placementTitles: Record<string, string> = {
  mainSidebar: 'Main sidebar', conversationSidebar: 'Conversation sidebar', conversationToolbar: 'Conversation sidebar toolbar',
  composerActions: 'Chat input actions', taskItem: 'Task card', mainSidebarBottom: 'Main sidebar bottom'
}

/** A menu row's icon box in points: each symbol is centered in it, so every title starts at one inset. */
const menuIconSize = { width: 18, height: 16 }
/**
 * createFromNamedImage draws a symbol several times a menu row's size, in the display's pixels: twice
 * as many on a Retina display. The square symbol's width tells which, and is this wide in a menu row.
 */
const menuSquareWidth = 15.4

/** A symbol at the menu's size, drawn for both display scales. */
function menuSized(symbol: NativeImage): NativeImage {
  const { width, height } = symbol.getSize()
  const menuIconScale = menuSquareWidth / nativeImage.createFromNamedImage('square').getSize().width
  const fit = Math.min(menuIconScale, menuIconSize.width / width, menuIconSize.height / height)
  const icon = nativeImage.createEmpty()
  for (const scaleFactor of [1, 2]) {
    const box = { width: menuIconSize.width * scaleFactor, height: menuIconSize.height * scaleFactor }
    const drawn = symbol.resize({ width: Math.round(width * fit * scaleFactor), height: Math.round(height * fit * scaleFactor), quality: 'best' })
    const size = drawn.getSize()
    const source = drawn.toBitmap({ scaleFactor: 1 }), row = size.width * 4
    const pixels = Buffer.alloc(box.width * box.height * 4)
    const left = Math.floor((box.width - size.width) / 2), top = Math.floor((box.height - size.height) / 2)
    for (let y = 0; y < size.height; y++) source.copy(pixels, ((top + y) * box.width + left) * 4, y * row, (y + 1) * row)
    icon.addRepresentation({ scaleFactor, ...box, buffer: nativeImage.createFromBitmap(pixels, box).toPNG() })
  }
  return icon
}

/**
 * The SF Symbol a Plugins menu row leads with, as PluginsMenuContent's AtomMenu icon: a template
 * image the menu draws in its text color (macOS only; the Linux title bar draws the bundled glyph).
 */
const menuIcons = new Map<string, NativeImage | undefined>()
function menuIcon(name: string): NativeImage | undefined {
  if (process.platform !== 'darwin' || !/^[a-z0-9.]{1,120}$/.test(name)) return undefined
  if (!menuIcons.has(name)) {
    const symbol = nativeImage.createFromNamedImage(name)
    const image = symbol.isEmpty() ? undefined : menuSized(symbol)
    image?.setTemplateImage(true)
    menuIcons.set(name, image)
  }
  return menuIcons.get(name)
}

/** A Plugins menu row: `symbol` names the icon and `testID` the row for the Linux title bar's menu. */
type PluginMenuItem = Omit<MenuItemConstructorOptions, 'submenu'> & { symbol?: string; testID?: string; submenu?: PluginMenuItem[] }

/**
 * The main process's half of installed plugins: the IPC the renderer's plugin host calls, the
 * live surfaces each window owns (stopped with the window), the plugins revision and Add Plugin
 * mode (polled once a second, as the native window observes their settings, and broadcast as
 * `plugins-changed`), and the Plugins menu (PluginsMenuContent), rebuilt when the list changes.
 */
export function registerPluginIPC(plugins: Plugins, authorize: (event: Electron.IpcMainInvokeEvent) => void,
  options: { rebuildMenu: () => void; boardWindow: () => BrowserWindow | undefined }) {
  const surfaces = new Map<WebContents, Map<string, () => void>>()
  let list: PluginList | undefined
  let mode = { enabled: false, revision: -1 }

  /**
   * The latest list read started: one answering after a later one is dropped, so a stale list never
   * replaces a newer one, and its caller waits for the later one, so nobody goes on with a stale list.
   */
  let listRead = 0
  let latestRead: Promise<void> | undefined
  async function reloadList() {
    latestRead = readList()
    for (let awaited: Promise<void> | undefined; awaited !== latestRead;) await (awaited = latestRead)
  }
  async function readList() {
    const current = ++listRead
    try {
      const next = await plugins.pluginList()
      if (current !== listRead) return
      // The menu shows the plugins and the editors, not the revision: a refresh that changed
      // nothing leaves it (and a submenu open in it) alone, as the native menu stays open.
      const shown = (value: PluginList | undefined) => JSON.stringify(value && [value.plugins, value.sessions])
      const changed = shown(next) !== shown(list)
      list = next
      if (changed) options.rebuildMenu()
    } catch (error) {
      console.warn(`plugins: ${String(error)}`)
    }
  }
  function broadcast() {
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('plugins-changed', mode)
  }
  async function poll() {
    try {
      const next = await plugins.pluginMode()
      if (next.enabled === mode.enabled && next.revision === mode.revision) return
      const revised = next.revision !== mode.revision
      mode = next
      if (revised) await reloadList()
      else options.rebuildMenu()
      broadcast()
    } catch {
      // The daemon is restarting; the next poll reads it again.
    }
  }
  void poll()
  const timer = setInterval(() => { if (BrowserWindow.getAllWindows().length) void poll() }, 1000)
  timer.unref?.()

  /** Sends a command to the focused board window (opening an editor, confirming a delete). */
  function toBoard(command: Record<string, unknown>) {
    options.boardWindow()?.webContents.send('plugin-command', command)
  }
  /** Runs a management action; a failure the window doesn't show itself (`quiet`) comes up as an alert. */
  async function act(action: PluginAction, quiet = false) {
    const result = await plugins.pluginAction(action)
    if (!result.ok && !quiet) toBoard({ name: 'alert', title: 'The plugin action failed', message: result.message })
    await poll()
    await reloadList()
    broadcast()
    return result
  }
  async function edit(pluginID: string) {
    // An editor already open opens at once; the daemon's draft refresh follows (PluginManagement.edit).
    const existing = list?.sessions.find(session => session.authoredPluginID === pluginID)
    if (existing) toBoard({ name: 'edit', taskID: existing.id })
    const result = await plugins.pluginAction({ op: 'edit', pluginID })
    if (!result.ok) return toBoard({ name: 'alert', title: 'The plugin editor couldn\u2019t open', message: result.message })
    const task = (result.value as { task?: { id?: string } })?.task
    if (task?.id && task.id.toUpperCase() !== existing?.id) toBoard({ name: 'edit', taskID: task.id.toUpperCase() })
    await reloadList()
  }

  ipcMain.handle('plugin-list', async event => {
    authorize(event)
    // A list older than the revision last announced is read again first.
    if (!list || list.revision < mode.revision) await reloadList()
    return list ?? plugins.pluginList()
  })
  ipcMain.handle('plugin-mode', event => { authorize(event); return mode.revision < 0 ? plugins.pluginMode() : mode })
  ipcMain.handle('plugin-action', async (event, action: PluginAction) => {
    authorize(event)
    const op = (action as { op?: string })?.op
    if (op === 'edit') {
      await edit((action as { pluginID: string }).pluginID)
      return { ok: true, value: null }
    }
    // The plugin editor's reads, polled while it shows: nothing changes, so nothing is reread.
    if (op === 'session') {
      try { return { ok: true, value: await plugins.pluginSession((action as { taskID: string }).taskID) ?? null } }
      catch (error) { return { ok: false, message: error instanceof Error ? error.message : String(error) } }
    }
    if (op === 'versions') return plugins.pluginAction(action)
    // The editor's Publish, Discard and Restore show their own failure (PluginAuthoringPreview's alert).
    return act(action, op === 'save' || op === 'discard' || op === 'restore')
  })
  ipcMain.handle('open-plugin-surface', (event, token: unknown, spec: PluginSurfaceSpec) => {
    authorize(event)
    if (typeof token !== 'string' || !/^[A-Za-z0-9-]{1,80}$/.test(token)) throw Error('Invalid surface')
    const contents = event.sender
    let owned = surfaces.get(contents)
    if (!owned) {
      owned = new Map()
      surfaces.set(contents, owned)
      contents.once('destroyed', () => {
        for (const stop of surfaces.get(contents)?.values() ?? []) stop()
        surfaces.delete(contents)
      })
    }
    owned.get(token)?.()
    const send = (frame: unknown) => { if (!contents.isDestroyed()) contents.send('plugin-surface-frame', token, frame) }
    const surface = plugins.openSurface(spec, send, error => send({ type: 'plugin_surface_ended', payload: { error } }))
    surfaceIDs.set(token, surface.surfaceID)
    owned.set(token, () => { surface.stop(); surfaceIDs.delete(token) })
  })
  const surfaceIDs = new Map<string, string>()
  ipcMain.handle('close-plugin-surface', (event, token: unknown) => {
    authorize(event)
    if (typeof token !== 'string') return
    surfaces.get(event.sender)?.get(token)?.()
    surfaces.get(event.sender)?.delete(token)
  })
  ipcMain.handle('plugin-surface', (event, token: unknown, operation: PluginSurfaceOperation) => {
    authorize(event)
    const surfaceID = typeof token === 'string' && surfaces.get(event.sender)?.has(token) ? surfaceIDs.get(token) : undefined
    if (!surfaceID) return { ok: false, message: 'The plugin surface is closed.', code: 'not_found' }
    return plugins.surface(surfaceID, operation)
  })

  function pluginItem(plugin: PluginRecord, installed: boolean): PluginMenuItem {
    const placement = plugin.presentation === 'headless' ? 'Headless (slash commands only)' : placementTitles[plugin.placement] ?? plugin.placement
    const items: PluginMenuItem[] = []
    if (installed && plugin.errors[0]) items.push({ id: `plugin-${plugin.id}-error`, label: plugin.errors[0], enabled: false })
    items.push({
      id: `plugin-${plugin.id}-enable`, testID: `plugins-menu-enable-${plugin.id}`, label: plugin.enabled ? 'Disable' : 'Enable', toolTip: plugin.enabled ? 'Hide this plugin and stop running it' : 'Show and run this plugin again',
      click: () => void act({ op: plugin.enabled ? 'disable' : 'enable', pluginID: plugin.id })
    })
    if (installed) {
      items.push(
        { id: `plugin-${plugin.id}-edit`, testID: `plugins-menu-edit-${plugin.id}`, label: 'Edit\u2026', toolTip: 'Open this plugin\u2019s editor', click: () => void edit(plugin.id) },
        { id: `plugin-${plugin.id}-delete`, testID: `plugins-menu-delete-${plugin.id}`, label: 'Delete\u2026', toolTip: 'Delete this plugin\u2019s folder',
          click: () => toBoard({ name: 'confirm-delete', pluginID: plugin.id, title: `Delete the plugin ${plugin.name}?`, message: `Its folder is removed: ${plugin.folder}` }) },
        { id: `plugin-${plugin.id}-settings`, testID: `plugins-menu-settings-${plugin.id}`, label: 'Settings\u2026', toolTip: 'Plugin settings are not available yet', enabled: false }
      )
    }
    // A row leads with its plugin's icon, or a warning for a plugin that doesn't load.
    const symbol = plugin.valid ? plugin.icon : 'exclamationmark.triangle'
    return { id: `plugin-${plugin.id}`, testID: `plugins-menu-plugin-${plugin.id}`, label: `${plugin.name} \u2014 ${placement}${plugin.enabled ? '' : ' (Disabled)'}`,
      symbol, icon: menuIcon(symbol), submenu: items }
  }

  /** The Plugins menu's rows (PluginsMenuContent), for the macOS menu bar and the Linux title bar. */
  function menuItems(openCatalog: () => void): PluginMenuItem[] {
    const builtIns = list?.plugins.filter(plugin => plugin.builtIn) ?? []
    const installed = list?.plugins.filter(plugin => !plugin.builtIn) ?? []
    const unsaved = list?.sessions.filter(session => !list?.plugins.some(plugin => plugin.id === session.authoredPluginID)) ?? []
    const items: PluginMenuItem[] = [
      { id: 'plugin-add-mode', testID: 'plugins-menu-add-mode', label: 'Add Plugin Mode', type: 'checkbox', checked: mode.enabled, toolTip: 'Show where a new plugin\u2019s button can go',
        click: () => void act({ op: 'mode', enabled: !mode.enabled }) },
      { id: 'plugin-catalog', testID: 'open-plugin-catalog', label: 'Plugin Catalog', toolTip: 'Open the Plugin Catalog', click: openCatalog }
    ]
    if (builtIns.length) items.push({ type: 'separator' }, { label: 'Built-in Plugins', enabled: false }, ...builtIns.map(plugin => pluginItem(plugin, false)))
    if (installed.length) items.push({ type: 'separator' }, { label: 'Installed Plugins', enabled: false }, ...installed.map(plugin => pluginItem(plugin, true)))
    if (unsaved.length) {
      items.push({ type: 'separator' }, { label: 'Unsaved Plugins', enabled: false }, ...unsaved.map(session => ({
        id: `plugin-${session.authoredPluginID}`, testID: `plugins-menu-plugin-${session.authoredPluginID}`, symbol: 'square.dashed', icon: menuIcon('square.dashed'),
        label: `${session.title} \u2014 ${placementTitles[session.pluginPlacement ?? ''] ?? session.pluginPlacement ?? ''} (Unsaved)`,
        submenu: [
          { id: `plugin-${session.authoredPluginID}-edit`, testID: `plugins-menu-edit-${session.authoredPluginID}`, label: 'Edit\u2026', toolTip: 'Open this plugin\u2019s editor', click: () => void edit(session.authoredPluginID) },
          { id: `plugin-${session.authoredPluginID}-delete`, testID: `plugins-menu-delete-${session.authoredPluginID}`, label: 'Delete\u2026', toolTip: 'Delete this unsaved plugin and its conversation',
            click: () => toBoard({ name: 'confirm-delete', pluginID: session.authoredPluginID, title: `Delete the plugin ${session.title}?`, message: 'It was never saved. Its draft and editor conversation are removed.' }) }
        ]
      } satisfies PluginMenuItem)))
    }
    items.push({ type: 'separator' }, { id: 'plugin-reload', testID: 'plugins-menu-reload', label: 'Reload Plugins', toolTip: 'Read the plugins folder again', click: () => void act({ op: 'refresh' }) })
    return items
  }

  /** The rows as the renderer draws them, without their actions, which `choose` runs by ID. */
  const menuRow = (item: PluginMenuItem): PluginMenuRow => ({
    id: item.id, label: item.label ?? '', help: item.toolTip, testID: item.testID, icon: item.symbol, separator: item.type === 'separator',
    enabled: item.enabled !== false, checked: item.type === 'checkbox' ? item.checked === true : undefined, submenu: item.submenu?.map(menuRow)
  })
  const menuItem = (items: PluginMenuItem[], id: string): PluginMenuItem | undefined => {
    for (const item of items) {
      const found = item.id === id ? item : item.submenu && menuItem(item.submenu, id)
      if (found) return found
    }
    return undefined
  }

  return {
    /** The menu bar's Plugins menu. */
    menu: (openCatalog: () => void) => menuItems(openCatalog) as MenuItemConstructorOptions[],
    /** The Linux title bar's Plugins menu, which the renderer draws. */
    rows: (openCatalog: () => void) => menuItems(openCatalog).map(menuRow),
    /** Runs the row with `id`, as a click in the menu bar does. */
    choose(id: string, openCatalog: () => void) {
      const item = menuItem(menuItems(openCatalog), id)
      if (item?.click && item.enabled !== false) (item.click as () => void)()
    },
    reload: () => reloadList().then(broadcast)
  }
}
