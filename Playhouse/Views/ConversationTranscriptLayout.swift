import Foundation
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// Streamed text a conversation window has received but not yet applied.
/// A reference, so the scheduled apply and the stream share one buffer without
/// every buffered delta invalidating the view.
@MainActor
package final class PendingStreamedTextDeltas {
    package var messageID: String?
    package var taskID: UUID?
    package var text = ""
    package var isApplyScheduled = false
}

/// The reply a turn is streaming, as it has grown since its message was last written to the
/// conversation's `messages`. Only the reply's own row reads it, so a streamed delta re-renders
/// that row rather than the whole conversation. The row shows this text only while the message's
/// text in `messages` is still `base`; once anything rewrites the message (a history read, say),
/// the rewritten text stands. `messages` therefore lags the screen while a reply streams: code
/// that reads or changes a message's text calls `flushStreamedTextDeltas` first.
@MainActor
@Observable
package final class LiveStreamedReply {
    package private(set) var messageID: String?
    /// The message's text in `messages` when this text grew from it.
    @ObservationIgnored package private(set) var base = ""
    package private(set) var text = ""

    package init() {}

    /// Adds `delta` to the reply, continuing from `current`, the message's text in `messages`,
    /// unless the reply already grew from that text.
    package func append(_ delta: String, messageID: String, current: String) {
        if self.messageID != messageID || base != current {
            self.messageID = messageID
            base = current
            text = current + delta
        } else {
            text += delta
        }
    }

    /// The streamed text of `messageID`, when the reply still grows from its text in `messages`.
    package func text(for messageID: String, current: String) -> String? {
        guard self.messageID == messageID, base == current else { return nil }
        return text
    }

    /// Hands back the grown text to write into `messages`, and stops showing it from here.
    package func commit() -> (messageID: String, base: String, text: String)? {
        guard let messageID else { return nil }
        let committed = (messageID, base, text)
        self.messageID = nil
        base = ""
        text = ""
        return committed
    }
}
