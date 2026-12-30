<!--
  The plugin setup or editor page over the board and any open task (editor.svelte.ts). Opening one
  closes the open task and the standalone chat, as the native board shows it in their place. An
  editor reads its conversation from `plugin sessions` (the daemon may still be saving one it just
  created, so it is read again briefly), and closes once its plugin is deleted or discarded, from
  this window or the CLI, which removes the conversation.
-->
<script lang="ts">
  import type { PluginEditorSession } from '../../../api'
  import type { Navigation } from '../../shell/navigation.svelte'
  import { alertPlugin } from '../alerts.svelte'
  import { pluginRegistry } from '../registry.svelte'
  import { closePluginEditor, finishPluginSetup, pluginEditor } from './editor.svelte'
  import PluginCreationSetup from './PluginCreationSetup.svelte'
  import PluginEditor from './PluginEditor.svelte'

  let { nav }: { nav: Navigation } = $props()
  let session = $state<PluginEditorSession | undefined>()

  const shown = $derived(pluginEditor.setup !== undefined || pluginEditor.sessionID !== undefined)
  $effect(() => {
    nav.pluginEditorShown = shown
    if (!shown) return
    // The setup and the editor take the board's place: the open task and the chat close.
    nav.chatShown = false
    if (nav.route.kind === 'task') void nav.back()
  })

  // openPluginConversation: the conversation the daemon just created can take a moment to read back.
  $effect(() => {
    const id = pluginEditor.sessionID
    void pluginEditor.opened
    if (!id) { session = undefined; return }
    if (session?.id === id) return
    let cancelled = false
    void (async () => {
      for (let attempt = 0; attempt < 100 && !cancelled; attempt++) {
        const result = await window.playhouse.pluginAction({ op: 'session', taskID: id })
        if (cancelled) return
        if (result.ok && result.value) { session = result.value as PluginEditorSession; return }
        await new Promise(resolve => setTimeout(resolve, 100))
      }
      if (!cancelled && pluginEditor.sessionID === id) {
        closePluginEditor()
        alertPlugin('Couldn\u2019t save changes', 'Couldn\u2019t open the plugin conversation.')
      }
    })()
    return () => { cancelled = true }
  })

  // A deleted or discarded plugin takes its editor conversation with it: its open editor closes.
  $effect(() => {
    const id = session?.id
    if (!id || !pluginRegistry.loaded) return
    if (!pluginRegistry.sessions.some(entry => entry.id === id)) {
      // The registry may predate an editor just created; check the daemon before closing.
      void window.playhouse.pluginAction({ op: 'session', taskID: id }).then(result => {
        if (result.ok && !result.value && pluginEditor.sessionID === id) closePluginEditor()
      })
    }
  })
</script>

{#if pluginEditor.setup !== undefined}
  {@const placement = pluginEditor.setup}
  <div class="page">
    {#key placement}
      <PluginCreationSetup {placement} starting={pluginEditor.starting} cancel={closePluginEditor}
        start={(name, presentation) => void finishPluginSetup(placement, name, presentation)} />
    {/key}
  </div>
{:else if session && pluginEditor.sessionID === session.id}
  <div class="page">
    {#key session.id}
      <PluginEditor {session} close={closePluginEditor} active={nav.page === null} />
    {/key}
  </div>
{/if}

<style>
  .page { position: absolute; inset: 0; z-index: 1; background: var(--ph-color-window); }
</style>
