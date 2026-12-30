import type { MonitorConfiguration, MonitorEventTrigger, MonitorModel, MonitorNotification, MonitorRecord } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import { modelPicker, type ComposerItem } from '../composer/model'
import { AppShortcut } from '../shortcuts'
import type { TreeBuilder } from '../board/model'

/**
 * The board sidebar's Monitors entry, its popover, and the sheets it presents, as atom trees built
 * the way the native MonitorsSidebar and MonitorEditor compose atoms, with their identifiers.
 */

/** PlayhouseEventName.names: the app events a monitor can follow, and `*` for all of them. */
export const appEvents = ['task.created', 'task.updated', 'task.deleted', 'task.statusChanged', 'task.done', 'task.pullRequestMerged',
  'app.focus', 'app.launched', 'plugin.stateChanged', 'agent.finished']
export const allEvents = '*'
export const providers = [{ id: 'codex', name: 'Codex' }, { id: 'claude', name: 'Claude' }, { id: 'opencode', name: 'OpenCode' }] as const
const efforts = [{ value: 'low', label: 'Low' }, { value: 'medium', label: 'Medium' }, { value: 'high', label: 'High' }, { value: 'xhigh', label: 'Extra High' }]

const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' })
const timeFormat = new Intl.DateTimeFormat(undefined, { timeStyle: 'short' })
/** `formatted(date: .abbreviated, time: .shortened)`: "Dec 26, 2026 at 9:12 PM". */
export function runDate(iso: string): string {
  const date = new Date(iso)
  return `${dateFormat.format(date)} at ${timeFormat.format(date)}`
}

export type Sheet =
  | { kind: 'editor'; monitor?: MonitorRecord }
  | { kind: 'history'; monitor: MonitorRecord }
  | { kind: 'remove'; monitor: MonitorRecord }

export function sheetTitle(sheet: Sheet): string {
  if (sheet.kind === 'editor') return sheet.monitor ? 'Edit Monitor' : 'New Monitor'
  if (sheet.kind === 'history') return sheet.monitor.configuration.name
  return 'Remove Monitor?'
}
export const sheetHeight = (sheet: Sheet) => sheet.kind === 'editor' ? 590 : sheet.kind === 'history' ? 390 : 155

export type PopoverActions = {
  toggle: () => void
  newMonitor: () => void
  openLoginItems: () => void
  openHistory: (monitor: MonitorRecord) => void
  menu: (monitor: MonitorRecord, action: string) => void
}

function button(b: TreeBuilder, title: string, testID: string, action: () => void): PluginNode {
  return b.node('Button', { style: 'automatic', testID }, [b.node('Text', { text: title, size: 12 })],
    event => { if (event === 'onPress') action() }, ['onPress'])
}

/** The sidebar entry: Monitors with its eye, and the unread count of every monitor. */
export function entry(b: TreeBuilder, monitors: MonitorRecord[], shown: boolean, actions: PopoverActions): PluginNode {
  const unread = monitors.reduce((sum, monitor) => sum + monitor.unreadCount, 0)
  return b.node('Button', {
    testID: 'monitors-sidebar', label: unread > 0 ? `Monitors, ${unread} unread` : 'Monitors',
    help: 'Set up recurring checks and jobs', fillWidth: true
  }, [
    b.node('Stack', { axis: 'h', spacing: 8, align: 'leading', fill: 'accent', fillOpacity: shown ? 0.14 : 0, cornerRadius: 8, fillWidth: true, paddingX: 12, paddingY: 9 }, [
      b.node('Label', { text: 'Monitors', icon: 'eye', size: 12, weight: 'medium' }),
      b.node('Spacer'),
      ...(unread > 0 ? [b.node('Text', { text: String(unread), size: 11, weight: 'semibold', color: 'accent', testID: 'monitors-unread' })] : [])
    ])
  ], event => { if (event === 'onPress') actions.toggle() }, ['onPress'])
}

function indicator(b: TreeBuilder, monitor: MonitorRecord): PluginNode {
  const id = monitor.id
  if (monitor.running && monitor.enabled) {
    return b.node('Spinner', { size: 'mini', testID: `monitor-indicator-running-${id}`, label: 'Poll running', width: 16 })
  }
  const [state, label, color] = !monitor.enabled && !monitor.completed ? ['idle', 'Monitor disabled', 'secondary']
    : monitor.error ? ['failed', monitor.error, 'red']
      : !monitor.lastRun ? ['idle', 'No polls yet', 'secondary'] : ['success', 'No poll error', 'green']
  return b.node('Icon', { name: 'circle.fill', size: 8, color, testID: `monitor-indicator-${state}-${id}`, label, help: label, width: 16 })
}

function row(b: TreeBuilder, monitor: MonitorRecord, actions: PopoverActions): PluginNode {
  const id = monitor.id
  const state = monitor.running ? 'Running' : monitor.completed ? 'Done' : monitor.enabled ? 'Enabled' : 'Disabled'
  const lastRun = monitor.lastRun ? runDate(monitor.lastRun) : 'Never run'
  const details: PluginNode[] = [
    b.node('PressArea', { spacing: 3, pointer: true, testID: `monitor-open-${id}`, fillWidth: true }, [
      b.node('Text', { text: monitor.configuration.name, size: 13, weight: 'semibold', testID: `monitor-name-${id}`, fillWidth: true }),
      b.node('Text', { text: `${state} · ${lastRun}`, size: 11, color: 'secondary', testID: `monitor-status-${id}` })
    ], event => { if (event === 'onPress' || event === 'onLongPress') actions.openHistory(monitor) }, ['onPress', 'onLongPress'])
  ]
  if (monitor.error) details.push(b.node('Text', { text: monitor.error, size: 11, color: 'red', lineLimit: 2, testID: `monitor-error-${id}` }))
  const children: PluginNode[] = [indicator(b, monitor), b.node('Stack', { spacing: 5, align: 'leading', fillWidth: true }, details)]
  if (monitor.unreadCount > 0) {
    children.push(b.node('Panel', { fill: 'accent', fillOpacity: 0.14, capsule: true, padding: 0, paddingX: 7, paddingY: 3 }, [
      b.node('Text', { text: String(monitor.unreadCount), size: 11, weight: 'semibold', color: 'accent', testID: `monitor-unread-${id}`, help: `${monitor.unreadCount} unread` })
    ]))
  }
  // Keyed by monitor, so an open menu stays open while the list redraws (a run or notification).
  children.push(b.keyed(`monitor-actions-${id}`, 'Menu', {
    icon: 'ellipsis', testID: `monitor-actions-${id}`, label: 'More actions', width: 24, height: 24,
    items: [[
      { id: 'edit', title: 'Edit', testID: `monitor-edit-${id}` },
      { id: 'run-now', title: 'Run Now', testID: `monitor-run-${id}`, disabled: !monitor.enabled || monitor.running },
      { id: monitor.enabled ? 'disable' : 'enable', title: monitor.enabled ? 'Disable' : 'Enable', testID: `monitor-toggle-${id}` }
    ], [{ id: 'remove', title: 'Remove…', destructive: true, testID: `monitor-remove-${id}` }]]
  }, [], (event, value) => { if (event === 'onMenu' && value) actions.menu(monitor, value) }, ['onMenu']))
  return b.keyed(`monitor-row-${id}`, 'Panel', { fill: 'panel', cornerRadius: 10, padding: 10, testID: `monitor-row-${id}`, fillWidth: true }, [
    b.keyed(`monitor-row-stack-${id}`, 'Stack', { axis: 'h', spacing: 10, fillWidth: true }, children)
  ])
}

/** The popover beside the entry: New Monitor, the Login Items notice, an error, and the monitors. */
export function popoverContent(b: TreeBuilder, state: { monitors: MonitorRecord[]; loaded: boolean; error?: string; needsLoginItemsApproval: boolean },
  actions: PopoverActions): PluginNode {
  const content: PluginNode[] = [
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 16, paddingY: 12, fillWidth: true }, [
      b.node('Label', { text: 'Monitors', icon: 'eye', size: 15, weight: 'semibold' }),
      b.node('Spacer'),
      button(b, 'New Monitor', 'monitor-new', actions.newMonitor)
    ]),
    b.node('Divider')
  ]
  if (state.needsLoginItemsApproval) {
    content.push(b.node('Stack', { axis: 'h', spacing: 8, padding: 12 }, [
      b.node('Text', { text: 'Allow Playhouse in Login Items to run monitors while the app is closed.', size: 12 }),
      button(b, 'Open Settings', 'monitor-login-items', actions.openLoginItems)
    ]))
  }
  if (state.error) content.push(b.node('Text', { text: state.error, size: 12, color: 'red', padding: 12, testID: 'monitors-error' }))
  if (state.loaded && state.monitors.length === 0) {
    content.push(b.node('Text', { text: 'No monitors', size: 13, color: 'secondary', testID: 'monitors-empty', fillWidth: true, padding: 24 }))
  } else if (state.monitors.length) {
    content.push(b.keyed('monitors-list', 'Scroll', { spacing: 8, inset: 14, height: 320, fillWidth: true, testID: 'monitors-list' }, state.monitors.map(monitor => row(b, monitor, actions))))
  }
  return b.keyed('monitors-popover', 'Stack', { spacing: 0, align: 'leading', group: true, testID: 'monitors-popover', width: 416 }, content)
}

/** The Remove Monitor? sheet's content. */
export function removeContent(b: TreeBuilder, monitor: MonitorRecord, remove: () => void): PluginNode[] {
  return [
    b.node('Text', { text: `Remove ${monitor.configuration.name} and its notification history?` }),
    button(b, 'Remove Monitor', 'monitor-confirm-remove', remove)
  ]
}

/** MonitorNotificationHistory: the notifications newest first; a long one opens in full. */
export function historyContent(b: TreeBuilder, state: { messages: MonitorNotification[]; error?: string; expanded?: MonitorNotification },
  actions: { expand: (message?: MonitorNotification) => void }): PluginNode[] {
  const date = (message: MonitorNotification) =>
    b.node('Label', { text: runDate(message.createdAt), icon: 'clock', size: 11, color: 'secondary' })
  const content: PluginNode[] = []
  if (state.error) content.push(b.node('Text', { text: state.error, size: 12, color: 'red', testID: 'monitor-history-error' }))
  const expanded = state.expanded
  if (expanded) {
    content.push(b.node('Stack', { axis: 'h', spacing: 12, fillWidth: true }, [
      b.node('Button', { style: 'automatic', testID: 'monitor-history-back' }, [b.node('Text', { text: 'Back to History', size: 12 })],
        event => { if (event === 'onPress') actions.expand(undefined) }, ['onPress']),
      b.node('Spacer'),
      date(expanded)
    ]))
    content.push(b.node('Scroll', { inset: 2, fillWidth: true, maxHeight: 250 }, [
      b.node('Panel', { fill: 'panel', cornerRadius: 10, align: 'leading', fillWidth: true, padding: 14 }, [
        b.node('Text', { text: expanded.message, size: 13, testID: 'monitor-notification-full', fillWidth: true })
      ])
    ]))
  } else if (state.messages.length === 0) {
    content.push(b.node('Text', { text: 'No notifications', size: 13, color: 'secondary', fillWidth: true, paddingY: 24 }))
  } else {
    content.push(b.node('Scroll', { spacing: 8, inset: 2, fillWidth: true, maxHeight: 290, testID: 'monitor-history' }, state.messages.map(message => {
      const long = [...message.message].length > 140
      const body = long
        ? b.node('Button', { testID: `monitor-notification-${message.id}`, help: 'Read full notification', fillWidth: true }, [
          b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true }, [
            b.node('Text', { text: [...message.message].slice(0, 140).join('') + '…', size: 13, lineLimit: 2, fillWidth: true }),
            b.node('Icon', { name: 'chevron.right', size: 10, color: 'secondary' })
          ])
        ], event => { if (event === 'onPress') actions.expand(message) }, ['onPress'])
        : b.node('Text', { text: message.message, size: 13, testID: `monitor-notification-${message.id}` })
      return b.node('Panel', { spacing: 6, fill: 'panel', cornerRadius: 10, align: 'leading', fillWidth: true, padding: 12 }, [date(message), body])
    })))
  }
  return content
}

/** What the editor holds while it is open (MonitorEditor's state). */
export type EditorState = {
  configuration: MonitorConfiguration
  trigger: 'interval' | 'events'
  eventQuery: string
  /** The selected events; `legacy` keeps an untouched legacy name-and-fields filter as it was saved. */
  events: { names: string[]; once?: boolean; legacy?: { name: string; fields: Record<string, unknown> } }
  interval: string
  timeout: string
  ttl: string
  error?: string
  saving: boolean
  models?: { directory: string; models: MonitorModel[] }
  modelPickerOpen: boolean
}

export function editorState(configuration: MonitorConfiguration): EditorState {
  const trigger = configuration.eventTrigger
  const legacy = trigger && !trigger.names && trigger.name ? { name: trigger.name, fields: trigger.fields ?? {} } : undefined
  return {
    configuration: structuredClone(configuration),
    trigger: trigger ? 'events' : 'interval',
    eventQuery: '',
    events: { names: trigger?.names ?? (trigger?.name ? [trigger.name] : []), once: trigger?.once, legacy },
    interval: String(configuration.intervalSeconds), timeout: String(configuration.timeoutSeconds),
    ttl: configuration.ttlSeconds === undefined ? '' : String(configuration.ttlSeconds),
    saving: false, modelPickerOpen: false
  }
}

/** A new monitor's configuration (MonitorConfiguration()). */
export function newConfiguration(home: string): MonitorConfiguration {
  return { name: '', intervalSeconds: 60, workingDirectory: home, action: { kind: 'script', text: '' }, deleteWhenDone: false, timeoutSeconds: 600 }
}

const eventTitle = (name: string) => name === allEvents ? 'All app events' : name

export function matchingEvents(state: EditorState): string[] {
  const query = state.eventQuery.trim().toLocaleLowerCase()
  return [allEvents, ...appEvents].filter(name => !state.events.names.includes(name) && (!query || eventTitle(name).toLocaleLowerCase().includes(query)))
}

/** Adds or removes an event; All app events stands alone. A change drops a legacy filter's fields. */
export function toggleEvent(state: EditorState, name: string) {
  let names = state.events.names
  if (names.includes(name)) names = names.filter(item => item !== name)
  else if (name === allEvents) names = [allEvents]
  else names = [...names.filter(item => item !== allEvents), name]
  state.events = { names, once: state.events.once }
}

/** The configuration Save sends (MonitorEditor.save), from a plain snapshot of the editor's state. */
export function savedConfiguration(state: EditorState): MonitorConfiguration {
  const config: MonitorConfiguration = structuredClone(state.configuration)
  const integer = (text: string) => /^-?\d+$/.test(text.trim()) ? Number(text.trim()) : 0
  if (state.trigger === 'events') {
    const events = state.events
    const trigger: MonitorEventTrigger = events.legacy ? { name: events.legacy.name, fields: events.legacy.fields } : { names: events.names }
    if (events.once !== undefined) trigger.once = events.once
    config.eventTrigger = trigger
  } else {
    delete config.eventTrigger
    config.intervalSeconds = integer(state.interval)
  }
  config.timeoutSeconds = integer(state.timeout)
  if (state.ttl === '') delete config.ttlSeconds
  else config.ttlSeconds = integer(state.ttl)
  if (!config.provider && (config.action.kind === 'prompt' || config.stopCondition?.kind === 'prompt')) config.provider = 'codex'
  return config
}

export type EditorActions = {
  change: () => void
  save: () => void
  toggleModelPicker: () => void
  dismissModelPicker: () => void
  selectProvider: (provider: string) => void
}

/** The models the editor's catalog has for its working directory. */
function modelOptions(state: EditorState): MonitorModel[] {
  return state.models && state.models.directory === state.configuration.workingDirectory ? state.models.models : []
}

function effortChoices(models: MonitorModel[], modelID: string) {
  const supported = models.find(model => model.id === modelID)?.supportedEfforts
  return supported?.length ? efforts.filter(effort => supported.includes(effort.value)) : efforts
}

/** Choosing a model drops an effort it doesn't support. */
export function selectModel(state: EditorState, id: string) {
  state.configuration.model = id || undefined
  const effort = state.configuration.effort
  if (effort && !effortChoices(modelOptions(state), id).some(choice => choice.value === effort)) state.configuration.effort = undefined
}

function promptControls(b: TreeBuilder, state: EditorState, actions: EditorActions): PluginNode {
  const config = state.configuration
  const provider = providers.find(option => option.id === (config.provider ?? 'codex'))!
  const models = modelOptions(state)
  const modelID = config.model ?? ''
  const name = models.find(model => model.id === modelID)?.name ?? (modelID ? modelID : 'Provider default')
  const effort = efforts.find(choice => choice.value === config.effort)?.label ?? 'Default'
  // The model's efforts, plus the saved one, in their usual order.
  const supported = effortChoices(models, modelID)
  const choices = efforts.filter(choice => supported.includes(choice) || choice.value === config.effort)
  const items: ComposerItem[] = [{ id: '', name: 'Provider default' } as MonitorModel, ...models].map(option => ({
    id: option.id, title: option.name, checked: option.id === modelID, help: `Select ${option.name}`,
    testID: option.id ? `model-option-${option.id}` : 'model-option-default'
  }))
  return b.node('Stack', { axis: 'h', spacing: 12 }, [
    b.node('Menu', {
      color: 'accent', text: provider.name, textSize: 12, textWeight: 'medium', indicator: true,
      items: [providers.map(option => ({ id: option.id, title: option.name, testID: `monitor-provider-${option.id}`, checked: option.id === provider.id }))],
      testID: 'monitor-provider', label: `Provider: ${provider.name}`, value: provider.name
    }, [], (event, value) => { if (event === 'onMenu' && value) actions.selectProvider(value) }, ['onMenu']),
    modelPicker(b, {
      name, effort, label: `Model: ${name}, effort: ${effort}`, open: state.modelPickerOpen, models: items,
      effortChoices: [{ value: '', label: 'Default' }, ...choices], selectedEffort: config.effort ?? ''
    }, {
      toggleModelPicker: actions.toggleModelPicker, dismissModelPicker: actions.dismissModelPicker,
      selectModel: id => { selectModel(state, id); actions.change() },
      selectEffort: value => { state.configuration.effort = (value || undefined) as MonitorConfiguration['effort']; actions.change() }
    }, {
      prefix: 'monitor-',
      customModel: { text: config.model ?? '', change: text => { state.configuration.model = text; actions.change() } }
    })
  ])
}

/** The editor sheet's content: Name, Trigger, Action and Options, the error, and Save. */
export function editorContent(b: TreeBuilder, state: EditorState, actions: EditorActions): PluginNode[] {
  const config = state.configuration
  const set = (apply: () => void) => () => { apply(); actions.change() }
  const field = (key: string, props: Record<string, unknown>, change: (text: string) => void) =>
    b.keyed(key, 'TextField', props, [], (event, value) => { if (event === 'onChange') { change(value ?? ''); actions.change() } }, ['onChange'])
  const section = (title: string, children: PluginNode[]) => b.node('Stack', { spacing: 8, align: 'leading', fillWidth: true }, [
    b.node('Text', { text: title, size: 16, weight: 'semibold', testID: `monitor-heading-${title.toLowerCase()}` }),
    b.node('Stack', { spacing: 8, align: 'leading', fillWidth: true, paddingLeading: 16 }, children)
  ])
  const labeled = (label: string, testID: string, text: string, change: (text: string) => void) =>
    b.node('Stack', { spacing: 3, align: 'leading', fillWidth: true }, [
      b.node('Text', { text: label, size: 12, weight: 'semibold' }),
      field(testID, { text, testID, label, fillWidth: true }, change)
    ])
  const toggle = (title: string, testID: string, isOn: boolean, flip: () => void) => b.node('Stack', { axis: 'h', spacing: 8 }, [
    b.node('Toggle', { isOn, testID, label: title }, [], event => { if (event === 'onToggle') { flip(); actions.change() } }, ['onToggle']),
    b.node('Text', { text: title, size: 12 })
  ])
  const triggerRow = (type: EditorState['trigger'], testID: string, title: string, content: () => PluginNode[]) =>
    b.node('Stack', { axis: 'h', spacing: 10, align: 'top', fillWidth: true }, [
      b.node('Button', { style: 'plain', testID, label: title, value: state.trigger === type ? 'Selected' : 'Not selected', width: 100, frameAlign: 'leading' }, [
        b.node('Label', { text: title, icon: state.trigger === type ? 'largecircle.fill.circle' : 'circle', size: 13 })
      ], event => { if (event === 'onPress') set(() => { state.trigger = type })() }, ['onPress']),
      ...(state.trigger === type ? content() : [])
    ])

  const eventPicker = (): PluginNode[] => {
    const matches = matchingEvents(state)
    const children: PluginNode[] = state.events.names.map(name => b.node('Button', { style: 'bordered', testID: `monitor-remove-event-${name}`, label: `Remove ${eventTitle(name)}` }, [
      b.node('Text', { text: `${eventTitle(name)}  ×`, size: 12 })
    ], event => { if (event === 'onPress') set(() => toggleEvent(state, name))() }, ['onPress']))
    const choose = (name: string) => set(() => { toggleEvent(state, name); state.eventQuery = '' })()
    children.push(b.keyed('monitor-events', 'TextField', { text: state.eventQuery, placeholder: 'Search app events', testID: 'monitor-events', label: 'Search app events', fillWidth: true }, [],
      (event, value) => {
        if (event === 'onChange') set(() => { state.eventQuery = value ?? '' })()
        else if (event === 'onSubmit' && matches[0]) choose(matches[0])
        else if (event === 'onEscape') set(() => { state.eventQuery = '' })()
      }, ['onChange', 'onSubmit', 'onEscape']))
    if (state.eventQuery) {
      for (const name of matches.slice(0, 5)) {
        children.push(b.node('Button', { style: 'plain', testID: `monitor-event-${name === allEvents ? 'all' : name}`, label: eventTitle(name) }, [
          b.node('Text', { text: eventTitle(name), size: 12 })
        ], event => { if (event === 'onPress') choose(name) }, ['onPress']))
      }
      if (!matches.length) children.push(b.node('Text', { text: 'No matching app events', size: 12, color: 'secondary', testID: 'monitor-events-none' }))
    }
    if (state.events.legacy && Object.keys(state.events.legacy.fields).length) {
      children.push(b.node('Text', { text: 'A legacy payload filter is active.', size: 12, color: 'secondary' }))
      children.push(b.node('Button', { style: 'plain', testID: 'monitor-unfilter-events' }, [b.node('Text', { text: 'Use unfiltered events' })],
        event => { if (event === 'onPress') set(() => { state.events = { names: state.events.names, once: state.events.once } })() }, ['onPress']))
    }
    return [b.node('Stack', { spacing: 6, align: 'leading', fillWidth: true }, children)]
  }

  const action: PluginNode[] = [
    b.node('Segmented', {
      selected: config.action.kind, options: [{ value: 'script', label: 'Bash' }, { value: 'prompt', label: 'Prompt' }],
      testID: 'monitor-action-type', label: 'Action type'
    }, [], (event, value) => { if (event === 'onChange' && (value === 'script' || value === 'prompt')) set(() => { config.action.kind = value })() }, ['onChange']),
    field('monitor-action', {
      text: config.action.text, placeholder: config.action.kind === 'script' ? 'Enter a Bash command' : 'Enter a prompt',
      multiline: true, design: config.action.kind === 'script' ? 'monospaced' : undefined, lineLimit: 5, minimumLines: 3,
      testID: 'monitor-action', label: 'Action', fillWidth: true
    }, text => { config.action.text = text })
  ]
  if (config.action.kind === 'prompt') action.push(promptControls(b, state, actions))

  const options: PluginNode[] = [
    labeled('Working directory', 'monitor-directory', config.workingDirectory, text => { config.workingDirectory = text }),
    b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true }, [
      labeled('Timeout (seconds)', 'monitor-timeout', state.timeout, text => { state.timeout = text }),
      labeled('Lifetime (optional seconds)', 'monitor-ttl', state.ttl, text => { state.ttl = text })
    ])
  ]
  if (state.trigger === 'events') {
    options.push(toggle('Run once', 'monitor-run-once', state.events.once === true, () => { state.events = { ...state.events, once: state.events.once !== true } }))
  }
  options.push(toggle('Delete when done', 'monitor-delete-when-done', config.deleteWhenDone, () => { config.deleteWhenDone = !config.deleteWhenDone }))

  const content: PluginNode[] = [
    // The sheet is 590 points tall: its title, the error and the Save row take what this leaves.
    b.node('Scroll', { spacing: 16, testID: 'monitor-editor-scroll', fillWidth: true, maxHeight: state.error ? 404 : 436 }, [
      section('Name', [field('monitor-name', { text: config.name, testID: 'monitor-name', label: 'Name', fillWidth: true }, text => { config.name = text })]),
      section('Trigger', [
        triggerRow('interval', 'monitor-trigger-type-0', 'On interval', () => [
          field('monitor-interval', { text: state.interval, testID: 'monitor-interval', label: 'Interval in seconds', width: 72 }, text => { state.interval = text }),
          b.node('Text', { text: 'seconds', size: 12, color: 'secondary' })
        ]),
        triggerRow('events', 'monitor-trigger-type-1', 'On event', eventPicker)
      ]),
      section('Action', action),
      section('Options', options)
    ])
  ]
  if (state.error) content.push(b.node('Text', { text: state.error, size: 12, color: 'red', testID: 'monitor-editor-error', fillWidth: true }))
  content.push(b.node('Stack', { axis: 'h', fillWidth: true }, [
    b.node('Spacer'),
    b.node('Button', { style: 'prominent', disabled: state.saving, shortcut: AppShortcut.save, testID: 'monitor-save' }, [b.node('Text', { text: 'Save' })],
      event => { if (event === 'onPress') actions.save() }, ['onPress'])
  ]))
  return content
}
