<!--
  The standalone chat's overlay (ChatSidebarLayout): beside the Kanban sidebar, below the
  header, 460 points wide over the columns, which stay where they are underneath. While it
  shows, the window's minimum width grows by the chat's, as the native window's does. It is
  part of the board, so a task conversation covers it and Back shows it again as it was.
  Its transcript is the same paged, virtualized one a task shows, with the standalone chat's
  narrower spacers; its composer and its pages (separators, anchors and their search) belong to
  the parallel-chats port.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import Transcript from '../conversation/Transcript.svelte'
  import { transcriptFor } from '../conversation/store.svelte'
  import type { Navigation } from './navigation.svelte'

  let { nav }: { nav: Navigation } = $props()
  /** KanbanBoardView's minimum: the board's 980 points, the sidebar and its rule, and the chat. */
  const width = 460
  let transcript = $state.raw<ReturnType<typeof transcriptFor> | undefined>()
  onMount(() => {
    void window.playhouse.setMinimumWidth(980 + 217 + width)
    let closed = false
    let store: ReturnType<typeof transcriptFor> | undefined
    void window.playhouse.standaloneChat().then(id => {
      if (!id || closed) return
      store = transcriptFor(id)
      transcript = store
    })
    const stop = window.playhouse.onChange(() => store?.changed())
    return () => {
      closed = true
      stop()
      store?.close()
      void window.playhouse.setMinimumWidth(980)
    }
  })
</script>

<section class="chat" data-testid="chat-sidebar" aria-label="Standalone chat" style:width="{width}px">
  {#if transcript}
    <Transcript store={transcript} standalone empty={emptyChat} />
  {:else}
    {@render emptyChat()}
  {/if}
  <button type="button" class="close" data-testid="close-chat-sidebar-button" aria-label="Hide the standalone chat"
    title="Hide the standalone chat" onclick={() => { nav.chatShown = false }}>
    <PHIcon name="xmark" size={11} />
  </button>
</section>

{#snippet emptyChat()}
  <div class="empty" data-testid="empty-conversation">
    <PHIcon name="bubble.left.and.bubble.right" size={28} color="var(--ph-color-theme-accent)" />
    <span>Chat</span>
  </div>
{/snippet}

<style>
  .chat {
    position: absolute; top: 0; bottom: 0; left: 217px; z-index: 2; box-sizing: border-box; display: flex; flex-direction: column;
    background: var(--ph-color-window); box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .empty { flex: 1 1 auto; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 10px;
    color: var(--ph-color-secondary); font-size: 13px; }
  .close {
    position: absolute; top: 10px; right: 10px; display: inline-flex; align-items: center; justify-content: center; width: 24px; height: 24px;
    border: none; border-radius: 6px; background: none; color: var(--ph-color-secondary); cursor: default;
  }
  .close:hover { background: var(--ph-hover-fill); }
  .close:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>
