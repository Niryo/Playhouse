import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

extension TaskConversationView {
    /// The newest page of history, as `loadConversation` reads it.
    package func readLatestHistoryPage() async throws -> ConversationHistory {
        try await conversationManager.history(
            taskID: task.id,
            messageLimit: Self.historyPageSize,
            onActionRequest: { actionNotice = approvalNotice }
        )
    }

    /// Opening a task: the newest page of history and the task as the daemon reconciled
    /// its status for the read, in one request.
    package func readHistoryOnOpen() async throws -> (history: ConversationHistory, reconciled: BoardTaskRecord?) {
        try await conversationManager.historyOnOpen(
            taskID: task.id,
            messageLimit: Self.historyPageSize,
            onActionRequest: { actionNotice = approvalNotice }
        )
    }

    /// Applies the newest page of history, read here or by a `pendingRead` already in flight.
    /// The record a `pendingRead` returns, just reconciled by the daemon, decides the draft
    /// and pending prompt in place of the task model, which picks up that write asynchronously.
    package func loadConversation(
        pendingRead: Task<(history: ConversationHistory, reconciled: BoardTaskRecord?), Error>? = nil
    ) async {
        isLoadingHistory = true
        oldestRenderedMessageID = nil
        renderedWindowEndID = nil
        chatPageJumpCount += 1
        errorMessage = nil
        let draftAtLoadStart = draft
        var appliedHistory = false
        // The turn the page is read during, taken before the read: a `pendingRead` is issued
        // just before this call, with no suspension in between, and otherwise it is read below.
        let turnThreadAtRead = providerTurnIsActive ? task.activeConversationID : nil
        let revisionAtRead = conversationRuntime.snapshot.conversationRevisions[task.id.uuidString]
        // A turn this window didn't send streams once the loaded history is in place. A page
        // read while that same turn already ran, and applied before it changed, already shows
        // its prompt, so the watch doesn't read it again. A turn that starts, progresses or
        // ends while the page loads raises the revision or changes the thread, and is re-read.
        defer {
            let pageShowsFollowedTurn = appliedHistory && turnThreadAtRead != nil
                && turnThreadAtRead == task.activeConversationID
                && revisionAtRead == conversationRuntime.snapshot.conversationRevisions[task.id.uuidString]
            watchRunningTurnIfNeeded(historyIsCurrent: pageShowsFollowedTurn)
        }
        defer {
            isLoadingHistory = false
            hasLoadedConversation = true
            // Once the conversation is shown.
            refreshPromptSuggestion(recover: true)
        }

        openingGoalRead?.cancel()

        do {
            // Standalone chat rotates one session per page, so the transcript asks for the
            // earlier pages to be restored from the local archive alongside the live session.
            // Only the newest page is read; older pages load as the reader scrolls up.
            let (history, reconciled) = if let pendingRead {
                try await pendingRead.value
            } else {
                (try await readLatestHistoryPage(), BoardTaskRecord?.none)
            }
            // From here until the window is resolved nothing awaits, so no frame renders the
            // messages before the rows the transcript shows of them are settled.
            // Buffered text arrived before this history, so it applies first, as it would have unbuffered.
            flushStreamedTextDeltas()
            let pendingBubble = messages.last { $0.id == submittedPromptBubbleID }
            messages = history.messages
            appliedHistory = true
            earlierStoredMessageCount = history.earlierMessageCount ?? 0
            historyGap = nil
            let savedUserInputRequest = history.pendingUserInputRequest?.threadID == task.activeConversationID
                ? history.pendingUserInputRequest
                : nil
            let currentProviderRequest = providerPendingUserInputRequest
            let liveUserInputRequest = currentProviderRequest?.threadID == task.activeConversationID
                && !answeredUserInputRequestIDs.contains(currentProviderRequest?.id ?? "")
                ? currentProviderRequest
                : nil
            // A history read can finish after the provider has raised a question
            // but before that request has been persisted. Keep the live request
            // visible instead of letting that older snapshot clear it.
            userInputRequest = savedUserInputRequest ?? liveUserInputRequest
            restoreAnnotations(from: history.messages, keepingPending: sendsInFlight > 0)
            loadSideChats()
            answeredAsyncQuestionIDs = Set(history.answeredAsyncQuestionIDs)
            applyHistoryActivities(history)
            timelineActivities = []
            toolCallCounts = [:]
            mergeTimelineActivities(history)
            providerBoundaries = history.providerBoundaries
            let defaults = WorkspaceSettings.preferencesStore
            if let data = defaults.data(forKey: goalAchievementTimelineDefaultsKey),
               let entries = try? JSONDecoder().decode([GoalAchievementTimelineEntry].self, from: data) {
                goalAchievementTimelineEntries = entries
            }
            currentGoalGenerationID = defaults.string(forKey: goalGenerationDefaultsKey)
            currentGoalObjective = defaults.string(forKey: goalGenerationObjectiveDefaultsKey)
            currentGoalTimeBaselineSeconds = defaults.object(forKey: goalGenerationTimeBaselineDefaultsKey) as? Double
            let pendingSubmittedPrompt = reconciled.map(\.pendingSubmittedPrompt) ?? task.pendingSubmittedPrompt
            let hasUnsentDraft = reconciled?.hasUnsentDraft ?? task.hasUnsentDraft
            let status = reconciled.flatMap { TaskStatus(rawValue: $0.status) } ?? task.status
            let hasPendingSubmittedPrompt = pendingSubmittedPrompt != nil
            if let bubble = submittedPromptBubble(in: history, retaining: pendingBubble) {
                messages.append(bubble)
            }
            // A marked draft is unsent by definition: steering, queueing, and sending clear it.
            let savedDraft = hasUnsentDraft ? (reconciled.map(\.savedPrompt) ?? task.savedPrompt) ?? "" : ""
            let restoresDraftImages = hasUnsentDraft
            // Unsent composer text is never replaced by a saved draft, which can only be older.
            // A composer the user just cleared is unsaved, and stays cleared.
            if !isPreparingSubmittedMessage, draft == draftAtLoadStart,
               draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isDraftUnsaved {
                composerDraft.lastSavedDraftEdit = reconciled?.draftEditedAt
                    ?? (hasUnsentDraft ? (task.draftEditedAt ?? task.createdAt) : nil)
                composerDraft.settledText = savedDraft
                recordDraftEvent("restored", origin: "history", fields: [
                    "storedDraftBytes": String(savedDraft.utf8.count),
                    "hasStoredDraft": String(hasUnsentDraft)
                ])
                replaceDraft(savedDraft, origin: "restore")
            } else if isDraftUnsaved {
                // Autosave skips a reload, so save text that was still waiting for it.
                persistDraft(origin: "history_reload")
            }
            if !isPreparingSubmittedMessage, restoresDraftImages, pendingImages.isEmpty {
                pendingImages = decodedDraftImages(reconciled?.draftImageDataURLs ?? task.draftImageDataURLs)
            }
            isResponding = (sendsInFlight > 0 && !isPausingResponse) || (hasPendingSubmittedPrompt
                && (status == .inProgress || status == .waitingResponse)) || providerTurnIsActive
            if let threadID = task.activeConversationID {
                isResponding = isResponding || conversationRuntime.isTurnActive(threadID: threadID)
                // A turn paused while this view was closed can still be continued.
                if !isResponding, status == .waitingResponse, conversationRuntime.wasLastTurnInterrupted(threadID: threadID) {
                    hasPausedResponse = true
                }
            }
            if isResponding {
                responseStartedAt = defaults.object(forKey: responseStartedAtDefaultsKey) as? Date ?? Date()
                defaults.set(responseStartedAt, forKey: responseStartedAtDefaultsKey)
                completedResponseDuration = nil
            } else if let duration = defaults.object(forKey: completedResponseDurationDefaultsKey) as? Int {
                completedResponseDuration = duration
                responseStartedAt = nil
            } else if history.messages.contains(where: { $0.role == .assistant && $0.phase == "final_answer" }),
                      let startedAt = defaults.object(forKey: responseStartedAtDefaultsKey) as? Date {
                let duration = Self.elapsedSeconds(since: startedAt, now: Date())
                completedResponseDuration = duration
                defaults.set(duration, forKey: completedResponseDurationDefaultsKey)
                defaults.removeObject(forKey: responseStartedAtDefaultsKey)
                responseStartedAt = nil
            } else {
                responseStartedAt = nil
                defaults.removeObject(forKey: responseStartedAtDefaultsKey)
            }
            let activeTurnID = history.messages.last(where: { $0.turnID != nil })?.turnID
            collapsedProgressTurnIDs = Self.answeredTurnIDs(in: history.messages, excluding: isResponding ? activeTurnID : nil)
            // Open on the newest turn. Progress-message collapsing above changes
            // which rows the transcript renders, so resolve the window start here.
            oldestRenderedMessageID = openingWindowStartID
            let threadID = task.activeConversationID
            let lastUpdate = goalStatusUpdatedAt
            openingGoalRead = Task { @MainActor in
                guard !Task.isCancelled else { return }
                let goal = try? await conversationManager.goal(taskID: task.id)
                guard !Task.isCancelled, task.activeConversationID == threadID,
                      goalStatusUpdatedAt == lastUpdate else { return }
                activeGoal = goal
                if let activeGoal {
                    goalStatusUpdatedAt = .now
                    reconcileGoalGeneration(with: activeGoal)
                    if activeGoal.status == "complete",
                       let generationID = currentGoalGenerationID,
                       !goalAchievementTimelineEntries.contains(where: { $0.id == generationID }) {
                        let anchorID = fallbackGoalCompletionAnchorID(in: history.messages, objective: activeGoal.objective)
                        goalAchievementTimelineEntries.append(GoalAchievementTimelineEntry(
                            id: generationID,
                            summary: goalAchievementSummary(activeGoal),
                            afterMessageID: anchorID
                        ))
                        persistGoalAchievementTimeline()
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            // History failed, but an unanswered question stays answerable.
            let saved = try? conversationManager.savedUserInputRequest(taskID: task.id)
            if userInputRequest == nil, let request = saved ?? providerPendingUserInputRequest,
               request.threadID == task.activeConversationID, !answeredUserInputRequestIDs.contains(request.id) {
                showUserInputRequest(request)
            }
        }
    }

    private func decodedDraftImages(_ urls: [String]) -> [PendingImage] {
        urls.compactMap { dataURL in
            guard let comma = dataURL.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
                  let image = PHPlatformImage(data: data) else { return nil }
            return PendingImage(dataURL: dataURL, image: image)
        }
    }

    /// A retained editor doesn't pass through loadConversation again. Adopt a
    /// newer stored revision only after this editor's own edits have settled.
    package func reconcileRetainedDraft() {
        guard hasLoadedConversation, !isReadOnly, !isPreparingSubmittedMessage,
              !isDraftUnsaved, draftAutosaveTask == nil else { return }
        let revision = task.hasUnsentDraft ? (task.draftEditedAt ?? task.createdAt) : nil
        guard revision != composerDraft.lastSavedDraftEdit else { return }
        if let revision, let local = composerDraft.lastSavedDraftEdit, revision < local { return }
        let text = task.hasUnsentDraft ? (task.savedPrompt ?? "") : ""
        composerDraft.lastSavedDraftEdit = revision
        composerDraft.settledText = text
        replaceDraft(text, origin: "retained_history")
        let urls = task.hasUnsentDraft ? task.draftImageDataURLs : []
        guard urls != pendingImages.map(\.dataURL) else { return }
        // Save/send always use the URLs, even before the previews are ready.
        pendingImages = urls.map { PendingImage(dataURL: $0) }
    }

    package func loadDraftPreview(id: UUID, url: String) async {
        let decoded = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let comma = url.firstIndex(of: ",") else { return nil }
            return Data(base64Encoded: String(url[url.index(after: comma)...]))
        }.value
        guard !Task.isCancelled, let decoded,
              let index = pendingImages.firstIndex(where: { $0.id == id }) else { return }
        pendingImages[index].image = PHPlatformImage(data: decoded)
    }

    package func loadSideChats() {
        SideChatStore.shared.load(taskID: task.id, using: conversationManager)
    }

    package func restoreAnnotations(from messages: [ConversationMessage], keepingPending: Bool = false) {
        var restored: [ConversationAnnotation] = []
        for message in messages where message.role == .user {
            guard let start = message.text.range(of: "<response-comments>")
                    ?? message.text.range(of: "<response-annotations>"),
                  let end = message.text.range(of: "</response-comments>", range: start.upperBound..<message.text.endIndex)
                    ?? message.text.range(of: "</response-annotations>", range: start.upperBound..<message.text.endIndex),
                  let data = String(message.text[start.upperBound..<end.lowerBound]).data(using: .utf8),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for item in items {
                guard let selectedText = item["text"] as? String,
                      let comment = item["comment"] as? String ?? item["annotation"] as? String,
                      let source = item["source"] as? [String: Any],
                      let sourceID = source["messageId"] as? String,
                      let blockID = source["blockID"] as? Int,
                      let startOffset = source["startOffset"] as? Int,
                      let endOffset = source["endOffset"] as? Int else { continue }
                restored.append(ConversationAnnotation(
                    id: UUID(), messageID: sourceID, blockID: blockID,
                    startOffset: startOffset, endBlockID: source["endBlockID"] as? Int ?? blockID, endOffset: endOffset,
                    text: selectedText, comment: comment, pending: false
                ))
            }
        }
        // Sent comments are never in the saved list, but one whose clear was interrupted could be.
        let persisted = inFlightAnnotationIDs.isEmpty ? PersistedAnnotations.decode(task.pendingAnnotationsData) : []
        annotations = PersistedAnnotations.restored(
            sent: restored,
            livePending: keepingPending ? annotations.filter(\.pending) : [],
            persisted: persisted
        )
        // Dropping such a comment, or keeping live ones, changes what is pending; save that once.
        if !isReadOnly, inFlightAnnotationIDs.isEmpty,
           Set(annotations.filter(\.pending).map(\.id)) != Set(persisted.map(\.id)) {
            persistPendingAnnotations()
        }
    }

    /// Shows the cached provider model list and remembered selection without a
    /// bridge round trip, so the picker never has to fall back to the literal
    /// "Default" placeholder just because the live fetch hasn't returned yet.
    /// Reads for the provider the window shows, which a switch changes before it is saved.
    package func primeModelOptionsFromCache() {
        modelSelection.selectedModelID = (try? conversationManager.modelID(taskID: task.id, provider: provider)) ?? provider.defaultModelID
        modelSelection.selectedEffort = (try? conversationManager.effort(taskID: task.id)) ?? .medium
        if let cachedModels = try? conversationManager.cachedModels(taskID: task.id, provider: provider), !cachedModels.isEmpty {
            modelSelection.modelOptions = cachedModels.newestVersionPerFamily()
        }
    }

    package func loadModels(cachedOnly: Bool = false) async {
        if cachedOnly { primeModelOptionsFromCache() }
        // The daemon lists the saved provider's models; a switch still saving loads them once saved.
        guard !isSwitchingProvider else { return }
        let refreshedProvider = provider
        let selectionAtRefreshStart = modelSelection.selectedModelID
        do {
            let models = try await conversationManager.models(taskID: task.id, cachedProvider: cachedOnly ? refreshedProvider : nil)
            // A switch while the list loaded shows the other provider's models instead.
            guard provider == refreshedProvider, !models.isEmpty else { return }
            let untouchedModel = modelSelection.pickerModelID == modelSelection.selectedModelID
            let untouchedEffort = modelSelection.pickerEffort == modelSelection.selectedEffort
            modelSelection.modelOptions = models
            if modelSelection.selectedModelID == selectionAtRefreshStart {
                modelSelection.selectedModelID = (try? conversationManager.modelID(taskID: task.id, provider: provider)) ?? modelSelection.selectedModelID
            }
            if untouchedModel { modelSelection.pickerModelID = modelSelection.selectedModelID }
            if !currentEffortChoices.contains(modelSelection.selectedEffort) {
                modelSelection.selectedEffort = currentEffortChoices.contains(.medium) ? .medium : currentEffortChoices[0]
                if untouchedEffort { modelSelection.pickerEffort = modelSelection.selectedEffort }
                // Persist the clamp so the CLI and sends read the same effort the composer shows.
                _ = try? await conversationManager.setEffort(taskID: task.id, effort: modelSelection.selectedEffort)
            }
        } catch {
            // Keep the last known model available when an offline or unauthenticated app-server cannot list models.
        }
    }

    /// The prompt names only models the provider lists; an unlisted ID isn't a name.
    package var promptModelName: String? {
        modelSelection.modelOptions.first(where: { $0.id == modelSelection.selectedModelID })?.name
    }

    /// The name of the model a send runs, always a concrete ID (see `ConversationManager.modelID`).
    package var selectedModelName: String {
        modelName(for: modelSelection.selectedModelID)
    }

    /// The label shown above an assistant message is based on the model ID
    /// recorded for that turn, so later picker changes do not relabel history.
    package func assistantLabel(for message: ConversationMessage) -> String {
        let messageProvider = message.provider ?? provider
        let modelID = message.modelID
        let cachedModels = messageProvider == provider
            ? modelSelection.modelOptions
            : ((try? conversationManager.cachedModels(taskID: task.id, provider: messageProvider)) ?? [])
        let modelName = modelID.flatMap { id in cachedModels.first(where: { $0.id == id })?.name }
        return messageProvider.assistantLabel(modelName: modelName)
    }

    package var pickerEffortChoices: [ConversationEffort] {
        effortChoices(for: modelSelection.pickerModelID)
    }

    package var currentEffortChoices: [ConversationEffort] {
        effortChoices(for: modelSelection.selectedModelID)
    }

    package func effortChoices(for modelID: String) -> [ConversationEffort] {
        modelSelection.modelOptions.effortChoices(for: modelID)
    }

    package func modelName(for modelID: String) -> String {
        if let name = modelSelection.modelOptions.first(where: { $0.id == modelID })?.name { return name }
        return modelID == provider.defaultModelID ? provider.defaultModelName : modelID
    }

    package func selectPickerModel(_ model: ConversationModelOption) {
        modelSelection.pickerModelID = model.id
        modelSelection.pickerEffort = modelSelection.modelOptions.effort(modelSelection.pickerEffort, keptFor: model.id)
    }

    /// Closing the picker saves a model only when a different one was clicked: the shown
    /// model is already the one a send runs, so opening and closing it, or changing only the
    /// effort, leaves the model choice as it was.
    package func commitModelPickerSelection() {
        let effortChanged = modelSelection.selectedEffort != modelSelection.pickerEffort
        let chosenModelID = modelSelection.pickerModelID
        let modelChanged = chosenModelID != modelSelection.selectedModelID && ConversationManager.isValidModelID(chosenModelID)
        if modelChanged { modelSelection.selectedModelID = chosenModelID }
        modelSelection.selectedEffort = modelSelection.pickerEffort
        // The choice is the shown provider's, even while a switch to it is being saved.
        let modelProvider = provider
        if modelChanged {
            Task { @MainActor in
                do {
                    try await conversationManager.setModelID(taskID: task.id, modelID: chosenModelID, provider: modelProvider)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        guard effortChanged else { return }
        Task { try? await conversationManager.setEffort(taskID: task.id, effort: modelSelection.pickerEffort) }
    }
    package func mutateGoal(_ action: String, objective: String? = nil, observeRuntime: Bool = false) async -> Bool {
        let stopsClaudeGoal = provider == .claude && (action == "pause" || action == "clear")
        if stopsClaudeGoal, isResponding { isStoppingTurnForGoal = true }
        if stopsClaudeGoal { claudeGoalStopsInFlight += 1 }
        defer { if stopsClaudeGoal { claudeGoalStopsInFlight -= 1 } }
        do {
            activeGoal = try await conversationManager.goal(taskID: task.id, objective: objective, action: action, observeRuntime: observeRuntime)
            if action == "set", let activeGoal { reconcileGoalGeneration(with: activeGoal) }
            goalStatusUpdatedAt = .now
            if action == "clear" { isGoalExpanded = false }
            // The goal's turn was stopped on purpose: a paused goal resumes from its row and a
            // cleared one is gone, so there is no stopped response to continue.
            if provider == .claude, action == "pause" || action == "clear" { hasPausedResponse = false }
            return true
        } catch {
            isStoppingTurnForGoal = false
            errorMessage = error.localizedDescription
            if action == "set" {
                draft = objective ?? ""
                enterGoal()
                activeGoal = try? await conversationManager.goal(taskID: task.id)
                goalStatusUpdatedAt = .now
            }
            return false
        }
    }

    /// Resumes a paused goal. A Claude goal resumes by sending its `/goal` command again, as a
    /// turn this window streams; Codex's app-server resumes a Codex goal on its own.
    package func resumeGoal(_ goal: ThreadGoal) async {
        guard provider == .claude else {
            _ = await mutateGoal("resume")
            return
        }
        showStartedClaudeGoal(goal.objective)
        sendMessage(overrideText: ClaudeGoal.command(objective: goal.objective))
    }

    /// Shows a Claude goal this window is sending as active while its turn runs. The goal itself
    /// is read back from Claude Code's session when the turn ends.
    package func showStartedClaudeGoal(_ objective: String) {
        activeGoal = ThreadGoal(
            threadID: task.claudeSessionID ?? "", objective: objective, status: "active", tokenBudget: nil, tokensUsed: nil,
            timeUsedSeconds: activeGoal?.objective == objective ? activeGoal?.timeUsedSeconds : 0
        )
        goalStatusUpdatedAt = .now
    }

    /// Rereads the goal once a turn pursuing it ends, and when that turn met it, records the
    /// achievement after the turn's last message. `skipsWithoutGoal` leaves the conversation
    /// alone after an ordinary turn of a task that has no goal (every Claude turn calls this).
    package func refreshGoalAfterTurn(completedTurnID: String?, skipsWithoutGoal: Bool = false) async {
        let hadGoal = activeGoal != nil
        goalAfterTurnReadCount += 1
        let goal = try? await conversationManager.goal(taskID: task.id)
        activeGoal = goal
        goalStatusUpdatedAt = .now
        if skipsWithoutGoal, !hadGoal, goal == nil { return }
        await refreshGoalConversation()
        // This turn's own read decides: the shown goal can change while history is reread.
        guard let activeGoal = goal, activeGoal.status == "complete" else { return }
        reconcileGoalGeneration(with: activeGoal)
        guard let generationID = currentGoalGenerationID,
              !goalAchievementTimelineEntries.contains(where: { $0.id == generationID }) else { return }
        let completionMessage = completedTurnID.flatMap { turnID in
            conversationMessages.last(where: { $0.turnID == turnID })
        } ?? conversationMessages.last
        let anchorID = completionMessage?.id ?? GoalAchievementTimelineEntry.beforeFirstMessageID
        goalAchievementTimelineEntries.append(GoalAchievementTimelineEntry(
            id: generationID,
            summary: goalAchievementSummary(activeGoal),
            afterMessageID: anchorID
        ))
        persistGoalAchievementTimeline()
    }

    package func reconcileGoalGeneration(with goal: ThreadGoal) {
        let defaults = WorkspaceSettings.preferencesStore
        let savedID = defaults.string(forKey: goalGenerationDefaultsKey) ?? currentGoalGenerationID
        let savedObjective = defaults.string(forKey: goalGenerationObjectiveDefaultsKey) ?? currentGoalObjective
        let savedTimeBaseline = defaults.object(forKey: goalGenerationTimeBaselineDefaultsKey) as? Double
            ?? currentGoalTimeBaselineSeconds
        let priorGenerationCompleted = savedID.map { id in
            goalAchievementTimelineEntries.contains { $0.id == id }
        } ?? false
        if savedID == nil || savedObjective != goal.objective || (goal.status == "active" && priorGenerationCompleted) {
            let generationID = UUID().uuidString
            let hasPreviousGoalGeneration = savedID != nil || !goalAchievementTimelineEntries.isEmpty
            let timeBaseline = hasPreviousGoalGeneration ? Double(goal.timeUsedSeconds ?? 0) : 0
            currentGoalGenerationID = generationID
            currentGoalObjective = goal.objective
            currentGoalTimeBaselineSeconds = timeBaseline
            defaults.set(generationID, forKey: goalGenerationDefaultsKey)
            defaults.set(goal.objective, forKey: goalGenerationObjectiveDefaultsKey)
            defaults.set(timeBaseline, forKey: goalGenerationTimeBaselineDefaultsKey)
        } else {
            currentGoalGenerationID = savedID
            currentGoalObjective = goal.objective
            let timeBaseline = savedTimeBaseline ?? 0
            currentGoalTimeBaselineSeconds = timeBaseline
            defaults.set(timeBaseline, forKey: goalGenerationTimeBaselineDefaultsKey)
        }
    }

    package func goalElapsedTime(for goal: ThreadGoal, reportedSeconds: Double? = nil) -> Double {
        let seconds = reportedSeconds ?? Double(goal.timeUsedSeconds ?? 0)
        return max(0, seconds - (currentGoalTimeBaselineSeconds ?? 0))
    }

    package func persistGoalAchievementTimeline() {
        guard let data = try? JSONEncoder().encode(goalAchievementTimelineEntries) else { return }
        WorkspaceSettings.preferencesStore.set(data, forKey: goalAchievementTimelineDefaultsKey)
    }

    package func fallbackGoalCompletionAnchorID(in historyMessages: [ConversationMessage], objective: String) -> String {
        if let goalMessage = historyMessages.last(where: { $0.role == .user && $0.text == objective }),
           let turnID = goalMessage.turnID,
           let finalMessage = historyMessages.last(where: { $0.turnID == turnID }) {
            return finalMessage.id
        }
        return historyMessages.last?.id ?? GoalAchievementTimelineEntry.beforeFirstMessageID
    }

    package var submittedPromptBubbleID: String { "pending-submission-\(task.id.uuidString)" }

    private func submittedPromptBubble(in history: ConversationHistory, retaining previous: ConversationMessage?) -> ConversationMessage? {
        guard let text = history.unrecordedSubmittedPrompt else { return nil }
        if let previous, previous.text == text { return previous }
        return ConversationMessage(id: submittedPromptBubbleID, role: .user, text: text)
    }

    package func refreshGoalConversation(keepingShownTurn: Bool = false) async {
        do {
            let history = try await conversationManager.history(
                taskID: task.id,
                messageLimit: max(Self.historyPageSize, messages.count),
                onActionRequest: { actionNotice = approvalNotice }
            )
            // This is how a window learns that a recovery it did not send has died:
            // history hides the saved question only while that recovery runs.
            if userInputRequest == nil, let saved = history.pendingUserInputRequest,
               saved.threadID == task.activeConversationID,
               !answeredUserInputRequestIDs.contains(saved.id) {
                userInputRequest = saved
            }
            // A provider may not list a running turn's items yet, so mid-turn history can
            // hold less than this window already shows; applying it would blank the turn.
            let historyCount = history.messages.count + (history.earlierMessageCount ?? 0)
            let pendingBubble = messages.last { $0.id == submittedPromptBubbleID }
            let shownCount = messages.count - (pendingBubble == nil ? 0 : 1)
            if keepingShownTurn, historyCount < shownCount + earlierStoredMessageCount + (historyGap?.storedMessageCount ?? 0) { return }
            applyHistoryMessages(history)
            if let bubble = submittedPromptBubble(in: history, retaining: pendingBubble) {
                messages.append(bubble)
            }
            applyHistoryActivities(history)
            providerBoundaries = history.providerBoundaries
            if let recoveryError = pluginBridgeRecoveryError {
                if errorMessage == recoveryError { errorMessage = nil }
                pluginBridgeRecoveryError = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Streams a running turn this window didn't send: a CLI send, a schedule, or a turn the
    /// daemon reattached after a restart. History reloads alone would show its progress but
    /// not its text as it is written. `historyIsCurrent` skips the read that shows the turn's
    /// prompt when the caller has just applied the newest page.
    package func watchRunningTurnIfNeeded(historyIsCurrent: Bool = false) {
        guard !isReadOnly, !isLoadingHistory, !isWatchingRunningTurn, followedTurnStreams == 0, providerTurnIsActive else { return }
        isWatchingRunningTurn = true
        let assistantMessageID = UUID().uuidString
        followedTurnStreams += 1
        streamedReplyTargets[assistantMessageID] = assistantMessageID
        Task { @MainActor in
            defer {
                followedTurnStreams -= 1
                isWatchingRunningTurn = false
                streamedReplyTargets[assistantMessageID] = nil
                streamedRepliesAboveSteers[assistantMessageID] = nil
                followHistory()
            }
            // The turn's prompt is already saved; show it while the rest streams in.
            if !historyIsCurrent { await refreshGoalConversation(keepingShownTurn: true) }
            _ = try? await conversationManager.watch(taskID: task.id, onUpdate: { update in
                applyStreamedUpdate(update, assistantMessageID: assistantMessageID)
            }, onUserInput: { request in
                showUserInputRequest(request)
            })
            flushStreamedTextDeltas()
            messages.removeAll { $0.id == assistantMessageID && $0.text.isEmpty }
        }
    }

    /// Ordinary revisions wait for the stream to finish. A watched turn can also
    /// write history outside its stream, so those revisions reload during the watch.
    private var canFollowHistory: Bool {
        followedTurnStreams == 0
            || (isWatchingRunningTurn && followedTurnStreams == 1 && unstreamedHistoryIsStale)
    }

    package func followHistory() {
        followedHistoryIsStale = true
        guard !isFollowingHistory, canFollowHistory else { return }
        isFollowingHistory = true
        Task { @MainActor in
            while followedHistoryIsStale, canFollowHistory {
                followedHistoryIsStale = false
                unstreamedHistoryIsStale = false
                await refreshGoalConversation(keepingShownTurn: providerTurnIsActive)
                try? await Task.sleep(for: .seconds(1))
            }
            isFollowingHistory = false
        }
    }

    package static func goalDuration(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds))s" }
        let minutes = Int(seconds / 60)
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }

    package func goalAchievementSummary(_ goal: ThreadGoal) -> String {
        guard goal.timeUsedSeconds != nil else { return "Goal achieved" }
        return "Goal achieved in \(Self.goalDuration(goalElapsedTime(for: goal)))"
    }

    package static func durationLabel(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m"
    }

    package static func elapsedSeconds(since start: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(start).rounded(.down)))
    }

    package func refreshQueuedMessages() {
        queuedMessages = (try? conversationManager.queuedMessages(taskID: task.id)) ?? []
        // A follow-up delivered or removed while its row was being edited takes the editor with it.
        if let editing = editingQueuedMessageID, !waitingFollowUps.contains(where: { $0.id == editing }) { editingQueuedMessageID = nil }
        answeredAsyncQuestionIDs = Set((try? conversationManager.answeredAsyncQuestionIDs(taskID: task.id)) ?? [])
    }

    /// Skip progress revisions unless the daemon has a reply for a completed answer.
    package func refreshPromptSuggestion(recover: Bool = false) {
        guard !isReadOnly else { return }
        let waitingTurn = waitingReplyTurnID
        guard !providerTurnIsActive || waitingTurn != nil else {
            if composerDraft.promptSuggestion != nil { composerDraft.promptSuggestion = nil }
            return
        }
        let taskID = task.id
        Task { @MainActor in
            let suggestion = await conversationManager.promptSuggestion(taskID: taskID)
            guard task.id == taskID, waitingTurn == waitingReplyTurnID,
                  !providerTurnIsActive || waitingTurn != nil else { return }
            if suggestion != composerDraft.promptSuggestion { composerDraft.promptSuggestion = suggestion }
            if recover, suggestion == nil, !providerTurnIsActive, task.status == .waitingResponse {
                try? await conversationManager.recoverPromptSuggestion(taskID: taskID)
            }
        }
    }

    package func refreshChatPageStatus() {
        refreshParallelChatPlaceholders()
        // A parallel bubble is a single page of its own: it has no labels or separators to show.
        guard !task.isParallelChatBubble else { return }
        // The labels' own store, which stays open: this runs at every turn's end.
        guard let chatManager = chatPageAnchors.chatManager() else {
            chatPagesByTurnID = [:]
            chatPageAnchors.clear()
            return
        }
        chatPagesByTurnID = (try? chatManager.pageAssignmentsByTurnID()) ?? [:]
        chatPageAnchors.reload(from: chatManager)
        markCurrentChatPage()
    }
    package func refreshParallelChatPlaceholders() {
        guard task.isStandaloneChat, !task.isParallelChatBubble,
              let bubbles = try? BoardTaskManager(modelContext: modelContext).parallelChatBubbles(of: task.id) else {
            if !parallelChatPlaceholders.isEmpty { parallelChatPlaceholders = [] }
            return
        }
        let placeholders = bubbles.map {
            ParallelChatPlaceholder(id: $0.id, prompt: $0.parallelPrompt ?? $0.title, anchorTurnID: $0.parallelAnchorTurnID)
        }
        if placeholders != parallelChatPlaceholders { parallelChatPlaceholders = placeholders }
    }

    package func persistPendingAnnotations() {
        let data = PersistedAnnotations.encode(unsentAnnotations)
        let taskID = task.id
        let taskManager = BoardTaskManager(modelContext: modelContext)
        let previousSave = composerDraft.annotationSaveTask
        composerDraft.annotationSaveTask = Task { @MainActor in
            await previousSave?.value
            do {
                try await taskManager.savePendingAnnotations(taskID, data: data)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Ends a send's hold on its comments. Ones it did not deliver are still pending and go back
    /// to the saved draft by appending, never by overwriting: this view may be gone, and a newer
    /// view of the task may have saved other comments since.
    package func releaseInFlightAnnotations(_ sent: [ConversationAnnotation]) {
        guard !sent.isEmpty else { return }
        let sentIDs = Set(sent.map(\.id))
        inFlightAnnotationIDs.subtract(sentIDs)
        let undelivered = annotations.filter { $0.pending && sentIDs.contains($0.id) }
        guard let data = PersistedAnnotations.encode(undelivered) else { return }
        let taskID = task.id
        let taskManager = BoardTaskManager(modelContext: modelContext)
        let previousSave = composerDraft.annotationSaveTask
        composerDraft.annotationSaveTask = Task { @MainActor in
            await previousSave?.value
            do {
                try await taskManager.savePendingAnnotations(taskID, data: data, appending: true)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Saves the composer's text and images together as the task's draft, during a turn
    /// as well as between turns. Values are captured now, so a save still completes after
    /// the view goes away.
    package func persistDraft(
        reportingErrors: Bool = true, ifCurrentDraftEditedAt: Date? = nil, origin: String = "composer"
    ) {
        draftAutosaveTask?.cancel()
        draftAutosaveTask = nil
        let text = draft
        let images = pendingImages.map(\.dataURL)
        let taskID = task.id
        let taskManager = BoardTaskManager(modelContext: modelContext)
        composerDraft.settledText = text
        let previousWrite = composerDraft.draftWriteTask
        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty
        let expectedEdit = ifCurrentDraftEditedAt ?? (isEmpty ? composerDraft.lastSavedDraftEdit : nil)
        let editedAt = Date()
        var fields = [
            "draftBytes": String(text.utf8.count),
            "imageCount": String(images.count),
            "writeRevision": String(editedAt.timeIntervalSinceReferenceDate)
        ]
        fields["expectedRevision"] = expectedEdit.map { String($0.timeIntervalSinceReferenceDate) }
        if isEmpty && expectedEdit == nil {
            recordDraftEvent("write_skipped_no_revision", origin: origin, fields: fields)
            return
        }
        recordDraftEvent("write_requested", origin: origin, fields: fields)
        composerDraft.lastSavedDraftEdit = isEmpty ? nil : editedAt
        composerDraft.draftWriteTask = Task { @MainActor in
            await previousWrite?.value
            do {
                _ = try await taskManager.saveDraft(
                    taskID, prompt: text, imageDataURLs: images, editedAt: editedAt, ifCurrentDraftEditedAt: expectedEdit
                )
            } catch {
                recordDraftEvent("write_failed", origin: origin, fields: fields)
                if reportingErrors { errorMessage = error.localizedDescription }
            }
        }
    }


    package static func image(fromDataURL value: String) -> PHPlatformImage? {
        guard let comma = value.firstIndex(of: ","), let data = Data(base64Encoded: String(value[value.index(after: comma)...])) else { return nil }
        return PHPlatformImage(data: data)
    }

    /// Decoded transcript images. The bubbles render inside `body`, which reruns on every keystroke in
    /// the composer; a new `PHPlatformImage` each time made Core Animation decode the whole PNG again on every
    /// frame. Reusing one image per attachment lets it keep the bitmap it already decoded.
    package static let chatImageCache: NSCache<NSString, PHPlatformImage> = {
        let cache = NSCache<NSString, PHPlatformImage>()
        cache.countLimit = 64
        return cache
    }()

    /// The image attached to a transcript message. The key names the attachment instead of hashing its
    /// data URL, which can run to megabytes; its length and tail tell apart images that share a slot.
    package static func chatImage(fromDataURL value: String, messageID: String, index: Int) -> PHPlatformImage? {
        let key = "\(messageID)#\(index)#\(value.utf8.count)#\(value.suffix(48))" as NSString
        if let cached = chatImageCache.object(forKey: key) { return cached }
        guard let image = image(fromDataURL: value) else { return nil }
        chatImageCache.setObject(image, forKey: key)
        return image
    }

    /// Only a conversation with nothing streaming into it and no question shown can be kept
    /// hidden and shown again; a reopen of any other must be a fresh view. A history read
    /// still in flight is kept: it lands while hidden, and the hidden view follows revisions.
    private var isRetainableOnBack: Bool {
        !isNewTask && !isReadOnly && hasLoadedConversation
            && userInputRequest == nil && !isResponding && !providerTurnIsActive
            && sendsInFlight == 0 && followedTurnStreams == 0
    }

    /// A kept conversation shown again opens as a fresh one would: per-open presentation
    /// resets and the newest page is read from the store, which can have changed while the
    /// board covered this view. The read also lands the transcript on the latest turn.
    package func reopenRetainedConversation() {
        resetPerOpenPresentation()
        Task { await loadConversation() }
    }

    /// What a reader expanded or collapsed in the transcript lasts for one opening of the
    /// conversation. Panels and sheets the reader opened (Goal, agent, diff, artifacts, skills,
    /// plugin, image viewer, repository row) are not reset here: a reopen within the board's
    /// short keep window returns to them. New transcript expansion state belongs in this list.
    package func resetPerOpenPresentation() {
        activityExpansionOverride = nil
        expandedActivityIDs = []
        expandedAutomaticMessageTexts = []
        toolCallExpansion = ToolCallExpansionState()
    }

    package func saveAndBack() {
        onBackRetainable(isRetainableOnBack)
        draftAutosaveTask?.cancel()
        draftAutosaveTask = nil
        if userInputRequest != nil {
            userInputRequest = nil
            Task { @MainActor in
                await Task.yield()
                onBack()
            }
            return
        }
        if isReadOnly { onBack(); return }
        if isResponding {
            // The turn keeps running, and so does the draft typed beside it.
            if isDraftUnsaved { persistDraft() }
            onBack()
            return
        }
        let hasStartedRepository = task.repositoryWorktrees.contains { !$0.isPending }
        let hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Folder-only context is not work in progress: an otherwise empty new task is discarded.
        if isNewTask, !hasStartedRepository,
           pendingImages.isEmpty, messages.isEmpty, activities.isEmpty,
           !hasDraft, !isLoadingHistory {
            Task { @MainActor in
                do {
                    await composerDraft.draftWriteTask?.value
                    guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pendingImages.isEmpty else { return }
                    _ = try await BoardTaskManager(modelContext: modelContext).discardEmptyTask(
                        task.id, clearingDraftEditedAt: composerDraft.lastSavedDraftEdit
                    )
                    // The empty composer is settled even when a newer external draft wins.
                    composerDraft.settledText = draft
                    onBack()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return
        }
        // A clean existing conversation has nothing to write on Back. A
        // newer draft can already be in the store before the model observes it.
        if !isNewTask, !isDraftUnsaved, draftAutosaveTask == nil,
           task.title != "Generating title…", task.title != "Untitled task",
           (composerDraft.lastSavedDraftEdit != task.draftEditedAt ||
            pendingImages.map(\.dataURL) == task.draftImageDataURLs) {
            onBack()
            return
        }
        if isDraftUnsaved, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            persistDraft()
            Task { @MainActor in
                await composerDraft.draftWriteTask?.value
                await saveDraftAndGenerateTitle(then: onBack)
            }
            return
        }
        Task { @MainActor in _ = await saveDraftAndGenerateTitle(then: onBack) }
    }

    package static var hiddenRecoveryReplyText: String { "[Response to private answer hidden]" }

    package func showStreamedRecoveryReplies() {
        for index in messages.indices where messages[index].text == Self.hiddenRecoveryReplyText {
            if let text = streamedRecoveryReplies[messages[index].id] { messages[index].text = text }
        }
    }

    /// Holds a streamed delta until the next apply. The first delta of a batch
    /// schedules it; any other update, and the end of the stream, applies it sooner.
    package func bufferStreamedTextDelta(_ delta: String, messageID: String) {
        let pending = pendingTextDeltas
        // Text for another message, buffered or already streaming, is written into `messages`
        // first; more text for the same reply keeps growing it in `liveReply`.
        if let pendingID = pending.messageID, pendingID != messageID || pending.taskID != task.id {
            flushStreamedTextDeltas()
        } else if let liveID = liveReply.messageID, liveID != messageID {
            flushStreamedTextDeltas()
        }
        pending.messageID = messageID
        pending.taskID = task.id
        pending.text += delta
        guard !pending.isApplyScheduled else { return }
        pending.isApplyScheduled = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.streamedTextApplyInterval)
            pending.isApplyScheduled = false
            applyStreamedTextDeltas()
        }
    }

    /// Shows the buffered text. A reply already in `messages` grows in `liveReply`, which only
    /// its row reads; the first text of a new reply adds its message.
    package func applyStreamedTextDeltas() {
        let pending = pendingTextDeltas
        guard let messageID = pending.messageID, let taskID = pending.taskID else { return }
        let text = pending.text
        pending.messageID = nil
        pending.taskID = nil
        pending.text = ""
        // Text streamed for another task's conversation is never shown in this one.
        guard taskID == task.id, !text.isEmpty else { return }
        if let index = messages.lastIndex(where: { $0.id == messageID }) {
            liveReply.append(text, messageID: messageID, current: messages[index].text)
        } else {
            commitLiveReply()
            messages.append(ConversationMessage(id: messageID, role: .assistant, text: text))
        }
    }

    /// Writes the buffered and streamed text into `messages`, before anything else changes them.
    package func flushStreamedTextDeltas() {
        applyStreamedTextDeltas()
        commitLiveReply()
    }

    /// Writes the streamed reply's text into its message in `messages`, unless the message
    /// was written since (as a history read does), which then stands.
    package func commitLiveReply() {
        guard let reply = liveReply.commit(),
              let index = messages.lastIndex(where: { $0.id == reply.messageID }),
              messages[index].text == reply.base else { return }
        messages[index].text = reply.text
    }

    /// Shows a question; the same question can arrive again, so keep its answers.
    package func showUserInputRequest(_ request: ConversationUserInputRequest) {
        let isNewQuestion = request.id != userInputRequest?.id
        userInputRequest = request
        guard isNewQuestion else { return }
        userInputAnswers = [:]
        userInputOther = [:]
        userInputOtherSelected = []
    }

    /// Shows a steer in the transcript right away, before the provider has it.
    package func showLocalSteer(_ steer: PendingLocalSteer) {
        // The steer follows the text that streamed before it.
        flushStreamedTextDeltas()
        if let index = unconfirmedStreamedSteers.firstIndex(where: { MentionText.sameUserText($0, steer.text) }) {
            unconfirmedStreamedSteers.remove(at: index)
            return
        }
        pendingLocalSteers.append(steer)
        unechoedLocalSteers.append(steer.text)
        liveSteerMessageIDs.insert(steer.id)
        moveStreamedRepliesBelowSteer()
        messages.append(ConversationMessage(id: steer.id, role: .user, text: steer.text, imageDataURLs: steer.imageDataURLs))
    }

    /// A steer closes what the turn has written so far: what streams after it starts a new
    /// message below the steer instead of growing the one above it.
    package func moveStreamedRepliesBelowSteer() {
        moveStreamedReplies { stream, target in
            // Only text the provider has not settled as an item or a final answer yet.
            if messages.contains(where: { $0.id == target && $0.phase == nil }) {
                streamedRepliesAboveSteers[stream, default: []].append(target)
            }
        }
    }

    /// Points every stream at a new message below what it has written, dropping a placeholder
    /// nothing was written into; `leaving` sees each stream's previous target first.
    package func moveStreamedReplies(leaving: (String, String) -> Void = { _, _ in }) {
        for (stream, target) in streamedReplyTargets {
            messages.removeAll { $0.id == target && $0.role == .assistant && $0.text.isEmpty }
            leaving(stream, target)
            streamedReplyTargets[stream] = UUID().uuidString
        }
    }

    /// The message above a steer that `text`, now settled by the provider, streamed into, if any.
    /// It is matched by content: a later item is new work and belongs below the steer.
    package func takeStreamedReplyAboveSteer(stream: String, settling text: String) -> Int? {
        let settled = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for id in streamedRepliesAboveSteers[stream] ?? [] {
            guard let index = messages.firstIndex(where: { $0.id == id }) else { continue }
            let streamed = messages[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !streamed.isEmpty, settled.hasPrefix(streamed) else { continue }
            streamedRepliesAboveSteers[stream]?.removeAll { $0 == id }
            return index
        }
        return nil
    }

    /// The provider has the steer, or it was withdrawn: history owns it from here.
    package func settleLocalSteer(_ steer: PendingLocalSteer, delivered: Bool) {
        pendingLocalSteers.removeAll { $0.id == steer.id }
        guard !delivered else { return }
        messages.removeAll { $0.id == steer.id }
        if let index = unechoedLocalSteers.firstIndex(of: steer.text) { unechoedLocalSteers.remove(at: index) }
    }

    /// Delivers steers to the daemon after the ones before them, so they reach the agent in
    /// the order the user sent them while the composer stays free.
    package func deliverSteerInOrder(_ delivery: @escaping @MainActor () async -> Void) {
        let previous = steerDeliveryTail
        steerDeliveryTail = Task { @MainActor in
            await previous?.value
            await delivery()
        }
    }

    /// Autosaves typed text while the agent responds as well as between turns. Composer
    /// changes that need no save (a restored draft, or the empty composer a send leaves)
    /// match the settled text and are skipped.
    package func scheduleDraftAutosave(_ value: String) {
        draftAutosaveTask?.cancel()
        draftAutosaveTask = nil
        guard !isReadOnly, !isLoadingHistory, value != composerDraft.settledText else {
            if value.isEmpty || isLoadingHistory {
                recordDraftEvent("debounce_skipped", origin: "autosave", fields: [
                    "draftBytes": String(value.utf8.count),
                    "matchesSettled": String(value == composerDraft.settledText)
                ])
            }
            return
        }
        draftAutosaveTask = Task { @MainActor in
            // Let AppKit finish a burst of synthesized keystrokes before the
            // main-actor task-store write starts. This keeps long XCTest
            // `typeText` operations responsive while retaining prompt
            // autosave once typing settles.
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled, !isLoadingHistory, draft == value else {
                if value.isEmpty {
                    recordDraftEvent("debounce_cancelled", origin: "autosave")
                }
                return
            }
            persistDraft(origin: "autosave")
        }
    }

    @discardableResult
    package func saveDraftAndGenerateTitle(then completion: (() -> Void)? = nil) async -> Bool {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            if task.title == "Generating title…", task.pendingSubmittedPrompt == nil {
                _ = try? await BoardTaskManager(modelContext: modelContext).renameIfTitleMatches(
                    task.id, expectedTitle: "Generating title…", title: "Untitled task"
                )
            }
            completion?()
            return true
        }
        let taskManager = BoardTaskManager(modelContext: modelContext)
        var shouldGenerateTitle = false
        do {
            let savedTask = try await taskManager.saveDraft(task.id, prompt: prompt, imageDataURLs: pendingImages.map(\.dataURL))
            composerDraft.lastSavedDraftEdit = savedTask.draftEditedAt
            composerDraft.settledText = draft
            if ["Generating title…", "Untitled task"].contains(savedTask.title) {
                shouldGenerateTitle = try await taskManager.renameIfTitleMatches(
                    task.id,
                    expectedTitle: savedTask.title,
                    title: "Generating title…"
                ) != nil
            }
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        completion?()
        guard shouldGenerateTitle else { return true }
        isGeneratingTitle = true
        Task { @MainActor in
            let generated = await generateTaskTitle(from: prompt)
            let title = generated?.title
            let titleSource = generated?.provider.rawValue ?? "prompt-fallback"
            let fallback = prompt.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
            let taskManager = BoardTaskManager(modelContext: modelContext)
            let resolvedTitle = title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            do {
                guard try await taskManager.renameIfTitleMatches(
                    task.id,
                    expectedTitle: "Generating title…",
                    title: resolvedTitle
                ) != nil else {
                    let currentTitle = (try? taskManager.taskModel(task.id).title) ?? ""
                    PlayhouseDiagnostics.record("task.title_apply.skipped", fields: [
                        "taskID": task.id.uuidString,
                        "reason": "title_changed",
                        "currentTitleState": PlayhouseTaskTitleDiagnostics.state(of: currentTitle),
                        "titleSource": titleSource
                    ])
                    isGeneratingTitle = false
                    return
                }
                PlayhouseDiagnostics.record("task.title_apply.succeeded", fields: [
                    "taskID": task.id.uuidString,
                    "titleSource": titleSource,
                    "fallbackWordCount": title == nil ? String(fallback.split(whereSeparator: \.isWhitespace).count) : "0"
                ])
            } catch {
                var fields = PlayhouseDiagnostics.errorFields(error)
                fields["taskID"] = task.id.uuidString
                fields["titleSource"] = titleSource
                PlayhouseDiagnostics.record("task.title_apply.failed", fields: fields)
            }
            isGeneratingTitle = false
        }
        return true
    }

    package func generateTaskTitle(from prompt: String) async -> (title: String, provider: ConversationProvider)? {
        await conversationManager.generateTitle(taskID: task.id, prompt: prompt)
    }

    package var installedProviders: [ConversationProvider] {
        modelSelection.providerInstallStatuses.filter(\.isInstalled).map(\.provider).filter(isProviderOffered)
    }

    /// The providers the menu offers to install. None until the daemon reports what's installed.
    package var missingProviders: [ConversationProvider] {
        modelSelection.providerInstallStatuses.filter { !$0.isInstalled }.map(\.provider).filter(isProviderOffered)
    }

    /// A plugin editor isn't offered OpenCode, which doesn't get Playhouse's plugin skill.
    package func isProviderOffered(_ option: ConversationProvider) -> Bool {
        ConversationManager.canRun(task, on: option)
    }

    /// Reads which providers are installed. A conversation that hasn't started, whose provider
    /// isn't installed, switches to one that is, so the composer shows a provider that can run.
    package func loadProviderInstallStatuses(adoptInstalledProvider: Bool = false) async {
        guard let statuses = try? await conversationManager.providerInstallStatuses() else { return }
        modelSelection.providerInstallStatuses = statuses
        guard adoptInstalledProvider, !installedProviders.contains(provider),
              let installed = installedProviders.first,
              messages.isEmpty, task.pendingSubmittedPrompt == nil, canSwitchProvider else { return }
        switchProvider(to: installed, remembersDefault: false)
    }

    /// Runs the provider's official installer through the daemon, then switches to it.
    package func installProvider(_ newProvider: ConversationProvider) {
        guard installingProvider == nil else { return }
        installingProvider = newProvider
        errorMessage = nil
        Task { @MainActor in
            defer { installingProvider = nil }
            do {
                _ = try await conversationManager.installProvider(newProvider)
                await loadProviderInstallStatuses()
                if newProvider != provider, canSwitchProvider { switchProvider(to: newProvider) }
            } catch {
                await loadProviderInstallStatuses()
                errorMessage = "Couldn't install \(ConversationProviderInstaller.productName(newProvider)): \(error.localizedDescription)"
            }
        }
    }

    package var providerMenuHelp: String {
        canSwitchProvider
            ? "Choose which assistant runs this task"
            : "Wait for the current turn, questions, and queued follow-ups to finish before switching"
    }

    /// The transcript is Playhouse's own and stays as it is: a switch only decides who
    /// runs the next turn. So the window shows the switch at once, from what it already
    /// holds (the cached models, the remembered model and the divider), while the daemon
    /// saves it. The provider's live model list and its notice follow in the background.
    package func switchProvider(to newProvider: ConversationProvider, remembersDefault: Bool = true) {
        guard newProvider != provider, canSwitchProvider else { return }
        let shownBoundaries = providerBoundaries
        let shownModels = modelSelection.modelOptions
        let shownModelID = modelSelection.selectedModelID
        let shownNotice = providerNotice
        providerBoundaries = providerBoundaries(afterSwitchingTo: newProvider)
        isSwitchingProvider = true
        switchedProvider = newProvider
        isEnteringGoal = false
        errorMessage = nil
        providerNotice = nil
        modelSelection.modelOptions = []
        primeModelOptionsFromCache()
        providerSwitch = Task { @MainActor in
            defer {
                isSwitchingProvider = false
                providerSwitch = nil
            }
            do {
                providerBoundaries = try await conversationManager.setProvider(taskID: task.id, provider: newProvider, remembersDefault: remembersDefault).providerBoundaries
            } catch {
                // The switch didn't happen, so the window shows what it showed before.
                switchedProvider = nil
                providerBoundaries = shownBoundaries
                modelSelection.modelOptions = shownModels
                modelSelection.selectedModelID = shownModelID
                providerNotice = shownNotice
                errorMessage = error.localizedDescription
                return
            }
            if task.conversationProvider == newProvider {
                switchedProvider = nil
            } else {
                // The task model reports the saved switch, or another client's switch since, on
                // its next change. Should those two writes merge into no change at all, the
                // window stops showing its own switch here rather than go on showing it.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if !isSwitchingProvider, switchedProvider == newProvider { switchedProvider = nil }
                }
            }
            Task { await loadModels(cachedOnly: !remembersDefault) }
            Task { await loadProviderNotice() }
            // A goal belongs to the provider's own thread or session, so it follows the provider too.
            Task { @MainActor in
                let goal = try? await conversationManager.goal(taskID: task.id)
                guard provider == newProvider else { return }
                activeGoal = goal
                goalStatusUpdatedAt = .now
            }
        }
    }

    /// The dividers once the conversation switches to `newProvider`, as the daemon records
    /// the switch: a switch still waiting for its first message is replaced instead of
    /// leaving an empty divider, and returning to the latest message's provider leaves none.
    /// They show only until the switch is saved, which returns the recorded dividers.
    package func providerBoundaries(afterSwitchingTo newProvider: ConversationProvider) -> [ConversationProviderBoundary] {
        guard let lastMessage = messages.last else { return providerBoundaries }
        var boundaries = providerBoundaries
        var latestProvider = provider
        if boundaries.last?.afterMessageID == lastMessage.id {
            boundaries.removeLast()
            latestProvider = boundaries.last?.provider ?? lastMessage.provider ?? newProvider
        }
        if latestProvider != newProvider {
            boundaries.append(ConversationProviderBoundary(
                id: "provider-boundary-switch-\(UUID().uuidString)", provider: newProvider, afterMessageID: lastMessage.id
            ))
        }
        return boundaries
    }

    package func loadProviderNotice() async {
        let noticeProvider = provider
        guard let capabilities = try? await conversationManager.providerCapabilities(taskID: task.id),
              provider == noticeProvider,
              let current = capabilities.first(where: { $0.provider == provider }) else { return }
        // A provider that isn't installed is offered for install in the provider menu instead.
        guard current.isAvailable else {
            providerNotice = nil
            return
        }
        var parts: [String] = []
        switch provider {
        case .claude:
            parts.append("Claude uses its own settings: \(current.skills.count) skills and commands, \(current.mcpServers.count) MCP servers.")
        case .codex:
            parts.append("Codex runs without apps or hooks, with the MCP servers turned on in Skills, Rules & MCP.")
        case .opencode:
            parts.append("OpenCode uses the model providers you connected to it and finds its own skills, rules and MCP servers; the switches in Skills, Rules & MCP don't apply to it.")
        }
        parts.append(provider.supportsGoals ? "Goals are available." : "Goals are available only with Codex and Claude.")
        parts.append("Earlier turns are shared as text context on the next message.")
        providerNotice = parts.joined(separator: " ")
    }

    /// Stops the response. The window shows the stop immediately; the daemon and the provider
    /// catch up in the background, however long the turn takes to wind down.
    package func pauseResponse(confirmationID: String? = nil) {
        guard !isPausingResponse else { return }
        // Text that streamed before the click is part of what was stopped.
        flushStreamedTextDeltas()
        isPausingResponse = true
        isResponding = false
        hasPausedResponse = true
        interruptsInFlight += 1
        let generation = sendGeneration
        Task { @MainActor in
            do {
                var interrupted = try await conversationManager.interrupt(
                    taskID: task.id, confirmationID: confirmationID
                )
                // This window's send may not have reached the daemon when the stop did.
                var remainingAttempts = 50
                while !interrupted, remainingAttempts > 0, isPausingResponse,
                      sendGeneration == generation, sendsInFlight > 0 {
                    try? await Task.sleep(for: .milliseconds(100))
                    remainingAttempts -= 1
                    interrupted = try await conversationManager.interrupt(
                        taskID: task.id, confirmationID: confirmationID
                    )
                }
                interruptsInFlight -= 1
                guard sendGeneration == generation, isPausingResponse else { return }
                if !interrupted {
                    // Nothing was left to stop: the turn ended on its own first.
                    await conversationRuntime.refresh()
                    guard sendGeneration == generation, isPausingResponse else { return }
                    if !conversationRuntime.wasLastTurnInterrupted(threadID: task.activeConversationID ?? "") {
                        hasPausedResponse = false
                    }
                    // A turn that is still running, or a send of this window's that the stop
                    // never caught up with, goes back to showing Stop.
                    if providerTurnIsActive || sendsInFlight > 0 {
                        isPausingResponse = false
                        isResponding = true
                        hasPausedResponse = false
                        return
                    }
                }
                settleLocalStopIfDone()
            } catch {
                interruptsInFlight -= 1
                guard sendGeneration == generation, isPausingResponse else { return }
                // The turn is still running, so the window goes back to showing it.
                isPausingResponse = false
                hasPausedResponse = false
                isResponding = sendsInFlight > 0 || providerTurnIsActive
                if let confirmation = error as? ConversationStopConfirmation {
                    backgroundStopConfirmationID = confirmation.id
                    confirmsStoppingBackgroundWork = true
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// Ends the local stop once the daemon answered it and the stopped turn is over, so a
    /// later turn shows its Stop button again.
    package func settleLocalStopIfDone() {
        guard isPausingResponse, interruptsInFlight == 0, sendsInFlight == 0, !providerTurnIsActive else { return }
        isPausingResponse = false
    }

    /// The user stopped a message this window has not handed to the daemon yet. A new message
    /// waits until it is handed over, so it can neither overtake the stop nor be stopped by it.
    package var isStopLandingOnOwnSend: Bool {
        isPausingResponse && sendsAwaitingDispatch > 0
    }

    package func continueResponse() {
        guard hasPausedResponse, !isStopLandingOnOwnSend else { return }
        sendMessage(overrideText: "Continue with the same request from where you left off.")
    }

    package var conversationModeDefaultsKey: String {
        TaskPreferenceKeys.conversationMode(taskID: task.id)
    }

    package func setConversationMode(_ mode: ConversationMode) {
        PlayhouseDiagnostics.operation("app.conversation_mode", fields: [
            "taskID": task.id.uuidString, "previousMode": conversationMode.rawValue, "mode": mode.rawValue
        ]) {
            conversationMode = mode
            WorkspaceSettings.preferencesStore.set(mode.rawValue, forKey: conversationModeDefaultsKey)
        }
    }

    /// Plan mode and goal entry are never on together: turning one on turns the other off.
    package func enterPlanMode() {
        isEnteringGoal = false
        setConversationMode(.plan)
    }

    package func enterGoal() {
        isEnteringGoal = true
        if conversationMode == .plan { setConversationMode(.code) }
    }

    /// Optimized context is independent of Plan and Goal: it changes what a follow-up's
    /// session holds, not how the agent works. One saved choice is shared by every board
    /// task, so it stays on (or off) across tasks until toggled; a failed save puts it back.
    package func toggleOptimizedContext() {
        let previous = modelSelection.conversationContextMode
        let next: ConversationContextMode = previous == .optimized ? .full : .optimized
        modelSelection.conversationContextMode = next
        Task {
            do {
                _ = try await conversationManager.setContextMode(taskID: task.id, mode: next)
            } catch {
                modelSelection.conversationContextMode = previous
                errorMessage = error.localizedDescription
            }
        }
    }

    package func startImplementingPlan() {
        isEnteringGoal = false
        setConversationMode(.code)
        sendMessage(startsImplementation: true)
    }
}
