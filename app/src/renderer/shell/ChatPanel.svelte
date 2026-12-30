<!--
  The standalone chat's overlay (ChatSidebarLayout) beside the Kanban sidebar: it opens (or
  creates) the chat, then shows it (StandaloneChat); until then, its empty state.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import type { Navigation } from './navigation.svelte'
  import StandaloneChat from './chat/StandaloneChat.svelte'

  let { nav, embedded = false }: { nav: Navigation; embedded?: boolean } = $props()
  let chatID = $state<string | undefined>()
  onMount(() => {
    let closed = false
    void window.playhouse.standaloneChat().then(id => { if (id && !closed) chatID = id })
    return () => { closed = true }
  })
</script>

{#if chatID}
  <StandaloneChat {embedded} {nav} {chatID} />
{:else}
  <section class="chat" class:embedded data-testid="chat-sidebar" aria-label="Standalone chat" style:width={embedded ? '100%' : `${nav.chatWidth}px`}>
    <div class="empty" data-testid="empty-conversation">
      <PHIcon name="bubble.left.and.bubble.right" size={28} color="var(--ph-color-theme-accent)" />
      <span>Chat</span>
    </div>
  </section>
{/if}

<style>
  .chat {
    position: absolute; top: 0; bottom: 0; left: 217px; z-index: 2; box-sizing: border-box; display: flex; flex-direction: column;
    background: var(--ph-color-window); box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .chat.embedded { left: 0; max-width: 100%; }
  .empty { flex: 1 1 auto; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 10px;
    color: var(--ph-color-secondary); font-size: 13px; }
</style>
