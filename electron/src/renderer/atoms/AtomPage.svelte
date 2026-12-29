<!--
  Page (AtomPage): a page that slides in from the trailing edge over all of its first child, which
  stays laid out as usual and sizes the atom, showing the rest in a leading column with no spacing
  on the window background with a shadow over what it covers, while `isPresented`. The owner
  closes it with its own control. With `replace`, the page takes the first child's place at once
  instead: no slide and no shadow, and the first child neither shows nor takes input or
  accessibility while the page shows. The page's testID and label name the page.
-->
<script lang="ts">
  import { cubicOut } from 'svelte/easing'
  import AtomNode from './AtomNode.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { css, frameStyle, parentAxis, setParentAxis } from './common'
  import { duration } from '../design/motion'
  import { atomChildren, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')

  const children = $derived(atomChildren(node))
  const base = $derived(children[0])
  const content = $derived(children.slice(1))
  const presented = $derived(prop.isPresented === true)
  const named = $derived(prop.testID != null || prop.label != null)
  /** The layout props apply around the presenter; the accessibility props name the page. */
  const frame = $derived(frameStyle(prop, { axis }))
  const naming = $derived({ 'data-testid': prop.testID || undefined, 'aria-label': prop.label, 'aria-description': prop.hint })

  /** The page's slide from the trailing edge (SwiftUI's spring settles in about 0.34 s). */
  function slideIn(_: Element) {
    return { duration: duration('slow'), easing: cubicOut, css: (t: number) => `transform:translateX(${(1 - t) * 100}%)` }
  }
</script>

{#if prop.replace === true}
  <div class="ph-atom page replace" data-atom="Page" style={frame}>
    {#if presented}
      <div class="column" role={named ? 'group' : undefined} {...(named ? naming : {})}>
        {#each content as child (child.id)}<AtomNode node={child} />{/each}
      </div>
    {:else if base}
      <AtomNode node={base} />
    {/if}
    <AtomOutline atom="Page" />
  </div>
{:else}
  <div class="ph-atom page" data-atom="Page" style={frame}>
    {#if base}<AtomNode node={base} />{/if}
    <div class="clip" class:presented>
      {#if presented}
        <div class="sheet column" role="group" {...naming} transition:slideIn>
          {#each content as child (child.id)}<AtomNode node={child} />{/each}
        </div>
      {/if}
    </div>
    <AtomOutline atom="Page" />
  </div>
{/if}

<style>
  .page { position: relative; display: flex; flex-direction: column; align-items: flex-start; }
  .column { display: flex; flex-direction: column; align-items: flex-start; }
  .clip { position: absolute; inset: 0; overflow: hidden; pointer-events: none; z-index: 1; }
  .clip.presented { pointer-events: auto; }
  /* The CSS blur for SwiftUI's shadow radius of 16 (shadowBlur in common.ts). */
  .sheet {
    position: absolute; inset: 0; box-sizing: border-box; background: var(--ph-color-window);
    box-shadow: -4px 0 30.2px rgb(0 0 0 / 0.25);
  }
  .sheet > :global(*) { flex-shrink: 0; }
  /* A row with a Spacer is flexible across the column, as SwiftUI's is. */
  .sheet > :global([data-atom]:has(> [data-atom=Spacer])) { align-self: stretch; }
</style>
