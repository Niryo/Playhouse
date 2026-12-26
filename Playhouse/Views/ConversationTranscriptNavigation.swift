import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

extension TaskConversationView {
    /// What this conversation does when the transcript's scroll controller reports the reader
    /// nearing the top or the transcript starting or stopping following.
    package var transcriptScrollHandlers: TranscriptScrollController.Handlers {
        TranscriptScrollController.Handlers(
            onApproachTop: { revealOlderConversationMessages() },
            onFollowingChange: { isFollowing in
                // While the transcript follows its end, a conversation that established no window
                // keeps only the newest batch rendered. A reader who stops to read keeps the rows
                // they have, so none is taken from under them.
                guard !isFollowing, let firstRenderedID = renderedConversationMessages.first?.id,
                      oldestRenderedMessageID != firstRenderedID else { return }
                oldestRenderedMessageID = firstRenderedID
            },
            onApproachBottom: { revealNewerConversationMessages() },
            onTopRowChange: { noteTopTranscriptRow($0) }
        )
    }

    /// Reveals the next few older messages above the rendered window. The scroll controller
    /// keeps the row the reader is on where it is while they lay out above it, so this only
    /// decides which messages render. It runs as the reader nears the oldest rendered message,
    /// so they keep scrolling into messages that are already there.
    package func revealOlderConversationMessages() {
        guard hasLoadedConversation, !isLoadingHistory, hasOlderConversationMessages else { return }
        let allMessages = conversationMessages
        guard let currentTopID = renderedConversationMessages.first?.id,
              let currentStartIndex = allMessages.firstIndex(where: { $0.id == currentTopID }) else { return }
        // The next older page is read from the daemon while loaded messages remain above the
        // reader, so they do not reach the oldest one and wait for it.
        if currentStartIndex < Self.olderConversationMessagePrefetchCount, earlierStoredMessageCount > 0,
           !isLoadingEarlierConversationMessages {
            isLoadingEarlierConversationMessages = true
            let oldestLoadedID = allMessages.first?.id
            Task { @MainActor in
                let loaded = await loadEarlierConversationMessages()
                isLoadingEarlierConversationMessages = false
                // A reader who reached the oldest loaded message meanwhile is waiting there.
                if loaded, renderedConversationMessages.first?.id == oldestLoadedID {
                    transcriptScroll.bufferOlderRowsIfNeeded()
                }
            }
        }
        guard currentStartIndex > 0 else { return }
        oldestRenderedMessageID = allMessages[max(0, currentStartIndex - Self.olderConversationMessageBatchSize)].id
        // Short batches can leave the buffer below its target.
        transcriptScroll.didRevealOlderRows()
    }

    /// Reads the page of history just before the oldest loaded message and
    /// prepends it. Returns whether any earlier messages were added.
    package func loadEarlierConversationMessages() async -> Bool {
        guard let oldestLoadedID = messages.first?.id else { return false }
        do {
            let page = try await conversationManager.history(
                taskID: task.id,
                messageLimit: Self.historyPageSize,
                beforeMessageID: oldestLoadedID
            )
            // Another reload may have replaced the transcript while this read ran.
            guard messages.first?.id == oldestLoadedID else { return false }
            let loadedIDs = Set(messages.map(\.id))
            let earlier = page.messages.filter { !loadedIDs.contains($0.id) }
            messages = earlier + messages
            earlierStoredMessageCount = page.earlierMessageCount ?? 0
            mergeTimelineActivities(page)
            collapsedProgressTurnIDs.formUnion(Self.answeredTurnIDs(in: earlier))
            restoreAnnotations(from: messages, keepingPending: true)
            return !earlier.isEmpty
        } catch {
            // The anchor message can be gone after a provider switch rewrote
            // history; reload the newest page rather than leave paging stuck.
            if (error as? BridgeCommandError)?.code == "not_found" {
                earlierStoredMessageCount = 0
                Task { await loadConversation() }
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    /// Applies a history read to the transcript. A page keeps the earlier
    /// messages this window already loaded above it; a complete history is
    /// trimmed back to the messages already loaded, so a reload never pulls
    /// the whole conversation into memory.
    /// A steer shown before the provider has it isn't in history yet, so a history read that
    /// lands meanwhile keeps its bubble. One the latest turn already holds is left to history.
    package func keepPendingLocalSteers() {
        guard !pendingLocalSteers.isEmpty else { return }
        let latestTurnID = messages.last?.turnID
        var persisted = messages.filter { $0.role == .user && (latestTurnID == nil || $0.turnID == latestTurnID) }
        for steer in pendingLocalSteers where !messages.contains(where: { $0.id == steer.id }) {
            if let index = persisted.firstIndex(where: { MentionText.sameUserText($0.text, steer.text) }) {
                persisted.remove(at: index)
                continue
            }
            messages.append(ConversationMessage(id: steer.id, role: .user, text: steer.text, imageDataURLs: steer.imageDataURLs))
        }
    }

    package func applyHistoryMessages(_ history: ConversationHistory, _ incoming: [ConversationMessage]? = nil) {
        // Buffered text arrived before this history, so it applies first, as it would have unbuffered.
        flushStreamedTextDeltas()
        let renderedCount = establishedRenderedMessageCount
        let presentedQuestion = latestSentQuestion
        let windowStart = conversationMessages.first { $0.id == oldestRenderedMessageID }
        defer {
            keepPendingLocalSteers()
            mergeTimelineActivities(history)
            keepTranscriptPosition(renderedCount: renderedCount, windowStart: windowStart, presentedQuestion: presentedQuestion)
        }
        let incoming = incoming ?? history.messages
        // Images this window already shows stay with it when the new read defers them.
        for message in messages where !message.imageDataURLs.isEmpty {
            deferredMessageImages[Self.deferredImageKey(message)] = message.imageDataURLs
        }
        // A chat page read by a jump stays above the gap; the read replaces what follows it.
        let gapIndex = historyGapIndex(in: messages)
        if let earlierCount = history.earlierMessageCount {
            if let first = incoming.first, let overlap = messages.firstIndex(where: { $0.id == first.id }) {
                messages = Array(messages[..<overlap]) + incoming
                if let gapIndex, overlap > gapIndex {
                    // The page and the gap are as they were: the read starts after them.
                } else {
                    historyGap = nil
                    earlierStoredMessageCount = max(0, earlierCount - overlap)
                }
            } else if let gapIndex, let gap = historyGap,
                      earlierCount - earlierStoredMessageCount - (gapIndex + 1) > 0 {
                messages = Array(messages[...gapIndex]) + incoming
                historyGap = ConversationHistoryGap(
                    afterMessageID: gap.afterMessageID,
                    storedMessageCount: earlierCount - earlierStoredMessageCount - (gapIndex + 1)
                )
            } else {
                messages = incoming
                earlierStoredMessageCount = earlierCount
                historyGap = nil
                renderedWindowEndID = nil
            }
            return
        }
        if let gapIndex, let gap = historyGap,
           let headStart = incoming.firstIndex(where: { $0.id == messages[0].id }),
           let gapStart = incoming.firstIndex(where: { $0.id == gap.afterMessageID }),
           let tailStart = incoming.firstIndex(where: { $0.id == messages[gapIndex + 1].id }),
           headStart <= gapStart, gapStart < tailStart {
            // A complete history is trimmed to the page and to the newest messages alike.
            messages = Array(incoming[headStart...gapStart]) + Array(incoming[tailStart...])
            earlierStoredMessageCount = headStart
            let between = tailStart - gapStart - 1
            historyGap = between > 0 ? ConversationHistoryGap(afterMessageID: gap.afterMessageID, storedMessageCount: between) : nil
            return
        }
        historyGap = nil
        if earlierStoredMessageCount > 0 || messages.count >= Self.historyPageSize,
           let oldestLoadedID = messages.first?.id,
           let start = incoming.firstIndex(where: { $0.id == oldestLoadedID }) {
            messages = Array(incoming[start...])
            earlierStoredMessageCount = start
        } else {
            messages = incoming
            earlierStoredMessageCount = 0
        }
    }

    /// Shows a history read's activities, with how many of the latest turn's it left out.
    package func applyHistoryActivities(_ history: ConversationHistory) {
        activities = history.activities
        omittedActivityCount = history.omittedActivityCount ?? 0
    }

    /// A history page replaces the calls on its own messages. The same group can
    /// arrive as individual live calls and then as one settled summary.
    package func mergeTimelineActivities(_ history: ConversationHistory?) {
        let covered = Set(history?.messages.map(\.id) ?? [])
        let loaded = Set(messages.map(\.id))
        toolCallCounts = toolCallCounts.filter { loaded.contains($0.key) && !covered.contains($0.key) }
        toolCallCounts.merge(history?.toolCallCounts ?? [:]) { _, new in new }
        timelineActivities = timelineActivities.filter {
            guard let anchor = $0.afterMessageID else { return false }
            return loaded.contains(anchor) && !covered.contains(anchor)
        } + (history?.timelineActivities ?? []).filter { $0.afterMessageID.map(loaded.contains) == true }
    }

    /// The newest question the user sent themselves.
    package var latestSentQuestion: ConversationMessage? {
        conversationMessages.last(where: { $0.role == .user && !$0.isPlayhouseSent })
    }

    /// Opens the transcript on the newest turn: the window starts at its question, which sits at
    /// the top of the viewport. A turn that is running, or a question form waiting below it,
    /// opens at the end of the transcript instead and follows what arrives. A turn too long to
    /// render at once opens at its end on its newest messages, and the messages above them
    /// render after the first layout to fill the viewport and buffer older history.
    package func presentLatestConversationTurn() {
        // A reload leaves any earlier chat page the reader had jumped to.
        renderedWindowEndID = nil
        dropHistoryHead()
        guard let turnStartID = latestConversationTurnStartID, let windowStartID = openingWindowStartID else {
            // An empty conversation renders everything it receives while it stays open.
            transcriptScroll.pin(.bottom)
            return
        }
        oldestRenderedMessageID = windowStartID
        // The newest question is already in view, so it is not one that was just sent.
        transcriptScroll.lastScrolledUserMessageID = latestSentQuestion?.id
        // A pending question form renders below the newest turn and must be fully reachable,
        // Submit included. A conversation with no thread yet, as right after a provider switch,
        // has no form: no request is not a request for no thread.
        let hasQuestionForm = userInputRequest.map { $0.threadID == task.activeConversationID } ?? false
        let opensOnQuestion = windowStartID == turnStartID
        transcriptScroll.pin(isResponding || hasQuestionForm || !opensOnQuestion ? .bottom : .latestTurn)
        transcriptScroll.bufferOlderRowsAfterOpening(startingAt: windowStartID)
    }

    /// A question that was just sent lands at the top of the viewport while its answer streams in
    /// below. The transcript's layout makes that position the bottom of the transcript, so once
    /// the answer outgrows the viewport, following the bottom carries the reader along with it
    /// unless they scroll up.
    package func presentNewlySentQuestion() {
        guard hasLoadedConversation, !isLoadingHistory,
              let question = latestSentQuestion, question.id != transcriptScroll.lastScrolledUserMessageID else { return }
        transcriptScroll.lastScrolledUserMessageID = question.id
        // A question sent while reading an earlier chat page is shown where it lands.
        if isBrowsingEarlierMessages { returnToLatestMessages() }
        transcriptScroll.pin(.bottom, animated: true)
    }

    /// History names messages by its own IDs, which replace the ones a live turn gave them.
    /// Keeps the rendered window and the question already presented pointing at the same
    /// messages, so a turn that ends never moves a reader or counts as a new question.
    package func keepTranscriptPosition(renderedCount: Int?, windowStart: ConversationMessage?, presentedQuestion: ConversationMessage?) {
        let allMessages = conversationMessages
        if let renderedCount, let windowStartID = oldestRenderedMessageID, !allMessages.isEmpty,
           !allMessages.contains(where: { $0.id == windowStartID }) {
            // A window that starts at the user's message keeps starting there, however many
            // messages followed it before this history arrived; the count only stands in
            // when that message can't be found.
            let renamedStart = windowStart.flatMap { start in
                start.role == .user ? allMessages.last { $0.role == .user && MentionText.sameUserText($0.text, start.text) } : nil
            }
            oldestRenderedMessageID = renamedStart?.id ?? allMessages[max(0, allMessages.count - renderedCount)].id
        }
        if let presentedQuestion, presentedQuestion.id == transcriptScroll.lastScrolledUserMessageID,
           let question = latestSentQuestion, question.id != presentedQuestion.id,
           MentionText.sameUserText(question.text, presentedQuestion.text) {
            transcriptScroll.lastScrolledUserMessageID = question.id
        }
    }

    /// How many messages the rendered window holds, when it starts at a message it names.
    package var establishedRenderedMessageCount: Int? {
        guard let oldestRenderedMessageID else { return nil }
        let allMessages = conversationMessages
        return allMessages.firstIndex(where: { $0.id == oldestRenderedMessageID }).map { allMessages.count - $0 }
    }

    package struct TranscriptRowContext {
        package let inlineTools: [String: [ConversationActivity]]
        package let inlineToolIDs: Set<String>
        /// The message the activity disclosure sits above, or nil when it is not shown above one.
        package let activityDisclosureAnchorID: String?
        package let latestTurnStartID: String?
        package let conversationMessages: [ConversationMessage]
        /// Provider boundaries and goal achievements keyed by the rendered message they follow.
        package let boundariesByAnchorID: [String: [ConversationProviderBoundary]]
        package let goalEntriesByAnchorID: [String: [GoalAchievementTimelineEntry]]
        /// Context compactions with a timeline position, in activity order.
        package let orderedContextCompactions: [ConversationActivity]
        /// Parallel bubbles' placeholders keyed by the message each sits above, where its page will
        /// return, or under the last message when it returns after everything loaded.
        package var parallelPlaceholdersByMessageID: [String: [ParallelChatPlaceholder]] = [:]
        package var parallelPlaceholdersAfterMessageID: [String: [ParallelChatPlaceholder]] = [:]
        /// The page separator above each rendered message that starts a page, and whether it
        /// offers to recall the page.
        package var pageSeparators: [String: TranscriptPageSeparator] = [:]
        /// How many calls history left out, by where the others show; see `omittedToolCalls`.
        package var omittedToolCalls: (byMessageID: [String: Int], inDisclosure: Int) = ([:], 0)

        package init(inlineTools: [String: [ConversationActivity]], inlineToolIDs: Set<String>, activityDisclosureAnchorID: String?, latestTurnStartID: String?, conversationMessages: [ConversationMessage], boundariesByAnchorID: [String: [ConversationProviderBoundary]], goalEntriesByAnchorID: [String: [GoalAchievementTimelineEntry]], orderedContextCompactions: [ConversationActivity], parallelPlaceholdersByMessageID: [String: [ParallelChatPlaceholder]] = [:], parallelPlaceholdersAfterMessageID: [String: [ParallelChatPlaceholder]] = [:]) {
            self.inlineTools = inlineTools
            self.inlineToolIDs = inlineToolIDs
            self.activityDisclosureAnchorID = activityDisclosureAnchorID
            self.latestTurnStartID = latestTurnStartID
            self.conversationMessages = conversationMessages
            self.boundariesByAnchorID = boundariesByAnchorID
            self.goalEntriesByAnchorID = goalEntriesByAnchorID
            self.orderedContextCompactions = orderedContextCompactions
            self.parallelPlaceholdersByMessageID = parallelPlaceholdersByMessageID
            self.parallelPlaceholdersAfterMessageID = parallelPlaceholdersAfterMessageID
        }
    }

    package func makeTranscriptRowContext(rendered: [ConversationMessage]) -> TranscriptRowContext {
        let allMessages = conversationMessages
        let renderedIDs = Set(rendered.map(\.id))
        // Loaded and visible messages are listed once for every row rather than once per row.
        let loadedIDs = messages.map(\.id)
        let visibleIDs = Set(allMessages.map(\.id))
        let placeholders = parallelPlaceholderRows(in: allMessages)
        func anchor(_ messageID: String?) -> String? {
            messageID.flatMap { TranscriptRowAnchors.visibleAnchor(after: $0, loadedIDs: loadedIDs, visibleIDs: visibleIDs) }
        }
        let boundaries = TranscriptRowAnchors.rowsByRenderedAnchor(providerBoundaries, renderedIDs: renderedIDs) {
            anchor($0.afterMessageID)
        }
        let goalEntries = TranscriptRowAnchors.rowsByRenderedAnchor(goalAchievementTimelineEntries, renderedIDs: renderedIDs) {
            $0.afterMessageID == GoalAchievementTimelineEntry.beforeFirstMessageID ? nil : anchor($0.afterMessageID)
        }
        let inlineTools = inlineToolCalls
        var context = TranscriptRowContext(
            inlineTools: inlineTools.byMessageID,
            inlineToolIDs: inlineTools.ids,
            activityDisclosureAnchorID: shouldShowActivityDisclosure ? activityDisclosureAnchorID : nil,
            latestTurnStartID: latestConversationTurnStartID,
            conversationMessages: allMessages,
            boundariesByAnchorID: boundaries,
            goalEntriesByAnchorID: goalEntries,
            orderedContextCompactions: activities.filter { $0.isContextCompaction && $0.timelineOrder != nil },
            parallelPlaceholdersByMessageID: placeholders.before,
            parallelPlaceholdersAfterMessageID: placeholders.after
        )
        context.omittedToolCalls = omittedToolCalls(inlineTools: inlineTools)
        context.pageSeparators = transcriptPageSeparators(rendered: renderedIDs)
        return context
    }

    /// The page separators above the rendered messages, found in one pass over the loaded
    /// messages: a message starts a page when its turn's page differs from the previous turn's.
    package func transcriptPageSeparators(rendered: Set<String>) -> [String: TranscriptPageSeparator] {
        guard task.isStandaloneChat, !chatPagesByTurnID.isEmpty else { return [:] }
        let canRecallPages = !isReadOnly && !isResponding
        var separators: [String: TranscriptPageSeparator] = [:]
        var previousTurnID: String?
        for message in messages {
            guard let turnID = message.turnID else { continue }
            defer { previousTurnID = turnID }
            guard rendered.contains(message.id), let page = chatPagesByTurnID[turnID],
                  previousTurnID.flatMap({ chatPagesByTurnID[$0]?.id }) != page.id else { continue }
            separators[message.id] = TranscriptPageSeparator(page: page, canRecall: canRecallPages && page.id != activeChatPageID)
        }
        return separators
    }

    /// Where each open bubble's page will return among the loaded turns, by the same rule its
    /// close applies, so the placeholder shows the very spot. A placeholder whose anchor turn
    /// isn't loaded waits until it is.
    package func parallelPlaceholderRows(in allMessages: [ConversationMessage]) -> (before: [String: [ParallelChatPlaceholder]], after: [String: [ParallelChatPlaceholder]]) {
        guard !parallelChatPlaceholders.isEmpty else { return ([:], [:]) }
        var turnIDs: [String] = []
        var firstMessageIDByTurnID: [String: String] = [:]
        for message in allMessages {
            guard let turnID = message.turnID, firstMessageIDByTurnID[turnID] == nil else { continue }
            firstMessageIDByTurnID[turnID] = message.id
            turnIDs.append(turnID)
        }
        let pageIDByTurnID = chatPagesByTurnID.mapValues(\.id)
        let activePageID = chatPagesByTurnID.values.first { $0.closedAt == nil }?.id
        var before: [String: [ParallelChatPlaceholder]] = [:]
        var after: [String: [ParallelChatPlaceholder]] = [:]
        for placeholder in parallelChatPlaceholders {
            if let anchor = placeholder.anchorTurnID, !turnIDs.contains(anchor) { continue }
            let insertion = ConversationManager.parallelChatBubbleInsertion(
                turnIDs: turnIDs, anchorTurnID: placeholder.anchorTurnID,
                pageIDByTurnID: pageIDByTurnID, activePageID: activePageID
            )
            if insertion < turnIDs.count, let messageID = firstMessageIDByTurnID[turnIDs[insertion]] {
                before[messageID, default: []].append(placeholder)
            } else if let last = allMessages.last {
                after[last.id, default: []].append(placeholder)
            }
        }
        return (before, after)
    }

    /// For each rendered message, a summary of everything its rows render from besides its ID, so
    /// a box whose message changed is measured again rather than kept at a stale height.
    package func transcriptRowSignatures(_ rendered: [ConversationMessage], context: TranscriptRowContext) -> [Int] {
        guard !rendered.isEmpty else { return [] }
        let annotationCounts = Dictionary(grouping: annotations, by: \.messageID).mapValues(\.count)
        let compactionCount = context.orderedContextCompactions.count
        return rendered.map { message in
            var hasher = Hasher()
            hasher.combine(message.text.utf16.count)
            hasher.combine(transcriptImageDataURLs(for: message).count)
            hasher.combine(message.imagesDeferred == true && deferredMessageImages[Self.deferredImageKey(message)] == nil)
            hasher.combine(message.asyncQuestions != nil)
            // A live call of the latest turn still changes after it joins its message's rows.
            for tool in context.inlineTools[message.id] ?? [] {
                hasher.combine(tool.id)
                hasher.combine(tool.deferredToolCalls)
                hasher.combine(tool.status)
                hasher.combine(tool.output?.utf16.count ?? 0)
                hasher.combine(tool.resultNote)
                hasher.combine(tool.callTokenUsage?.summary)
            }
            hasher.combine(context.boundariesByAnchorID[message.id]?.count ?? 0)
            hasher.combine(context.goalEntriesByAnchorID[message.id]?.count ?? 0)
            hasher.combine(context.parallelPlaceholdersByMessageID[message.id]?.count ?? 0)
            hasher.combine(context.parallelPlaceholdersAfterMessageID[message.id]?.count ?? 0)
            hasher.combine(annotationCounts[message.id] ?? 0)
            hasher.combine(message.id == context.activityDisclosureAnchorID)
            hasher.combine(isResponding && message.role == .assistant && message.text.isEmpty)
            hasher.combine(compactionCount)
            hasher.combine(turnTokenUsageShown(for: message)?.totalTokens)
            hasher.combine(message.callTokenUsage?.summary)
            return hasher.finalize()
        }
    }

    /// What each rendered message's rows take from the body besides the view's states: the
    /// message and the rows anchored to it. GTK keeps a message's rows laid out while these are
    /// equal and no state the rows read has changed (`PHReusedWhileUnchanged`), so a value the
    /// rows read from `TranscriptRowContext`, or from another local of the body, belongs here.
    package func transcriptRowInputs(_ rendered: [ConversationMessage], context: TranscriptRowContext) -> [TranscriptRowInputs] {
        rendered.map { message in
            TranscriptRowInputs(
                message: message,
                inlineTools: context.inlineTools[message.id] ?? [],
                boundaries: context.boundariesByAnchorID[message.id] ?? [],
                goalEntries: context.goalEntriesByAnchorID[message.id] ?? [],
                placeholdersBefore: context.parallelPlaceholdersByMessageID[message.id] ?? [],
                placeholdersAfter: context.parallelPlaceholdersAfterMessageID[message.id] ?? [],
                pageSeparator: context.pageSeparators[message.id],
                anchorsActivityDisclosure: message.id == context.activityDisclosureAnchorID,
                startsLatestTurn: message.id == context.latestTurnStartID,
                compactions: transcriptCompactions(after: message, context: context)
            )
        }
    }

    /// The context compactions shown under a message: those after it and before the next
    /// message in timeline order.
    package func transcriptCompactions(after message: ConversationMessage, context: TranscriptRowContext) -> [ConversationActivity] {
        // Most transcripts have no compaction, so the scan for the next ordered message runs only when one exists.
        let compactions = message.timelineOrder == nil ? [] : context.orderedContextCompactions
        guard !compactions.isEmpty else { return [] }
        let nextOrder = context.conversationMessages.first(where: {
            guard let current = message.timelineOrder, let candidate = $0.timelineOrder else { return false }
            return candidate > current
        })?.timelineOrder
        return compactions.filter {
            guard let eventOrder = $0.timelineOrder,
                  let messageOrder = message.timelineOrder, eventOrder > messageOrder else { return false }
            return nextOrder.map { eventOrder < $0 } ?? true
        }
    }

    /// The rows above a message: its page separator and the activity disclosure.
    @PHViewBuilder
    package func transcriptLeadingRows(for message: ConversationMessage, context: TranscriptRowContext) -> some PHView {
        PHForEach(context.parallelPlaceholdersByMessageID[message.id] ?? []) { placeholder in
            ParallelChatPlaceholderRow(bubbleID: placeholder.id, prompt: placeholder.prompt)
                .id("parallel-chat-placeholder-\(placeholder.id.uuidString)")
        }
        if sendsNewChatPage, task.isStandaloneChat, message.id == context.latestTurnStartID {
            // The turn's page is filed when the turn ends; until then its separator is the new page's.
            newChatPageSeparator(removable: false)
                .id("new-chat-page-separator-\(message.id)")
        } else if let separator = context.pageSeparators[message.id] {
            // A message written during a turn is queued or steers it, and neither carries a page.
            standaloneChatPageSeparator(separator.page, canRecall: separator.canRecall)
                .id("chat-page-separator-\(separator.page.id)-\(message.id)")
        }
        if message.id == context.activityDisclosureAnchorID {
            activityList(context: context)
        }
    }

    /// One message of the rendered window with the rows anchored to it: its
    /// page separator and activity disclosure above, and the boundaries, goal
    /// achievements, tool calls, and compactions that follow it.
    @PHViewBuilder
    package func transcriptRows(for message: ConversationMessage, context: TranscriptRowContext) -> some PHView {
        // The question itself starts the newest turn, below any page separator, so the rows
        // above it are laid out as rows of their own and a pin lands on the bubble.
        if message.id != context.latestTurnStartID {
            transcriptLeadingRows(for: message, context: context)
        }
        transcriptEntry(message)
            .id(message.id)
        // A reply's own call shows beside its time (see `assistantBubble`); entries drawn without
        // that line show it under them. A turn's last reply adds the whole turn's line below.
        if let usage = message.callTokenUsage, !drawsCallTokenUsageBesideTime(message) {
            CallTokenUsageLine(itemID: message.id, usage: usage)
        }
        if let usage = turnTokenUsageShown(for: message) {
            turnTokenUsageRow(message, usage: usage)
        }
        PHForEach(context.boundariesByAnchorID[message.id] ?? []) { boundary in
            providerBoundaryRow(boundary)
        }
        PHForEach(context.goalEntriesByAnchorID[message.id] ?? []) { entry in
            goalAchievementTimelineRow(entry)
                .id(entry.id)
        }
        if let count = context.omittedToolCalls.byMessageID[message.id] {
            omittedToolCallsNote(count: count, testID: "conversation-omitted-tool-calls-\(message.id)")
        }
        ToolCallGroups(
            activities: context.inlineTools[message.id] ?? [],
            identifierPrefix: "conversation-tool-group",
            expansion: toolCallExpansion,
            loadCalls: { activity, offset in
                try await conversationManager.toolCalls(taskID: task.id, activity: activity, offset: offset)
            }
        ) { activity in
            if let pageID = activity.recalledChatPageID {
                ChatPageRecallRow(activityID: activity.id, pageID: pageID)
            } else {
                ToolCallTimelineRow(activity: activity, expansion: toolCallExpansion)
            }
        }
        PHForEach(transcriptCompactions(after: message, context: context)) { activity in
            contextCompactionTimelineRow(activity)
        }
        PHForEach(context.parallelPlaceholdersAfterMessageID[message.id] ?? []) { placeholder in
            ParallelChatPlaceholderRow(bubbleID: placeholder.id, prompt: placeholder.prompt)
                .id("parallel-chat-placeholder-\(placeholder.id.uuidString)")
        }
    }
    /// A task's conversation and the standalone chat show each turn's tokens under the turn's
    /// last reply, wherever the window can open Token Stats from it.
    package func turnTokenUsageShown(for message: ConversationMessage) -> ConversationTokenUsage? {
        guard showTokenStats != nil else { return nil }
        return message.turnTokenUsage
    }

    /// Whether `transcriptEntry` draws the message as a reply with a time line, which carries its call's tokens.
    package func drawsCallTokenUsageBesideTime(_ message: ConversationMessage) -> Bool {
        guard message.role == .assistant, message.asyncQuestions == nil else { return false }
        return !(message.phase == "subagent_report" && message.id.hasPrefix(ConversationTranscriptStore.backgroundAgentReportMessagePrefix))
    }

    /// A turn's last reply's token line for its whole turn, in the same form as an item's call line, on
    /// the task item's counter button, opening Token Stats for that turn alone. Its tooltip explains the slash.
    package func turnTokenUsageRow(_ message: ConversationMessage, usage: ConversationTokenUsage) -> some PHView {
        var description = usage.lineDescription(subject: "This turn")
        // The counter's tooltip adds its own sentence after this one.
        if description.hasSuffix(".") { description.removeLast() }
        return AtomStack(props: StackProps(axis: "h"), common: AtomCommon(fillWidth: true)) {
            TokenCounterButton(
                tokens: TaskItemModel.Tokens(compact: usage.line(), color: "secondary", description: description),
                testID: "message-token-usage-\(message.id)",
                action: { showTokenStats?(TokenStatsTarget(id: task.id, title: task.title, turnID: message.turnID)) }
            )
            AtomSpacer(props: SpacerProps(minLength: 0))
        }
    }

    package func goalAchievementTimelineRow(_ entry: GoalAchievementTimelineEntry) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 12, group: true), common: AtomCommon(testID: "goal-achievement-timeline-row", fillWidth: true, paddingY: 4)) {
            AtomIcon(props: IconProps(name: PHIcon.checkmarkCircle.name, size: 18, weight: "regular", color: "secondary"))
            AtomText(props: TextProps(text: entry.summary, size: 15, color: "secondary"), common: AtomCommon(testID: "goal-achieved-banner"))
            AtomSpacer(props: SpacerProps(minLength: 0))
        }
    }

    /// `message` with the text it has streamed since it was last written to `messages`.
    package func liveReplyMessage(_ message: ConversationMessage) -> ConversationMessage {
        guard message.role == .assistant, let text = liveReply.text(for: message.id, current: message.text) else { return message }
        var live = message
        live.text = text
        return live
    }

    /// A message as the transcript shows it. A background agent's report is the agent's work, not
    /// the parent's reply, so it gets the agent's row, which opens the report, instead of a bubble.
    @PHViewBuilder
    package func transcriptEntry(_ message: ConversationMessage) -> some PHView {
        // A streaming reply shows the text it has grown to, which only this row reads.
        let message = liveReplyMessage(message)
        let reportPrefix = ConversationTranscriptStore.backgroundAgentReportMessagePrefix
        if message.role == .assistant, message.phase == "subagent_report", message.id.hasPrefix(reportPrefix) {
            let agentID = String(message.id.dropFirst(reportPrefix.count))
            subagentTimelineRow(
                agentReportActivity(agentID: agentID, report: message.text),
                identifier: "agent-report-row-\(agentID)"
            )
        } else {
            messageBubble(message)
        }
    }

    /// The agent a report belongs to, carrying the report the agent window shows. A report whose
    /// activity isn't loaded still opens, under a generic name.
    package func agentReportActivity(agentID: String, report: String) -> ConversationActivity {
        var activity = activities.first { $0.childThreadID == agentID || $0.id == agentID }
            ?? ConversationActivity(id: agentID, title: "Background agent", detail: report, status: "completed", childThreadID: agentID)
        activity.detail = report
        return activity
    }

    package func subagentTimelineRow(_ activity: ConversationActivity, identifier: String? = nil) -> some PHView {
        // The icon sits beside the button, not in its label, because a macOS
        // button folds its label into one accessible element and the icon must
        // stay a distinct image.
        AtomStack(props: StackProps(axis: "h", spacing: 10, align: "top"), common: AtomCommon(fillWidth: true, frameAlign: "leading")) {
            AtomStack(props: StackProps(axis: "v", spacing: 0)) {
                AtomStack(common: AtomCommon(width: 20, height: 5, decorative: true)) {}
                AtomStack(
                    props: StackProps(hitSurface: true),
                    common: AtomCommon(width: 20, height: 20)
                ) {
                    AtomIcon(props: IconProps(asset: "SubagentIcon", original: true), common: AtomCommon(label: "\(activity.title) agent icon", width: 20, height: 20))
                }
                .phLoggedTap("open-subagent") { openSubagent(activity) }
                .hoverCursor(.pointingHand) // no-pointer: the gesture uses the same pointing-hand cursor over the atom.
            }
            // Filling the row as its label does, so the row's middle opens the agent on Linux too.
            AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: "Open the read-only conversation for this agent", fillWidth: true, frameAlign: "leading"), action: {
                openSubagent(activity)
            }) {
                AtomStack(props: StackProps(axis: "v", spacing: 3, align: "leading", hitSurface: true), common: AtomCommon(fillWidth: true, frameAlign: "leading", paddingY: 5)) {
                    AtomText(props: TextProps(text: "\(activity.title) \(activity.timelineStatus)", size: 14, weight: "medium", color: "primary"), common: AtomCommon(fillWidth: true, frameAlign: "leading"))
                    let metadata = [activity.agentPath, activity.model, activity.reasoningEffort]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                    if let duration = activity.durationLabel() {
                        AtomText(props: TextProps(text: duration, size: 10, weight: "medium", design: "monospaced", color: "secondary"))
                    }
                    if !metadata.isEmpty {
                        AtomText(props: TextProps(text: metadata.joined(separator: " · "), size: 10, color: "secondary", lineLimit: 1, truncation: "middle"), common: AtomCommon(fillWidth: true, frameAlign: "leading"))
                    }
                }
            }
            // Beside the button, like the icon, so it stays its own element.
            AtomStack(
                props: StackProps(hitSurface: true),
                common: AtomCommon(testID: "subagent-row-chevron", label: "Open \(activity.title)", width: 16, height: 30)
            ) {
                AtomIcon(props: IconProps(name: PHIcon.chevronRight.name, size: 11, weight: "semibold", color: "secondary"))
            }
            .phLoggedTap("open-subagent") { openSubagent(activity) }
            .hoverCursor(.pointingHand) // no-pointer: the gesture uses the same pointing-hand cursor over the atom.
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(activity.title) \(activity.timelineStatus)")
        .accessibilityValue([activity.detail, activity.durationLabel()].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityIdentifier(identifier ?? "codex-subagent-row-\(activity.childThreadID ?? activity.id)")
    }

    @PHViewBuilder
    package func activityRow(_ activity: ConversationActivity, compact: Bool = false) -> some PHView {
        let displayDetail = [activity.detail]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if compact {
            AtomStack(props: StackProps(axis: "h", spacing: 7, fill: "panel", cornerRadius: 8), common: AtomCommon(fillWidth: true, frameAlign: "leading", padding: 9)) {
                AtomIcon(props: IconProps(
                    name: (activity.status == "completed" ? PHIcon.checkmarkCircleFill : ["interrupted", "stopped"].contains(activity.status) ? PHIcon.pauseCircleFill : PHIcon.gearshapeTwoFill).name,
                    color: activity.status == "completed" ? "green" : ["interrupted", "stopped"].contains(activity.status) ? "orange" : "accent"
                ))
                AtomText(props: TextProps(text: activity.titlePreview ?? activity.title, size: 11, weight: "medium", lineLimit: 1, truncation: "tail", selectable: true))
                    .accessibilityIdentifier("codex-activity-title-\(activity.id)")
                if !displayDetail.isEmpty {
                    AtomText(props: TextProps(text: displayDetail, size: 10, design: "monospaced", color: "secondary", lineLimit: 1, truncation: "tail"), common: AtomCommon(fillWidth: true, frameAlign: "leading"))
                        .accessibilityIdentifier("codex-activity-detail-\(activity.id)")
                        .accessibilityLabel(displayDetail)
                } else {
                    AtomSpacer(props: SpacerProps(minLength: 0))
                }
                AtomText(props: TextProps(text: activity.statusLabel, size: 10, weight: "medium", color: "secondary"))
                if activity.isActive, activity.startedAt != nil {
                    PHTimelineView(.periodic(from: .now, by: 1)) { timeline in
                        let duration = activity.durationLabel(at: timeline.date) ?? ""
                        AtomText(props: TextProps(text: duration, size: 10, weight: "medium", design: "monospaced", color: "secondary"))
                            .accessibilityValue(duration)
                            .accessibilityIdentifier("codex-activity-duration-\(activity.id)")
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(activity.title), \(activity.statusLabel)")
            .accessibilityValue([displayDetail, activity.durationLabel()].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityIdentifier("codex-activity-row-\(activity.id)")
        } else {
        // A row is one line until the reader expands it: the title's first line, its status and,
        // while it runs, its elapsed time. Expanding shows the whole title, the detail and the
        // duration. The row's accessibility value carries the detail and duration either way.
        let isExpanded = expandedActivityIDs.contains(activity.id)
        AtomStack(props: StackProps(axis: "v", spacing: 3, align: "leading", fill: "panel", cornerRadius: 8), common: AtomCommon(fillWidth: true, frameAlign: "leading", padding: 9)) {
            AtomStack(props: StackProps(axis: "h", spacing: 7)) {
                AtomIcon(props: IconProps(
                    name: (activity.status == "completed" ? PHIcon.checkmarkCircleFill : ["interrupted", "stopped"].contains(activity.status) ? PHIcon.pauseCircleFill : PHIcon.gearshapeTwoFill).name,
                    color: activity.status == "completed" ? "green" : ["interrupted", "stopped"].contains(activity.status) ? "orange" : "accent"
                ))
                // A long title shows its preview until the reader expands it; see `titlePreview`.
                let titlePreview = activity.titlePreview
                if !isExpanded || titlePreview == nil {
                    AtomText(props: TextProps(text: titlePreview ?? activity.title, size: 11, weight: "medium", lineLimit: isExpanded ? nil : 1, truncation: "tail", selectable: true))
                        .accessibilityIdentifier("codex-activity-title-\(activity.id)")
                }
                AtomSpacer(props: SpacerProps(minLength: 4))
                if !isExpanded, activity.isActive, activity.startedAt != nil {
                    activityDurationText(activity)
                }
                AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: isExpanded ? "Show only the first line of this activity" : "Show this activity's whole title and details"), action: {
                    if isExpanded { expandedActivityIDs.remove(activity.id) } else { expandedActivityIDs.insert(activity.id) }
                }) {
                    AtomIcon(props: IconProps(name: (isExpanded ? PHIcon.chevronUp : PHIcon.chevronDown).name, size: 10, weight: "semibold", color: "secondary"), common: AtomCommon(width: 18, height: 18))
                }
                .accessibilityLabel(isExpanded ? "Collapse activity" : "Expand activity to show all text")
                .accessibilityValue(isExpanded ? "expanded" : "collapsed")
                .accessibilityIdentifier("codex-activity-toggle-\(activity.id)")
                AtomText(props: TextProps(text: activity.statusLabel, size: 10, weight: "medium", color: "secondary"))
            }
            if let note = activity.resultNote {
                ToolCallResultNoteCaption(note: note, testID: "codex-activity-note-\(activity.id)")
            }
            if isExpanded {
                if activity.titlePreview != nil {
                    // On its own line rather than in the header's stack, which would measure it
                    // as one line of the whole title on every pass.
                    AtomText(props: TextProps(text: activity.title, size: 11, weight: "medium", wrap: true, selectable: true), common: AtomCommon(fillWidth: true, frameAlign: "leading"))
                        .accessibilityIdentifier("codex-activity-title-\(activity.id)")
                }
                if !displayDetail.isEmpty {
                    AtomText(props: TextProps(text: displayDetail, size: 10, design: "monospaced", color: "secondary", lineLimit: 4, selectable: true))
                        .accessibilityIdentifier("codex-activity-detail-\(activity.id)")
                        .accessibilityLabel(displayDetail)
                }
                // A collapsed row shows its call's tokens only once expanded, beside its duration.
                AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                    activityDurationText(activity)
                    if let usage = activity.callTokenUsage {
                        CallTokenUsageLine(itemID: activity.id, usage: usage, fillsWidth: false)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(activity.title), \(activity.statusLabel)")
        .accessibilityValue([displayDetail, activity.durationLabel()].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityIdentifier(activity.isSubagent ? "codex-subagent-row-\(activity.childThreadID ?? activity.id)" : "codex-activity-row-\(activity.id)")
        }
    }

    /// An activity's duration: ticking while it runs, its measured time once it ends.
    @PHViewBuilder
    package func activityDurationText(_ activity: ConversationActivity) -> some PHView {
        if activity.isActive, activity.startedAt != nil {
            PHTimelineView(.periodic(from: .now, by: 1)) { timeline in
                let duration = activity.durationLabel(at: timeline.date) ?? ""
                AtomText(props: TextProps(text: duration, size: 10, weight: "medium", design: "monospaced", color: "secondary"))
                    .accessibilityValue(duration)
                    .accessibilityIdentifier("codex-activity-duration-\(activity.id)")
            }
        } else if let duration = activity.durationLabel() {
            AtomText(props: TextProps(text: duration, size: 10, weight: "medium", design: "monospaced", color: "secondary"))
                .accessibilityValue(duration)
                .accessibilityIdentifier("codex-activity-duration-\(activity.id)")
        } else {
            AtomText(props: TextProps(text: "Duration unavailable", size: 10, color: "tertiary"))
                .accessibilityValue("Duration unavailable")
                .accessibilityIdentifier("codex-activity-duration-\(activity.id)")
        }
    }

    /// Composed only of plugin atoms (Plugins/Atoms).
    package func contextCompactionTimelineRow(_ activity: ConversationActivity) -> some PHView {
        AtomStack(
            props: StackProps(axis: "h", spacing: 9, align: "top", group: true),
            common: AtomCommon(
                testID: "context-compaction-row-\(activity.id)", label: "\(activity.title), \(activity.statusLabel), \(activity.detail)",
                value: activity.statusLabel, paddingY: 5
            )
        ) {
            AtomIcon(props: IconProps(name: PHIcon.arrowTriangleTwoCirclepath.name, color: "secondary"))
            AtomStack(props: StackProps(spacing: 3, align: "leading")) {
                AtomStack(props: StackProps(axis: "h", spacing: 7)) {
                    AtomText(props: TextProps(text: activity.isActive ? "Compacting context…" : activity.title, size: 12, weight: "medium"))
                    if activity.isActive, activity.startedAt != nil {
                        PHTimelineView(.periodic(from: .now, by: 1)) { timeline in
                            let elapsed = activity.elapsedLabel(at: timeline.date) ?? ""
                            AtomText(
                                props: TextProps(text: elapsed, size: 12, color: "secondary"),
                                common: AtomCommon(testID: "context-compaction-elapsed-\(activity.id)", value: elapsed)
                            )
                        }
                    }
                }
                if activity.isActive {
                    AtomText(
                        props: TextProps(
                            text: "This can take a minute or more. New messages wait until it finishes.", size: 11, color: "secondary"
                        ),
                        common: AtomCommon(testID: "context-compaction-note-\(activity.id)")
                    )
                }
                if !activity.detail.isEmpty {
                    AtomText(
                        props: TextProps(text: activity.detail, size: 11, color: "secondary", lineLimit: 4),
                        common: AtomCommon(testID: "context-compaction-summary-\(activity.id)")
                    )
                }
            }
        }
    }

    /// Composed only of plugin atoms (Plugins/Atoms).
    package func providerBoundaryRow(_ boundary: ConversationProviderBoundary) -> some PHView {
        let title = "Conversation switched to \(boundary.provider.displayName)"
        return AtomStack(props: StackProps(axis: "h", spacing: 10), common: AtomCommon(paddingY: 4)) {
            transcriptRule(opacity: 0.12)
            AtomText(props: TextProps(text: title, size: 11, weight: "semibold", color: "secondary", lineLimit: 1), common: AtomCommon(fixedSize: true))
                .accessibilitySummary(title, id: "provider-boundary-\(boundary.provider.rawValue)")
            transcriptRule(opacity: 0.12)
        }
        .id(boundary.id)
    }

    /// A hairline that takes the row's remaining width, beside a separator's title.
    package func transcriptRule(opacity: Double) -> some PHView {
        AtomPanel(props: PanelProps(fill: "primary", fillOpacity: opacity, cornerRadius: 0), common: AtomCommon(height: 1, fillWidth: true, padding: 0)) {}
    }

    package func openSubagent(_ activity: ConversationActivity) {
        selectedSubagent = activity
        subagentHistory = nil
        subagentError = nil
        isLoadingSubagent = true
        subagentRefresh?.cancel()
        guard activity.childThreadID != nil else { return }
        subagentRefresh = Task { @MainActor in
            // A running agent keeps working; read it again until it finishes,
            // then once more so its final work and report are shown.
            var isRunning = true
            while isRunning, !Task.isCancelled, selectedSubagent?.id == activity.id {
                let current = activities.first { $0.id == activity.id } ?? activity
                isRunning = current.isActive
                do {
                    subagentHistory = try await conversationManager.subagentHistory(taskID: task.id, activity: current)
                    subagentError = nil
                } catch {
                    // A failed refresh keeps the work already shown.
                    if subagentHistory == nil {
                        subagentError = "Couldn't load this agent conversation: \(error.localizedDescription)"
                    }
                }
                isLoadingSubagent = false
                if isRunning { try? await Task.sleep(for: Self.subagentRefreshInterval) }
            }
        }
    }

    package static let subagentRefreshInterval: Duration = .seconds(2)

    /// The agent's tool calls that follow the given message, or precede every message when nil.
    package func subagentToolCalls(after messageID: String?, in history: ConversationHistory) -> [ConversationActivity] {
        history.timelineActivities.filter { $0.afterMessageID == messageID }
    }

    package func subagentConversation(_ activity: ConversationActivity) -> some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 0, align: "leading", fill: "window"), common: AtomCommon(fillWidth: true, fillHeight: true)) {
            AtomStack(props: StackProps(axis: "h", spacing: 12), common: AtomCommon(paddingX: 20, paddingY: 14)) {
                AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: "Return to the parent conversation"), action: {
                    subagentRefresh?.cancel()
                    selectedSubagent = nil
                    subagentHistory = nil
                }) {
                    AtomLabel(props: LabelProps(text: "Back", icon: PHIcon.arrowLeft.name))
                }
                .accessibilityIdentifier("subagent-back-button")
                AtomText(props: TextProps(text: activity.title, size: 14, weight: "semibold"))
                AtomSpacer()
                AtomText(props: TextProps(text: "Read only", size: 11, color: "secondary"))
            }
            transcriptRule(opacity: 0.08)
            if isLoadingSubagent {
                AtomStack(props: StackProps(spacing: 6), common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "center")) {
                    AtomSpinner(props: SpinnerProps(size: "regular"))
                    AtomText(props: TextProps(text: "Loading agent conversation…"))
                }
            } else if let subagentError {
                AtomText(props: TextProps(text: subagentError, color: "secondary"), common: AtomCommon(padding: 24))
            } else if let subagentHistory {
                AtomScroll(props: ScrollProps(directContent: true)) {
                    AtomStack(common: AtomCommon(fillWidth: true, frameAlign: "center")) {
                        AtomStack(common: AtomCommon(maxWidth: 820, padding: 24)) {
                            AtomStack(props: StackProps(spacing: 16, align: "leading", lazy: true)) {
                                PHForEach(subagentToolCalls(after: nil, in: subagentHistory)) { activity in
                                    ToolCallTimelineRow(activity: activity, expansion: toolCallExpansion)
                                }
                                PHForEach(subagentHistory.messages) { message in
                                    messageBubble(message)
                                    PHForEach(subagentToolCalls(after: message.id, in: subagentHistory)) { activity in
                                        ToolCallTimelineRow(activity: activity, expansion: toolCallExpansion)
                                    }
                                }
                                if subagentHistory.messages.isEmpty && subagentHistory.timelineActivities.isEmpty {
                                    AtomText(props: TextProps(text: "No conversation content is available yet.", color: "secondary"), common: AtomCommon(padding: 20))
                                }
                            }
                        }
                    }
                    .hoverRevealScrollers()
                }
                .accessibilityIdentifier("subagent-conversation-scroll-view")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagent-conversation-panel")
    }
}
