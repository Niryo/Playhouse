<!--
  A group of tool calls (CallGroupDisclosure): one call shows as its row; consecutive calls fold
  under "N tool calls", collapsed by default. A deferred group (calls a history read left out of a
  very long turn) loads its calls a page at a time when opened, with Load more and a retry.
-->
<script lang="ts">
  import PHIcon from '../design/PHIcon.svelte'
  import type { TranscriptStore } from './store.svelte'
  import type { ToolGroup } from './timeline'
  import ToolCallRow from './ToolCallRow.svelte'
  import ChatPageRecallRow from './ChatPageRecallRow.svelte'
  import { recalledChatPageID } from './timeline'

  let { store, group, prefix = 'conversation-tool-group' }: { store: TranscriptStore; group: ToolGroup; prefix?: string } = $props()

  const key = $derived(`group:${group.id}`)
  const open = $derived(store.expanded.has(key))
  const deferred = $derived(group.deferred ? store.groupCalls.get(group.deferred.id) : undefined)
  const count = $derived(group.deferred?.deferredToolCalls?.count ?? group.calls.length)
  const calls = $derived(group.deferred ? deferred?.calls ?? [] : group.calls)

  // An open deferred group loads its first page: when opened, or when a group the reader opened
  // mid-turn comes back deferred from the settled turn's read.
  $effect(() => {
    if (open && group.deferred && !deferred) void store.loadGroup(group.deferred)
  })

  function toggle() {
    store.toggle(key, !open)
  }
</script>

{#if !group.deferred && group.calls.length === 1 && recalledChatPageID(group.calls[0])}
  <ChatPageRecallRow activity={group.calls[0]} />
{:else if !group.deferred && group.calls.length === 1}
  <ToolCallRow {store} call={group.calls[0]} />
{:else}
  <div class="group">
    <button type="button" class="disclosure" data-testid={`${prefix}-${group.id}`} aria-expanded={open}
      data-accessibility-value={open ? 'expanded' : 'collapsed'}
      title={open ? 'Hides the individual tool calls' : 'Shows the individual tool calls'} onclick={toggle}>
      <PHIcon name={open ? 'chevron.down' : 'chevron.right'} size={9} />
      <span>{count === 1 ? '1 tool call' : `${count} tool calls`}</span>
    </button>
    {#if open}
      <div class="calls">
        {#each calls as call (call.id)}<ToolCallRow {store} {call} />{/each}
        {#if group.deferred}
          {#if deferred?.loading}
            <span class="note">Loading tool calls…</span>
          {:else if deferred?.failed}
            <button type="button" class="more" onclick={() => group.deferred && store.loadGroup(group.deferred)}>Retry loading tool calls</button>
          {:else if deferred?.next !== undefined}
            <button type="button" class="more" data-testid={`conversation-tool-calls-more-${group.deferred.id}`}
              onclick={() => group.deferred && store.loadGroup(group.deferred)}>Load more tool calls</button>
          {/if}
        {/if}
      </div>
    {/if}
  </div>
{/if}

<style>
  .group { display: flex; flex-direction: column; gap: 6px; }
  .disclosure {
    all: unset; display: inline-flex; align-items: center; gap: 6px; align-self: flex-start; padding: 4px 0;
    font-size: 11px; font-weight: 500; color: var(--ph-color-secondary); cursor: pointer;
  }
  .disclosure :global(.icon) { font-weight: 600; }
  .disclosure:focus-visible, .more:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .calls { display: flex; flex-direction: column; gap: 8px; }
  .note { font-size: 11px; color: var(--ph-color-secondary); }
  .more { all: unset; align-self: flex-start; font-size: 11px; color: var(--ph-color-accent); cursor: pointer; }
</style>
