import Foundation

// Pure-logic checks of the usage limit detection and reset rules in
// Playhouse/Core/Providers/ProviderUsageLimit.swift, compiled with it and run by
// scripts/test-e2e.sh before the bridge suite. The bridge cases
// `test_*_usage_limit_auto_continues` cover each provider's protocol path end to end.

@main
struct ProviderUsageLimitTests {
    static var failures: [String] = []
    static var checks = 0

    static func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        checks += 1
        if actual != expected { failures.append("\(message): expected \(expected), got \(actual)") }
    }

    static func main() {
        let utc = TimeZone(identifier: "UTC")!
        // 2026-12-01 10:00:00 UTC.
        let now = Date(timeIntervalSince1970: 1_796_119_200)
        func at(_ hour: Int, _ minute: Int = 0, dayOffset: Int = 0) -> Date {
            now.addingTimeInterval(TimeInterval((hour - 10) * 3600 + minute * 60 + dayOffset * 86_400))
        }
        func reset(_ text: String) -> Date? {
            ProviderUsageLimitParsing.resetDate(fromText: text, now: now, timeZone: utc)
        }

        // Which failures are limits.
        for text in [
            "You've hit your limit · resets 3pm (UTC)",
            "5-hour limit reached ∙ resets 3pm",
            "Claude AI usage limit reached|1796126400",
            "You've hit your usage limit. Upgrade to Pro or try again at 3:05 PM.",
            "Rate limit exceeded. Try again in 2 minutes.",
            "429 Too Many Requests",
            "You exceeded your current quota, please check your plan"
        ] {
            expect(ProviderUsageLimitParsing.isLimitMessage(text), true, "limit message: \(text)")
        }
        for text in [
            "Prompt is too long",
            "The context window limit was reached",
            "Claude Code needs a valid sign-in.",
            "Codex couldn't complete this turn."
        ] {
            expect(ProviderUsageLimitParsing.isLimitMessage(text), false, "not a limit message: \(text)")
        }

        // Reset times in the text.
        expect(reset("You've hit your limit · resets 3pm (UTC)"), at(15), "clock time with am/pm and zone")
        expect(reset("5-hour limit reached ∙ resets 3:30pm"), at(15, 30), "clock time with minutes")
        expect(reset("resets 9am"), at(9, dayOffset: 1), "a clock time already past today means tomorrow")
        expect(reset("resets 12am"), at(0, dayOffset: 1), "midnight")
        expect(reset("Try again at 15:05."), at(15, 5), "24-hour clock time")
        expect(reset("You've hit your usage limit. Upgrade to Pro or try again at 3:05 PM."), at(15, 5), "Codex clock time")
        expect(reset("try again at Dec 3rd, 2026 3:05 PM"), at(15, 5, dayOffset: 2), "clock time with a date")
        expect(reset("resets 3pm (Asia/Tokyo)"), at(6, dayOffset: 1), "the named zone, rolled to the next day")
        expect(reset("Claude AI usage limit reached|1796126400"), Date(timeIntervalSince1970: 1_796_126_400), "epoch after a pipe")
        expect(reset("Usage limit reached|1796126400000"), Date(timeIntervalSince1970: 1_796_126_400), "millisecond epoch after a pipe")
        expect(reset("rate limited until 2026-12-01T12:30:00Z"), at(12, 30), "ISO timestamp")
        expect(reset("Rate limit exceeded. Try again in 2 minutes."), now.addingTimeInterval(120), "relative minutes")
        expect(reset("try again in 2 hours 5 minutes"), now.addingTimeInterval(7_500), "relative hours and minutes")
        expect(reset("Try again in 1 day, 3h and 10m"), now.addingTimeInterval(97_800), "mixed relative units")
        expect(reset("try again in 5"), nil, "a bare number is not a time")
        expect(reset("You've hit your limit"), nil, "no reset time")
        expect(reset("429 Too Many Requests"), nil, "no reset time in a status line")

        // The error carries a reported reset over the text's.
        let reported = Date(timeIntervalSince1970: 1_796_130_000)
        let detected = ProviderUsageLimitError.detect(provider: "claude", text: "You've hit your limit · resets 3pm", reportedResetsAt: reported, now: now)
        expect(detected?.resetsAt, reported, "a reported reset wins over the text")
        expect(detected?.provider, "claude", "provider kept")
        expect(ProviderUsageLimitError.detect(provider: "codex", text: "Something else failed", now: now) == nil, true, "other failures aren't limits")
        expect(ProviderUsageLimitError.detect(provider: "codex", text: "Something else failed", force: true, now: now)?.message, "Something else failed", "a protocol-flagged limit is a limit whatever its text")

        // Continue time.
        expect(ProviderUsageLimitParsing.continueDate(resetsAt: at(15), now: now), at(15, 1), "a minute after the reset")
        expect(ProviderUsageLimitParsing.continueDate(resetsAt: at(9), now: now), at(10, 1), "a reset already past continues in a minute")

        // The Blocked status line, in the local clock.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        func status(_ date: Date?) -> String {
            ProviderUsageLimitParsing.statusMessage(continueAt: date, providerMessage: "You've hit your limit", now: now, calendar: calendar)
        }
        expect(status(at(15, 1)), "Usage limit reached. Continues automatically at 15:01.", "a continue later today")
        expect(status(at(0, 31, dayOffset: 1)), "Usage limit reached. Continues automatically tomorrow at 00:31.", "a continue past midnight")
        expect(status(at(9, 1, dayOffset: 2)), "Usage limit reached. Continues automatically on Thu 3 Dec at 09:01.", "a continue on a later day")
        expect(status(nil), "You've hit your limit", "the provider's message without a reset")
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        expect(ProviderUsageLimitParsing.statusMessage(continueAt: at(15, 1), providerMessage: "", now: now, calendar: tokyo),
               "Usage limit reached. Continues automatically tomorrow at 00:01.", "the time and day follow the local zone")

        // Claude's rejected rate_limit_event through to the continue, as the Claude client and the
        // conversation layer chain them: the event's blocking reset, else the error text's.
        // On 2026-12-13 at 10:30 in Jerusalem the session window resets at 14:00 (12:00 UTC) and
        // the weekly one on 2026-12-19 at 23:00 (21:00 UTC).
        let jerusalem = TimeZone(identifier: "Asia/Jerusalem")!
        var jerusalemCalendar = Calendar(identifier: .gregorian)
        jerusalemCalendar.timeZone = jerusalem
        let limitedAt = Date(timeIntervalSince1970: 1_797_150_600)
        func json(_ text: String) -> [String: Any] {
            (try! JSONSerialization.jsonObject(with: Data(text.utf8))) as! [String: Any]
        }
        func claudeContinue(event: String, text: String) -> Date? {
            let reported = ClaudeRateLimitEvent.parse(json(event))?.blockingResetsAt.map { Date(timeIntervalSince1970: $0) }
            let limit = ProviderUsageLimitError.detect(provider: "claude", text: text, reportedResetsAt: reported, force: true, now: limitedAt)
            return limit?.resetsAt.map { ProviderUsageLimitParsing.continueDate(resetsAt: $0, now: limitedAt) }
        }
        func jerusalemTime(_ date: Date?) -> String {
            guard let date else { return "none" }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = jerusalem
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }
        let sessionThenWeekly = """
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":1797163200,"utilization":1.0,
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200,"status":"rejected"},
           "seven_day":{"utilization":0.62,"resetsAt":1797714000,"status":"allowed_warning"}}}}
        """
        let sessionContinue = claudeContinue(event: sessionThenWeekly, text: "Claude Code couldn't complete the request.")
        expect(jerusalemTime(sessionContinue), "2026-12-13 14:01", "a blocked session with weekly capacity continues a minute after the session resets")
        expect(ProviderUsageLimitParsing.statusMessage(continueAt: sessionContinue, providerMessage: "", now: limitedAt, calendar: jerusalemCalendar),
               "Usage limit reached. Continues automatically at 14:01.", "the status line names the session's continue")
        let ambiguous = """
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected",
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200},"seven_day":{"utilization":0.62,"resetsAt":1797714000}}}}
        """
        expect(jerusalemTime(claudeContinue(event: ambiguous, text: "You've hit your limit · resets 2pm (Asia/Jerusalem)")), "2026-12-13 14:01",
               "an event naming no blocking window leaves the reset to the error text")
        expect(jerusalemTime(claudeContinue(event: ambiguous, text: "You've hit your limit")), "none",
               "no blocking window and no reset in the text leaves the reset unknown for the usage snapshot")
        let bothExhausted = """
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":1797163200,
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200,"status":"rejected"},
           "seven_day":{"utilization":1.0,"resetsAt":1797714000,"status":"rejected"}}}}
        """
        expect(jerusalemTime(claudeContinue(event: bothExhausted, text: "You've hit your limit · resets 2pm (Asia/Jerusalem)")), "2026-12-19 23:01",
               "with both windows exhausted the turn continues a minute after the later, weekly reset")

        // The usage snapshot as the last source.
        let current = now.timeIntervalSince1970
        let exhausted = AgentUsageSnapshot(windows: [
            AgentUsageWindow(id: "five_hour", label: "5h", usedPercent: 100, resetsAt: current + 3_600),
            AgentUsageWindow(id: "seven_day", label: "Weekly", usedPercent: 100, resetsAt: current + 86_400),
            AgentUsageWindow(id: "seven_day_opus", label: "Weekly Opus", usedPercent: 40, resetsAt: current + 7_200)
        ], updatedAt: current)
        expect(ProviderUsageLimitParsing.resetDate(fromSnapshot: exhausted, now: now), now.addingTimeInterval(86_400), "the latest exhausted window's reset")
        let rejected = AgentUsageSnapshot(windows: [
            AgentUsageWindow(id: "five_hour", label: "5h", resetsAt: current + 1_800)
        ], status: .rejected, updatedAt: current)
        expect(ProviderUsageLimitParsing.resetDate(fromSnapshot: rejected, now: now), now.addingTimeInterval(1_800), "a rejected snapshot's next reset")
        let fine = AgentUsageSnapshot(windows: [
            AgentUsageWindow(id: "five_hour", label: "5h", usedPercent: 20, resetsAt: current + 1_800)
        ], status: .allowed, updatedAt: current)
        expect(ProviderUsageLimitParsing.resetDate(fromSnapshot: fine, now: now), nil, "no reset when nothing is exhausted")
        let past = AgentUsageSnapshot(windows: [
            AgentUsageWindow(id: "five_hour", label: "5h", usedPercent: 100, resetsAt: current - 60)
        ], updatedAt: current - 3_600)
        expect(ProviderUsageLimitParsing.resetDate(fromSnapshot: past, now: now), nil, "a window that already reset isn't a limit")
        expect(ProviderUsageLimitParsing.resetDate(fromSnapshot: nil, now: now), nil, "no snapshot")

        if failures.isEmpty {
            print("provider-usage-limit-tests: \(checks) checks passed")
        } else {
            for failure in failures { print("FAIL: \(failure)") }
            print("provider-usage-limit-tests: \(failures.count) of \(checks) checks failed")
            exit(1)
        }
    }
}
