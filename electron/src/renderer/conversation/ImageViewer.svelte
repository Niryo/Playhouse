<!--
  ConversationImageViewer: an attached image in a sheet over the window. It opens fitted to an
  868 × 530 viewport; the wheel zooms by 1.25 per step between a quarter of the fitted scale and
  four times it (or 400%), keeping the image point under the pointer in place; horizontal
  scrolling, dragging the image and the scroll bars pan, Fit returns to the fitted
  scale, and the sheet's borders resize the viewport (360–1200 × 220–820), each edge moving half of
  the change as the centered sheet does. Close, Escape or a click outside the sheet dismisses it.
-->
<script lang="ts">
  import { onMount, tick } from 'svelte'
  import ScrollKnob from '../atoms/containers/ScrollKnob.svelte'

  let { src, close }: { src: string; close: () => void } = $props()

  let pixels = $state({ width: 1, height: 1 })
  /** The image stays hidden until it loads, so it never shows at a placeholder size. */
  let ready = $state(false)
  let zoom = $state<number | undefined>()
  let viewport = $state({ width: 868, height: 530 })

  const fitScale = $derived(Math.min(viewport.width / Math.max(1, pixels.width), viewport.height / Math.max(1, pixels.height)))
  const bounded = (value: number) => Math.min(Math.max(4, fitScale * 4), Math.max(fitScale / 4, value))
  const scale = $derived(bounded(zoom ?? fitScale))
  const size = $derived({ width: Math.max(1, pixels.width * scale), height: Math.max(1, pixels.height * scale) })

  function loaded(event: Event) {
    const image = event.currentTarget as HTMLImageElement
    pixels = { width: image.naturalWidth || 1, height: image.naturalHeight || 1 }
    ready = true
  }

  let scroller: HTMLElement | undefined = $state()
  let canvas: HTMLElement | undefined = $state()
  let hovering = $state(false)

  /** The image's left or top inside the canvas, which centers it while it is smaller than the viewport. */
  const inset = (extent: number, image: number) => Math.max(0, (extent - image) / 2)

  /**
   * zoomWithWheel: vertical wheel steps zoom about the pointer, so the image point under it stays
   * put; horizontal ones pan as scrolling does.
   */
  async function wheel(event: WheelEvent) {
    if (Math.abs(event.deltaY) <= Math.abs(event.deltaX) || !scroller) return
    event.preventDefault()
    const steps = Math.min(3, Math.max(-3, -event.deltaY / 120))
    const frame = scroller.getBoundingClientRect()
    const pointer = { x: event.clientX - frame.left, y: event.clientY - frame.top }
    const before = { ...size }
    const fraction = {
      x: (scroller.scrollLeft + pointer.x - inset(viewport.width, before.width)) / before.width,
      y: (scroller.scrollTop + pointer.y - inset(viewport.height, before.height)) / before.height,
    }
    zoom = bounded(scale * Math.pow(1.25, steps))
    await tick()
    scroller.scrollLeft = inset(viewport.width, size.width) + fraction.x * size.width - pointer.x
    scroller.scrollTop = inset(viewport.height, size.height) + fraction.y * size.height - pointer.y
  }

  /** Dragging the image pans it with the pointer, as far as its edges; a click without movement does nothing. */
  function pan(event: PointerEvent) {
    if (event.button !== 0 || !scroller || event.target !== image) return
    event.preventDefault()
    const surface = scroller
    surface.setPointerCapture(event.pointerId)
    const origin = { x: event.clientX, y: event.clientY, left: surface.scrollLeft, top: surface.scrollTop }
    const move = (next: PointerEvent) => {
      surface.scrollLeft = origin.left - (next.clientX - origin.x)
      surface.scrollTop = origin.top - (next.clientY - origin.y)
    }
    const end = () => {
      surface.removeEventListener('pointermove', move)
      surface.removeEventListener('pointerup', end)
      surface.removeEventListener('pointercancel', end)
    }
    surface.addEventListener('pointermove', move)
    surface.addEventListener('pointerup', end)
    surface.addEventListener('pointercancel', end)
  }
  let image: HTMLImageElement | undefined = $state()

  function resize(edge: 'top' | 'bottom' | 'left' | 'right', event: PointerEvent) {
    event.preventDefault()
    const handle = event.currentTarget as HTMLElement
    handle.setPointerCapture(event.pointerId)
    const vertical = edge === 'top' || edge === 'bottom'
    const direction = edge === 'top' || edge === 'left' ? -1 : 1
    const origin = vertical ? event.clientY : event.clientX
    const start = { ...viewport }
    const move = (next: PointerEvent) => {
      // The sheet stays centered, so each edge moves half of the size change.
      const change = direction * ((vertical ? next.clientY : next.clientX) - origin) * 2
      if (vertical) viewport = { ...viewport, height: Math.min(820, Math.max(220, start.height + change)) }
      else viewport = { ...viewport, width: Math.min(1200, Math.max(360, start.width + change)) }
    }
    const end = () => {
      handle.removeEventListener('pointermove', move)
      handle.removeEventListener('pointerup', end)
      handle.removeEventListener('pointercancel', end)
    }
    handle.addEventListener('pointermove', move)
    handle.addEventListener('pointerup', end)
    handle.addEventListener('pointercancel', end)
  }

  let closeButton: HTMLButtonElement | undefined = $state()
  onMount(() => {
    closeButton?.focus()
    const key = (event: KeyboardEvent) => { if (event.key === 'Escape') { event.preventDefault(); close() } }
    window.addEventListener('keydown', key, true)
    return () => window.removeEventListener('keydown', key, true)
  })
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="backdrop" data-testid="chat-image-viewer-backdrop" onclick={event => { if (event.target === event.currentTarget) close() }}>
  <div class="sheet" role="dialog" aria-modal="true" aria-label="Image viewer" data-testid="chat-image-viewer">
    <div class="handle top" data-testid="chat-image-resize-top" style:width="{viewport.width + 32}px" onpointerdown={event => resize('top', event)}></div>
    <div class="row">
      <div class="handle side" data-testid="chat-image-resize-left" style:height="{viewport.height + 56}px" onpointerdown={event => resize('left', event)}></div>
      <div class="content">
        <div class="toolbar">
          <span class="zoom" data-testid="chat-image-zoom-level">{Math.round(scale * 100)}%</span>
          <button type="button" class="button" data-testid="fit-chat-image" title="Fit the image to the viewer" onclick={() => { zoom = undefined }}>Fit</button>
          <button type="button" class="button" data-testid="close-chat-image-viewer" title="Close the image viewer" bind:this={closeButton} onclick={close}>Close</button>
        </div>
        <div class="frame" role="presentation" onpointerenter={() => hovering = true} onpointerleave={() => hovering = false}>
        <div class="viewport" data-testid="zoomable-chat-image" style:width="{viewport.width}px" style:height="{viewport.height}px" bind:this={scroller} onwheel={wheel} onpointerdown={pan}>
          <div class="canvas" bind:this={canvas} style:width="{Math.max(viewport.width, size.width)}px" style:height="{Math.max(viewport.height, size.height)}px">
            <img {src} alt="Full-size attachment" data-testid="chat-image-full-size" aria-label="Full-size attached image"
              style:width="{size.width}px" style:height="{size.height}px" style:visibility={ready ? undefined : 'hidden'} onload={loaded} draggable="false" bind:this={image} />
          </div>
        </div>
        {#if scroller && canvas}
          <ScrollKnob viewport={scroller} content={canvas} orientation="v" shown={hovering} />
          <ScrollKnob viewport={scroller} content={canvas} orientation="h" shown={hovering} />
        {/if}
        </div>
      </div>
      <div class="handle side" data-testid="chat-image-resize-right" style:height="{viewport.height + 56}px" onpointerdown={event => resize('right', event)}></div>
    </div>
    <div class="handle bottom" data-testid="chat-image-resize-bottom" style:width="{viewport.width + 32}px" onpointerdown={event => resize('bottom', event)}></div>
  </div>
</div>

<style>
  .backdrop { position: fixed; inset: 0; z-index: 900; display: flex; align-items: center; justify-content: center; background: var(--ph-modal-backdrop); }
  .sheet {
    display: flex; flex-direction: column; border-radius: 12px; background: var(--ph-menu-fill);
    backdrop-filter: blur(30px) saturate(1.8); -webkit-backdrop-filter: blur(30px) saturate(1.8);
    box-shadow: 0 0 0 0.5px light-dark(rgb(0 0 0 / 0.22), rgb(255 255 255 / 0.16)), 0 16px 48px rgb(0 0 0 / 0.3);
  }
  .row { display: flex; }
  .content { display: flex; flex-direction: column; align-items: flex-end; gap: 8px; padding: 8px; }
  .toolbar { display: flex; align-items: center; gap: 8px; font-size: 13px; color: var(--ph-color-primary); }
  .zoom { font-variant-numeric: tabular-nums; }
  .button {
    height: 22px; padding: 0 10px; border: none; border-radius: 6px; font: inherit; font-size: 13px;
    background: var(--ph-control-fill); color: var(--ph-control-label); cursor: pointer;
  }
  .button:hover { background: var(--ph-control-fill-hover); }
  .button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .frame { position: relative; }
  .viewport { overflow: auto; scrollbar-width: none; }
  .viewport::-webkit-scrollbar { display: none; }
  .canvas { display: flex; align-items: center; justify-content: center; }
  .canvas img { display: block; flex: none; user-select: none; cursor: grab; }
  .handle { flex: none; }
  .handle.top, .handle.bottom { height: 8px; cursor: ns-resize; }
  .handle.side { width: 8px; cursor: ew-resize; }
</style>
