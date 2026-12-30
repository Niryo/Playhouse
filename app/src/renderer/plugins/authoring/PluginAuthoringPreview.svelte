<!--
  The plugin editor's live preview (PluginAuthoringPreview, `plugin-creation-preview`): a header
  with Preview, the draft's Version, Restore version (the saved versions, newest first), Discard
  changes (shown while the draft differs from the published plugin, and always for a plugin never
  saved) and Publish (Command-S, enabled only with unpublished changes); below it the draft running
  in the daemon's plugin runtime with the editor conversation as its task, run again whenever the
  agent changes its manifest or script, or the empty prompt while there is no valid draft. A
  composer plugin gets a preview composer (`plugin-preview-composer`) whose draft and selection
  are its composer context and which its `Playhouse.ui.composer` calls edit. The draft's state is
  read from `plugin versions` once a second, as the native preview polls its library.
-->
<script lang="ts">
  import { onMount, tick } from 'svelte'
  import type { PluginDraftState, Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch } from '../../atoms/common'
  import Alert, { type AlertModel } from '../../shell/Alert.svelte'
  import { TreeBuilder } from '../../shell/board/model'
  import type { ComposerEdit, PluginUIActions } from '../host'
  import PluginSurfaceBox from '../PluginSurfaceBox.svelte'
  import { surfaceSize } from '../registry.svelte'
  import PluginSurfaceView from '../PluginSurfaceView.svelte'

  let { task, pluginID, close }: { task: Task; pluginID: string; close: () => void } = $props()

  let draftState = $state<PluginDraftState | undefined>()
  let confirmDiscard = $state(false)
  let operationError = $state<string | undefined>()
  const plugin = $derived(draftState?.draft)
  const isSaved = $derived(draftState?.installed ?? true)
  const hasChanges = $derived(draftState?.hasChanges ?? false)
  const versions = $derived(draftState?.versions ?? [])

  async function load() {
    const result = await window.playhouse.pluginAction({ op: 'versions', pluginID })
    if (result.ok) draftState = result.value as PluginDraftState
  }
  onMount(() => {
    void load()
    const timer = setInterval(() => void load(), 1000)
    return () => clearInterval(timer)
  })

  async function perform(op: 'save' | 'discard' | 'restore', version?: number) {
    const result = await window.playhouse.pluginAction(op === 'restore' ? { op, pluginID, version: version! } : { op, pluginID })
    if (!result.ok) { operationError = result.message; return }
    const value = (result.value ?? {}) as { deleted?: boolean; draftSyncFailed?: boolean }
    // The bridge decides: a plugin it found unsaved was deleted with this conversation, so its editor closes.
    if (value.deleted) { close(); return }
    if (value.draftSyncFailed) operationError = 'The plugin was published, but the draft could not be refreshed. Your existing draft was preserved.'
    await load()
  }

  // The preview composer of a composer plugin: its draft and selection, which the plugin edits.
  let previewDraft = $state('')
  let selection = $state({ location: 0, length: 0 })
  let previewComposer: HTMLTextAreaElement | undefined = $state()
  function readSelection() {
    if (!previewComposer) return
    const start = previewComposer.selectionStart, end = previewComposer.selectionEnd
    if (start !== selection.location || end - start !== selection.length) selection = { location: start, length: end - start }
  }
  $effect(() => {
    const changed = () => { if (document.activeElement === previewComposer) readSelection() }
    document.addEventListener('selectionchange', changed)
    return () => document.removeEventListener('selectionchange', changed)
  })
  function applyComposerEdit(edit: ComposerEdit) {
    if (edit.kind === 'focus') { previewComposer?.focus(); return }
    const length = previewDraft.length
    const location = Math.min(Math.max(0, selection.location), length)
    const selected = Math.min(Math.max(0, selection.length), length - location)
    const [from, to] = edit.kind === 'setDraft' ? [0, length] : edit.kind === 'insertText' ? [location + selected, location + selected] : [location, location + selected]
    previewDraft = previewDraft.slice(0, from) + edit.text + previewDraft.slice(to)
    const caret = from + edit.text.length
    selection = { location: caret, length: 0 }
    void tick().then(() => previewComposer?.setSelectionRange(caret, caret))
  }
  const composerContext = $derived.by(() => {
    const location = Math.min(selection.location, previewDraft.length)
    const length = Math.min(selection.length, previewDraft.length - location)
    return { draft: previewDraft, selection: { location, length, text: previewDraft.slice(location, location + length) } }
  })
  const isComposerPlugin = $derived(plugin?.placement === 'composerActions')
  const surfaceProps = $derived(isComposerPlugin ? { composer: composerContext } : undefined)
  const actions: PluginUIActions = { composer: applyComposerEdit }

  const header = $derived.by(() => {
    const b = new TreeBuilder()
    const children = [
      b.node('Text', { text: 'Preview', textStyle: 'headline' }),
      b.node('Spacer', {}),
      ...(plugin ? [b.node('Text', { text: `Version ${plugin.version}`, color: 'secondary', testID: 'plugin-version-label' })] : []),
      b.node('Menu', {
        text: 'Restore version', indicator: true, disabled: versions.length === 0, style: 'automatic', testID: 'plugin-restore-version-menu',
        help: 'Restore an earlier saved version of this plugin',
        items: [versions.map(version => ({ id: String(version), title: `Version ${version}`, help: 'Restore this plugin version', testID: `plugin-restore-version-${version}` }))]
      }, [], (event, value) => {
        const version = versions.find(candidate => String(candidate) === value)
        if (event === 'onMenu' && version !== undefined) void perform('restore', version)
      }, ['onMenu']),
      // A plugin that was never saved is itself unpublished, so it can always be discarded.
      ...(!isSaved || hasChanges ? [b.node('Button', {
        style: 'automatic', label: 'Discard changes', testID: 'plugin-discard-changes-button',
        help: isSaved ? 'Reset the draft to the published plugin' : 'Delete this unsaved plugin and its conversation'
      }, [b.node('Text', { text: 'Discard changes' })], event => { if (event === 'onPress') confirmDiscard = true }, ['onPress'])] : []),
      b.node('Button', {
        style: 'automatic', label: 'Publish', testID: 'plugin-publish-button', disabled: !hasChanges, shortcut: 'cmd+s',
        help: hasChanges ? 'Publish this plugin draft' : 'No unpublished changes'
      }, [b.node('Text', { text: 'Publish' })], event => { if (event === 'onPress') void perform('save') }, ['onPress'])
    ]
    return { tree: b.node('Stack', { axis: 'h', spacing: 8, fillWidth: true, padding: 16 }, children), builder: b }
  })
  const empty = $derived.by(() => {
    const b = new TreeBuilder()
    const errors = plugin?.errors ?? []
    return b.node('Stack', { axis: 'v', spacing: 10, testID: 'plugin-preview-empty' }, [
      b.node('Icon', { name: 'square.on.square', textStyle: 'largeTitle', size: 26 }),
      b.node('Text', { text: 'Your plugin preview will appear here', textStyle: 'headline' }),
      errors.length
        ? b.node('Text', { text: errors.join('\n'), color: 'secondary', textStyle: 'caption', testID: 'plugin-preview-errors' })
        : b.node('Text', { text: 'Describe your plugin in the conversation to get started.', color: 'secondary' })
    ])
  })
  setDispatch((node, event, value) => header.builder.dispatch(node, event, value))

  const discardAlert = $derived.by((): AlertModel => ({
    title: isSaved ? 'Discard changes?' : 'Discard plugin?',
    message: isSaved ? 'The preview will be reset to the published plugin.' : 'This plugin was never saved. Its draft and this conversation will be deleted.',
    buttons: [
      { title: 'Discard', role: 'destructive', testID: 'plugin-discard-confirm', help: 'Discard the unpublished changes', action: () => void perform('discard') },
      { title: 'Cancel', role: 'cancel', testID: 'plugin-discard-cancel', help: 'Keep the unpublished changes' }
    ]
  }))
</script>

<section class="preview" data-testid="plugin-creation-preview" aria-label="Plugin preview">
  <AtomNode node={header.tree} />
  <div class="rule"></div>
  {#if plugin?.valid}
    <div class="surface">
      {#key draftState?.draftSignature}
        {#if plugin.presentation === 'popover'}
          <div class="preview-popover">
            <PluginSurfaceBox {...surfaceSize(plugin)}>
              <PluginSurfaceView {plugin} draft taskID={task.id} props={surfaceProps} {actions} />
            </PluginSurfaceBox>
          </div>
        {:else}
          <PluginSurfaceView {plugin} draft taskID={task.id} props={surfaceProps} {actions} />
        {/if}
      {/key}
    </div>
    {#if isComposerPlugin}
      <div class="composer">
        <textarea bind:this={previewComposer} bind:value={previewDraft} data-testid="plugin-preview-composer" aria-label="Preview message"
          title="Preview composer" rows="1" oninput={readSelection} onselect={readSelection} onkeyup={readSelection} onmouseup={readSelection}></textarea>
      </div>
    {/if}
  {:else}
    <div class="empty"><AtomNode node={empty} /></div>
  {/if}
</section>
{#if confirmDiscard}<Alert alert={discardAlert} close={() => { confirmDiscard = false }} />{/if}
{#if operationError !== undefined}
  <Alert alert={{ title: 'Plugin operation', message: operationError, buttons: [{ title: 'OK', role: 'default', testID: 'plugin-operation-ok', help: 'Dismiss plugin operation message' }] }}
    close={() => { operationError = undefined }} />
{/if}

<style>
  .preview { position: relative; flex: 1 1 0; min-width: 0; display: flex; flex-direction: column; background: var(--ph-color-window); }
  .rule { height: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); }
  .preview-popover { overflow: auto; }
  .surface { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; overflow: hidden; }
  .surface > :global(*) { flex: 1 1 auto; min-height: 0; }
  .empty { flex: 1 1 auto; display: flex; align-items: center; justify-content: center; text-align: center; padding: 16px; }
  .composer { flex-shrink: 0; padding: 16px; }
  textarea {
    box-sizing: border-box; width: 100%; min-height: 36px; max-height: 160px; resize: none; padding: 8px 10px; border-radius: 10px;
    border: none; outline: none; background: var(--ph-color-panel); color: var(--ph-color-primary); font: 13px var(--ph-font-system);
    box-shadow: inset 0 0 0 1px light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1)); field-sizing: content;
  }
</style>
