/**
 * A task conversation's comments and side chats (TaskConversationView's annotations and the
 * SideChatStore's saved chats): the unsent comments saved with the draft (task comments), the sent
 * ones each message carried, the saved side chats, and the reader's current selection with the
 * action it opened (the selection pill, the comment popover or the side chat bubble). Unsent
 * comments save as they change; sent ones are read-only. Messages read it through context to
 * color their commented text and resolve their reply's comment labels.
 */
import { getContext, setContext } from 'svelte'
import type { Annotation, CommentSource, SideChat } from '../../api'
import { sameSource, sentComments, type TextSelection } from './comments'
import type { TranscriptStore } from './store.svelte'

export type SelectionAction = 'comment' | 'sideChat'
/** A side chat exchange in progress or done (SideChatStore's run): its messages, the reply streaming in, and any failure. */
export type SideChatRun = {
  key: string; sideChatID?: string; source?: CommentSource; selectedText: string
  messages: { isUser: boolean; text: string }[]; responding: boolean; streaming: string; error?: string
}
/** A selection the reader made, or reopened from highlighted text with what it already holds. */
export type OpenSelection = TextSelection & { sideChatID?: string; runKey?: string }

const key = Symbol('comments')

export class CommentState {
  /** Unsent comments, saved with the task's draft. */
  pending = $state.raw<Annotation[]>([])
  sideChats = $state.raw<SideChat[]>([])
  selection = $state.raw<OpenSelection | undefined>()
  action = $state<SelectionAction | undefined>()
  /** Side chat runs by key: the saved chat's ID once it has one, else a pending key. */
  runs = $state.raw<Record<string, SideChatRun>>({})
  /** The side chat the open bubble shows, by run key. */
  shownChat = $state<string | undefined>()
  /** Comments of a send still running, which leave the chip as soon as they are sent. */
  private inFlightIDs = $state.raw(new Set<string>())
  private saving: Promise<unknown> = Promise.resolve()
  /** How many saves were queued, so a read can tell one was made while it ran. */
  private writes = 0
  private disposed = false

  readonly taskID: string
  private readonly store: TranscriptStore | undefined
  /** A Done task's or a bubble's view adds no comments; sent ones still open read-only. */
  readonly readOnly: () => boolean
  constructor(taskID: string, store: TranscriptStore | undefined, readOnly: () => boolean) {
    this.taskID = taskID
    this.store = store
    this.readOnly = readOnly
  }

  /** The comments sent messages carried, rebuilt read-only from the history (restoreAnnotations). */
  readonly sent: Annotation[] = $derived.by(() => (this.store?.messages ?? []).flatMap(message => message.role !== 'user' ? [] :
    sentComments(message.text).flatMap((item, index) => item.source
      ? [{ id: `sent-${message.id}-${index}`, ...item.source, text: item.text, comment: item.comment, pending: false }]
      : [])))
  /** Every comment, sent ones first; an unsent duplicate of a sent one is left out (PersistedAnnotations.restored). */
  readonly all: Annotation[] = $derived([...this.sent, ...this.pending.filter(item =>
    !this.sent.some(sent => sameSource(sent, item) && sent.comment === item.comment && sent.text === item.text))])
  readonly unsent: Annotation[] = $derived(this.pending.filter(item => !this.inFlightIDs.has(item.id)))

  /**
   * Reads the saved comments and side chats. The read queues behind the saves already made, and a
   * save made while it runs wins, so a comment added just now is never replaced by an older list.
   */
  async load() {
    const writes = this.writes
    const [comments, chats] = await Promise.all([
      this.serially(() => window.playhouse.comments(this.taskID), false).catch(() => undefined),
      window.playhouse.sideChats(this.taskID).catch(() => undefined)
    ])
    if (this.disposed) return
    if (comments && writes === this.writes) this.pending = comments.filter(item => item.pending)
    if (chats) this.sideChats = chats
  }

  async reloadSideChats() {
    const chats = await window.playhouse.sideChats(this.taskID).catch(() => undefined)
    if (chats && !this.disposed) this.sideChats = chats
  }

  /** Comment and side chat ranges of one message: purple for answered side chats, orange for comments. */
  sourcesOf(messageID: string): { comments: CommentSource[]; chats: CommentSource[] } {
    return {
      comments: this.all.filter(item => item.messageID === messageID),
      // A question still being answered colors its text at once, as its pending run is listed.
      chats: [...this.sideChats.filter(chat => chat.source?.messageID === messageID && chat.messages.length).map(chat => chat.source!),
        ...Object.values(this.runs).filter(run => !run.sideChatID && run.source?.messageID === messageID).map(run => run.source!)]
    }
  }

  /** The comments a reply answers: those of the nearest user message before it (responseAnnotationReferences). */
  references(replyID: string): { text: string; comment: string }[] {
    const messages = this.store?.messages ?? []
    const index = messages.findIndex(message => message.id === replyID)
    for (let at = index - 1; at >= 0; at--) {
      if (messages[at].role === 'user') return sentComments(messages[at].text).map(({ text, comment }) => ({ text, comment }))
    }
    return []
  }

  /** The comment the popover edits: the last unsent one on exactly this text, unless the view is read-only. */
  editable(source: CommentSource): Annotation | undefined {
    if (this.readOnly()) return undefined
    return this.pending.filter(item => sameSource(item, source)).at(-1)
  }
  /** The last other comment on this text, shown read-only above the field. */
  sentOn(source: CommentSource): Annotation | undefined {
    const editable = this.editable(source)
    return this.all.filter(item => sameSource(item, source) && item.id !== editable?.id).at(-1)
  }
  /** A side chat about exactly this text whose first answer hasn't come yet (its run has no saved chat). */
  pendingRunOn(source: CommentSource): SideChatRun | undefined {
    return Object.values(this.runs).filter(run => !run.sideChatID && run.source && sameSource(run.source, source)).at(-1)
  }
  /** The last answered side chat about exactly this text (withSavedNotes). */
  sideChatOn(source: CommentSource): SideChat | undefined {
    return this.sideChats.filter(chat => chat.source && sameSource(chat.source, source) && chat.messages.length).at(-1)
  }

  open(selection: OpenSelection, action?: SelectionAction) {
    this.selection = selection
    this.action = action
  }
  dismiss() {
    this.selection = undefined
    this.action = undefined
  }

  add(selection: OpenSelection, comment: string) {
    // Only the range: a source reopened from a sent comment is that comment, whose ID and text aren't this one's.
    const { messageID, blockID, startOffset, endBlockID, endOffset } = selection.source
    this.pending = [...this.pending, {
      id: crypto.randomUUID().toUpperCase(), messageID, blockID, startOffset, endBlockID, endOffset,
      text: selection.text, comment: comment.trim(), pending: true
    }]
    this.dismiss()
    window.getSelection()?.removeAllRanges()
    void this.persist()
  }

  async edit(id: string, comment: string) {
    const text = comment.trim()
    this.pending = text ? this.pending.map(item => item.id === id ? { ...item, comment: text } : item) : this.pending.filter(item => item.id !== id)
    this.dismiss()
    await this.serially(() => window.playhouse.editComment(this.taskID, id, text))
  }

  /** The chip's Discard comments badge: every unsent comment goes at once. */
  discardAll() {
    this.pending = this.pending.filter(item => this.inFlightIDs.has(item.id))
    this.dismiss()
    void this.persist()
  }

  /** Saves the unsent comments that aren't being delivered (persistPendingAnnotations). */
  persist() {
    const comments = this.pending.filter(item => !this.inFlightIDs.has(item.id))
    return this.serially(() => window.playhouse.saveComments(this.taskID, comments))
  }

  /**
   * A send takes the unsent comments: they leave the chip at once and the draft's saved list,
   * and return (appended) only when the send fails without delivering them.
   */
  take(): Annotation[] {
    const taken = this.unsent
    this.inFlightIDs = new Set([...this.inFlightIDs, ...taken.map(item => item.id)])
    void this.persist()
    return taken
  }
  delivered(taken: Annotation[], sent: boolean) {
    const ids = new Set(taken.map(item => item.id))
    this.inFlightIDs = new Set([...this.inFlightIDs].filter(id => !ids.has(id)))
    if (sent) this.pending = this.pending.filter(item => !ids.has(item.id))
    else void this.serially(() => window.playhouse.saveComments(this.taskID, taken, true))
  }

  /** The run a bubble shows: the saved chat's, or the one its first question started. */
  run(key: string | undefined): SideChatRun | undefined { return key ? this.runs[key] : undefined }

  /**
   * Sends one side chat message (SideChatStore.send): the first carries the selection and its
   * source, later ones continue the saved chat. The run lives here, so it keeps answering after
   * its bubble closes; a reply that arrives with no bubble showing it closes its live session.
   * `choice` is the bubble's own model and effort, which never change the task's.
   */
  async sendSideChat(selection: OpenSelection, key: string | undefined, text: string, choice: { model?: string; effort?: string } = {}): Promise<string> {
    const saved = selection.sideChatID ? this.sideChats.find(chat => chat.id === selection.sideChatID) : undefined
    const existing = this.run(key)
    const sideChatID = existing?.sideChatID ?? selection.sideChatID
    const runKey = key ?? sideChatID ?? `pending-side-chat-${crypto.randomUUID()}`
    const history = existing?.messages ?? saved?.messages ?? []
    const update = (change: Partial<SideChatRun>) => {
      const current = this.runs[runKey]
      if (current) this.runs = { ...this.runs, [runKey]: { ...current, ...change } }
    }
    this.runs = {
      ...this.runs,
      [runKey]: {
        key: runKey, sideChatID, source: selection.source, selectedText: existing?.selectedText ?? saved?.selectedText ?? selection.text,
        messages: [...history, { isUser: true, text }], responding: true, streaming: '', error: undefined
      }
    }
    const model = choice.model ?? saved?.modelID, effort = choice.effort ?? saved?.effort
    const result = await window.playhouse.sideChat(sideChatID
      ? { taskID: this.taskID, message: text, sideChatID, model, effort }
      : { taskID: this.taskID, message: text, selection: selection.text, source: selection.source, model, effort },
    delta => update({ streaming: (this.runs[runKey]?.streaming ?? '') + delta }))
    if (this.disposed) return runKey
    if (!result.ok) {
      update({ responding: false, streaming: '', error: result.message })
      return runKey
    }
    const chat = result.value.sideChat
    update({ sideChatID: result.value.sideChatID, responding: false, streaming: '', messages: chat.messages })
    this.sideChats = [...this.sideChats.filter(item => item.id !== chat.id), chat]
    if (this.shownChat !== runKey) void window.playhouse.closeSideChat(this.taskID, result.value.sideChatID).catch(() => {})
    return runKey
  }

  /** Closing the bubble of an idle chat closes its live session (SideChatStore). */
  closeBubble() {
    const run = this.run(this.shownChat)
    this.shownChat = undefined
    if (run?.sideChatID && !run.responding) void window.playhouse.closeSideChat(this.taskID, run.sideChatID).catch(() => {})
  }

  private serially<T>(operation: () => Promise<T>, write = true): Promise<T> {
    if (write) this.writes += 1
    const next = this.saving.then(operation, operation)
    this.saving = next.catch(() => undefined)
    return next
  }

  dispose() { this.disposed = true }
}

export function setComments(state: CommentState | undefined) { setContext(key, state) }
export function getComments(): CommentState | undefined { return getContext<CommentState | undefined>(key) }
