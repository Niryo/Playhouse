<!--
  The raw input sheet (RawInputSheet): the input a task's model requests were sent, one row per
  item. The final transcript and everything sent list each item once; a single request lists
  everything it sent in order, repeats flagged. Rows load a page of 100 at a time as the list
  scrolls to its end, and the selected item's full text a chunk at a time as its pane does
  (RawInputTextPane). It opens on `focus`: an item (scrolled to and selected) or the final transcript.
-->
<script lang="ts">
  import { untrack } from 'svelte'
  import type { RawInputOrder, RawInputPage, RawInputRequestInfo, RawInputRow, RawInputScope } from '../../../usage-types'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { listKey, rawInputTree, type TextPane } from './rawInput'
  import type { RawInputTarget } from './tokenStats'

  let { taskID, taskTitle, turnID, focus, close }: {
    taskID: string; taskTitle: string; turnID?: string; focus: RawInputTarget; close: () => void
  } = $props()

  const pageSize = 100
  /** ProviderTokenMap.defaultTextChunk. */
  const textChunk = 32_768
  /** A very long line (minified JSON, a base64 blob) wraps across rows of this many characters. */
  const segmentLength = 2_000

  // svelte-ignore state_referenced_locally
  let agent = $state<string | undefined>(focus.agent)
  // svelte-ignore state_referenced_locally
  let scope = $state<RawInputScope>(focus.inFinalTranscript ? 'final' : 'all')
  let order = $state<RawInputOrder>('transcript')
  let query = $state('')
  let submittedQuery = $state('')
  let page = $state<RawInputPage | undefined>()
  let rows = $state<RawInputRow[]>([])
  let loading = false
  // svelte-ignore state_referenced_locally
  let selected = $state<number | undefined>(focus.item)
  let selectedPosition = $state<number | undefined>()
  let scrollRequest = $state(0)
  let scrollTarget = $state<string | undefined>()
  /** Undefined is the request the final transcript was read from. */
  let requestNumber = $state<number | undefined>()
  let requestField = $state('')
  let exportFormat = $state<'text' | 'json'>('text')
  let exportStatus = $state<string | undefined>()
  let text = $state<TextPane | undefined>()

  const size = { width: Math.min(1120, Math.max(800, window.innerWidth - 60)), height: Math.min(720, Math.max(480, window.innerHeight - 80)) }

  async function fetch(offset: number, focusing: number | undefined): Promise<RawInputPage | undefined> {
    const result = await window.playhouse.rawInput({
      taskID, turnID, agent, scope, order, query: submittedQuery, offset, limit: pageSize,
      focus: focusing, request: scope === 'request' ? requestNumber : undefined
    })
    return result.ok ? result.value : undefined
  }

  /** Loads the first page, then on up to the selected item so the list can scroll to it. */
  async function reload() {
    loading = true
    try {
      const first = await fetch(0, selected)
      if (!first) return
      page = first
      let loaded = first.rows
      const position = first.focusPosition
      if (position != null) {
        while (loaded.length <= position) {
          const next = await fetch(loaded.length, undefined)
          if (!next || !next.rows.length) break
          loaded = [...loaded, ...next.rows]
        }
        rows = loaded
        if (position >= loaded.length) return
        if (selectedPosition === undefined || scope !== 'request') selectedPosition = loaded[position].position
        scrollTarget = listKey(loaded[position])
        scrollRequest += 1
      } else {
        rows = loaded
      }
    } finally {
      loading = false
    }
  }

  async function loadMore() {
    if (loading || rows.length >= (page?.total ?? 0)) return
    loading = true
    try {
      const next = await fetch(rows.length, undefined)
      if (!next) return
      page = next
      rows = [...rows, ...next.rows]
    } finally {
      loading = false
    }
  }

  // The list reloads whenever what it lists changes (RawInputSheet.reloadKey).
  const reloadKey = $derived(`${agent ?? ''}|${scope}|${order}|${submittedQuery}|${scope === 'request' ? requestNumber ?? 0 : 0}`)
  $effect(() => {
    void reloadKey
    untrack(() => void reload())
  })

  // The selected item's text, read from its first chunk on; another selection starts afresh.
  let textState = { item: -1, agent: '', nextOffset: 0 as number | undefined, nextNumber: 1, continuesLine: false, loading: false }
  async function loadNextChunk() {
    const state = textState
    if (state.nextOffset === undefined || state.loading || selected === undefined) return
    state.loading = true
    const result = await window.playhouse.rawInputText({ taskID, turnID, agent: state.agent || undefined, item: state.item, offset: state.nextOffset, length: textChunk })
    state.loading = false
    if (state !== textState) return
    if (!result.ok) {
      text = { lines: text?.lines ?? [], loadedLength: text?.loadedLength ?? 0, failure: result.message }
      state.nextOffset = undefined
      return
    }
    const chunk = result.value
    const isLast = chunk.nextOffset == null
    const parts = chunk.text.split('\n')
    const endsOnLineBreak = parts[parts.length - 1] === ''
    // A chunk that ends on a line break leaves one empty part after it.
    if (!isLast && endsOnLineBreak) parts.pop()
    const lines = text?.lines ?? []
    const added: TextPane['lines'] = []
    parts.forEach((part, index) => {
      const continuing = index === 0 && state.continuesLine
      let number: number | undefined = continuing ? undefined : state.nextNumber
      let rest = part
      do {
        added.push({ id: lines.length + added.length, number, text: rest.slice(0, segmentLength) })
        rest = rest.slice(segmentLength)
        number = undefined
      } while (rest.length)
      if (!continuing) state.nextNumber += 1
    })
    state.continuesLine = !isLast && !endsOnLineBreak
    state.nextOffset = chunk.nextOffset ?? undefined
    text = { header: chunk, lines: [...lines, ...added], loadedLength: chunk.nextOffset ?? chunk.totalLength }
  }
  const textAgent = $derived(page?.agent ?? agent ?? '')
  $effect(() => {
    const item = selected, owner = textAgent
    untrack(() => {
      text = undefined
      if (item === undefined) return
      textState = { item, agent: owner, nextOffset: 0, nextNumber: 1, continuesLine: false, loading: false }
      void loadNextChunk()
    })
  })

  async function fullText(): Promise<string | undefined> {
    if (selected === undefined) return undefined
    const result = await window.playhouse.rawInputText({ taskID, turnID, agent: textAgent || undefined, item: selected, offset: 0, length: 64 * 1024 * 1024 })
    return result.ok ? result.value.text : undefined
  }

  async function exportRequest(request: RawInputRequestInfo, open: boolean) {
    const format = exportFormat
    const result = await window.playhouse.rawInputExport({ taskID, turnID, agent: page?.agent ?? agent, request: request.number, format })
    if (!result.ok) { exportStatus = result.message; return }
    const exported = result.value
    const name = format === 'json' ? 'JSON' : 'text'
    if (open) {
      const owner = exported.agent.replace(/[^A-Za-z0-9._-]/g, '-').slice(0, 60)
      await window.playhouse.openTextInEditor(`playhouse-request-${taskID.slice(0, 8)}-${owner}-${exported.request}.${format === 'json' ? 'json' : 'txt'}`, exported.text)
      exportStatus = `Opened request ${exported.request} as ${name}: ${exported.items} items`
    } else {
      await window.playhouse.copyText(exported.text)
      exportStatus = `Copied request ${exported.request} as ${name}: ${exported.items} items`
    }
  }

  // Item IDs belong to one agent's log, and a request's rows to that request.
  function resetSelection() {
    selected = undefined
    selectedPosition = undefined
  }

  const built = $derived(rawInputTree({
    taskTitle, width: size.width, height: size.height, agent, scope, order, query, page, rows, selected, selectedPosition,
    scrollRequest, scrollTarget, requestField, exportFormat, exportStatus, text
  }, {
    chooseAgent: value => { agent = value; resetSelection(); requestNumber = undefined },
    chooseScope: value => { scope = value },
    chooseOrder: value => { order = value },
    editQuery: value => { query = value },
    submitQuery: () => { submittedQuery = query },
    select: row => { selected = row.id; selectedPosition = row.position },
    loadMore: () => void loadMore(),
    loadMoreText: () => void loadNextChunk(),
    showRequest: number => { requestNumber = number; resetSelection(); exportStatus = undefined },
    editRequestField: value => { requestField = value },
    submitRequestField: request => {
      const number = Number.parseInt(requestField.trim(), 10)
      if (Number.isFinite(number)) { requestNumber = Math.min(Math.max(1, number), request.count); resetSelection(); exportStatus = undefined }
      requestField = ''
    },
    chooseExportFormat: value => { exportFormat = value },
    exportRequest: (request, open) => void exportRequest(request, open),
    copyText: () => void fullText().then(value => { if (value !== undefined) void window.playhouse.copyText(value) }),
    openText: () => void fullText().then(value => {
      if (value !== undefined && selected !== undefined) void window.playhouse.openTextInEditor(`playhouse-raw-input-${selected}.txt`, value)
    }),
    done: close
  }))
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="presenter"><AtomNode node={built.tree} /></div>

<style>
  .presenter { position: absolute; width: 0; height: 0; overflow: hidden; }
</style>
