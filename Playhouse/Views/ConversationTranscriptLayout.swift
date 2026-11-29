import Foundation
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
