import Foundation

/// A board label as the CLI reports it: its name, its color, and the tasks tagged with it, newest first.
package struct BoardLabelRecord: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let name: String
    package let createdAt: Date
    package let colorIndex: Int
    /// The label's color, as #RRGGBB, which every tagged task's card shows.
    package let color: String
    /// The tagged tasks, in the shape `epic get` lists an epic's.
    package let tasks: [EpicTaskRecord]
    /// True when taking the label off its last task deleted it; absent otherwise.
    package let deleted: Bool?

    package init(label: BoardLabel, tasks: [BoardTask], deleted: Bool = false) {
        id = label.id
        name = label.name
        createdAt = label.createdAt
        colorIndex = LabelPalette.slot(label.colorIndex)
        color = label.color
        self.tasks = tasks.map { EpicTaskRecord(id: $0.id, title: $0.title, status: $0.status.rawValue) }
        self.deleted = deleted ? true : nil
    }
}

/// Labels: board-wide names, each with its own color, that the user tags any task with. The
/// board and the CLI both change them here.
extension BoardTaskManager {
    /// The longest label name, in characters, so a tag stays short on the card.
    package static let maximumLabelNameLength = 40

    /// Every label, by name, each with its tasks newest first.
    package func labels() throws -> [BoardLabelRecord] {
        let tagged = try labeledTasks()
        return try modelContext.fetch(ModelFetch<BoardLabel>())
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { BoardLabelRecord(label: $0, tasks: tagged[$0.id] ?? []) }
    }

    package func label(_ id: UUID) throws -> BoardLabelRecord {
        try record(for: requireLabel(id))
    }

    /// Creates a label in the next free color, optionally tagging tasks with it. Names are unique
    /// in any letter case, so a label means the same thing on every task.
    @discardableResult
    package func createLabel(name: String, taskIDs: [UUID] = []) async throws -> BoardLabelRecord {
        let label = BoardLabel(name: try uniqueLabelName(name))
        let tasks = try labelCandidates(taskIDs)
        let existing = try modelContext.fetch(ModelFetch<BoardLabel>(sortBy: [("createdAt", false)]))
        label.colorIndex = LabelPalette.next(after: existing.first?.colorIndex, taken: Set(existing.map { LabelPalette.slot($0.colorIndex) }))
        modelContext.insert(label)
        for task in tasks { tag(task, with: label.id) }
        try await saveTaskContext()
        PlayhouseDiagnostics.record("label.create.succeeded", fields: ["labelID": label.id.uuidString, "taskCount": String(tasks.count)])
        return try record(for: label)
    }

    /// Renames the label on every task it tags; its color stays.
    @discardableResult
    package func renameLabel(_ id: UUID, name: String) async throws -> BoardLabelRecord {
        let label = try requireLabel(id)
        label.name = try uniqueLabelName(name, excluding: id)
        try await saveTaskContext()
        return try record(for: label)
    }

    /// Tags tasks with the label, after the labels each already has. A task that already has it
    /// keeps it where it is, so adding is safe to repeat.
    @discardableResult
    package func addTasks(_ taskIDs: [UUID], toLabel id: UUID) async throws -> BoardLabelRecord {
        guard !taskIDs.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Name at least one task to label.") }
        let label = try requireLabel(id)
        let tasks = try labelCandidates(taskIDs)
        for task in tasks { tag(task, with: id) }
        try await saveTaskContext()
        PlayhouseDiagnostics.record("label.tasks.added", fields: ["labelID": id.uuidString, "taskCount": String(tasks.count)])
        return try record(for: label)
    }

    /// Takes the label off tasks. Naming a task without the label is rejected without changing anything.
    /// Taking it off its last task deletes the label, so the board keeps no empty labels.
    @discardableResult
    package func removeTasks(_ taskIDs: [UUID], fromLabel id: UUID) async throws -> BoardLabelRecord {
        guard !taskIDs.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "Name at least one task to take the label off.") }
        let label = try requireLabel(id)
        let tasks = try taskIDs.map(requireTask)
        if let outsider = tasks.first(where: { !$0.labelIDs.contains(id) }) {
            throw BridgeCommandError(code: "invalid_argument", message: "Task \(outsider.id) doesn't have the label '\(label.name)'.")
        }
        let isLeftEmpty = try isLeftEmpty(id, without: Set(tasks.map(\.id)))
        for task in tasks { task.labelIDs.removeAll { $0 == id } }
        if isLeftEmpty { modelContext.delete(label) }
        try await saveTaskContext()
        PlayhouseDiagnostics.record("label.tasks.removed", fields: ["labelID": id.uuidString, "taskCount": String(tasks.count), "labelDeleted": String(isLeftEmpty)])
        return BoardLabelRecord(label: label, tasks: isLeftEmpty ? [] : try labeledTasks()[id] ?? [], deleted: isLeftEmpty)
    }

    /// Deletes each of the task's labels that no other task carries, as the task itself is
    /// deleted, so the board keeps no empty labels. The caller saves.
    package func deleteLabelsLeftEmpty(byDeleting task: BoardTask) throws {
        for id in task.labelIDs {
            guard try isLeftEmpty(id, without: [task.id]),
                  let label = try modelContext.fetch(ModelFetch<BoardLabel>(.equals("id", id), limit: 1)).first else { continue }
            modelContext.delete(label)
            PlayhouseDiagnostics.record("label.delete.left_empty", fields: ["labelID": id.uuidString, "taskID": task.id.uuidString])
        }
    }

    /// Whether no task but `taskIDs` carries the label. A recurring schedule that keeps it counts,
    /// so a task scheduled to recur gets its labels back when it returns to the board.
    private func isLeftEmpty(_ id: UUID, without taskIDs: Set<UUID>) throws -> Bool {
        try modelContext.fetch(ModelFetch<BoardTask>(.isNotNull("labelIDsData")))
            .allSatisfy { taskIDs.contains($0.id) || !$0.labelIDs.contains(id) }
    }

    /// Deletes the label and takes it off every task; the tasks themselves stay.
    /// Returns the IDs of the tasks it tagged.
    @discardableResult
    package func deleteLabel(_ id: UUID) async throws -> [UUID] {
        let label = try requireLabel(id)
        let tasks = try labeledTasks()[id] ?? []
        for task in tasks { task.labelIDs.removeAll { $0 == id } }
        modelContext.delete(label)
        try await saveTaskContext()
        PlayhouseDiagnostics.record("label.delete.succeeded", fields: ["labelID": id.uuidString, "taskCount": String(tasks.count)])
        return tasks.map(\.id)
    }

    private func tag(_ task: BoardTask, with id: UUID) {
        if !task.labelIDs.contains(id) { task.labelIDs.append(id) }
    }

    private func requireLabel(_ id: UUID) throws -> BoardLabel {
        guard let label = try modelContext.fetch(ModelFetch<BoardLabel>(.equals("id", id), limit: 1)).first else {
            throw BridgeCommandError(code: "not_found", message: "No label exists with ID \(id).")
        }
        return label
    }

    private func record(for label: BoardLabel) throws -> BoardLabelRecord {
        BoardLabelRecord(label: label, tasks: try labeledTasks()[label.id] ?? [])
    }

    /// Every label's board tasks, newest first, by label. A task that became a recurring schedule
    /// keeps its labels but stays off the board, so it isn't one of them.
    private func labeledTasks() throws -> [UUID: [BoardTask]] {
        var tagged: [UUID: [BoardTask]] = [:]
        for task in try modelContext.fetch(ModelFetch<BoardTask>(.isNotNull("labelIDsData"), sortBy: [("createdAt", false)])) where !task.isRecurringScheduleTemplate {
            for id in task.labelIDs { tagged[id, default: []].append(task) }
        }
        return tagged
    }

    /// The board tasks `ids` name, each at most once. A recurring schedule is a template that
    /// stays off the board, so it takes no labels.
    private func labelCandidates(_ ids: [UUID]) throws -> [BoardTask] {
        var seen = Set<UUID>()
        return try ids.filter { seen.insert($0).inserted }.map { id in
            let task = try requireTask(id)
            guard !task.isRecurringScheduleTemplate else {
                throw BridgeCommandError(code: "invalid_argument", message: "Task \(id) is a recurring schedule, which stays off the board, so it can't be labeled.")
            }
            return task
        }
    }

    /// The name trimmed, rejected when blank, too long, or another label's in any letter case.
    private func uniqueLabelName(_ name: String, excluding id: UUID? = nil) throws -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw BridgeCommandError(code: "invalid_argument", message: "A label's name can't be empty.") }
        guard normalized.count <= Self.maximumLabelNameLength else {
            throw BridgeCommandError(code: "invalid_argument", message: "A label's name can't be longer than \(Self.maximumLabelNameLength) characters.")
        }
        if let existing = try modelContext.fetch(ModelFetch<BoardLabel>()).first(where: { $0.id != id && $0.name.caseInsensitiveCompare(normalized) == .orderedSame }) {
            throw BridgeCommandError(code: "invalid_argument", message: "A label named '\(existing.name)' already exists (\(existing.id)).")
        }
        return normalized
    }
}
