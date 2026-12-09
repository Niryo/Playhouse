import Foundation

extension PlayhouseBridgeRuntime {
    /// The bridge's `task todo` commands. Each answers with the task's todos, so the agent sees
    /// what is left after every change.
    package func todoOperation(_ request: BridgeRequest, taskManager: BoardTaskManager) async throws -> BridgeValue {
        let taskID = try request.requiredUUID("taskID")
        let todos: [TaskTodo]
        switch request.command {
        case "task.todo.add":
            todos = try await taskManager.addTodos(taskID, titles: request.requiredStrings("titles"))
        case "task.todo.start":
            todos = try await taskManager.setTodoStatus(taskID, todoID: Self.todoID(request), status: .inProgress)
        case "task.todo.complete":
            todos = try await taskManager.setTodoStatus(taskID, todoID: Self.todoID(request), status: .completed)
        case "task.todo.cancel":
            todos = try await taskManager.setTodoStatus(taskID, todoID: Self.todoID(request), status: .cancelled)
        case "task.todo.unset":
            todos = try await taskManager.unsetTodo(taskID, todoID: Self.todoID(request))
        case "task.todo.list":
            todos = try taskManager.todos(taskID)
        default:
            throw BridgeCommandError(code: "unsupported_command", message: "Unknown todo command \(request.command).")
        }
        return .object(["taskID": .string(taskID.uuidString), "todos": try Self.value(todos)])
    }

    /// The todo's number, as `task todo list` shows it; a leading `#` is accepted.
    private static func todoID(_ request: BridgeRequest) throws -> Int {
        let raw = request.arguments["todoID"]?.string ?? request.arguments["todoID"]?.int.map(String.init) ?? ""
        let digits = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard let id = Int(digits), id > 0 else {
            throw BridgeCommandError(code: "invalid_argument", message: "Argument todoID must be a todo number from task todo list.")
        }
        return id
    }
}
