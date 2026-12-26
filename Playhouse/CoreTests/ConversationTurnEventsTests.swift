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

    func testStopProtectionJudgesTheSecondClickByItsInputTime() {
        var protection = ComposerStopProtection()
        let sentAt = ContinuousClock.now
        protection.didPressSend(inputTime: 100.0)
        protection.didSend(at: sentAt)
        // A busy main thread handles the double-click's second click a second after the send:
        // its own time, 0.15 s after Send's, still marks it as part of the same gesture.
        XCTAssertTrue(protection.ignoresStop(at: sentAt + .seconds(1), inputTime: 100.15, sameGestureInterval: 0.5))
        // A Stop clicked after the double-click interval is the user's own Stop.
        XCTAssertFalse(protection.ignoresStop(at: sentAt + .seconds(1), inputTime: 100.5, sameGestureInterval: 0.5))
        // Without an input time on either side, the handling-time window still applies.
        XCTAssertFalse(protection.ignoresStop(at: sentAt + .seconds(1)))
        XCTAssertTrue(protection.ignoresStop(at: sentAt + .milliseconds(100)))
        protection.didPressSend(inputTime: nil)
        XCTAssertFalse(protection.ignoresStop(at: sentAt + .seconds(1), inputTime: 100.15, sameGestureInterval: 0.5))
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

    @MainActor
    func testOnlyWatchersThatWaitedForTheTurnCountAsNextTurnWatchers() async throws {
        let taskID = UUID()
        let next = ConversationTurnEvents.watchNextTurn(taskID)
        XCTAssertFalse(ConversationTurnEvents.hasNextTurnWatchers(taskID), "No turn runs yet.")
        ConversationTurnEvents.begin(taskID)
        XCTAssertTrue(next.started())
        XCTAssertTrue(ConversationTurnEvents.hasNextTurnWatchers(taskID), "The waiting watcher joined the turn as it began.")
        ConversationTurnEvents.end(taskID)
        XCTAssertFalse(ConversationTurnEvents.hasNextTurnWatchers(taskID), "The turn's end clears them.")

        // A window following a running turn (its own, or one it opened mid-turn) watches it
        // directly, and doesn't count.
        ConversationTurnEvents.begin(taskID)
        defer { ConversationTurnEvents.end(taskID) }
        let running = try XCTUnwrap(ConversationTurnEvents.watch(taskID))
        XCTAssertFalse(ConversationTurnEvents.hasNextTurnWatchers(taskID))
        _ = running
    }
}
