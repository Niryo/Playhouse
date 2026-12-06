import Foundation
import XCTest
@testable import PlayhouseCore

/// An epic's color must never read as a status or an action color on the board.
// The store types are main-actor bound; Linux XCTest can only run test methods of a class
// that isn't, so the store test hops to the main actor to run its check.
final class EpicPaletteTests: XCTestCase {
    func testEpicColorsKeepAwayFromStatusAndActionHues() {
        // The columns' accents (Backlog's slate is grey, which the saturation check covers) and
        // the epic card's in-progress and done counts.
        let reserved = TaskStatus.allCases.filter { $0 != .backlog }.map { ($0.rawValue, hsv($0.accentRGB)) }
            + [("epic started", hsv(hex: EpicProgress.startedColor)), ("epic done", hsv(hex: EpicProgress.doneColor))]
        XCTAssertEqual(Set(EpicPalette.colors).count, EpicPalette.colors.count, "The palette's colors all differ.")
        for color in EpicPalette.colors {
            let epic = hsv(hex: color)
            XCTAssertGreaterThan(epic.saturation, 0.5, "\(color) is saturated enough not to read as the Backlog's grey.")
            for (name, status) in reserved {
                let distance = abs(epic.hue - status.hue)
                XCTAssertGreaterThanOrEqual(min(distance, 360 - distance), 20, "\(color) is too close to the \(name) color's hue.")
            }
        }
    }

    func testAnEpicSavedPastThePalettesEndHoldsTheColorItShows() async throws { try await checkAnEpicSavedPastThePalettesEndHoldsTheColorItShows() }

    /// An epic saved under the earlier, longer palette holds an index past this one's end, which
    /// shows the color it wraps to; a new epic must not take that color too.
    @MainActor private func checkAnEpicSavedPastThePalettesEndHoldsTheColorItShows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EpicPaletteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = PlayhouseModelContext(container: try PlayhouseModelContainer(storeURL: directory.appendingPathComponent("Playhouse.store")))
        let manager = BoardTaskManager(modelContext: context)
        let old = try await manager.createEpic(title: "Old")
        let stored = try XCTUnwrap(try context.fetch(ModelFetch<BoardEpic>(.equals("id", old.id))).first)
        stored.colorIndex = EpicPalette.colors.count + 1
        try context.save()
        XCTAssertEqual(try manager.epic(old.id).colorIndex, 1, "An epic reports the palette slot its color is.")
        XCTAssertEqual(try manager.epic(old.id).color, EpicPalette.colors[1])

        // The newest epic is the old one, so the next new epic would start at its slot's neighbour.
        let next = try await manager.createEpic(title: "Next")
        XCTAssertEqual(next.colorIndex, 2, "The next epic starts after the newest epic's slot.")
        stored.colorIndex = EpicPalette.colors.count + 3
        try context.save()
        let crowded = try await manager.createEpic(title: "Crowded")
        XCTAssertEqual(crowded.colorIndex, 4, "A new epic skips the slot an epic saved past the palette's end shows.")
        XCTAssertEqual(Set(try manager.epics().map(\.color)).count, 3, "The Backlog's epics all differ.")
    }

    private func hsv(hex: String) -> (hue: Double, saturation: Double) {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        return hsv((Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255))
    }

    private func hsv(_ rgb: (red: Double, green: Double, blue: Double)) -> (hue: Double, saturation: Double) {
        let high = max(rgb.red, rgb.green, rgb.blue), low = min(rgb.red, rgb.green, rgb.blue), range = high - low
        guard range > 0 else { return (0, 0) }
        let hue: Double
        switch high {
        case rgb.red: hue = 60 * ((rgb.green - rgb.blue) / range)
        case rgb.green: hue = 60 * ((rgb.blue - rgb.red) / range + 2)
        default: hue = 60 * ((rgb.red - rgb.green) / range + 4)
        }
        return ((hue + 360).truncatingRemainder(dividingBy: 360), range / high)
    }
}
