import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases37.swift.
extension LinuxUIFixture {
    static let usageLimitContinueMessage = "Playhouse: the usage limit has reset. Continue the task from where you stopped."
    static let usageLimitDraft = "My own draft, typed while the task waited."

    /// The Blocked status line for a continue at `continueAt`, in the local clock.
    func usageLimitStatus(_ continueAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: continueAt)
        let calendar = Calendar.current
        let when: String
        if calendar.isDateInToday(continueAt) {
            when = "at \(time)"
        } else if calendar.isDateInTomorrow(continueAt) {
            when = "tomorrow at \(time)"
        } else {
            formatter.dateFormat = "EEE d MMM"
            when = "on \(formatter.string(from: continueAt)) at \(time)"
        }
        return "Usage limit reached. Continues automatically \(when)."
    }

    /// The window side of a usage limit: the Blocked header says when the task continues, a
    /// draft typed meanwhile stays in the composer, and the tick's automatic continue appears as
    /// a message from Playhouse while the draft is still there.
    func assertUsageLimitContinuesInWindow(taskID: String, title: String, environment: [String: String], sendLimited: () throws -> Void) throws {
        try sendLimited()
        try waitForStatus(taskID, "Blocked")
        let blocked = try taskRecord(id: taskID) ?? [:]
        guard let continueAt = scheduleDate(blocked["limitContinueAt"] as? String) else {
            throw LinuxUITestFailure(message: "The task holds its automatic continue: \(blocked)")
        }
        try assert(blocked["schedule"] == nil || blocked["schedule"] is NSNull, "The continue is not a schedule the user set.")

        let expectedStatus = usageLimitStatus(continueAt)
        try assert(blocked["statusMessage"] as? String == expectedStatus, "The status line says a minute after the reset, in the local clock: \(blocked)")
        try openTask(named: title)
        _ = try waitFor("task-status-message", timeout: .seconds(15)) {
            $0.label == expectedStatus || $0.value == expectedStatus
        }
        try replaceText(in: waitFor("message-composer", timeout: .seconds(15)), with: Self.usageLimitDraft)
        try waitUntil(timeout: .seconds(10), "The typed draft is saved.") {
            try taskRecord(id: taskID)?["savedPrompt"] as? String == Self.usageLimitDraft
        }
        try assert(try waitFor("schedule-task-button").value == "Off", "The continue doesn't show as the composer's schedule.")
        try attach("Blocked by the usage limit with the time it continues and the user's draft")
        try attach("Status line with the automatic continue time", elementID: "task-status-message")

        let early = try cli(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(-600))], extraEnvironment: environment)
        try assert((early["continued"] as? [String])?.isEmpty == true, "Nothing continues before the limit resets.")
        let due = try cli(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(120))], extraEnvironment: environment)
        try assert(due["continued"] as? [String] == [taskID], "The due continue fires: \(due)")

        try waitUntil(timeout: .seconds(60), "The continued turn finishes.") {
            ["Review", "Waiting Response"].contains(try taskRecord(id: taskID)?["status"] as? String ?? "")
        }
        let automatic = try assertAutomaticMessageBubble(taskID: taskID, containing: Self.usageLimitContinueMessage)
        _ = automatic
        try assert(try waitFor("message-composer").label == Self.usageLimitDraft, "The draft is still in the composer.")
        let continued = try taskRecord(id: taskID) ?? [:]
        try assert(continued["savedPrompt"] as? String == Self.usageLimitDraft, "The draft is still saved.")
        try assert(continued["limitContinueAt"] == nil || continued["limitContinueAt"] is NSNull, "Firing clears the continue.")
        try attach("The automatic continue ran with the draft still in the composer")
    }

    // case-contract: test_claude_usage_limit_auto_continues | A Claude turn that Claude Code rejects for the plan's usage limit (a rejected rate_limit_event with its reset, then an error result) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the reported reset, shown as limitContinueAt in task get. It is not a user schedule: schedule list leaves it out and the task has no schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the same session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    func test_claude_usage_limit_auto_continues() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-usage-limit")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] ?? ""
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try createTask("Claude usage limit")
        _ = try cli(["conversation", "provider", taskID, "set", "claude", "--keep-default"], extraEnvironment: environment)
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "Claude usage limit", environment: environment) {
            // No limit phrase in the result: only the rejected rate_limit_event marks it a usage limit.
            let limit: [String: Any] = ["resetsAt": Int(Date().timeIntervalSince1970) + 7200, "result": "Claude Code couldn't complete the request."]
            try JSONSerialization.data(withJSONObject: limit).write(to: URL(fileURLWithPath: executable + ".usage-limit"))
            _ = try runCLI(["conversation", "send", taskID, "--message", "Refactor the parser."], expectedStatus: 1, extraEnvironment: environment)
        }
        let prompts = fixtureHistoryTurns(URL(fileURLWithPath: executable)).compactMap { $0["userText"] as? String }
        try assert(prompts.contains { $0.contains(Self.usageLimitContinueMessage) }, "The continue reaches Claude.")
    }

    // case-contract: test_codex_usage_limit_auto_continues | A Codex turn that stops on the plan's usage limit (a non-retried error notification and a failed turn/completed carrying codexErrorInfo usageLimitExceeded, whose message says "try again at" a clock time) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after that time, read from the message. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message on the task's Codex thread, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. A continue whose turn can't start (Codex is gone when it fires) leaves the task Blocked saying the automatic continue couldn't start, with no continue pending and the draft untouched. A turn the limit stops while no daemon follows it is blocked, with a continue a minute after the reset, by the daemon that reattaches to it. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer, and after a continue that can't start the header says so.
    func test_codex_usage_limit_auto_continues() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-ui-usage-limit-success")
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try createTask("Codex usage limit")
        _ = try cli(["conversation", "provider", taskID, "set", "codex", "--keep-default"])
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "Codex usage limit", environment: environment) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "h:mm a"
            // No limit phrase in the message: only codexErrorInfo marks it a usage limit.
            let message = "Upgrade to Pro or try again at \(formatter.string(from: Date().addingTimeInterval(7200)))."
            try Data(message.utf8).write(to: URL(fileURLWithPath: executable.path + ".usage-limit"))
            _ = try runCLI(["conversation", "send", taskID, "--message", "Refactor the parser."], expectedStatus: 1, extraEnvironment: environment)
        }

        // A continue whose turn can't start (Codex is gone when it fires) says so in the header.
        try Data("Upgrade to Pro or try again at 11:59 PM.".utf8).write(to: URL(fileURLWithPath: executable.path + ".usage-limit"))
        _ = try runCLI(["conversation", "send", taskID, "--message", "Keep going."], expectedStatus: 1, extraEnvironment: environment)
        guard let continueAt = scheduleDate(try taskRecord(id: taskID)?["limitContinueAt"] as? String) else {
            throw LinuxUITestFailure(message: "The second limit holds a continue.")
        }
        func statusText() -> String {
            guard let status = try? query("task-status-message") else { return "" }
            return status.label.isEmpty ? (status.value ?? "") : status.label
        }
        try waitUntil(timeout: .seconds(15), "The header shows the new continue time.") { statusText() == usageLimitStatus(continueAt) }
        var missing = environment
        missing["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = "none"
        let fired = try cli(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(120))], extraEnvironment: missing)
        try assert(fired["continued"] as? [String] == [taskID], "The due continue fires: \(fired)")
        try waitUntil(timeout: .seconds(30), "The header stops promising a continue that couldn't start.") {
            statusText().hasPrefix("Usage limit reached. The automatic continue couldn't start: ")
        }
        let failed = try taskRecord(id: taskID) ?? [:]
        try assert(failed["status"] as? String == "Blocked", "The task stays Blocked.")
        try assert(failed["limitContinueAt"] as? String == nil, "No continue is pending after it failed.")
        try assert(try waitFor("message-composer").label == Self.usageLimitDraft, "The draft is still in the composer.")
        try attach("Status line after an automatic continue couldn't start", elementID: "task-status-message")
    }

    // case-contract: test_opencode_usage_limit_auto_continues | An OpenCode turn whose model request fails with a 429 rate limit (session.execution.failed with a Retry-After header of two hours) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the header's reset. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the task's OpenCode session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    func test_opencode_usage_limit_auto_continues() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-usage-limit")
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try createTask("OpenCode usage limit")
        _ = try cli(["conversation", "provider", taskID, "set", "opencode", "--keep-default"], extraEnvironment: environment)
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "OpenCode usage limit", environment: environment) {
            _ = try runCLI(["conversation", "send", taskID, "--message", "[[usage-limit]] Refactor the parser."], expectedStatus: 1, extraEnvironment: environment)
        }
    }

    // case-contract: test_usage_limit_continue_skips_unblocked_task | A usage limit whose reset Playhouse can't learn (a Claude limit message with no reset, no rate_limit_event and no usage snapshot) leaves the task Blocked with the provider's own message and no continue. With a known reset, a turn the user sends meanwhile, here after switching the model, clears the pending continue, and a tick after the reset sends nothing. When the user instead moves the Blocked task (to Review), the continue still comes due but the task is no longer Blocked by that limit, so the tick reports it skipped, clears it, and sends no turn. In the window the Blocked task first shows the provider's message; after the limit with a reset it shows when it continues, and once the user has continued on another model the status line no longer mentions the automatic continue and the tick adds no automatic message.
    func test_usage_limit_continue_skips_unblocked_task() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-usage-limit-skip")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = URL(fileURLWithPath: environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] ?? "")
        func writeLimit(resetsAt: Int?, _ result: String) throws {
            let limit: [String: Any] = ["resetsAt": resetsAt.map { $0 as Any } ?? NSNull(), "result": result]
            try JSONSerialization.data(withJSONObject: limit).write(to: URL(fileURLWithPath: executable.path + ".usage-limit"))
        }
        func statusText() -> String {
            guard let status = try? query("task-status-message") else { return "" }
            return status.label.isEmpty ? (status.value ?? "") : status.label
        }
        func promptCount() -> Int { fixtureHistoryTurns(executable).count }
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try createTask("Usage limit skip")
        _ = try cli(["conversation", "provider", taskID, "set", "claude", "--keep-default"], extraEnvironment: environment)

        // No reset anywhere: the provider's own message, and no continue.
        try writeLimit(resetsAt: nil, "You've hit your limit")
        _ = try runCLI(["conversation", "send", taskID, "--message", "Start the work."], expectedStatus: 1, extraEnvironment: environment)
        try openTask(named: "Usage limit skip")
        try waitUntil(timeout: .seconds(15), "Without a reset the header shows the provider's message.") { statusText() == "You've hit your limit" }
        try assert(try taskRecord(id: taskID)?["limitContinueAt"] as? String == nil, "Without a reset Playhouse doesn't continue on its own.")
        try attach("Usage limit without a known reset")
        try attach("Status line with the provider's message", elementID: "task-status-message")

        // A known reset, then the user continues on another model.
        try writeLimit(resetsAt: Int(Date().timeIntervalSince1970) + 3600, "You've hit your limit · resets 3pm")
        _ = try runCLI(["conversation", "send", taskID, "--message", "Try again."], expectedStatus: 1, extraEnvironment: environment)
        guard let continueAt = scheduleDate(try taskRecord(id: taskID)?["limitContinueAt"] as? String) else {
            throw LinuxUITestFailure(message: "The limit with a reset holds a continue.")
        }
        let expectedStatus = usageLimitStatus(continueAt)
        try waitUntil(timeout: .seconds(15), "With a reset the header says when the task continues: \(expectedStatus)") {
            statusText() == expectedStatus
        }
        try attach("Usage limit with the automatic continue time")
        try attach("Status line with the automatic continue time", elementID: "task-status-message")
        _ = try cli(["conversation", "model", taskID, "set", "sonnet"], extraEnvironment: environment)
        _ = try cli(["conversation", "send", taskID, "--message", "Continue on Sonnet."], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(15), "Once the user continued, the status line no longer mentions the automatic continue.") {
            !statusText().contains("Continues automatically")
        }
        try assert(try taskRecord(id: taskID)?["limitContinueAt"] as? String == nil, "The user's own turn clears the pending continue.")
        let prompts = promptCount()
        let late = try cli(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(120))], extraEnvironment: environment)
        try assert((late["continued"] as? [String])?.isEmpty == true && (late["skipped"] as? [String])?.isEmpty == true, "Nothing is left to continue: \(late)")
        Thread.sleep(forTimeInterval: 2)
        try assert(promptCount() == prompts, "No second turn is sent.")
        try assert(try queryAll("playhouse-message-*").isEmpty, "The tick adds no automatic message.")
        try attach("Continued on another model, with no automatic continue")

        // A continue still recorded when the task left that Blocked status is skipped.
        try writeLimit(resetsAt: Int(Date().timeIntervalSince1970) + 3600, "You've hit your limit · resets 3pm")
        _ = try runCLI(["conversation", "send", taskID, "--message", "One more step."], expectedStatus: 1, extraEnvironment: environment)
        guard let secondContinueAt = scheduleDate(try taskRecord(id: taskID)?["limitContinueAt"] as? String) else {
            throw LinuxUITestFailure(message: "The second limit holds a continue.")
        }
        _ = try cli(["task", "move", taskID, "Review"], extraEnvironment: environment)
        try assert(try taskRecord(id: taskID)?["limitContinueAt"] as? String != nil, "Moving the task leaves the continue for the tick to judge.")
        let skippedPrompts = promptCount()
        let skipped = try cli(["schedule", "tick", "--now", scheduleISO(secondContinueAt.addingTimeInterval(120))], extraEnvironment: environment)
        try assert(skipped["skipped"] as? [String] == [taskID], "A task no longer Blocked by the limit is skipped: \(skipped)")
        try assert((skipped["continued"] as? [String])?.isEmpty == true, "A skipped continue doesn't fire.")
        let after = try taskRecord(id: taskID) ?? [:]
        try assert(after["status"] as? String == "Review", "The task stays in Review.")
        try assert(after["limitContinueAt"] as? String == nil, "A skipped continue is cleared.")
        Thread.sleep(forTimeInterval: 2)
        try assert(promptCount() == skippedPrompts, "A skipped continue sends no turn.")
        try assert(try queryAll("playhouse-message-*").isEmpty, "A skipped continue adds no automatic message.")
    }
}

extension LinuxUIFixture {
    static let cases37: [String: LinuxUICase] = [
        "test_claude_usage_limit_auto_continues": { try $0.test_claude_usage_limit_auto_continues() },
        "test_codex_usage_limit_auto_continues": { try $0.test_codex_usage_limit_auto_continues() },
        "test_opencode_usage_limit_auto_continues": { try $0.test_opencode_usage_limit_auto_continues() },
        "test_usage_limit_continue_skips_unblocked_task": { try $0.test_usage_limit_continue_skips_unblocked_task() },
    ]
}
