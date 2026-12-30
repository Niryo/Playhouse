<!--
  PressArea (AtomPressArea): a leading column of its children that tells a click (onPress) from
  a press and hold of 0.45 s (onLongPress), as the native PHPressArea does. A layer over the
  children takes every click on them, so it holds only what the press is for; `pointer` shows
  the pointing hand. It is one button to accessibility, pressed with Enter or Space.
-->
<script lang="ts">
  import { onDestroy } from 'svelte'
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, greedyWidth, parentAxis, setParentAxis } from './common'
  import type { PluginNode } from './types'

  /** PHPressArea.PressView.holdDuration. */
  const holdDuration = 450

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')
  const dispatch = getDispatch()

  const spacing = $derived(typeof prop.spacing === 'number' ? prop.spacing : 0)
  let timer: ReturnType<typeof setTimeout> | undefined
  /** Whether the press in progress already raised onLongPress, so its click doesn't press too. */
  let held = false

  function raise(event: 'onPress' | 'onLongPress') {
    if (node.events?.includes(event)) dispatch(node, event)
  }

  function cancel() {
    if (timer) clearTimeout(timer)
    timer = undefined
  }

  function down(event: PointerEvent) {
    if (event.button !== 0) return
    cancel()
    held = false
    timer = setTimeout(() => {
      timer = undefined
      held = true
      raise('onLongPress')
    }, holdDuration)
  }

  function click() {
    cancel()
    if (held) { held = false; return }
    raise('onPress')
  }

  function key(event: KeyboardEvent) {
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault()
      raise('onPress')
    }
  }

  onDestroy(cancel)
</script>

<div class="ph-atom press-area" data-atom="PressArea" role="button" tabindex="0" {...accessibility(prop)}
  style={css(greedyWidth(node) && (axis === 'h' ? 'flex:1 1 0;min-width:0' : 'align-self:stretch'), `gap:${spacing}px`, prop.pointer === true && 'cursor:pointer', frameStyle(prop, { axis }))}
  onpointerdown={down} onpointerup={cancel} onpointercancel={cancel} onpointerleave={cancel} onclick={click} onkeydown={key}>
  <AtomChildren nodes={node.children} />
  <!-- Covers the children, so a click on any of them is the area's. -->
  <span class="cover" aria-hidden="true"></span>
  <AtomOutline atom="PressArea" />
</div>

<style>
  .press-area { position: relative; display: flex; flex-direction: column; align-items: flex-start; cursor: default; }
  .cover { position: absolute; inset: 0; }
</style>
