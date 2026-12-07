import Foundation
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct SideChatBubble: PHView {
    package let taskID: UUID
    package let selectedText: String
    /// Where the selection is in the transcript, which a new side chat is saved with.
    package let source: ConversationTextSource?
    /// The task provider's models; the side chat starts on the task's model and effort.
    package let models: [ConversationModelOption]
    package let conversationManager: RemoteConversationManager
    package let dismiss: () -> Void

    /// The side chat or run this bubble follows, from `SideChatStore`, which owns its messages
    /// and turns: nil until the first message of a new selection is sent.
    @PHState private var runID: String?
    @PHState private var draft = ""
    @PHState private var didCopySelection = false
    /// The chat's natural height; the transcript shows all of it up to `maxTranscriptHeight`.
    @PHState private var transcriptContentHeight: CGFloat = 0
    #if os(Linux)
    /// Each new value scrolls the transcript to its bottom: GTK's scroll reader can't scroll to an
    /// identifier, so the Scroll scrolls itself to the bottom marker.
    @PHState private var bottomScrollRequest = 0
    #endif
    /// This side chat's own model and effort: choosing them never changes the task's.
    @PHState private var modelID: String
    @PHState private var effort: ConversationEffort
    @PHState private var isModelPickerPresented = false

    package init(
        taskID: UUID,
        selectedText: String,
        source: ConversationTextSource?,
        savedChat: SavedSideChat?,
        models: [ConversationModelOption],
        modelID: String,
        effort: ConversationEffort,
        conversationManager: RemoteConversationManager,
        dismiss: @escaping () -> Void
    ) {
        self.taskID = taskID
        self.selectedText = selectedText
        self.source = source
        self.models = models
        self.conversationManager = conversationManager
        self.dismiss = dismiss
        _runID = PHState(initialValue: savedChat?.id)
        // A saved side chat continues on the model its last message chose.
        let savedModelID = savedChat.map(\.modelID).flatMap { ConversationManager.isValidModelID($0) ? $0 : nil }
        _modelID = PHState(initialValue: savedModelID ?? modelID)
        _effort = PHState(initialValue: savedChat?.effort ?? effort)
    }

    /// The bubble opens compact and grows as the chat does: wider once it has messages, taller
    /// with each one, until `maxTranscriptHeight`, after which the chat scrolls.
    package static let compactWidth: CGFloat = 480
    package static let width: CGFloat = 660
    package static let maxTranscriptHeight: CGFloat = 440
    /// The size of the chat's messages.
    package static let bodyFontSize: CGFloat = 14

    private var store: SideChatStore { .shared }
    private var run: SideChatRun? { store.run(taskID: taskID, id: runID) }
    private var messages: [SavedSideChat.Message] { store.messages(taskID: taskID, id: runID) }
    private var sideChatID: String? { store.sideChatID(taskID: taskID, id: runID) }
    private var isResponding: Bool { run?.isResponding ?? false }
    private var streamingText: String { run?.streamingText ?? "" }

    package var body: some PHView {
        AtomStack(
            props: StackProps(spacing: 10, align: "leading", group: true),
            // Padded inside its width, and only as tall as its content.
            common: AtomCommon(
                testID: "side-chat-bubble", width: Double(messages.isEmpty && !isResponding ? Self.compactWidth : Self.width),
                fixedSize: true, paddingX: 14, paddingY: 14
            )
        ) {
            header
            transcript
            composer
        }
        .animation(.easeOut(duration: 0.18), value: transcriptContentHeight)
        .animation(.easeOut(duration: 0.18), value: messages.isEmpty)
        .onAppear { store.bubbleOpened(runID) }
        // A new selection's bubble shows its side chat once the first message opens one.
        .onChange(of: runID) { old, new in if old == nil { store.bubbleOpened(new) } }
        .onDisappear { store.bubbleClosed(taskID: taskID, id: runID, manager: conversationManager) }
    }

    private var header: some PHView {
        AtomStack(props: StackProps(spacing: 7, align: "leading")) {
            AtomStack(props: StackProps(axis: "h", spacing: 6)) {
                AtomLabel(props: LabelProps(text: "Side chat", icon: PHIcon.bubbleLeftAndTextBubbleRight.name, size: 13, weight: "semibold", color: "secondary"))
                AtomSpacer(props: SpacerProps(minLength: 0))
                AtomButton(
                    common: AtomCommon(testID: "side-chat-copy-selection", label: "Copy selected text", help: "Copy selected text", width: 22, height: 22),
                    action: {
                        Platform.services.copyToClipboard(selectedText)
                        didCopySelection = true
                    }
                ) {
                    AtomIcon(props: IconProps(name: (didCopySelection ? PHIcon.checkmark : PHIcon.docOnDoc).name, size: 11, weight: "medium", color: "secondary"))
                }
            }
            AtomStack(props: StackProps(axis: "h", spacing: 8, align: "top")) {
                // The quote bar stretches to the text's height.
                AtomStack(props: StackProps(fill: "orange", fillOpacity: 0.8, cornerRadius: 1.5), common: AtomCommon(width: 3, fillHeight: true)) {
                    PHEmptyView()
                }
                AtomText(
                    // Never squeezed below its lines; its value is the whole selection, however much of it the three lines show.
                    props: TextProps(text: selectedText, size: 13, color: "secondary", lineLimit: 3, wrap: true, truncation: "tail"),
                    common: AtomCommon(testID: "side-chat-selected-text", fillWidth: true)
                )
            }
        }
    }

    private var transcript: some PHView {
        PHScrollViewReader { proxy in
            AtomStack(common: AtomCommon(height: Double(min(max(transcriptContentHeight, 1), Self.maxTranscriptHeight)))) {
                AtomScroll(props: transcriptScrollProps) {
                    AtomStack(
                        props: StackProps(spacing: 9, align: "leading"),
                        // The overlay scroller floats over the content's trailing edge; keep the text clear of it.
                        common: AtomCommon(paddingLeading: 2, paddingTrailing: Double(HoverRevealScrollers.scrollerWidth))
                    ) {
                        PHForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                            messageRow(message, index: index)
                        }
                        if isResponding {
                            if streamingText.isEmpty {
                                AtomStack(props: StackProps(axis: "h", spacing: 6, combine: true), common: AtomCommon(testID: "side-chat-responding")) {
                                    AtomSpinner()
                                    AtomText(props: TextProps(text: "Thinking…", size: 13, color: "secondary"))
                                }
                            } else {
                                assistantText(streamingText)
                                    .accessibilityIdentifier("side-chat-streaming-reply")
                            }
                        }
                        if let errorMessage = run?.errorMessage {
                            AtomLabel(
                                props: LabelProps(text: errorMessage, icon: PHIcon.exclamationmarkTriangleFill.name, size: 13, color: "orange"),
                                common: AtomCommon(testID: "side-chat-error", fillWidth: true)
                            )
                        }
                        AtomStack(props: StackProps(scrollID: "side-chat-bottom"), common: AtomCommon(height: 1, fillWidth: true)) {
                            PHEmptyView()
                        }
                    }
                    .hoverRevealScrollers()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptContentHeight = $0 }
                }
                .accessibilityIdentifier("side-chat-transcript")
            }
            .onChange(of: messages.count) { _, _ in scrollToBottom(proxy) }
            .onChange(of: streamingText) { _, _ in scrollToBottom(proxy) }
        }
    }

    private var transcriptScrollProps: ScrollProps {
        #if os(Linux)
        ScrollProps(scrollTo: "side-chat-bottom", scrollRequest: bottomScrollRequest, directContent: true)
        #else
        ScrollProps(directContent: true)
        #endif
    }

    private func scrollToBottom(_ proxy: PHScrollViewProxy) {
        proxy.scrollTo("side-chat-bottom", anchor: .bottom)
        #if os(Linux)
        bottomScrollRequest += 1
        #endif
    }

    @PHViewBuilder
    private func messageRow(_ message: SavedSideChat.Message, index: Int) -> some PHView {
        if message.isUser {
            AtomStack(props: StackProps(axis: "h", summary: true), common: AtomCommon(testID: "side-chat-user-message-\(index)", label: message.text)) {
                AtomSpacer(props: SpacerProps(minLength: 40))
                AtomStack(props: StackProps(fill: "primary", fillOpacity: 0.08, cornerRadius: 11), common: AtomCommon(paddingX: 10, paddingY: 6)) {
                    AtomText(props: TextProps(text: message.text, size: Double(Self.bodyFontSize), selectable: true))
                }
            }
        } else {
            // Contains its blocks, so a formatted answer's headings and list items stay reachable.
            assistantText(message.text)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(message.text)
                .accessibilityIdentifier("side-chat-assistant-message-\(index)")
        }
    }

    private func assistantText(_ text: String) -> some PHView {
        AtomMarkdown(
            props: MarkdownProps(text: text, size: Double(Self.bodyFontSize), selectable: true),
            common: AtomCommon(fillWidth: true)
        )
    }

    private var composer: some PHView {
        AtomStack(
            props: StackProps(axis: "v", spacing: 6, fill: "panel", fillOpacity: 1, cornerRadius: 16, stroke: "primary", strokeOpacity: 0.1),
            common: AtomCommon(padding: 9)
        ) {
            AtomEditor(
                props: EditorProps(
                    text: draft, placeholder: "Ask about the selection…", placeholderTestID: "side-chat-placeholder",
                    enabled: true, autofocus: true, inputTestID: "side-chat-input", inputLabel: "Side chat message"
                ),
                common: AtomCommon(testID: "side-chat-input-scroll-view", hint: "Return sends the message."),
                onChange: { draft = $0 }, onSubmit: sendDraft, onSteerSubmit: sendDraft,
                onCancel: dismiss
            )
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomSpacer(props: SpacerProps(minLength: 0))
                ComposerModelPicker(
                    picker: modelPicker, prefix: "side-chat-",
                    toggle: { isModelPickerPresented.toggle() },
                    dismiss: { isModelPickerPresented = false },
                    selectModel: { id in
                        guard models.contains(where: { $0.id == id }) else { return }
                        modelID = id
                        effort = models.effort(effort, keptFor: id)
                    },
                    selectEffort: { value in if let chosen = ConversationEffort(rawValue: value) { effort = chosen } }
                )
                AtomButton(
                    props: ButtonProps(disabled: isSendDisabled),
                    // Its value names the side chat this bubble runs, once the first message opened one.
                    common: AtomCommon(testID: "side-chat-send-button", label: "Send to side chat", value: sideChatID, help: "Send to side chat"),
                    action: sendDraft
                ) {
                    AtomStack(
                        props: StackProps(axis: "h", fill: "accent", fillOpacity: 1, cornerRadius: 13),
                        common: AtomCommon(width: 26, height: 26, opacity: isSendDisabled ? 0.45 : 1)
                    ) {
                        AtomIcon(props: IconProps(name: PHIcon.arrowUp.name, size: 11, weight: "bold", color: "white"))
                    }
                }
            }
        }
    }

    private var isSendDisabled: Bool {
        isResponding || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedModel: ConversationModelOption? {
        models.first(where: { $0.id == modelID })
    }

    private var effortChoices: [ConversationEffort] {
        models.effortChoices(for: modelID)
    }

    /// The same model button and popover as the conversation's composer, for this side chat.
    private var modelPicker: ComposerModel.ModelPicker {
        let name = selectedModel?.name ?? modelID
        return ComposerModel.ModelPicker(
            name: name,
            effort: effort.title,
            label: "Side chat model: \(name), effort: \(effort.title)",
            open: isModelPickerPresented,
            models: models.map { option in
                .init(id: option.id, title: option.name, checked: option.id == selectedModel?.id, icon: nil, help: "Select \(option.name)", testID: "model-option-\(option.id)")
            },
            effortChoices: effortChoices.map { .init(value: $0.rawValue, label: $0.title) },
            selectedEffort: effort.rawValue
        )
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        draft = ""
        runID = store.send(
            taskID: taskID, id: runID, selectedText: selectedText, source: source,
            message: text, modelID: modelID, effort: effort, manager: conversationManager
        )
    }
}

/// One side chat's turns as the app runs them. It lives in `SideChatStore` rather than in a
/// bubble, so a question keeps being answered after its bubble closes or its conversation is
/// left, and the bubble reopened on its text shows the answer. Streaming text is its own
/// observed property, so a delta redraws the bubble showing it, not the transcript that
/// highlights the side chat's text.
@MainActor @Observable
package final class SideChatRun {
    /// Stable for the run's lifetime: the side chat's id when it was already saved, otherwise a
    /// local placeholder that the transcript's highlight and a reopened bubble use until the
    /// first answer names the side chat.
    package let id: String
    package let taskID: UUID
    package let selectedText: String
    package let source: ConversationTextSource?
    package let createdAt = Date.now
    /// The daemon's side chat, once one exists.
    package var sideChatID: String?
    /// The question sent and not saved yet: still being answered, or failed.
    package var pendingMessage: String?
    package var modelID: String
    package var effort: ConversationEffort
    package var streamingText = ""
    package var isResponding = false
    package var errorMessage: String?

    package init(id: String, taskID: UUID, selectedText: String, source: ConversationTextSource?, sideChatID: String?, modelID: String, effort: ConversationEffort) {
        self.id = id
        self.taskID = taskID
        self.selectedText = selectedText
        self.source = source
        self.sideChatID = sideChatID
        self.modelID = modelID
        self.effort = effort
    }
}

/// The side chats of every task the app has shown, kept for the app's lifetime: those saved on
/// the task and those whose turns are running. Sends run in tasks the store owns, so closing a
/// bubble or leaving the conversation never drops a question being answered. The same
/// `conversation.side_chat` bridge operation serves every provider, so nothing here depends on one.
@MainActor @Observable
package final class SideChatStore {
    package static let shared = SideChatStore()

    private var savedByTask: [UUID: [SavedSideChat]] = [:]
    private var runsByTask: [UUID: [SideChatRun]] = [:]
    /// How many bubbles show each side chat, by the id they opened on. A reply that arrives
    /// while none does ends the daemon's live session, as closing an idle bubble does.
    @ObservationIgnored private var shownCounts: [String: Int] = [:]
    @ObservationIgnored private var loadsInFlight: [UUID: Int] = [:]
    /// Replies kept while a load was in flight, which a list read before they were saved lacks.
    @ObservationIgnored private var repliesDuringLoad: [UUID: [String: SavedSideChat]] = [:]

    /// The task's side chats, oldest first, as the transcript highlights and reopens them. A
    /// question still being answered is the last message of its side chat, or, while it is the
    /// first, of a placeholder entry under its run's id, so its text highlights and reopens on
    /// the run before the daemon has saved anything.
    package func sideChats(taskID: UUID) -> [SavedSideChat] {
        var chats = savedByTask[taskID] ?? []
        for run in runsByTask[taskID] ?? [] {
            guard let pending = run.pendingMessage else { continue }
            let question = SavedSideChat.Message(isUser: true, text: pending)
            if let sideChatID = run.sideChatID, let index = chats.firstIndex(where: { $0.id == sideChatID }) {
                chats[index].messages.append(question)
            } else {
                // Only the transcript and the bubble read this entry, never its provider or thread,
                // and the daemon never sees it.
                chats.append(SavedSideChat(
                    id: run.sideChatID ?? run.id, provider: .claude, threadID: "", modelID: run.modelID, effort: run.effort,
                    selectedText: run.selectedText, source: run.source, messages: [question], createdAt: run.createdAt
                ))
            }
        }
        return chats
    }

    /// The run a bubble opened on `id` follows: found by its placeholder or its side chat's id.
    package func run(taskID: UUID, id: String?) -> SideChatRun? {
        guard let id else { return nil }
        return runsByTask[taskID]?.first { $0.id == id || $0.sideChatID == id }
    }

    /// The daemon's side chat a bubble opened on `id` continues, if one exists yet.
    package func sideChatID(taskID: UUID, id: String?) -> String? {
        guard let id else { return nil }
        guard let run = run(taskID: taskID, id: id) else { return id }
        return run.sideChatID
    }

    /// The messages a bubble opened on `id` shows: the saved exchanges, then the unsaved question.
    package func messages(taskID: UUID, id: String?) -> [SavedSideChat.Message] {
        guard let id else { return [] }
        let run = run(taskID: taskID, id: id)
        let chatID = run == nil ? id : run?.sideChatID
        var messages = chatID.flatMap { chatID in savedByTask[taskID]?.first { $0.id == chatID }?.messages } ?? []
        if let pending = run?.pendingMessage { messages.append(SavedSideChat.Message(isUser: true, text: pending)) }
        return messages
    }

    /// Reads the side chats saved on the task. Runs are kept apart, so none is dropped, and a
    /// reply kept while the read was in flight stays when the list predates it.
    package func load(taskID: UUID, using manager: RemoteConversationManager) {
        loadsInFlight[taskID, default: 0] += 1
        Task { @MainActor in
            let loaded = try? await manager.savedSideChats(taskID: taskID)
            let replies = repliesDuringLoad[taskID] ?? [:]
            loadsInFlight[taskID, default: 1] -= 1
            if loadsInFlight[taskID] == 0 {
                loadsInFlight[taskID] = nil
                repliesDuringLoad[taskID] = nil
            }
            guard var chats = loaded else { return }
            for reply in replies.values {
                if let index = chats.firstIndex(where: { $0.id == reply.id }) {
                    if chats[index].messages.count < reply.messages.count { chats[index] = reply }
                } else {
                    chats.append(reply)
                }
            }
            if savedByTask[taskID] != chats { savedByTask[taskID] = chats }
        }
    }

    /// Keeps a side chat as saved after an answer.
    package func keep(_ sideChat: SavedSideChat, taskID: UUID) {
        if loadsInFlight[taskID] != nil { repliesDuringLoad[taskID, default: [:]][sideChat.id] = sideChat }
        var chats = savedByTask[taskID] ?? []
        if let index = chats.firstIndex(where: { $0.id == sideChat.id }) {
            chats[index] = sideChat
        } else {
            chats.append(sideChat)
        }
        savedByTask[taskID] = chats
    }

    /// Sends `message` on the side chat a bubble opened on `id`, or opens one on `selectedText`
    /// when it opened on none, and returns the id the bubble follows from then on. A side chat
    /// still answering takes no second message.
    package func send(
        taskID: UUID, id: String?, selectedText: String, source: ConversationTextSource?,
        message: String, modelID: String, effort: ConversationEffort, manager: RemoteConversationManager
    ) -> String {
        let run: SideChatRun
        if let existing = self.run(taskID: taskID, id: id) {
            guard !existing.isResponding else { return id ?? existing.id }
            run = existing
        } else {
            run = SideChatRun(
                id: id ?? "pending-side-chat-\(UUID().uuidString.lowercased())", taskID: taskID,
                selectedText: selectedText, source: source, sideChatID: id, modelID: modelID, effort: effort
            )
            runsByTask[taskID, default: []].append(run)
        }
        run.modelID = modelID
        run.effort = effort
        run.pendingMessage = message
        run.streamingText = ""
        run.errorMessage = nil
        run.isResponding = true
        let sideChatID = run.sideChatID
        Task { @MainActor in
            do {
                let reply = try await manager.sideChat(
                    taskID: taskID, sideChatID: sideChatID,
                    selection: sideChatID == nil ? run.selectedText : nil,
                    source: sideChatID == nil ? run.source : nil,
                    message: message, modelID: modelID, effort: effort
                ) { delta in run.streamingText += delta }
                // In one step, so the question never shows both pending and saved.
                run.sideChatID = reply.sideChatID
                keep(reply.sideChat, taskID: taskID)
                run.pendingMessage = nil
            } catch {
                run.errorMessage = error.localizedDescription
            }
            run.streamingText = ""
            run.isResponding = false
            if !isShown(run), let sideChatID = run.sideChatID {
                await manager.closeSideChat(taskID: taskID, sideChatID: sideChatID)
            }
        }
        return id ?? run.id
    }

    package func bubbleOpened(_ id: String?) {
        guard let id else { return }
        shownCounts[id, default: 0] += 1
    }

    /// Ends the daemon's live session when the last bubble on an idle side chat closes; one
    /// still answering keeps it until its reply arrives.
    package func bubbleClosed(taskID: UUID, id: String?, manager: RemoteConversationManager) {
        guard let id else { return }
        let count = (shownCounts[id] ?? 1) - 1
        shownCounts[id] = count > 0 ? count : nil
        let sideChatID: String
        if let run = run(taskID: taskID, id: id) {
            guard !run.isResponding, !isShown(run), let id = run.sideChatID else { return }
            sideChatID = id
        } else {
            // A saved side chat this app session sent nothing on, whose session a CLI may have opened.
            guard shownCounts[id] == nil else { return }
            sideChatID = id
        }
        Task { await manager.closeSideChat(taskID: taskID, sideChatID: sideChatID) }
    }

    private func isShown(_ run: SideChatRun) -> Bool {
        (shownCounts[run.id] ?? 0) > 0 || run.sideChatID.map { (shownCounts[$0] ?? 0) > 0 } == true
    }
}
