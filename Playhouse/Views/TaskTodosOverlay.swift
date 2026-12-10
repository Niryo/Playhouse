import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The task agent's todos (`task todo`), as a bare list floating at the transcript's leading edge,
/// centered on its height, outside its scroll view, so the plan stays in sight while the reader scrolls. Finished
/// todos sit above the rest. It shows at most 12 todos (`TaskTodoWindow`) and counts the rest
/// below them; past that, finished todos drop off the top to reveal the ones waiting at the bottom. An in-progress todo's circle is a
/// spinner, completed todos fade and cancelled ones are crossed out. A task with no todos shows nothing. It reads the task's todos in its own
/// body, so a todo change redraws the list alone, not the transcript under it.
package struct TaskTodosOverlay: PHView {
    package let task: BoardTask

    package static let width: Double = 260

    package init(task: BoardTask) {
        self.task = task
    }

    /// Where the list sits from the transcript's top leading corner.
    package static let leading: Double = 12

    /// How far right of the transcript's edge the rows must start to clear the list.
    package static let clearance = CGFloat(leading + width + 12)

    /// How far to move the transcript's rows right so they start `clearance` from its edge: none
    /// where its centered column already leaves that room, up to the whole clearance where the
    /// column fills the transcript. (The rows start at the column's edge plus its padding.)
    package static func transcriptInset(clearance: CGFloat, transcriptWidth: CGFloat) -> CGFloat {
        guard clearance > 0 else { return 0 }
        let padding = ChatPageAnchorsLayout.transcriptPadding
        let centered = 2 * clearance + ChatPageAnchorsLayout.transcriptMaxWidth - transcriptWidth
        return max(0, min(clearance - padding, centered))
    }

    package var body: some PHView {
        let todos = task.todos
        if !todos.isEmpty {
            // Centered on the transcript's height; nothing in it takes the pointer, so the empty
            // column above and below the list still scrolls the transcript.
            AtomStack(common: AtomCommon(fillHeight: true, frameAlign: "leading", paddingLeading: Self.leading, passThrough: true)) {
                list(todos)
            }
            .preference(key: TaskTodosClearanceKey.self, value: Self.clearance)
        }
    }

    private func list(_ todos: [TaskTodo]) -> some PHView {
        let done = todos.filter(\.status.isDone).count
        let window = TaskTodoWindow(todos)
        return AtomStack(
            props: StackProps(axis: "v", spacing: 16, align: "leading", group: true),
            common: AtomCommon(
                testID: "conversation-todos", label: "Todos, \(done) of \(todos.count) done",
                value: "\(done)/\(todos.count)", width: Self.width
            )
        ) {
            PHForEach(window.shown) { todo in row(todo) }
            if window.moreCount > 0 {
                AtomText(
                    props: TextProps(text: "\(window.moreCount) more", size: 12, color: "secondary", monospacedDigits: true),
                    common: AtomCommon(testID: "conversation-todos-more", value: "\(window.moreCount)", paddingLeading: 22)
                )
            }
        }
    }

    private func row(_ todo: TaskTodo) -> some PHView {
        AtomStack(
            props: StackProps(axis: "h", spacing: Self.markerSpacing, align: "center", summary: true),
            common: AtomCommon(
                testID: "conversation-todo-\(todo.id)", label: "\(Self.statusName(todo.status)): \(todo.title)",
                value: todo.status.rawValue, fillWidth: true, frameAlign: "leading"
            )
        ) {
            marker(todo.status)
            AtomText(props: TextProps(
                text: todo.title, size: 13, color: todo.status.isDone ? "secondary" : "text",
                wrap: true, strikethrough: todo.status == .cancelled
            ))
        }
    }

    private static let markerSize: Double = 14
    private static let markerSpacing: Double = 8

    /// The status mark before a title: an empty circle to do, a spinner in its place while in
    /// progress, a black check on a white disc when
    /// completed, and the empty circle crossed by a line that runs on into the title's
    /// strikethrough when cancelled.
    @PHViewBuilder
    private func marker(_ status: TaskTodoStatus) -> some PHView {
        switch status {
        case .pending:
            circle
        case .inProgress:
            AtomStack(props: StackProps(axis: "z"), common: AtomCommon(width: Self.markerSize, height: Self.markerSize)) {
                AtomSpinner(props: SpinnerProps(size: "mini"))
            }
        case .completed:
            AtomStack(
                props: StackProps(axis: "z", fill: "white", capsule: true, stroke: "secondary", strokeOpacity: 0.5),
                common: AtomCommon(width: Self.markerSize, height: Self.markerSize)
            ) {
                AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 8, weight: "bold", color: "black"))
            }
        case .cancelled:
            AtomOverlay(props: OverlayProps(align: "leading")) {
                circle
            } overlay: {
                AtomStack(
                    props: StackProps(fill: "secondary"),
                    common: AtomCommon(width: Self.markerSize + Self.markerSpacing, height: 1, decorative: true)
                ) {}
            }
        }
    }

    private var circle: some PHView {
        AtomIcon(props: IconProps(name: PHIcon.circle.name, size: Self.markerSize, color: "secondary"))
    }

    /// How a row reads aloud, before its title.
    package static func statusName(_ status: TaskTodoStatus) -> String {
        switch status {
        case .pending: "To do"
        case .inProgress: "In progress"
        case .completed: "Completed"
        case .cancelled: "Cancelled"
        }
    }

}

/// How far right of the transcript's edge its rows must start to clear the todo list, or 0
/// with no list. The transcript reads it, so todo changes reach it only when the list appears
/// or goes, never on each todo.
package struct TaskTodosClearanceKey: PHPreferenceKey {
    package static let defaultValue: CGFloat = 0
    package static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }

    package init() {}
}
