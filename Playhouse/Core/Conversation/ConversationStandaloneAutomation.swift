import Foundation
import GRDBSQLite

extension ConversationManager {
    /// Names a one-time scheduled task that still has a placeholder title from its scheduled
    /// prompt, as its first send would, so it doesn't wait on the board untitled. The title is
    /// reserved before this returns; the name is generated in the background and falls back to
    /// the prompt's first words. Returns the reserved task, or nil when nothing needs a name.
    package func nameScheduledTask(_ taskID: UUID) async throws -> BoardTaskRecord? {
        let task = try tasks.taskModel(taskID)
        guard task.scheduleKind == .once, ["Untitled task", "Generating title…"].contains(task.title),
              let prompt = task.scheduledPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty,
              let reserved = try await tasks.renameIfTitleMatches(taskID, expectedTitle: task.title, title: "Generating title…")
        else { return nil }
        // A task with no repository yet still gets a name; the title turn needs no workspace.
        let roots = task.workspaceRootPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let workspace = try (try? ConversationWorkspaceContext(roots: roots)) ?? ConversationWorkspaceContext(roots: [])
        let titleClients = clients.helperClients(preferring: task.conversationProvider)
        // Registered work keeps the daemon alive after the request that scheduled it returns.
        BridgeBackgroundWork.start {
            // Best-effort like a send's title: the helper records failures and falls back.
            _ = try? await self.generateAndApplyTitle(taskID: taskID, prompt: prompt, workspace: workspace, clients: titleClients)
        }
        return reserved
    }

    /// Back from the composer (saveDraftAndGenerateTitle): an untitled task whose saved draft has
    /// text is named from it, as its first send would. The title is reserved as "Generating
    /// title…" before this returns and generated in the background, falling back to the draft's
    /// first words; a reserved title with no draft left to name it and no prompt waiting to send
    /// goes back to "Untitled task". Returns the task as it stands once the title is reserved.
    package func nameDraftedTask(_ taskID: UUID) async throws -> BoardTaskRecord {
        let task = try tasks.taskModel(taskID)
        let draft = task.hasUnsentDraft ? task.savedPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
        guard !draft.isEmpty else {
            if task.title == "Generating title…", task.pendingSubmittedPrompt == nil,
               let restored = try await tasks.renameIfTitleMatches(taskID, expectedTitle: "Generating title…", title: "Untitled task") {
                return restored
            }
            return try tasks.get(taskID)
        }
        guard ["Untitled task", "Generating title…"].contains(task.title),
              let reserved = try await tasks.renameIfTitleMatches(taskID, expectedTitle: task.title, title: "Generating title…")
        else { return try tasks.get(taskID) }
        let roots = task.workspaceRootPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let workspace = try (try? ConversationWorkspaceContext(roots: roots)) ?? ConversationWorkspaceContext(roots: [])
        let titleClients = clients.helperClients(preferring: task.conversationProvider)
        BridgeBackgroundWork.start {
            _ = try? await self.generateAndApplyTitle(taskID: taskID, prompt: draft, workspace: workspace, clients: titleClients)
        }
        return reserved
    }

    package func generateAndApplyTitle(
        taskID: UUID,
        prompt: String,
        workspace: ConversationWorkspaceContext,
        clients titleClients: [ConversationProviderClient]
    ) async throws -> String {
        let result = await ConversationTitleGenerator(clients: titleClients)
            .generateTitle(from: prompt, workspace: workspace, taskID: taskID)
        let generated = result?.title
        let fallback = prompt.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
        let resolvedTitle = generated.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        let titleSource = result?.provider.rawValue ?? "prompt-fallback"
        let latest: any ConversationSubject
        do {
            latest = try tasks.conversationSubject(taskID)
        } catch {
            var fields = PlayhouseDiagnostics.errorFields(error)
            fields["taskID"] = taskID.uuidString
            fields["titleSource"] = titleSource
            PlayhouseDiagnostics.record("task.title_apply.skipped", fields: fields.merging(["reason": "task_unavailable"]) { _, new in new })
            return fallback
        }
        guard latest.title == "Generating title…" else {
            PlayhouseDiagnostics.record("task.title_apply.skipped", fields: [
                "taskID": taskID.uuidString,
                "reason": "title_changed",
                "currentTitleState": PlayhouseTaskTitleDiagnostics.state(of: latest.title),
                "titleSource": titleSource
            ])
            return ["Generating title…", "Untitled task"].contains(latest.title)
                ? resolvedTitle
                : latest.title
        }
        do {
            guard try await tasks.renameIfTitleMatches(
                taskID,
                expectedTitle: "Generating title…",
                title: resolvedTitle
            ) != nil else {
                let currentTitle = (try? tasks.conversationSubject(taskID).title) ?? ""
                PlayhouseDiagnostics.record("task.title_apply.skipped", fields: [
                    "taskID": taskID.uuidString,
                    "reason": "title_changed",
                    "currentTitleState": PlayhouseTaskTitleDiagnostics.state(of: currentTitle),
                    "titleSource": titleSource
                ])
                return currentTitle
            }
            PlayhouseDiagnostics.record("task.title_apply.succeeded", fields: [
                "taskID": taskID.uuidString,
                "titleSource": titleSource,
                "fallbackWordCount": generated == nil ? String(fallback.split(whereSeparator: \.isWhitespace).count) : "0"
            ])
            return resolvedTitle
        } catch {
            var fields = PlayhouseDiagnostics.errorFields(error, redacting: [resolvedTitle, prompt])
            fields["taskID"] = taskID.uuidString
            fields["titleSource"] = titleSource
            PlayhouseDiagnostics.record("task.title_apply.failed", fields: fields)
            guard generated != nil else { throw error }

            // A generated title is optional; recover with the deterministic prompt
            // fallback before any auto-named worktree can be allocated.
            do {
                guard try await tasks.renameIfTitleMatches(
                    taskID,
                    expectedTitle: "Generating title…",
                    title: fallback
                ) != nil else {
                    let currentTitle = (try? tasks.conversationSubject(taskID).title) ?? ""
                    PlayhouseDiagnostics.record("task.title_apply.skipped", fields: [
                        "taskID": taskID.uuidString,
                        "reason": "title_changed",
                        "currentTitleState": PlayhouseTaskTitleDiagnostics.state(of: currentTitle),
                        "titleSource": "prompt-fallback"
                    ])
                    return currentTitle
                }
                PlayhouseDiagnostics.record("task.title_apply.succeeded", fields: [
                    "taskID": taskID.uuidString,
                    "titleSource": "prompt-fallback",
                    "fallbackWordCount": String(fallback.split(whereSeparator: \.isWhitespace).count)
                ])
                return fallback
            } catch {
                var recoveryFields = PlayhouseDiagnostics.errorFields(error, redacting: [fallback, prompt])
                recoveryFields["taskID"] = taskID.uuidString
                recoveryFields["titleSource"] = "prompt-fallback"
                recoveryFields["recoveryAttempt"] = "true"
                PlayhouseDiagnostics.record("task.title_apply.failed", fields: recoveryFields)
                throw error
            }
        }
    }

    package static let privateRecoveryPromptMarker = PrivatePromptPlaceholder.recoveryPromptMarker
    package static let privateOutcomeReminderMarker = PrivateOutcomeNudgeMarker.current
    package static let privateOutcomeReminderPlaceholder = PrivatePromptPlaceholder.outcomeReminder

    /// Sent once when a turn ended with no stopping outcome and no work left running: the
    /// agent either carries on in this turn or says why it stopped.
    package static func outcomeRecoveryPrompt() -> String {
        """
        \(privateOutcomeReminderMarker)

        Your previous turn ended without reporting a task outcome and with nothing left running, so Playhouse doesn't know where this task stands. Don't repeat or redo finished work. If work remains and you need nothing from the user, continue it now, in this turn, and report the outcome when you stop. Otherwise report the stopping outcome with the task outcome command: `completed` if everything is done, `waiting-response` if you need the user to answer or decide, `blocked --reason "<why>"` if you cannot continue. This is the only recovery prompt: if this turn also ends without a stopping outcome, Playhouse marks the task Blocked.
        """
    }

    /// Sent once the commands a turn left running have ended (or can no longer be waited
    /// for): their real results, so the agent can carry on from them.
    package static func backgroundWorkResultsPrompt(
        _ results: [ProviderBackgroundJobResult],
        stillRunning: [ProviderBackgroundJob],
        note: String?
    ) -> String {
        var lines: [String] = []
        for result in results {
            let command = String(result.job.command.prefix(300))
            if !result.isKnown {
                lines.append("- `\(command)`: no longer running, but Playhouse did not see its result. Check its output or rerun it before relying on it.")
                continue
            }
            let exit = result.exitCode.map { "exit code \($0)" } ?? "no exit code reported"
            lines.append("- `\(command)`: \(result.status ?? "ended"), \(exit).")
            let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty {
                lines.append("  Output (last part):")
                lines.append(contentsOf: String(output.suffix(2_000)).split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" })
            }
        }
        for job in stillRunning {
            lines.append("- `\(String(job.command.prefix(300)))`: still running. Playhouse stopped waiting for it.")
        }
        let closing = stillRunning.isEmpty && note == nil
            ? "Continue the work from these results in this turn: fix and rerun what failed, and keep awaiting any further command in this turn rather than ending it. Report a stopping outcome only when you stop."
            : "Decide in this turn what the work needs: keep awaiting a command you still need within this turn, or report a stopping outcome (`completed`, `waiting-response`, or `blocked --reason \"<why>\"`). If this turn also ends without a stopping outcome, Playhouse marks the task Blocked."
        return """
        \(privateOutcomeReminderMarker) background work results.

        Your previous turn ended without a stopping outcome while commands it started were still running, so Playhouse kept the task In Progress and waited for them outside the model.\(note.map { " " + $0 } ?? "")
        \(lines.joined(separator: "\n"))

        \(closing)
        """
    }

    /// Sent once when a standalone chat turn ended without its close-turn page signal. It is
    /// shown as an automatic message, and its turn is never filed into a chat page.
    package static func chatPageCloseTurnNudgePrompt(chatID: UUID) -> String {
        """
        \(privateOutcomeReminderMarker)

        Your previous reply didn't run `chat page close-turn \(chatID.uuidString)`, so Playhouse couldn't file it under a chat page. Run it now for that reply, with `--continues true` unless that reply started a new, unrelated topic (then `--continues false --new-title "<short title>"`). Don't repeat or redo the previous reply; after the command, say at most one short line. This is the only reminder for that reply.
        """
    }

    /// Probes a task's pull requests in Review and, when they're red (failing
    /// checks, conflicts, or unresolved review threads), sends the task's provider
    /// a visible fix turn through the normal send path; with `merge`, merges them
    /// once they're green. The `pull-request-mode` plugin runs a pass for its Green
    /// and Merge tasks. The loop stops on green, on merge, when the model reports
    /// `waiting-response`, or when `claimPullRequestAutopilotFix` finds nothing
    /// changed since the last attempt; `resetAttempts` starts a fresh set of fix
    /// attempts, as choosing the mode again does.
    package func runPullRequestAutopilot(
        taskID: UUID,
        merge: Bool,
        resetAttempts: Bool = false,
        confirm: @MainActor (_ action: String) async -> Bool = { _ in true },
        onStatus: @escaping ([PullRequestReviewState]) -> Void = { _ in }
    ) async throws -> PullRequestAutopilotOutcome {
        // A pull request opened outside Playhouse, or a worktree on another branch, is
        // recorded before the autopilot looks for linked pull requests. A turn holding the
        // task skips it: that pass is skipped below, and detecting first would outlast the
        // turn and hide that it was. Detection is best-effort; the pass goes on without it.
        if try tasks.taskModel(taskID).status == .review, try !tasks.hasConversationTurnReservation(taskID) {
            do {
                try await tasks.detectPullRequests(taskID)
            } catch {
                PlayhouseDiagnostics.record("task.pr.detect.failed", fields: ["taskID": taskID.uuidString, "error": "\(error)"])
            }
        }
        let task = try tasks.taskModel(taskID)
        func outcome(_ action: String, _ states: [PullRequestReviewState] = [], reason: String? = nil) throws -> PullRequestAutopilotOutcome {
            PullRequestAutopilotOutcome(action: action, states: states, taskStatus: try tasks.taskModel(taskID).status.rawValue, reason: reason)
        }
        guard task.status == .review else { return try outcome("inactive", reason: "Autopilot acts only on tasks in Review.") }
        guard task.repositoryWorktrees.contains(where: { !$0.isPending && $0.pullRequestNumber != nil && !$0.isPullRequestClosed })
                || task.linkedPullRequests.contains(where: { !$0.isPullRequestClosed }) else {
            var result = try outcome("inactive", reason: "This task has no linked pull request yet.")
            result.noPullRequest = true
            return result
        }
        guard Self.autopilotRunningTaskIDs.insert(taskID).inserted else {
            return try outcome("inactive", reason: "Autopilot is already handling this task.")
        }
        defer { Self.autopilotRunningTaskIDs.remove(taskID) }
        if resetAttempts { try await tasks.resetPullRequestAutopilotAttempts(taskID) }
        guard try !tasks.hasConversationTurnReservation(taskID) else {
            return try outcome("inactive", reason: "A conversation turn is running for this task.")
        }
        var states = try await tasks.reviewPullRequests(task, includeReviewThreads: true)
        onStatus(states)
        switch BoardTaskManager.assessPullRequestAutopilot(states) {
        case .merged:
            return try outcome("merged", states)
        case .green:
            try await tasks.resetPullRequestAutopilotAttempts(taskID)
            guard merge else { return try outcome("green", states) }
            // A head with no checks yet is still pending inside the registration grace,
            // so `.none` here is a repository without CI: it merges on mergeability alone.
            // GitHub may still be computing mergeability; merge once it says MERGEABLE.
            guard states.filter({ !$0.merged }).allSatisfy({ $0.mergeable == "MERGEABLE" }) else {
                return try outcome("pending", states)
            }
            guard await confirm("merge") else {
                return try outcome("inactive", states, reason: "Merge is no longer wanted for this task.")
            }
            if states.contains(where: { $0.linkOnly == true && !$0.merged }) {
                if let reason = try await checkOutLinkOnlyPullRequests(taskID) { return try outcome("stalled", states, reason: reason) }
                states = try await tasks.reviewPullRequests(try tasks.taskModel(taskID), includeReviewThreads: true)
                guard BoardTaskManager.assessPullRequestAutopilot(states) == .green else { return try outcome("pending", states) }
            }
            switch try await tasks.mergeGreenPullRequests(taskID, states: states) {
            case .skipped:
                return try outcome("inactive", states, reason: "The task left Review or a turn started.")
            case .refused(let reason):
                return try outcome("stalled", states, reason: reason)
            case .merged(let numbers):
                let refreshed = try await tasks.reviewPullRequests(try tasks.taskModel(taskID), includeReviewThreads: true)
                var result = try outcome(refreshed.contains(where: { !$0.merged }) ? "pending" : "merged", refreshed)
                if !numbers.isEmpty { result.mergedPullRequests = numbers }
                return result
            }
        case .pending:
            return try outcome("pending", states)
        case .needsFix:
            let current = try tasks.taskModel(taskID)
            guard current.status == .review else {
                return try outcome("inactive", states, reason: "The task left Review.")
            }
            guard await confirm("fix") else {
                return try outcome("inactive", states, reason: "Fixing is no longer wanted for this task.")
            }
            // A red pull request linked by URL alone gets a worktree to push from first;
            // a green one stays linked by URL.
            let red = Set(states.filter { $0.linkOnly == true && !$0.merged && ($0.health == .red || ($0.unresolvedReviewThreads ?? 0) > 0) }.compactMap(\.url))
            if !red.isEmpty {
                if let reason = try await checkOutLinkOnlyPullRequests(taskID, urls: red) { return try outcome("stalled", states, reason: reason) }
                states = try await tasks.reviewPullRequests(try tasks.taskModel(taskID), includeReviewThreads: true)
                onStatus(states)
            }
            let signature = BoardTaskManager.pullRequestAutopilotSignature(states)
            switch try await tasks.claimPullRequestAutopilotFix(taskID, signature: signature) {
            case .stalled(let reason):
                return try outcome("stalled", states, reason: reason)
            case .fix:
                PlayhouseDiagnostics.record("task.pr.autopilot.fix.started", fields: [
                    "taskID": taskID.uuidString, "provider": current.conversationProvider.rawValue
                ])
                var turnStarted = false
                do {
                    _ = try await send(
                        taskID: taskID,
                        text: SystemPrompts.pullRequestAutopilot(states),
                        onTurnStarting: { turnStarted = true },
                        historyMessageLimit: 1
                    )
                } catch {
                    if !turnStarted { try? await tasks.releasePullRequestAutopilotFix(taskID, signature: signature) }
                    throw error
                }
                return try outcome("fixed", states)
            }
        }
    }

    /// Checks out every open pull request the task links by URL alone, so a fix or merge
    /// can change it: its repository is found or cloned under the repository suggestions
    /// folder and a worktree checks out its head branch. Nil when that worked; otherwise
    /// the reason, recorded on the pull request, and the task moves to Waiting Response with it.
    private func checkOutLinkOnlyPullRequests(_ taskID: UUID, urls: Set<String>? = nil) async throws -> String? {
        do {
            try await tasks.checkOutLinkedPullRequests(taskID, settings: settingsManager, urls: urls)
            return nil
        } catch {
            let reason = (error as? BridgeCommandError)?.message ?? error.localizedDescription
            _ = try await tasks.setLifecycleStatus(taskID, to: .waitingResponse, message: reason)
            PlayhouseDiagnostics.record("task.pr.autopilot.stalled", fields: ["taskID": taskID.uuidString, "reason": "link-only-checkout"])
            return reason
        }
    }

    package static var autopilotRunningTaskIDs = Set<UUID>()

    package static let pullRequestAutopilotPromptMarker = PlayhouseSentMessage.pullRequestAutopilotMarker

    /// A status nudge, and the agent's reply to it, only mean something in the session they were sent to,
    /// so neither is replayed to another provider or into a fresh session. A message the user steered
    /// into a nudge turn is theirs and stays. A notice the provider's runtime added inside a turn is
    /// dropped the same way, while the rest of its turn stays.
    package static func withoutNudgeTurns(_ messages: [ConversationMessage]) -> [ConversationMessage] {
        let nudgeTurnIDs = Set(messages.filter { $0.role == .user && PrivateOutcomeNudgeMarker.matches($0.text) }.compactMap(\.turnID))
        return messages.filter { message in
            if message.role == .user, ProviderAutomaticNotice.matches(message.text) { return false }
            guard let turnID = message.turnID, nudgeTurnIDs.contains(turnID) else { return true }
            return message.role == .user && !PrivateOutcomeNudgeMarker.matches(message.text)
        }
    }

    /// Only transcripts written before nudges were shown still hold a nudge as the hidden-prompt
    /// placeholder; those turns stay hidden. A nudge sent today is stored and shown as sent.
    /// History's composition and the conversation timeline both hide these turns with this check.
    package nonisolated static func isPrivateOutcomeReminderPrompt(_ text: String) -> Bool {
        text.contains(PrivatePromptPlaceholder.outcomeReminder)
    }

    /// An OpenCode model ID names its model provider too (`anthropic/claude-sonnet-4-5`), and a
    /// local model can carry a tag (`ollama/qwen3:8b`), so `/` and `:` are allowed with the rest.
    package static func isValidModelID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 100 && value.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/:").contains($0)
        }
    }

    package static let invalidModelIDMessage = "Model ID must contain only letters, numbers, periods, underscores, hyphens, slashes, or colons."


    package static func isValidImageDataURL(_ value: String) -> Bool {
        guard let separator = value.firstIndex(of: ",") else { return false }
        let mime = String(value[..<separator])
        guard let data = Data(base64Encoded: String(value[value.index(after: separator)...])), data.count <= 10_000_000 else { return false }
        let bytes = [UInt8](data.prefix(12))
        if mime == "data:image/png;base64" {
            return bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        }
        if mime == "data:image/jpeg;base64" {
            return bytes.starts(with: [255, 216, 255])
        }
        return false
    }
}
