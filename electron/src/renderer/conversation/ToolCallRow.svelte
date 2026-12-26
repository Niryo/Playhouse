<!--
  One tool call in the timeline (ToolCallTimelineRow): a status dot (green completed, red failed,
  orange interrupted or stopped, accent otherwise), the tool's name (an MCP call's title) and a
  one-line summary; a collapsed shell call shows its command's first line on that same line
  instead (ending in an ellipsis when more lines follow) and hides its summary and blocks. The
  chevron shows the summary and the IN and OUT blocks in full (offered for a shell call, or when a
  block is over 240 characters or 3 lines); collapsed, a non-shell call shows them cut to three
  lines. Expansion is kept in the store. A note the provider's runtime added about the result
  (Claude Code shrinking a returned image) is a caption under the name, as
  ClaudeImageResizeNote.caption words it, with the note itself as its tooltip.
-->
<script lang="ts">
  import type { ConversationActivity } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { callTokenDescription, resultNoteCaption, tokenLine } from './timeline'

  let { store, call }: { store: TranscriptStore; call: ConversationActivity } = $props()

  const mcp = $derived(call.toolKind === 'mcp' || call.toolKind === 'mcpToolCall' || call.server !== undefined)
  const name = $derived(mcp ? call.title : call.tool || call.title)
  const output = $derived(call.output?.trim() ? call.output.trim() : undefined)
  /** Both providers name their shell tool Bash, so Claude and Codex commands collapse alike. */
  const shell = $derived(!mcp && call.tool === 'Bash' && (call.input !== undefined || output !== undefined))
  const summary = $derived(call.summary || (call.input !== undefined ? undefined : call.detail.split('\n').find(line => line.trim())))
  /** The command's first non-empty line, ending in an ellipsis when more lines follow. */
  const command = $derived.by(() => {
    const lines = (call.input ?? '').split('\n').map(line => line.trim()).filter(Boolean)
    if (!lines.length) return undefined
    return lines.length > 1 ? `${lines[0]} …` : lines[0]
  })
  const big = (text: string | undefined) => !!text && (text.length > 240 || text.split('\n').length > 3)
  const expandable = $derived(shell || big(call.input) || big(output))
  const key = $derived(`call:${call.id}`)
  const expanded = $derived(store.expanded.has(key))
  const showsDetails = $derived(!shell || expanded)
  const showBlocks = $derived((call.input !== undefined || output !== undefined) && showsDetails)
  const dot = $derived(call.status === 'completed' ? 'var(--ph-color-green)' : call.status === 'failed' ? 'var(--ph-color-red)'
    : ['interrupted', 'stopped'].includes(call.status) ? 'var(--ph-color-orange)' : 'var(--ph-color-accent)')
  const note = $derived(resultNoteCaption(call.resultNote))
  const statusLabel = $derived(({ completed: 'Completed', failed: 'Failed', interrupted: 'Interrupted', stopped: 'Stopped', inprogress: 'In progress', running: 'In progress' } as Record<string, string>)[call.status.toLowerCase()] ?? call.status)
</script>

<div class="call" data-testid={`conversation-tool-call-${call.id}`} role="group" aria-label={`${name} ${statusLabel}`}>
  <span class="dot" style:background={dot}></span>
  <div class="body">
    <div class="line">
      <span class="name" data-testid={`conversation-tool-call-name-${call.id}`}>{name}</span>
      {#if !showsDetails && command}
        <span class="command" data-testid={`conversation-tool-call-command-${call.id}`}>{command}</span>
      {:else if summary}
        <span class="summary" data-testid={`conversation-tool-call-summary-${call.id}`}>{summary}</span>
      {/if}
      <span class="grow"></span>
      {#if expandable}
        <button type="button" class="toggle" data-testid={`conversation-tool-call-toggle-${call.id}`} aria-expanded={expanded}
          aria-label={expanded ? 'Show less' : 'Show full input and output'} title={expanded ? 'Show less' : 'Show full input and output'}
          onclick={() => store.toggle(key, !expanded)}>
          <PHIcon name={expanded ? 'chevron.up' : 'chevron.down'} size={11} />
        </button>
      {/if}
    </div>
    {#if note}
      <span class="note" data-testid={`conversation-tool-call-note-${call.id}`} title={note.text}>{note.caption}</span>
    {/if}
    {#if showBlocks}
      <div class="blocks">
        {#if call.input !== undefined}
          <div class="block"><span class="label">IN</span>
            <span class="text" class:clamped={!expanded} data-testid={`conversation-tool-call-input-${call.id}`} data-selectable-region>{call.input}</span></div>
        {/if}
        {#if call.input !== undefined && output}<div class="divider"></div>{/if}
        {#if output}
          <div class="block"><span class="label">OUT</span>
            <span class="text" class:clamped={!expanded} data-testid={`conversation-tool-call-output-${call.id}`} data-selectable-region>{output}</span></div>
        {/if}
      </div>
    {/if}
    {#if call.callTokenUsage && (!expandable || expanded)}
      {@const line = tokenLine(call.callTokenUsage.usage, call.callTokenUsage.calls)}
      <span class="tokens" data-testid={`conversation-item-token-usage-${call.id}`} aria-label={line}
        title={callTokenDescription(call.callTokenUsage.usage, call.callTokenUsage.calls)}>{line}</span>
    {/if}
  </div>
</div>

<style>
  .call { display: flex; align-items: flex-start; gap: 10px; padding: 2px 0; min-width: 0; }
  .dot { flex-shrink: 0; width: 7px; height: 7px; border-radius: 4px; margin-top: 6px; }
  .body { display: flex; flex-direction: column; gap: 8px; flex: 1 1 auto; min-width: 0; }
  .line { display: flex; align-items: baseline; gap: 8px; min-width: 0; }
  .name { flex-shrink: 0; font-size: 14px; font-weight: 600; color: var(--ph-color-text); }
  .summary { min-width: 0; font-size: 14px; color: var(--ph-color-secondary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .grow { flex: 1 1 auto; }
  .toggle {
    all: unset; flex-shrink: 0; display: inline-flex; align-items: center; justify-content: center; width: 20px; height: 20px;
    color: var(--ph-color-secondary); cursor: pointer; font-weight: 600;
  }
  .toggle:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .command { min-width: 0; font: 12px var(--ph-font-monospaced); color: var(--ph-color-secondary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .toggle { align-self: center; }
  .blocks {
    display: flex; flex-direction: column; border-radius: 8px; background: var(--ph-color-input);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 8%, transparent);
  }
  .block { display: flex; gap: 12px; padding: 8px 12px; min-width: 0; }
  .label { flex-shrink: 0; width: 30px; font: 500 11px var(--ph-font-monospaced); color: var(--ph-color-secondary); line-height: 16px; }
  .text {
    min-width: 0; font: 12px var(--ph-font-monospaced); line-height: 16px; color: var(--ph-color-text); white-space: pre-wrap; overflow-wrap: anywhere;
    user-select: text; -webkit-user-select: text; cursor: text;
  }
  .text.clamped { display: -webkit-box; -webkit-line-clamp: 3; line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
  .divider { height: 1px; background: color-mix(in srgb, var(--ph-color-separator) 35%, transparent); }
  .note { font-size: 11px; color: var(--ph-color-secondary); overflow-wrap: anywhere; }
  .tokens { font: 500 10px var(--ph-font-monospaced); font-variant-numeric: tabular-nums; color: var(--ph-color-secondary);
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
</style>
