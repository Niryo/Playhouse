import { randomUUID } from 'node:crypto'
import type { Outcome, PluginAction, PluginDraftState, PluginEditorSession, PluginList, PluginRecord, PluginSurfaceFrame, PluginSurfaceOperation, PluginSurfaceSpec } from '../api'
import { task as taskRecord } from './bridge'

/**
 * Installed plugins in the Electron window (the native PluginRegistry, PluginSurfaceView and
 * PluginHost): the registry the daemon's `plugin.list` and `plugin.sessions` report, Add Plugin
 * mode and the plugins revision (`plugin.mode`), every management command the Plugins menu and the
 * CLI share (`plugin enable|disable|delete|refresh|author|edit|save|discard|restore|versions`), and
 * the live surfaces: each mounted plugin runs in the daemon's Swift plugin runtime
 * (`plugin.surface.subscribe`), which streams its node tree after every commit and each
 * `Playhouse.ui` call for the window to answer. What the renderer sends is checked here.
 */

type Request = (command: string, changed: undefined, args: Record<string, unknown>, timeout?: number) => Promise<unknown>
type Stream = (command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void,
  failed?: (error: Error) => void) => { done: Promise<unknown>; stop: () => void }

export const placements = ['mainSidebar', 'mainSidebarBottom', 'conversationSidebar', 'conversationToolbar', 'composerActions', 'taskItem'] as const
export const presentations = ['popover', 'modal', 'sidebar', 'page', 'section', 'inline', 'headless'] as const

const short = (value: unknown, maximum = 500) => typeof value === 'string' && value.length <= maximum ? value : undefined
const finite = (value: unknown) => typeof value === 'number' && Number.isFinite(value) ? value : undefined
const pluginID = (value: unknown) => {
  if (typeof value !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(value)) throw Error('Invalid plugin')
  return value
}
const taskID = (value: unknown) => {
  if (typeof value !== 'string' || !/^[0-9A-Fa-f-]{36}$/.test(value)) throw Error('Invalid task')
  return value
}
const json = (value: unknown, maximum = 1_000_000) => {
  if (value === undefined) return undefined
  if (JSON.stringify(value)?.length > maximum) throw Error('Value too large')
  return value
}

export function pluginRecord(value: unknown): PluginRecord | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const id = short(record.id, 128), name = short(record.name), placement = short(record.placement, 64), presentation = short(record.presentation, 64)
  if (!id || name === undefined || !placement || !presentation) return undefined
  const commands = Array.isArray(record.commands) ? record.commands.flatMap(command => {
    const item = (command ?? {}) as Record<string, unknown>
    const commandName = short(item.name, 100)
    return commandName ? [{ name: commandName, detail: short(item.detail, 1000) ?? '', icon: short(item.icon, 200), list: item.list === true }] : []
  }) : []
  return {
    id, name, placement, presentation,
    icon: short(record.icon, 200) ?? 'puzzlepiece.extension',
    version: finite(record.version) ?? 0,
    width: finite(record.width), height: finite(record.height),
    sourceSignature: short(record.sourceSignature, 32), folder: short(record.folder, 4096) ?? '',
    builtIn: record.builtIn === true, enabled: record.enabled !== false, valid: record.valid !== false,
    errors: Array.isArray(record.errors) ? record.errors.filter((error): error is string => typeof error === 'string').slice(0, 20) : [],
    state: record.state && typeof record.state === 'object' && !Array.isArray(record.state) ? record.state as Record<string, unknown> : {},
    commands,
    events: Array.isArray(record.events) ? record.events.filter((event): event is string => typeof event === 'string') : []
  }
}

/** A plugin editor conversation `plugin.sessions` lists (BoardTaskRecord's authoring fields). */
function authoringSession(value: unknown) {
  const record = (value ?? {}) as Record<string, unknown>
  const id = short(record.id, 64), authoredPluginID = short(record.authoredPluginID, 128)
  if (!id || !authoredPluginID) return undefined
  return { id: id.toUpperCase(), title: short(record.title, 10_000) ?? '', authoredPluginID, pluginPlacement: short(record.pluginPlacement, 64) }
}

/** A plugin editor conversation with its task record and setup choices, for the editor that opens it. */
export function editorSession(value: unknown): PluginEditorSession | undefined {
  const session = authoringSession(value)
  if (!session) return undefined
  const record = value as Record<string, unknown>
  let task
  try { task = taskRecord(value) } catch { return undefined }
  return { ...session, task: { ...task, id: session.id }, authoringName: short(record.pluginAuthoringName, 200), authoringPresentation: short(record.pluginAuthoringPresentation, 64) }
}

/** `plugin versions` as the editor's preview reads it. */
export function draftState(value: unknown): PluginDraftState {
  const record = (value ?? {}) as Record<string, unknown>
  return {
    versions: Array.isArray(record.versions) ? record.versions.filter((version): version is number => Number.isSafeInteger(version)).slice(0, 500) : [],
    hasChanges: record.hasChanges === true, installed: record.installed === true,
    draft: record.draft === undefined ? undefined : pluginRecord(record.draft), draftSignature: short(record.draftSignature, 64)
  }
}

/** The request a plugin management action sends: the CLI's own `plugin` commands. */
export function pluginActionRequest(action: PluginAction): [string, Record<string, unknown>, number] {
  const value = (action ?? {}) as Record<string, unknown>
  switch (value.op) {
    case 'enable': case 'disable': case 'delete': case 'edit': case 'save': case 'discard': case 'versions':
      return [`plugin.${value.op}`, { pluginID: pluginID(value.pluginID) }, 60_000]
    case 'restore':
      if (!Number.isSafeInteger(value.version) || (value.version as number) < 0) throw Error('Invalid version')
      return ['plugin.restore', { pluginID: pluginID(value.pluginID), version: value.version }, 60_000]
    case 'refresh': return ['plugin.refresh', {}, 60_000]
    case 'mode':
      if (typeof value.enabled !== 'boolean') throw Error('Invalid mode')
      return ['plugin.mode', { enabled: value.enabled }, 15_000]
    case 'author': {
      if (!(placements as readonly string[]).includes(value.placement as string)) throw Error('Invalid placement')
      const args: Record<string, unknown> = { placement: value.placement }
      if (value.name !== undefined) args.name = short(value.name, 200) ?? (() => { throw Error('Invalid name') })()
      if (value.presentation !== undefined) {
        if (!(presentations as readonly string[]).includes(value.presentation as string)) throw Error('Invalid presentation')
        args.presentation = value.presentation
      }
      return ['plugin.author', args, 60_000]
    }
    case 'state':
      if (typeof value.key !== 'string' || !value.key || value.key.length > 200) throw Error('Invalid key')
      return ['plugin.state.set', { pluginID: pluginID(value.pluginID), key: value.key, value: json(value.value, 200_000) ?? null }, 15_000]
    default: throw Error('Invalid plugin action')
  }
}

/** A window-only override of a surface's props (the composer's draft, the sidebar, the open diff, the chat beside a page). */
function overrides(value: unknown): Record<string, unknown> | undefined {
  if (value === undefined) return undefined
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw Error('Invalid props')
  const allowed = ['composer', 'workspace', 'sidebar', 'schedules', 'app', 'chat']
  const result: Record<string, unknown> = {}
  for (const [key, field] of Object.entries(value)) {
    if (!allowed.includes(key)) throw Error('Invalid props')
    result[key] = field
  }
  return json(result, 2_000_000) as Record<string, unknown>
}

/** The request a surface operation sends (`plugin.surface.dispatch|update|emit|answer`). */
export function surfaceRequest(surfaceID: string, operation: PluginSurfaceOperation): [string, Record<string, unknown>] {
  const value = (operation ?? {}) as Record<string, unknown>
  switch (value.op) {
    case 'dispatch':
      if (!Number.isSafeInteger(value.nodeID) || typeof value.event !== 'string' || !/^on[A-Z][A-Za-z]{0,40}$/.test(value.event)) throw Error('Invalid event')
      return ['plugin.surface.dispatch', { surfaceID, nodeID: value.nodeID, event: value.event, ...(value.value === undefined ? {} : { value: json(value.value, 1_000_000) }) }]
    case 'update':
      return ['plugin.surface.update', { surfaceID, ...(value.props === undefined ? {} : { overrides: overrides(value.props) }), reload: value.reload === true }]
    case 'emit':
      if (!['app.focus', 'app.launched', 'task.pullRequestMerged'].includes(value.name as string)) throw Error('Invalid event')
      return ['plugin.surface.emit', { surfaceID, name: value.name, payload: json(value.payload ?? {}, 100_000) }]
    case 'answer':
      if (!Number.isSafeInteger(value.callID)) throw Error('Invalid call')
      if (value.ok === false) {
        const error = (value.error ?? {}) as Record<string, unknown>
        return ['plugin.surface.answer', { surfaceID, callID: value.callID, ok: false, error: { code: short(error.code, 100) ?? 'operation_failed', message: short(error.message, 4000) ?? '' } }]
      }
      return ['plugin.surface.answer', { surfaceID, callID: value.callID, ok: true, result: json(value.result ?? null, 1_000_000) ?? null }]
    default: throw Error('Invalid surface operation')
  }
}

export function pluginOperations(request: Request, stream: Stream, ready: () => Promise<unknown>,
  outcome: <T>(run: () => Promise<T>) => Promise<Outcome<T>>) {
  /** Each plugin hears `app.launched` once per app launch, the first time one of its surfaces mounts (PluginLaunch). */
  const launched = new Set<string>()
  return {
    /** Every plugin (built-ins first), the plugins revision, and the open editor conversations. */
    async pluginList(): Promise<PluginList> {
      await ready()
      const [list, sessions] = await Promise.all([
        request('plugin.list', undefined, { includeSourceSignatures: true }, 30_000) as Promise<Record<string, unknown>>,
        request('plugin.sessions', undefined, {}) as Promise<Record<string, unknown>>
      ])
      if (!Array.isArray(list?.plugins)) throw Error('Invalid plugin list')
      return {
        revision: finite(list.revision) ?? 0,
        directory: short(list.directory, 4096) ?? '',
        plugins: list.plugins.slice(0, 500).map(pluginRecord).filter((plugin): plugin is PluginRecord => plugin !== undefined),
        sessions: (Array.isArray(sessions?.sessions) ? sessions.sessions : []).map(authoringSession)
          .filter((session): session is NonNullable<ReturnType<typeof authoringSession>> => session !== undefined)
      }
    },
    /** Add Plugin mode and the plugins revision, which the app polls to know when to list again. */
    async pluginMode(): Promise<{ enabled: boolean; revision: number }> {
      await ready()
      const result = await request('plugin.mode', undefined, { includeRevision: true }) as Record<string, unknown>
      return { enabled: result?.enabled === true, revision: finite(result?.revision) ?? 0 }
    },
    /** The plugin editor conversation `taskID` (`plugin sessions`), or undefined once it is gone. */
    async pluginSession(id: string): Promise<PluginEditorSession | undefined> {
      const wanted = taskID(id).toUpperCase()
      await ready()
      const sessions = await request('plugin.sessions', undefined, {}) as Record<string, unknown>
      return (Array.isArray(sessions?.sessions) ? sessions.sessions : []).map(editorSession).find(session => session?.id === wanted)
    },
    pluginAction(action: PluginAction): Promise<Outcome<unknown>> {
      if ((action as { op?: string })?.op === 'versions') {
        const id = pluginID((action as { pluginID?: unknown }).pluginID)
        return outcome(async () => { await ready(); return draftState(await request('plugin.versions', undefined, { pluginID: id, preview: true }, 15_000)) })
      }
      const [command, args, timeout] = pluginActionRequest(action)
      return outcome(async () => {
        await ready()
        return request(command, undefined, args, timeout)
      })
    },
    /**
     * Mounts a plugin surface in the daemon. `frame` gets each tree and host call; the returned
     * `stop` ends the subscription, which stops the plugin's runtime. Once the subscription ends
     * (the daemon went away), `ended` is called.
     */
    openSurface(spec: PluginSurfaceSpec, frame: (frame: PluginSurfaceFrame) => void, ended: (error?: string) => void) {
      const value = (spec ?? {}) as Record<string, unknown>
      const args: Record<string, unknown> = {}
      if (value.pluginID !== undefined) args.pluginID = pluginID(value.pluginID)
      else if (typeof value.page === 'string' && /^[A-Za-z][A-Za-z0-9]{0,63}$/.test(value.page)) args.page = value.page
      else throw Error('Invalid surface')
      if (value.taskID !== undefined) args.taskID = taskID(value.taskID)
      if (value.draft === true && args.pluginID) args.draft = true
      const props = overrides(value.props)
      if (props) args.overrides = props
      const surfaceID = randomUUID()
      args.surfaceID = surfaceID
      // A GUI runtime, as the window's other requests: its plugins' bridge calls run as the window's.
      args.__guiRuntime = true
      if (typeof args.pluginID === 'string' && !launched.has(args.pluginID)) {
        launched.add(args.pluginID)
        args.launched = true
      }
      let watch: ReturnType<Stream> | undefined
      let stopped = false
      let failure: string | undefined
      void ready().then(() => {
        if (stopped) return
        watch = stream('plugin.surface.subscribe', args, (type, payload) => {
          if (type === 'plugin_surface_tree' || type === 'plugin_surface_host_call') frame({ type, payload } as PluginSurfaceFrame)
        }, error => { failure = error.message })
        void watch.done.then(() => { if (!stopped) ended(failure) })
      }, error => ended(String(error)))
      return {
        surfaceID,
        stop() { stopped = true; watch?.stop() }
      }
    },
    surface(surfaceID: string, operation: PluginSurfaceOperation): Promise<Outcome<unknown>> {
      const [command, args] = surfaceRequest(surfaceID, operation)
      return outcome(async () => {
        await ready()
        return request(command, undefined, args, 60_000)
      })
    }
  }
}
