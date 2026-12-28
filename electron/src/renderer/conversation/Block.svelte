<!--
  One virtual row of the transcript: a message with what it anchors, in the native order
  (ConversationTranscriptNavigation's per-message entries): the latest turn's disclosure above it,
  the message, the turn's token line, provider boundaries ("Conversation switched to …"), the
  omitted-calls note, its inline tool-call groups, compactions and subagents; or the end of the
  transcript (an unanchored disclosure, the running process, unordered compactions, subagents).
-->
<script lang="ts">
  import type { ChatBubble, ConversationActivity } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import ActivityRow from './ActivityRow.svelte'
  import Disclosure from './Disclosure.svelte'
  import Message from './Message.svelte'
  import SubagentRow from './SubagentRow.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { isActive, tokenLine, turnTokenDescription, type Block } from './timeline'
  import { openTokenStats } from './tokenStats'
  import ToolGroup from './ToolGroup.svelte'
  import ChatPageRecallRow from './ChatPageRecallRow.svelte'
  import ParallelPlaceholder from '../shell/chat/ParallelPlaceholder.svelte'
  import { getChatPages } from '../shell/chat/pages.svelte'

  let { store, block, standalone, label, now, openImage }: {
    store: TranscriptStore; block: Block; standalone: boolean; label: (provider?: string, model?: string) => string; now: number
    openImage: (url: string) => void
  } = $props()

  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  // The standalone chat titles the first message of each page.
  const pages = getChatPages()
  const separator = $derived(block.message ? pages?.separators.get(block.message.id) : undefined)
  // A parallel page's placeholder: where its answer returns once it closes.
  const placeholdersBefore = $derived(block.message ? pages?.placeholders.before.get(block.message.id) ?? [] : [])
  const placeholdersAfter = $derived(block.message && block.message.id === pages?.lastMessageID ? pages.placeholders.end : [])
  const reportPrefix = 'claude-background-agent-result-'
  /**
   * transcriptEntry: a background agent's report is the agent's work, not the parent's reply, so it
   * gets the agent's row, which opens the report. A report whose activity isn't loaded still opens,
   * under a generic name.
   */
  const report = $derived.by((): ConversationActivity | undefined => {
    const message = block.message
    if (message?.role !== 'assistant' || message.phase !== 'subagent_report' || !message.id.startsWith(reportPrefix)) return undefined
    const agentID = message.id.slice(reportPrefix.length)
    const activity = store.activities.find(item => item.childThreadID === agentID || item.id === agentID)
    return activity ? { ...activity, detail: message.text }
      : { id: agentID, title: 'Background agent', detail: message.text, status: 'completed', childThreadID: agentID } as ConversationActivity
  })
  const elapsed = (activity: ConversationActivity) => {
    if (!isActive(activity) || !activity.startedAt) return undefined
    const seconds = Math.max(0, Math.floor((now - Date.parse(activity.startedAt)) / 1000))
    return seconds < 60 ? `${seconds}s` : `${Math.floor(seconds / 60)}m ${seconds % 60}s`
  }
  /** ConversationActivity.statusLabel. */
  const statusLabel = (status: string) => ({ completed: 'Completed', failed: 'Failed', interrupted: 'Interrupted', stopped: 'Stopped',
    inprogress: 'In progress', running: 'In progress' } as Record<string, string>)[status.toLowerCase()] ?? status
</script>

<div class="block">
  {#each block.leadingBoundaries as boundary (boundary.id)}{@render providerBoundary(boundary.provider)}{/each}
  {#if block.disclosure}<Disclosure {store} {now} />{/if}
  {#each placeholdersBefore as bubble (bubble.id)}<ParallelPlaceholder {bubble} />{/each}
  {#if separator && block.message}
    <!-- standaloneChatPageSeparator: rule, title, Recall unless it is the newest page, rule. -->
    <div class="page-separator" data-row-id={`chat-page-separator-${separator.page.id}-${block.message.id}`}>
      <span class="page-rule"></span>
      <span class="page-title" data-testid="chat-page-separator" role="heading" aria-level="3" aria-label={separator.page.title}>{separator.page.title}</span>
      {#if separator.canRecall}
        <button type="button" class="recall" data-testid={`chat-page-recall-${separator.page.id}`} aria-label="Recall this conversation"
          title="Reference this conversation: your next message will recall it for the agent" onclick={() => pages?.recall(separator.page)}>
          <PHIcon name="arrow.uturn.backward" size={8} />Recall
        </button>
      {/if}
      <span class="page-rule"></span>
    </div>
  {/if}
  {#if block.message}
    {#if report}<SubagentRow agent={report} {store} testID={`agent-report-row-${report.childThreadID ?? report.id}`} />
    {:else}<Message {store} message={block.message} {standalone} label={label(block.message.provider, block.message.modelID)} {openImage} />{/if}
  {/if}
  {#if block.turnUsage && block.message}
    <!-- turnTokenUsageRow: the task item's counter button for the whole turn, opening Token Stats for that turn alone. -->
    {@const description = turnTokenDescription(block.turnUsage)}
    {@const turnID = block.message.turnID}
    <div class="turn-tokens-row">
      <button type="button" class="turn-tokens" data-testid={`message-token-usage-${block.message.id}`} aria-label={description}
        {...{ 'aria-description': 'Open Token Stats' }} title={`${description}. Click for Token Stats`}
        onclick={() => openTokenStats({ id: store.taskID, turnID })}>{tokenLine(block.turnUsage)}</button>
    </div>
  {/if}
  {#each block.boundaries as boundary (boundary.id)}{@render providerBoundary(boundary.provider)}{/each}
  {#each block.goals as goal (goal.id)}
    <!-- goalAchievementTimelineRow: a check and the summary, in secondary text. -->
    <div class="goal-achieved" data-testid="goal-achievement-timeline-row" role="group">
      <PHIcon name="checkmark.circle" size={18} color="var(--ph-color-secondary)" />
      <span data-testid="goal-achieved-banner" aria-label={goal.summary}>{goal.summary}</span>
    </div>
  {/each}
  {#if block.omittedCalls > 0 && block.message}
    <span class="omitted" data-testid={`conversation-omitted-tool-calls-${block.message.id}`}>
      {block.omittedCalls === 1 ? "1 earlier tool call isn't shown" : `${block.omittedCalls} earlier tool calls aren't shown`}
    </span>
  {/if}
  {#each block.groups as group (group.id)}<ToolGroup {store} {group} />{/each}
  {#each placeholdersAfter as bubble (bubble.id)}<ParallelPlaceholder {bubble} />{/each}
  {#each block.compactions as compaction (compaction.id)}{@render compactionRow(compaction)}{/each}
  {#each block.subagents as agent (agent.id)}<SubagentRow {agent} {store} />{/each}
  {#if block.end}
    {#each block.end.recalls as recall (recall.id)}<ChatPageRecallRow activity={recall} />{/each}
    {#if block.end.disclosure}<Disclosure {store} {now} />{/if}
    {#if block.end.running}<ActivityRow {store} activity={block.end.running} compact {now} />{/if}
    {#each block.end.subagents as agent (agent.id)}<SubagentRow {agent} {store} />{/each}
    {#each block.end.compactions as compaction (compaction.id)}{@render compactionRow(compaction)}{/each}
    {#if block.end.thinking}
      <span class="thinking" data-testid="codex-activity-thinking" role="status" aria-label="Thinking…"><span class="spinner"></span>Thinking…</span>
    {/if}
  {/if}
</div>

{#snippet providerBoundary(provider: string)}
  <div class="boundary" data-testid={`provider-boundary-${provider}`} role="separator" aria-label={`Conversation switched to ${providers[provider] ?? provider}`}>
    <span class="rule"></span><span class="boundary-text">Conversation switched to {providers[provider] ?? provider}</span><span class="rule"></span>
  </div>
{/snippet}

{#snippet compactionRow(activity: ConversationActivity)}
  {@const active = isActive(activity)}
  {@const time = elapsed(activity)}
  <div class="compaction" data-testid={`context-compaction-row-${activity.id}`} role="group"
    aria-label={[activity.title, statusLabel(activity.status), activity.detail].join(', ')} data-accessibility-value={statusLabel(activity.status)}>
    <PHIcon name="arrow.triangle.2.circlepath" size={12} color="var(--ph-color-secondary)" />
    <div class="compaction-body">
      <div class="compaction-line">
        <span class="compaction-title">{active ? 'Compacting context…' : activity.title}</span>
        {#if time}<span class="compaction-elapsed" data-testid={`context-compaction-elapsed-${activity.id}`}>{time}</span>{/if}
      </div>
      {#if active}
        <span class="compaction-note" data-testid={`context-compaction-note-${activity.id}`}>This can take a minute or more. New messages wait until it finishes.</span>
      {:else if activity.detail}
        <span class="compaction-summary" data-testid={`context-compaction-summary-${activity.id}`}>{activity.detail}</span>
      {/if}
    </div>
  </div>
{/snippet}


<style>
  .page-separator { display: flex; align-items: center; gap: 12px; padding: 5px 0; }
  .page-rule { flex: 1 1 0; height: 1px; background: color-mix(in srgb, var(--ph-color-primary) 13%, transparent); }
  .page-title { max-width: 60%; font-size: 11px; font-weight: 600; color: var(--ph-color-secondary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .recall {
    all: unset; display: inline-flex; align-items: center; gap: 4px; padding: 2px 7px; border-radius: 9px; cursor: default;
    font-size: 10px; font-weight: 500; color: var(--ph-color-secondary); background: color-mix(in srgb, var(--ph-color-primary) 6%, transparent);
  }
  .recall:hover { background: color-mix(in srgb, var(--ph-color-primary) 12%, transparent); }
  .recall:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .block { display: flex; flex-direction: column; gap: 16px; }
  .turn-tokens-row { display: flex; }
  /* TokenCounterButton: the hover capsule pads the hit area past the small text and overhangs it, so the row doesn't grow. */
  .turn-tokens {
    all: unset; padding: 2px 4px; margin: -2px -4px; border-radius: 999px; cursor: pointer;
    font: 500 10px var(--ph-font-monospaced); font-variant-numeric: tabular-nums; color: var(--ph-color-secondary);
  }
  .turn-tokens:hover { background: var(--ph-hover-fill); }
  .turn-tokens:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .omitted { font-size: 12px; color: var(--ph-color-secondary); }
  .boundary { display: flex; align-items: center; gap: 10px; padding: 4px 0; }
  .goal-achieved { display: flex; align-items: center; gap: 12px; padding: 4px 0; font-size: 15px; color: var(--ph-color-secondary); }
  .rule { flex: 1 1 auto; height: 1px; background: color-mix(in srgb, var(--ph-color-primary) 12%, transparent); }
  .boundary-text { flex-shrink: 0; font-size: 11px; font-weight: 600; color: var(--ph-color-secondary); white-space: nowrap; }
  .compaction { display: flex; align-items: flex-start; gap: 9px; padding: 5px 0; }
  .compaction-body { display: flex; flex-direction: column; gap: 3px; min-width: 0; }
  .compaction-line { display: flex; gap: 8px; }
  .compaction-title { font-size: 12px; font-weight: 500; color: var(--ph-color-primary); }
  .compaction-elapsed { font-size: 12px; color: var(--ph-color-secondary); }
  .compaction-note, .compaction-summary { font-size: 11px; color: var(--ph-color-secondary); }
  .compaction-summary { display: -webkit-box; -webkit-line-clamp: 4; line-clamp: 4; -webkit-box-orient: vertical; overflow: hidden; }
  .thinking { display: inline-flex; align-items: center; gap: 7px; font-size: 12px; font-weight: 500; color: var(--ph-color-secondary); }
  .spinner { width: 10px; height: 10px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite; }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
</style>
