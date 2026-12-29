import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The todo list's width and whether it is folded away. The full task view and the chat pane beside
/// a plugin page each keep their own, so folding the list in the narrow pane leaves the full view's.
package enum TaskTodosLayout {
    package static let defaultWidth: CGFloat = 260
    package static let minimumWidth: CGFloat = 120
    package static let maximumWidth: CGFloat = 560
    /// The messages beside the list keep at least this much, inside the transcript's padding.
    package static let minimumMessageWidth: CGFloat = 180
    /// Where the list sits from the transcript's leading edge, and its room before the messages.
    package static let leading: CGFloat = 12
    package static let gap: CGFloat = 12

    package static func widthKey(inPane: Bool) -> String { inPane ? "pluginPageTodosWidth" : "taskTodosWidth" }
    package static func collapsedKey(inPane: Bool) -> String { inPane ? "pluginPageTodosCollapsed" : "taskTodosCollapsed" }

    /// The width to show beside a transcript this wide; a narrow one narrows what shows, not what is saved.
    package static func shownWidth(saved: CGFloat, transcriptWidth: CGFloat) -> CGFloat {
        let room = transcriptWidth - leading - gap - ChatPageAnchorsLayout.transcriptPadding - minimumMessageWidth
        return min(max(saved, minimumWidth), max(minimumWidth, min(maximumWidth, room)))
    }

    /// How far right of the transcript's edge the rows must start to clear the list.
    package static func clearance(width: CGFloat) -> CGFloat { leading + width + gap }

    /// How far to move the transcript's rows right so they start `clearance` from its edge: none
    /// where its centered column already leaves that room, up to the whole clearance where the
    /// column fills the transcript. (The rows start at the column's edge plus its padding.)
    package static func transcriptInset(clearance: CGFloat, transcriptWidth: CGFloat) -> CGFloat {
        guard clearance > 0 else { return 0 }
        let padding = ChatPageAnchorsLayout.transcriptPadding
        let centered = 2 * clearance + ChatPageAnchorsLayout.transcriptMaxWidth - transcriptWidth
        return max(0, min(clearance - padding, centered))
    }
}

/// The task agent's todos (`task todo`), as a bare list floating at the transcript's leading edge,
/// centered on its height, outside its scroll view, so the plan stays in sight while the reader scrolls. Finished
/// todos sit above the rest. It shows at most 12 todos (`TaskTodoWindow`) and counts the rest
/// below them; past that, finished todos drop off the top to reveal the ones waiting at the bottom. An in-progress todo's circle is a
/// spinner, completed todos fade and cancelled ones are crossed out. A task with no todos shows nothing. The button above
/// it folds it into a small "done/total" control, which gives the messages the whole width, and its
/// trailing edge drags its width. It reads the task's todos in its own
/// body, so a todo change redraws the list alone, not the transcript under it.
package struct TaskTodosOverlay: PHView {
    package let task: BoardTask
    package let transcriptSize: CGSize
    @PHAppStorage private var savedWidth: Double
    @PHAppStorage private var isCollapsed: Bool
    @PHState private var resizeStartWidth: CGFloat?
    /// The width while a drag is under way; it is saved only when the drag ends.
    @PHState private var dragWidth: CGFloat?
    /// The width the messages last made room for during a drag (see `chatSidebarReflowWidth`).
    @PHState private var reflowWidth: CGFloat?
    @PHState private var listHeight: CGFloat = 0

    package init(task: BoardTask, inPane: Bool, transcriptSize: CGSize) {
        self.task = task
        self.transcriptSize = transcriptSize
        _savedWidth = PHAppStorage(wrappedValue: Double(TaskTodosLayout.defaultWidth), TaskTodosLayout.widthKey(inPane: inPane), store: WorkspaceSettings.preferencesStore)
        _isCollapsed = PHAppStorage(wrappedValue: false, TaskTodosLayout.collapsedKey(inPane: inPane), store: WorkspaceSettings.preferencesStore)
    }

    private static let buttonHeight: Double = 20
    private static let buttonSpacing: Double = 6
    private static let handleWidth: Double = 10

    package var body: some PHView {
        let todos = task.todos
        if !todos.isEmpty {
            let done = todos.filter(\.status.isDone).count
            let width = TaskTodosLayout.shownWidth(saved: dragWidth ?? CGFloat(savedWidth), transcriptWidth: transcriptSize.width)
            // Only the buttons and the trailing edge take the pointer (and a list too tall for the
            // transcript, which scrolls itself), so the column around them still scrolls the transcript.
            AtomStack(common: AtomCommon(
                fillHeight: true, frameAlign: isCollapsed ? "bottomLeading" : "leading",
                paddingBottom: isCollapsed ? 2 : 0, paddingLeading: Double(TaskTodosLayout.leading)
            )) {
                if isCollapsed {
                    // In the room the transcript leaves below its last message, so it covers no text there.
                    expandButton(done: done, total: todos.count)
                } else {
                    // The spacer under the list balances the button, which keeps the list centered.
                    AtomStack(props: StackProps(axis: "v", spacing: Self.buttonSpacing, align: "leading")) {
                        collapseButton
                        AtomOverlay(props: OverlayProps(align: "trailing", group: false)) {
                            AtomStack(common: AtomCommon(paddingTrailing: Self.handleWidth)) {
                                fittedList(todos, done: done, width: width)
                            }
                        } overlay: {
                            resizeHandle(width: width)
                        }
                        AtomStack(common: AtomCommon(width: 1, height: Self.buttonHeight, passThrough: true)) { PHEmptyView() }
                    }
                }
            }
            .preference(key: TaskTodosClearanceKey.self, value: isCollapsed ? 0 : TaskTodosLayout.clearance(width: reflowWidth ?? width))
            // While the edge moves only the list follows it; the messages, whose every row lays out
            // again, make room when the edge rests or the drag ends.
            .task(id: dragWidth) {
                guard let dragWidth else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                reflowWidth = dragWidth
            }
        }
    }

    private var collapseButton: some PHView {
        AtomButton(
            common: AtomCommon(testID: "conversation-todos-collapse", label: "Hide todos", help: "Hide the todos"),
            action: { isCollapsed = true }
        ) {
            AtomStack(common: AtomCommon(width: Self.buttonHeight, height: Self.buttonHeight)) {
                AtomIcon(props: IconProps(name: PHIcon.chevronLeft.name, size: 11, weight: "semibold", color: "secondary"))
            }
        }
    }

    private func expandButton(done: Int, total: Int) -> some PHView {
        AtomButton(
            common: AtomCommon(testID: "conversation-todos-expand", label: "Show todos, \(done) of \(total) done", value: "\(done)/\(total)", help: "Show the todos"),
            action: { isCollapsed = false }
        ) {
            AtomStack(
                props: StackProps(axis: "h", spacing: 5, fill: "panel", capsule: true, stroke: "secondary", strokeOpacity: 0.3),
                common: AtomCommon(height: 20, paddingX: 9)
            ) {
                AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 9, weight: "bold", color: "secondary"))
                AtomText(props: TextProps(text: "\(done)/\(total)", size: 12, weight: "medium", color: "text", monospacedDigits: true))
                AtomIcon(props: IconProps(name: PHIcon.chevronRight.name, size: 9, weight: "semibold", color: "secondary"))
            }
        }
    }

    private func resizeHandle(width: CGFloat) -> some PHView {
        AtomResizeHandle(
            common: AtomCommon(testID: "conversation-todos-resize-handle", label: "Resize todos", value: "\(Int(width.rounded())) points", width: Self.handleWidth, fillHeight: true),
            onDrag: { translation in
                let start = resizeStartWidth ?? width
                resizeStartWidth = start
                if reflowWidth == nil { reflowWidth = start }
                dragWidth = TaskTodosLayout.shownWidth(saved: start + CGFloat(translation), transcriptWidth: transcriptSize.width)
            },
            onDragEnd: {
                if let dragWidth { savedWidth = Double(dragWidth) }
                resizeStartWidth = nil
                dragWidth = nil
                reflowWidth = nil
            }
        )
    }

    /// The list, in a scroll view of its own once its wrapped titles are taller than the transcript.
    @PHViewBuilder
    private func fittedList(_ todos: [TaskTodo], done: Int, width: CGFloat) -> some PHView {
        let room = max(80, Double(transcriptSize.height) - 2 * (Self.buttonHeight + Self.buttonSpacing + 4))
        let measured = list(todos, done: done, width: width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        if Double(listHeight) > room {
            AtomStack(common: AtomCommon(width: Double(width), height: room)) {
                AtomScroll { measured }
            }
        } else {
            measured
        }
    }

    private func list(_ todos: [TaskTodo], done: Int, width: CGFloat) -> some PHView {
        let window = TaskTodoWindow(todos)
        // Opaque while the edge moves: the messages make room only when it rests.
        return AtomStack(
            props: StackProps(axis: "v", spacing: 16, align: "leading", group: true, fill: "window", fillOpacity: dragWidth == nil ? 0 : 1),
            common: AtomCommon(
                testID: "conversation-todos", label: "Todos, \(done) of \(todos.count) done",
                value: "\(done)/\(todos.count)", width: Double(width), passThrough: true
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
/// or goes, never on each todo; folding the list and resizing it change it too.
package struct TaskTodosClearanceKey: PHPreferenceKey {
    package static let defaultValue: CGFloat = 0
    package static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }

    package init() {}
}
