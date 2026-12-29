/**
 * The raw input sheet as an atom tree, ported from the native RawInputSheet, RawInputRowView and
 * RawInputTextPane: the title with the item count and how many rows are loaded, the agent,
 * scope, order and search controls, a single request's bar (stepping, exactness, usage, export),
 * the list of items beside the selected item's line-numbered full text, then Done. The sheet's
 * state lives in RawInputSheet.svelte; this only draws it.
 */
import type { RawInputOrder, RawInputPage, RawInputRequestInfo, RawInputRow, RawInputScope, RawInputText } from '../../../usage-types'
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from '../board/model'
import { format } from './heatmap'
import { kindName, shareBar } from './tokenStats'

/** The selected item's text, read a chunk at a time; a chunk ends on a line break. */
export type TextPane = {
  header?: RawInputText; lines: { id: number; number?: number; text: string }[]; loadedLength: number; failure?: string
}

export type RawInputState = {
  taskTitle: string; width: number; height: number
  agent?: string; scope: RawInputScope; order: RawInputOrder; query: string
  page?: RawInputPage; rows: RawInputRow[]
  selected?: number; selectedPosition?: number
  scrollRequest: number; scrollTarget?: string
  requestField: string; exportFormat: 'text' | 'json'; exportStatus?: string
  text?: TextPane
}

export type RawInputActions = {
  chooseAgent: (agent: string) => void
  chooseScope: (scope: RawInputScope) => void
  chooseOrder: (order: RawInputOrder) => void
  editQuery: (query: string) => void
  submitQuery: () => void
  select: (row: RawInputRow) => void
  loadMore: () => void
  loadMoreText: () => void
  showRequest: (number?: number) => void
  editRequestField: (text: string) => void
  submitRequestField: (request: RawInputRequestInfo) => void
  chooseExportFormat: (format: 'text' | 'json') => void
  exportRequest: (request: RawInputRequestInfo, open: boolean) => void
  copyText: () => void
  openText: () => void
  done: () => void
}

/** A single request lists one item twice, so its rows are keyed by position. */
export const listKey = (row: RawInputRow) => String(row.position ?? row.id)
const rowID = (row: RawInputRow) => row.position != null ? `raw-input-request-row-${row.position}` : `raw-input-row-${row.id}`

const dateTime = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'medium' })
function displayTime(timestamp: string) {
  const time = Date.parse(timestamp)
  return Number.isFinite(time) ? dateTime.format(time) : timestamp
}

/** RawInputSheet.usageLine: what the provider reported for the request and what its items add up to. */
export function usageLine(request: RawInputRequestInfo): string {
  const parts: string[] = []
  if (request.contextTokens != null) {
    const split = [`uncached ${format(request.inputTokens ?? 0)}`, `cache read ${format(request.cacheReadTokens ?? 0)}`]
    if (request.cacheWriteTokens != null) split.push(`cache write ${format(request.cacheWriteTokens)}`)
    parts.push(`Reported input ${format(request.contextTokens)} (${split.join(' · ')})`)
  } else {
    parts.push('No usage reported')
  }
  parts.push(`items add up to ${format(request.itemTokens)}`)
  parts.push(`${request.repeatedItems} repeated`)
  if (request.querySource) parts.push(`source ${request.querySource}`)
  return parts.join(' · ')
}

export function rawInputTree(state: RawInputState, actions: RawInputActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const text = (value: string, props: Record<string, unknown> = {}) => b.node('Text', { text: value, ...props })
  const press = (event: string, run: () => void) => event === 'onPress' && run()
  const page = state.page

  /** LabeledMenuPicker: a pop-up with its title beside it, in a fixed width. */
  const menuPicker = (title: string, options: { value: string; label: string }[], selected: string, testID: string, width: number, change: (value: string) => void) =>
    b.node('Stack', { axis: 'h', width }, [
      text(title, { decorative: true }),
      b.node('Segmented', { options, selected, style: 'menu', testID, label: title, fillWidth: true }, [],
        (event, value) => { if (event === 'onChange' && value) change(value) }, ['onChange'])
    ])
  const choiceBar = (options: { value: string; label: string; testID: string }[], selected: string, change: (value: string) => void) =>
    b.node('ChoiceBar', { options, selected }, [], (event, value) => { if (event === 'onChange' && value) change(value) }, ['onChange'])

  const heading = b.node('Stack', { axis: 'h', align: 'baseline', fillWidth: true }, [
    b.node('Stack', { spacing: 4, align: 'leading' }, [
      text('Raw input', { size: 19, weight: 'semibold', design: 'rounded' }),
      text(state.taskTitle, { size: 12, color: 'secondary', lineLimit: 1 })
    ]),
    b.node('Spacer'),
    ...(page ? [b.node('Stack', { spacing: 2, align: 'trailing' }, [
      text(`${page.total} ${page.total === 1 ? 'item' : 'items'} · ${format(page.totalTokens)} tokens`, { size: 12, color: 'secondary', testID: 'raw-input-summary' }),
      text(`${state.rows.length} of ${page.total} loaded`, { size: 10, color: 'tertiary', testID: 'raw-input-loaded-rows' })
    ])] : [])
  ])

  const controls = b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true }, [
    ...(page && page.agents.length > 1 ? [menuPicker('Agent', page.agents.map(agent => ({ value: agent.id, label: agent.label })),
      state.agent ?? page.agent ?? '', 'raw-input-agent-picker', 240, actions.chooseAgent)] : []),
    choiceBar([
      { value: 'final', label: 'Final transcript', testID: 'raw-input-scope-final' },
      { value: 'all', label: 'Everything sent', testID: 'raw-input-scope-all' },
      { value: 'request', label: 'Single request', testID: 'raw-input-scope-request' }
    ], state.scope, value => actions.chooseScope(value as RawInputScope)),
    menuPicker('Order', [
      { value: 'transcript', label: 'Transcript order' }, { value: 'size', label: 'Largest first' }, { value: 'rent', label: 'Most tokens carried' }
    ], state.order, 'raw-input-order-picker', 220, value => actions.chooseOrder(value as RawInputOrder)),
    b.keyed('raw-input-search-field', 'TextField', { text: state.query, placeholder: 'Search the full text', testID: 'raw-input-search-field' }, [],
      (event, value) => { if (event === 'onChange') actions.editQuery(value ?? ''); else if (event === 'onSubmit') actions.submitQuery() }, ['onChange', 'onSubmit'])
  ])

  function requestBar(request: RawInputRequestInfo): PluginNode {
    const exactness = request.exact ? 'green' : 'orange'
    const note = `${request.note} ${request.tokenNote}`
    return b.node('Stack', { spacing: 4, align: 'leading', fill: 'primary', fillOpacity: 0.04, cornerRadius: 7, padding: 8, fillWidth: true }, [
      b.node('Stack', { axis: 'h', spacing: 8, fillWidth: true }, [
        b.node('Button', { style: 'automatic', disabled: request.number <= 1, testID: 'raw-input-request-previous', label: 'Previous request', help: 'Show the request before this one' },
          [b.node('Icon', { name: 'chevron.left' })], event => press(event, () => actions.showRequest(request.number - 1)), ['onPress']),
        text(`Request ${request.number} of ${request.count}`, { size: 12, weight: 'semibold', monospacedDigits: true, testID: 'raw-input-request-number' }),
        b.node('Button', { style: 'automatic', disabled: request.number >= request.count, testID: 'raw-input-request-next', label: 'Next request', help: 'Show the request after this one' },
          [b.node('Icon', { name: 'chevron.right' })], event => press(event, () => actions.showRequest(request.number + 1)), ['onPress']),
        b.keyed('raw-input-request-field', 'TextField', { text: state.requestField, placeholder: 'Go to #', testID: 'raw-input-request-field', width: 70 }, [],
          (event, value) => { if (event === 'onChange') actions.editRequestField(value ?? ''); else if (event === 'onSubmit') actions.submitRequestField(request) }, ['onChange', 'onSubmit']),
        b.node('Button', { style: 'automatic', disabled: request.number === request.latest, controlSize: 'small', testID: 'raw-input-request-latest', help: 'Show the request the final transcript was read from' },
          [text('Latest')], event => press(event, () => actions.showRequest(undefined)), ['onPress']),
        b.node('Stack', { fill: exactness, fillOpacity: 0.15, capsule: true, help: request.note, paddingX: 5, paddingY: 1 }, [
          text(request.exact ? 'Exact' : 'Reconstructed', { size: 9, weight: 'semibold', color: exactness, testID: 'raw-input-request-exactness' })
        ]),
        ...(request.timestamp ? [text(displayTime(request.timestamp), { size: 10, color: 'tertiary', testID: 'raw-input-request-time' })] : []),
        b.node('Spacer', { minLength: 8 }),
        choiceBar([
          { value: 'text', label: 'Text', testID: 'raw-input-export-format-text' },
          { value: 'json', label: 'JSON', testID: 'raw-input-export-format-json' }
        ], state.exportFormat, value => actions.chooseExportFormat(value as 'text' | 'json')),
        b.node('Button', { style: 'automatic', controlSize: 'small', testID: 'raw-input-request-copy-button', help: 'Copy this whole request, every item in order' },
          [b.node('Label', { text: 'Copy all', icon: 'doc.on.doc' })], event => press(event, () => actions.exportRequest(request, false)), ['onPress']),
        b.node('Button', { style: 'automatic', controlSize: 'small', testID: 'raw-input-request-open-editor-button', help: 'Write this whole request to a file and open it' },
          [b.node('Label', { text: 'Open in editor', icon: 'square.and.pencil' })], event => press(event, () => actions.exportRequest(request, true)), ['onPress'])
      ]),
      // The bar keeps one height whatever it shows.
      b.node('Stack', { axis: 'h', spacing: 8, fillWidth: true }, [
        text(usageLine(request), { size: 11, color: 'secondary', lineLimit: 1, monospacedDigits: true, testID: 'raw-input-request-usage', layoutPriority: 1 }),
        b.node('Spacer', { minLength: 8 }),
        text(state.exportStatus ?? '', { size: 10, color: 'secondary', lineLimit: 1, testID: 'raw-input-request-export-status' })
      ]),
      // Two lines are always reserved: an invisible two-line text under the note.
      b.node('Stack', { axis: 'z', align: 'topLeading' }, [
        text(' \n ', { size: 10, lineLimit: 2, opacity: 0, decorative: true }),
        text(note, { size: 10, color: 'tertiary', lineLimit: 2, testID: 'raw-input-request-note', help: note })
      ])
    ])
  }

  function rowView(row: RawInputRow): PluginNode {
    const id = rowID(row)
    const selected = row.position != null ? row.position === state.selectedPosition : row.id === state.selected
    const fill = selected ? { fill: 'accent', fillOpacity: 0.18 } : row.repeated ? { fill: 'red', fillOpacity: 0.08 } : {}
    const repeated = row.repeated
    const lines: PluginNode[] = [
      b.node('Stack', { axis: 'h', spacing: 6, fillWidth: true }, [
        b.node('Stack', { fill: 'primary', fillOpacity: 0.07, capsule: true, paddingX: 5, paddingY: 1, fixedSize: true }, [
          text(kindName(row.kind), { size: 9, weight: 'semibold', color: 'secondary' })
        ]),
        ...(row.position != null ? [text(`#${row.position + 1}`, { size: 9, color: 'tertiary', monospacedDigits: true, fixedSize: true })] : []),
        text(row.label, { size: 11, weight: 'medium', lineLimit: 1, testID: `${id}-label` }),
        ...(!row.inFinalTranscript ? [text('removed', { size: 9, color: 'orange' })] : []),
        b.node('Spacer', { minLength: 6 }),
        text(`×${row.requests}`, { size: 10, color: 'tertiary', fixedSize: true }),
        text(format(row.tokens), { size: 11, weight: 'medium', monospacedDigits: true, fixedSize: true, testID: `${id}-tokens` })
      ]),
      b.node('Stack', { axis: 'h', spacing: 6, fillWidth: true }, [
        // A fixed 72-point frame: a Meter in a row otherwise takes the row's free width.
        b.node('Stack', { width: 72 }, [b.node('Meter', { ...shareBar(row.tokens, page?.maxTokens ?? 0), thickness: 6, trackOpacity: 0.07, minFill: 2 })]),
        text(row.preview, { size: 10, design: 'monospaced', color: 'secondary', lineLimit: 1 })
      ])
    ]
    // Every row of a single request keeps this line, flagged or not, so the rows share one height.
    if (row.position != null) {
      lines.push(repeated
        ? text(`Duplicate ${repeated.copy} of ${repeated.copies}${repeated.copy > 1 ? ` · first at #${repeated.first + 1}` : ''}`,
          { size: 9, weight: 'semibold', color: 'red', lineLimit: 1, testID: `${id}-repeat` })
        : text(' ', { size: 9, weight: 'semibold', decorative: true }))
    }
    // The whole row, padding included, selects it.
    return b.keyed(`row-${listKey(row)}`, 'Stack', { spacing: 0, align: 'leading', group: true, cornerRadius: 6, ...fill, testID: id, scrollID: listKey(row), fillWidth: true }, [
      b.node('PressArea', { fillWidth: true, label: row.label }, [
        b.node('Stack', { spacing: 3, align: 'leading', paddingX: 8, paddingY: 5, fillWidth: true }, lines)
      ], event => press(event, () => actions.select(row)), ['onPress'])
    ])
  }

  const hasMore = state.rows.length < (page?.total ?? 0)
  const list = b.keyed('raw-input-list', 'Scroll', {
    testID: 'raw-input-list', scrollTo: state.scrollTarget, scrollRequest: state.scrollRequest, fillHeight: true
  }, [
    b.node('Stack', { spacing: 2, align: 'leading', paddingTrailing: 8, fillWidth: true }, [
      ...state.rows.map(rowView),
      ...(hasMore ? [b.node('Spinner', { testID: 'raw-input-loading-more', fillWidth: true, frameAlign: 'center', padding: 8 })]
        : page && state.rows.length === 0 ? [text(page.query ? `No item contains “${page.query}”.` : 'Nothing was sent yet.',
          { size: 12, color: 'secondary', testID: 'raw-input-empty', padding: 12 })] : [])
    ])
  ], event => { if (event === 'onEndReached') actions.loadMore() }, ['onEndReached'])

  function textPane(pane: TextPane): PluginNode {
    const header = pane.header
    const top: PluginNode[] = header ? [
      b.node('Stack', { axis: 'h', spacing: 8, align: 'baseline', fillWidth: true }, [
        text(header.label, { size: 13, weight: 'semibold', lineLimit: 1, testID: 'raw-input-text-label' }),
        text(kindName(header.kind), { size: 10, color: 'tertiary' }),
        b.node('Spacer'),
        b.node('Button', { style: 'automatic', controlSize: 'small', testID: 'raw-input-copy-button', help: "Copy this item's full text" },
          [b.node('Label', { text: 'Copy all', icon: 'doc.on.doc' })], event => press(event, actions.copyText), ['onPress']),
        b.node('Button', { style: 'automatic', controlSize: 'small', testID: 'raw-input-open-editor-button', help: "Write this item's full text to a file and open it" },
          [b.node('Label', { text: 'Open in editor', icon: 'square.and.pencil' })], event => press(event, actions.openText), ['onPress'])
      ]),
      text(`${format(header.tokens)} tokens · carried in ${header.requests} ${header.requests === 1 ? 'request' : 'requests'} · ${format(header.totalLength)} characters`,
        { size: 11, color: 'secondary', testID: 'raw-input-text-size' }),
      text(`${format(pane.loadedLength)} of ${format(header.totalLength)} characters loaded`, { size: 10, color: 'tertiary', testID: 'raw-input-text-loaded' }),
      ...(header.call ? [text(`Called as ${header.call}`, { size: 10, design: 'monospaced', color: 'secondary', lineLimit: 3, selectable: true, testID: 'raw-input-text-call' })] : []),
      b.node('Divider')
    ] : pane.failure ? [text(pane.failure, { size: 12, color: 'secondary', testID: 'raw-input-text-failure' })] : []
    return b.node('Stack', { spacing: 8, align: 'leading', paddingLeading: 12, fillWidth: true, fillHeight: true }, [
      ...top,
      b.keyed(`raw-input-text-${state.agent ?? ''}#${state.selected}`, 'Scroll', { testID: 'raw-input-text', fillHeight: true }, [
        b.node('Stack', { spacing: 0, align: 'leading', paddingTrailing: 8, fillWidth: true }, pane.lines.map(line =>
          b.keyed(`line-${line.id}`, 'Stack', { axis: 'h', spacing: 10, align: 'top', combine: true, testID: line.number != null ? `raw-input-text-line-${line.number}` : undefined, fillWidth: true }, [
            text(line.number != null ? String(line.number) : '', { size: 11, design: 'monospaced', color: 'tertiary', lineLimit: 1, width: 52, frameAlign: 'trailing' }),
            text(line.text || ' ', { size: 11, design: 'monospaced', selectable: true, fillWidth: true })
          ])))
      ], event => { if (event === 'onEndReached') actions.loadMoreText() }, ['onEndReached'])
    ])
  }

  const listWidth = Math.min(460, state.width * 0.42)
  const content = b.node('Stack', { spacing: 12, align: 'leading', width: state.width - 40, height: state.height - 40, padding: 20 }, [
    heading,
    controls,
    ...(state.scope === 'request' && page?.request ? [requestBar(page.request)] : []),
    b.node('Stack', { axis: 'h', spacing: 0, align: 'top', fillHeight: true, fillWidth: true }, [
      b.node('Stack', { width: listWidth, fillHeight: true }, [list]),
      b.node('Divider'),
      state.text && state.selected != null
        ? textPane(state.text)
        : b.node('Stack', { fillWidth: true, fillHeight: true, frameAlign: 'center' }, [
          text('Select an item to read the full text the model received.', { size: 12, color: 'secondary', testID: 'raw-input-no-selection' })
        ])
    ]),
    b.node('Stack', { axis: 'h', fillWidth: true }, [
      b.node('Spacer'),
      b.node('Button', { style: 'prominent', shortcut: 'default', testID: 'close-raw-input-button', help: 'Done' }, [text('Done')],
        event => press(event, actions.done), ['onPress'])
    ])
  ])
  const tree = b.node('Modal', { isPresented: true, inset: 0, spacing: 0, label: 'Raw input' }, [b.node('Stack', { width: 0, height: 0 }), content],
    event => { if (event === 'onDismiss') actions.done() }, ['onDismiss'])
  return { tree, builder: b }
}
