<!--
  The chat's page labels (ChatPageAnchorsView): a column left of the transcript, centered on its
  height, of the pages by title, newest at the bottom, at most ten in view with no scroll bar; the
  newest ten are read first and older ones ten at a time as the column is scrolled up. A search
  field above filters them by title (Escape or its clear button empties it) and an arrow below
  jumps to the bottom of the chat. Clicking a label shows that page from its first message; the
  label of the page at the top of the transcript is current. Unlocked (the default), the labels
  fold into a thin handle at the transcript's leading edge: resting the pointer on it (350 ms)
  slides them out and pushes the messages right, and leaving them (250 ms) folds them again.
  Clicking the handle locks them open, under a lock icon, which persists; clicking it again unlocks.
-->
<script lang="ts">
  import { onMount, tick } from 'svelte'
  import PHIcon from '../../design/PHIcon.svelte'
  import { duration } from '../../design/motion'
  import { anchorsPushWidth as pushWidth, type ChatPages } from './pages.svelte'

  let { pages, width, jumpToBottom, shownChange }: {
    pages: ChatPages; width: number; jumpToBottom: () => void
    /** Whether the labels are out, which widens the chat and pushes its messages right. */
    shownChange: (shown: boolean) => void
  } = $props()

  const pinnedKey = 'chatPageAnchorsPinned'
  const labelHeight = 14, labelSpacing = 20, labelsPadding = 6, visibleLabels = 10
  // The handle stays at the column's edge; the open labels start just beyond it.
  const handleWidth = 12, handleInset = 2, labelsHandleGap = 2, labelsLeading = handleInset + handleWidth + labelsHandleGap, labelsWidth = 112

  let pinned = $state(localStorage.getItem(pinnedKey) === 'true')
  let revealed = $state(false)
  let hoveringHandle = $state(false)
  let hoveringLabels = $state(false)
  let searchFocused = $state(false)
  let timer: ReturnType<typeof setTimeout> | undefined
  let column: HTMLElement | undefined = $state()
  let handleElement: HTMLElement | undefined = $state()
  let labelsElement: HTMLElement | undefined = $state()

  /**
   * Where the pointer is, from every move over the window (ChatPageAnchorsHover's continuous
   * hover): the handle and the open labels are hit-tested at that point, so crossing from one to
   * the other never reads as leaving both.
   */
  function pointerMoved(event: PointerEvent) {
    const inside = (element: HTMLElement | undefined) => {
      if (!element) return false
      const frame = element.getBoundingClientRect()
      return event.clientX >= frame.left && event.clientX < frame.right && event.clientY >= frame.top && event.clientY < frame.bottom
    }
    hoveringHandle = inside(handleElement)
    hoveringLabels = inside(labelsElement)
  }
  function pointerLeftWindow() {
    hoveringHandle = false
    hoveringLabels = false
  }
  // Only leaving the page itself clears the hover (the root's mouseleave); boundary events inside
  // it, which layout changes and captures fire with no pointer move, don't.
  $effect(() => {
    const root = document.documentElement
    root.addEventListener('mouseleave', pointerLeftWindow)
    return () => root.removeEventListener('mouseleave', pointerLeftWindow)
  })

  const offers = $derived(width >= 380 && (pages.labels.length > 0 || pages.search.trim() !== ''))
  const shown = $derived(offers && (pinned || revealed))
  $effect(() => shownChange(shown))

  /** Hovering the handle, the labels once out, or typing in the search keeps them out (ChatPageAnchorsHover). */
  const hovering = $derived(hoveringHandle || (revealed && hoveringLabels) || searchFocused)
  $effect(() => {
    const want = hovering
    clearTimeout(timer)
    if (want === revealed) return
    timer = setTimeout(() => { revealed = want }, want ? 350 : 250)
    return () => clearTimeout(timer)
  })

  function toggleLock() {
    pinned = !pinned
    localStorage.setItem(pinnedKey, String(pinned))
    // Unlocking with the pointer still on the handle keeps them out until it leaves.
    if (!pinned) revealed = hoveringHandle
  }

  const rows = $derived(Math.min(Math.max(pages.labels.length, 1), visibleLabels))
  const labelsHeight = $derived(rows * labelHeight + (rows - 1) * labelSpacing + labelsPadding * 2)
  const columnLeading = $derived(Math.max(0, (width - 820 - (shown ? pushWidth : 0)) / 2))
  const valueText = $derived(`${pages.labels.length} page${pages.labels.length === 1 ? '' : 's'}${pages.hasOlder ? ', older pages above' : ''}`)

  // The current page's label scrolls to the middle of the column when it changes.
  $effect(() => {
    const current = pages.currentPageID
    if (!current || !column) return
    // Only the column scrolls: scrollIntoView would also scroll the chat's clipped ancestors,
    // moving the labels out from under a resting pointer.
    void tick().then(() => {
      const label = column?.querySelector<HTMLElement>(`[data-page-id="${current}"]`)
      if (!column || !label) return
      const top = label.offsetTop - (column.clientHeight - label.offsetHeight) / 2
      column.scrollTo({ top, behavior: duration('slow') > 0 ? 'smooth' : 'auto' })
    })
  })
  // New labels start at the newest (bottom).
  let seenNewest: string | undefined
  $effect(() => {
    const newest = pages.labels.at(-1)?.id
    if (!column || newest === seenNewest) return
    const first = seenNewest === undefined
    seenNewest = newest
    if (first || !pages.search) void tick().then(() => { if (column) column.scrollTop = column.scrollHeight })
  })

  // Older labels load once the reader scrolls up to the marker above the first one and stays there
  // (0.15 s), keeping the label that was first where it is. The marker is a row tall, so ten labels
  // scrolled to the newest never show it.
  let wait: ReturnType<typeof setTimeout> | undefined
  function columnScrolled() {
    clearTimeout(wait)
    if (!column || !pages.hasOlder || column.scrollTop > 8) return
    wait = setTimeout(async () => {
      if (!column || column.scrollTop > 8 || !pages.hasOlder) return
      const anchor = column.querySelector<HTMLElement>('[data-page-id]')
      const before = anchor?.offsetTop ?? 0
      await pages.loadOlder()
      await tick()
      if (column && anchor?.isConnected) column.scrollTop += anchor.offsetTop - before
    }, 150)
  }
  onMount(() => () => { clearTimeout(timer); clearTimeout(wait) })

  function searchKey(event: KeyboardEvent) {
    if (event.key !== 'Escape' || !pages.search) return
    event.preventDefault()
    event.stopPropagation()
    void pages.setSearch('')
  }
  // The labels fade in where they rest. No clip or move: a clipped frame isn't hit by the pointer,
  // so labels caught at the transition's first frame would let the transcript take it, and a move
  // would leave them off their place while it runs. The hover is hit-tested by frame and counts the
  // labels only while revealed.
  function slide(_node: Element) {
    return { duration: duration('slow') > 0 ? 220 : 0, css: (t: number) => `opacity:${t}` }
  }
</script>

<svelte:window onpointermove={pointerMoved} />

{#if offers}
  {#if shown}
    <div class="labels" role="presentation" bind:this={labelsElement} style:left="{columnLeading + labelsLeading}px" style:width="{labelsWidth}px" transition:slide>
      <div class="search" class:focused={searchFocused}>
        <PHIcon name="magnifyingglass" size={9} />
        <input data-testid="chat-page-anchors-search" placeholder="Search pages" aria-label="Search chat pages" value={pages.search}
          oninput={event => void pages.setSearch((event.currentTarget as HTMLInputElement).value)} onkeydown={searchKey}
          onfocus={() => { searchFocused = true }} onblur={() => { searchFocused = false }} />
        {#if pages.search}
          <button type="button" class="clear" data-testid="chat-page-anchors-search-clear" aria-label="Clear chat page search"
            title="Clear the search" onclick={() => void pages.setSearch('')}><PHIcon name="xmark.circle.fill" size={9} /></button>
        {/if}
      </div>
      <div class="column" bind:this={column} data-testid="chat-page-anchors" role="group" aria-label="Chat pages"
        data-accessibility-value={valueText} style:height="{labelsHeight}px" onscroll={columnScrolled}>
        {#if pages.hasOlder}<span class="older"></span>{/if}
        {#each pages.labels as page (page.id)}
          {@const current = pages.currentPageID === page.id}
          <button type="button" class="label" class:current data-page-id={page.id} data-testid={`chat-page-anchor-${page.id}`}
            aria-label={page.title} title={page.title}
            data-accessibility-value={pages.loadingPageID === page.id ? 'loading' : current ? 'current' : ''}
            class:loading={pages.loadingPageID === page.id} onclick={() => void pages.jump(page.id)}>
            <span class="bar"></span><span class="text">{page.title}</span>
          </button>
        {:else}
          <span class="none" data-testid="chat-page-anchors-no-matches">No matching pages</span>
        {/each}
      </div>
      <button type="button" class="bottom" data-testid="chat-page-anchors-jump-to-bottom" aria-label="Jump to bottom of chat"
        title="Jump to the bottom of the chat" onclick={jumpToBottom}><PHIcon name="arrow.down.to.line" size={11} /></button>
    </div>
  {/if}
  <button type="button" class="handle" bind:this={handleElement} class:open={shown} data-testid="chat-page-anchors-handle"
    aria-label={pinned ? 'Unlock chat pages' : 'Lock chat pages open'}
    title={pinned ? "Unlock the chat's pages, so they fold away when the pointer leaves" : "Lock the chat's pages open"}
    data-accessibility-value={pinned ? 'locked' : shown ? 'open' : 'folded'}
    style:left="{columnLeading}px"
    style:width="{handleWidth + handleInset}px" onclick={toggleLock}>
    {#if shown}
      <span class="lock" data-testid="chat-page-anchors-lock" role="img" aria-label={pinned ? 'Chat pages locked' : 'Chat pages unlocked'}
        data-accessibility-value={pinned ? 'locked' : 'unlocked'}><PHIcon name={pinned ? 'lock.fill' : 'lock.open'} size={9} /></span>
    {/if}
    <span class="line"></span>
  </button>
{/if}

<style>
  .labels {
    position: absolute; top: 50%; transform: translateY(-50%); z-index: 4; display: flex; flex-direction: column; align-items: stretch; gap: 4px;
  }
  .search {
    display: flex; align-items: center; gap: 4px; height: 18px; padding: 0 5px; border-radius: 5px; color: var(--ph-color-secondary);
    background: color-mix(in srgb, var(--ph-color-primary) 5%, transparent);
  }
  .search.focused { background: color-mix(in srgb, var(--ph-color-primary) 9%, transparent); }
  .search input { flex: 1 1 auto; min-width: 0; border: none; outline: none; background: transparent; color: var(--ph-color-primary); font: 11px var(--ph-font-system); padding: 0; }
  .search input::placeholder { color: var(--ph-color-tertiary); }
  .column { position: relative; overflow-y: auto; scrollbar-width: none; display: flex; flex-direction: column; gap: 20px; padding: 6px 0; box-sizing: border-box; }
  .column::-webkit-scrollbar { display: none; }
  .older { flex: 0 0 14px; }
  button { all: unset; cursor: default; }
  .label { display: flex; align-items: center; gap: 6px; height: 14px; flex: 0 0 14px; min-width: 0; }
  .bar { flex: 0 0 2px; height: 12px; border-radius: 1px; background: color-mix(in srgb, var(--ph-color-primary) 16%, transparent); }
  .label:hover .bar { background: color-mix(in srgb, var(--ph-color-primary) 35%, transparent); }
  .label.current .bar { background: var(--ph-color-theme-accent); }
  .text { font-size: 11px; color: var(--ph-color-secondary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .label:hover .text, .label.current .text { color: var(--ph-color-primary); }
  .label.current .text { font-weight: 600; }
  .label.loading .text { opacity: 0.5; }
  .none { font-size: 11px; color: var(--ph-color-tertiary); }
  .bottom { align-self: center; display: inline-flex; align-items: center; justify-content: center; width: 24px; height: 18px; color: var(--ph-color-secondary); }
  .bottom:hover { color: var(--ph-color-primary); }
  .handle {
    position: absolute; top: 50%; transform: translateY(-50%); z-index: 4; height: 108px; display: flex; flex-direction: column;
    align-items: center; justify-content: center; gap: 6px; padding-left: 2px; box-sizing: border-box;
  }
  .line { width: 3px; height: 64px; border-radius: 2px; background: color-mix(in srgb, var(--ph-color-primary) 16%, transparent); }
  .handle:hover .line { background: color-mix(in srgb, var(--ph-color-primary) 32%, transparent); }
  .handle.open .line { width: 5px; background: color-mix(in srgb, var(--ph-color-primary) 34%, transparent); }
  .handle.open:hover .line { background: color-mix(in srgb, var(--ph-color-primary) 50%, transparent); }
  .lock { position: absolute; top: 4px; color: var(--ph-color-secondary); display: inline-flex; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); border-radius: 3px; }
</style>
