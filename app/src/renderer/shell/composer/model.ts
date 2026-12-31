/**
 * The conversation composer's box as an atom tree, ported from the native ComposerView (and its
 * JavaScript copy, catalog/Composer.js) so it draws the same way: the editor (a `#slot` the
 * CodeMirror ChatEditor fills, as the native box hands its AppKit text view in), then the attach
 * button, the Plan, Optimized context and Goal toggles and Start Implementing, then the provider
 * menu, the model button and its popover, the schedule button and the Send, Stop or Schedule
 * control with Queue beside it. The schedule popover's content stays native (ComposerSchedule).
 */
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from '../board/model'

/** A key the open `@` or `/` menu takes before the editor (ChatEditorKey). */
export type EditorKey = 'up' | 'down' | 'accept' | 'dismiss'
/** A replacement of the editor's text from `from` to `to` (ChatEditorEdit), applied once per `id`. */
/** Replaces `from..to` with `text`, then puts the caret after it, or selects it with `select`. */
export type EditorEdit = { id: number; from: number; to: number; text: string; select?: boolean }

/** A menu entry (ComposerModel.Item); `id` is what the action receives, `testID` the identifier. */
export type ComposerItem = { id: string; title: string; checked: boolean; icon?: string; help: string; testID: string }
export type ComposerToggle = { on: boolean; help: string }

/** What the box shows (ComposerModel), already derived from the conversation's state. */
export type ComposerModel = {
  /** The Plan (Shift-Command-P) and Stop (Command-.) keyboard shortcuts are on (off while a page covers the view). */
  shortcuts?: boolean
  parallel?: boolean
  /** The box shows its comments slot (the unsent review comments' chip) at its top. */
  comments?: boolean
  /** The box shows its header slot (the active goal's row) above the editor. */
  header?: boolean
  placeholder: string
  enabled: boolean
  attach: { disabled: boolean; help: string }
  /** The box shows its plugins slot (the composer placement's entry buttons) after the attach button. */
  plugins?: boolean
  plan: ComposerToggle
  optimizedContext?: ComposerToggle
  goal?: ComposerToggle
  startImplementing?: { disabled: boolean; help: string; value: string; unavailableReason?: string; reasonColor: string; reasonDisabled: boolean }
  /**
   * The installed providers to switch between, then the missing ones to install (`installItems`, in
   * their own section). With none installed the menu itself is the Install AI provider button: an
   * accent `color`, and only install entries.
   */
  provider: { title: string; value: string; label: string; help: string; enabled: boolean; items: ComposerItem[]; installItems?: ComposerItem[]; color?: string }
  /** Undefined while no provider is installed: the Install AI provider button stands alone. */
  model?: {
    name: string; effort: string; label: string; open: boolean; models: ComposerItem[]; refreshing?: boolean
    effortChoices: { value: string; label: string }[]; selectedEffort: string
  }
  /** Shown where the conversation can be scheduled; its popover's content is native. */
  schedule?: { on: boolean; help: string; open: boolean }
  /** Queue's disabled state, or undefined while Queue is hidden. */
  queueDisabled?: boolean
  /** The control after the pickers: `kind` is stop, schedule or send. */
  primary: { kind: 'send' | 'stop' | 'schedule'; disabled: boolean; help: string; label: string; value: string; testID: string }
}

/** What the box's controls do (ComposerActions). */
export type ComposerActions = {
  attach(): void
  togglePlan(): void
  toggleOptimizedContext(): void
  toggleGoal(): void
  startImplementing(): void
  showRepositoryPicker(): void
  provider(id: string): void
  toggleModelPicker(): void
  dismissModelPicker(): void
  refreshModels?(): void
  selectModel(id: string): void
  selectEffort(value: string): void
  toggleSchedule(): void
  dismissSchedule(): void
  queue(): void
  primary(kind: string): void
}

const menuItem = (item: ComposerItem) => ({
  id: item.id, title: item.title, help: item.help, testID: item.testID, checked: item.checked, icon: item.checked ? undefined : item.icon
})

/** The whole box: the panel, the editor's slot, and the toolbar (ComposerView.body). */
export function composerTree(model: ComposerModel, on: ComposerActions, b = new TreeBuilder()): { tree: PluginNode; builder: TreeBuilder } {
  const tree = b.keyed('composer-box', 'Panel', { spacing: 10, fill: 'panel', fillOpacity: 1, cornerRadius: 21, stroke: 'primary', strokeOpacity: 0.1, padding: 13 }, [
    ...(model.comments ? [b.slot('comments', true)] : []),
    ...(model.header ? [b.slot('header', true)] : []),
    b.slot('editor', true),
    toolbar(b, model, on)
  ])
  return { tree, builder: b }
}

/** The actions at the leading edge, then the provider, model and send at the trailing edge (ComposerView.toolbar). */
function toolbar(b: TreeBuilder, model: ComposerModel, on: ComposerActions): PluginNode {
  const leading: PluginNode[] = [
    b.node('Button', { disabled: model.attach.disabled, testID: 'composer-attach-button', label: 'Attach files', help: model.attach.help }, [
      b.node('Panel', { fillOpacity: 0, cornerRadius: 13, width: 26, height: 26, padding: 0 }, [
        b.node('Icon', { name: 'paperclip', size: 13, weight: 'medium', color: 'secondary' })
      ])
    ], () => on.attach(), ['onPress']),
    ...(model.plugins ? [b.slot('plugins', true)] : []),
    modeToggle(b, model.plan, 'conversation-plan-button', 'Plan mode', on.togglePlan,
      color => b.node('Icon', { name: 'lightbulb.max', size: 13, weight: 'medium', color }), model.shortcuts ? 'cmd+shift+p' : undefined)
  ]
  if (model.optimizedContext) {
    leading.push(modeToggle(b, model.optimizedContext, 'conversation-optimized-context-button', 'Optimized context', on.toggleOptimizedContext,
      color => b.node('Icon', { name: 'gauge.open.with.lines.needle.33percent.and.arrowtriangle.from.0percent.to.50percent', size: 14, weight: 'medium', color })))
  }
  if (model.goal) {
    leading.push(modeToggle(b, model.goal, 'conversation-goal-button', 'Goal', on.toggleGoal,
      color => b.node('Icon', { asset: 'GoalIcon', color, width: 15, height: 15 })))
  }
  if (model.startImplementing) leading.push(...startImplementing(b, model.startImplementing, on))

  const trailing: PluginNode[] = [providerMenu(b, model, on)]
  if (model.model) trailing.push(modelPicker(b, model.model, on))
  if (model.schedule) trailing.push(b.slot('schedule', true))
  const primaryGroup = [primary(b, model, on)]
  if (model.parallel) primaryGroup.push(b.slot('parallel', true))
  if (model.queueDisabled !== undefined) {
    const disabled = model.queueDisabled
    primaryGroup.push(b.node('Button', { disabled, testID: 'composer-queue-message-button', label: 'Queue message', help: 'Queue this follow-up for after the current turn' }, [
      b.node('Panel', { width: 26, height: 26, padding: 0, opacity: disabled ? 0.45 : 1 }, [
        b.node('Icon', { name: 'playhouse.queue', size: 17, color: 'secondary' })
      ])
    ], () => on.queue(), ['onPress']))
  }
  trailing.push(b.node('Stack', { axis: 'h', spacing: 5 }, primaryGroup))

  // Keyed, so the toolbar keeps its views (an open popover) while the controls before them change.
  if (model.parallel) return b.keyed('composer-toolbar', 'Stack', { spacing: 8, fillWidth: true, testID: 'composer-toolbar' }, [
    b.keyed('composer-toolbar-leading', 'Stack', { axis: 'h', spacing: 12 }, [...leading, b.node('Spacer', { minLength: 0 })]),
    b.keyed('composer-toolbar-trailing', 'Stack', { axis: 'h', spacing: 12 }, [b.node('Spacer', { minLength: 0 }), ...trailing])
  ])
  return b.keyed('composer-toolbar', 'Stack', { axis: 'h', spacing: 12, testID: 'composer-toolbar' }, [
    b.keyed('composer-toolbar-leading', 'Stack', { axis: 'h', spacing: 12 }, leading),
    b.keyed('composer-toolbar-spacer', 'Spacer', { minLength: 0 }),
    b.keyed('composer-toolbar-trailing', 'Stack', { axis: 'h', spacing: 12 }, trailing)
  ])
}

/** A Plan, Optimized context or Goal button: its icon, on an orange highlight while the mode is on. */
function modeToggle(b: TreeBuilder, toggle: ComposerToggle, testID: string, label: string, action: () => void,
  icon: (color: string) => PluginNode, shortcut?: string): PluginNode {
  return b.node('Button', { testID, label, value: toggle.on ? 'On' : 'Off', help: toggle.help, shortcut }, [
    b.node('Panel', { fill: 'orange', fillOpacity: toggle.on ? 0.18 : 0, cornerRadius: 13, width: 26, height: 26, padding: 0 }, [icon(toggle.on ? 'orange' : 'secondary')])
  ], () => action(), ['onPress'])
}

function startImplementing(b: TreeBuilder, start: NonNullable<ComposerModel['startImplementing']>, on: ComposerActions): PluginNode[] {
  const nodes = [b.node('Button', {
    disabled: start.disabled, testID: 'start-implementing-button', value: start.value,
    hint: 'Switches to Code mode and starts implementing this plan', help: start.help
  }, [
    b.node('Panel', { fill: 'accent', fillOpacity: 1, cornerRadius: 15.5, height: 31, padding: 0, paddingX: 11 }, [
      b.node('Text', { text: 'Start Implementing', size: 12, weight: 'semibold', color: 'white' })
    ])
  ], () => on.startImplementing(), ['onPress'])]
  if (start.unavailableReason !== undefined) {
    nodes.push(b.node('Button', {
      disabled: start.reasonDisabled, testID: 'start-implementing-unavailable-reason', label: 'No repository',
      value: start.unavailableReason, hint: 'Opens the repository picker', help: start.unavailableReason
    }, [
      b.node('Label', { text: 'No repository', icon: 'exclamationmark.triangle.fill', size: 11, weight: 'semibold', color: start.reasonColor })
    ], () => on.showRepositoryPicker(), ['onPress']))
  }
  return nodes
}

function providerMenu(b: TreeBuilder, model: ComposerModel, on: ComposerActions): PluginNode {
  const provider = model.provider
  return b.node('Menu', {
    color: provider.color ?? 'secondary', text: provider.title, textSize: 12, textWeight: 'medium', indicator: true, disabled: !provider.enabled,
    items: [provider.items, provider.installItems ?? []].filter(group => group.length > 0).map(group => group.map(menuItem)),
    testID: 'conversation-provider-menu', label: provider.label, value: provider.value, help: provider.help
  }, [], (_event, value) => { if (value) on.provider(value) }, ['onMenu'])
}

/**
 * The model button and its popover: the models, then the reasoning effort and its slider
 * (ComposerModelPicker). `prefix` starts every identifier (the monitor editor's `monitor-`), and
 * `customModel` adds the custom model ID field under the models, which scroll past five.
 */
export function modelPicker(b: TreeBuilder, picker: NonNullable<ComposerModel['model']>,
  on: Pick<ComposerActions, 'toggleModelPicker' | 'dismissModelPicker' | 'selectModel' | 'refreshModels' | 'selectEffort'>,
  options: { prefix?: string; customModel?: { text: string; change: (text: string) => void } } = {}): PluginNode {
  const prefix = options.prefix ?? ''
  const effortTitle = picker.effortChoices.find(choice => choice.value === picker.selectedEffort)
  const models = picker.models.map(option => b.node('Button', {
    testID: prefix + option.testID, value: option.checked ? 'Selected' : 'Not selected', help: options.customModel ? undefined : option.help,
    fillWidth: true, ...(options.customModel ? { label: option.title } : {})
  }, [
    b.node('Stack', { axis: 'h', minHeight: 32, fillWidth: true }, [
      b.node('Text', { text: option.title }),
      b.node('Spacer'),
      ...(option.checked ? [b.node('Icon', { name: 'checkmark', size: 12, weight: 'semibold', testID: `${prefix}${option.testID}-checked` })] : [])
    ])
  ], () => on.selectModel(option.id), ['onPress']))
  const custom = options.customModel
  const list: PluginNode[] = custom ? [
    ...(models.length > 5 ? [b.node('Scroll', { spacing: 0, maxHeight: 160, height: 160, fillWidth: true }, models)] : models),
    b.keyed(`${prefix}custom-model`, 'TextField', { text: custom.text, placeholder: 'Enter a custom model ID', testID: `${prefix}custom-model`, label: 'Custom model ID', fillWidth: true },
      [], (event, value) => { if (event === 'onChange') custom.change(value ?? '') }, ['onChange'])
  ] : models
  return b.keyed(`${prefix}model-picker-popover`, 'Popover', { isPresented: picker.open, arrowEdge: 'top', width: 320, inset: 0, spacing: 0, testID: `${prefix}model-picker-popover` }, [
    b.node('Button', { testID: `${prefix}model-picker-menu`, label: picker.label, value: picker.name, help: 'Choose a model and reasoning effort', opacity: 0.82 }, [
      b.node('Stack', { axis: 'h', spacing: 7 }, [
        b.node('Text', { text: picker.name, size: 12, weight: 'medium' }),
        b.node('Text', { text: picker.effort, size: 12, weight: 'medium', color: 'secondary' }),
        b.node('Icon', { name: 'chevron.down', size: 9, weight: 'semibold', color: 'tertiary' })
      ])
    ], () => on.toggleModelPicker(), ['onPress']),
    b.node('Stack', { axis: 'v', spacing: 0, align: 'leading', padding: 13, paddingX: 5, fillWidth: true }, [
      ...list,
      b.node('Stack', { paddingY: 8, fillWidth: true }, [b.node('Divider', {})]),
      b.node('Stack', { axis: 'h', fillWidth: true }, [
        b.node('Text', { text: effortTitle?.label ?? picker.selectedEffort, size: 14, weight: 'medium', color: 'accent', testID: `${prefix}selected-model-effort` }),
        b.node('Spacer'),
        ...(on.refreshModels ? [b.node('Button', { testID: 'refresh-models', disabled: picker.refreshing }, [
          b.node('Text', { text: picker.refreshing ? 'Refreshing…' : 'Refresh models', size: 12, color: 'accent' })
        ], () => on.refreshModels?.(), ['onPress'])] : [])
      ]),
      b.keyed(`${prefix}model-effort-slider`, 'StepSlider', { options: picker.effortChoices, selected: picker.selectedEffort, testID: `${prefix}model-effort-slider`, label: 'Model effort' },
        [], (_event, value) => { if (value !== undefined) on.selectEffort(value) }, ['onChange'])
    ])
  ], (event) => { if (event === 'onDismiss') on.dismissModelPicker() }, ['onDismiss'])
}

function primaryIcon(b: TreeBuilder, name: string, fill: string, opacity: number, size: number, radius: number, dimmed = false, diameter = 31): PluginNode {
  return b.node('Panel', { fill, fillOpacity: opacity, cornerRadius: radius, width: diameter, height: diameter, padding: 0, opacity: dimmed ? 0.45 : 1 }, [
    b.node('Icon', { name, size, weight: 'bold', color: 'white' })
  ])
}

function primary(b: TreeBuilder, model: ComposerModel, on: ComposerActions): PluginNode {
  const value = model.primary
  let label: PluginNode
  if (value.kind === 'stop') label = primaryIcon(b, 'stop.fill', 'primary', 0.72, 11, 9)
  else if (value.kind === 'schedule') {
    label = b.node('Panel', { fill: 'accent', fillOpacity: 1, cornerRadius: 15.5, height: 31, padding: 0, paddingX: 12, opacity: value.disabled ? 0.45 : 1 }, [
      b.node('Label', { text: 'Schedule', icon: 'clock', size: 12, weight: 'semibold', color: 'white' })
    ])
  } else label = primaryIcon(b, 'arrow.up', 'accent', 1, 13, 15.5, value.disabled)
  return b.node('Button', {
    disabled: value.disabled, testID: value.testID, label: value.label, value: value.value === '' ? undefined : value.value, help: value.help,
    shortcut: value.kind === 'stop' && model.shortcuts ? 'cmd+.' : undefined
  }, [label], () => on.primary(value.kind), ['onPress'])
}
