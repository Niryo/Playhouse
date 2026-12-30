/**
 * The standalone chat's parallel pages (ParallelChatBubbles): questions sent in parallel each run
 * on a new page in a bubble beside the chat while the chat goes on. A bubble answers, then closes
 * back into the chat at its placeholder, a dashed row where the question was asked: after the
 * turn it was sent beside, moved back to the start of that turn's page when the page went on, and
 * never past the start of the newest page (parallelChatBubbleInsertion). The bubbles are stored,
 * so they survive a relaunch; a send that fails before its bubble exists gives its text back.
 */
import type { ChatBubble, ConversationMessage } from '../../../api'
import type { ChatPages } from './pages.svelte'

export type PendingBubble = { key: string; prompt: string }

/** Where a bubble's placeholder goes among the loaded turns: an index into `turnIDs`, or undefined when its anchor isn't loaded. */
export function bubbleInsertion(turnIDs: string[], anchor: string | undefined, pageOf: (turn: string) => string | undefined,
  activePageID: string | undefined): number | undefined {
  // A bubble asked before the chat's first turn has no anchor and goes before it (or into the empty
  // chat); one whose anchor isn't loaded waits for it.
  const at = anchor ? turnIDs.indexOf(anchor) : -1
  if (anchor && at < 0) return undefined
  let insert = at + 1
  const page = anchor ? pageOf(anchor) : undefined
  if (page && insert < turnIDs.length && pageOf(turnIDs[insert]) === page) {
    let start = at
    while (start > 0 && pageOf(turnIDs[start - 1]) === page) start--
    insert = start
  }
  // Never past the start of the active page, or of the trailing turns no page holds yet.
  let limit = turnIDs.length
  while (limit > 0) {
    const previous = pageOf(turnIDs[limit - 1])
    if (previous && previous !== activePageID) break
    limit--
  }
  return Math.min(insert, limit)
}

export class ChatBubbles {
  bubbles = $state.raw<ChatBubble[]>([])
  pending = $state.raw<PendingBubble[]>([])
  openID = $state<string | undefined>()
  closing = $state.raw(new Set<string>())
  /** The alert a refused send or close shows (titled Parallel page). */
  failure = $state<string | undefined>()
  private disposed = false
  private reads = 0

  async refresh() {
    const read = ++this.reads
    const bubbles = await window.playhouse.chatBubbles().catch(() => undefined)
    if (this.disposed || read !== this.reads || !bubbles) return
    this.bubbles = bubbles
    if (this.openID && !bubbles.some(bubble => bubble.id === this.openID)) this.openID = undefined
  }

  /** Send in parallel: a running card at once; the text returns to an empty composer if the send fails before its bubble exists. */
  async send(text: string, contextPages: string[], restore: (text: string) => void) {
    const pending = { key: crypto.randomUUID(), prompt: text.trim() }
    this.pending = [...this.pending, pending]
    const result = await window.playhouse.sendChatBubble(text, contextPages)
    this.pending = this.pending.filter(item => item.key !== pending.key)
    if (this.disposed) return
    if (!result.ok) {
      this.failure = result.message
      restore(text)
      return
    }
    if (result.value && !this.bubbles.some(bubble => bubble.id === result.value!.id)) this.bubbles = [...this.bubbles, result.value]
    await this.refresh()
  }

  async close(id: string, closed: () => void) {
    this.closing = new Set([...this.closing, id])
    const result = await window.playhouse.closeChatBubble(id)
    this.closing = new Set([...this.closing].filter(item => item !== id))
    if (this.disposed) return
    if (!result.ok) this.failure = result.message
    else {
      if (this.openID === id) this.openID = undefined
      closed()
    }
    await this.refresh()
  }

  /** Each placeholder's place: before a message (by ID), or at the end. */
  placements(messages: ConversationMessage[], pages: ChatPages): { before: Map<string, ChatBubble[]>; end: ChatBubble[] } {
    const turnIDs: string[] = []
    const firstMessage = new Map<string, string>()
    for (const message of messages) {
      if (!message.turnID || firstMessage.has(message.turnID)) continue
      turnIDs.push(message.turnID)
      firstMessage.set(message.turnID, message.id)
    }
    const before = new Map<string, ChatBubble[]>()
    const end: ChatBubble[] = []
    for (const bubble of this.bubbles) {
      const insert = bubbleInsertion(turnIDs, bubble.anchorTurnID, turn => pages.turns[turn], pages.activePageID)
      if (insert === undefined) continue
      if (insert >= turnIDs.length) { end.push(bubble); continue }
      const id = firstMessage.get(turnIDs[insert])!
      before.set(id, [...(before.get(id) ?? []), bubble])
    }
    return { before, end }
  }

  dispose() { this.disposed = true }
}
