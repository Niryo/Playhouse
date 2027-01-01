/**
 * A conversation's transcript state, kept for recently opened conversations (transcriptFor), read a page at a time from the daemon's
 * store, as the native window pages it (ConversationStateHandling, ConversationTranscriptNavigation):
 * the newest 80 messages on open (with the task the read reconciled), the next 80 before the
 * oldest loaded one as the reader nears the top, and the newest page again whenever the store
 * changes or a followed turn ends. A turn running while the view is open streams in through the
 * daemon's conversation watch (the same updates a window that didn't send it gets natively).
 * Expanded rows, loaded tool-call groups and loaded images live here, so a row scrolled out of
 * the virtualizer's range and back keeps its state.
 */
import { SvelteMap, SvelteSet } from 'svelte/reactivity'
import type { Snippet } from 'svelte'
import type { ConversationActivity, ConversationEvent, ConversationRuntime, ConversationMessage, ConversationPage, Goal, Task, UserInputRequest } from '../../api'
import { goalAchievements, goalCompletionAnchor, goalIsRecorded, recordGoal, reconcileGoalGeneration, type GoalAchievement } from './goalAchievements'
import { buildTimeline, isActive, isAutomatic, latestTurnStartIndex, type Timeline } from './timeline'

/** ConversationHistory.windowPageSize. */
export const pageSize = 80
/** TaskConversationView.openedConversationMessageCount. */
const openedMessageCount = 6
/** The messages a jump to an already loaded chat page renders from its first one (chatPageInitialMessageCount). */
const chatPageInitialMessageCount = 6

export class TranscriptStore {
  messages = $state.raw<ConversationMessage[]>([])
  /**
   * A row another view draws at the transcript's end, scrolled with the messages: the composer's
   * question form, as native renders ConversationUserInputForm inline below the newest turn.
   */
  trailing = $state.raw<{ key: string; render: Snippet } | undefined>()
  timelineActivities = $state.raw<ConversationActivity[]>([])
  activities = $state.raw<ConversationActivity[]>([])
  toolCallCounts = $state.raw<Record<string, number>>({})
  boundaries = $state.raw<ConversationPage['providerBoundaries']>([])
  /** Messages the store has before the oldest loaded one. */
  earlierCount = $state(0)
  /**
   * Messages after the newest loaded one while an earlier chat page is shown on its own (a jump
   * to a page reads only its window, mergeChatPageWindow); 0 at the newest messages.
   */
  laterCount = $state(0)
  /** The newest turn's folded commentary, counted as an earlier page took its place. */
  private newestFoldedCount = $state(0)
  /** A message the transcript scrolls to the top of the view (a page jump), or the bottom; the nonce repeats one. */
  scrollRequest = $state.raw<{ messageID?: string; nonce: number } | undefined>()
  /** The message at the top of the view, which the chat's page labels mark current. */
  topMessageID = $state<string | undefined>()
  private loadingNewer = false
  /** The first read answered (the loading state ends). */
  loaded = $state(false)
  failed = $state('')
  loadingOlder = $state(false)
  /** A turn is streaming into this view. */
  watching = $state(false)
  /** The task as the last read reconciled it. */
  task = $state.raw<Task | undefined>()
  /** Raised when a Goal turn starts or ends on this task's Codex thread (goal.turnRevision): the Goal is read again. */
  goalRevision = $state(0)
  /** When the followed turn began streaming here (the disclosure's Working for). */
  respondingSince = $state<number | undefined>()
  private get respondingKey() { return `playhouse.responseStartedAt.${this.taskID}` }
  /** The turn's start is kept while it runs, so a reopened task's Working for goes on counting (responseStartedAt). */
  private beginResponding() {
    this.respondingSince ??= Number(globalThis.localStorage?.getItem(this.respondingKey)) || Date.now()
    globalThis.localStorage?.setItem(this.respondingKey, String(this.respondingSince))
  }
  private endResponding() {
    this.respondingSince = undefined
    globalThis.localStorage?.removeItem(this.respondingKey)
  }
  /** Rows the reader expanded, by row key (`call:<id>`, `group:<id>`, `notice:<text>`, `disclosure`). */
  readonly expanded = new SvelteSet<string>()
  readonly collapsed = new SvelteSet<string>()
  /** Loaded images of messages a read deferred them for, by message. */
  readonly images = new SvelteMap<string, string[]>()
  /** A deferred tool group's loaded calls and next offset, by its summary activity. */
  readonly groupCalls = new SvelteMap<string, { calls: ConversationActivity[]; next?: number; failed?: boolean; loading?: boolean }>()
  /** Each provider's saved model names by model ID, which label its replies (assistantLabel). */
  readonly modelNames = new SvelteMap<string, ReadonlyMap<string, string>>()
  private requestedModels = new Set<string>()
  /** A store change or turn event made the transcript change size (for scroll anchoring). */
  revision = $state(0)
  /** The agent's question waiting for an answer, from the newest read or a live update. */
  userInputRequest = $state.raw<UserInputRequest | undefined>()
  /** Codex's asynchronous questions already answered, by message ID. */
  answeredAsync = $state.raw<string[]>([])
  /** Sends the composer has in flight, whose prompts show before the store records them. */
  localSends = $state(0)
  /** Counts questions the composer sent here, so the transcript presents each once (presentNewlySentQuestion). */
  sentQuestions = $state(0)
  /** An approval the provider requested and Playhouse denied (action_notice), until the next send. */
  actionNotice = $state('')

  private disposed = false
  /** Ends the effect root the store was created in (transcriptFor). */
  destroyRoot?: () => void
  private stopWatch?: () => void
  private refreshTimer?: ReturnType<typeof setTimeout>
  /** Re-reads a running turn's history that can't be watched (followHistory), about once a second. */
  private historyTimer?: ReturnType<typeof setTimeout>
  private imageRequests = new Set<string>()
  private imageTimer?: ReturnType<typeof setTimeout>
  private streamID?: string
  private stopRuntime?: () => void
  /**
   * The daemon runs a turn of this task (its runtime state), which the view shows as responding
   * even before, or without, a watch delivering it (a Goal's self-started turn), as natively.
   */
  private recoveredTurn = $state<string>()
  stopping = $state(false)
  turnActive = $state(false)
  private seenRevision?: number
  /** The daemon's revision of this conversation (conversationRevisions), which any caller's change raises. */
  conversationRevision = $state(0)
  /** The turn waiting on background work for the reader's reply (waitingReplyTurnID), if any. */
  waitingReplyTurnID = $state<string | undefined>()
  private seenUnstreamed?: number
  private observedRuntime = false
  /** Messages this view streamed (live or given their item id by the stream), until a read records them. */
  private streamed = new Set<string>()
  private seenConnection?: number
  private seenGoalTurns?: string
  private seenGoalObserved = false
  private seenGoalTurnEnds?: number
  private seenGoalState = 0
  private reads = 0
  /** The newest page's latest read, which a read it overtook waits for. */
  private newestRead?: { read: number; shown: Promise<void> }
  /** The read whose task record is shown: an opening read that answers late never replaces a newer one's. */
  private taskRead = 0
  /** The watch waits for a turn another process holds (awaiting_turn). */
  private awaitingHeldTurn = false

  /** Set for the standalone chat, whose turns the daemon doesn't stream (followHistory). */
  historyOnly = false
  /** The chat's newest turn as last seen with the newest messages loaded, kept while an earlier window shows. */
  private newestTurnID = $state<string | undefined>()

  /**
   * The conversation's newest turn (activeChatPageID reads its page): the loaded messages' last
   * turn, or, while an earlier window is shown on its own, the one last seen with the newest messages.
   */
  get latestTurnID(): string | undefined {
    return this.laterCount === 0 ? lastTurnID(this.messages) : this.newestTurnID
  }

  /**
   * Steers shown before the provider recorded them (TaskConversationView.liveSteerMessageIDs):
   * they continue the running turn, so its work stays above them. Recorded copies carry the turn.
   */
  liveSteerIDs: ReadonlySet<string> = $state(new Set<string>())

  /** Met goals' rows, from the app's preferences (goalAchievementTimelineEntries). */
  goalAchievements = $state.raw<GoalAchievement[]>([])

  constructor(readonly taskID: string) {
    this.goalAchievements = goalAchievements(taskID.toUpperCase())
  }

  private startsEmpty = false
  /**
   * A conversation New Task just created: it has no history yet, so it shows its empty state at
   * once, with no read, and its first turn (the composer's messages, the question form) shows
   * here as it is sent, as the native window keeps one transcript from the first send on.
   */
  startEmpty() {
    if (this.loaded) return
    this.loaded = true
    this.startsEmpty = true
  }

  /** The turn Codex ended since the goal was last seen unmet (turnCompletedTurnID): the one that met it. */
  completedGoalTurnID: string | undefined
  /** The turn that met the goal is still running; one that started after it (a queued follow-up) doesn't count for Codex, which names the turn. */
  goalTurnPending(provider: string): boolean {
    // Codex names the turn that ended, in the state that says so; a Claude goal is met by a turn
    // that has ended and been read.
    return provider === 'codex' ? !this.completedGoalTurnID && (this.turnActive || this.watching)
      : this.turnActive || this.watching || this.localSends > 0
  }

  /** Whether this goal's achievement has its row already. */
  goalIsRecorded(goal: Goal): boolean { return goalIsRecorded(this.taskID.toUpperCase(), goal) }

  /**
   * Keeps the goal's generation and, once it is met, records its "Goal achieved" row once after
   * the turn that met it (refreshGoalAfterTurn; on open, fallbackGoalCompletionAnchorID).
   * While that turn has not ended (goalTurnPending) its answer may be missing: with `waitsForTurn` only the
   * generation is kept until the turn ends. Returns false then, and the caller notes it again.
   */
  noteGoal(goal: Goal, completedTurnID?: string, waitsForTurn = false): boolean {
    if (goal.status === 'complete' && waitsForTurn) {
      reconcileGoalGeneration(this.taskID.toUpperCase(), goal)
      return false
    }
    // A streamed message gets another ID once it is recorded, which would leave the row without its anchor.
    const recorded = this.messages.filter(message => !this.streamed.has(message.id))
    const next = recordGoal(this.taskID.toUpperCase(), goal, () => goalCompletionAnchor(recorded, goal, completedTurnID))
    if (next) this.goalAchievements = next
    return true
  }

  // An earlier page shown on its own never holds the newest turn (isBrowsingEarlierMessages), so
  // that turn's live calls and responding state stay off its window until the reader returns.
  timeline: Timeline = $derived(buildTimeline({
    messages: this.messages, timelineActivities: this.timelineActivities, activities: this.laterCount > 0 ? [] : this.activities,
    toolCallCounts: this.toolCallCounts, providerBoundaries: this.boundaries, goalAchievements: this.goalAchievements, earlierCount: this.earlierCount,
    stopping: this.stopping, recoveredTurn: this.recoveredTurn, responding: !this.stopping && this.laterCount === 0 && (this.watching || this.turnActive), continuingIDs: this.liveSteerIDs
  }))

  /** Whether the newest turn has more messages than a conversation opens on, so it opens at its end (openingWindowStartID). */
  get opensAtEnd(): boolean {
    const { shown, latestTurnStartID } = this.timeline
    const start = shown.findIndex(message => message.id === latestTurnStartID)
    return start >= 0 && shown.length - start > openedMessageCount
  }

  /** The scroll view's accessibility value: "Showing latest 80 of 200 messages" (TaskConversationTranscriptView). */
  get summary(): string {
    if (!this.loaded) return 'Loading conversation history'
    // The newest turn's folded commentary isn't a message of the transcript (conversationMessages).
    if (this.laterCount > 0) return `Showing earlier ${this.messages.length} of ${this.messages.length + this.earlierCount + this.laterCount - this.newestFoldedCount} messages`
    const shown = this.timeline.shown.length
    return `Showing latest ${shown} of ${shown + this.earlierCount} messages`
  }

  /**
   * Opens the conversation: the newest page and the task it reconciled, then follows a running
   * turn. A store reopened from the cache shows what it had at once and reads the newest page in
   * the background, as the native window shows a conversation it read before without waiting.
   */
  async open() {
    this.goalAchievements = goalAchievements(this.taskID.toUpperCase())
    this.stopRuntime ??= window.playhouse.onConversationRuntime(runtime => this.runtimeChanged(runtime))
    if (this.startsEmpty) {
      // A brand-new task has no history to read: it follows its first turn from here.
      this.startsEmpty = false
      this.follow()
      return
    }
    if (this.loaded && !this.failed) {
      await this.refresh(true)
      return
    }
    const result = await window.playhouse.history(this.taskID, { limit: pageSize, includeTask: true })
    if (this.disposed) return
    if (!result.ok) {
      this.failed = result.message
      this.loaded = true
      return
    }
    this.apply(result.value, 'replace')
    this.loaded = true
    this.follow()
  }

  /** The next older page, before the oldest loaded message; a message that is gone reloads the newest page. */
  async loadOlder() {
    if (this.loadingOlder || this.earlierCount <= 0 || !this.messages.length) return
    this.loadingOlder = true
    const before = this.messages[0].id
    try {
      const result = await window.playhouse.history(this.taskID, { limit: pageSize, before })
      // A jump or Latest replaced the messages meanwhile: what this read found no longer joins them.
      if (this.disposed || this.messages[0]?.id !== before) return
      if (result.ok) this.apply(result.value, 'prepend')
      else if (result.code === 'not_found') await this.refresh()
    } finally {
      this.loadingOlder = false
    }
  }

  /**
   * Shows a standalone chat page from its first message (ConversationChatPageNavigation.jump):
   * a page already loaded scrolls there; otherwise only the page's window is read, with what lies
   * before and after it counted, and scrolling down reads on from its end.
   */
  async showPage(pageID: string, firstMessageID?: string) {
    if (this.laterCount === 0) {
      this.newestTurnID = lastTurnID(this.messages)
      this.newestFoldedCount = this.timeline.progress.length
    }
    // A page among the loaded messages is shown without reading it again, unless an earlier page's
    // window ends inside it: the rest of the page would be missing below its first messages.
    const at = this.messages.findIndex(message => message.id === firstMessageID)
    let first = at >= 0 && (this.laterCount === 0 || at + chatPageInitialMessageCount <= this.messages.length) ? firstMessageID : undefined
    if (!first) {
      const read = ++this.reads
      const result = await window.playhouse.history(this.taskID, { limit: 40, page: pageID })
      if (this.disposed || read !== this.reads) return
      if (!result.ok) {
        if (result.code === 'not_found') await this.showLatest()
        return
      }
      this.apply(result.value, 'replace')
      this.laterCount = result.value.laterMessageCount ?? 0
      first = result.value.messages[0]?.id
    }
    if (first) this.presentPageWindow(first)
    this.scrollRequest = { messageID: first, nonce: (this.scrollRequest?.nonce ?? 0) + 1 }
  }

  /**
   * presentChatPage: the newest turn's page shows as the latest turn; any other page as a window of
   * its first messages that reads on as the reader scrolls, so what follows it counts as later
   * messages, even when they are loaded (the native rendered window ends there).
   */
  private presentPageWindow(firstMessageID: string) {
    const at = this.messages.findIndex(message => message.id === firstMessageID)
    const end = at + chatPageInitialMessageCount
    // A window that ends before the newest messages never holds the newest turn.
    const startsLatestTurn = this.laterCount === 0 && firstMessageID === this.timeline.latestTurnStartID
    if (at < 0 || startsLatestTurn || end >= this.messages.length) return
    this.reads++
    this.earlierCount += at
    this.laterCount += this.messages.length - end
    this.messages = this.messages.slice(at, end)
    this.revision++
  }

  /** The messages after a shown page's window, read as the reader scrolls toward its end. */
  async loadNewer() {
    if (this.loadingNewer || this.laterCount <= 0 || !this.messages.length) return
    this.loadingNewer = true
    const read = this.reads
    try {
      const result = await window.playhouse.history(this.taskID, { limit: pageSize, after: this.messages[this.messages.length - 1].id })
      if (this.disposed || read !== this.reads) return
      if (!result.ok) {
        if (result.code === 'not_found') await this.showLatest()
        return
      }
      const known = new Set(this.messages.map(message => message.id))
      this.messages = uniqueMessages([...this.messages, ...result.value.messages.filter(message => !known.has(message.id))], 'latest')
      this.timelineActivities = mergeActivities(this.timelineActivities, result.value.timelineActivities)
      this.toolCallCounts = { ...this.toolCallCounts, ...result.value.toolCallCounts }
      this.boundaries = mergeByID(this.boundaries, result.value.providerBoundaries)
      this.laterCount = result.value.laterMessageCount ?? 0
      this.revision++
      this.requestImages(result.value.messages)
    } finally {
      this.loadingNewer = false
    }
  }

  /** Latest and Jump to bottom: the newest messages again, at the bottom. */
  async showLatest() {
    const read = ++this.reads
    const result = await window.playhouse.history(this.taskID, { limit: pageSize })
    if (this.disposed || read !== this.reads || !result.ok) return
    this.laterCount = 0
    this.apply(result.value, 'replace')
    this.scrollRequest = { nonce: (this.scrollRequest?.nonce ?? 0) + 1 }
  }

  /**
   * Re-reads the newest page and merges it into what is loaded (a store change, a finished turn).
   * Only an open reconciles the task with the read (historyOnOpen): a reconcile while a turn is
   * between processes (a reservation just released, a tick about to follow it) would end it.
   */
  refresh(opening = false): Promise<void> {
    // An earlier page shown on its own isn't joined by the newest page: Latest reads it again.
    if (this.laterCount > 0) return Promise.resolve()
    const read = ++this.reads
    const shown = this.readNewest(read, opening)
    this.newestRead = { read, shown }
    return shown
  }

  /**
   * Reads can overlap (a turn ending while another starts); only the latest one applies. One that
   * was overtaken ends with the read that overtook it, so its caller finds the newest page shown.
   */
  private async readNewest(read: number, opening: boolean) {
    const result = await window.playhouse.history(this.taskID, { limit: pageSize, includeTask: opening })
    if (this.disposed) return
    if (read !== this.reads) {
      // Only the opening read brings the reconciled task (a draft saved elsewhere, its provider):
      // a read that overtook it has the newer messages but no task.
      if (opening && result.ok && result.value.task && read > this.taskRead) {
        this.taskRead = read
        this.task = result.value.task
      }
      if (this.newestRead && this.newestRead.read > read) await this.newestRead.shown
      return
    }
    if (!result.ok) return
    if (result.value.task) this.taskRead = read
    this.apply(result.value, 'latest')
    if (!this.watching) this.follow()
  }

  /**
   * The daemon's turn state changed (ConversationStateHandling): a turn this view didn't send
   * starting (a CLI send, a schedule, a reattached turn) reads the page with its prompt and then
   * streams; a turn ending, or a new visible revision, reads the newest page again. While a turn
   * streams here only history written outside the stream is re-read.
   */
  private runtimeChanged(runtime: ConversationRuntime) {
    const key = this.taskID.toUpperCase()
    const active = runtime.activeTaskIDs.some(id => id.toUpperCase() === key)
    // A daemon that has not changed the conversation yet (a fresh one after a restart) lists no
    // revision: that is revision 0, so its first change is still a change.
    const revision = runtime.conversationRevisions[key] ?? 0
    const unstreamed = runtime.unstreamedHistoryRevisions[key] ?? 0
    // The first state seen only sets the baseline: open() already read the page and follows a running turn.
    const first = !this.observedRuntime
    this.observedRuntime = true
    // A turn that settled while the task was closed leaves no start for the next one.
    if (first && !active) globalThis.localStorage?.removeItem(this.respondingKey)
    // A state over a new daemon connection (the daemon restarted) may follow changes this view
    // never heard of, such as output a reattached turn backfilled: read the newest page again.
    const reconnected = !first && runtime.connection !== this.seenConnection
    if (reconnected && this.historyOnly && this.laterCount === 0 && (this.turnActive || active || this.localSends > 0)) {
      this.recoveredTurn = this.messages.at(-1)?.turnID ?? this.messages[lastIndex(this.messages, row => row.role === "user")]?.turnID
    }
    this.seenConnection = runtime.connection
    const started = !first && active && !this.turnActive
    const ended = !active && this.turnActive
    const revised = !first && revision !== this.seenRevision
    const unstreamedRevised = !first && unstreamed !== this.seenUnstreamed
    // A Goal turn Codex started or finished on this task's thread reaches the window through its
    // history (refreshGoalConversation, refreshGoalAfterTurn).
    const thread = this.task?.codexThreadID
    const goalTurns = `${runtime.goal.turnRevision}:${runtime.goal.turnCompletedRevision}`
    // An ordinary turn (a queued follow-up) ends the observation as it starts, and one state can
    // carry both that and the Goal turn's end, so a thread observed until now still counts.
    const observed = !!thread && runtime.goal.observedThreadIDs.includes(thread)
    const goalRevised = !first && goalTurns !== this.seenGoalTurns && (observed || this.seenGoalObserved)
    this.seenGoalObserved = observed
    this.seenGoalTurns = goalTurns
    if (goalRevised && runtime.goal.turnCompletedRevision !== this.seenGoalTurnEnds) this.completedGoalTurnID ??= runtime.goal.turnCompletedTurnID
    this.seenGoalTurnEnds = runtime.goal.turnCompletedRevision
    // A Goal set, updated or cleared on this task's thread by another caller (thread/goal/updated
    // and thread/goal/cleared on the shared app-server) is read again too.
    const goalStateRevised = !first && runtime.goal.stateRevision !== this.seenGoalState && !!thread && runtime.goal.stateThreadID === thread
    this.seenGoalState = runtime.goal.stateRevision
    if (goalRevised || goalStateRevised) this.goalRevision++
    this.turnActive = active
    this.seenRevision = revision
    this.conversationRevision = revision
    this.waitingReplyTurnID = Object.entries(runtime.waitingReplyTurns).find(([id]) => id.toUpperCase() === key)?.[1]
    this.seenUnstreamed = unstreamed
    if (!this.loaded) return
    // The idle watch (follow) joins a turn as it begins, and the daemon marks the turn's prompt
    // as unstreamed history once it records it (read below). Without a watch (one that just
    // ended), the turn is followed and its page read now.
    if (started && !this.stopWatch) {
      this.follow()
      void this.refresh()
    }
    // History the stream doesn't carry (a turn's prompt) is read whether or not the watch has
    // reported the turn yet: the runtime state and the watch arrive on separate connections.
    else if (ended || reconnected || goalRevised || (revised && !this.watching) || unstreamedRevised) this.changed()
  }

  /**
   * A board change (a task's provider, status or prompt written elsewhere): the newest page again,
   * unless a turn streams here, whose updates arrive over the stream (canFollowHistory).
   */
  storeChanged() {
    if (!this.watching) this.changed()
  }

  /**
   * A running turn this window can't watch is followed through its history (followHistory): the
   * newest page about once a second while it runs, and once more after it ends, so output the
   * runtime state didn't announce still shows.
   */
  private followHistory() {
    if (this.historyTimer || this.disposed) return
    const tick = () => {
      this.historyTimer = undefined
      if (this.disposed || !this.stopRuntime || this.watching) return
      const running = this.turnActive
      void this.refresh()
      if (running) this.historyTimer = setTimeout(tick, 1000)
    }
    this.historyTimer = setTimeout(tick, 1000)
  }

  /** A store change: the newest page again, coalesced so a burst of events reads once. */
  private held = 0
  private heldChange = false
  /**
   * A change this window makes itself (a provider switch) is read once, when it is done: the board
   * and revision notices it raises meanwhile wait for the release instead of reading mid-change.
   */
  hold(): () => void {
    this.held++
    let released = false
    return () => {
      if (released) return
      released = true
      this.held--
      if (!this.held && this.heldChange) { this.heldChange = false; this.changed() }
    }
  }

  changed() {
    if (this.held) { this.heldChange = true; return }
    clearTimeout(this.refreshTimer)
    this.refreshTimer = setTimeout(() => void this.refresh(), 150)
  }

  private apply(page: ConversationPage, mode: 'replace' | 'prepend' | 'latest') {
    if (page.task) this.task = page.task
    if (mode !== 'prepend') {
      this.userInputRequest = page.pendingUserInputRequest
      this.answeredAsync = page.answeredAsyncQuestionIDs
    }
    const earlier = page.earlierMessageCount ?? 0
    if (mode === 'prepend') {
      const known = new Set(this.messages.map(message => message.id))
      this.messages = uniqueMessages([...page.messages.filter(message => !known.has(message.id)), ...this.messages], 'prepend')
      this.timelineActivities = mergeActivities(page.timelineActivities, this.timelineActivities)
      this.toolCallCounts = { ...page.toolCallCounts, ...this.toolCallCounts }
      this.boundaries = mergeByID(page.providerBoundaries, this.boundaries)
      this.earlierCount = earlier
    } else {
      // The newest page replaces what it covers; loaded older messages stay above it while it
      // still joins them (its first message is one of them), else the page starts over.
      const first = page.messages[0]
      const start = first ? this.messages.findIndex(message => message.id === first.id) : -1
      const keepsOlder = mode === 'latest' && start > 0
      // A turn still running (watched here, or reported by the daemon while its watch reconnects)
      // keeps the output it streamed that the store hasn't recorded yet.
      const running = mode === 'latest' && (this.watching || this.turnActive || this.awaitingHeldTurn || this.localSends > 0)
      // An automatic notice the turn streamed keeps its streamed identity (and so its expanded
      // state) until the turn ends, even once a read finds it recorded; the read after the turn
      // gives it its history ID.
      const kept: string[] = []
      const messages = running ? page.messages.map(message => {
        if (!isAutomatic(message) || this.messages.some(current => current.id === message.id)) return message
        const streamed = this.messages.find(current => this.streamed.has(current.id) && isAutomatic(current) && current.text === message.text &&
          !page.messages.some(recorded => recorded.id === current.id))
        if (!streamed) return message
        kept.push(streamed.id)
        return { ...message, id: streamed.id }
      }) : page.messages
      page = { ...page, messages }
      const live = running ? this.liveTail(page.messages) : []
      if (!live.length) {
        this.streamed.clear()
        for (const id of kept) this.streamed.add(id)
      }
      // A prompt submitted but not recorded yet (a send still starting its thread) shows as its
      // bubble after the page, unless this window already shows it (submittedPromptBubble).
      const unrecorded = mode === 'latest' || mode === 'replace' ? page.unrecordedSubmittedPrompt : undefined
      const pending = unrecorded && !live.some(message => message.role === 'user' && message.text === unrecorded)
        ? [this.messages.find(message => message.id === submittedPromptID && message.text === unrecorded) ?? liveMessage(submittedPromptID, 'user', unrecorded)]
        : []
      this.messages = uniqueMessages([...(keepsOlder ? this.messages.slice(0, start) : []), ...this.joinLive([...page.messages, ...pending], live)], mode)
      this.timelineActivities = keepsOlder ? mergeActivities(this.timelineActivities, page.timelineActivities) : page.timelineActivities
      this.toolCallCounts = keepsOlder ? { ...this.toolCallCounts, ...page.toolCallCounts } : page.toolCallCounts
      this.boundaries = keepsOlder ? mergeByID(this.boundaries, page.providerBoundaries) : page.providerBoundaries
      this.earlierCount = keepsOlder ? Math.max(0, earlier - start) : earlier
      // Live activities still running stay until the page brings their recorded copies; finished
      // ones are recorded before they stream, so one the page lacks belongs to an earlier turn.
      const recorded = new Set(page.activities.map(activity => activity.id))
      this.activities = mode === 'latest' && this.watching
        ? mergeActivities(page.activities, this.activities.filter(activity => recorded.has(activity.id) || isActive(activity)))
        : page.activities
    }
    this.revision++
  }

  /** Streamed messages the newest page doesn't have yet (they are not recorded until they settle). */
  private liveTail(page: ConversationMessage[]): ConversationMessage[] {
    const recorded = new Set(page.map(message => message.id))
    let start = Math.max(0, this.messages.findIndex(message => recorded.has(message.id)))
    // The turn's prompt changes ID as it is recorded, so the first message known here can be a reply
    // that came after a steer: what this window streamed directly above it is still live.
    if (this.messages[start]?.id !== page[0]?.id) while (start > 0 && this.streamed.has(this.messages[start - 1].id)) start--
    return this.messages.slice(start).filter(message => !recorded.has(message.id) && this.streamed.has(message.id) && message.text &&
      !page.some(recordedMessage => recordedMessage.role === message.role && mentionDisplayText(recordedMessage.text) === mentionDisplayText(message.text)))
  }

  /**
   * The page with the live messages where they were shown: a steer the provider has yet to take
   * stays above a recorded reply that came after it, and what no recorded message follows goes last.
   */
  private joinLive(page: ConversationMessage[], live: ConversationMessage[]): ConversationMessage[] {
    if (!live.length) return page
    const recorded = new Set(page.map(message => message.id)), unrecorded = new Set(live.map(message => message.id))
    const above = new Map<string, ConversationMessage[]>()
    let waiting: ConversationMessage[] = []
    for (const message of this.messages) {
      if (unrecorded.has(message.id)) waiting.push(message)
      else if (waiting.length && recorded.has(message.id)) {
        above.set(message.id, waiting)
        waiting = []
      }
    }
    return [...page.flatMap(message => [...(above.get(message.id) ?? []), message]), ...waiting]
  }

  /**
   * Follows the task's running turn, or joins its next one as it begins (a CLI send, a schedule),
   * then reads the newest page once it ends; that read follows again.
   */
  private follow() {
    if (this.disposed || this.stopWatch) return
    // The daemon refuses to watch the standalone chat (historyOnly): a running turn there is
    // followed through its history alone, with no subscription to be refused.
    if (this.historyOnly) {
      if (this.turnActive) this.followHistory()
      return
    }
    let followed = false
    this.stopWatch = window.playhouse.watchConversation(this.taskID, update => {
      // A turn another process holds is waited for: the output streamed before the daemon died
      // stays, but nothing is followed until the turn's own updates arrive.
      if (update.type === 'awaiting_turn') {
        this.awaitingHeldTurn = true
        return
      }
      if (!followed) {
        followed = true
        this.watching = true
        this.beginResponding()
      }
      this.event(update)
    }, () => {
      this.stopWatch = undefined
      const was = this.watching
      // A wait for a held turn that ends unfollowed means the turn settled elsewhere (a startup
      // scan backfilled it): its history is read like a followed turn's end (followHistory).
      const awaited = this.awaitingHeldTurn
      this.watching = false
      this.awaitingHeldTurn = false
      this.streamID = undefined
      if (followed || was || awaited) {
        this.endResponding()
        void this.refresh()
      } else if (this.turnActive && !this.disposed && this.stopRuntime) {
        // The daemon reports a turn this watch didn't find yet (it registers as it starts).
        setTimeout(() => { if (this.turnActive && !this.watching) this.follow() }, 300)
        // Until it is watched (never, for the standalone chat, which is followed through its
        // history), its history is read as it grows, as the native followHistory does.
        this.followHistory()
      }
    })
  }

  /** One live update (ConversationComposerFlow.applyStreamedUpdate, for a window watching a turn). */
  private event(update: ConversationEvent) {
    const messages = this.messages
    switch (update.type) {
      case 'text_delta': {
        if (!update.text) return
        const index = this.streamID ? messages.findIndex(message => message.id === this.streamID) : -1
        if (index >= 0) {
          const message = messages[index]
          const text = message.text + update.text
          this.messages = replaced(messages, index, { ...message, text, display: { text } })
        } else {
          this.streamID = `live-${crypto.randomUUID()}`
          this.streamed.add(this.streamID)
          this.messages = [...messages, liveMessage(this.streamID, 'assistant', update.text)]
        }
        break
      }
      case 'assistant_progress': case 'assistant_final': {
        if (update.text === undefined) return
        const phase = update.type === 'assistant_final' ? 'final_answer' : update.phase
        const recorded = update.itemID ? messages.findIndex(message => message.id === update.itemID) : -1
        const streamed = this.streamID ? messages.findIndex(message => message.id === this.streamID) : -1
        // A reply a steer closed (moveStreamedRepliesBelowSteer) settles where it streamed when
        // its item arrives after the steer, instead of repeating below it.
        const closed = recorded < 0 && streamed < 0 && update.itemID
          ? lastIndex(messages, message => message.role === 'assistant' && message.id.startsWith('live-') && this.streamed.has(message.id) &&
            message.text.trim() !== '' && message.text.trim() === update.text!.trim())
          : -1
        // A reply this turn's history already recorded under its own ID (a read that landed before
        // the stream repeated it, as when a watch rejoins the turn) stays the one copy.
        if (recorded < 0 && streamed < 0 && closed < 0 && update.text.trim()) {
          const turnStart = latestTurnStartIndex(messages, false, this.liveSteerIDs) ?? 0
          const repeated = lastIndex(messages, message => message.role === 'assistant' && !this.streamed.has(message.id) &&
            message.text.trim() === update.text!.trim())
          if (repeated >= turnStart) {
            this.streamID = undefined
            break
          }
        }
        const target = recorded >= 0 ? recorded : streamed >= 0 ? streamed : closed
        const message = {
          ...liveMessage(update.itemID ?? this.streamID ?? `live-${crypto.randomUUID()}`, 'assistant', update.text), phase,
          // An asynchronous question (Codex) shows as its card as it streams.
          ...(update.asyncQuestions ? { asyncQuestions: update.asyncQuestions } : {})
        }
        const settlesStream = target >= 0 && (messages[target].id === this.streamID || target === closed)
        const id = target >= 0 ? (settlesStream && update.itemID ? update.itemID : messages[target].id) : message.id
        if (target < 0 || settlesStream) this.streamed.add(id)
        if (target >= 0) this.messages = replaced(messages, target, { ...messages[target], ...message, id })
        else this.messages = uniqueMessages([...messages, message], update.type)
        this.streamID = undefined
        break
      }
      case 'steered_message': case 'queued_message_started': {
        this.streamID = undefined
        // A steer or queued follow-up this window showed already is matched by its text (a
        // local steer's echo, ConversationComposerFlow.applySteeredMessage).
        // The provider's echo carries the mention block Playhouse sent; the window shows the typed text.
        const text = mentionDisplayText(update.message ?? '')
        const local = messages.findIndex(message => message.id.startsWith('local-') && message.role === 'user' && mentionDisplayText(message.text) === text)
        if (local >= 0) {
          // A steer's echo leaves it where it was shown (it follows what streamed before it,
          // though the provider may take it later); a queued follow-up starts its turn here.
          const echoed = update.message && update.message !== text ? { ...messages[local], text: update.message } : messages[local]
          if (update.type === 'steered_message') {
            if (echoed !== messages[local]) this.messages = [...messages.slice(0, local), echoed, ...messages.slice(local + 1)]
            break
          }
          this.messages = [...messages.slice(0, local), ...messages.slice(local + 1), echoed]
          break
        }
        const id = `live-${crypto.randomUUID()}`
        this.streamed.add(id)
        if (update.type === 'steered_message') this.liveSteerIDs = new Set([...this.liveSteerIDs, id])
        this.messages = [...messages, liveMessage(id, 'user', update.message ?? text, update.imageDataURLs)]
        break
      }
      case 'activity': {
        const activity = update.activity
        if (!activity) return
        if (activity.isContextCompaction && (this.task?.provider ?? 'claude') === 'claude') {
          this.activities = upsertCompaction(activity, this.activities)
          break
        }
        const index = this.activities.findIndex(existing => existing.id === activity.id)
        this.activities = index >= 0 ? replaced(this.activities, index, activity) : [...this.activities, activity]
        break
      }
      case 'user_input':
        if (update.userInputRequest) this.userInputRequest = update.userInputRequest
        return
      case 'action_notice':
        if (update.message) this.actionNotice = update.message
        return
      case 'completed': case 'history': case 'task_status':
        this.changed()
        return
      default:
        return
    }
    this.revision++
  }

  /**
   * A message the composer sent or steered, shown at once as the native window appends it; the
   * newest read replaces it with the recorded copy (liveTail drops a streamed message the page
   * records by its text). Returns its row's ID.
   */
  showLocalMessage(text: string, images: string[], steer = false): string {
    const id = `local-${crypto.randomUUID()}`
    if (steer) this.liveSteerIDs = new Set([...this.liveSteerIDs, id])
    this.actionNotice = ''
    this.streamID = undefined
    this.streamed.add(id)
    this.messages = [...this.messages, liveMessage(id, 'user', text, images)]
    if (!steer) this.sentQuestions++
    this.revision++
    return id
  }

  /** Takes back a message the composer showed that never reached the conversation. */
  removeLocalMessage(id: string) {
    if (!this.messages.some(message => message.id === id)) return
    this.streamed.delete(id)
    this.messages = this.messages.filter(message => message.id !== id)
    this.revision++
  }

  /** The newest message ID read or shown, which a failed send's delivery check reads after. */
  get lastRecordedID(): string | undefined {
    for (let index = this.messages.length - 1; index >= 0; index--) {
      if (!this.streamed.has(this.messages[index].id)) return this.messages[index].id
    }
    return undefined
  }

  /** Images a read deferred, fetched in one batch for the messages that need them, as natively. */
  requestImages(messages: ConversationMessage[]) {
    for (const message of messages) {
      if (message.imagesDeferred && !this.images.has(message.id)) this.imageRequests.add(message.id)
    }
    if (!this.imageRequests.size || this.imageTimer) return
    this.imageTimer = setTimeout(async () => {
      this.imageTimer = undefined
      const ids = [...this.imageRequests].slice(0, 100)
      for (const id of ids) this.imageRequests.delete(id)
      try {
        const found = await window.playhouse.messageImages(this.taskID, ids)
        for (const entry of found) this.images.set(entry.id, entry.imageDataURLs)
        this.revision++
      } catch {}
      if (this.imageRequests.size) this.requestImages([])
    }, 0)
  }

  /**
   * The saved name of the model a reply ran, from its provider's model list, read once per open
   * when a reply of that provider first shows; undefined until then or when the list lacks it.
   */
  modelName(provider: string, modelID: string): string | undefined {
    if (!this.requestedModels.has(provider)) {
      this.requestedModels.add(provider)
      window.playhouse.cachedModels(this.taskID, provider)
        .then(models => { if (!this.disposed) this.modelNames.set(provider, new Map(models.map(model => [model.id, model.name]))) })
        .catch(error => console.warn(`The ${provider} model list failed to load: ${String(error)}`))
    }
    return this.modelNames.get(provider)?.get(modelID)
  }

  /** The next page of a deferred tool group's calls. */
  async loadGroup(summary: ConversationActivity) {
    const group = summary.deferredToolCalls
    if (!group || !summary.turnID) {
      console.warn(`Tool call group ${summary.id} has no turn to load from.`)
      return
    }
    const current = this.groupCalls.get(summary.id) ?? { calls: [] }
    if (current.loading) return
    this.groupCalls.set(summary.id, { ...current, loading: true, failed: false })
    try {
      const page = await window.playhouse.toolCalls(this.taskID, {
        turnID: summary.turnID, firstID: summary.id, lastID: group.lastID, usesTimelineOrder: group.usesTimelineOrder
      }, current.next ?? 0)
      this.groupCalls.set(summary.id, { calls: [...current.calls, ...page.calls], next: page.nextOffset })
    } catch (error) {
      console.warn(`Tool calls of ${summary.id} failed to load: ${String(error)}`)
      this.groupCalls.set(summary.id, { ...current, loading: false, failed: true })
    }
    this.revision++
  }

  toggle(key: string, open: boolean) {
    if (open) this.expanded.add(key)
    else this.expanded.delete(key)
    this.revision++
  }

  /** The agent whose read-only conversation covers this one (selectedSubagent), with what was read of it. */
  subagent = $state.raw<ConversationActivity | undefined>()
  subagentHistory = $state.raw<ConversationPage | undefined>()
  subagentError = $state<string | undefined>()
  subagentLoading = $state(false)
  private subagentRun = 0

  /**
   * Opens an agent's conversation (openSubagent): a running agent is read again every two seconds
   * until it finishes, then once more so its final work and report show. A failed refresh keeps
   * the work already shown.
   */
  openSubagent(activity: ConversationActivity) {
    const run = ++this.subagentRun
    this.subagent = activity
    this.subagentHistory = undefined
    this.subagentError = undefined
    this.subagentLoading = true
    if (!activity.childThreadID) return
    void (async () => {
      let running = true
      while (running && run === this.subagentRun && !this.disposed) {
        const current = this.activities.find(item => item.id === activity.id) ?? activity
        running = isActive(current)
        try {
          const history = await window.playhouse.subagentHistory(this.taskID, $state.snapshot(current) as ConversationActivity)
          if (run !== this.subagentRun) return
          this.subagentHistory = history
          this.subagentError = undefined
        } catch (error) {
          if (run !== this.subagentRun) return
          if (!this.subagentHistory) this.subagentError = `Couldn't load this agent conversation: ${String(error).replace(/^Error: /, '')}`
        }
        this.subagentLoading = false
        if (running) await new Promise(resolve => setTimeout(resolve, 2_000))
      }
    })()
  }

  /** Back returns to the parent conversation. */
  closeSubagent() {
    this.subagentRun++
    this.subagent = undefined
    this.subagentHistory = undefined
    this.subagentError = undefined
    this.subagentLoading = false
  }

  /** The view closed: stop following, keep what was read for the next open. */
  close() {
    // A reopened conversation starts with its rows folded, as the native view is rebuilt.
    this.expanded.clear()
    this.collapsed.clear()
    // The model lists may change while the view is closed (a picker refresh); read them again.
    this.requestedModels.clear()
    this.closeSubagent()
    this.stopRuntime?.()
    this.stopRuntime = undefined
    this.turnActive = false
    this.seenRevision = undefined
    this.seenUnstreamed = undefined
    this.observedRuntime = false
    this.stopWatch?.()
    this.stopWatch = undefined
    this.watching = false
    this.awaitingHeldTurn = false
    this.streamID = undefined
    this.respondingSince = undefined
    clearTimeout(this.refreshTimer)
    clearTimeout(this.historyTimer)
    this.historyTimer = undefined
    if (mounted.delete(this)) trimRecent()
  }

  dispose() {
    this.close()
    this.disposed = true
    clearTimeout(this.imageTimer)
    this.destroyRoot?.()
  }
}

/** The transcripts of recently opened conversations, newest last (the native window keeps their history). */
const recent = new Map<string, TranscriptStore>()
const recentLimit = 8
// A covered chat still owns its transcript and runtime subscription until its view closes.
const mounted = new Set<TranscriptStore>()

/**
 * A store owned by its own effect root rather than the component that first opened it, so its
 * derived timeline stays live after that view closes and the cached store is shown again.
 */
function owned(taskID: string): TranscriptStore {
  let store!: TranscriptStore
  const destroy = $effect.root(() => { store = new TranscriptStore(taskID) })
  store.destroyRoot = destroy
  return store
}

/** The transcript store for a conversation: the cached one when it was opened recently, else a new one. */
export function transcriptFor(taskID: string): TranscriptStore {
  const cached = recent.get(taskID)
  recent.delete(taskID)
  const store = cached ?? owned(taskID)
  recent.set(taskID, store)
  mounted.add(store)
  trimRecent()
  return store
}

function trimRecent() {
  for (const [id, old] of recent) {
    if (recent.size <= recentLimit) break
    if (mounted.has(old)) continue
    recent.delete(id)
    old.dispose()
  }
}

/** The turn of the last message that has one. */
function lastTurnID(messages: ConversationMessage[]): string | undefined {
  for (let index = messages.length - 1; index >= 0; index--) if (messages[index].turnID) return messages[index].turnID
  return undefined
}

function replaced<T>(list: T[], index: number, item: T): T[] {
  const copy = list.slice()
  copy[index] = item
  return copy
}

/** The bubble of a submitted prompt history has not recorded yet (submittedPromptBubbleID). */
const submittedPromptID = 'submitted-prompt'

function lastIndex<T>(items: T[], matches: (item: T) => boolean): number {
  for (let index = items.length - 1; index >= 0; index--) if (matches(items[index])) return index
  return -1
}

function liveMessage(id: string, role: 'user' | 'assistant', text: string, images: string[] = []): ConversationMessage {
  return { id, role, text, display: role === 'user' ? liveUserDisplay(text) : { text }, imageDataURLs: images, imagesDeferred: false, createdAt: new Date().toISOString() }
}

/**
 * A streamed user message's presentation until history gives it the daemon's
 * (ConversationDisplayText.presentation): a notice Claude Code injected inside the turn, recorded
 * under its marker line, shows as its automatic message without that line, as it will once read.
 */
function liveUserDisplay(text: string): ConversationMessage['display'] {
  text = userDisplayText(mentionDisplayText(text))
  const trimmed = text.trim()
  if (!trimmed.startsWith('Claude Code automatic notice:')) return { text }
  const newline = trimmed.indexOf('\n')
  return { text: newline < 0 ? '' : trimmed.slice(newline + 1).trim(), automaticSender: 'Automatic message from Claude Code' }
}

function mergeByID<T extends { id: string }>(older: T[], newer: T[]): T[] {
  const ids = new Set(newer.map(item => item.id))
  return [...older.filter(item => !ids.has(item.id)), ...newer]
}

/**
 * A Claude compaction update (ConversationActivity.upsertCompaction): only one compaction runs at
 * a time, so it also supersedes every compaction row still in progress under another id, taking
 * the first one's place and dropping the rest. A start reported twice, or a finish that arrives
 * under a new id after a daemon restart, ends one row instead of leaving rows spinning. The row
 * keeps its first start, so its running time never restarts, and the recorded row's id, so the
 * stored copy a later read brings replaces it.
 */
function upsertCompaction(activity: ConversationActivity, activities: ConversationActivity[]): ConversationActivity[] {
  const stale = new Set(activities.filter(row => row.isContextCompaction && row.status === 'inProgress' && row.id !== activity.id).map(row => row.id))
  const keep = (update: ConversationActivity, existing: ConversationActivity): ConversationActivity => ({
    ...existing, ...Object.fromEntries(Object.entries(update).filter(([, value]) => value !== undefined)),
    startedAt: existing.startedAt ?? update.startedAt, timelineOrder: update.timelineOrder ?? existing.timelineOrder
  })
  const index = activities.findIndex(row => row.id === activity.id)
  const staleIndex = activities.findIndex(row => stale.has(row.id))
  let next = activities
  if (index >= 0) next = replaced(activities, index, keep(activity, activities[index]))
  else if (staleIndex >= 0) next = replaced(activities, staleIndex, { ...keep(activity, activities[staleIndex]), id: activities[staleIndex].id })
  else next = [...activities, activity]
  const replacedID = index < 0 && staleIndex >= 0 ? activities[staleIndex].id : undefined
  return next.filter(row => !stale.has(row.id) || row.id === replacedID)
}

/**
 * The transcript's rows are keyed by message id, so a message listed twice would break its list:
 * the later copy wins, and the duplicate is reported with where it came from.
 */
/**
 * A user message without the <playhouse-mentions> block a send or steer appends (MentionText.displayText),
 * trimmed, so a typed message and the copy sent with its block read the same.
 */
export function mentionDisplayText(text: string): string {
  const start = text.indexOf('<playhouse-mentions>')
  const end = start < 0 ? -1 : text.indexOf('</playhouse-mentions>', start)
  return (start < 0 || end < 0 ? text : text.slice(0, start) + text.slice(end + '</playhouse-mentions>'.length)).trim()
}

function uniqueMessages(messages: ConversationMessage[], source: string): ConversationMessage[] {
  const last = new Map(messages.map((message, index) => [message.id, index]))
  if (last.size === messages.length) return messages
  console.warn(`Transcript message listed twice (${source}): ${messages.filter((message, index) => last.get(message.id) !== index).map(message => message.id).join(', ')}`)
  return messages.filter((message, index) => last.get(message.id) === index)
}

/** Activities by ID, the later list's copy winning, in first-seen order. */
function mergeActivities(first: ConversationActivity[], second: ConversationActivity[]): ConversationActivity[] {
  const later = new Map(second.map(activity => [activity.id, activity]))
  // The later copy's state wins unless the first has finished what the later still shows running
  // (a recorded completion the stream didn't deliver, as after a daemon restart). A live copy
  // streamed before the store recorded it has no place in the timeline yet, so it keeps the
  // recorded copy's (where a compaction row is drawn).
  const merged = first.map(activity => {
    const copy = later.get(activity.id)
    if (!copy || (isActive(copy) && !isActive(activity))) return activity
    return copy.timelineOrder === undefined && activity.timelineOrder !== undefined ? { ...copy, timelineOrder: activity.timelineOrder } : copy
  })
  const seen = new Set(first.map(activity => activity.id))
  return [...merged, ...second.filter(activity => !seen.has(activity.id))]
}

// Mirror ConversationDisplayText.user until the daemon supplies the stored presentation.
function userDisplayText(text: string): string {
  const payload = /<response-(comments|annotations)>([\s\S]*?)<\/response-\1>/.exec(text)
  if (!payload) return text
  try {
    const items = JSON.parse(payload[2])
    if (!Array.isArray(items) || !items.length || !items.every(item =>
      typeof item?.text === 'string' && (typeof item.comment === 'string' || typeof item.annotation === 'string') &&
      typeof item.source?.messageId === 'string' && Number.isInteger(item.source.blockID) &&
      Number.isInteger(item.source.startOffset) && Number.isInteger(item.source.endOffset))) return text
  } catch { return text }
  const envelope = /<playhouse-(comment|annotation)-context>[\s\S]*?<\/playhouse-\1-context>/.exec(text)
  const start = envelope?.index ?? text.search(/# Response (?:comments|annotations):\nThe following JSON contains comments on selected conversation text, in array order\./)
  return start < 0 ? text : text.slice(0, start).trim()
}
