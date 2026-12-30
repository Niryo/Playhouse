import Foundation
import GRDB

/// A task's dependencies as the CLI reports them: the tasks it waits for and the tasks that
/// wait for it, each with its status, and whether it is still waiting.
package struct TaskDependenciesRecord: Codable, Equatable, Sendable {
    package let taskID: UUID
    /// The tasks this one depends on, in the order they were added.
    package let dependencies: [EpicTaskRecord]
    /// The tasks that depend on this one, newest first.
    package let dependents: [EpicTaskRecord]
    /// Whether some dependency still needs to merge its pull requests or move to Done.
    package let waiting: Bool
    /// When Playhouse started the task because every dependency was satisfied.
    package let dependenciesMetAt: Date?
}

/// A start taken from a task, by its dependencies or its card's Send: its saved description.
/// A dependency start with no description sends nothing and leaves the task Blocked saying so.
package struct TaskStartClaim: Equatable {
    package let taskID: UUID
    package let prompt: String
    package let imageDataURLs: [String]
}

/// Task sequencing: a task depends on other tasks and starts by itself, with its saved
/// description, once all dependencies are satisfied. The board, the CLI and the scheduler all change and
/// read dependencies here; `TaskScheduler.startTasksWithFinishedDependencies` sends the turns.
extension BoardTaskManager {
    /// The tasks `id` could wait for, by title or ID: every board task but itself and those it
    /// already waits for, as the Add dependencies dialog lists them (`task dependency choices`).
    package func dependencyChoices(for id: UUID, matching query: String) async throws -> [EpicTaskRecord] {
        let task = try requireDependencyCandidate(id)
        return try await dependencyChoices(for: id, excluding: task.dependencyIDs, matching: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Read only the fields the picker displays, without loading task conversations or drafts.
    package func dependencyChoices(for id: UUID, excluding existing: [UUID], matching query: String) async throws -> [EpicTaskRecord] {
        let pool = modelContext.container.pool
        let excluded = Set(existing + [id])
        return try await PlayhouseBackgroundOperation.run {
            try pool.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT id, title, statusRawValue FROM board_tasks
                    WHERE statusRawValue != ? AND scheduleKindRawValue IS NOT ? AND legacyStandaloneChatMarker IS NOT 1
                    ORDER BY title COLLATE NOCASE, id
                    """, arguments: [TaskStatus.done.rawValue, TaskScheduleKind.recurring.rawValue]).compactMap { row in
                    guard let candidateID = UUID.fromColumn(try row.decode(forColumn: "id")), !excluded.contains(candidateID) else { return nil }
                    let title: String = try row.decode(forColumn: "title")
                    guard query.isEmpty || title.localizedCaseInsensitiveContains(query)
                            || candidateID.uuidString.localizedCaseInsensitiveContains(query) else { return nil }
                    return EpicTaskRecord(id: candidateID, title: title, status: try row.decode(forColumn: "statusRawValue"))
                }
            }
        }
    }

    package func dependencies(of id: UUID) throws -> TaskDependenciesRecord {
        let task = try requireDependencyCandidate(id)
        let dependencies = task.dependencyIDs.compactMap { try? requireTask($0) }
        let dependents = try dependencyHolders()
            .filter { $0.dependencyIDs.contains(id) }
            .sorted { $0.createdAt > $1.createdAt }
        return TaskDependenciesRecord(
            taskID: id,
            dependencies: dependencies.map(Self.dependencyRecord),
            dependents: dependents.map(Self.dependencyRecord),
            waiting: dependencies.contains { !$0.satisfiesTaskDependency },
            dependenciesMetAt: task.dependenciesMetAt
        )
    }

    /// Makes the task wait for `dependencyIDs`, after those it already waits for; one it already
    /// waits for is skipped, so adding is safe to repeat. A task can't depend on itself or on a
    /// task that (through others) depends on it. Nothing changes when any of them is rejected.
    @discardableResult
    package func addDependencies(_ dependencyIDs: [UUID], to id: UUID) async throws -> TaskDependenciesRecord {
        guard !dependencyIDs.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Name at least one task to depend on.") }
        try await withTaskOperationLock(id) {
            let task = try requireDependencyCandidate(id)
            var added = task.dependencyIDs
            for dependencyID in dependencyIDs where !added.contains(dependencyID) {
                guard dependencyID != id else {
                    throw BridgeCommandError(code: "invalid_argument", message: "A task can't depend on itself.")
                }
                _ = try requireDependencyCandidate(dependencyID)
                if try reaches(from: dependencyID, to: id) {
                    throw BridgeCommandError(code: "invalid_argument", message: "Task \(dependencyID) already depends on task \(id), so \(id) can't depend on it.")
                }
                added.append(dependencyID)
            }
            guard added != task.dependencyIDs else { return }
            task.dependencyIDs = added
            task.dependenciesMetAt = nil
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.dependencies.added", fields: ["taskID": id.uuidString, "dependencyCount": String(added.count)])
        }
        return try dependencies(of: id)
    }

    /// Stops the task waiting for `dependencyIDs`. Naming a task it doesn't depend on is
    /// rejected without changing anything.
    @discardableResult
    package func removeDependencies(_ dependencyIDs: [UUID], from id: UUID) async throws -> TaskDependenciesRecord {
        guard !dependencyIDs.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Name at least one dependency to remove.") }
        try await withTaskOperationLock(id) {
            let task = try requireDependencyCandidate(id)
            if let outsider = dependencyIDs.first(where: { !task.dependencyIDs.contains($0) }) {
                throw BridgeCommandError(code: "invalid_argument", message: "Task \(id) doesn't depend on task \(outsider).")
            }
            task.dependencyIDs.removeAll { dependencyIDs.contains($0) }
            task.dependenciesMetAt = nil
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.dependencies.removed", fields: ["taskID": id.uuidString, "dependencyCount": String(task.dependencyIDs.count)])
        }
        return try dependencies(of: id)
    }

    /// Takes the deleted task out of every task that depended on it, so none of them waits
    /// for a task that no longer exists. The caller saves.
    package func removeFromDependents(byDeleting task: BoardTask) throws {
        for dependent in try dependencyHolders() where dependent.dependencyIDs.contains(task.id) {
            dependent.dependencyIDs.removeAll { $0 == task.id }
            PlayhouseDiagnostics.record("task.dependencies.dependency_deleted", fields: ["taskID": dependent.id.uuidString, "dependencyID": task.id.uuidString])
        }
    }

    /// The tasks whose dependencies are satisfied and that still wait in Backlog to be started.
    package func tasksReadyAfterDependencies(dependingOn dependencyID: UUID? = nil) throws -> [UUID] {
        try modelContext.fetch(ModelFetch<BoardTask>(
            .isNotNull("dependencyIDsData"), .equals("statusRawValue", TaskStatus.backlog.rawValue)
        ))
            .filter { dependencyID.map($0.dependencyIDs.contains) ?? true }
            .filter(isReadyAfterDependencies)
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.id)
    }

    /// Takes a ready task's start, recording it before anything is sent so a second caller
    /// (another tick, or a move to Done racing one) can't start it twice. A task with no saved
    /// description has nothing to send: it is left Blocked saying so, and the claim is nil.
    package func claimDependencyStart(_ id: UUID, now: Date = .now) async throws -> TaskStartClaim? {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard isReadyAfterDependencies(task) else { return nil }
            task.dependenciesMetAt = now
            let prompt = task.savedPrompt ?? ""
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !task.draftImageDataURLs.isEmpty else {
                task.status = .blocked
                task.lifecycleRevision += 1
                task.statusMessage = "All its dependencies are satisfied, but it has no description to start with."
                try await saveTaskContext(taskID: id)
                PlayhouseDiagnostics.record("task.dependencies.start_blocked", fields: ["taskID": id.uuidString])
                return nil
            }
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.dependencies.start_claimed", fields: ["taskID": id.uuidString])
            return TaskStartClaim(taskID: id, prompt: prompt, imageDataURLs: task.draftImageDataURLs)
        }
    }

    /// A dependency start whose turn couldn't start leaves the task Blocked with its description
    /// as the draft, so the user can send it.
    package func markDependencyStartFailed(_ id: UUID, reason: String) async throws {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard !task.hasConversation else { return }
            task.status = .blocked
            task.lifecycleRevision += 1
            task.statusMessage = "Its dependencies are satisfied, but it couldn't start: \(reason)"
            if task.savedPrompt != nil || !task.draftImageDataURLs.isEmpty { task.hasUnsentDraft = true }
            try await saveTaskContext(taskID: id)
        }
    }

    /// Started by its dependencies only from Backlog, before anything else started it, and once.
    private func isReadyAfterDependencies(_ task: BoardTask) -> Bool {
        let ids = task.dependencyIDs
        guard !ids.isEmpty, task.dependenciesMetAt == nil, task.status == .backlog,
              !task.hasConversation, task.pendingSubmittedPrompt == nil,
              !task.isRecurringScheduleTemplate, task.scheduleKind == nil else { return false }
        // A dependency deleted outside the delete path no longer holds the task back.
        return ids.allSatisfy { (try? requireTask($0))?.satisfiesTaskDependency ?? true }
    }

    /// Whether `start` depends, directly or through other tasks, on `target`.
    private func reaches(from start: UUID, to target: UUID) throws -> Bool {
        let graph = Dictionary(uniqueKeysWithValues: try dependencyHolders().map { ($0.id, $0.dependencyIDs) })
        var pending = [start]
        var seen = Set<UUID>()
        while let next = pending.popLast() {
            if next == target { return true }
            guard seen.insert(next).inserted else { continue }
            pending.append(contentsOf: graph[next] ?? [])
        }
        return false
    }

    /// The tasks that depend on some task; the query reads only rows that hold dependencies.
    private func dependencyHolders() throws -> [BoardTask] {
        try modelContext.fetch(ModelFetch<BoardTask>(.isNotNull("dependencyIDsData")))
    }

    /// A board task; a recurring schedule is a template that stays off the board, so it neither
    /// waits for tasks nor is waited for.
    private func requireDependencyCandidate(_ id: UUID) throws -> BoardTask {
        let task = try requireTask(id)
        guard !task.isRecurringScheduleTemplate else {
            throw BridgeCommandError(code: "invalid_argument", message: "Task \(id) is a recurring schedule, which stays off the board, so it can't take part in dependencies.")
        }
        return task
    }

    private static func dependencyRecord(_ task: BoardTask) -> EpicTaskRecord {
        EpicTaskRecord(id: task.id, title: task.title, status: task.status.rawValue)
    }
}

extension BoardTask {
    package var satisfiesTaskDependency: Bool {
        if status == .done { return true }
        let worktreePullRequests = repositoryWorktrees.filter { $0.pullRequestNumber != nil }
        let linked = linkedPullRequests
        guard !worktreePullRequests.isEmpty || !linked.isEmpty else { return false }
        return worktreePullRequests.allSatisfy(\.isPullRequestMerged)
            && linked.allSatisfy(\.isPullRequestMerged)
    }
}
