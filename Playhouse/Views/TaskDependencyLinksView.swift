import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// A task the open task depends on, as the task header links it.
package struct TaskDependencyLinkModel: Equatable {
    package var id: UUID
    package var title: String
    package var status: TaskStatus

    package init(id: UUID, title: String, status: TaskStatus) {
        self.id = id
        self.title = title
        self.status = status
    }

    /// The task's dependencies that still exist, in the order they were added. Each is read by
    /// its ID, so the header reads only those rows; reading their status observes it, so a
    /// dependency moving to Done recolors its link.
    @MainActor
    package static func links(of task: BoardTask, in context: PlayhouseModelContext) -> [TaskDependencyLinkModel] {
        task.dependencyIDs.compactMap { id in
            (try? context.fetch(ModelFetch<BoardTask>(.equals("id", id), limit: 1), refreshing: false))?.first
                .map { TaskDependencyLinkModel(id: $0.id, title: $0.title, status: $0.status) }
        }
    }
}

/// The task header's dependency list and entry point for adding prerequisites.
package struct TaskDependencyLinks: PHView {
    let task: BoardTask
    let modelContext: PlayhouseModelContext
    let daemon: DaemonClient
    let open: (UUID) -> Void

    @PHState private var showsPopover = false
    @PHState private var showsPicker = false

    package var body: some PHView {
        AtomPopover(
            props: PopoverProps(isPresented: showsPopover, arrowEdge: "bottom", width: 420, inset: 12),
            onDismiss: { showsPopover = false }
        ) {
            AtomButton(
                props: ButtonProps(style: "bordered", controlSize: "small"),
                common: AtomCommon(testID: "task-header-dependencies"),
                action: { showsPopover.toggle() }
            ) {
                AtomText(props: TextProps(text: "Dependencies (\(task.dependencyIDs.count))", size: 11))
            }
        } content: {
            let links = TaskDependencyLinkModel.links(of: task, in: modelContext)
            AtomStack(props: StackProps(spacing: 10, align: "leading", group: true),
                      common: AtomCommon(testID: "task-dependencies-popover", fillWidth: true)) {
                if links.isEmpty {
                    AtomText(props: TextProps(text: "No dependencies", size: 12, color: "secondary"),
                             common: AtomCommon(testID: "task-dependencies-empty"))
                } else {
                    AtomScroll(props: ScrollProps(spacing: 7, maxHeight: 250), common: AtomCommon(fillWidth: true)) {
                        PHForEach(links, id: \.id) { link in
                            AtomButton(
                                props: ButtonProps(style: "plain"),
                                common: AtomCommon(
                                    testID: "task-header-dependency-\(link.id.uuidString)", label: link.title,
                                    value: link.status.rawValue, help: "Open \(link.title) · \(link.status.rawValue)"
                                ),
                                action: {
                                    showsPopover = false
                                    open(link.id)
                                }
                            ) {
                                dependencyTitle(link.title, status: link.status)
                            }
                        }
                    }
                }
                AtomButton(
                    props: ButtonProps(style: "bordered", controlSize: "small"),
                    common: AtomCommon(testID: "task-dependencies-add"),
                    action: {
                        showsPopover = false
                        showsPicker = true
                    }
                ) {
                    AtomText(props: TextProps(text: "Add dependencies"))
                }
            }
        }
        .sheet(isPresented: $showsPicker) {
            if showsPicker {
                TaskDependencyPicker(title: task.title, load: { query in
                    try await BoardTaskManager(modelContext: modelContext)
                        .dependencyChoices(for: task.id, excluding: task.dependencyIDs, matching: query)
                }, save: { ids in
                    try await daemon.call("task.dependency.add", [
                        "taskID": .string(task.id.uuidString),
                        "dependencyIDs": .array(ids.map { .string($0.uuidString) }),
                    ])
                }, close: {
                    showsPicker = false
                })
            }
        }
    }

    package init(task: BoardTask, modelContext: PlayhouseModelContext, daemon: DaemonClient, open: @escaping (UUID) -> Void) {
        self.task = task
        self.modelContext = modelContext
        self.daemon = daemon
        self.open = open
    }
}

private struct TaskDependencyPicker: PHView {
    let title: String
    let load: (String) async throws -> [EpicTaskRecord]
    let save: ([UUID]) async throws -> Void
    let close: () -> Void

    @PHState private var choices: [EpicTaskRecord]?
    @PHState private var selection: [UUID] = []
    @PHState private var search = ""
    @PHState private var error: String?
    @PHState private var saving = false

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 12, align: "leading", group: true),
                  common: AtomCommon(testID: "task-dependencies-picker", width: 460, padding: 16)) {
            AtomModalHeader(title: "Add dependencies", subtitle: title, icon: PHIcon.plus.name,
                            idPrefix: "task-dependencies-picker", onClose: { if !saving { close() } })
            AtomTextField(props: TextFieldProps(text: search, placeholder: "Search tasks"),
                          common: AtomCommon(testID: "task-dependencies-search", fillWidth: true),
                          onChange: { search = $0 })
            if let choices {
                if choices.isEmpty {
                    AtomText(props: TextProps(text: search.isEmpty ? "No tasks available" : "No matching tasks",
                                              size: 12, color: "secondary"),
                             common: AtomCommon(testID: "task-dependencies-no-choices"))
                } else {
                    AtomScroll(props: ScrollProps(spacing: 6, maxHeight: 300, lazy: true), common: AtomCommon(fillWidth: true)) {
                        PHForEach(choices) { choice in
                            choiceRow(choice)
                        }
                    }
                }
            } else if error == nil {
                AtomSpinner()
            }
            if let error {
                AtomText(props: TextProps(text: error, size: 12, color: "red", wrap: true),
                         common: AtomCommon(testID: "task-dependencies-error", fillWidth: true))
            }
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(fillWidth: true)) {
                AtomSpacer()
                AtomButton(props: ButtonProps(style: "bordered", disabled: saving), action: close) {
                    AtomText(props: TextProps(text: "Cancel"))
                }
                AtomButton(props: ButtonProps(style: "prominent", disabled: saving || selection.isEmpty),
                           common: AtomCommon(testID: "task-dependencies-save"), action: submit) {
                    AtomText(props: TextProps(text: selection.isEmpty ? "Add dependencies" : "Add dependencies (\(selection.count))"))
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: search) {
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                if !query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
                let matches = try await load(query)
                if !Task.isCancelled { choices = matches }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func choiceRow(_ choice: EpicTaskRecord) -> some PHView {
        let selected = selection.contains(choice.id)
        return AtomButton(
            props: ButtonProps(style: "plain", disabled: saving),
            common: AtomCommon(testID: "task-dependencies-choice-\(choice.id.uuidString)", label: choice.title,
                               value: selected ? "Selected" : choice.status, fillWidth: true),
            action: {
                if selected { selection.removeAll { $0 == choice.id } }
                else { selection.append(choice.id) }
            }
        ) {
            AtomStack(props: StackProps(axis: "h", spacing: 8, fill: "accent", fillOpacity: selected ? 0.14 : 0, cornerRadius: 6),
                      common: AtomCommon(fillWidth: true, paddingX: 8, paddingY: 6)) {
                dependencyTitle(choice.title, status: TaskStatus(rawValue: choice.status) ?? .backlog)
                AtomSpacer()
                AtomText(props: TextProps(text: choice.status, size: 11, color: "secondary"))
                if selected {
                    AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 11))
                }
            }
        }
    }

    private func submit() {
        guard !saving, !selection.isEmpty else { return }
        saving = true
        error = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                try await save(selection)
                close()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
private func dependencyTitle(_ title: String, status: TaskStatus) -> some PHView {
    let color = AtomColor.hex(status.accent)
    return AtomStack(props: StackProps(axis: "h", spacing: 5, align: "center")) {
        AtomStack(props: StackProps(fill: color, capsule: true),
                  common: AtomCommon(width: 6, height: 6, decorative: true)) {}
        AtomText(props: TextProps(text: title, size: 11, weight: "semibold", color: color, lineLimit: 1))
    }
}
