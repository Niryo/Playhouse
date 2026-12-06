import Foundation
import Observation

/// A label the user tags board tasks with, shown on each tagged task's card beside its epic's tag.
/// A label belongs to the board, not to one task: a task carries labels through its `labelIDs`,
/// so every task with the same label shows it under the same name and in the same color.
@Observable
package final class BoardLabel: PersistentModel {
    @ObservationIgnored package let persistenceState = ModelPersistenceState()
    package var id: UUID
    package var name: String
    package var createdAt: Date
    /// The label's color in `LabelPalette`, which every card with the label shows.
    package var colorIndex: Int = 0

    /// The label's color, as #RRGGBB.
    package var color: String { LabelPalette.color(colorIndex) }

    package init(name: String) {
        id = UUID()
        self.name = name
        createdAt = .now
    }

    package static let tableName = "board_labels"
    package static let persistedProperties: [PersistedProperty<BoardLabel>] = [
        PersistedProperty("id", \.id),
        PersistedProperty("name", \.name),
        PersistedProperty("createdAt", \.createdAt),
        PersistedProperty("colorIndex", \.colorIndex),
    ]

    package required init(storedID: UUID) {
        id = storedID
        name = ""
        createdAt = Date(timeIntervalSinceReferenceDate: 0)
    }
}

/// The labels' colors, as #RRGGBB: ten colors that read on the light and the dark theme, ordered
/// so neighbours differ, since each new label takes the next free one. Like `EpicPalette` they keep
/// away from the hues the board gives statuses (`TaskStatus.accentRGB`), and they are deeper than
/// the epics' bright shades, so a label next to an epic on a card rarely shares its color; the
/// tag's icon tells the two apart either way.
package enum LabelPalette {
    package static let colors = [
        "#0D9488", "#6366F1", "#CA8A04", "#BE185D", "#4D7C0F",
        "#0E7490", "#818CF8", "#A16207", "#14B8A6", "#9D174D",
    ]

    package static func color(_ index: Int) -> String {
        colors[slot(index)]
    }

    package static func slot(_ index: Int) -> Int {
        PaletteSlots.slot(index, count: colors.count)
    }

    package static func next(after last: Int?, taken: Set<Int>) -> Int {
        PaletteSlots.next(after: last, taken: taken, count: colors.count)
    }
}
