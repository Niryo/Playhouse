<!--
  An agent's timeline row (subagentTimelineRow): its icon, "<name> <started working | finished
  working | …>", its duration and its path · model · reasoning line, and the arrow that opens it.
  Active agents show at the end of the transcript; finished ones in the latest turn's Worked for.
-->
<script lang="ts">
  import type { ConversationActivity } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import { assets } from '../design/assets'
  import type { TranscriptStore } from './store.svelte'

  /** `store` opens the agent's read-only conversation over this one (openSubagent). */
  let { agent, store, testID = `codex-subagent-row-${agent.childThreadID ?? agent.id}` }: { agent: ConversationActivity; store?: TranscriptStore; testID?: string } = $props()
  const open = () => store?.openSubagent(agent)

  /** ConversationActivity.timelineStatus. */
  const timelineStatus = (status: string) => ({ inprogress: 'started working', running: 'started working', completed: 'finished working',
    interrupted: 'was interrupted', stopped: 'was stopped', failed: 'failed' } as Record<string, string>)[status.toLowerCase()] ?? `working · ${status.toLowerCase()}`
  const duration = $derived(agent.durationMs !== undefined ? `Duration · ${agent.durationMs} ms` : undefined)
  const metadata = $derived([agent.agentPath, agent.model, agent.reasoningEffort].filter(Boolean).join(' · '))
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
<div class="subagent" data-testid={testID} role="group" onclick={open}
  aria-label={`${agent.title} ${timelineStatus(agent.status)}`} data-accessibility-value={[agent.detail, duration].filter(Boolean).join('\n')}
  title="Open the read-only conversation for this agent">
  <span class="agent-icon" role="img" aria-label={`${agent.title} agent icon`}><img src={assets.get('SubagentIcon')} alt="" width="20" height="20"></span>
  <div class="agent-body">
    <span class="agent-title">{agent.title} {timelineStatus(agent.status)}</span>
    {#if duration}<span class="agent-duration">{duration}</span>{/if}
    {#if metadata}<span class="agent-meta">{metadata}</span>{/if}
  </div>
  <button type="button" class="agent-chevron" data-testid="subagent-row-chevron" aria-label={`Open ${agent.title}`}
    onclick={event => { event.stopPropagation(); open() }}><PHIcon name="chevron.right" size={11} /></button>
</div>

<style>
  .subagent { display: flex; align-items: flex-start; gap: 10px; }
  .agent-icon { display: inline-flex; width: 20px; height: 20px; padding-top: 5px; }
  .agent-icon img { width: 20px; height: 20px; object-fit: contain; }
  .agent-body { display: flex; flex-direction: column; gap: 3px; flex: 1 1 auto; min-width: 0; padding: 5px 0; }
  .agent-title { font-size: 14px; font-weight: 500; color: var(--ph-color-primary); }
  .agent-duration { font: 500 10px var(--ph-font-monospaced); color: var(--ph-color-secondary); }
  .agent-meta { font-size: 10px; color: var(--ph-color-secondary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .subagent { cursor: pointer; }
  .agent-chevron { border: 0; padding: 0; background: none; cursor: pointer; display: inline-flex; align-items: center; justify-content: center; width: 16px; height: 30px; color: var(--ph-color-secondary); }
</style>
