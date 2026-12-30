import Foundation
import GRDB
import XCTest
@testable import PlayhouseCore

/// The task store's working model: one object per row, pending edits until `save()`, saves
/// that write only changed properties, and merges of other writers' rows.
// The store types are main-actor bound; Linux XCTest can only run test methods of a class
// that isn't, so each test hops to the main actor to run its check.
final class ModelStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ModelStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func testInsertSaveAndFetchReturnTheSameObject() async throws { try await checkInsertSaveAndFetchReturnTheSameObject() }
    func testSavesWriteOnlyChangedPropertiesSoWritersDontUndoEachOther() async throws { try await checkSavesWriteOnlyChangedPropertiesSoWritersDontUndoEachOther() }
    func testRefreshMergesNewerRowsAndKeepsPendingEdits() async throws { try await checkRefreshMergesNewerRowsAndKeepsPendingEdits() }
    func testDeletesReachOtherContextsAndQueries() async throws { try await checkDeletesReachOtherContextsAndQueries() }
    func testFetchFiltersSortsAndPages() async throws { try await checkFetchFiltersSortsAndPages() }
    func testAStoreMissingAColumnFailsToRead() async throws { try await checkAStoreMissingAColumnFailsToRead() }
    func testAnOlderStoreGainsTheNewColumns() async throws { try await checkAnOlderStoreGainsTheNewColumns() }
    func testAStoreFromBeforeArtifactURLsGainsTheirColumn() async throws { try await checkAStoreFromBeforeArtifactURLsGainsTheirColumn() }

    /// A store already at `ModelStoreSchema.version` never gains a column, so adding a
    /// persisted property without bumping the version leaves existing stores unreadable.
    /// Update `version` and this list together.
    func testTheSchemaVersionMatchesThePersistedColumns() {
        let recorded: (version: Int, boardTasks: [String], standaloneChats: [String], boardEpics: [String], boardLabels: [String], artifacts: [String]) = (14, [
            "id", "title", "statusRawValue", "lifecycleRevision", "statusMessage", "progressTypeRawValue", "progressLabel",
            "progressDetail", "completedAt", "createdAt", "inProgressStartedAt", "totalInProgressSeconds", "codexThreadID", "claudeSessionID",
            "openCodeSessionID", "conversationProviderRawValue", "conversationEffortRawValue", "conversationContextModeRawValue",
            "conversationModelIDsData", "savedPrompt", "pendingSubmittedPrompt", "hasUnsentDraft", "draftEditedAt",
            "workspaceRootPathsData", "repositoryWorktreesData", "pastRepositoryWorktreesData", "linkedPullRequestsData",
            "confirmedPullRequestMergesData", "contextFolderPathsData",
            "draftImageDataURLsData", "pendingAnnotationsData", "sideChatsData", "conversationActivityDurationsData",
            "answeredAsyncQuestionIDsData", "viewedWorkspaceChangesData", "totalInputTokens", "totalOutputTokens",
            "totalCacheReadTokens", "totalCacheCreationTokens", "callUsageSnapshotsData", "autoCreatePullRequestOnReview",
            "pullRequestAutopilot", "pullRequestAutoMerge", "pullRequestAutopilotFixAttempts",
            "pullRequestAutopilotLastFixSignature", "legacyStandaloneChatMarker", "scheduleKindRawValue", "scheduledAt",
            "scheduleRecurrenceData", "scheduledPrompt", "scheduledImageDataURLsData", "scheduledModeRawValue",
            "scheduledModelID", "schedulePaused", "lastScheduledRunAt", "lastScheduledRunTaskID", "scheduleSourceTaskID",
            "limitContinueAt", "limitContinueLifecycleRevision", "epicID", "labelIDsData", "todosData", "dependencyIDsData",
            "dependenciesMetAt",
        ], [
            "id", "title", "createdAt", "authoredPluginID", "pluginPlacement", "pluginAuthoringName",
            "pluginAuthoringPresentation", "pluginContextFolder", "parallelOfChatID", "parallelAnchorTurnID", "parallelPrompt",
            "parallelIsClosing", "statusRawValue", "lifecycleRevision", "statusMessage", "progressTypeRawValue",
            "progressLabel", "progressDetail", "inProgressStartedAt", "totalInProgressSeconds", "codexThreadID",
            "claudeSessionID", "openCodeSessionID", "conversationProviderRawValue", "conversationEffortRawValue",
            "conversationModelIDsData", "savedPrompt", "pendingSubmittedPrompt", "hasUnsentDraft", "draftEditedAt",
            "draftImageDataURLsData", "pendingAnnotationsData", "sideChatsData", "conversationActivityDurationsData",
            "answeredAsyncQuestionIDsData", "totalInputTokens", "totalOutputTokens", "totalCacheReadTokens",
            "totalCacheCreationTokens", "callUsageSnapshotsData",
        ], [
            "id", "title", "createdAt", "isExpanded", "completedAt", "colorIndex",
        ], [
            "id", "name", "createdAt", "colorIndex",
        ], [
            "id", "taskID", "title", "format", "createdAt", "revisionID", "sourceURL", "turnGeneration",
        ])
        let current = (
            ModelStoreSchema.version,
            BoardTask.persistedProperties.map(\.name),
            StandaloneChat.persistedProperties.map(\.name),
            BoardEpic.persistedProperties.map(\.name),
            BoardLabel.persistedProperties.map(\.name),
            StoredConversationArtifact.persistedProperties.map(\.name)
        )
        let message = "The persisted columns changed: bump ModelStoreSchema.version and record the new columns here."
        XCTAssertEqual(current.0, recorded.version, message)
        XCTAssertEqual(Set(current.1), Set(recorded.boardTasks), message)
        XCTAssertEqual(Set(current.2), Set(recorded.standaloneChats), message)
        XCTAssertEqual(Set(current.3), Set(recorded.boardEpics), message)
        XCTAssertEqual(Set(current.4), Set(recorded.boardLabels), message)
        XCTAssertEqual(Set(current.5), Set(recorded.artifacts), message)
        XCTAssertEqual(ModelStoreSchema.tables, [
            BoardTask.tableName, StandaloneChat.tableName, BoardEpic.tableName, BoardLabel.tableName,
            StoredConversationArtifact.tableName,
        ], "Record the columns of every model table here.")
    }

    #if os(Linux)
    @MainActor
    func testAnotherStoreWriterTriggersAnAutomaticRefresh() async throws {
        let writer = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let task = BoardTask(title: "Before")
        writer.insert(task)
        try writer.save()
        let reader = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let copy = try XCTUnwrap(reader.fetch(ModelFetch<BoardTask>(.equals("id", task.id))).first)
        copy.savedPrompt = "Unsaved draft"

        task.title = "After"
        try writer.save()
        for _ in 0..<100 {
            if copy.title == "After" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(copy.title, "After")
        XCTAssertEqual(copy.savedPrompt, "Unsaved draft")
    }
    #endif

    func testPendingDiscardHonorsTheDraftEditItAcknowledges() async throws {
        try await checkPendingDiscardHonorsTheDraftEditItAcknowledges()
    }

    @MainActor
    private func checkPendingDiscardHonorsTheDraftEditItAcknowledges() async throws {
        let window = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let external = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let pending = try await window.create(title: BoardTaskManager.pendingTaskTitle, repositories: [], contextFolders: [], provider: .claude)
        let windowEdit = Date()
        let externalEdit = windowEdit.addingTimeInterval(1)
        _ = try await window.saveDraft(pending.id, prompt: "Same draft text.", imageDataURLs: [], editedAt: windowEdit)
        _ = try await external.saveDraft(pending.id, prompt: "Same draft text.", imageDataURLs: [], editedAt: externalEdit)
        _ = try await window.saveDraft(pending.id, prompt: "", imageDataURLs: [], ifCurrentDraftEditedAt: windowEdit)
        let refused = try await window.discardEmptyTask(pending.id, clearingDraftEditedAt: windowEdit)
        XCTAssertFalse(refused)
        XCTAssertEqual(try external.taskModel(pending.id).savedPrompt, "Same draft text.")
        let discarded = try await external.discardEmptyTask(pending.id, clearingDraftEditedAt: externalEdit)
        XCTAssertTrue(discarded)
        XCTAssertThrowsError(try window.taskModel(pending.id))
    }

    func testAPromptGivenAtCreationIsTheComposersDraft() async throws {
        try await checkAPromptGivenAtCreationIsTheComposersDraft()
    }

    /// `task create --prompt` saves the prompt unsent, and another context (the window, the
    /// daemon) reads it back from the store as the composer's draft.
    @MainActor
    private func checkAPromptGivenAtCreationIsTheComposersDraft() async throws {
        let creator = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let reader = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let created = try await creator.create(title: "Described", repositories: [], contextFolders: [], provider: .claude,
                                               prompt: "Fixture task description.")
        XCTAssertEqual(created.savedPrompt, "Fixture task description.")
        XCTAssertTrue(created.hasUnsentDraft)
        let stored = try reader.taskModel(created.id)
        XCTAssertEqual(stored.savedPrompt, "Fixture task description.")
        XCTAssertTrue(stored.hasUnsentDraft)
    }

    func testHistoryPreservesAcceptedSendsAndRecoversAbandonedSubmissions() async throws {
        try await checkHistoryDuringSubmission()
    }

    @MainActor
    private func checkHistoryDuringSubmission() async throws {
        let manager = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let reader = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let clients = ConversationClients(codex: CodexAppServerClient(), claude: ClaudeCodeClient(), opencode: OpenCodeClient())
        let prompt = "Submitted during launch"
        for hasThread in [false, true] {
            let created = try await manager.create(title: "Submission fixture", repositories: [], contextFolders: [], provider: .codex)
            let id = created.id
            if hasThread {
                try manager.taskModel(id).codexThreadID = UUID().uuidString
                try await manager.saveTaskContext(taskID: id)
            }
            _ = try await manager.savePrompt(id, prompt: prompt, status: .inProgress, submitted: true)
            ConversationTurnLaunch.sendWaiting(id)
            do {
                defer { ConversationTurnLaunch.sendStoppedWaiting(id, ownsTurn: false) }
                let waiting = try await reader.reconcileLifecycleStatusOnOpen(id, clients: clients)
                XCTAssertEqual(waiting.status, TaskStatus.inProgress.rawValue)
                XCTAssertEqual(waiting.pendingSubmittedPrompt, prompt)
                XCTAssertNil(waiting.statusMessage)
            }
            ConversationTurnLaunch.begin(id)
            do {
                defer { ConversationTurnLaunch.end(id) }
                let launching = try await reader.reconcileLifecycleStatusOnOpen(id, clients: clients)
                XCTAssertEqual(launching.status, TaskStatus.inProgress.rawValue)
                XCTAssertEqual(launching.pendingSubmittedPrompt, prompt)
                XCTAssertNil(launching.statusMessage)
            }
            let abandoned = try await reader.reconcileLifecycleStatusOnOpen(id, clients: clients)
            XCTAssertEqual(abandoned.status, TaskStatus.waitingResponse.rawValue)
            XCTAssertNotNil(abandoned.statusMessage)
            XCTAssertNil(abandoned.pendingSubmittedPrompt)
            XCTAssertEqual(abandoned.hasUnsentDraft, !hasThread)
            XCTAssertEqual(abandoned.savedPrompt, prompt)
        }
    }

    func testDelayedEmptyDraftCannotEraseARestoredSubmission() async throws {
        try await checkDelayedEmptyDraft()
    }

    @MainActor
    private func checkDelayedEmptyDraft() async throws {
        let window = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let daemon = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let task = try await window.create(title: "Draft fixture", repositories: [], contextFolders: [], provider: .codex)
        let prompt = "Bring this back"
        let original = try await window.saveDraft(task.id, prompt: prompt, imageDataURLs: [], editedAt: Date(timeIntervalSince1970: 100))
        let oldEdit = try XCTUnwrap(original.draftEditedAt)
        let submitted = try await daemon.savePrompt(
            task.id, prompt: prompt + " with response comment instructions", status: .inProgress,
            submitted: true, replacingDraft: true, ifCurrentDraftEditedAt: oldEdit
        )
        XCTAssertFalse(submitted.hasUnsentDraft)
        try await daemon.returnUnsentSubmittedPromptToDraft(task.id, composerText: prompt)

        let restored = try await window.saveDraft(task.id, prompt: "", imageDataURLs: [], ifCurrentDraftEditedAt: oldEdit)
        XCTAssertEqual(restored.savedPrompt, prompt)
        XCTAssertTrue(restored.hasUnsentDraft)
        XCTAssertNil(restored.pendingSubmittedPrompt)

        let restoredEdit = try XCTUnwrap(restored.draftEditedAt)
        let cleared = try await window.saveDraft(task.id, prompt: "", imageDataURLs: [], ifCurrentDraftEditedAt: restoredEdit)
        XCTAssertFalse(cleared.hasUnsentDraft, "An intentional clear of the current draft must still work.")
    }

    func testOlderSendPreservesNewerDraftAndDoesNotRestoreTransportInstructions() async throws {
        try await checkOlderSendPreservesNewerDraft()
    }

    @MainActor
    private func checkOlderSendPreservesNewerDraft() async throws {
        let manager = BoardTaskManager(modelContext: PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL)))
        let task = try await manager.create(title: "Comment-only launch", repositories: [], contextFolders: [], provider: .codex)
        let newer = try await manager.saveDraft(task.id, prompt: "New draft", imageDataURLs: [])
        let payload = "Generated response comment instructions"
        let submitted = try await manager.savePrompt(
            task.id, prompt: payload, status: .inProgress, submitted: true, replacingDraft: true
        )
        XCTAssertEqual(submitted.savedPrompt, newer.savedPrompt)
        XCTAssertEqual(submitted.pendingSubmittedPrompt, payload)
        try await manager.returnUnsentSubmittedPromptToDraft(task.id, composerText: "")
        XCTAssertEqual(try manager.taskModel(task.id).savedPrompt, "New draft")

        _ = try await manager.saveDraft(task.id, prompt: "", imageDataURLs: [])
        _ = try await manager.savePrompt(task.id, prompt: payload, status: .inProgress, submitted: true, replacingDraft: true)
        try await manager.returnUnsentSubmittedPromptToDraft(task.id, composerText: "")
        XCTAssertNil(try manager.taskModel(task.id).savedPrompt)
        XCTAssertFalse(try manager.taskModel(task.id).hasUnsentDraft)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var storeURL: URL { directory.appendingPathComponent(PlayhouseStore.storeFileName) }

    @MainActor private func checkInsertSaveAndFetchReturnTheSameObject() throws {
        let context = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let task = BoardTask(title: "First", workspaceRootPaths: ["/tmp/a"])
        context.insert(task)
        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(try context.fetch(ModelFetch<BoardTask>()).map(\.id), [task.id], "A pending insert is fetched.")
        try context.save()
        XCTAssertFalse(context.hasChanges)
        let fetched = try context.fetch(ModelFetch<BoardTask>(.equals("id", task.id)))
        XCTAssertTrue(fetched.first === task, "A row is one object for the context's life.")
        XCTAssertEqual(fetched.first?.workspaceRootPaths, ["/tmp/a"])
    }

    @MainActor private func checkSavesWriteOnlyChangedPropertiesSoWritersDontUndoEachOther() throws {
        let first = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let second = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let task = BoardTask(title: "Shared")
        first.insert(task)
        try first.save()

        let copy = try XCTUnwrap(second.fetch(ModelFetch<BoardTask>(.equals("id", task.id))).first)
        task.title = "Renamed by the app"
        copy.statusMessage = "Written by the daemon"
        try first.save()
        try second.save()

        let reader = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let stored = try XCTUnwrap(reader.fetch(ModelFetch<BoardTask>(.equals("id", task.id))).first)
        XCTAssertEqual(stored.title, "Renamed by the app")
        XCTAssertEqual(stored.statusMessage, "Written by the daemon")
    }

    @MainActor private func checkRefreshMergesNewerRowsAndKeepsPendingEdits() throws {
        let first = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let second = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let task = BoardTask(title: "Before")
        first.insert(task)
        try first.save()
        let copy = try XCTUnwrap(second.fetch(ModelFetch<BoardTask>(.equals("id", task.id))).first)
        copy.savedPrompt = "Unsaved draft"
        let revisionBefore = second.changeRevision

        task.title = "After"
        try first.save()
        second.refreshFromStore()

        XCTAssertEqual(copy.title, "After", "Another writer's change merges into an unchanged property.")
        XCTAssertEqual(copy.savedPrompt, "Unsaved draft", "A pending edit survives the merge.")
        XCTAssertGreaterThan(second.changeRevision, revisionBefore, "Queries run again after a merge.")
        try second.save()
        let reader = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let stored = try XCTUnwrap(reader.fetch(ModelFetch<BoardTask>(.equals("id", task.id))).first)
        XCTAssertEqual(stored.title, "After")
        XCTAssertEqual(stored.savedPrompt, "Unsaved draft")
    }

    @MainActor private func checkDeletesReachOtherContextsAndQueries() throws {
        let first = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let second = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let kept = BoardTask(title: "Kept")
        let removed = BoardTask(title: "Removed")
        first.insert(kept)
        first.insert(removed)
        try first.save()
        let query = ModelQuery<BoardTask>(ModelFetch(.notEquals("statusRawValue", TaskStatus.done.rawValue), sortBy: [("createdAt", false)]))
        XCTAssertEqual(Set(query.results(in: second).map(\.title)), ["Kept", "Removed"])

        first.delete(removed)
        try first.save()
        second.refreshFromStore()
        XCTAssertEqual(query.results(in: second).map(\.title), ["Kept"])
        XCTAssertEqual(try second.fetch(ModelFetch<BoardTask>()).map(\.title), ["Kept"])
    }

    @MainActor private func checkFetchFiltersSortsAndPages() throws {
        let context = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        for index in 0..<5 {
            let task = BoardTask(title: "Done \(index)", status: .done)
            task.createdAt = Date(timeIntervalSinceReferenceDate: Double(index))
            context.insert(task)
        }
        context.insert(BoardTask(title: "Active"))
        try context.save()
        let page = try context.fetch(ModelFetch<BoardTask>(
            .equals("statusRawValue", TaskStatus.done.rawValue), sortBy: [("createdAt", false)], limit: 2, offset: 1
        ))
        XCTAssertEqual(page.map(\.title), ["Done 3", "Done 2"])
    }

    @MainActor private func checkAStoreMissingAColumnFailsToRead() throws {
        let container = try PlayhouseModelContainer(storeURL: storeURL)
        try container.pool.write { db in try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN progressLabel") }
        let context = PlayhouseModelContext(container: container)
        XCTAssertThrowsError(try context.fetch(ModelFetch<BoardTask>()))
    }

    /// A store written by the previous version, lacking a column added since, opens and reads.
    @MainActor private func checkAnOlderStoreGainsTheNewColumns() throws {
        do {
            let container = try PlayhouseModelContainer(storeURL: storeURL)
            let context = PlayhouseModelContext(container: container)
            context.insert(BoardTask(title: "Older store"))
            try context.save()
            try container.pool.write { db in
                // A store from before limitContinueAt has no index on it either, and SQLite won't drop an indexed column.
                try db.execute(sql: "DROP INDEX board_tasks_pending_continue")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN limitContinueAt")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN labelIDsData")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN todosData")
                try db.execute(sql: "DROP TABLE board_labels")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN dependencyIDsData")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN dependenciesMetAt")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN confirmedPullRequestMergesData")
                try db.execute(sql: "ALTER TABLE board_tasks DROP COLUMN completedAt")
                try db.execute(sql: "DROP TABLE monitor_event_subscriptions")
                try db.execute(sql: "PRAGMA user_version = \(ModelStoreSchema.version - 1)")
            }
        }
        let container = try PlayhouseModelContainer(storeURL: storeURL)
        let context = PlayhouseModelContext(container: container)
        let tasks = try context.fetch(ModelFetch<BoardTask>())
        XCTAssertEqual(tasks.map(\.title), ["Older store"])
        let indexes = try container.pool.read { db in try db.indexes(on: "board_tasks").map(\.name) }
        XCTAssertTrue(indexes.contains("board_tasks_pending_continue"), "The upgraded store gains the index on its new column: \(indexes)")
        // A store from before labels gains their table and the tasks' column.
        let label = BoardLabel(name: "tests")
        context.insert(label)
        tasks[0].labelIDs = [label.id]
        tasks[0].todos = [TaskTodo(id: 1, title: "Gain the todos column")]
        try context.save()
        let reopened = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        XCTAssertEqual(try reopened.fetch(ModelFetch<BoardLabel>()).map(\.name), ["tests"])
        XCTAssertEqual(try reopened.fetch(ModelFetch<BoardTask>()).first?.labelIDs, [label.id])
        XCTAssertEqual(try reopened.fetch(ModelFetch<BoardTask>()).first?.todos.map(\.title), ["Gain the todos column"])
        // And one from before dependencies gains their columns.
        let dependency = BoardTask(title: "Dependency")
        reopened.insert(dependency)
        let older = try XCTUnwrap(try reopened.fetch(ModelFetch<BoardTask>(.equals("title", "Older store"))).first)
        older.dependencyIDs = [dependency.id]
        XCTAssertNil(older.completedAt)
        older.completedAt = Date(timeIntervalSince1970: 1_750_000_000)
        XCTAssertNil(older.confirmedPullRequestMergesData)
        older.confirmedPullRequestMergesData = try JSONEncoder().encode(["github.com/test/repo/pull/1"])
        try reopened.save()
        let again = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: storeURL))
        let upgraded = try XCTUnwrap(try again.fetch(ModelFetch<BoardTask>(.equals("title", "Older store"))).first)
        XCTAssertEqual(upgraded.dependencyIDs, [dependency.id])
        XCTAssertEqual(upgraded.completedAt, older.completedAt)
        XCTAssertEqual(upgraded.confirmedPullRequestMergesData, older.confirmedPullRequestMergesData)
        let subscriptionColumns = try container.pool.read { try $0.columns(in: "monitor_event_subscriptions").map(\.name) }
        XCTAssertEqual(subscriptionColumns, ["monitorID", "eventName"])
    }

    /// Version 12 stores were written both without and, by builds from before the version bump or
    /// a manual repair, with `sourceURL`. Both upgrade, and a failed upgrade changes nothing.
    @MainActor private func checkAStoreFromBeforeArtifactURLsGainsTheirColumn() throws {
        let legacy = StoredConversationArtifact(storedID: UUID())
        let url = "https://example.org/report.pdf"
        func artifact(in container: PlayhouseModelContainer) throws -> StoredConversationArtifact? {
            try PlayhouseModelContext(container: container).fetch(ModelFetch<StoredConversationArtifact>()).first
        }
        do {
            let container = try PlayhouseModelContainer(storeURL: storeURL)
            let context = PlayhouseModelContext(container: container)
            legacy.title = "Legacy report"
            legacy.format = "pdf"
            context.insert(legacy)
            try context.save()
            try container.pool.write { db in
                try db.execute(sql: """
                    ALTER TABLE conversation_artifacts DROP COLUMN sourceURL;
                    DROP INDEX standalone_chats_by_parallel;
                    CREATE TABLE standalone_chats_by_parallel (blocker);
                    PRAGMA user_version = 12;
                    """)
            }
        }
        // The blocking table fails the migration after it has added the column.
        XCTAssertThrowsError(try PlayhouseModelContainer(storeURL: storeURL))
        let queue = try DatabaseQueue(path: storeURL.path)
        try queue.write { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA user_version"), 12)
            XCTAssertFalse(try db.columns(in: "conversation_artifacts").contains { $0.name == "sourceURL" })
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT title FROM conversation_artifacts"), ["Legacy report"])
            try db.execute(sql: "DROP TABLE standalone_chats_by_parallel")
        }

        let upgraded = try PlayhouseModelContainer(storeURL: storeURL)
        XCTAssertEqual(try artifact(in: upgraded)?.id, legacy.id)
        XCTAssertNil(try artifact(in: upgraded)?.sourceURL)
        // A repaired store already has the column, with URLs, at the old version.
        try upgraded.pool.write { db in
            try db.execute(sql: "UPDATE conversation_artifacts SET sourceURL = ?", arguments: [url])
            try db.execute(sql: "PRAGMA user_version = 12")
        }
        for _ in 0..<2 {
            let reopened = try PlayhouseModelContainer(storeURL: storeURL)
            XCTAssertEqual(try artifact(in: reopened)?.sourceURL, url)
            XCTAssertEqual(try reopened.pool.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }, ModelStoreSchema.version)
        }
    }
}
