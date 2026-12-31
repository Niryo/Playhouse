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
  import { mentionParts, sentHandles } from './mentions'
  import type { ConversationMessage } from '../../api'
  import AtomMarkdown from '../atoms/AtomMarkdown.svelte'
  import AsyncQuestionCard from './AsyncQuestionCard.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import MessageImages from './MessageImages.svelte'
  import type { TranscriptStore } from './store.svelte'
  import { callTokenDescription, tokenLine } from './timeline'
  import { tick } from 'svelte'
  import { getComments } from './commentState.svelte'
  import { rangeContainsPoint, sameSource } from './comments'
  import { paint, type Painted } from './textHighlights'

  let { store, message, standalone, label, openImage }: {
    store: TranscriptStore; message: ConversationMessage; standalone: boolean; label: string; openImage: (url: string) => void
  } = $props()

  const automatic = $derived(message.display.automaticSender)
  const text = $derived(message.display.text)
  /** The time above a reply and below a bubble: hour and minute, as the native label formats it. */
  const time = $derived(message.createdAt ? new Date(message.createdAt).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : undefined)
  /** CollapsibleAutomaticMessageText: more than eight lines fold behind Show more; expansion is kept by text. */
  let measurement = $state<HTMLElement>()
  let long = $state(false)
  $effect(() => {
    const element = measurement
    if (!element) return
    const observer = new ResizeObserver(([entry]) => {
      long = entry.contentRect.height > parseFloat(getComputedStyle(element).lineHeight) * 8 + 1
    })
    observer.observe(element)
    return () => observer.disconnect()
  })
  const noticeKey = $derived(`notice:${text}`)
  const expanded = $derived(store.expanded.has(noticeKey))
  const preview = $derived(long && !expanded ? text.split('\n').slice(0, 8).join('\n') + '…' : text)
  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  const responseLabel = $derived(text.length <= 1000 ? text : `Response from ${providers[message.provider ?? ''] ?? 'the agent'}`)
  const node = $derived({ id: 0, type: 'Markdown', props: { text, size: 16, color: 'text', selectable: true, syntaxHighlight: true, opensLinks: true, testID: 'assistant-markdown' } })

  // Commented and side-chatted text, colored once the text renders and again whenever either changes.
  const comments = getComments()
  let textElement: HTMLElement | undefined = $state()
  let painted: Painted[] = []
  let commentRanges = $state(0)
  let chatRanges = $state(0)
  const sources = $derived(comments?.sourcesOf(message.id))
  const references = $derived(message.role === 'assistant' ? comments?.references(message.id) ?? [] : [])
  $effect(() => {
    const element = textElement, current = sources
    void text
    if (!element || !current) return
    let clear: (() => void) | undefined
    let live = true
    void tick().then(() => {
      if (!live) return
      const result = paint(element, current)
      painted = result.painted
      clear = result.clear
      commentRanges = painted.filter(entry => entry.kind === 'comment').length
      chatRanges = painted.length - commentRanges
    })
    return () => { live = false; clear?.(); painted = [] }
  })
  // A reply's comment labels name the comments its turn was sent with; resolved ones show them on hover.
  $effect(() => {
    const element = textElement, count = references.length
    void text
    if (!element) return
    void tick().then(() => {
      for (const label of element.querySelectorAll<HTMLElement>('.ph-annotation')) {
        const resolved = Number(label.dataset.annotationIndex) < count
        label.toggleAttribute('data-resolved', resolved)
        label.dataset.testid = resolved ? 'response-comment-label' : ''
      }
    })
  })
  let hover = $state<{ index: number; left: number; bottom: number } | undefined>()
  let hoverTimer: ReturnType<typeof setTimeout> | undefined
  function labelHovered(event: MouseEvent) {
    const label = (event.target as Element | null)?.closest?.('.ph-annotation[data-resolved]') as HTMLElement | null
    clearTimeout(hoverTimer)
    if (!label) { hover = undefined; return }
    if (hover && hover.index === Number(label.dataset.annotationIndex)) return
    // The card shows after the pointer rests on the label (200 ms), above it and centred on it as
    // the native popover is, kept inside the window.
    hoverTimer = setTimeout(() => {
      if (!textElement || !label.isConnected) return
      const box = label.getBoundingClientRect(), frame = textElement.getBoundingClientRect()
      const centred = box.left + box.width / 2 - 160
      const left = Math.max(8, Math.min(centred, window.innerWidth - 328)) - frame.left
      hover = { index: Number(label.dataset.annotationIndex), left, bottom: frame.bottom - box.top + 2 }
    }, 200)
  }

  /**
   * A single click on commented or side-chatted text, with nothing selected after it, reopens what
   * the text holds (reopenHighlight); a double click still selects a word.
   */
  function clicked(event: MouseEvent) {
    if (!comments || event.detail !== 1 || event.button !== 0) return
    // The click that ends a drag selecting text reopens nothing: the pill shows for the selection.
    if (window.getSelection()?.isCollapsed === false) return
    const { clientX: x, clientY: y } = event
    // Only reopen highlights that already existed at the time of the click.
    const entry = painted.find(item => rangeContainsPoint(item.range, x, y))
    if (!entry) return
    const opened = comments.selection
    setTimeout(() => {
      // Something opened in the meantime (the pill's choice, another click), or a word got selected.
      if (comments.selection !== opened || window.getSelection()?.isCollapsed === false) return
      const comment = comments.all.filter(item => sameSource(item, entry.source)).at(-1)
      const chat = comments.sideChatOn(entry.source)
      // A side chat still waiting for its first answer reopens on its run.
      const run = chat ? undefined : comments.pendingRunOn(entry.source)
      if (!comment && !chat && !run) return
      const selection = {
        source: entry.source, text: comment?.text ?? chat?.selectedText ?? run?.selectedText ?? entry.range.toString(), range: entry.range.cloneRange(),
        raise: message.role === 'user' ? 16 : 0, sideChatID: chat?.id, runKey: run?.key
      }
      comments.open(selection, comment && (chat || run) ? undefined : comment ? 'comment' : 'sideChat')
    }, 250)
  }

  /** The Copy message button exists only while the pointer is over the reply (or it holds focus or its confirmation). */
  let hovered = $state(false)
  let focused = $state(false)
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
        <span class="sender" data-testid={`playhouse-message-label-${message.id}`}><PHIcon name="gearshape.2" size={10} />{automatic}</span>
        <div class="automatic">
          <div class="measure" aria-hidden="true"><div class="notice" bind:this={measurement}>{text}</div></div>
          <div class="notice" class:clamped={long && !expanded} data-selectable-region data-testid={long && !expanded ? `automatic-message-preview-${message.id}` : undefined}>{preview}</div>
          {#if long}
            <button type="button" class="more" data-testid={`automatic-message-toggle-${message.id}`}
              aria-label={expanded ? 'Collapse automatic message' : 'Expand automatic message to show all text'}
              data-accessibility-value={expanded ? 'expanded' : 'collapsed'} aria-expanded={expanded}
              onclick={() => store.toggle(noticeKey, !expanded)}>
              <PHIcon name={expanded ? 'chevron.up' : 'chevron.down'} size={9} />{expanded ? 'Show less' : 'Show more'}
            </button>
          {/if}
        </div>
      {:else if text}
        <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
        <div class="bubble" data-selectable-region bind:this={textElement} data-comment-message={message.id} data-comment-role="user"
          data-md-block="0" data-comment-ranges={commentRanges} data-side-chat-ranges={chatRanges} onclick={clicked}>{#each mentionParts(text, sentHandles(message.text)) as part, i}{#if i % 2}<span class="mention" style="color:var(--ph-color-accent)">{part}</span>{:else}{part}{/if}{/each}</div>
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
    <div class="reply" role="presentation" onmouseenter={() => { hovered = true }} onmouseleave={() => { hovered = false }}>
      <div class="header">
        {#if time}<span class="time" data-testid={`message-time-${message.id}`}>{time}</span>{/if}
        <span class="provider" data-testid={`assistant-provider-${message.id}`}>{label}</span>
        {#if message.callTokenUsage}
          {@const line = tokenLine(message.callTokenUsage.usage, message.callTokenUsage.calls)}
          <!-- CallTokenUsageLine beside the time: wraps in a narrow column rather than cutting off its numbers. -->
          <span class="tokens" data-testid={`conversation-item-token-usage-${message.id}`} aria-label={line}
            title={callTokenDescription(message.callTokenUsage.usage, message.callTokenUsage.calls)}>{line}</span>
        {/if}
        {#if hovered || focused || copied}
          <button type="button" class="copy" data-testid={`assistant-copy-message-${message.id}`} aria-label="Copy message"
            title="Copy message" data-accessibility-value={copied ? 'Copied' : undefined} onclick={copy}
            onfocus={() => { focused = true }} onblur={() => { focused = false }}>
            <PHIcon name={copied ? 'checkmark' : 'doc.on.doc'} size={11} />
          </button>
        {:else}
          <span class="copy" aria-hidden="true"></span>
        {/if}
      </div>
      <MessageImages {store} {message} reply={true} open={openImage} />
      {#if text.trim()}
        <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions, a11y_mouse_events_have_key_events -->
        <div class="answer" data-testid={`assistant-message-${message.id}`} role="group" aria-label={responseLabel}
          bind:this={textElement} data-comment-message={message.id} data-comment-role="assistant"
          data-comment-ranges={commentRanges} data-side-chat-ranges={chatRanges} onclick={clicked}
          onmouseover={labelHovered} onmouseleave={() => { clearTimeout(hoverTimer); hover = undefined }}>
          <AtomMarkdown {node} />
          {#if hover && references[hover.index]}
            {@const reference = references[hover.index]}
            <!-- ResponseCommentHoverCard: the highlighted text and the comment the answer responds to. -->
            <div class="hover-card" data-testid="response-comment-hover-card" role="note"
              aria-label={`Highlighted text: ${reference.text}. Comment: ${reference.comment}`}
              style:left="{hover.left}px" style:bottom="{hover.bottom}px">
              <span class="caption">Highlighted text</span>
              <span class="value" data-testid="response-comment-highlighted-text">{reference.text}</span>
              <span class="caption">Comment</span>
              <span class="value" data-testid="response-comment-content">{reference.comment}</span>
            </div>
          {/if}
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
  .measure { position: absolute; inset: 0 16px; overflow: clip; visibility: hidden; pointer-events: none; }
  .automatic {
    position: relative;    display: flex; flex-direction: column; gap: 6px; box-sizing: border-box; padding: 11px 16px; border-radius: 10px;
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
  .time { line-height: normal; font-size: 10px; color: var(--ph-color-tertiary); }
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
    color: var(--ph-color-secondary); cursor: pointer;
  }
  .hover-card {
    position: absolute; z-index: 5; box-sizing: border-box; width: 320px; padding: 12px; display: flex; flex-direction: column; gap: 2px;
    border-radius: 12px; background: var(--ph-color-window); box-shadow: 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 10%, transparent), 0 4px 14px rgb(0 0 0 / 0.22);
    animation: card-in 0.12s ease-out; pointer-events: none;
  }
  .hover-card .caption { font-size: 10px; font-weight: 600; color: var(--ph-color-secondary); }
  .hover-card .caption + .value + .caption { margin-top: 6px; }
  .hover-card .value { font-size: 12px; color: var(--ph-color-primary); display: -webkit-box; -webkit-line-clamp: 3; line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
  @keyframes card-in { from { opacity: 0; } }
  @media (prefers-reduced-motion: reduce) { .hover-card { animation: none; } }
  .answer { position: relative; box-sizing: border-box; padding: 11px 15px; border-radius: 17px; background: var(--ph-color-panel); min-width: 0; }
  :global(html[data-platform="darwin"]) .bubble { padding-top: 16px; }
</style>
