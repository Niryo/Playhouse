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
  Its body and arrow are one outline (popoverShape.ts), drawn as the
  native popover draws it: blurred glass, a hairline edge with a lighter line inside it, and a
  shadow, all running unbroken around the arrow.
-->
<script lang="ts">
  import { Popover } from 'bits-ui'
  import { onDestroy, untrack } from 'svelte'
  import AtomNode from './AtomNode.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { css, frameStyle, getDispatch, parentAxis, setParentAxis } from './common'
  import { POPOVER_ARROW_CLEARANCE, POPOVER_ARROW_DEPTH, POPOVER_ARROW_WIDTH, popoverPath, type PopoverEdge } from './popoverShape'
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

  let restoreAnchor = false
  let anchorElement = $state<HTMLElement>()
  let contentElement = $state<HTMLElement | null>(null)
  let arrowElement = $state<HTMLElement | null>(null)
  /** The open popover's size and the edge and position of its arrow, which floating-ui places. */
  let outline = $state<{ width: number, height: number, edge: PopoverEdge, center: number }>()
  /** The drawing box reaches past the body far enough to hold the arrow and the shadow. */
  const MARGIN = POPOVER_ARROW_DEPTH + 32
  const ids = $props.id()
  const path = $derived(outline && popoverPath(outline.width, outline.height, outline.edge, outline.center, MARGIN))
  const box = $derived(outline && { width: outline.width + 2 * MARGIN, height: outline.height + 2 * MARGIN })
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

  /**
   * floating-ui keeps the hidden arrow this far from the popover's ends, so the drawn arrow's
   * center stops where the outline lets it (POPOVER_ARROW_CLEARANCE). Along a side edge it
   * measures the arrow by its unrotated height.
   */
  const arrowPadding = $derived(POPOVER_ARROW_CLEARANCE - (side === 'left' || side === 'right' ? POPOVER_ARROW_DEPTH : POPOVER_ARROW_WIDTH) / 2)

  const ARROW_EDGE: Record<string, PopoverEdge> = { top: 'bottom', bottom: 'top', left: 'right', right: 'left' }

  /** Reads where floating-ui put the popover and its (invisible) arrow, in layout coordinates. */
  function measure() {
    if (!contentElement) return
    const width = contentElement.offsetWidth
    const height = contentElement.offsetHeight
    const edge = ARROW_EDGE[contentElement.dataset.side ?? side] ?? 'top'
    const vertical = edge === 'top' || edge === 'bottom'
    const center = arrowElement
      ? vertical ? arrowElement.offsetLeft + POPOVER_ARROW_WIDTH / 2 : arrowElement.offsetTop + POPOVER_ARROW_DEPTH / 2
      : (vertical ? width : height) / 2
    if (outline?.width === width && outline.height === height && outline.edge === edge && outline.center === center) return
    outline = { width, height, edge, center }
  }

  $effect(() => {
    const content = contentElement
    if (!content) { outline = undefined; return }
    const arrow = arrowElement
    untrack(measure)
    const resize = new ResizeObserver(measure)
    resize.observe(content)
    const moves = new MutationObserver(measure)
    moves.observe(content, { attributes: true, attributeFilter: ['data-side'] })
    if (arrow) moves.observe(arrow, { attributes: true, attributeFilter: ['style'] })
    return () => { resize.disconnect(); moves.disconnect() }
  })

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
    <!-- Floating shadows can reach beyond the viewport. Keep their overflow local to the overlay. -->
    <div class="viewport">
    <Popover.Content bind:ref={contentElement} customAnchor={anchorElement} {side} sideOffset={hover ? 4 : 1} collisionPadding={typeof prop.collisionPadding === 'number' ? prop.collisionPadding : 8}
      arrowPadding={arrowPadding}
      trapFocus={!hover} onInteractOutside={outside} interactOutsideBehavior={hover ? 'ignore' : 'close'}
      escapeKeydownBehavior={hover ? 'ignore' : 'close'} onOpenAutoFocus={event => { if (hover) event.preventDefault() }}
      onEscapeKeydown={() => { restoreAnchor = true }}
      onCloseAutoFocus={event => {
        event.preventDefault()
        // Custom anchors have no Bits trigger. Outside clicks own their new focus.
        if (restoreAnchor) anchorElement?.querySelector<HTMLElement>('button:enabled, input:enabled, [tabindex="0"]')?.focus({ preventScroll: true })
        restoreAnchor = false
      }} class="ph-popover" data-hint={hover ? '' : undefined}
      data-testid={typeof prop.testID === 'string' ? prop.testID : undefined}
      aria-label={typeof prop.label === 'string' ? prop.label : undefined}>
      {#if path && box}
        <svg class="ph-popover-layer" aria-hidden="true" width={box.width} height={box.height} style={css(`left:${-MARGIN}px`, `top:${-MARGIN}px`)}>
          <defs>
            <filter id="{ids}-blur" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="7.5" /></filter>
            <mask id="{ids}-outside" maskUnits="userSpaceOnUse" x="0" y="0" width={box.width} height={box.height}>
              <rect width={box.width} height={box.height} fill="white" /><path d={path} fill="black" />
            </mask>
          </defs>
          <g mask="url(#{ids}-outside)"><path class="ph-popover-shadow" d={path} transform="translate(0 4)" filter="url(#{ids}-blur)" /></g>
        </svg>
        <div class="ph-popover-layer ph-popover-glass"
          style={css(`left:${-MARGIN}px`, `top:${-MARGIN}px`, `width:${box.width}px`, `height:${box.height}px`, `clip-path:path('${path}')`)}></div>
        <svg class="ph-popover-layer ph-popover-outline" aria-hidden="true" width={box.width} height={box.height} style={css(`left:${-MARGIN}px`, `top:${-MARGIN}px`)}>
          <defs>
            <clipPath id="{ids}-inside"><path d={path} /></clipPath>
            <mask id="{ids}-inner" maskUnits="userSpaceOnUse" x="0" y="0" width={box.width} height={box.height}>
              <path d={path} fill="white" /><path d={path} fill="none" stroke="black" stroke-width="2" />
            </mask>
          </defs>
          <path class="ph-popover-highlight" d={path} clip-path="url(#{ids}-inside)" mask="url(#{ids}-inner)" />
          <path class="ph-popover-edge" d={path} clip-path="url(#{ids}-inside)" />
        </svg>
      {/if}
      <div class="ph-popover-column" style={css(`gap:${spacing}px`, `padding:${inset}px`, typeof prop.width === 'number' && `width:${prop.width}px`)}>
        {#each content as child (child.id)}<AtomNode node={child} />{/each}
      </div>
      <!-- Only places the arrow: the outline above draws it. -->
      <Popover.Arrow>
        {#snippet child({ props })}<span {...props} bind:this={arrowElement} class="ph-popover-arrow"></span>{/snippet}
      </Popover.Arrow>
    </Popover.Content>
    </div>
  </Popover.Portal>
</Popover.Root>

<style>
  .popover-anchor { display: flex; flex-direction: column; align-items: flex-start; }
  .viewport { position: fixed; inset: 0; overflow: clip; pointer-events: none; z-index: 1000; }
  :global(.ph-popover) {
    pointer-events: auto;
    position: relative; z-index: 1000; color: var(--ph-color-primary); outline: none;
    transform-origin: var(--bits-popover-content-transform-origin);
    animation: ph-popover-in var(--ph-duration-fast) var(--ph-ease-out);
  }
  :global(.ph-popover[data-hint]) { pointer-events: none; }
  /* Painted in document order beneath the column: shadow, glass, then the edge lines. */
  :global(.ph-popover-layer) { position: absolute; pointer-events: none; overflow: visible; }
  :global(.ph-popover-glass) {
    background: var(--ph-popover-fill);
    -webkit-backdrop-filter: blur(var(--ph-popover-blur)) saturate(1.6);
    backdrop-filter: blur(var(--ph-popover-blur)) saturate(1.6);
  }
  /* The arrow is part of the popover: a click on it is not a click outside. */
  :global(.ph-popover:not([data-hint]) .ph-popover-glass) { pointer-events: auto; }
  :global(.ph-popover-shadow) { fill: var(--ph-popover-shadow); }
  :global(.ph-popover-highlight) { fill: none; stroke: var(--ph-popover-highlight); stroke-width: 4px; }
  :global(.ph-popover-edge) { fill: none; stroke: var(--ph-popover-edge); stroke-width: 2px; }
  :global(.ph-popover-column) { position: relative; box-sizing: border-box; display: flex; flex-direction: column; align-items: flex-start; }
  :global(.ph-popover-arrow) { width: 25px; height: 11px; visibility: hidden; pointer-events: none; }
  @keyframes -global-ph-popover-in { from { opacity: 0; transform: scale(0.96); } }
</style>
