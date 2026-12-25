import Foundation

extension PlayhouseBridgeRuntime {
    /// The bridge's task dependency commands. Adding or removing dependencies can leave a task
    /// whose dependencies are satisfied, so both start it here, as `start-ready` does after the
    /// window moves a task to Done.
    package func dependencyOperation(_ request: BridgeRequest, taskManager: BoardTaskManager, scheduler: () -> TaskScheduler) async throws -> BridgeValue {
        switch request.command {
        case "task.dependency.list":
            return try Self.value(try taskManager.dependencies(of: request.requiredUUID("taskID")))
        case "task.dependency.choices":
            let id = try request.requiredUUID("taskID")
            let choices = try await taskManager.dependencyChoices(for: id, matching: request.arguments["search"]?.string ?? "")
            return .object(["taskID": .string(id.uuidString), "choices": try Self.value(choices)])
        case "task.dependency.add", "task.dependency.remove":
            let id = try request.requiredUUID("taskID")
            let dependencyIDs = try Self.dependencyIDs(request)
            let record = request.command == "task.dependency.add"
                ? try await taskManager.addDependencies(dependencyIDs, to: id)
                : try await taskManager.removeDependencies(dependencyIDs, from: id)
            let started = await scheduler().startTasksWithFinishedDependencies()
            guard case .object(var fields) = try Self.value(record) else { return try Self.value(record) }
            fields["startedTaskIDs"] = .array(started.started.map { .string($0.uuidString) })
            return .object(fields)
        case "task.dependency.start-ready":
            let started = await scheduler().startTasksWithFinishedDependencies()
            return .object([
                "startedTaskIDs": .array(started.started.map { .string($0.uuidString) }),
                "failed": .array(started.failed.map(BridgeValue.string)),
            ])
        default:
            throw BridgeCommandError(code: "unsupported_command", message: "Unknown dependency command \(request.command).")
        }
    }

    private static func dependencyIDs(_ request: BridgeRequest) throws -> [UUID] {
        try request.requiredStrings("dependencyIDs").map { value in
            guard let id = UUID(uuidString: value) else {
                throw BridgeCommandError(code: "invalid_argument", message: "'\(value)' isn't a task UUID.")
            }
            return id
        }
    }
}
