import Foundation
import XCTest
@testable import PlayhouseCore

/// An activity's start crosses the bridge (ISO 8601 dates) and the transcript store (plain JSON
/// dates) to the millisecond, and reads back equal to the activity that was written, so the
/// window times a call from its real start and saving an unchanged call changes nothing.
final class ConversationActivityCodingTests: XCTestCase {
    private func activity(startedAt: Date?) -> ConversationActivity {
        ConversationActivity(id: "item_1", title: "Running make", detail: "", status: "inProgress", startedAt: startedAt)
    }

    func testStartKeepsMillisecondsAndReadsBackEqual() throws {
        let store = (JSONEncoder(), JSONDecoder())
        let bridge = (BridgeFraming.encoder, BridgeFraming.decoder)
        for _ in 0..<500 {
            let start = Date(timeIntervalSinceReferenceDate: .random(in: 7e8...9e8))
            let original = activity(startedAt: start)
            XCTAssertLessThanOrEqual(abs(try XCTUnwrap(original.startedAt).timeIntervalSince(start)), 0.000_51)
            for (encoder, decoder) in [store, bridge] {
                let data = try encoder.encode(original)
                let decoded = try decoder.decode(ConversationActivity.self, from: data)
                XCTAssertEqual(decoded, original)
                XCTAssertEqual(try decoder.decode(ConversationActivity.self, from: encoder.encode(decoded)), decoded)
                let text = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])["startedAt"] as? String
                XCTAssertNotNil(text?.range(of: #"\.\d{3}Z$"#, options: .regularExpression), "\(text ?? "nil")")
            }
        }
    }

    func testStartsStoredBeforeMillisecondsStillDecode() throws {
        let seconds = 790_000_000.25
        let stored = Data(#"{"id":"item_1","title":"t","detail":"","status":"completed","startedAt":\#(seconds)}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ConversationActivity.self, from: stored).startedAt, Date(timeIntervalSinceReferenceDate: seconds))
        let bridged = Data(#"{"id":"item_1","title":"t","detail":"","status":"completed","startedAt":"2026-01-01T10:00:05Z"}"#.utf8)
        XCTAssertEqual(
            try BridgeFraming.decoder.decode(ConversationActivity.self, from: bridged).startedAt,
            ISO8601DateFormatter().date(from: "2026-01-01T10:00:05Z")
        )
        XCTAssertNil(try JSONDecoder().decode(ConversationActivity.self, from: Data(#"{"id":"i","title":"t","detail":"","status":"s"}"#.utf8)).startedAt)
    }
}
