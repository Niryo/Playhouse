<!--
  A composite's catalog page (TaskItemComparison and its siblings in PluginCatalogView): the
  composite composed in JavaScript (its catalog page, running live) beside, or above, the
  Electron composite the app draws, built from the same atoms and sample model. Each side is one
  accessibility container, plugin-catalog-js-<id> and plugin-catalog-native-<id>, and keeps its
  own state.
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { setSlots } from '../atoms/slots'
  import { TreeBuilder } from '../shell/board/model'
  import CatalogSurface from './CatalogSurface.svelte'
  import { comparisonColumn, comparisonRow, javaScriptTitle, nativeTitle, pageColumn } from './frame'

  let { title, page, id, width, stacked = false, native }: {
    title: string; page: string; id: string; width: number
    /** The sides one above the other (the wide modals), rather than side by side. */
    stacked?: boolean
    native: Snippet
  } = $props()

  const tree = $derived.by(() => {
    const b = new TreeBuilder()
    const columns = [
      comparisonColumn(b, javaScriptTitle, width, `plugin-catalog-js-${id}`, [b.slot('js')]),
      comparisonColumn(b, nativeTitle, width, `plugin-catalog-native-${id}`, [b.slot('native')])
    ]
    return pageColumn(b, title, stacked ? columns : [comparisonRow(b, columns)])
  })
  setParentAxis('v')
  setDispatch(() => {})
  setSlots({ js, native: nativeSide })
</script>

{#snippet js()}<CatalogSurface {page} />{/snippet}
{#snippet nativeSide()}{@render native()}{/snippet}

<AtomNode node={tree} />
