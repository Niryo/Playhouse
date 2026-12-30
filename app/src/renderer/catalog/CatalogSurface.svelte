<!--
  One catalog page running live (PluginSurface): its JavaScript page in the daemon's plugin
  runtime (a `{page}` live surface, plugin.surface.subscribe), so its handlers, state and timers
  run as an installed plugin's do and each event commits only what changed. It draws the page's
  root atoms, the errors the plugin reported (plugin-error) and what its last commit changed
  (plugin-last-commit, "Commit 3: text → node 36"), spaced 10 apart.
-->
<script lang="ts">
  import { onDestroy } from 'svelte'
  import AtomNode from '../atoms/AtomNode.svelte'
  import DispatchScope from '../atoms/DispatchScope.svelte'
  import type { PluginNode } from '../atoms/types'
  import { LiveSurface } from '../plugins/surface.svelte'
  import { commitSummary } from './commit'

  let { page }: { page: string } = $props()

  // svelte-ignore state_referenced_locally
  const surface = new LiveSurface({ page })
  surface.open()
  onDestroy(() => surface.close())

  const tree = $derived.by((): PluginNode => {
    const errors = surface.errors.map((error, index): PluginNode => ({
      id: -10 - index, type: 'Text', props: { text: error, size: 11, design: 'monospaced', color: 'red', selectable: true, testID: 'plugin-error' }
    }))
    const readout: PluginNode[] = surface.commit ? [{
      id: -2, type: 'Text', props: { text: commitSummary(surface.commit), size: 10, design: 'monospaced', color: 'tertiary', testID: 'plugin-last-commit' }
    }] : []
    return { id: -1, type: 'Stack', props: { spacing: 10, align: 'leading' }, children: [...(surface.tree?.children ?? []), ...errors, ...readout] }
  })
</script>

<DispatchScope dispatch={(node, event, value) => { if (node.id > 0) surface.dispatch(node, event, value) }}>
  <AtomNode node={tree} />
</DispatchScope>
