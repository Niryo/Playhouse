<!--
  Scroll (AtomScroll): a vertical scroll view around a leading column of its children (`spacing`
  apart, padded by `inset`), stretched to the available width. It takes the height it is given:
  the common `height` fixes it and `maxHeight` caps it. Its scrollers are macOS overlay scrollers
  (HoverRevealScrollers): thin knobs floating over the content, hidden until the pointer is over
  it, subdued while it is and opaque while dragged. It raises onEndReached each time the end of
  its content comes into view (and once when the content fits) and still is 0.15 s later; each
  new `scrollRequest` scrolls, animated, until the descendant whose scrollID is `scrollTo` sits
  at the top. `axis` "horizontal" (or "h") and "both" scroll those ways instead (native owners).
-->
<script lang="ts">
  import { onDestroy, tick } from 'svelte'
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import ScrollKnob from './containers/ScrollKnob.svelte'
  import { accessibility, css, flexibility, frameStyle, getDispatch, parentAxis, setParentAxis } from './common'
  import { duration } from '../design/motion'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()
  // svelte-ignore state_referenced_locally
  const direction = node.props?.axis === 'horizontal' || node.props?.axis === 'h' ? 'h' : node.props?.axis === 'both' ? 'both' : 'v'
  setParentAxis(direction === 'h' ? 'h' : 'v')

  const spacing = $derived(typeof prop.spacing === 'number' ? prop.spacing : 8)
  /**
   * A vertical scroller proposes its width to its rows, as SwiftUI's ScrollView does: a row
   * flexible across it (one holding a fillWidth button, say) takes the whole width.
   */
  const rows = $derived(direction === 'h' ? node.children : node.children?.map(child =>
    typeof child === 'object' && child && child.type !== '#text' && child.props?.fillWidth !== true && flexibility(child, 'v').width
      ? { ...child, props: { ...child.props, fillWidth: true } } : child))
  const inset = $derived(typeof prop.inset === 'number' ? prop.inset : 0)

  let viewport = $state<HTMLDivElement>()
  let column = $state<HTMLDivElement>()
  let end = $state<HTMLDivElement>()
  let hovering = $state(false)
  let scrolling = $state(false)
  let scrollTimer: ReturnType<typeof setTimeout> | undefined

  /**
   * The frame: the width it is offered, and with `maxHeight` its content's height up to that cap,
   * as SwiftUI's ScrollView framed with a maxHeight takes inside a page or popover that proposes
   * no height (the Plugin Catalog's Scroll page shrinks to its four rows).
   */
  const frame = $derived.by(() => {
    const out = [frameStyle({ ...prop, maxHeight: undefined }, { axis })]
    const max = typeof prop.maxHeight === 'number' ? prop.maxHeight : undefined
    if (max != null && typeof prop.height !== 'number') out.push(`max-height:${max}px;min-height:0;flex-shrink:1`)
    if (prop.width == null && prop.maxWidth == null) out.push(axis === 'h' ? 'flex:1 1 0;min-width:0' : 'align-self:stretch')
    // A vertical scroller is greedy along a column, as SwiftUI's ScrollView is: in a stack framed
    // taller than its content (a SidePanel's content) it takes the height left; unbounded, it still hugs.
    if (axis === 'v' && direction !== 'h' && prop.height == null && max == null && prop.fillHeight !== true) out.push('flex-grow:1')
    return css(...out)
  })

  function scrolled() {
    scrolling = true
    if (scrollTimer) clearTimeout(scrollTimer)
    scrollTimer = setTimeout(() => scrolling = false, 1000)
  }

  // onEndReached: the end marker coming into the viewport, still in view 0.15 s later.
  $effect(() => {
    if (!viewport || !end || !node.events?.includes('onEndReached')) return
    let pending: ReturnType<typeof setTimeout> | undefined
    let inView = false
    const observer = new IntersectionObserver(entries => {
      const now = entries[entries.length - 1].isIntersecting
      if (now === inView) return
      inView = now
      if (pending) clearTimeout(pending)
      pending = undefined
      if (now) pending = setTimeout(() => { pending = undefined; if (inView) dispatch(node, 'onEndReached') }, 150)
    }, { root: viewport, threshold: 0 })
    observer.observe(end)
    return () => { observer.disconnect(); if (pending) clearTimeout(pending) }
  })

  // Each new scrollRequest scrolls the Stack whose scrollID is scrollTo to the top, on the next
  // turn, once content that grows to reach it is laid out.
  // svelte-ignore state_referenced_locally
  let lastRequest: unknown = node.props?.scrollRequest
  $effect(() => {
    const request = prop.scrollRequest
    const target = prop.scrollTo
    if (request === lastRequest) return
    lastRequest = request
    if (typeof target !== 'string' || !viewport) return
    void tick().then(() => requestAnimationFrame(() => {
      if (!viewport) return
      const element = [...viewport.querySelectorAll<HTMLElement>('[data-scroll-id]')].find(found => found.dataset.scrollId === target)
      if (!element) return
      const top = element.getBoundingClientRect().top - viewport.getBoundingClientRect().top + viewport.scrollTop
      viewport.scrollTo({ top, behavior: duration('slow') ? 'smooth' : 'instant' })
    }))
  })

  onDestroy(() => { if (scrollTimer) clearTimeout(scrollTimer) })
</script>

<div class="ph-atom scroll" data-atom="Scroll" {...accessibility(prop)} style={frame}
  onpointerenter={() => hovering = true} onpointerleave={() => hovering = false}>
  <!-- The viewport takes focus so the keyboard scrolls it, as an NSScrollView does. -->
  <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
  <div class="viewport" tabindex="0" class:h={direction === 'h'} class:both={direction === 'both'} bind:this={viewport} onscroll={scrolled}>
    <div class="column" class:row={direction === 'h'} bind:this={column} style={css(`gap:${spacing}px`, inset > 0 && `padding:${inset}px`)}>
      <AtomChildren nodes={rows} />
    </div>
    <div class="end" bind:this={end} aria-hidden="true"></div>
  </div>
  {#if viewport && column}
    {#if direction !== 'h'}<ScrollKnob {viewport} content={column} orientation="v" shown={hovering || scrolling} />{/if}
    {#if direction !== 'v'}<ScrollKnob {viewport} content={column} orientation="h" shown={hovering || scrolling} />{/if}
  {/if}
  <AtomOutline atom="Scroll" />
</div>

<style>
  .scroll { position: relative; display: flex; flex-direction: column; min-height: 0; }
  .viewport {
    flex: 1 1 auto; min-height: 0; overflow-x: hidden; overflow-y: auto; scrollbar-width: none; overscroll-behavior: contain;
  }
  .viewport::-webkit-scrollbar { display: none; }
  .viewport.h { overflow-x: auto; overflow-y: hidden; }
  .viewport.both { overflow: auto; }
  .column { box-sizing: border-box; display: flex; flex-direction: column; align-items: flex-start; width: 100%; }
  .viewport.both .column { width: max-content; min-width: 100%; }
  .column.row { flex-direction: row; align-items: center; width: max-content; min-width: 100%; }
  .end { height: 0; }
</style>
