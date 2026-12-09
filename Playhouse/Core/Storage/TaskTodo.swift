import Foundation

/// Where a task todo stands: still to do, being worked on now, done, or crossed out as no longer
/// needed.
package enum TaskTodoStatus: String, Codable, CaseIterable, Sendable {
    case pending
    case inProgress = "in_progress"
    case completed
    case cancelled

    /// Whether the todo is finished with: completed or cancelled.
    package var isDone: Bool { self == .completed || self == .cancelled }
}

/// A checkpoint the task's agent sets itself through `task todo`, so it can see what is left of
/// a big task. Its ID is a short per-task number (1, 2, 3…), easy for the agent to type.
package struct TaskTodo: Codable, Equatable, Identifiable, Sendable {
    package let id: Int
    package var title: String
    package var status: TaskTodoStatus
    package let createdAt: Date
    package var updatedAt: Date

    package init(id: Int, title: String, status: TaskTodoStatus = .pending, createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// The todos a task's conversation shows: at most `limit`, and how many more wait below them.
/// Done todos (completed or cancelled) come first and the rest (pending or in progress) after
/// them, each in list order. Past the limit, done todos drop out from the top, only as many as
/// needed to make room, so finishing todos reveals what waits at the bottom and no undone todo
/// drops while a done one still shows.
package struct TaskTodoWindow: Equatable, Sendable {
    package static let defaultLimit = 12

    package let shown: [TaskTodo]
    package let moreCount: Int

    package init(_ todos: [TaskTodo], limit: Int = Self.defaultLimit) {
        let done = todos.filter(\.status.isDone)
        let ordered = done + todos.filter { !$0.status.isDone }
        let kept = ordered.dropFirst(min(max(todos.count - limit, 0), done.count))
        shown = Array(kept.prefix(limit))
        moreCount = kept.count - shown.count
    }
}
