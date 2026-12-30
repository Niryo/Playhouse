<!--
  A presented plugin's box: a column the surface fills, at the manifest's size (a popover's
  PluginRecord.surfaceSize) or filling its presentation (a sheet, side panel or page). The surface
  lays out against this column, not against the context its slot was declared in (a horizontal
  row of entry buttons, or the window).
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import { setParentAxis } from '../atoms/common'

  let { width, height, children }: { width?: number; height?: number; children: Snippet } = $props()
  setParentAxis('v')
</script>

<div class="box" class:fill={!width} class:auto={!!width && !height} style:width={width ? `${width}px` : undefined} style:height={height ? `${height}px` : undefined}>{@render children()}</div>

<style>
  .box { display: flex; flex-direction: column; align-items: stretch; min-height: 0; overflow: hidden; }
  .auto { max-height: min(calc(100vh - 32px), var(--bits-popover-content-available-height, 100vh)); overflow: auto; display: block; }
  .fill { flex: 1 1 auto; align-self: stretch; width: 100%; height: 100%; min-width: 0; }
</style>
