import Foundation

/// Todos: checkpoints a task's agent sets itself through `task todo` to break a big task into
/// steps and see what is left. The agent adds, starts, completes, cancels and unsets them; the task's
/// conversation shows them floating beside the transcript. They keep the order they were added in,
/// except that unsetting a todo moves it to the end, so the list reads in the order the work is done.
extension BoardTaskManager {
    /// The longest todo title, in characters, so a row stays a short checkpoint.
    package static let maximumTodoTitleLength = 200
    /// The most todos one `task todo add` adds.
    package static let maximumTodosPerAdd = 20
    /// The most todos a task holds, so the floating list stays a short plan.
    package static let maximumTodosPerTask = 50

    /// The task's todos, in the order they were added, with unset todos moved to the end.
    package func todos(_ id: UUID) throws -> [TaskTodo] {
        try requireTask(id).todos
    }

    /// Adds pending todos, numbered after the task's last one, and returns the task's todos.
    @discardableResult
    package func addTodos(_ id: UUID, titles: [String]) async throws -> [TaskTodo] {
        let trimmed = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard (1...Self.maximumTodosPerAdd).contains(trimmed.count) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Add 1 to \(Self.maximumTodosPerAdd) todos at a time.")
        }
        guard trimmed.allSatisfy({ !$0.isEmpty && $0.count <= Self.maximumTodoTitleLength }) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Todo titles must contain 1 to \(Self.maximumTodoTitleLength) characters.")
        }
        return try await withTaskOperationLock(id) {
            let task = try writableTodoTask(id)
            var todos = task.todos
            guard todos.count + trimmed.count <= Self.maximumTodosPerTask else {
                throw BridgeCommandError(code: "invalid_argument", message: "A task holds at most \(Self.maximumTodosPerTask) todos; it has \(todos.count).")
            }
            let now = Date()
            var nextID = (todos.map(\.id).max() ?? 0) + 1
            for title in trimmed {
                todos.append(TaskTodo(id: nextID, title: title, createdAt: now))
                nextID += 1
            }
            task.todos = todos
            try await saveTaskContext(taskID: id)
            return todos
        }
    }

    /// Marks a todo in progress, completed or cancelled (crossed out as no longer needed) in place,
    /// and returns the task's todos. Starting a completed or cancelled todo instead moves it to the
    /// end, as unsetting it does, since the agent went back to it.
    @discardableResult
    package func setTodoStatus(_ id: UUID, todoID: Int, status: TaskTodoStatus) async throws -> [TaskTodo] {
        try await withTaskOperationLock(id) {
            let task = try writableTodoTask(id)
            var todos = task.todos
            guard let index = todos.firstIndex(where: { $0.id == todoID }) else {
                throw BridgeCommandError(code: "not_found", message: "Task \(id) has no todo \(todoID).")
            }
            guard todos[index].status != status else { return todos }
            if status == .inProgress, todos[index].status.isDone {
                var todo = todos.remove(at: index)
                todo.status = status
                todo.updatedAt = Date()
                todos.append(todo)
            } else {
                todos[index].status = status
                todos[index].updatedAt = Date()
            }
            task.todos = todos
            try await saveTaskContext(taskID: id)
            return todos
        }
    }

    /// Makes a completed or cancelled todo pending again and moves it to the end of the list, where
    /// the work the agent went back to now sits; it keeps its number. An in-progress todo turns
    /// pending in place, and a pending todo stays put. Returns the task's todos.
    @discardableResult
    package func unsetTodo(_ id: UUID, todoID: Int) async throws -> [TaskTodo] {
        try await withTaskOperationLock(id) {
            let task = try writableTodoTask(id)
            var todos = task.todos
            guard let index = todos.firstIndex(where: { $0.id == todoID }) else {
                throw BridgeCommandError(code: "not_found", message: "Task \(id) has no todo \(todoID).")
            }
            guard todos[index].status != .pending else { return todos }
            guard todos[index].status.isDone else {
                todos[index].status = .pending
                todos[index].updatedAt = Date()
                task.todos = todos
                try await saveTaskContext(taskID: id)
                return todos
            }
            var todo = todos.remove(at: index)
            todo.status = .pending
            todo.updatedAt = Date()
            todos.append(todo)
            task.todos = todos
            try await saveTaskContext(taskID: id)
            return todos
        }
    }

    /// A task whose todos may change: any board task that isn't Done.
    private func writableTodoTask(_ id: UUID) throws -> BoardTask {
        if try standaloneChatModel(id) != nil {
            throw BridgeCommandError(code: "invalid_argument", message: "Todos belong to board tasks, not chats.")
        }
        let task = try requireTask(id)
        guard task.status != .done else {
            throw BridgeCommandError(code: "invalid_transition", message: "A Done task's todos can't change.")
        }
        return task
    }
}
