import Foundation

extension PlayhouseBridgeRuntime {
    /// The bridge's epic commands. `deleteTask` deletes one board task the way `task delete`
    /// does, stopping its agent and removing its worktrees, for `epic delete --delete-tasks`.
    package func epicOperation(
        _ request: BridgeRequest,
        taskManager: BoardTaskManager,
        deleteTask: (UUID) async throws -> Void
    ) async throws -> BridgeValue {
        switch request.command {
        case "epic.list":
            return try Self.value(try taskManager.epics(includeDone: request.arguments["includeDone"]?.bool == true))
        case "epic.get":
            return try Self.value(try taskManager.epic(Self.epicID(request)))
        case "epic.create":
            return try Self.value(try await taskManager.createEpic(
                title: request.requiredString("title"), taskIDs: Self.taskIDs(request, required: false)
            ))
        case "epic.rename":
            return try Self.value(try await taskManager.renameEpic(Self.epicID(request), title: request.requiredString("title")))
        case "epic.add":
            return try Self.value(try await taskManager.addTasks(Self.taskIDs(request, required: true), toEpic: Self.epicID(request)))
        case "epic.remove":
            return try Self.value(try await taskManager.removeTasks(Self.taskIDs(request, required: true), fromEpic: Self.epicID(request)))
        case "epic.expand", "epic.collapse":
            return try Self.value(try await taskManager.setEpicExpanded(Self.epicID(request), request.command == "epic.expand"))
        case "epic.done":
            return try Self.value(try await taskManager.markEpicDone(Self.epicID(request)))
        case "epic.reopen":
            return try Self.value(try await taskManager.reopenEpic(Self.epicID(request)))
        case "epic.delete":
            let id = try Self.epicID(request)
            let deletesTasks = request.arguments["deleteTasks"]?.bool == true
            let taskIDs = try taskManager.epicTaskIDs(id)
            if deletesTasks {
                // Each task goes the way `task delete` takes it; a failure leaves the epic and
                // the tasks not yet deleted, so the delete can be retried.
                for taskID in taskIDs { try await deleteTask(taskID) }
            }
            try await taskManager.deleteEpic(id)
            return .object([
                "deleted": .boolean(true),
                "deletedTaskIDs": .array(deletesTasks ? taskIDs.map { .string($0.uuidString) } : []),
                "ungroupedTaskIDs": .array(deletesTasks ? [] : taskIDs.map { .string($0.uuidString) }),
            ])
        default:
            throw BridgeCommandError(code: "unsupported_command", message: "Unknown epic command \(request.command).")
        }
    }

    private static func epicID(_ request: BridgeRequest) throws -> UUID {
        guard let rawValue = request.arguments["epicID"]?.string, let id = UUID(uuidString: rawValue) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument epicID must be an epic UUID.")
        }
        return id
    }

    /// The request's `taskIDs`, each a task UUID; epic and label commands name tasks this way.
    static func taskIDs(_ request: BridgeRequest, required: Bool) throws -> [UUID] {
        let values = required ? try request.requiredStrings("taskIDs") : (request.arguments["taskIDs"]?.strings ?? [])
        return try values.map { value in
            guard let id = UUID(uuidString: value) else {
                throw BridgeCommandError(code: "invalid_argument", message: "'\(value)' isn't a task UUID.")
            }
            return id
        }
    }
}
