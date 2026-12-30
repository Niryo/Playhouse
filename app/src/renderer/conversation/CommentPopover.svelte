<!--
  CommentPopover: the comment on the selected text. A new comment's field reads "Add an optional
  comment…" and Return or the arrow adds it (an empty one too). The last unsent comment on exactly
  this text opens prefilled to edit: Save comment stays disabled until the text changes, emptied
  it deletes, and the trash discards it. A sent comment on the text shows read-only above the
  field, which can still add a new one. Escape closes it unchanged.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import type { CommentState, OpenSelection } from './commentState.svelte'

  let { comments, selection }: { comments: CommentState; selection: OpenSelection } = $props()

  // svelte-ignore state_referenced_locally
  const editable = comments.editable(selection.source)
  // svelte-ignore state_referenced_locally
  const sent = comments.sentOn(selection.source)
  let text = $state(editable?.comment ?? '')
  let field: HTMLInputElement | undefined = $state()
  const unchanged = $derived(!!editable && text === editable.comment)

  onMount(() => field?.focus())

  function submit() {
    if (unchanged) return
    if (editable) void comments.edit(editable.id, text)
    else comments.add(selection, text)
  }
</script>

<div class="popover" data-testid="comment-popover" role="dialog" aria-label="Comment" style:width="{editable ? 395 : 355}px">
  {#if sent && !editable}
    <div class="sent"><PHIcon name="text.bubble" size={12} /><span data-testid="sent-comment-text">{sent.comment}</span></div>
  {/if}
  <div class="field-row">
    <input bind:this={field} bind:value={text} data-testid="comment-input-field" aria-label="Comment"
      placeholder={editable ? 'Empty, saving deletes the comment' : 'Add an optional comment…'}
      onkeydown={event => { if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); submit() } }} />
    {#if editable}
      <button type="button" class="discard" data-testid="discard-comment-button" aria-label="Discard comment" title="Discard comment"
        onclick={() => void comments.edit(editable.id, '')}><PHIcon name="trash" size={12} /></button>
    {/if}
    <button type="button" class="submit" data-testid="add-comment-button" aria-label={editable ? 'Save comment' : 'Add comment'}
      title={editable ? 'Save comment' : 'Add comment'} disabled={unchanged} onclick={submit}>
      <PHIcon name="arrow.up" size={12} color="black" />
    </button>
  </div>
</div>

<style>
  .popover {
    box-sizing: border-box; padding: 5px; display: flex; flex-direction: column; gap: 6px; border-radius: 22px;
    background: var(--ph-color-window); box-shadow: 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 12%, transparent), 0 6px 18px rgb(0 0 0 / 0.25);
  }
  .sent { display: flex; align-items: flex-start; gap: 6px; padding: 4px 10px 0; color: var(--ph-color-secondary); font-size: 12px; }
  .sent span { display: -webkit-box; -webkit-line-clamp: 4; line-clamp: 4; -webkit-box-orient: vertical; overflow: hidden; user-select: text; }
  .field-row {
    display: flex; align-items: center; gap: 8px; padding: 7px 7px 7px 15px; border-radius: 22px; background: var(--ph-color-control);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 8%, transparent);
  }
  input { flex: 1 1 auto; min-width: 0; border: none; outline: none; background: transparent; color: var(--ph-color-primary); font: 13px var(--ph-font-system); }
  input::placeholder { color: var(--ph-color-tertiary); }
  button { all: unset; display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; cursor: default; }
  .discard { width: 28px; height: 28px; border-radius: 14px; color: var(--ph-color-secondary); }
  .discard:hover { background: var(--ph-hover-fill); }
  .submit { width: 32px; height: 32px; border-radius: 16px; background: rgb(255 255 255 / 0.78); font-weight: 600; }
  .submit:disabled { opacity: 0.4; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>
