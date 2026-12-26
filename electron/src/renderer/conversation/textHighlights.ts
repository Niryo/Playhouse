/**
 * Colors commented and side-chatted text as the native text view does (NativeText's
 * highlightedRanges and chatRanges): the text itself turns purple for a side chat and orange for
 * a comment, which wins where both cover it. The CSS Custom Highlight API paints the ranges
 * without touching the rendered Markdown; each mounted message registers its own ranges.
 */
import type { CommentSource } from '../../api'
import { rangeOf } from './comments'

const highlights = typeof CSS !== 'undefined' && 'highlights' in CSS ? CSS.highlights : undefined
let comment: Highlight | undefined
let chat: Highlight | undefined

function install() {
  if (!highlights || comment) return
  chat = new Highlight()
  chat.priority = 1
  comment = new Highlight()
  comment.priority = 2
  highlights.set('ph-side-chat', chat)
  highlights.set('ph-comment', comment)
}

export type MessageSources = { comments: CommentSource[]; chats: CommentSource[] }

export type Painted = { source: CommentSource; range: Range; kind: 'comment' | 'chat' }

/** Paints one message's ranges until `clear` (the message unmounts or its sources change). */
export function paint(message: Element, sources: MessageSources): { painted: Painted[]; clear: () => void } {
  install()
  const painted: Painted[] = [
    ...sources.comments.flatMap(source => { const range = rangeOf(message, source); return range ? [{ source, range, kind: 'comment' as const }] : [] }),
    ...sources.chats.flatMap(source => { const range = rangeOf(message, source); return range ? [{ source, range, kind: 'chat' as const }] : [] })
  ]
  for (const entry of painted) (entry.kind === 'comment' ? comment : chat)?.add(entry.range)
  return { painted, clear: () => { for (const entry of painted) (entry.kind === 'comment' ? comment : chat)?.delete(entry.range) } }
}
