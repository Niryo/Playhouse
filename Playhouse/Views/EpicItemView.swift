import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// What a Backlog epic shows: its title, how its tasks split between waiting (still in the
/// Backlog), started and done, and whether it is open to show the waiting ones.
package struct EpicItemModel: Equatable {
    package var id: String
    package var title: String
    package var progress: EpicProgress
    package var isExpanded: Bool
    /// The epic's own color from `EpicPalette`, as #RRGGBB, which its tasks' cards share.
    package var color: String
    /// Started tasks' color.
    package static let startedColor = EpicProgress.startedColor
    /// Done tasks' color, and a finished epic's.
    package static let doneColor = EpicProgress.doneColor

    package var countText: String { progress.total == 1 ? "1 task" : "\(progress.total) tasks" }
    package var doneFraction: Double { progress.total == 0 ? 0 : Double(progress.done) / Double(progress.total) }

    package init(id: String, title: String, progress: EpicProgress, isExpanded: Bool, color: String) {
        self.id = id
        self.title = title
        self.progress = progress
        self.isExpanded = isExpanded
        self.color = color
    }
}

/// Which of an epic's task lists a modal shows.
package enum EpicTaskList: String, Equatable {
    case started
    case done

    package var title: String { self == .started ? "In progress" : "Done" }
    package var icon: String { (self == .started ? PHIcon.playFill : PHIcon.checkmarkCircleFill).name }
    package var color: String { self == .started ? EpicItemModel.startedColor : EpicItemModel.doneColor }
}

/// What an epic's controls do. Menu ids: rename, delete.
package struct EpicItemActions {
    package var toggle: () -> Void = {}
    package var showList: (EpicTaskList) -> Void = { _ in }
    package var markDone: () -> Void = {}
    package var menu: (String) -> Void = { _ in }

    package init(toggle: @escaping () -> Void = {}, showList: @escaping (EpicTaskList) -> Void = { _ in }, markDone: @escaping () -> Void = {}, menu: @escaping (String) -> Void = { _ in }) {
        self.toggle = toggle
        self.showList = showList
        self.markDone = markDone
        self.menu = menu
    }
}

/// A Backlog epic, composed only of plugin atoms: a card washed in the epic's color whose header row (chevron,
/// stack icon, title) opens and closes it, with the same right-click menu as any card (rename,
/// delete). Closed, two slivers under it read as a deck of stacked cards. Open, it heads its
/// waiting tasks' ordinary cards (which arrive through `tasks`) with a progress bar and the
/// waiting, in progress and done counts: waiting closes it again, in progress and done list those
/// tasks. Once every task is done the card shows a green check button that marks the epic done.
package struct EpicItemView<Tasks: PHView>: PHView {
    package let model: EpicItemModel
    package var actions = EpicItemActions()
    @PHViewBuilder package var tasks: () -> Tasks

    private var id: String { model.id }
    private var accent: String { model.color }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 0, align: "center", group: true), common: AtomCommon(testID: "epic-\(id)", fillWidth: true)) {
            // A Card gives the epic the same right-click menu as every other card; the panel in
            // front of it draws the epic's own surface.
            AtomCard(props: CardProps(menu: menuItems), common: AtomCommon(testID: "epic-card-\(id)", label: model.title, value: accent, fillWidth: true, padding: 0), onPress: actions.toggle, onMenu: actions.menu) {
                AtomStack(
                    props: StackProps(axis: "v", spacing: 10, align: "leading", fill: accent, fillOpacity: 0.10, cornerRadius: 12, stroke: accent, strokeOpacity: 0.45, strokeWidth: 1),
                    common: AtomCommon(fillWidth: true, padding: 10)
                ) {
                    AtomStack(props: StackProps(axis: "h", spacing: 6, align: "top"), common: AtomCommon(fillWidth: true)) {
                        header
                        if model.progress.isFinished {
                            markDoneButton
                        }
                    }
                    if model.isExpanded {
                        progress
                        AtomStack(props: StackProps(axis: "v", spacing: 8, group: true, lazy: KanbanColumnModel.lazyCards), common: AtomCommon(testID: "epic-tasks-\(id)", fillWidth: true)) {
                            tasks()
                        }
                    }
                }
            }
            if !model.isExpanded {
                deckSliver(inset: 8, opacity: 0.30)
                deckSliver(inset: 16, opacity: 0.18)
            }
        }
    }

    /// The chevron, the stack icon and the title, aligned at the top of one row (the chevron centred
    /// on the icon, the title's first line too); a click opens or closes the epic.
    private var header: some PHView {
        AtomButton(
            props: ButtonProps(style: "plain"),
            common: AtomCommon(
                testID: "epic-toggle-\(id)",
                label: "\(model.title), \(model.countText)",
                value: model.isExpanded ? "Expanded" : "Collapsed",
                help: model.isExpanded ? "Hide the epic's tasks" : "Show the epic's tasks",
                fillWidth: true
            ),
            action: actions.toggle
        ) {
            AtomStack(props: StackProps(axis: "h", spacing: 9, align: "top"), common: AtomCommon(fillWidth: true, paddingX: 4, paddingY: 2)) {
                AtomIcon(props: IconProps(name: (model.isExpanded ? PHIcon.chevronDown : PHIcon.chevronRight).name, size: 10, weight: "bold", color: accent), common: AtomCommon(width: 12, height: 26))
                AtomStack(props: StackProps(fill: accent, fillOpacity: 0.18, cornerRadius: 7), common: AtomCommon(width: 26, height: 26)) {
                    AtomIcon(props: IconProps(name: PHIcon.squareStack3dUpFill.name, size: 12, weight: "semibold", color: accent))
                }
                AtomText(props: TextProps(text: model.title, size: 13, weight: "semibold", color: "text", tracking: 0.35, lineSpacing: 2, wrap: true), common: AtomCommon(testID: "epic-title-\(id)", fillWidth: true, paddingTop: 4))
            }
        }
    }

    /// The card's right-click menu.
    private var menuItems: [CardProps.MenuItem] {
        [
            .init(id: "rename", title: "Rename Epic…", icon: PHIcon.pencil.name, testID: "rename-epic-menu-item-\(id)"),
            .init(id: "delete", title: "Delete Epic…", icon: PHIcon.trash.name, destructive: true, testID: "delete-epic-menu-item-\(id)"),
        ]
    }

    /// The open epic's header: the done share as a bar, over each state's count. A finished epic says so instead.
    private var progress: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 6, align: "leading", group: true), common: AtomCommon(testID: "epic-progress-\(id)", fillWidth: true, paddingX: 4)) {
            AtomMeter(props: MeterProps(fraction: model.doneFraction, color: accent, thickness: 5, trackOpacity: 0.12, minFill: 0), common: AtomCommon(fillWidth: true))
            if model.progress.isFinished {
                AtomStack(props: StackProps(axis: "h", spacing: 10, align: "center")) {
                    AtomStack(props: StackProps(axis: "h", spacing: 5, align: "center")) {
                        AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 9, weight: "bold", color: EpicItemModel.doneColor))
                        AtomText(props: TextProps(text: "All \(model.progress.total) tasks done", size: 10.5, weight: "semibold", design: "rounded", color: EpicItemModel.doneColor, lineLimit: 1), common: AtomCommon(testID: "epic-finished-\(id)", fixedSize: true))
                    }
                    countButton(model.progress.done, "done", color: EpicItemModel.doneColor, testID: "epic-done-\(id)", help: "List the epic's done tasks") { actions.showList(.done) }
                }
            } else {
                AtomStack(props: StackProps(axis: "h", spacing: 12, align: "center")) {
                    countButton(model.progress.waiting, "waiting", color: accent, testID: "epic-waiting-\(id)",
                                help: model.isExpanded ? "Hide the epic's waiting tasks" : "Show the epic's waiting tasks", action: actions.toggle)
                    countButton(model.progress.started, "in progress", color: EpicItemModel.startedColor, testID: "epic-started-\(id)", help: "List the epic's tasks in progress") { actions.showList(.started) }
                    countButton(model.progress.done, "done", color: EpicItemModel.doneColor, testID: "epic-done-\(id)", help: "List the epic's done tasks") { actions.showList(.done) }
                }
            }
        }
    }

    /// One state's dot and count; a click opens what it counts. With nothing to show it is dimmed.
    private func countButton(_ count: Int, _ label: String, color: String, testID: String, help: String, action: @escaping () -> Void) -> some PHView {
        AtomButton(
            props: ButtonProps(style: "plain", disabled: count == 0),
            common: AtomCommon(testID: testID, label: "\(count) \(label)", help: help, fixedSize: true),
            action: action
        ) {
            AtomStack(props: StackProps(axis: "h", spacing: 4, align: "center")) {
                AtomStack(props: StackProps(fill: color, capsule: true), common: AtomCommon(width: 6, height: 6)) {}
                AtomText(props: TextProps(text: "\(count) \(label)", size: 10.5, weight: "medium", design: "rounded", color: "secondary", lineLimit: 1), common: AtomCommon(fixedSize: true))
            }
        }
    }

    /// The green check a finished epic shows; it marks the epic done.
    private var markDoneButton: some PHView {
        AtomButton(
            props: ButtonProps(style: "plain"),
            common: AtomCommon(testID: "epic-mark-done-\(id)", label: "Mark epic done", help: "All tasks are done. Mark this epic done"),
            action: actions.markDone
        ) {
            AtomStack(props: StackProps(fill: EpicItemModel.doneColor, capsule: true, shadow: 4, shadowOpacity: 0.25, shadowY: 1), common: AtomCommon(width: 28, height: 28)) {
                AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 12, weight: "bold", color: "white"))
            }
        }
    }

    /// A card edge peeking out under the closed epic.
    private func deckSliver(inset: Double, opacity: Double) -> some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 0), common: AtomCommon(fillWidth: true, paddingX: inset)) {
            AtomStack(
                props: StackProps(fill: accent, fillOpacity: opacity * 0.5, cornerRadius: 4, stroke: accent, strokeOpacity: opacity),
                common: AtomCommon(height: 5, fillWidth: true)
            ) {}
        }
    }

    package init(model: EpicItemModel, actions: EpicItemActions = EpicItemActions(), @PHViewBuilder tasks: @escaping () -> Tasks) {
        self.model = model
        self.actions = actions
        self.tasks = tasks
    }
}

/// The modal list of an epic's started or done tasks: their titles, each opening its task.
package struct EpicTaskListSheet: PHView {
    package struct Row: Equatable {
        package var id: UUID
        package var title: String

        package init(id: UUID, title: String) {
            self.id = id
            self.title = title
        }
    }

    package let epicTitle: String
    package let epicColor: String
    package let list: EpicTaskList
    package let rows: [Row]
    package let onOpen: (UUID) -> Void
    package let onClose: () -> Void

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 16, align: "leading", group: true), common: AtomCommon(testID: "epic-list-\(list.rawValue)", width: 380)) {
            AtomStack(props: StackProps(axis: "h", spacing: 12, align: "center"), common: AtomCommon(fillWidth: true)) {
                AtomStack(props: StackProps(fill: list.color, fillOpacity: 0.15, cornerRadius: 10), common: AtomCommon(width: 36, height: 36)) {
                    AtomIcon(props: IconProps(name: list.icon, size: 15, weight: "semibold", color: list.color))
                }
                AtomStack(props: StackProps(axis: "v", spacing: 3, align: "leading"), common: AtomCommon(fillWidth: true)) {
                    AtomText(props: TextProps(text: list.title, size: 17, weight: "semibold", design: "rounded"), common: AtomCommon(testID: "epic-list-title"))
                    AtomStack(props: StackProps(axis: "h", spacing: 5, align: "center")) {
                        AtomIcon(props: IconProps(name: PHIcon.squareStack3dUpFill.name, size: 9, color: epicColor))
                        AtomText(props: TextProps(text: "\(epicTitle) · \(rows.count == 1 ? "1 task" : "\(rows.count) tasks")", size: 11.5, color: "secondary", lineLimit: 1))
                    }
                }
                AtomButton(props: ButtonProps(emphasis: 5, shortcut: "cancel"), common: AtomCommon(testID: "epic-list-close", label: "Close", help: "Close"), action: onClose) {
                    AtomIcon(props: IconProps(name: PHIcon.xmark.name, size: 11, weight: "semibold", color: "secondary"), common: AtomCommon(width: 22, height: 22))
                }
            }
            AtomScroll(props: ScrollProps(spacing: 6, maxHeight: 340), common: AtomCommon(fillWidth: true)) {
                PHForEach(rows, id: \.id) { row in
                    AtomButton(
                        props: ButtonProps(style: "plain"),
                        common: AtomCommon(testID: "epic-list-row-\(row.id.uuidString)", label: row.title, help: "Open this task", fillWidth: true),
                        action: { onOpen(row.id) }
                    ) {
                        AtomStack(
                            props: StackProps(axis: "h", spacing: 10, align: "center", fill: "panel", cornerRadius: 9, stroke: "gray", strokeOpacity: 0.18),
                            common: AtomCommon(fillWidth: true, paddingX: 12, paddingY: 10)
                        ) {
                            AtomStack(props: StackProps(fill: list.color, capsule: true), common: AtomCommon(width: 7, height: 7)) {}
                            AtomText(props: TextProps(text: row.title, size: 13, weight: "medium", color: "text", wrap: true), common: AtomCommon(fillWidth: true))
                        }
                    }
                }
            }
        }
    }

    package init(epicTitle: String, epicColor: String, list: EpicTaskList, rows: [Row], onOpen: @escaping (UUID) -> Void, onClose: @escaping () -> Void) {
        self.epicTitle = epicTitle
        self.epicColor = epicColor
        self.list = list
        self.rows = rows
        self.onOpen = onOpen
        self.onClose = onClose
    }
}

/// Add to Epic: puts a task into one of the Backlog's epics, into a new one, or out of its own.
package struct EpicPickerSheet: PHView {
    package struct Choice: Equatable {
        package var id: UUID
        package var title: String
        package var taskCount: Int
        package var color: String

        package init(id: UUID, title: String, taskCount: Int, color: String) {
            self.id = id
            self.title = title
            self.taskCount = taskCount
            self.color = color
        }
    }

    package let taskTitle: String
    package let currentEpicID: UUID?
    package let epics: [Choice]
    package let onChoose: (UUID) -> Void
    package let onCreate: (String) -> Void
    package let onRemove: () -> Void
    package let onCancel: () -> Void
    @PHState private var newTitle = ""

    private var normalizedNewTitle: String { newTitle.trimmingCharacters(in: .whitespacesAndNewlines) }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 14, align: "leading", group: true), common: AtomCommon(testID: "epic-picker", width: 380)) {
            AtomModalHeader(title: "Add to Epic", subtitle: taskTitle, icon: PHIcon.squareStack3dUpFill.name, idPrefix: "epic-picker", onClose: onCancel)
            if epics.isEmpty {
                AtomText(props: TextProps(text: "There are no epics yet. Name one to create it with this task.", size: 12, color: "secondary", wrap: true))
            } else {
                AtomScroll(props: ScrollProps(spacing: 6, maxHeight: 260), common: AtomCommon(fillWidth: true)) {
                    PHForEach(epics, id: \.id) { epic in
                        AtomButton(
                            props: ButtonProps(style: "plain", disabled: epic.id == currentEpicID),
                            common: AtomCommon(testID: "epic-picker-choice-\(epic.id.uuidString)", label: epic.title, value: epic.id == currentEpicID ? "Current" : nil,
                                               help: epic.id == currentEpicID ? "The task is in this epic" : "Move the task into this epic", fillWidth: true),
                            action: { onChoose(epic.id) }
                        ) {
                            AtomStack(
                                props: StackProps(axis: "h", spacing: 10, align: "center", fill: epic.color, fillOpacity: 0.08, cornerRadius: 9, stroke: epic.color, strokeOpacity: 0.3),
                                common: AtomCommon(fillWidth: true, paddingX: 12, paddingY: 9)
                            ) {
                                AtomIcon(props: IconProps(name: PHIcon.squareStack3dUpFill.name, size: 11, weight: "semibold", color: epic.color))
                                AtomText(props: TextProps(text: epic.title, size: 13, weight: "medium", color: "text", lineLimit: 1), common: AtomCommon(fillWidth: true))
                                if epic.id == currentEpicID {
                                    AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 10, weight: "bold", color: epic.color))
                                } else {
                                    AtomText(props: TextProps(text: epic.taskCount == 1 ? "1 task" : "\(epic.taskCount) tasks", size: 11, color: "secondary", lineLimit: 1), common: AtomCommon(fixedSize: true))
                                }
                            }
                        }
                    }
                }
            }
            AtomStack(props: StackProps(axis: "h", spacing: 8, align: "center"), common: AtomCommon(fillWidth: true)) {
                AtomTextField(
                    props: TextFieldProps(text: newTitle, placeholder: "New epic title"),
                    common: AtomCommon(testID: "epic-picker-new-title", fillWidth: true),
                    onChange: { newTitle = $0 }
                )
                AtomButton(
                    props: ButtonProps(style: "prominent", disabled: normalizedNewTitle.isEmpty),
                    common: AtomCommon(testID: "epic-picker-create", help: "Create an epic with this task in it"),
                    action: { onCreate(normalizedNewTitle) }
                ) {
                    AtomText(props: TextProps(text: "Create"))
                }
            }
            if currentEpicID != nil {
                AtomButton(
                    props: ButtonProps(style: "automatic", destructive: true),
                    common: AtomCommon(testID: "epic-picker-remove", help: "Take the task out of its epic"),
                    action: onRemove
                ) {
                    AtomText(props: TextProps(text: "Remove from Epic"))
                }
            }
        }
    }

    package init(taskTitle: String, currentEpicID: UUID?, epics: [Choice], onChoose: @escaping (UUID) -> Void, onCreate: @escaping (String) -> Void, onRemove: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.taskTitle = taskTitle
        self.currentEpicID = currentEpicID
        self.epics = epics
        self.onChoose = onChoose
        self.onCreate = onCreate
        self.onRemove = onRemove
        self.onCancel = onCancel
    }
}
