import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases37.swift.
extension LinuxUIFixture {
    static let usageLimitContinueMessage = "Playhouse: the usage limit has reset. Continue the task from where you stopped."
    static let usageLimitDraft = "My own draft, typed while the task waited."

    /// A rejection by the 5-hour session window while the weekly window, which resets later,
    /// still has capacity, with the per-window breakdown Claude Code sends.
    static func claudeSessionLimitInfo(sessionResetsAt: Int, weeklyResetsAt: Int) -> [String: Any] {
        [
            "status": "rejected", "rateLimitType": "five_hour", "resetsAt": sessionResetsAt, "utilization": 1.0,
            "unifiedWindows": [
                "five_hour": ["utilization": 1.0, "resetsAt": sessionResetsAt, "status": "rejected", "surpassedThreshold": 1],
                "seven_day": ["utilization": 0.62, "resetsAt": weeklyResetsAt, "status": "allowed_warning", "surpassedThreshold": 0.5],
            ],
        ]
    }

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
    /// a message from Playhouse while the draft is still there. With `expectedContinueAt`, the
    /// continue is at that time.
    func assertUsageLimitContinuesInWindow(
        taskID: String, title: String, environment: [String: String], expectedContinueAt: Date? = nil, sendLimited: () throws -> Void
    ) throws {
        try sendLimited()
        try waitForStatus(taskID, "Blocked")
        let blocked = try taskRecord(id: taskID) ?? [:]
        guard let continueAt = scheduleDate(blocked["limitContinueAt"] as? String) else {
            throw LinuxUITestFailure(message: "The task holds its automatic continue: \(blocked)")
        }
        if let expectedContinueAt {
            try assert(abs(continueAt.timeIntervalSince(expectedContinueAt)) <= 1,
                       "The continue is a minute after the reset of the window that blocks: \(continueAt) vs \(expectedContinueAt)")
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

    // case-contract: test_claude_usage_limit_auto_continues | A Claude turn that Claude Code rejects for the plan's usage limit (a rejected rate_limit_event naming the 5-hour session window as the limiting one, whose per-window breakdown also shows a weekly window with capacity that resets days later, then an error result) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the blocking session window's reset, not the weekly window's, shown as limitContinueAt in task get. It is not a user schedule: schedule list leaves it out and the task has no schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the same session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    func test_claude_usage_limit_auto_continues() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-usage-limit")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] ?? ""
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try createTask("Claude usage limit")
        _ = try cli(["conversation", "provider", taskID, "set", "claude", "--keep-default"], extraEnvironment: environment)
        // The 5-hour session window blocks; the weekly one, which resets days later, still has capacity.
        let sessionResetsAt = Int(Date().timeIntervalSince1970) + 7200
        let weeklyResetsAt = sessionResetsAt + 6 * 86_400
        let expectedContinueAt = Date(timeIntervalSince1970: TimeInterval(sessionResetsAt + 60))
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "Claude usage limit", environment: environment, expectedContinueAt: expectedContinueAt) {
            // No limit phrase in the result: only the rejected rate_limit_event marks it a usage limit.
            let limit: [String: Any] = [
                "resetsAt": sessionResetsAt, "result": "Claude Code couldn't complete the request.",
                "rateLimitInfo": Self.claudeSessionLimitInfo(sessionResetsAt: sessionResetsAt, weeklyResetsAt: weeklyResetsAt),
            ]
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

// MARK: - Suggested next prompts

extension LinuxUIFixture {
    static let nativePromptSuggestion = "Run the fixture tests next"
    static let inlinePromptSuggestion = "Add a regression test for this"
    static let generatedPromptSuggestion = "Show me the generated diff"
    static let promptSuggestionDraft37 = "My own follow-up"
    static let promptSuggestionComment37 = "Unsent note"

    /// Creates a task on `provider`, opens it, and sends `message` from the composer.
    func openTaskAndSend37(title: String, provider: String, message: String, environment: [String: String]) throws -> String {
        let taskID = try createTask(title)
        _ = try cli(["conversation", "provider", taskID, "set", provider, "--keep-default"], extraEnvironment: environment)
        try openTask(named: title)
        try sendFromComposer(message)
        return taskID
    }

    func storedPromptSuggestion37(_ taskID: String) -> [String: Any]? {
        (try? runCLI(["conversation", "suggestion", taskID]))?["result"] as? [String: Any]
    }

    /// The chip once it shows `text`, after the turn that suggested it ended.
    @discardableResult
    func waitForPromptSuggestionChip37(_ text: String, timeout: Duration = .seconds(40)) throws -> AccessibleElement {
        try waitFor("prompt-suggestion-chip", timeout: timeout) { $0.label.contains(text) || $0.name.contains(text) }
    }

    func historyTexts37(_ taskID: String) throws -> [String] {
        ((try cli(["conversation", "history", taskID]))["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    // case-contract: test_prompt_suggestion_claude_native | A Claude task's turn launches Claude Code with --prompt-suggestions, and the prompt_suggestion Claude Code reports a moment after the turn's result becomes the task's suggested next prompt, with source native and the finished turn's ID, without any fallback call. `conversation suggestion --send` sends exactly that text as the next user message through the normal send path, and the next turn's own suggestion replaces it under the new turn's ID. A draft and an unsent comment saved before `--send` stay the task's saved prompt and pending comment and are not sent with the suggestion, and a typed `conversation send` replaces the suggestion it answered with its own turn's. In the visible UI the suggestion shows as a chip above the composer once the turn ends and stays while the user types and leaves an unsent comment; clicking it sends only the suggestion as the user's message and leaves the typed text in the composer and the comment unsent, the chip is gone while that turn runs, and sending the typed text afterwards sends the comment with it and clears the next chip too.
    func test_prompt_suggestion_claude_native() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-suggestions")
        let executable = URL(fileURLWithPath: environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] ?? "")
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend37(title: "Claude suggestion", provider: "claude", message: "Tell me a very short dog story.", environment: environment)
        try waitForPromptSuggestionChip37(Self.nativePromptSuggestion)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "native", "The chip shows Claude's own suggestion.")
        try attach("Claude's suggested next prompt above the composer")
        try attach("Suggested next prompt chip", elementID: "prompt-suggestion-chip")

        // The chip stays while the user types, and clicking it sends only the suggestion.
        try replaceText(in: waitFor("message-composer"), with: Self.promptSuggestionDraft37)
        Thread.sleep(forTimeInterval: 1)
        try waitForPromptSuggestionChip37(Self.nativePromptSuggestion, timeout: .seconds(5))
        try attach("The chip stays above the user's typed text")

        // An unsent comment on the answer waits for the typed send too.
        _ = try waitFor("assistant-message-*", timeout: .seconds(10))
        let answer = try queryAll("assistant-message-*").last
        try click(try unwrap(answer, "The agent's answer shows."))
        try keys("ctrl+a")
        try addCommentFromSelection(Self.promptSuggestionComment37)
        try waitUntil(timeout: .seconds(10), "The comment is saved as unsent.") {
            (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 1
        }
        try assert(try query("prompt-suggestion-chip") != nil, "The chip stays while a comment is unsent.")
        try attach("The chip stays with typed text and an unsent comment")
        // The comment's row in the composer moved the chip up; click it where it is now.
        let movedChip = try waitForPromptSuggestionChip37(Self.nativePromptSuggestion, timeout: .seconds(5))

        let promptsBefore = fixtureHistoryTurns(executable).count
        // The fixture holds the sent turn as it starts, so the chip is checked while that turn runs.
        FileManager.default.createFile(atPath: executable.path + ".launch-pause", contents: Data())
        defer { try? FileManager.default.removeItem(atPath: executable.path + ".launch-pause") }
        try click(movedChip)
        try waitUntil(timeout: .seconds(15), "The sent turn starts.") { FileManager.default.fileExists(atPath: executable.path + ".launch-ready") }
        try waitForAbsence("prompt-suggestion-chip", timeout: .seconds(5))
        Thread.sleep(forTimeInterval: 1)
        try assert(try query("prompt-suggestion-chip") == nil, "No chip shows while the sent turn runs.")
        try assert(try waitFor("message-composer").label == Self.promptSuggestionDraft37, "The typed text stays in the composer.")
        try attach("The suggestion's turn runs with the typed text still in the composer")
        try? FileManager.default.removeItem(atPath: executable.path + ".launch-pause")
        FileManager.default.createFile(atPath: executable.path + ".launch-release", contents: Data())
        try waitUntil(timeout: .seconds(30), "Clicking the chip sends the suggestion to Claude.") {
            fixtureHistoryTurns(executable).dropFirst(promptsBefore).contains { ($0["userText"] as? String ?? "").hasSuffix(Self.nativePromptSuggestion) }
        }
        try assert(!fixtureHistoryTurns(executable).dropFirst(promptsBefore).contains { ($0["userText"] as? String ?? "").contains(Self.promptSuggestionDraft37) },
                   "The typed text is not sent with the suggestion.")
        try assert(!fixtureHistoryTurns(executable).dropFirst(promptsBefore).contains {
            let text = $0["userText"] as? String ?? ""
            return text.contains(Self.promptSuggestionComment37) || text.contains("playhouse-comment-context")
        }, "The unsent comment is not sent with the suggestion.")
        try assert(try taskRecord(id: taskID)?["pendingCommentCount"] as? Int == 1, "The comment stays unsent after the suggestion goes.")
        try waitUntil(timeout: .seconds(30), "The suggestion is the user's next message in the transcript.") {
            try historyTexts37(taskID).contains(Self.nativePromptSuggestion)
        }
        _ = try waitFor("user-message-*", containing: Self.nativePromptSuggestion, timeout: .seconds(15))
        try attach("The suggestion sent as the user's message")

        // The suggestion's turn suggests again; sending the typed text clears that chip too.
        try waitForPromptSuggestionChip37(Self.nativePromptSuggestion)
        try assert(try waitFor("message-composer").label == Self.promptSuggestionDraft37, "The typed text is still in the composer.")
        for marker in [".launch-ready", ".launch-release"] { try? FileManager.default.removeItem(atPath: executable.path + marker) }
        FileManager.default.createFile(atPath: executable.path + ".launch-pause", contents: Data())
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The typed turn starts.") { FileManager.default.fileExists(atPath: executable.path + ".launch-ready") }
        try waitForAbsence("prompt-suggestion-chip", timeout: .seconds(5))
        try assert(try waitFor("message-composer").label.isEmpty, "The typed text is sent from the composer.")
        try attach("No chip while the typed message's turn runs")
        try? FileManager.default.removeItem(atPath: executable.path + ".launch-pause")
        FileManager.default.createFile(atPath: executable.path + ".launch-release", contents: Data())
        try waitUntil(timeout: .seconds(30), "The typed send carries the comment the suggestion left unsent.") {
            fixtureHistoryTurns(executable).contains {
                let text = $0["userText"] as? String ?? ""
                return text.contains(Self.promptSuggestionDraft37) && text.contains(Self.promptSuggestionComment37)
            }
        }
        try waitUntil(timeout: .seconds(10), "The typed send sends the comment.") {
            (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 0
        }
    }

    // case-contract: test_prompt_suggestion_edit_into_draft | `conversation suggestion --edit` puts the task's suggested next prompt in the composer draft without sending it: with no draft the task's saved prompt becomes the suggestion's text as an unsent draft, no turn starts and the suggestion stays. With a typed draft `--edit` fails with draft_exists and leaves the draft as it was, and `--edit --replace-draft` replaces the draft's text with the suggestion and keeps its image. With no suggestion `--edit` fails with no_suggestion, and an unknown task is rejected. Editing is Playhouse-owned and provider neutral (the suggestion and the draft are stored the same way for every provider), so one representative provider (Claude) covers it. In the visible UI the chip has an edit button beside its send arrow. With an empty composer clicking it puts the suggestion in the composer without sending it, and the draft is saved. With typed text it first asks whether to replace the draft: Keep Draft leaves the typed text, and Replace puts the suggestion in the composer and saves it as the draft. Nothing is sent until the user changes the text and sends it, which sends the edited text as the user's message.
    func test_prompt_suggestion_edit_into_draft() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-suggestion-edit")
        let executable = URL(fileURLWithPath: try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]))
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend37(title: "Edit a suggestion", provider: "claude", message: "Tell me a very short dog story.", environment: environment)
        let suggestion = Self.nativePromptSuggestion
        let chip = try waitForPromptSuggestionChip37(suggestion)
        let editID = "prompt-suggestion-edit-button"
        let edit = try waitFor(editID)
        try assert(edit.name == "Edit suggested prompt", "The edit button has a readable label.")
        try assert(abs(edit.midY - chip.midY) < 4 && edit.left >= chip.right - 2, "Edit follows Send in the chip row.")
        try attach("Suggestion chip with its edit button")
        try attach("Edit suggested prompt", elementID: editID)
        let before = fixtureHistoryTurns(executable).count
        func checkDraft(_ text: String) throws {
            try waitUntil(timeout: .seconds(5), "The composer and persisted draft match.") {
                try self.query("message-composer")?.label == text && self.taskRecord(id: taskID)?["savedPrompt"] as? String == text
            }
        }
        let keep = "keep-draft-for-suggestion-button"
        let replace = "replace-draft-with-suggestion-button"
        try click(edit)
        try checkDraft(suggestion)
        try assert(try query(keep) == nil && query(replace) == nil, "An empty composer needs no confirmation.")
        try waitForPromptSuggestionChip37(suggestion, timeout: .seconds(5))
        try assert(fixtureHistoryTurns(executable).count == before, "Editing sends nothing.")
        try attach("Suggestion in the composer")
        try replaceText(in: waitFor("message-composer"), with: Self.promptSuggestionDraft37)
        try checkDraft(Self.promptSuggestionDraft37)
        try click(waitFor(editID))
        _ = try waitFor(keep)
        _ = try waitFor(replace)
        try assert(windowShows("Replace your draft?"), "Editing over text asks before replacing it.")
        try attach("Replace your draft confirmation")
        try click(waitFor(keep))
        try waitForAbsence(keep, timeout: .seconds(5))
        Thread.sleep(forTimeInterval: 1)
        try checkDraft(Self.promptSuggestionDraft37)
        try click(waitFor(editID))
        try click(waitFor(replace))
        try checkDraft(suggestion)
        try attach("Replaced draft")
        try assert(fixtureHistoryTurns(executable).count == before, "Replacing sends nothing.")
        let edited = suggestion + " and report any failures"
        try replaceText(in: waitFor("message-composer"), with: edited)
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(30), "The edited prompt reaches Claude.") {
            fixtureHistoryTurns(executable).dropFirst(before).contains { ($0["userText"] as? String ?? "").hasSuffix(edited) }
        }
        try waitUntil(timeout: .seconds(30), "The edited prompt is in history.") { try historyTexts37(taskID).contains(edited) }
        _ = try waitFor("user-message-*", containing: edited, timeout: .seconds(15))
        try attach("Edited suggestion sent")
    }

    // case-contract: test_prompt_suggestion_codex_missing_updates | A Codex update after dismissal leaves no chip. Failed, null and absent updates each yield one generated suggestion for the new turn.
    func test_prompt_suggestion_codex_missing_updates() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-ui-missing-updates-unique-turns-success")
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        let base = executable.path
        let control = base + ".prediction-mode"
        try "hold".write(toFile: control, atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend37(title: "Missing updates", provider: "codex", message: "Check hold", environment: environment)
        try waitUntil(timeout: .seconds(30), "Prediction held") { FileManager.default.fileExists(atPath: base + ".held") }
        _ = try cli(["conversation", "suggestion", taskID, "--dismiss"])
        try FileManager.default.removeItem(atPath: control)
        try waitUntil(timeout: .seconds(10), "Prediction released") { FileManager.default.fileExists(atPath: base + ".released") }
        Thread.sleep(forTimeInterval: 2)  // several resolver polls, so a late store would show
        try assert(!exists("prompt-suggestion-chip") && storedPromptSuggestion37(taskID) == nil, "Dismissal wins.")
        try attach("Late prediction dismissed")
        var turns = Set<String>()
        for mode in ["failed", "null", "absent"] {
            try mode.write(toFile: control, atomically: true, encoding: .utf8)
            try sendFromComposer("Check " + mode)
            try waitUntil(timeout: .seconds(30), "A new generated suggestion for " + mode) {
                guard let current = storedPromptSuggestion37(taskID), current["source"] as? String == "generated",
                      let turn = current["turnID"] as? String else { return false }
                return turns.insert(turn).inserted
            }
            try waitForPromptSuggestionChip37(Self.generatedPromptSuggestion)
        }
        try attach("Generated after absent prediction")
        let calls = try String(contentsOfFile: base + ".minimal-calls", encoding: .utf8).split(separator: "\n")
        try assert(calls.count == 3, "One fallback per missing update.")
    }

    // case-contract: test_prompt_suggestion_codex_native | Codex receives one prediction request for the completed thread and turn without an inline rule. Only the first matching update becomes a native suggestion. The chip waits for a click before it sends the suggested text.
    func test_prompt_suggestion_codex_native() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-ui-native-suggestion-unique-turns-success")
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend37(title: "Codex suggestion", provider: "codex", message: "Summarize the workspace.", environment: environment)
        let chip = try waitForPromptSuggestionChip37(Self.nativePromptSuggestion)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "native", "Codex supplied the prediction.")
        try assert(try !historyTexts37(taskID).contains(Self.nativePromptSuggestion), "The prediction waits for a click.")
        let methods = try String(contentsOfFile: executable.path + ".methods", encoding: .utf8).split(separator: "\n")
        let data = try Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))
        let history = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let instructions = history?["threadStartDeveloperInstructions"] as? String ?? ""
        try assert(methods.filter { $0 == "thread/prediction/request" }.count == 1, "One request per turn.")
        try assert(!instructions.contains("<next-prompt>"), "No inline rule.")
        try attach("Codex native suggestion")
        try click(chip)
        _ = try waitFor("user-message-*", containing: Self.nativePromptSuggestion, timeout: .seconds(30))
        try attach("Codex suggestion sent")
    }

    // case-contract: test_prompt_suggestion_codex_inline | A legacy Codex answer carries a <next-prompt> tag without an instruction. When the server rejects prediction requests, Playhouse hides the tag from the stream and transcript and shows its text as an inline suggestion above the composer.
    func test_prompt_suggestion_codex_inline() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-ui-inline-suggestion-unique-turns-success")
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend37(title: "Codex suggestion", provider: "codex", message: "Summarize the workspace.", environment: environment)
        try waitForPromptSuggestionChip37(Self.inlinePromptSuggestion)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "inline", "The suggestion came from the answer's tag.")
        _ = try waitFor("assistant-message-*", timeout: .seconds(15))
        for hidden in ["<next-prompt>", "</next-prompt>", Self.inlinePromptSuggestion] {
            try assert(try historyTexts37(taskID).allSatisfy { !$0.contains(hidden) }, "The stored answer leaves out the suggestion line (\(hidden)).")
            try assert(try queryAll("assistant-message-*", containing: hidden).isEmpty, "The shown answer leaves out the suggestion line (\(hidden)).")
        }
        try attach("Codex answer without its tag and the inline suggestion chip")
        try attach("Codex inline suggestion chip", elementID: "prompt-suggestion-chip")
    }

    // case-contract: test_prompt_suggestion_generated_fallback_minimal_context | When a turn ends without its provider's own suggestion (a Codex answer with no tag, a Claude turn with no prompt_suggestion), Playhouse asks the provider's cheapest model once, and its answer becomes the suggestion with source generated. The call sends only the prompt-suggestion system prompt (a changed prompt-suggestion prompt is what it sends) and the agent's last message: on Codex an ephemeral, read-only thread in an empty folder whose base instructions are that prompt, on Codex's small model with no developer instructions, low effort, and the bare helper config an untitled task's title thread also uses: project docs, skill and app instructions, web search and the multi-agent, app, plugin and shell features turned off; on Claude Code a run on Haiku whose --system-prompt replaces Claude Code's own, with no tools, slash commands, setting sources or MCP servers, no appended instructions, settings or added folders, in an empty folder. The suggestion persists across a daemon restart. In the visible UI the generated suggestion shows as a chip above the composer.
    func test_prompt_suggestion_generated_fallback_minimal_context() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-ui-generated-suggestion-unique-turns-success")
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        FileManager.default.createFile(atPath: executable.path + ".no-inline", contents: Data())
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend37(title: "Generated suggestion", provider: "codex", message: "Summarize the workspace.", environment: environment)
        try waitForPromptSuggestionChip37(Self.generatedPromptSuggestion)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "generated", "Playhouse generated the suggestion.")
        let calls = ((try? String(contentsOfFile: executable.path + ".minimal-calls", encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        try assert(calls.count == 1, "One minimal call generated the suggestion: \(calls)")
        let start = calls.first?["threadStart"] as? [String: Any] ?? [:]
        try assert(start["baseInstructions"] is String, "Playhouse's prompt replaces Codex's own.")
        try assert(start["developerInstructions"] == nil || start["developerInstructions"] is NSNull, "No task instructions reach the call.")
        try attach("Playhouse-generated suggestion above the composer")
        try attach("Generated suggestion chip", elementID: "prompt-suggestion-chip")
    }

    /// Scrolls Settings' General form until `id` lies inside its visible part.
    private func settingsControl37(_ id: String) throws -> AccessibleElement {
        let form = try waitFor("workspace-settings-general-form", timeout: .seconds(10))
        func inside(_ element: AccessibleElement) -> Bool { element.top >= form.top && element.bottom <= form.bottom }
        var target = try waitFor(id, timeout: .seconds(10))
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(form.midX), String(form.midY)])
        for _ in 0..<40 {
            guard !inside(target) else { break }
            _ = try command("/usr/bin/xdotool", ["click", target.top < form.top ? "4" : "5"])
            Thread.sleep(forTimeInterval: 0.15)
            target = try waitFor(id)
        }
        try assert(inside(target), "\(id) should scroll into the Settings form's visible part: \(target.bounds) in \(form.bounds)")
        return target
    }

    // case-contract: test_prompt_suggestion_disabled_dismiss_and_failures | `settings get` reports prompt suggestions on by default, and `settings set-prompt-suggestions off` turns them off: a Claude turn then launches without --prompt-suggestions, a Codex thread's instructions carry no suggestion rule, no fallback call runs and no suggestion is shown; turning them on again restores them. `conversation suggestion --dismiss` clears a suggestion, after which `--send` fails with no_suggestion; an unknown task is rejected. A fallback call that fails (on Claude an error result, on Codex a failed turn) leaves no suggestion and records a diagnostic, and an OpenCode task never gets a suggestion. In the visible UI the chip ends in a send arrow and has no dismiss button, and a CLI dismiss removes the shown chip, and the Settings toggle turns suggestions off (no chip after the next turn) and back on (the chip returns after the next turn). Reopening an unanswered conversation recovers a missing suggestion as generated without a send. Recovery respects dismissal and the off switch.
    func test_prompt_suggestion_disabled_dismiss_and_failures() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-suggestions-off")
        try launchApp(defaultParent: fixture.parent.path)
        func storedSetting() -> Bool? { (try? cli(["settings", "get"]))?["promptSuggestions"] as? Bool }
        try assert(storedSetting() == true, "Suggestions are on by default.")
        let taskID = try openTaskAndSend37(title: "Dismissed suggestion", provider: "claude", message: "Tell me a very short dog story.", environment: environment)
        try waitForPromptSuggestionChip37(Self.nativePromptSuggestion)
        _ = try waitFor("prompt-suggestion-send-icon")
        try assert(!exists("prompt-suggestion-dismiss"), "The chip has no dismiss button: clicking it sends.")
        try attach("Suggestion chip with its send arrow", elementID: "prompt-suggestion-chip")
        _ = try cli(["conversation", "suggestion", taskID, "--dismiss"])
        try waitForAbsence("prompt-suggestion-chip", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Dismissing clears the stored suggestion.") { storedPromptSuggestion37(taskID) == nil }
        try assertCLIError(try runCLI(["conversation", "suggestion", taskID, "--send"], expectedStatus: 1), code: "no_suggestion")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Dismissed suggestion")
        try waitForConversationLoad()
        Thread.sleep(forTimeInterval: 3)
        try assert(!exists("prompt-suggestion-chip") && storedPromptSuggestion37(taskID) == nil, "Dismissal survives reopen")
        try attach("Dismissed suggestion stays hidden after reopen")

        try click(waitFor("open-workspace-settings"))
        let toggle = try settingsControl37("prompt-suggestions-toggle")
        try assert(toggle.checked == true, "The toggle shows suggestions on.")
        let bounds = toggle.bounds
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(bounds[0] + bounds[2] / 4), String(bounds[1] + bounds[3] / 2), "click", "1"])
        try waitUntil(timeout: .seconds(10), "The toggle turns suggestions off in the settings the CLI reads.") { storedSetting() == false }
        try attach("Workspace Settings with suggested next prompts turned off")
        try attach("Suggested next prompt toggle turned off", elementID: "prompt-suggestions-toggle")
        try click(waitFor("close-workspace-settings"))

        try sendFromComposer("Another short story.")
        try waitUntil(timeout: .seconds(60), "The turn ends.") {
            try historyTexts37(taskID).contains("Another short story.")
                && ["Review", "Waiting Response"].contains(try taskRecord(id: taskID)?["status"] as? String ?? "")
        }
        Thread.sleep(forTimeInterval: 3)
        try assert(try query("prompt-suggestion-chip") == nil, "No chip shows while suggestions are off.")
        try assert(storedPromptSuggestion37(taskID) == nil, "Nothing is stored while suggestions are off.")
        try attach("No suggestion chip while suggestions are off")
        // Reopening while suggestions are off must not recover one either.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Dismissed suggestion")
        try waitForConversationLoad()
        Thread.sleep(forTimeInterval: 3)
        try assert(!exists("prompt-suggestion-chip") && storedPromptSuggestion37(taskID) == nil, "Recovery respects the off switch.")
        try attach("No recovered suggestion while suggestions are off")

        // Back on through the same toggle: the next turn's suggestion shows again.
        try click(waitFor("open-workspace-settings"))
        let reopened = try settingsControl37("prompt-suggestions-toggle")
        try assert(reopened.checked == false, "The toggle reopens showing suggestions off.")
        let onBounds = reopened.bounds
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(onBounds[0] + onBounds[2] * 3 / 4), String(onBounds[1] + onBounds[3] / 2), "click", "1"])
        try waitUntil(timeout: .seconds(10), "The toggle turns suggestions back on in the settings the CLI reads.") { storedSetting() == true }
        try attach("Suggested next prompt toggle turned back on", elementID: "prompt-suggestions-toggle")
        try click(waitFor("close-workspace-settings"))
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Dismissed suggestion")
        try waitForPromptSuggestionChip37(Self.generatedPromptSuggestion)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "generated", "Recovered fallback")
        try assert(!historyTexts37(taskID).contains(Self.generatedPromptSuggestion), "Recovery never sends")
        try attach("Recovered suggestion after reopen", elementID: "prompt-suggestion-chip")
        try sendFromComposer("One more story.")
        try waitForPromptSuggestionChip37(Self.nativePromptSuggestion)
        try attach("The chip returns after turning suggestions back on", elementID: "prompt-suggestion-chip")

        // A fresh view recovers too: an answer left without a suggestion, then a relaunch, so
        // the conversation opens through its first load rather than a kept-alive panel.
        _ = try cli(["settings", "set-prompt-suggestions", "off"])
        try sendFromComposer("A last story.")
        try waitUntil(timeout: .seconds(60), "The last turn ends Waiting Response.") {
            try historyTexts37(taskID).contains("A last story.")
                && (try taskRecord(id: taskID)?["status"] as? String) == "Waiting Response"
        }
        try waitUntil(timeout: .seconds(10), "The last answer has no suggestion.") { storedPromptSuggestion37(taskID) == nil }
        _ = try cli(["settings", "set-prompt-suggestions", "on"])
        try relaunchApp()
        try openTask(named: "Dismissed suggestion")
        try waitForPromptSuggestionChip37(Self.generatedPromptSuggestion)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "generated", "A fresh open recovers the suggestion.")
        try assert(!historyTexts37(taskID).contains(Self.generatedPromptSuggestion), "Recovery never sends.")
        try attach("Recovered suggestion after a relaunch", elementID: "prompt-suggestion-chip")
    }
}

extension LinuxUIFixture {
    // case-contract: test_task_todos_float_beside_the_conversation | A task's agent keeps todos, checkpoints of its work, with `task todo`: Playhouse's task instructions (the same text Claude and Codex get) tell it to break multi-step work into small todos, work them one at a time, complete each when done, cancel unneeded ones, list them before finishing and skip them for small work, and once they use todos to keep at least one open while still working, unset a todo they go back to instead of leaving everything checked, add one for new work before completing the last open one and complete the last only when the work is finished, just before reporting the outcome, expect task outcome completed to be rejected while any todo is pending or in progress, start a todo (mark it in progress) when they begin it and unset one they set aside unfinished, giving the add, start, complete, cancel, unset and list commands. A Claude agent following them adds three todos in one call, completes the first and cancels the second, and those commands show in the conversation history as timeline tool rows like any other call, while the text written before and after them still reads as one answer. `task todo add` numbers new todos after the last one (1, 2, 3…), several per call; complete and cancel set a todo's status in place (completed, cancelled), start marks a todo in progress in place until it is completed, cancelled or unset (starting a completed one moves it to the bottom, in progress), and unset makes a completed or cancelled todo pending again and moves it to the bottom of the list with its number (an in-progress one turns pending in place and a pending one stays put), a leading # being accepted; each answers with every todo, and `task todo list` and `task get` list them in order across fresh CLI reads. A blank or overlong title, more todos than a task holds (50), a todo number the task lacks or that isn't a number, a missing --title and an unknown task are rejected without changing the todos, the old `task todo reopen` is refused as undeclared, and a Done task's todos can't change. In the window, the task's conversation shows its todos as a bare, spaced list with no panel or header floating at the transcript's leading edge, centered on its height, counting done ones (completed or cancelled) against all, each row valued by its status with cancelled ones crossed out and an in-progress one's circle a spinner, and the transcript's messages make room for it instead of running under it; it stays in place while the transcript scrolls and follows todo changes the CLI makes while the task is open, showing an unset todo pending at the bottom, a started todo in progress, an unset in-progress todo pending again in place, and an in-progress todo checked once completed, and orders done todos above the rest (pending or in progress), each in list order, so a todo cancelled below pending ones moves up above them. It shows at most 12 todos: past that, done todos (never in-progress ones) drop off the top, only as many as needed, so no undone todo drops while a done one shows, and an "N more" count below the last one shown counts the rest, so completing the top todos reveals the bottom ones until none wait. It is still there after a relaunch, and a task with no todos shows no list. Board turns receive a hidden snapshot of the current todo IDs, titles and statuses. A turn without todos, a standalone chat turn and an active steer have no snapshot. An optimized queued follow-up gets the updated status and no earlier snapshot in its seed. The transcript shows the actual messages, and long lists summarize completed and cancelled todos by count while keeping the open rows.
    func test_task_todos_float_beside_the_conversation() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-todos")
        let executable = URL(fileURLWithPath: environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] ?? "")
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Todo checkpoints"
        let taskID = try createTask(title)
        _ = try cli(["conversation", "provider", taskID, "set", "claude", "--keep-default"], extraEnvironment: environment)
        try openTask(named: title)
        try waitForConversationLoad()
        try assert(try query("conversation-todos") == nil, "A task with no todos shows no todo list.")

        let todoTag = "<playhouse-todo-state>"
        func input(ending text: String) -> String? {
            fixtureHistoryTurns(executable).compactMap { $0["userText"] as? String }.last { $0.hasSuffix(text) }
        }
        func send(_ text: String) throws {
            try sendFromComposer(text)
            try waitUntil(timeout: .seconds(60), "The Claude turn \"\(text)\" should run and finish.") {
                guard input(ending: text) != nil,
                      let runtime = try? self.cli(["conversation", "runtime"]) else { return false }
                return (runtime["activeThreadIDs"] as? [String])?.isEmpty == true
            }
        }
        var todoPath: String?
        func rowStatus(_ number: Int) -> String? { ((try? query("conversation-todo-\(number)", subtree: todoPath)) ?? nil)?.value }
        func cardValue() -> String? { ((try? query("conversation-todos", subtree: todoPath)) ?? nil)?.value }

        // The agent adds three todos, completes the first and crosses out the second.
        try send("Keep todo checkpoints for this work.")
        try assert(input(ending: "Keep todo checkpoints for this work.")?.contains(todoTag) == false, "The empty list is omitted.")
        try waitUntil(timeout: .seconds(15), "The agent's todos float beside the conversation.") { cardValue() == "2/3" }
        try assert([rowStatus(1), rowStatus(2), rowStatus(3)] == ["completed", "cancelled", "pending"], "Each row is valued by its status.")
        try assert(try waitFor("conversation-todo-2").name == "Cancelled: Rewrite the parser", "A row reads as its status and title.")
        let transcript = try waitFor("conversation-scroll-view")
        let card = try waitFor("conversation-todos")
        todoPath = card.accessibilityPath
        try assert(card.left - transcript.left < 40, "The list sits at the transcript's leading edge.")
        try assert(abs((card.top + card.bottom) / 2 - (transcript.top + transcript.bottom) / 2) < 40, "The list is centered on the transcript's height.")
        let firstReply = try waitFor("assistant-message-*")
        let firstPrompt = try waitFor("user-message-*")
        try assert(firstReply.left >= card.right && firstPrompt.left >= card.right, "The messages start right of the list, not under it.")
        let firstRow = try waitFor("conversation-todo-1")
        try assert(abs(firstRow.top - card.top) <= 2, "The first todo starts the list: no title or panel above it.")
        try assert(abs(firstRow.left - card.left) <= 2, "The todos start at the list's edge: no panel around them.")
        try attach("The agent's todos float beside the conversation")
        try attach("Todos: one completed, one crossed out, one pending", elementID: "conversation-todos")

        // The list stays put while the transcript scrolls under it.
        _ = try cli(["settings", "set-default-provider", "claude"])
        let chat = try cli(["chat", "open"])
        let chatID = try unwrap(chat["id"] as? String, "The standalone chat ID.")
        let chatText = "Say hello in the chat."
        _ = try cli(["conversation", "send", chatID, "--message", chatText], extraEnvironment: environment)
        try assert(input(ending: chatText)?.contains(todoTag) == false, "The standalone chat has no todo snapshot.")

        _ = try cli(["conversation", "context-mode", taskID, "set", "optimized"])
        let heldText = "Hold for a steer during the todo check."
        let queuedText = "Long history turn 1"
        try sendFromComposer(heldText)
        try waitUntil(timeout: .seconds(30), "Claude is waiting for the steer.") {
            FileManager.default.fileExists(atPath: executable.path + ".steer-ready")
        }
        _ = try cliEnvelope(["conversation", "queue", taskID, "--message", queuedText])
        _ = try cli(["task", "todo", "start", taskID, "3"])
        try steerFromComposer("Keep going.")
        try waitUntil(timeout: .seconds(60), "The queued turn runs after the steer.") {
            guard input(ending: queuedText) != nil else { return false }
            return try noTurnIsRunning()
        }
        let heldInput = try unwrap(input(ending: heldText), "The held turn input.")
        for line in ["#1 [completed] \"Read the fixture\"", "#2 [cancelled] \"Rewrite the parser\"", "#3 [pending] \"Run the checks\""] {
            try assert(heldInput.contains(line), "The held task snapshot includes \(line)")
        }
        let queuedInput = try unwrap(input(ending: queuedText), "The queued turn input.")
        let parts = queuedInput.components(separatedBy: "</playhouse-handoff-context>")
        try assert(parts.count == 2 && parts.first?.contains(todoTag) == false, "The seed has no old snapshot.")
        try assert(parts.last?.contains("#3 [in_progress] \"Run the checks\"") == true, "The queued turn sees the updated todo.")
        let transcriptPath = try unwrap(try waitFor("conversation-scroll-view").accessibilityPath, "The transcript's accessibility path.")
        func transcriptShows(_ text: String) throws -> Bool {
            let view = try unwrap(try query("conversation-scroll-view", subtree: transcriptPath), "The transcript stays mounted.")
            return (view.text ?? "").contains(text) || view.name.contains(text)
        }
        for text in [heldText, "Keep going.", queuedText] {
            var bubbles = Set<String>()
            let shown = try transcriptScan {
                let names = try self.queryAll("user-message-*").map(\.name)
                bubbles.formUnion(names)
                return names.contains(text)
            }
            if !shown { try? attach("failure-window") }
            try assert(shown, "The user bubble shows exactly \(text); bubbles seen while scrolling: \(bubbles.sorted())")
        }
        try assert(try transcriptScan { try transcriptShows("STEERED: Keep going.") }, "Claude received the steer as written.")
        try assert(try !transcriptScan { try transcriptShows(todoTag) }, "The transcript hides the todo context.")
        try attach("Queued follow-up with the updated todo beside the transcript")
        _ = try cli(["task", "todo", "unset", taskID, "3"])
        _ = try cli(["conversation", "context-mode", taskID, "set", "full"])
        for turn in 2...5 { try send("long history turn \(turn)") }
        let lastReplyText = "Long history turn 5, message 30."
        let history = try cli(["conversation", "history", taskID, "--limit", "10"])
        let messages = history["messages"] as? [[String: Any]] ?? []
        try assert(messages.contains { ($0["text"] as? String) == lastReplyText }, "The final fixture reply is persisted.")
        // The window shows the turn's last reply before the scroll is measured, as the macOS case waits
        // for it to settle: a window still drawing the streamed replies holds still for the pixel
        // check below without having scrolled.
        _ = try waitFor("assistant-message-*", containing: lastReplyText, timeout: .seconds(60))
        let cardBounds = try waitFor("conversation-todos", subtree: todoPath).bounds
        // Read the painted replies away from the todo card, composer and scrollbar.
        let transcriptPoints = stride(from: 0.2, through: 0.7, by: 0.025).flatMap { y in
            stride(from: 0.35, through: 0.65, by: 0.05).map { [$0, y] }
        }
        try moveMouseAway()
        var before = try screenPixels(transcript, transcriptPoints)
        try waitUntil(timeout: .seconds(20), "The painted transcript settles before scrolling.") {
            let current = try screenPixels(transcript, transcriptPoints)
            defer { before = current }
            return current == before
        }
        try scroll(over: transcript, clicks: -8)
        try moveMouseAway()
        try waitUntil(timeout: .seconds(10), "The transcript's painted content scrolls.") {
            let after = try screenPixels(transcript, transcriptPoints)
            return zip(before, after).filter { $0.0 != $0.1 }.count >= 12
        }
        try assert(try waitFor("conversation-todos", subtree: todoPath).bounds == cardBounds, "The todo list doesn't move with the transcript.")
        try attach("The todo list stays in place over a scrolled transcript")

        // It follows todo changes the CLI makes while the task is open.
        _ = try cli(["task", "todo", "add", taskID, "--title", "Ship it"])
        _ = try cli(["task", "todo", "unset", taskID, "2"])
        try waitUntil(timeout: .seconds(10), "The list follows todos changed while the task is open.") {
            cardValue() == "1/4" && rowStatus(4) == "pending" && rowStatus(2) == "pending"
        }
        // An unset todo is pending again at the bottom of the list, below the one added after it.
        try waitUntil(timeout: .seconds(5), "The unset todo moves to the bottom.") {
            guard let unset = try self.query("conversation-todo-2"), let added = try self.query("conversation-todo-4"),
                  let third = try self.query("conversation-todo-3") else { return false }
            return unset.top >= added.bottom && added.top >= third.bottom
        }
        try assert(try waitFor("conversation-todo-2").name == "To do: Rewrite the parser", "The unset todo is pending again.")
        try attach("The unset todo is pending again at the bottom of the list", elementID: "conversation-todos")
        _ = try cli(["task", "todo", "cancel", taskID, "2"])
        try waitUntil(timeout: .seconds(10), "The list follows a cancelled todo.") { cardValue() == "2/4" && rowStatus(2) == "cancelled" }
        // Done todos sit above pending ones: the cancelled todo moves up from the bottom, below todo 1.
        try waitUntil(timeout: .seconds(5), "The cancelled todo moves above the pending ones.") {
            guard let first = try self.query("conversation-todo-1"), let cancelled = try self.query("conversation-todo-2"),
                  let third = try self.query("conversation-todo-3"), let added = try self.query("conversation-todo-4") else { return false }
            return cancelled.top >= first.bottom && third.top >= cancelled.bottom && added.top >= third.bottom
        }
        try attach("Done todos sit above the pending ones", elementID: "conversation-todos")

        // Starting a todo turns its circle into a spinner until it is unset or completed; an
        // in-progress todo isn't done and stays in place.
        _ = try cli(["task", "todo", "start", taskID, "4"])
        try waitUntil(timeout: .seconds(10), "The started todo shows in progress.") { cardValue() == "2/4" && rowStatus(4) == "in_progress" }
        try assert(try waitFor("conversation-todo-4").name == "In progress: Ship it", "The started todo reads as in progress.")
        try waitUntil(timeout: .seconds(5), "The in-progress todo stays below the done ones.") {
            guard let started = try self.query("conversation-todo-4"), let third = try self.query("conversation-todo-3"),
                  let cancelled = try self.query("conversation-todo-2") else { return false }
            return third.top >= cancelled.bottom && started.top >= third.bottom
        }
        try attach("The started todo's circle is a spinner", elementID: "conversation-todos")
        _ = try cli(["task", "todo", "unset", taskID, "4"])
        try waitUntil(timeout: .seconds(10), "Unsetting it shows its circle again, in place.") {
            guard cardValue() == "2/4", rowStatus(4) == "pending", let unset = try self.query("conversation-todo-4"),
                  let third = try self.query("conversation-todo-3"), let cancelled = try self.query("conversation-todo-2") else { return false }
            return unset.top >= third.bottom && third.top >= cancelled.bottom
        }
        try attach("Unsetting the in-progress todo shows its empty circle again", elementID: "conversation-todos")
        // Todo 3 stays in progress until the 12-todo window below completes it.
        _ = try cli(["task", "todo", "start", taskID, "3"])
        try waitUntil(timeout: .seconds(10), "Todo 3 shows in progress.") { cardValue() == "2/4" && rowStatus(3) == "in_progress" }

        try assert(try query("conversation-todos-toggle") == nil, "The list has no header to fold it.")

        // Past 12 todos it shows the first 12 it has room for and counts the rest below them.
        func shows(_ numbers: ClosedRange<Int>, count: String, more: String? = nil, completed: Int? = nil) throws -> Bool {
            let rowIDs = (1...16).map { "conversation-todo-\($0)" }
            let elements = try queryEach(["conversation-todos", "conversation-todos-more"] + rowIDs, subtree: todoPath)
            let visible = rowIDs.indices.filter { elements[rowIDs[$0]] != nil }.map { $0 + 1 }
            guard elements["conversation-todos"]?.value == count,
                  elements["conversation-todos-more"]?.value == more,
                  visible == Array(numbers) else { return false }
            guard let completed else { return true }
            return elements["conversation-todo-\(completed)"]?.value == "completed"
        }
        let wrappedTitle = "Review the completed work and verify the results before sharing the final report"
        _ = try cli(["task", "todo", "add", taskID, "--title", wrappedTitle]
                     + (6...16).flatMap { ["--title", "Step \($0)"] })
        try send("long history turn 6")
        let summary = try unwrap(input(ending: "long history turn 6"), "The long todo snapshot.")
        try assert(summary.contains("Completed: 1. Cancelled: 1.") && summary.contains("#16 [pending] \"Step 16\""),
                   "The long snapshot counts done todos and keeps every open one.")
        try assert(!summary.contains("[completed]") && !summary.contains("[cancelled]"), "Done rows are summarized.")
        try waitUntil(timeout: .seconds(10), "Done todos 1 and 2 make room, todos 3 to 14 show and 2 more wait below.") {
            try shows(3...14, count: "2/16", more: "2")
        }
        try assert(rowStatus(3) == "in_progress", "An in-progress todo doesn't drop off the top like a done one.")
        let lastRow = try waitFor("conversation-todo-14")
        try assert(try waitFor("conversation-todos-more").top >= lastRow.bottom, "The count sits below the last todo shown.")
        try assert(lastRow.top - (try waitFor("conversation-todo-13")).bottom >= 14, "The todos have room between them.")
        try attach("Twelve todos float beside the conversation with two more below")
        try attach("Twelve todos show and two more wait below", elementID: "conversation-todos")

        // Finishing the top todos reveals the bottom ones.
        _ = try cli(["task", "todo", "complete", taskID, "3"])
        try waitUntil(timeout: .seconds(10), "Completing the in-progress todo 3 checks it, and it makes room for todo 15.") {
            try shows(4...15, count: "3/16", more: "1")
        }
        try attach("Completing the top todo reveals the next one below", elementID: "conversation-todos")
        _ = try cli(["task", "todo", "complete", taskID, "4"])
        try waitUntil(timeout: .seconds(10), "Completing todo 4 reveals the last todo.") { try shows(5...16, count: "4/16") }
        try attach("Every remaining todo shows once the top ones are done", elementID: "conversation-todos")

        // The todos are still there after a relaunch.
        try relaunchApp()
        try openTask(named: title)
        todoPath = try waitFor("conversation-todos").accessibilityPath
        try waitUntil(timeout: .seconds(15), "The todos persist across a relaunch.") { try shows(5...16, count: "4/16") }
        try assert(rowStatus(5) == "pending", "The rows keep their statuses.")
        try attach("The todos after a relaunch")

        // A todo started after the relaunch spins until it is completed, then shows its check.
        _ = try cli(["task", "todo", "start", taskID, "5"])
        try waitUntil(timeout: .seconds(10), "Todo 5 shows in progress.") { cardValue() == "4/16" && rowStatus(5) == "in_progress" }
        _ = try cli(["task", "todo", "complete", taskID, "5"])
        try waitUntil(timeout: .seconds(10), "Completing the in-progress todo checks it in place.") {
            try shows(5...16, count: "5/16", completed: 5)
        }
        let wrappedRow = try waitFor("conversation-todo-5")
        try assert(wrappedRow.name == "Completed: \(wrappedTitle)", "The completed todo reads as completed.")
        let otherRow = try waitFor("conversation-todo-6")
        let height = wrappedRow.bottom - wrappedRow.top
        try assert(height > otherRow.bottom - otherRow.top, "The completed title wraps.")
        let width = Double(wrappedRow.bounds[2])
        // Sample inside the left edge of the white disc and in the gutter beside it.
        let columns = [4 / width, 16 / width]
        let points = (0..<height).flatMap { y in
            columns.map { [$0, (Double(y) + 0.5) / Double(height)] }
        }
        let pixels = try screenPixels(wrappedRow, points)
        let discRows = (0..<height).filter { y in
            let disc = pixels[y * 2].min() ?? 0
            let background = pixels[y * 2 + 1].max() ?? 255
            return disc > 242 && disc - background > 12
        }
        let firstDiscRow = try unwrap(discRows.first, "The top of the completed disc.")
        let lastDiscRow = try unwrap(discRows.last, "The bottom of the completed disc.")
        try assert(abs(Double(firstDiscRow + lastDiscRow - (height - 1)) / 2) <= 2,
                   "The checkmark is centered on the wrapped title.")
        try attach("Completed checkmark centered on a wrapped todo title")
        try attach("Centered checkmark in the todo list", elementID: "conversation-todos")
    }

    // Only Codex starts turns of its own: a Claude goal continues inside the turn Playhouse
    // sent, so this case covers the Codex path alone (see ConversationSelfStartedTurns.swift).
    // The window is open on the task throughout; the CLI case covers the same with no window.
    // case-contract: test_codex_self_started_goal_turn_runs_as_the_tasks_turn | When a Codex turn reports waiting-response and ends and Codex at once starts the thread's next turn on its own (a Goal's work turn, which no send asked for), the earlier turn's outcome is superseded: the send returns with the task still In Progress and no status message, and no private outcome nudge is sent. While that turn runs the task stays In Progress across fresh CLI reads, a progress report is accepted and shows on the task (and on its board card, which shows the agent running), and the turn's commentary is in the conversation history. When it ends, the task follows the outcome reported during it (completed moves it to Review, which persists across fresh reads). A Codex-started turn that ends with no outcome as Codex starts the next one gets no recovery prompt, and the newer turn's outcome settles the task (blocked, with its reason); a Codex-started turn that ends with no outcome and no newer turn gets the one private recovery prompt a sent turn gets, whose waiting-response report leaves the task in Waiting Response. Stop during such a turn interrupts it and leaves the task in Waiting Response with no status message, the Stop control goes away, and a progress report afterwards is rejected because the task is no longer In Progress. A Done task stays Done while Codex runs a turn of its own on its thread, with no recovery prompt. All of it works from the CLI alone, with no window open.
    func test_codex_self_started_goal_turn_runs_as_the_tasks_turn() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-unique-turns-goal-continuation")
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        let turnsLog = URL(fileURLWithPath: executable.path + ".goal-continuation-turns")
        let finish = URL(fileURLWithPath: executable.path + ".goal-continuation-finish")
        let start = URL(fileURLWithPath: executable.path + ".goal-continuation-start")
        let startsLog = URL(fileURLWithPath: executable.path + ".turn-starts")
        func continuationCount() -> Int {
            ((try? String(contentsOf: turnsLog, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).count
        }
        func nudgeCount() -> Int {
            ((try? String(contentsOf: startsLog, encoding: .utf8)) ?? "").lowercased()
                .components(separatedBy: "playhouse internal outcome nudge:").count - 1
        }
        func write(_ text: String, to url: URL) throws { try Data(text.utf8).write(to: url) }
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Find the Contrail app source"
        let taskID = try openTaskAndSend37(title: title, provider: "codex", message: "Find the Contrail app source.", environment: environment)
        func status() -> String? { (try? taskRecord(id: taskID))?["status"] as? String }

        // The sent turn reports waiting-response and ends; Codex starts its next turn at once.
        try waitUntil(timeout: .seconds(30), "Codex should start one turn of its own after the sent turn.") { continuationCount() == 1 }
        try waitFor("assistant-message-*", containing: "Waiting for your review of the first step.", timeout: .seconds(15))
        let watchUntil = Date().addingTimeInterval(2)
        while Date() < watchUntil {
            try assert(status() == "In Progress", "The sent turn's waiting-response outcome must not win over the turn Codex started after it.")
        }
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "No status message while Codex works.")
        try waitFor("pause-response-button", timeout: .seconds(10))
        let progress = try runCLI(["task", "progress", "publish", taskID, "--type", "testing", "--detail", "Goal turn checks the build"],
                                  extraEnvironment: environment)
        try assert((progress["result"] as? [String: Any])?["progressLabel"] as? String == "Testing", "The progress report is accepted.")
        try assertTaskVisible(title, inColumn: "In Progress")
        let reportID = "task-progress-report-\(taskID.uppercased())"
        try waitUntil(timeout: .seconds(10), "The card shows the agent running with the Codex-started turn's progress.") {
            guard let report = try self.query(reportID) else { return false }
            let text = [report.name, report.text ?? "", report.value ?? ""].joined(separator: " ")
            return text.contains("Testing") && text.contains("Goal turn checks the build")
        }
        try attach("The card In Progress during a Codex-started goal turn")
        try attach("The goal turn's progress on its card", elementID: reportID)

        // The turn ends with the outcome it reported.
        try write("completed", to: finish)
        _ = try runCLI(["conversation", "goal", taskID, "get"], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(30), "The completed outcome moves the task to Review.") { status() == "Review" }
        try assertTaskVisible(title, inColumn: "Review")
        try assert(nudgeCount() == 0, "A superseded turn and a turn that reported its outcome get no recovery prompt.")

        // Superseded by the next Codex-started turn: no recovery prompt, the newer outcome settles.
        // The GTK window shows a Codex-started turn's commentary once it reloads the conversation
        // (here, on reopening it); unlike the macOS window it doesn't refresh to it live yet.
        try openTask(named: title)
        try waitFor("assistant-message-*", containing: "Continuing toward the goal on my own.", timeout: .seconds(15))
        try waitFor("assistant-message-*", containing: "The goal's next step is done.")
        try sendFromComposer("Continue with the lexer.")
        try waitUntil(timeout: .seconds(30), "Codex starts its second turn.") { continuationCount() == 2 }
        // One trigger ends the turn and starts the next, so the window's own Goal reads can't split them.
        try write("\nstart-next", to: finish)
        _ = try runCLI(["conversation", "goal", taskID, "get"], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(10), "Codex chained its next turn right after the last one ended.") { continuationCount() == 3 }
        Thread.sleep(forTimeInterval: 1)
        try assert(status() == "In Progress", "The chained turn keeps the task In Progress.")
        try assert(nudgeCount() == 0, "A Codex-started turn superseded by the next one gets no recovery prompt.")
        try write("blocked|Needs the staging credentials", to: finish)
        _ = try runCLI(["conversation", "goal", taskID, "get"], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(30), "The newer turn's blocked outcome settles the task.") { status() == "Blocked" }
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == "Needs the staging credentials", "The blocked reason shows.")
        try assertTaskVisible(title, inColumn: "Blocked")

        // No outcome and no newer turn: the one recovery prompt a sent turn gets.
        try openTask(named: title)
        try sendFromComposer("Continue with the parser.")
        try waitUntil(timeout: .seconds(30), "Codex starts its fourth turn.") { continuationCount() == 4 }
        try waitUntil(timeout: .seconds(10), "The task is In Progress.") { status() == "In Progress" }
        try write("", to: finish)
        _ = try runCLI(["conversation", "goal", taskID, "get"], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(30), "The recovery prompt's waiting-response report settles the task.") { status() == "Waiting Response" }
        try assert(nudgeCount() == 1, "The Codex-started turn that reported nothing gets exactly one recovery prompt.")

        // Stop interrupts the Codex-started turn and the task waits for the user.
        try sendFromComposer("Now check the tests.")
        try waitUntil(timeout: .seconds(30), "Codex starts its fifth turn.") { continuationCount() == 5 }
        try waitUntil(timeout: .seconds(10), "The task is In Progress.") { status() == "In Progress" }
        let stop = try waitFor("pause-response-button", timeout: .seconds(10))
        try attach("A Codex-started turn running in the conversation")
        try attach("Stop while Codex runs its own turn", elementID: "pause-response-button")
        try click(stop)
        try waitForAbsence("pause-response-button", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(20), "Stop leaves the task waiting for the user.") { status() == "Waiting Response" }
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "A stopped turn leaves no failure message.")
        Thread.sleep(forTimeInterval: 1)
        try assert(status() == "Waiting Response", "Nothing moves the stopped task back afterwards.")
        try assertCLIError(try runCLI(["task", "progress", "publish", taskID, "--type", "testing"], expectedStatus: 1, extraEnvironment: environment),
                           code: "invalid_transition")
        try assertTaskVisible(title, inColumn: "Waiting Response")
        try attach("The stopped task in Waiting Response")
        try attach("The stopped task's card", elementID: "task-card-\(taskID)")

        // An archived task stays Done while Codex runs a turn of its own on its thread.
        try moveTaskToDone(taskID: taskID)
        try write("", to: start)
        _ = try runCLI(["conversation", "goal", taskID, "get"], extraEnvironment: environment)
        try assert(continuationCount() == 6, "Codex starts a turn on the Done task's thread.")
        Thread.sleep(forTimeInterval: 1)
        try assert(status() == "Done", "A Codex-started turn doesn't reopen a Done task.")
        try write("", to: finish)
        _ = try runCLI(["conversation", "goal", taskID, "get"], extraEnvironment: environment)
        Thread.sleep(forTimeInterval: 1)
        try assert(status() == "Done" && nudgeCount() == 1, "The Done task's Codex-started turn gets no recovery prompt.")
    }

    static let cases37: [String: LinuxUICase] = [
        "test_prompt_suggestion_claude_native": { try $0.test_prompt_suggestion_claude_native() },
        "test_prompt_suggestion_edit_into_draft": { try $0.test_prompt_suggestion_edit_into_draft() },
        "test_prompt_suggestion_codex_missing_updates": { try $0.test_prompt_suggestion_codex_missing_updates() },
        "test_prompt_suggestion_codex_native": { try $0.test_prompt_suggestion_codex_native() },
        "test_prompt_suggestion_codex_inline": { try $0.test_prompt_suggestion_codex_inline() },
        "test_prompt_suggestion_generated_fallback_minimal_context": { try $0.test_prompt_suggestion_generated_fallback_minimal_context() },
        "test_prompt_suggestion_disabled_dismiss_and_failures": { try $0.test_prompt_suggestion_disabled_dismiss_and_failures() },
        "test_claude_usage_limit_auto_continues": { try $0.test_claude_usage_limit_auto_continues() },
        "test_codex_usage_limit_auto_continues": { try $0.test_codex_usage_limit_auto_continues() },
        "test_opencode_usage_limit_auto_continues": { try $0.test_opencode_usage_limit_auto_continues() },
        "test_usage_limit_continue_skips_unblocked_task": { try $0.test_usage_limit_continue_skips_unblocked_task() },
        "test_task_todos_float_beside_the_conversation": { try $0.test_task_todos_float_beside_the_conversation() },
        "test_codex_self_started_goal_turn_runs_as_the_tasks_turn": { try $0.test_codex_self_started_goal_turn_runs_as_the_tasks_turn() },
    ]
}
