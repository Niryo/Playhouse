<!--
  ResizeHandle (AtomResizeHandle): an invisible strip to drag a border by. `axis` "h" (the
  default) drags left and right, "v" up and down. The resize cursor shows over it and is held for
  the whole drag, so the pointer can leave the strip; onDrag gets the translation along the axis
  since the drag began (after a 1-point minimum, as the native drag gesture's), and onDragEnd
  follows the last one, also when the strip goes away mid-drag. It is a focusable separator:
  the arrow keys along its axis drag it 10 points (1 with Shift) as one whole drag each.
-->
<script lang="ts">
  import { onDestroy } from 'svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis } from './common'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  const vertical = $derived(prop.axis === 'v')
  const cursor = $derived(vertical ? 'row-resize' : 'col-resize')

  let start: { x: number; y: number; id: number } | undefined
  let dragging = false
  let savedCursor = ''

  function raise(event: 'onDrag' | 'onDragEnd', value?: number) {
    if (node.events?.includes(event)) dispatch(node, event, value == null ? undefined : String(+value.toFixed(3)))
  }

  function down(event: PointerEvent) {
    if (event.button !== 0) return
    event.preventDefault()
    start = { x: event.clientX, y: event.clientY, id: event.pointerId }
    ;(event.currentTarget as HTMLElement).setPointerCapture?.(event.pointerId)
  }

  function move(event: PointerEvent) {
    if (!start || event.pointerId !== start.id) return
    const dx = event.clientX - start.x, dy = event.clientY - start.y
    if (!dragging) {
      if (Math.hypot(dx, dy) < 1) return
      dragging = true
      // The cursor stays the resize cursor wherever the pointer goes until the drag ends.
      savedCursor = document.documentElement.style.cursor
      document.documentElement.style.cursor = cursor
    }
    raise('onDrag', vertical ? dy : dx)
  }

  function end() {
    start = undefined
    if (!dragging) return
    dragging = false
    document.documentElement.style.cursor = savedCursor
    raise('onDragEnd')
  }

  function key(event: KeyboardEvent) {
    const step = event.shiftKey ? 1 : 10
    const keys: Record<string, number> = vertical ? { ArrowUp: -step, ArrowDown: step } : { ArrowLeft: -step, ArrowRight: step }
    const translation = keys[event.key]
    if (translation == null) return
    event.preventDefault()
    raise('onDrag', translation)
    raise('onDragEnd')
  }

  onDestroy(end)

  // A focusable separator reports a position (aria-valuenow): the number its value text names
  // (Width 240 → 240), else none moved yet.
  const position = $derived(Number((typeof prop.value === 'string' ? prop.value : '').match(/-?\d+(\.\d+)?/)?.[0] ?? 0))
</script>

<!-- A focusable separator is interactive: it is dragged with the arrow keys. -->
<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
<div class="ph-atom resize-handle" data-atom="ResizeHandle" role="separator" tabindex="0"
  aria-orientation={vertical ? 'horizontal' : 'vertical'} {...accessibility(prop)}
  aria-valuetext={typeof prop.value === 'string' ? prop.value : undefined}
  aria-valuenow={position} aria-valuemin={Math.min(0, position)} aria-valuemax={Math.max(100, position)}
  style={css(`cursor:${cursor}`, frameStyle(prop, { axis }))}
  onpointerdown={down} onpointermove={move} onpointerup={end} onpointercancel={end} onlostpointercapture={end} onkeydown={key}>
  <AtomOutline atom="ResizeHandle" />
</div>

<style>
  .resize-handle { display: block; background: transparent; touch-action: none; }
</style>
