<!--
  SidePanel (AtomSidePanel): a full-height panel that slides in over one `edge` (trailing by
  default, or leading) of its first child, which stays laid out as usual and sizes the atom,
  `width` wide (340 by default), showing the rest in a column with no spacing on the window
  background, with a hairline along its inner edge and a shadow over what it covers, while
  `isPresented`. It moves in and fades with the shared motion (0.24 s ease in out natively). The
  owner closes it with its own control. Its testID and label name the panel.
-->
<script lang="ts">
  import { cubicInOut } from 'svelte/easing'
  import AtomNode from './AtomNode.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { flexibility, frameStyle, parentAxis, setParentAxis } from './common'
  import { duration } from '../design/motion'
  import { atomChildren, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')

  const children = $derived(atomChildren(node))
  const base = $derived(children[0])
  /**
   * The panel proposes its size to its content, as SwiftUI does: a child flexible across it (a
   * fill, a Spacer, a field) takes the whole width, and one flexible along it (a Scroll) the height left.
   */
  const content = $derived(children.slice(1).map(child => {
    const flex = flexibility(child, 'v')
    const fillWidth = flex.width && child.props?.fillWidth !== true, fillHeight = flex.height && child.props?.fillHeight !== true
    return fillWidth || fillHeight ? { ...child, props: { ...child.props, ...(fillWidth ? { fillWidth: true } : {}), ...(fillHeight ? { fillHeight: true } : {}) } } : child
  }))
  const presented = $derived(prop.isPresented === true)
  const leading = $derived(prop.edge === 'leading')
  const width = $derived(typeof prop.width === 'number' ? prop.width : 340)
  /** The layout props apply around the presenter, without the panel's own width. */
  const frame = $derived(frameStyle({ ...prop, width: undefined }, { axis }))

  function slide(_: Element, { from }: { from: 'leading' | 'trailing' }) {
    return {
      duration: duration('base') + 40, easing: cubicInOut,
      css: (t: number) => `transform:translateX(${(1 - t) * (from === 'leading' ? -100 : 100)}%);opacity:${t}`
    }
  }
</script>

<div class="ph-atom side-panel" data-atom="SidePanel" style={frame}>
  {#if base}<AtomNode node={base} />{/if}
  <div class="drawer" class:leading class:presented>
    {#if presented}
      <div class="panel" class:leading role="group" data-testid={prop.testID || undefined} aria-label={prop.label}
        {...{ 'aria-description': prop.hint }} style={`width:${width}px`} transition:slide={{ from: leading ? 'leading' : 'trailing' }}>
        {#each content as child (child.id)}<AtomNode node={child} />{/each}
      </div>
    {/if}
  </div>
  <AtomOutline atom="SidePanel" />
</div>

<style>
  .side-panel { position: relative; display: flex; flex-direction: column; align-items: flex-start; }
  .drawer { position: absolute; inset: 0; z-index: 1; display: flex; justify-content: flex-end; pointer-events: none; }
  .drawer.leading { justify-content: flex-start; }
  .drawer.presented > .panel { pointer-events: auto; }
  /* The CSS blur for SwiftUI's shadow radius of 18 (shadowBlur in common.ts). */
  .panel {
    box-sizing: border-box; flex-shrink: 0; height: 100%; display: flex; flex-direction: column; align-items: flex-start;
    background: var(--ph-color-window); box-shadow: -6px 0 34px rgb(0 0 0 / 0.16), inset 1px 0 0 color-mix(in srgb, var(--ph-color-primary) 10%, transparent);
  }
  .panel.leading {
    box-shadow: 6px 0 34px rgb(0 0 0 / 0.16), inset -1px 0 0 color-mix(in srgb, var(--ph-color-primary) 10%, transparent);
  }
  .panel > :global(*) { flex-shrink: 0; }
  /* A row with a Spacer is flexible across the column, as SwiftUI's is. */
  .panel > :global([data-atom]:has(> [data-atom=Spacer])) { align-self: stretch; }
</style>
