<!--
  Where a window shows Token Stats: a board card's menu item and token counter, and a
  transcript turn's token counter (conversation/tokenStats.ts) open it for a task or one turn of
  it, reading the task's title for the modal's subtitle.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import { setTokenStatsOpener, type TokenStatsTarget } from '../../conversation/tokenStats'
  import TokenStatsSheet from './TokenStatsSheet.svelte'

  let shown = $state<(TokenStatsTarget & { title: string; key: number }) | undefined>()

  onMount(() => setTokenStatsOpener(target => {
    const key = Date.now()
    shown = { ...target, title: '', key }
    void window.playhouse.task(target.id).then(task => {
      if (task && shown?.key === key) shown = { ...shown, title: task.title }
    }).catch(() => {})
  }))
</script>

{#if shown}
  {#key shown.key}
    <TokenStatsSheet taskID={shown.id} taskTitle={shown.title} turnID={shown.turnID} close={() => { shown = undefined }} />
  {/key}
{/if}
