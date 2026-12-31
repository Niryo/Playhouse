<!--
  What a text selection in the conversation opens, over the transcript (selectionHint and its
  popover): once a drag or Select All ends on text, the selection actions pill (Comment, Side chat; 214 × 30,
  centered above the selection, raised past a user bubble's padding, kept inside the view); its
  Comment opens the comment popover and its Side chat the side chat bubble, above the selected
  lines or below them when there's no room. A click elsewhere, Escape or an emptied selection
  dismisses them. Positions follow the selection as the transcript scrolls.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { selectedAllEvent } from '../design/selection'
  import type { CommentState } from './commentState.svelte'
  import { selectionSource } from './comments'
  import CommentPopover from './CommentPopover.svelte'
  import SideChatBubble from './SideChatBubble.svelte'

  let { comments, container }: { comments: CommentState; container: HTMLElement } = $props()

  const pillWidth = 214, pillHeight = 30
  let layer: HTMLElement | undefined = $state()
  let floating: HTMLElement | undefined = $state()
  let floatingHeight = $state(0)
  let floatingWidth = $state(0)
  let width = $state(0)
  let height = $state(0)
  let layout = $state(0)

  /** The selection's bounds in the view, read again whenever the transcript scrolls or resizes. */
  const bounds = $derived.by(() => {
    void layout
    const range = comments.selection?.range
    if (!range || !width) return undefined
    const rect = range.getBoundingClientRect(), frame = container.getBoundingClientRect()
    if (!rect.width && !rect.height) return undefined
    return { left: rect.left - frame.left, right: rect.right - frame.left, top: rect.top - frame.top, bottom: rect.bottom - frame.top }
  })
  const pill = $derived.by(() => {
    if (!bounds || !comments.selection) return undefined
    const midX = (bounds.left + bounds.right) / 2
    const x = Math.min(Math.max(midX, pillWidth / 2), width - pillWidth / 2)
    const y = Math.min(Math.max(bounds.top - comments.selection.raise - 22, 4 + pillHeight / 2), bounds.bottom + 22)
    return { left: x - pillWidth / 2, top: y - pillHeight / 2 }
  })
  /**
   * The popover or bubble: centered on the selection above its lines, else below, inside the view.
   * It is placed by its drawn width (a side chat bubble starts compact and widens with messages),
   * the given width standing in until it is measured.
   */
  function placement(expectedWidth: number) {
    const panelWidth = floatingWidth || expectedWidth
    if (!bounds || !comments.selection) return undefined
    const midX = (bounds.left + bounds.right) / 2
    const left = Math.min(Math.max(midX - panelWidth / 2, 8), Math.max(8, width - panelWidth - 8))
    const above = bounds.top - comments.selection.raise - 10 - floatingHeight
    const top = above >= 8 || bounds.bottom + 10 + floatingHeight > height ? Math.max(8, above) : bounds.bottom + 10
    if (comments.action === 'sideChat') {
      const frame = container.getBoundingClientRect()
      const anchor = frame.left + midX
      const x = Math.max(8, Math.min(anchor - panelWidth / 2, window.innerWidth - panelWidth - 8))
      // The side chat floats over the window, including the transcript header.
      const aboveSelection = frame.top + bounds.top - 10 - floatingHeight
      const preferred = aboveSelection >= 8 ? aboveSelection : frame.top + bounds.bottom + 10
      const y = Math.max(8, Math.min(preferred, window.innerHeight - floatingHeight - 8))
      return { left: x, top: y, arrow: Math.max(20, Math.min(anchor - x, panelWidth - 20)), below: y >= frame.top + bounds.bottom }
    }
    return { left, top }
  }

  function selectionEnded() {
    // The pill appears when the drag ends (NSTextView reports the selection on mouse up) or with Select All.
    setTimeout(() => {
      if (comments.action) return
      const selected = selectionSource(window.getSelection())
      if (selected) comments.open(selected)
      else if (comments.selection && !comments.selection.sideChatID && window.getSelection()?.isCollapsed !== false) comments.dismiss()
    }, 0)
  }

  /** Select All tells the whole document; another conversation's text (a chat under this task, a subagent's) isn't this layer's. */
  function selectedAll() {
    if (container.contains(window.getSelection()?.anchorNode ?? null)) selectionEnded()
  }

  function pointerDown(event: PointerEvent) {
    // A press outside what's open closes it; the next selection or click decides what opens.
    if (layer?.contains(event.target as Node)) return
    // The side chat's own popovers (its model picker) are drawn outside the layer.
    if (event.target instanceof Element && event.target.closest('.ph-popover')) return
    if (comments.action === 'sideChat') comments.closeBubble()
    if (comments.selection) comments.dismiss()
  }

  function keyDown(event: KeyboardEvent) {
    if (event.key !== 'Escape' || !comments.selection) return
    // Escape closes an open popover of the side chat first.
    if (document.querySelector('.ph-popover:not([data-hint])')) return
    event.preventDefault()
    if (comments.action === 'sideChat') comments.closeBubble()
    comments.dismiss()
  }

  onMount(() => {
    const scrolled = () => { layout += 1 }
    container.addEventListener('mouseup', selectionEnded)
    document.addEventListener(selectedAllEvent, selectedAll)
    container.addEventListener('scroll', scrolled, true)
    window.addEventListener('pointerdown', pointerDown, true)
    const resize = new ResizeObserver(() => { width = container.clientWidth; height = container.clientHeight; layout += 1 })
    resize.observe(container)
    return () => {
      container.removeEventListener('mouseup', selectionEnded)
      document.removeEventListener(selectedAllEvent, selectedAll)
      container.removeEventListener('scroll', scrolled, true)
      window.removeEventListener('pointerdown', pointerDown, true)
      resize.disconnect()
    }
  })

  function choose(action: 'comment' | 'sideChat') {
    if (!comments.selection) return
    comments.open(comments.selection, action)
  }
</script>

<svelte:window onkeydown={keyDown} />

<div class="layer" bind:this={layer}>
  {#if comments.selection && !comments.action && pill}
    <!-- SelectionActionsPill: pressing it keeps the selection. -->
    <div class="pill" data-testid="selection-actions-pill" role="toolbar" aria-label="Selection actions" tabindex="-1"
      style:left="{pill.left}px" style:top="{pill.top}px" onmousedown={event => event.preventDefault()}>
      <button type="button" data-testid="selection-comment-button" aria-label="Comment" title="Comment on the selected text"
        onclick={() => choose('comment')}><PHIcon name="text.bubble" size={13} />Comment</button>
      <span class="divider"></span>
      <button type="button" data-testid="side-chat-hint-button" aria-label="Side chat" title="Discuss the selected text in a side chat"
        onclick={() => choose('sideChat')}><PHIcon name="bubble.left.and.text.bubble.right" size={13} />Side chat</button>
    </div>
  {:else if comments.selection && comments.action === 'comment'}
    {@const at = placement(comments.editable(comments.selection.source) ? 395 : 355)}
    {#if at}
      <div class="floating" bind:this={floating} bind:offsetHeight={floatingHeight} bind:offsetWidth={floatingWidth} style:left="{at.left}px" style:top="{at.top}px">
        <CommentPopover {comments} selection={comments.selection} />
      </div>
    {/if}
  {:else if comments.selection && comments.action === 'sideChat'}
    {@const at = placement(480)}
    {#if at}
      <div class="floating chat" class:below={at.below} style:--arrow="{at.arrow}px" bind:this={floating} bind:offsetHeight={floatingHeight} bind:offsetWidth={floatingWidth} style:left="{at.left}px" style:top="{at.top}px">
        <SideChatBubble {comments} selection={comments.selection} />
      </div>
    {/if}
  {/if}
</div>

<style>
  .layer { position: absolute; inset: 0; pointer-events: none; z-index: 20; }
  .pill, .floating { position: absolute; pointer-events: auto; }
  .chat { position: fixed; z-index: 30; }
  .chat::before { content: ''; position: absolute; left: var(--arrow); bottom: -6px; width: 12px; height: 12px;
    transform: translateX(-50%) rotate(45deg); background: var(--ph-color-window); }
  .chat.below::before { bottom: auto; top: -6px; }
  .pill {
    display: flex; align-items: center; height: 30px; box-sizing: border-box; border-radius: 15px;
    background: color-mix(in srgb, var(--ph-color-panel) 88%, transparent); backdrop-filter: blur(20px);
    box-shadow: inset 0 0 0 1px rgb(255 255 255 / 0.12), 0 2px 5px rgb(0 0 0 / 0.25);
  }
  .pill button {
    all: unset; display: inline-flex; align-items: center; gap: 6px; height: 100%; padding: 0 12px;
    font-size: 13px; font-weight: 500; color: var(--ph-color-primary); cursor: default;
  }
  .pill button:hover { color: var(--ph-color-theme-accent); }
  .pill button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); border-radius: 15px; }
  .divider { width: 1px; height: 16px; background: color-mix(in srgb, var(--ph-color-primary) 18%, transparent); }
</style>
