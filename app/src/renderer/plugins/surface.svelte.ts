/**
 * A live plugin surface: one plugin (or catalog page) running in the daemon's Swift plugin
 * runtime, as the native PluginSurfaceView runs it in-process. The daemon streams the node tree
 * after each commit, which this keeps with structural sharing (a node whose ID, update count, text
 * and children are unchanged stays the same object, so only the atoms a commit touched redraw),
 * and each `Playhouse.ui` call, which `host` answers. Atom events go back with `dispatch`.
 */
import type { PluginSurfaceFrame, PluginSurfaceSpec } from '../../api'
import type { PluginNode } from '../atoms/types'

export type HostCall = { callID: number; kind: string; name: string; arguments: any }
export type HostAnswer = { ok: true; result?: unknown } | { ok: false; error: { code: string; message: string } }
export type CommitSummary = { number: number; ops: string[]; touchedNodes: number[] }

const live = new Map<string, LiveSurface>()
let listening = false

function listen() {
  if (listening) return
  listening = true
  window.playhouse.onPluginSurface((token, frame) => live.get(token)?.receive(frame))
}

/** `next` with every subtree equal to `previous`'s kept as `previous`'s object. */
function share(previous: PluginNode | undefined, next: PluginNode): PluginNode {
  if (!previous || previous.id !== next.id || previous.type !== next.type) return next
  const children = next.children?.map(child => share(previous.children?.find(candidate => candidate.id === child.id), child))
  const same = previous.updates === next.updates && previous.text === next.text &&
    (previous.children?.length ?? 0) === (children?.length ?? 0) &&
    (children ?? []).every((child, index) => child === previous.children?.[index])
  if (same) return previous
  return children ? { ...next, children } : next
}

export class LiveSurface {
  tree = $state.raw<PluginNode | null>(null)
  commit = $state.raw<CommitSummary | null>(null)
  errors = $state.raw<string[]>([])
  /** Set once the daemon ended the surface (it went away, or refused the plugin). */
  ended = $state<string | undefined>()
  /** Whether the first tree came. */
  ready = $state(false)
  /** Answers the plugin's `Playhouse.ui` calls in the window showing it. */
  host: (call: HostCall) => Promise<HostAnswer> = async () => ({ ok: false, error: { code: 'unavailable', message: 'This window can\u2019t answer the call.' } })
  private token = ''

  constructor(readonly spec: PluginSurfaceSpec) {}

  open() {
    listen()
    this.token = crypto.randomUUID()
    live.set(this.token, this)
    this.ended = undefined
    void window.playhouse.openPluginSurface(this.token, $state.snapshot(this.spec) as PluginSurfaceSpec).catch(error => { this.ended = String(error) })
  }

  close() {
    if (!this.token) return
    live.delete(this.token)
    void window.playhouse.closePluginSurface(this.token)
    this.token = ''
  }

  /** Restarts the plugin (after the daemon came back, or its script changed). */
  reopen() {
    this.close()
    this.tree = null
    this.commit = null
    this.ready = false
    this.open()
  }

  receive(frame: PluginSurfaceFrame) {
    if (frame.type === 'plugin_surface_tree') {
      const { tree, commit, errors } = frame.payload
      if (tree) this.tree = share(this.tree ?? undefined, tree)
      // Host replies and pointer events can publish a tree without a new render.
      if (commit || !tree) this.commit = commit
      this.errors = errors
      this.ready = true
    } else if (frame.type === 'plugin_surface_host_call') {
      const call = frame.payload
      const token = this.token
      void this.host(call).then(
        answer => answer,
        error => ({ ok: false as const, error: { code: 'operation_failed', message: String(error?.message ?? error) } })
      ).then(answer => {
        if (this.token === token) void window.playhouse.pluginSurface(token, { op: 'answer', callID: call.callID, ...answer } as never)
      })
    } else if (frame.type === 'plugin_surface_ended') {
      this.ended = frame.payload.error ?? 'The plugin stopped.'
      if (frame.payload.error) this.errors = [frame.payload.error]
    }
  }

  dispatch = (node: PluginNode, event: string, value?: unknown) => {
    if (!this.token) return
    void window.playhouse.pluginSurface(this.token, { op: 'dispatch', nodeID: node.id, event, ...(value === undefined ? {} : { value }) })
  }

  /** The window's part of the plugin's props (the composer's draft, the sidebar's state). */
  update(props: Record<string, unknown>) {
    if (!this.token) return
    this.spec.props = props
    void window.playhouse.pluginSurface(this.token, { op: 'update', props })
  }

  emit(name: 'app.focus' | 'app.launched' | 'task.pullRequestMerged', payload: Record<string, unknown> = {}) {
    if (!this.token) return
    void window.playhouse.pluginSurface(this.token, { op: 'emit', name, payload })
  }
}

type Kept = { surface: LiveSurface; holders: number; version: string; expiry?: ReturnType<typeof setTimeout> }
const kept = new Map<string, Kept>()

/**
 * PluginRuntimeKeepAlive: a task card's plugin keeps running while its card is rebuilt in another
 * column, so it hears its task's move. A surface released by every view stops after 2 seconds
 * unless a view takes it over; an edited plugin (a new version) starts afresh.
 */
export function acquireSurface(key: string | undefined, version: string, spec: PluginSurfaceSpec): LiveSurface {
  if (!key) {
    const surface = new LiveSurface(spec)
    surface.open()
    return surface
  }
  const entry = kept.get(key)
  if (entry && entry.version === version) {
    if (entry.expiry) clearTimeout(entry.expiry)
    entry.expiry = undefined
    entry.holders++
    return entry.surface
  }
  entry?.surface.close()
  const surface = new LiveSurface(spec)
  surface.open()
  kept.set(key, { surface, holders: 1, version })
  return surface
}

export function releaseSurface(key: string | undefined, surface: LiveSurface) {
  if (!key) { surface.close(); return }
  const entry = kept.get(key)
  if (!entry || entry.surface !== surface) { surface.close(); return }
  entry.holders = Math.max(0, entry.holders - 1)
  if (entry.holders === 0) {
    entry.expiry = setTimeout(() => {
      if (kept.get(key) !== entry || entry.holders > 0) return
      kept.delete(key)
      entry.surface.close()
    }, 2000)
  }
}
