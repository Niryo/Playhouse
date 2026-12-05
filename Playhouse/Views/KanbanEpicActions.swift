import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The epic list a modal shows: which epic, and its started or its done tasks.
package struct EpicListTarget: Equatable {
    package let epicID: UUID
    package let list: EpicTaskList

    package init(epicID: UUID, list: EpicTaskList) {
        self.epicID = epicID
        self.list = list
    }
}

/// The Backlog's epics: the board's side of `BoardTaskManager`'s epic operations.
extension KanbanBoardView {
    /// Every epic member, done ones included, by epic, newest first. A member whose epic was
    /// just cleared can still be in the query's cached results, so it is skipped here.
    package var epicMembers: [UUID: [BoardTask]] {
        var members: [UUID: [BoardTask]] = [:]
        for task in epicMembersQuery.results(in: modelContext) where !deletingTaskIDs.contains(task.id) {
            if let epicID = task.epicID { members[epicID, default: []].append(task) }
        }
        return members
    }

    /// Epics still on the Backlog, oldest first: those not marked done, and those marked done
    /// whose tasks aren't all done any more (as `BoardEpicRecord.isDone` decides).
    package func openEpics(members: [UUID: [BoardTask]]) -> [BoardEpic] {
        epicsQuery.results(in: modelContext).filter { epic in
            epic.completedAt == nil || !EpicProgress(statuses: (members[epic.id] ?? []).map(\.status)).isFinished
        }
    }

    /// The Backlog's epics with the waiting tasks the board search matches. While searching, an
    /// epic shows only when its title or one of its waiting tasks matches.
    package func backlogEpics(search: String) -> [BacklogEpic] {
        let members = epicMembers
        return openEpics(members: members).compactMap { epic in
            let tasks = members[epic.id] ?? []
            let waiting = tasks.filter { $0.status == .backlog }
            let matching = search.isEmpty || epic.title.localizedCaseInsensitiveContains(search)
                ? waiting : waiting.filter { $0.title.localizedCaseInsensitiveContains(search) }
            if !search.isEmpty, matching.isEmpty, !epic.title.localizedCaseInsensitiveContains(search) { return nil }
            return BacklogEpic(epic: epic, waiting: matching, progress: EpicProgress(statuses: tasks.map(\.status)))
        }
    }

    /// The Backlog's epics' IDs; a Backlog card in one of them shows inside it rather than on its own.
    package var openEpicIDs: Set<UUID> { Set(openEpics(members: epicMembers).map(\.id)) }

    /// Every epic's tag, by epic: the name and color a member's card shows wherever it is on the board.
    package var epicTags: [UUID: TaskItemModel.EpicTag] {
        Dictionary(uniqueKeysWithValues: epicsQuery.results(in: modelContext).map { ($0.id, TaskItemModel.EpicTag(title: $0.title, color: $0.color)) })
    }

    package var epicBoardActions: EpicBoardActions {
        EpicBoardActions(
            toggle: { epic in runEpicOperation { try await $0.setEpicExpanded(epic.id, !epic.isExpanded) } },
            showList: { epic, list in epicShowingList = EpicListTarget(epicID: epic.id, list: list) },
            markDone: { epic in runEpicOperation { try await $0.markEpicDone(epic.id) } },
            rename: { epicBeingRenamed = $0 },
            delete: { epic in
                epicBeingDeleted = epic
                isShowingEpicDeleteConfirmation = true
            },
            moveTask: { taskMovingToEpic = $0 }
        )
    }

    /// Runs an epic change in the board's own store, reporting a failure the way a rename does.
    package func runEpicOperation(_ operation: @escaping @MainActor (BoardTaskManager) async throws -> BoardEpicRecord) {
        Task { @MainActor in
            do {
                _ = try await operation(BoardTaskManager(modelContext: modelContext))
            } catch {
                presentSaveError(error.localizedDescription)
            }
        }
    }

    /// Deletes the epic in the daemon, which deletes its tasks too when asked. Their cards leave
    /// the board at once and come back only if the delete fails.
    package func deleteEpic(_ epic: BoardEpic, deleteTasks: Bool) {
        let epicID = epic.id
        let taskIDs = deleteTasks ? Set((epicMembers[epicID] ?? []).map(\.id)) : []
        deletingTaskIDs.formUnion(taskIDs)
        epicBeingDeleted = nil
        Task { @MainActor in
            do {
                try await remoteConversations.deleteEpic(epicID: epicID, deleteTasks: deleteTasks)
            } catch {
                deletingTaskIDs.subtract(taskIDs)
                deleteError = "\(error.localizedDescription)\n\nDiagnostic log: \(PlayhouseDiagnostics.logURL.path)"
            }
        }
    }

    /// The modal list of an epic's started or done tasks; a row opens its task.
    @PHViewBuilder
    package func epicListSheet(_ target: EpicListTarget) -> some PHView {
        if let epic = epicsQuery.results(in: modelContext).first(where: { $0.id == target.epicID }) {
            let tasks = (epicMembers[epic.id] ?? []).filter { target.list == .done ? $0.status == .done : ($0.status != .done && $0.status != .backlog) }
            EpicTaskListSheet(
                epicTitle: epic.title, epicColor: epic.color, list: target.list,
                rows: tasks.map { EpicTaskListSheet.Row(id: $0.id, title: $0.title) },
                onOpen: { id in
                    epicShowingList = nil
                    selectedTask = tasks.first { $0.id == id }
                },
                onClose: { epicShowingList = nil }
            )
        }
    }

    /// Move to Epic: the open epics to choose from, a new epic, or out of the task's own.
    package func epicPickerSheet(_ task: BoardTask) -> some PHView {
        let members = epicMembers
        return EpicPickerSheet(
            taskTitle: task.title,
            currentEpicID: task.epicID,
            epics: openEpics(members: members).map { EpicPickerSheet.Choice(id: $0.id, title: $0.title, taskCount: members[$0.id]?.count ?? 0, color: $0.color) },
            onChoose: { epicID in
                taskMovingToEpic = nil
                runEpicOperation { try await $0.addTasks([task.id], toEpic: epicID) }
            },
            onCreate: { title in
                taskMovingToEpic = nil
                runEpicOperation { try await $0.createEpic(title: title, taskIDs: [task.id]) }
            },
            onRemove: {
                taskMovingToEpic = nil
                guard let epicID = task.epicID else { return }
                runEpicOperation { try await $0.removeTasks([task.id], fromEpic: epicID) }
            },
            onCancel: { taskMovingToEpic = nil }
        )
    }
}
