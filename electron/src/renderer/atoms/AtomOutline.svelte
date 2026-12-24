<!--
  Debug ▸ Highlight Native Atoms: a one-point outline over an atom, orange for a container and
  green for a leaf, which neither moves the atom nor takes the pointer, and names the atom to
  accessibility (atom-highlight-container | atom-highlight-leaf, labelled with its type). While
  the pointer rests on the atom a small label names its type (atom-hover-label). Each atom puts
  this inside its root, which the highlight makes the outline's positioning box.
-->
<script lang="ts">
  import { atomState } from './state.svelte'

  let { atom }: { atom: string } = $props()
  const container = $derived(atomState.containers.has(atom))

  // The label exists only while the pointer is on the atom (the outline itself takes no pointer).
  let outline = $state<HTMLElement>()
  let hovered = $state(false)
  $effect(() => {
    const host = outline?.parentElement
    if (!host) return
    hovered = host.matches(':hover')
    const enter = () => { hovered = true }
    const leave = () => { hovered = false }
    host.addEventListener('pointerenter', enter)
    host.addEventListener('pointerleave', leave)
    return () => { host.removeEventListener('pointerenter', enter); host.removeEventListener('pointerleave', leave) }
  })
</script>

{#if atomState.highlight}
  <span class="outline" class:container role="img" aria-label={atom} bind:this={outline}
    data-testid={container ? 'atom-highlight-container' : 'atom-highlight-leaf'}>
    {#if hovered}<span class="label" data-testid="atom-hover-label">{atom}</span>{/if}
  </span>
{/if}

<style>
  .outline {
    position: absolute; inset: 0; pointer-events: none; z-index: 2147483000;
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-green) 80%, transparent);
  }
  .outline.container { box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-orange) 80%, transparent); }
  .label {
    position: absolute; top: 0; left: 0; padding: 0 3px; border-radius: 2px;
    font: 600 9px var(--ph-font-system); color: #fff; white-space: nowrap; background: var(--ph-color-green);
  }
  .container .label { background: var(--ph-color-orange); }
</style>
