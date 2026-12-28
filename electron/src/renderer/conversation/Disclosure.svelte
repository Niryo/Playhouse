<!--
  The latest turn's work (TaskConversationTranscriptView's activity disclosure): "Working for Ns"
  in accent while the turn runs, ticking each second, then "Worked for X" in secondary, with a
  chevron, open by default while responding until the final answer. Open, it lists the turn's
  folded progress messages, the turn's tool-call groups and the finished agents it used (several
  fold into one "N agents" row, like a run of tool calls), above a rule.
-->
<script lang="ts">
  import AtomMarkdown from '../atoms/AtomMarkdown.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import ActivityRow from './ActivityRow.svelte'
  import SubagentRow from './SubagentRow.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { callTokenDescription, groupCalls, tokenLine, workDuration, type ToolGroup } from './timeline'

  let { store, now }: { store: TranscriptStore; now: number } = $props()

  const timeline = $derived(store.timeline)
  const responding = $derived(store.timeline.activeResponse)
  // A running turn with nothing to list yet shows only Thinking, no empty Working for (activityList).
  const thinkingOnly = $derived(responding && !timeline.progress.length && !timeline.disclosureCalls.length && !timeline.disclosureAgents.length &&
    store.activities.every(activity => activity.isContextCompaction))
  const open = $derived(responding ? !store.collapsed.has('disclosure') : store.expanded.has('disclosure'))
  const turn = $derived(store.messages.filter(message => message.turnID && message.turnID === timeline.latestTurnID))
  /** The turn's length: from its first message to its last, or to now while it runs. */
  const seconds = $derived.by(() => {
    const first = turn.find(message => message.createdAt)?.createdAt
    const start = store.respondingSince ?? (first ? Date.parse(first) : undefined)
    if (start === undefined) return 0
    if (responding) return (now - start) / 1000
    const last = [...turn].reverse().find(message => message.createdAt)?.createdAt
    return last ? (Date.parse(last) - start) / 1000 : 0
  })
  const groups = $derived(groupCalls(timeline.disclosureCalls))
  const agents = $derived(timeline.disclosureAgents)
  /** Keyed by the turn, so the reader's choice holds as more agents finish. */
  const agentGroupID = $derived(`codex-activity-agent-group-${timeline.latestTurnID ?? 'latest'}`)

  /** Toggles a group. */
  function openGroup(group: ToolGroup) {
    const key = `group:${group.id}`
    store.toggle(key, !store.expanded.has(key))
  }
  // An open deferred group (a summary the history read left the calls out of) loads its calls:
  // when opened, or when a group the reader opened mid-turn comes back deferred once it settles.
  $effect(() => {
    for (const group of groups) {
      if (group.deferred && store.expanded.has(`group:${group.id}`) && !store.groupCalls.has(group.deferred.id)) void store.loadGroup(group.deferred)
    }
  })

  function toggle() {
    if (responding) open ? store.collapsed.add('disclosure') : store.collapsed.delete('disclosure')
    else store.toggle('disclosure', !open)
    store.revision++
  }
</script>

{#if thinkingOnly}
  <span class="thinking" data-testid="codex-activity-thinking" role="status" aria-label="Thinking…"><span class="spinner"></span>Thinking…</span>
{:else}
<div class="disclosure">
  <button type="button" class="header" data-testid="codex-activity-disclosure" aria-expanded={open}
    data-accessibility-value={open ? 'Expanded, down chevron' : 'Collapsed, right chevron'}
    title="Shows progress messages and activity details." onclick={toggle}>
    {#if responding}
      <span class="working" data-testid="codex-working-duration">Working for {workDuration(seconds)}</span>
    {:else}
      <span class="worked" data-testid="codex-worked-duration">Worked for {workDuration(seconds)}</span>
    {/if}
    <span data-testid="codex-activity-chevron"><PHIcon name={open ? 'chevron.down' : 'chevron.right'} size={9} /></span>
  </button>
  {#if open}
    <div class="details" data-testid="codex-activity-details">
      {#if timeline.progress.length}
        <span class="heading">Progress</span>
        {#each timeline.progress as message (message.id)}
          <div class="progress">
            <div data-testid={`codex-progress-message-${message.id}`} role="group" aria-label={message.display.text}>
              <AtomMarkdown node={{ id: 0, type: 'Markdown', props: { text: message.display.text, size: 12, color: 'text', selectable: true } }} />
            </div>
            {#if message.callTokenUsage}
              <!-- CallTokenUsageLine at the bottom of the progress message. -->
              {@const line = tokenLine(message.callTokenUsage.usage, message.callTokenUsage.calls)}
              <span class="tokens" data-testid={`conversation-item-token-usage-${message.id}`} aria-label={line}
                title={callTokenDescription(message.callTokenUsage.usage, message.callTokenUsage.calls)}>{line}</span>
            {/if}
          </div>
        {/each}
      {/if}
      {#each groups as group (group.id)}
        {#if !group.deferred && group.calls.length === 1}
          <ActivityRow {store} activity={group.calls[0]} {now} />
        {:else}
          {@const key = `group:${group.id}`}
          {@const loaded = group.deferred ? store.groupCalls.get(group.deferred.id) : undefined}
          {@const count = group.deferred?.deferredToolCalls?.count ?? group.calls.length}
          <button type="button" class="group" data-testid={`codex-activity-tool-group-${group.id}`} aria-expanded={store.expanded.has(key)}
            data-accessibility-value={store.expanded.has(key) ? 'expanded' : 'collapsed'} onclick={() => openGroup(group)}>
            <PHIcon name={store.expanded.has(key) ? 'chevron.down' : 'chevron.right'} size={9} /><span>{count === 1 ? '1 tool call' : `${count} tool calls`}</span>
          </button>
          {#if store.expanded.has(key)}
            {#each group.deferred ? loaded?.calls ?? [] : group.calls as call (call.id)}<ActivityRow {store} activity={call} {now} />{/each}
            {#if group.deferred && loaded?.next !== undefined && !loaded.loading}
              <button type="button" class="more" onclick={() => group.deferred && store.loadGroup(group.deferred)}>Load more tool calls</button>
            {/if}
          {/if}
        {/if}
      {/each}
      {#if agents.length}
        <span class="heading">Agents used</span>
        {#if agents.length === 1}
          <SubagentRow agent={agents[0]} {store} />
        {:else}
          {@const key = `group:${agentGroupID}`}
          <button type="button" class="group" data-testid={agentGroupID} aria-expanded={store.expanded.has(key)}
            data-accessibility-value={store.expanded.has(key) ? 'expanded' : 'collapsed'} onclick={() => store.toggle(key, !store.expanded.has(key))}>
            <PHIcon name={store.expanded.has(key) ? 'chevron.down' : 'chevron.right'} size={9} /><span>{agents.length} agents</span>
          </button>
          {#if store.expanded.has(key)}
            {#each agents as agent (agent.id)}<SubagentRow {agent} {store} />{/each}
          {/if}
        {/if}
      {/if}
    </div>
  {/if}
  <div class="rule" role="separator" aria-label="Separator between work duration and response"></div>
</div>
{/if}

<style>
  .disclosure { display: flex; flex-direction: column; gap: 8px; }
  .header { all: unset; display: inline-flex; align-items: center; gap: 6px; align-self: flex-start; cursor: pointer; font-size: 12px; font-weight: 500; }
  .header:focus-visible, .group:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .working { color: var(--ph-color-accent); }
  .worked, .header { color: var(--ph-color-secondary); }
  .details { display: flex; flex-direction: column; gap: 7px; padding-top: 6px; }
  .heading { font-size: 10px; font-weight: 600; color: var(--ph-color-secondary); }
  .progress { display: flex; flex-direction: column; gap: 4px; padding: 9px; border-radius: 8px; background: var(--ph-color-panel); }
  .tokens { font: 500 10px var(--ph-font-monospaced); font-variant-numeric: tabular-nums; color: var(--ph-color-secondary);
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .group { all: unset; display: inline-flex; align-items: center; gap: 6px; padding: 4px 0; font-size: 11px; font-weight: 500;
    color: var(--ph-color-secondary); cursor: pointer; align-self: flex-start; }
  .more { all: unset; align-self: flex-start; font-size: 11px; color: var(--ph-color-accent); cursor: pointer; }
  .rule { height: 1px; background: color-mix(in srgb, var(--ph-color-separator) 32%, transparent); }
  .thinking { display: inline-flex; align-items: center; gap: 6px; font-size: 12px; font-weight: 500; color: var(--ph-color-secondary); }
  .spinner { width: 10px; height: 10px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite; }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
</style>
