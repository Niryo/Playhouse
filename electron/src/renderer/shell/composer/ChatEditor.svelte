<!--
  The composer's message editor (the native ChatEditor, an AppKit text view the box hands in), on
  CodeMirror 6: a chromeless 14-point editor that grows with its text from 28 points up to twelve
  lines and then scrolls, as AtomEditor draws. It is controlled: `text` is what it shows, taken
  whenever the owner changes it (the reader's own edits echoing back leave the caret alone), and
  each edit raises `change`. Return raises `submit`, Shift-Return adds a line and Command-Return
  (Ctrl-Return on Linux) raises `steer`; while an `@` or `/` menu is open, `key` takes the arrows,
  Return, Tab and Escape first. A pasted or dropped file goes to `images` instead of the text (the owner refuses one that isn't an image).
  The placeholder shows in 15-point tertiary text while it is empty; each new `focusRequest`
  focuses it with the caret at the end, and each new `edit` replaces a range (a mention or a
  slash command's completion) and puts the caret after it.
-->
<script lang="ts">
  import { onDestroy, onMount, untrack } from 'svelte'
  import { EditorState, Prec, Compartment } from '@codemirror/state'
  import { mentionParts } from '../../conversation/mentions'
  import { Decoration, EditorView, keymap } from '@codemirror/view'
  import { defaultKeymap, history, historyKeymap, insertNewline } from '@codemirror/commands'

  import AtomOutline from '../../atoms/AtomOutline.svelte'
  import type { EditorEdit, EditorKey } from './model'

  let { text, handles, placeholder, enabled = true, focusRequest = 0, edit, help, change, submit, steer, focusChanged, caret, selected, key, images }: {
    text: string; handles?: string[]; placeholder: string; enabled?: boolean; focusRequest?: number; edit?: EditorEdit; help?: string
    change: (text: string) => void; submit: () => void; steer: () => void
    focusChanged?: (focused: boolean) => void
    /** The caret's offset after each edit or move, or undefined while text is selected. */
    caret?: (offset: number | undefined) => void
    /** The selection after each edit or move (its start and length), for a plugin's composer context. */
    selected?: (location: number, length: number) => void
    key?: (key: EditorKey) => boolean
    images?: (files: File[]) => void
  } = $props()

  let host: HTMLDivElement | undefined = $state()
  const mentions = new Compartment()
  const accent = Decoration.mark({ class: 'mention', attributes: { style: 'color:var(--ph-color-accent)' } })
  function highlighting(known: Set<string>) {
    return EditorView.decorations.compute(['doc'], state => {
      if (!known.size) return Decoration.none
      let offset = 0
      return Decoration.set(mentionParts(state.doc.toString(), known).flatMap((part, index) => {
        offset += part.length
        return index % 2 ? [accent.range(offset - part.length, offset)] : []
      }))
    })
  }
  $effect(() => {
    const known = new Set(handles)
    untrack(() => view?.dispatch({ effects: mentions.reconfigure(highlighting(known)) }))
  })
  let view: EditorView | undefined
  let empty = $state(untrack(() => text) === '')
  const editable = new Compartment()
  const steerModifier = window.playhouse.platform === 'linux' ? 'Ctrl' : 'Mod'

  /** Text the reader's own edits produced, so its echo from the owner leaves the caret alone. */
  let echoed = untrack(() => text)

  function menuKey(name: EditorKey) {
    return () => key?.(name) === true
  }

  function reportCaret(state: EditorState) {
    const selection = state.selection.main
    caret?.(selection.empty ? selection.head : undefined)
    selected?.(selection.from, selection.to - selection.from)
  }

  function imageFiles(list: FileList | DataTransferItemList | undefined | null): File[] {
    if (!list) return []
    const files: File[] = []
    for (const item of Array.from(list as ArrayLike<File | DataTransferItem>)) {
      const file = item instanceof File ? item : item.kind === 'file' ? item.getAsFile() : null
      if (file) files.push(file)
    }
    return files
  }

  onMount(() => {
    view = new EditorView({
      parent: host,
      state: EditorState.create({
        doc: text,
        extensions: [
          history(),
          editable.of([EditorView.editable.of(enabled), EditorState.readOnly.of(!enabled)]),
          EditorView.lineWrapping,
          mentions.of(highlighting(new Set(handles))),
          EditorView.contentAttributes.of({
            'data-testid': 'message-composer', 'aria-label': 'Message', 'aria-multiline': 'true', role: 'textbox',
            spellcheck: 'false', autocorrect: 'off', autocapitalize: 'off', ...(help ? { 'aria-description': help } : {})
          }),
          Prec.highest(keymap.of([
            { key: 'ArrowUp', run: menuKey('up') },
            { key: 'ArrowDown', run: menuKey('down') },
            { key: 'Tab', run: menuKey('accept') },
            { key: 'Escape', run: menuKey('dismiss') },
            { key: 'Enter', run: () => { if (key?.('accept')) return true; submit(); return true } },
            { key: 'Shift-Enter', run: insertNewline },
            { key: `${steerModifier}-Enter`, run: () => { steer(); return true } }
          ])),
          keymap.of([...defaultKeymap, ...historyKeymap]),
          EditorView.updateListener.of(update => {
            if (update.docChanged) {
              const value = update.state.doc.toString()
              update.view.contentDOM.setAttribute('data-accessibility-value', value)
              empty = value === ''
              echoed = value
              change(value)
            }
            if (update.docChanged || update.selectionSet) reportCaret(update.state)
            if (update.focusChanged) focusChanged?.(update.view.hasFocus)
          }),
          EditorView.domEventHandlers({
            paste(event) {
              const files = imageFiles(event.clipboardData?.items)
              if (!files.length) return false
              event.preventDefault()
              images?.(files)
              return true
            },
            drop(event) {
              const files = imageFiles(event.dataTransfer?.files)
              if (!files.length) return false
              event.preventDefault()
              images?.(files)
              return true
            }
          })
        ]
      })
    })
  })

  // The whole text as the editor's accessibility value (the native text view's value), which
  // CodeMirror's DOM can't give: it renders only the lines near the viewport.
  onMount(() => view?.contentDOM.setAttribute('data-accessibility-value', view.state.doc.toString()))
  onDestroy(() => view?.destroy())

  // The owner's text replaces the editor's unless it is the echo of the reader's own edit.
  $effect(() => {
    const owned = text
    untrack(() => {
      if (!view || owned === echoed) return
      echoed = owned
      empty = owned === ''
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: owned }, selection: { anchor: owned.length } })
    })
  })

  $effect(() => {
    const on = enabled
    untrack(() => view?.dispatch({ effects: editable.reconfigure([EditorView.editable.of(on), EditorState.readOnly.of(!on)]) }))
  })

  function focusAtEnd() {
    if (!view) return
    view.focus()
    view.dispatch({ selection: { anchor: view.state.doc.length } })
  }

  let lastRequest = untrack(() => focusRequest)
  onMount(() => { if (focusRequest > 0) queueMicrotask(focusAtEnd) })
  $effect(() => {
    const request = focusRequest
    if (request === lastRequest) return
    lastRequest = request
    queueMicrotask(focusAtEnd)
  })

  let lastEdit = untrack(() => edit?.id)
  $effect(() => {
    const next = edit
    if (!next || next.id === lastEdit) return
    lastEdit = next.id
    untrack(() => {
      if (!view) return
      const length = view.state.doc.length
      const from = Math.min(next.from, length), to = Math.min(Math.max(next.to, from), length)
      view.dispatch({ changes: { from, to, insert: next.text }, selection: next.select ? { anchor: from, head: from + next.text.length } : { anchor: from + next.text.length }, scrollIntoView: true })
      view.focus()
    })
  })
</script>

<div class="editor" class:disabled={!enabled} data-testid="message-composer-scroll-view">
  <div class="host" bind:this={host}></div>
  {#if empty}
    <span class="placeholder" aria-hidden="true" data-testid="composer-placeholder">{placeholder}</span>
  {/if}
  <!-- It stands where the native box's Editor atom does, so Highlight Native Atoms names it so. -->
  <AtomOutline atom="Editor" />
</div>

<style>
  .editor { position: relative; display: flex; min-width: 0; width: 100%; box-sizing: border-box; }
  .host { flex: 1 1 auto; min-width: 0; }
  .host :global(.cm-editor) { background: transparent; outline: none; }
  .host :global(.cm-editor.cm-focused) { outline: none; }
  .host :global(.cm-scroller) {
    font: 14px var(--ph-font-system); line-height: round(up, 1.193em, 1px);
    min-height: 28px; max-height: calc(12 * round(up, 1.193em, 1px) + 8px); overflow-y: auto;
  }
  .host :global(.cm-content) {
    padding: 4px 0; color: var(--ph-color-primary); caret-color: var(--ph-control-accent);
    user-select: text; -webkit-user-select: text; white-space: pre-wrap;
  }
  .host :global(.cm-line) { padding: 0 5px; }
  .host :global(.cm-cursor) { border-left-color: var(--ph-control-accent); }
  .host :global(.cm-selectionBackground), .host :global(.cm-focused .cm-selectionBackground) { background: var(--ph-selection, color-mix(in srgb, var(--ph-control-accent) 30%, transparent)) !important; }
  .placeholder {
    position: absolute; top: 4px; left: 5px; right: 5px; pointer-events: none; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    color: var(--ph-color-tertiary); font: 15px var(--ph-font-system); line-height: round(up, 1.193em, 1px);
    user-select: none; -webkit-user-select: none;
  }
  .disabled { opacity: 0.5; }
</style>
