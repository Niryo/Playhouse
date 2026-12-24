<!--
  One macOS overlay scroller for a Scroll's viewport: a thin rounded knob floating over the
  content along the trailing (or bottom) edge, sized to the visible fraction. As
  HoverRevealScrollers keeps the native ones, it is hidden until `shown` (the pointer is over the
  content, or it is scrolling), subdued (0.45) while shown, widens under the pointer and is
  opaque while its knob is dragged. Dragging the knob or clicking its track scrolls.
-->
<script lang="ts">
  import { onDestroy } from 'svelte'

  let { viewport, content, orientation, shown }:
    { viewport: HTMLElement; content: HTMLElement; orientation: 'v' | 'h'; shown: boolean } = $props()

  /** NSScroller's overlay thickness, and the knob's inset from the edge. */
  const thickness = 15
  let metrics = $state({ size: 0, offset: 0, scrollable: false })
  let dragging = $state(false)
  let over = $state(false)
  let grab: { pointer: number; scroll: number } | undefined

  function measure() {
    const vertical = orientation === 'v'
    const visible = vertical ? viewport.clientHeight : viewport.clientWidth
    const total = vertical ? viewport.scrollHeight : viewport.scrollWidth
    const position = vertical ? viewport.scrollTop : viewport.scrollLeft
    if (total <= visible + 0.5 || visible <= 0) { metrics = { size: 0, offset: 0, scrollable: false }; return }
    const track = visible - 4
    const size = Math.max(18, track * visible / total)
    const offset = 2 + (track - size) * position / (total - visible)
    metrics = { size, offset, scrollable: true }
  }

  $effect(() => {
    measure()
    const resize = new ResizeObserver(measure)
    resize.observe(viewport)
    resize.observe(content)
    viewport.addEventListener('scroll', measure, { passive: true })
    return () => { resize.disconnect(); viewport.removeEventListener('scroll', measure) }
  })

  function down(event: PointerEvent) {
    if (event.button !== 0) return
    event.preventDefault()
    event.stopPropagation()
    const vertical = orientation === 'v'
    const target = event.target as HTMLElement
    if (!target.classList.contains('knob')) {
      // A click in the track pages toward it, as an overlay scroller's does.
      const rect = (event.currentTarget as HTMLElement).getBoundingClientRect()
      const at = vertical ? event.clientY - rect.top : event.clientX - rect.left
      const page = (vertical ? viewport.clientHeight : viewport.clientWidth) * (at < metrics.offset ? -1 : 1)
      viewport.scrollBy(vertical ? { top: page } : { left: page })
      return
    }
    grab = { pointer: vertical ? event.clientY : event.clientX, scroll: vertical ? viewport.scrollTop : viewport.scrollLeft }
    dragging = true
    ;(event.currentTarget as HTMLElement).setPointerCapture?.(event.pointerId)
  }

  function move(event: PointerEvent) {
    if (!grab) return
    const vertical = orientation === 'v'
    const visible = vertical ? viewport.clientHeight : viewport.clientWidth
    const total = vertical ? viewport.scrollHeight : viewport.scrollWidth
    const track = visible - 4 - metrics.size
    if (track <= 0) return
    const delta = ((vertical ? event.clientY : event.clientX) - grab.pointer) * (total - visible) / track
    if (vertical) viewport.scrollTop = grab.scroll + delta
    else viewport.scrollLeft = grab.scroll + delta
  }

  function up() { grab = undefined; dragging = false }
  onDestroy(up)
</script>

{#if metrics.scrollable}
  <div class="track {orientation}" class:visible={shown || dragging} class:over={over || dragging} class:dragging aria-hidden="true"
    style={orientation === 'v' ? `width:${thickness}px` : `height:${thickness}px`}
    onpointerdown={down} onpointermove={move} onpointerup={up} onpointercancel={up}
    onpointerenter={() => over = true} onpointerleave={() => over = false}>
    <div class="knob" style={orientation === 'v' ? `top:${metrics.offset}px;height:${metrics.size}px` : `left:${metrics.offset}px;width:${metrics.size}px`}></div>
  </div>
{/if}

<style>
  .track {
    position: absolute; z-index: 3; opacity: 0; pointer-events: none;
    transition: opacity var(--ph-duration-slow) var(--ph-ease-standard), background-color var(--ph-duration-fast);
  }
  .track.v { top: 0; right: 0; bottom: 0; }
  .track.h { left: 0; right: 0; bottom: 0; }
  .track.visible { opacity: 0.45; pointer-events: auto; }
  .track.dragging { opacity: 1; }
  .knob {
    position: absolute; border-radius: 999px; background: color-mix(in srgb, var(--ph-color-primary) 60%, transparent);
    transition: width var(--ph-duration-fast), height var(--ph-duration-fast), right var(--ph-duration-fast), bottom var(--ph-duration-fast);
  }
  .v .knob { right: 3px; width: 6px; }
  .h .knob { bottom: 3px; height: 6px; }
  .over.v .knob { right: 2px; width: 9px; }
  .over.h .knob { bottom: 2px; height: 9px; }
  .over { background: var(--ph-hover-fill); }
</style>
