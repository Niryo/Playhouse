<!--
  An atom's catalog page (AtomCatalogPage): its title (plugin-catalog-title), its JavaScript page
  running live on a faint surface (plugin-catalog-surface), then the atom's own props
  (plugin-catalog-props), its events and the props every atom takes.
-->
<script lang="ts">
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { setSlots } from '../atoms/slots'
  import { TreeBuilder } from '../shell/board/model'
  import CatalogSurface from './CatalogSurface.svelte'
  import { atomPage } from './frame'

  let { atom, schema, common }: { atom: string; schema?: { props: string[]; events: string[] }; common: string[] } = $props()

  const tree = $derived(atomPage(new TreeBuilder(), atom, schema, common))
  setParentAxis('v')
  setDispatch(() => {})
  setSlots({ surface })
</script>

{#snippet surface()}<CatalogSurface page={atom} />{/snippet}

<AtomNode node={tree} />
