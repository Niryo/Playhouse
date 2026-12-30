<!--
  A plugin's editor (KanbanBoardView's pluginChat): its standalone conversation beside the live
  preview, each half the page. The conversation's header is Back (Command-[) and "Plugin editor",
  with no title, status or repositories; its empty state asks the user to describe the plugin and
  lists the name, placement and presentation chosen at setup, which the user can change by
  asking. Back saves the composer's draft and, while the plugin's draft has unpublished changes,
  says it is kept as a draft before the editor closes.
-->
<script lang="ts">
  import { onMount, tick } from 'svelte'
  import type { PluginEditorSession } from '../../../api'
  import PHIcon from '../../design/PHIcon.svelte'
  import Transcript from '../../conversation/Transcript.svelte'
  import { transcriptFor } from '../../conversation/store.svelte'
  import Alert from '../../shell/Alert.svelte'
  import Composer from '../../shell/composer/Composer.svelte'
  import { AppShortcut, hint, useAppShortcut } from '../../shell/shortcuts'
  import { placementTitle } from '../registry.svelte'
  import PluginAuthoringPreview from './PluginAuthoringPreview.svelte'

  let { session, close, active }: { session: PluginEditorSession; close: () => void; active: boolean } = $props()

  // svelte-ignore state_referenced_locally
  const transcript = transcriptFor(session.task.id)
  let composer: Composer | undefined = $state()
  let leaving = $state(false)
  let draftNotice = $state(false)
  let failure = $state('')
  onMount(() => {
    const stop = window.playhouse.onChange(() => transcript.storeChanged())
    return () => { stop(); transcript.close() }
  })

  const presentationTitles: Record<string, string> = {
    popover: 'Popover', modal: 'Modal', sidebar: 'Side panel', page: 'Page', inline: 'Inline', section: 'Collapsible section', headless: 'Headless (slash commands only)'
  }
  /** emptyConversationPluginDetailRows: the choices the editor started from. */
  const details = $derived([
    ...(session.authoringName ? [{ id: 'name', label: 'Name', value: session.authoringName }] : []),
    ...(session.pluginPlacement ? [{ id: 'placement', label: 'Placement', value: placementTitle[session.pluginPlacement] ?? session.pluginPlacement }] : []),
    ...(session.authoringPresentation ? [{ id: 'presentation', label: 'Opens as', value: presentationTitles[session.authoringPresentation] ?? session.authoringPresentation }] : [])
  ])

  /** saveAndBack: the composer's draft is saved; a draft with unpublished changes says so first. */
  async function back() {
    if (leaving) return
    leaving = true
    failure = ''
    try {
      await composer?.flush()
      const state = await window.playhouse.pluginAction({ op: 'versions', pluginID: session.authoredPluginID })
      if (state.ok && (state.value as { hasChanges?: boolean }).hasChanges) { draftNotice = true; return }
      close()
    } catch {
      failure = "Couldn't save the draft. Try again."
    } finally {
      leaving = false
    }
  }
  useAppShortcut(AppShortcut.back, () => active && !draftNotice, () => void back())
  void tick().then(() => composer?.focus())
</script>

<div class="editor" data-testid="plugin-editor">
  <section class="conversation" aria-label="Plugin editor conversation">
    <header class="header" data-testid="conversation-header">
      <button type="button" class="back" data-testid="back-to-board-button" aria-label="Back to Kanban board"
        title={hint('Back to Kanban', AppShortcut.back)} disabled={leaving} onclick={() => void back()}>
        <PHIcon name="chevron.left" size={13} />
      </button>
      <span class="title" data-testid="plugin-editor-title">Plugin editor</span>
      {#if failure}<span class="failure" role="alert">{failure}</span>{/if}
    </header>
    <div class="history" data-testid="conversation-history">
      <Transcript store={transcript} provider={session.task.provider} empty={emptyConversation} />
    </div>
    <Composer bind:this={composer} task={session.task} isNew={false} {transcript} {active} pluginEditor scheduled={() => {}} removed={() => {}}
      fail={message => { failure = message }} showRepositoryPicker={() => {}} openSkills={() => {}} />
  </section>
  <div class="divider"></div>
  <PluginAuthoringPreview task={session.task} pluginID={session.authoredPluginID} {close} />
</div>
{#if draftNotice}
  <Alert alert={{ title: 'Draft saved', message: 'Your changes are saved as a draft. You can return and continue editing later.',
    buttons: [{ title: 'OK', role: 'default', testID: 'plugin-draft-saved-ok', help: 'Close plugin editor', action: close }] }}
    close={() => { draftNotice = false }} />
{/if}

{#snippet emptyConversation()}
  <div class="empty" data-testid="empty-conversation" role="group" aria-label="Empty conversation">
    <PHIcon name="bubble.left.and.bubble.right" size={29} color="var(--ph-color-theme-accent)" label="Conversation" />
    <span class="prompt" data-testid="model-prompt" aria-label="Describe your plugin in the prompt below.">Describe your plugin in the prompt below.</span>
    <div class="details" data-testid="plugin-details" role="group" aria-label="Plugin details">
      {#if details.length}
        <div class="rows">
          {#each details as row (row.id)}
            <div class="row" data-testid={`plugin-detail-${row.id}`} role="group" aria-label={`${row.label}: ${row.value}`}>
              <span class="label">{row.label}</span><span class="value">{row.value}</span>
            </div>
          {/each}
        </div>
      {/if}
      <span class="hint" data-testid="plugin-details-change-hint">Want to change any of these, even the name? Just ask in your prompt.</span>
    </div>
  </div>
{/snippet}

<style>
  .editor { position: absolute; inset: 0; display: flex; background: var(--ph-color-window); }
  .conversation { position: relative; flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; }
  .divider { width: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); }
  .header {
    display: flex; align-items: center; gap: 12px; padding: 15px 26px; flex-shrink: 0;
    box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .back {
    display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); cursor: default;
  }
  .back:hover { background: var(--ph-hover-fill); }
  .title { flex: 1 1 auto; font: 700 13px var(--ph-font-system); color: var(--ph-color-primary); }
  .failure { font-size: 12px; color: var(--ph-control-red); }
  .history { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; justify-content: center; }
  .empty { display: flex; flex-direction: column; align-items: center; gap: 14px; padding: 38px 30px; }
  .prompt { font-size: 14px; font-weight: 500; color: var(--ph-color-secondary); }
  .details { display: flex; flex-direction: column; align-items: center; gap: 12px; max-width: 360px; }
  .rows {
    display: flex; flex-direction: column; gap: 6px; padding: 12px 16px; border-radius: 8px; font-size: 13px;
    background: color-mix(in srgb, var(--ph-color-primary) 5%, transparent);
  }
  .row { display: flex; align-items: baseline; gap: 14px; }
  .label { width: 72px; text-align: end; color: var(--ph-color-secondary); }
  .value { font-weight: 500; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; color: var(--ph-color-primary); }
  .hint { font-size: 12px; color: var(--ph-color-tertiary); text-align: center; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>
