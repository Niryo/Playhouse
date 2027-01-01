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
  import { onMount, tick, untrack, type Snippet } from 'svelte'
  import ScrollKnob from '../atoms/containers/ScrollKnob.svelte'
  import ImageViewer from './ImageViewer.svelte'
  import { Virtualizer, defaultRangeExtractor, elementScroll, observeElementOffset, observeElementRect, type Range, type VirtualItem } from '@tanstack/virtual-core'
  import { getComments } from './commentState.svelte'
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
    return `${title} · ${model === 'sonnet' ? 'Sonnet' : model}`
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
  // Scrolling and resize measurements settle repeatedly against the same timeline.
  const latestTurnIndex = $derived.by(() => {
    const id = store.timeline.latestTurnStartID
    return id ? blocks.findIndex(block => block.key === id) : -1
  })
  let virtualizer: Virtualizer<HTMLElement, HTMLElement> | undefined

  // The trailing row (the question form) follows the blocks as one more virtual row.
  const trailing = $derived(store.trailing)
  // A message holding an open side chat keeps rendering however far the reader scrolls, so its
  // bubble, anchored in the message's text, keeps its unsent draft.
  const comments = getComments()
  function rangeExtractor(range: Range): number[] {
    const indexes = defaultRangeExtractor(range)
    const messageID = comments?.action === 'sideChat' ? comments.selection?.source.messageID : undefined
    const index = messageID ? blocks.findIndex(block => block.key === messageID) : -1
    if (index < 0 || indexes.includes(index)) return indexes
    return [...indexes, index].sort((a, b) => a - b)
  }

  function options() {
    const list = blocks
    const extra = trailing
    return {
      count: list.length + (extra ? 1 : 0),
      getScrollElement: () => pane ?? null,
      estimateSize: () => 140,
      getItemKey: (index: number) => list[index]?.key ?? (extra && index === list.length ? `trailing-${extra.key}` : index),
      observeElementRect, observeElementOffset, scrollToFn: elementScroll,
      overscan: 4, gap, paddingStart: end, paddingEnd: end + filler, rangeExtractor,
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
    const index = latestTurnIndex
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
      // The pinned position lies in the new filler, which the pane can't scroll to until it is laid out.
      if (pinned) { void tick().then(settle); return }
    }
    const laidOut = total + pane.clientHeight
    const moved = laidOut !== settledEnd
    settledEnd = laidOut
    if (!pinned) {
      // A row measured after it arrived moves the end too, once it is laid out. The virtualizer also
      // settles when a scroll starts or stops, which moves no end and leaves the reader where they are.
      if (moved && atEnd) void tick().then(keepEnd)
      return
    }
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
    const index = latestTurnIndex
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

  /** Whether the reader rests at the end (as of their last scroll), so a shorter pane keeps the end in view. */
  let atEnd = false
  /** The transcript's and the pane's height when it last settled: only a change moves the end. */
  let settledEnd = 0
  /** The pane's height when its resize was last handled. */
  let handledHeight = 0
  function keepEnd() {
    if (!pane || pinned || !atEnd) return
    const target = pane.scrollHeight - pane.clientHeight
    if (Math.abs(pane.scrollTop - target) > 1) {
      ownScroll = Math.round(target)
      virtualizer?.scrollToOffset(target)
    }
  }

  /** The native overlay scroller (ScrollKnob) shows only while the pointer is over the transcript. */
  let hovering = $state(false)
  let column: HTMLElement | undefined = $state()

  function scrolled() {
    if (!pane) return
    // A pending scroll event arrives before a pane that just shrank reports its resize. Judged by the
    // new height alone, a reader at the end would look like they left it.
    const bottom = pane.scrollHeight - 16
    atEnd = pane.scrollTop + pane.clientHeight >= bottom || (atEnd && pane.scrollTop + handledHeight >= bottom)
    if (ownScroll >= 0 && Math.abs(pane.scrollTop - ownScroll) <= 2) { ownScroll = -1; return }
    // Measuring a burst of replies adjusts the virtual offset several times.
    // Until the reader intervenes those scroll events belong to layout.
    if (pinned === 'bottom' && followingSend && !readerScrolled && !atEnd) {
      void tick().then(settle)
      return
    }
    // The reader took over: from here the virtualizer follows the bottom or keeps the row they read.
    if (pinned && !atEnd) pinned = undefined
    else if (pinned === 'latestTurn' && ownScroll < 0) pinned = undefined
    // Older pages load as the reader scrolls up, never while the opening position is still settling.
    if (!pinned && pane.scrollTop < pane.clientHeight * 2 && store.earlierCount > 0) void store.loadOlder()
    readOn()
    reportTop()
  }

  /** The message at the top of the view (or the nearest one above a row without one), for the page labels. */
  let jumpIndex = $state(-1)
  function jumpToStart() {
    if (jumpIndex < 0) return
    pinned = undefined
    virtualizer?.scrollToIndex(jumpIndex, { align: 'start' })
  }
  let topFrame = 0
  function reportTop() {
    cancelAnimationFrame(topFrame)
    topFrame = requestAnimationFrame(() => {
      if (!virtualizer || !pane) return
      // A row still counts as the top one while the margin kept above a pinned row shows (row(atOrAbove: offsetY + latestTurnMargin + 1)).
      const top = pane.scrollTop + latestTurnMargin + 1
      const item = virtualizer.getVirtualItems().find(entry => entry.end > top)
      jumpIndex = item && item.start < pane.scrollTop - 1 && blocks[item.index]?.message ? item.index : -1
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
    readerScrolled = false
    pinned = request.messageID ? { message: request.messageID } : 'bottom'
    void tick().then(settle)
  })

  $effect(() => {
    // Rows came or went (a page, a live update): the virtualizer re-reads its count and keys,
    // keeping the row under the reader (or the bottom) where it is.
    void blocks
    void trailing
    void store.revision
    if (!virtualizer) return
    virtualizer.setOptions(options())
    virtualizer._willUpdate()
    items = virtualizer.getVirtualItems()
    total = virtualizer.getTotalSize()
    // A reader resting at the end follows rows that arrive below it (a turn read from its history,
    // as the standalone chat follows one), judged by where they rested before the rows grew.
    void tick().then(() => { settle(); keepEnd() })
  })

  /**
   * A taller pane holds the newest turn's question at its top with more filler, which lies below the
   * end the reader rested at. The browser first clamps the offset to the old, shorter content, and
   * that scroll can look like the reader leaving the end, so the end is kept over the frames the
   * layout takes, unless the reader really scrolls.
   */
  let growth = 0
  /**
   * Whether the reader scrolled since the last page jump. A shown page's window reads on only for
   * them: laying it out scrolls too, and a short window ends near its start.
   */
  let readerScrolled = false
  let followingSend = $state(false)
  $effect(() => {
    if (!followingSend || store.localSends > 0) return
    // Let the final virtual rows measure before yielding to programmatic
    // navigation, including accessibility and scrollIntoView requests.
    let frame = requestAnimationFrame(() => {
      frame = requestAnimationFrame(() => {
        if (!readerScrolled) settle()
        followingSend = false
      })
    })
    return () => cancelAnimationFrame(frame)
  })
  function readerInput() {
    growth++
    readerScrolled = true
    followingSend = false
  }
  function wheeled(event: WheelEvent) {
    readerInput()
    // Scrolling up leaves the bottom however little it moves; the pin would take it back.
    if (event.deltaY < 0 && pinned === 'bottom') pinned = undefined
    // A window that fits the pane has nothing to scroll, so the wheel itself asks for what follows.
    if (event.deltaY > 0) readOn()
  }
  /** An earlier page shown on its own reads on as the reader nears its end. */
  function readOn() {
    if (readerScrolled && pane && store.laterCount > 0 && pane.scrollTop + pane.clientHeight > pane.scrollHeight - pane.clientHeight * 2) void store.loadNewer()
  }
  async function followGrowth() {
    const current = ++growth
    for (let frame = 0; frame < 3; frame++) {
      await new Promise(requestAnimationFrame)
      if (!pane || current !== growth) return
      settle()
      atEnd = true
      keepEnd()
    }
  }

  $effect(() => {
    // The pane shrinks when the composer grows (a provider notice, a taller draft) and grows with
    // the window: a reader at the end stays there, as native keeps its bottom anchor.
    if (!pane) return
    handledHeight = pane.clientHeight
    const observer = new ResizeObserver(() => {
      const before = handledHeight
      handledHeight = pane?.clientHeight ?? handledHeight
      if (handledHeight < before) keepEnd()
      else if (handledHeight > before && atEnd) void followGrowth()
    })
    observer.observe(pane)
    return () => observer.disconnect()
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
      // A pending question form must be fully reachable, Submit included, so it opens at the bottom,
      // and so does a long newest turn, on its newest messages.
      pinned = store.watching || store.trailing || store.opensAtEnd ? 'bottom' : 'latestTurn'
      await tick()
      settle()
    })
    return () => {
      clearTimeout(loading)
      cleanup()
    }
  })

  $effect(() => {
    // A question form that arrives after the view opened is shown whole, as opening on one is,
    // unless the reader scrolled away.
    if (trailing && pinned === 'latestTurn') {
      pinned = 'bottom'
      void tick().then(settle)
    }
  })

  let presentedQuestions = untrack(() => store.sentQuestions)
  $effect(() => {
    // A question just sent lands at the top of the viewport while its answer streams below, even
    // for a reader scrolled up (presentNewlySentQuestion): the filler makes that the bottom.
    const sent = store.sentQuestions
    if (sent === presentedQuestions) return
    presentedQuestions = sent
    followingSend = true
    readerScrolled = false
    pinned = 'bottom'
    void tick().then(settle)
  })

  $effect(() => {
    // A turn that starts while the reader is at the bottom is followed there (TranscriptScrollController).
    if (store.watching && pane && pane.scrollTop + pane.clientHeight >= pane.scrollHeight - 16) pinned = 'bottom'
  })
</script>

<div class="frame" role="presentation" onwheel={wheeled} onpointerdown={readerInput} onkeydown={readerInput} onpointerenter={() => { hovering = true }} onpointerleave={() => { hovering = false }}>
{#if jumpIndex >= 0}
  <button class="jump" data-testid="jump-message-start" onclick={jumpToStart}>↑ Message start</button>
{/if}
<div class="scroll" bind:this={pane} data-testid={testID} role="group" aria-label="Conversation"
  aria-busy={store.watching || store.turnActive} data-accessibility-value={store.summary} onscroll={scrolled} tabindex="-1"
  style:padding-left={inset ? `${inset}px` : undefined}>
  {#if !store.loaded}
    {#if showLoading}
      <div class="loading" data-testid="conversation-history-loading" role="status" aria-label="Loading conversation…">
        <span class="spinner"></span><span>Loading conversation…</span>
      </div>
    {/if}
  {:else if !blocks.length && !trailing}
    {@render empty?.()}
  {:else}
    <div class="column" bind:this={column} style:height="{total}px" data-count={blocks.length}>
      {#each items as item (item.key)}
        {@const block = blocks[item.index]}
        {#if !block && trailing && item.index === blocks.length}
          <div class="row" data-index={item.index} data-row={`trailing-${trailing.key}`} use:measured style:transform="translateY({item.start}px)">
            {@render trailing.render()}
          </div>
        {:else if block}
          <div class="row" data-index={item.index} data-row={block.key} use:measured style:transform="translateY({item.start}px)">
            <Block {store} {block} {standalone} {label} {now} openImage={url => { fullImage = url }} />
          </div>
        {/if}
      {/each}
    </div>
  {/if}
</div>
{#if pane && column}
  <ScrollKnob viewport={pane} content={column} orientation="v" shown={hovering} />
{/if}
</div>
{#if fullImage}
  <ImageViewer src={fullImage} close={() => { fullImage = undefined }} />
{/if}

<style>
  .jump { position: absolute; top: 6px; left: 50%; transform: translateX(-50%); z-index: 4; background: var(--ph-color-panel); color: var(--ph-color-primary); border: 1px solid #8885; border-radius: 16px; padding: 4px 10px; font-size: 11px; cursor: pointer; box-shadow: 0 2px 6px #0002; }
  .frame { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; }
  .scroll { position: relative; flex: 1 1 auto; min-height: 0; overflow-y: auto; overflow-x: hidden; overflow-anchor: none; outline: none; scrollbar-width: none; }
  .scroll::-webkit-scrollbar { display: none; }
  /* The native transcript's overlay scroller (ScrollKnob, a DOM knob rather than a styled
     scrollbar, which Chromium does not repaint when the hover ends): hidden while the pointer is
     elsewhere (over the composer, say), subdued only while the transcript is hovered. */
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
</style>
