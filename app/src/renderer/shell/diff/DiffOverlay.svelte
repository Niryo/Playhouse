<!--
  The file diff over the conversation (TaskConversationView.fileDiffOverlay): its header names
  the file, its repository and the baseline it is diffed against (since the branch base, or since
  the file was last viewed), what the editor shows and how many changes it highlighted, and READ
  ONLY; under it the side-by-side Monaco diff, which loads on the first diff and is reused after,
  or the file's message when it is binary or not UTF-8. While open it follows the task's changes:
  a newer version of the file replaces the diff, and a file that no longer has a change says so.
  Escape or the close button closes it.
-->
<script lang="ts">
  import { onDestroy, onMount, untrack } from 'svelte'
  import type { ChangeEntry, FileDiff } from '../../../api'
  import PHIcon from '../../design/PHIcon.svelte'
  import { resolvedTheme } from '../../design/theme'
  import { followAppearance } from '../terminal/theme'
  import { baselineLabel, colorName, entryKey, repositoryLabel, symbol } from '../changes/model'
  import { diffEditor, resetDiffEditor } from './monaco'

  let { taskID, entry, revision, close, entryChanged }: {
    taskID: string; entry: ChangeEntry; revision: number; close: () => void
    entryChanged: (entry: ChangeEntry | undefined) => void
  } = $props()

  let diff = $state<FileDiff>()
  let loading = $state(true)
  let diffError = $state<string>()
  let editorError = $state<string>()
  let ready = $state(false)
  let presentation = $state<{ tag: string; reused: boolean; path: string }>()
  let changeCount = $state<number>()
  let editorHost = $state<HTMLDivElement>()
  let dark = $state(resolvedTheme() === 'dark')
  const stopAppearance = followAppearance(value => { dark = value })

  const description = $derived(ready && presentation ? `Editor ${presentation.tag} ${presentation.reused ? 'reused' : 'loaded'}, showing ${presentation.path}` : 'Starting editor')
  const highlight = $derived(changeCount === undefined ? 'Calculating changes…' : changeCount > 0 ? `${changeCount} change${changeCount === 1 ? '' : 's'} highlighted` : 'No text changes')

  // A newer read supersedes an older one, whichever answers first.
  let sequence = 0
  let shownKey = ''
  $effect(() => {
    const current = entry
    const key = entryKey(current)
    if (key === shownKey) return
    shownKey = key
    void read(current, true)
  })

  /** The task's folders changed while the diff is open: re-read the file, or say its change is gone. */
  // svelte-ignore state_referenced_locally
  let seenRevision = revision
  $effect(() => {
    if (revision === seenRevision) return
    seenRevision = revision
    void recheck()
  })

  async function recheck() {
    const current = entry
    const result = await window.playhouse.changes(taskID).catch(() => undefined)
    if (!result?.ok || entry !== current) return
    const fresh = [...result.value.unviewed, ...result.value.viewed].find(candidate => entryKey(candidate) === entryKey(current))
    if (!fresh) {
      diff = undefined
      diffError = 'This file no longer has a Git change.'
      entryChanged(undefined)
      return
    }
    if (fresh.hasViewedSnapshot !== current.hasViewedSnapshot || fresh.status !== current.status) entryChanged(fresh)
    await read(fresh, false)
  }

  async function read(target: ChangeEntry, fresh: boolean) {
    const current = ++sequence
    if (fresh) {
      diff = undefined
      loading = true
      ready = false
      presentation = undefined
      changeCount = undefined
    }
    diffError = undefined
    editorError = undefined
    try {
      // A plain copy: the context bridge can't clone the entry's reactive proxy.
      const result = await window.playhouse.changeDiff(taskID, { repository: target.repository, path: target.path, group: target.group })
      if (current !== sequence) return
      if (result.ok) diff = result.value
      else { diff = undefined; diffError = result.message }
    } catch (error) {
      if (current === sequence) diffError = error instanceof Error ? error.message : String(error)
    }
    if (current === sequence) loading = false
  }

  // Shows the diff in the window's one warm editor once its host is on screen.
  let presentSequence = 0
  $effect(() => {
    const host = editorHost
    const shown = diff
    const theme = dark ? 'vs-dark' : 'vs'
    if (!host || !shown?.isText) return
    // present writes the state it reads, so only the host, diff and theme rerun this effect.
    untrack(() => void present(host, shown, theme))
  })

  async function present(host: HTMLDivElement, shown: FileDiff, theme: 'vs' | 'vs-dark') {
    const current = ++presentSequence
    // The warm editor still shows the file it rendered last, so it stays hidden until this one is applied.
    if (presentation?.path !== shown.path) ready = false
    try {
      const loaded = await diffEditor()
      if (current !== presentSequence || !host.isConnected) return
      if (loaded.editor.element.parentElement !== host) host.replaceChildren(loaded.editor.element)
      loaded.editor.setDiff({ path: shown.path, original: shown.original ?? '', modified: shown.modified ?? '', theme })
      // Like the native view's accessibility value, this reads the text Monaco's models hold, not the request.
      Object.defineProperty(host, 'renderedValue', { configurable: true, value: () => loaded.editor.renderedValue() })
      presentation = { tag: loaded.tag, reused: loaded.reused, path: shown.path }
      ready = true
      changeCount = undefined
      const count = await loaded.editor.lineChangeCount()
      if (current === presentSequence) changeCount = count
    } catch (error) {
      if (current !== presentSequence) return
      ready = false
      editorError = `Monaco couldn't load this diff: ${error instanceof Error ? error.message : String(error)}`
    }
  }

  function reload() {
    editorError = undefined
    resetDiffEditor()
    void read(entry, true)
  }

  function keydown(event: KeyboardEvent) {
    if (event.key !== 'Escape' || event.defaultPrevented) return
    // The shell in the terminal gets its own Escape.
    if ((event.target as Element | null)?.closest?.('[data-testid="task-terminal-panel"]')) return
    event.preventDefault()
    close()
  }
  onMount(() => {
    window.addEventListener('keydown', keydown)
    return () => window.removeEventListener('keydown', keydown)
  })
  onDestroy(() => {
    stopAppearance()
    // The warm editor's element leaves with the overlay; the next diff puts it back.
    editorHost?.replaceChildren()
  })
</script>

<div class="overlay" data-testid="workspace-diff-overlay" role="group" aria-label="File diff">
  <header>
    <button type="button" class="close" data-testid="close-workspace-diff-button" aria-label="Close diff" title="Close diff" onclick={close}>
      <PHIcon name="xmark" size={11} />
    </button>
    <PHIcon name={symbol(entry.status)} size={11} color={`var(--ph-color-${colorName(entry.status)})`} />
    <div class="names">
      <span class="title" data-testid="workspace-diff-title">{entry.path}</span>
      <span class="source" data-testid="workspace-diff-source">{repositoryLabel(entry.repository)} · {baselineLabel(entry)}</span>
    </div>
    <span class="grow"></span>
    {#if diff?.isText}
      <span class="status" data-testid="workspace-diff-editor-status" data-accessibility-value={description}>{ready ? 'Side-by-side' : 'Starting editor'}</span>
      {#if ready}
        <span class="status" class:changed={(changeCount ?? 0) > 0} data-testid="workspace-diff-highlight-status">{highlight}</span>
      {/if}
    {/if}
    <span class="read-only">READ ONLY</span>
  </header>
  <div class="body">
    {#if loading}
      <div class="notice" data-testid="workspace-diff-loading" role="status" aria-label="Loading file diff…">
        <span class="spinner"></span><span class="caption">Loading file diff…</span>
      </div>
    {:else if diffError}
      <div class="notice" data-testid="workspace-diff-error">
        <PHIcon name="exclamationmark.triangle.fill" size={13} color="var(--ph-color-orange)" />
        <span class="message">{diffError}</span>
      </div>
    {:else if diff?.isText}
      {#if editorError}
        <div class="notice">
          <span class="message">{editorError}</span>
          <button type="button" class="push" title="Reload editor" onclick={reload}>Reload editor</button>
        </div>
      {:else}
        <div class="editor" class:hidden={!ready} data-testid="workspace-diff-editor" aria-label={`Side-by-side diff for ${diff.path}`} bind:this={editorHost}></div>
        {#if !ready}
          <div class="starting" data-testid="workspace-diff-editor-loading" role="status" aria-label="Starting Monaco…">
            <span class="spinner"></span><span class="caption">Starting Monaco…</span>
          </div>
        {/if}
      {/if}
    {:else if diff}
      <div class="notice">
        <PHIcon name="doc.text.magnifyingglass" size={22} color="var(--ph-color-secondary)" />
        <span class="message" data-testid="workspace-diff-unsupported">{diff.message ?? "This file can't be shown as a text diff."}</span>
      </div>
    {/if}
  </div>
</div>

<style>
  .overlay { position: absolute; inset: 0; z-index: 3; display: flex; flex-direction: column; background: var(--ph-color-window); }
  header {
    display: flex; align-items: center; gap: 11px; padding: 10px 18px; flex-shrink: 0; background: var(--ph-color-window);
    box-shadow: 0 1px 0 color-mix(in srgb, var(--ph-color-primary) 9%, transparent);
  }
  .close {
    display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); cursor: default; flex-shrink: 0;
  }
  .close:hover { background: var(--ph-hover-fill); }
  .names { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
  .title { font: 600 12px var(--ph-font-monospaced); color: var(--ph-color-primary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .source { font-size: 10px; color: var(--ph-color-secondary); }
  .grow { flex: 1 1 auto; }
  .status { font-size: 10px; font-weight: 500; color: var(--ph-color-secondary); white-space: nowrap; }
  .status.changed { color: var(--ph-color-green); }
  .read-only {
    padding: 4px 7px; border-radius: 999px; font: 600 9px var(--ph-font-system); letter-spacing: 0.5px; color: var(--ph-color-secondary);
    background: color-mix(in srgb, var(--ph-color-primary) 6%, transparent);
  }
  .body { position: relative; flex: 1 1 auto; min-height: 0; display: flex; background: var(--ph-color-input, var(--ph-color-window)); }
  .editor { flex: 1 1 auto; min-width: 0; min-height: 0; display: flex; }
  .editor.hidden { visibility: hidden; }
  .editor :global(.monaco-host) { flex: 1 1 auto; min-width: 0; min-height: 0; }
  .notice { margin: auto; display: flex; flex-direction: column; align-items: center; gap: 8px; padding: 24px; text-align: center; }
  .message { font-size: 12px; color: var(--ph-color-secondary); }
  .starting {
    position: absolute; top: 50%; left: 50%; transform: translate(-50%, -50%); display: flex; flex-direction: column; align-items: center; gap: 4px;
    padding: 12px; border-radius: 8px; background: color-mix(in srgb, var(--ph-color-window) 78%, transparent); backdrop-filter: blur(20px);
  }
  .caption { font-size: 11px; color: var(--ph-color-secondary); }
  .spinner {
    width: 16px; height: 16px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 30%, transparent);
    border-top-color: var(--ph-color-secondary); animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .spinner { animation-duration: 3s; } }
  .push {
    font: 11px var(--ph-font-system); padding: 2px 10px; border-radius: 5px; cursor: default; color: var(--ph-color-primary); border: none;
    background: light-dark(#fff, #5a5a5a); box-shadow: 0 0 0 0.5px light-dark(rgb(0 0 0 / 0.2), rgb(255 255 255 / 0.12)), 0 1px 1px rgb(0 0 0 / 0.1);
  }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>
