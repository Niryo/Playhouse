import Foundation

/// Turns a provider starts on its own in a task's conversation, with no send of Playhouse's:
/// Codex keeps working toward an active Goal by starting the thread's next turn as soon as one
/// ends. Such a turn is the task's running turn, exactly like a sent one: the task is In
/// Progress while it runs, takes progress reports and its stopping outcome, Stop interrupts it,
/// and its end settles the task's status from its own outcome, with the same recovery a sent
/// turn gets when it reported none. A turn that ended before such a turn started, but whose
/// end Playhouse handled only afterwards, no longer decides the status (`isSuperseded`).
///
/// Claude Code needs none of this: a Claude goal continues inside the turn Playhouse sent (its
/// `/goal` Stop hook keeps that turn open until the condition holds), and a response after the
/// turn's result reopens that same turn (`noteParentResponseStarted`). OpenCode has no goals.
extension ConversationManager {
    /// Per task, the thread and its count of provider-started turns when the turn now settling
    /// began (`TurnRecording.selfStartedTurnBaseline`), so the recovery after that turn stops as
    /// soon as the provider starts a turn of its own (`isSuperseded`).
    package static var settlingTurnBaselines: [UUID: (threadID: String, count: Int)] = [:]

    /// Whether the provider started a turn of its own on the task's thread after the turn that
    /// is settling began: that newer turn settles the task instead.
    package func isSuperseded(taskID: UUID, client: ConversationProviderClient) -> Bool {
        guard let baseline = Self.settlingTurnBaselines[taskID] else { return false }
        return client.selfStartedTurnCount(threadID: baseline.threadID) > baseline.count
    }

    /// Has the Codex client run every turn Codex starts on its own in this task's thread as the
    /// task's turn, and record what it writes. Installed wherever the thread is used for the
    /// task (a send, a Goal set or resume, a window reading it, a reattached turn), so it works
    /// with no window open. Each install replaces the thread's last one.
    package func followCodexSelfStartedTurns(taskID: UUID, threadID: String) {
        recordCodexContextlessTurns(taskID: taskID, threadID: threadID)
        clients.codex.contextlessTurnStartHandlers[threadID] = { [self] turnID, startCount in
            followCodexSelfStartedTurn(taskID: taskID, threadID: threadID, turnID: turnID, startCount: startCount)
        }
    }

    /// Runs in the provider event that started the turn, so it only checks the task and leaves
    /// the work to the background. Returns whether the task follows the turn; one it doesn't
    /// supersedes nothing.
    package func followCodexSelfStartedTurn(taskID: UUID, threadID: String, turnID: String, startCount: Int) -> Bool {
        // A chat has no board status, a task that moved to another provider no longer runs on
        // this thread, and an archived task stays Done: only a follow-up reopens it.
        guard let task = try? tasks.conversationSubject(taskID), !task.isStandaloneChat,
              task.conversationProvider == .codex, task.codexThreadID == threadID, task.status != .done else {
            return false
        }
        PlayhouseDiagnostics.record("conversation.self_started_turn.following", fields: [
            "taskID": taskID.uuidString,
            "threadID": threadID,
            "turnID": turnID,
            "taskStatus": task.status.rawValue,
        ])
        BridgeBackgroundWork.start { [self] in
            await runCodexSelfStartedTurn(taskID: taskID, threadID: threadID, turnID: turnID, startCount: startCount)
        }
        return true
    }

    private func runCodexSelfStartedTurn(taskID: UUID, threadID: String, turnID: String, startCount: Int) async {
        let codex = clients.codex
        let onUpdate: (ConversationUpdate) -> Void = { update in
            if Self.historyVisibleUpdateTypes.contains(update.type) { Self.bumpVisibleRevision(taskID) }
            ConversationTurnEvents.publish(taskID, update)
        }
        // At once, while the turn that ended may still be settling: that turn sees this one and
        // leaves the status alone, so the card goes on showing the agent at work.
        await resumeInProgress(taskID: taskID, threadID: threadID, turnID: turnID)
        var followed = false
        do {
            try await tasks.withConversationTurnReservation(taskID) {
                ConversationTurnEvents.begin(taskID)
                defer { ConversationTurnEvents.end(taskID) }
                defer { Self.bumpVisibleRevision(taskID) }
                // The turn before this one has let go of the task now, whatever it settled.
                await resumeInProgress(taskID: taskID, threadID: threadID, turnID: turnID)
                try tasks.prepareConversationTurnOutcome(taskID)
                try tasks.activateConversationTurnOutcome(taskID)
                defer { tasks.clearConversationTurnOutcome(taskID) }
                installStoppingOutcomeProbe(taskID: taskID, client: codex, threadID: threadID)
                lastReportedTurnOutcomeByTaskID.removeValue(forKey: taskID)
                let recording = TurnRecording()
                recording.selfStartedTurnBaseline = startCount
                var phase = "codex-self-started-turn"
                do {
                    try await codex.waitForTurn(CodexAppServerClient.turnKey(threadID: threadID, turnID: turnID))
                } catch is ContextlessTurnTakenOver {
                    // A send took the thread over; that send settles the task.
                    return
                } catch {
                    await settleFailedSelfStartedTurn(
                        taskID: taskID, threadID: threadID, turnID: turnID, startCount: startCount, error: error
                    )
                    return
                }
                followed = true
                try await settleFinishedTurn(
                    taskID: taskID, client: codex, threadID: threadID, recording: recording,
                    deferMissingOutcomeStatus: true, phase: &phase
                )
                try await driveUnsettledTurns(
                    taskID: taskID, isStandaloneChat: false, mode: .code, modelID: nil,
                    client: codex, onUpdate: onUpdate, onUserInput: { _ in }
                )
                lastReportedTurnOutcomeByTaskID.removeValue(forKey: taskID)
            }
        } catch {
            var fields = PlayhouseDiagnostics.errorFields(error)
            fields["taskID"] = taskID.uuidString
            fields["turnID"] = turnID
            PlayhouseDiagnostics.record("conversation.self_started_turn.failed", fields: fields)
        }
        _ = codex.takeContextlessTurnInterruption(threadID: threadID, turnID: turnID)
        PlayhouseDiagnostics.record("conversation.self_started_turn.settled", fields: [
            "taskID": taskID.uuidString,
            "turnID": turnID,
            "status": (try? tasks.conversationSubject(taskID).status.rawValue) ?? "unknown",
        ])
        // A window reloads the conversation from the store on the revision bump.
        onUpdate(ConversationUpdate(type: "completed", history: nil))
        if followed, !Self.dispatchingQueuedTaskIDs.contains(taskID) {
            await dispatchQueuedMessages(taskID: taskID, mode: .code, modelID: nil, onUpdate: onUpdate, onUserInput: { _ in })
        }
    }

    /// Puts the task back In Progress from wherever the previous turn's outcome left it, while
    /// the turn is still running and was not stopped.
    private func resumeInProgress(taskID: UUID, threadID: String, turnID: String) async {
        let codex = clients.codex
        guard codex.contextlessTurnIDs[threadID] == turnID,
              let status = try? tasks.conversationSubject(taskID).status,
              [.waitingResponse, .review, .blocked].contains(status) else { return }
        _ = try? await tasks.setLifecycleStatus(taskID, to: .inProgress)
        Self.bumpVisibleRevision(taskID)
    }

    /// A Stop (or the Goal's pause) leaves the task waiting for the user, as a stopped sent turn
    /// does; a failure blocks it with the provider's reason; a newer turn settles it instead.
    private func settleFailedSelfStartedTurn(taskID: UUID, threadID: String, turnID: String, startCount: Int, error: Error) async {
        _ = try? await tasks.finishConversationTurnOutcome(taskID)
        guard clients.codex.selfStartedTurnCount(threadID: threadID) <= startCount else { return }
        endOpenCompactions(taskID: taskID)
        let pendingQuestion = try? transcripts.readState(taskID).pendingUserInputRequest
        if clients.codex.takeContextlessTurnInterruption(threadID: threadID, turnID: turnID) {
            _ = try? await tasks.setLifecycleStatus(taskID, to: .waitingResponse)
        } else if let pendingQuestion {
            _ = try? await tasks.setLifecycleStatus(
                taskID, to: pendingQuestion.isBlocking ? .waitingResponse : .inProgress,
                message: pendingQuestion.isBlocking ? "Waiting for your saved question to be answered." : "A saved question is available for your response."
            )
        } else if let limit = error as? ProviderUsageLimitError {
            await blockForUsageLimit(taskID: taskID, provider: .codex, limit: limit)
        } else {
            _ = try? await tasks.setLifecycleStatus(taskID, to: .blocked, message: error.localizedDescription)
        }
    }
}
