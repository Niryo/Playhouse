<!--
  The atom snapshot canvas: renders one fixture of scripts/atom-snapshots/catalog-fixtures.json as
  the native playhouse-atom-snapshots tool does (MacAtomSnapshots.capture): the fixture's catalog
  page (after its events) or the selected elements of it, in a column spaced 10 apart, inset 12,
  on a width × height canvas of white or Color(white: 0.1) in the fixture's theme. The parity
  suite calls window.phSnapshot(fixture) and captures [data-testid=atom-snapshot-canvas].
-->
<script lang="ts">
  import AtomChildren from '../atoms/AtomChildren.svelte'
  import { setDispatch } from '../atoms/common'
  import { setContainers, settled } from '../atoms/state.svelte'
  import type { PluginNode, RenderResult } from '../atoms/types'
  import { applyTheme } from '../design/theme'
  import { findNode } from './page.svelte'

  type Fixture = {
    id: string; page?: string; atom?: string; common?: Record<string, unknown>; nodeIDs?: string[]
    events?: { testID: string; event: string; value?: string }[]; theme: 'light' | 'dark'; width: number; height: number
  }

  let fixture = $state<Fixture | undefined>()
  let nodes = $state<PluginNode[]>([])
  let errors = $state<string[]>([])
  setDispatch(() => {})

  async function show(next: Fixture): Promise<{ errors: string[] }> {
    applyTheme(next.theme)
    if (next.atom) {
      nodes = [{ id: 1, type: next.atom, props: next.common ?? {} }]
      errors = []
    } else {
      const events = (next.events ?? []).map(({ testID, event, value }) => value == null ? `${testID}:${event}` : `${testID}:${event}:${value}`)
      const result = await window.playhouse.renderCatalog(next.page!, events) as unknown as RenderResult
      setContainers(result.containerAtoms)
      const roots = result.tree.children ?? []
      nodes = next.nodeIDs ? next.nodeIDs.map(id => findNode(result.tree, id)).filter((node): node is PluginNode => !!node) : roots
      errors = [...result.errors, ...(next.nodeIDs ?? []).filter(id => !findNode(result.tree, id)).map(id => `No element ${id}`)]
    }
    fixture = next
    await settled()
    return { errors }
  }
  ;(window as unknown as { phSnapshot: typeof show }).phSnapshot = show
</script>

{#if fixture}
  {#key fixture.id}
    <div class="canvas" class:dark={fixture.theme === 'dark'} data-testid="atom-snapshot-canvas" data-fixture={fixture.id}
      style="width:{fixture.width}px;height:{fixture.height}px">
      <AtomChildren {nodes} />
    </div>
  {/key}
{/if}

<style>
  :global(body) { margin: 0; background: #808080; }
  .canvas {
    box-sizing: border-box; overflow: hidden; padding: 12px; display: flex; flex-direction: column; align-items: flex-start;
    gap: 10px; background: #ffffff; color: var(--ph-color-primary);
  }
  .canvas.dark { background: rgb(25 25 25); }
</style>
