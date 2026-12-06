import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// A tag on a card's top row: a capsule tinted in `color` with an icon and a name. The epic's tag
/// and each label's are this tag, with the epic's stack or the label's tag icon, so the two look
/// alike and read apart by their icon.
package struct TaskTag: PHView {
    package let icon: PHIcon
    package let iconSize: Double
    package let name: String
    package let color: String
    package let testID: String
    package let accessibilityLabel: String

    package var body: some PHView {
        AtomStack(
            props: StackProps(axis: "h", spacing: 5, align: "center", fill: color, fillOpacity: 0.16, capsule: true, stroke: color, strokeOpacity: 0.35, summary: true),
            common: AtomCommon(testID: testID, label: accessibilityLabel, value: color, paddingX: 8, paddingY: 3, passThrough: true)
        ) {
            AtomIcon(props: IconProps(name: icon.name, size: iconSize, weight: "semibold", color: color))
            AtomText(props: TextProps(text: name, size: 10, weight: "semibold", color: color, lineLimit: 1))
        }
    }

    /// An epic's tag.
    package init(epic: TaskItemModel.EpicTag, testID: String) {
        self.init(icon: .squareStack3dUpFill, iconSize: 9, name: epic.title, color: epic.color, testID: testID, accessibilityLabel: "Epic: \(epic.title)")
    }

    /// A label's tag.
    package init(label: TaskItemModel.LabelTag, testID: String) {
        self.init(icon: .tagFill, iconSize: 8, name: label.name, color: label.color, testID: testID, accessibilityLabel: "Label: \(label.name)")
    }

    private init(icon: PHIcon, iconSize: Double, name: String, color: String, testID: String, accessibilityLabel: String) {
        self.icon = icon
        self.iconSize = iconSize
        self.name = name
        self.color = color
        self.testID = testID
        self.accessibilityLabel = accessibilityLabel
    }
}

/// Labels…: every board label, each a toggle that puts it on the task or takes it off, and a field
/// that creates a new label on the task. It stays open, so several labels can be changed in a row.
package struct TaskLabelsSheet: PHView {
    package struct Choice: Equatable {
        package var id: UUID
        package var name: String
        package var color: String
        package var taskCount: Int
        /// The task has this label.
        package var isOn: Bool

        var taskCountText: String { taskCount == 1 ? "1 task" : "\(taskCount) tasks" }

        package init(id: UUID, name: String, color: String, taskCount: Int, isOn: Bool) {
            self.id = id
            self.name = name
            self.color = color
            self.taskCount = taskCount
            self.isOn = isOn
        }
    }

    package let taskTitle: String
    package let labels: [Choice]
    package let onToggle: (Choice) -> Void
    package let onCreate: (String) -> Void
    package let onClose: () -> Void
    @PHState private var newName = ""

    private var normalizedNewName: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canCreate: Bool {
        !normalizedNewName.isEmpty && normalizedNewName.count <= BoardTaskManager.maximumLabelNameLength
            && !labels.contains { $0.name.caseInsensitiveCompare(normalizedNewName) == .orderedSame }
    }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 14, align: "leading", group: true), common: AtomCommon(testID: "task-labels", width: 380)) {
            AtomModalHeader(title: "Labels", subtitle: taskTitle, icon: PHIcon.tagFill.name, idPrefix: "task-labels", onClose: onClose)
            if labels.isEmpty {
                AtomText(props: TextProps(text: "There are no labels yet. Name one to create it on this task.", size: 12, color: "secondary", wrap: true), common: AtomCommon(testID: "task-labels-empty"))
            } else {
                AtomScroll(props: ScrollProps(spacing: 6, maxHeight: 260), common: AtomCommon(fillWidth: true)) {
                    PHForEach(labels, id: \.id) { label in
                        AtomButton(
                            props: ButtonProps(style: "plain"),
                            common: AtomCommon(testID: "task-labels-choice-\(label.id.uuidString)", label: label.name, value: "\(label.isOn ? "On" : "Off"), \(label.taskCountText)",
                                               help: label.isOn ? "Take this label off the task" : "Put this label on the task", fillWidth: true),
                            action: { onToggle(label) }
                        ) {
                            AtomStack(
                                props: StackProps(axis: "h", spacing: 10, align: "center", fill: label.color, fillOpacity: label.isOn ? 0.16 : 0.06, cornerRadius: 9, stroke: label.color, strokeOpacity: label.isOn ? 0.5 : 0.25),
                                common: AtomCommon(fillWidth: true, paddingX: 12, paddingY: 9)
                            ) {
                                AtomIcon(props: IconProps(name: PHIcon.tagFill.name, size: 11, weight: "semibold", color: label.color))
                                AtomText(props: TextProps(text: label.name, size: 13, weight: "medium", color: "text", lineLimit: 1), common: AtomCommon(fillWidth: true))
                                AtomText(props: TextProps(text: label.taskCountText, size: 11, color: "secondary", lineLimit: 1), common: AtomCommon(fixedSize: true))
                                // A fixed slot, so rows keep their width whether or not the task has the label.
                                AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 10, weight: "bold", color: label.isOn ? label.color : "clear"), common: AtomCommon(width: 12))
                            }
                        }
                    }
                }
            }
            AtomStack(props: StackProps(axis: "h", spacing: 8, align: "center"), common: AtomCommon(fillWidth: true)) {
                AtomTextField(
                    props: TextFieldProps(text: newName, placeholder: "New label"),
                    common: AtomCommon(testID: "task-labels-new-label", fillWidth: true),
                    onChange: { newName = $0 },
                    onSubmit: create
                )
                AtomButton(
                    props: ButtonProps(style: "prominent", disabled: !canCreate),
                    common: AtomCommon(testID: "task-labels-create", help: "Create a label with this task on it"),
                    action: create
                ) {
                    AtomText(props: TextProps(text: "Create"))
                }
            }
        }
    }

    private func create() {
        guard canCreate else { return }
        onCreate(normalizedNewName)
        newName = ""
    }

    package init(taskTitle: String, labels: [Choice], onToggle: @escaping (Choice) -> Void, onCreate: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.taskTitle = taskTitle
        self.labels = labels
        self.onToggle = onToggle
        self.onCreate = onCreate
        self.onClose = onClose
    }
}

/// The board's labels: the board's side of `BoardTaskManager`'s label operations.
extension KanbanBoardView {
    /// Every board label's tag, by label: the name and color its tasks' cards show.
    package var labelTags: [UUID: TaskItemModel.LabelTag] {
        Dictionary(uniqueKeysWithValues: labelsQuery.results(in: modelContext).map { ($0.id, TaskItemModel.LabelTag(name: $0.name, color: $0.color)) })
    }

    /// Labels…: every board label by name, those on the task checked, changed in the board's own
    /// store as each is toggled or created.
    package func taskLabelsSheet(_ task: BoardTask) -> some PHView {
        var counts: [UUID: Int] = [:]
        for tagged in labeledTasksQuery.results(in: modelContext) where !tagged.isRecurringScheduleTemplate && !deletingTaskIDs.contains(tagged.id) {
            for id in tagged.labelIDs { counts[id, default: 0] += 1 }
        }
        let current = Set(task.labelIDs)
        let choices = labelsQuery.results(in: modelContext)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { TaskLabelsSheet.Choice(id: $0.id, name: $0.name, color: $0.color, taskCount: counts[$0.id] ?? 0, isOn: current.contains($0.id)) }
        return TaskLabelsSheet(
            taskTitle: task.title,
            labels: choices,
            onToggle: { choice in
                runLabelOperation { manager in
                    choice.isOn
                        ? try await manager.removeTasks([task.id], fromLabel: choice.id)
                        : try await manager.addTasks([task.id], toLabel: choice.id)
                }
            },
            onCreate: { name in runLabelOperation { try await $0.createLabel(name: name, taskIDs: [task.id]) } },
            onClose: { taskEditingLabels = nil }
        )
    }

    private func runLabelOperation(_ operation: @escaping @MainActor (BoardTaskManager) async throws -> BoardLabelRecord) {
        Task { @MainActor in
            do {
                _ = try await operation(BoardTaskManager(modelContext: modelContext))
            } catch {
                presentSaveError(error.localizedDescription)
            }
        }
    }
}
