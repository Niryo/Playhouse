import Foundation

extension PlayhouseBridgeRuntime {
    package func epicOperation(
        _ request: BridgeRequest,
        taskManager: BoardTaskManager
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
            let result = try await taskManager.deleteEpic(
                Self.epicID(request),
                deleteBacklogTasks: request.arguments["deleteTasks"]?.bool == true
            )
            return .object([
                "deleted": .boolean(true),
                "deletedTaskIDs": .array(result.deletedTaskIDs.map { .string($0.uuidString) }),
                "ungroupedTaskIDs": .array(result.ungroupedTaskIDs.map { .string($0.uuidString) }),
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
