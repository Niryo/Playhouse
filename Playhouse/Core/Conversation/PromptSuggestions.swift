import Foundation

/// The next prompt Playhouse suggests after a turn, shown as a chip above the composer that
/// sends it in one click.
package struct PromptSuggestion: Codable, Equatable, Sendable {
    /// Where the suggestion came from, in the order Playhouse prefers them.
    package enum Source: String, Codable, Sendable {
        /// The provider's own prediction (Claude Code's `prompt_suggestion` event).
        case native
        /// A legacy tag in the final answer.
        case inline
        /// Playhouse's minimal one-shot call on the provider's cheapest model.
        case generated
    }

    package let text: String
    package let source: Source
    /// The local turn whose answer the suggestion follows.
    package let turnID: String?
    package let createdAt: Date

    package init(text: String, source: Source, turnID: String?, createdAt: Date = .now) {
        self.text = text
        self.source = source
        self.turnID = turnID
        self.createdAt = createdAt
    }
}

/// How a provider produces a suggestion of its own. The fallback call covers every provider
/// that has a capability; an unsupported one gets no suggestion at all.
package enum PromptSuggestionCapability: Equatable {
    case native
    case unsupported
}

/// Every decision about next-prompt suggestions, for every provider. Provider code only
/// reports what it saw (a native event, an answer's text); what to ask for, which source
/// wins, and whether to fall back to a generated suggestion is decided here.
package enum PromptSuggestions {
    /// The only per-provider switch. OpenCode routes to many different models, so it is left
    /// out for now rather than given a rule or a fallback that suits some of them.
    package static func capability(for provider: ConversationProvider) -> PromptSuggestionCapability {
        switch provider {
        case .claude, .codex: .native
        case .opencode: .unsupported
        }
    }

    /// Whether the user wants suggestions at all (Settings, `settings set-prompt-suggestions`).
    package static func isEnabled(_ defaults: UserDefaults = WorkspaceSettings.preferencesStore) -> Bool {
        WorkspaceSettings.promptSuggestionsEnabled(in: defaults)
    }

    // MARK: - What a turn is launched with

    package static let openTag = "<next-prompt>"
    package static let closeTag = "</next-prompt>"

    /// Whether a turn's launch asks its provider for native suggestions. Set on the turn's own
    /// workspace, so helper turns, side chats and plugin runs never ask for one.
    @MainActor
    package static func requestsNative(provider: ConversationProvider, task: any ConversationSubject, enabled: Bool = isEnabled()) -> Bool {
        enabled && capability(for: provider) == .native && appliesTo(task)
    }

    /// The flags Claude Code is launched with for a workspace.
    package static func claudeLaunchFlags(_ workspace: ConversationWorkspaceContext) -> [String] {
        workspace.requestsPromptSuggestions ? ["--prompt-suggestions"] : []
    }

    /// Task and standalone chat conversations get suggestions; plugin editors and parallel
    /// chat bubbles don't.
    @MainActor
    package static func appliesTo(_ task: any ConversationSubject) -> Bool {
        task.authoringPluginID == nil && !task.isParallelChatBubble
    }

    // MARK: - Inline tags

    /// Removes a trailing `<next-prompt>` tag from an answer. An unclosed tag at the very end
    /// (a turn that stopped mid-line) is removed too, without a suggestion.
    package static func extractInline(from text: String) -> (visible: String, suggestion: String?) {
        guard let open = text.range(of: openTag, options: .backwards) else { return (text, nil) }
        let after = text[open.upperBound...]
        let visible = String(text[..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let close = after.range(of: closeTag) else {
            // Only an unclosed tag that ends the answer is ours; anywhere else it is quoted text.
            return after.contains("\n\n") ? (text, nil) : (visible, nil)
        }
        guard after[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (text, nil) }
        return (visible, normalized(String(after[..<close.lowerBound])))
    }

    package static func visibleText(_ text: String) -> String { extractInline(from: text).visible }

    /// Whether editing a suggestion would replace text the user wrote, so it must be confirmed
    /// first (the window's dialog, the CLI's `--replace-draft`). A blank draft, or one that is
    /// already the suggestion, is replaced freely.
    package static func editReplacesDraft(_ draft: String, with suggestion: String) -> Bool {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !typed.isEmpty && typed != suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A suggestion as shown: one trimmed line, or nil when the model declined.
    package static func normalized(_ raw: String) -> String? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
            .components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !line.isEmpty, line.uppercased() != "NONE", line.count <= 300 else { return nil }
        return line
    }

    /// Holds back streamed text that may be the start of the tag, so the tag never flashes in
    /// the live answer; the final answer replaces the streamed text either way.
    package final class DeltaFilter {
        private var pending = ""
        private var suppressed = false

        package init() {}

        /// A message was recorded: the next one streams from its start again.
        package func reset() {
            pending = ""
            suppressed = false
        }

        package func filter(_ delta: String) -> String {
            guard !suppressed else { return "" }
            let text = pending + delta
            pending = ""
            if let open = text.range(of: PromptSuggestions.openTag) {
                suppressed = true
                return String(text[..<open.lowerBound]).trimmingTrailingWhitespace
            }
            // Keep back a suffix that could still grow into the tag, and the blank space before
            // it, which belongs to the tag's line when one follows.
            let tag = PromptSuggestions.openTag
            var visible = text
            for length in stride(from: min(tag.count - 1, text.count), to: 0, by: -1) where tag.hasPrefix(String(text.suffix(length))) {
                pending = String(text.suffix(length))
                visible = String(text.dropLast(length))
                break
            }
            let kept = visible.trimmingTrailingWhitespace
            pending = String(visible.dropFirst(kept.count)) + pending
            return kept
        }
    }

    // MARK: - What a turn reported

    @MainActor
    static var resolving: [UUID: Int] = [:]

    /// Native suggestions by provider conversation, as the provider reported them. Claude Code
    /// reports one shortly after its turn's result, so it can arrive after the turn ended.
    @MainActor
    private static var native: [String: (text: String, launchedAt: Date)] = [:]
    @MainActor
    static func markWaitingReply(_ taskID: UUID, turnID: String) {
        waitingReplyTurns[taskID.uuidString] = turnID
    }

    /// The inline suggestion of each task's latest final answer.
    @MainActor
    private static var inline: [UUID: String] = [:]
    /// Each task's latest visible final answer and its local turn, which the fallback call
    /// reads: a reminder turn after it may answer with nothing to show.
    @MainActor
    private static var answers: [UUID: (turnID: String, text: String)] = [:]
    /// Only a completed answer followed by a command wait can offer a reply during an active send.
    @MainActor
    private(set) static var waitingReplyTurns: [String: String] = [:]

    /// Raised whenever a task's suggestion becomes stale (a turn starts, the user dismisses it),
    /// so a resolution still running for an older turn drops its result.
    @MainActor
    private static var generations: [UUID: Int] = [:]
    @MainActor
    private static var turnStarts: [UUID: Date] = [:]

    @MainActor
    package static func reportNative(threadID: String, launchedAt: Date, text: String) {
        guard let suggestion = normalized(text),
              (native[threadID]?.launchedAt ?? .distantPast) < launchedAt else { return }
        native[threadID] = (suggestion, launchedAt)
        PlayhouseDiagnostics.record("prompt_suggestion.native_received", fields: ["threadID": threadID])
    }

    @MainActor
    /// The latest tagged answer of the turn counts: a reminder turn's short reply after it,
    /// with no tag, leaves it in place. A starting turn clears it (`invalidate`).
    package static func noteInline(taskID: UUID, suggestion: String?) {
        guard let suggestion else { return }
        inline[taskID] = suggestion
    }

    @MainActor
    package static func noteAnswer(taskID: UUID, turnID: String, text: String) {
        guard !text.isEmpty else { return }
        answers[taskID] = (turnID, text)
    }

    @MainActor
    static func takeAnswer(_ taskID: UUID) -> (turnID: String, text: String)? { answers.removeValue(forKey: taskID) }

    @MainActor
    package static func generation(_ taskID: UUID) -> Int { generations[taskID, default: 0] }

    /// A turn starts, or the suggestion was used or dismissed: what was suggested no longer
    /// follows the conversation.
    @MainActor
    package static func invalidate(_ taskID: UUID, turnStarting: Bool) {
        resolving[taskID] = nil
        waitingReplyTurns[taskID.uuidString] = nil
        generations[taskID, default: 0] += 1
        inline[taskID] = nil
        answers[taskID] = nil
        if turnStarting { turnStarts[taskID] = .now }
    }

    @MainActor
    static func takeInline(_ taskID: UUID) -> String? { inline.removeValue(forKey: taskID) }

    /// The native suggestion for `threadID` reported since its turn began, waiting up to
    /// `timeout` for one that hasn't arrived yet.
    @MainActor
    static func nativeSuggestion(threadID: String, taskID: UUID, timeout: Duration) async -> String? {
        let current = generation(taskID)
        let found = await waitForNative(threadID: threadID, since: turnStarts[taskID] ?? .distantPast, timeout: timeout)
        guard current == generation(taskID) else { return nil }
        // Taken once resolved, so the mailbox holds only suggestions still to be read.
        native[threadID] = nil
        turnStarts[taskID] = nil
        return found
    }

    /// The native suggestion for `threadID` reported since `since`, waiting up to `timeout`.
    @MainActor
    package static func waitForNative(threadID: String, since: Date, timeout: Duration) async -> String? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let found = native[threadID], found.launchedAt >= since { return found.text }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - The fallback call

    /// How long a native provider's turn may take to report its own suggestion before
    /// Playhouse generates one. Claude Code reports it about a second after the result.
    package static let nativeWait: Duration = .seconds(5)

    /// The largest part of the answer the fallback call sees, from its end.
    package static let maximumInputLength = 4_000

    /// What the fallback call sends: Playhouse's prompt as the whole system prompt, and the
    /// last answer as the only input. Nothing else of the conversation, and no built-in
    /// prompt, skills, rules, MCP servers or tools.
    package static func fallbackRequest(lastAnswer: String) -> (systemPrompt: String, input: String) {
        (SystemPrompts.text(.promptSuggestion), "The assistant's last message:\n\n" + String(lastAnswer.suffix(maximumInputLength)))
    }

    /// An empty folder the fallback call runs in, so no provider finds project instructions.
    package static func emptyWorkingDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("playhouse-prompt-suggestion", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension ConversationManager {
    /// The suggestion shown for a task, nil when there is none or suggestions are off.
    package func promptSuggestion(taskID: UUID) throws -> PromptSuggestion? {
        guard settingsManager.promptSuggestionsEnabled else { return nil }
        return try transcripts.promptSuggestion(taskID)
    }

    /// The same read off the main actor, for a window.
    package func promptSuggestionInBackground(taskID: UUID) async -> PromptSuggestion? {
        guard settingsManager.promptSuggestionsEnabled,
              let directory = try? transcripts.databaseURL.deletingLastPathComponent() else { return nil }
        return try? await PlayhouseBackgroundOperation.run {
            try ConversationTranscriptStore.open(directory: directory).promptSuggestion(taskID)
        }
    }

    /// Clears a task's suggestion: a turn is starting (`turnStarting`), or the user dismissed it.
    package func clearPromptSuggestion(taskID: UUID, turnStarting: Bool, dismissed: Bool = false) {
        PromptSuggestions.invalidate(taskID, turnStarting: turnStarting)
        let hadSuggestion = (try? transcripts.mutate(taskID, turns: .none) { transcript -> Bool in
            if turnStarting { transcript.promptSuggestionDismissed = nil }
            if dismissed { transcript.promptSuggestionDismissed = true }
            defer { transcript.promptSuggestion = nil }
            return transcript.promptSuggestion != nil
        }) ?? false
        if hadSuggestion {
            Self.bumpVisibleRevision(taskID)
            ConversationTurnEvents.publish(taskID, ConversationUpdate(type: "prompt_suggestion"))
        }
    }

    /// Sends the task's suggestion as the user's next message.
    package func sendPromptSuggestion(
        taskID: UUID, expectedWaitTurnID: String? = nil,
        onUpdate: @escaping (ConversationUpdate) -> Void = { _ in }
    ) async throws -> ConversationHistory {
        _ = try tasks.conversationSubject(taskID)
        let waitingTurn = PromptSuggestions.waitingReplyTurns[taskID.uuidString]
        if let expectedWaitTurnID, expectedWaitTurnID != waitingTurn {
            throw BridgeCommandError(code: "no_suggestion", message: "That suggested reply has expired.")
        }
        guard let suggestion = try promptSuggestion(taskID: taskID) else {
            throw BridgeCommandError(code: "no_suggestion", message: "The task has no suggested next prompt.")
        }
        if let waitingTurn, waitingTurn == suggestion.turnID {
            _ = try queueMessage(taskID: taskID, text: suggestion.text)
            clearPromptSuggestion(taskID: taskID, turnStarting: false)
            return try await history(taskID: taskID)
        }
        guard !ConversationTurnEvents.isActive(taskID) else {
            throw BridgeCommandError(code: "turn_active", message: "The task's agent is still working.")
        }
        return try await send(taskID: taskID, text: suggestion.text, onUpdate: onUpdate)
    }

    /// Puts the task's suggestion in the composer draft so the user can change it before sending
    /// it themselves. A draft that already holds text is replaced only with `replacingDraft`
    /// (the window asks first); its images stay. The suggestion itself stays until the next send.
    package func editPromptSuggestion(taskID: UUID, replacingDraft: Bool) async throws -> BoardTaskRecord {
        let task = try tasks.conversationSubject(taskID)
        guard let suggestion = try promptSuggestion(taskID: taskID) else {
            throw BridgeCommandError(code: "no_suggestion", message: "The task has no suggested next prompt.")
        }
        let draft = task.hasUnsentDraft ? task.savedPrompt ?? "" : ""
        if !replacingDraft, PromptSuggestions.editReplacesDraft(draft, with: suggestion.text) {
            throw BridgeCommandError(
                code: "draft_exists",
                message: "The composer already holds a draft. Pass --replace-draft to replace it with the suggestion."
            )
        }
        return try await tasks.saveDraft(
            taskID, prompt: suggestion.text, imageDataURLs: task.hasUnsentDraft ? task.draftImageDataURLs : []
        )
    }

    /// Reopening an older answer cannot replay the provider event. Use the same minimal fallback.
    package func recoverPromptSuggestion(taskID: UUID) async throws -> Bool {
        let task = try tasks.conversationSubject(taskID)
        let generation = PromptSuggestions.generation(taskID)
        guard task.status == .waitingResponse, settingsManager.promptSuggestionsEnabled,
              PromptSuggestions.appliesTo(task), let threadID = task.activeConversationID,
              PromptSuggestions.capability(for: task.conversationProvider) != .unsupported,
              !ConversationTurnEvents.isActive(taskID), PromptSuggestions.resolving[taskID] == nil else { return false }
        let provider = task.conversationProvider
        let directory = try transcripts.databaseURL.deletingLastPathComponent()
        let answer: (String, String)? = try await PlayhouseBackgroundOperation.run {
            let store = try ConversationTranscriptStore.open(directory: directory)
            let state = try store.readState(taskID)
            guard state.promptSuggestion == nil, state.promptSuggestionDismissed != true,
                  state.pendingUserInputRequest == nil else { return nil }
            guard let segment = state.segments.last, segment.provider == provider else { return nil }
            return try store.latestReplyAnswer(taskID, segmentID: segment.id)
        }
        guard let answer, generation == PromptSuggestions.generation(taskID),
              task.activeConversationID == threadID, task.conversationProvider == provider, task.status == .waitingResponse,
              !ConversationTurnEvents.isActive(taskID), PromptSuggestions.resolving[taskID] == nil,
              try promptSuggestion(taskID: taskID) == nil else { return false }
        resolvePromptSuggestion(taskID: taskID, recoveredAnswer: answer)
        return PromptSuggestions.resolving[taskID] == generation
    }

    /// Resolves the suggestion that follows a task's finished turn, in the background: the
    /// provider's own, else the inline tag, else Playhouse's minimal fallback call. A turn that
    /// starts meanwhile makes the result stale, and it is dropped.
    package func resolvePromptSuggestion(taskID: UUID, completedClient: ConversationProviderClient? = nil, duringWait: Bool = false, recoveredAnswer: (String, String)? = nil) {
        let generation = PromptSuggestions.generation(taskID)
        let inline = PromptSuggestions.takeInline(taskID)
        let notedAnswer = recoveredAnswer ?? PromptSuggestions.takeAnswer(taskID)
        guard settingsManager.promptSuggestionsEnabled,
              let task = try? tasks.conversationSubject(taskID),
              PromptSuggestions.appliesTo(task) else { return }
        let provider = task.conversationProvider
        let capability = PromptSuggestions.capability(for: provider)
        guard capability != .unsupported, let threadID = task.activeConversationID else { return }
        let client = completedClient ?? client(for: task)
        guard !client.wasLastTurnInterrupted(threadID: threadID),
              (try? transcripts.readState(taskID).pendingUserInputRequest) == nil,
              let (turnID, answer) = notedAnswer ?? (duringWait ? nil : latestAnswer(taskID: taskID)) else { return }
        let helper = clients.client(for: provider)
        let nativeWait = PromptSuggestions.nativeWait
        // The fallback call runs with this request's environment and diagnostics routing.
        let requestContext = PlayhouseRequestContext.capture()
        PromptSuggestions.resolving[taskID] = generation
        Task { @MainActor in await requestContext.run {
            defer {
                if PromptSuggestions.resolving[taskID] == generation { PromptSuggestions.resolving[taskID] = nil }
            }
            var resolved: PromptSuggestion?
            guard PromptSuggestions.generation(taskID) == generation, settingsManager.promptSuggestionsEnabled else { return }
            let native: String?
            if recoveredAnswer != nil {
                native = nil
            } else if let codex = client as? CodexAppServerClient {
                native = await codex.predictNextPrompt(threadID: threadID, timeout: nativeWait)
            } else {
                native = await PromptSuggestions.nativeSuggestion(threadID: threadID, taskID: taskID, timeout: nativeWait)
            }
            if let native {
                resolved = PromptSuggestion(text: native, source: .native, turnID: turnID)
            } else if let inline {
                resolved = PromptSuggestion(text: inline, source: .inline, turnID: turnID)
            }
            guard PromptSuggestions.generation(taskID) == generation, settingsManager.promptSuggestionsEnabled else { return }
            if resolved == nil {
                resolved = await generatePromptSuggestion(taskID: taskID, provider: provider, helper: helper, answer: answer, turnID: turnID)
            }
            guard recoveredAnswer == nil || task.status == .waitingResponse else { return }
            guard let resolved, PromptSuggestions.generation(taskID) == generation,
                  task.activeConversationID == threadID, task.conversationProvider == provider,
                  duringWait || !ConversationTurnEvents.isActive(taskID), settingsManager.promptSuggestionsEnabled else { return }
            if duringWait && (isSuperseded(taskID: taskID, client: client) || userTookOverConversation(taskID: taskID, client: client)) { return }
            do {
                try transcripts.mutate(taskID, turns: .none) { $0.promptSuggestion = resolved }
            } catch {
                return
            }
            if duringWait { PromptSuggestions.markWaitingReply(taskID, turnID: turnID) }
            PlayhouseDiagnostics.record("prompt_suggestion.stored", fields: [
                "taskID": taskID.uuidString, "provider": provider.rawValue, "source": resolved.source.rawValue
            ])
            Self.bumpVisibleRevision(taskID)
            ConversationTurnEvents.publish(taskID, ConversationUpdate(type: "prompt_suggestion", text: resolved.text))
        } }
    }

    /// The latest turn's last answer, for a turn this daemon didn't record (it reattached it).
    private func latestAnswer(taskID: UUID) -> (turnID: String, text: String)? {
        guard let transcript = try? transcripts.read(taskID, turns: .latest.with(activities: .none), includeImages: false),
              let turn = transcript.turns.last,
              let answer = turn.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty }) else { return nil }
        return (turn.id, answer.text)
    }

    private func generatePromptSuggestion(
        taskID: UUID, provider: ConversationProvider, helper: ConversationProviderClient, answer: String, turnID: String
    ) async -> PromptSuggestion? {
        let request = PromptSuggestions.fallbackRequest(lastAnswer: answer)
        do {
            let reply = try await helper.runMinimalPrompt(
                systemPrompt: request.systemPrompt, input: request.input, modelID: provider.titleModelID
            )
            guard let text = PromptSuggestions.normalized(reply) else { return nil }
            return PromptSuggestion(text: text, source: .generated, turnID: turnID)
        } catch {
            var fields = PlayhouseDiagnostics.errorFields(error, redacting: [answer])
            fields["taskID"] = taskID.uuidString
            fields["provider"] = provider.rawValue
            PlayhouseDiagnostics.record("prompt_suggestion.fallback_failed", fields: fields)
            return nil
        }
    }
}

private extension String {
    var trimmingTrailingWhitespace: String {
        var end = endIndex
        while end > startIndex, self[index(before: end)].isWhitespace { end = index(before: end) }
        return String(self[..<end])
    }
}
