<!--
  An agent's read-only conversation (subagentConversation), over the task's conversation: Back
  (subagent-back-button) and the agent's title with "Read only" on its header line, then the
  agent's tool calls and messages in history order (calls before every message first, then each
  message followed by the calls after it), in the transcript's 820-point column, while loading
  "Loading agent conversation…", on a failed first read its error, and with nothing yet "No
  conversation content is available yet.". It has no composer: an agent is never written to.
-->
<script lang="ts">
  import type { ConversationActivity, ConversationPage } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import ImageViewer from './ImageViewer.svelte'
  import Message from './Message.svelte'
  import type { TranscriptStore } from './store.svelte'
  import ToolCallRow from './ToolCallRow.svelte'

  let { store, agent }: { store: TranscriptStore; agent: ConversationActivity } = $props()

  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  const label = (provider?: string) => providers[provider ?? store.task?.provider ?? ''] ?? 'Assistant'
  let fullImage = $state<string | undefined>()

  /** subagentToolCalls(after:in:): the agent's calls after the message, or before every message for none. */
  const callsAfter = (history: ConversationPage, messageID: string | undefined) =>
    history.timelineActivities.filter(activity => activity.afterMessageID === messageID)
</script>

<div class="panel" data-testid="subagent-conversation-panel" role="group" aria-label={`${agent.title} conversation`}>
  <div class="header">
    <button type="button" class="back" data-testid="subagent-back-button" title="Return to the parent conversation"
      onclick={() => store.closeSubagent()}><PHIcon name="arrow.left" size={13} /><span>Back</span></button>
    <span class="title">{agent.title}</span>
    <span class="grow"></span>
    <span class="read-only">Read only</span>
  </div>
  <div class="rule"></div>
  {#if store.subagentLoading}
    <div class="loading" role="status"><span class="spinner"></span><span>Loading agent conversation…</span></div>
  {:else if store.subagentError}
    <p class="error">{store.subagentError}</p>
  {:else if store.subagentHistory}
    {@const history = store.subagentHistory}
    <div class="scroll" data-testid="subagent-conversation-scroll-view">
      <div class="column">
        {#each callsAfter(history, undefined) as call (call.id)}<ToolCallRow {store} {call} />{/each}
        {#each history.messages as message (message.id)}
          <Message {store} {message} standalone={false} label={label(message.provider)} openImage={url => { fullImage = url }} />
          {#each callsAfter(history, message.id) as call (call.id)}<ToolCallRow {store} {call} />{/each}
        {/each}
        {#if !history.messages.length && !history.timelineActivities.length}
          <p class="empty">No conversation content is available yet.</p>
        {/if}
      </div>
    </div>
  {/if}
</div>
{#if fullImage}
  <ImageViewer src={fullImage} close={() => { fullImage = undefined }} />
{/if}

<style>
  .panel { position: absolute; inset: 0; z-index: 4; display: flex; flex-direction: column; background: var(--ph-color-window); }
  .header { display: flex; align-items: center; gap: 12px; padding: 14px 20px; }
  .back { display: inline-flex; align-items: center; gap: 10px; border: 0; padding: 0; background: none; font: inherit; font-size: 13px; color: var(--ph-color-primary); cursor: pointer; }
  .title { font-size: 14px; font-weight: 600; color: var(--ph-color-primary); }
  .grow { flex: 1 1 auto; }
  .read-only { font-size: 11px; color: var(--ph-color-secondary); }
  .rule { height: 1px; background: color-mix(in srgb, var(--ph-color-primary) 8%, transparent); }
  .scroll { flex: 1 1 auto; min-height: 0; overflow-y: auto; }
  .column { box-sizing: content-box; max-width: 820px; margin: 0 auto; padding: 24px; display: flex; flex-direction: column; gap: 16px; }
  .loading { flex: 1 1 auto; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 6px; font-size: 13px; color: var(--ph-color-primary); }
  .spinner {
    width: 14px; height: 14px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation: none; } }
  .error, .empty { margin: 0; padding: 24px; font-size: 13px; color: var(--ph-color-secondary); }
  .empty { padding: 20px; }
</style>
