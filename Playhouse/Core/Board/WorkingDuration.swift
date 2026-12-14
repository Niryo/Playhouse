import Foundation

/// The running time a task card shows ("45s", "12m", "3h 5m", "2d 4h"), and when it next reads
/// differently, so the card's clock wakes only for a change rather than every second.
package enum WorkingDuration {
    package static func short(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds))s" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h\(minutes % 60 == 0 ? "" : " \(minutes % 60)m")" }
        let days = hours / 24
        return "\(days)d\(hours % 24 == 0 ? "" : " \(hours % 24)h")"
    }

    /// How long until `short(seconds)` changes: the next second under a minute, then the next
    /// minute, then (past a day) the next hour.
    package static func secondsToNextChange(_ seconds: TimeInterval) -> TimeInterval {
        let step: TimeInterval = seconds < 60 ? 1 : seconds < 86_400 ? 60 : 3_600
        return ((seconds / step).rounded(.down) + 1) * step - seconds
    }

    /// The first date after `date` at which a card running since `workingSince`, after
    /// `workedSeconds` of earlier runs, reads differently: its running time or its total,
    /// whichever changes first. Without a start the running time stays at zero and never changes.
    package static func nextChange(after date: Date, workingSince: Double?, workedSeconds: Double) -> Date {
        guard let workingSince else { return .distantFuture }
        let active = max(0, date.timeIntervalSince1970 - workingSince)
        var wait = secondsToNextChange(active)
        if workedSeconds > 0 { wait = min(wait, secondsToNextChange(workedSeconds + active)) }
        // A hair past the boundary, so the text read then is already the new one.
        return date.addingTimeInterval(wait + 0.001)
    }
}
