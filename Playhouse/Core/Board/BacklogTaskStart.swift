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
    package func markBacklogStartFailed(_ id: UUID, reason: String) async throws {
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
        let claim = try await tasks.claimBacklogStart(id)
        let conversations = conversations
        let tasks = tasks
        BridgeBackgroundWork.start {
            do {
                _ = try await conversations.send(
                    taskID: id,
                    text: claim.prompt,
                    imageDataURLs: claim.imageDataURLs,
                    statusBeforeSubmission: .backlog
                )
            } catch {
                PlayhouseDiagnostics.record("task.backlog_start.turn.failed", fields: ["taskID": id.uuidString].merging(PlayhouseDiagnostics.errorFields(error)) { _, new in new })
                try? await tasks.markBacklogStartFailed(id, reason: error.localizedDescription)
            }
        }
        PlayhouseDiagnostics.record("task.backlog_start.started", fields: ["taskID": id.uuidString])
        return try tasks.get(id)
    }
}
