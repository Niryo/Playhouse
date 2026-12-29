<!--
  A message's attached images (ConversationMessageRendering's images): each a button that opens
  it full size, at most 260 × 220 in a user bubble and 520 × 420 in a reply, rounded 12. Images a
  history read deferred show the "Loading image…" placeholder, which asks the store for them once
  it scrolls into view.
-->
<script lang="ts">
  import type { ConversationMessage } from '../../api'
  import type { TranscriptStore } from './store.svelte'

  let { store, message, reply, open }: {
    store: TranscriptStore; message: ConversationMessage; reply: boolean; open: (url: string) => void
  } = $props()
  const urls = $derived(message.imagesDeferred ? store.images.get(message.id) : message.imageDataURLs)
  const max = $derived(reply ? { width: 520, height: 420 } : { width: 260, height: 220 })

  // A deferred image is read once its placeholder scrolls into view, as the native rows load
  // theirs when they appear, so opening a conversation reads none of the earlier ones.
  let placeholder = $state<HTMLElement | null>(null)
  $effect(() => {
    const element = placeholder
    if (!element) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) store.requestImages([message])
    })
    observer.observe(element)
    return () => observer.disconnect()
  })
</script>

{#if message.imagesDeferred && !urls}
  <div class="placeholder" bind:this={placeholder} data-testid={`deferred-chat-image-${message.id}`} role="img" aria-label="Loading attached image">
    <span class="spinner"></span><span>Loading image…</span>
  </div>
{:else if urls?.length}
  <div class="images" class:reply>
    {#each urls as url, index (index)}
      <button type="button" class="image" data-testid={`chat-image-${message.id}-${index}`} aria-label="Open attached image"
        title="Open image at full size" onclick={() => open(url)}>
        <img src={url} alt="" onload={event => {
          const image = event.currentTarget as HTMLImageElement
          image.style.width = Math.min(max.width, max.height * image.naturalWidth / image.naturalHeight) + 'px'
        }} />
      </button>
    {/each}
  </div>
{/if}

<style>
  .images { display: flex; flex-wrap: wrap; gap: 8px; justify-content: flex-end; }
  .images.reply { justify-content: flex-start; }
  .image { all: unset; display: block; max-width: 100%; border-radius: 12px; overflow: hidden; cursor: pointer; }
  .image:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  img { display: block; max-width: 100%; height: auto; object-fit: contain; }
  .placeholder {
    display: flex; align-items: center; justify-content: center; gap: 8px; width: 220px; height: 96px; border-radius: 12px;
    background: var(--ph-color-panel); color: var(--ph-color-secondary); font-size: 12px;
  }
  .spinner {
    width: 12px; height: 12px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
</style>
