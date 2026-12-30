<!--
  The parallel pages beside the chat (ParallelChatBubblesView): a stack of 260-point cards 12
  points past the chat's edge, each with its question, Answering (a spinner) while it runs or
  Answered (a check) once done, and Close, which returns the page into the chat at its
  placeholder once it has answered. A question just sent shows as an answering card until its
  bubble exists. Clicking an answered card opens its page in a panel beside the stack (or over
  it when both don't fit), with the conversation, its own composer (a follow-up continues the page
  in its provider session; the chat's comments and Send in parallel stay the chat's) and Back to
  the bubble.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../../design/PHIcon.svelte'
  import Transcript from '../../conversation/Transcript.svelte'
  import { transcriptFor, type TranscriptStore } from '../../conversation/store.svelte'
  import type { ChatBubbles } from './bubbles.svelte'
  import Composer from '../composer/Composer.svelte'
  import { setComments } from '../../conversation/commentState.svelte'

  // The chat's unsent comments belong to the chat's own sends, not a parallel page's.
  setComments(undefined)

  let { bubbles, left, closed }: { bubbles: ChatBubbles; left: number; closed: () => void } = $props()

  let visibleWidth = $state(window.innerWidth)
  onMount(() => {
    const resized = () => { visibleWidth = window.innerWidth }
    window.addEventListener('resize', resized)
    return () => window.removeEventListener('resize', resized)
  })
  const cardWidth = 260
  const panelWidth = $derived(Math.min(520, Math.max(320, visibleWidth - left - 12)))
  /** Side by side when both fit; else the panel lies over the stack. */
  const sideBySide = $derived(left + cardWidth + 12 + panelWidth <= visibleWidth)
  const open = $derived(bubbles.bubbles.find(bubble => bubble.id === bubbles.openID))
  const shows = $derived(bubbles.bubbles.length > 0 || bubbles.pending.length > 0)

  let panelStore = $state.raw<TranscriptStore | undefined>()
  $effect(() => {
    const id = open?.id
    if (!id) { panelStore = undefined; return }
    const store = transcriptFor(id)
    panelStore = store
    // The page's turns are the chat's (followed through their history): any board or turn change
    // reads its newest messages again, coalesced by the store, while the panel is open.
    const stopChanges = window.playhouse.onChange(() => store.changed())
    const stopRuntime = window.playhouse.onConversationRuntime(() => store.changed())
    return () => { stopChanges(); stopRuntime(); store.close() }
  })
</script>

{#if shows && !(open && !sideBySide)}
  <div class="stack" data-testid="parallel-chat-bubbles" role="group" aria-label="Parallel pages" style:left="{left}px">
    {#each bubbles.bubbles as bubble (bubble.id)}
      {@const running = bubble.isRunning || bubbles.closing.has(bubble.id)}
      <div class="card" class:open={bubbles.openID === bubble.id} data-testid="parallel-chat-bubble" data-accessibility-value={bubble.id}>
        {#if running}
          <span class="spinner" data-testid="parallel-chat-bubble-progress" role="progressbar" aria-label="Answering"></span>
        {:else}
          <span class="done" data-testid="parallel-chat-bubble-done" role="img" aria-label="Answered"><PHIcon name="checkmark.circle.fill" size={12} /></span>
        {/if}
        <button type="button" class="open-button" data-testid="parallel-chat-bubble-open" aria-label={bubble.prompt}
          data-accessibility-value={bubble.isRunning ? 'Answering' : 'Answered'} title={bubble.isRunning ? 'Still answering' : 'Open this parallel page'}
          disabled={bubble.isRunning} onclick={() => { bubbles.openID = bubbles.openID === bubble.id ? undefined : bubble.id }}>{bubble.prompt}</button>
        <button type="button" class="close" data-testid="parallel-chat-bubble-close" aria-label="Close parallel page"
          title={running ? 'A parallel page closes once it has answered' : 'Close and return this page to the chat'}
          disabled={running} onclick={() => void bubbles.close(bubble.id, closed)}><PHIcon name="xmark" size={10} /></button>
      </div>
    {/each}
    {#each bubbles.pending as pending (pending.key)}
      <div class="card" data-testid="parallel-chat-bubble">
        <span class="spinner" data-testid="parallel-chat-bubble-progress" role="progressbar" aria-label="Answering"></span>
        <button type="button" class="open-button" data-testid="parallel-chat-bubble-open" aria-label={pending.prompt}
          data-accessibility-value="Answering" title="Still answering" disabled>{pending.prompt}</button>
      </div>
    {/each}
  </div>
{/if}
{#if open && panelStore}
  <section class="panel" data-testid="parallel-chat-panel" aria-label="Parallel page"
    style:left="{sideBySide ? left + cardWidth + 12 : Math.max(left, visibleWidth - panelWidth - 12)}px" style:width="{panelWidth}px">
    <header class="header" data-testid="conversation-header">
      <button type="button" class="back" data-testid="back-to-board-button" aria-label="Back to the bubble" title="Back to the bubble"
        onclick={() => { bubbles.openID = undefined }}><PHIcon name="chevron.left" size={13} /></button>
      <h1 data-testid="conversation-title">{open.prompt}</h1>
    </header>
    <div class="body">
      {#key open.id}<Transcript store={panelStore} standalone testID="conversation-scroll-view" />{/key}
    </div>
    {#if panelStore.task}
      {#key open.id}
        <Composer task={panelStore.task} isNew={false} transcript={panelStore} scheduled={() => {}} removed={() => {}}
          fail={() => {}} showRepositoryPicker={() => {}} openSkills={() => {}} />
      {/key}
    {/if}
  </section>
{/if}

<style>
  .stack { position: absolute; top: 16px; bottom: 16px; z-index: 3; width: 260px; display: flex; flex-direction: column; gap: 8px; pointer-events: none; }
  .card {
    pointer-events: auto; box-sizing: border-box; width: 260px; display: flex; align-items: center; gap: 8px; padding: 9px 12px; border-radius: 14px;
    background: var(--ph-color-panel); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 12%, transparent), 0 3px 8px rgb(0 0 0 / 0.18);
  }
  .card.open { box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-accent) 60%, transparent), 0 3px 8px rgb(0 0 0 / 0.18); }
  .spinner {
    flex-shrink: 0; width: 10px; height: 10px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
  .done { flex-shrink: 0; display: inline-flex; color: var(--ph-color-green, #34c759); }
  button { all: unset; cursor: default; }
  .open-button {
    flex: 1 1 auto; min-width: 0; font-size: 12px; font-weight: 500; color: var(--ph-color-primary);
    display: -webkit-box; -webkit-line-clamp: 2; line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden;
  }
  .open-button:disabled { color: var(--ph-color-secondary); }
  .close { flex-shrink: 0; display: inline-flex; align-items: center; justify-content: center; width: 18px; height: 18px; border-radius: 9px; color: var(--ph-color-secondary); }
  .close:hover:not(:disabled) { background: var(--ph-hover-fill); }
  .close:disabled { opacity: 0.4; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); border-radius: 4px; }
  .panel {
    position: absolute; top: 16px; bottom: 16px; z-index: 4; display: flex; flex-direction: column; border-radius: 14px; overflow: hidden;
    background: var(--ph-color-window); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 10%, transparent), 0 6px 16px rgb(0 0 0 / 0.25);
  }
  .header { display: flex; align-items: center; gap: 10px; padding: 12px 16px; box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); }
  .back { display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border-radius: 6px; color: var(--ph-color-primary); }
  .back:hover { background: var(--ph-hover-fill); }
  h1 { margin: 0; font: 600 14px var(--ph-font-system); color: var(--ph-color-primary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .body { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; }
</style>
