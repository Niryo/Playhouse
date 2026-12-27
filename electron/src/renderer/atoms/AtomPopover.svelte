<!--
  Popover (AtomPopover): a macOS popover anchored to its first child, showing the rest in a
  leading column (`spacing` apart, 10 by default) padded by `inset` (14 by default), `width` wide
  when set, with its arrow on the anchor's `arrowEdge` (top by default, bottom, leading,
  trailing). It is controlled: it is open while `isPresented`, and a click outside or Escape
  raises onDismiss, after which the owner closes it. A click on the anchor is the anchor's own
  (its button toggles the popover), not a click outside. With `hover` it is a hint instead: it
  also opens while the pointer rests on the anchor for `delay` seconds (0.4 by default), closes
  when the pointer leaves, takes no keyboard focus and never raises onDismiss. The anchor and the
  content keep their own accessibility; its testID names the open popover, as the native
  popover's identifier does, and its label is the open popover's accessible name: the web shows
  it as a dialog, which needs one, where AppKit names a popover itself.
-->
<script lang="ts">
  import { Popover } from 'bits-ui'
  import { onDestroy } from 'svelte'
  import AtomNode from './AtomNode.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { css, frameStyle, getDispatch, parentAxis, setParentAxis } from './common'
  import { atomChildren, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')
  const dispatch = getDispatch()

  const children = $derived(atomChildren(node))
  const anchor = $derived(children[0])
  const content = $derived(children.slice(1))
  const hover = $derived(prop.hover === true)
  const inset = $derived(typeof prop.inset === 'number' ? prop.inset : 14)
  const spacing = $derived(typeof prop.spacing === 'number' ? prop.spacing : 10)
  const side = $derived(({ bottom: 'bottom', leading: 'left', trailing: 'right' } as Record<string, 'bottom' | 'left' | 'right'>)[prop.arrowEdge] ?? 'top')
  /** The layout props without the ones the popover's content owns (its width) or that name it. */
  const frame = $derived(frameStyle({ ...prop, width: undefined }, { axis }))

  let anchorElement = $state<HTMLElement>()
  let hovered = $state(false)
  let hoverTimer: ReturnType<typeof setTimeout> | undefined
  const open = $derived(prop.isPresented === true || (hover && hovered))

  function enter() {
    if (!hover) return
    if (hoverTimer) clearTimeout(hoverTimer)
    const delay = typeof prop.delay === 'number' ? prop.delay : 0.4
    hoverTimer = setTimeout(() => hovered = true, delay * 1000)
  }

  function leave() {
    if (hoverTimer) clearTimeout(hoverTimer)
    hoverTimer = undefined
    hovered = false
  }

  function openChange(next: boolean) {
    if (next || hover || prop.isPresented !== true) return
    if (node.events?.includes('onDismiss')) dispatch(node, 'onDismiss')
  }

  /** A click on the anchor is its own: its button toggles the popover. */
  function outside(event: PointerEvent) {
    if (anchorElement && event.target instanceof Node && anchorElement.contains(event.target)) event.preventDefault()
  }

  onDestroy(leave)
</script>

<!-- svelte-ignore a11y_no_static_element_interactions (the hover only times a hint) -->
<div class="ph-atom popover-anchor" data-atom="Popover" style={frame} bind:this={anchorElement}
  onpointerenter={enter} onpointerleave={leave}>
  {#if anchor}<AtomNode node={anchor} />{/if}
  <AtomOutline atom="Popover" />
</div>

<Popover.Root {open} onOpenChange={openChange}>
  <Popover.Portal>
    <Popover.Content customAnchor={anchorElement} {side} sideOffset={hover ? 4 : 2} collisionPadding={8}
      trapFocus={!hover} onInteractOutside={outside} interactOutsideBehavior={hover ? 'ignore' : 'close'}
      escapeKeydownBehavior={hover ? 'ignore' : 'close'} onOpenAutoFocus={event => { if (hover) event.preventDefault() }}
      onCloseAutoFocus={event => event.preventDefault()} class="ph-popover" data-hint={hover ? '' : undefined}
      data-testid={typeof prop.testID === 'string' ? prop.testID : undefined}
      aria-label={typeof prop.label === 'string' ? prop.label : undefined}>
      <div class="ph-popover-column" style={css(`gap:${spacing}px`, `padding:${inset}px`, typeof prop.width === 'number' && `width:${prop.width}px`)}>
        {#each content as child (child.id)}<AtomNode node={child} />{/each}
      </div>
      <Popover.Arrow class="ph-popover-arrow" width={22} height={10} />
    </Popover.Content>
  </Popover.Portal>
</Popover.Root>

<style>
  .popover-anchor { display: flex; flex-direction: column; align-items: flex-start; }
  :global(.ph-popover) {
    z-index: 1000; border-radius: 10px; background: var(--ph-popover-fill); color: var(--ph-color-primary);
    box-shadow: 0 0 0 0.5px rgb(0 0 0 / 0.18), 0 6px 22px rgb(0 0 0 / 0.2); outline: none;
    transform-origin: var(--bits-popover-content-transform-origin);
    animation: ph-popover-in var(--ph-duration-fast) var(--ph-ease-out);
  }
  :global(.ph-popover[data-hint]) { pointer-events: none; }
  :global(.ph-popover-column) { box-sizing: border-box; display: flex; flex-direction: column; align-items: flex-start; }
  :global(.ph-popover-arrow) { color: var(--ph-popover-fill); filter: drop-shadow(0 0.5px 0 rgb(0 0 0 / 0.12)); }
  @keyframes -global-ph-popover-in { from { opacity: 0; transform: scale(0.96); } }
</style>
