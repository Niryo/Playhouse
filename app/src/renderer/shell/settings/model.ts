import type { GeneralSettings, SystemPrompt } from '../../../api'
import { settingsTabs, type SettingsTab } from '../../../settingsTabs'
import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'

/**
 * Settings' atom trees, as WorkspaceSettingsView composes them: the tab row (AtomTabs as GTK draws
 * it, which the Electron page follows), General's grouped form and System Prompts' form. The page
 * (SettingsPage.svelte) owns the state and passes what each control does.
 */

export type { SettingsTab }
export const tabs: { id: SettingsTab; title: string; icon: string }[] = [
  { id: 'general', title: settingsTabs.general.title, icon: 'gearshape' },
  { id: 'system-prompts', title: settingsTabs['system-prompts'].title, icon: 'text.bubble' }
]

/** A number as the native fields' `.number` format shows it: grouped in the reader's locale. */
export const formatNumber = (value: number) => new Intl.NumberFormat().format(value)

/** The locale's grouping separator, which parseInteger accepts between groups of three. */
const groupingSeparator = new Intl.NumberFormat().formatToParts(1000).find(part => part.type === 'group')?.value ?? ','

/**
 * ContextCompactionSettings.parseInteger: a whole number of ASCII digits, optionally grouped in
 * threes by the locale's separator; anything else is no number.
 */
export function parseInteger(text: string): number | undefined {
  const trimmed = text.trim()
  const groups = groupingSeparator ? trimmed.split(groupingSeparator) : [trimmed]
  if (!groups.every(group => /^[0-9]+$/.test(group))) return undefined
  if (groups.length > 1 && !(groups[0].length <= 3 && groups.slice(1).every(group => group.length === 3))) return undefined
  const value = Number(groups.join(''))
  return Number.isSafeInteger(value) ? value : undefined
}

/** One tab as macOS's Settings toolbar draws it: a symbol over its title, the chosen one lightly filled. */
function tabButton(b: TreeBuilder, tab: (typeof tabs)[number], selected: boolean, choose: () => void): PluginNode {
  const color = selected ? 'accent' : 'secondary'
  return b.keyed(`tab-${tab.id}`, 'Button', {
    style: 'plain', selected, title: tab.title, testID: `workspace-settings-tab-${tab.id}`, label: tab.title,
    value: selected ? 'selected' : undefined
  }, [
    b.node('Stack', {
      spacing: 3, fill: selected ? 'primary' : undefined, fillOpacity: selected ? 0.08 : undefined, cornerRadius: 6,
      minWidth: 54, paddingX: 6, paddingY: 5
    }, [
      b.node('Icon', { name: tab.icon, size: 18, color }),
      b.node('Text', { text: tab.title, size: 11, color, lineLimit: 1 })
    ])
  ], event => { if (event === 'onPress') choose() }, ['onPress'])
}

/** The page below its header: the tab row over a divider, then the chosen tab's form. */
export function settingsTree(b: TreeBuilder, selected: SettingsTab, choose: (tab: SettingsTab) => void, form: PluginNode): PluginNode {
  return b.node('Stack', { spacing: 0, testID: 'workspace-settings', fillWidth: true, fillHeight: true, frameAlign: 'top' }, [
    b.node('Stack', { axis: 'h', spacing: 2, testID: 'workspace-settings-bar', paddingY: 5 },
      tabs.map(tab => tabButton(b, tab, tab.id === selected, () => choose(tab.id)))),
    b.node('Divider'),
    form
  ])
}

export type NumberField = 'token-usage-color-max-field' | 'cpu-usage-color-max-field' | 'auto-compaction-idle-minutes-field' | 'auto-compaction-minimum-field'

export type GeneralActions = {
  setAppearance: (appearance: 'dark' | 'light') => void
  toggleStatusSounds: () => void
  togglePromptSuggestions: () => void
  toggleCompaction: () => void
  /** A number field's text as shown: its draft while edited, else the saved value. */
  fieldText: (id: NumberField, value: number) => string
  editField: (id: NumberField, text: string) => void
  commitField: (id: NumberField) => void
  chooseFolder: () => void
  clearFolder: () => void
}

/** Text in the secondary 12-point style the native descriptions use. */
const note = (b: TreeBuilder, text: string) => b.node('Text', { text, size: 12, color: 'secondary', wrap: true })

function numberRow(b: TreeBuilder, actions: GeneralActions, label: string, id: NumberField, value: number, placeholder: string, suffix: string) {
  return b.node('Stack', { axis: 'h', spacing: 10 }, [
    b.node('Text', { text: label }),
    b.keyed(id, 'TextField', { text: actions.fieldText(id, value), placeholder, testID: id, label, width: 120 }, [], (event, text) => {
      if (event === 'onChange') actions.editField(id, text ?? '')
      else if (event === 'onSubmit') actions.commitField(id)
    }, ['onChange', 'onSubmit']),
    b.node('Text', { text: suffix, color: 'secondary' }),
    b.node('Spacer')
  ])
}

const section = (b: TreeBuilder, title: string | undefined, children: PluginNode[]) =>
  b.node('Stack', { sectionTitle: title, layout: 'section' }, children)

/** Settings ▸ General (WorkspaceSettingsView.general), in the native order. */
export function generalForm(b: TreeBuilder, settings: GeneralSettings, actions: GeneralActions, updates: PluginNode): PluginNode {
  const folder = settings.defaultParentAvailable ? settings.defaultParentFolder : undefined
  const shownFolder = folder ?? 'No folder selected'
  const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }
  return b.node('Stack', { group: true, layout: 'form', testID: 'workspace-settings-general-form', width: settingsTabs.general.width, fillHeight: true }, [
    section(b, 'Appearance', [
      b.keyed('appearance-picker', 'Segmented', {
        style: 'menu', showsLabel: true, fitContent: false, selected: settings.appearance,
        options: [{ value: 'dark', label: 'Dark' }, { value: 'light', label: 'Light' }],
        testID: 'appearance-picker', label: 'Theme', value: settings.appearance === 'dark' ? 'Dark' : 'Light'
      }, [], (event, value) => { if (event === 'onChange' && (value === 'dark' || value === 'light')) actions.setAppearance(value) }, ['onChange'])
    ]),
    section(b, 'Sounds', [
      b.keyed('status-sounds-toggle', 'Toggle', {
        isOn: settings.statusSounds, showsLabel: true, size: 'mini', style: 'automatic', testID: 'status-sounds-toggle',
        label: 'Play a sound when a task needs attention'
      }, [], event => { if (event === 'onToggle') actions.toggleStatusSounds() }, ['onToggle']),
      note(b, 'Plays Glass when a task moves to Review and Ping when it moves to Waiting Response.')
    ]),
    section(b, 'Suggestions', [
      b.keyed('prompt-suggestions-toggle', 'Toggle', {
        isOn: settings.promptSuggestions, showsLabel: true, size: 'mini', style: 'automatic', testID: 'prompt-suggestions-toggle',
        label: 'Suggest a next prompt after each turn'
      }, [], event => { if (event === 'onToggle') actions.togglePromptSuggestions() }, ['onToggle']),
      note(b, "Shows a likely next message above the composer that sends in one click. Claude suggests one itself and Codex adds one to its answer; when neither does, Playhouse asks the provider's smallest model with only the agent's last message, which costs one small extra call. OpenCode tasks get none.")
    ]),
    section(b, 'Token usage', [
      b.node('Text', { text: "A task card's dot warms from green to red as the task's token use approaches this total.", wrap: true }),
      numberRow(b, actions, 'Red at', 'token-usage-color-max-field', settings.tokenUsageColorMax, 'Tokens', 'tokens')
    ]),
    section(b, 'CPU usage', [
      b.node('Text', { text: "A running task's left-edge bar warms from green to red as its CPU use approaches this percentage. For Codex tasks, which share one app-server, that's the CPU of commands running in the task's worktree.", wrap: true }),
      numberRow(b, actions, 'Red at', 'cpu-usage-color-max-field', settings.cpuUsageColorMax, 'Percent', '%')
    ]),
    section(b, 'Context compaction', [
      b.keyed('auto-compaction-enabled-toggle', 'Toggle', {
        isOn: settings.autoCompaction.enabled, showsLabel: true, size: 'mini', style: 'automatic', testID: 'auto-compaction-enabled-toggle',
        label: 'Playhouse compaction triggers'
      }, [], event => { if (event === 'onToggle') actions.toggleCompaction() }, ['onToggle']),
      note(b, "Claude and Codex always auto-compact a full context themselves, at their own defaults. These triggers add Playhouse's compactions: Claude sessions compact near prompt-cache expiry, on a cold resume and before model switches; Codex sessions compact before model switches, as Codex does not expose the same cache-expiry signal."),
      numberRow(b, actions, 'Idle wait', 'auto-compaction-idle-minutes-field', settings.autoCompaction.idleMinutes, 'Idle wait', 'minutes'),
      numberRow(b, actions, 'Minimum context', 'auto-compaction-minimum-field', settings.autoCompaction.minimumTokens, 'Minimum context', 'tokens')
    ]),
    section(b, 'Suggestions from', [
      b.node('Text', { text: 'Choose the folder that holds all of your Git repositories. Playhouse suggests repositories from it, and a task without a repository runs there.', wrap: true }),
      b.node('Stack', { axis: 'h', spacing: 10 }, [
        b.node('Icon', { name: 'folder', color: 'secondary' }),
        b.node('Text', { text: shownFolder, lineLimit: 2, selectable: true, testID: 'default-parent-folder-path', label: shownFolder }),
        b.node('Spacer'),
        b.keyed('choose-default-parent-folder-button', 'Button', {
          style: 'automatic', help: 'Choose the folder Playhouse suggests repositories from', testID: 'choose-default-parent-folder-button'
        }, [b.node('Text', { text: folder ? 'Change…' : 'Choose…' })], press(actions.chooseFolder), ['onPress']),
        ...(folder ? [b.keyed('clear-default-parent-folder-button', 'Button', {
          style: 'automatic', help: 'Clear the folder Playhouse suggests repositories from', testID: 'clear-default-parent-folder-button'
        }, [b.node('Text', { text: 'Clear' })], press(actions.clearFolder), ['onPress'])] : [])
      ]),
      ...(settings.defaultParentFolder && !folder ? [b.node('Label', {
        text: 'This folder is unavailable. Choose another folder.', icon: 'exclamationmark.triangle.fill', color: 'orange',
        testID: 'default-parent-folder-unavailable'
      })] : [])
    ]),
    section(b, undefined, [
      note(b, 'Changing this setting affects suggestions for new tasks. It does not change the working folders saved on existing tasks.')
    ]),
    updates
  ])
}

export type PromptActions = {
  draft: (prompt: SystemPrompt) => string
  edit: (prompt: SystemPrompt, text: string) => void
  save: (prompt: SystemPrompt) => void
  reset: (prompt: SystemPrompt) => void
}

/** Settings ▸ System Prompts (SystemPromptsSettingsView): each prompt in an editor with its status, Reset to Default and Save. */
export function promptsForm(b: TreeBuilder, prompts: SystemPrompt[], actions: PromptActions): PluginNode {
  return b.node('Stack', { layout: 'form', testID: 'workspace-settings-system-prompts-form', width: settingsTabs['system-prompts'].width, fillHeight: true }, [
    section(b, undefined, [
      note(b, "Change how the agent writes these. Playhouse still adds what each flow needs, such as the task's conversation or its Git and outcome rules, so a changed prompt can't break the flow.")
    ]),
    ...prompts.map(prompt => {
      const draft = actions.draft(prompt)
      const title = prompt.title.toLowerCase()
      // The green prompt's editor is taller (150 points against 90), as natively.
      const lines = prompt.id === 'green' ? 9 : 5
      return section(b, prompt.title, [
        note(b, prompt.usage),
        b.keyed(`system-prompt-editor-${prompt.id}`, 'TextField', {
          text: draft, design: 'monospaced', size: 12, multiline: true, minimumLines: lines, lineLimit: lines, testID: `system-prompt-editor-${prompt.id}`,
          label: prompt.title, fillWidth: true
        }, [], (event, text) => { if (event === 'onChange') actions.edit(prompt, text ?? '') }, ['onChange']),
        b.node('Stack', { axis: 'h', spacing: 10 }, [
          b.node('Text', {
            text: prompt.custom ? 'Custom' : 'Default', size: 12, color: prompt.custom ? 'accent' : 'secondary',
            testID: `system-prompt-status-${prompt.id}`
          }),
          b.node('Spacer'),
          b.keyed(`system-prompt-reset-${prompt.id}`, 'Button', {
            style: 'automatic', disabled: !prompt.custom && draft === prompt.defaultText,
            help: `Go back to Playhouse's default ${title} prompt`, testID: `system-prompt-reset-${prompt.id}`
          }, [b.node('Text', { text: 'Reset to Default' })], event => { if (event === 'onPress') actions.reset(prompt) }, ['onPress']),
          b.keyed(`system-prompt-save-${prompt.id}`, 'Button', {
            style: 'automatic', disabled: draft === prompt.text, help: `Save the ${title} prompt`, testID: `system-prompt-save-${prompt.id}`
          }, [b.node('Text', { text: 'Save' })], event => { if (event === 'onPress') actions.save(prompt) }, ['onPress'])
        ])
      ])
    })
  ])
}
