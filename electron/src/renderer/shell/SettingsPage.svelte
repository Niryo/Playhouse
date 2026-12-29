<!--
  Settings: the General and System Prompts tabs of WorkspaceSettingsView (settings/model.ts builds
  their forms from atoms). On macOS it fills a window of its own over the board (SettingsWindow.svelte,
  `windowed`), as the native Settings scene: the chosen tab's title between the traffic lights and the
  tab toolbar, then the form, which sets the window's width; Command-W closes it. On Linux it is the
  GTK app's page over the board (atomPage, sliding in from the trailing edge): a header with Back,
  which Escape presses, the Settings title, and the tab row above the form.

  Every value is read from and written through the daemon's settings commands, the CLI's, so the
  settings manager stays their only owner. While Settings shows it rereads them every half
  second, as the native view polls its preferences, so a change made through the CLI shows in
  it; a number field or prompt being edited keeps its draft. A refused change raises
  the native alert ("Couldn't save token usage setting"…). Choosing a theme repaints the app
  at once (`refresh` refetches the app's settings, which the window applies).
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { GeneralSettings, Outcome, SettingsOperation, SystemPrompt } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import PHIcon from '../design/PHIcon.svelte'
  import { phFly } from '../design/motion'
  import Alert, { type AlertModel } from './Alert.svelte'
  import { TreeBuilder } from './board/model'
  import {
    formatNumber, generalForm, parseInteger, promptsForm, settingsTree, tabs, type NumberField, type SettingsTab
  } from './settings/model'
  import { hint, useAppShortcut } from './shortcuts'
  import { settingsTree as updateSection } from './updates/model'
  import { updates } from './updates/state.svelte'

  let { close = () => {}, refresh = () => {}, windowed = false }: { close?: () => void; refresh?: () => void; windowed?: boolean } = $props()
  let root: HTMLElement | undefined = $state()
  let back: HTMLButtonElement | undefined = $state()
  let alert: AlertModel | undefined = $state()
  let tab: SettingsTab = $state('general')
  let settings: GeneralSettings | undefined = $state()
  let prompts: SystemPrompt[] = $state([])
  /** Number fields being edited, by identifier: their text until Return saves it. */
  let fieldDrafts: Partial<Record<NumberField, string>> = $state({})
  /** Prompt editors' unsaved text, by prompt ID. */
  let promptDrafts: Record<string, string> = $state({})

  // Escape goes back to the board unless an alert or a menu takes it first; macOS's Settings window keeps it unused.
  useAppShortcut('cancel', () => !windowed && alert === undefined && document.querySelector('.ph-ctl-menu') === null, () => close())

  function fail(title: string, message?: string) {
    const subject = title.replace(/^Couldn't (save |choose )?/, '')
    alert = { title, message: message || 'Please try again.', buttons: [{ title: 'OK', role: 'cancel', help: `Dismiss ${subject} error` }] }
  }

  async function loadGeneral() {
    const latest = await window.playhouse.generalSettings().catch(() => undefined)
    if (!latest) return
    if (settings && latest.appearance !== settings.appearance) refresh()
    settings = latest
  }

  async function loadPrompts() {
    const latest = await window.playhouse.systemPrompts().catch(() => undefined)
    if (!latest) return
    // A prompt changed elsewhere (the CLI) replaces an editor that still showed the saved text.
    const drafts = { ...promptDrafts }
    for (const prompt of latest) {
      const previous = prompts.find(candidate => candidate.id === prompt.id)
      if (previous && previous.text !== prompt.text && drafts[prompt.id] === previous.text) delete drafts[prompt.id]
      if (drafts[prompt.id] === prompt.text) delete drafts[prompt.id]
    }
    promptDrafts = drafts
    prompts = latest
  }

  /** A native window opens with its first control focused where macOS's Keyboard navigation is on. */
  async function focusFirstControl() {
    if (!windowed || !await window.playhouse.keyboardNavigation() || document.activeElement !== document.body) return
    root?.querySelector<HTMLElement>('.settings-form :is(button, input):not(:disabled)')?.focus()
  }

  function choose(next: SettingsTab) {
    tab = next
    if (windowed) void window.playhouse.showSettingsTab(next)
    void (next === 'general' ? loadGeneral() : loadPrompts())
  }

  onMount(() => updates.follow())
  onMount(() => {
    back?.focus()
    void loadGeneral().then(focusFirstControl)
    void loadPrompts()
    let polling = false
    const timer = setInterval(async () => {
      if (polling) return
      polling = true
      try { await (tab === 'general' ? loadGeneral() : loadPrompts()) } finally { polling = false }
    }, 500)
    return () => clearInterval(timer)
  })

  const failed = (error: unknown): Outcome<unknown> => ({ ok: false, message: error instanceof Error ? error.message : String(error) })

  async function change(operation: SettingsOperation, failure: string): Promise<boolean> {
    const result = await window.playhouse.changeSetting(operation).catch(failed)
    if (!result.ok) fail(failure, result.message)
    await loadGeneral()
    return result.ok
  }

  const numberSettings: Record<NumberField, { failure: string; save: (value: number) => SettingsOperation; current: (settings: GeneralSettings) => number }> = {
    'token-usage-color-max-field': {
      failure: "Couldn't save token usage setting", current: settings => settings.tokenUsageColorMax,
      save: max => ({ op: 'set-token-usage-color-max', max })
    },
    'cpu-usage-color-max-field': {
      failure: "Couldn't save CPU usage setting", current: settings => settings.cpuUsageColorMax,
      save: max => ({ op: 'set-cpu-usage-color-max', max })
    },
    'auto-compaction-idle-minutes-field': {
      failure: "Couldn't save context compaction setting", current: settings => settings.autoCompaction.idleMinutes,
      save: idleMinutes => ({ op: 'set-auto-compaction', idleMinutes })
    },
    'auto-compaction-minimum-field': {
      failure: "Couldn't save context compaction setting", current: settings => settings.autoCompaction.minimumTokens,
      save: minimumTokens => ({ op: 'set-auto-compaction', minimumTokens })
    }
  }

  /**
   * Return in a number field saves it. The usage maxima, `.number` fields natively, go back to the
   * saved value when the text is no number; the compaction fields say "Enter a whole number." A
   * value the reader didn't change isn't saved, so it can't overwrite one saved elsewhere meanwhile.
   */
  async function commitField(id: NumberField) {
    const draft = fieldDrafts[id]
    if (draft === undefined || !settings) return
    const field = numberSettings[id]
    const value = parseInteger(draft)
    const rest = { ...fieldDrafts }
    delete rest[id]
    if (value === undefined) {
      if (id.startsWith('auto-compaction')) fail(field.failure, 'Enter a whole number.')
      else fieldDrafts = rest
      return
    }
    fieldDrafts = rest
    if (draft === formatNumber(field.current(settings))) return
    await change(field.save(value), field.failure)
  }

  async function chooseFolder() {
    const folder = settings?.defaultParentAvailable ? settings.defaultParentFolder : undefined
    const chosen = await window.playhouse.chooseFolder(folder).catch(() => null)
    if (chosen) await change({ op: 'set-parent', path: chosen }, "Couldn't choose folder")
  }

  function dropPromptDraft(id: string) {
    const rest = { ...promptDrafts }
    delete rest[id]
    promptDrafts = rest
  }

  async function savePrompt(prompt: SystemPrompt) {
    const text = promptDrafts[prompt.id] ?? prompt.text
    const result = await window.playhouse.changeSetting({ op: 'set-prompt', prompt: prompt.id, text }).catch(failed)
    if (result.ok) dropPromptDraft(prompt.id)
    else fail("Couldn't save system prompt", result.message)
    await loadPrompts()
  }

  async function resetPrompt(prompt: SystemPrompt) {
    await window.playhouse.changeSetting({ op: 'reset-prompt', prompt: prompt.id }).catch(failed)
    dropPromptDraft(prompt.id)
    await loadPrompts()
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    let form
    if (tab === 'general') {
      if (!settings) return undefined
      const current = settings
      form = generalForm(b, current, {
        // Natively a refused theme shares the folder alert.
        setAppearance: appearance => void change({ op: 'set-appearance', appearance }, "Couldn't choose folder").then(ok => { if (ok) refresh() }),
        toggleStatusSounds: () => void change({ op: 'set-status-sounds', enabled: !current.statusSounds }, "Couldn't save sound setting"),
        togglePromptSuggestions: () => void change({ op: 'set-prompt-suggestions', enabled: !current.promptSuggestions }, "Couldn't save suggestion setting"),
        toggleCompaction: () => void change({ op: 'set-auto-compaction', enabled: !current.autoCompaction.enabled }, "Couldn't save context compaction setting"),
        fieldText: (id, value) => fieldDrafts[id] ?? formatNumber(value),
        editField: (id, text) => { fieldDrafts = { ...fieldDrafts, [id]: text } },
        commitField: id => void commitField(id),
        chooseFolder: () => void chooseFolder(),
        clearFolder: () => void change({ op: 'clear-parent' }, "Couldn't choose folder")
      }, updateSection(b, updates.state, action => updates.run(action)))
    } else {
      form = promptsForm(b, prompts, {
        draft: prompt => promptDrafts[prompt.id] ?? prompt.text,
        edit: (prompt, text) => { promptDrafts = { ...promptDrafts, [prompt.id]: text } },
        save: prompt => void savePrompt(prompt),
        reset: prompt => void resetPrompt(prompt)
      })
    }
    const tree = windowed ? form : settingsTree(b, tab, choose, form)
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built?.builder.dispatch(node, event, value))
</script>

{#if windowed}
<section class="windowed" bind:this={root} data-testid="workspace-settings-page" aria-label="Settings">
  <header class="toolbar">
    <h1 data-testid="workspace-settings-title">{tabs.find(item => item.id === tab)?.title}</h1>
    <div class="tabs" data-testid="workspace-settings-bar">
      {#each tabs as item (item.id)}
        <button type="button" class="tab" class:selected={item.id === tab} aria-pressed={item.id === tab} data-testid="workspace-settings-tab-{item.id}"
          data-accessibility-value={item.id === tab ? 'selected' : undefined} onclick={() => choose(item.id)}>
          <PHIcon name={item.icon} size={19.25} /><span>{item.title}</span>
        </button>
      {/each}
    </div>
  </header>
  <div class="body settings-form" data-testid="workspace-settings">
    {#if built}<AtomNode node={built.tree} />{/if}
  </div>
  {#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}
</section>
{:else}
<section class="page" data-testid="workspace-settings-page" aria-label="Settings" transition:phFly={{ x: 120 }}>
  <header>
    <button type="button" class="back" bind:this={back} data-testid="close-workspace-settings" aria-label="Back"
      title={hint('Back to the board', 'cancel')} onclick={close}>
      <PHIcon name="chevron.left" size={13} />
    </button>
    <h1>Settings</h1>
  </header>
  <div class="body">
    {#if built}<AtomNode node={built.tree} />{/if}
  </div>
  {#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}
</section>
{/if}

<style>
  /* Nothing here paints a background: the window's own material shows through. */
  .windowed {
    --ph-focus-ring-color: light-dark(rgb(1 103 245 / 0.5), rgb(26 169 255 / 0.5)); --ph-focus-ring-width: 3.5px; --ph-focus-ring-offset: -0.5px;
    position: absolute; inset: 0; display: flex; flex-direction: column; -webkit-font-smoothing: auto;
  }
  .toolbar {
    display: flex; flex-direction: column; align-items: center; box-sizing: border-box; height: 88px; padding: 0; gap: 0; flex-shrink: 0;
    box-shadow: inset 0 -1px 0 light-dark(rgb(0 0 0 / 0.1), rgb(35 35 35)); user-select: none; -webkit-user-select: none; -webkit-app-region: drag;
  }
  .toolbar h1 { height: 32px; line-height: 30px; color: light-dark(rgb(0 0 0 / 0.7), rgb(255 255 255 / 0.566)); }
  .tabs { display: flex; -webkit-app-region: no-drag; }
  .tab {
    display: grid; grid-template-rows: 29px 14px; justify-items: center; box-sizing: border-box; height: 48px; margin: 0;
    padding: 0 7px 5px; border: none; border-radius: 9px; background: none; color: light-dark(rgb(0 0 0 / 0.555), rgb(255 255 255 / 0.5));
    font: 400 11px var(--ph-font-system); line-height: 14px; white-space: nowrap; cursor: default;
  }
  .tab :global(.icon) { align-self: center; translate: 0 1.4px; color: light-dark(rgb(0 0 0 / 0.5), rgb(255 255 255 / 0.566)); }
  .tab.selected :global(.icon) { color: light-dark(#0070f5, var(--ph-color-accent)); }
  .tab.selected {
    color: light-dark(#0066eb, #0d87ff); background: light-dark(#ffffff, rgb(255 255 255 / 0.01));
    box-shadow: inset 0 0 0 0.5px light-dark(transparent, rgb(190 255 255 / 0.1)), inset 0 0 0 1px light-dark(transparent, rgb(190 255 255 / 0.08)), 0 4px 18px rgb(0 0 0 / 0.06);
  }
  .tab:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .page {
    position: absolute; inset: 0; z-index: 6; display: flex; flex-direction: column; background: var(--ph-color-window);
    box-shadow: 0 0 16px rgb(0 0 0 / 0.25);
  }
  header { display: flex; align-items: center; gap: 8px; padding: 8px 16px; box-shadow: 0 1px 0 var(--ph-color-separator); }
  h1 { margin: 0; font: 700 13px var(--ph-font-system); color: var(--ph-color-primary); }
  .back {
    display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); cursor: default;
  }
  .back:hover { background: var(--ph-hover-fill); }
  .back:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .body { display: flex; flex-direction: column; flex: 1 1 auto; min-height: 0; }
</style>
