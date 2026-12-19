import Foundation
import XCTest
@testable import PlayhouseCore

/// A compaction's row while it runs: one start for its whole run, and a running time that moves every second.
final class ContextCompactionRowTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func compaction(_ id: String, status: String = "inProgress", startedAt: Date? = nil) -> ConversationActivity {
        ConversationActivity(id: id, title: "Context compacted", detail: "", status: status, startedAt: startedAt, isContextCompaction: true)
    }

    func testARepeatedStartKeepsTheFirstStart() {
        var rows = [compaction("first", startedAt: start)]
        ConversationActivity.upsertCompaction(compaction("first", startedAt: start.addingTimeInterval(30)), into: &rows)
        XCTAssertEqual(rows.map(\.startedAt), [start])
        ConversationActivity.upsertCompaction(compaction("second", startedAt: start.addingTimeInterval(60)), into: &rows)
        XCTAssertEqual(rows.map(\.id), ["second"])
        XCTAssertEqual(rows.map(\.startedAt), [start])
        ConversationActivity.upsertCompaction(compaction("second", status: "completed"), into: &rows)
        XCTAssertEqual(rows.map(\.status), ["completed"])
        XCTAssertEqual(rows.map(\.startedAt), [start])
    }

    @MainActor
    func testRepeatedCompactionStartsAreNeverDeferredPastTurnCleanup() {
        let recording = ConversationManager.TurnRecording()
        let activity = compaction("row", startedAt: start)
        guard case .now = recording.activityWrite(activity, now: start),
              case .now = recording.activityWrite(activity, now: start.addingTimeInterval(0.1)) else {
            return XCTFail("Compaction starts must be written before the turn can stop.")
        }
        XCTAssertNil(recording.releaseHeldActivity(activity.id, now: start.addingTimeInterval(1)))
    }

    func testElapsedLabelMovesEverySecondWhileTheCompactionRuns() {
        let running = compaction("row", startedAt: start)
        for (seconds, label) in [(-1.0, "0s"), (0, "0s"), (59.9, "59s"), (60, "1m 0s"), (74, "1m 14s")] {
            XCTAssertEqual(running.elapsedLabel(at: start.addingTimeInterval(seconds)), label)
        }
        XCTAssertNil(compaction("row").elapsedLabel(at: start))
        XCTAssertNil(compaction("row", status: "completed", startedAt: start).elapsedLabel(at: start))
    }
}
