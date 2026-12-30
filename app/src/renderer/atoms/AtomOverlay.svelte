<!--
  Overlay (AtomOverlay): its first child laid out as usual, with the rest layered over it (or
  behind it with `behind`) at `align` (center by default), moved by offsetX and offsetY without
  changing its size, as SwiftUI's overlay(alignment:) is: the base alone sizes the atom and the
  layer may spill past it. `revealOnHover` draws the layer only while the pointer is over the
  atom. It is one accessibility group unless `group` is false.
-->
<script lang="ts">
  import AtomNode from './AtomNode.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameAlignment, frameStyle, parentAxis } from './common'
  import { atomChildren, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()

  const children = $derived(atomChildren(node))
  const base = $derived(children[0])
  const layer = $derived(children.slice(1))
  let hovering = $state(false)
  const showsLayer = $derived(layer.length > 0 && (prop.revealOnHover !== true || hovering))

  const placement = $derived.by(() => {
    const [justify, align] = frameAlignment(prop.align, 'center')
    const grid = (value: string) => value === 'flex-start' ? 'start' : value === 'flex-end' ? 'end' : 'center'
    const x = typeof prop.offsetX === 'number' ? prop.offsetX : 0
    const y = typeof prop.offsetY === 'number' ? prop.offsetY : 0
    return css(`justify-items:${grid(justify)}`, `align-items:${grid(align)}`, (x !== 0 || y !== 0) && `translate:${x}px ${y}px`,
      prop.behind === true && 'z-index:-1')
  })
</script>

<div class="ph-atom overlay" data-atom="Overlay" role={prop.group === false ? undefined : 'group'} {...accessibility(prop)}
  style={css(prop.behind === true && 'isolation:isolate', frameStyle(prop, { axis }))}
  onpointerenter={() => hovering = true} onpointerleave={() => hovering = false}>
  {#if base}<AtomNode node={base} />{/if}
  {#if showsLayer}
    <div class="layer" style={placement}>
      {#each layer as child (child.id)}<AtomNode node={child} />{/each}
    </div>
  {/if}
  <AtomOutline atom="Overlay" />
</div>

<style>
  .overlay { position: relative; display: flex; flex-direction: column; align-items: stretch; }
  .layer { position: absolute; inset: 0; display: grid; pointer-events: none; }
  .layer > :global(*) { grid-area: 1 / 1; pointer-events: auto; }
</style>
