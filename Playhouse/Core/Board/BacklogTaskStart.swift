import Foundation

/// Starting a Backlog task with its saved description, as the Send button on its board card
/// and `task start` do, without opening the task first.
extension BoardTask {
    /// A Backlog task that hasn't started, whose card shows the Send button. A click on a task
    /// with no description is refused with an error saying so.
    package var offersBacklogStart: Bool {
        status == .backlog && !hasConversation && pendingSubmittedPrompt == nil && !isRecurringScheduleTemplate
    }

    /// A task that offers its start and has a description (text or images) to send. Images
    /// are seen from their stored JSON without decoding it: an empty list is stored as `[]`.
    package var canStartFromBacklog: Bool {
        offersBacklogStart
            && (!(savedPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (draftImageDataURLsData?.count ?? 0) > 2)
    }
}

extension BoardTaskManager {
    /// Takes a Backlog task's start: under the task's lock it saves the description as the
    /// submitted prompt and moves the task to In Progress, as the composer's Send does, so a
    /// second start (a double click, the CLI racing the board) is refused rather than sent twice.
    package func claimBacklogStart(_ id: UUID) async throws -> TaskStartClaim {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard task.status == .backlog, !task.hasConversation, task.pendingSubmittedPrompt == nil else {
                throw BridgeCommandError(code: "invalid_transition", message: "Only a Backlog task that hasn't started can be started with its description; this one is \(task.status.rawValue).")
            }
            guard !task.isRecurringScheduleTemplate else {
                throw BridgeCommandError(code: "invalid_transition", message: "This task is a recurring schedule. Run it from Scheduled Tasks, or remove its schedule first.")
            }
            guard task.canStartFromBacklog else {
                throw BridgeCommandError(code: "invalid_argument", message: "This task has no description. Open it and write one before sending it.")
            }
            let prompt = task.savedPrompt ?? ""
            // Starting a one-time scheduled task by hand starts it now, so its schedule is done.
            if task.scheduleKind == .once { Self.resetSchedule(task) }
            task.pendingSubmittedPrompt = prompt
            task.hasUnsentDraft = false
            task.status = .inProgress
            task.statusMessage = nil
            task.lifecycleRevision += 1
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.backlog_start.claimed", fields: ["taskID": id.uuidString])
            return TaskStartClaim(taskID: id, prompt: prompt, imageDataURLs: task.draftImageDataURLs)
        }
    }

    /// A start whose turn couldn't begin leaves the task Blocked with its description back in
    /// the composer, so the user can send it from there.
    package func markStartFailed(_ id: UUID, reason: String) async throws {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard !task.hasConversation else { return }
            // The send's own failure handling may already have returned the prompt.
            if let submittedPrompt = task.pendingSubmittedPrompt {
                returnSubmittedPromptToDraft(task, submittedPrompt: submittedPrompt)
            }
            if task.savedPrompt != nil || !task.draftImageDataURLs.isEmpty { task.hasUnsentDraft = true }
            task.status = .blocked
            task.lifecycleRevision += 1
            task.statusMessage = "It couldn't start: \(reason)"
            try await saveTaskContext(taskID: id)
        }
    }
}

extension TaskScheduler {
    /// Starts a Backlog task now with its saved description, with its own provider and model,
    /// as Send would. The turn runs on in the daemon after this returns.
    package func startFromBacklog(_ id: UUID) async throws -> BoardTaskRecord {
        try await launchSubmittedTurn(id, event: "task.backlog_start") { statusBefore in
            let claim = try await tasks.claimBacklogStart(id)
            return (claim.prompt, claim.imageDataURLs, .backlog)
        }
    }

    /// `task prompt --submitted true`: saves the prompt as the task's submitted prompt, moves it
    /// to In Progress and starts its turn now, as the composer's Send does. The turn runs on in
    /// the daemon after this returns.
    package func startSubmittedPrompt(_ id: UUID, prompt: String, imageDataURLs: [String]?) async throws -> BoardTaskRecord {
        try await launchSubmittedTurn(id, event: "task.submitted_prompt") { statusBefore in
            _ = try await tasks.savePrompt(id, prompt: prompt, status: .inProgress, submitted: true, imageDataURLs: imageDataURLs)
            return (prompt, imageDataURLs ?? [], statusBefore)
        }
    }

    /// Saves a submitted prompt with `submit` and sends it in the background. From before the
    /// save until the send owns the turn reservation the task counts as having a send on its way,
    /// so a history read in between (a window opening the task) doesn't take the saved prompt for
    /// one a restart left behind. A start whose turn can't begin leaves the task Blocked.
    private func launchSubmittedTurn(
        _ id: UUID, event: String,
        submit: (_ statusBefore: TaskStatus) async throws -> (prompt: String, imageDataURLs: [String], statusBefore: TaskStatus)
    ) async throws -> BoardTaskRecord {
        let statusBefore = try tasks.conversationSubject(id).status
        ConversationTurnLaunch.sendWaiting(id)
        let submission: (prompt: String, imageDataURLs: [String], statusBefore: TaskStatus)
        do {
            submission = try await submit(statusBefore)
        } catch {
            ConversationTurnLaunch.sendStoppedWaiting(id, ownsTurn: false)
            throw error
        }
        let conversations = conversations
        let tasks = tasks
        BridgeBackgroundWork.start {
            var handedOver = false
            do {
                _ = try await conversations.send(
                    taskID: id,
                    text: submission.prompt,
                    imageDataURLs: submission.imageDataURLs,
                    statusBeforeSubmission: submission.statusBefore,
                    onTurnReserved: {
                        // The send owns the turn now; a stop that arrived for this start goes to it.
                        handedOver = true
                        ConversationTurnLaunch.sendStoppedWaiting(id, ownsTurn: true)
                    }
                )
            } catch {
                PlayhouseDiagnostics.record("\(event).turn.failed", fields: ["taskID": id.uuidString].merging(PlayhouseDiagnostics.errorFields(error)) { _, new in new })
                if !handedOver { ConversationTurnLaunch.sendStoppedWaiting(id, ownsTurn: false) }
                handedOver = true
                // A launch the user stopped already left the task Waiting Response.
                if !ConversationTurnLaunch.isStoppedBeforeStart(error) {
                    try? await tasks.markStartFailed(id, reason: error.localizedDescription)
                }
            }
            if !handedOver { ConversationTurnLaunch.sendStoppedWaiting(id, ownsTurn: false) }
        }
        PlayhouseDiagnostics.record("\(event).started", fields: ["taskID": id.uuidString])
        return try tasks.get(id)
    }
}
