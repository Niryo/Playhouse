import Foundation

/// An epic member as `epic get` and `epic list` report it.
package struct EpicTaskRecord: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let title: String
    package let status: String
}

/// An epic as the CLI reports it: its own state, its members newest first, and how they split
/// between the Backlog, started work and Done. An epic is done while the user has marked it done
/// and every member is still done: a member that returns to work (its conversation continued)
/// brings the epic back to the Backlog, with `completedAt` cleared.
package struct BoardEpicRecord: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let title: String
    package let createdAt: Date
    package let isExpanded: Bool
    package let completedAt: Date?
    package let colorIndex: Int
    /// The epic's color, as #RRGGBB, which its tasks' cards share.
    package let color: String
    package let progress: EpicProgress
    package let tasks: [EpicTaskRecord]

    package var isDone: Bool { completedAt != nil }

    package init(epic: BoardEpic, members: [BoardTask]) {
        id = epic.id
        title = epic.title
        createdAt = epic.createdAt
        isExpanded = epic.isExpanded
        colorIndex = EpicPalette.slot(epic.colorIndex)
        color = epic.color
        progress = EpicProgress(statuses: members.map(\.status))
        completedAt = progress.isFinished ? epic.completedAt : nil
        tasks = members.map { EpicTaskRecord(id: $0.id, title: $0.title, status: $0.status.rawValue) }
    }
}

/// Epics: Backlog groups of related tasks. The board and the CLI both change them here.
extension BoardTaskManager {
    /// Epics oldest first, each with its members newest first, as the Backlog shows them.
    /// Epics marked done are left out unless `includeDone`.
    package func epics(includeDone: Bool = false) throws -> [BoardEpicRecord] {
        let members = try epicMembers()
        return try modelContext.fetch(ModelFetch<BoardEpic>(sortBy: [("createdAt", true)]))
            .map { BoardEpicRecord(epic: $0, members: members[$0.id] ?? []) }
            .filter { includeDone || !$0.isDone }
    }

    package func epic(_ id: UUID) throws -> BoardEpicRecord {
        try record(for: requireEpic(id))
    }

    @discardableResult
    package func createEpic(title: String, taskIDs: [UUID] = []) async throws -> BoardEpicRecord {
        let epic = BoardEpic(title: try Self.normalizedEpicTitle(title))
        let tasks = try epicCandidates(taskIDs)
        let newest = try modelContext.fetch(ModelFetch<BoardEpic>(sortBy: [("createdAt", false)], limit: 1)).first
        epic.colorIndex = EpicPalette.next(after: newest?.colorIndex, taken: try backlogEpicColors())
        modelContext.insert(epic)
        for task in tasks { task.epicID = epic.id }
        try await saveTaskContext()
        PlayhouseDiagnostics.record("epic.create.succeeded", fields: ["epicID": epic.id.uuidString, "taskCount": String(tasks.count)])
        return try record(for: epic)
    }

    @discardableResult
    package func renameEpic(_ id: UUID, title: String) async throws -> BoardEpicRecord {
        let epic = try requireEpic(id)
        epic.title = try Self.normalizedEpicTitle(title)
        try await saveTaskContext()
        return try record(for: epic)
    }

    /// Opens or closes the epic on the Backlog; the choice is saved, so it survives a restart.
    @discardableResult
    package func setEpicExpanded(_ id: UUID, _ isExpanded: Bool) async throws -> BoardEpicRecord {
        let epic = try requireEpic(id)
        epic.isExpanded = isExpanded
        try await saveTaskContext()
        PlayhouseDiagnostics.record("epic.expanded.changed", fields: ["epicID": id.uuidString, "isExpanded": String(isExpanded)])
        return try record(for: epic)
    }

    /// Adds tasks to the epic, taking each out of any epic it was in. An epic marked done
    /// returns to the Backlog, since it has work again.
    @discardableResult
    package func addTasks(_ taskIDs: [UUID], toEpic id: UUID) async throws -> BoardEpicRecord {
        guard !taskIDs.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Name at least one task to add to the epic.") }
        let epic = try requireEpic(id)
        let tasks = try epicCandidates(taskIDs)
        for task in tasks { task.epicID = epic.id }
        try reopen(epic)
        try await saveTaskContext()
        PlayhouseDiagnostics.record("epic.tasks.added", fields: ["epicID": id.uuidString, "taskCount": String(tasks.count)])
        return try record(for: epic)
    }

    /// Takes tasks out of the epic; they stay on the board as ordinary tasks.
    @discardableResult
    package func removeTasks(_ taskIDs: [UUID], fromEpic id: UUID) async throws -> BoardEpicRecord {
        guard !taskIDs.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Name at least one task to remove from the epic.") }
        let epic = try requireEpic(id)
        let tasks = try taskIDs.map(requireTask)
        if let outsider = tasks.first(where: { $0.epicID != id }) {
            throw BridgeCommandError(code: "invalid_argument", message: "Task \(outsider.id) isn't in the epic '\(epic.title)'.")
        }
        for task in tasks { task.epicID = nil }
        try await saveTaskContext()
        PlayhouseDiagnostics.record("epic.tasks.removed", fields: ["epicID": id.uuidString, "taskCount": String(tasks.count)])
        return try record(for: epic)
    }

    /// Marks a finished epic done, which takes it off the Backlog. Only an epic whose every
    /// task is done can be marked done.
    @discardableResult
    package func markEpicDone(_ id: UUID) async throws -> BoardEpicRecord {
        let epic = try requireEpic(id)
        let current = try record(for: epic)
        guard !current.isDone else {
            throw BridgeCommandError(code: "invalid_transition", message: "The epic '\(epic.title)' is already done.")
        }
        let progress = current.progress
        guard progress.isFinished else {
            throw BridgeCommandError(
                code: "invalid_transition",
                message: progress.total == 0
                    ? "The epic '\(epic.title)' has no tasks, so it can't be marked done."
                    : "The epic '\(epic.title)' can be marked done only when all its tasks are done; \(progress.done) of \(progress.total) are."
            )
        }
        epic.completedAt = .now
        try await saveTaskContext()
        PlayhouseDiagnostics.record("epic.done.succeeded", fields: ["epicID": id.uuidString, "taskCount": String(progress.total)])
        return try record(for: epic)
    }

    /// Returns an epic marked done to the Backlog.
    @discardableResult
    package func reopenEpic(_ id: UUID) async throws -> BoardEpicRecord {
        let epic = try requireEpic(id)
        guard try record(for: epic).isDone else {
            throw BridgeCommandError(code: "invalid_transition", message: "The epic '\(epic.title)' isn't done.")
        }
        try reopen(epic)
        try await saveTaskContext()
        return try record(for: epic)
    }

    /// Ungroups surviving members. A task deletion failure leaves the epic available for retry.
    /// A member that became a recurring schedule isn't on the board, so it is never deleted with
    /// the Backlog tasks: it keeps running, with no epic.
    package func deleteEpic(
        _ id: UUID,
        deleteBacklogTasks: Bool
    ) async throws -> (deletedTaskIDs: [UUID], ungroupedTaskIDs: [UUID]) {
        let epic = try requireEpic(id)
        let members = ModelFetch<BoardTask>(.equals("epicID", id), sortBy: [("createdAt", false)])
        var deletedTaskIDs: [UUID] = []
        if deleteBacklogTasks {
            let candidates = try modelContext.fetch(members).filter { $0.status == .backlog && !$0.isRecurringScheduleTemplate }.map(\.id)
            for taskID in candidates {
                if try await deleteBacklogMember(taskID, ofEpic: id) {
                    deletedTaskIDs.append(taskID)
                }
            }
        }
        let survivors = try modelContext.fetch(members)
        for task in survivors { task.epicID = nil }
        modelContext.delete(epic)
        try await saveTaskContext()
        PlayhouseDiagnostics.record("epic.delete.succeeded", fields: ["epicID": id.uuidString])
        return (deletedTaskIDs, survivors.map(\.id))
    }

    /// A task that leaves Done (its conversation continued) returns its epic, if marked done, to
    /// the Backlog: the epic has work again, so finishing it later needs a new Mark Done. Runs as
    /// part of the save that moves the task, so the two changes land together.
    func reopenEpics(ofTasksLeavingDone tasks: [BoardTask]) {
        let epicIDs = Set(tasks.filter { $0.statusBeforeSave == TaskStatus.done.rawValue && $0.status != .done }.compactMap(\.epicID))
        guard !epicIDs.isEmpty, let epics = try? modelContext.fetch(ModelFetch<BoardEpic>(.isNotNull("completedAt"))) else { return }
        for epic in epics where epicIDs.contains(epic.id) { try? reopen(epic) }
    }

    /// A recurring schedule that becomes an ordinary task again (or a one-time one) rejoins its epic
    /// as unfinished work, so an epic marked done without it returns to the Backlog too.
    /// The caller saves.
    func reopenEpic(ofReturningMember task: BoardTask) throws {
        guard let epicID = task.epicID, let epic = try modelContext.fetch(ModelFetch<BoardEpic>(.equals("id", epicID), limit: 1)).first else { return }
        try reopen(epic)
    }

    /// Returns the epic to the Backlog. A done epic's color is free for new epics, so if one took
    /// it meanwhile, the returning epic moves to the next free color.
    private func reopen(_ epic: BoardEpic) throws {
        guard epic.completedAt != nil else { return }
        epic.completedAt = nil
        let taken = try backlogEpicColors(excluding: epic.id)
        let slot = EpicPalette.slot(epic.colorIndex)
        epic.colorIndex = taken.contains(slot) ? EpicPalette.next(after: slot, taken: taken) : slot
    }

    /// The palette slots of the epics on the Backlog, by the rule `epics()` lists them with: an epic marked
    /// done whose tasks are no longer all done (all deleted, say) is back on the Backlog too.
    private func backlogEpicColors(excluding id: UUID? = nil) throws -> Set<Int> {
        Set(try epics().filter { $0.id != id }.map(\.colorIndex))
    }

    private func requireEpic(_ id: UUID) throws -> BoardEpic {
        guard let epic = try modelContext.fetch(ModelFetch<BoardEpic>(.equals("id", id), limit: 1)).first else {
            throw BridgeCommandError(code: "not_found", message: "No epic exists with ID \(id).")
        }
        return epic
    }

    private func record(for epic: BoardEpic) throws -> BoardEpicRecord {
        let members = try modelContext.fetch(ModelFetch<BoardTask>(.equals("epicID", epic.id), sortBy: [("createdAt", false)]))
            .filter { !$0.isRecurringScheduleTemplate }
        return BoardEpicRecord(epic: epic, members: members)
    }

    /// Every epic's members, newest first, by epic. A member that became a recurring schedule
    /// keeps its epic, and is back in it once the schedule is removed, but stays off the board
    /// meanwhile, so it isn't one of them.
    private func epicMembers() throws -> [UUID: [BoardTask]] {
        var members: [UUID: [BoardTask]] = [:]
        for task in try modelContext.fetch(ModelFetch<BoardTask>(.isNotNull("epicID"), sortBy: [("createdAt", false)])) where !task.isRecurringScheduleTemplate {
            if let epicID = task.epicID { members[epicID, default: []].append(task) }
        }
        return members
    }

    /// The board tasks `ids` name, each at most once. A recurring schedule is a template that
    /// stays off the board, so it can't join an epic.
    private func epicCandidates(_ ids: [UUID]) throws -> [BoardTask] {
        var seen = Set<UUID>()
        return try ids.filter { seen.insert($0).inserted }.map { id in
            let task = try requireTask(id)
            guard !task.isRecurringScheduleTemplate else {
                throw BridgeCommandError(code: "invalid_argument", message: "Task \(id) is a recurring schedule, which stays off the board, so it can't join an epic.")
            }
            return task
        }
    }

    private static func normalizedEpicTitle(_ title: String) throws -> String {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Epic title can't be empty.") }
        return normalized
    }
}
