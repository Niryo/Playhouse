import Foundation
import GRDBSQLite

extension ConversationManager {
    /// Sends `message` to a side chat. Without `sideChatID` it opens one: the task's
    /// provider forks its conversation, read-only, and the first message carries the
    /// selected text, which `source` places in the transcript. The task, its status and its
    /// own conversation are left untouched; only the side chat is saved on it.
    /// `modelID` and `effort` choose this message's model; without them a new side chat uses
    /// the task's and a later message keeps the side chat's previous choice.
    package func sideChat(
        taskID: UUID,
        sideChatID: String?,
        selectedText: String?,
        source: ConversationTextSource? = nil,
        message: String,
        modelID requestedModelID: String? = nil,
        effort requestedEffort: ConversationEffort? = nil,
        onDelta: @escaping (String) -> Void = { _ in }
    ) async throws -> SideChatReply {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            throw BridgeCommandError(code: "invalid_argument", message: "Type a message for the side chat.")
        }
        if let requestedModelID, !Self.isValidModelID(requestedModelID) {
            throw BridgeCommandError(code: "invalid_argument", message: ConversationManager.invalidModelIDMessage)
        }
        let id: String
        var prompt = message
        if let sideChatID {
            if SideChatSessions.sessions[sideChatID] == nil {
                try resumeSavedSideChat(taskID: taskID, sideChatID: sideChatID)
            }
            guard let existing = SideChatSessions.sessions[sideChatID], existing.taskID == taskID else {
                throw BridgeCommandError(code: "not_found", message: "This side chat has ended. Select the text again to start a new one.")
            }
            guard !existing.isResponding else {
                throw BridgeCommandError(code: "invalid_transition", message: "The side chat is still answering.")
            }
            // Busy from here, before anything is awaited, so a second message can't start a turn too.
            SideChatSessions.sessions[sideChatID]?.isResponding = true
            id = sideChatID
        } else {
            let selection = (selectedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selection.isEmpty else {
                throw BridgeCommandError(code: "invalid_argument", message: "Select text in the conversation to start a side chat.")
            }
            if let source, source.messageID.isEmpty || source.startOffset < 0 || source.endOffset < 0
                || (source.endBlockID == source.blockID && source.endOffset <= source.startOffset) {
                throw BridgeCommandError(code: "invalid_argument", message: "The side chat's source must name a message and a non-empty range of its text.")
            }
            let task = try tasks.conversationSubject(taskID)
            guard let sourceThreadID = task.activeConversationID else {
                throw BridgeCommandError(code: "invalid_transition", message: "This task has no conversation to discuss yet.")
            }
            let provider = task.conversationProvider
            let client = clients.client(for: provider)
            let workspace = try sideChatWorkspace(for: task)
            let modelID = try requestedModelID ?? modelID(taskID: taskID)
            let effort = try requestedEffort ?? effort(taskID: taskID)
            try await client.validateEffort(effort, modelID: modelID, workspace: workspace)
            let threadID = try await client.forkThread(
                sourceThreadID: sourceThreadID, workspace: workspace, modelID: modelID,
                developerInstructions: TaskThreadDeveloperInstructions.sideChat(taskID: taskID)
            )
            id = UUID().uuidString.lowercased()
            SideChatSessions.sessions[id] = SideChatSessions.Session(
                taskID: taskID,
                saved: SavedSideChat(
                    id: id, provider: provider, threadID: threadID, modelID: modelID, effort: effort,
                    selectedText: selection, source: source, messages: [], createdAt: .now
                ),
                workspace: workspace, isResponding: true
            )
            PlayhouseDiagnostics.record("conversation.side_chat.opened", fields: [
                "taskID": taskID.uuidString, "sideChatID": id, "provider": provider.rawValue,
                "sourceThreadID": sourceThreadID, "threadID": threadID
            ])
            prompt = "<selected-text>\n\(selection)\n</selected-text>\n\n\(message)"
        }
        defer {
            if SideChatSessions.sessions[id]?.closesWhenIdle == true {
                SideChatSessions.sessions.removeValue(forKey: id)
            } else {
                SideChatSessions.sessions[id]?.isResponding = false
            }
        }
        if let current = SideChatSessions.sessions[id], sideChatID != nil, requestedModelID != nil || requestedEffort != nil {
            // A follow-up's new choice is checked before it is kept for later messages.
            try await clients.client(for: current.saved.provider).validateEffort(
                requestedEffort ?? current.saved.effort, modelID: requestedModelID ?? current.saved.modelID, workspace: current.workspace
            )
        }
        // The live entry, never a copy written back over what changed while awaiting.
        if let requestedModelID { SideChatSessions.sessions[id]?.saved.modelID = requestedModelID }
        if let requestedEffort { SideChatSessions.sessions[id]?.saved.effort = requestedEffort }
        guard let session = SideChatSessions.sessions[id] else {
            throw BridgeCommandError(code: "not_found", message: "This side chat has ended. Select the text again to start a new one.")
        }
        let client = clients.client(for: session.saved.provider)
        let threadID = session.saved.threadID
        var answers: [String] = []
        // A side chat forked from a Codex task carries the task's next-prompt rule; its tag is
        // never shown here either.
        let suggestionDeltas = PromptSuggestions.DeltaFilter()
        try await client.sendMessage(
            prompt, imageDataURLs: [], mode: .code, modelID: session.saved.modelID, effort: session.saved.effort,
            threadID: threadID, workspace: session.workspace, sessionRecoveryContext: nil,
            developerInstructions: TaskThreadDeveloperInstructions.sideChat(taskID: taskID),
            onDelta: { delta in
                let visible = suggestionDeltas.filter(delta)
                if !visible.isEmpty { onDelta(visible) }
            },
            onFinalMessage: { text in
                suggestionDeltas.reset()
                let text = PromptSuggestions.visibleText(text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { answers.append(text) }
            },
            onActivity: { _ in }, onDiff: { _ in }, onHistory: { _ in }, onActionRequest: {},
            onUserInput: { request in
                // The bubble has no question form; the agent asks in its answer instead.
                client.rejectUserInput(
                    requestID: request.id, threadID: threadID,
                    message: "The side chat can't show questions. Ask the user in your answer instead."
                )
            },
            onSteerMessage: { _, _ in }, onProgressMessage: { _ in }, onMessageTimestamp: { _, _ in }, onTurnStarted: { _ in },
            onTokenUsage: { _ in }, onRecordedFinalMessage: nil,
            sensitiveUserInputAnswerValues: [], hideSensitiveRecoveryPrompt: false
        )
        let reply = answers.joined(separator: "\n\n")
        let saved = try await tasks.appendSideChatExchange(taskID, session.saved, exchange: [
            SavedSideChat.Message(isUser: true, text: message), SavedSideChat.Message(isUser: false, text: reply)
        ])
        SideChatSessions.sessions[id]?.saved = saved
        return SideChatReply(sideChatID: id, taskID: taskID, provider: saved.provider, reply: reply, sideChat: saved)
    }

    /// Ends a side chat's live session. Its saved exchanges stay on the task, and its next
    /// message continues the same provider conversation. A side chat still answering keeps
    /// its session until the answer is saved.
    package func closeSideChat(taskID: UUID, sideChatID: String) -> Bool {
        guard let session = SideChatSessions.sessions[sideChatID], session.taskID == taskID else { return false }
        if session.isResponding {
            SideChatSessions.sessions[sideChatID]?.closesWhenIdle = true
        } else {
            SideChatSessions.sessions.removeValue(forKey: sideChatID)
        }
        return true
    }

    /// The side chats saved on the task, oldest first.
    package func savedSideChats(taskID: UUID) throws -> [SavedSideChat] {
        try tasks.sideChats(taskID)
    }

    /// Starts a live session again for a side chat saved on the task, in the read-only
    /// workspace its turns run in. An unknown id leaves no session.
    package func resumeSavedSideChat(taskID: UUID, sideChatID: String) throws {
        guard let saved = try tasks.sideChats(taskID).first(where: { $0.id == sideChatID }) else { return }
        let workspace = try sideChatWorkspace(for: try tasks.conversationSubject(taskID))
        SideChatSessions.sessions[sideChatID] = SideChatSessions.Session(taskID: taskID, saved: saved, workspace: workspace)
        PlayhouseDiagnostics.record("conversation.side_chat.resumed", fields: [
            "taskID": taskID.uuidString, "sideChatID": sideChatID, "provider": saved.provider.rawValue, "threadID": saved.threadID
        ])
    }

    package func sideChatWorkspace(for task: any ConversationSubject) throws -> ConversationWorkspaceContext {
        let roots = Self.launchRoots(task).compactMap { WorkspaceSettings.validDirectoryURL(for: $0) }
        var workspace = try launchWorkspace(for: task, roots: roots)
        workspace.isReadOnly = true
        return workspace
    }
}
@MainActor
package final class ConversationManager {
    package var lastReportedTurnOutcomeByTaskID: [UUID: String] = [:]
    package let tasks: BoardTaskManager
    package let clients: ConversationClients
    package let settingsManager: WorkspaceSettingsManager
    package let preferences: UserDefaults
    /// Set for a reader that loads images as it shows them (the app's windows):
    /// history it is handed carries image data only for the newest turn and marks
    /// earlier messages `imagesDeferred`, to be read through `messageImages`.
    package let defersHistoryImages: Bool
    package let defersHistoryToolCalls: Bool
    package var dispatchingQueuedMessages = false
    package static var dispatchingQueuedTaskIDs = Set<UUID>()
    /// Bumped whenever a turn changes what a task's conversation shows (its
    /// transcript or its queue), including while the turn is still running.
    /// The turn's own stream reaches only the caller that started it; any
    /// other window follows these instead.
    package static var visibleRevisions: [UUID: Int] = [:]
    package static func bumpVisibleRevision(_ taskID: UUID) { visibleRevisions[taskID, default: 0] += 1 }
    /// History writes that are not delivered to a live send or watch stream.
    package static var unstreamedHistoryRevisions: [UUID: Int] = [:]

    /// Turn updates whose content history can already return. Text deltas are
    /// left out: they arrive many times a second, each bump makes a following
    /// window reload history, and the completed message bumps anyway.
    package static let historyVisibleUpdateTypes: Set<String> = [
        "queue_changed", "queued_message_started", "steered_message", "assistant_progress", "assistant_final", "activity", "diff",
        // A background page decision lands after its turn ended and moves the turn to a page.
        "chat_page_updated",
    ]
    package static var pendingQueuedTaskDispatchIDs = Set<UUID>()
    package var activeSendTaskIDs = Set<UUID>()
    // ConversationManager is lightweight and some entry points construct one per send.
    // Keep resolver coordination shared so a later request can see the pending task.
    package static var standalonePageFallbackTasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]

    package func shouldDrainMissedSteerImmediately(taskID: UUID) -> Bool {
        guard !activeSendTaskIDs.contains(taskID) else { return false }
        return (try? tasks.hasConversationTurnReservation(taskID)) != true
    }

    package init(
        tasks: BoardTaskManager, clients: ConversationClients, settingsManager: WorkspaceSettingsManager? = nil,
        preferences: UserDefaults = WorkspaceSettings.preferencesStore, defersHistoryImages: Bool = false,
        defersHistoryToolCalls: Bool = false
    ) {
        self.tasks = tasks
        self.clients = clients
        self.settingsManager = settingsManager ?? WorkspaceSettingsManager()
        self.preferences = preferences
        self.defersHistoryImages = defersHistoryImages
        self.defersHistoryToolCalls = defersHistoryToolCalls
        if let directory = try? tasks.conversationSteerMailboxDirectory() {
            ConversationSteerMailbox.configure(directory: directory)
        }
    }

    package var transcripts: ConversationTranscriptStore {
        get throws { try tasks.conversationTranscriptStore() }
    }


    package func client(for task: any ConversationSubject) -> ConversationProviderClient {
        clients.client(for: task.conversationProvider)
    }

    /// The workspace a provider launch for `task` runs in, carrying the skill,
    /// rule and MCP bridges so the provider sees the whole gallery, every rule and
    /// every MCP server that is on. Every path that can start
    /// or load the task's own provider session (send, history, goals) uses this:
    /// Codex keeps a loaded thread's skill config, so the first load decides it.
    /// `excludedRoots` are task roots this launch leaves out of its bridges too.
    package func launchWorkspace(
        for task: any ConversationSubject,
        roots: [URL],
        message: String = "",
        excludedRoots: Set<String> = []
    ) throws -> ConversationWorkspaceContext {
        // A rootless task runs in the same repository root its instructions name.
        var workspace = try ConversationWorkspaceContext(roots: roots, rootlessDirectory: settingsManager.defaultParentFolderURL)
        let skillRoots = SkillRoot.roots(for: task).filter { !excludedRoots.contains($0.path) }
        if let skills = clients.skills {
            let bridge = skills.bridge(for: task, message: message, roots: skillRoots)
            workspace.skillBridge = bridge
        }
        if let rules = clients.rules {
            workspace.ruleBridge = rules.bridge(roots: skillRoots)
        }
        if let mcp = clients.mcp {
            workspace.mcpBridge = mcp.bridge(roots: skillRoots)
        }
        return workspace
    }

    /// The roots a turn runs in. Moving a task to Done removes its managed worktrees, so a
    /// follow-up turn on a Done task runs in each removed worktree's source repository.
    package static func launchRoots(_ task: any ConversationSubject) -> [String] {
        guard task.status == .done else { return task.workspaceRootPaths }
        let sources = Dictionary(
            task.repositoryWorktrees.map { ($0.worktreePath, $0.repositoryPath) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen: Set<String> = []
        return task.workspaceRootPaths.compactMap { root in
            let path = FileManager.default.fileExists(atPath: root) ? root : (sources[root] ?? root)
            return seen.insert(path).inserted ? path : nil
        }
    }

    package static func historyRoots(_ task: any ConversationSubject) -> [String] {
        // Moving a task to Done removes its managed worktrees, so a finished task
        // reads its history from the repositories once any worktree folder is gone.
        let worktreesGone = task.workspaceRootPaths.contains { !FileManager.default.fileExists(atPath: $0) }
        return (task.workspaceRootPaths.isEmpty || worktreesGone) && task.status == .done
            ? task.repositoryWorktrees.map { $0.repositoryPath }
            : task.workspaceRootPaths
    }

    /// The task's conversation, oldest first. With `messageLimit`, returns only
    /// the newest `messageLimit` messages (before `beforeMessageID`, when given)
    /// and reports how many earlier messages remain, so a reader can page
    /// backward. Image data is read only for the messages returned, and only
    /// when `includesImageData` asks for it; internal readers never need it.
    /// A manager that `defersHistoryImages` reads it only for the newest turn.

    /// Answers a live provider request when its process still owns the control
    /// request. After a restart, replays the answer as a new provider turn using
    /// the durable question saved in the task transcript.
    package func answerUserInput(
        taskID: UUID,
        request: ConversationUserInputRequest,
        answers: [String: [String]],
        modelID: String? = nil,
        onUpdate: @escaping (ConversationUpdate) -> Void = { _ in }
    ) async throws -> Bool {
        let task = try tasks.conversationSubject(taskID)
        guard request.threadID == task.activeConversationID else {
            throw BridgeCommandError(code: "invalid_transition", message: "That question no longer belongs to this conversation.")
        }
        let transcript = try transcripts.readState(taskID)
        guard transcript.pendingUserInputRequest == request else {
            throw BridgeCommandError(code: "not_found", message: "That pending question is no longer available.")
        }
        let questionsByID = Dictionary(uniqueKeysWithValues: request.questions.map { ($0.id, $0) })
        let valid = Set(answers.keys) == Set(questionsByID.keys) && answers.allSatisfy { id, values in
            guard !values.isEmpty, let question = questionsByID[id] else { return false }
            return values.allSatisfy { value in
                let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return !value.isEmpty && (question.allowsOther || question.options.isEmpty || question.options.contains { $0.label == value })
            }
        }
        guard valid else {
            throw BridgeCommandError(code: "invalid_argument", message: "Supply a non-empty answer for every question.")
        }

        let client = client(for: task)
        if client.answerUserInput(requestID: request.id, threadID: request.threadID, answers: answers) {
            try clearPendingUserInputRequest(taskID: taskID, requestID: request.id)
            if request.isBlocking {
                let resumed = try await tasks.resumeWaitingResponseAfterUserInput(taskID)
                onUpdate(ConversationUpdate(type: "task_status", taskStatus: resumed.status))
            }
            return true
        }

        guard !(try tasks.hasConversationTurnReservation(taskID)) else {
            throw BridgeCommandError(code: "invalid_transition", message: "This question is still active in another Playhouse process. Answer it there or reopen after that process ends.")
        }
        let answerLines = request.questions.map { question in
            let answer = (answers[question.id] ?? []).joined(separator: ", ")
            return "Question: \(question.question)\nAnswer: \(answer)"
        }
        let sensitiveValues = request.questions
            .filter(\.isSecret)
            .flatMap { answers[$0.id] ?? [] }
            .map { value in
                value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        let requiresSensitiveAnswerRedaction = request.questions.contains(where: \.isSecret)
        let secretNote = request.questions.contains(where: \.isSecret)
            ? "The user re-entered the requested secret answer(s) after restart. Apply them now; do not ask for them again."
            : ""
        let recoveryPrompt = """
        Continue this conversation by applying the user's answer to the pending question from the prior Playhouse session. The prior provider process ended, so this answer arrives as a new turn.

        \(secretNote)

        \(answerLines.joined(separator: "\n\n"))
        """
        // The answered question stays saved for retry, but history hides the pending
        // question while this send applies it; the prompt itself is stored as sent. The request is cleared before the
        // reservation is released, so a reader never sees it come back on success.
        _ = try await send(
            taskID: taskID,
            text: recoveryPrompt,
            mode: request.mode,
            modelID: modelID,
            onUpdate: onUpdate,
            sensitiveUserInputAnswerValues: sensitiveValues,
            requiresSensitiveAnswerRedaction: requiresSensitiveAnswerRedaction,
            hideSensitiveRecoveryPrompt: true,
            applyingUserInputRequestID: request.id,
            onUserInputApplied: { [self] in
                try clearPendingUserInputRequest(taskID: taskID, requestID: request.id)
            }
        )
        return true
    }

    package func answerUserInput(
        taskID: UUID,
        requestID: String,
        answers: [String: [String]],
        modelID: String? = nil,
        onUpdate: @escaping (ConversationUpdate) -> Void = { _ in }
    ) async throws -> Bool {
        guard let request = try transcripts.readState(taskID).pendingUserInputRequest,
              request.id == requestID else {
            throw BridgeCommandError(code: "not_found", message: "That pending question is no longer available.")
        }
        return try await answerUserInput(
            taskID: taskID, request: request, answers: answers, modelID: modelID, onUpdate: onUpdate
        )
    }

    /// Repairs the historical shared-callback bug without answering the question
    /// or resuming its provider. The native thread identity determines ownership.
    package func repairPendingUserInput(taskID: UUID, sourceTaskID: UUID) async throws -> ConversationUserInputRequest {
        let task = try tasks.conversationSubject(taskID)
        let source = try tasks.conversationSubject(sourceTaskID)
        guard taskID != sourceTaskID, task.status != .done,
              let threadID = task.activeConversationID,
              source.activeConversationID != threadID else {
            throw BridgeCommandError(code: "invalid_transition", message: "Choose the question's original conversation and a different source task.")
        }
        let request = try transcripts.reassignPendingUserInput(from: sourceTaskID, to: taskID, threadID: threadID)
        if request.isBlocking, task.status == .inProgress {
            _ = try await tasks.transitionLifecycleStatus(taskID, from: .inProgress, to: .waitingResponse)
        }
        PlayhouseDiagnostics.record("conversation.user_input.repaired", fields: [
            "taskID": taskID.uuidString, "sourceTaskID": sourceTaskID.uuidString,
            "threadID": threadID, "requestID": request.id
        ])
        return request
    }

    package func persistPendingUserInputRequest(_ request: ConversationUserInputRequest, taskID: UUID) throws {
        guard try tasks.conversationSubject(taskID).activeConversationID == request.threadID else {
            throw BridgeCommandError(code: "invalid_transition", message: "The question belongs to another conversation.")
        }
        try transcripts.mutate(taskID, turns: .none) { transcript in
            transcript.pendingUserInputRequest = request
        }
    }

    package func clearPendingUserInputRequest(taskID: UUID, requestID: String) throws {
        try transcripts.mutate(taskID, turns: .none) { transcript in
            guard transcript.pendingUserInputRequest?.id == requestID else { return }
            transcript.pendingUserInputRequest = nil
        }
    }

    /// Hides a saved question while the recovery turn holding the task's turn
    /// reservation applies its answer. Without the reservation that recovery
    /// ended or crashed, so the question is shown again for retry.
    package func visiblePendingUserInputRequest(taskID: UUID, transcript: ConversationTranscript) -> ConversationUserInputRequest? {
        guard let request = transcript.pendingUserInputRequest else { return nil }
        guard transcript.applyingUserInputRequestID == request.id,
              (try? tasks.hasConversationTurnReservation(taskID)) == true else { return request }
        return nil
    }

    /// Publishes an image produced by an agent as a durable assistant message.
    /// This is Playhouse-owned presentation state, so both provider runtimes use
    /// the same transcript path.
    package func publishImage(taskID: UUID, path: String, caption: String = "") async throws -> ConversationMessage {
        let task = try tasks.conversationSubject(taskID)
        let provider = task.conversationProvider
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        guard data.count <= 10_000_000 else {
            throw BridgeCommandError(code: "invalid_argument", message: "The image must be smaller than 10 MB.")
        }
        let mime: String
        switch url.pathExtension.lowercased() {
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        default: throw BridgeCommandError(code: "invalid_argument", message: "Use a PNG or JPEG image.")
        }
        let image = "data:\(mime);base64,\(data.base64EncodedString())"
        guard Self.isValidImageDataURL(image) else {
            throw BridgeCommandError(code: "invalid_argument", message: "The file is not a valid PNG or JPEG image.")
        }
        // An image published from inside a running turn joins that turn; otherwise it is a
        // turn of its own, appended after everything already recorded.
        let activeTurn = task.activeConversationID.map {
            client(for: task).isTurnActive(threadID: $0)
                || client(for: task).isTurnActiveInProcess(threadID: $0)
                || ConversationSteerMailbox.activeTurnOwnerProcessID(threadID: $0) != nil
                || (provider.runsTurnsOnSharedServer && ConversationSteerMailbox.activeTurnID(threadID: $0) != nil)
        } == true
        var message = ConversationMessage(
            id: UUID().uuidString.lowercased(), role: .assistant,
            text: caption.trimmingCharacters(in: .whitespacesAndNewlines),
            imageDataURLs: [image], phase: "agent_image",
            provider: provider
        )
        try transcripts.mutate(taskID, turns: .latest.with(activities: .none)) { transcript in
            var segment = transcript.segments.last.flatMap { $0.provider == provider ? $0 : nil }
            if segment == nil {
                let created = ConversationTranscript.Segment(id: UUID().uuidString, provider: provider, startedAt: .now, handoffDelivered: true)
                transcript.segments.append(created)
                segment = created
            }
            guard let segment else { return }
            if activeTurn,
               let index = transcript.turns.indices.last,
               transcript.turns[index].segmentID == segment.id {
                message.turnID = transcript.turns[index].id
                transcript.turns[index].messages.append(message)
            } else {
                transcript.turns.append(.init(id: "agent-image-\(message.id)", segmentID: segment.id, messages: [message]))
            }
        }
        return message
    }




    // MARK: - Goals

    package func goal(taskID: UUID, objective: String? = nil, action: String = "get", observeRuntime: Bool = false) async throws -> ThreadGoal? {
        var task = try tasks.conversationSubject(taskID)
        guard ["get", "set", "pause", "resume", "clear"].contains(action) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Goal action must be get, set, pause, resume, or clear.")
        }
        guard task.conversationProvider.supportsGoals else {
            guard action == "get" else {
                throw BridgeCommandError(code: "invalid_transition", message: "Goals are available only in Codex and Claude conversations. Switch this task to Codex or Claude to use a Goal.")
            }
            return nil
        }
        guard action == "get" || task.status != .done else {
            throw PlayhouseManagerError.invalidTransition("Done tasks are closed. Create a new task to change its goal.")
        }
        if action == "set" {
            guard let objective else { throw PlayhouseManagerError.invalidMessage }
            let value = objective.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 4000 else {
                throw BridgeCommandError(code: "invalid_argument", message: "Goal text must contain 1 to 4,000 characters.")
            }
        }
        if task.conversationProvider == .claude {
            return try await claudeGoal(taskID: taskID, objective: objective, action: action)
        }
        let client = clients.codex
        if task.codexThreadID == nil {
            guard action == "set" else { return nil }
            let roots = task.workspaceRootPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
            // A goal starts its own thread, so it needs the skill bridge a send would add.
            let workspace = try launchWorkspace(for: task, roots: roots)
            let id = try await client.startThread(
                workspace: workspace,
                modelID: modelID(taskID: taskID, provider: .codex),
                developerInstructions: goalThreadInstructions(for: task)
            )
            _ = try await tasks.persistConversationID(taskID, provider: .codex, id: id)
            task = try tasks.conversationSubject(taskID)
        }
        guard let threadID = task.codexThreadID else { return nil }
        // Any goal call can load the thread, which then needs the skill bridge.
        let workspace = try launchWorkspace(for: task, roots: Self.historyRoots(task).map { URL(fileURLWithPath: $0, isDirectory: true) })
        // The turns the Goal runs on its own run as the task's turns, and their items are recorded.
        if action == "set" || action == "resume" { followCodexSelfStartedTurns(taskID: taskID, threadID: threadID) }
        let instructions = goalThreadInstructions(for: task)
        let model = try modelID(taskID: taskID, provider: .codex)
        switch action {
        case "get": return try await client.getGoal(threadID: threadID, workspace: workspace, modelID: model, developerInstructions: instructions)
        case "set":
            let normalizedObjective = objective?.trimmingCharacters(in: .whitespacesAndNewlines)
            let previousGoal = try await client.getGoal(threadID: threadID, workspace: workspace, modelID: model, developerInstructions: instructions)
            if previousGoal == nil, let normalizedObjective,
               ["Untitled task", "Generating title…"].contains(task.title) {
                let reserved: Bool
                if task.title != "Generating title…" {
                    reserved = try await tasks.renameIfTitleMatches(
                        taskID,
                        expectedTitle: task.title,
                        title: "Generating title…"
                    ) != nil
                } else {
                    reserved = true
                }
                if reserved {
                    _ = try await generateAndApplyTitle(
                        taskID: taskID,
                        prompt: normalizedObjective,
                        workspace: workspace,
                        clients: clients.helperClients(preferring: task.conversationProvider)
                    )
                    task = try tasks.conversationSubject(taskID)
                }
            }
            let goal = try await client.setGoal(threadID: threadID, objective: normalizedObjective, status: "active", workspace: workspace, modelID: model, developerInstructions: instructions, observeRuntime: observeRuntime)
            if let goal, let normalizedObjective {
                GoalGenerationStore.recordSet(taskID: taskID, objective: normalizedObjective, previousGoal: previousGoal, goal: goal, defaults: preferences)
            }
            _ = try await tasks.setLifecycleStatus(taskID, to: .inProgress)
            return goal
        case "pause": return try await client.setGoal(threadID: threadID, status: "paused", workspace: workspace, modelID: model, developerInstructions: instructions)
        case "resume": return try await client.setGoal(threadID: threadID, status: "active", workspace: workspace, modelID: model, developerInstructions: instructions)
        case "clear":
            let previousGoal = try await client.getGoal(threadID: threadID, workspace: workspace, modelID: model, developerInstructions: instructions)
            try await client.clearGoal(threadID: threadID, workspace: workspace, modelID: model, developerInstructions: instructions)
            GoalGenerationStore.recordClear(taskID: taskID, goal: previousGoal, defaults: preferences)
            return nil
        default: throw BridgeCommandError(code: "invalid_argument", message: "Goal action must be get, set, pause, resume, or clear.")
        }
    }

    /// The task instructions a Codex thread needs when a goal call starts or loads it.
    private func goalThreadInstructions(for task: any ConversationSubject) -> String {
        TaskThreadDeveloperInstructions.make(
            taskID: task.id,
            repositories: task.repositoryWorktrees,
            contextFolders: task.contextFolderPaths,
            repositoryRootPath: task.isStandaloneChat ? nil : settingsManager.defaultParentFolderURL?.path,
            isStandaloneChat: task.isStandaloneChat,
            isPluginEditor: task.authoringPluginID != nil,
            isArchived: task.status == .done,
            pluginPlacement: task.authoringPluginPlacement,
            pluginID: task.authoringPluginID,
            pluginName: (task as? StandaloneChat)?.pluginAuthoringName,
            pluginPresentation: (task as? StandaloneChat)?.pluginAuthoringPresentation,
            pluginsDirectory: task.authoringPluginID != nil ? task.contextFolderPaths.first : clients.skills?.pluginsDirectory,
            isOptimizedContext: task.conversationContextMode == .optimized,
            provider: .codex
        )
    }

    /// A Claude task's goal, which Claude Code's own `/goal` command keeps in the session (see
    /// `ClaudeGoal`). Setting or resuming one sends the goal's command as a turn, exactly as the
    /// composer does, and returns once that turn ends: with the goal met, or still active
    /// when the turn was stopped. Pausing and clearing stop a goal turn that is running and clear
    /// the goal in the session, so a follow-up doesn't pursue it.
    private func claudeGoal(taskID: UUID, objective: String?, action: String) async throws -> ThreadGoal? {
        let paused = pausedClaudeGoal(taskID: taskID)
        let current = sessionClaudeGoal(taskID: taskID)
        switch action {
        case "get":
            return paused ?? current
        case "set", "resume":
            let value = action == "set" ? objective?.trimmingCharacters(in: .whitespacesAndNewlines) : paused?.objective
            guard let value else {
                throw BridgeCommandError(code: "invalid_transition", message: "This task has no paused goal to resume.")
            }
            var turnStarted = false
            do {
                _ = try await send(taskID: taskID, text: ClaudeGoal.command(objective: value), onTurnStarting: { turnStarted = true })
            } catch {
                // This goal's own turn, stopped by a pause, a clear or Stop, has done what was asked
                // of it: the goal reads as that left it. Any other failure is the caller's to see.
                guard turnStarted, let sessionID = try? tasks.conversationSubject(taskID).claudeSessionID,
                      clients.claude.wasLastTurnInterrupted(threadID: sessionID) else { throw error }
                return pausedClaudeGoal(taskID: taskID) ?? sessionClaudeGoal(taskID: taskID)
            }
            return sessionClaudeGoal(taskID: taskID)
        case "pause":
            guard paused == nil, let current, current.status == "active" else {
                throw BridgeCommandError(code: "invalid_transition", message: "This task has no active goal to pause.")
            }
            try await stopClaudeGoalTurn(taskID: taskID)
            // Saved before the session's goal is cleared, so a read in between still finds it,
            // with the time worked on it up to the stopped turn's last entry.
            let stopped = sessionClaudeGoal(taskID: taskID) ?? current
            let pausedGoal = ThreadGoal(
                threadID: current.threadID, objective: current.objective, status: "paused", tokenBudget: nil,
                tokensUsed: nil, timeUsedSeconds: stopped.timeUsedSeconds
            )
            ClaudeGoalPauseStore.save(taskID: taskID, goal: pausedGoal, defaults: tasks.preferences)
            do {
                try await clearClaudeGoalInSession(taskID: taskID)
            } catch {
                ClaudeGoalPauseStore.remove(taskID: taskID, defaults: tasks.preferences)
                throw error
            }
            return pausedGoal
        default:
            if let paused {
                ClaudeGoalPauseStore.remove(taskID: taskID, defaults: tasks.preferences)
                GoalGenerationStore.recordClear(taskID: taskID, goal: paused, defaults: tasks.preferences)
            } else if let current, current.status == "active" {
                try await stopClaudeGoalTurn(taskID: taskID)
                try await clearClaudeGoalInSession(taskID: taskID)
                GoalGenerationStore.recordClear(taskID: taskID, goal: current, defaults: tasks.preferences)
            } else if let current {
                ClaudeGoalPauseStore.saveCleared(current, taskID: taskID, defaults: tasks.preferences)
                GoalGenerationStore.recordClear(taskID: taskID, goal: current, defaults: tasks.preferences)
            }
            return nil
        }
    }

    private func pausedClaudeGoal(taskID: UUID) -> ThreadGoal? {
        guard let sessionID = try? tasks.conversationSubject(taskID).claudeSessionID else { return nil }
        return ClaudeGoalPauseStore.paused(taskID: taskID, sessionID: sessionID, defaults: tasks.preferences)
    }

    private func sessionClaudeGoal(taskID: UUID) -> ThreadGoal? {
        guard let sessionID = try? tasks.conversationSubject(taskID).claudeSessionID,
              let goal = ClaudeGoal.read(sessionID: sessionID, configDirectory: clients.claude.configDirectory),
              !ClaudeGoalPauseStore.isCleared(goal, taskID: taskID, defaults: tasks.preferences) else { return nil }
        return goal
    }

    /// Stops the goal's turn, if one is running, as the Stop button does.
    private func stopClaudeGoalTurn(taskID: UUID) async throws {
        guard let sessionID = try tasks.conversationSubject(taskID).claudeSessionID else { return }
        if clients.claude.isTurnActive(threadID: sessionID) || ConversationTurnLaunch.isLaunching(taskID) {
            _ = try await interrupt(taskID: taskID)
        }
    }

    /// Clears the goal in the session with Claude Code's `/goal clear`, which needs no model
    /// call, once a stopped goal turn has let go of the session.
    private func clearClaudeGoalInSession(taskID: UUID) async throws {
        let task = try tasks.conversationSubject(taskID)
        guard let sessionID = task.claudeSessionID else { return }
        let roots = Self.historyRoots(task).map { URL(fileURLWithPath: $0, isDirectory: true) }
        try await clients.claude.runGoalCommand(
            ClaudeGoal.clearCommand,
            threadID: sessionID,
            modelID: try modelID(taskID: taskID),
            effort: ConversationEffort(rawValue: task.conversationEffort) ?? .medium,
            workspace: try launchWorkspace(for: task, roots: roots)
        )
    }

    /// Before a turn that sets a Claude goal: a paused goal it replaces or resumes is no longer
    /// paused, and a goal other than the session's current one starts a new timer generation,
    /// as a Codex goal set does.
    package func beginClaudeGoal(taskID: UUID, objective: String) {
        let previous = pausedClaudeGoal(taskID: taskID) ?? sessionClaudeGoal(taskID: taskID)
        ClaudeGoalPauseStore.remove(taskID: taskID, defaults: tasks.preferences)
        tasks.preferences.removeObject(forKey: ClaudeGoalPauseStore.clearedKey(taskID: taskID))
        let started = ThreadGoal(
            threadID: previous?.threadID ?? "", objective: objective, status: "active", tokenBudget: nil,
            tokensUsed: nil, timeUsedSeconds: previous?.objective == objective ? previous?.timeUsedSeconds : 0
        )
        GoalGenerationStore.recordSet(taskID: taskID, objective: objective, previousGoal: previous, goal: started, defaults: tasks.preferences)
    }


    // MARK: - Transcript recording

    /// Appends or updates a visible element of the current Claude turn. Writes
    /// are incremental so a crash mid-turn keeps everything already shown, and
    /// touch only this message's row, never the rest of the transcript.

    /// The transcript the UI shows. Page sessions rotate, so a provider that answers history
    /// from its own thread (Codex) would otherwise drop earlier pages from view after a
    /// rotation. The value returned to callers stays provider-truth, because `send` derives
    /// the turn it just ran from the last message.
}
