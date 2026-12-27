import Foundation
import GRDBSQLite

/// Marker line Playhouse puts at the top of the status nudges it sends itself.
/// The conversation shows these turns like any other, but renders the prompt as
/// an automatic Playhouse message (`PlayhouseSentMessage`) rather than the user's.
package enum PrivateOutcomeNudgeMarker {
    package static let current = "Playhouse internal outcome nudge:"
    /// Threads and transcripts written before the nudge rename.
    package static let legacy = "Playhouse internal outcome reminder:"

    package static func matches(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains(current) || text.localizedCaseInsensitiveContains(legacy)
    }
}

/// The stopping outcome a provider reports when its turn is about to end. Playhouse owns
/// the mapping from an outcome to the board status, so both providers reach the same
/// lifecycle through the same shared CLI vocabulary. There is no outcome for "still
/// working": a task stays In Progress for as long as its provider is executing, which
/// Playhouse reads from the provider's runtime events, never from a report.
package enum TurnOutcome: String, CaseIterable {
    /// All requested work is finished; nothing is waiting on the user. A standalone chat's
    /// close-turn writes this too, only as its turn's settlement marker: a chat's outcome never
    /// decides a status (`settleFinishedTurn`).
    case completed
    /// Work cannot continue until the user answers or decides.
    case waitingResponse = "waiting-response"
    /// Work cannot continue and no answer from the user would unblock it; the report
    /// carries the concrete reason.
    case blocked

    package static var commandChoices: String {
        allCases.map(\.rawValue).joined(separator: "|")
    }

    /// The outcome older instructions used for "the turn is ending but work remains". It is
    /// still accepted from threads started under those instructions, but it is not a stopping
    /// outcome: it only withdraws an outcome staged earlier in the turn.
    package static let legacyInProgress = "in-progress"

    package static let legacyInProgressGuidance = "in-progress is no longer a turn outcome and was not recorded. "
        + "Keep working in this turn until the work is completed, needs the user (waiting-response), "
        + "or is blocked (blocked --reason \"<why>\"); await required commands instead of ending the turn."

    /// How long a blocked reason may be; it is shown on the task card.
    package static let maxBlockedReasonLength = 500

    /// What a turn's outcome store holds: the outcome on the first line, a blocked
    /// outcome's reason after it.
    package static func storedReport(_ outcome: TurnOutcome, reason: String?) -> String {
        guard let reason, !reason.isEmpty else { return outcome.rawValue }
        return outcome.rawValue + "\n" + reason
    }

    package static func parseStoredReport(_ stored: String?) -> (outcome: TurnOutcome, reason: String?)? {
        guard let stored else { return nil }
        let parts = stored.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first, let outcome = TurnOutcome(rawValue: String(first)) else { return nil }
        let reason = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (outcome, reason.isEmpty ? nil : reason)
    }
}

package enum GoalGenerationStore {
    package static func generationIDKey(taskID: UUID) -> String {
        "playhouse.codex.goal-generation.\(taskID.uuidString)"
    }

    package static func objectiveKey(taskID: UUID) -> String {
        "playhouse.codex.goal-generation-objective.\(taskID.uuidString)"
    }

    package static func timeBaselineKey(taskID: UUID) -> String {
        "playhouse.codex.goal-generation-time-baseline.\(taskID.uuidString)"
    }

    package static func clearedTimeCarryoverKey(taskID: UUID) -> String {
        "playhouse.codex.goal-cleared-time-carryover.\(taskID.uuidString)"
    }

    package static func recordClear(taskID: UUID, goal: ThreadGoal?, defaults: UserDefaults = WorkspaceSettings.preferencesStore) {
        guard let goal else { return }
        defaults.set(Double(goal.timeUsedSeconds ?? 0), forKey: clearedTimeCarryoverKey(taskID: taskID))
    }

    package static func recordSet(taskID: UUID, objective: String, previousGoal: ThreadGoal?, goal: ThreadGoal, defaults: UserDefaults = WorkspaceSettings.preferencesStore) {
        let startsNewGeneration = previousGoal == nil
            || previousGoal?.status == "complete"
            || previousGoal?.objective != objective
        guard startsNewGeneration else { return }
        let previousTimeTotal: Double?
        if let previousGoal {
            previousTimeTotal = Double(previousGoal.timeUsedSeconds ?? 0)
        } else {
            previousTimeTotal = defaults.object(forKey: clearedTimeCarryoverKey(taskID: taskID)) as? Double
        }
        let reportedSeconds = Double(goal.timeUsedSeconds ?? 0)
        let timeBaseline = previousTimeTotal.map { reportedSeconds >= $0 ? $0 : 0 } ?? 0
        defaults.set(UUID().uuidString, forKey: generationIDKey(taskID: taskID))
        defaults.set(goal.objective, forKey: objectiveKey(taskID: taskID))
        defaults.set(timeBaseline, forKey: timeBaselineKey(taskID: taskID))
        defaults.removeObject(forKey: clearedTimeCarryoverKey(taskID: taskID))
    }
}

/// Preference keys that hold one task's or chat's state, each ending in its UUID.
/// They belong to that conversation, so they're removed once it no longer exists.
/// A new per-conversation key must be listed in `all` to be removed.
package enum TaskPreferenceKeys {
    package static func responseStartedAt(taskID: UUID) -> String {
        "playhouse.codex.response-started-at.\(taskID.uuidString)"
    }

    package static func completedResponseDuration(taskID: UUID) -> String {
        "playhouse.codex.completed-response-duration.\(taskID.uuidString)"
    }

    package static func goalAchievementTimeline(taskID: UUID) -> String {
        "playhouse.codex.goal-achievement-timeline.\(taskID.uuidString)"
    }

    package static func conversationMode(taskID: UUID) -> String {
        "conversationMode.\(taskID.uuidString)"
    }

    private static let all: [(UUID) -> String] = [
        responseStartedAt, completedResponseDuration, goalAchievementTimeline, conversationMode,
        GoalGenerationStore.generationIDKey, GoalGenerationStore.objectiveKey,
        GoalGenerationStore.timeBaselineKey, GoalGenerationStore.clearedTimeCarryoverKey,
        ClaudeGoalPauseStore.objectiveKey, ClaudeGoalPauseStore.timeKey, ClaudeGoalPauseStore.clearedKey,
    ]

    /// Removes every per-conversation key whose task or chat isn't in `liveIDs`,
    /// including keys left by tasks deleted before this cleanup existed.
    package static func removeOrphans(keeping liveIDs: Set<UUID>, defaults: UserDefaults) {
        let uuidLength = UUID().uuidString.count
        let prefixes = Set(all.map { String($0(UUID()).dropLast(uuidLength)) })
        for key in defaults.dictionaryRepresentation().keys where key.count > uuidLength {
            guard prefixes.contains(String(key.dropLast(uuidLength))),
                  let id = UUID(uuidString: String(key.suffix(uuidLength))),
                  !liveIDs.contains(id) else { continue }
            defaults.removeObject(forKey: key)
        }
    }
}

/// Generates a short task title with a one-shot helper turn. Clients are tried
/// in order, moving to the next only when a provider is unavailable (not
/// installed, can't start, or not signed in), so a working provider's empty
/// answer still falls back to the prompt rather than to another model. The turn is
/// bare: the model sees only `systemPrompt` and the title prompt with the request.
@MainActor
package struct ConversationTitleGenerator {
    package static let systemPrompt = "Follow the instruction in the user's message."

    package let clients: [ConversationProviderClient]

    package func generateTitle(from prompt: String, workspace: ConversationWorkspaceContext, taskID: UUID) async -> (title: String, provider: ConversationProvider)? {
        let workspace = workspace.bareHelper(systemPrompt: Self.systemPrompt)
        for client in clients {
            switch await attempt(client, prompt: prompt, workspace: workspace, taskID: taskID) {
            case .generated(let title): return (title, client.provider)
            case .unavailable: continue
            case .failed: return nil
            }
        }
        return nil
    }

    private enum Attempt {
        case generated(String)
        case unavailable
        case failed
    }

    private func attempt(_ client: ConversationProviderClient, prompt: String, workspace: ConversationWorkspaceContext, taskID: UUID) async -> Attempt {
        var phase = "thread-start"
        var threadID = ""
        do {
            threadID = try await client.startThread(workspace: workspace, modelID: client.provider.titleModelID, developerInstructions: nil)
            PlayhouseDiagnostics.record("task.title_generation.started", fields: [
                "taskID": taskID.uuidString,
                "threadID": threadID,
                "modelID": client.provider.titleModelID,
                "provider": client.provider.rawValue
            ])
            var generated: String?
            phase = "title-turn"
            try await client.sendMessage(
                SystemPrompts.taskTitle(request: prompt),
                mode: .plan,
                modelID: client.provider.titleModelID,
                threadID: threadID,
                workspace: workspace,
                onFinalMessage: { generated = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            )
            guard let title = generated?.components(separatedBy: .newlines).first,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                PlayhouseDiagnostics.record("task.title_generation.failed", fields: [
                    "taskID": taskID.uuidString,
                    "threadID": threadID,
                    "phase": phase,
                    "provider": client.provider.rawValue,
                    "reason": "empty_response"
                ])
                return .failed
            }
            PlayhouseDiagnostics.record("task.title_generation.succeeded", fields: [
                "taskID": taskID.uuidString,
                "threadID": threadID,
                "phase": phase,
                "provider": client.provider.rawValue,
                "titleWordCount": String(title.split(whereSeparator: \.isWhitespace).count)
            ])
            return .generated(title)
        } catch {
            let unavailable = client.isProviderUnavailable(error)
            var fields = PlayhouseDiagnostics.errorFields(error, redacting: [prompt])
            fields["taskID"] = taskID.uuidString
            fields["threadID"] = threadID
            fields["phase"] = phase
            fields["provider"] = client.provider.rawValue
            fields["providerUnavailable"] = String(unavailable)
            PlayhouseDiagnostics.record("task.title_generation.failed", fields: fields)
            return unavailable ? .unavailable : .failed
        }
    }

    package init(clients: [ConversationProviderClient]) {
        self.clients = clients
    }
}

/// A side chat saved on its task, so closing its bubble keeps it: the selected text it
/// discusses, where that text is, its exchanges, and the provider conversation it continues.
package struct SavedSideChat: Codable, Equatable, Identifiable {
    package struct Message: Codable, Equatable {
        package let isUser: Bool
        package let text: String

        package init(isUser: Bool, text: String) {
            self.isUser = isUser
            self.text = text
        }
    }

    package let id: String
    package let provider: ConversationProvider
    package let threadID: String
    package var modelID: String
    package var effort: ConversationEffort
    package let selectedText: String
    /// Nil for a side chat opened on text alone, which no transcript range highlights.
    package let source: ConversationTextSource?
    package var messages: [Message]
    package let createdAt: Date

    package init(id: String, provider: ConversationProvider, threadID: String, modelID: String, effort: ConversationEffort, selectedText: String, source: ConversationTextSource?, messages: [Message], createdAt: Date) {
        self.id = id
        self.provider = provider
        self.threadID = threadID
        self.modelID = modelID
        self.effort = effort
        self.selectedText = selectedText
        self.source = source
        self.messages = messages
        self.createdAt = createdAt
    }
}

/// Encoding rules for the side chats saved with a task.
package enum SavedSideChats {
    package static func encode(_ sideChats: [SavedSideChat]) -> Data? {
        sideChats.isEmpty ? nil : try? JSONEncoder().encode(sideChats)
    }

    /// Missing or unreadable data is an empty list, so tasks stored before the field existed load.
    package static func decode(_ data: Data?) -> [SavedSideChat] {
        guard let data, let decoded = try? JSONDecoder().decode([SavedSideChat].self, from: data) else { return [] }
        return decoded
    }
}

/// One answer of a side chat, and the side chat it belongs to, as saved with the answer.
package struct SideChatReply: Codable, Equatable {
    package let sideChatID: String
    package let taskID: UUID
    package let provider: ConversationProvider
    package let reply: String
    package let sideChat: SavedSideChat

    package init(sideChatID: String, taskID: UUID, provider: ConversationProvider, reply: String, sideChat: SavedSideChat) {
        self.sideChatID = sideChatID
        self.taskID = taskID
        self.provider = provider
        self.reply = reply
        self.sideChat = sideChat
    }
}

/// The side chats the daemon is running. A side chat is a read-only provider conversation
/// forked from a task's own conversation, where the user discusses text they selected in it.
/// Each answered exchange is saved on the task (`SavedSideChat`), so a side chat whose bubble
/// closed, or whose daemon restarted, continues its provider conversation on its next message.
@MainActor
package enum SideChatSessions {
    package struct Session {
        package let taskID: UUID
        /// The side chat as saved, whose model and effort are its latest message's; each
        /// message may choose its own.
        package var saved: SavedSideChat
        package let workspace: ConversationWorkspaceContext
        package var isResponding = false
        /// Closed while answering: the session ends once its turn does, so a message meanwhile
        /// can't resume it and start a second turn alongside.
        package var closesWhenIdle = false

        package init(taskID: UUID, saved: SavedSideChat, workspace: ConversationWorkspaceContext, isResponding: Bool = false, closesWhenIdle: Bool = false) {
            self.taskID = taskID
            self.saved = saved
            self.workspace = workspace
            self.isResponding = isResponding
            self.closesWhenIdle = closesWhenIdle
        }
    }

    package static var sessions: [String: Session] = [:]
}


/// Repairs a standalone-chat page signal that the active agent omitted. The
/// helper uses only the providers' inexpensive models (Haiku or Luna at low
/// effort) and returns a machine-readable decision rather than parsing prose.
@MainActor
package struct StandaloneChatPageFallbackClassifier {
    package struct Decision: Decodable {
        package let continues: Bool
        package let title: String?

        package init(continues: Bool, title: String?) {
            self.continues = continues
            self.title = title
        }
    }

    package let clients: [ConversationProviderClient]

    package func classify(
        currentQuestion: String,
        precedingMessages: [StandaloneChatMessage],
        workspace: ConversationWorkspaceContext
    ) async -> (decision: Decision, provider: ConversationProvider)? {
        let excerpt = precedingMessages.suffix(8).map { message in
            let body = String(message.text.suffix(1_200))
            return "\(message.role.uppercased()): \(body)"
        }.joined(separator: "\n\n")
        let hasEarlierUserMessage = precedingMessages.contains { $0.role == ConversationRole.user.rawValue }
        let boundedQuestion = String(currentQuestion.suffix(4_000))
        let prompt = """
        Classify the latest user message for Playhouse's continuous chat page index.
        Decide whether it continues the topic of the earlier messages in the current page.
        If it starts a distinct topic, provide a concise title of at most 8 words.
        If this page has no earlier user message, classify it as a new page and title it.
        Return only one JSON object with exactly these fields: {"continues": true|false, "title": string|null}.
        For continues=true, title must be null. For continues=false, title must be a non-empty string.

        Earlier messages on this page:
        \(excerpt.isEmpty ? "(none)" : excerpt)

        Latest user message:
        \(boundedQuestion)
        """

        for client in clients {
            for attempt in 1...2 {
                let modelID = client.provider.titleModelID
                var phase = "thread-start"
                do {
                    let threadID = try await client.startThread(
                        workspace: workspace,
                        modelID: modelID,
                        developerInstructions: "Return the requested JSON only. Do not call tools or include prose."
                    )
                    var responseText: String?
                    phase = "classification-turn"
                    try await client.sendMessage(
                        prompt,
                        mode: .plan,
                        modelID: modelID,
                        effort: .low,
                        threadID: threadID,
                        workspace: workspace,
                        onFinalMessage: { responseText = $0 }
                    )
                    guard let responseText, let decision = Self.decode(responseText),
                          Self.isValid(decision, hasEarlierUserMessage: hasEarlierUserMessage) else {
                        PlayhouseDiagnostics.record("chat.page.fallback.invalid_response", fields: [
                            "provider": client.provider.rawValue,
                            "modelID": modelID,
                            "attempt": String(attempt)
                        ])
                        if attempt == 2 { return nil }
                        continue
                    }
                    PlayhouseDiagnostics.record("chat.page.fallback.succeeded", fields: [
                        "provider": client.provider.rawValue,
                        "modelID": modelID,
                        "continues": String(decision.continues),
                        "attempt": String(attempt)
                    ])
                    return (decision, client.provider)
                } catch {
                    let unavailable = client.isProviderUnavailable(error)
                    PlayhouseDiagnostics.record("chat.page.fallback.failed", fields: [
                        "provider": client.provider.rawValue,
                        "modelID": modelID,
                        "phase": phase,
                        "attempt": String(attempt),
                        "providerUnavailable": String(unavailable)
                    ])
                    if unavailable { break }
                }
            }
        }
        return nil
    }

    private static func isValid(_ decision: Decision, hasEarlierUserMessage: Bool) -> Bool {
        let title = decision.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if decision.continues {
            return hasEarlierUserMessage && decision.title == nil
        }
        return !title.isEmpty
    }

    private static func decode(_ text: String) -> Decision? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == Set(["continues", "title"]),
              object["title"] is NSNull || object["title"] is String else { return nil }
        return try? JSONDecoder().decode(Decision.self, from: data)
    }

    package init(clients: [ConversationProviderClient]) {
        self.clients = clients
    }
}

package enum PlayhouseTaskTitleDiagnostics {
    package static func state(of title: String) -> String {
        switch title {
        case "Untitled task": "untitled"
        case "Generating title…": "generating"
        default: "custom"
        }
    }
}


package struct StoreLifecycleLockError: Error, LocalizedError, Sendable {
    package let message: String
    package var errorDescription: String? { message }

    package init(message: String) {
        self.message = message
    }
}

package struct StoreSchemaRepairError: Error, LocalizedError, Sendable {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var errorDescription: String? { message }
}

package struct BridgeFileLockError: Error, LocalizedError, Sendable {
    package let message: String
    package var errorDescription: String? { message }

    package init(message: String) {
        self.message = message
    }
}

package enum RepositoryAllocationLock {
    package static func fileName(for repositoryPath: String) -> String {
        let canonicalPath = URL(fileURLWithPath: repositoryPath)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        var hash: UInt64 = 14695981039346656037
        for byte in canonicalPath.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return String(format: "%016llx.lock", hash)
    }
}

package struct BoardTaskRecord: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package var title: String
    package let status: String
    package let statusMessage: String?
    package let progressType: String?
    package let progressLabel: String?
    package let progressDetail: String?
    package let createdAt: Date
    package let codexThreadID: String?
    package let claudeSessionID: String?
    package var openCodeSessionID: String? = nil
    package let conversationProvider: String
    package let conversationEffort: String
    /// full or optimized; absent from records older than the setting.
    package let conversationContextMode: String?
    package let savedPrompt: String?
    package let pendingSubmittedPrompt: String?
    package let hasUnsentDraft: Bool
    // Numeric so bridge date formatting cannot truncate a draft revision to whole seconds.
    package let draftRevision: Double?
    package var draftEditedAt: Date? { draftRevision.map(Date.init(timeIntervalSinceReferenceDate:)) }
    /// Unsent review comments saved with the draft.
    package let pendingCommentCount: Int
    package let workspaceRoots: [String]
    package let repositoryWorktrees: [RepositoryWorktreeRecord]
    /// Records retired by `task repository renew`; their merged PRs stay on the card.
    package let pastRepositoryWorktrees: [RepositoryWorktreeRecord]
    /// Pull requests linked by URL alone, which no worktree of the task holds.
    package var linkedPullRequests: [LinkedPullRequestRecord] = []
    package let contextFolders: [String]
    package let draftImageDataURLs: [String]?
    /// Present for a scheduled task (one-time or a recurring template).
    package let schedule: TaskScheduleRecord?
    /// The recurring schedule that started this task, if any.
    package let scheduleSourceTaskID: UUID?
    /// When Playhouse continues a task its provider's usage limit stopped; internal state,
    /// not a schedule the user set.
    package var limitContinueAt: Date? = nil
    /// The plugin placement a plugin editor builds for, if any.
    package var pluginPlacement: String?
    package let authoredPluginID: String?
    /// The name and presentation a plugin editor was set up with; the empty conversation shows them.
    package let pluginAuthoringName: String?
    package let pluginAuthoringPresentation: String?
    /// The epic the task belongs to, if any.
    package var epicID: UUID? = nil
    /// The IDs of the board labels the task is tagged with, in the order they were added
    /// (`label list` names them); absent from records older than labels.
    package var labelIDs: [UUID]? = nil
    /// The checkpoints the task's agent keeps through `task todo`, in the order they were added;
    /// absent from records older than todos.
    package var todos: [TaskTodo]? = nil
    /// The IDs of the tasks this one waits for, in the order they were added (`task dependency
    /// list` names them with their statuses); absent from records older than dependencies.
    package var dependencyIDs: [UUID]? = nil
    /// When the task was started because all its dependencies were satisfied.
    package var dependenciesMetAt: Date? = nil
    /// Seconds the task has spent In Progress in earlier stretches; the card shows it as its total running time.
    package var totalInProgressSeconds: Double? = nil
    /// When the current In Progress stretch began; a board card counts its working time up from it.
    package var inProgressStartedAt: Date? = nil
    /// A Backlog task that hasn't started, whose board card offers the Send arrow (`BoardTask.offersBacklogStart`).
    package var offersBacklogStart: Bool? = nil
    /// The composer continues a conversation (`BoardTask.isExistingConversation`): it schedules one-time messages only.
    package var existingConversation: Bool? = nil
    /// What the board card's token counter reads (`TaskItemModel.tokens`), absent while the task has sent nothing.
    package var tokenCounter: TaskTokenCounterRecord? = nil

    /// Accepts any conversation owner: a board task, or the standalone chat, which reports
    /// empty workspace roots and worktrees because it has none.
    package init(task: any ConversationSubject, includeDraftImages: Bool = true) {
        let boardTask = task as? BoardTask
        schedule = boardTask.flatMap(TaskScheduleRecord.init(task:))
        scheduleSourceTaskID = boardTask?.scheduleSourceTaskID
        limitContinueAt = boardTask?.limitContinueAt
        epicID = boardTask?.epicID
        labelIDs = boardTask?.labelIDs ?? []
        todos = boardTask?.todos ?? []
        dependencyIDs = boardTask?.dependencyIDs ?? []
        dependenciesMetAt = boardTask?.dependenciesMetAt
        totalInProgressSeconds = task.totalInProgressSeconds
        inProgressStartedAt = task.status == .inProgress ? task.inProgressStartedAt : nil
        offersBacklogStart = boardTask?.offersBacklogStart ?? false
        existingConversation = boardTask?.isExistingConversation ?? true
        tokenCounter = TaskTokenCounterRecord(task: task)
        pluginPlacement = (task as? StandaloneChat)?.pluginPlacement
        authoredPluginID = (task as? StandaloneChat)?.authoredPluginID
        pluginAuthoringName = (task as? StandaloneChat)?.pluginAuthoringName
        pluginAuthoringPresentation = (task as? StandaloneChat)?.pluginAuthoringPresentation
        id = task.id
        title = task.title
        status = task.status.rawValue
        statusMessage = task.statusMessage
        progressType = task.progressTypeRawValue
        progressLabel = task.progressLabel
        progressDetail = task.progressDetail
        createdAt = task.createdAt
        codexThreadID = task.codexThreadID
        claudeSessionID = task.claudeSessionID
        openCodeSessionID = task.openCodeSessionID
        conversationProvider = task.conversationProvider.rawValue
        conversationEffort = task.conversationEffort
        conversationContextMode = task.conversationContextMode.rawValue
        savedPrompt = task.savedPrompt
        pendingSubmittedPrompt = task.pendingSubmittedPrompt
        hasUnsentDraft = task.hasUnsentDraft
        draftRevision = task.hasUnsentDraft ? (task.draftEditedAt ?? task.createdAt).timeIntervalSinceReferenceDate : nil
        pendingCommentCount = PersistedAnnotations.decode(task.pendingAnnotationsData).count
        workspaceRoots = task.workspaceRootPaths
        repositoryWorktrees = task.repositoryWorktrees
        pastRepositoryWorktrees = boardTask?.pastRepositoryWorktrees ?? []
        linkedPullRequests = boardTask?.linkedPullRequests ?? []
        contextFolders = task.contextFolderPaths
        draftImageDataURLs = includeDraftImages ? task.draftImageDataURLs : nil
    }
}

/// The task card's token counter (`TaskItemModel.tokens`): what it shows (`counterTokens`, total
/// sent or the legacy total) and what its description names, as the native card reads them.
package struct TaskTokenCounterRecord: Codable, Equatable, Sendable {
    package let counterTokens: Int
    package let hasCallUsage: Bool
    package let totalSentTokens: Int
    package let totalCalls: Int
    package let finalTranscriptTokens: Int
    package let totalTokens: Int

    /// Nil while the task has sent nothing, as the card then hides its counter.
    package init?(task: any ConversationSubject) {
        let totals = task.callUsageTotals
        guard totals.counterTokens > 0 else { return nil }
        counterTokens = totals.counterTokens
        hasCallUsage = totals.hasCallUsage
        totalSentTokens = totals.totalSentTokens
        totalCalls = totals.totalCalls
        finalTranscriptTokens = totals.finalTranscriptTokens
        totalTokens = totals.totalTokens
    }
}

extension BridgeValue {
    package init(plugin value: PluginValue) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .boolean(value)
        case .number(let value):
            if let integer = Int(exactly: value) { self = .integer(integer) }
            else { self = value.isFinite ? .decimal(value) : .null }
        case .string(let value): self = .string(value)
        case .array(let values): self = .array(values.map(Self.init(plugin:)))
        case .object(let values): self = .object(values.mapValues(Self.init(plugin:)))
        }
    }
}

extension PluginValue {
    package init(bridge value: BridgeValue) {
        switch value {
        case .null: self = .null
        case .boolean(let value): self = .bool(value)
        case .integer(let value): self = .number(Double(value))
        case .decimal(let value): self = value.isFinite ? .number(value) : .null
        case .string(let value): self = .string(value)
        case .array(let values): self = .array(values.map(Self.init(bridge:)))
        case .object(let values): self = .object(values.mapValues(Self.init(bridge:)))
        }
    }
}

extension PluginTaskContext {
    /// The details a conversation placement hands its plugins.
    package init(task: any ConversationSubject) {
        self.init(
            id: task.id.uuidString, title: task.title, status: task.status.rawValue,
            provider: task.conversationProvider.rawValue, isStandaloneChat: task.isStandaloneChat,
            repositories: task.repositoryWorktrees.map {
                .init(
                    repositoryPath: $0.repositoryPath, worktreePath: $0.worktreePath, branch: $0.branch,
                    isPending: $0.isPending, awaitsPullRequest: $0.awaitsPullRequest, pullRequest: Self.pullRequest($0)
                )
            },
            contextFolders: task.contextFolderPaths,
            pastPullRequests: ((task as? BoardTask)?.pastRepositoryWorktrees ?? []).compactMap { record in
                Self.pullRequest(record).map {
                    .init(repositoryPath: record.repositoryPath, worktreePath: record.worktreePath, branch: record.branch, pullRequest: $0)
                }
            },
            linkedPullRequests: ((task as? BoardTask)?.linkedPullRequests ?? []).map { record in
                .init(
                    repositoryPath: record.repository, branch: record.headRefName ?? "",
                    pullRequest: PullRequest(number: record.number, url: record.url, merged: record.isPullRequestMerged, closed: record.isPullRequestClosed && !record.isPullRequestMerged)
                )
            },
            scheduleSourceTaskID: (task as? BoardTask)?.scheduleSourceTaskID?.uuidString
        )
    }

    private static func pullRequest(_ record: RepositoryWorktreeRecord) -> PullRequest? {
        guard let number = record.pullRequestNumber, let url = record.pullRequestURL else { return nil }
        return PullRequest(number: number, url: url, merged: record.isPullRequestMerged, closed: record.isPullRequestClosed && !record.isPullRequestMerged)
    }
}

package struct TaskScheduleRecord: Codable, Equatable, Sendable {
    package let kind: String
    package let scheduledAt: Date?
    package let recurrence: TaskRecurrence?
    package let summary: String
    package let prompt: String?
    package let imageCount: Int
    package let mode: String?
    package let model: String?
    package let paused: Bool
    package let lastRunAt: Date?
    package let lastRunTaskID: UUID?

    package init?(task: BoardTask) {
        guard let kind = task.scheduleKind else { return nil }
        self.kind = kind.rawValue
        scheduledAt = task.scheduledAt
        recurrence = task.scheduleRecurrence
        summary = kind == .recurring ? (task.scheduleRecurrence?.summary() ?? "") : "Once"
        prompt = task.scheduledPrompt
        imageCount = task.scheduledImageDataURLs.count
        mode = task.scheduledModeRawValue
        model = task.scheduledModelID
        paused = task.schedulePaused
        lastRunAt = task.lastScheduledRunAt
        lastRunTaskID = task.lastScheduledRunTaskID
    }
}

package struct QueuedConversationMessage: Codable, Equatable, Identifiable {
    package enum State: String, Codable { case queued, dispatching, needsAction }
    package let id: UUID
    package let taskID: UUID
    package var threadID: String
    package var text: String
    package var imageDataURLs: [String]? = []
    package var state: State
    package var enqueuedProcessID: Int32? = nil
    package var dispatchingProcessID: Int32? = nil
    package var asyncQuestionItemID: String? = nil
    package var asyncAnswerMode: ConversationMode? = nil

    package init(id: UUID, taskID: UUID, threadID: String, text: String, imageDataURLs: [String]? = [], state: State, enqueuedProcessID: Int32? = nil, dispatchingProcessID: Int32? = nil, asyncQuestionItemID: String? = nil, asyncAnswerMode: ConversationMode? = nil) {
        self.id = id
        self.taskID = taskID
        self.threadID = threadID
        self.text = text
        self.imageDataURLs = imageDataURLs
        self.state = state
        self.enqueuedProcessID = enqueuedProcessID
        self.dispatchingProcessID = dispatchingProcessID
        self.asyncQuestionItemID = asyncQuestionItemID
        self.asyncAnswerMode = asyncAnswerMode
    }
}



package struct DeferredRepositoryRemoval: Codable {
    package var taskID: UUID
    package var record: RepositoryWorktreeRecord

    package init(taskID: UUID, record: RepositoryWorktreeRecord) {
        self.taskID = taskID
        self.record = record
    }
}


package struct ConversationUpdate: Codable {
    package let type: String
    package var text: String?
    package var itemID: String?
    package var phase: String?
    package var asyncQuestions: [ConversationAsyncQuestion]?
    package var activity: ConversationActivity?
    package var diff: String?
    package var history: ConversationHistory?
    package var message: String?
    package var imageDataURLs: [String]?
    package var userInputRequest: ConversationUserInputRequest?
    package var taskStatus: String?

    package init(type: String, text: String? = nil, itemID: String? = nil, phase: String? = nil, asyncQuestions: [ConversationAsyncQuestion]? = nil, activity: ConversationActivity? = nil, diff: String? = nil, history: ConversationHistory? = nil, message: String? = nil, imageDataURLs: [String]? = nil, userInputRequest: ConversationUserInputRequest? = nil, taskStatus: String? = nil) {
        self.type = type
        self.text = text
        self.itemID = itemID
        self.phase = phase
        self.asyncQuestions = asyncQuestions
        self.activity = activity
        self.diff = diff
        self.history = history
        self.message = message
        self.imageDataURLs = imageDataURLs
        self.userInputRequest = userInputRequest
        self.taskStatus = taskStatus
    }
}

/// The live updates of every turn a task runs, for callers that didn't start it: a window
/// watching a CLI send, a scheduled turn, or a turn this daemon reattached after a restart.
/// A turn's own sender still gets its updates directly; this is a copy of the same stream.
@MainActor
package enum ConversationTurnEvents {
    private struct ActiveTurn {
        let generation = UUID()
        var depth = 1
    }

    private static var activeTurns: [UUID: ActiveTurn] = [:]
    private static var watchers: [UUID: [UUID: AsyncStream<ConversationUpdate>.Continuation]] = [:]
    /// Watchers waiting for the task's next turn; its `begin` makes them watchers of that turn.
    private static var pendingWatchers: [UUID: [UUID: AsyncStream<ConversationUpdate>.Continuation]] = [:]
    /// The watchers of the running turn that joined it from `watchNextTurn`, as it began.
    private static var nextTurnWatchers: [UUID: Set<UUID>] = [:]

    package static func isActive(_ taskID: UUID) -> Bool { activeTurns[taskID] != nil }

    /// Whether the running turn has a watcher that waited for it before it began: a caller that
    /// didn't send it (the sender, and a window that follows a turn it sent, watch otherwise).
    package static func hasNextTurnWatchers(_ taskID: UUID) -> Bool {
        guard let ids = nextTurnWatchers[taskID], let live = watchers[taskID] else { return false }
        return ids.contains { live[$0] != nil }
    }

    /// Every task with a turn running in this process, whichever provider runs it.
    package static var activeGenerations: [UUID: UUID] { activeTurns.mapValues(\.generation) }

    /// Turns can nest (a reminder continuation inside a send), so watchers stay until the
    /// outermost one ends.
    package static func begin(_ taskID: UUID) {
        if activeTurns[taskID] != nil {
            activeTurns[taskID]?.depth += 1
        } else {
            activeTurns[taskID] = ActiveTurn()
            for (id, continuation) in pendingWatchers.removeValue(forKey: taskID) ?? [:] {
                watchers[taskID, default: [:]][id] = continuation
                nextTurnWatchers[taskID, default: []].insert(id)
            }
        }
    }

    package static func end(_ taskID: UUID) {
        if let turn = activeTurns[taskID], turn.depth > 1 {
            activeTurns[taskID]?.depth -= 1
            return
        }
        activeTurns.removeValue(forKey: taskID)
        nextTurnWatchers.removeValue(forKey: taskID)
        for continuation in (watchers.removeValue(forKey: taskID) ?? [:]).values { continuation.finish() }
    }

    package static func publish(_ taskID: UUID, _ update: ConversationUpdate) {
        for continuation in watchers[taskID, default: [:]].values { continuation.yield(update) }
    }

    /// The task's updates until its turns end, or nil when no turn is running.
    package static func watch(_ taskID: UUID) -> AsyncStream<ConversationUpdate>? {
        guard isActive(taskID) else { return nil }
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ConversationUpdate.self, bufferingPolicy: .unbounded)
        continuation.onTermination = { _ in
            Task { @MainActor in _ = ConversationTurnEvents.watchers[taskID]?.removeValue(forKey: id) }
        }
        watchers[taskID, default: [:]][id] = continuation
        return stream
    }

    /// The updates of the task's next turn, from its first one, until its turns end. `started`
    /// tells whether that turn has begun; `cancel` ends a watch whose turn never began.
    package static func watchNextTurn(_ taskID: UUID) -> (updates: AsyncStream<ConversationUpdate>, started: () -> Bool, cancel: () -> Void) {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ConversationUpdate.self, bufferingPolicy: .unbounded)
        continuation.onTermination = { _ in
            Task { @MainActor in
                _ = ConversationTurnEvents.watchers[taskID]?.removeValue(forKey: id)
                _ = ConversationTurnEvents.pendingWatchers[taskID]?.removeValue(forKey: id)
                _ = ConversationTurnEvents.nextTurnWatchers[taskID]?.remove(id)
            }
        }
        pendingWatchers[taskID, default: [:]][id] = continuation
        return (
            stream,
            { ConversationTurnEvents.pendingWatchers[taskID]?[id] == nil },
            { ConversationTurnEvents.pendingWatchers[taskID]?.removeValue(forKey: id)?.finish() }
        )
    }
}

/// A one-time answer an async caller waits for; the first `set` wins.
@MainActor
package final class AsyncFlag {
    package init() {}

    private var result: Bool?
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    package func set(_ value: Bool) {
        guard result == nil else { return }
        result = value
        for waiter in waiters { waiter.resume(returning: value) }
        waiters.removeAll()
    }

    package var value: Bool {
        get async {
            if let result { return result }
            return await withCheckedContinuation { waiters.append($0) }
        }
    }
}


package struct BridgeCommandError: LocalizedError {
    package let code: String
    package let message: String
    package var errorDescription: String? { message }

    package init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}



extension JSONEncoder {
    package static var bridge: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension BridgeRequest {
    package func requiredString(_ name: String) throws -> String {
        guard let value = arguments[name]?.string, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeCommandError(code: "invalid_argument", message: "Missing required argument: \(name).")
        }
        return value
    }

    package func requiredInt(_ name: String) throws -> Int {
        guard let value = arguments[name]?.int else {
            throw BridgeCommandError(code: "invalid_argument", message: "Missing or non-numeric required argument: \(name).")
        }
        return value
    }

    package func requiredStrings(_ name: String) throws -> [String] {
        guard let value = arguments[name]?.strings else {
            throw BridgeCommandError(code: "invalid_argument", message: "Missing required list argument: \(name).")
        }
        return value
    }

    package func requiredStringArrays(_ name: String) throws -> [String: [String]] {
        guard let object = arguments[name]?.object else {
            throw BridgeCommandError(code: "invalid_argument", message: "Missing required answer map: \(name).")
        }
        var result: [String: [String]] = [:]
        for (key, value) in object {
            guard case .array(let values) = value else {
                throw BridgeCommandError(code: "invalid_argument", message: "Answers for \(key) must be a list of strings.")
            }
            let strings = values.compactMap(\.string)
            guard strings.count == values.count else {
                throw BridgeCommandError(code: "invalid_argument", message: "Answers for \(key) must be a list of strings.")
            }
            result[key] = strings
        }
        return result
    }

    package func optionalStringArrays(_ name: String) throws -> [String: [String]] {
        guard arguments[name] != nil else { return [:] }
        return try requiredStringArrays(name)
    }

    package func repositorySpecs(_ name: String) throws -> [RepositoryWorktreeSpec] {
        guard case .array(let values)? = arguments[name] else {
            throw BridgeCommandError(code: "invalid_argument", message: "Missing repository list argument: \(name).")
        }
        return try values.map { value in
            guard let object = value.object, let path = object["repositoryPath"]?.string else {
                throw BridgeCommandError(code: "invalid_argument", message: "Each repository must include a repositoryPath.")
            }
            return RepositoryWorktreeSpec(
                repositoryPath: path,
                branch: object["branch"]?.string,
                branchFrom: object["branchFrom"]?.string,
                mergeTarget: object["mergeTarget"]?.string
            )
        }
    }

    /// True when the caller reads earlier messages' images separately (`conversation.images`).
    package var defersHistoryImages: Bool { arguments["deferImages"]?.bool == true }

    /// A positive message count for a paged history read, when one was given.
    package func optionalHistoryLimit(_ name: String = "historyLimit") throws -> Int? {
        guard let raw = arguments[name]?.string else { return nil }
        guard let limit = Int(raw), limit > 0 else {
            throw BridgeCommandError(code: "invalid_argument", message: "The history limit must be a positive number of messages.")
        }
        return limit
    }

    /// A whole-number argument, sent by the CLI as text; out of `range` is a caller error.
    package func optionalInteger(_ name: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let raw = arguments[name] else { return nil }
        let value: Int?
        switch raw {
        case .integer(let number): value = number
        case .string(let text): value = Int(text)
        default: value = nil
        }
        guard let value, range.contains(value) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument \(name) must be a whole number from \(range.lowerBound)\(range.upperBound == Int.max ? " up" : " to \(range.upperBound)").")
        }
        return value
    }

    /// One of a fixed set of named choices, `fallback` when the argument is absent.
    package func optionalChoice<Choice: RawRepresentable & CaseIterable>(_ name: String, default fallback: Choice) throws -> Choice
    where Choice.RawValue == String {
        guard let raw = arguments[name]?.string else { return fallback }
        guard let choice = Choice(rawValue: raw) else {
            let names = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            throw BridgeCommandError(code: "invalid_argument", message: "Argument \(name) must be one of: \(names).")
        }
        return choice
    }

    package func requiredUUID(_ name: String) throws -> UUID {
        guard let rawValue = arguments[name]?.string, let id = UUID(uuidString: rawValue) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument \(name) must be a task UUID.")
        }
        return id
    }

    /// An ISO 8601 date-time such as `2026-11-09T09:00:00Z`, when one was given.
    package func optionalDate(_ name: String) throws -> Date? {
        guard let raw = arguments[name]?.string, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = formatter.date(from: raw) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument \(name) must be an ISO 8601 date-time, such as 2026-11-09T09:00:00Z.")
        }
        return date
    }

    /// `schedule.set`'s arguments: `kind` (once/recurring), `at` for once; `repeat`,
    /// `time` (HH:MM), `minute` and `weekday` for recurring; then `title`, `prompt`,
    /// `images`, `mode` and `model`.
    @MainActor package func scheduleRequest() throws -> TaskScheduleRequest {
        let kind: TaskScheduleKind = try optionalChoice("kind", default: .once)
        var recurrence: TaskRecurrence?
        if kind == .recurring {
            let preset: TaskRecurrence.Preset = try optionalChoice("repeat", default: .daily)
            var hour = 9
            var minute = 0
            if let time = arguments["time"]?.string {
                let parts = time.split(separator: ":").map { Int($0) }
                guard parts.count == 2, let h = parts[0], let m = parts[1], (0...23).contains(h), (0...59).contains(m) else {
                    throw BridgeCommandError(code: "invalid_argument", message: "Argument time must be HH:MM.")
                }
                hour = h
                minute = m
            }
            if let explicitMinute = try optionalInteger("minute", in: 0...59) { minute = explicitMinute }
            var weekday: Int?
            if let raw = arguments["weekday"]?.string?.lowercased() {
                let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
                if let index = names.firstIndex(where: { raw.hasPrefix($0) }) {
                    weekday = index + 1
                } else if let number = Int(raw), (1...7).contains(number) {
                    weekday = number
                } else {
                    throw BridgeCommandError(code: "invalid_argument", message: "Argument weekday must be a day name, such as mon.")
                }
            }
            if preset == .weekly, weekday == nil {
                throw BridgeCommandError(code: "invalid_argument", message: "A weekly schedule needs --weekday.")
            }
            recurrence = TaskRecurrence(preset: preset, hour: hour, minute: minute, weekday: weekday)
        }
        let fireAt = try optionalDate("at")
        if kind == .once, fireAt == nil {
            throw BridgeCommandError(code: "invalid_argument", message: "A one-time schedule needs --at.")
        }
        let mode: ConversationMode = try optionalChoice("mode", default: .code)
        let modelID = arguments["model"]?.string
        if let modelID, !ConversationManager.isValidModelID(modelID) {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument model isn't a valid model ID.")
        }
        return TaskScheduleRequest(
            kind: kind,
            fireAt: fireAt,
            recurrence: recurrence,
            title: arguments["title"]?.string,
            prompt: arguments["prompt"]?.string ?? "",
            imageDataURLs: arguments["images"]?.strings ?? [],
            mode: mode,
            modelID: modelID,
            // Without a prompt the task is only rescheduled.
            keepsPayload: arguments["prompt"] == nil && (arguments["images"]?.strings ?? []).isEmpty
        )
    }
}

extension String {
    /// Treats an all-whitespace joined context block as no context at all.
    package var nilWhenBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
