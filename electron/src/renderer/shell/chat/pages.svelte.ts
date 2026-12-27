/**
 * The standalone chat's pages as its window shows them (ConversationChatPageNavigation,
 * ChatPageAnchorsModel): which page each turn was filed on, so a separator titles the first
 * message of each page and offers Recall; the page labels beside the transcript, the newest ten
 * first and older ones ten at a time, or those whose title matches the search; the page at the top
 * of the view, which its label marks current; the pages the next message recalls; and whether it
 * starts a new page. Messages read it through context.
 */
import { getContext, setContext } from 'svelte'
import type { ChatPage, ConversationMessage } from '../../../api'
import type { TranscriptStore } from '../../conversation/store.svelte'
import type { ChatBubble } from '../../../api'
import type { ChatBubbles } from './bubbles.svelte'

export const labelBatch = 10
/** How far the open labels push the messages right, and widen the chat (ChatPageAnchorsLayout.pushWidth). */
export const anchorsPushWidth = 16 + 112 + 12 - 28
const key = Symbol('chat-pages')

export type Separator = { page: ChatPage; canRecall: boolean }

export class ChatPages {
  /** The page each turn was filed on, by turn ID. */
  turns = $state.raw<Record<string, string>>({})
  /** The chat's newest page (the first of an unfiltered list), which a turn sent with New page starts. */
  newestPageID = $state<string | undefined>()
  /** Every page the separators and labels named, by ID. */
  known = $state.raw<Record<string, ChatPage>>({})
  /** The labels, oldest first (reversed from the newest-first list), without empty pages. */
  labels = $state.raw<ChatPage[]>([])
  hasOlder = $state(false)
  limit = $state(labelBatch)
  search = $state('')
  /** The page a jump is reading (its label shows loading). */
  loadingPageID = $state<string | undefined>()
  recalled = $state.raw<ChatPage[]>([])
  /** The next message starts a new page (the New page control above the composer). */
  startsNewPage = $state(false)
  private disposed = false
  private reads = 0

  constructor(private readonly store: TranscriptStore, private readonly bubbles?: ChatBubbles) {}

  /**
   * Each turn's page: where it was filed, and for the newest turn, not filed yet while it runs, the
   * newest page when nothing is filed on that page yet: the page a New page send started, whose
   * separator stays above the running turn as the native composer moves it there.
   */
  readonly turnPages: Record<string, string> = $derived.by(() => {
    const newest = this.newestPageID
    const latestTurn = this.store.latestTurnID
    if (!newest || !latestTurn || this.turns[latestTurn] || Object.values(this.turns).includes(newest)) return this.turns
    return { ...this.turns, [latestTurn]: newest }
  })

  /** The parallel pages' placeholders: before a message, or after the last one. */
  readonly placeholders: { before: Map<string, ChatBubble[]>; end: ChatBubble[] } = $derived.by(() =>
    this.bubbles ? this.bubbles.placements(this.store.messages, this) : { before: new Map(), end: [] })
  readonly lastMessageID: string | undefined = $derived.by(() => this.store.messages.at(-1)?.id)

  /** The page a message's turn was filed on. */
  pageOf(message: ConversationMessage | undefined): string | undefined {
    return message?.turnID ? this.turnPages[message.turnID] : undefined
  }

  /** The page of the newest turn, which isn't recalled (activeChatPageID). */
  readonly activePageID: string | undefined = $derived.by(() => {
    // The conversation's newest turn, which an earlier page's window doesn't hold.
    const turnID = this.store.latestTurnID
    return turnID ? this.turnPages[turnID] : undefined
  })

  /** A separator above the first message of each page (transcriptPageSeparators). */
  readonly separators: Map<string, Separator> = $derived.by(() => {
    const out = new Map<string, Separator>()
    let previous: string | undefined
    const responding = this.store.watching || this.store.turnActive
    for (const message of this.store.messages) {
      if (!message.turnID) continue
      const pageID = this.turnPages[message.turnID]
      if (!pageID || pageID === previous) { previous = pageID ?? previous; continue }
      previous = pageID
      const page = this.known[pageID]
      if (page) out.set(message.id, { page, canRecall: !responding && pageID !== this.activePageID })
    }
    return out
  })

  /** The page at the top of the view: its message's, or the nearest earlier message's that has one. */
  readonly currentPageID: string | undefined = $derived.by(() => {
    const messages = this.store.messages
    const top = this.store.topMessageID
    let index = top ? messages.findIndex(message => message.id === top) : messages.length - 1
    for (; index >= 0; index--) {
      const page = this.pageOf(messages[index])
      if (page) return page
    }
    return undefined
  })

  /** Reads the turns' pages and the labels again (a turn filed, a page closed into the chat). */
  async refresh() {
    const read = ++this.reads
    const query = this.search.trim()
    const [turns, pages] = await Promise.all([
      window.playhouse.chatPageTurns().catch(() => undefined),
      window.playhouse.chatPages(this.limit + 1, query || undefined).catch(() => undefined)
    ])
    if (this.disposed || read !== this.reads) return
    const known = { ...this.known }
    if (pages) {
      for (const page of pages) known[page.id] = page
      this.hasOlder = pages.length > this.limit
      this.labels = pages.slice(0, this.limit).filter(page => page.messageCount > 0).reverse()
      if (!query) this.newestPageID = pages[0]?.id
    }
    if (turns) {
      this.turns = turns
      // A page a separator names that the labels didn't list (an older one) is read once.
      const missing = [...new Set(Object.values(turns))].filter(id => !known[id])
      for (const page of await Promise.all(missing.slice(0, 50).map(id => window.playhouse.chatPage(id).catch(() => null)))) {
        if (page) known[page.id] = page
      }
    }
    if (!this.disposed) this.known = known
  }

  /**
   * A board change: reads only the newest pages, and the whole chat's turn map only when one of
   * them changed (filed, renamed, closed or grown), so unrelated board changes cost one small read.
   */
  async refreshIfPagesChanged() {
    const query = this.search.trim()
    const pages = await window.playhouse.chatPages(this.limit + 1, query || undefined).catch(() => undefined)
    if (this.disposed || !pages) return
    const signature = (page: ChatPage) => `${page.id}|${page.title}|${page.messageCount}|${page.closedAt ?? ''}`
    if (pages.some(page => { const known = this.known[page.id]; return !known || signature(known) !== signature(page) })) await this.refresh()
  }

  /** Ten more labels, older ones, as the column is scrolled up (loadOlder). */
  async loadOlder() {
    if (!this.hasOlder) return
    this.limit += labelBatch
    await this.refresh()
  }

  /** Searching starts over from the newest ten matches. */
  async setSearch(text: string) {
    this.search = text
    this.limit = labelBatch
    await this.refresh()
  }

  /**
   * Shows a page from its first message (jumpToChatPage): a page whose first message is loaded
   * without reading it again, any other read as its own window. Either way the transcript shows
   * that page's window and what follows it a window at a time, reporting the earlier view, as the
   * native transcript renders a page's window instead of every message after it.
   */
  async jump(pageID: string) {
    const loaded = this.store.messages.find(message => this.pageOf(message) === pageID)
    // Only the page's own first message starts its window; a page loaded from its middle is read.
    const first = loaded && this.store.messages.indexOf(loaded) > 0 || this.store.earlierCount === 0 ? loaded : undefined
    this.loadingPageID = pageID
    try {
      await this.store.showPage(pageID, first?.id)
    } finally {
      if (this.loadingPageID === pageID) this.loadingPageID = undefined
    }
  }

  recall(page: ChatPage) {
    if (!this.recalled.some(item => item.id === page.id)) this.recalled = [...this.recalled, page]
    void this.store.showLatest()
  }
  forget(pageID: string) { this.recalled = this.recalled.filter(page => page.id !== pageID) }

  dispose() { this.disposed = true }
}

export function setChatPages(pages: ChatPages) { setContext(key, pages) }
export function getChatPages(): ChatPages | undefined { return getContext<ChatPages | undefined>(key) }
