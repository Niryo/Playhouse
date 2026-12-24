import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct TopLeadingScrollAlignment: PHViewModifier {
    package func body(content: Content) -> some PHView {
        if #available(macOS 15.0, *) {
            content.defaultScrollAnchor(.topLeading, for: .alignment)
        } else {
            content
        }
    }

    package init() {}
}

package struct DoneDropDrawer: PHView {
    package let isOpen: Bool
    @PHBinding package var isActive: Bool
    package let onDrop: (UUID) -> Void

    private static let tabWidth: CGFloat = 44
    private static let tabHeight: CGFloat = 168
    private static let gap: CGFloat = 10
    private static let trailingMargin: CGFloat = 10
    /// How much of the tab's leading edge stays visible while no drag is in progress.
    private static let peekWidth: CGFloat = 5
    /// The full width the drawer occupies at the board's trailing edge.
    package static let gutterWidth = gap + tabWidth + trailingMargin

    package var body: some PHView {
        // The gutter keeps its width so the board never reflows; only the tab slides, from
        // a sliver peeking at the window edge to fully open while a card is dragged.
        AtomStack(
            props: StackProps(clip: true),
            common: AtomCommon(fillHeight: true, paddingLeading: Double(Self.gap), paddingTrailing: Double(Self.trailingMargin))
        ) {
            tab
                .offset(x: isOpen ? 0 : Self.tabWidth + Self.trailingMargin - Self.peekWidth)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: isOpen)
        .animation(.easeOut(duration: 0.14), value: isActive)
    }

    private var tab: some PHView {
        let accent = AtomColor.hex(TaskStatus.done.accent)
        let foreground = isActive ? "white" : accent
        return AtomStack(
            props: StackProps(
                axis: "v", spacing: 7, fill: accent, fillOpacity: isActive ? 1 : (isOpen ? 0.12 : 0.45),
                cornerRadius: 14, stroke: accent, strokeOpacity: isActive ? 0 : 0.45, hitSurface: true
            ),
            common: AtomCommon(width: Double(Self.tabWidth), height: Double(Self.tabHeight), scale: isActive ? 1.06 : 1)
        ) {
            AtomIcon(
                props: IconProps(name: PHIcon.checkmark.name, size: 14, weight: "bold", color: foreground),
                common: AtomCommon(opacity: isOpen ? 1 : 0)
            )
            AtomText(
                props: TextProps(text: "Done", size: 10, weight: "semibold", design: "rounded", color: foreground),
                common: AtomCommon(opacity: isOpen ? 1 : 0)
            )
        }
        .onDrop(of: [.plainText], delegate: DoneDrawerDropDelegate(isOpen: isOpen, isActive: $isActive, onDrop: onDrop))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("task-done-drop-target")
        .accessibilityLabel("Move task to Done")
        .accessibilityValue(isOpen ? "Open" : "Resting")
        .accessibilityHint("Drop a reviewed task here to move it to Done.")
    }

    package init(isOpen: Bool, isActive: PHBinding<Bool>, onDrop: @escaping (UUID) -> Void) {
        self.isOpen = isOpen
        _isActive = isActive
        self.onDrop = onDrop
    }
}

/// The resting sliver stays on screen during drags it doesn't open for (such as a
/// Waiting Response card heading to Review), so it must neither light up nor accept them.
private struct DoneDrawerDropDelegate: PHDropDelegate {
    let isOpen: Bool
    @PHBinding var isActive: Bool
    let onDrop: (UUID) -> Void

    func validateDrop(info: PHDropInfo) -> Bool {
        isOpen && info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: PHDropInfo) {
        isActive = isOpen
    }

    func dropExited(info: PHDropInfo) {
        isActive = false
    }

    func performDrop(info: PHDropInfo) -> Bool {
        isActive = false
        guard isOpen, let provider = info.itemProviders(for: [.plainText]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { value, _ in
            guard let value = value as? String, let id = UUID(uuidString: value) else { return }
            DispatchQueue.main.async {
                PHControlDiagnostic(control: "board.done.drop", taskID: id).activate(source: "drag_drop") { onDrop(id) }
            }
        }
        return true
    }
}

/// An epic as the Backlog shows it: its waiting tasks (those the board search matches) and how
/// all its tasks split between waiting, started and done.
package struct BacklogEpic: Identifiable {
    package let epic: BoardEpic
    package let waiting: [BoardTask]
    package let progress: EpicProgress

    package var id: UUID { epic.id }

    package init(epic: BoardEpic, waiting: [BoardTask], progress: EpicProgress) {
        self.epic = epic
        self.waiting = waiting
        self.progress = progress
    }
}

/// What the Backlog's epics, and the Add to Epic item on every card, do on the board.
package struct EpicBoardActions {
    package var toggle: (BoardEpic) -> Void = { _ in }
    package var showList: (BoardEpic, EpicTaskList) -> Void = { _, _ in }
    package var markDone: (BoardEpic) -> Void = { _ in }
    package var rename: (BoardEpic) -> Void = { _ in }
    package var delete: (BoardEpic) -> Void = { _ in }
    package var moveTask: (BoardTask) -> Void = { _ in }

    package init(
        toggle: @escaping (BoardEpic) -> Void = { _ in }, showList: @escaping (BoardEpic, EpicTaskList) -> Void = { _, _ in },
        markDone: @escaping (BoardEpic) -> Void = { _ in }, rename: @escaping (BoardEpic) -> Void = { _ in },
        delete: @escaping (BoardEpic) -> Void = { _ in }, moveTask: @escaping (BoardTask) -> Void = { _ in }
    ) {
        self.toggle = toggle
        self.showList = showList
        self.markDone = markDone
        self.rename = rename
        self.delete = delete
        self.moveTask = moveTask
    }
}

package struct KanbanColumnView: PHView {
    package let status: TaskStatus
    package let tasks: [BoardTask]
    /// The Backlog's epics, shown above its other tasks.
    package var epics: [BacklogEpic] = []
    /// Every epic's name and color, by epic, for its tasks' cards.
    package var epicTags: [UUID: TaskItemModel.EpicTag] = [:]
    /// Every board label's name and color, by label, for the cards of the tasks it tags.
    package var labelTags: [UUID: TaskItemModel.LabelTag] = [:]
    package var epicActions = EpicBoardActions()
    package let onMoveTask: (UUID, TaskStatus) -> Void
    /// A Backlog card's Send button: starts the task with its saved description.
    package var onStartTask: (BoardTask) -> Void = { _ in }
    /// What the cards' plugins (`PluginPlacement.taskItem`) can do on the board.
    package let pluginActions: PluginUIActions
    /// Presents a card plugin's modal, sidebar or page for its task.
    package let onOpenPlugin: (PluginRecord, BoardTask) -> Void
    /// Add Plugin mode's "Add here" placeholder on a card was pressed.
    package let onAddPlugin: (PluginPlacement) -> Void
    package let onAddTask: () -> Void
    package let onOpenTask: (BoardTask) -> Void
    package let onRenameTask: (BoardTask) -> Void
    package let onDeleteTask: (BoardTask) -> Void
    package let onShowTaskTokenStats: (BoardTask) -> Void
    /// The card's Labels item was chosen.
    package var onEditTaskLabels: (BoardTask) -> Void = { _ in }
    @PHBinding package var draggedTaskID: UUID?
    /// True while a card this column can receive is being dragged.
    package let acceptsDraggedTask: Bool
    package let minHeight: CGFloat
    @PHState private var isDropTargeted = false

    package var body: some PHView {
        dropTarget
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("column-\(status.accessibilityKey)")
    }

    private var columnContent: some PHView {
        let model = KanbanColumnModel(
            status: status,
            taskCount: tasks.count + epics.reduce(0) { $0 + $1.waiting.count },
            hasEpics: !epics.isEmpty
        )
        return AtomOverlay(props: OverlayProps(group: false)) {
            KanbanColumnSection(
                model: model,
                minHeight: Double(minHeight),
                onAdd: onAddTask
            ) {
                PHForEach(epics) { item in
                    epicView(item)
                }
                if !tasks.isEmpty {
                    AtomStack(props: StackProps(spacing: KanbanColumnModel.cardSpacing, align: "leading", lazy: KanbanColumnModel.lazyCards)) {
                        PHForEach(tasks) { task in
                            draggableTaskCard(task)
                        }
                    }
                }
            }
        } overlay: {
            if acceptsDraggedTask {
                let accent = AtomColor.hex(status.accent)
                AtomStack(
                    props: StackProps(
                        fill: accent, fillOpacity: isDropTargeted ? 0.16 : 0.06, cornerRadius: 16,
                        stroke: accent, strokeOpacity: isDropTargeted ? 0.9 : 0.45,
                        strokeWidth: isDropTargeted ? 2 : 1.5, dash: isDropTargeted ? [] : [6, 4]
                    ),
                    common: AtomCommon(testID: "task-\(status.accessibilityKey)-drop-target",
                                       fillWidth: true, fillHeight: true, passThrough: true)
                ) {}
            }
        }
    }

    @PHViewBuilder
    private var dropTarget: some PHView {
        if status == .review {
            // Waiting Response and Blocked cards drop here; the board ignores any other source.
            columnContent
                .onDrop(of: [.plainText], isTargeted: $isDropTargeted) { providers in
                    guard acceptsDraggedTask, let provider = providers.first else { return false }
                    // End the drag now, so the card turning Review can't briefly open the Done drawer.
                    draggedTaskID = nil
                    _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                        guard let value = value as? String, let id = UUID(uuidString: value) else { return }
                        DispatchQueue.main.async {
                            PHControlDiagnostic(control: "board.column.drop", taskID: id,
                                                state: ["destination": status.rawValue]).activate(source: "drag_drop") {
                                onMoveTask(id, status)
                            }
                        }
                    }
                    return true
                }
        } else if status != .done {
            columnContent
        } else if #available(macOS 26.0, *) {
            PHMoveDropDestination { taskID in
                PHControlDiagnostic(control: "board.column.drop", taskID: taskID,
                                    state: ["destination": status.rawValue]).activate(source: "drag_drop") {
                    onMoveTask(taskID, status)
                }
            } content: {
                columnContent
            }
        } else {
            columnContent
                .onDrop(of: [.plainText], delegate: KanbanTaskDropDelegate(
                    status: status,
                    draggedTaskID: $draggedTaskID,
                    onMoveTask: onMoveTask
                ))
        }
    }

    private func epicView(_ item: BacklogEpic) -> some PHView {
        let epic = item.epic
        return EpicItemView(
            model: EpicItemModel(id: epic.id.uuidString, title: epic.title, progress: item.progress, isExpanded: epic.isExpanded, color: epic.color),
            actions: EpicItemActions(
                toggle: { epicActions.toggle(epic) },
                showList: { epicActions.showList(epic, $0) },
                markDone: { epicActions.markDone(epic) },
                menu: { id in
                    switch id {
                    case "rename": epicActions.rename(epic)
                    case "delete": epicActions.delete(epic)
                    default: break
                    }
                }
            )
        ) {
            PHForEach(item.waiting) { task in
                draggableTaskCard(task, insideEpic: true)
            }
        }
    }

    /// A task card; one in an epic carries the epic's tag, except inside the epic itself.
    ///
    /// The column's body runs again for every change on the board (another card's move, a
    /// store save, the board shown again behind a closed task); the card is rebuilt only when its
    /// own inputs changed (see "Layout reuse" in docs/linux-ui-porting.md), so a board of many
    /// cards updates only the ones that did. The task's properties are observed by the card
    /// itself; its actions read the board's live state when they run.
    ///
    /// The drag stays outside that reuse: a drag source that isn't updated hands the next drag
    /// the item it gave the last one without asking again, so a second drag of an unchanged card
    /// would neither mark it dragged (which opens the Done drawer) nor carry a fresh item.
    @PHViewBuilder
    private func draggableTaskCard(_ task: BoardTask, insideEpic: Bool = false) -> some PHView {
        let epicTag = insideEpic ? nil : task.epicID.flatMap { epicTags[$0] }
        let labels = task.labelIDs.compactMap { labelTags[$0] }
        let inputs = TaskCardInputs(task: ObjectIdentifier(task), epicTag: epicTag, labelTags: labels,
                                    status: task.status, offersBacklogStart: task.offersBacklogStart)
        let card = PHSkippedWhileUnchanged(key: inputs) {
            taskCard(task, epicTag: epicTag, labelTags: labels)
        }
        if TaskStatus.manualDoneSources.contains(task.status) {
            card.onDrag {
                PHControlDiagnostic(control: "board.card.drag", taskID: task.id,
                                    state: ["status": task.status.rawValue]).activate(source: "drag_drop") {
                    draggedTaskID = task.id
                    return NSItemProvider(object: task.id.uuidString as NSString)
                }
            }
        } else {
            card
        }
    }

    private func taskCard(_ task: BoardTask, epicTag: TaskItemModel.EpicTag?, labelTags: [TaskItemModel.LabelTag]) -> TaskCardView {
        TaskCardView(
            task: task,
            epicTag: epicTag,
            labelTags: labelTags,
            onOpen: { onOpenTask(task) },
            onRename: { onRenameTask(task) },
            onDelete: { onDeleteTask(task) },
            onShowTokenStats: { onShowTaskTokenStats(task) },
            onStart: task.offersBacklogStart ? { onStartTask(task) } : nil,
            pluginActions: pluginActions,
            onOpenPlugin: { onOpenPlugin($0, task) },
            onAddPlugin: onAddPlugin,
            onMoveToDone: TaskStatus.manualDoneSources.contains(task.status) ? { onMoveTask(task.id, .done) } : nil,
            onMoveToReview: TaskStatus.manualReviewSources.contains(task.status) ? { onMoveTask(task.id, .review) } : nil,
            onMoveToEpic: { epicActions.moveTask(task) },
            onEditLabels: { onEditTaskLabels(task) }
        )
    }

    package init(status: TaskStatus, tasks: [BoardTask], epics: [BacklogEpic] = [], epicTags: [UUID: TaskItemModel.EpicTag] = [:], labelTags: [UUID: TaskItemModel.LabelTag] = [:], epicActions: EpicBoardActions = EpicBoardActions(), onMoveTask: @escaping (UUID, TaskStatus) -> Void, onStartTask: @escaping (BoardTask) -> Void = { _ in }, pluginActions: PluginUIActions, onOpenPlugin: @escaping (PluginRecord, BoardTask) -> Void, onAddPlugin: @escaping (PluginPlacement) -> Void, onAddTask: @escaping () -> Void, onOpenTask: @escaping (BoardTask) -> Void, onRenameTask: @escaping (BoardTask) -> Void, onDeleteTask: @escaping (BoardTask) -> Void, onShowTaskTokenStats: @escaping (BoardTask) -> Void, onEditTaskLabels: @escaping (BoardTask) -> Void = { _ in }, draggedTaskID: PHBinding<UUID?>, acceptsDraggedTask: Bool, minHeight: CGFloat) {
        self.status = status
        self.tasks = tasks
        self.epics = epics
        self.epicTags = epicTags
        self.labelTags = labelTags
        self.epicActions = epicActions
        self.onMoveTask = onMoveTask
        self.onStartTask = onStartTask
        self.pluginActions = pluginActions
        self.onOpenPlugin = onOpenPlugin
        self.onAddPlugin = onAddPlugin
        self.onAddTask = onAddTask
        self.onOpenTask = onOpenTask
        self.onRenameTask = onRenameTask
        self.onDeleteTask = onDeleteTask
        self.onShowTaskTokenStats = onShowTaskTokenStats
        self.onEditTaskLabels = onEditTaskLabels
        _draggedTaskID = draggedTaskID
        self.acceptsDraggedTask = acceptsDraggedTask
        self.minHeight = minHeight
    }
}

/// What a card takes from its column besides the task's own observed properties and the
/// board's states: its reuse key.
private struct TaskCardInputs: Equatable {
    let task: ObjectIdentifier
    let epicTag: TaskItemModel.EpicTag?
    let labelTags: [TaskItemModel.LabelTag]
    /// Which actions the card offers (Start, Move to Done or Review) follow these.
    let status: TaskStatus
    let offersBacklogStart: Bool
}

private struct KanbanTaskDropDelegate: PHDropDelegate {
    let status: TaskStatus
    @PHBinding var draggedTaskID: UUID?
    let onMoveTask: (UUID, TaskStatus) -> Void

    func validateDrop(info: PHDropInfo) -> Bool {
        true
    }

    func dropUpdated(info: PHDropInfo) -> PHDropProposal? {
        PHDropProposal(operation: .move)
    }

    func performDrop(info: PHDropInfo) -> Bool {
        guard let id = draggedTaskID else { return false }
        PHControlDiagnostic(control: "board.column.drop", taskID: id,
                            state: ["destination": status.rawValue]).activate(source: "drag_drop") {
            onMoveTask(id, status)
            draggedTaskID = nil
        }
        return true
    }
}

/// A board card: the task's display model, rendered by the atom-built
/// `TaskItemView`, wired to the board's actions.
private struct TaskCardView: PHView {
    @PHAppStorage(WorkspaceSettings.tokenUsageColorMaxKey, store: WorkspaceSettings.preferencesStore)
    private var tokenUsageColorMax = WorkspaceSettings.defaultTokenUsageColorMax
    @PHAppStorage(WorkspaceSettings.cpuUsageColorMaxKey, store: WorkspaceSettings.preferencesStore)
    private var cpuUsageColorMax = WorkspaceSettings.defaultCPUUsageColorMax
    @PHEnvironment(TaskCPUUsageModel.self) private var cpuUsageModel
    @PHEnvironment(PluginRegistry.self) private var registry
    @PHAppStorage(WorkspaceSettings.pluginAddModeKey, store: WorkspaceSettings.preferencesStore) private var isAddModeOn = false
    let task: BoardTask
    let epicTag: TaskItemModel.EpicTag?
    let labelTags: [TaskItemModel.LabelTag]
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onShowTokenStats: () -> Void
    /// Set on a Backlog card whose task hasn't started.
    let onStart: (() -> Void)?
    let pluginActions: PluginUIActions
    let onOpenPlugin: (PluginRecord) -> Void
    let onAddPlugin: (PluginPlacement) -> Void
    let onMoveToDone: (() -> Void)?
    let onMoveToReview: (() -> Void)?
    let onMoveToEpic: () -> Void
    let onEditLabels: () -> Void

    var body: some PHView {
        TaskItemView(model: model, actions: TaskItemActions(
            open: onOpen,
            menu: { id in
                switch id {
                case "done": onMoveToDone?()
                case "review": onMoveToReview?()
                case "epic": onMoveToEpic()
                case "labels": onEditLabels()
                case "rename": onRename()
                case "stats": onShowTokenStats()
                case "delete": onDelete()
                default: break
                }
            },
            showTokenStats: onShowTokenStats,
            start: { onStart?() }
        ), pluginRow: PHAnyView(TaskItemPluginRow(
            task: task, hasBuiltInControls: model.hasPluginRow, inline: model.pluginsInline, actions: pluginActions, open: onOpenPlugin, add: onAddPlugin
        )))
        .environment(\.diagnosticTaskID, task.id)
    }

    /// For Codex the CPU share is the task's working-directory share of the
    /// shared app-server (see `TaskCPUUsageSnapshot`); `nil` with no running turn or sample yet.
    private var model: TaskItemModel {
        var model = TaskItemModel(
            task: task,
            cpuPercent: cpuUsageModel.percent(threadID: task.activeConversationID),
            cpuUsageColorMax: cpuUsageColorMax,
            tokenUsageColorMax: tokenUsageColorMax,
            canMoveToDone: onMoveToDone != nil,
            canMoveToReview: onMoveToReview != nil
        )
        model.canStart = onStart != nil
        model.pluginsInline = model.canStart && model.hasPluginRow && !isAddModeOn && !TaskItemPluginRow.hasInstalledPlugins(in: registry)
        model.canMoveToEpic = true
        model.canEditLabels = true
        model.epic = epicTag
        model.labels = labelTags
        return model
    }
}

/// A card's bottom row: the task card plugins (`PluginPlacement.taskItem`),
/// right-aligned. The built-in ones (the mode pill and the pull request
/// controls) render inline once the task has started in a repository;
/// installed ones show on every card, inline or as entry buttons, beside
/// Add Plugin mode's "Add here" placeholder. `inline` lays the plugins out to
/// sit in a Backlog card's time row, before its Send arrow, rather than on a
/// row of their own (`TaskItemModel.pluginsInline`: only built-ins show).
package struct TaskItemPluginRow: PHView {
    package let task: BoardTask
    package let hasBuiltInControls: Bool
    package var inline = false
    package let actions: PluginUIActions
    package let open: (PluginRecord) -> Void
    package let add: (PluginPlacement) -> Void
    @PHEnvironment(PluginRegistry.self) private var registry
    @PHAppStorage(WorkspaceSettings.pluginAddModeKey, store: WorkspaceSettings.preferencesStore) private var isAddModeOn = false
    @PHAppStorage(WorkspaceSettings.appearanceKey, store: WorkspaceSettings.preferencesStore) private var appearance = "dark"

    private var hasInstalledPlugins: Bool { Self.hasInstalledPlugins(in: registry) }

    /// Whether any plugin the user installed (not a built-in) shows on task cards.
    package static func hasInstalledPlugins(in registry: PluginRegistry) -> Bool {
        (registry.plugins(for: .taskItem) + registry.inlinePlugins(for: .taskItem)).contains { !$0.builtIn }
    }

    package var body: some PHView {
        if hasBuiltInControls || hasInstalledPlugins || isAddModeOn {
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(minHeight: inline ? nil : 30)) {
                if !inline {
                    AtomSpacer(props: SpacerProps(minLength: 8))
                }
                AtomStack(props: StackProps(axis: "h", spacing: 5)) {
                    PluginSlot(placement: .taskItem, props: props, actions: actions, open: open, add: add)
                    // A card is rebuilt in its new column when its task
                    // moves; its plugins keep running and hear the move.
                    PluginInlineSlot(placement: .taskItem, props: props, actions: actions, keepAliveScope: task.id.uuidString)
                }
            }
            // The card's own element is its press target, a sibling of the
            // row, so the row is a container of its own.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("task-card-plugins-\(task.id.uuidString)")
        }
    }

    private func props(_ plugin: PluginRecord) -> [String: PluginValue] {
        PluginContext.props(plugin: plugin, appearance: appearance, task: PluginTaskContext(task: task), composer: nil)
    }

    package init(task: BoardTask, hasBuiltInControls: Bool, inline: Bool = false, actions: PluginUIActions, open: @escaping (PluginRecord) -> Void, add: @escaping (PluginPlacement) -> Void) {
        self.task = task
        self.hasBuiltInControls = hasBuiltInControls
        self.inline = inline
        self.actions = actions
        self.open = open
        self.add = add
    }
}
