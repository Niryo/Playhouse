import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

extension TaskConversationView {
    package var conversation: some PHView {
        PHGeometryReader { viewport in
            #if PLAYHOUSE_TRANSCRIPT_BENCHMARK
            let _ = TranscriptBenchmarkHooks.install(self)
            #endif
            let scroll = transcriptScroll
            let showsPageAnchors = showsChatPageAnchors(transcriptWidth: viewport.size.width)
            let isBrowsingEarlier = isBrowsingEarlierMessages
            AtomOverlay(props: OverlayProps(align: "bottom", group: false)) {
                AtomOverlay(props: OverlayProps(align: "topLeading", group: false)) {
                    AtomOverlay(props: OverlayProps(align: "leading", group: false)) {
                        PHScrollView {
                            let leadingGoalEntries = goalAchievementTimelineEntries.filter {
                                $0.afterMessageID == GoalAchievementTimelineEntry.beforeFirstMessageID
                            }
                            // Worked out once per pass rather than once per row: each walks the whole transcript, and
                            // every row of it is rebuilt whenever the transcript's width changes, as while resizing the chat.
                            let renderedMessages = renderedConversationMessages
                            let rowContext = makeTranscriptRowContext(rendered: renderedMessages)
                            // One layout holds every row, so it knows where each message is the moment it lays
                            // out, which is what `TranscriptScrollController` positions the viewport from. Only
                            // the messages near the viewport render; the rest are boxes of their measured height.
                            // The rows make room for the floating todo card rather than run under it.
                            let todosInset = TaskTodosLayout.transcriptInset(clearance: todosClearance, transcriptWidth: viewport.size.width)
                            AtomStack(common: AtomCommon(fillWidth: true, frameAlign: "center", paddingLeading: Double(todosInset))) {
                                AtomStack(common: AtomCommon(paddingY: Double(Self.conversationVerticalPadding))) {
                                    TranscriptLayout(
                                        spacing: Self.transcriptRowSpacing,
                                        minimumLatestTurnHeight: max(0, viewport.size.height - Self.conversationVerticalPadding - Self.latestTurnTopMargin),
                                        geometry: scroll.geometry
                                    ) {
                                        if !messages.isEmpty {
                                            PHForEach(leadingGoalEntries) { entry in
                                                goalAchievementTimelineRow(entry)
                                                    .id(entry.id)
                                            }
                                            PHForEach(providerBoundaries.filter { $0.afterMessageID == nil }) { boundary in
                                                providerBoundaryRow(boundary)
                                            }
                                            TranscriptMessageRows(
                                                ids: renderedMessages.map(\.id),
                                                signatures: transcriptRowSignatures(renderedMessages, context: rowContext),
                                                rowInputs: transcriptRowInputs(renderedMessages, context: rowContext),
                                                latestTurnStartID: rowContext.latestTurnStartID,
                                                virtualizer: scroll.virtualizer,
                                                pinnedIDs: Set([
                                                    renderedMessages.last?.id, rowContext.activityDisclosureAnchorID,
                                                    annotationSelection?.messageID, currentTextSelection?.messageID,
                                                ].compactMap { $0 }),
                                                latestTurnLeadingRows: { index in
                                                    PHAnyView(transcriptLeadingRows(for: renderedMessages[index], context: rowContext))
                                                },
                                                row: { index in
                                                    // One message's rows measure as one box.
                                                    PHAnyView(AtomStack(props: StackProps(axis: "v", spacing: Double(Self.transcriptRowSpacing), align: "leading")) {
                                                        transcriptRows(for: renderedMessages[index], context: rowContext)
                                                    })
                                                }
                                            )
                                            // What belongs to the newest turn waits below an earlier chat page
                                            // the reader jumped to.
                                            if !isBrowsingEarlier {
                                                PHForEach(liveChatPageRecalls(inlineToolIDs: rowContext.inlineToolIDs)) { activity in
                                                    if let pageID = activity.recalledChatPageID {
                                                        ChatPageRecallRow(activityID: activity.id, pageID: pageID)
                                                    }
                                                }
                                                if shouldShowActivityDisclosure, activityDisclosureAnchorID == nil {
                                                    activityList(context: rowContext)
                                                }
                                            }
                                        } else {
                                            // Until the first history read lands the conversation is not known to be
                                            // empty, so it shows that it is loading rather than the empty prompt. A new
                                            // task has nothing to read: it shows its empty state at once.
                                            if !hasLoadedConversation && !isNewTask {
                                                ConversationHistoryLoadingIndicator()
                                            } else if activeGoal?.status != "complete" && (isNewTask || !isLoadingHistory) {
                                                PHForEach(parallelChatPlaceholders.filter { $0.anchorTurnID == nil }) { placeholder in
                                                    ParallelChatPlaceholderRow(bubbleID: placeholder.id, prompt: placeholder.prompt)
                                                        .id("parallel-chat-placeholder-\(placeholder.id.uuidString)")
                                                }
                                                emptyConversationPlaceholder
                                            }
                                            if shouldShowActivityDisclosure {
                                                activityList(context: rowContext)
                                            }
                                            PHForEach(providerBoundaries) { boundary in
                                                providerBoundaryRow(boundary)
                                            }
                                            PHForEach(leadingGoalEntries) { entry in
                                                goalAchievementTimelineRow(entry)
                                                    .id(entry.id)
                                            }
                                        }
                                        if !isBrowsingEarlier {
                                            if let request = userInputRequest, request.threadID == task.activeConversationID {
                                                AtomStack(common: AtomCommon(maxWidth: 620, frameAlign: "leading")) {
                                                    userInputForm(request)
                                                }
                                                .accessibilityIdentifier("conversation-user-input-request")
                                            }

                                            if let activeProcess {
                                                activityRow(activeProcess, compact: true)
                                            }
                                            PHForEach(activeSubagents) { activity in
                                                subagentTimelineRow(activity)
                                            }
                                            PHForEach(activities.filter { $0.isContextCompaction && $0.timelineOrder == nil }) { activity in
                                                contextCompactionTimelineRow(activity)
                                            }
                                            if isDisplayingActiveResponse && activities.contains(where: { $0.isActive && Self.isToolActivity($0) }) {
                                                thinkingRow
                                            }
                                        }
                                    }
                                }
                                // Keep row widths stable while the page labels slide out.
                                .modifier(ChatPageAnchorsPushedRows(push: chatPageAnchorsPush))
                            }
                            .hoverRevealScrollers()
                            .transcriptScroll(
                                scroll,
                                layoutTop: Self.conversationVerticalPadding,
                                latestTurnMargin: Self.latestTurnTopMargin,
                                rendersTranscriptEnd: !isBrowsingEarlier,
                                handlers: transcriptScrollHandlers
                            )
                        }
                        .accessibilityIdentifier("conversation-scroll-view")
                        .accessibilityValue(hasLoadedConversation
                            ? "Showing \(isBrowsingEarlier ? "earlier" : "latest") \(renderedConversationMessages.count) of \(storedConversationMessageCount) messages"
                            : "Loading conversation history")
                    } overlay: {
                        chatPageAnchorsOverlay(showsLabels: showsPageAnchors, transcriptWidth: viewport.size.width)
                    }
                } overlay: {
                    // Outside the scroll view, so the agent's todos stay put while the transcript scrolls.
                    // The overlay reads the todos itself, so their changes redraw only the card.
                    if let boardTask = task as? BoardTask {
                        TaskTodosOverlay(task: boardTask, inPane: isPluginPageChat, transcriptSize: viewport.size)
                    }
                }
                .onPreferenceChange(TaskTodosClearanceKey.self) { clearance in
                    if clearance != todosClearance { todosClearance = clearance }
                }
            } overlay: {
                jumpToLatestButton
            }
            .preference(key: ChatPageAnchorsPushKey.self, value: showsPageAnchors ? ChatPageAnchorsLayout.pushWidth : 0)
            .onChange(of: offersChatPageAnchors(transcriptWidth: viewport.size.width)) { _, offers in
                // Labels slid out before the chat grew too narrow for them stay folded when it widens,
                // and the parts that vanished under the pointer no longer count as hovered.
                if !offers {
                    resetChatPageAnchorsHover()
                }
            }
            .onChange(of: isLoadingHistory) { _, isLoading in
                // Every completed history load reopens on the newest turn,
                // including reloads that leave the messages unchanged.
                guard !isLoading else { return }
                presentLatestConversationTurn()
                #if PLAYHOUSE_TRANSCRIPT_BENCHMARK
                TranscriptBenchmarkHooks.historyApplied?(storedConversationMessageCount)
                #endif
            }
            .onChange(of: messages.count) { _, _ in
                presentNewlySentQuestion()
            }
            .onChange(of: isResponding) { _, isResponding in
                if isResponding { scroll.followIfAtBottom() }
            }
            .task(id: latestActiveProcess?.id) {
                // An operation earns its own row only once it has run for a moment.
                try? await Task.sleep(for: .seconds(Self.activeProcessSettleDelay))
                guard !Task.isCancelled else { return }
                settledActiveProcessID = latestActiveProcess?.id
            }
            .onChange(of: userInputRequest?.id) { _, requestID in
                // The question form sits below the latest message; bring it into view
                // whether it arrives with the history or later from the daemon.
                guard requestID != nil, !isLoadingHistory else { return }
                if isBrowsingEarlierMessages { returnToLatestMessages() }
                scroll.pin(.bottom, animated: true)
            }
        }
    }

    /// Shown in place of the transcript while the conversation has no messages.
    package var emptyConversationPlaceholder: some PHView {
        AtomStack(common: AtomCommon(paddingX: 30, paddingY: 38)) {
            AtomStack(props: StackProps(axis: "v", spacing: 0), common: AtomCommon(minHeight: 280, fillWidth: true, frameAlign: "center")) {
                if task.isStandaloneChat || task.authoringPluginID != nil {
                    // A chat has no repository to name, so the placeholder keeps only
                    // its prompt. The leading spacer balances the trailing one that
                    // the title would otherwise have pushed against.
                    AtomSpacer(props: SpacerProps(minLength: 0))
                } else {
                    AtomText(props: TextProps(text: emptyConversationRepositoryTitle, size: 30, weight: "bold", color: emptyConversationRepositoryTitleColor, lineLimit: 2, align: "center"))
                        .accessibilityLabel(emptyConversationRepositoryTitle)
                        .accessibilityIdentifier("empty-conversation-repository-title")
                    AtomSpacer(props: SpacerProps(minLength: 58))
                }
                if showsEmptyConversationAddRepositoryPrompt {
                    emptyConversationAddRepositoryPrompt
                } else {
                    emptyConversationModelPrompt
                }
                AtomSpacer(props: SpacerProps(minLength: 28))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("empty-conversation")
        }
    }

    /// A repository task with nothing selected teaches the picker: the empty state's + opens the
    /// same Add repository hint as the header's + button.
    package var showsEmptyConversationAddRepositoryPrompt: Bool {
        !isReadOnly && !task.isStandaloneChat && task.authoringPluginID == nil
            && emptyConversationRepositoryNames.isEmpty
    }

    package var emptyConversationAddRepositoryPrompt: some PHView {
        EmptyConversationAddRepositoryPrompt(action: showRepositoryPicker)
    }

    package var emptyConversationModelPrompt: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 14)) {
            AtomIcon(props: IconProps(name: PHIcon.bubbleLeftAndBubbleRight.name, size: 29, weight: "regular", color: "accent"), common: AtomCommon(opacity: 0.8))
                .accessibilityLabel("Conversation")
            AtomText(props: TextProps(text: task.authoringPluginID != nil ? "Describe your plugin in the prompt below." : "Send a message to \(provider.assistantLabel(modelName: promptModelName)).", size: 14, weight: "medium", color: "secondary"))
                .accessibilityLabel(task.authoringPluginID != nil ? "Describe your plugin in the prompt below." : "Send a message to \(provider.assistantLabel(modelName: promptModelName)).")
                .accessibilityIdentifier("model-prompt")
            if task.authoringPluginID != nil {
                emptyConversationPluginDetails
            }
        }
    }

    /// The choices the plugin editor started from, which the user can change by asking the agent.
    package var emptyConversationPluginDetailRows: [(id: String, label: String, value: String)] {
        let chat = task as? StandaloneChat
        var rows: [(id: String, label: String, value: String)] = []
        if let name = chat?.pluginAuthoringName { rows.append(("name", "Name", name)) }
        if let rawPlacement = task.authoringPluginPlacement {
            rows.append(("placement", "Placement", PluginPlacement(rawValue: rawPlacement)?.title ?? rawPlacement))
        }
        if let rawPresentation = chat?.pluginAuthoringPresentation {
            rows.append(("presentation", "Opens as", PluginPresentation(rawValue: rawPresentation)?.title ?? rawPresentation))
        }
        return rows
    }

    package var emptyConversationPluginDetails: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 12), common: AtomCommon(maxWidth: 360)) {
            if !emptyConversationPluginDetailRows.isEmpty {
                AtomStack(
                    props: StackProps(axis: "v", spacing: 6, align: "leading", fill: "primary", fillOpacity: 0.05, cornerRadius: 8, textSize: 13),
                    common: AtomCommon(paddingX: 16, paddingY: 12)
                ) {
                    PHForEach(emptyConversationPluginDetailRows, id: \.id) { row in
                        AtomStack(props: StackProps(axis: "h", spacing: 14, align: "baseline")) {
                            AtomText(props: TextProps(text: row.label, color: "secondary"), common: AtomCommon(width: 72, frameAlign: "trailing"))
                            AtomText(props: TextProps(text: row.value, weight: "medium", lineLimit: 1, truncation: "tail"))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(row.label): \(row.value)")
                        .accessibilityIdentifier("plugin-detail-\(row.id)")
                    }
                }
            }
            AtomText(props: TextProps(text: "Want to change any of these, even the name? Just ask in your prompt.", size: 12, color: "tertiary", align: "center"))
                .accessibilityIdentifier("plugin-details-change-hint")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugin-details")
    }

    /// Space between the transcript's rows, and between the rows of one message.
    package static let transcriptRowSpacing: CGFloat = 16
    package static let conversationVerticalPadding: CGFloat = 24
    /// Space kept above the newest question when it is pinned to the top of the viewport.
    package static let latestTurnTopMargin: CGFloat = 12

    /// The selected repositories' names, or the Git roots' names for a task without worktrees.
    package var emptyConversationRepositoryNames: [String] {
        let repositoryNames = task.repositoryWorktrees.map {
            URL(fileURLWithPath: $0.repositoryPath).lastPathComponent
        }
        guard repositoryNames.isEmpty else { return repositoryNames }
        // A new task opens before its saved repositories are attached; naming them meanwhile
        // keeps the empty state from flashing "No repository selected" first.
        if isApplyingSavedRepositories {
            let savedNames = validLastSelectedRepositoryURLs.map(\.lastPathComponent)
            if !savedNames.isEmpty { return savedNames }
        }
        return task.workspaceRootPaths.compactMap { path in
            let repositoryURL = URL(fileURLWithPath: path, isDirectory: true)
            let gitMarker = repositoryURL.appendingPathComponent(".git")
            guard FileManager.default.fileExists(atPath: gitMarker.path) else { return nil }
            return repositoryURL.lastPathComponent
        }
    }

    package var emptyConversationRepositoryTitle: String {
        let repositoryNames = emptyConversationRepositoryNames
        return repositoryNames.isEmpty ? "No repository selected" : repositoryNames.joined(separator: " · ")
    }

    package var emptyConversationRepositoryTitleColor: String {
        colorScheme == .dark ? "orange" : "#2E4FAD"
    }

    package var activeSubagents: [ConversationActivity] {
        activities.filter { $0.isSubagent && $0.isActive }
    }

    /// Tool calls shown in the timeline, keyed by the message each followed. Earlier turns show
    /// every call after its message. The latest turn keeps the calls made before its first reply
    /// in Working for, which sits above that reply, and shows each later call after the reply or
    /// steer it followed, so a call never renders above a message written before it. Once the
    /// turn finishes and its progress folds into Worked for, its calls fold in with it.
    package var inlineToolCalls: (byMessageID: [String: [ConversationActivity]], ids: Set<String>) {
        var byMessageID: [String: [ConversationActivity]] = [:]
        var ids = Set<String>()
        let latestTurnID = latestConversationTurnID
        if !timelineActivities.isEmpty {
            let turnByMessageID = turnIDsByMessageID
            for activity in timelineActivities where activity.isTimelineToolCall {
                guard let anchor = activity.afterMessageID, let turnID = turnByMessageID[anchor],
                      turnID != latestTurnID, ids.insert(activity.id).inserted else { continue }
                byMessageID[anchor, default: []].append(activity)
            }
        }
        // A standalone running operation keeps its own row at the bottom of the turn.
        let activeProcessID = activeProcess?.id
        let latestCalls = activities.filter { $0.isTimelineToolCall && $0.afterMessageID != nil && $0.id != activeProcessID }
        guard !latestCalls.isEmpty, let disclosureAnchorID = activityDisclosureAnchorID else { return (byMessageID, ids) }
        let shown = conversationMessages
        guard let disclosureIndex = shown.firstIndex(where: { $0.id == disclosureAnchorID }) else { return (byMessageID, ids) }
        let anchorsBelowDisclosure = Set(shown[disclosureIndex...].map(\.id))
        for activity in latestCalls {
            guard let anchor = activity.afterMessageID, anchorsBelowDisclosure.contains(anchor),
                  ids.insert(activity.id).inserted else { continue }
            byMessageID[anchor, default: []].append(activity)
        }
        return (byMessageID, ids)
    }

    private var turnIDsByMessageID: [String: String] {
        Dictionary(messages.compactMap { message in message.turnID.map { (message.id, $0) } }, uniquingKeysWith: { $1 })
    }

    /// How many calls history left out, by where the ones it returned show: an earlier turn's
    /// after each message, and the latest turn's, which are its first ones, above the first call
    /// shown, in Working for or after a reply.
    package func omittedToolCalls(
        inlineTools: (byMessageID: [String: [ConversationActivity]], ids: Set<String>)
    ) -> (byMessageID: [String: Int], inDisclosure: Int) {
        guard omittedActivityCount > 0 || !toolCallCounts.isEmpty else { return ([:], 0) }
        let turnByMessageID = turnIDsByMessageID
        let latestTurnID = latestConversationTurnID
        var byMessageID: [String: Int] = [:]
        for (messageID, count) in toolCallCounts where turnByMessageID[messageID] != latestTurnID {
            let omitted = count - (inlineTools.byMessageID[messageID]?.count ?? 0)
            if omitted > 0 { byMessageID[messageID] = omitted }
        }
        guard omittedActivityCount > 0 else { return (byMessageID, 0) }
        let activeProcessID = activeProcess?.id
        let showsCallsInDisclosure = activities.contains {
            $0.isTimelineToolCall && $0.id != activeProcessID && !inlineTools.ids.contains($0.id)
        }
        let firstWithCalls = showsCallsInDisclosure ? nil : conversationMessages.first {
            turnByMessageID[$0.id] == latestTurnID && inlineTools.byMessageID[$0.id] != nil
        }
        guard let firstWithCalls else { return (byMessageID, omittedActivityCount) }
        byMessageID[firstWithCalls.id] = omittedActivityCount
        return (byMessageID, 0)
    }

    /// The standalone chat's page recalls in the latest turn. They render as their own lines the
    /// moment the call is seen instead of waiting inside the collapsed work disclosure.
    private func liveChatPageRecalls(inlineToolIDs: Set<String>) -> [ConversationActivity] {
        guard task.isStandaloneChat else { return [] }
        return activities.filter { $0.recalledChatPageID != nil && !inlineToolIDs.contains($0.id) }
    }

    /// How long a live operation runs, in seconds, before it leaves the activity list for its own row.
    /// The row counts elapsed time in whole seconds, so an operation shorter than one has nothing
    /// for it to show that the list doesn't.
    package static let activeProcessSettleDelay: TimeInterval = 1

    /// The latest live operation on its own, once it has run for `activeProcessSettleDelay`: since its start
    /// when that is known, as for a reopened task's long command, else since this window saw it.
    /// A provider can report an operation's start and end together (Codex reports the commands
    /// of a code cell once they ran, and a backlog of events arrives at once), and a row for each
    /// would flash Running and vanish before it could be read. Until then it waits in the list.
    package var activeProcess: ConversationActivity? {
        guard let process = latestActiveProcess else { return nil }
        let hasRunLongEnough = process.startedAt.map {
            Date().timeIntervalSince($0) >= Self.activeProcessSettleDelay
        } ?? false
        guard process.id == settledActiveProcessID || hasRunLongEnough else { return nil }
        // Agents and compactions have their own sections. Check adjacency in the tool list.
        let calls = activities.filter(\.isTimelineToolCall)
        if let index = calls.firstIndex(where: { $0.id == process.id }) {
            let neighbors = [index - 1, index + 1].filter { calls.indices.contains($0) }
            if neighbors.contains(where: { ToolCallRun.canGroup(calls[$0], with: process) }) { return nil }
        }
        return process
    }

    /// Keep the latest live non-agent operation in the conversation timeline.
    /// Earlier live operations remain available in the expanded activity list.
    package var latestActiveProcess: ConversationActivity? {
        activities
            .filter { !$0.isSubagent && !$0.isContextCompaction && $0.isActive && $0.recalledChatPageID == nil }
            .enumerated()
            .max { left, right in
                let leftOrder = left.element.timelineOrder ?? left.offset
                let rightOrder = right.element.timelineOrder ?? right.offset
                return leftOrder < rightOrder
            }?
            .element
    }

    // Delegation and chat recalls have their own progress presentation.
    private static func isToolActivity(_ activity: ConversationActivity) -> Bool {
        !activity.isAgentDelegation && !activity.isContextCompaction && activity.recalledChatPageID == nil
    }

    @PHViewBuilder
    package func activityList(context: TranscriptRowContext) -> some PHView {
        if isDisplayingActiveResponse && progressMessageIDs.isEmpty && activities.allSatisfy(\.isContextCompaction) {
            thinkingRow
        } else {
            activityDisclosure(context: context)
        }
    }

    private func activityDisclosure(context: TranscriptRowContext) -> some PHView {
        // Working for stays open while the turn runs; the final answer folds it into Worked for.
        let isExpanded = activityExpansionOverride ?? isDisplayingActiveResponse
        return AtomStack(props: StackProps(axis: "v", spacing: 8, align: "leading")) {
            AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: "Show or hide activity details"), action: {
                phWithAnimation(.easeInOut(duration: 0.16)) {
                    activityExpansionOverride = !isExpanded
                }
            }) {
                activityDisclosureButtonLabel(isExpanded: isExpanded)
            }
            .accessibilityValue(isExpanded ? "Expanded, down chevron" : "Collapsed, right chevron")
            .accessibilityHint("Shows progress messages and activity details.")
            .accessibilityIdentifier("codex-activity-disclosure")

            AtomDivider(common: AtomCommon(opacity: 0.32))
                .accessibilityElement()
                .accessibilityLabel("Separator between work duration and response")

            if isExpanded {
                let activeProcessID = activeProcess?.id
                let expandedActivities = activities.filter {
                    $0.isTimelineToolCall && $0.id != activeProcessID && !context.inlineToolIDs.contains($0.id)
                        && !(task.isStandaloneChat && $0.recalledChatPageID != nil)
                }
                let completedAgentActivities = activities.filter { $0.isSubagent && !$0.isActive }
                let progress = progressMessages
                AtomStack(props: StackProps(axis: "v", spacing: 7, align: "leading"), common: AtomCommon(paddingTop: 6)) {
                    if !progress.isEmpty {
                        AtomText(props: TextProps(text: "Progress", size: 10, weight: "semibold", color: "secondary"), common: AtomCommon(paddingTop: 4))
                        PHForEach(progress) { message in
                            AtomStack(
                                props: StackProps(axis: "v", spacing: 6, align: "leading", fill: "panel", cornerRadius: 8),
                                common: AtomCommon(fillWidth: true, frameAlign: "leading", padding: 9)
                            ) {
                                AtomMarkdown(
                                    props: MarkdownProps(text: Self.displayableAssistantText(message.text), size: 12, color: "text", selectable: true),
                                    common: AtomCommon(testID: "codex-progress-message-\(message.id)", fixedHeight: true)
                                )
                                if let usage = message.callTokenUsage {
                                    CallTokenUsageLine(itemID: message.id, usage: usage)
                                }
                            }
                        }
                    }
                    if context.omittedToolCalls.inDisclosure > 0 {
                        omittedToolCallsNote(count: context.omittedToolCalls.inDisclosure, testID: "codex-activity-omitted-tool-calls")
                    }
                    ToolCallGroups(
                        activities: expandedActivities,
                        identifierPrefix: "codex-activity-tool-group",
                        expansion: toolCallExpansion,
                        loadCalls: { activity, offset in
                            try await conversationManager.toolCalls(taskID: task.id, activity: activity, offset: offset)
                        }
                    ) { activity in
                        activityRow(activity)
                    }
                    if !completedAgentActivities.isEmpty {
                        AtomText(props: TextProps(text: "Agents used", size: 10, weight: "semibold", color: "secondary"), common: AtomCommon(paddingTop: 4))
                        // Like a run of tool calls, several agents fold into one line naming how many.
                        if completedAgentActivities.count == 1, let activity = completedAgentActivities.first {
                            subagentTimelineRow(activity)
                        } else {
                            CallGroupDisclosure(
                                // Keyed by the turn, so the reader's choice holds as more agents finish.
                                id: "codex-activity-agent-group-\(latestConversationTurnID ?? "latest")",
                                activities: completedAgentActivities,
                                noun: "agents",
                                expansion: toolCallExpansion
                            ) { activity in
                                subagentTimelineRow(activity)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("codex-activity-details")
            }
        }
    }

    /// Says how many earlier calls history left out here: of a very long turn's it returns only the newest.
    package func omittedToolCallsNote(count: Int, testID: String) -> some PHView {
        AtomText(
            props: TextProps(
                text: count == 1 ? "1 earlier tool call isn't shown" : "\(count.formatted()) earlier tool calls aren't shown",
                size: 12, color: "secondary"
            ),
            common: AtomCommon(testID: testID)
        )
    }

    /// Shows that the turn is waiting for output or running tools.
    package var thinkingRow: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 7)) {
            AtomSpinner(props: SpinnerProps(size: "small"))
            AtomText(props: TextProps(text: "Thinking…", size: 12, weight: "medium", color: "secondary"))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thinking…")
        .accessibilityIdentifier("codex-activity-thinking")
    }

    /// Composed only of plugin atoms (Plugins/Atoms).

    /// The notices above the composer, composed only of plugin atoms (Plugins/Atoms).
    @PHViewBuilder
    package var composerNotices: some PHView {
        if let actionNotice {
            AtomLabel(props: LabelProps(text: actionNotice, icon: PHIcon.handRaisedFill.name, size: 11, weight: "medium", color: "orange"), common: AtomCommon(testID: "codex-action-notice"))
        }
        if let providerNotice {
            AtomLabel(props: LabelProps(text: providerNotice, icon: PHIcon.arrowTriangleSwap.name, size: 11, weight: "medium", color: "secondary"), common: AtomCommon(testID: "provider-capabilities-notice", fixedHeight: true))
        }
        if let errorMessage {
            AtomLabel(props: LabelProps(text: errorMessage, icon: PHIcon.exclamationmarkTriangleFill.name, size: 11, weight: "medium", color: "red"), common: AtomCommon(fixedHeight: true))
                .accessibilitySummary(errorMessage, id: "codex-chat-error")
        }
    }

    /// Follow-ups waiting for the active turn, composed only of plugin atoms (Plugins/Atoms).
    package var queuedFollowUpList: some PHView {
        AtomPanel(
            props: PanelProps(spacing: 0, fill: "primary", fillOpacity: 0.08, cornerRadius: 18, stroke: "primary", strokeOpacity: 0.08),
            common: AtomCommon(testID: "queued-follow-ups", padding: 0)
        ) {
            PHForEach(waitingFollowUps) { queued in
                queuedFollowUpRow(queued)
            }
        }
    }

    package func queuedFollowUpRow(_ queued: QueuedConversationMessage) -> some PHView {
        let id = queued.id.uuidString
        let isEditing = editingQueuedMessageID == queued.id
        return AtomStack(props: StackProps(axis: "h", spacing: 10, group: true), common: AtomCommon(testID: "queued-message-\(id)", paddingX: 14, paddingY: 8)) {
            AtomIcon(props: IconProps(name: PHIcon.textLineFirstAndArrowtriangleForward.name, size: 13, weight: "medium", color: "secondary"))
            if isEditing {
                AtomTextField(
                    props: TextFieldProps(text: queued.text, placeholder: "Follow-up", autoFocus: true, style: "plain", size: 14),
                    common: AtomCommon(testID: "queued-message-edit-field-\(id)", label: "Edit follow-up", fillWidth: true),
                    onChange: { queuedMessageEditText = $0 },
                    onSubmit: { saveQueuedMessageEdit(queued) },
                    onEscape: { editingQueuedMessageID = nil }
                )
                queuedRowIconButton(PHIcon.xmark, testID: "cancel-queued-message-edit-\(id)", label: "Cancel editing") {
                    editingQueuedMessageID = nil
                }
                queuedRowIconButton(
                    PHIcon.checkmark, testID: "save-queued-message-edit-\(id)", label: "Save follow-up",
                    disabled: queuedMessageEditText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (queued.imageDataURLs ?? []).isEmpty
                ) { saveQueuedMessageEdit(queued) }
            } else {
                AtomText(props: TextProps(text: queued.text, size: 14, lineLimit: 1), common: AtomCommon(testID: "queued-message-text-\(id)", fillWidth: true))
                if let imageCount = queued.imageDataURLs?.count, imageCount > 0 {
                    let description = imageCount == 1 ? "1 attached image" : "\(imageCount) attached images"
                    AtomLabel(props: LabelProps(text: "\(imageCount)", icon: PHIcon.photo.name, size: 12, color: "secondary"), common: AtomCommon(help: description))
                        .accessibilitySummary(description, id: "queued-message-images-\(id)")
                }
                if queued.state == .needsAction {
                    AtomText(props: TextProps(text: "Needs action", size: 12, color: "secondary"), common: AtomCommon(testID: "queued-message-needs-action-\(id)", label: "Follow-up needs your action"))
                    queuedRowIconButton(PHIcon.arrowClockwise, testID: "retry-queued-message-\(id)", label: "Retry follow-up") {
                        retryQueuedMessage(queued)
                    }
                } else {
                    AtomButton(
                        props: ButtonProps(style: "bordered", disabled: sendingAsyncQuestionID != nil, controlSize: "small"),
                        common: AtomCommon(testID: "steer-queued-message-\(id)", label: "Steer", help: "Send this follow-up to the active turn now"),
                        action: { steerQueuedMessage(queued) }
                    ) {
                        AtomLabel(props: LabelProps(text: "Steer", icon: PHIcon.arrowUp.name, size: 11, weight: "medium"))
                    }
                }
                queuedRowIconButton(PHIcon.pencil, testID: "edit-queued-message-\(id)", label: "Edit follow-up") {
                    beginEditingQueuedMessage(queued)
                }
                queuedRowIconButton(PHIcon.docOnDoc, testID: "copy-queued-message-\(id)", label: "Copy follow-up") {
                    Platform.services.copyToClipboard(queued.text)
                }
                queuedRowIconButton(PHIcon.trash, testID: "remove-queued-message-\(id)", label: "Remove follow-up", destructive: true) {
                    removeQueuedMessage(queued)
                }
            }
        }
    }

    /// One of a queued row's actions: a borderless icon with a hover capsule, whose label is
    /// also its tooltip.
    package func queuedRowIconButton(
        _ icon: PHIcon, testID: String, label: String, disabled: Bool = false, destructive: Bool = false, action: @escaping () -> Void
    ) -> some PHView {
        AtomButton(
            props: ButtonProps(style: "borderless", emphasis: 4, disabled: disabled, destructive: destructive),
            common: AtomCommon(testID: testID, label: label, help: label, width: 26, height: 26),
            action: action
        ) {
            AtomIcon(props: IconProps(name: icon.name, size: 13, weight: "medium", color: "secondary"))
        }
    }

    /// The active goal above the composer box, composed only of plugin atoms
    /// (Plugins/Atoms); a native timeline ticks its elapsed time.
    package func activeGoalRow(_ activeGoal: ThreadGoal) -> some PHView {
        let isPaused = activeGoal.status == "paused"
        // A Claude goal works only inside its session's turns (this window's own, or one it
        // follows); Codex reports the turn it starts.
        let progress = provider == .claude
            ? (isResponding || providerTurnIsActive ? "Working" : "Waiting")
            : conversationRuntime.snapshot.goal.turnStartedThreadID == task.codexThreadID
                ? "Work started" : (conversationRuntime.isTurnActive(threadID: task.codexThreadID ?? "") ? "Working" : "Waiting")
        return AtomPanel(
            props: PanelProps(fill: "primary", fillOpacity: 0.10, cornerRadius: 18, stroke: "primary", strokeOpacity: 0.08),
            common: AtomCommon(testID: "active-goal-progress-row", value: progress, padding: 0, paddingX: 14, paddingY: 10)
        ) {
            AtomStack(props: StackProps(axis: "h", spacing: 10)) {
                AtomIcon(props: IconProps(name: PHIcon.scope.name, size: 17, weight: "medium", color: "secondary"))
                AtomText(props: TextProps(text: "\(isPaused ? "Paused goal" : "Pursuing goal") \(activeGoal.objective)", size: 15, lineLimit: 1), common: AtomCommon(testID: "active-goal-title"))
                AtomSpacer(props: SpacerProps(minLength: 4))
                if let seconds = activeGoal.timeUsedSeconds {
                    PHTimelineView(.periodic(from: .now, by: 1)) { context in
                        AtomText(
                            props: TextProps(text: Self.goalDuration(goalElapsedTime(for: activeGoal, reportedSeconds: seconds)
                                + (activeGoal.status == "active" ? context.date.timeIntervalSince(goalStatusUpdatedAt) : 0)), color: "secondary"),
                            common: AtomCommon(testID: "goal-elapsed-time")
                        )
                    }
                }
                AtomButton(props: ButtonProps(destructive: true), common: AtomCommon(testID: "goal-clear-button", label: "Clear goal", help: "Clear goal"), action: { Task { await mutateGoal("clear") } }) {
                    AtomIcon(props: IconProps(name: PHIcon.trash.name))
                }
                AtomButton(
                    common: AtomCommon(testID: "goal-pause-resume-button", label: isPaused ? "Resume goal" : "Pause goal", help: isPaused ? "Resume goal" : "Pause goal"),
                    action: { Task { if isPaused { await resumeGoal(activeGoal) } else { _ = await mutateGoal("pause") } } }
                ) {
                    AtomIcon(props: IconProps(name: isPaused ? PHIcon.playFill.name : PHIcon.pause.name))
                }
                AtomButton(
                    common: AtomCommon(
                        testID: "goal-expand-button", label: isGoalExpanded ? "Collapse goal" : "Expand goal", value: isGoalExpanded ? "Expanded" : "Collapsed",
                        help: isGoalExpanded ? "Collapse goal" : "Expand goal", width: 30, height: 30
                    ),
                    action: { isGoalExpanded.toggle() }
                ) {
                    AtomIcon(props: IconProps(name: isGoalExpanded ? PHIcon.arrowDownRightAndArrowUpLeft.name : PHIcon.arrowUpLeftAndArrowDownRight.name))
                }
            }
        }
    }

    private var composerMenus: some PHView {
        ComposerDraftScope {
            // Zero-height anchor sends the menus up over the transcript.
            AtomOverlay(props: OverlayProps(align: "bottomLeading", group: false)) {
                AtomStack(common: AtomCommon(height: 0, fillWidth: true)) {}
            } overlay: {
                mentionMenu
                slashMenu
            }
            .onChange(of: typedMention?.location) { _, location in
                if location != dismissedMentionLocation { dismissedMentionLocation = nil }
            }
            .onChange(of: activeMention?.location) { _, location in
                mentionSelection = 0
                refreshMentionSuggestions()
                // Each new mention reads the catalog again, so it shows the latest recent mentions.
                if location != nil { Task { await loadMentions() } }
            }
            .onChange(of: activeMention?.query) { _, _ in
                mentionSelection = 0
                refreshMentionSuggestions()
            }
            .onChange(of: typedSlash?.location) { _, location in
                if location != dismissedSlashLocation { dismissedSlashLocation = nil }
                // Each new `/` reads the commands again, so they follow the plugins and the task's agent.
                if location != nil { Task { await loadSlashEntries() } }
            }
            .onChange(of: activeSlash?.query) { _, _ in slashSelection = 0 }
            .onChange(of: activeSlashCommand?.name) { _, name in
                // Each opening reads the list again, so it shows the latest servers, skills and plugins.
                if name != nil, let command = activeSlashCommand { Task { await loadSlashItems(command) } }
            }
            .onChange(of: pluginRegistry.plugins) { _, _ in
                if composerDraft.slashEntries != nil { Task { await loadSlashEntries() } }
            }
            // Read once the conversation is shown: the daemon builds both lists from the
            // skill, MCP and agent folders, and they would otherwise compete with the history.
            .task(id: hasLoadedConversation ? task.id : nil) {
                guard hasLoadedConversation else { return }
                await loadMentions()
                await loadSlashEntries()
            }
            .onChange(of: draft) { _, newValue in scheduleDraftAutosave(newValue) }
        }
    }

    package var composer: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 8, align: "leading"), common: AtomCommon(maxWidth: 820, fillWidth: true, paddingX: 28, paddingTop: 14, paddingBottom: 22)) {
            if !pendingImages.isEmpty {
                AtomScroll(props: ScrollProps(axis: "horizontal")) {
                    AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                        PHForEach(pendingImages) { attachment in
                            AtomStack(props: StackProps(axis: "z", align: "topTrailing")) {
                                AtomButton(
                                    common: AtomCommon(
                                        testID: "pending-chat-image-\(attachment.id)", label: "Open attached image",
                                        help: "Open image at full size"
                                    ),
                                    action: { selectedChatImage = attachment.image }
                                ) {
                                    if let preview = attachment.image {
                                        AtomImage(platformImage: preview, contentMode: "fill", cornerRadius: 8,
                                                  common: AtomCommon(width: 64, height: 52))
                                    } else {
                                        AtomStack(common: AtomCommon(width: 64, height: 52)) {
                                            AtomSpinner(props: SpinnerProps(size: "small"))
                                        }
                                        .task { await loadDraftPreview(id: attachment.id, url: attachment.dataURL) }
                                    }
                                }

                                AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: "Remove image"), action: {
                                    pendingImages.removeAll { $0.id == attachment.id }
                                    persistDraft()
                                }) {
                                    AtomIcon(props: IconProps(name: PHIcon.xmarkCircleFill.name, color: "white", secondaryColor: "black", secondaryOpacity: 0.7))
                                }
                                .accessibilityLabel("Remove image")
                                .accessibilityIdentifier("remove-pending-chat-image-\(attachment.id)")
                            }
                        }
                    }
                    .hoverRevealScrollers()
                }.accessibilityIdentifier("pending-chat-images")
            }
            composerNotices

            if !waitingFollowUps.isEmpty {
                queuedFollowUpList
            }
            if isPluginPageChat { pageChatToolbar }
            newChatPageControl
            ComposerDraftScope { promptSuggestionChip }

            AtomOverlay(props: OverlayProps(align: "top", group: false)) {
                ComposerView(model: composerModel, actions: composerActions, header: {
            recalledChatPageChips
            let pendingCommentCount = unsentAnnotations.count
            if pendingCommentCount > 0 {
                AtomOverlay(props: OverlayProps(align: "topTrailing", offsetX: 6, offsetY: -6, group: false)) {
                    AtomPanel(
                        props: PanelProps(fill: "primary", fillOpacity: 0.1, cornerRadius: 13, stroke: "primary", strokeOpacity: 0.08),
                        common: AtomCommon(padding: 0, paddingX: 12, paddingY: 8)
                    ) {
                        AtomLabel(
                            props: LabelProps(text: "\(pendingCommentCount) comment\(pendingCommentCount == 1 ? "" : "s")", icon: PHIcon.textBubble.name, size: 13, weight: "medium", color: "primary"),
                            common: AtomCommon(testID: "pending-comment-count", opacity: 0.82)
                        )
                    }
                } overlay: {
                    AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: "Discard comments"), action: discardPendingAnnotations) {
                        AtomIcon(props: IconProps(name: PHIcon.xmarkCircleFill.name, size: 14, color: "white", secondaryColor: "black", secondaryOpacity: 0.7))
                    }
                    .accessibilityLabel("Discard comments")
                    .accessibilityIdentifier("discard-pending-comments-button")
                }
            }

            if let activeGoal, activeGoal.status != "complete", !isReadOnly, provider.supportsGoals {
                activeGoalRow(activeGoal)
                if isGoalExpanded {
                    AtomText(
                        props: TextProps(text: activeGoal.objective, size: 13, color: "secondary"),
                        common: AtomCommon(testID: "active-goal-details", fillWidth: true, paddingX: 14)
                    )
                }
            }
                }, scheduleContent: { scheduleHint }, pluginActions: isReadOnly ? nil : PHAnyView(
                    PluginSlot(placement: .composerActions, props: pluginProps, actions: pluginActions, open: { openConversationPlugin = $0 }, add: startPluginTask)
                ), mentions: ChatEditorMentions(
                    handles: composerDraft.mentionHandles, edit: mentionEdit, onKey: handleComposerKey,
                    onEditingChange: { isComposerEditing = $0 }
                ), keyboardShortcuts: true, showsToolbar: showConversationControls, liveModelPicker: isAwaitingProviderInstall ? nil : { composerModelPicker }, liveDraft: { draft })
            } overlay: {
                composerMenus
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-composer")
        .environment(\.diagnosticComposerID, composerDraft.diagnosticID)
    }
}

/// The empty conversation's add-repository prompt: a standalone + like the header's, larger,
/// that lights up on hover, with its explanation below it.
private struct EmptyConversationAddRepositoryPrompt: PHView {
    let action: () -> Void
    @PHState private var isHovering = false

    var body: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 12)) {
            AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(help: "Add a repository"), action: action) {
                AtomStack(
                    props: StackProps(
                        fill: "accent", fillOpacity: isHovering ? 0.24 : 0.14, capsule: true,
                        stroke: "accent", strokeOpacity: isHovering ? 0.4 : 0.22
                    ),
                    common: AtomCommon(width: 44, height: 44)
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.plus.name, size: 18, weight: "semibold", color: "accent"))
                }
            }
            .phOnHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .accessibilityLabel("Add repository")
            .accessibilityIdentifier("empty-conversation-add-repository-button")
            AtomText(props: TextProps(text: "Add repositories to the task's context", size: 13, weight: "medium", color: "secondary", align: "center"))
                .accessibilityIdentifier("empty-conversation-add-repository-caption")
        }
    }
}

/// Stands in for the transcript while a conversation's first history read is under way. It shows
/// only once the read has taken a moment, so a conversation that opens quickly doesn't flash it.
private struct ConversationHistoryLoadingIndicator: PHView {
    static let delay: Duration = .milliseconds(300)
    @PHState private var isShown = false

    var body: some PHView {
        AtomStack(props: StackProps(axis: "z"), common: AtomCommon(minHeight: 280, fillWidth: true, frameAlign: "center")) {
            if isShown {
                AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                    AtomSpinner(props: SpinnerProps(size: "small"))
                    AtomText(props: TextProps(text: "Loading conversation…", size: 13, weight: "medium", color: "secondary"))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading conversation…")
                .accessibilityIdentifier("conversation-history-loading")
            }
        }
        .task {
            try? await Task.sleep(for: Self.delay)
            isShown = true
        }
    }
}

#if PLAYHOUSE_TRANSCRIPT_BENCHMARK
/// Lets `scripts/benchmark-transcript.sh`'s build drive the real transcript: it reports when the
/// history is shown and streams text through the same path a provider's deltas take. Compiled
/// only into that benchmark build.
@MainActor
package enum TranscriptBenchmarkHooks {
    package static weak var scroll: TranscriptScrollController?
    package static var board: KanbanBoardView?
    package static var back: (() -> Void)?
    package static var historyApplied: ((Int) -> Void)?
    package static var streamText: ((_ delta: String, _ messageID: String) -> Void)?

    static func install(_ view: TaskConversationView) {
        // The board keeps a hidden conversation panel built; it never stands in for the one on screen.
        guard !view.transcriptScroll.isKeptAliveHidden else { return }
        scroll = view.transcriptScroll
        back = view.saveAndBack
        streamText = { delta, messageID in
            view.applyStreamedUpdate(ConversationUpdate(type: "text_delta", text: delta), assistantMessageID: messageID)
        }
    }
}
#endif
