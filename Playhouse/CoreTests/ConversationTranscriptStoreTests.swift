import Foundation
import XCTest
@testable import PlayhouseCore

/// A turn can make tens of thousands of calls, so the store records one, and a history read
/// returns the newest, without loading the rest.
final class ConversationTranscriptStoreTests: XCTestCase {
    private let taskID = UUID()
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
    }

    private func makeStore() throws -> ConversationTranscriptStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directories.append(directory)
        return try ConversationTranscriptStore.open(directory: directory)
    }

    private func call(_ id: String, after messageID: String?, title: String = "Running ls", status: String = "completed", backgroundTaskID: String? = nil) -> ConversationActivity {
        ConversationActivity(
            id: id, title: title, detail: "", status: status, toolKind: "commandExecution",
            backgroundTaskID: backgroundTaskID, afterMessageID: messageID
        )
    }

    private func compaction(_ id: String, status: String) -> ConversationActivity {
        ConversationActivity(id: id, title: "Compacting", detail: "", status: status, isContextCompaction: true)
    }

    private func addTurn(_ store: ConversationTranscriptStore, _ id: String, messageIDs: [String]) throws {
        try store.mutate(taskID, turns: .none) { transcript in
            if transcript.segments.isEmpty {
                transcript.segments.append(.init(id: "segment", provider: .codex, startedAt: .now, handoffDelivered: true))
            }
            transcript.turns.append(.init(id: id, segmentID: "segment", messages: messageIDs.map {
                ConversationMessage(id: $0, role: .assistant, text: $0, turnID: id)
            }))
        }
    }

    private func record(_ activity: ConversationActivity, in store: ConversationTranscriptStore, loading activities: ConversationTranscriptStore.TurnSelection.Activities) throws {
        try store.mutate(taskID, turns: .init(turnIDs: ["turn"]).with(activities: activities)) { transcript in
            if activity.isContextCompaction {
                ConversationActivity.upsertCompaction(activity, into: &transcript.turns[0].activities)
            } else if let index = transcript.turns[0].activities.firstIndex(where: { $0.id == activity.id }) {
                transcript.turns[0].activities[index] = activity
            } else {
                transcript.turns[0].activities.append(activity)
            }
        }
    }

    /// Recording with only the activities an update can touch leaves the same rows, in the same
    /// places, as recording with the whole turn loaded.
    func testRecordingLoadsOnlyTheActivitiesItTouches() throws {
        let updates = [
            call("a", after: "first", status: "inProgress"),
            call("b", after: "first"),
            compaction("compaction-1", status: "inProgress"),
            compaction("compaction-2", status: "inProgress"),
            call("background", after: "first", status: "inProgress", backgroundTaskID: "job"),
            call("a", after: "first"),
            compaction("compaction-3", status: "completed"),
            call("c", after: "second"),
            call("background", after: "first", backgroundTaskID: "job"),
            compaction("compaction-4", status: "inProgress"),
            compaction("compaction-4", status: "completed"),
            call("d", after: "second"),
        ]
        let whole = try makeStore()
        let touched = try makeStore()
        for store in [whole, touched] { try addTurn(store, "turn", messageIDs: ["first", "second"]) }
        for (index, update) in updates.enumerated() {
            try record(update, in: whole, loading: .all)
            try record(update, in: touched, loading: .touched(
                id: update.id, backgroundTaskID: update.backgroundTaskID, compactions: update.isContextCompaction
            ))
            let expected = try XCTUnwrap(whole.read(taskID, turns: .all, includeImages: false).turns.first)
            let recorded = try XCTUnwrap(touched.read(taskID, turns: .all, includeImages: false).turns.first)
            XCTAssertEqual(recorded.activities, expected.activities, "after update \(index)")
            XCTAssertEqual(recorded.activityOrders, expected.activityOrders, "after update \(index)")
        }
        // A later write that loads the whole turn still appends after what was recorded.
        for store in [whole, touched] { try record(call("e", after: "second"), in: store, loading: .all) }
        XCTAssertEqual(
            try touched.read(taskID, turns: .all, includeImages: false).turns.map { $0.activities.map(\.id) },
            [["a", "b", "compaction-3", "background", "c", "compaction-4", "d", "e"]]
        )

        // A late activity from an older turn must use that turn's tail, even
        // when the conversation already has a newer activity.
        for store in [whole, touched] {
            try addTurn(store, "newer", messageIDs: ["newer-message"])
            try store.mutate(taskID, turns: .turn("newer").with(activities: .none)) { transcript in
                transcript.turns[0].activities.append(call("newer-call", after: "newer-message"))
            }
        }
        let late = call("late", after: "second")
        try record(late, in: whole, loading: .all)
        try record(late, in: touched, loading: .touched(id: late.id, backgroundTaskID: nil, compactions: false))
        let expected = try whole.read(taskID, turns: .all, includeImages: false).turns
        let actual = try touched.read(taskID, turns: .all, includeImages: false).turns
        XCTAssertEqual(actual.map(\.activities), expected.map(\.activities))
        XCTAssertEqual(actual.map(\.activityOrders), expected.map(\.activityOrders))
        XCTAssertEqual(actual.map(\.messageOrders), expected.map(\.messageOrders))
        XCTAssertLessThan(try XCTUnwrap(actual[0].activityOrders["late"]), try XCTUnwrap(actual[1].messageOrders["newer-message"]))
    }

    /// A turn loaded without its activities keeps them when its messages are written.
    func testRecordingAMessageKeepsTheActivitiesItDidNotLoad() throws {
        let store = try makeStore()
        try addTurn(store, "turn", messageIDs: ["first"])
        for id in ["a", "b"] { try record(call(id, after: "first"), in: store, loading: .all) }
        try store.mutate(taskID, turns: .latest.with(activities: .none)) { transcript in
            XCTAssertEqual(transcript.turns[0].activities, [])
            transcript.turns[0].messages.append(ConversationMessage(id: "second", role: .assistant, text: "second", turnID: "turn"))
        }
        let turn = try XCTUnwrap(store.read(taskID, turns: .all, includeImages: false).turns.first)
        XCTAssertEqual(turn.activities.map(\.id), ["a", "b"])
        XCTAssertGreaterThan(try XCTUnwrap(turn.messageOrders["second"]), try XCTUnwrap(turn.activityOrders["b"]))
    }

    func testPlacedCallsReturnTheNewestWithinTheLimitAndNameTheRest() throws {
        let store = try makeStore()
        let script = String(repeating: "x", count: 1_000)
        try addTurn(store, "turn", messageIDs: ["first", "second"])
        for index in 0..<10 { try record(call("first-\(index)", after: "first", title: script), in: store, loading: .none) }
        for index in 0..<10 { try record(call("second-\(index)", after: "second", title: script), in: store, loading: .none) }
        // Drawn elsewhere, or not at all: an agent, a compaction and a call with no message.
        var agent = ConversationActivity(id: "agent", title: script, detail: "", status: "completed", childThreadID: "child")
        agent.afterMessageID = "second"
        var compacted = compaction("compaction", status: "completed")
        compacted.afterMessageID = "second"
        for activity in [agent, compacted, call("unplaced", after: nil, title: script)] { try record(activity, in: store, loading: .none) }
        func placedCalls(byteLimit: Int) throws -> (calls: [ConversationActivity], totals: [String: Int]) {
            try store.placedCalls(taskID, after: ["first", "second"], in: ["turn"], byteLimit: byteLimit)
        }

        let all = try placedCalls(byteLimit: 1_000_000)
        XCTAssertEqual(all.calls.map(\.id), (0..<10).map { "first-\($0)" } + (0..<10).map { "second-\($0)" })
        XCTAssertEqual(all.totals, [:])

        let newest = try placedCalls(byteLimit: 15_000)
        XCTAssertEqual(newest.calls.suffix(10).map(\.id), (0..<10).map { "second-\($0)" })
        XCTAssertTrue((1..<5).contains(newest.calls.count - 10), "\(newest.calls.map(\.id))")
        XCTAssertEqual(newest.calls.first?.afterMessageID, "first")
        XCTAssertEqual(newest.totals, ["first": 10])

        // One call over the limit still shows: the reader sees what the agent did last.
        let single = try placedCalls(byteLimit: 10)
        XCTAssertEqual(single.calls.map(\.id), ["second-9"])
        XCTAssertEqual(single.totals, ["first": 10, "second": 10])
    }

    /// A background agent's report can move to a later turn after calls followed it. They show
    /// after it when their own turn shows, and never from a turn that is hidden.
    func testPlacedCallsFollowAReportThatMovedToALaterTurn() throws {
        let store = try makeStore()
        try addTurn(store, "turn", messageIDs: ["first"])
        try addTurn(store, "later", messageIDs: ["report"])
        try record(call("a", after: "report"), in: store, loading: .none)
        let shown = try store.placedCalls(taskID, after: ["report"], in: ["turn", "later"], byteLimit: 1_000)
        XCTAssertEqual(shown.calls.map(\.id), ["a"])
        let hidden = try store.placedCalls(taskID, after: ["report"], in: ["later"], byteLimit: 1)
        XCTAssertEqual(hidden.calls, [])
        XCTAssertEqual(hidden.totals, [:])
    }

    func testNewestActivitiesKeepTheRowsDrawnApartFromTheCalls() throws {
        let store = try makeStore()
        try addTurn(store, "turn", messageIDs: ["first"])
        let agent = ConversationActivity(id: "agent", title: "Review", detail: "", status: "completed", childThreadID: "child")
        for activity in [agent, compaction("compaction", status: "completed"), call("background", after: "first", backgroundTaskID: "job")] {
            try record(activity, in: store, loading: .none)
        }
        for index in 0..<10 { try record(call("call-\(index)", after: "first", title: String(repeating: "x", count: 1_000)), in: store, loading: .none) }
        let turn = try XCTUnwrap(store.read(taskID, turns: .latest.with(activities: .newest(byteLimit: 10)), includeImages: false).turns.first)
        XCTAssertEqual(turn.activities.map(\.id), ["agent", "compaction", "background", "call-9"])
        XCTAssertEqual(turn.omittedActivityCount, 9)
    }
}
