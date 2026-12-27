<!--
  SideChatBubble: a read-only side conversation about the selected text, forked from the task's
  provider conversation. 480 wide until it has messages, then 660; its transcript grows to 440
  and scrolls past that. The header names it, copies the selection and quotes it beside an orange
  bar; the reader's messages are right-aligned bubbles and the answers Markdown, with Thinking…
  until the reply starts streaming. Return sends (Shift-Return breaks the line) and Escape closes
  it; the answer keeps coming after it closes, and reopening the text shows the whole chat.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import AtomMarkdown from '../atoms/AtomMarkdown.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import type { CommentState, OpenSelection } from './commentState.svelte'

  let { comments, selection }: { comments: CommentState; selection: OpenSelection } = $props()

  // The run this bubble shows: a reopened chat's (its live run if one is answering), else a new one.
  // svelte-ignore state_referenced_locally
  const key = selection.runKey || (selection.sideChatID && Object.values(comments.runs).find(run => run.sideChatID === selection.sideChatID)?.key)
    // svelte-ignore state_referenced_locally
    || selection.sideChatID || `pending-side-chat-${crypto.randomUUID()}`
  const run = $derived(comments.run(key))
  // svelte-ignore state_referenced_locally
  const saved = selection.sideChatID ? comments.sideChats.find(chat => chat.id === selection.sideChatID) : undefined
  const messages = $derived(run?.messages ?? saved?.messages ?? [])
  const selectedText = $derived(run?.selectedText ?? saved?.selectedText ?? selection.text)
  const responding = $derived(run?.responding === true)
  let draft = $state('')
  let copied = $state(false)
  let input: HTMLTextAreaElement | undefined = $state()
  let transcript: HTMLElement | undefined = $state()

  onMount(() => {
    comments.shownChat = key
    input?.focus()
    return () => { if (comments.shownChat === key) comments.closeBubble() }
  })

  $effect(() => {
    // The transcript follows the newest message and the streaming reply.
    void messages.length
    void run?.streaming
    if (transcript) transcript.scrollTop = transcript.scrollHeight
  })

  function send() {
    const text = draft.trim()
    if (!text || responding) return
    draft = ''
    void comments.sendSideChat({ ...selection, sideChatID: run?.sideChatID ?? selection.sideChatID }, key, text)
  }

  function copy() {
    void window.playhouse.copyText(selectedText).catch(() => {})
    copied = true
    setTimeout(() => { copied = false }, 1200)
  }
  const markdown = (text: string) => ({ id: 0, type: 'Markdown', props: { text, size: 14, selectable: true, color: 'text' } })
</script>

<div class="bubble" data-testid="side-chat-bubble" role="dialog" aria-label="Side chat" style:width="{messages.length ? 660 : 480}px">
  <div class="header">
    <span class="title">Side chat</span>
    <button type="button" class="icon" data-testid="side-chat-copy-selection" aria-label="Copy selected text" title="Copy selected text"
      onclick={copy}><PHIcon name={copied ? 'checkmark' : 'doc.on.doc'} size={11} /></button>
  </div>
  <div class="quote"><span class="bar"></span><span class="selected" data-testid="side-chat-selected-text">{selectedText}</span></div>
  {#if messages.length || responding || run?.error}
    <div class="transcript" data-testid="side-chat-transcript" bind:this={transcript}>
      {#each messages as message, index (index)}
        {#if message.isUser}
          <div class="user-row"><div class="user" data-testid={`side-chat-user-message-${index}`}>{message.text}</div></div>
        {:else}
          <div class="assistant" data-testid={`side-chat-assistant-message-${index}`}><AtomMarkdown node={markdown(message.text)} /></div>
        {/if}
      {/each}
      {#if responding && !run?.streaming}
        <span class="responding" data-testid="side-chat-responding" role="status" aria-label="Thinking…"><span class="spinner"></span>Thinking…</span>
      {:else if responding}
        <div class="assistant" data-testid="side-chat-streaming-reply"><AtomMarkdown node={markdown(run?.streaming ?? '')} /></div>
      {/if}
      {#if run?.error}
        <span class="error" data-testid="side-chat-error" role="alert"><PHIcon name="exclamationmark.triangle.fill" size={11} color="var(--ph-color-orange)" />{run.error}</span>
      {/if}
    </div>
  {/if}
  <div class="composer">
    <textarea bind:this={input} bind:value={draft} data-testid="side-chat-input" aria-label="Side chat message" rows="1"
      placeholder="Ask about the selection…"
      onkeydown={event => { if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) { event.preventDefault(); send() } }}></textarea>
    <button type="button" class="send" data-testid="side-chat-send-button" aria-label="Send to side chat" title="Send to side chat"
      data-accessibility-value={run?.sideChatID ?? ''} disabled={responding || !draft.trim()} onclick={send}>
      <PHIcon name="arrow.up" size={11} color="white" />
    </button>
  </div>
</div>

<style>
  .bubble {
    box-sizing: border-box; padding: 14px; display: flex; flex-direction: column; gap: 10px; border-radius: 16px;
    background: var(--ph-color-window); box-shadow: 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 12%, transparent), 0 8px 24px rgb(0 0 0 / 0.28);
    transition: width 0.18s ease-out; font-size: 14px;
  }
  @media (prefers-reduced-motion: reduce) { .bubble { transition: none; } }
  .header { display: flex; align-items: center; gap: 6px; }
  .title { font-size: 13px; font-weight: 600; color: var(--ph-color-secondary); }
  .quote { display: flex; gap: 8px; align-items: stretch; }
  .bar { flex-shrink: 0; width: 3px; border-radius: 1.5px; background: color-mix(in srgb, var(--ph-color-orange) 80%, transparent); }
  .selected { font-size: 13px; color: var(--ph-color-secondary); display: -webkit-box; -webkit-line-clamp: 3; line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
  /* The trailing inset keeps the messages clear of the overlay scroller. */
  .transcript { max-height: 440px; overflow-y: auto; padding-right: 15px; display: flex; flex-direction: column; gap: 10px; }
  .user-row { display: flex; justify-content: flex-end; padding-left: 40px; }
  .user {
    padding: 6px 10px; border-radius: 11px; background: color-mix(in srgb, var(--ph-color-primary) 8%, transparent);
    color: var(--ph-color-primary); white-space: pre-wrap; overflow-wrap: anywhere; user-select: text;
  }
  .responding { display: inline-flex; align-items: center; gap: 6px; font-size: 13px; color: var(--ph-color-secondary); }
  .spinner {
    width: 10px; height: 10px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  .error { display: inline-flex; align-items: center; gap: 6px; font-size: 12px; color: var(--ph-color-secondary); }
  .composer {
    display: flex; align-items: flex-end; gap: 8px; padding: 9px; border-radius: 16px;
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 10%, transparent);
  }
  textarea {
    flex: 1 1 auto; min-width: 0; max-height: 120px; resize: none; border: none; outline: none; padding: 3px 2px; background: transparent;
    color: var(--ph-color-primary); font: 14px var(--ph-font-system); line-height: 20px; field-sizing: content;
  }
  textarea::placeholder { color: var(--ph-color-tertiary); }
  button { all: unset; display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; cursor: default; }
  .icon { width: 22px; height: 22px; border-radius: 6px; color: var(--ph-color-secondary); }
  .icon:hover { background: var(--ph-hover-fill); }
  .send { width: 26px; height: 26px; border-radius: 13px; background: var(--ph-color-accent); font-weight: 700; }
  .send:disabled { opacity: 0.45; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>
