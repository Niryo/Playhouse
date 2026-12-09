import Foundation
import XCTest
@testable import PlayhouseCore

final class ConversationTurnEventsTests: XCTestCase {
    func testStopProtectionExpiresExactlyTwoHundredMillisecondsAfterSend() {
        var protection = ComposerStopProtection()
        let sentAt = ContinuousClock.now
        XCTAssertFalse(protection.ignoresStop(at: sentAt))
        protection.didSend(at: sentAt)
        XCTAssertTrue(protection.ignoresStop(at: sentAt + .milliseconds(199)))
        XCTAssertFalse(protection.ignoresStop(at: sentAt + .milliseconds(200)))
        XCTAssertFalse(protection.ignoresStop(at: sentAt + .milliseconds(201)))
    }

    @MainActor
    func testNestedWorkSharesGenerationAndAdjacentTurnsUseDifferentGenerations() async throws {
        let taskID = UUID()
        ConversationTurnEvents.begin(taskID)
        defer { ConversationTurnEvents.end(taskID) }
        let first = try XCTUnwrap(ConversationTurnEvents.activeGenerations[taskID])
        var events = try XCTUnwrap(ConversationTurnEvents.watch(taskID)).makeAsyncIterator()

        ConversationTurnEvents.begin(taskID)
        ConversationTurnEvents.end(taskID)
        XCTAssertEqual(ConversationTurnEvents.activeGenerations[taskID], first)
        ConversationTurnEvents.publish(taskID, ConversationUpdate(type: "text_delta", text: "Nested work"))
        let nested = await events.next()
        XCTAssertEqual(nested?.text, "Nested work")

        ConversationTurnEvents.end(taskID)
        ConversationTurnEvents.begin(taskID)
        let next = try XCTUnwrap(ConversationTurnEvents.activeGenerations[taskID])
        XCTAssertNotEqual(first, next)
        let previous = await events.next()
        XCTAssertNil(previous, "A watcher of the first turn ends at the handoff.")
    }
}
