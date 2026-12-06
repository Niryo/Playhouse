import Foundation

extension PlayhouseBridgeRuntime {
    /// The bridge's label commands.
    package func labelOperation(_ request: BridgeRequest, taskManager: BoardTaskManager) async throws -> BridgeValue {
        switch request.command {
        case "label.list":
            return try Self.value(try taskManager.labels())
        case "label.get":
            return try Self.value(try taskManager.label(Self.labelID(request)))
        case "label.create":
            return try Self.value(try await taskManager.createLabel(
                name: request.requiredString("name"), taskIDs: Self.taskIDs(request, required: false)
            ))
        case "label.rename":
            return try Self.value(try await taskManager.renameLabel(Self.labelID(request), name: request.requiredString("name")))
        case "label.add":
            return try Self.value(try await taskManager.addTasks(Self.taskIDs(request, required: true), toLabel: Self.labelID(request)))
        case "label.remove":
            return try Self.value(try await taskManager.removeTasks(Self.taskIDs(request, required: true), fromLabel: Self.labelID(request)))
        case "label.delete":
            let untagged = try await taskManager.deleteLabel(Self.labelID(request))
            return .object(["deleted": .boolean(true), "untaggedTaskIDs": .array(untagged.map { .string($0.uuidString) })])
        default:
            throw BridgeCommandError(code: "unsupported_command", message: "Unknown label command \(request.command).")
        }
    }

    private static func labelID(_ request: BridgeRequest) throws -> UUID {
        guard let rawValue = request.arguments["labelID"]?.string, let id = UUID(uuidString: rawValue) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument labelID must be a label UUID.")
        }
        return id
    }
}
