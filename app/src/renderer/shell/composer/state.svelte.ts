/**
 * The composer's state and actions for one task (the native TaskConversationView's composer half:
 * ConversationComposerFlow, ConversationStateHandling and TaskConversationComposerView's model).
 * Every action is the bridge command the native window and the CLI run, so the daemon's managers
 * decide what happens and the store records it; this class only keeps what the window shows
 * between reads: the draft and its images, the mode toggles, the model and effort, the queued
 * follow-ups, the pending stop, the question form's answers and the `@` and `/` menus.
 *
 * The transcript itself stays with the TranscriptStore, whose idle watch streams every turn
 * (including the ones this composer sends); a send shows its prompt at once as a local message
 * and the send's own stream only reports when the turn starts, its questions and how it ended.
 */
import { SvelteSet } from 'svelte/reactivity'
import type {
  ConversationMode, ConversationOperation, Effort, Goal, MentionCatalog, MentionItem, ModelOption, Outcome, PromptSuggestion,
  Provider, ProviderCapabilities, ProviderInstall, QueuedMessage, SlashMenu, SlashOutcome, Task, TurnResult, UserInputRequest
} from '../../../api'
import type { TranscriptStore } from '../../conversation/store.svelte'
import type { EditorEdit, EditorKey } from './model'

export const providerNames: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
export const effortTitles: Record<Effort, string> = { low: 'Low', medium: 'Medium', high: 'High', xhigh: 'Extra High' }
const allEfforts: Effort[] = ['low', 'medium', 'high', 'xhigh']
/** TaskConversationView.maxPendingImages. */
export const maxImages = 8
/** ConversationStateHandling.draftAutosaveDelay. */
const autosaveDelay = 750
/** ConversationStopProtection: a Stop this soon after Send is the same click landing twice. */
const stopGuard = 200

/** PlanImplementationHandoff.prompt(instructions:). */
export function planHandoff(instructions: string): string {
  const typed = instructions.trim()
  return typed ? `Start implementing the plan.\n\n${typed}` : 'Start implementing the plan.'
}

/** MentionText.activeQuery: the `@` word the caret ends, as its range and the text after `@`. */
export function mentionQuery(text: string, caret: number | undefined): { from: number; to: number; query: string } | undefined {
  if (caret === undefined || caret < 1 || caret > text.length) return undefined
  let start = caret
  while (start > 0 && !/\s/.test(text[start - 1])) start--
  // Text arrives before the new caret. An @ immediately ahead of the old
  // caret must not count as an already open mention.
  if (start === caret || text[start] !== '@') return undefined
  return { from: start, to: caret, query: text.slice(start + 1, caret) }
}

/**
 * SlashCommandText.activeQuery: the `/command` word the caret ends (with no other `/`, so a path
 * shows nothing), or the filter after a listed command and one space.
 */
export function slashQuery(text: string, caret: number | undefined, hasList: (name: string) => boolean): { from: number; to: number; query: string } | undefined {
  if (caret === undefined || caret < 1 || caret > text.length) return undefined
  const wordStart = (end: number) => { let start = end; while (start > 0 && !/\s/.test(text[start - 1])) start--; return start }
  const command = (from: number, to: number) => {
    if (from >= to || text[from] !== '/') return undefined
    const name = text.slice(from + 1, to)
    return name.includes('/') ? undefined : name
  }
  const start = wordStart(caret)
  if (command(start, caret) !== undefined) return { from: start, to: caret, query: text.slice(start + 1, caret) }
  if (start < 2 || text[start - 1] !== ' ') return undefined
  const commandStart = wordStart(start - 1)
  const name = command(commandStart, start - 1)
  if (name === undefined || !hasList(name.toLowerCase())) return undefined
  return { from: commandStart, to: caret, query: text.slice(commandStart + 1, caret) }
}

/** MentionCatalog.suggestions(query:): recent ones for nothing typed, else prefix matches first, at most 80. */
export function mentionSuggestions(catalog: MentionCatalog | undefined, query: string): MentionItem[] {
  if (!catalog) return []
  const needle = query.toLowerCase()
  if (!needle) {
    const recent = catalog.recentIDs.map(id => catalog.items.find(item => item.id === id)).filter((item): item is MentionItem => !!item)
    return (recent.length ? recent : catalog.items).slice(0, 80)
  }
  const prefix = catalog.items.filter(item => item.handle.toLowerCase().startsWith(needle))
  const contains = catalog.items.filter(item => !prefix.includes(item) &&
    [item.handle, item.title, item.detail].some(field => field.toLowerCase().includes(needle)))
  return [...prefix, ...contains].slice(0, 80)
}

type Answer = { choice?: string; other: string; text: string }

/**
 * How a send that carried extras ended: `sent` (the turn ran, or the reader stopped it), `recorded`
 * (the prompt reached the conversation, then the turn failed) or `failed` (it never got there).
 */
export type SendOutcome = 'sent' | 'recorded' | 'failed'
/** What one send carries beside its typed text: the message to deliver, the chat's page context, and how it settles. */
export type SendExtras = { message: string; contextPages?: string[]; newPage?: boolean; settle(outcome: SendOutcome): void }
/**
 * The send's extras the composer's host supplies (sendMessage's annotationPrompt, contextPageIDs and
 * startsNewChatPage): the unsent review comments, which make a send possible on their own, and in
 * the standalone chat the pages the message carries and whether it starts a new page.
 */
export type SendContext = { hasComments(): boolean; take(text: string): SendExtras }

/** Foundation's reference date (2001-01-01 UTC) in Unix milliseconds: the store's draft revisions count seconds from it. */
const referenceDate = 978_307_200_000

async function call<T>(operation: ConversationOperation): Promise<Outcome<T>> {
  return await window.playhouse.conversation(operation) as Outcome<T>
}

const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

/** The chat's page choices with the pages a send's comments quote first (contextPageIDs), each once. */
function withExtras(pages: { contextPages?: string[]; newPage?: boolean } | undefined, extras: SendExtras | undefined) {
  const contextPages = [...new Set([...(extras?.contextPages ?? []), ...(pages?.contextPages ?? [])])]
  const newPage = pages?.newPage === true || extras?.newPage === true
  return { ...(contextPages.length ? { contextPages } : {}), ...(newPage ? { newPage: true } : {}) }
}

export class ComposerState {
  /** The editor's text and the images attached with it. */
  draft = $state('')
  images = $state.raw<string[]>([])
  /** The draft the store holds (settledText): typing away from it schedules a save. */
  private settled = ''
  /** The stored draft's revision, which a save of an empty draft and a send name (lastSavedDraftEdit). */
  private revision: number | undefined
  private submittedDraftRevision: number | undefined
  private autosave?: ReturnType<typeof setTimeout>
  private writes: Promise<void> = Promise.resolve()
  private savedReads = 0
  /** Draft writes queued or running: a record read before they land is older than the composer. */
  private pendingWrites = 0

  error = $state('')
  /** Plan or Code mode, kept per task in the window as TaskPreferenceKeys.conversationMode is. */
  mode = $state<ConversationMode>('default')
  enteringGoal = $state(false)
  optimizedContext = $state(false)
  provider = $state<string>('claude')
  /** Which providers' CLIs are installed; empty until the daemon answers. */
  installs = $state.raw<ProviderInstall[]>([])
  /** The provider whose installer runs (installingProvider). */
  installing = $state<string | undefined>()
  switchingProvider = $state(false)
  providerNotice = $state('')
  models = $state.raw<ModelOption[]>([])
  modelID = $state<string | undefined>()
  effort = $state<Effort>('medium')
  /** Whether `effort` is the task's own, read or chosen here, rather than the default shown until then. */
  private effortKnown = false
  pickerOpen = $state(false)
  pickerModel = $state<string | undefined>()
  pickerEffort = $state<Effort>('medium')
  queue = $state.raw<QueuedMessage[]>([])
  editing = $state<{ id: string; text: string } | undefined>()
  /** This window's turn: set by its own send or answer until the daemon's turn state takes over (isResponding). */
  responding = $state(false)
  /** A send that hasn't started its turn yet (isPreparingSubmittedMessage). */
  preparing = $state(false)
  private stopping = $state(false)
  get pausing() { return this.stopping }
  set pausing(value: boolean) {
    this.stopping = value
    if (this.transcript) this.transcript.stopping = value
  }
  /** A stop that found background work, waiting for Keep Running or Stop All. */
  stopConfirmation = $state<string | undefined>()
  goal = $state.raw<Goal | undefined>()
  suggestion = $state.raw<PromptSuggestion | undefined>()
  /** The question form's answers, by question ID, and the request it answered (hidden while it sends). */
  answers = $state<Record<string, Answer>>({})
  answeredRequest = $state<string | undefined>()
  focusRequest = $state(0)
  edit = $state<EditorEdit | undefined>()
  caret = $state<number | undefined>()
  /** The editor's selection (its start and length in UTF-16 units, as NSRange counts them). */
  selection = $state({ location: 0, length: 0 })
  focused = $state(false)

  mentions = $state.raw<MentionCatalog | undefined>()
  mentionSelection = $state(0)
  private dismissedMention = $state<number | undefined>()
  slash = $state.raw<SlashMenu | undefined>()
  slashSelection = $state(0)
  private slashRead = 0
  private dismissedSlash = $state<number | undefined>()
  private listCommands = new SvelteSet<string>()
  private sendPressedAt = 0
  private sendsInFlight = 0
  /** Stops the reader asked for, so a send can tell that it ended by the reader's interrupt. */
  private stopsRequested = 0
  /**
   * The window's own requests that run a turn (a send, a Goal set, submitted answers): it reads
   * as responding until the last of them ends, so an answered question's turn keeps responding
   * after the send that asked it returns.
   */
  private respondingRequests = 0
  private beginResponding() { this.respondingRequests++; this.responding = true }
  private endResponding() { this.respondingRequests = Math.max(0, this.respondingRequests - 1); this.responding = this.respondingRequests > 0 }
  /** Stop requests still waiting for the daemon's answer. */
  private stopsInFlight = 0
  /** Bumped by each send, so a stop that outlives it doesn't settle the newer turn. */
  private sendGeneration = 0
  private editID = 0
  private disposed = false

  /** The provider the task's record last named; only a record that names another one is a switch. */
  private savedProvider: string | undefined

  constructor(readonly taskID: string, readonly transcript: TranscriptStore | undefined, task: Task | undefined, private readonly isNew: boolean) {
    this.provider = task?.provider ?? 'claude'
    this.savedProvider = task?.provider
    const saved = globalThis.localStorage?.getItem(this.modeKey)
    if (saved === 'plan') this.mode = 'plan'
    if (task) this.restoreDraft(task)
  }

  private get modeKey() { return `playhouse.conversationMode.${this.taskID}` }

  get providerName(): string { return providerNames[this.provider] ?? 'the agent' }
  /** The daemon's answer for the task's provider (conversation.provider.get supportsGoals). */
  private goalsSupported = $state(false)
  get supportsGoals(): boolean { return this.goalsSupported }
  /** The daemon runs a turn on this task (providerTurnIsActive). */
  get providerTurnActive(): boolean { return !!this.transcript && (this.transcript.turnActive || this.transcript.watching) }
  /** hasActiveComposerTurn. */
  get activeTurn(): boolean { return !this.pausing && (this.responding || this.providerTurnActive) }
  get userInputRequest(): UserInputRequest | undefined {
    const request = this.transcript?.userInputRequest
    return request && request.id !== this.answeredRequest ? request : undefined
  }
  get historyLoading(): boolean { return !!this.transcript && !this.transcript.loaded }
  get hasContent(): boolean { return this.draft.trim() !== '' || this.images.length > 0 }
  /** The send's comments and page context, which the host wires (Composer). */
  sendContext?: SendContext
  /** A comment alone is sendable (hasSubmittableDraft counts pending annotations). */
  get hasComments(): boolean { return this.sendContext?.hasComments() === true }
  get hasMessages(): boolean { return (this.transcript?.messages.length ?? 0) > 0 }
  /** ConversationProvider.assistantLabel(modelName:) for the selected model, as the empty conversation names it. */
  get assistantLabel(): string {
    const name = this.selectedModel?.name
    if (this.provider === 'codex') return name ? `Codex · ${name.split(' ').pop()}` : 'Codex'
    if (this.provider === 'claude') return name ? `Claude · ${name}` : 'Claude'
    if (this.provider === 'opencode') return name && name !== 'Default' ? `OpenCode · ${name.split('/').pop()}` : 'OpenCode'
    return this.providerName
  }
  get selectedModel(): ModelOption | undefined {
    if (this.provider === 'opencode' && (!this.modelID || this.modelID === 'default')) {
      return this.models.find(model => model.isDefault)
    }
    return this.models.find(model => model.id === this.modelID)
  }
  get modelName(): string {
    const name = this.selectedModel?.name ?? (this.modelID === 'default' ? 'Default' : this.modelID) ?? 'Default'
    return this.provider === 'claude' && name === 'sonnet' ? 'Sonnet' : name
  }
  get offeredEfforts(): Effort[] {
    const model = this.pickerOpen && this.pickerModel !== this.modelID ? this.models.find(option => option.id === this.pickerModel) : this.selectedModel
    return model?.supportedEfforts?.length ? model.supportedEfforts : allEfforts
  }
  /** installedProviders. */
  get installedProviders(): string[] { return this.installs.filter(install => install.isInstalled).map(install => install.provider) }
  /** missingProviders: the providers the menu offers to install, none until the daemon answers. */
  get missingProviders(): string[] { return this.installs.filter(install => !install.isInstalled).map(install => install.provider) }
  /** isAwaitingProviderInstall: no provider is installed, so the composer offers only Install AI provider. */
  get awaitingInstall(): boolean { return this.installs.length > 0 && this.installedProviders.length === 0 }
  /** The standalone chat's provider can change while it answers: for its parallel pages and its next turn. */
  switchesMidTurn = false
  /** canSwitchProvider. */
  canSwitchProvider(readOnly: boolean): boolean {
    // As natively, the window's own turn (not the daemon's, which a stop settles before the
    // provider acknowledges it) holds the provider: the daemon refuses a task's switch mid-turn itself.
    return !readOnly && (this.switchesMidTurn || !this.responding) && !this.historyLoading && !this.preparing && !this.switchingProvider &&
      !this.userInputRequest && this.queue.length === 0
  }

  // MARK: Opening

  /** Reads what the composer shows beside the draft once the conversation has been read (it never delays the history). */
  async open() {
    const id = this.taskID
    // The cached list can wait for the launch's catalog refresh, so it loads on its own and never
    // holds back (or later overrides) the saved model, effort and context mode.
    const openingProvider = this.provider
    const catalog = call<ModelOption[]>({ op: 'models.cached', taskID: id, provider: openingProvider }).then(cached => {
      if (!this.disposed && openingProvider === this.provider && cached.ok && cached.value.length && !this.models.length) this.models = cached.value
    })
    const [model, effort, context] = await Promise.all([
      call<string | null>({ op: 'model.get', taskID: id }),
      call<Effort | null>({ op: 'effort.get', taskID: id }),
      call<'full' | 'optimized'>({ op: 'context-mode.get', taskID: id })
    ])
    if (this.disposed) return
    if (model.ok && model.value && this.modelID === undefined) this.modelID = model.value
    if (effort.ok && effort.value) this.showSavedEffort(effort.value)
    if (context.ok) this.optimizedContext = context.value === 'optimized'
    void this.refreshQueue()
    void this.loadSuggestion()
    void this.loadGoalSupport().then(() => { if (this.supportsGoals && !this.isNew) void this.loadGoal() })
    await this.loadInstalls(true)
    void catalog.then(() => {
      if (!this.disposed && openingProvider === this.provider && this.provider === 'opencode' &&
          this.installedProviders.includes(this.provider) && !this.selectedModel) void this.refreshNames()
    })
  }

  /** The picker can open before the saved effort is read; unless changed there, it follows, or closing it would save the default. */
  private showSavedEffort(effort: Effort) {
    if (this.pickerEffort === this.effort) this.pickerEffort = effort
    this.effort = effort
    this.effortKnown = true
  }

  private async refreshNames() {
    const provider = this.provider
    const result = await call<ModelOption[]>({ op: 'models', taskID: this.taskID })
    if (!this.disposed && provider === this.provider && result.ok && result.value.length) this.models = result.value
  }

  /**
   * loadProviderInstallStatuses: which providers are installed. With `adopt`, a conversation that
   * hasn't started on a provider that isn't installed moves to one that is, without making it the
   * saved default, so the composer shows a provider that can run.
   */
  private async loadInstalls(adopt = false) {
    const installs = await call<ProviderInstall[]>({ op: 'providers.list', taskID: this.taskID })
    if (this.disposed || !installs.ok) return
    this.installs = installs.value
    const installed = this.installedProviders
    if (!adopt || installed.includes(this.provider) || !installed.length) return
    // A prompt submitted but not recorded yet shows as a message too, so it holds the provider.
    if (this.hasMessages || !this.canSwitchProvider(false)) return
    await this.switchProvider(installed[0], false)
  }

  /** installProvider: runs the provider's official installer through the daemon, then switches the task to it. */
  async installProvider(provider: string) {
    if (this.installing || !(provider in providerNames)) return
    const product = this.installs.find(install => install.provider === provider)?.productName ?? providerNames[provider]
    this.installing = provider
    this.error = ''
    const result = await call<ProviderInstall | null>({ op: 'providers.install', taskID: this.taskID, provider: provider as Provider })
    await this.loadInstalls()
    this.installing = undefined
    if (this.disposed) return
    if (!result.ok) { this.error = `Couldn't install ${product}: ${result.message}`; return }
    if (provider !== this.provider && this.canSwitchProvider(false)) await this.switchProvider(provider)
    else if (provider === this.provider) void this.refreshNames()
  }

  dispose() {
    this.disposed = true
    clearTimeout(this.autosave)
    // The transcript store outlives this view (the window keeps recent conversations), and its task
    // is the record its opening read reconciled. This window's own sends and saves since then are
    // newer, so the record keeps the draft it leaves behind, as a retained native panel keeps its
    // composer draft; a reopen shows it until the reopening read reconciles the task again.
    const task = this.transcript?.task
    if (task) {
      const kept = this.draft !== '' || this.images.length > 0
      this.transcript!.task = {
        ...task, hasUnsentDraft: kept, savedPrompt: kept ? this.draft : undefined,
        draftImageDataURLs: kept ? this.images : [], draftRevision: kept ? this.revision ?? task.draftRevision : task.draftRevision
      }
    }
  }

  /** The task's unsent draft and its images, as the opening read reconciled them. */
  restoreDraft(task: Task) {
    if (!task.hasUnsentDraft) return
    this.draft = task.savedPrompt ?? ''
    if (task.draftImageDataURLs) this.images = task.draftImageDataURLs.slice(0, maxImages)
    this.settled = this.draft
    this.revision = task.draftRevision
  }

  /**
   * A draft saved elsewhere (the CLI, another window) replaces this one once its own edits have
   * settled: nothing unsaved, no save pending, and a revision no older than the one this window
   * knows (reconcileRetainedDraft).
   */
  adopt(task: Task) {
    // While a local write is in flight (a draft save, or a send that saves the typed text just
    // before the daemon takes it as the submitted prompt), a record read in between predates it
    // and must not put a handed-off draft back in the emptied composer.
    if (this.sendsInFlight > 0 || this.pendingWrites > 0 || this.autosave || this.draft !== this.settled) return
    // A board read issued between draft.save and send can arrive after
    // the turn ends. Only the submitted revision belongs to that handoff.
    if (task.draftRevision !== undefined && task.draftRevision === this.submittedDraftRevision) return
    const prompt = task.hasUnsentDraft ? task.savedPrompt ?? '' : ''
    // The board's list leaves the images out; a full read of the same draft brings them.
    const images = task.hasUnsentDraft ? task.draftImageDataURLs?.slice(0, maxImages) : []
    if (prompt === this.settled && (task.draftRevision ?? 0) === (this.revision ?? 0)) {
      if (images && images.join('\n') !== this.images.join('\n')) this.images = images
      return
    }
    if (this.revision !== undefined && task.draftRevision !== undefined && task.draftRevision < this.revision) return
    this.draft = prompt
    this.settled = prompt
    if (images) this.images = images
    this.revision = task.hasUnsentDraft ? task.draftRevision : undefined
    // The board's record of a new draft has no images: the full record brings them.
    if (!images && task.hasUnsentDraft) {
      void window.playhouse.task(this.taskID).then(full => { if (full && !this.disposed) this.adopt(full) }, () => {})
    }
  }

  // MARK: Draft

  /** The reader edited the text: a save follows once they pause (scheduleDraftAutosave). */
  typed(text: string, readOnly: boolean) {
    // Escape dismisses the current token. Deleting its slash or @ frees that
    // position for a new one, even at the start of an empty draft.
    if (this.dismissedSlash !== undefined && text[this.dismissedSlash] !== '/') this.dismissedSlash = undefined
    if (this.dismissedMention !== undefined && text[this.dismissedMention] !== '@') this.dismissedMention = undefined
    this.draft = text
    clearTimeout(this.autosave)
    this.autosave = undefined
    if (readOnly || this.historyLoading || text === this.settled) return
    this.autosave = setTimeout(() => {
      this.autosave = undefined
      if (this.draft === text && !this.historyLoading) void this.persist('autosave')
    }, autosaveDelay)
  }

  /** Saves the draft and its images, one write after another (persistDraft). */
  persist(origin = 'composer'): Promise<void> {
    clearTimeout(this.autosave)
    this.autosave = undefined
    const prompt = this.draft
    const images = this.images
    this.pendingWrites++
    this.writes = this.writes.then(async () => {
      const empty = !prompt.trim() && images.length === 0
      const expected = empty ? this.revision : undefined
      // The write's own revision, in the store's reference-date seconds (to the millisecond), which
      // the daemon's task.draft.write record repeats (persistDraft's writeRevision).
      const writeRevision = Math.round(Date.now() - referenceDate) / 1000
      const fields: Record<string, string> = {
        origin, taskID: this.taskID.toUpperCase(), draftBytes: String(new TextEncoder().encode(prompt).length),
        imageCount: String(images.length), writeRevision: String(writeRevision), responding: String(this.activeTurn)
      }
      if (expected !== undefined) fields.expectedRevision = String(expected)
      // An empty draft only clears a draft this window saved (write_skipped_no_revision).
      if (empty && expected === undefined) {
        this.saveFailed = false
        void window.playhouse.recordDiagnostic({ event: 'composer.draft', fields: { ...fields, action: 'write_skipped_no_revision' } })
        this.settled = prompt
        return
      }
      void window.playhouse.recordDiagnostic({ event: 'composer.draft', fields: { ...fields, action: 'write_requested' } })
      const result = await call<Task | null>({ op: 'draft.save', taskID: this.taskID, prompt, images, revision: expected, writeRevision })
      this.saveFailed = !result.ok
      if (!result.ok) { this.error = result.message; return }
      this.settled = prompt
      this.revision = empty ? undefined : result.value?.draftRevision
    }).finally(() => { this.pendingWrites-- })
    return this.writes
  }

  /** Whether the latest draft write was refused; Back then keeps the reader on the task. */
  private saveFailed = false

  /** Back saves what the reader typed since the last save, and throws when the store refused it. */
  async flush() {
    if (this.autosave || this.draft !== this.settled) await this.persist('view_disappeared')
    else await this.writes
    if (this.saveFailed) throw new Error(this.error || "Couldn't save the draft.")
  }

  /**
   * Back (saveDraftAndGenerateTitle): saves the draft, then has the daemon name an untitled task
   * from it; the title is reserved before Back returns and generated in the background. Naming is
   * best effort, so only a failed save (flush throws) keeps the reader here.
   */
  async saveAndName() {
    await this.flush()
    if (this.isNew && !this.draft.trim()) return
    await call({ op: 'draft.title', taskID: this.taskID })
  }

  /** A draft handed to the turn (a steer or a queued follow-up) leaves the composer empty (clearHandedOffDraft). */
  private clearHandedOff(origin: 'steer_started' | 'queue_accepted') {
    this.settled = ''
    this.draft = ''
    this.images = []
    void this.persist(origin)
  }

  /** Returns text a turn didn't take to the composer, before anything typed since. */
  private giveBack(text: string, images: string[]) {
    this.draft = this.draft.trim() ? `${text}\n${this.draft}` : text
    this.images = [...images, ...this.images].slice(0, maxImages)
    void this.persist()
  }

  // MARK: Attachments

  async attach() {
    const { images, errors } = await window.playhouse.chooseImages()
    this.addImages(images, errors)
  }

  async paste(dropped: File[]) {
    const isImage = (file: File) => file.type.startsWith('image/') || /\.(png|jpe?g|gif|webp|heic|heif|tiff?|bmp)$/i.test(file.name)
    const files = dropped.filter(isImage)
    const refused = dropped.filter(file => !isImage(file)).map(file => `Only images can be attached for now; ${file.name} is not an image.`)
    if (!files.length) { this.addImages([], refused); return }
    const encoded = await window.playhouse.encodeImages(await Promise.all(files.map(async file => ({
      name: file.name || 'image', bytes: new Uint8Array(await file.arrayBuffer())
    }))))
    this.addImages(encoded.images, [...refused, ...encoded.errors])
  }

  private addImages(images: string[], errors: string[]) {
    const room = maxImages - this.images.length
    const overflow = images.length > room
    if (images.length) {
      this.images = [...this.images, ...images.slice(0, Math.max(0, room))]
      void this.persist()
    }
    const first = errors[0] ?? (overflow ? 'Choose up to 8 valid images that fit within 10 MB after encoding.' : undefined)
    if (first) this.error = first
    if (images.length || errors.length) this.focusRequest++
  }

  removeImage(index: number) {
    this.images = this.images.filter((_, at) => at !== index)
    void this.persist()
  }

  // MARK: Modes

  setMode(mode: ConversationMode) {
    this.mode = mode
    if (mode === 'plan') this.enteringGoal = false
    globalThis.localStorage?.setItem(this.modeKey, mode)
  }

  togglePlan() { this.setMode(this.mode === 'plan' ? 'default' : 'plan') }

  toggleGoal() {
    this.enteringGoal = !this.enteringGoal
    if (this.enteringGoal && this.mode === 'plan') this.setMode('default')
    this.focusRequest++
  }

  async toggleOptimizedContext() {
    const on = !this.optimizedContext
    this.optimizedContext = on
    const result = await call({ op: 'context-mode.set', taskID: this.taskID, mode: on ? 'optimized' : 'full' })
    if (!result.ok) { this.optimizedContext = !on; this.error = result.message }
  }

  // MARK: Provider, model and effort

  async switchProvider(provider: string, remembersDefault = true) {
    if (provider === this.provider || !(provider in providerNames)) return
    this.switchingProvider = true
    const release = this.transcript?.hold()
    const result = await call<Task | null>({ op: 'provider.set', taskID: this.taskID, provider: provider as Provider, remembersDefault })
    release?.()
    this.switchingProvider = false
    if (!result.ok) { this.error = result.message; return }
    this.transcript?.changed()
    await this.showProvider(provider, !remembersDefault)
    if (provider === this.provider) void this.loadProviderNotice()
  }

  /**
   * A switch another client saved (the CLI, another window). The model goes with the provider, so
   * the next send never asks the new provider for the old one's model. A record read before this
   * window's own switch still names the provider it had before, which is no switch back.
   */
  followProvider(provider: string | undefined) {
    if (!provider || provider === this.savedProvider) return
    this.savedProvider = provider
    if (this.switchingProvider || provider === this.provider || !(provider in providerNames)) return
    void this.showProvider(provider, true)
  }

  /**
   * The draft and provider another client saved, for a conversation no board record covers (the
   * standalone chat): reopening a chat read before shows them without waiting for its history read.
   * Only the newest read applies, after this window's own saves; one a save overtook reads again.
   */
  async readSavedTask(): Promise<void> {
    const read = ++this.savedReads
    await this.writes.catch(() => {})
    const writes = this.writes
    const saved = await window.playhouse.task(this.taskID).catch(() => null)
    if (this.disposed || read !== this.savedReads) return
    if (writes !== this.writes) return this.readSavedTask()
    if (!saved) return
    this.adopt(saved)
    this.followProvider(saved.provider)
  }

  /** Shows the saved provider with its own model, effort, model list and goal. */
  private async showProvider(provider: string, cachedOnly: boolean) {
    this.provider = provider
    this.goal = undefined
    this.models = []
    // Until the daemon answers, a send names no model and so runs the one saved for the provider.
    this.modelID = undefined
    const [model, effort] = await Promise.all([
      call<string | null>({ op: 'model.get', taskID: this.taskID }),
      call<Effort | null>({ op: 'effort.get', taskID: this.taskID })
    ])
    if (this.disposed || provider !== this.provider) return
    if (model.ok) this.modelID = model.value ?? undefined
    if (effort.ok && effort.value) this.showSavedEffort(effort.value)
    void call<ModelOption[]>({ op: 'models.cached', taskID: this.taskID, provider }).then(cached => {
      if (provider === this.provider && cached.ok && cached.value.length && !this.models.length) this.models = cached.value
    })
    // A switch the reader chose loads the new provider's live list (loadModels(cachedOnly: !remembersDefault)).
    void this.loadModels(cachedOnly)
    this.providerNotice = ''
    await this.loadGoalSupport()
    if (this.supportsGoals) void this.loadGoal()
  }

  private async loadGoalSupport() {
    const provider = this.provider
    const result = await call<{ provider: string; supportsGoals: boolean }>({ op: 'provider.get', taskID: this.taskID })
    if (!this.disposed && provider === this.provider) this.goalsSupported = result.ok && result.value.supportsGoals
  }

  /** loadProviderNotice: what the new provider brings to the task. */
  private async loadProviderNotice() {
    const provider = this.provider
    const result = await call<ProviderCapabilities[]>({ op: 'provider.capabilities', taskID: this.taskID })
    if (!result.ok || provider !== this.provider) return
    const current = result.value.find(item => item.provider === provider)
    if (!current?.isAvailable) { this.providerNotice = ''; return }
    const parts = [
      provider === 'claude' ? `Claude uses its own settings: ${current.skills} skills and commands, ${current.mcpServers} MCP servers.`
        : provider === 'codex' ? 'Codex runs without apps or hooks, with the MCP servers turned on in Skills, Rules & MCP.'
          : "OpenCode uses the model providers you connected to it and finds its own skills, rules and MCP servers; the switches in Skills, Rules & MCP don't apply to it.",
      this.supportsGoals ? 'Goals are available.' : 'Goals are available only with Codex and Claude.',
      'Earlier turns are shared as text context on the next message.'
    ]
    this.providerNotice = parts.join(' ')
  }

  /** Opening the picker copies the choice into it and reads the provider's models. */
  async togglePicker() {
    if (this.pickerOpen) { void this.closePicker(); return }
    this.pickerModel = this.modelID
    this.pickerEffort = this.effort
    this.pickerOpen = true
    await this.loadModels()
  }

  /**
   * loadModels: the provider's live list (or its cache). A selection the list supersedes follows
   * the daemon's saved model, and an effort the new model doesn't offer is clamped and saved.
   */
  refreshing = $state(false)
  private discovery = 0
  private loadingProvider?: string

  async loadModels(cachedOnly = false) {
    if (this.switchingProvider || (this.refreshing && this.loadingProvider === this.provider)) return
    const request = ++this.discovery
    this.loadingProvider = this.provider
    this.refreshing = !cachedOnly
    try { await this.readModels(cachedOnly, request) }
    finally { if (request === this.discovery) this.refreshing = false }
  }

  private async readModels(cachedOnly: boolean, request: number) {
    if (this.switchingProvider) return
    const provider = this.provider
    const selectionAtStart = this.modelID
    const result = await call<ModelOption[]>(cachedOnly ? { op: 'models.cached', taskID: this.taskID, provider } : { op: 'models', taskID: this.taskID })
    if (request !== this.discovery || this.disposed || provider !== this.provider || !result.ok || !result.value.length) return
    if (this.modelID === selectionAtStart) {
      const saved = await call<string | null>({ op: 'model.get', taskID: this.taskID })
      if (this.disposed || request !== this.discovery || provider !== this.provider) return
      if (saved.ok && saved.value && this.modelID === selectionAtStart) {
        if (this.pickerModel === this.modelID) this.pickerModel = saved.value
        this.modelID = saved.value
      }
    }
    const untouchedEffort = this.pickerEffort === this.effort
    this.models = result.value
    if (!this.models.some(m => m.id === this.pickerModel)) this.pickerModel = this.modelID
    const offered = this.selectedModel?.supportedEfforts
    if (offered?.length && !offered.includes(this.effort)) {
      this.effort = offered.includes('medium') ? 'medium' : offered[0]
      if (untouchedEffort && this.pickerModel === this.modelID) this.pickerEffort = this.effort
      // The CLI and sends read the effort the composer shows.
      void call({ op: 'effort.set', taskID: this.taskID, effort: this.effort })
    }
    if (this.pickerOpen && !this.offeredEfforts.includes(this.pickerEffort)) {
      this.pickerEffort = this.offeredEfforts.includes('medium') ? 'medium' : this.offeredEfforts[0]
    }
  }

  selectModel(id: string) {
    this.pickerModel = id
    const offered = this.offeredEfforts
    if (!offered.includes(this.pickerEffort)) this.pickerEffort = offered.includes('medium') ? 'medium' : offered[0]
  }

  selectEffort(value: string) {
    if (allEfforts.includes(value as Effort)) this.pickerEffort = value as Effort
  }

  /** Closing commits what changed: the model, then the effort. */
  async closePicker() {
    if (!this.pickerOpen) return
    this.pickerOpen = false
    const model = this.pickerModel
    const effort = this.pickerEffort
    if (model && model !== this.modelID && this.models.some(option => option.id === model)) {
      const result = await call({ op: 'model.set', taskID: this.taskID, modelID: model })
      if (!result.ok) { this.error = result.message; return }
      this.modelID = model
    }
    if (effort !== this.effort) {
      const result = await call({ op: 'effort.set', taskID: this.taskID, effort })
      if (!result.ok) { this.error = result.message; return }
      this.effort = effort
      this.effortKnown = true
    }
  }

  // MARK: Sending

  /** The action of the press that started the next send, which its request carries (BridgeRequest.actionID). */
  private sendAction?: string

  /**
   * PHControlDiagnostic.activate: records a Send or Stop press (ui.interaction.started, with the
   * control, task, input source and whether it was disabled, never the text) under a new action
   * ID, which the daemon request it starts carries so the press links to its outcome.
   */
  interaction(control: string, kind: 'send' | 'stop', inputSource: string, disabled = false): string {
    const actionID = crypto.randomUUID().toUpperCase()
    void window.playhouse.recordDiagnostic({ event: 'ui.interaction.started', fields: {
      control, kind, taskID: this.taskID.toUpperCase(), disabled: String(disabled), inputSource, view: 'electron/composer'
    } }, actionID)
    return actionID
  }

  /** Whether a send has to ask for the Suggestions from folder first, and how it asks (the task view sets them). */
  needsFolder?: () => Promise<boolean>
  requestFolder?: () => void

  /** Return (or Send): a schedule, a steer while a turn runs, else a new turn (submitDraft). */
  submit(readOnly: boolean, schedule?: () => void, actionID?: string) {
    if (readOnly || this.preparing) return
    this.sendAction = actionID
    if (schedule) { schedule(); return }
    if (this.activeTurn) { void this.steer(); return }
    void this.send()
  }

  pressSend(readOnly: boolean, schedule?: () => void) {
    this.sendPressedAt = performance.now()
    const actionID = this.interaction('send-message-button', 'send', 'mouse', readOnly || this.preparing)
    this.submit(readOnly, schedule, actionID)
  }

  /**
   * sendMessage: shows the prompt and empties the composer at once, saves the typed text as the
   * draft the daemon replaces with the submitted prompt (composerSubmission), sets the effort and
   * runs the turn. A send that never reached the conversation gives the text back with its error.
   */
  async send(options: { override?: string; startsImplementation?: boolean } = {}) {
    const transcript = this.transcript
    if (this.responding || this.preparing || this.historyLoading || this.userInputRequest) return
    // isRepositoryRootConfigured: a send that needs the Suggestions from folder asks for it instead,
    // keeping the draft (SuggestionsFolderPrompt.request).
    if (this.needsFolder && await this.needsFolder()) { this.requestFolder?.(); return }
    // Pending comments take precedence over Goal entry: they go to the conversation as a message.
    const commented = this.hasComments && options.override === undefined
    if (commented && this.enteringGoal && !options.startsImplementation) this.enteringGoal = false
    if (this.enteringGoal && !options.override && !options.startsImplementation) {
      const objective = this.draft.trim()
      if (!objective || objective.length > 4000) { this.error = 'Goal text must contain 1 to 4,000 characters.'; return }
      if (this.provider !== 'claude') { await this.setCodexGoal(objective); return }
      this.enteringGoal = false
      this.supersedeGoalReads()
      this.goal = { objective, status: 'active' }
      return this.run(`/goal ${objective}`, this.draft, this.images, 'default', transcript, true)
    }
    if (options.override !== undefined) return this.run(options.override, undefined, [], this.mode, transcript)
    if (options.startsImplementation) {
      this.enteringGoal = false
      this.setMode('default')
      return this.run(planHandoff(this.draft), this.draft, this.images, 'default', transcript)
    }
    if (!this.hasContent && !commented) return
    return this.run(this.draft, this.draft, this.images, this.mode, transcript)
  }

  private async setCodexGoal(objective: string) {
    const draft = this.draft
    this.enteringGoal = false
    this.draft = ''
    this.error = ''
    // The objective leaves the draft before the Goal is set (replaceDraft goal_submit), so the
    // record the Goal's status change refreshes can't bring an autosaved objective back.
    this.pendingWrites++
    // Setting a Goal waits for the turn it starts, as a send does (isResponding while mutateGoal runs).
    this.beginResponding()
    try {
      await this.persist()
      const result = await call<Goal | null>({ op: 'goal', taskID: this.taskID, action: 'set', objective })
      if (!result.ok) {
        this.draft = draft
        this.enteringGoal = true
        this.error = result.message
        void this.persist()
        return
      }
      if (result.value) this.transcript?.noteGoal(result.value)
      this.supersedeGoalReads()
      this.goal = result.value ?? { objective, status: 'active' }
    } finally {
      this.endResponding()
      this.pendingWrites--
    }
  }

  private async run(message: string, restorable: string | undefined, images: string[], mode: ConversationMode,
    transcript: TranscriptStore | undefined, goalSet = false) {
    clearTimeout(this.autosave)
    this.autosave = undefined
    // A send from the typed draft takes the unsent comments (and the pages they quote) with it.
    const extras = restorable !== undefined && !goalSet ? this.sendContext?.take(message) : undefined
    if (extras) message = extras.message
    const anchor = transcript?.lastRecordedID
    const local = transcript?.showLocalMessage(message, images)
    if (transcript) transcript.localSends++
    if (restorable !== undefined) {
      this.settled = ''
      this.draft = ''
      this.images = []
    }
    // A new send ends the window's local stop: an earlier Stop still settling no longer decides
    // what this turn shows (ConversationComposerFlow's isPausingResponse = false, sendGeneration).
    this.pausing = false
    this.sendGeneration++
    // A new turn's question is a new request, even when the provider reuses an earlier one's ID
    // (a restarted provider numbering its requests again).
    this.answeredRequest = undefined
    this.beginResponding()
    this.preparing = true
    this.sendsInFlight++
    this.error = ''
    this.suggestion = undefined
    let revision: number | undefined
    if (restorable !== undefined) {
      await this.writes
      const saved = await call<Task | null>({ op: 'draft.save', taskID: this.taskID, prompt: restorable, images })
      if (saved.ok) revision = saved.value?.draftRevision
      this.submittedDraftRevision = revision
    }
    // A send before the saved effort is read runs with it; saving the default here would replace it.
    if (this.effortKnown) await call({ op: 'effort.set', taskID: this.taskID, effort: this.effort })
    const stopsAtStart = this.stopsRequested
    const generation = this.sendGeneration
    const actionID = this.sendAction
    this.sendAction = undefined
    const result = await new Promise<TurnResult>(resolve => {
      window.playhouse.runTurn({
        op: 'send', taskID: this.taskID, message, images, mode, model: this.modelID,
        submission: restorable !== undefined ? { text: restorable, draftRevision: revision } : undefined, actionID,
        ...withExtras(this.chatPages?.(), extras)
      }, update => {
        if (update.type === 'turn_starting' || update.type === 'started') this.preparing = false
        if (update.type === 'user_input' && update.userInputRequest && transcript) transcript.userInputRequest = update.userInputRequest
      }, resolve)
    })
    this.sendsInFlight--
    // A stop that answered while this send was still in flight ends with it.
    if (this.sendsInFlight === 0 && this.stopsInFlight === 0) this.pausing = false
    this.endResponding()
    this.preparing = false
    if (transcript) transcript.localSends = Math.max(0, transcript.localSends - 1)
    this.focusRequest++
    const succeeded = () => {
      this.settled = this.draft
      this.revision = undefined
      void transcript?.refresh()
      void this.refreshQueue()
      void this.loadSuggestion()
      if (goalSet || this.goal) void this.loadGoal()
    }
    if (result.ok) {
      extras?.settle('sent')
      succeeded()
      return
    }
    const stopped = result.code === 'turn_stopped'
    // A user interrupt ends the turn without a send error.
    if (!stopped && (this.pausing || this.stopsRequested > stopsAtStart)) {
      extras?.settle('sent')
      void transcript?.refresh()
      return
    }
    // Stop can arrive before dispatch or after the provider has accepted the prompt.
    // Only unsent prompts should return to the composer.
    {
      // A failed history read is not a negative delivery receipt. Retry
      // only the read, keeping the original anchor even on a very long turn.
      const checkDelivery = () => window.playhouse.history(this.taskID, {
        limit: result.code === 'bridge_closed' ? 80 : 1, checkSubmission: message,
        submittedAfter: anchor, includeTask: result.code === 'bridge_closed'
      })
      let check = await checkDelivery()
      for (const delay of [80, 250, 750]) {
        if (check.ok || generation !== this.sendGeneration || this.disposed) break
        await sleep(delay)
        check = await checkDelivery()
      }
      if (check.ok && check.value.submissionIsRecorded) {
        extras?.settle('recorded')
        if (stopped) {
          void transcript?.refresh()
          return
        }
        // Recovery can finish before the replacement daemon gets a watcher (the native
        // sendFinishedWhileDaemonWasDown). A turn the restart cut off leaves a status message or
        // its prompt pending or back in the draft; one that finished leaves none, and has its reply.
        const settled = check.value.task
        if (result.code === 'bridge_closed' && generation === this.sendGeneration && settled &&
            settled.status !== 'In Progress' && !settled.statusMessage && !settled.pendingSubmittedPrompt && !(settled.hasUnsentDraft && settled.savedPrompt === message)) {
          const rows = check.value.messages
          const prompt = rows.slice().reverse().find(row => row.role === 'user' && row.text === message)
          if (prompt?.turnID && rows.slice(rows.indexOf(prompt) + 1).some(row =>
            row.role === 'assistant' && row.turnID === prompt.turnID && row.phase !== 'commentary')) return succeeded()
        }
        void transcript?.refresh()
        this.error = result.message
        return
      }
    }
    if (revision === this.submittedDraftRevision) this.submittedDraftRevision = undefined
    extras?.settle('failed')
    if (local) transcript?.removeLocalMessage(local)
    if (goalSet) { this.enteringGoal = true; this.goal = undefined }
    if (restorable !== undefined) {
      // Stopped before the agent started, the daemon put the prompt back as the draft, possibly
      // merged with a steer stopped with it: keep text from both (ConversationComposerFlow).
      // A rejected send's prompt may be back as the draft too (the daemon restores a submission it
      // refused), and this window may have adopted that record while it checked delivery.
      const restored = await window.playhouse.task(this.taskID)
      // A send started meanwhile owns the composer now; this one's prompt stays out of it (sendGeneration).
      if (generation !== this.sendGeneration) return
      const saved = restored?.hasUnsentDraft ? restored.savedPrompt ?? '' : ''
      const local = this.draft
      // The window may already show the restored prompt (it adopted the daemon's draft while the send settled).
      if (local === restorable && (!saved || saved === restorable)) this.draft = restorable
      else if (!stopped && saved && saved.startsWith(restorable) && (!local || local === saved)) this.draft = saved
      else if (!stopped && saved && saved.startsWith(restorable) && saved !== local) this.draft = `${saved}\n${local}`
      else if (!saved || saved === local || saved === `${restorable}\n\n${local}`) this.draft = [restorable, local].filter(Boolean).join('\n')
      else if (!local || saved.endsWith(`\n${local}`)) this.draft = saved
      else this.draft = `${saved}\n${local}`
      const savedImages = restored?.hasUnsentDraft ? restored.draftImageDataURLs ?? [] : []
      const merged = [...new Set([...images, ...savedImages, ...this.images])].slice(0, maxImages)
      this.images = merged
      if (restored && this.draft === saved && merged.length === savedImages.length && merged.every((url, at) => url === savedImages[at])) {
        this.settled = this.draft
        this.revision = restored.draftRevision
      } else void this.persist()
    }
    if (stopped) void transcript?.refresh()
    else this.error = result.message
  }

  /** steerCurrentTurn: the message joins the running turn; one the turn missed waits in the queue. */
  async steer() {
    if (!this.activeTurn || (!this.hasContent && !this.hasComments)) return
    const draft = this.draft
    const extras = this.hasComments ? this.sendContext?.take(draft) : undefined
    const text = extras?.message ?? draft
    const images = this.images
    const local = this.transcript?.showLocalMessage(text, images, true)
    this.clearHandedOff('steer_started')
    this.error = ''
    const result = await call<{ accepted: boolean; queued: boolean }>({ op: 'steer', taskID: this.taskID, message: text, images })
    if (!result.ok) {
      if (local) this.transcript?.removeLocalMessage(local)
      extras?.settle('failed')
      this.giveBack(draft, images)
      if (result.code !== 'turn_stopped') this.error = result.message
      return
    }
    if (result.value.accepted) { extras?.settle('sent'); return }
    if (local) this.transcript?.removeLocalMessage(local)
    if (!result.value.queued) {
      const missed = await call({ op: 'queue.missed-steer', taskID: this.taskID, message: text, images })
      if (!missed.ok) {
        extras?.settle('failed')
        this.giveBack(draft, images)
        this.error = missed.message
        return
      }
    }
    extras?.settle('sent')
    void this.refreshQueue()
    this.transcript?.changed()
  }

  /** Queue message: the follow-up waits for the running turn to end. */
  async queueDraft() {
    if (!this.activeTurn || !this.draft.trim() || this.preparing) return
    const text = this.draft
    const images = this.images
    const result = await call<QueuedMessage | null>({ op: 'queue', taskID: this.taskID, message: text, images })
    if (!result.ok) { this.error = result.message; return }
    this.clearHandedOff('queue_accepted')
    this.error = ''
    void this.refreshQueue()
  }

  // MARK: Stop

  /** The confirmation the alert last showed; Stop All runs after the alert has closed. */
  private shownStopConfirmation: string | undefined

  dismissStopConfirmation() {
    if (this.stopConfirmation) this.shownStopConfirmation = this.stopConfirmation
    this.stopConfirmation = undefined
  }

  /** Stop All: stops the turn and its background work with the confirmation the alert showed. */
  confirmStop() {
    const confirmationID = this.stopConfirmation ?? this.shownStopConfirmation
    this.shownStopConfirmation = undefined
    this.stopConfirmation = undefined
    if (confirmationID) return this.stop(confirmationID)
  }

  /** pauseResponse: the window shows the stop at once; the daemon and the provider catch up. */
  async stop(confirmationID?: string, actionID?: string) {
    if (this.pausing) return
    if (!confirmationID && performance.now() - this.sendPressedAt < stopGuard) return
    this.pausing = true
    this.stopsRequested++
    this.responding = false
    this.stopConfirmation = undefined
    this.shownStopConfirmation = undefined
    const generation = this.sendGeneration
    this.stopsInFlight++
    let interrupted = false
    try {
      let result = await call<{ interrupted: boolean; confirmationID?: string }>({ op: 'stop', taskID: this.taskID, confirmationID, actionID })
      // This window's send may not have reached the daemon when the stop did.
      for (let attempts = 50; result.ok && !result.value.interrupted && !result.value.confirmationID && this.sendsInFlight > 0 &&
        this.pausing && generation === this.sendGeneration && attempts > 0; attempts--) {
        await sleep(100)
        result = await call({ op: 'stop', taskID: this.taskID, confirmationID, actionID })
      }
      // A send that started meanwhile owns the window's state now.
      if (generation !== this.sendGeneration) return
      interrupted = result.ok && result.value.interrupted
      if (!result.ok) this.error = result.message
      else if (result.value.confirmationID) this.stopConfirmation = result.value.confirmationID
    } finally {
      this.stopsInFlight--
      // The stop shows until the send it stopped has ended too (isPausingResponse): a stop the
      // daemon answers at once for a send still waiting behind an earlier turn keeps Send shown.
      // A refused or failed stop, or one awaiting confirmation, leaves the turn running: Stop returns.
      if (generation === this.sendGeneration && (this.sendsInFlight === 0 || !interrupted)) this.pausing = false
    }
  }

  // MARK: Queue

  private steeringRows = new Set<string>()
  private queueRevision = 0
  async refreshQueue() {
    const revision = ++this.queueRevision
    const result = await call<QueuedMessage[]>({ op: 'queue.list', taskID: this.taskID })
    if (!this.disposed && result.ok && revision === this.queueRevision) this.queue = result.value.filter(row => !this.steeringRows.has(row.id))
  }

  /** The rows the panel shows: everything but a follow-up already starting. */
  get waitingFollowUps(): QueuedMessage[] { return this.queue.filter(message => message.state !== 'dispatching') }

  startEditing(message: QueuedMessage) { this.editing = { id: message.id, text: message.text } }
  cancelEditing() { this.editing = undefined }

  async saveEditing() {
    const editing = this.editing
    if (!editing) return
    const original = this.queue.find(message => message.id === editing.id)
    // A blank follow-up with no image can't be saved: the editor stays open (Save is disabled).
    if (!editing.text.trim() && !original?.imageDataURLs.length) return
    this.editing = undefined
    if (!original || original.text === editing.text) return
    const result = await call({ op: 'queue.edit', taskID: this.taskID, messageID: editing.id, message: editing.text })
    if (!result.ok) this.error = result.message
    void this.refreshQueue()
  }

  async removeQueued(id: string) {
    const result = await call({ op: 'queue.remove', taskID: this.taskID, messageID: id })
    if (!result.ok) this.error = result.message
    void this.refreshQueue()
  }

  async steerQueued(message: QueuedMessage) {
    const local = this.transcript?.showLocalMessage(message.text, message.imageDataURLs, true)
    this.steeringRows.add(message.id)
    this.queue = this.queue.filter(row => row.id !== message.id)
    const result = await call<{ accepted: boolean }>({ op: 'queue.steer', taskID: this.taskID, messageID: message.id })
    this.steeringRows.delete(message.id)
    if (!result.ok || !result.value.accepted) {
      if (local) this.transcript?.removeLocalMessage(local)
      if (!result.ok) this.error = result.message
      // The turn ended first, so the follow-up ran as a turn of its own: read it now, as natively.
      void this.transcript?.refresh()
    }
    void this.refreshQueue()
  }

  async retryQueued(id: string) {
    this.error = ''
    const result = await new Promise<TurnResult>(resolve => {
      window.playhouse.runTurn({ op: 'queue.retry', taskID: this.taskID, messageID: id }, update => {
        if (update.type === 'user_input' && update.userInputRequest && this.transcript) this.transcript.userInputRequest = update.userInputRequest
      }, resolve)
    })
    if (!result.ok) this.error = result.message
    else if (!result.value.accepted) this.error = 'The queued follow-up still needs your attention.'
    void this.refreshQueue()
    this.transcript?.changed()
  }

  // MARK: Questions

  answer(questionID: string, change: Partial<Answer>) {
    const current = this.answers[questionID] ?? { other: '', text: '' }
    this.answers = { ...this.answers, [questionID]: { ...current, ...change } }
  }

  /** Every question has an answer: a choice, Other with text, or typed text. */
  answersComplete(request: UserInputRequest): boolean {
    return request.questions.every(question => {
      const answer = this.answers[question.id]
      if (!answer) return false
      if (question.options.length === 0) return answer.text.trim() !== ''
      if (answer.choice === '__other__') return answer.other.trim() !== ''
      return answer.choice !== undefined
    })
  }

  /** Submit answers: the card hides while the agent takes them; one it refuses comes back with the error. */
  async submitAnswers(request: UserInputRequest) {
    if (!this.answersComplete(request)) return
    const answers: Record<string, string[]> = {}
    for (const question of request.questions) {
      const answer = this.answers[question.id]
      answers[question.id] = question.options.length === 0 ? [answer.text] : answer.choice === '__other__' ? [answer.other] : [answer.choice ?? '']
    }
    this.answeredRequest = request.id
    this.beginResponding()
    this.error = ''
    const transcript = this.transcript
    const result = await new Promise<TurnResult>(resolve => {
      window.playhouse.runTurn({ op: 'answer-user-input', taskID: this.taskID, requestID: request.id, answers, model: this.modelID }, update => {
        if (update.type === 'user_input' && update.userInputRequest && transcript) transcript.userInputRequest = update.userInputRequest
      }, resolve)
    })
    this.endResponding()
    if (result.ok && result.value.accepted !== false) {
      this.answers = {}
      void transcript?.refresh()
      return
    }
    this.answeredRequest = undefined
    this.error = result.ok ? `${this.providerName} couldn't accept those answers. Please check the responses and try again.` : result.message
    void transcript?.refresh()
  }

  // MARK: Goal and suggestion

  /** The goal was met by a turn that was still running, whose end records the achievement. */
  private goalMetInTurn = false
  private goalMetTurnID?: string
  private goalReads = 0
  private goalReadApplied = 0

  /** The window changed the goal itself: a read begun before that no longer says what it is. */
  private supersedeGoalReads() {
    this.goalReadApplied = ++this.goalReads
    if (this.transcript) this.transcript.completedGoalTurnID = undefined
  }

  /** The task's Goal; `activeOnly` (a turn starting) replaces what shows only with an active Goal. */
  async loadGoal(activeOnly = false) {
    const read = ++this.goalReads
    const endedBefore = this.transcript?.completedGoalTurnID
    const result = await call<Goal | null>({ op: 'goal', taskID: this.taskID, action: 'get' })
    if (this.disposed || !result.ok) return
    if (activeOnly && result.value?.status !== 'active') return
    // Reads can overlap (a turn's end, its send's own end); one that a newer read overtook is stale.
    if (read < this.goalReadApplied) return
    this.goalReadApplied = read
    const goal = result.value ?? undefined
    const transcript = this.transcript
    // An unmet goal wasn't met by a turn that had ended when this read began; one that ended since may have.
    if (transcript && goal?.status !== 'complete' && transcript.completedGoalTurnID === endedBefore) transcript.completedGoalTurnID = undefined
    if (goal && transcript) {
      // A goal this window saw pursued and now finds met was met by the turn that just ended: its
      // row follows that turn's last recorded message (refreshGoalAfterTurn), once the history has
      // it. A goal already met when the conversation opens follows its objective's turn.
      const metHere = goal.status === 'complete' && (this.goalMetInTurn || (!!this.goal && this.goal.status !== 'complete'))
      const waits = () => metHere && transcript.goalTurnPending(this.provider)
      if (goal.status === 'complete' && !transcript.goalIsRecorded(goal) && !waits()) await transcript.refresh()
      if (this.disposed || read < this.goalReadApplied) return
      // Codex names the turn that ended, or (its end was missed) it is the one that ran when the goal
      // was first seen met; a Claude goal was met by the newest one.
      if (!metHere) this.goalMetTurnID = undefined
      else if (waits()) this.goalMetTurnID ??= transcript.latestTurnID
      const turnID = this.provider === 'codex' ? transcript.completedGoalTurnID ?? this.goalMetTurnID : metHere ? transcript.timeline.latestTurnID : undefined
      this.goalMetInTurn = !transcript.noteGoal(goal, turnID, waits()) && metHere
    }
    this.goal = goal
  }

  async goalAction(action: 'pause' | 'resume' | 'clear') {
    const goal = this.goal
    if (!goal) return
    if (action === 'resume' && this.provider === 'claude') {
      this.supersedeGoalReads()
      this.goal = { ...goal, status: 'active' }
      return this.run(`/goal ${goal.objective}`, undefined, [], 'default', this.transcript)
    }
    // Pausing or clearing an active goal stops its turn on purpose: that send ends without an error.
    if (action !== 'resume' && goal.status === 'active') this.stopsRequested++
    const result = await call<Goal | null>({ op: 'goal', taskID: this.taskID, action })
    if (!result.ok) { this.error = result.message; return }
    if (action !== 'clear' && result.value) this.transcript?.noteGoal(result.value)
    this.supersedeGoalReads()
    this.goal = action === 'clear' ? undefined : result.value ?? { ...goal, status: action === 'pause' ? 'paused' : 'active' }
  }

  async loadSuggestion() {
    const result = await call<PromptSuggestion | null>({ op: 'suggestion', taskID: this.taskID })
    if (this.disposed || !result.ok) return
    const next = result.value ?? undefined
    const current = this.suggestion
    // The same suggestion read again keeps its chip (a new object would redraw it).
    if (next && current && next.text === current.text && next.source === current.source && next.turnID === current.turnID) return
    this.suggestion = next
  }

  /**
   * refreshPromptSuggestion(recover: true): once the conversation is shown, an answered task left
   * waiting for the reader with no suggestion asks the daemon to generate one. The daemon skips a
   * dismissed suggestion and the off switch. Answers whether a generated call started.
   */
  async recoverSuggestion(status: string | undefined): Promise<boolean> {
    await this.loadSuggestion()
    if (this.disposed || this.suggestion || this.activeTurn || status !== 'Waiting Response') return false
    const result = await call<{ started: boolean }>({ op: 'suggestion.recover', taskID: this.taskID })
    return result.ok && result.value.started
  }

  /** The turn waiting on background work for the reader's reply (waitingReplyTurnID). */
  get waitingReplyTurnID(): string | undefined { return this.transcript?.waitingReplyTurnID }

  /**
   * visiblePromptSuggestion: after an answer, or while a turn waits on background work for the
   * reader's reply, that turn's own suggestion.
   */
  get visibleSuggestion(): PromptSuggestion | undefined {
    const suggestion = this.suggestion
    if (!suggestion || this.userInputRequest) return undefined
    const waiting = this.waitingReplyTurnID
    if (waiting) return suggestion.turnID === waiting ? suggestion : undefined
    return this.activeTurn ? undefined : suggestion
  }

  /**
   * sendPromptSuggestion: sends the suggestion as the reader's message, leaving what they typed.
   * A turn waiting on background work takes it as its reply (conversation.suggestion.send).
   */
  async sendSuggestion() {
    const suggestion = this.suggestion
    if (!suggestion) return
    const waiting = this.waitingReplyTurnID
    this.suggestion = undefined
    if (!waiting) {
      await this.send({ override: suggestion.text })
      return
    }
    const result = await new Promise<TurnResult>(resolve => {
      window.playhouse.runTurn({ op: 'suggestion.send', taskID: this.taskID, expectedWaitTurnID: waiting }, () => {}, resolve)
    })
    if (this.disposed) return
    if (result.ok) {
      void this.refreshQueue()
    } else {
      this.error = result.message
      void this.loadSuggestion()
    }
  }

  /** The suggestion the reader asked to edit over typed text, until Keep Draft or Replace (suggestionAwaitingReplaceConfirmation). */
  suggestionAwaitingReplace = $state.raw<PromptSuggestion | undefined>()

  /**
   * editPromptSuggestion: puts the suggestion in the composer for the reader to change and send
   * themselves. Text they typed is replaced only after they confirm (PromptSuggestions.editReplacesDraft).
   */
  editSuggestion() {
    const suggestion = this.suggestion
    if (!suggestion) return
    const typed = this.draft.trim()
    if (typed && typed !== suggestion.text.trim()) {
      this.suggestionAwaitingReplace = suggestion
      return
    }
    this.putSuggestionInComposer(suggestion)
  }

  /** putPromptSuggestionInComposer: the composer's own edit path, autosaved as the task's draft like typing. */
  putSuggestionInComposer(suggestion: PromptSuggestion) {
    this.suggestionAwaitingReplace = undefined
    this.typed(suggestion.text, false)
    this.focusRequest++
  }

  // MARK: Menus

  /** The `@` mention the caret is in, unless Escape dismissed the one at its location. */
  get mentionMatch() {
    if (this.slashMatch) return undefined
    const match = mentionQuery(this.draft, this.caret)
    return match && match.from !== this.dismissedMention && this.focused ? match : undefined
  }

  get slashMatch() {
    const match = slashQuery(this.draft, this.caret, name => this.listCommands.has(name))
    return match && match.from !== this.dismissedSlash && this.focused ? match : undefined
  }

  get mentionItems(): MentionItem[] {
    const match = this.mentionMatch
    return match ? mentionSuggestions(this.mentions, match.query) : []
  }

  /** When a press on a disabled row of an open menu last started. */
  private menuPressedAt = -Infinity

  /** A press in an open menu: a disabled row gets no mousedown that would keep the focus in the editor. */
  menuPressed(target: EventTarget | null) {
    if ((target as Element | null)?.closest('button:disabled')) this.menuPressedAt = performance.now()
  }

  /** The editor gained or lost the focus; a press on a menu's disabled row doesn't close the menu. */
  focusMoved(focused: boolean) {
    if (!focused && performance.now() - this.menuPressedAt < 500) { this.focusRequest++; return }
    this.focused = focused
    if (focused) this.caretMoved(this.caret)
  }

  /** The caret moved or the text changed: reads the catalogs a newly typed `@` or `/` needs. */
  caretMoved(offset: number | undefined) {
    const before = this.mentionMatch?.from
    const slashBefore = this.slashMatch?.query
    this.caret = offset
    const mention = this.mentionMatch
    if (mention && mention.from !== before) {
      this.mentionSelection = 0
      void call<MentionCatalog>({ op: 'mentions', taskID: this.taskID }).then(result => { if (result.ok) this.mentions = result.value })
    } else if (mention?.query !== undefined) this.mentionSelection = Math.min(this.mentionSelection, Math.max(0, this.mentionItems.length - 1))
    const slash = this.slashMatch
    if (!slash) {
      this.slash = undefined
      // A first edit can contain both the command and its filter before the
      // catalog has answered (fast typing or paste). Ask about the full query,
      // but only show a list after the daemon recognizes the command.
      const candidate = this.focused && slashQuery(this.draft, offset, () => true)
      if (candidate && candidate.from !== this.dismissedSlash) {
        this.slashSelection = 0
        void this.readSlash(candidate.query)
      } else this.slashRead++
      return
    }
    if (slash.query === slashBefore && this.slash) return
    this.slashSelection = 0
    void this.readSlash(slash.query)
  }

  private async readSlash(query: string) {
    const read = ++this.slashRead
    const result = await call<SlashMenu>({ op: 'slash.list', taskID: this.taskID, query, draft: this.draft })
    if (read !== this.slashRead || !result.ok) return
    for (const command of result.value.commands) if (command.list) this.listCommands.add(command.name)
    if (result.value.command && result.value.list) this.listCommands.add(result.value.command.name)
    if (this.slashMatch?.query !== query) return
    this.slash = result.value
    // A list still checking something slower (the MCP servers' sign-ins) is asked again in full,
    // and replaces the quick one when it answers for the same query.
    if (!result.value.list?.pending) return
    const complete = await call<SlashMenu>({ op: 'slash.list', taskID: this.taskID, query, draft: this.draft, complete: true })
    if (read !== this.slashRead || !complete.ok) return
    this.slash = complete.value
  }

  /**
   * The `/` menu for what is typed now: a read still answering for an earlier query shows its
   * commands narrowed to the typed prefix, so a row's index always names what is shown.
   */
  get slashMenu(): SlashMenu | undefined {
    const menu = this.slash
    const match = this.slashMatch
    if (!menu || !match || menu.list) return menu
    const name = match.query.toLowerCase()
    return { ...menu, commands: menu.commands.filter(command => command.name.startsWith(name)) }
  }

  /** A bare slash offers no menu when every command plugin is disabled. */
  get emptySlashCatalog() {
    return this.slashMatch?.query === '' && this.slash?.commands.length === 0 && !this.slash.list
  }

  get slashRows(): number {
    const menu = this.slashMenu
    if (!menu || !this.slashMatch) return 0
    return menu.list ? menu.list.items.length : menu.commands.length
  }

  /** The open menu takes the arrows, Return, Tab and Escape before the editor (ChatEditorKey). */
  key(key: EditorKey): boolean {
    if (this.slashMatch && this.slash && !this.emptySlashCatalog) {
      const count = this.slashRows
      if (key === 'dismiss') { this.dismissedSlash = this.slashMatch.from; this.slash = undefined; return true }
      if (count === 0) return false
      if (key === 'up') this.slashSelection = Math.max(0, this.slashSelection - 1)
      else if (key === 'down') this.slashSelection = Math.min(count - 1, this.slashSelection + 1)
      else void this.chooseSlash(this.slashSelection)
      return true
    }
    const mention = this.mentionMatch
    if (!mention) return false
    if (key === 'dismiss') { this.dismissedMention = mention.from; return true }
    const items = this.mentionItems
    if (items.length === 0) return false
    if (key === 'up') this.mentionSelection = Math.max(0, this.mentionSelection - 1)
    else if (key === 'down') this.mentionSelection = Math.min(items.length - 1, this.mentionSelection + 1)
    else this.insertMention(items[Math.min(this.mentionSelection, items.length - 1)])
    return true
  }

  insertMention(item: MentionItem) {
    const match = this.mentionMatch
    if (!match) return
    this.replace(match.from, match.to, `@${item.handle} `)
  }

  private replace(from: number, to: number, text: string) {
    this.edit = { id: ++this.editID, from, to, text }
  }

  /** Choosing a command opens its list or runs it; choosing an item runs the listed command with it. */
  async chooseSlash(index: number, button?: string) {
    const menu = this.slashMenu
    const match = this.slashMatch
    if (!menu || !match) return
    let command: string
    let item: string | undefined
    if (menu.list && menu.command) {
      const row = menu.list.items[index]
      if (!row || (row.disabled && !button)) return
      command = menu.command.name
      item = row.id
    } else {
      const entry = menu.commands[index]
      if (!entry || !entry.enabled) return
      if (entry.list) { this.replace(match.from, match.to, `/${entry.name} `); return }
      command = entry.name
    }
    this.slash = undefined
    this.dismissedSlash = match.from
    const draft = this.draft
    const result = await window.playhouse.conversation({
      op: 'slash.run', taskID: this.taskID, command, item, button, draft
    }, this.confirm) as Outcome<SlashOutcome>
    this.dismissedSlash = undefined
    if (!result.ok) {
      this.replace(match.from, match.to, '')
      this.error = result.message
      return
    }
    this.replace(match.from, match.to, result.value.text ?? '')
    for (const call of result.value.hostCalls) if (call.name !== 'confirm') this.hostCall(call)
  }

  /**
   * The standalone chat's page choices a send carries (its Recalling chips and New page), read and
   * cleared as the send starts; a task's composer has none.
   */
  chatPages: (() => { contextPages?: string[]; newPage?: boolean }) | undefined

  /** Asks the user a command's ui.confirm question (the window's plugin alert). */
  confirm: ((question: { title: string; message: string; confirm: string; destructive: boolean }) => Promise<boolean>) | undefined

  /** The draft and selection a composer placement's plugin reads (PluginComposerContext). */
  pluginContext() {
    const location = Math.min(Math.max(0, this.selection.location), this.draft.length)
    const length = Math.min(Math.max(0, this.selection.length), this.draft.length - location)
    return { draft: this.draft, selection: { location, length, text: this.draft.slice(location, location + length) } }
  }

  /** A plugin's `Playhouse.ui.composer` edit, applied to the draft and its selection (applyPluginComposerEdit). */
  pluginEdit(edit: { kind: string; text?: string }) {
    const { selection: { location, length } } = this.pluginContext()
    const text = edit.text ?? ''
    switch (edit.kind) {
      case 'setDraft': this.edit = { id: ++this.editID, from: 0, to: this.draft.length, text }; break
      case 'insertText': this.edit = { id: ++this.editID, from: location + length, to: location + length, text }; break
      case 'replaceSelection': this.edit = { id: ++this.editID, from: location, to: location + length, text, select: true }; break
      default: break
    }
    this.focusRequest++
  }

  /** Window actions a command asked for (the headless host records them). */
  hostCalls: ((call: SlashOutcome['hostCalls'][number]) => boolean) | undefined

  private hostCall(call: SlashOutcome['hostCalls'][number]) {
    if (call.name === 'composer.setMode') {
      const mode = (call.arguments as { mode?: string } | undefined)?.mode
      if (mode === 'plan') this.setMode('plan')
      else if (mode === 'goal' && this.supportsGoals) { this.enteringGoal = true; if (this.mode === 'plan') this.setMode('default') }
      return
    }
    this.hostCalls?.(call)
  }
}
