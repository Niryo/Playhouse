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

/// The epics' colors, as #RRGGBB: ten colors that read on the light and the dark theme, ordered
/// so neighbours differ, since each new epic takes the next free one. They keep to pink, magenta,
/// cyan, yellow and lime, away from the hues the board gives statuses and actions (the columns'
/// accents in `TaskStatus.accentRGB`, the epic's `EpicProgress` counts), so an epic never reads as
/// a status: a violet epic looked like Waiting Response.
package enum EpicPalette {
    package static let colors = [
        "#EC4899", "#06B6D4", "#E6C70A", "#D926B8", "#84CC16",
        "#0891B2", "#F472B6", "#B8A00B", "#22D3EE", "#65A30D",
    ]

    package static func color(_ index: Int) -> String {
        colors[slot(index)]
    }

    /// The palette position a stored index shows: epics saved under a longer palette hold indices
    /// past its end, which wrap.
    package static func slot(_ index: Int) -> Int {
        PaletteSlots.slot(index, count: colors.count)
    }

    package static func next(after last: Int?, taken: Set<Int>) -> Int {
        PaletteSlots.next(after: last, taken: taken, count: colors.count)
    }
}

/// How epics and labels pick their palette colors.
package enum PaletteSlots {
    /// The palette position a stored index shows: an index saved under a longer palette, past its
    /// end, wraps.
    package static func slot(_ index: Int, count: Int) -> Int {
        ((index % count) + count) % count
    }

    /// The first slot after `last` that `taken` doesn't hold, wrapping around; with every slot
    /// taken, the one after `last`.
    package static func next(after last: Int?, taken: Set<Int>, count: Int) -> Int {
        let start = last.map { (slot($0, count: count) + 1) % count } ?? 0
        return (0..<count).map { (start + $0) % count }.first { !taken.contains($0) } ?? start
    }
}

/// How an epic's member tasks split between the Backlog, started work and Done.
package struct EpicProgress: Codable, Equatable, Sendable {
    /// Started tasks' color, as #RRGGBB.
    package static let startedColor = "#3B82F6"
    /// Done tasks' color, and a finished epic's.
    package static let doneColor = "#22C55E"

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
