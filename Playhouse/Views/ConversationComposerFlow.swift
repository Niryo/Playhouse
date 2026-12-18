import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

extension TaskConversationView {
    // MARK: @ mentions

    /// The mention being typed before the caret, whether or not its menu was dismissed.
    package var typedMention: (location: Int, query: String)? {
        guard !isReadOnly, isComposerEditing, composerDraft.selection.length == 0 else { return nil }
        return MentionText.activeQuery(in: draft, caret: composerDraft.selection.location)
    }

    /// The mention whose menu is open.
    package var activeMention: (location: Int, query: String)? {
        guard let typed = typedMention, typed.location != dismissedMentionLocation else { return nil }
        return typed
    }

    /// Recomputes what the open menu lists, at most 80 rows.
    package func refreshMentionSuggestions() {
        guard let active = activeMention, let mentionCatalog = composerDraft.mentionCatalog else {
            if !composerDraft.mentionSuggestions.isEmpty { composerDraft.mentionSuggestions = [] }
            return
        }
        composerDraft.mentionSuggestions = Array(mentionCatalog.suggestions(query: active.query).prefix(80))
    }

    @PHViewBuilder
    package var mentionMenu: some PHView {
        if let active = activeMention {
            let items = composerDraft.mentionSuggestions
            AtomStack(common: AtomCommon(paddingBottom: 8, paddingLeading: 14, fixedHeight: true)) {
                ComposerMentionMenu(
                    query: active.query,
                    items: items,
                    showsRecent: active.query.isEmpty && !(composerDraft.mentionCatalog?.recent.isEmpty ?? true),
                    isLoading: composerDraft.mentionCatalog == nil,
                    selectedIndex: min(mentionSelection, max(items.count - 1, 0)),
                    select: { insertMention($0, at: active) }
                )
            }
        }
    }

    /// The `@` mentions a sent message's visible text names: those its context block lists,
    /// or, for a message shown before its turn recorded one, those the catalog knows.
    package func messageMentions(_ message: ConversationMessage, visibleText: String) -> [(handle: String, range: NSRange)] {
        guard visibleText.contains("@") else { return [] }
        let listed = MentionText.contextHandles(in: message.text)
        return MentionText.handles(in: visibleText, known: listed.isEmpty ? composerDraft.mentionHandles : listed)
    }

    package func loadMentions() async {
        guard !composerDraft.isLoadingMentions else { return }
        composerDraft.isLoadingMentions = true
        defer { composerDraft.isLoadingMentions = false }
        if let catalog = try? await conversationManager.mentions(taskID: task.id), catalog != composerDraft.mentionCatalog {
            composerDraft.mentionCatalog = catalog
            composerDraft.mentionHandles = Set(catalog.items.map(\.handle))
            refreshMentionSuggestions()
        }
    }

    /// The open menu's keys: the arrows move the highlight, Return or Tab inserts it, Escape closes the menu.
    package func handleMentionKey(_ key: ChatEditorKey) -> Bool {
        guard let active = activeMention else { return false }
        let items = composerDraft.mentionSuggestions
        switch key {
        case .up:
            mentionSelection = max(0, min(mentionSelection, items.count - 1) - 1)
        case .down:
            mentionSelection = min(max(items.count - 1, 0), mentionSelection + 1)
        case .accept:
            guard !items.isEmpty else { return false }
            insertMention(items[min(mentionSelection, items.count - 1)], at: active)
        case .dismiss:
            dismissedMentionLocation = active.location
        }
        return true
    }

    /// Replaces the typed `@query` with the item's `@handle` and a space.
    package func insertMention(_ item: MentionItem, at active: (location: Int, query: String)) {
        let length = (("@" + active.query) as NSString).length
        mentionEdit = ChatEditorEdit(
            id: (mentionEdit?.id ?? 0) + 1,
            range: NSRange(location: active.location, length: length),
            text: "@" + item.handle + " "
        )
        mentionSelection = 0
    }

    // MARK: / commands

    /// The `/` command being typed before the caret, whether or not its menu was dismissed.
    /// A mention being typed takes the keys instead.
    package var typedSlash: (location: Int, length: Int, query: String)? {
        guard !isReadOnly, isComposerEditing, composerDraft.selection.length == 0, typedMention == nil else { return nil }
        return SlashCommandText.activeQuery(in: draft, caret: composerDraft.selection.location) { name in
            composerDraft.slashEntries?.contains { $0.name == name && $0.list } == true
        }
    }

    package var activeSlash: (location: Int, length: Int, query: String)? {
        guard let typed = typedSlash, typed.location != dismissedSlashLocation, !isRunningSlashCommand else { return nil }
        return typed
    }

    /// The command whose own list the open menu shows.
    package var activeSlashCommand: SlashCommandEntry? {
        activeSlash.flatMap { SlashCommandCatalog.listedCommand($0.query, in: composerDraft.slashEntries ?? []) }
    }

    package var isLoadingSlashItems: Bool {
        guard let command = activeSlashCommand else { return composerDraft.slashEntries == nil }
        return slashListCommand != command.name || slashList == nil
    }

    /// The open menu, or nil when nothing matches what was typed: a `/` that names no command
    /// (a path, say) or prose after a command's list shows no menu at all.
    package var slashMenuModel: SlashCommandMenu? {
        guard let active = activeSlash else { return nil }
        let slashEntries = composerDraft.slashEntries
        let command = SlashCommandCatalog.listedCommand(active.query, in: slashEntries ?? [])
        let menu = SlashCommandCatalog.menu(
            query: active.query, entries: slashEntries ?? [], list: command?.name == slashListCommand ? slashList : nil
        )
        if menu.command == nil { return menu.commands.isEmpty && slashEntries != nil ? nil : menu }
        return (menu.list?.items ?? []).isEmpty && !menu.filter.isEmpty && !isLoadingSlashItems ? nil : menu
    }

    @PHViewBuilder
    package var slashMenu: some PHView {
        if let menu = slashMenuModel, let active = activeSlash {
            let count = menu.command == nil ? menu.commands.count : (menu.list?.items.count ?? 0)
            AtomStack(common: AtomCommon(paddingBottom: 8, paddingLeading: 14, fixedHeight: true)) {
                ComposerSlashMenu(
                    menu: menu,
                    command: activeSlashCommand,
                    isLoading: isLoadingSlashItems,
                    selectedIndex: min(slashSelection, max(count - 1, 0)),
                    actions: ComposerSlashActions(
                        choose: { chooseSlashRow($0, in: menu, at: active) },
                        press: { item, button in
                            guard let command = activeSlashCommand, button.disabled != true else { return }
                            runSlash(command, at: active) { try await $0.act(command, item: item, button: button.id, filter: menu.filter) }
                        }
                    )
                )
            }
        }
    }

    /// The `/` commands of the window's active plugins, each run in this window: with the
    /// composer placement's context and its host calls answered by `PluginHost`.
    package var slashCommandManager: SlashCommandManager {
        let plugins = pluginRegistry.plugins
        let props = Dictionary(plugins.map { ($0.id, pluginProps($0.at(.composerActions))) }) { first, _ in first }
        let actions = pluginActions
        return SlashCommandManager(
            plugins: plugins,
            props: { props[$0.id] ?? [:] },
            host: { plugin in
                { kind, name, arguments in await PluginHost(plugin: plugin, actions: actions).answer(kind: kind, name: name, arguments: arguments) }
            }
        )
    }

    /// Reads the commands each new `/` offers, with whether each can run now.
    package func loadSlashEntries() async {
        composerDraft.slashEntries = await slashCommandManager.entries()
    }

    /// Reads the list of the command the menu now lists; a list its plugin returns pending
    /// (`/mcp`, which asks both agents which servers need a sign-in) is asked for again in full.
    package func loadSlashItems(_ command: SlashCommandEntry) async {
        slashListCommand = command.name
        slashList = nil
        let manager = slashCommandManager
        do {
            let quick = try await manager.list(command, complete: false)
            guard slashListCommand == command.name else { return }
            slashList = quick
            guard quick.pending != nil else { return }
            let complete = try await manager.list(command, complete: true)
            if slashListCommand == command.name { slashList = complete }
        } catch {
            guard slashListCommand == command.name else { return }
            slashList = PluginCommandList(title: "/" + command.name, items: [], empty: error.localizedDescription)
        }
    }

    /// The open `/` menu's keys, then the `@` menu's.
    package func handleComposerKey(_ key: ChatEditorKey) -> Bool {
        handleSlashKey(key) || handleMentionKey(key)
    }

    /// The arrows move the highlight, Return or Tab chooses it, Escape closes the menu.
    package func handleSlashKey(_ key: ChatEditorKey) -> Bool {
        guard let active = activeSlash, let menu = slashMenuModel else { return false }
        let count = menu.command == nil ? menu.commands.count : (menu.list?.items.count ?? 0)
        switch key {
        case .up:
            slashSelection = max(0, min(slashSelection, count - 1) - 1)
        case .down:
            slashSelection = min(max(count - 1, 0), slashSelection + 1)
        case .accept:
            guard count > 0 else { return false }
            chooseSlashRow(min(slashSelection, count - 1), in: menu, at: active)
        case .dismiss:
            dismissedSlashLocation = active.location
        }
        return true
    }

    /// A command with its own list completes to `/name ` and shows the list; any other
    /// choice runs its plugin's handler, whose outcome text replaces the typed command.
    package func chooseSlashRow(_ index: Int, in menu: SlashCommandMenu, at active: (location: Int, length: Int, query: String)) {
        guard menu.command != nil else {
            guard menu.commands.indices.contains(index) else { return }
            let entry = menu.commands[index]
            guard entry.enabled else { return }
            if entry.list {
                replaceSlash(active, with: "/" + entry.name + " ")
                return
            }
            runSlash(entry, at: active) { try await $0.act(entry) }
            return
        }
        guard let command = activeSlashCommand, let items = menu.list?.items, items.indices.contains(index) else { return }
        let item = items[index]
        runSlash(command, at: active) { try await $0.act(command, item: item, filter: menu.filter) }
    }

    /// Runs a command's handler with the menu closed, then replaces the typed command with
    /// the text it returns (nothing by default). A failure shows in the composer's error.
    package func runSlash(
        _ command: SlashCommandEntry, at active: (location: Int, length: Int, query: String),
        _ perform: @escaping (SlashCommandManager) async throws -> PluginCommandOutcome
    ) {
        let manager = slashCommandManager
        isRunningSlashCommand = true
        Task { @MainActor in
            defer { isRunningSlashCommand = false }
            do {
                let outcome = try await perform(manager)
                replaceSlash(active, with: outcome.text ?? "")
            } catch {
                replaceSlash(active, with: "")
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Replaces the typed `/command` (up to the caret) with `text`.
    package func replaceSlash(_ active: (location: Int, length: Int, query: String), with text: String) {
        mentionEdit = ChatEditorEdit(id: (mentionEdit?.id ?? 0) + 1, range: NSRange(location: active.location, length: active.length), text: text)
        slashSelection = 0
    }

    package func openSkillsPage(focus: SkillsPageFocus?) {
        skillsFocus = focus
        skillsPresentation += 1
        isShowingSkills = true
    }

    package func userInputForm(_ request: ConversationUserInputRequest) -> some PHView {
        let isIncomplete = request.questions.contains { question in
            let selections = userInputAnswers[question.id] ?? []
            return selections.isEmpty && (!userInputOtherSelected.contains(question.id) || (userInputOther[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        return AtomStack(
            props: StackProps(spacing: 16, align: "leading", group: true, fill: "panel", cornerRadius: 14),
            common: AtomCommon(maxWidth: 720, frameAlign: "leading", paddingX: 16, paddingY: 16)
        ) {
            AtomText(
                props: TextProps(text: "A few questions", size: 17, weight: "semibold"),
                common: AtomCommon(testID: "ai-question-form-title")
            )
            PHForEach(request.questions) { question in
                AtomStack(props: StackProps(spacing: 9, align: "leading")) {
                    if !question.header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        AtomText(
                            props: TextProps(text: question.header.uppercased(), size: 11, weight: "semibold", color: "accent"),
                            common: AtomCommon(testID: "ai-question-header-\(question.id)")
                        )
                    }
                    // Providers write questions in Markdown, as they do replies, so they share the reply
                    // renderer and size.
                    AtomMarkdown(
                        props: MarkdownProps(text: question.question, size: Double(Self.transcriptTextSize), color: "text", selectable: true),
                        common: AtomCommon(testID: "ai-question-text-\(question.id)")
                    )
                    if question.options.isEmpty {
                        AtomTextField(
                            props: TextFieldProps(
                                text: userInputAnswers[question.id]?.first ?? "",
                                placeholder: question.isSecret ? "Answer" : "Your answer",
                                secure: question.isSecret, size: 15, controlSize: "large"
                            ),
                            common: AtomCommon(testID: "ai-question-answer-\(question.id)"),
                            onChange: { userInputAnswers[question.id] = [$0] }
                        )
                    } else {
                        PHForEach(question.options) { option in
                            let isSelected = (userInputAnswers[question.id] ?? []).first == option.label
                            AtomStack(props: StackProps(spacing: 2, align: "leading")) {
                                AtomButton(
                                    common: AtomCommon(
                                        testID: "ai-question-option-\(question.id)-\(option.label)",
                                        value: isSelected ? "selected" : "not selected",
                                        help: "Select answer: \(option.label)"
                                    ),
                                    action: {
                                        userInputAnswers[question.id] = [option.label]
                                        userInputOtherSelected.remove(question.id)
                                    }
                                ) {
                                    AtomLabel(props: LabelProps(text: option.label, icon: (isSelected ? PHIcon.largecircleFillCircle : PHIcon.circle).name, size: 15))
                                }
                                if let description = option.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                                    // Aligns with the option label, past the radio symbol.
                                    AtomText(
                                        props: TextProps(text: description, size: 13, color: "secondary", wrap: true),
                                        common: AtomCommon(testID: "ai-question-option-description-\(question.id)-\(option.label)", paddingLeading: 24)
                                    )
                                }
                            }
                        }
                        if question.allowsOther {
                            let isOtherSelected = userInputOtherSelected.contains(question.id)
                            AtomButton(
                                common: AtomCommon(value: isOtherSelected ? "selected" : "not selected", help: "Select a free-text answer"),
                                action: {
                                    userInputAnswers[question.id] = []
                                    userInputOtherSelected.insert(question.id)
                                }
                            ) {
                                AtomLabel(props: LabelProps(text: "Other", icon: (isOtherSelected ? PHIcon.largecircleFillCircle : PHIcon.circle).name, size: 15))
                            }
                            AtomTextField(
                                props: TextFieldProps(text: userInputOther[question.id] ?? "", placeholder: "Other answer", size: 15, controlSize: "large"),
                                onChange: {
                                    userInputOther[question.id] = $0
                                    userInputAnswers[question.id] = []
                                    userInputOtherSelected.insert(question.id)
                                }
                            )
                        }
                    }
                }
            }
            AtomButton(
                props: ButtonProps(style: "prominent", disabled: isIncomplete, controlSize: "large"),
                common: AtomCommon(testID: "submit-ai-answers-button", help: "Submit answers"),
                action: { Task { @MainActor in await submitUserInput(request) } }
            ) {
                AtomText(props: TextProps(text: "Submit answers"))
            }
        }
    }

    package func submitUserInput(_ request: ConversationUserInputRequest) async {
        var answers: [String: [String]] = [:]
        for question in request.questions {
            var values = userInputAnswers[question.id] ?? []
            if userInputOtherSelected.contains(question.id), let other = userInputOther[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !other.isEmpty {
                values = [other]
            }
            answers[question.id] = values
        }
        isResponding = true
        errorMessage = nil
        // After a restart the answer runs as a whole recovery turn before this
        // call returns, so hide the answered card meanwhile. Marking it answered
        // now keeps a history refresh during the call from bringing it back.
        userInputRequest = nil
        answeredUserInputRequestIDs.insert(request.id)
        // A recovery turn streams its redacted reply before history hides it.
        var streamedRecoveryFinals: [String] = []
        do {
            let accepted = try await conversationManager.answerUserInput(
                taskID: task.id,
                request: request,
                answers: answers,
                modelID: modelSelection.selectedModelID,
                onUpdate: { update in
                    if update.type == "assistant_final", let text = update.text, !text.isEmpty {
                        streamedRecoveryFinals.append(text)
                    }
                    guard update.type == "user_input", let nextRequest = update.userInputRequest else { return }
                    showUserInputRequest(nextRequest)
                }
            )
            guard accepted else {
                answeredUserInputRequestIDs.remove(request.id)
                isResponding = false
                if userInputRequest == nil { userInputRequest = request }
                errorMessage = "\(provider.displayName) couldn't accept those answers. Please check the responses and try again."
                return
            }
            answeredUserInputRequestIDs.insert(request.id)
            userInputRequest = nil
            userInputAnswers = [:]
            userInputOther = [:]
            userInputOtherSelected = []
            await loadConversation()
            // This window keeps showing the safe reply it streamed; a reload shows it hidden.
            if let finalText = streamedRecoveryFinals.last,
               let index = messages.lastIndex(where: { $0.role == .assistant }),
               messages[index].text == Self.hiddenRecoveryReplyText {
                streamedRecoveryReplies[messages[index].id] = finalText
                showStreamedRecoveryReplies()
            }
        } catch {
            // A failed answer keeps its saved question for retry; a new question the
            // turn raised meanwhile is already showing.
            answeredUserInputRequestIDs.remove(request.id)
            if userInputRequest == nil,
               let saved = try? await conversationManager.history(taskID: task.id).pendingUserInputRequest,
               saved.threadID == task.activeConversationID {
                userInputRequest = saved
            }
            isResponding = conversationRuntime.isTurnActive(threadID: request.threadID)
            errorMessage = error.localizedDescription
        }
    }
    package func defaultScheduleDraft(kind: TaskScheduleKind) -> ComposerSchedule {
        ComposerSchedule(kind: kind, taskTitle: task.title)
    }

    package func confirmScheduleHint() {
        guard scheduleValidationMessage == nil else { return }
        isSchedulePopoverPresented = false
        composerDraft.focusRequest += 1
        let schedule = scheduleDraft
        guard let boardTask = task as? BoardTask, boardTask.scheduleKind != nil, canSchedule else {
            composerSchedule = schedule
            return
        }
        // Done on a task that is already scheduled saves the edit at once, so leaving the
        // conversation keeps it, with the composer's draft as the scheduled message, as Send
        // would. With an empty composer it only moves the scheduled message.
        let isEmptyDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty
        if !isExistingConversation { composerSchedule = schedule }
        var request = schedule.request(
            prompt: isEmptyDraft ? "" : draft,
            imageDataURLs: isEmptyDraft ? [] : pendingImages.map(\.dataURL),
            mode: conversationMode,
            modelID: modelSelection.selectedModelID
        )
        request.keepsPayload = isEmptyDraft
        let taskID = boardTask.id
        if !isEmptyDraft { draftAutosaveTask?.cancel() }
        isSavingSchedule = true
        Task { @MainActor in
            defer { isSavingSchedule = false }
            do {
                _ = try await BoardTaskManager(modelContext: modelContext).setSchedule(taskID, request)
                if !isEmptyDraft { composerDraft.settledText = draft }
                PlayhouseDiagnostics.record("ui.task.schedule_edited", fields: ["taskID": taskID.uuidString, "kind": schedule.kind.rawValue])
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Remove turns scheduling off. A schedule already saved on the task is cleared too, and an
    /// existing conversation's scheduled message stays in the composer as its draft (or returns
    /// to an empty composer).
    package func removeSchedule() {
        composerSchedule = nil
        isSchedulePopoverPresented = false
        composerDraft.focusRequest += 1
        guard let boardTask = task as? BoardTask, boardTask.scheduleKind != nil else { return }
        let taskID = boardTask.id
        let restoresDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty
        let typedDraft = draft
        let typedImages = pendingImages.map(\.dataURL)
        if !restoresDraft { draftAutosaveTask?.cancel() }
        isSavingSchedule = true
        Task { @MainActor in
            defer { isSavingSchedule = false }
            do {
                let manager = BoardTaskManager(modelContext: modelContext)
                // Save a typed draft first so clearing the schedule keeps it rather than putting
                // the cancelled message back in its place.
                if !restoresDraft {
                    _ = try await manager.saveDraft(taskID, prompt: typedDraft, imageDataURLs: typedImages)
                    composerDraft.settledText = typedDraft
                }
                let record = try await manager.clearSchedule(taskID)
                if restoresDraft, draft.isEmpty, let prompt = record.savedPrompt {
                    draft = prompt
                    composerDraft.settledText = prompt
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Send's action. A schedule armed in the hint schedules the task; with the schedule removed
    /// in the hint, the task runs now as usual.
    package func sendOrSchedule() {
        if composerSchedule != nil, canSchedule {
            confirmSchedule()
            return
        }
        // Sending a one-time task ends its schedule in the shared send path. A recurring
        // template becomes an ordinary task first, since a template never runs itself.
        guard let boardTask = task as? BoardTask, boardTask.isRecurringScheduleTemplate, canSchedule else {
            sendMessage()
            return
        }
        Task { @MainActor in
            do {
                _ = try await BoardTaskManager(modelContext: modelContext).clearSchedule(boardTask.id)
                sendMessage()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    package func confirmSchedule() {
        guard let schedule = composerSchedule, !isScheduleSendDisabled else { return }
        guard isRepositoryRootConfigured else {
            SuggestionsFolderPrompt.request()
            return
        }
        if let message = schedule.validationMessage() {
            // The chosen time passed while the composer was open.
            errorMessage = message
            scheduleDraft = schedule
            isSchedulePopoverPresented = true
            return
        }
        draftAutosaveTask?.cancel()
        let prompt = draft
        let request = schedule.request(
            prompt: prompt,
            imageDataURLs: pendingImages.map(\.dataURL),
            mode: conversationMode,
            modelID: modelSelection.selectedModelID
        )
        let taskID = task.id
        let existingConversation = isExistingConversation
        isSavingSchedule = true
        Task { @MainActor in
            defer { isSavingSchedule = false }
            do {
                _ = try await BoardTaskManager(modelContext: modelContext).setSchedule(taskID, request)
                composerDraft.settledText = draft
                // The scheduled message stays in the composer, saved as its draft, until it is
                // sent; Send then sends it now instead of scheduling it again.
                if existingConversation { composerSchedule = nil }
                PlayhouseDiagnostics.record("ui.task.scheduled", fields: ["taskID": taskID.uuidString, "kind": schedule.kind.rawValue])
                // A one-time task waits on the board, so the daemon names it now as a first send would.
                if schedule.kind == .once {
                    do {
                        try await conversationManager.nameScheduledTask(taskID: taskID)
                    } catch {
                        PlayhouseDiagnostics.record("ui.task.schedule_title.failed", fields: PlayhouseDiagnostics.errorFields(error).merging(["taskID": taskID.uuidString]) { _, new in new })
                    }
                }
                if !existingConversation { onBack() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// `startsImplementation` sends Start Implementing's handoff with the draft as its
    /// instructions, so the draft, its images and its comments go with the handoff.
    package func sendMessage(overrideText: String? = nil, startsImplementation: Bool = false) {
        guard !isApplyingSavedRepositories, !isStopLandingOnOwnSend else { return }
        guard isRepositoryRootConfigured else {
            // The folder repository suggestions come from is also where a rootless task runs.
            SuggestionsFolderPrompt.request()
            return
        }
        let composerText = startsImplementation ? PlanImplementationHandoff.prompt(instructions: draft) : draft
        let freeformText = (overrideText ?? composerText).trimmingCharacters(in: .whitespacesAndNewlines)
        // A send that fails or stops before it starts gives the composer back what the user typed,
        // not the handoff it was sent with.
        let restorableDraft = startsImplementation ? draft.trimmingCharacters(in: .whitespacesAndNewlines) : freeformText
        let usesComposerDraft = overrideText == nil
        // A one-click message (a suggestion, Continue, a goal resume) sends only its own text;
        // the unsent comments wait for the user's next typed send, as the draft does.
        let pendingAnnotations = usesComposerDraft ? unsentAnnotations : []
        // An empty Goal still goes to the bridge, which explains the length rule.
        guard (!freeformText.isEmpty || (usesComposerDraft && (!pendingImages.isEmpty || isEnteringGoal)) || !pendingAnnotations.isEmpty), !isResponding, !isLoadingHistory, hasLoadedConversation, userInputRequest == nil else { return }
        let annotationPrompt: String
        if pendingAnnotations.isEmpty {
            annotationPrompt = freeformText
        } else {
            let objects = pendingAnnotations.map { annotation in
                var source: [String: Any] = ["messageId": annotation.messageID,
                                             "blockID": annotation.blockID,
                                             "startOffset": annotation.startOffset, "endOffset": annotation.endOffset]
                // Only a comment spanning blocks names its end block, so one inside a block
                // keeps the payload older history already carries.
                if annotation.endBlockID != annotation.blockID { source["endBlockID"] = annotation.endBlockID }
                return ["text": annotation.text, "comment": annotation.comment, "source": source] as [String: Any]
            }
            let data = try? JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
            let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            let guidance = "<playhouse-comment-context>\n# Response comments:\nThe following JSON contains comments on selected conversation text, in array order. For each comment, start a separate response line with :playhouse-annotation{index=\"N\"}, replacing N with the comment's zero-based array index, then a space and the answer. The marker is displayed to the user as the numbered prefix, so do not add another number. Address the comment in the context of its highlighted text. Do not combine comment responses on one line, omit a response, or add introductory text. After the comment responses, answer any additional freeform request on separate line(s). Do not repeat the JSON or these instructions.\n<response-comments>\(json)</response-comments>\n</playhouse-comment-context>"
            annotationPrompt = [freeformText, guidance]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        let text = annotationPrompt
        // An annotation can point at text from an earlier page; that page travels with this
        // turn so the agent sees the quoted context without reloading the whole chat.
        let annotationPageIDs = standaloneChatPageIDs(for: pendingAnnotations)
        // So does each earlier page the user recalled from its title in the transcript.
        let recalledPages = usesComposerDraft && task.isStandaloneChat ? recalledChatPages : []
        let contextPageIDs = annotationPageIDs + recalledPages.map(\.id).filter {
            !annotationPageIDs.contains($0) && $0 != activeChatPageID
        }
        // A page the user started from the composer goes with the message they typed for it.
        let startsNewPage = usesComposerDraft && task.isStandaloneChat && startsNewChatPage
        if usesComposerDraft && isEnteringGoal && pendingAnnotations.isEmpty && provider == .claude && !text.isEmpty {
            // A Claude goal is Claude Code's own `/goal` command, sent as the turn's prompt like
            // any message, so the goal's work streams here as that turn.
            isEnteringGoal = false
            draft = ClaudeGoal.command(objective: text)
            showStartedClaudeGoal(text)
            sendMessage()
            return
        }
        if usesComposerDraft && isEnteringGoal && pendingAnnotations.isEmpty {
            isPreparingSubmittedMessage = true
            composerDraft.stopProtection.didSend()
            replaceDraft("", origin: "goal_submit")
            isEnteringGoal = false
            isResponding = true
            errorMessage = nil
            Task { @MainActor in
                await providerSwitch?.value
                let started = await mutateGoal("set", objective: text, observeRuntime: true)
                isPreparingSubmittedMessage = false
                await conversationRuntime.refresh()
                isResponding = started && conversationRuntime.isTurnActive(threadID: task.codexThreadID ?? "")
                isComposerFocused = true
            }
            return
        }
        if !pendingAnnotations.isEmpty {
            // Each send releases only its own comments when it ends.
            inFlightAnnotationIDs.formUnion(pendingAnnotations.map(\.id))
            persistPendingAnnotations()
        }
        if usesComposerDraft && isEnteringGoal && !pendingAnnotations.isEmpty {
            isEnteringGoal = false
        }
        guard !text.isEmpty || (usesComposerDraft && !pendingImages.isEmpty) else { return }
        // A draft autosave can be in flight after the user finishes typing.
        // Do not let that background write race the submitted-prompt write
        // for the same task and leave the send path waiting on its lock.
        draftAutosaveTask?.cancel()
        draftAutosaveTask = nil
        let userMessageID = UUID().uuidString
        let assistantMessageID = UUID().uuidString
        isComposerFocused = false
        let hadExistingMessages = !messages.isEmpty
        // The newest message shown before this send; a failed send's prompt counts as delivered
        // only when the conversation has it after this point.
        let sendAnchorID = messages.last?.id
        messages.append(ConversationMessage(id: userMessageID, role: .user, text: text,
                                         imageDataURLs: usesComposerDraft ? pendingImages.map(\.dataURL) : []))
        if !hadExistingMessages {
            messages.append(ConversationMessage(id: assistantMessageID, role: .assistant, text: ""))
        }
        composerDraft.stopProtection.didSend()
        isResponding = true
        let startedAt = Date()
        responseStartedAt = startedAt
        completedResponseDuration = nil
        WorkspaceSettings.preferencesStore.set(startedAt, forKey: responseStartedAtDefaultsKey)
        WorkspaceSettings.preferencesStore.removeObject(forKey: completedResponseDurationDefaultsKey)
        if usesComposerDraft {
            composerDraft.settledText = ""
            replaceDraft("", origin: "send_started")
            recalledChatPages = []
        }
        if startsNewPage {
            startsNewChatPage = false
            sendsNewChatPage = true
        }
        let imageDataURLs = usesComposerDraft ? pendingImages.map(\.dataURL) : []
        if usesComposerDraft { pendingImages = [] }
        // Question IDs can repeat across turns.
        answeredUserInputRequestIDs.removeAll()
        let wasPausedBeforeSend = hasPausedResponse
        hasPausedResponse = false
        isPausingResponse = false
        sendGeneration += 1
        let generation = sendGeneration
        errorMessage = nil
        actionNotice = nil
        activities = []
        omittedActivityCount = 0
        // Any send, typed or a clicked suggestion, answers the suggested next prompt.
        composerDraft.promptSuggestion = nil
        isPreparingSubmittedMessage = true
        sendsInFlight += 1
        sendsAwaitingDispatch += 1

        Task { @MainActor in
            var awaitsDispatch = true
            defer { if awaitsDispatch { sendsAwaitingDispatch -= 1 } }
            // However the send ends, its comments leave the in-flight set: a completed turn has
            // already marked them sent, and any it did not send stay pending in the saved draft.
            defer { releaseInFlightAnnotations(pendingAnnotations) }
            defer {
                sendsInFlight -= 1
                settleLocalStopIfDone()
            }
            // However the send ends, a turn it filed sits on its page, whose separator now
            // shows the page's own title.
            defer {
                if startsNewPage {
                    sendsNewChatPage = false
                    refreshChatPageStatus()
                }
            }
            // A switch the window already shows runs this turn once it is saved.
            await providerSwitch?.value
            // A previously scheduled draft write must finish before the daemon submits it.
            await composerDraft.draftWriteTask?.value
            defer { if sendGeneration == generation { isPreparingSubmittedMessage = false } }
            followedTurnStreams += 1
            streamedReplyTargets[assistantMessageID] = assistantMessageID
            defer {
                followedTurnStreams -= 1
                streamedReplyTargets[assistantMessageID] = nil
                streamedRepliesAboveSteers[assistantMessageID] = nil
                // A turn the provider started on its own as this one ended (a Codex Goal's next
                // work turn) keeps the agent active, so no change of `providerTurnIsActive`
                // announces it, and its writes while this send streamed were not reloaded.
                if followedTurnStreams == 0 {
                    watchRunningTurnIfNeeded()
                    if followedHistoryIsStale { followHistory() }
                }
            }
            do {
                if usesComposerDraft, !restorableDraft.isEmpty || !imageDataURLs.isEmpty {
                    // Until the daemon submits the turn, the original editor content is a draft.
                    let saved = try await BoardTaskManager(modelContext: modelContext).saveDraft(
                        task.id, prompt: restorableDraft, imageDataURLs: imageDataURLs
                    )
                    composerDraft.lastSavedDraftEdit = saved.draftEditedAt
                }
                let submission = ConversationComposerSubmission(
                    text: usesComposerDraft ? restorableDraft : nil,
                    draftRevision: usesComposerDraft ? composerDraft.lastSavedDraftEdit?.timeIntervalSinceReferenceDate : nil
                )
                _ = try await conversationManager.setEffort(taskID: task.id, effort: modelSelection.selectedEffort)
                awaitsDispatch = false
                sendsAwaitingDispatch -= 1
                _ = try await conversationManager.send(taskID: task.id, text: text, imageDataURLs: imageDataURLs, mode: conversationMode, modelID: modelSelection.selectedModelID, composerSubmission: submission, contextPageIDs: contextPageIDs, startsNewChatPage: startsNewPage, onTurnStarting: {
                    // A turn the user already stopped, or one a newer send replaced, starts
                    // only to be stopped.
                    if sendGeneration == generation, !isPausingResponse { isResponding = true }
                }, onUpdate: { update in
                    if sendGeneration == generation, update.type == "started" {
                        isPreparingSubmittedMessage = false
                    }
                    applyStreamedUpdate(update, assistantMessageID: assistantMessageID, pendingAnnotations: pendingAnnotations)
                }, onUserInput: { request in
                    showUserInputRequest(request)
                })
                flushStreamedTextDeltas()
                if messages.first(where: { $0.id == assistantMessageID })?.text.isEmpty == true {
                    messages.removeAll { $0.id == assistantMessageID }
                }
                // A turn that finished despite a late stop has nothing left to continue. A
                // followed turn (one the daemon reattached) ends without an error when the
                // stop lands, so the daemon's state tells the two apart.
                if sendGeneration == generation, isPausingResponse { await conversationRuntime.refresh() }
                if sendGeneration == generation,
                   !(isPausingResponse && conversationRuntime.wasLastTurnInterrupted(threadID: task.activeConversationID ?? "")) {
                    hasPausedResponse = false
                }
                isStoppingTurnForGoal = false
                isComposerFocused = true
            } catch {
                // Text that streamed before the failure is part of what the window showed.
                flushStreamedTextDeltas()
                if task.authoringPluginID != nil, error is DaemonClientError {
                    pluginBridgeRecoveryError = error.localizedDescription
                }
                let stoppedBeforeStart = ConversationTurnLaunch.isStoppedBeforeStart(error)
                // Only this send's end consumes a goal pause or clear, however it ended.
                let stoppedForGoal = isStoppingTurnForGoal
                isStoppingTurnForGoal = false
                guard sendGeneration == generation else {
                    // A newer send owns the composer. A message stopped before the agent
                    // started on it never joined the conversation.
                    if stoppedBeforeStart {
                        messages.removeAll { $0.id == userMessageID || $0.id == assistantMessageID }
                    }
                    return
                }
                responseStartedAt = nil
                WorkspaceSettings.preferencesStore.removeObject(forKey: responseStartedAtDefaultsKey)
                if !stoppedBeforeStart, stoppedForGoal {
                    // A goal pause or clear ended the goal's turn; the goal row shows what is left.
                } else if !stoppedBeforeStart,
                   isPausingResponse || conversationRuntime.wasLastTurnInterrupted(threadID: task.activeConversationID ?? "") {
                    hasPausedResponse = true
                } else if !stoppedBeforeStart, let deliveredHistory = await historyIfSendReachedConversation(text, after: sendAnchorID) {
                    // The send failed after its prompt was saved to the conversation (for example,
                    // Codex exited after the turn started). Returning it to the composer would save
                    // it as an unsent draft and prefix it to the next message.
                    applyHistoryMessages(deliveredHistory)
                    // The comments went out with the prompt, so they are sent, not pending.
                    let deliveredIDs = Set(pendingAnnotations.map(\.id))
                    for index in annotations.indices where deliveredIDs.contains(annotations[index].id) {
                        annotations[index].pending = false
                    }
                    // Its turn was never filed on the new page, so the next message still starts it.
                    if startsNewPage { startsNewChatPage = true }
                    // A turn that ended while no daemon followed it, which the next daemon
                    // settled from the provider's state (recording what it missed), finished.
                    if !(await sendFinishedWhileDaemonWasDown(error, text: text)) {
                        errorMessage = error.localizedDescription
                    }
                } else {
                    messages.removeAll { $0.id == userMessageID || $0.id == assistantMessageID }
                    if usesComposerDraft {
                        let restored = stoppedBeforeStart
                            ? try? await conversationManager.reconcileLifecycleStatusOnOpen(taskID: task.id)
                            : nil
                        guard sendGeneration == generation else { return }
                        let savedText = restored?.hasUnsentDraft == true ? restored?.savedPrompt ?? "" : ""
                        let localText = draft
                        // A steer stopped with this message may already have returned locally or
                        // been merged with the daemon's restored draft. Keep text from both.
                        if savedText.isEmpty || savedText == localText || savedText == restorableDraft + "\n\n" + localText {
                            draft = [restorableDraft, localText].filter { !$0.isEmpty }.joined(separator: "\n")
                        } else if localText.isEmpty || savedText.hasSuffix("\n" + localText) {
                            draft = savedText
                        } else {
                            draft = [savedText, localText].joined(separator: "\n")
                        }
                        for page in recalledPages where !recalledChatPages.contains(where: { $0.id == page.id }) {
                            recalledChatPages.append(page)
                        }
                        if startsNewPage { startsNewChatPage = true }
                        let savedImages = restored?.hasUnsentDraft == true ? restored?.draftImageDataURLs ?? [] : []
                        var seenImages: Set<String> = []
                        let draftImages = Array((imageDataURLs + savedImages + pendingImages.map(\.dataURL))
                            .filter { seenImages.insert($0).inserted }.prefix(8))
                        pendingImages = draftImages.compactMap { dataURL in
                            guard let image = Self.image(fromDataURL: dataURL) else { return nil }
                            return PendingImage(dataURL: dataURL, image: image)
                        }
                        if restored != nil, draft == savedText, draftImages == savedImages {
                            composerDraft.settledText = draft
                            composerDraft.lastSavedDraftEdit = restored?.draftEditedAt
                        } else {
                            persistDraft(ifCurrentDraftEditedAt: restored?.draftEditedAt)
                        }
                    }
                    // A stop before the agent started is what the user asked for: the message
                    // is back in the composer and the conversation is where it was before it,
                    // still resumable when this was the Continue of an earlier stopped turn.
                    if stoppedBeforeStart {
                        hasPausedResponse = wasPausedBeforeSend
                    } else {
                        errorMessage = error.localizedDescription
                    }
                }
                isComposerFocused = true
            }

            guard sendGeneration == generation else { return }
            isResponding = false
            // A daemon restart can end this window's send stream while the provider turn
            // continues. Refreshing history reconnects the editor to that turn.
            if let recoveryError = pluginBridgeRecoveryError, errorMessage == recoveryError {
                followHistory()
            }
        }
    }

    /// How long streamed text may wait before it is shown: about a display frame. A provider
    /// streams a delta every few tokens; deltas that arrive within one frame are shown together.
    /// Showing them re-renders only the streaming reply's row (`LiveStreamedReply`), so text
    /// flows in every frame rather than in jumps.
    package static let streamedTextApplyInterval: UInt64 = 16_000_000

    /// Applies one update of a turn this window streams: its own send, or a running turn it
    /// watches (a CLI send, a schedule, or a turn the daemon reattached after a restart).
    package func applyStreamedUpdate(_ update: ConversationUpdate, assistantMessageID: String, pendingAnnotations: [ConversationAnnotation] = []) {
        let streamID = assistantMessageID
        // After a steer the stream writes below it, into the message it moved on to.
        let assistantMessageID = streamedReplyTargets[streamID] ?? streamID
        if update.type == "text_delta" {
            guard let delta = update.text else { return }
            bufferStreamedTextDelta(delta, messageID: assistantMessageID)
            return
        }
        // Every other update applies after the text that streamed before it.
        flushStreamedTextDeltas()
        switch update.type {
        case "assistant_final":
            guard let text = update.text else { return }
            // A reply that streamed before a steer finishes where it streamed; any other reply
            // above a newer user message, such as a steer, is not the one finishing.
            if let itemID = update.itemID, let recordedIndex = messages.firstIndex(where: { $0.id == itemID }) {
                // An answer already recorded as progress, because the provider ended its part
                // of the turn before the turn settled, is the turn's final answer where it stands.
                messages[recordedIndex].text = text
                messages[recordedIndex].phase = "final_answer"
            } else if let earlierIndex = takeStreamedReplyAboveSteer(stream: streamID, settling: text) {
                messages[earlierIndex].text = text
                messages[earlierIndex].phase = "final_answer"
                // Whatever of it streamed on after the steer is now part of that answer.
                if let continuationIndex = messages.firstIndex(where: { $0.id == assistantMessageID }) {
                    messages[continuationIndex].text = ""
                }
            } else if let messageIndex = messages.lastIndex(where: { $0.role == .assistant }),
               messages[messageIndex].asyncQuestions == nil,
               !messages[messageIndex...].contains(where: { $0.role == .user }) {
                messages[messageIndex].text = text
                messages[messageIndex].phase = "final_answer"
            } else {
                messages.append(ConversationMessage(
                    id: UUID().uuidString,
                    role: .assistant,
                    text: text,
                    phase: "final_answer"
                ))
            }
        case "assistant_progress":
            guard let itemID = update.itemID, let text = update.text else { return }
            if let index = messages.firstIndex(where: { $0.id == itemID }) {
                messages[index].text = text
                messages[index].phase = update.phase
                messages[index].asyncQuestions = update.asyncQuestions
            } else if let earlierIndex = takeStreamedReplyAboveSteer(stream: streamID, settling: text) {
                // Text that streamed before a steer becomes its item where it streamed.
                messages[earlierIndex] = ConversationMessage(
                    id: itemID,
                    role: .assistant,
                    text: text,
                    phase: update.phase,
                    asyncQuestions: update.asyncQuestions
                )
            } else if let placeholderIndex = messages.firstIndex(where: { $0.id == assistantMessageID }) {
                messages.insert(ConversationMessage(
                    id: itemID,
                    role: .assistant,
                    text: text,
                    phase: update.phase,
                    asyncQuestions: update.asyncQuestions
                ), at: placeholderIndex)
            } else {
                messages.append(ConversationMessage(
                    id: itemID,
                    role: .assistant,
                    text: text,
                    phase: update.phase,
                    asyncQuestions: update.asyncQuestions
                ))
            }
            if let placeholderIndex = messages.firstIndex(where: { $0.id == assistantMessageID }) {
                messages[placeholderIndex].text = ""
            }
        case "activity":
            guard let activity = update.activity else { return }
            if provider == .claude, activity.isContextCompaction {
                ConversationActivity.upsertCompaction(activity, into: &activities)
            } else if let index = activities.firstIndex(where: { $0.id == activity.id }) {
                activities[index] = activity
            } else {
                activities.append(activity)
            }
        case "chat_page_updated":
            refreshChatPageStatus()
        case "diff":
            break
        case "history", "completed":
            guard let history = update.history else { return }
            var mergedMessages = history.messages
            if update.type == "completed" {
                // The latest page can advance when a turn completes. The history merge
                // already keeps the loaded prefix before that page in its original position.
                let pageStart = history.earlierMessageCount.flatMap { _ in
                    history.messages.first.flatMap { first in
                        messages.firstIndex { $0.id == first.id }
                    }
                }
                if pageStart != nil || (history.earlierMessageCount ?? 0) == 0 {
                    for liveMessage in messages[(pageStart ?? messages.startIndex)...]
                        where !liveMessage.text.isEmpty && liveMessage.id != submittedPromptBubbleID {
                        if let persistedIndex = mergedMessages.firstIndex(where: { $0.id == liveMessage.id }) {
                            if mergedMessages[persistedIndex].text.isEmpty {
                                mergedMessages[persistedIndex] = liveMessage
                            }
                            continue
                        }
                        // A sent message is persisted with its mention block, which the live copy lacks.
                        let alreadyPersisted = mergedMessages.contains {
                            $0.role == liveMessage.role && MentionText.sameUserText($0.text, liveMessage.text)
                        }
                        if !alreadyPersisted {
                            mergedMessages.append(liveMessage)
                        }
                    }
                }
            }
            applyHistoryMessages(history, mergedMessages)
            answeredAsyncQuestionIDs = Set(history.answeredAsyncQuestionIDs)
            applyHistoryActivities(history)
            if update.type == "completed" {
                let sentIDs = Set(pendingAnnotations.map(\.id))
                for index in annotations.indices where sentIDs.contains(annotations[index].id) {
                    annotations[index].pending = false
                }
                if let responseStartedAt {
                    let duration = Self.elapsedSeconds(since: responseStartedAt, now: Date())
                    completedResponseDuration = duration
                    WorkspaceSettings.preferencesStore.set(duration, forKey: completedResponseDurationDefaultsKey)
                    WorkspaceSettings.preferencesStore.removeObject(forKey: responseStartedAtDefaultsKey)
                }
                // Fold by the same rule as a load, so a commentary-only turn keeps its replies.
                collapsedProgressTurnIDs.formUnion(Self.answeredTurnIDs(in: history.messages))
                Task { await refreshWorkspaceChanges() }
            }
        case "queue_changed":
            refreshQueuedMessages()
        case "queued_message_started":
            // A follow-up the stream delivers next is its own turn: its message shows at once,
            // and the replies streamed after it go below it. The settled history replaces it.
            let messageID = "queued-\(update.itemID ?? UUID().uuidString)"
            guard !messages.contains(where: { $0.id == messageID }) else { return }
            moveStreamedReplies()
            messages.append(ConversationMessage(id: messageID, role: .user, text: update.message ?? "", imageDataURLs: update.imageDataURLs ?? []))
            refreshQueuedMessages()
        case "steered_message":
            let steered = update.message ?? ""
            // The provider echoes a steer with its mention block, which the local copy lacks.
            if let index = unechoedLocalSteers.firstIndex(where: { MentionText.sameUserText($0, steered) }) {
                unechoedLocalSteers.remove(at: index)
            } else {
                unconfirmedStreamedSteers.append(steered)
                let steerID = UUID().uuidString
                liveSteerMessageIDs.insert(steerID)
                moveStreamedRepliesBelowSteer()
                messages.append(ConversationMessage(id: steerID, role: .user, text: steered, imageDataURLs: update.imageDataURLs ?? []))
            }
            if let message = update.message, MentionText.sameUserText(draft, message) {
                replaceDraft("", origin: "streamed_steer_echo")
            }
        case "action_notice":
            actionNotice = update.message
        default:
            break
        }
    }
    package func queueDraftForAfterTurn() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imageDataURLs = pendingImages.map(\.dataURL)
        guard !text.isEmpty || !imageDataURLs.isEmpty else { return }
        do {
            _ = try conversationManager.queueMessage(taskID: task.id, text: text, imageDataURLs: imageDataURLs)
            clearHandedOffDraft(origin: "queue_accepted")
            refreshQueuedMessages()
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    package func beginEditingQueuedMessage(_ message: QueuedConversationMessage) {
        queuedMessageEditText = message.text
        editingQueuedMessageID = message.id
    }

    /// Saves the edited text in place; a follow-up claimed meanwhile keeps its row's editor
    /// closed and reports why.
    package func saveQueuedMessageEdit(_ message: QueuedConversationMessage) {
        let edited = queuedMessageEditText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Like the disabled Save button, Return keeps the editor open on text that can't be saved.
        guard !edited.isEmpty || !(message.imageDataURLs ?? []).isEmpty else { return }
        defer { editingQueuedMessageID = nil }
        guard edited != message.text else { return }
        do {
            _ = try conversationManager.editQueuedMessage(taskID: task.id, messageID: message.id, text: queuedMessageEditText)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
        refreshQueuedMessages()
    }

    package func removeQueuedMessage(_ message: QueuedConversationMessage) {
        do {
            try conversationManager.removeQueuedMessage(taskID: task.id, messageID: message.id)
            refreshQueuedMessages()
        } catch { errorMessage = error.localizedDescription }
    }

    /// Steers the active turn with a queued follow-up. Its row leaves the queue and its bubble
    /// joins the transcript at once; the daemon and the provider catch up in the background.
    package func steerQueuedMessage(_ message: QueuedConversationMessage) {
        guard !steeringQueuedMessageIDs.contains(message.id) else { return }
        steeringQueuedMessageIDs.insert(message.id)
        let steer = PendingLocalSteer(text: message.text, imageDataURLs: message.imageDataURLs ?? [])
        showLocalSteer(steer)
        errorMessage = nil
        // The transcript records the steer as of now, where it shows, though it reaches the daemon
        // only after the steers sent before it.
        let sentAt = Date()
        deliverSteerInOrder {
            defer { steeringQueuedMessageIDs.remove(message.id) }
            do {
                let outcome = try await conversationManager.steerQueuedMessage(taskID: task.id, messageID: message.id, sentAt: sentAt)
                settleLocalSteer(steer, delivered: outcome.accepted)
                refreshQueuedMessages()
                guard !outcome.accepted else { return }
                // The turn ended first, so the follow-up runs as a turn of its own.
                if let history = try? await conversationManager.history(taskID: task.id, messageLimit: Self.historyPageSize) {
                    applyHistoryMessages(history)
                    applyHistoryActivities(history)
                    answeredAsyncQuestionIDs = Set(history.answeredAsyncQuestionIDs)
                }
            } catch {
                settleLocalSteer(steer, delivered: false)
                refreshQueuedMessages()
                // The message it steered was stopped first: the follow-up stays in the queue, needing action.
                if !ConversationTurnLaunch.isStoppedBeforeStart(error) { errorMessage = error.localizedDescription }
            }
        }
    }

    /// Steers the active turn with the composer's draft. The message shows in the transcript
    /// and the composer clears at once; the daemon and the provider catch up in the background.
    package func steerCurrentTurn() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = pendingImages
        let imageDataURLs = images.map(\.dataURL)
        guard !text.isEmpty || !imageDataURLs.isEmpty else { return }
        let steer = PendingLocalSteer(text: text, imageDataURLs: imageDataURLs)
        showLocalSteer(steer)
        clearHandedOffDraft(origin: "steer_started")
        errorMessage = nil
        let sentAt = Date()
        deliverSteerInOrder {
            do {
                let accepted = try await conversationManager.steer(taskID: task.id, text: text, imageDataURLs: imageDataURLs, sentAt: sentAt)
                settleLocalSteer(steer, delivered: accepted)
                guard !accepted else { return }
                // The turn ended first, so the message runs as a turn of its own.
                _ = try await conversationManager.queueMissedSteer(taskID: task.id, text: text, imageDataURLs: imageDataURLs)
                refreshQueuedMessages()
                if let history = try? await conversationManager.history(taskID: task.id, messageLimit: Self.historyPageSize) {
                    applyHistoryMessages(history)
                    applyHistoryActivities(history)
                }
            } catch {
                // Nothing took the message, so it returns to the composer.
                settleLocalSteer(steer, delivered: false)
                draft = [text, draft].filter { !$0.isEmpty }.joined(separator: "\n")
                if pendingImages.isEmpty { pendingImages = images }
                persistDraft()
                refreshQueuedMessages()
                // A stop of the message it steered is what the user asked for, not a failure.
                if !ConversationTurnLaunch.isStoppedBeforeStart(error) { errorMessage = error.localizedDescription }
            }
        }
    }

    package func retryQueuedMessage(_ message: QueuedConversationMessage) {
        Task { @MainActor in
            do {
                let retried = try await conversationManager.retryQueuedMessage(taskID: task.id, messageID: message.id, onUserInput: { request in
                    showUserInputRequest(request)
                })
                guard retried else {
                    throw BridgeCommandError(code: "operation_failed", message: "The queued follow-up still needs your attention.")
                }
                let history = try await conversationManager.history(taskID: task.id, messageLimit: Self.historyPageSize)
                applyHistoryMessages(history)
                applyHistoryActivities(history)
                answeredAsyncQuestionIDs = Set(history.answeredAsyncQuestionIDs)
                refreshQueuedMessages()
                errorMessage = nil
            } catch { errorMessage = error.localizedDescription }
        }
    }

    package func addImageData(_ data: Data) throws {
        guard pendingImages.count < 8, let image = Platform.services.attachmentImage(from: data),
              let previewImage = PHPlatformImage(data: image.previewData) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Choose up to 8 valid images that fit within 10 MB after encoding.")
        }
        pendingImages.append(PendingImage(dataURL: "data:\(image.mimeType);base64,\(image.data.base64EncodedString())", image: previewImage))
        persistDraft()
    }

    /// The attach button's file panel. Only images can be attached for now; other file
    /// types widen `allowedContentTypes` once the conversation can send them.
    package func chooseAttachments() {
        let request = FileChooserRequest(
            title: "Attach files", prompt: "Attach", choosesFiles: true, choosesDirectories: false,
            allowsMultipleSelection: true, imagesOnly: true
        )
        Platform.services.chooseFiles(request) { urls in
            guard let urls else { return }
            DispatchQueue.main.async {
                // One unreadable, over-limit or non-image file does not drop the rest; the first error is shown.
                // Go to Folder can still pick a file the panel's type filter greys out, so the type is checked here too.
                var firstError: String?
                for url in urls {
                    guard Platform.services.isImageFile(url) else {
                        firstError = firstError ?? "Only images can be attached for now; \(url.lastPathComponent) is not an image."
                        continue
                    }
                    do { try addImageData(try Data(contentsOf: url)) } catch { firstError = firstError ?? error.localizedDescription }
                }
                if let firstError { errorMessage = firstError }
                composerDraft.focusRequest += 1
            }
        }
    }
}
