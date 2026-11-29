#if os(Linux)
import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct LinuxBoardView: PHView {
    private let context: PlayhouseModelContext
    @PHEnvironment(\.colorScheme) private var colorScheme
    @PHState private var query = ModelQuery<BoardTask>(
        ModelFetch(.notEquals("statusRawValue", TaskStatus.done.rawValue), sortBy: [("createdAt", false)])
    )
    @PHState private var scheduledTasksQuery = ModelQuery<BoardTask>(ModelFetch(.isNotNull("scheduleKindRawValue")))
    @PHState private var pluginRegistry = PluginRegistry()
    @PHState private var pluginConfirmations = PluginConfirmations()
    @PHState private var pendingCreation: UUID?
    @PHState private var presentScheduleOnOpen: TaskScheduleKind?
    @PHState private var selectedPagePlugin: String?
    @PHState private var openPopoverPlugin: String?
    @PHState private var isCreating = false
    @PHState private var selectedID: UUID?
    @PHState private var showingCatalog = false
    @PHState private var showingSettings = false
    @PHState private var editID: UUID?
    @PHState private var showingTitleEditor = false
    @PHState private var error: String?

    package init(context: PlayhouseModelContext) { self.context = context }

    package var body: some PHView {
        let allTasks = query.results(in: context)
        let tasks = allTasks.filter { !$0.isRecurringScheduleTemplate }
        let scheduledTasks = scheduledTasksQuery.results(in: context)
        let hasActiveSchedules = scheduledTasks.contains { !$0.schedulePaused }
        let records = BoardTaskManager.scheduledTaskRecords(scheduledTasks)
        let schedules = PluginSchedulesContext(
            tasks: (try? BridgeValue.encoding(records)).map(PluginValue.init(bridge:))?.array ?? [],
            needsLoginItemsApproval: SchedulerAgent.requiresApproval
        )
        let plugins = pluginRegistry.plugins(for: .mainSidebar).filter { !$0.builtIn || $0.id == BuiltInPlugins.scheduledTasksID }
        AtomStack(
            props: StackProps(align: "leading", fill: "window"),
            common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "topLeading")
        ) {
            if let error {
                AtomText(props: TextProps(text: error, color: "red"),
                         common: AtomCommon(testID: "board-error", paddingX: 26, paddingY: 12))
            }
            if showingSettings {
                LinuxWorkspaceSettingsView(storeURL: context.storeURL, onClose: { showingSettings = false })
            } else if showingCatalog {
                LinuxPluginCatalogView(onClose: { showingCatalog = false })
            } else if let selected = (allTasks + scheduledTasks).first(where: { $0.id == selectedID }) {
                PHForEach([selected], id: \.id) { task in
                    LinuxConversationView(task: task, context: context, isNewTask: pendingCreation == task.id,
                                          presentScheduleOnOpen: presentScheduleOnOpen) {
                        pendingCreation = nil
                        presentScheduleOnOpen = nil
                        selectedID = nil
                    }
                }
            } else if let plugin = plugins.first(where: { $0.id == selectedPagePlugin }) {
                PluginSurfaceView(plugin: plugin, props: pluginProps(plugin, schedules: schedules), actions: pluginActions)
            } else {
                boardHeader
                AtomStack(props: StackProps(axis: "h", align: "top"),
                          common: AtomCommon(fillWidth: true, fillHeight: true)) {
                    AtomStack(props: StackProps(spacing: 6, align: "leading", group: true, fill: "panel", fillOpacity: 0.62),
                              common: AtomCommon(testID: "kanban-sidebar", label: "Kanban sidebar", width: 216,
                                                 fillHeight: true, frameAlign: "topLeading")) {
                        AtomStack(props: StackProps(spacing: 6, align: "leading"),
                                  common: AtomCommon(fillWidth: true, padding: 12)) {
                            AtomButton(props: ButtonProps(style: "borderless"),
                                       common: AtomCommon(testID: "open-workspace-settings", label: "Workspace Settings"),
                                       action: { showingSettings = true }) {
                                AtomLabel(props: LabelProps(text: "Settings", icon: PHIcon.gearshape.name, size: 12))
                            }
                            PHForEach(plugins, id: \.id) { plugin in
                                pluginEntry(plugin, schedules: schedules)
                            }
                            catalogLauncher
                        }
                        AtomSpacer()
                    }
                    AtomScroll(props: ScrollProps(axis: "h", directContent: true),
                               common: AtomCommon(testID: "kanban-board-scroll", fillWidth: true, fillHeight: true)) {
                        KanbanColumns(statuses: Set(tasks.map(\.status)), gutterWidth: 0) { status, minHeight in
                            let cards = tasks.filter { $0.status == status }
                            AtomStack(common: AtomCommon(width: 264, minHeight: Double(minHeight))) {
                                KanbanColumnSection(
                                    model: KanbanColumnModel(status: status, taskCount: cards.count),
                                    minHeight: Double(minHeight), testID: "kanban-column-\(status.accessibilityKey)",
                                    onAdd: createDraftTask
                                ) {
                                    PHForEach(cards, id: \.id) { task in
                                        taskCard(task)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { await watchPlugins() }
        .task(id: hasActiveSchedules) {
            SchedulerAgent.syncInstalledStore(context.storeURL, hasActiveSchedules: hasActiveSchedules)
        }
        .sheet(isPresented: PHBinding(get: { openPopoverPlugin == nil && pluginConfirmations.current != nil }, set: { isOpen in
            if !isOpen, openPopoverPlugin == nil { pluginConfirmations.answer(false) }
        })) {
            if let confirmation = pluginConfirmations.current { confirmationPanel(confirmation) }
        }
        .sheet(isPresented: $showingTitleEditor) {
            if let id = editID, let task = tasks.first(where: { $0.id == id }) {
                RenameTaskSheet(title: task.title, dialogTitle: "Rename task", actionTitle: "Save",
                                onSave: { updateTitle($0, taskID: id) })
            }
        }
    }

    private var boardHeader: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 24, group: true),
                  common: AtomCommon(label: "Kanban header", fillWidth: true,
                                      paddingX: 30, paddingTop: 24, paddingBottom: 21)) {
            BoardBranding()
            AtomSpacer(props: SpacerProps(minLength: 20))
            AtomButton(props: ButtonProps(style: "prominent"),
                       common: AtomCommon(testID: "new-task-button", label: "New Task", help: "Create a new task"),
                       action: createDraftTask) {
                AtomLabel(props: LabelProps(text: "New Task", icon: PHIcon.plus.name, size: 13, weight: "semibold"))
            }
        }
    }

    private var catalogLauncher: some PHView {
        AtomMenu(
            props: MenuProps(text: "Plugins", items: [[
                .init(id: "catalog", title: "Plugin Catalog", testID: "open-plugin-catalog"),
            ]]),
            common: AtomCommon(testID: "plugins-menu", label: "Plugins"),
            onMenu: { name in if name == "catalog" { showingCatalog = true } }
        )
    }

    private func watchPlugins() async {
        let (updates, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let signal = WorkspaceSettings.changeSignal(storeURL: context.storeURL)
        signal.observe { continuation.yield(()) }
        defer { withExtendedLifetime(signal) { continuation.finish() } }
        await pluginRegistry.reload()
        for await _ in updates {
            await pluginRegistry.reload()
            let active = pluginRegistry.plugins(for: .mainSidebar)
            if let selectedPagePlugin, !active.contains(where: { $0.id == selectedPagePlugin }) {
                self.selectedPagePlugin = nil
            }
            if let openPopoverPlugin, !active.contains(where: { $0.id == openPopoverPlugin }) {
                closePopoverPlugin()
            }
        }
    }

    private func pluginEntry(_ plugin: PluginRecord, schedules: PluginSchedulesContext) -> some PHView {
        AtomButton(props: ButtonProps(style: "borderless"),
                   common: AtomCommon(testID: "plugin-entry-\(plugin.id)", label: plugin.name), action: {
                       if plugin.presentationKind == .page {
                           selectedPagePlugin = plugin.id
                       } else {
                           openPopoverPlugin = plugin.id
                       }
                   }) {
            AtomLabel(props: LabelProps(text: plugin.name, icon: plugin.icon, size: 12))
        }
        .phGtkPopover(isPresented: PHBinding(get: { openPopoverPlugin == plugin.id }, set: { isOpen in
            if !isOpen, openPopoverPlugin == plugin.id { closePopoverPlugin() }
        }), edge: .trailing) {
            pluginPopover(plugin, schedules: schedules)
        }
    }

    private func pluginProps(_ plugin: PluginRecord, schedules: PluginSchedulesContext) -> [String: PluginValue] {
        PluginContext.props(plugin: plugin, appearance: colorScheme == .dark ? "dark" : "light",
                            task: nil, composer: nil, schedules: schedules)
    }

    private var pluginActions: PluginUIActions {
        PluginUIActions(close: {
            if openPopoverPlugin != nil { closePopoverPlugin() } else { selectedPagePlugin = nil }
        }, openTask: { id in
            closePopoverPlugin()
            selectedID = id
        }, confirm: { confirmation in
            await pluginConfirmations.ask(confirmation)
        }, newTask: { kind in
            createDraftTask(presentingSchedule: kind)
        }, openLoginItems: {
            Platform.services.openLoginItemSettings()
        })
    }

    private func closePopoverPlugin() {
        pluginConfirmations.answer(false)
        openPopoverPlugin = nil
    }

    private func pluginPopover(_ plugin: PluginRecord, schedules: PluginSchedulesContext) -> some PHView {
        let props = pluginProps(plugin, schedules: schedules)
        return AtomStack(props: StackProps(spacing: 10, align: "leading"),
                         common: AtomCommon(testID: plugin.builtIn ? "plugin-surface-\(plugin.id)" : nil,
                                            width: plugin.surfaceSize.width, height: plugin.surfaceSize.height)) {
            if let confirmation = pluginConfirmations.current {
                confirmationPanel(confirmation)
            } else if plugin.id == BuiltInPlugins.scheduledTasksID {
                ScheduledTasksPlugin(host: PluginHost(plugin: plugin, actions: pluginActions), props: props)
            } else if !plugin.builtIn {
                PluginSurfaceView(plugin: plugin, props: props, actions: pluginActions)
            }
        }
    }

    private func confirmationPanel(_ confirmation: PluginConfirmation) -> some PHView {
        AtomPanel(common: AtomCommon(fillWidth: true, padding: 16)) {
            AtomText(props: TextProps(text: confirmation.title, size: 15, weight: "semibold"))
            AtomText(props: TextProps(text: confirmation.message, wrap: true))
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomSpacer()
                AtomButton(common: AtomCommon(testID: "plugin-confirm-cancel"), action: { pluginConfirmations.answer(false) }) {
                    AtomText(props: TextProps(text: "Cancel"))
                }
                AtomButton(props: ButtonProps(style: "prominent", destructive: confirmation.destructive),
                           common: AtomCommon(testID: "plugin-confirm-button"), action: { pluginConfirmations.answer(true) }) {
                    AtomText(props: TextProps(text: confirmation.confirm))
                }
            }
        }
    }

    private func taskCard(_ task: BoardTask) -> some PHView {
        AtomCard(
            props: CardProps(menu: [
                CardProps.MenuItem(id: "rename", title: "Rename…", icon: PHIcon.pencil.name, testID: "rename-task-menu-item"),
            ]),
            common: AtomCommon(testID: "task-card-\(task.id.uuidString)", label: task.title, hint: "Open task", fillWidth: true),
            onPress: { selectedID = task.id },
            onMenu: { item in
                if item == "rename" { openTitleEditor(task: task) }
            }
        ) {
            AtomText(props: TextProps(text: task.title, size: 13, weight: "semibold", color: "text", wrap: true))
            if task.scheduleKind == .once, let scheduledAt = task.scheduledAt {
                AtomLabel(props: LabelProps(text: ScheduleFormatting.relativeTime(scheduledAt), icon: PHIcon.clock.name,
                                           size: 10, weight: "medium", color: "accent"),
                          common: AtomCommon(testID: "task-schedule-badge-\(task.id.uuidString)", passThrough: true))
            }
            if let status = task.statusMessage, !status.isEmpty {
                AtomText(props: TextProps(text: status, size: 11, color: task.status == .blocked ? "red" : "secondary", wrap: true),
                         common: AtomCommon(testID: "task-status-message-\(task.id.uuidString)", passThrough: true))
            }
        }
    }

    private func openTitleEditor(task: BoardTask) {
        editID = task.id
        error = nil
        showingTitleEditor = true
    }

    private func createDraftTask() { createDraftTask(presentingSchedule: nil) }

    private func createDraftTask(presentingSchedule kind: TaskScheduleKind?) {
        guard !isCreating else { return }
        isCreating = true
        Task {
            defer { isCreating = false }
            do {
                let configuration = DaemonClient.Configuration.fromEnvironment()
                let defaults = UserDefaults(suiteName: configuration.defaultsSuite ?? PlayhouseAppIdentity.applicationIdentifier) ?? .standard
                _ = defaults.synchronize()
                let provider = WorkspaceSettingsManager(defaults: defaults).defaultConversationProvider
                let created = try await NewBoardTaskCreation.create(in: context, provider: provider)
                openPopoverPlugin = nil
                pendingCreation = created.id
                presentScheduleOnOpen = kind
                selectedID = created.id
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func updateTitle(_ title: String, taskID: UUID) {
        Task {
            do {
                _ = try await BoardTaskManager(modelContext: context).rename(taskID, title: title)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif
