import Foundation

// Pure-logic checks of the usage payload parsing and reset rules in
// Playhouse/Core/Providers/AgentUsage.swift, compiled with it and run by
// scripts/test-e2e.sh before the bridge suite. The bridge case
// `test_agents_info_shows_provider_usage_and_accounts` covers the same payloads end to end.

@main
struct AgentUsageParsingTests {
    static var failures: [String] = []
    static var checks = 0

    static func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        checks += 1
        if actual != expected { failures.append("\(message): expected \(expected), got \(actual)") }
    }

    static func json(_ text: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(text.utf8))) as! [String: Any]
    }

    static func main() {
        // Claude: the documented event.
        let full = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"five_hour","utilization":0.85,"resetsAt":1900000000,
         "unifiedWindows":{"five_hour":{"utilization":0.85,"resetsAt":1900000000},"seven_day":{"utilization":0.4,"resetsAt":1900500000},"seven_day_opus":{"utilization":12,"resetsAt":1900500000}}}}
        """))
        expect(full?.status, .warning, "allowed_warning maps to warning")
        expect(full?.windows.map(\.id), ["five_hour", "seven_day", "seven_day_opus"], "windows ordered 5h, weekly, model weekly")
        expect(full?.windows.map(\.label), ["5h", "Weekly", "Weekly Opus"], "window labels")
        expect(full?.windows[0].usedPercent, 85, "fractional utilization becomes a percent")
        expect(full?.windows[2].usedPercent, 12, "percent utilization is kept")
        expect(full?.windows[0].resetsAt, 1_900_000_000, "reset time")

        // Claude: only the stable fields.
        let stable = ClaudeRateLimitEvent.parse(json(#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":1900500000000}}"#))
        expect(stable?.status, .rejected, "rejected status")
        expect(stable?.windows.count, 1, "fallback window from rateLimitType")
        expect(stable?.windows.first?.usedPercent, nil, "missing utilization stays unknown")
        expect(stable?.windows.first?.resetsAt, 1_900_500_000, "millisecond reset time is normalised")

        expect(full?.blockingResetsAt, nil, "an event that isn't rejected blocks nothing")
        expect(stable?.blockingResetsAt, 1_900_500_000, "a rejected event's limiting window blocks")

        // Claude: a rejection decides its continue only by the windows that block.
        let sessionBlocked = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":1797163200,"utilization":1.0,
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200,"status":"rejected","surpassedThreshold":1},
           "seven_day":{"utilization":0.62,"resetsAt":1797714000,"status":"allowed_warning","surpassedThreshold":0.5}}}}
        """))
        expect(sessionBlocked?.windows.map(\.resetsAt), [1_797_163_200, 1_797_714_000], "both windows are still shown")
        expect(sessionBlocked?.blockingResetsAt, 1_797_163_200, "a weekly window with capacity doesn't hold back the session's reset")
        let bothBlocked = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":1797163200,
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200,"status":"rejected"},
           "seven_day":{"utilization":1.0,"resetsAt":1797714000,"status":"rejected"}}}}
        """))
        expect(bothBlocked?.blockingResetsAt, 1_797_714_000, "with every window exhausted the latest reset decides")
        let unnamed = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected",
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200},"seven_day":{"utilization":0.62,"resetsAt":1797714000}}}}
        """))
        expect(unnamed?.windows.count, 2, "windows without a status are still shown")
        expect(unnamed?.blockingResetsAt, nil, "a rejection that names no blocking window has no reset")
        let overCap = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","unifiedWindows":[{"type":"seven_day","utilization":1.2,"resetsAt":1797714000}]}}
        """))
        expect(overCap?.blockingResetsAt, nil, "utilization past the cap alone isn't a blocking window")
        let missingReset = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day",
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200,"status":"rejected"},"seven_day":{"utilization":1.0,"status":"rejected"}}}}
        """))
        expect(missingReset?.blockingResetsAt, nil, "a blocking window without a reset leaves the reset unknown")
        let fromBreakdown = ClaudeRateLimitEvent.parse(json("""
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour",
         "unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1797163200,"status":"rejected"}}}}
        """))
        expect(fromBreakdown?.blockingResetsAt, 1_797_163_200, "the limiting window's reset may come from its breakdown")

        // Claude: empty, unknown and malformed fields never throw.
        expect(ClaudeRateLimitEvent.parse(json(#"{"type":"rate_limit_event"}"#)) == nil, true, "event without info is ignored")
        let odd = ClaudeRateLimitEvent.parse(json(#"{"rate_limit_info":{"status":"future_status","rateLimitType":"weird_new_limit","unifiedWindows":[{"type":"five_hour","utilization":"0.5"},"junk",7]}}"#))
        expect(odd?.status, nil, "unknown status is ignored")
        expect(odd?.windows.map(\.id), ["five_hour", "weird_new_limit"], "list-shaped windows and unknown types are kept")
        expect(odd?.windows.last?.label, "Weird New Limit", "unknown type gets a readable label")
        expect(odd?.windows.first?.usedPercent, 50, "numeric strings are accepted")

        // Claude: the get_usage reply, as Claude Code 2.1.309 sends it.
        let usage = ClaudeUsageRead.parse(json("""
        {"subscription_type":"max","rate_limits_available":true,"rate_limits":{
          "five_hour":{"utilization":12.0,"resets_at":"2030-03-17T17:46:40.000Z"},"seven_day":{"utilization":0.5,"resets_at":"2030-03-20T00:00:00Z"},
          "seven_day_opus":null,"seven_day_sonnet":{"utilization":3,"resets_at":null},"tangelo":null,
          "extra_usage":{"is_enabled":true,"monthly_limit":65000,"used_credits":33602,"utilization":51.7,"spend_limit_reached":false},"limits":[]}}
        """))
        expect(usage?.windows.map(\.id), ["five_hour", "seven_day", "seven_day_sonnet", "overage"], "plan windows, then the spend; null windows are left out")
        expect(usage?.windows.map(\.label), ["5h", "Weekly", "Weekly Sonnet", "Spend limit"], "read window labels")
        expect(usage?.windows.map(\.usedPercent), [12, 0.5, 3, 51.7], "get_usage percents are already percents")
        expect(usage?.windows[0].resetsAt, 1_900_000_000, "ISO reset time with fractional seconds")
        expect(usage?.windows.last?.resetsAt, nil, "the spend has no reset time in the reply")
        expect(usage?.limitReached, false, "spend not reached")
        let enterprise = ClaudeUsageRead.parse(json(#"{"rate_limits_available":true,"rate_limits":{"five_hour":null,"extra_usage":{"is_enabled":true,"utilization":100,"spend_limit_reached":true}}}"#))
        expect(enterprise?.windows.map(\.id), ["overage"], "a usage-based plan has only its spend")
        expect(enterprise?.limitReached, true, "a reached spend limit is a reached limit")
        expect(ClaudeUsageRead.parse(json(#"{"rate_limits_available":false,"rate_limits":null}"#)) == nil, true, "no plan usage reads as nothing")
        expect(ClaudeUsageRead.parse(json(#"{"rate_limits":{"extra_usage":{"is_enabled":false,"utilization":null}}}"#)) == nil, true, "disabled extra usage and no windows read as nothing")

        // Codex: a full read with both windows, credits, and a second bucket.
        let read = json("""
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":30,"windowDurationMins":300,"resetsAt":1900000000},
          "secondary":{"usedPercent":62,"windowDurationMins":10080,"resetsAt":1900500000},
          "credits":{"hasCredits":true,"unlimited":false,"balance":"12.50"},"planType":"pro","rateLimitReachedType":null},
         "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":30,"windowDurationMins":300}},
           "codex_spark":{"limitId":"codex_spark","limitName":"Spark","primary":{"usedPercent":5,"windowDurationMins":300,"resetsAt":1900000000}}}}
        """)
        let buckets = CodexRateLimits.parseRead(read)
        expect(buckets.count, 2, "main bucket plus one other")
        expect(buckets[0].windows.map(\.label), ["5h", "Weekly"], "primary and secondary labelled by duration")
        expect(buckets[0].windows.map(\.usedPercent), [30, 62], "used percent")
        expect(buckets[0].credits, AgentUsageCredits(hasCredits: true, unlimited: false, balance: "12.50"), "credits")
        expect(CodexRateLimits.planName(buckets[0].plan), "Pro", "plan name")
        expect(buckets[1].windows.first?.id, "codex_spark.primary", "other buckets are namespaced")
        expect(buckets[1].windows.first?.label, "Spark 5h", "other bucket label names the limit")

        // Codex: a spend-controlled account reports one limit and no rolling windows.
        let spend = CodexRateLimits.parse(json(#"{"limitId":"codex","primary":null,"secondary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":null},"individualLimit":{"limit":"8750","used":"920","remainingPercent":89,"resetsAt":1900000000},"rateLimitReachedType":"rate_limit_reached"}"#))
        expect(spend.windows.map(\.label), ["Spend limit"], "individual limit becomes a window")
        expect(spend.windows.first?.usedPercent, 11, "remaining percent inverts to used")
        expect(spend.limitReached, true, "reached type marks the limit reached")
        expect(CodexRateLimits.parse([:]).windows.isEmpty, true, "empty snapshot has no windows")
        expect(CodexRateLimits.parse(json(#"{"primary":{"windowDurationMins":300}}"#)).windows.isEmpty, true, "a window without usedPercent is skipped")

        // Reset handling: passed reset times read as reset and lift the limit they held.
        let snapshot = AgentUsageSnapshot(
            windows: [
                AgentUsageWindow(id: "five_hour", label: "5h", usedPercent: 100, resetsAt: 1_000),
                AgentUsageWindow(id: "seven_day", label: "Weekly", usedPercent: 40, resetsAt: 9_000),
            ],
            status: .rejected, credits: nil, updatedAt: 500
        )
        let before = snapshot.effective(now: 900)
        expect(before.status, .rejected, "limit stays before the reset")
        expect(before.windows[0].isReset, false, "window not reset yet")
        let after = snapshot.effective(now: 1_000)
        expect(after.windows[0].isReset, true, "window resets exactly at its reset time")
        expect(after.windows[0].usedPercent, 0, "reset window reads empty")
        expect(after.windows[0].resetsAt, nil, "reset window has no reset time")
        expect(after.status, .allowed, "limit lifts once its window reset")
        expect(after.windows[1].usedPercent, 40, "other windows are untouched")
        expect(snapshot.nextReset(after: 900), 1_000, "next reset")
        expect(snapshot.nextReset(after: 9_000), nil, "no reset ahead")
        expect(after.effective(now: 1_100) == after, true, "applying the rules twice changes nothing")
        let warm = AgentUsageSnapshot(windows: [AgentUsageWindow(id: "a", label: "a", usedPercent: 85, resetsAt: 9_000)], status: nil, credits: nil, updatedAt: 0)
        expect(warm.effective(now: 1).status, .warning, "a missing provider status is derived from usage")

        expect(AgentUsageParsing.windowLabel(minutes: 300), "5h", "300 minutes is 5h")
        expect(AgentUsageParsing.windowLabel(minutes: 10_080), "Weekly", "10080 minutes is weekly")
        expect(AgentUsageParsing.windowLabel(minutes: 30), "30m", "short window")
        expect(AgentUsageParsing.windowLabel(minutes: nil), nil, "missing duration")

        if failures.isEmpty {
            print("Agent usage parsing: \(checks) checks passed")
        } else {
            for failure in failures { FileHandle.standardError.write(Data((failure + "\n").utf8)) }
            exit(1)
        }
    }
}
