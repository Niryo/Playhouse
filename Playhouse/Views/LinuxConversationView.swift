#if os(Linux)
import Foundation
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

@MainActor @Observable
private final class LinuxConversationPresentation {
    enum ExternalTurn: Equatable {
        case inactive
        case active(generation: UUID?)
        case settled(revision: Int?)
    }

    private(set) var draft: String
    private(set) var provider: ConversationProvider
    private(set) var answers: [String: String] = [:]
    private(set) var answering = false
    private(set) var switchingProvider = false
    private var models: [ConversationProvider: [ConversationModelOption]] = [:]
    private var draftImages: [String]
    var history = ConversationHistory(messages: [], activities: [], diff: nil)
    var streamingText = ""
    var error: String?
    var ready = false
    var isSending = false
    var interrupted = false
    var stopConfirmation: String?
    var pendingQuestion: ConversationUserInputRequest?
    var repositorySearch = ""
    var repositoryChoices: [String] = []
    var repositoryParent: String?
    var repositoryError: String?

    private let modelContext: PlayhouseModelContext
    private let isNewTask: Bool
    var composerSchedule: ComposerSchedule?
    private var scheduleDraftState: ScheduleDraftState

    struct ScheduleDraftState: Equatable {
        let kind: TaskScheduleKind?
        let text: String
        let images: [String]

        init(task: BoardTask) {
            kind = task.scheduleKind
            text = task.hasUnsentDraft ? task.savedPrompt ?? "" : ""
            images = task.draftImageDataURLs
        }
    }
    private(set) var savingSchedule = false
    private let taskID: UUID
    private let manager: RemoteConversationManager
    private let daemon: DaemonClient
    private let runtime: ConversationRuntimeModel
    private var background: Task<Void, Never>?
    @ObservationIgnored private var externalTurnNeedsRefresh = false
    @ObservationIgnored private var loadedExternalRevision: Int?
    private var draftNeedsSave = false
    private var draftDebounce: Task<Void, Never>?
    private var persistedDraft: Task<Void, Never>?
    private var lastSavedDraftEdit: Date?

    init(task: BoardTask, modelContext: PlayhouseModelContext, isNewTask: Bool) {
        let daemon = DaemonClient(configuration: .fromEnvironment())
        let runtime = ConversationRuntimeModel(client: daemon)
        self.modelContext = modelContext
        self.isNewTask = isNewTask
        self.daemon = daemon
        self.runtime = runtime
        manager = RemoteConversationManager(daemon: daemon, runtime: runtime, modelContext: modelContext)
        taskID = task.id
        draft = task.hasUnsentDraft ? task.savedPrompt ?? "" : ""
        draftImages = task.draftImageDataURLs
        provider = task.conversationProvider
        scheduleDraftState = ScheduleDraftState(task: task)
        if !ComposerSchedule.isExistingConversation(task) { composerSchedule = ComposerSchedule(task: task) }
    }

    var hasUnsavedDraftContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draftImages.isEmpty
    }
    var hasTurnHistory: Bool { !history.messages.isEmpty || !history.activities.isEmpty }
    var isRunning: Bool { isSending || runtime.isTurnActive(taskID: taskID) }
    var externalTurn: ExternalTurn {
        guard ready, !isSending else { return .inactive }
        let snapshot = runtime.snapshot
        let id = taskID.uuidString
        if snapshot.isTurnActive(taskID: id) { return .active(generation: snapshot.activeTurnGenerations?[id]) }
        return .settled(revision: snapshot.conversationRevisions[id])
    }
    var canSend: Bool {
        ready && !switchingProvider && !isRunning && pendingQuestion == nil &&
            !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSchedule: Bool {
        ready && !switchingProvider && !isRunning && pendingQuestion == nil && hasUnsavedDraftContent && !savingSchedule
    }

    func open() {
        guard background == nil else { return }
        runtime.start()
        background = Task { [weak self] in
            guard let self else { return }
            do {
                loadedExternalRevision = runtime.snapshot.conversationRevisions[taskID.uuidString]
                let opened = try await manager.historyOnOpen(taskID: taskID, messageLimit: ConversationHistory.windowPageSize)
                history = opened.history
                showQuestion(opened.history.pendingUserInputRequest)
                ready = true
                refreshModels()
            } catch where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {}
        }
    }

    func followExternalTurn(_ turn: ExternalTurn) async {
        guard turn == externalTurn, !Task.isCancelled else { return }
        switch turn {
        case .inactive:
            return
        case .active:
            externalTurnNeedsRefresh = true
        case .settled(let revision):
            guard externalTurnNeedsRefresh || loadedExternalRevision != revision else { return }
        }
        do {
            let current = try await manager.history(taskID: taskID, messageLimit: ConversationHistory.windowPageSize)
            guard turn == externalTurn, !Task.isCancelled else { return }
            history = current
            showQuestion(current.pendingUserInputRequest)
            streamingText = ""
            switch turn {
            case .active:
                _ = try await manager.watch(taskID: taskID, onUpdate: apply, onUserInput: { self.showQuestion($0) })
            case .settled(let revision):
                loadedExternalRevision = revision
                externalTurnNeedsRefresh = false
            case .inactive:
                break
            }
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }

    func close() {
        background?.cancel()
        background = nil
        runtime.stop()
        flushDraft()
    }

    func edit(_ value: String) {
        guard value != draft else { return }
        draft = value
        draftNeedsSave = true
        draftDebounce?.cancel()
        draftDebounce = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(750))
                self?.draftDebounce = nil
                self?.flushDraft()
            } catch {}
        }
    }

    func loadRepositories() async {
        do {
            let result = try await daemon.call("workspace.repositories.list")
            repositoryParent = result.object?["root"]?.string
            repositoryChoices = try result.object?["repositories"]?.decoded([String].self) ?? []
            repositoryError = nil
        } catch {
            repositoryParent = nil
            repositoryChoices = []
            repositoryError = error.localizedDescription
        }
    }

    func addRepository(_ path: String) async -> Bool {
        do {
            _ = try await daemon.call("task.repository.add", [
                "taskID": .string(taskID.uuidString), "repositoryPath": .string(path),
            ])
            repositoryError = nil
            return true
        } catch {
            repositoryError = error.localizedDescription
            return false
        }
    }

    func finishSavingDraft() async {
        flushDraft()
        await persistedDraft?.value
    }

    func discardPendingTask() async throws -> Bool {
        draftDebounce?.cancel()
        draftDebounce = nil
        draftNeedsSave = false
        await persistedDraft?.value
        guard !hasUnsavedDraftContent else { return false }
        _ = try await BoardTaskManager(modelContext: modelContext).discardEmptyTask(taskID, clearingDraftEditedAt: lastSavedDraftEdit)
        return true
    }

    private func flushDraft() {
        draftDebounce?.cancel()
        draftDebounce = nil
        guard draftNeedsSave else { return }
        draftNeedsSave = false
        let previous = persistedDraft
        let value = draft
        let images = draftImages
        persistedDraft = Task { [self] in
            await previous?.value
            await saveDraft(value, images: images)
        }
    }

    func send() { startTurn(text: draft, useDraft: true) }

    func observeScheduledDraft(_ state: ScheduleDraftState) {
        let previous = scheduleDraftState
        scheduleDraftState = state
        guard previous.kind == .once, state.kind == nil, state.text.isEmpty, state.images.isEmpty,
              !draftNeedsSave, draft == previous.text, draftImages == previous.images else { return }
        draft = ""
        draftImages = []
        composerSchedule = nil
    }

    func saveScheduleEdit(_ selection: ComposerSchedule, existingConversation: Bool) async -> Bool {
        guard !savingSchedule else { return false }
        if let validation = selection.validationMessage() {
            error = validation
            return false
        }
        savingSchedule = true
        defer { savingSchedule = false }
        let hasDraft = hasUnsavedDraftContent
        var request = selection.request(prompt: hasDraft ? draft : "", imageDataURLs: hasDraft ? draftImages : [],
                                        mode: .code, modelID: nil)
        request.keepsPayload = !hasDraft
        if hasDraft { await finishSavingDraft() }
        do {
            _ = try await BoardTaskManager(modelContext: modelContext).setSchedule(taskID, request)
            if !existingConversation { composerSchedule = selection }
            PlayhouseDiagnostics.record("ui.task.schedule_edited", fields: ["taskID": taskID.uuidString, "kind": selection.kind.rawValue])
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func clearSchedule() async -> Bool {
        if hasUnsavedDraftContent { await finishSavingDraft() }
        do {
            let result = try await BoardTaskManager(modelContext: modelContext).clearSchedule(taskID)
            if !hasUnsavedDraftContent {
                draft = result.hasUnsentDraft ? result.savedPrompt ?? "" : ""
                draftImages = result.draftImageDataURLs ?? []
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func saveSchedule(existingConversation: Bool) async -> Bool {
        guard let schedule = composerSchedule, canSchedule else { return false }
        if let validation = schedule.validationMessage() {
            error = validation
            return false
        }
        let request = schedule.request(prompt: draft, imageDataURLs: draftImages, mode: .code, modelID: nil)
        savingSchedule = true
        defer { savingSchedule = false }
        await finishSavingDraft()
        do {
            _ = try await BoardTaskManager(modelContext: modelContext).setSchedule(taskID, request)
            PlayhouseDiagnostics.record("ui.task.scheduled", fields: ["taskID": taskID.uuidString, "kind": schedule.kind.rawValue])
            if existingConversation { composerSchedule = nil }
            if schedule.kind == .once {
                do {
                    try await manager.nameScheduledTask(taskID: taskID)
                } catch {
                    PlayhouseDiagnostics.record("ui.task.schedule_title.failed", fields: ["taskID": taskID.uuidString])
                }
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func resume() {
        guard interrupted else { return }
        startTurn(text: "Continue with the same request from where you left off.", useDraft: false)
    }

    private func startTurn(text: String, useDraft: Bool) {
        let submitted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !switchingProvider, !isRunning, !submitted.isEmpty, pendingQuestion == nil else { return }
        interrupted = false
        flushDraft()
        let prior = persistedDraft
        let original = draft
        let images = useDraft ? draftImages : []
        if useDraft {
            draft = ""
            draftImages = []
        }
        streamingText = ""
        error = nil
        isSending = true
        let anchorID = history.messages.last?.id
        let optimistic = ConversationMessage(id: UUID().uuidString, role: .user, text: submitted)
        history.messages.append(optimistic)
        Task { [self] in
            await prior?.value
            defer { isSending = false }
            do {
                history = try await manager.send(taskID: taskID, text: submitted, imageDataURLs: images, onUpdate: apply, onUserInput: { self.showQuestion($0) })
                streamingText = ""
            } catch {
                var accepted = false
                if let latest = try? await manager.history(taskID: taskID, messageLimit: ConversationHistory.windowPageSize) {
                    history = latest
                    accepted = latest.containsSubmittedPrompt(submitted, after: anchorID)
                }
                if !accepted {
                    history.messages.removeAll { $0.id == optimistic.id }
                    if useDraft, draft.isEmpty {
                        draft = original
                        draftImages = images
                        draftNeedsSave = true
                        flushDraft()
                    }
                }
                if !interrupted { self.error = error.localizedDescription }
            }
        }
    }

    func stop() { interrupt(confirmationID: nil) }

    func declineStop() { stopConfirmation = nil }

    func confirmStop() {
        guard let id = stopConfirmation else { return }
        stopConfirmation = nil
        interrupt(confirmationID: id)
    }

    private func interrupt(confirmationID: String?) {
        Task { [self] in
            do {
                if try await manager.interrupt(taskID: taskID, confirmationID: confirmationID) {
                    interrupted = true
                    error = nil
                }
            } catch let confirmation as ConversationStopConfirmation {
                stopConfirmation = confirmation.id
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func steer() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRunning, !value.isEmpty else { return }
        flushDraft()
        let prior = persistedDraft
        let images = draftImages
        Task { [self] in
            await prior?.value
            do {
                guard try await manager.steer(taskID: taskID, text: value, imageDataURLs: images) else { return }
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == value {
                    draft = ""
                    draftImages = []
                    draftNeedsSave = true
                    flushDraft()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func saveDraft(_ value: String, images: [String]) async {
        let isEmpty = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty
        let clearsPendingDraft = isNewTask && isEmpty
        let expectedEdit = clearsPendingDraft ? lastSavedDraftEdit : nil
        if clearsPendingDraft && expectedEdit == nil { return }
        do {
            let editedAt = Date()
            _ = try await BoardTaskManager(modelContext: modelContext).saveDraft(
                taskID, prompt: value, imageDataURLs: images, editedAt: editedAt, ifCurrentDraftEditedAt: expectedEdit
            )
            lastSavedDraftEdit = isEmpty ? nil : editedAt
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }

    func changeProvider(_ choice: ConversationProvider) {
        guard ready, !switchingProvider, !isRunning, pendingQuestion == nil, choice != provider else { return }
        switchingProvider = true
        Task { [self] in
            defer { switchingProvider = false }
            do {
                let switched = try await manager.setProvider(taskID: taskID, provider: choice)
                provider = choice
                history.providerBoundaries = switched.providerBoundaries
                history = try await manager.history(taskID: taskID, messageLimit: ConversationHistory.windowPageSize)
                refreshModels()
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func refreshModels() {
        let current = provider
        Task { [weak self] in
            guard let self else { return }
            if let options = try? await manager.models(taskID: taskID), current == provider {
                models[current] = options
            }
        }
    }

    func assistantLabel(_ message: ConversationMessage) -> String {
        let sender = message.provider ?? provider
        let options = models[sender] ?? (try? manager.cachedModels(taskID: taskID, provider: sender)) ?? []
        let name = options.first { $0.id == message.modelID }?.name
        let fallback = message.modelID == sender.defaultModelID ? sender.defaultModelName : nil
        return sender.assistantLabel(modelName: name ?? fallback)
    }

    func chooseAnswer(_ answer: String, questionID: String) {
        answers[questionID] = answer
    }

    func submitAnswers() {
        guard let request = pendingQuestion, !answering else { return }
        let payload = Dictionary(uniqueKeysWithValues: request.questions.compactMap { question in
            answers[question.id].map { (question.id, [$0]) }
        })
        guard payload.count == request.questions.count else { return }
        answering = true
        Task { [self] in
            defer { answering = false }
            do {
                if try await manager.answerUserInput(taskID: taskID, request: request, answers: payload, onUpdate: apply) {
                    if pendingQuestion?.id == request.id { showQuestion(nil) }
                    error = nil
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func showQuestion(_ question: ConversationUserInputRequest?) {
        if pendingQuestion?.id != question?.id { answers = [:] }
        pendingQuestion = question
    }

    private func apply(_ update: ConversationUpdate) {
        if let updated = update.history {
            history = updated
            showQuestion(updated.pendingUserInputRequest)
            streamingText = ""
            return
        }
        switch update.type {
        case "text_delta": streamingText += update.text ?? ""
        case "assistant_final", "assistant_progress":
            if let text = update.text, !text.isEmpty {
                let id = update.itemID ?? UUID().uuidString
                let message = ConversationMessage(id: id, role: .assistant, text: text)
                if let index = history.messages.firstIndex(where: { $0.id == id }) {
                    history.messages[index] = message
                } else {
                    history.messages.append(message)
                }
                streamingText = ""
            }
        case "activity":
            guard let activity = update.activity else { return }
            if let index = history.activities.firstIndex(where: { $0.id == activity.id }) {
                history.activities[index] = activity
            } else {
                history.activities.append(activity)
            }
        default: break
        }
    }
}

package struct LinuxConversationView: PHView {
    @PHState private var presentation: LinuxConversationPresentation
    private let task: BoardTask
    private let onBack: () -> Void

    private let isNewTask: Bool
    private let presentScheduleOnOpen: TaskScheduleKind?
    @PHState private var showingRepositories = false
    @PHState private var showingSchedule = false
    @PHState private var scheduleSelection = ComposerSchedule()

    package init(task: BoardTask, context: PlayhouseModelContext, isNewTask: Bool = false,
                 presentScheduleOnOpen: TaskScheduleKind? = nil, onBack: @escaping () -> Void) {
        self.isNewTask = isNewTask
        self.presentScheduleOnOpen = presentScheduleOnOpen
        self.task = task
        self.onBack = onBack
        _presentation = PHState(wrappedValue: LinuxConversationPresentation(task: task, modelContext: context, isNewTask: isNewTask))
    }

    package var body: some PHView {
        let externalTurn = presentation.externalTurn
        let scheduleDraft = LinuxConversationPresentation.ScheduleDraftState(task: task)
        return AtomStack(props: StackProps(spacing: 0, align: "leading"),
                  common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "topLeading")) {
            header
            AtomScroll(common: AtomCommon(testID: "conversation-transcript", fillWidth: true, fillHeight: true)) {
                transcript
            }
            AtomDivider()
            composer
        }
        .onAppear { presentation.open() }
        .task {
            if let presentScheduleOnOpen {
                scheduleSelection = ComposerSchedule(kind: presentScheduleOnOpen, taskTitle: task.title)
                showingSchedule = true
            }
        }
        .onDisappear { presentation.close() }
        .task(id: externalTurn) { await presentation.followExternalTurn(externalTurn) }
        .task(id: scheduleDraft) { presentation.observeScheduledDraft(scheduleDraft) }
        .sheet(isPresented: $showingRepositories) { repositoryPicker }
        .sheet(isPresented: PHBinding(
            get: { presentation.stopConfirmation != nil },
            set: { if !$0 { presentation.declineStop() } }
        )) {
            stopSheet
        }
    }

    private var header: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(fillWidth: true, paddingX: 26, paddingY: 15)) {
            AtomButton(common: AtomCommon(testID: "back-to-board-button", label: "Back to Kanban"), action: {
                Task {
                    if isNewTask, presentation.ready, !presentation.isRunning, !presentation.hasTurnHistory,
                       !presentation.hasUnsavedDraftContent, !task.repositoryWorktrees.contains(where: { !$0.isPending }) {
                        do {
                            guard try await presentation.discardPendingTask() else { return }
                        } catch {
                            presentation.error = error.localizedDescription
                            return
                        }
                    } else {
                        await presentation.finishSavingDraft()
                    }
                    onBack()
                }
            }) {
                AtomIcon(props: IconProps(name: PHIcon.chevronBackward.name, size: 13, weight: "semibold"))
            }
            TaskConversationTitle(title: task.title)
            AtomSpacer()
            AtomButton(props: ButtonProps(style: "borderless"),
                       common: AtomCommon(testID: "add-conversation-repository-button", label: "Add repository"),
                       action: openRepositoryPicker) {
                AtomIcon(props: IconProps(name: PHIcon.plus.name, size: 12, weight: "semibold"))
            }
        }
    }

    private func openRepositoryPicker() {
        presentation.repositorySearch = ""
        showingRepositories = true
        Task { await presentation.loadRepositories() }
    }

    private var repositoryPicker: some PHView {
        let search = presentation.repositorySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let repositories = presentation.repositoryChoices.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        return AtomStack(props: StackProps(spacing: 10, align: "leading"),
                         common: AtomCommon(testID: "conversation-repository-picker", width: 300, padding: 14)) {
            if let parent = presentation.repositoryParent {
                AtomText(props: TextProps(text: "Suggestions from \(parent)", size: 10, color: "secondary", lineLimit: 1),
                         common: AtomCommon(testID: "conversation-repository-suggestion-parent"))
            }
            AtomTextField(props: TextFieldProps(text: presentation.repositorySearch, placeholder: "Find a repository", autoFocus: true),
                          common: AtomCommon(testID: "conversation-repository-search", fillWidth: true),
                          onChange: { presentation.repositorySearch = $0 },
                          onEscape: { showingRepositories = false })
            if let error = presentation.repositoryError {
                AtomText(props: TextProps(text: error, size: 11, color: "red"))
            }
            AtomScroll(common: AtomCommon(height: 190, fillWidth: true)) {
                PHForEach(repositories, id: \.self) { repository in
                    AtomButton(props: ButtonProps(style: "borderless"),
                               common: AtomCommon(label: repository, fillWidth: true),
                               action: { Task { if await presentation.addRepository(repository) { showingRepositories = false } } }) {
                        AtomLabel(props: LabelProps(text: URL(fileURLWithPath: repository).lastPathComponent, icon: PHIcon.folder.name))
                    }
                }
            }
            AtomButton(common: AtomCommon(testID: "close-conversation-repository-picker"), action: { showingRepositories = false }) {
                AtomText(props: TextProps(text: "Close"))
            }
        }
    }

    private var emptyConversation: some PHView {
        let names = task.repositoryWorktrees.map { URL(fileURLWithPath: $0.repositoryPath).lastPathComponent }
        return AtomStack(props: StackProps(spacing: 16, align: "center"), common: AtomCommon(
            testID: "empty-conversation", minHeight: 320, fillWidth: true, frameAlign: "center"
        )) {
            AtomText(props: TextProps(text: names.isEmpty ? "No repository selected" : names.joined(separator: " · "),
                                      size: 24, weight: "semibold", align: "center"),
                     common: AtomCommon(testID: "empty-conversation-repository-title"))
            if names.isEmpty {
                AtomStack(props: StackProps(spacing: 10, align: "center")) {
                    AtomButton(props: ButtonProps(style: "plain"), common: AtomCommon(
                        testID: "empty-conversation-add-repository-button", label: "Add repository", width: 44, height: 44
                    ), action: openRepositoryPicker) {
                        AtomStack(props: StackProps(fill: "accent", fillOpacity: 0.14, capsule: true, stroke: "accent", strokeOpacity: 0.22),
                                  common: AtomCommon(width: 44, height: 44)) {
                            AtomIcon(props: IconProps(name: PHIcon.plus.name, size: 18, weight: "semibold", color: "accent"))
                        }
                    }
                    AtomText(props: TextProps(text: "Add repositories to the task's context", size: 13, weight: "medium", color: "secondary", align: "center"),
                             common: AtomCommon(testID: "empty-conversation-add-repository-caption"))
                }
            } else {
                AtomText(props: TextProps(text: "Send a message", size: 13, color: "secondary"), common: AtomCommon(testID: "model-prompt"))
            }
        }
    }

    private var stopSheet: some PHView {
        AtomStack(props: StackProps(spacing: 12, align: "leading"),
                  common: AtomCommon(width: 360, padding: 24)) {
            AtomText(props: TextProps(text: "Stop background work?", size: 17, weight: "semibold"),
                     common: AtomCommon(testID: "stop-background-work-title"))
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomSpacer()
                AtomButton(props: ButtonProps(style: "bordered"),
                           common: AtomCommon(testID: "keep-background-running", label: "Keep Running"),
                           action: presentation.declineStop) {
                    AtomText(props: TextProps(text: "Keep Running"))
                }
                AtomButton(props: ButtonProps(style: "prominent", destructive: true),
                           common: AtomCommon(testID: "stop-all-background-work", label: "Stop All"),
                           action: presentation.confirmStop) {
                    AtomText(props: TextProps(text: "Stop All"))
                }
            }
        }
    }

    private enum TranscriptRow: Identifiable {
        case message(ConversationMessage)
        case boundary(ConversationProviderBoundary)

        var id: String {
            switch self {
            case .message(let message): message.id
            case .boundary(let boundary): boundary.id
            }
        }
    }

    private var transcript: some PHView {
        let history = presentation.history
        let messages = history.messages.filter { !$0.text.isEmpty }
        let visibleIDs = Set(messages.map(\.id))
        let loadedIDs = history.messages.map(\.id)
        let boundaries = TranscriptRowAnchors.rowsByRenderedAnchor(history.providerBoundaries, renderedIDs: visibleIDs) { boundary in
            boundary.afterMessageID.flatMap {
                TranscriptRowAnchors.visibleAnchor(after: $0, loadedIDs: loadedIDs, visibleIDs: visibleIDs)
            }
        }
        let rows: [TranscriptRow] = messages.flatMap { message in
            [.message(message)] + (boundaries[message.id] ?? []).map(TranscriptRow.boundary)
        }
        return AtomStack(props: StackProps(spacing: 16, align: "leading"),
                         common: AtomCommon(fillWidth: true, frameAlign: "topLeading", padding: 24)) {
            if presentation.ready && rows.isEmpty && !presentation.isRunning { emptyConversation }
            PHForEach(rows) { row in
                switch row {
                case .message(let message):
                    messageRow(message)
                case .boundary(let boundary):
                    AtomStack(props: StackProps(axis: "h", spacing: 10), common: AtomCommon(fillWidth: true, paddingY: 4)) {
                        AtomDivider()
                        AtomText(props: TextProps(text: "Conversation switched to \(boundary.provider.displayName)",
                                                  size: 11, weight: "semibold", color: "secondary"),
                                 common: AtomCommon(testID: "provider-boundary-\(boundary.provider.rawValue)", fixedSize: true))
                        AtomDivider()
                    }
                }
            }
            if !presentation.streamingText.isEmpty {
                AtomText(props: TextProps(text: presentation.streamingText, wrap: true, selectable: true),
                         common: AtomCommon(testID: "conversation-streaming-text"))
            }
            if let request = presentation.pendingQuestion {
                questionPanel(request)
            }
        }
    }

    private func messageRow(_ message: ConversationMessage) -> some PHView {
        let user = message.role == .user
        let automatic = message.isPlayhouseSent
        let displayText = automatic ? PlayhouseSentMessage.displayText(message.text) : message.text
        return AtomStack(props: StackProps(axis: "h", align: "top"),
                         common: AtomCommon(maxWidth: 764, fillWidth: true, frameAlign: "center")) {
            if user { AtomSpacer() }
            AtomStack(props: StackProps(spacing: 6, align: user ? "trailing" : "leading"),
                      common: AtomCommon(maxWidth: 620, frameAlign: user ? "trailing" : "leading")) {
                if !user {
                    AtomText(props: TextProps(text: presentation.assistantLabel(message), size: 11, weight: "semibold", color: "secondary"),
                             common: AtomCommon(testID: "assistant-provider-\(message.id)"))
                }
                if automatic {
                    AtomText(props: TextProps(text: PlayhouseSentMessage.senderLabel(message.text), size: 10,
                                              weight: "medium", color: "secondary"))
                }
                AtomStack(props: StackProps(align: "leading", fill: automatic ? "primary" : user ? "input" : "panel",
                                            fillOpacity: automatic ? 0.04 : nil, cornerRadius: user ? 10 : 17,
                                            stroke: user ? "primary" : nil, strokeOpacity: user ? 0.18 : nil, strokeWidth: user ? 1 : nil,
                                            dash: automatic ? [4, 3] : nil),
                          common: AtomCommon(paddingX: 15, paddingY: 11)) {
                    AtomText(props: TextProps(text: displayText, size: automatic ? 12 : 16, color: automatic ? "secondary" : nil,
                                              lineLimit: automatic ? 4 : nil, wrap: true, selectable: true),
                             common: AtomCommon(testID: "conversation-message-\(message.id)"))
                }
                if user, let time = message.createdAt {
                    AtomText(props: TextProps(text: time.formatted(date: .omitted, time: .shortened), size: 11, color: "secondary"))
                }
            }
            if !user { AtomSpacer() }
        }
    }

    private func questionPanel(_ request: ConversationUserInputRequest) -> some PHView {
        AtomPanel(common: AtomCommon(maxWidth: 620, padding: 16)) {
            PHForEach(request.questions) { question in
                AtomStack(props: StackProps(spacing: 8, align: "leading"), common: AtomCommon(fillWidth: true, paddingY: 6)) {
                    AtomText(props: TextProps(text: question.question, weight: "semibold", wrap: true))
                    PHForEach(question.options) { option in
                        AtomButton(props: ButtonProps(style: "bordered", selected: presentation.answers[question.id] == option.label),
                                   common: AtomCommon(testID: "question-\(question.id)-\(option.id)", label: option.label),
                                   action: { presentation.chooseAnswer(option.label, questionID: question.id) }) {
                            AtomText(props: TextProps(text: option.label))
                        }
                    }
                    if question.options.isEmpty || question.allowsOther || question.isSecret {
                        AtomTextField(props: TextFieldProps(text: presentation.answers[question.id] ?? "",
                                                          placeholder: question.isSecret ? "Enter secret" : "Enter an answer",
                                                          secure: question.isSecret),
                                      common: AtomCommon(testID: "question-answer-\(question.id)", label: question.header),
                                      onChange: { presentation.chooseAnswer($0, questionID: question.id) })
                    }
                }
            }
            AtomButton(props: ButtonProps(style: "prominent", disabled: presentation.answering ||
                                         !request.questions.allSatisfy { !(presentation.answers[$0.id] ?? "").isEmpty }),
                       common: AtomCommon(testID: "question-submit", label: "Submit answers"),
                       action: presentation.submitAnswers) {
                AtomText(props: TextProps(text: "Submit answers"))
            }
        }
    }

    private var schedulePicker: some PHView {
        LinuxComposerSchedulePicker(selection: $scheduleSelection, taskTitle: task.title, allowsRecurring: !ComposerSchedule.isExistingConversation(task),
                                    canRemove: task.scheduleKind != nil || presentation.composerSchedule != nil, remove: {
            guard task.scheduleKind != nil else {
                presentation.composerSchedule = nil
                showingSchedule = false
                return
            }
            Task { @MainActor in
                if !(await presentation.clearSchedule()) { return }
                presentation.composerSchedule = nil
                showingSchedule = false
            }
        }, confirm: {
            guard task.scheduleKind != nil else {
                presentation.composerSchedule = scheduleSelection
                showingSchedule = false
                return
            }
            let selected = scheduleSelection
            let existing = ComposerSchedule.isExistingConversation(task)
            Task { @MainActor in
                if await presentation.saveScheduleEdit(selected, existingConversation: existing) {
                    showingSchedule = false
                }
            }
        })
    }

    private func sendOrSchedule() {
        guard presentation.composerSchedule != nil else {
            if task.isRecurringScheduleTemplate {
                Task { if await presentation.clearSchedule() { presentation.send() } }
            } else {
                presentation.send()
            }
            return
        }
        let exists = ComposerSchedule.isExistingConversation(task)
        Task {
            if await presentation.saveSchedule(existingConversation: exists), !exists { onBack() }
        }
    }

    private var composer: some PHView {
        AtomStack(props: StackProps(spacing: 8, align: "leading", fill: "control", cornerRadius: 12),
                  common: AtomCommon(fillWidth: true, padding: 12)) {
            if let error = presentation.error {
                AtomText(props: TextProps(text: error, color: "red"), common: AtomCommon(testID: "conversation-error"))
            }
            AtomTextField(
                props: TextFieldProps(text: presentation.draft, placeholder: "Message…", autoFocus: isNewTask, multiline: true, lineLimit: 3),
                common: AtomCommon(testID: "conversation-composer", label: "Message", fillWidth: true),
                onChange: presentation.edit
            )
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(fillWidth: true)) {
                AtomButton(props: ButtonProps(style: "borderless", disabled: presentation.isRunning || presentation.savingSchedule,
                                              selected: task.scheduleKind != nil || presentation.composerSchedule != nil),
                           common: AtomCommon(testID: "schedule-task-button", label: "Schedule", help: presentation.composerSchedule?.summary()),
                           action: {
                               scheduleSelection = presentation.composerSchedule ?? ComposerSchedule(task: task) ?? ComposerSchedule(kind: .once, taskTitle: task.title)
                               showingSchedule = true
                           }) {
                    AtomIcon(props: IconProps(name: task.scheduleKind == nil && presentation.composerSchedule == nil ? PHIcon.clock.name : PHIcon.clockFill.name))
                }
                .phGtkPopover(isPresented: $showingSchedule, edge: .top) { schedulePicker }
                AtomSpacer()
                PHForEach([presentation.provider], id: \.self) { provider in
                    AtomMenu(props: MenuProps(text: provider.displayName, items: [
                        ConversationProvider.allCases.map { choice in
                            .init(id: choice.rawValue, title: choice.displayName, testID: "conversation-provider-\(choice.rawValue)")
                        }
                    ]), common: AtomCommon(testID: "conversation-provider-menu", label: "Change provider"),
                    onMenu: { choice in
                        if let provider = ConversationProvider(rawValue: choice) { presentation.changeProvider(provider) }
                    })
                }
                if presentation.isRunning {
                    AtomButton(props: ButtonProps(style: "bordered"), common: AtomCommon(testID: "pause-response-button", label: "Stop"), action: presentation.stop) {
                        AtomText(props: TextProps(text: "Stop"))
                    }
                    AtomButton(props: ButtonProps(style: "prominent"), common: AtomCommon(testID: "steer-message-button", label: "Steer"), action: presentation.steer) {
                        AtomText(props: TextProps(text: "Steer"))
                    }
                } else if presentation.interrupted && presentation.draft.isEmpty {
                    AtomButton(props: ButtonProps(style: "prominent"),
                               common: AtomCommon(testID: "continue-response-button", label: "Continue response"),
                               action: presentation.resume) {
                        AtomText(props: TextProps(text: "Continue"))
                    }
                } else {
                    AtomButton(props: ButtonProps(style: "prominent", disabled: presentation.composerSchedule == nil ? !presentation.canSend : !presentation.canSchedule),
                               common: AtomCommon(testID: "send-message-button",
                                                  label: presentation.composerSchedule == nil ? "Send message" :
                                                     (ComposerSchedule.isExistingConversation(task) ? "Schedule message" : "Schedule task")),
                               action: sendOrSchedule) {
                        AtomIcon(props: IconProps(name: presentation.composerSchedule == nil ? PHIcon.arrowUp.name : PHIcon.clock.name,
                                                  size: 14, weight: "semibold"))
                    }
                }
            }
        }
    }
}
#endif
