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

/// "Depends on:" beside the task header's status, then a link per task the task waits for,
/// its dot and title in its status's color; a link opens that task. Composed only of atoms.
package struct TaskDependencyLinks: PHView {
    package let links: [TaskDependencyLinkModel]
    package let open: (UUID) -> Void

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 6, group: true), common: AtomCommon(testID: "task-header-dependencies")) {
            AtomText(props: TextProps(text: "Depends on:", size: 11, weight: "medium", color: "secondary", lineLimit: 1))
            PHForEach(links, id: \.id) { link in
                AtomButton(
                    props: ButtonProps(style: "plain"),
                    common: AtomCommon(
                        testID: "task-header-dependency-\(link.id.uuidString)", label: link.title, value: link.status.rawValue,
                        help: "Open \(link.title) · \(link.status.rawValue)"
                    ),
                    action: { open(link.id) }
                ) {
                    AtomStack(props: StackProps(axis: "h", spacing: 4)) {
                        AtomStack(props: StackProps(fill: AtomColor.hex(link.status.accent), capsule: true), common: AtomCommon(width: 6, height: 6, decorative: true)) {}
                        AtomText(props: TextProps(text: link.title, size: 11, weight: "semibold", color: AtomColor.hex(link.status.accent), lineLimit: 1))
                    }
                }
            }
        }
    }

    package init(links: [TaskDependencyLinkModel], open: @escaping (UUID) -> Void) {
        self.links = links
        self.open = open
    }
}
