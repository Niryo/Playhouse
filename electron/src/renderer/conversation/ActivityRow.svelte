<!--
  An activity in the latest turn's details and the running process (activityRow): a panel card
  (radius 8, padding 9) with its status icon (green check, orange pause, accent gears).
  - In the details a row is one line until the reader expands it: the title (a long one previewed
    to its first line, cut to 160 characters), its elapsed time while it runs, the expand control
    and its status. Expanded, it shows the whole title, its detail in four monospaced lines and its
    duration ("Duration · N ms", "Running · N ms", or "Duration unavailable") with, beside it, its model call's token line. A note the provider's
    runtime added about the result (Claude Code shrinking an image) is a caption under the first line.
  - The running process (compact) is one line with no expand control: the title's preview, its
    detail cut to one line, its status and its running time.
  The row's accessible name keeps the whole title, and its value the detail and duration.
-->
<script lang="ts">
  import type { ConversationActivity } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { callTokenDescription, isActive, resultNoteCaption, tokenLine } from './timeline'

  let { store, activity, compact = false, now }: { store: TranscriptStore; activity: ConversationActivity; compact?: boolean; now: number } = $props()

  const limit = 160
  /** ConversationActivity.titlePreview: the first line cut to 160 characters, or undefined when the title fits. */
  const preview = $derived.by(() => {
    const head = activity.title.slice(0, limit + 1)
    const firstLine = head.split(/\r\n|\r|\n/)[0]
    if (firstLine.length <= limit && firstLine.length === activity.title.length) return undefined
    return firstLine.slice(0, limit).trim() + '…'
  })
  const key = $derived(`activity:${activity.id}`)
  const expanded = $derived(!compact && store.expanded.has(key))
  const note = $derived(resultNoteCaption(activity.resultNote))
  const icon = $derived(activity.status === 'completed' ? ['checkmark.circle.fill', 'var(--ph-color-green)']
    : ['interrupted', 'stopped'].includes(activity.status) ? ['pause.circle.fill', 'var(--ph-color-orange)'] : ['gearshape.2.fill', 'var(--ph-color-accent)'])
  const status = $derived(({ completed: 'Completed', failed: 'Failed', interrupted: 'Interrupted', stopped: 'Stopped', inprogress: 'In progress', running: 'In progress' } as Record<string, string>)[activity.status.toLowerCase()] ?? activity.status)
  const running = $derived(isActive(activity) && !!activity.startedAt)
  /** ConversationActivity.durationLabel. */
  const duration = $derived.by(() => {
    if (activity.durationMs !== undefined) return `Duration · ${activity.durationMs} ms`
    // The transcript's clock ticks each second; a row that starts between ticks reads the time itself.
    if (running) return `Running · ${Math.max(0, Math.round(Math.max(now, Date.now()) - Date.parse(activity.startedAt!)))} ms`
    return undefined
  })
  const detail = $derived(activity.detail?.trim() ? activity.detail : '')
  const value = $derived([detail, duration].filter(Boolean).join('\n'))
</script>

{#if compact}
  <div class="activity compact" data-testid={`codex-activity-row-${activity.id}`} role="group" aria-label={`${activity.title}, ${status}`}
    data-accessibility-value={value}>
    <PHIcon name={icon[0]} size={12} color={icon[1]} />
    <span class="title one-line" data-testid={`codex-activity-title-${activity.id}`} data-selectable-region>{preview ?? activity.title}</span>
    {#if detail}<span class="detail one-line grow" data-testid={`codex-activity-detail-${activity.id}`}>{detail}</span>{:else}<span class="grow"></span>{/if}
    <span class="status">{status}</span>
    {#if running && duration}<span class="duration" data-testid={`codex-activity-duration-${activity.id}`}>{duration}</span>{/if}
  </div>
{:else}
  <div class="activity" data-testid={`codex-activity-row-${activity.id}`} role="group" aria-label={`${activity.title}, ${status}`} data-accessibility-value={value}>
    <div class="line">
      <PHIcon name={icon[0]} size={12} color={icon[1]} />
      {#if !expanded || !preview}
        <span class="title" class:one-line={!expanded} data-testid={`codex-activity-title-${activity.id}`} data-selectable-region>{preview ?? activity.title}</span>
      {:else}
        <span class="grow"></span>
      {/if}
      {#if !expanded && running && duration}<span class="duration" data-testid={`codex-activity-duration-${activity.id}`}>{duration}</span>{/if}
      <button type="button" class="toggle" data-testid={`codex-activity-toggle-${activity.id}`} aria-expanded={expanded}
        aria-label={expanded ? 'Collapse activity' : 'Expand activity to show all text'}
        data-accessibility-value={expanded ? 'expanded' : 'collapsed'}
        title={expanded ? 'Show only the first line of this activity' : "Show this activity's whole title and details"}
        onclick={() => store.toggle(key, !expanded)}>
        <PHIcon name={expanded ? 'chevron.up' : 'chevron.down'} size={10} />
      </button>
      <span class="status">{status}</span>
    </div>
    {#if note}<span class="note" data-testid={`codex-activity-note-${activity.id}`} title={note.text}>{note.caption}</span>{/if}
    {#if expanded}
      {#if preview}<span class="title full" data-testid={`codex-activity-title-${activity.id}`} data-selectable-region>{activity.title}</span>{/if}
      {#if detail}<span class="detail" data-testid={`codex-activity-detail-${activity.id}`} data-selectable-region>{detail}</span>{/if}
      <div class="meta">
        {#if duration}<span class="duration" data-testid={`codex-activity-duration-${activity.id}`}>{duration}</span>
        {:else}<span class="duration unavailable" data-testid={`codex-activity-duration-${activity.id}`}>Duration unavailable</span>{/if}
        {#if activity.callTokenUsage}
          <!-- CallTokenUsageLine: what the model call that produced this row cost, beside its duration. -->
          {@const line = tokenLine(activity.callTokenUsage.usage, activity.callTokenUsage.calls)}
          <span class="tokens" data-testid={`conversation-item-token-usage-${activity.id}`} aria-label={line}
            title={callTokenDescription(activity.callTokenUsage.usage, activity.callTokenUsage.calls)}>{line}</span>
        {/if}
      </div>
    {/if}
  </div>
{/if}

<style>
  .activity { display: flex; flex-direction: column; align-items: stretch; gap: 3px; padding: 9px; border-radius: 8px; background: var(--ph-color-panel); min-width: 0; }
  .activity.compact { flex-direction: row; align-items: center; gap: 7px; }
  .compact .detail { flex-basis: 0; }
  .compact .title { flex-grow: 0; }
  .line { display: flex; align-items: center; gap: 7px; min-width: 0; }
  .grow { flex: 1 1 auto; min-width: 0; }
  .title { flex: 1 1 auto; min-width: 0; font-size: 11px; font-weight: 500; color: var(--ph-color-primary); white-space: pre-wrap; overflow-wrap: anywhere;
    user-select: text; -webkit-user-select: text; cursor: text; }
  .one-line { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .title.full { flex: none; }
  .toggle { all: unset; flex-shrink: 0; display: inline-flex; align-items: center; justify-content: center; width: 18px; height: 18px;
    color: var(--ph-color-secondary); cursor: pointer; }
  .toggle:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .detail { font: 10px var(--ph-font-monospaced); color: var(--ph-color-secondary); white-space: pre-wrap; overflow-wrap: anywhere;
    display: -webkit-box; -webkit-line-clamp: 4; line-clamp: 4; -webkit-box-orient: vertical; overflow: hidden; }
  .detail.one-line { display: block; white-space: nowrap; }
  .meta { display: flex; align-items: baseline; gap: 8px; min-width: 0; }
  .tokens { flex: 1 1 auto; min-width: 0; font: 500 10px var(--ph-font-monospaced); font-variant-numeric: tabular-nums; color: var(--ph-color-secondary);
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .note { font-size: 11px; color: var(--ph-color-secondary); overflow-wrap: anywhere; }
  .status { flex-shrink: 0; font-size: 10px; font-weight: 500; color: var(--ph-color-secondary); }
  .duration { flex-shrink: 0; font: 500 10px var(--ph-font-monospaced); color: var(--ph-color-secondary); }
  .duration.unavailable { font-family: var(--ph-font-system); font-weight: 400; color: var(--ph-color-tertiary); }
</style>
