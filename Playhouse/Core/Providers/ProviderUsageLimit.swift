import Foundation

// A turn that failed because the provider's plan usage limit was reached. Each provider
// reports it through its own protocol (Claude Code's rejected `rate_limit_event` and error
// result, Codex's `usageLimitExceeded` turn error, OpenCode's 429), and all three clients
// throw this one error, so the conversation layer can schedule the task's automatic
// continue for when the limit resets. This file is Foundation-only so the text and reset
// rules can be unit-checked on their own (scripts/unit/provider-usage-limit-tests.swift).

package struct ProviderUsageLimitError: LocalizedError {
    /// The `ConversationProvider` raw value.
    package var provider: String
    package var message: String
    /// When the limit resets, if the provider said so or its message names a time.
    package var resetsAt: Date?

    package init(provider: String, message: String, resetsAt: Date? = nil) {
        self.provider = provider
        self.message = message
        self.resetsAt = resetsAt
    }

    package var errorDescription: String? { message }

    /// The error for a failure whose text is a limit message, with a reset reported by the
    /// provider or else read from the text; nil for any other failure.
    package static func detect(provider: String, text: String, reportedResetsAt: Date? = nil, force: Bool = false, now: Date = .now) -> ProviderUsageLimitError? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard force || ProviderUsageLimitParsing.isLimitMessage(trimmed) else { return nil }
        return ProviderUsageLimitError(
            provider: provider,
            message: trimmed.isEmpty ? "The usage limit was reached." : trimmed,
            resetsAt: reportedResetsAt ?? ProviderUsageLimitParsing.resetDate(fromText: trimmed, now: now)
        )
    }
}

package enum ProviderUsageLimitParsing {
    /// The extra wait after a reset, so a continue doesn't arrive just before the provider lifts the limit.
    package static let continueDelay: TimeInterval = 60

    package static func isLimitMessage(_ text: String) -> Bool {
        let normalized = text.lowercased()
        // Running out of context is a different failure that waiting won't fix.
        if normalized.contains("context window") || normalized.contains("context length") || normalized.contains("prompt is too long") {
            return false
        }
        let phrases = [
            "usage limit", "usage_limit", "rate limit", "rate_limit", "ratelimit", "limit reached",
            "hit your limit", "reached your limit", "limit exceeded", "quota exceeded", "exceeded your current quota",
            "insufficient_quota", "too many requests", "status 429", "http 429", "error 429", "429 too many"
        ]
        return phrases.contains { normalized.contains($0) }
    }

    /// The reset time a limit message names: an epoch after a `|` (Claude Code's older
    /// `usage limit reached|1700000000`), an ISO 8601 timestamp, a relative wait (`try again in
    /// 2 hours 5 minutes`), or a clock time (`resets 3pm (Europe/Berlin)`, `try again at
    /// Dec 3rd, 2026 3:05 PM`). A clock time without a date that has already passed today
    /// means tomorrow.
    package static func resetDate(fromText text: String, now: Date = .now, timeZone: TimeZone = .current) -> Date? {
        if let match = firstMatch(#"\|\s*(\d{10,13})\b"#, in: text),
           let seconds = AgentUsageParsing.timestamp(match[1]) {
            return Date(timeIntervalSince1970: seconds)
        }
        if let match = firstMatch(#"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})"#, in: text),
           let seconds = AgentUsageParsing.timestamp(match[0]) {
            return Date(timeIntervalSince1970: seconds)
        }
        if let wait = relativeWait(in: text) { return now.addingTimeInterval(wait) }
        return clockTime(in: text, now: now, timeZone: timeZone)
    }

    /// Where a continue is scheduled: one minute after the limit resets, and never in the past.
    package static func continueDate(resetsAt: Date, now: Date = .now) -> Date {
        max(resetsAt, now).addingTimeInterval(continueDelay)
    }

    /// The reset of the limit the provider's usage snapshot shows as reached: the latest reset
    /// among live windows at 100%, so every exhausted window has cleared, or the soonest reset
    /// of a snapshot that is rejected without saying which window.
    package static func resetDate(fromSnapshot snapshot: AgentUsageSnapshot?, now: Date = .now) -> Date? {
        guard let snapshot else { return nil }
        let current = now.timeIntervalSince1970
        let effective = snapshot.effective(now: current)
        let exhausted = effective.windows
            .filter { !$0.isReset && ($0.usedPercent ?? 0) >= 100 }
            .compactMap(\.resetsAt)
            .filter { $0 > current }
        if let latest = exhausted.max() { return Date(timeIntervalSince1970: latest) }
        if effective.status == .rejected, let next = effective.nextReset(after: current) {
            return Date(timeIntervalSince1970: next)
        }
        return nil
    }

    /// The Blocked status line for a usage limit: when the task continues, in the local clock
    /// ("at 15:01", "tomorrow at 09:01", "on Thu 3 Dec at 09:01"), or the provider's own message
    /// when the reset isn't known.
    package static func statusMessage(continueAt: Date?, providerMessage: String, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let continueAt else { return providerMessage }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: continueAt)
        let when: String
        if calendar.isDate(continueAt, inSameDayAs: now) {
            when = "at \(time)"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(continueAt, inSameDayAs: tomorrow) {
            when = "tomorrow at \(time)"
        } else {
            formatter.dateFormat = "EEE d MMM"
            when = "on \(formatter.string(from: continueAt)) at \(time)"
        }
        return "\(continuesAutomaticallyPrefix) \(when)."
    }

    package static let continuesAutomaticallyPrefix = "Usage limit reached. Continues automatically"

    // MARK: - Text forms

    private static func relativeWait(in text: String) -> TimeInterval? {
        guard let match = firstMatch(#"(?i)\b(?:try again|retry|resets?|available again)\s+in\s+((?:\d+\s*(?:days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b[\s,]*(?:and\s+)?)+)"#, in: text) else {
            return nil
        }
        var total: TimeInterval = 0
        let units = regex(#"(?i)(\d+)\s*(days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b"#)
        let span = match[1] as NSString
        for result in units.matches(in: span as String, range: NSRange(location: 0, length: span.length)) {
            guard let value = Double(span.substring(with: result.range(at: 1))) else { continue }
            let unit = span.substring(with: result.range(at: 2)).lowercased()
            switch unit.first {
            case "d": total += value * 86_400
            case "h": total += value * 3_600
            case "m": total += value * 60
            default: total += value
            }
        }
        return total > 0 ? total : nil
    }

    private static func clockTime(in text: String, now: Date, timeZone: TimeZone) -> Date? {
        let pattern = #"(?i)\b(?:resets?|try again|available again|retry)(?:\s+(?:at|on))?\s+(?:([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(?:(\d{4}),?\s+)?(?:at\s+)?)?(\d{1,2})(?::(\d{2}))?\s*([ap]\.?m\.?)?(?:\s*\(([^)]+)\))?"#
        guard let match = firstMatch(pattern, in: text), var hour = Int(match[4]) else { return nil }
        let minute = Int(match[5]) ?? 0
        let meridiem = match[6].lowercased().replacingOccurrences(of: ".", with: "")
        // A bare number without a minute or am/pm is not a time ("try again in 5").
        if match[5].isEmpty && meridiem.isEmpty { return nil }
        if meridiem == "pm", hour < 12 { hour += 12 }
        if meridiem == "am", hour == 12 { hour = 0 }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = match[7].isEmpty ? timeZone : TimeZone(identifier: match[7].trimmingCharacters(in: .whitespaces)) ?? timeZone
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        var hasDate = false
        if !match[1].isEmpty, let month = monthNumber(match[1]), let day = Int(match[2]) {
            components.month = month
            components.day = day
            if let year = Int(match[3]) { components.year = year }
            hasDate = true
        }
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard var date = calendar.date(from: components) else { return nil }
        if date <= now {
            if hasDate, match[3].isEmpty, let nextYear = calendar.date(byAdding: .year, value: 1, to: date) {
                date = nextYear
            } else if !hasDate, let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) {
                date = tomorrow
            }
        }
        return date
    }

    private static func monthNumber(_ name: String) -> Int? {
        let prefix = name.prefix(3).lowercased()
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return months.firstIndex(of: prefix).map { $0 + 1 }
    }

    /// The patterns are literals in this file, so a failure to compile one is a programming error.
    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    /// The first match's capture groups as strings, an unmatched group as "".
    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        let string = text as NSString
        guard let result = regex(pattern).firstMatch(in: text, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (0..<result.numberOfRanges).map { index in
            let range = result.range(at: index)
            return range.location == NSNotFound ? "" : string.substring(with: range)
        }
    }
}
