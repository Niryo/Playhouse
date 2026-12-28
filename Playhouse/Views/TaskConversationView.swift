import Foundation
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// Answers `sizeThatFits` for `CodeBlockTextView` and `SelectableAnnotationText`. One layout pass
/// proposes several widths, so heights are kept per width until the text changes. The height is
/// measured with the text view's own layout manager: a separate copy of the text laid out the
/// whole reply a second time at every new width, as on each frame of a chat resize, before the
/// view laid out its own copy again to draw it. Measured this way, the view's frame then takes
/// the width its text was just laid out for, and drawing reuses that layout.

package struct TaskConversationView: PHView {

    package struct PendingImage: Identifiable {
        package let id = UUID()
        package let dataURL: String
        package var image: PHPlatformImage?

        package init(dataURL: String, image: PHPlatformImage? = nil) {
            self.dataURL = dataURL
            self.image = image
        }
    }

    /// A steer the window shows before the provider has confirmed it.
    package struct PendingLocalSteer: Identifiable {
        package let id = UUID().uuidString
        package let text: String
        package let imageDataURLs: [String]

        package init(text: String, imageDataURLs: [String]) {
            self.text = text
            self.imageDataURLs = imageDataURLs
        }
    }


    package struct GoalAchievementTimelineEntry: Codable, Identifiable, Equatable {
        package let id: String
        package let summary: String
        package let afterMessageID: String

        package static let beforeFirstMessageID = "__before_first_message__"

        package init(id: String, summary: String, afterMessageID: String) {
            self.id = id
            self.summary = summary
            self.afterMessageID = afterMessageID
        }
    }

    @PHEnvironment(\.modelContext) package var modelContext
    @PHEnvironment(\.showTokenStats) package var showTokenStats
    /// Read untracked; `runtimeSlice` re-renders this view for its own task's changes.
    @PHEnvironment(ConversationRuntimeModel.self) package var runtimeModel
    @PHState package var runtimeSlice = ConversationRuntimeSliceObserver()
    @PHEnvironment(\.colorScheme) package var colorScheme
    #if os(macOS)
    @PHEnvironment(\.accessibilityReduceMotion) var reduceArtifactSidebarMotion
    #endif
    @PHAppStorage(WorkspaceSettings.defaultParentFolderKey, store: WorkspaceSettings.preferencesStore) package var defaultParentFolderPath = ""

    package let task: any ConversationSubject
    package var isNewTask = false
    package var isReadOnly = false
    /// The prompt a task opened from the Skills page's Fix with Agent sends on arrival.
    package var skillFixPrompt: String? = nil
    /// Text prefilled into the composer without starting a turn.
    package var initialDraft: String? = nil
    /// In the chat pane beside a plugin page, whose header the board draws: no task sidebar or header here.
    package var isPluginPageChat = false
    /// Shows another task's conversation, sending it the prompt once it opens.
    package var onOpenTask: (UUID, String) -> Void = { _, _ in }
    /// Opens with the schedule hint showing, set to this kind (the Scheduled Tasks popover's New Task).
    package var presentScheduleOnAppear: TaskScheduleKind? = nil
    package let onBack: () -> Void
    /// Told, as Back starts, whether this conversation is idle enough to be kept for a reopen.
    package var onBackRetainable: (Bool) -> Void = { _ in }

    /// The draft lives in an observable model, so a keystroke re-renders only views that read it
    /// (the composer inside `ComposerDraftScope`), not the whole transcript. Read `draft` (or
    /// `isSendDisabled`) during body evaluation only inside that scope; handlers may read it freely.
    @PHState package var composerDraft = ComposerDraftModel()
    @PHState package var toolCallExpansion = ToolCallExpansionState()
    /// Owns the transcript's scroll position; see `TranscriptScrollController`.
    @PHState package var transcriptScroll = TranscriptScrollController()
    @PHState private var historyPresentation = ConversationHistoryPresentation()
    @PHState private var workspaceWatcher = WorkspaceWatchLifetime()
    package var draft: String {
        get { composerDraft.text }
        nonmutating set { replaceDraft(newValue, origin: "model") }
    }

    package func replaceDraft(_ value: String, origin: String) {
        let previous = composerDraft.text
        if value != previous, origin != "editor" || value.utf8.count <= previous.utf8.count {
            recordDraftEvent("changed", origin: origin, fields: [
                "previousBytes": String(previous.utf8.count),
                "nextBytes": String(value.utf8.count)
            ])
        }
        composerDraft.text = value
    }

    package func recordDraftEvent(_ action: String, origin: String, fields: [String: String] = [:]) {
        var metadata = fields
        metadata["action"] = action
        metadata["origin"] = origin
        metadata["taskID"] = task.id.uuidString
        metadata["composerID"] = composerDraft.diagnosticID.uuidString
        metadata["threadID"] = task.activeConversationID
        metadata["turnID"] = isResponding ? messages.last?.turnID : nil
        metadata["turnGeneration"] = conversationRuntime.snapshot.activeTurnGenerations?[task.id.uuidString]?.uuidString
        metadata["responding"] = String(isResponding)
        metadata["loadingHistory"] = String(isLoadingHistory)
        metadata["draftRevision"] = composerDraft.lastSavedDraftEdit.map { String($0.timeIntervalSinceReferenceDate) }
        PlayhouseDiagnostics.record("composer.draft", fields: metadata)
    }
    /// Steers this window has shown but the turn's stream hasn't echoed yet, and
    /// the reverse. The turn streams every steer, including this window's own,
    /// but a reopened window no longer reads that stream, so it shows its own.
    @PHState package var unechoedLocalSteers: [String] = []
    @PHState package var unconfirmedStreamedSteers: [String] = []
    /// Steer bubbles shown before history gives them their turn's ID. They join the running
    /// turn, so they never start a turn of their own in the transcript.
    @PHState package var liveSteerMessageIDs: Set<String> = []
    /// Each turn stream this window reads, by its reply placeholder's ID, to the message its
    /// text goes to now. A steer moves what the turn writes after it below the steer.
    @PHState package var streamedReplyTargets: [String: String] = [:]
    /// Each turn stream's earlier messages that a steer closed with text still in them. The
    /// provider's item for that text settles there, above the steer, rather than below it.
    @PHState package var streamedRepliesAboveSteers: [String: [String]] = [:]
    /// This window's own sends whose turn stream it is reading right now.
    @PHState package var followedTurnStreams = 0
    /// A history reload for another caller's turn is running, and whether a
    /// newer revision arrived since it started.
    @PHState package var isFollowingHistory = false
    @PHState package var isWatchingRunningTurn = false
    @PHState package var followedHistoryIsStale = false
    @PHState package var unstreamedHistoryIsStale = false
    @PHState package var composerHeight: CGFloat = 28
    package var draftAutosaveTask: Task<Void, Never>? {
        get { composerDraft.autosaveTask }
        nonmutating set { composerDraft.autosaveTask = newValue }
    }
    package var isDraftUnsaved: Bool { draft != composerDraft.settledText }
    @PHState package var pendingImages: [PendingImage] = []
    /// The task's skill gallery covers the conversation, which keeps its draft underneath.
    @PHState package var isShowingSkills = false
    /// Counts Skills page openings. Each opening gets its own page identity, so reopening while
    /// the previous page is still sliding out builds a fresh page that reloads the catalog
    /// instead of reviving the closing one with what it read before.
    @PHState package var skillsPresentation = 0
    /// The highlighted row of the open mention menu.
    @PHState package var mentionSelection = 0
    /// The last chosen mention, which the editor inserts once.
    @PHState package var mentionEdit: ChatEditorEdit?
    /// The `@` whose menu Escape closed; it stays closed until another mention starts.
    @PHState package var dismissedMentionLocation: Int?
    /// The list of the command the `/` menu lists, from its plugin when that list opens.
    @PHState package var slashList: PluginCommandList?
    @PHState package var slashListCommand: String?
    /// A chosen command's handler is running; the menu stays closed meanwhile.
    @PHState package var isRunningSlashCommand = false
    /// The highlighted row of the open `/` menu.
    @PHState package var slashSelection = 0
    /// The `/` whose menu Escape closed; it stays closed until another command starts.
    @PHState package var dismissedSlashLocation: Int?
    /// What the next Skills page opening shows first, set by a `/mcp` or `/skill` row's buttons.
    @PHState package var skillsFocus: SkillsPageFocus?
    /// Whether the composer's editor has the keyboard, as the editor itself reports it.
    @PHState package var isComposerEditing = false
    @PHState package var selectedChatImage: PHPlatformImage?
    @PHState package var isGeneratingTitle = false
    @PHState package var chatPagesByTurnID: [String: StandaloneChatPage] = [:]
    /// The standalone chat's open parallel bubbles, whose placeholders the transcript shows
    /// after the turn each one returns after.
    @PHState package var parallelChatPlaceholders: [ParallelChatPlaceholder] = []
    @PHState package var modelSelection = ConversationModelSelection()
    @PHState package var conversationMode: ConversationMode = .code
    @PHState package var isEnteringGoal = false
    @PHState package var activeGoal: ThreadGoal?
    @PHState package var goalAchievementTimelineEntries: [GoalAchievementTimelineEntry] = []
    @PHState package var currentGoalGenerationID: String?
    @PHState package var currentGoalObjective: String?
    @PHState package var currentGoalTimeBaselineSeconds: Double?
    @PHState package var isGoalExpanded = false
    @PHState package var openingGoalRead: Task<Void, Never>?
    @PHState package var goalStatusUpdatedAt = Date.now
    /// Counts the goal reads a Claude turn's end starts, so a read its start began earlier, and
    /// that returns later, can't show the goal as still pursued after the end read found it met.
    @PHState package var goalAfterTurnReadCount = 0
    /// The schedule confirmed in the hint. While set, Send schedules the task instead of
    /// sending it; nothing is saved until then.
    @PHState package var composerSchedule: ComposerSchedule?
    /// What the open hint is editing.
    @PHState package var scheduleDraft = ComposerSchedule()
    /// Whether the schedule hint's date field holds a date it accepts. A field that takes typed
    /// text (GTK) can hold one it doesn't, such as a time already past; macOS's picker can't.
    @PHState package var isScheduleDateEntryValid = true
    @PHState package var isSchedulePopoverPresented = false
    @PHState package var isSavingSchedule = false
    @PHFocusState package var isScheduleTitleFocused: Bool
    @PHState package var providerBoundaries: [ConversationProviderBoundary] = []
    /// True while a switch this window showed is being saved.
    @PHState package var isSwitchingProvider = false
    /// The provider a switch shows before the task model has it: from the click
    /// until the daemon's write reaches this window's task.
    @PHState package var switchedProvider: ConversationProvider?
    /// The save of that switch, which a send waits for so it runs with the new provider.
    @PHState package var providerSwitch: Task<Void, Never>?
    @PHState package var providerNotice: String?
    /// The provider whose installer is running from the provider menu.
    @PHState package var installingProvider: ConversationProvider?
    @PHState package var messages: [ConversationMessage] = []
    // Oldest message currently rendered in the transcript. The transcript keeps a
    // window that starts here and runs to the newest message; opening a
    // conversation starts the window at the latest user turn.
    package var oldestRenderedMessageID: String? {
        get { historyPresentation.oldestRenderedMessageID }
        nonmutating set { historyPresentation.oldestRenderedMessageID = newValue }
    }
    /// Images of messages whose history page left them out, by `deferredImageKey`,
    /// read as their rows come up. An empty entry is a message that turned out to have none.
    @PHState package var deferredMessageImages: [String: [String]] = [:]
    @PHState package var deferredImageRequests: Set<String> = []
    @PHState package var deferredImageLoads: Set<String> = []
    /// An older page of history is being read to reveal above the window.
    @PHState package var isLoadingEarlierConversationMessages = false
    /// Messages older than `messages` that the daemon still holds. History is
    /// read a page at a time, and the next page loads once the reader scrolls
    /// past the oldest message already here.
    @PHState package var earlierStoredMessageCount = 0
    /// The newest message rendered while the reader browses an earlier chat page. The window
    /// then ends there instead of at the newest message, and grows downward as they scroll.
    package var renderedWindowEndID: String? {
        get { historyPresentation.renderedWindowEndID }
        nonmutating set { historyPresentation.renderedWindowEndID = newValue }
    }
    /// Messages left unloaded between a chat page the reader jumped to and the newest ones.
    @PHState package var historyGap: ConversationHistoryGap?
    @PHState package var isLoadingNewerConversationMessages = false
    /// Counts chat page jumps, so a page read that a later jump overtook is dropped.
    package var chatPageJumpCount: Int {
        get { historyPresentation.chatPageJumpCount }
        nonmutating set { historyPresentation.chatPageJumpCount = newValue }
    }
    /// The standalone chat's page labels. Only the labels read it, so the page the reader is on
    /// changes as they scroll without re-rendering the transcript.
    @PHState package var chatPageAnchors = ChatPageAnchorsModel()
    @PHAppStorage(WorkspaceSettings.chatPageAnchorsPinnedKey, store: WorkspaceSettings.preferencesStore)
    package var pinsChatPageAnchors = false
    /// Whether hovering the handle slid the unlocked page labels out.
    @PHState package var revealsChatPageAnchors = false
    /// The pending hover reveal or collapse.
    @PHState package var chatPageAnchorsHoverTransition: Task<Void, Never>?
    /// Which of the handle and the slid-out labels the pointer is over.
    @PHState package var hoveredChatPageAnchorsParts: Set<ChatPageAnchorsHoverPart> = []
    /// Earlier chat pages the next message recalls into the agent's context.
    @PHState package var recalledChatPages: [StandaloneChatPage] = []
    /// The user started a new page from the composer: the next message runs without the last
    /// page's context. Until then the transcript ends on that page's separator.
    @PHState package var startsNewChatPage = false
    /// A send that started a new page is running; its separator stays above the turn until the
    /// turn is filed on that page.
    @PHState package var sendsNewChatPage = false
    @PHState package var annotations: [ConversationAnnotation] = []
    /// Pending comments handed to the turn now running; they leave the saved draft until it ends.
    @PHState package var inFlightAnnotationIDs: Set<UUID> = []
    /// The selection whose comment popover or side chat bubble is open, which `selectionAction` names.
    @PHState package var annotationSelection: AnnotationSelection?
    @PHState package var selectionAction: SelectionAction = .sideChat
    @PHState package var currentTextSelection: AnnotationSelection?
    /// The task's side chats, saved or still answering their first question; ones with a source
    /// highlight their text purple. `SideChatStore` owns them, so they outlive this view.
    package var sideChats: [SavedSideChat] { SideChatStore.shared.sideChats(taskID: task.id) }
    @PHState package var activities: [ConversationActivity] = []
    /// Tool calls from every loaded turn, each shown in the timeline after the
    /// message it followed.
    @PHState package var timelineActivities: [ConversationActivity] = []
    /// How many earlier tool calls of the latest turn history left out of `activities`.
    @PHState package var omittedActivityCount = 0
    /// How many tool calls followed each loaded message whose earlier ones history left out.
    @PHState package var toolCallCounts: [String: Int] = [:]
    /// A reader's explicit choice takes precedence over the current turn's default.
    @PHState package var activityExpansionOverride: Bool?
    /// The live operation that has run long enough for its own row; see `activeProcess`.
    @PHState package var settledActiveProcessID: String?
    @PHState package var responseStartedAt: Date?
    @PHState package var completedResponseDuration: Int?
    @PHState package var collapsedProgressTurnIDs = Set<String>()
    /// Automatic messages the reader expanded past their preview, by their full text: a
    /// streamed message gets a new id once history reloads, and its text stays the same.
    @PHState package var expandedAutomaticMessageTexts = Set<String>()
    /// Activity rows the reader expanded past their one-line header, by activity id.
    @PHState package var expandedActivityIDs = Set<String>()
    @PHState package var selectedSubagent: ConversationActivity?
    @PHState package var subagentHistory: ConversationHistory?
    /// Re-reads the open agent while it is still working.
    @PHState package var subagentRefresh: Task<Void, Never>?
    @PHState package var isLoadingSubagent = false
    @PHState package var subagentError: String?
    /// `props.workspace.revision` for the conversation sidebar's plugins (Changes is one),
    /// bumped whenever the task's folders may have changed.
    @PHState package var workspaceRevision = 0
    @PHAppStorage(WorkspaceSettings.taskSidebarCollapsedKey, store: WorkspaceSettings.preferencesStore) package var isTaskSidebarCollapsed = false
    /// Add Plugin mode shows the sidebar expanded, so its placements are visible, without
    /// changing the saved collapsed preference it returns to.
    @PHAppStorage(WorkspaceSettings.pluginAddModeKey, store: WorkspaceSettings.preferencesStore) package var isPluginAddModeOn = false
    @PHAppStorage(WorkspaceSettings.appearanceKey, store: WorkspaceSettings.preferencesStore) package var pluginAppearance = "dark"
    @PHEnvironment(PluginRegistry.self) package var pluginRegistry
    /// How far the chat sidebar has widened for the open page labels.
    @PHEnvironment(\.chatPageAnchorsPush) package var chatPageAnchorsPush
    /// How far right the transcript's rows must start to clear the floating todo list; 0 without one.
    @PHState package var todosClearance: CGFloat = 0
    /// A modal, sidebar or page plugin opened from this conversation's placements.
    @PHState package var openConversationPlugin: PluginRecord?
    @PHState package var isStartingPluginTask = false
    package var isTaskSidebarShownCollapsed: Bool { isTaskSidebarCollapsed && !isPluginAddModeOn }
    /// A real task shows its sidebar (Changes, terminal and Skills buttons); a standalone
    /// chat, a plugin's authoring chat or a chat beside a plugin page shows only the conversation.
    package var hasTaskSidebar: Bool { !task.isStandaloneChat && task.authoringPluginID == nil && !isPluginPageChat }
    /// The open diff is rechecked one refresh at a time; a refresh asked for meanwhile runs once after.
    @PHState package var isRefreshingOpenDiff = false
    @PHState package var openDiffNeedsRefresh = false
    @PHState package var isTerminalPresented = false
    @PHAppStorage(TerminalPanelLayout.widthKey, store: WorkspaceSettings.preferencesStore)
    package var terminalPanelWidth = Double(TerminalPanelLayout.defaultWidth)
    @PHState package var terminalResizeStartWidth: CGFloat?
    @PHState package var terminalSession = NativeViews.factory.makeTerminalSession()
    @PHState package var selectedChange: WorkspaceChangeEntry?
    @PHState package var selectedDiff: WorkspaceFileDiff?
    @PHState package var isDiffPresented = false
    @PHState package var isLoadingDiff = false
    @PHState package var diffError: String?
    @PHState package var isMonacoReady = false
    @PHState package var monacoPresentation: DiffEditorPresentation?
    @PHState package var monacoError: String?
    @PHState package var diffChangeCount: Int?
    package var isLoadingHistory: Bool {
        get { historyPresentation.isLoadingHistory }
        nonmutating set { historyPresentation.isLoadingHistory = newValue }
    }
    /// False until this window's first history read finishes (messages, pending
    /// question and restored draft are in place). Before that the transcript's
    /// accessibility value says it is loading rather than reporting zero messages.
    package var hasLoadedConversation: Bool {
        get { historyPresentation.hasLoadedConversation }
        nonmutating set { historyPresentation.hasLoadedConversation = newValue }
    }
    @PHState var artifacts: [ConversationArtifact] = []
    @PHState var closedArtifactIDs: [UUID] = []
    @PHState var selectedArtifactID: UUID?
    @PHState var artifactsPresented = false
    @PHState var artifactPaneDismissed = false
    @PHState var artifactPaneWidth = 420.0
    @PHState var artifactDragStart: Double?
    @PHState package var isApplyingSavedRepositories = false
    @PHState package var isResponding = false
    @PHState package var isPreparingSubmittedMessage = false
    /// The user stopped the response. The window shows the stop at once and keeps showing it
    /// while the provider winds the turn down (or finishes launching it, only to stop it), so
    /// until that turn is really over its activity doesn't bring the Stop button back.
    @PHState package var isPausingResponse = false
    /// This window paused or cleared a Claude goal while its own send ran the goal's turn, so
    /// that send ends stopped on purpose: no error and nothing to continue.
    @PHState package var isStoppingTurnForGoal = false
    @PHState package var confirmsStoppingBackgroundWork = false
    /// The suggestion whose edit waits for the user to confirm replacing their typed draft.
    @PHState package var suggestionAwaitingReplaceConfirmation: PromptSuggestion?
    @PHState package var backgroundStopConfirmationID: String?
    @PHState package var interruptsInFlight = 0
    /// Identifies this window's newest send. An older send still unwinding after a stop leaves
    /// the composer state to the newer one.
    @PHState package var sendGeneration = 0
    @PHState package var sendsInFlight = 0
    /// Sends of this window still saving their prompt, before the daemon has them.
    @PHState package var sendsAwaitingDispatch = 0
    @PHState package var queuedMessages: [QueuedConversationMessage] = []
    /// A `.dispatching` follow-up is claimed for delivery: either reserved for a
    /// steer, or sent as its own turn and kept in the store until that whole turn
    /// ends. Only the others are still waiting for the user.
    package var waitingFollowUps: [QueuedConversationMessage] {
        queuedMessages.filter { $0.state != .dispatching && !steeringQueuedMessageIDs.contains($0.id) }
    }
    /// Steers shown in the transcript that the provider hasn't confirmed yet. They are
    /// delivered in the background, one at a time and in order.
    @PHState package var pendingLocalSteers: [PendingLocalSteer] = []
    @PHState package var steeringQueuedMessageIDs: Set<UUID> = []
    /// The follow-up whose row is open for editing, and the text it is being changed to.
    @PHState package var editingQueuedMessageID: UUID?
    @PHState package var queuedMessageEditText = ""
    @PHState package var steerDeliveryTail: Task<Void, Never>?
    /// The question card whose answers are on their way to the provider.
    @PHState package var sendingAsyncQuestionID: String?
    @PHState package var userInputRequest: ConversationUserInputRequest?
    // The live snapshot can still carry a request this window just answered.
    @PHState package var answeredUserInputRequestIDs: Set<String> = []
    // Safe replies this window streamed for secret recovery turns, which history hides.
    @PHState package var streamedRecoveryReplies: [String: String] = [:]
    // Text deltas waiting to be applied to `messages`; see `bufferStreamedTextDelta`.
    @PHState package var pendingTextDeltas = PendingStreamedTextDeltas()
    /// The streaming reply's text since it was last written to `messages`; see `LiveStreamedReply`.
    @PHState package var liveReply = LiveStreamedReply()
    @PHState package var userInputAnswers: [String: [String]] = [:]
    @PHState package var userInputOther: [String: String] = [:]
    @PHState package var userInputOtherSelected: Set<String> = []
    @PHState package var asyncQuestionAnswers: [String: String] = [:]
    @PHState package var answeredAsyncQuestionIDs: Set<String> = []
    @PHState package var errorMessage: String?
    @PHState package var pluginBridgeRecoveryError: String?
    @PHState package var actionNotice: String?
    @PHState package var isShowingWorkspaceEditor = false
    @PHState package var isShowingRepositoryPicker = false
    /// The open suggestions folder panel; nil while none is open.
    @PHState package var repositoryParentPanel: (any FileChooserPanel)?
    @PHState package var repositorySearch = ""
    @PHState package var repositorySuggestionIndex = 0
    /// The picker row's part the keyboard highlights (`row`, `replace` or `add`); nil until an arrow moves into the list.
    @PHState package var repositoryKeyboardTarget: String?
    @PHState package var lastSelectedRepositoryPaths: [String] = []
    @PHState package var didOverrideRepositoryDefault = false
    @PHState package var suggestedRepositories: [URL] = []
    @PHState package var expandedRepositoryPath: String?
    /// The +N button's list of the repository chips past the first three is open.
    @PHState package var isShowingRepositoryOverflow = false
    /// The worktree whose settings popover is open, from its repository's chip, by its chip
    /// key: unlike the record, the key stays the same while a pending worktree's branch is edited.
    @PHState package var repositoryBeingEditedKey: String?
    package var repositoryBeingEdited: RepositoryWorktreeRecord? {
        get { repositoryBeingEditedKey.flatMap { task.repositoryWorktrees.record(chipKey: $0) } }
        nonmutating set { repositoryBeingEditedKey = newValue.flatMap { task.repositoryWorktrees.chipKey(of: $0) } }
    }
    /// The chip settings' Add worktree branch field; empty names the branch from the task title.
    @PHState package var newWorktreeBranch = ""
    @PHState package var isAddingWorktree = false
    @PHState package var editedBranch = ""
    @PHState package var editedBranchFrom = ""
    @PHState package var editedMergeTarget = ""
    @PHState package var editingRepositoryField: String?
    @PHState package var recentRepositoryPaths: [String] = []
    @PHFocusState package var focusedRepositoryField: String?
    @PHFocusState package var isComposerFocused: Bool

    /// The comments still waiting in the composer: a pending comment the running turn already
    /// carries stays pending only until that turn ends, and is no longer the composer's to send.
    package var unsentAnnotations: [ConversationAnnotation] {
        annotations.filter(isUnsent)
    }

    package func isUnsent(_ annotation: ConversationAnnotation) -> Bool {
        annotation.pending && !inFlightAnnotationIDs.contains(annotation.id)
    }

    package var isSendDisabled: Bool {
        isApplyingSavedRepositories || (!composerDraft.hasText && pendingImages.isEmpty && unsentAnnotations.isEmpty && !isEnteringGoal) || isDisplayingActiveResponse || isStopLandingOnOwnSend || isLoadingHistory || !hasLoadedConversation || userInputRequest != nil
    }

    /// A new task can use either schedule, and a recurring template can be edited; an existing
    /// conversation can schedule a one-time message.
    package var canSchedule: Bool {
        task is BoardTask && !isReadOnly
    }

    /// The schedule saved on the task, which the hint edits.
    package var savedSchedule: ComposerSchedule? {
        (task as? BoardTask).flatMap(ComposerSchedule.init(task:))
    }

    package var isExistingConversation: Bool {
        guard let boardTask = task as? BoardTask else { return false }
        return ComposerSchedule.isExistingConversation(boardTask)
    }

    package var isScheduleSendDisabled: Bool {
        isApplyingSavedRepositories || isSavingSchedule || isLoadingHistory
            || (!composerDraft.hasText && pendingImages.isEmpty)
    }

    package var isRepositoryRootConfigured: Bool {
        // Standalone chat has no repository/worktree of its own, so it must never require the
        // app's global repository-root setting to be configured before sending.
        task.isStandaloneChat || task.authoringPluginID != nil || WorkspaceSettings.validDirectoryURL(for: defaultParentFolderPath) != nil
    }

    package var conversationRuntime: ConversationRuntimeModel.Untracked { runtimeModel.untracked }

    package var provider: ConversationProvider { switchedProvider ?? task.conversationProvider }

    /// Observed so the view refreshes when this task's turn starts or ends.
    /// Claude runs conversations in parallel, so a client-wide flag would miss
    /// this task's edge while another conversation keeps running.
    package var providerTurnIsActive: Bool {
        // A new conversation whose ID this window's model hasn't picked up from the daemon yet,
        // such as a plugin editor's first turn, is followed by its task's turn instead.
        guard let threadID = task.activeConversationID else { return conversationRuntime.isTurnActive(taskID: task.id) }
        return conversationRuntime.isTurnActive(threadID: threadID)
    }

    /// Claude can hold a pending question in several conversations at once, so
    /// this task reads the question from its own session rather than from the
    /// client-wide value.
    package var providerPendingUserInputRequest: ConversationUserInputRequest? {
        conversationRuntime.pendingUserInputRequest(forThread: task.activeConversationID ?? "")
    }

    /// The plan exists only once a first message was sent and the agent is not
    /// waiting on the user's answer to its questions.
    package var canShowStartImplementing: Bool {
        conversationMode == .plan && !isResponding && !isReadOnly
            && messages.contains(where: { $0.role == .user })
            && userInputRequest == nil && providerPendingUserInputRequest == nil
    }

    /// Why a task's plan can't be handed off to an implementation turn yet; transient loading
    /// states also disable the button but need no explanation. A chat never has a workspace
    /// root or a repository picker, so it keeps its disabled button without this reason.
    package var startImplementingUnavailableReason: String? {
        guard !task.isStandaloneChat else { return nil }
        return PlanImplementationHandoff.unavailableReason(workspaceRootPaths: task.workspaceRootPaths)
    }

    package var archivedFollowUpHint: String {
        let target = task.repositoryWorktrees.compactMap(\.mergeTarget).first
        return "Archived · a follow-up reopens this task in a fresh worktree from \(target ?? "the merge target")"
    }

    /// Provider switches wait for active turns and queued follow-ups to settle.
    package var canSwitchProvider: Bool {
        !isReadOnly && !isResponding && !isLoadingHistory && !isPreparingSubmittedMessage && !isSwitchingProvider
            && userInputRequest == nil && queuedMessages.isEmpty && task.status != .done
    }

    package var approvalNotice: String {
        "\(provider.displayName) requested an approval. Playhouse denied it because approval prompts are disabled."
    }

    package var diffHighlightStatus: String {
        guard let diffChangeCount else { return "Calculating changes…" }
        guard diffChangeCount > 0 else { return "No text changes" }
        return "\(diffChangeCount) change\(diffChangeCount == 1 ? "" : "s") highlighted"
    }

    /// Describes the editor the diff is actually rendered in: Monaco is loaded once per
    /// session, so a later diff reports the same editor it reused.
    package var monacoStartupDescription: String {
        guard isMonacoReady, let monacoPresentation else { return "Starting editor" }
        let reuse = monacoPresentation.reusedWarmEditor ? "reused" : "loaded"
        return "Editor \(monacoPresentation.editorTag) \(reuse), showing \(monacoPresentation.path)"
    }

    /// The user's newest message, steers included: the provider turn answering it is the latest
    /// one. Status nudges Playhouse sends after it continue that turn rather than start a new one.
    package static func latestUserTurnStart(in messages: [ConversationMessage]) -> Int? {
        messages.lastIndex { $0.role == .user && !$0.isPlayhouseSent }
    }

    package var latestConversationTurnID: String? {
        if let latestUserIndex = Self.latestUserTurnStart(in: messages) {
            return messages.dropFirst(latestUserIndex + 1).first(where: {
                $0.role == .assistant && $0.turnID != nil
            })?.turnID ?? messages[latestUserIndex].turnID
        }
        return messages.last(where: { $0.turnID != nil })?.turnID
    }

    /// The turns whose progress folds: each turn with a final answer, except `activeTurnID`
    /// while it is still being answered. A turn that recorded only commentary never folds,
    /// so its replies stay visible. Every load, page and live completion folds by this rule.
    package static func answeredTurnIDs(in messages: some Sequence<ConversationMessage>, excluding activeTurnID: String? = nil) -> Set<String> {
        Set(messages.lazy
            .filter { $0.role == .assistant && $0.phase == "final_answer" && (activeTurnID == nil || $0.turnID != activeTurnID) }
            .compactMap(\.turnID))
    }

    package var progressMessageIDs: Set<String> {
        guard let latestConversationTurnID,
              collapsedProgressTurnIDs.contains(latestConversationTurnID) else { return [] }
        return Set(messages.lazy.filter {
            $0.role == .assistant && $0.phase == "commentary" && $0.turnID == latestConversationTurnID
        }.map(\.id))
    }

    package var progressMessages: [ConversationMessage] {
        // Computed once: reading the property inside the filter rebuilt the set for every message.
        let ids = progressMessageIDs
        guard !ids.isEmpty else { return [] }
        return messages.filter { ids.contains($0.id) }
    }

    package var conversationMessages: [ConversationMessage] {
        let completedProgressIDs = progressMessageIDs
        // Read on every layout pass and every scroll sample, so the common case
        // of nothing collapsed must not copy the transcript.
        guard !completedProgressIDs.isEmpty else { return messages }
        return messages.filter { !completedProgressIDs.contains($0.id) }
    }

    /// Messages a conversation that established no window keeps rendered while it follows.
    package static let followedConversationMessageCount = 40
    /// Older messages revealed at a time as the reader nears the oldest rendered one. Each is
    /// rendered to be measured, so a few at a time keep scrolling up from stalling on a batch.
    package static let olderConversationMessageBatchSize = 2
    /// Loaded messages left above the rendered window when the next older page is read.
    package static let olderConversationMessagePrefetchCount = 20
    /// Messages read per history request: the newest page on open, then one
    /// more page each time the rendered window reaches the oldest loaded one.
    package static let historyPageSize = ConversationHistory.windowPageSize
    /// Messages a conversation renders when it opens, at most. A newest turn with more, as a
    /// long run of replies or a running turn's progress makes, opens on its newest messages;
    /// older ones render as the viewport needs them. Every row renders before it is measured,
    /// so opening on a whole long turn held the first frame up for seconds.
    package static let openedConversationMessageCount = 6

    /// Builds the Swift runtime metadata of this view's body type, which the first
    /// open of a conversation otherwise builds on the main thread before its first
    /// frame. The runtime caches it for the session and is safe from any thread.
    @discardableResult
    package nonisolated static func prepareBodyTypeMetadata() -> any PHView.Type {
        prepareBodyTypeMetadata(of: Self.self)
    }

    /// Reached generically, as SwiftUI reaches it: that path resolves the body's
    /// conformances, which naming the concrete `Body` type directly leaves for later.
    private nonisolated static func prepareBodyTypeMetadata<V: PHView>(of _: V.Type) -> any PHView.Type {
        #if os(Linux)
        V.Content.self
        #else
        V.Body.self
        #endif
    }

    /// First message of the newest user turn. Opening a conversation renders
    /// this message and everything after it, so the latest question sits at the
    /// top of the viewport with its answer below.
    package var latestConversationTurnStartID: String? {
        let allMessages = conversationMessages
        return latestLoadedTurnStartIndex(in: allMessages).map { allMessages[$0].id }
    }

    /// Where the rendered window starts when the conversation opens: the newest turn's first
    /// message when the turn has at most `openedConversationMessageCount` messages, otherwise
    /// the first of the newest that many.
    package var openingWindowStartID: String? {
        let allMessages = conversationMessages
        guard let turnStart = latestLoadedTurnStartIndex(in: allMessages) else { return nil }
        return allMessages[max(turnStart, allMessages.count - Self.openedConversationMessageCount)].id
    }

    private func latestLoadedTurnStartIndex(in messages: [ConversationMessage]) -> Int? {
        ConversationMessage.latestTurnStartIndex(
            in: messages, continuingIDs: liveSteerMessageIDs, mayContinueFirstTurn: earlierStoredMessageCount > 0
        )
    }

    /// The window runs from `oldestRenderedMessageID` to the newest message, or to
    /// `renderedWindowEndID` while the reader browses an earlier chat page.
    /// A conversation that was empty when it loaded establishes no window of
    /// its own, so it keeps the newest batch rendered as messages arrive.
    package var renderedConversationMessages: [ConversationMessage] {
        let allMessages = conversationMessages
        guard let oldestRenderedMessageID,
              let startIndex = allMessages.firstIndex(where: { $0.id == oldestRenderedMessageID }) else {
            return Array(allMessages.suffix(Self.followedConversationMessageCount))
        }
        if let endIndex = renderedWindowEndIndex(in: allMessages, from: startIndex) {
            return Array(allMessages[startIndex...endIndex])
        }
        return Array(allMessages[startIndex...])
    }

    package var hasOlderConversationMessages: Bool {
        // Answered from indices rather than by building the rendered window:
        // every scroll sample asks this question.
        if earlierStoredMessageCount > 0 { return true }
        let allMessages = conversationMessages
        guard let oldestRenderedMessageID,
              let startIndex = allMessages.firstIndex(where: { $0.id == oldestRenderedMessageID }) else {
            return allMessages.count > Self.followedConversationMessageCount
        }
        return startIndex > allMessages.startIndex
    }

    /// The turn's work sits above its first reply, or above a message steered into it before
    /// any reply. A steer continues the turn the user started, so work done before a steer
    /// never renders below it. When a later provider turn, such as one a Playhouse nudge woke,
    /// is the turn whose work the disclosure lists, the work sits where that turn's replies begin.
    package var activityDisclosureAnchorID: String? {
        let messages = conversationMessages
        if let turnStart = messages.indices.last(where: {
            ConversationMessage.startsUserTurn(at: $0, in: messages, continuingIDs: liveSteerMessageIDs)
        }) {
            let candidates = messages.dropFirst(turnStart + 1).filter {
                $0.role == .assistant || ($0.role == .user && !$0.isPlayhouseSent)
            }
            if let turnID = latestConversationTurnID,
               let first = candidates.first(where: { $0.turnID == turnID }) {
                return first.id
            }
            return candidates.first?.id
        }
        return conversationMessages.first(where: { $0.role == .assistant })?.id
    }

    package var shouldShowActivityDisclosure: Bool {
        !activities.isEmpty || !progressMessageIDs.isEmpty || isResponding || completedResponseDuration != nil || hasCompletedAssistantResponse
    }

    package var hasCompletedAssistantResponse: Bool {
        guard let latestUserIndex = Self.latestUserTurnStart(in: messages) else {
            return messages.contains { $0.role == .assistant && $0.phase == "final_answer" }
        }
        let messagesAfterLatestUser = messages.dropFirst(latestUserIndex + 1)
        if messagesAfterLatestUser.contains(where: {
            $0.role == .assistant && $0.phase == "final_answer"
        }) {
            return true
        }
        guard !providerTurnIsActive else { return false }
        return messagesAfterLatestUser.contains {
            $0.role == .assistant && $0.phase != "commentary" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    package var isDisplayingActiveResponse: Bool {
        isResponding && !hasCompletedAssistantResponse
    }

    package var responseStartedAtDefaultsKey: String {
        TaskPreferenceKeys.responseStartedAt(taskID: task.id)
    }

    package var completedResponseDurationDefaultsKey: String {
        TaskPreferenceKeys.completedResponseDuration(taskID: task.id)
    }

    package var goalAchievementTimelineDefaultsKey: String {
        TaskPreferenceKeys.goalAchievementTimeline(taskID: task.id)
    }

    package var goalGenerationDefaultsKey: String {
        GoalGenerationStore.generationIDKey(taskID: task.id)
    }

    package var goalGenerationObjectiveDefaultsKey: String {
        GoalGenerationStore.objectiveKey(taskID: task.id)
    }

    package var goalGenerationTimeBaselineDefaultsKey: String {
        GoalGenerationStore.timeBaselineKey(taskID: task.id)
    }

    /// Leave the transcript and native editor mounted from the first frame.
    /// The inspector and toolbar take their usual space while history arrives.
    package var isPreparingPanel: Bool {
        #if os(macOS)
        task.id == TaskConversationPanel.placeholder.id
        #else
        false
        #endif
    }
    @PHState private var didShowHistory = false
    package var showConversationControls: Bool {
        #if os(macOS)
        isPreparingPanel || didShowHistory || isNewTask || isReadOnly || presentScheduleOnAppear != nil || isPluginAddModeOn
        #else
        true
        #endif
    }

    /// The first part of `body`'s modifier chain, split off so the type checker handles each part in time.
    private var conversationBase: some PHView {
        AtomStack(props: StackProps(fill: "window")) {
            if !hasTaskSidebar {
                // The standalone chat sidebar reuses only the conversation transcript/composer,
                // not the repo-specific "Changes" sidebar a real task's worktree needs.
                AtomStack(common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "center")) { conversationPanel }
            } else {
                AtomStack(props: StackProps(clip: true)) {
                    // The terminal floats over the conversation's right edge rather than taking
                    // its width, so opening it never reflows the transcript or the composer.
                    AtomOverlay(props: OverlayProps(align: "trailing")) {
                        AtomStack(props: StackProps(axis: "h", spacing: 0)) {
                            if showConversationControls {
                                taskSidebar
                            } else {
                                AtomStack(common: AtomCommon(width: Double(isTaskSidebarShownCollapsed ? Self.collapsedSidebarWidth : Self.expandedSidebarWidth), fillHeight: true)) {}
                            }

                            AtomStack(props: StackProps(fill: "primary", fillOpacity: 0.08), common: AtomCommon(width: 1, fillHeight: true)) {}

                            AtomStack(common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "center")) { conversationPanel }
                        }
                    } overlay: {
                        if isTerminalPresented {
                            PHGeometryReader { geometry in
                                let available = conversationWidth(in: geometry.size.width)
                                let width = TerminalPanelLayout.clampedWidth(CGFloat(terminalPanelWidth), available: available)
                                AtomStack(common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "trailing")) {
                                    AtomStack(
                                        props: StackProps(axis: "h", spacing: 0, shadow: 12, shadowOpacity: 0.22, shadowX: -4, shadowY: 0),
                                        common: AtomCommon(width: Double(width))
                                    ) {
                                        terminalResizeHandle(width: width, available: available)
                                        PHNativeTerminalPanel(
                                            session: terminalSession,
                                            workspaceManager: workspaceManager,
                                            onClose: { setTerminalPresented(false) }
                                        )
                                    }
                                }
                            }
                            .transition(.move(edge: .trailing))
                        }
                    }
                }
            }
        }
        .alert("Stop background work?", isPresented: $confirmsStoppingBackgroundWork, presenting: backgroundStopConfirmationID) { confirmationID in
            // ATOM-GAP: an alert's actions must be plain Buttons with roles (Cancel has no atom role).
            PHButton("Keep Running", role: .cancel, diagnostic: .init(control: "keep-background-work", taskID: task.id, state: ["kind": "stop_confirmation", "confirmed": "false"])) {}
                .buttonHoverPointer() // ATOM-GAP: alert action, see above.
                .nativeHelp("Leave the turn and its background work running") // ATOM-GAP: alert action, see above.
            PHButton("Stop All", role: .destructive, diagnostic: .init(control: "stop-all-background-work", taskID: task.id, state: ["kind": "stop_confirmation", "confirmed": "true"])) { pauseResponse(confirmationID: confirmationID) } // ATOM-GAP: alert action, see above.
                .buttonHoverPointer() // ATOM-GAP: alert action, see above.
                .nativeHelp("Stop the turn and end its background work") // ATOM-GAP: alert action, see above.
        } message: { _ in
            PHText("This conversation has running background work. Stopping will end that work.") // ATOM-GAP: an alert's message must be a plain Text.
        }
        .alert("Replace your draft?", isPresented: PHBinding(
            get: { suggestionAwaitingReplaceConfirmation != nil },
            set: { if !$0 { suggestionAwaitingReplaceConfirmation = nil } }
        ), presenting: suggestionAwaitingReplaceConfirmation) { suggestion in
            // ATOM-GAP: an alert's actions must be plain Buttons with roles (Cancel has no atom role).
            PHButton("Keep Draft", role: .cancel, diagnostic: .init(control: "keep-draft-for-suggestion", taskID: task.id, state: ["kind": "suggestion_edit", "confirmed": "false"])) {} // ATOM-GAP: alert action, see above.
                .buttonHoverPointer() // ATOM-GAP: alert action, see above.
                .nativeHelp("Leave your draft as it is") // ATOM-GAP: alert action, see above.
                .accessibilityIdentifier("keep-draft-for-suggestion-button") // ATOM-GAP: alert action, see above.
            PHButton("Replace", role: .destructive, diagnostic: .init(control: "replace-draft-with-suggestion", taskID: task.id, state: ["kind": "suggestion_edit", "confirmed": "true"])) { putPromptSuggestionInComposer(suggestion) } // ATOM-GAP: alert action, see above.
                .buttonHoverPointer() // ATOM-GAP: alert action, see above.
                .nativeHelp("Replace your draft with the suggested prompt") // ATOM-GAP: alert action, see above.
                .accessibilityIdentifier("replace-draft-with-suggestion-button") // ATOM-GAP: alert action, see above.
        } message: { _ in
            PHText("The message box already has text. Editing the suggestion replaces it.") // ATOM-GAP: an alert's message must be a plain Text.
        }
        .pluginPresentation($openConversationPlugin, props: pluginProps, actions: pluginActions)
        .onChange(of: task.id, initial: true) {
            guard !isPreparingPanel else { return }
            runtimeSlice.observe(runtimeModel, taskID: task.id.uuidString) { [task] in
                task.allConversationIDs
            }
        }
        .onChange(of: task.id, initial: true) {
            guard !isPreparingPanel else { return }
            if !isReadOnly,
               let savedMode = WorkspaceSettings.preferencesStore.string(forKey: conversationModeDefaultsKey),
               let mode = ConversationMode(rawValue: savedMode) {
                conversationMode = mode
            }
            modelSelection.conversationContextMode = (try? conversationManager.contextMode(taskID: task.id)) ?? .full
            // A task that hasn't started reopens with Send in schedule mode. An existing
            // conversation's scheduled message waits in the composer, and Send sends it now.
            if let schedule = savedSchedule, !isExistingConversation {
                composerSchedule = schedule
                scheduleDraft = schedule
            }
            if let kind = presentScheduleOnAppear, !isReadOnly {
                scheduleDraft = composerSchedule ?? defaultScheduleDraft(kind: kind)
                isScheduleDateEntryValid = true
                Task { @MainActor in
                    // Let the composer lay out first, so the hint opens anchored to its button.
                    try? await Task.sleep(for: .milliseconds(300))
                    isSchedulePopoverPresented = true
                }
            }
            guard isNewTask else { return }
            isShowingRepositoryPicker = false
            lastSelectedRepositoryPaths = WorkspaceSettingsManager().lastSelectedRepositories
            isComposerFocused = true
            loadSuggestedRepositories()
            let savedRepositories = validLastSelectedRepositoryURLs
            if !savedRepositories.isEmpty {
                selectRepositories(savedRepositories, reopenPickerOnError: false, isApplyingDefault: true)
            }
        }
        .sheet(isPresented: $isShowingWorkspaceEditor) {
            WorkspaceRootsEditor(
                parentFolderURL: WorkspaceSettings.validDirectoryURL(for: defaultParentFolderPath),
                initialRoots: workspaceRootURLs,
                repositoryWorktrees: task.repositoryWorktrees,
                onSave: updateWorkspaceRoots
            )
        }
        .sheet(isPresented: PHBinding(
            get: { selectedChatImage != nil },
            set: { if !$0 { selectedChatImage = nil } }
        )) {
            if let selectedChatImage {
                ConversationImageViewer(image: selectedChatImage) {
                    self.selectedChatImage = nil
                }
            }
        }
        .task(id: task.id) {
            guard !isPreparingPanel else { return }
            #if os(macOS)
            if didShowHistory && !hasLoadedConversation {
                PlayhouseDiagnostics.record("conversation.panel.reused", fields: ["taskID": task.id.uuidString])
            }
            #endif
            // Synchronous, so the picker shows the cached model name on the
            // first frame instead of "Default" while the conversation and a
            // fresh model list are still round-tripping through the bridge.
            if !isReadOnly { primeModelOptionsFromCache() }
            // One request reconciles the task's status and reads the transcript; its draft and
            // pending prompt are restored from the record the daemon returns with it. The
            // request leaves now rather than once the main actor is free: building a
            // conversation's first frame keeps it busy, longest on the first open of a
            // session, and the daemon reads meanwhile.
            let historyRead = if #available(macOS 26.0, *) {
                Task.immediate { try await readHistoryOnOpen() }
            } else {
                Task { try await readHistoryOnOpen() }
            }
            // The chat's pages are a quick local read, so the labels and the transcript's page
            // separators are ready for its first frame rather than waiting on the provider's
            // model list below, which can take seconds on a cold start.
            if task.isStandaloneChat { refreshChatPageStatus() }
            await withTaskCancellationHandler {
                if !isReadOnly, let request = providerPendingUserInputRequest, request.threadID == task.activeConversationID {
                    userInputRequest = request
                }
                await loadConversation(pendingRead: historyRead)
            } onCancel: {
                historyRead.cancel()
            }
            if !isReadOnly {
                // Read once after reconciliation, keeping synchronous store reads off the first frame.
                refreshQueuedMessages()
                await loadProviderInstallStatuses(adoptInstalledProvider: true)
                Task { await loadModels(cachedOnly: true) }
            }
            if isNewTask {
                await Task.yield()
                isComposerFocused = true
            }
            if let initialDraft, !initialDraft.isEmpty, draft.isEmpty, !isReadOnly,
                      !isResponding, messages.isEmpty, task.pendingSubmittedPrompt == nil {
                replaceDraft(initialDraft, origin: "prefill")
            } else if let skillFixPrompt, !isReadOnly, !isResponding, messages.isEmpty, task.pendingSubmittedPrompt == nil {
                // Sent as the composer's own draft, so the composer clears as for any send.
                draft = skillFixPrompt
                sendMessage()
            }
        }
    }

    private var conversationWithTurnObservation: some PHView {
        AtomOverlay(props: OverlayProps(align: "topLeading", group: false)) {
            conversationBase
        } overlay: {
            skillsPage
        }
        .environment(\.diagnosticTaskID, task.id)
        .environment(\.diagnosticChatPageID, activeChatPageID)
        .onChange(of: task.conversationProvider) { _, saved in
            // The saved switch reached this window's task, or another client switched it since.
            if !isSwitchingProvider || saved == switchedProvider { switchedProvider = nil }
        }
        .onChange(of: providerPendingUserInputRequest) { previous, request in
            // Once the snapshot drops it, a later question may reuse an answered request's ID.
            if request == nil { answeredUserInputRequestIDs.removeAll() }
            // A live question can end without an answer here (a rejected // question, or another window's answer); keep it only if it was saved.
            if request == nil, let previous, userInputRequest?.id == previous.id {
                Task { @MainActor in
                    guard let history = try? await conversationManager.history(taskID: task.id, messageLimit: 1),
                          userInputRequest?.id == previous.id else { return }
                    let saved = history.pendingUserInputRequest
                    userInputRequest = saved?.threadID == task.activeConversationID ? saved : nil
                }
            }
            guard let request, request.threadID == task.activeConversationID, request != userInputRequest,
                  !answeredUserInputRequestIDs.contains(request.id) else { return }
            showUserInputRequest(request)
        }
        // Compared only while a streamed recovery reply is waiting: comparing the whole
        // transcript on every update was a large share of streaming a long conversation.
        // Showing the replies again is idempotent, so the comparison starting is harmless.
        .onChange(of: streamedRecoveryReplies.isEmpty ? nil : messages) { _, _ in
            // History reloads bring back the hidden text for replies this window streamed.
            if !streamedRecoveryReplies.isEmpty { showStreamedRecoveryReplies() }
        }
        // The suggestion folder can change from the repository picker or from Settings; the
        // picker must never list the previous folder's repositories under the new one.
        .onChange(of: defaultParentFolderPath) { _, _ in
            suggestedRepositories = []
            loadSuggestedRepositories()
        }
        .onChange(of: providerTurnIsActive) { _, isTurnActive in
            if isTurnActive { watchRunningTurnIfNeeded() }
            if !isTurnActive, task.isStandaloneChat { refreshChatPageStatus() }
            if !isTurnActive, !isReadOnly {
                refreshQueuedMessages()
                // A reload while the turn still read as active keeps what this window shows, so a
                // turn that failed to start would leave its dropped prompt here. Reload once it ends.
                followHistory()
            }
            // A stop already shows. The stopped turn winding down, or starting late only to
            // be stopped, changes nothing until it is over.
            if isPausingResponse {
                settleLocalStopIfDone()
                return
            }
            // A send made right after a stop owns the responding state while the stopped
            // turn's send is still unwinding.
            if sendsInFlight > 1 { return }
            let submittedTurnIsPending = task.pendingSubmittedPrompt != nil
                && (task.status == .inProgress || task.status == .waitingResponse)
            guard task.activeConversationID != nil else {
                isResponding = submittedTurnIsPending || isTurnActive
                return
            }
            let completedTurnIsVisible = hasCompletedAssistantResponse && !isTurnActive
            isResponding = completedTurnIsVisible
                ? false
                : submittedTurnIsPending || isTurnActive
        }
        .onChange(of: task.pendingSubmittedPrompt == nil) { _, cleared in
            // The daemon clears the submitted prompt after the turn ends, which can be after
            // this window saw it end. A turn parked on a question is not over, even while the
            // runtime snapshot lags, so leave the answer flow to settle it.
            if cleared { settleLocalStopIfDone() }
            if cleared, isResponding, !providerTurnIsActive, sendsInFlight == 0,
               userInputRequest == nil, providerPendingUserInputRequest == nil,
               !conversationRuntime.isTurnActive(threadID: task.activeConversationID ?? "") {
                isResponding = false
            }
        }
        .onChange(of: task.draftEditedAt) { previous, revision in
            guard let revision, revision > (previous ?? .distantPast),
                  revision > (composerDraft.lastSavedDraftEdit ?? .distantPast) else { return }
            reconcileRetainedDraft()
        }
        .onChange(of: task.hasUnsentDraft) { wasUnsent, isUnsent in
            // A scheduled message waits in the composer as its draft. When the scheduler sends
            // it, the saved draft becomes the sent prompt, and the composer still showing that
            // message clears; a draft the user changed meanwhile stays.
            guard wasUnsent, !isUnsent, !isReadOnly else { return }
            let shown = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !shown.isEmpty || !pendingImages.isEmpty,
                  shown == (task.savedPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            draftAutosaveTask?.cancel()
            replaceDraft("", origin: "stored_draft_consumed")
            composerDraft.settledText = ""
            pendingImages = []
        }
    }

    package var body: some PHView {
        // Transcript rows read the side chats inside row and layout closures; reading them here
        // too re-renders the rows' purple highlights whenever one is saved or starts answering,
        // however those closures are tracked. Streaming deltas are not read, so they don't.
        let _ = sideChats
        // This task's slice of the runtime snapshot; the model itself is read untracked.
        let _ = runtimeSlice.changeCount
        conversationWithTurnObservation
        .onChange(of: conversationRuntime.snapshot.conversationRevisions[task.id.uuidString]) { _, _ in
            // Another caller's turn (a queued follow-up, a CLI send or steer, or
            // a turn this window started before it was reopened) reaches this
            // window only through history.
            guard !isReadOnly else { return }
            refreshQueuedMessages()
            refreshPromptSuggestion()
            // A page decision can land after the turn ended; only a revision announces it.
            // Mid-turn revisions are progress, and turn end refreshes pages anyway, so the
            // store is only reread while no turn runs.
            if task.isStandaloneChat, !providerTurnIsActive { refreshChatPageStatus() }
            // A bubble sent or closed while the chat answers moves its placeholder at once.
            if task.isStandaloneChat { refreshParallelChatPlaceholders() }
            // Record the change even during a stream so the handoff can pick it up.
            followHistory()
        }
        .onChange(of: conversationRuntime.snapshot.unstreamedHistoryRevisions?[task.id.uuidString]) { _, _ in
            guard !isReadOnly else { return }
            unstreamedHistoryIsStale = true
            followHistory()
        }
        .onChange(of: conversationRuntime.snapshot.goal.stateRevision) { _, _ in
            guard conversationRuntime.snapshot.goal.stateThreadID == task.codexThreadID else { return }
            Task { @MainActor in
                activeGoal = try? await conversationManager.goal(taskID: task.id)
                if let activeGoal { reconcileGoalGeneration(with: activeGoal) }
                goalStatusUpdatedAt = .now
            }
        }
        .onChange(of: conversationRuntime.snapshot.goal.turnRevision) { _, _ in
            guard let threadID = task.codexThreadID, conversationRuntime.isObservingGoal(threadID: threadID) else { return }
            Task { @MainActor in await refreshGoalConversation() }
        }
        .onChange(of: conversationRuntime.snapshot.goal.turnCompletedRevision) { _, _ in
            guard let threadID = task.codexThreadID, conversationRuntime.isObservingGoal(threadID: threadID) else { return }
            let completedTurnID = conversationRuntime.snapshot.goal.turnCompletedTurnID
            Task { @MainActor in await refreshGoalAfterTurn(completedTurnID: completedTurnID) }
        }
        .onChange(of: [providerTurnIsActive, isResponding]) { _, states in
            // A Claude goal works only inside a turn, whoever sent it (this window, the CLI or a
            // schedule), so its state and any achievement are read when a turn starts and ends.
            // The runtime state is read untracked, so this window's own send ending counts too;
            // recording an achievement twice is a no-op.
            guard provider == .claude, !isReadOnly else { return }
            if states.contains(true) {
                let readsAfterTurnBefore = goalAfterTurnReadCount
                Task { @MainActor in
                    // A goal turn another caller sent shows as soon as the session records its command.
                    // Until then the session still reads as before (none, or the last goal met), so
                    // only an active goal replaces what the window shows. A turn that ends right after
                    // it starts has its end read the goal too; this read, begun first, may return last.
                    let goal = try? await conversationManager.goal(taskID: task.id)
                    guard goalAfterTurnReadCount == readsAfterTurnBefore else { return }
                    if let goal, goal.status == "active" { activeGoal = goal }
                    goalStatusUpdatedAt = .now
                }
                return
            }
            // The turn's messages carry their turn only once history is reread, so the achievement
            // follows the newest message then.
            Task { @MainActor in await refreshGoalAfterTurn(completedTurnID: nil, skipsWithoutGoal: true) }
        }
        #if os(macOS)
        .task(id: hasLoadedConversation) {
            if isPreparingPanel {
                didShowHistory = true
                PlayhouseDiagnostics.record("conversation.panel.prepared", fields: [:])
                return
            }
            guard !showConversationControls else { return }
            // Don't hold controls indefinitely behind a slow history read.
            try? await Task.sleep(for: .milliseconds(hasLoadedConversation ? 17 : 250))
            if !Task.isCancelled { didShowHistory = true }
        }
        #endif
        .task(id: hasLoadedConversation ? modelContext.changeRevision : nil) {
            guard hasLoadedConversation else { return }
            refreshArtifacts()
        }
        .modifier(ConversationVisibility(
            roots: task.workspaceRootPaths,
            watchesWorkspace: !pluginRegistry.inlinePlugins(for: .conversationSidebar).isEmpty,
            watcher: workspaceWatcher,
            refresh: { await refreshWorkspaceChanges() },
            visibilityChanged: { hidden in
                transcriptScroll.setKeptAliveHidden(hidden)
                // The first reveal of a prepared panel starts its own history read.
                if !hidden && hasLoadedConversation {
                    if !task.isStandaloneChat {
                        if !isLoadingHistory, !isWatchingRunningTurn {
                            reopenRetainedConversation()
                        } else {
                            // A read in flight lands on its own, and a turn that started while
                            // hidden is followed below: a reload would replace the messages its
                            // stream is writing into.
                            resetPerOpenPresentation()
                            if !isLoadingHistory { presentLatestConversationTurn() }
                        }
                    }
                    // A watched turn can receive CLI steers between the history read
                    // and attachment to the stream while the board covers this view.
                    if isWatchingRunningTurn {
                        unstreamedHistoryIsStale = true
                        followHistory()
                    }
                    reconcileRetainedDraft()
                    // A retained panel doesn't pass through loadConversation again, so a reopen
                    // asks for the missing suggestion here, as a first open does once it loads.
                    if hasLoadedConversation, !isLoadingHistory { refreshPromptSuggestion(recover: true) }
                    // Retained panels skip the initial task when reopened. External selections
                    // and provider upgrades can change while the board covers this panel.
                    if !isReadOnly { Task { await loadModels(cachedOnly: true) } }
                }
                #if PLAYHOUSE_TRANSCRIPT_BENCHMARK
                if !hidden && hasLoadedConversation {
                    TranscriptBenchmarkHooks.install(self)
                    TranscriptBenchmarkHooks.historyApplied?(storedConversationMessageCount)
                }
                #endif
                guard hidden else { return }
                isComposerFocused = false
                resetChatPageAnchorsHover()
                if !isReadOnly && isDraftUnsaved {
                    persistDraft(reportingErrors: false, origin: "view_hidden")
                }
            }
        ))
        .onDisappear {
            openingGoalRead?.cancel()
            recordDraftEvent("disappeared", origin: "view", fields: ["draftBytes": String(draft.utf8.count)])
            workspaceWatcher.replace(with: nil)
            subagentRefresh?.cancel()
            resetChatPageAnchorsHover()
            terminalSession.terminate()
            // Switching tasks replaces this view without going back first.
            if !isReadOnly, isDraftUnsaved { persistDraft(reportingErrors: false, origin: "view_disappeared") }
        }
    }


    /// A narrow rail that keeps the pending count visible while the sidebar is hidden.

    /// What every row of one transcript pass shares, worked out once for the pass.


    /// The composer box's display model, derived from this conversation's state.


    /// Whether a send the daemon's death cut off, whose prompt reached the conversation, ended in
    /// a turn the next daemon settled as finished: every way it settles an unfinished turn (a
    /// restart notice, a saved question, a prompt returned to the draft) leaves a status message
    /// or the prompt pending, and a stop is read from the runtime before this.
    package func sendFinishedWhileDaemonWasDown(_ error: Error, text: String) async -> Bool {
        guard error is DaemonClientError,
              let settled = try? await conversationManager.reconcileLifecycleStatusOnOpen(taskID: task.id) else { return false }
        return settled.status != TaskStatus.inProgress.rawValue && settled.statusMessage == nil
            && settled.pendingSubmittedPrompt == nil && !(settled.hasUnsentDraft && settled.savedPrompt == text)
    }

    /// Returns the newest page if the failed send nevertheless recorded its prompt.
    package func historyIfSendReachedConversation(_ text: String, after anchorID: String?) async -> ConversationHistory? {
        guard let history = try? await conversationManager.history(
            taskID: task.id, messageLimit: Self.historyPageSize, checkingSubmission: text, submittedAfter: anchorID
        ), history.submissionIsRecorded == true else { return nil }
        return history
    }

    /// Pages that the pending annotations quote from, excluding the page this turn already runs
    /// in. Only standalone chat has pages, so task conversations always send an empty list.
    package func standaloneChatPageIDs(for pendingAnnotations: [ConversationAnnotation]) -> [String] {
        guard task.isStandaloneChat, !pendingAnnotations.isEmpty else { return [] }
        let activePageID = activeChatPageID
        var pageIDs: [String] = []
        for annotation in pendingAnnotations {
            guard let turnID = messages.first(where: { $0.id == annotation.messageID })?.turnID,
                  let pageID = chatPagesByTurnID[turnID]?.id,
                  pageID != activePageID, !pageIDs.contains(pageID) else { continue }
            pageIDs.append(pageID)
        }
        return pageIDs
    }

    /// A page's title between two rules. An earlier page also offers to be recalled: the next
    /// message then carries that page's conversation to the agent.
    package func standaloneChatPageSeparator(_ page: StandaloneChatPage, canRecall: Bool) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 12, group: true), common: AtomCommon(paddingY: 5)) {
            transcriptRule(opacity: 0.13)
            // The title gives way to the button in a narrow chat.
            AtomText(props: TextProps(text: page.title, size: 11, weight: "semibold", color: "secondary", lineLimit: 1), common: AtomCommon(testID: "chat-page-separator", layoutPriority: 1))
            if canRecall {
                ChatPageRecallButton(pageID: page.id) { recallChatPage(page) }
            }
            transcriptRule(opacity: 0.13)
        }
    }


    /// Text and images handed to the active turn or the queue leave the saved draft
    /// at once, so reopening the task doesn't restore them to the composer.
    package func clearHandedOffDraft(origin: String) {
        composerDraft.settledText = ""
        replaceDraft("", origin: origin)
        pendingImages.removeAll()
        persistDraft(origin: origin)
    }


}

extension PHView {
    /// One accessibility element that reads as `label`. On macOS an atom Text,
    /// Label or combined stack reports its text as a value, which hides an
    /// explicit label, so these rows replace their children instead.
    package func accessibilitySummary(_ label: String, id: String) -> some PHView {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }
}

/// What the task's folder watcher watches: the task's folders, and only while a conversation
/// sidebar plugin reads them.
package struct WorkspaceWatchKey: Hashable {
    package let roots: [String]
    package let isWatched: Bool

    package init(roots: [String], isWatched: Bool) {
        self.roots = roots
        self.isWatched = isWatched
    }
}

/// Holds a native resource without invalidating the conversation when the resource changes.
@MainActor
@Observable
private final class WorkspaceWatchLifetime {
    @ObservationIgnored private var watcher: WorkspaceChangeWatcher?

    func replace(with replacement: WorkspaceChangeWatcher?) {
        watcher?.stop()
        watcher = replacement
        watcher?.start()
    }
}


private struct ConversationImageViewer: PHView {
    let image: PHPlatformImage
    let dismiss: () -> Void
    private let pixels: CGSize

    init(image: PHPlatformImage, dismiss: @escaping () -> Void) {
        self.image = image
        self.dismiss = dismiss
        self.pixels = image.pixelSize
    }

    @PHState private var zoom: Double? = nil
    @PHState private var viewport = CGSize(width: 868, height: 530)
    @PHState private var resizeStart: CGSize? = nil
    #if os(macOS)
    @PHState private var resizePointerOrigin: Double? = nil
    #endif

    private var fitScale: Double {
        min(viewport.width / max(1, pixels.width), viewport.height / max(1, pixels.height))
    }

    private var scale: Double { boundedScale(zoom ?? fitScale) }

    private func boundedScale(_ value: Double) -> Double {
        let fit = fitScale
        return min(max(4, fit * 4), max(fit / 4, value))
    }

    var body: some PHView {
        AtomOverlay(props: OverlayProps(behind: true, group: false)) {
            AtomStack(props: StackProps(axis: "v", spacing: 0)) {
                resizeHandle("top", vertical: true, direction: -1)
                AtomStack(props: StackProps(axis: "h", spacing: 0)) {
                    resizeHandle("left", vertical: false, direction: -1)
                    AtomStack(
                        props: StackProps(axis: "v", spacing: 8, align: "trailing"),
                        common: AtomCommon(padding: 8)
                    ) {
                        toolbar
                        imageViewport
                    }
                    resizeHandle("right", vertical: false, direction: 1)
                }
                resizeHandle("bottom", vertical: true, direction: 1)
            }
        } overlay: {
            PHSheetOutsideClickDismissal(onDismiss: dismiss)
        }
    }

    private var toolbar: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8)) {
            AtomText(
                props: TextProps(text: "\(Int((scale * 100).rounded()))%"),
                common: AtomCommon(testID: "chat-image-zoom-level")
            )
            AtomButton(common: AtomCommon(testID: "fit-chat-image"), action: { zoom = nil }) {
                AtomText(props: TextProps(text: "Fit"))
            }
            AtomButton(
                props: ButtonProps(style: "automatic", shortcut: "cancel"),
                common: AtomCommon(testID: "close-chat-image-viewer"),
                action: dismiss
            ) {
                AtomText(props: TextProps(text: "Close"))
            }
        }
    }

    private var imageViewport: some PHView {
        let width = max(1, pixels.width * scale)
        let height = max(1, pixels.height * scale)
        return AtomScroll(
            props: ScrollProps(axis: "both", directContent: true),
            common: AtomCommon(testID: "zoomable-chat-image", width: viewport.width, height: viewport.height),
            onZoom: zoomWithWheel
        ) {
            AtomStack(
                props: StackProps(axis: "v", align: "center"),
                common: AtomCommon(width: max(viewport.width, width), height: max(viewport.height, height))
            ) {
                AtomImage(
                    platformImage: image,
                    common: AtomCommon(testID: "chat-image-full-size", label: "Full-size attached image",
                                       width: width, height: height)
                )
            }
        }
    }

    /// Returns the ratio of the new scale to the old, for the scroll view to keep the point under
    /// the pointer in place.
    private func zoomWithWheel(_ steps: Double) -> Double {
        let factor = pow(1.25, min(3, max(-3, steps)))
        let old = scale
        let new = boundedScale(old * factor)
        zoom = new
        return new / old
    }

    private func resizeHandle(_ edge: String, vertical: Bool, direction: Double) -> some PHView {
        AtomResizeHandle(
            props: ResizeHandleProps(axis: vertical ? "v" : "h"),
            common: AtomCommon(
                testID: "chat-image-resize-\(edge)",
                width: vertical ? viewport.width + 32 : 8,
                height: vertical ? 8 : viewport.height + 56
            ),
            onDrag: { translation in
                let start = resizeStart ?? viewport
                resizeStart = start
                #if os(macOS)
                // SwiftUI's drag origin moves with the sheet. Before resizing, the first event's
                // translation gives the starting point in screen coordinates.
                let pointer = phScreenPointerLocation()
                let position = Double(vertical ? pointer.y : pointer.x)
                let origin = resizePointerOrigin ?? position - translation
                resizePointerOrigin = origin
                // The AppKit sheet stays centered, so each edge moves half of the size change.
                let change = direction * (position - origin) * 2
                #else
                let change = direction * translation
                #endif
                if vertical {
                    viewport.height = min(820, max(220, start.height + change))
                } else {
                    viewport.width = min(1200, max(360, start.width + change))
                }
            },
            onDragEnd: {
                resizeStart = nil
                #if os(macOS)
                resizePointerOrigin = nil
                #endif
            }
        )
    }
}

/// Keep the visibility dependency outside the large conversation body.
private struct ConversationVisibility: PHViewModifier {
    @PHEnvironment(\.isKeptAliveHidden) private var hidden
    let roots: [String]
    let watchesWorkspace: Bool
    let watcher: WorkspaceWatchLifetime
    let refresh: @MainActor () async -> Void
    let visibilityChanged: @MainActor (Bool) -> Void

    func body(content: Content) -> some PHView {
        content
            .onAppear { if hidden { visibilityChanged(true) } }
            .onChange(of: hidden) { _, value in visibilityChanged(value) }
            .task(id: WorkspaceWatchKey(roots: roots, isWatched: !hidden && watchesWorkspace)) {
                guard !Task.isCancelled else { return }
                watcher.replace(with: nil)
                guard !hidden && watchesWorkspace else { return }
                let paths = await WorkspaceChangeWatcher.watchPaths(workspaceRoots: roots)
                guard !Task.isCancelled else { return }
                watcher.replace(with: WorkspaceChangeWatcher(paths: paths) { [refresh] in Task { await refresh() } })
                await refresh()
            }
    }
}
