<!--
  The board sidebar's Monitors entry, its popover and its sheets (MonitorsSidebar, MonitorEditor
  and MonitorNotificationHistory), from the same atoms. The list is read when the window opens and
  again only when the daemon reports a monitor change (main's monitor watch, MonitorChanges), never
  on a timer. Every change runs the daemon's `monitor` command the CLI runs. Opening a monitor's
  history reads it and marks what it read as read; the popover's counts never mark anything.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { MonitorNotification, MonitorOperation, MonitorRecord } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import type { PluginNode } from '../../atoms/types'
  import { TreeBuilder } from '../board/model'
  import {
    editorContent, editorState, entry, historyContent, newConfiguration, popoverContent, removeContent, savedConfiguration,
    sheetHeight, sheetTitle, type EditorState, type Sheet
  } from './model'

  let { covered }: { covered: boolean } = $props()

  let monitors: MonitorRecord[] = $state([])
  let loaded = $state(false)
  let shown = $state(false)
  let error: string | undefined = $state()
  let sheet: Sheet | undefined = $state()
  let history: MonitorNotification[] = $state([])
  let historyError: string | undefined = $state()
  let expanded: MonitorNotification | undefined = $state()
  let editor: EditorState | undefined = $state()
  let needsLoginItemsApproval = $state(false)
  let home = ''

  const failure = (value: unknown) => value instanceof Error ? value.message : String(value)
  async function run(operation: MonitorOperation) {
    return window.playhouse.monitor(operation)
  }

  /** Reads the list, keeping the shown one when nothing in it changed. */
  let reading: Promise<void> | undefined
  let again = false
  async function refresh(): Promise<void> {
    if (reading) { again = true; return reading }
    reading = (async () => {
      do {
        again = false
        const result = await run({ op: 'list' }).catch(failed => ({ ok: false as const, message: failure(failed) }))
        if (result.ok) {
          const next = result.value as MonitorRecord[]
          if (JSON.stringify(next) !== JSON.stringify($state.snapshot(monitors))) monitors = next
          loaded = true
        } else error = result.message
      } while (again)
    })().finally(() => { reading = undefined })
    return reading
  }

  onMount(() => {
    void window.playhouse.homeDirectory().then(path => { home = path }).catch(() => {})
    void refresh()
    return window.playhouse.onMonitorsChange(() => void refresh())
  })

  // The Login Items notice reads the scheduler's login item as the popover opens.
  $effect(() => {
    if (!shown || covered) return
    void window.playhouse.schedulerAgent().then(agent => { needsLoginItemsApproval = agent.needsLoginItemsApproval }).catch(() => {})
  })

  function open(next: Sheet) {
    shown = false
    historyError = undefined
    expanded = undefined
    sheet = next
  }

  function dismiss() {
    sheet = undefined
    history = []
    expanded = undefined
    editor = undefined
  }

  function openEditor(monitor?: MonitorRecord) {
    editor = editorState(monitor ? $state.snapshot(monitor.configuration) : newConfiguration(home))
    open({ kind: 'editor', monitor })
    if (editor.configuration.model) void loadModels()
  }

  async function openHistory(monitor: MonitorRecord) {
    open({ kind: 'history', monitor })
    const result = await run({ op: 'history', monitorID: monitor.id })
    if (sheet?.kind !== 'history' || sheet.monitor.id !== monitor.id) return
    if (!result.ok) { historyError = result.message; return }
    history = result.value as MonitorNotification[]
    // Marks read only what it read: a notification published meanwhile stays unread.
    const through = history[0]?.id
    if (through !== undefined) {
      const marked = await run({ op: 'mark-read', monitorID: monitor.id, through })
      if (!marked.ok) historyError = marked.message
    }
  }

  async function change(operation: MonitorOperation, closeSheet = false) {
    const result = await run(operation)
    // The rows (and an editor opened from one) show the change at once, not on the next change signal.
    if (result.ok) await refresh()
    if (result.ok) {
      error = undefined
      if (closeSheet) dismiss()
    } else {
      error = result.message
      if (closeSheet) { dismiss(); shown = true }
    }
  }

  function menu(monitor: MonitorRecord, action: string) {
    if (action === 'edit') openEditor(monitor)
    else if (action === 'remove') open({ kind: 'remove', monitor })
    else if (action === 'run-now' || action === 'enable' || action === 'disable') void change({ op: action, monitorID: monitor.id })
  }

  /** The prompt action's model catalog for the editor's provider and working directory. */
  async function loadModels() {
    const state = editor
    if (!state) return
    const provider = state.configuration.provider ?? 'codex'
    const directory = state.configuration.workingDirectory
    const result = await run({ op: 'models', provider, workingDirectory: directory })
    // As natively, a catalog that can't be read leaves the picker with the default and a custom ID.
    if (!result.ok) console.warn(`Monitor models for ${provider}: ${result.message}`)
    if (!result.ok || editor !== state || (state.configuration.provider ?? 'codex') !== provider || state.configuration.workingDirectory !== directory) return
    state.models = { directory, models: (result.value as { id: string; name: string }[]).filter(model => model.id && model.id !== 'default') }
  }

  async function save() {
    const state = editor
    if (!state || state.saving || sheet?.kind !== 'editor') return
    const monitor = sheet.monitor
    const configuration = savedConfiguration($state.snapshot(state) as EditorState)
    state.saving = true
    state.error = undefined
    const result = await run(monitor ? { op: 'edit', monitorID: monitor.id, configuration } : { op: 'create', configuration })
    if (!result.ok) { state.saving = false; state.error = result.message; return }
    await refresh()
    state.saving = false
    if (editor !== state) return
    dismiss()
    shown = true
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const popoverActions = {
      toggle: () => { shown = !shown },
      newMonitor: () => openEditor(),
      openLoginItems: () => void window.playhouse.openLoginItems(),
      openHistory: (monitor: MonitorRecord) => void openHistory(monitor),
      menu
    }
    const isShown = shown && !covered
    // Keyed down to each row's menu, so a list update keeps the popover and an open menu in place.
    const popover = b.keyed('monitors-popover-presenter', 'Popover', { isPresented: isShown, arrowEdge: 'trailing', width: 416, inset: 0, spacing: 0, fillWidth: true }, [
      entry(b, monitors, isShown, popoverActions),
      popoverContent(b, { monitors, loaded, error, needsLoginItemsApproval }, popoverActions)
    ], event => { if (event === 'onDismiss') shown = false }, ['onDismiss'])
    let content: PluginNode[] = []
    if (sheet?.kind === 'editor' && editor) {
      const state = editor
      content = editorContent(b, state, {
        change: () => {},
        save: () => void save(),
        toggleModelPicker: () => {
          state.modelPickerOpen = !state.modelPickerOpen
          if (state.modelPickerOpen) void loadModels()
        },
        dismissModelPicker: () => { state.modelPickerOpen = false },
        selectProvider: provider => {
          if (provider === (state.configuration.provider ?? 'codex')) return
          state.configuration.provider = provider as EditorState['configuration']['provider']
          state.configuration.model = undefined
          state.models = undefined
          state.modelPickerOpen = false
        }
      })
    } else if (sheet?.kind === 'history') {
      content = historyContent(b, { messages: history, error: historyError, expanded }, { expand: message => { expanded = message } })
    } else if (sheet?.kind === 'remove') {
      const monitor = sheet.monitor
      content = removeContent(b, monitor, () => void change({ op: 'remove', monitorID: monitor.id }, true))
    }
    const tree = b.keyed('monitor-modal', 'Modal', {
      isPresented: sheet !== undefined, width: 520, height: sheet ? sheetHeight(sheet) : undefined, title: sheet ? sheetTitle(sheet) : undefined,
      testID: 'monitor-modal', fillWidth: true
    }, [popover, ...content], event => { if (event === 'onDismiss') dismiss() }, ['onDismiss'])
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
