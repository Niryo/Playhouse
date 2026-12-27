<!--
  One transcript message (ConversationMessageRendering):
  - the user's: a trailing stack 620 wide where the column allows (`maxWidth: 620`, which a native
    frame fills), after a 70-point spacer (40 in the standalone chat): its images, a bubble (input
    fill, radius 10, 1 pt primary 20% stroke, 16 × 11 padding around a text view that adds 4 above and
    5 below, measured against the native capture) of selectable text across the stack,
    and its time below; the stack is the message's element (user-message-<id>), time included;
  - an automatic message Playhouse or the provider's runtime sent: a dashed bubble headed by its
    sender, collapsed to an eight-line preview with Show more / Show less when longer;
  - a reply: the time, the provider and model label, the call's token line and the hover copy
    button over a panel bubble (radius 17, 15 × 11 padding) of 16-point Markdown that colors its
    code and opens its links, 620 wide where the column allows, before a 70-point spacer (none in
    the standalone chat);
  - a reply that asked Codex's asynchronous questions: their card (AsyncQuestionCard) in place of
    the header and bubble, before the same spacer (asyncQuestionBubble).
-->
<script lang="ts">
  import type { ConversationMessage } from '../../api'
  import AtomMarkdown from '../atoms/AtomMarkdown.svelte'
  import AsyncQuestionCard from './AsyncQuestionCard.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import MessageImages from './MessageImages.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { callTokenDescription, tokenLine } from './timeline'

  let { store, message, standalone, label, openImage }: {
    store: TranscriptStore; message: ConversationMessage; standalone: boolean; label: string; openImage: (url: string) => void
  } = $props()

  const automatic = $derived(message.display.automaticSender)
  const text = $derived(message.display.text)
  /** The time above a reply and below a bubble: hour and minute, as the native label formats it. */
  const time = $derived(message.createdAt ? new Date(message.createdAt).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : undefined)
  /** CollapsibleAutomaticMessageText: more than eight lines fold behind Show more; expansion is kept by text. */
  const long = $derived(automatic !== undefined && text.split('\n').length > 8)
  const noticeKey = $derived(`notice:${text}`)
  const expanded = $derived(store.expanded.has(noticeKey))
  const preview = $derived(long && !expanded ? text.split('\n').slice(0, 8).join('\n') + '…' : text)
  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  const responseLabel = $derived(text.length <= 1000 ? text : `Response from ${providers[message.provider ?? ''] ?? 'the agent'}`)
  const node = $derived({ id: 0, type: 'Markdown', props: { text, size: 16, color: 'text', selectable: true, syntaxHighlight: true, opensLinks: true, testID: 'assistant-markdown' } })

  let copied = $state(false)
  let copyTimer: ReturnType<typeof setTimeout> | undefined
  function copy() {
    void (window.playhouse?.copyText(message.text) ?? navigator.clipboard?.writeText(message.text))?.catch(() => {})
    copied = true
    clearTimeout(copyTimer)
    copyTimer = setTimeout(() => { copied = false }, 1500)
  }
</script>

{#if message.role === 'user'}
  <div class="row user-row" style:--spacer="{standalone ? 40 : 70}px">
    <div class="user" data-testid={automatic !== undefined ? `playhouse-message-${message.id}` : `user-message-${message.id}`}
      role="group" aria-label={automatic !== undefined || text ? text : 'Attached image'}>
      <MessageImages {store} {message} reply={false} open={openImage} />
      {#if automatic !== undefined}
        <div class="automatic">
          <span class="sender" data-testid={`playhouse-message-label-${message.id}`}><PHIcon name="gearshape.2" size={10} />{automatic}</span>
          <div class="notice" class:clamped={long && !expanded} data-selectable-region data-testid={long && !expanded ? `automatic-message-preview-${message.id}` : undefined}>{preview}</div>
          {#if long}
            <button type="button" class="more" data-testid={`automatic-message-toggle-${message.id}`}
              aria-label={expanded ? 'Collapse automatic message' : 'Expand automatic message to show all text'}
              data-accessibility-value={expanded ? 'expanded' : 'collapsed'} aria-expanded={expanded}
              onclick={() => store.toggle(noticeKey, !expanded)}>
              {expanded ? 'Show less' : 'Show more'}<PHIcon name={expanded ? 'chevron.up' : 'chevron.down'} size={9} />
            </button>
          {/if}
        </div>
      {:else if text}
        <div class="bubble" data-selectable-region>{text}</div>
      {/if}
      {#if time}<span class="time" data-testid={`message-time-${message.id}`}>{time}</span>{/if}
    </div>
  </div>
{:else if message.asyncQuestions}
  <div class="row reply-row" style:--spacer="{standalone ? 0 : 70}px">
    <div class="reply"><AsyncQuestionCard {store} {message} {label} /></div>
  </div>
{:else}
  <div class="row reply-row" style:--spacer="{standalone ? 0 : 70}px">
    <div class="reply">
      <div class="header">
        {#if time}<span class="time" data-testid={`message-time-${message.id}`}>{time}</span>{/if}
        <span class="provider" data-testid={`assistant-provider-${message.id}`}>{label}</span>
        {#if message.callTokenUsage}
          {@const line = tokenLine(message.callTokenUsage.usage, message.callTokenUsage.calls)}
          <!-- CallTokenUsageLine beside the time: wraps in a narrow column rather than cutting off its numbers. -->
          <span class="tokens" data-testid={`conversation-item-token-usage-${message.id}`} aria-label={line}
            title={callTokenDescription(message.callTokenUsage.usage, message.callTokenUsage.calls)}>{line}</span>
        {/if}
        <button type="button" class="copy" class:shown={copied} data-testid={`assistant-copy-message-${message.id}`} aria-label="Copy message"
          title="Copy message" data-accessibility-value={copied ? 'Copied' : undefined} onclick={copy}>
          <PHIcon name={copied ? 'checkmark' : 'doc.on.doc'} size={11} />
        </button>
      </div>
      <MessageImages {store} {message} reply={true} open={openImage} />
      {#if text.trim()}
        <div class="answer" data-testid={`assistant-message-${message.id}`} role="group" aria-label={responseLabel}>
          <AtomMarkdown {node} />
        </div>
      {/if}
    </div>
  </div>
{/if}

<style>
  .row { display: flex; align-items: flex-start; }
  .user-row { justify-content: flex-end; padding-left: var(--spacer); }
  .reply-row { justify-content: flex-start; padding-right: var(--spacer); }
  .user { display: flex; flex-direction: column; align-items: flex-end; gap: 8px; width: 100%; max-width: 620px; min-width: 0; }
  .bubble, .automatic { align-self: stretch; }
  .bubble {
    box-sizing: border-box; padding: 15px 16px 16px; border-radius: 10px; background: var(--ph-color-input);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 20%, transparent);
    color: var(--ph-color-primary); font-size: 16px; line-height: 1.32; white-space: pre-wrap; overflow-wrap: anywhere;
    user-select: text; -webkit-user-select: text; cursor: text;
  }
  .automatic {
    display: flex; flex-direction: column; gap: 6px; box-sizing: border-box; padding: 11px 16px; border-radius: 10px;
    background: color-mix(in srgb, var(--ph-color-primary) 4%, transparent);
    border: 1px dashed color-mix(in srgb, var(--ph-color-primary) 18%, transparent);
  }
  .sender { display: inline-flex; align-items: center; gap: 5px; font-size: 10px; font-weight: 500; color: var(--ph-color-secondary); }
  .notice {
    font-size: 16px; line-height: calc(1.2em + 4px); color: var(--ph-color-secondary); white-space: pre-wrap; overflow-wrap: anywhere;
    padding: 5px 0; user-select: text; -webkit-user-select: text; cursor: text;
  }
  .notice.clamped { display: -webkit-box; -webkit-line-clamp: 8; line-clamp: 8; -webkit-box-orient: vertical; overflow: hidden; }
  .more {
    all: unset; display: inline-flex; align-items: center; gap: 4px; align-self: flex-start; font-size: 11px; font-weight: 500;
    color: var(--ph-color-secondary); cursor: pointer;
  }
  .more:focus-visible, .copy:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .time { font-size: 10px; color: var(--ph-color-tertiary); }
  .reply { display: flex; flex-direction: column; gap: 6px; width: 100%; max-width: 620px; min-width: 0; }
  /* The time, provider and call line share their first text baseline, so a call line that wraps in
     a narrow column keeps its first row on the time's line (firstTextBaseline). */
  .header { display: flex; align-items: baseline; gap: 6px; }
  .header .copy { align-self: center; }
  /* Only the call line wraps: the time and the provider keep their one line in a narrow column. */
  .header .time, .provider { flex-shrink: 0; white-space: nowrap; }
  .provider { font-size: 11px; font-weight: 600; color: var(--ph-color-secondary); }
  .tokens { min-width: 0; font: 500 10px var(--ph-font-monospaced); font-variant-numeric: tabular-nums; color: var(--ph-color-secondary); overflow-wrap: anywhere; }
  .copy {
    all: unset; display: inline-flex; align-items: center; justify-content: center; width: 18px; height: 16px;
    color: var(--ph-color-secondary); cursor: pointer; opacity: 0;
  }
  .reply:hover .copy, .copy.shown, .copy:focus-visible { opacity: 1; }
  .answer { box-sizing: border-box; padding: 11px 15px; border-radius: 17px; background: var(--ph-color-panel); min-width: 0; }
</style>
