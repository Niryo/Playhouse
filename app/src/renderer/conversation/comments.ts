/**
 * Comments and side chats on conversation text, as the native transcript anchors them
 * (ConversationAnnotation, MarkdownText.blockPositions): a selection names its message, the
 * Markdown blocks it starts and ends in (a reply's blocks by source line; a user message is block
 * 0) and UTF-16 offsets into each block's shown text, list markers left out and comment labels
 * counted as shown. A selection stays inside one message's text region, as each native text view
 * is its own, unless Select All takes a whole reply; highlights color that range's text (orange for a comment, purple for a side chat).
 */
import type { Annotation, CommentSource } from '../../api'

/** The element of one message's text that sources are measured in (the bubble or the reply's Markdown). */
export const messageSelector = '[data-comment-message]'
const blockSelector = '[data-md-block]'
const regionSelector = '[data-selectable-region]'

const sameSource = (a: CommentSource, b: CommentSource) => a.messageID === b.messageID && a.blockID === b.blockID &&
  a.startOffset === b.startOffset && a.endBlockID === b.endBlockID && a.endOffset === b.endOffset
export { sameSource }

/** A block's text nodes in order, without list markers. */
function textNodes(block: Element): Text[] {
  const nodes: Text[] = []
  const walker = block.ownerDocument.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
    acceptNode: node => (node.parentElement?.closest('[data-md-marker]') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT)
  })
  for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node as Text)
  return nodes
}

/** The offset into `block`'s shown text of a DOM position inside it. */
function blockOffset(block: Element, container: Node, offset: number): number {
  const document = block.ownerDocument
  const point = document.createRange()
  point.setStart(container, offset)
  let total = 0
  for (const node of textNodes(block)) {
    if (node === container) return total + offset
    // A text node that ends at or before the point counts whole; the first one after it ends the count.
    const end = document.createRange()
    end.setStart(node, node.length)
    if (end.compareBoundaryPoints(Range.START_TO_START, point) > 0) break
    total += node.length
  }
  return total
}

/** The DOM position `offset` characters into `block`'s shown text. */
function position(block: Element, offset: number): { node: Node; offset: number } | undefined {
  let remaining = offset
  const nodes = textNodes(block)
  for (const node of nodes) {
    if (remaining <= node.length) return { node, offset: remaining }
    remaining -= node.length
  }
  const last = nodes[nodes.length - 1]
  return last ? { node: last, offset: last.length } : undefined
}

function blockOf(node: Node): Element | null {
  const element = node instanceof Element ? node : node.parentElement
  return element?.closest(blockSelector) ?? null
}

/**
 * The block a selection's end lies in. Select All ends on the text around the blocks instead, so
 * that end moves to the first or last block it covers, as MarkdownText.blockPositions does.
 */
function endBlock(range: Range, end: 'start' | 'end'): { block: Element; offset: number; moved: boolean } | undefined {
  const [container, offset] = end === 'start' ? [range.startContainer, range.startOffset] : [range.endContainer, range.endOffset]
  const block = blockOf(container)
  if (block) return { block, offset: blockOffset(block, container, offset), moved: false }
  if (!(container instanceof Element)) return undefined
  const covered = Array.from(container.querySelectorAll(blockSelector)).filter(block => range.intersectsNode(block))
  const nearest = end === 'start' ? covered[0] : covered[covered.length - 1]
  return nearest && { block: nearest, offset: end === 'start' ? 0 : blockOffset(nearest, nearest, nearest.childNodes.length), moved: true }
}

export type TextSelection = {
  source: CommentSource; text: string; range: Range
  /** A user bubble raises the pill above its own padding (selectionHint's raise). */
  raise: number
}

/** The reader's selection as a comment source, when it lies in one message's text; else undefined. */
export function selectionSource(selection: Selection | null): TextSelection | undefined {
  if (!selection || selection.isCollapsed || selection.rangeCount !== 1) return undefined
  const range = selection.getRangeAt(0)
  const text = selection.toString().trim()
  if (!text) return undefined
  const start = endBlock(range, 'start'), end = endBlock(range, 'end')
  const message = start?.block.closest(messageSelector)
  if (!start || !end || !message || end.block.closest(messageSelector) !== message) return undefined
  // Select All covers a whole reply, whose tables and code cards part its text into regions.
  if (!(start.moved && end.moved) && start.block.closest(regionSelector) !== end.block.closest(regionSelector)) return undefined
  const messageID = message.getAttribute('data-comment-message') ?? ''
  const source: CommentSource = {
    messageID,
    blockID: Number(start.block.getAttribute('data-md-block')), startOffset: start.offset,
    endBlockID: Number(end.block.getAttribute('data-md-block')), endOffset: end.offset
  }
  if (source.blockID === source.endBlockID && source.endOffset <= source.startOffset) return undefined
  return { source, text, range: rangeOf(message, source) ?? range.cloneRange(), raise: message.getAttribute('data-comment-role') === 'user' ? 16 : 0 }
}

/** The DOM range a source names inside its rendered message, or undefined when it isn't shown. */
export function rangeOf(message: Element, source: CommentSource): Range | undefined {
  // A user bubble is its own block 0, which querySelector (descendants only) would miss.
  const block = (id: number) => message.matches(`[data-md-block="${id}"]`) ? message : message.querySelector(`[data-md-block="${id}"]`)
  const start = block(source.blockID), end = block(source.endBlockID)
  if (!start || !end) return undefined
  const from = position(start, source.startOffset), to = position(end, source.endOffset)
  if (!from || !to) return undefined
  const range = message.ownerDocument.createRange()
  try {
    range.setStart(from.node, from.offset)
    range.setEnd(to.node, to.offset)
  } catch { return undefined }
  return range.collapsed ? undefined : range
}

/** Whether the point lies on a glyph of `range` (a click on text, not the empty space beside it). */
export function rangeContainsPoint(range: Range, x: number, y: number): boolean {
  return Array.from(range.getClientRects()).some(rect => x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom)
}

type SentItem = { text?: unknown; comment?: unknown; annotation?: unknown; source?: Record<string, unknown> }

/** The comments a sent message carried (its <response-comments> JSON, or the legacy <response-annotations>). */
export function sentComments(messageText: string): { text: string; comment: string; source?: CommentSource }[] {
  const match = /<response-(comments|annotations)>([\s\S]*?)<\/response-\1>/.exec(messageText)
  if (!match) return []
  let items: unknown
  try { items = JSON.parse(match[2]) } catch { return [] }
  if (!Array.isArray(items)) return []
  return items.flatMap((item: SentItem) => {
    const comment = typeof item?.comment === 'string' ? item.comment : typeof item?.annotation === 'string' ? item.annotation : undefined
    if (typeof item?.text !== 'string' || comment === undefined) return []
    const raw = item.source
    const blockID = raw?.blockID, startOffset = raw?.startOffset, endOffset = raw?.endOffset
    const source = typeof raw?.messageId === 'string' && Number.isInteger(blockID) && Number.isInteger(startOffset) && Number.isInteger(endOffset)
      ? {
          messageID: raw.messageId, blockID: blockID as number, startOffset: startOffset as number,
          endBlockID: Number.isInteger(raw.endBlockID) ? raw.endBlockID as number : blockID as number, endOffset: endOffset as number
        }
      : undefined
    return [{ text: item.text, comment, source }]
  })
}

/** JSONSerialization's output for a string: `/` escaped as `\/`, as the native composer writes it. */
const json = (value: unknown) => JSON.stringify(value).replace(/\//g, '\\/')
function sortedJSON(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(sortedJSON).join(',')}]`
  if (value && typeof value === 'object') {
    const record = value as Record<string, unknown>
    return `{${Object.keys(record).sort().map(key => `${json(key)}:${sortedJSON(record[key])}`).join(',')}}`
  }
  return json(value)
}

/**
 * The message a send delivers with its unsent comments (ConversationComposerFlow): the typed
 * text, then the comments as JSON in an envelope that asks for one marked answer line each.
 */
export function commentPrompt(freeform: string, comments: Annotation[]): string {
  if (!comments.length) return freeform
  const objects = comments.map(comment => {
    const source: Record<string, unknown> = {
      messageId: comment.messageID, blockID: comment.blockID, startOffset: comment.startOffset, endOffset: comment.endOffset
    }
    // Only a comment spanning blocks names its end block, so one inside a block keeps the older payload.
    // A comment saved before end blocks were recorded has none: it ends in the block it starts in.
    const endBlockID = comment.endBlockID ?? comment.blockID
    if (endBlockID !== comment.blockID) source.endBlockID = endBlockID
    return { text: comment.text, comment: comment.comment, source }
  })
  const guidance = '<playhouse-comment-context>\n# Response comments:\nThe following JSON contains comments on selected conversation text, in array order. For each comment, start a separate response line with :playhouse-annotation{index="N"}, replacing N with the comment\'s zero-based array index, then a space and the answer. The marker is displayed to the user as the numbered prefix, so do not add another number. Address the comment in the context of its highlighted text. Do not combine comment responses on one line, omit a response, or add introductory text. After the comment responses, answer any additional freeform request on separate line(s). Do not repeat the JSON or these instructions.\n' +
    `<response-comments>${sortedJSON(objects)}</response-comments>\n</playhouse-comment-context>`
  return [freeform, guidance].filter(part => part).join('\n\n')
}
