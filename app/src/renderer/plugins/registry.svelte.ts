/**
 * The window's plugins (the native PluginRegistry): every plugin `plugin list` reports, built-ins
 * first, the open plugin editor conversations and Add Plugin mode, read again whenever the plugins
 * revision or the mode changes (main polls them and sends `plugins-changed`), so a CLI refresh,
 * enable, disable, delete or save shows at once. The placements read only active plugins (valid
 * and enabled): a disabled one gets no button or section and never runs.
 */
import type { PluginAuthoringSession, PluginRecord } from '../../api'

export const pluginRegistry = $state({
  plugins: [] as PluginRecord[],
  sessions: [] as PluginAuthoringSession[],
  addMode: false,
  revision: -1,
  loaded: false
})

let started = false
let reading: Promise<void> | undefined
/** The latest read started: an earlier one answering after it is dropped, so a stale list never replaces a newer one. */
let latestRead = 0
/** The newest revision main has announced; a read that answered with an older one reads again. */
let announced = -1
let rereadFor = -1

async function read() {
  const current = ++latestRead
  try {
    const list = await window.playhouse.pluginList()
    if (current !== latestRead) return
    // An unchanged list assigns nothing, so mounted surfaces keep their records.
    if (JSON.stringify(list.plugins) !== JSON.stringify(pluginRegistry.plugins)) pluginRegistry.plugins = list.plugins
    if (JSON.stringify(list.sessions) !== JSON.stringify(pluginRegistry.sessions)) pluginRegistry.sessions = list.sessions
    pluginRegistry.revision = list.revision
    // Read once more when the list is older than what main announced (main reads it again first).
    if (list.revision < announced && rereadFor !== announced) { rereadFor = announced; reading = read() }
  } catch (error) {
    console.warn(`plugins: ${String(error)}`)
  } finally {
    pluginRegistry.loaded = true
  }
}

/** Starts following the plugins; the first read resolves the returned promise. */
export function startPlugins(): Promise<void> {
  if (!started) {
    started = true
    window.playhouse.onPluginsChange(mode => {
      pluginRegistry.addMode = mode.enabled
      announced = Math.max(announced, mode.revision)
      if (mode.revision !== pluginRegistry.revision) reading = read()
    })
    void window.playhouse.pluginMode().then(mode => { pluginRegistry.addMode = mode.enabled }, () => {})
    reading = read()
  }
  return reading ?? Promise.resolve()
}

export function reloadPlugins(): Promise<void> {
  reading = read()
  return reading
}

export const isActive = (plugin: PluginRecord) => plugin.valid && plugin.enabled
export const isInPlace = (plugin: PluginRecord) => plugin.presentation === 'inline' || plugin.presentation === 'section'
export const hasSurface = (plugin: PluginRecord) => plugin.presentation !== 'headless'

// The placements list only installed plugins: each built-in's view (Changes, Scheduled Tasks,
// Agents info, the task card's pull request controls) is drawn by the window in its own place,
// gated on pluginActive, the way the native slots put built-ins first.

/** The active installed plugins whose entry button goes in `placement`. */
export function entryPlugins(placement: string): PluginRecord[] {
  return pluginRegistry.plugins.filter(plugin => !plugin.builtIn && isActive(plugin) && hasSurface(plugin) && plugin.placement === placement && !isInPlace(plugin))
}

/** The active installed plugins rendered in place as sections of `placement`. */
export function inlinePlugins(placement: string): PluginRecord[] {
  return pluginRegistry.plugins.filter(plugin => !plugin.builtIn && isActive(plugin) && plugin.placement === placement && plugin.presentation === 'inline')
}

/** The active installed plugins rendered as collapsible sections of `placement`, top to bottom. */
export function sectionPlugins(placement: string): PluginRecord[] {
  return pluginRegistry.plugins.filter(plugin => !plugin.builtIn && isActive(plugin) && plugin.placement === placement && plugin.presentation === 'section')
}

/** Whether the built-in or installed plugin `id` is active (a built-in's view mounts only then). */
export function pluginActive(id: string): boolean {
  const plugin = pluginRegistry.plugins.find(plugin => plugin.id === id)
  return plugin ? isActive(plugin) : !pluginRegistry.loaded
}

/** The placements whose entry and "Add here" placeholder show only an icon. */
export const iconOnly = (placement: string) => ['conversationToolbar', 'composerActions', 'taskItem'].includes(placement)

/** PluginPlacement.title. */
export const placementTitle: Record<string, string> = {
  mainSidebar: 'Main sidebar', conversationSidebar: 'Conversation sidebar', conversationToolbar: 'Conversation sidebar toolbar',
  composerActions: 'Chat input actions', taskItem: 'Task card', mainSidebarBottom: 'Main sidebar bottom'
}

/** PluginRecord.surfaceSize: the manifest's size, or the presentation's default. */
export function surfaceSize(plugin: PluginRecord): { width: number; height: number } {
  const defaults: Record<string, [number, number]> = { popover: [320, 260], modal: [520, 420], sidebar: [360, 0] }
  const [width, height] = defaults[plugin.presentation] ?? [0, 0]
  return { width: plugin.width ?? width, height: plugin.height ?? height }
}

/** PluginRecord.surfaceInset: the padding around the surface's header and content. */
export function surfaceInset(plugin: PluginRecord): number {
  switch (plugin.presentation) {
    case 'popover': return 16
    case 'sidebar': return 20
    case 'inline': return 10
    case 'modal': case 'page': return 24
    default: return 0
  }
}
