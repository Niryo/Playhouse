import Foundation
import Observation

/// A group of related board tasks shown as one collapsible item at the top of the Backlog.
/// A task belongs to an epic through its `epicID`; the epic itself holds only its own state.
/// Started and done members stay members, so the epic can report its progress, and the user
/// marks it done once every member is done, which takes it off the Backlog.
@Observable
package final class BoardEpic: PersistentModel {
    @ObservationIgnored package let persistenceState = ModelPersistenceState()
    package var id: UUID
    package var title: String
    package var createdAt: Date
    /// Whether the Backlog shows the epic open, listing its waiting tasks.
    package var isExpanded: Bool = false
    /// When the user marked the epic done; nil while it is on the Backlog.
    package var completedAt: Date?
    /// The epic's color in `EpicPalette`, which its tasks' cards share. Epics on the Backlog
    /// each have their own while there are no more of them than the palette has colors.
    package var colorIndex: Int = 0

    /// The epic's color, as #RRGGBB.
    package var color: String { EpicPalette.color(colorIndex) }

    package init(title: String) {
        id = UUID()
        self.title = title
        createdAt = .now
    }

    package static let tableName = "board_epics"
    package static let persistedProperties: [PersistedProperty<BoardEpic>] = [
        PersistedProperty("id", \.id),
        PersistedProperty("title", \.title),
        PersistedProperty("createdAt", \.createdAt),
        PersistedProperty("isExpanded", \.isExpanded),
        PersistedProperty("completedAt", \.completedAt),
        PersistedProperty("colorIndex", \.colorIndex),
    ]

    package required init(storedID: UUID) {
        id = storedID
        title = ""
        createdAt = Date(timeIntervalSinceReferenceDate: 0)
    }
}

/// The epics' colors, as #RRGGBB: twenty hues that read on the light and the dark theme, ordered
/// so neighbours differ, since each new epic takes the next free one.
package enum EpicPalette {
    package static let colors = [
        "#8B5CF6", "#F59E0B", "#06B6D4", "#EC4899", "#84CC16",
        "#6366F1", "#F97316", "#14B8A6", "#D946EF", "#0EA5E9",
        "#F43F5E", "#10B981", "#A855F7", "#EAB308", "#3B82F6",
        "#B45309", "#FB7185", "#94A3B8", "#BE185D", "#65A30D",
    ]

    package static func color(_ index: Int) -> String {
        colors[((index % colors.count) + colors.count) % colors.count]
    }

    /// The first color after `last` that no index in `taken` holds, wrapping around; with every
    /// color taken, the one after `last`.
    package static func next(after last: Int?, taken: Set<Int>) -> Int {
        let start = ((last ?? -1) + 1) % colors.count
        return (0..<colors.count).map { (start + $0) % colors.count }.first { !taken.contains($0) } ?? start
    }
}

/// How an epic's member tasks split between the Backlog, started work and Done.
package struct EpicProgress: Codable, Equatable, Sendable {
    /// Members still in the Backlog.
    package var waiting: Int
    /// Members that started and aren't done: In Progress, Waiting Response, Review and Blocked.
    package var started: Int
    package var done: Int

    package var total: Int { waiting + started + done }
    /// Every member is done, so the user can mark the epic done.
    package var isFinished: Bool { total > 0 && done == total }

    package init(waiting: Int = 0, started: Int = 0, done: Int = 0) {
        self.waiting = waiting
        self.started = started
        self.done = done
    }

    package init(statuses: [TaskStatus]) {
        self.init()
        for status in statuses {
            switch status {
            case .backlog: waiting += 1
            case .done: done += 1
            case .inProgress, .waitingResponse, .review, .blocked: started += 1
            }
        }
    }
}
