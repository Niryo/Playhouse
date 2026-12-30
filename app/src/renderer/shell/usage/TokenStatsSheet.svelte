<!--
  The Token Stats modal (TokenStatsSheet): a task's token accounting, re-read every two seconds
  while it is open so a running turn's calls show up live, around the atom-built tree of
  tokenStats.ts. It holds the selected section and opens the raw input sheet. With a `turnID` it
  shows only that finished turn, read once.
-->
<script lang="ts">
  import type { TokenStatsData } from '../../../usage-types'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import RawInputSheet from './RawInputSheet.svelte'
  import { tokenStatsTree, type RawInputTarget } from './tokenStats'

  let { taskID, taskTitle, turnID, close }: { taskID: string; taskTitle: string; turnID?: string; close: () => void } = $props()

  let data = $state<TokenStatsData | undefined>()
  let section = $state('overview')
  let rawInput = $state<{ target: RawInputTarget; key: number } | undefined>()

  $effect(() => {
    let cancelled = false
    let timer: ReturnType<typeof setTimeout> | undefined
    const read = async () => {
      try {
        const next = await window.playhouse.tokenStats(taskID, turnID)
        if (!cancelled) data = next
      } catch {
        if (!cancelled) data = data ?? {}
      }
      if (!cancelled && !turnID) timer = setTimeout(read, 2000)
    }
    void read()
    return () => { cancelled = true; clearTimeout(timer) }
  })

  const built = $derived(tokenStatsTree(taskTitle, data, section, {
    selectSection: value => { section = value },
    showRawInput: target => { rawInput = { target, key: Date.now() } },
    // The raw input sheet stands over this one and takes Return and Escape while it shows.
    done: () => { if (!rawInput) close() }
  }, true))
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="presenter"><AtomNode node={built.tree} /></div>
{#if rawInput}
  {#key rawInput.key}
    <RawInputSheet {taskID} {taskTitle} {turnID} focus={rawInput.target} close={() => { rawInput = undefined }} />
  {/key}
{/if}

<style>
  .presenter { position: absolute; width: 0; height: 0; overflow: hidden; }
</style>
