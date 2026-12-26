<!--
  A conversation's transcript (TaskConversationTranscriptView): the history read a page at a time
  from the daemon's store, in an 820-point column (28-point sides, 24-point ends, 16 between rows),
  virtualized with TanStack Virtual: one row per message block, keyed by message ID and measured
  as it renders, so a reply that grows while streaming or a row that expands keeps the rows below
  it in place. Anchoring follows the native intents (TranscriptScrollController):
  - opening shows the newest turn from its first message at the top (12 points down), with filler
    below a short turn so it can reach the top, or the bottom while a turn is running;
  - at the bottom (within 16 points) the transcript follows new and growing rows;
  - scrolled anywhere else it reads: an older page prepended as the reader nears the top, or a
    row above resizing, keeps the row under the reader where it is.
  The scroll view's accessibility value says how much is loaded ("Showing latest 80 of 200
  messages"); the loading state shows after 300 ms until the first read answers.
-->
<script lang="ts">
  import { onMount, tick, type Snippet } from 'svelte'
  import { Virtualizer, elementScroll, observeElementOffset, observeElementRect, type VirtualItem } from '@tanstack/virtual-core'
  import Block from './Block.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { isActive } from './timeline'

  let { store, standalone = false, provider, empty, testID = 'conversation-scroll-view', inset = 0 }: {
    store: TranscriptStore; standalone?: boolean; provider?: string; empty?: Snippet; testID?: string
    /** How far the rows move right to make room for a list beside them (TaskTodosOverlay.transcriptInset). */
    inset?: number
  } = $props()

  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  /**
   * ConversationProvider.assistantLabel: the provider, and the saved name of the model the turn ran
   * (ConversationStateHandling.assistantLabel), so later picker changes don't relabel history.
   */
  function label(messageProvider?: string, modelID?: string) {
    const name = messageProvider ?? provider ?? store.task?.provider ?? ''
    const title = providers[name] ?? 'Assistant'
    const model = name && modelID ? store.modelName(name, modelID) : undefined
    if (!model) return title
    if (name === 'codex') return `${title} · ${model.split(' ').pop()}`
    if (name === 'opencode') return model === 'Default' ? title : `${title} · ${model.split('/').pop()}`
    return `${title} · ${model}`
  }

  /** The column's padding and the gap between rows. */
  const end = 24, gap = 16, latestTurnMargin = 12
  let pane: HTMLElement | undefined = $state()
  let items = $state.raw<VirtualItem[]>([])
  let total = $state(0)
  let filler = $state(0)
  let showLoading = $state(false)
  let fullImage = $state<string | undefined>()
  let now = $state(Date.now())
  /** Until the reader scrolls, the opening position is kept as rows measure (the native latestTurn intent). */
  // A page jump pins that page's first message to the top (ConversationChatPageNavigation.present).
  let pinned: 'latestTurn' | 'bottom' | { message: string } | undefined = 'latestTurn'
  let ownScroll = -1

  const blocks = $derived(store.timeline.blocks)
  let virtualizer: Virtualizer<HTMLElement, HTMLElement> | undefined

  function options() {
    const list = blocks
    return {
      count: list.length,
      getScrollElement: () => pane ?? null,
      estimateSize: () => 140,
      getItemKey: (index: number) => list[index]?.key ?? index,
      observeElementRect, observeElementOffset, scrollToFn: elementScroll,
      overscan: 4, gap, paddingStart: end, paddingEnd: end + filler,
      anchorTo: 'end' as const, followOnAppend: true, scrollEndThreshold: 16,
      onChange: (instance: Virtualizer<HTMLElement, HTMLElement>) => {
        items = instance.getVirtualItems()
        total = instance.getTotalSize()
        settle()
      }
    }
  }

  /**
   * The filler under a short newest turn: enough for its first message to reach the top
   * (TranscriptLayout), in a task's conversation and the standalone chat alike.
   */
  function measureFiller() {
    // An earlier page shown on its own doesn't hold the newest turn, so nothing is held open under it.
    if (!virtualizer || !pane || store.laterCount > 0) return 0
    const id = store.timeline.latestTurnStartID
    const index = id ? blocks.findIndex(block => block.key === id) : -1
    if (index < 0) return 0
    const start = virtualizer.measurementsCache[index]?.start
    if (start === undefined) return 0
    const content = virtualizer.getTotalSize() - filler - end - start
    return Math.max(0, Math.round(pane.clientHeight - end - latestTurnMargin - content))
  }

  /**
   * Keeps the filler matching the measured newest turn (it is layout, so it follows every
   * measurement, scrolled or not), and the opening position while rows measure, until the
   * reader scrolls.
   */
  function settle() {
    if (!virtualizer || !pane) return
    // A layout change, a resize or the view's own scroll below moves the top row without the reader
    // scrolling, so the page labels' current page follows it (read a frame later, after the scroll).
    reportTop()
    const next = measureFiller()
    if (Math.abs(next - filler) > 1) {
      // At the bottom the transcript follows it, the filler growing (a taller window) included.
      const followBottom = !pinned && pane.scrollTop + pane.clientHeight >= pane.scrollHeight - 16
      filler = next
      virtualizer.setOptions(options())
      total = virtualizer.getTotalSize()
      if (followBottom) void tick().then(() => {
        if (!pane) return
        const bottom = pane.scrollHeight - pane.clientHeight
        if (pane.scrollTop >= bottom - 1) return
        ownScroll = Math.round(bottom)
        pane.scrollTop = bottom
        reportTop()
      })
    }
    if (!pinned) return
    let target: number
    if (typeof pinned === 'object') {
      const message = pinned.message
      const at = blocks.findIndex(block => block.message?.id === message)
      const start = at < 0 ? undefined : virtualizer.measurementsCache[at]?.start
      if (start === undefined) return
      target = Math.max(0, start - latestTurnMargin)
      if (Math.abs(pane.scrollTop - target) > 1) {
        ownScroll = Math.round(target)
        virtualizer.scrollToOffset(target)
      }
      reportTop()
      return
    }
    const id = store.timeline.latestTurnStartID
    const index = id ? blocks.findIndex(block => block.key === id) : -1
    // A newest turn whose question is on an older page (longer than the page, so the page starts
    // with one of its replies) opens at its end.
    if (pinned === 'bottom' || index < 0 || blocks[index].message?.role !== 'user') target = pane.scrollHeight - pane.clientHeight
    else {
      const start = virtualizer.measurementsCache[index]?.start
      if (start === undefined) return
      target = Math.max(0, start - latestTurnMargin)
    }
    if (Math.abs(pane.scrollTop - target) > 1) {
      ownScroll = Math.round(target)
      virtualizer.scrollToOffset(target)
    }
  }

  function scrolled() {
    if (!pane) return
    if (ownScroll >= 0 && Math.abs(pane.scrollTop - ownScroll) <= 2) { ownScroll = -1; return }
    // The reader took over: from here the virtualizer follows the bottom or keeps the row they read.
    if (pinned && pane.scrollTop + pane.clientHeight < pane.scrollHeight - 16) pinned = undefined
    else if (pinned === 'latestTurn' && ownScroll < 0) pinned = undefined
    if (pane.scrollTop < pane.clientHeight * 2 && store.earlierCount > 0) void store.loadOlder()
    // An earlier page shown on its own reads on as the reader nears its end.
    if (store.laterCount > 0 && pane.scrollTop + pane.clientHeight > pane.scrollHeight - pane.clientHeight * 2) void store.loadNewer()
    reportTop()
  }

  /** The message at the top of the view (or the nearest one above a row without one), for the page labels. */
  let topFrame = 0
  function reportTop() {
    cancelAnimationFrame(topFrame)
    topFrame = requestAnimationFrame(() => {
      if (!virtualizer || !pane) return
      // A row still counts as the top one while the margin kept above a pinned row shows (row(atOrAbove: offsetY + latestTurnMargin + 1)).
      const top = pane.scrollTop + latestTurnMargin + 1
      const item = virtualizer.getVirtualItems().find(entry => entry.end > top)
      if (!item) return
      for (let index = item.index; index >= 0; index--) {
        const id = blocks[index]?.message?.id
        if (id) { if (store.topMessageID !== id) store.topMessageID = id; return }
      }
    })
  }

  $effect(() => {
    // A page jump, Latest or Jump to bottom (the store's scroll request).
    const request = store.scrollRequest
    if (!request) return
    pinned = request.messageID ? { message: request.messageID } : 'bottom'
    void tick().then(settle)
  })

  $effect(() => {
    // Rows came or went (a page, a live update): the virtualizer re-reads its count and keys,
    // keeping the row under the reader (or the bottom) where it is.
    void blocks
    void store.revision
    if (!virtualizer) return
    virtualizer.setOptions(options())
    virtualizer._willUpdate()
    items = virtualizer.getVirtualItems()
    total = virtualizer.getTotalSize()
    void tick().then(settle)
  })

  $effect(() => {
    // A turn found running after the view opened (its watch reports a moment later) is followed
    // from its newest line, as a conversation opened mid-turn opens there, unless the reader scrolled.
    if ((store.watching || store.turnActive) && pinned === 'latestTurn') {
      pinned = 'bottom'
      void tick().then(settle)
    }
  })

  $effect(() => {
    // Durations tick each second while something runs.
    if (!store.watching && !store.turnActive && !store.activities.some(isActive)) return
    const timer = setInterval(() => { now = Date.now() }, 1000)
    return () => clearInterval(timer)
  })

  /** Measures a mounted row and re-measures it whenever it resizes (streaming text, an expanded call). */
  function measured(element: HTMLElement) {
    virtualizer?.measureElement(element)
  }

  onMount(() => {
    const loading = setTimeout(() => { showLoading = true }, 300)
    virtualizer = new Virtualizer(options())
    const cleanup = virtualizer._didMount()
    virtualizer._willUpdate()
    void store.open().then(async () => {
      pinned = store.watching ? 'bottom' : 'latestTurn'
      await tick()
      settle()
    })
    return () => {
      clearTimeout(loading)
      cleanup()
    }
  })

  $effect(() => {
    // A turn that starts while the reader is at the bottom is followed there (TranscriptScrollController).
    if (store.watching && pane && pane.scrollTop + pane.clientHeight >= pane.scrollHeight - 16) pinned = 'bottom'
  })
</script>

<div class="scroll" bind:this={pane} data-testid={testID} role="group" aria-label="Conversation"
  aria-busy={store.watching || store.turnActive} data-accessibility-value={store.summary} onscroll={scrolled} tabindex="-1"
  style:padding-left={inset ? `${inset}px` : undefined}>
  {#if !store.loaded}
    {#if showLoading}
      <div class="loading" data-testid="conversation-history-loading" role="status" aria-label="Loading conversation…">
        <span class="spinner"></span><span>Loading conversation…</span>
      </div>
    {/if}
  {:else if !blocks.length}
    {@render empty?.()}
  {:else}
    <div class="column" style:height="{total}px" data-count={blocks.length}>
      {#each items as item (item.key)}
        {@const block = blocks[item.index]}
        {#if block}
          <div class="row" data-index={item.index} data-row={block.key} use:measured style:transform="translateY({item.start}px)">
            <Block {store} {block} {standalone} {label} {now} openImage={url => { fullImage = url }} />
          </div>
        {/if}
      {/each}
    </div>
  {/if}
</div>
{#if fullImage}
  <button type="button" class="viewer" data-testid="chat-image-full-size" aria-label="Close image" onclick={() => { fullImage = undefined }}>
    <img src={fullImage} alt="Attached at full size" />
  </button>
{/if}

<style>
  .scroll { position: relative; flex: 1 1 auto; min-height: 0; overflow-y: auto; overflow-x: hidden; overflow-anchor: none; outline: none; }
  /* The native column is at most 820 wide with its 28-point padding inside (764 of content). */
  .column { position: relative; box-sizing: border-box; width: 100%; max-width: 820px; margin: 0 auto; }
  .row { position: absolute; top: 0; left: 0; right: 0; box-sizing: border-box; padding: 0 28px; }
  .loading {
    display: flex; align-items: center; justify-content: center; gap: 8px; min-height: 280px; height: 100%;
    font-size: 13px; font-weight: 500; color: var(--ph-color-secondary);
  }
  .spinner {
    width: 12px; height: 12px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
  .viewer {
    all: unset; position: fixed; inset: 0; z-index: 20; display: flex; align-items: center; justify-content: center;
    background: rgb(0 0 0 / 0.72); cursor: zoom-out;
  }
  .viewer img { max-width: 92vw; max-height: 92vh; object-fit: contain; border-radius: 8px; }
</style>
