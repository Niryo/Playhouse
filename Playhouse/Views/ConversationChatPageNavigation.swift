import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// Messages left unloaded between a chat page the reader jumped to and the newest messages.
/// `messages` then holds the page's messages, this gap, and the newest messages after it.
package struct ConversationHistoryGap: Equatable {
    /// The last loaded message before the gap.
    package var afterMessageID: String
    package var storedMessageCount: Int

    package init(afterMessageID: String, storedMessageCount: Int) {
        self.afterMessageID = afterMessageID
        self.storedMessageCount = storedMessageCount
    }
}

/// Jumping to a standalone chat page reads that page's messages alone and renders a window
/// that starts there and ends before the newest message. The window grows as the reader
/// scrolls: older messages above it as in any conversation, newer ones below it here.
extension TaskConversationView {
    /// Messages read for the page a jump lands on.
    package static let chatPageWindowSize = 40
    /// Messages rendered right after a jump; more are revealed until they fill the viewport.
    package static let chatPageInitialMessageCount = 6
    /// Newer messages revealed at a time as the reader nears the newest rendered one.
    package static let newerConversationMessageBatchSize = 4
    /// Loaded messages left below the rendered window when the next newer page is read.
    package static let newerConversationMessagePrefetchCount = 20

    /// Where the gap sits in `allMessages`: the index of the last message before it.
    package func historyGapIndex(in allMessages: [ConversationMessage]) -> Int? {
        guard let historyGap,
              let index = allMessages.firstIndex(where: { $0.id == historyGap.afterMessageID }),
              index < allMessages.count - 1 else { return nil }
        return index
    }

    /// The last rendered index of a window that ends before the newest message, or nil when
    /// the window runs to the end of the transcript.
    package func renderedWindowEndIndex(in allMessages: [ConversationMessage], from startIndex: Int) -> Int? {
        guard renderedWindowEndID != nil || historyGap != nil else { return nil }
        // A window never renders across messages that are not loaded.
        let gapIndex = historyGapIndex(in: allMessages).flatMap { $0 >= startIndex ? $0 : nil }
        if let renderedWindowEndID,
           let endIndex = allMessages.firstIndex(where: { $0.id == renderedWindowEndID }),
           endIndex >= startIndex, endIndex < allMessages.count - 1 {
            return min(endIndex, gapIndex ?? endIndex)
        }
        return gapIndex
    }

    /// Whether the rendered window ends before the newest message, as after a jump to an
    /// earlier chat page. What belongs to the running turn is hidden until the reader returns.
    package var isBrowsingEarlierMessages: Bool {
        guard renderedWindowEndID != nil || historyGap != nil else { return false }
        let allMessages = conversationMessages
        guard let startIndex = allMessages.firstIndex(where: { $0.id == oldestRenderedMessageID }) else { return false }
        return renderedWindowEndIndex(in: allMessages, from: startIndex) != nil
    }

    /// Messages the conversation holds in all: loaded, before the loaded ones, and in the gap.
    package var storedConversationMessageCount: Int {
        conversationMessages.count + earlierStoredMessageCount + (historyGap?.storedMessageCount ?? 0)
    }

    /// The page the newest turn belongs to, which the next message continues or closes.
    package var activeChatPageID: String? {
        messages.last(where: { $0.turnID != nil })?.turnID.flatMap { chatPagesByTurnID[$0]?.id }
    }

    package func chatPageID(of message: ConversationMessage) -> String? {
        message.turnID.flatMap { chatPagesByTurnID[$0]?.id }
    }

    /// The first message of a page, when the loaded messages are known to hold it: the message
    /// before it is loaded too, or it opens the conversation.
    package func loadedChatPageStartID(_ pageID: String) -> String? {
        guard let index = messages.firstIndex(where: { chatPageID(of: $0) == pageID }) else { return nil }
        if index == 0 { return earlierStoredMessageCount == 0 ? messages[index].id : nil }
        // The message before it is not the one before it in the conversation across the gap.
        if let historyGap, messages[index - 1].id == historyGap.afterMessageID { return nil }
        return messages[index].id
    }

    /// Shows a page from its first message. A page whose start is not loaded is read on its
    /// own, without the messages between it and the newest ones.
    package func jumpToChatPage(_ page: StandaloneChatPage) {
        guard task.isStandaloneChat, hasLoadedConversation, !isLoadingHistory else { return }
        chatPageJumpCount += 1
        let jump = chatPageJumpCount
        chatPageAnchors.setCurrentPage(page.id)
        if let startID = loadedChatPageStartID(page.id) {
            chatPageAnchors.loadingPageID = nil
            presentChatPage(startingAt: startID)
            return
        }
        chatPageAnchors.loadingPageID = page.id
        Task { @MainActor in
            defer {
                if chatPageAnchors.loadingPageID == page.id { chatPageAnchors.loadingPageID = nil }
            }
            do {
                let window = try await conversationManager.history(
                    taskID: task.id, messageLimit: Self.chatPageWindowSize, chatPageID: page.id
                )
                // A later jump, or a return to the newest messages, overtook this read.
                guard jump == chatPageJumpCount, let startID = window.messages.first?.id else { return }
                mergeChatPageWindow(window)
                presentChatPage(startingAt: startID)
            } catch {
                guard jump == chatPageJumpCount else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Puts a page's messages above the newest ones, with a gap for what lies between them.
    /// A page read earlier is dropped first, so jumping around never accumulates pages.
    package func mergeChatPageWindow(_ window: ConversationHistory) {
        dropHistoryHead()
        var incoming = window.messages
        let tailStart = earlierStoredMessageCount
        let windowStart = window.earlierMessageCount ?? 0
        let loadedIDs = Set(messages.map(\.id))
        if let overlap = incoming.firstIndex(where: { loadedIDs.contains($0.id) }) {
            // The page runs into the loaded messages, so nothing is left unloaded between them.
            guard messages.first?.id == incoming[overlap].id else { return }
            incoming = Array(incoming[..<overlap])
        } else {
            let between = tailStart - windowStart - incoming.count
            if between > 0, let last = incoming.last {
                historyGap = ConversationHistoryGap(afterMessageID: last.id, storedMessageCount: between)
            } else if between < 0 {
                incoming = Array(incoming.prefix(max(0, incoming.count + between)))
            }
        }
        guard !incoming.isEmpty else { return }
        messages = incoming + messages
        earlierStoredMessageCount = windowStart
        mergeTimelineActivities(window)
        collapsedProgressTurnIDs.formUnion(Self.answeredTurnIDs(in: incoming))
        restoreAnnotations(from: messages, keepingPending: true)
    }

    /// Forgets the page read by a jump and the gap after it, leaving the newest messages.
    package func dropHistoryHead() {
        guard let gap = historyGap else { return }
        historyGap = nil
        guard let index = messages.firstIndex(where: { $0.id == gap.afterMessageID }), index < messages.count - 1 else { return }
        earlierStoredMessageCount += index + 1 + gap.storedMessageCount
        messages.removeFirst(index + 1)
        mergeTimelineActivities(nil)
    }

    /// Renders a window that starts at a page's first message and puts it at the top of the
    /// viewport. Only a few messages render at once; the rest follow as the reader scrolls.
    package func presentChatPage(startingAt startID: String) {
        if let gapIndex = historyGapIndex(in: messages),
           let index = messages.firstIndex(where: { $0.id == startID }), index > gapIndex {
            // The page is among the newest messages, so the one read earlier is not needed.
            dropHistoryHead()
        }
        let allMessages = conversationMessages
        guard let startIndex = allMessages.firstIndex(where: { $0.id == startID }) else { return }
        if startID == latestConversationTurnStartID {
            renderedWindowEndID = nil
            oldestRenderedMessageID = startID
            transcriptScroll.pin(.latestTurn)
            return
        }
        let lastIndex = historyGapIndex(in: allMessages) ?? allMessages.count - 1
        let endIndex = min(startIndex + Self.chatPageInitialMessageCount - 1, lastIndex)
        renderedWindowEndID = endIndex < allMessages.count - 1 ? allMessages[endIndex].id : nil
        oldestRenderedMessageID = startID
        transcriptScroll.pin(.row(startID))
        // The first messages can be shorter than the viewport.
        transcriptScroll.didRevealNewerRows()
    }

    /// Reveals the next few newer messages below a window that ends before the newest message,
    /// reading the ones in the gap before the reader reaches it. A window that reaches the
    /// newest message is an ordinary one again.
    package func revealNewerConversationMessages() {
        guard hasLoadedConversation, !isLoadingHistory else { return }
        let allMessages = conversationMessages
        guard let startIndex = allMessages.firstIndex(where: { $0.id == oldestRenderedMessageID }),
              let endIndex = renderedWindowEndIndex(in: allMessages, from: startIndex) else { return }
        let gapIndex = historyGapIndex(in: allMessages)
        if let gapIndex, gapIndex - endIndex < Self.newerConversationMessagePrefetchCount,
           !isLoadingNewerConversationMessages {
            isLoadingNewerConversationMessages = true
            let gapEdgeID = allMessages[gapIndex].id
            Task { @MainActor in
                let loaded = await loadNewerConversationMessages()
                isLoadingNewerConversationMessages = false
                // A reader who reached the gap meanwhile is waiting there.
                if loaded, renderedWindowEndID == gapEdgeID { revealNewerConversationMessages() }
            }
        }
        let lastIndex = gapIndex ?? allMessages.count - 1
        guard endIndex < lastIndex else { return }
        let newEndIndex = min(endIndex + Self.newerConversationMessageBatchSize, lastIndex)
        renderedWindowEndID = newEndIndex < allMessages.count - 1 ? allMessages[newEndIndex].id : nil
        transcriptScroll.didRevealNewerRows()
    }

    /// Reads the page of history just after the gap's start and places it there. Returns
    /// whether the gap changed.
    package func loadNewerConversationMessages() async -> Bool {
        guard let gap = historyGap else { return false }
        do {
            let page = try await conversationManager.history(
                taskID: task.id, messageLimit: Self.historyPageSize, afterMessageID: gap.afterMessageID
            )
            // A jump or a reload may have replaced the gap while this read ran.
            guard historyGap == gap, let gapIndex = historyGapIndex(in: messages) else { return false }
            // The window ends at the gap until the reader scrolls into what filled it.
            if renderedWindowEndID == nil { renderedWindowEndID = gap.afterMessageID }
            let tail = Array(messages[(gapIndex + 1)...])
            let tailIDs = Set(tail.map(\.id))
            var filling = page.messages
            var remaining = gap.storedMessageCount - filling.count
            if let overlap = filling.firstIndex(where: { tailIDs.contains($0.id) }) {
                filling = Array(filling[..<overlap])
                remaining = 0
            } else if remaining < 0 {
                filling = Array(filling.prefix(gap.storedMessageCount))
            }
            messages = Array(messages[...gapIndex]) + filling + tail
            if remaining > 0, let last = filling.last {
                historyGap = ConversationHistoryGap(afterMessageID: last.id, storedMessageCount: remaining)
            } else {
                historyGap = nil
            }
            mergeTimelineActivities(page)
            collapsedProgressTurnIDs.formUnion(Self.answeredTurnIDs(in: filling))
            restoreAnnotations(from: messages, keepingPending: true)
            return true
        } catch {
            // The message before the gap can be gone after history was rewritten.
            if (error as? BridgeCommandError)?.code == "not_found" {
                returnToLatestMessages()
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    /// Leaves an earlier chat page for the end of the transcript, at once.
    package func returnToLatestMessages() {
        let wasBrowsing = isBrowsingEarlierMessages
        chatPageJumpCount += 1
        chatPageAnchors.loadingPageID = nil
        renderedWindowEndID = nil
        dropHistoryHead()
        if wasBrowsing, let turnStartID = latestConversationTurnStartID {
            oldestRenderedMessageID = turnStartID
        }
        transcriptScroll.pin(.bottom)
    }

    /// Marks the page the reader scrolled to as the current one among the page labels.
    package func noteTopTranscriptRow(_ messageID: String) {
        markCurrentChatPage()
    }

    /// Also run when the pages are read, which can follow the transcript's first layout.
    package func markCurrentChatPage() {
        // The scroll controller keeps the top row, not a state of this view: the row changes as
        // the reader scrolls, and on GTK each change of a state lays out the whole conversation
        // again, whether or not anything reads it.
        guard task.isStandaloneChat, let messageID = transcriptScroll.topRowID,
              let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        // A message outside any page sits in the page of the messages before it.
        guard let pageID = messages[...index].reversed().lazy.compactMap({ chatPageID(of: $0) }).first else { return }
        chatPageAnchors.setCurrentPage(pageID)
    }

    /// Adds an earlier page to what the next message recalls and returns to the composer.
    package func recallChatPage(_ page: StandaloneChatPage) {
        if !recalledChatPages.contains(where: { $0.id == page.id }) {
            recalledChatPages.append(page)
        }
        returnToLatestMessages()
        isComposerFocused = true
    }

    /// The composer's note of each page the next message recalls, with a way to drop it.
    @PHViewBuilder
    package var recalledChatPageChips: some PHView {
        PHForEach(recalledChatPages, id: \.id) { page in
            AtomPanel(
                props: PanelProps(fill: "primary", fillOpacity: 0.1, cornerRadius: 13, stroke: "primary", strokeOpacity: 0.08),
                common: AtomCommon(padding: 0, paddingX: 12, paddingY: 8)
            ) {
                AtomStack(props: StackProps(axis: "h", spacing: 8, group: true), common: AtomCommon(testID: "composer-recalled-page-\(page.id)", label: "Recalling \(page.title)")) {
                    AtomIcon(props: IconProps(name: PHIcon.arrowUturnBackwardCircle.name, size: 13, weight: "medium", color: "primary"), common: AtomCommon(opacity: 0.82))
                    AtomText(
                        props: TextProps(text: "Recalling \(page.title)", size: 13, weight: "medium", color: "primary", lineLimit: 1),
                        common: AtomCommon(testID: "composer-recalled-page-title", opacity: 0.82)
                    )
                    AtomButton(
                        common: AtomCommon(
                            testID: "composer-recalled-page-remove-\(page.id)", label: "Stop recalling \(page.title)",
                            help: "Send the next message without recalling this conversation", width: 16, height: 16
                        ),
                        action: { recalledChatPages.removeAll { $0.id == page.id } }
                    ) {
                        AtomIcon(props: IconProps(name: PHIcon.xmark.name, size: 9, weight: "bold", color: "secondary"))
                    }
                }
            }
        }
    }

    /// The line between the conversation's transcript and its composer.
    package static let conversationDividerOpacity = 0.07

    private var isStandaloneChatComposer: Bool {
        task.isStandaloneChat && !task.isParallelChatBubble && !isReadOnly
    }

    /// Right above the standalone chat's composer, once the user pressed the plus: the new page's
    /// separator, which the user can remove before sending. The next message then runs without the
    /// last page's context; sending or removing the page brings the plus back.
    @PHViewBuilder
    package var newChatPageControl: some PHView {
        if isStandaloneChatComposer, startsNewChatPage {
            newChatPageSeparator(removable: true)
        }
    }

    /// Whether the line between the standalone chat's transcript and its composer carries the plus.
    package var showsNewChatPageButton: Bool {
        isStandaloneChatComposer && !startsNewChatPage && !messages.isEmpty && !sendsNewChatPage && !isResponding
    }

    /// The plus that starts a new page, centered on the line between the standalone chat's
    /// transcript and its composer, so it reads as the place a new page would begin. Laid over that
    /// line, which it redraws on both sides of the plus, it takes no height of its own.
    @PHViewBuilder
    package var newChatPageRuleButton: some PHView {
        if showsNewChatPageButton && !isPluginPageChat {
            // Fixed gaps rather than stack spacing: SwiftCrossUI shares a stack's free room between
            // its flexible children before taking out the spacing still to come, which put the
            // plus 8 points left of the rule's middle on Linux.
            AtomStack(props: StackProps(axis: "h", spacing: 0, group: true), common: AtomCommon(testID: "new-chat-page-rule", height: 22)) {
                transcriptRule(opacity: Self.conversationDividerOpacity)
                AtomStack(common: AtomCommon(width: 8, height: 1)) {}
                NewChatPageButton { startNewChatPage() }
                AtomStack(common: AtomCommon(width: 8, height: 1)) {}
                transcriptRule(opacity: Self.conversationDividerOpacity)
            }
        }
    }

    /// Starts the next message on a new page, from the rule's plus or the page chat's New chat.
    package func startNewChatPage() {
        startsNewChatPage = true
        returnToLatestMessages()
        isComposerFocused = true
    }

    /// The controls of a chat beside a plugin page (`Playhouse.ui.showChat`): a drop target that
    /// adds dragged plain text (a Card's `dragText`) to the draft and, for the standalone chat,
    /// New chat and a History menu of its pages, since the pane has no page labels.
    package var pageChatToolbar: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 10), common: AtomCommon(paddingY: 6)) {
            if task.isStandaloneChat { pageChatHistoryControls }
            else if task.repositoryWorktrees.isEmpty && !isReadOnly { repositoryBadges }
            AtomSpacer(props: SpacerProps(minLength: 0))
            AtomText(props: TextProps(text: "Drop here to add to the draft", size: 12, color: "secondary"),
                     common: AtomCommon(testID: "page-chat-drop", padding: 8))
                .onDrop(of: [.plainText], isTargeted: nil) { providers in
                    guard let provider = providers.first else { return false }
                    _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                        guard let text = value as? String, !text.isEmpty else { return }
                        DispatchQueue.main.async {
                            PHControlDiagnostic(control: "chat.reference.drop").activate(source: "drag_drop") {
                                applyPluginComposerEdit(.insertText(" " + text + " "))
                            }
                        }
                    }
                    return true
                }
        }
    }

    @PHViewBuilder
    private var pageChatHistoryControls: some PHView {
        AtomButton(props: ButtonProps(style: "bordered", disabled: isResponding || sendsNewChatPage || startsNewChatPage),
                   common: AtomCommon(testID: "page-new-chat", help: "Start the next message without previous context"),
                   action: { startNewChatPage() }) {
            AtomText(props: TextProps(text: "New chat", size: 13))
        }
        AtomMenu(props: MenuProps(text: "History", indicator: true, items: [pageChatHistoryItems], style: "automatic"),
                 common: AtomCommon(testID: "page-chat-history")) { id in
            if id == "older" { chatPageAnchors.loadOlder(); return }
            guard let page = chatPageAnchors.pages.first(where: { $0.id == id }) else { return }
            startsNewChatPage = false
            jumpToChatPage(page)
        }
    }

    private var pageChatHistoryItems: [MenuProps.Item] {
        var items = chatPageAnchors.pages.reversed().map {
            MenuProps.Item(id: $0.id, title: $0.title, testID: "chat-history-" + $0.id)
        }
        if chatPageAnchors.hasOlderPages { items.append(.init(id: "older", title: "Load older chats")) }
        if items.isEmpty { items.append(.init(id: "empty", title: "No chats yet", disabled: true)) }
        return items
    }

    /// The separator of a page the user started, titled "New page" until its first turn names it.
    package func newChatPageSeparator(removable: Bool) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 12, group: true), common: AtomCommon(testID: "new-chat-page-separator", paddingY: 5)) {
            transcriptRule(opacity: 0.13)
            AtomText(
                props: TextProps(text: StandaloneChatManager.newPageTitle, size: 11, weight: "semibold", color: "secondary", lineLimit: 1),
                common: AtomCommon(testID: "new-chat-page-title", layoutPriority: 1)
            )
            if removable {
                AtomButton(
                    common: AtomCommon(
                        testID: "new-chat-page-remove", label: "Remove new page",
                        help: "Remove the new page: the next message continues the current page", width: 16, height: 16
                    ),
                    action: { startsNewChatPage = false }
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.xmark.name, size: 9, weight: "bold", color: "secondary"))
                }
            }
            transcriptRule(opacity: 0.13)
        }
    }

    /// Whether the chat has page labels to offer: only the standalone chat has pages, and a
    /// narrow chat keeps its width for messages.
    package func offersChatPageAnchors(transcriptWidth: CGFloat) -> Bool {
        task.isStandaloneChat && !task.isParallelChatBubble && !chatPageAnchors.pages.isEmpty
            && transcriptWidth >= ChatPageAnchorsLayout.minimumTranscriptWidth
    }

    /// Whether the page labels show beside the transcript: locked open from their handle, or
    /// slid out from it while hovered.
    package func showsChatPageAnchors(transcriptWidth: CGFloat) -> Bool {
        offersChatPageAnchors(transcriptWidth: transcriptWidth) && (pinsChatPageAnchors || revealsChatPageAnchors)
    }

    /// The handle at the transcript's leading edge, halfway down it, and the page labels it
    /// slides out beside it while hovered or locked. Each part tracks its own hover, because a
    /// hover handler on a container around the handle gives the handle's accessibility element
    /// the container's whole frame.
    @PHViewBuilder
    package func chatPageAnchorsOverlay(showsLabels: Bool, transcriptWidth: CGFloat) -> some PHView {
        if offersChatPageAnchors(transcriptWidth: transcriptWidth) {
            AtomStack(props: StackProps(axis: "h", spacing: ChatPageAnchorsLayout.labelsHandleGap)) {
                ChatPageAnchorsHandle(
                    isOpen: showsLabels,
                    isLocked: pinsChatPageAnchors,
                    toggleLock: {
                        pinsChatPageAnchors.toggle()
                        if hoveredChatPageAnchorsParts.contains(.handle) {
                            hoverChatPageAnchors(.handle, true)
                        }
                    },
                    hover: { hoverChatPageAnchors(.handle, $0) }
                )
                if showsLabels {
                    // Room for the search above the labels and the arrow below them, inside the
                    // hovered area.
                    AtomStack(common: AtomCommon(paddingY: 26), onHover: { hoverChatPageAnchors(.labels, $0) }) {
                        ChatPageAnchorsView(
                            model: chatPageAnchors,
                            width: ChatPageAnchorsLayout.labelsWidth,
                            jump: { jumpToChatPage($0) },
                            jumpToBottom: { returnToLatestMessages() },
                            searchFocusChanged: { hoverChatPageAnchors(.search, $0) }
                        )
                    }
                    // Labels that fold away under the pointer get no hover exit.
                    .onDisappear {
                        hoveredChatPageAnchorsParts.remove(.labels)
                        hoveredChatPageAnchorsParts.remove(.search)
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .modifier(ChatPageAnchorsColumnInset(push: chatPageAnchorsPush, transcriptWidth: transcriptWidth))
        }
    }

    /// Opens folded labels after a sustained hover. Once open, a short grace lets the
    /// pointer cross between the handle and labels before they fold.
    package func hoverChatPageAnchors(_ part: ChatPageAnchorsHoverPart, _ isHovering: Bool) {
        if isHovering {
            // Folding labels slide left across the strip beside them, so a pointer resting there,
            // off the open labels, would catch them, bring them back out off the pointer, and fold
            // them again, over and over. Only labels that are out count as hovered.
            guard part == .handle || revealsChatPageAnchors || pinsChatPageAnchors else { return }
            hoveredChatPageAnchorsParts.insert(part)
        } else {
            hoveredChatPageAnchorsParts.remove(part)
        }
        chatPageAnchorsHoverTransition?.cancel()
        chatPageAnchorsHoverTransition = nil

        let shouldReveal = !hoveredChatPageAnchorsParts.isEmpty
        guard shouldReveal != revealsChatPageAnchors else { return }
        if shouldReveal && pinsChatPageAnchors {
            // A pinned column is already visible. Keep it open if unlocked under the pointer.
            revealsChatPageAnchors = true
            return
        }

        let delay: Duration = shouldReveal ? .milliseconds(350) : .milliseconds(250)
        chatPageAnchorsHoverTransition = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            chatPageAnchorsHoverTransition = nil
            phWithAnimation(ChatPageAnchorsLayout.slideAnimation) { revealsChatPageAnchors = shouldReveal }
        }
    }

    package func resetChatPageAnchorsHover() {
        chatPageAnchorsHoverTransition?.cancel()
        chatPageAnchorsHoverTransition = nil
        hoveredChatPageAnchorsParts = []
        revealsChatPageAnchors = false
    }

    /// Floats over an earlier chat page the reader jumped to, and takes them back to the end.
    @PHViewBuilder
    package var jumpToLatestButton: some PHView {
        if isBrowsingEarlierMessages {
            // Clear of the New page plus, which reaches up from the line below the transcript.
            AtomStack(common: AtomCommon(paddingBottom: showsNewChatPageButton ? 22 : 10)) {
                AtomButton(
                    common: AtomCommon(testID: "chat-jump-to-latest", label: "Jump to latest messages", help: "Return to the newest messages"),
                    action: { returnToLatestMessages() }
                ) {
                    AtomStack(
                        props: StackProps(
                            axis: "h", spacing: 5, fill: "panel", capsule: true, stroke: "primary", strokeOpacity: 0.12,
                            shadow: 5, shadowOpacity: 0.14, shadowY: 2
                        ),
                        common: AtomCommon(paddingX: 11, paddingY: 6)
                    ) {
                        AtomIcon(props: IconProps(name: PHIcon.arrowDown.name, size: 10, weight: "bold"))
                        AtomText(props: TextProps(text: "Latest", size: 11, weight: "semibold"))
                    }
                }
            }
        }
    }
}

/// The small plus on the line above the standalone chat's composer that starts a new page.
package struct NewChatPageButton: PHView {
    package let action: () -> Void
    @PHState private var isHovering = false

    package var body: some PHView {
        AtomButton(
            common: AtomCommon(
                testID: "new-chat-page-button", label: "New page",
                help: "New page: your next message starts a new topic without the current page's context"
            ),
            action: action
        ) {
            AtomStack(
                props: StackProps(fill: "primary", fillOpacity: isHovering ? 0.12 : 0.06, capsule: true),
                common: AtomCommon(width: 22, height: 22),
                onHover: { isHovering = $0 }
            ) {
                AtomIcon(props: IconProps(name: PHIcon.plus.name, size: 10, weight: "bold", color: isHovering ? "primary" : "secondary"))
            }
        }
    }

    package init(action: @escaping () -> Void) {
        self.action = action
    }
}

/// The small button on an earlier page's title that recalls the page into the next message.
package struct ChatPageRecallButton: PHView {
    package let pageID: String
    package let action: () -> Void
    @PHState private var isHovering = false

    package var body: some PHView {
        let color = isHovering ? "primary" : "secondary"
        return AtomButton(
            common: AtomCommon(
                testID: "chat-page-recall-\(pageID)", label: "Recall this conversation",
                help: "Reference this conversation: your next message will recall it for the agent"
            ),
            action: action
        ) {
            AtomStack(
                props: StackProps(axis: "h", spacing: 3, fill: "primary", fillOpacity: isHovering ? 0.12 : 0.06, capsule: true),
                common: AtomCommon(fixedSize: true, paddingX: 7, paddingY: 2),
                onHover: { isHovering = $0 }
            ) {
                AtomIcon(props: IconProps(name: PHIcon.arrowUturnBackward.name, size: 8, weight: "bold", color: color))
                AtomText(props: TextProps(text: "Recall", size: 10, weight: "medium", color: color))
            }
        }
    }

    package init(pageID: String, action: @escaping () -> Void) {
        self.pageID = pageID
        self.action = action
    }
}
