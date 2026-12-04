import Foundation
import XCTest

extension PlayhouseUITests {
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

    /// The automatic message bubble with `text`, and whether its sender label says Playhouse.
    func automaticPlayhouseMessage(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "playhouse-message-", text)
        ).firstMatch
    }

    /// The window side of a usage limit: the Blocked header says when the task continues, a
    /// draft typed meanwhile stays in the composer, and the tick's automatic continue appears as
    /// a message from Playhouse while the draft is still there.
    func assertUsageLimitContinuesInWindow(taskID: String, title: String, environment: [String: String], sendLimited: () throws -> Void) throws {
        try sendLimited()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) == "Blocked" }, timeout: 30), "The usage limit blocks the task.")
        let blocked = try XCTUnwrap(taskRecord(id: taskID))
        let continueAt = try XCTUnwrap(scheduleDate(blocked["limitContinueAt"] as? String), "The task holds its automatic continue.")
        XCTAssertNil(blocked["schedule"] as? [String: Any], "The continue is not a schedule the user set.")

        openTask(named: title)
        let status = element("task-status-message")
        let expectedStatus = usageLimitStatus(continueAt)
        XCTAssertEqual(blocked["statusMessage"] as? String, expectedStatus, "The status line says a minute after the reset, in the local clock.")
        XCTAssertTrue(waitUntil({ status.exists && self.accessibleLabelOrValue(of: status) == expectedStatus }, timeout: 15),
                      "The Blocked header says when the task continues: \(expectedStatus)")
        replaceComposerText(with: Self.usageLimitDraft)
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["savedPrompt"] as? String) == Self.usageLimitDraft }, timeout: 10), "The typed draft is saved.")
        XCTAssertEqual(element("schedule-task-button").value as? String, "Off", "The continue doesn't show as the composer's schedule.")
        attachScreenshot(named: "Blocked by the usage limit with the time it continues and the user's draft")
        attachElementScreenshot(status, named: "Status line with the automatic continue time")

        let early = try XCTUnwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(-600))], extraEnvironment: environment)["result"] as? [String: Any])
        XCTAssertEqual((early["continued"] as? [String])?.count, 0, "Nothing continues before the limit resets.")
        let due = try XCTUnwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(120))], extraEnvironment: environment)["result"] as? [String: Any])
        XCTAssertEqual(due["continued"] as? [String], [taskID], "The due continue fires.")

        let automatic = automaticPlayhouseMessage(Self.usageLimitContinueMessage)
        XCTAssertTrue(automatic.waitToExist(timeout: 30), "The conversation shows the continue as an automatic message.")
        let messageID = String(automatic.identifier.dropFirst("playhouse-message-".count))
        let sender = element("playhouse-message-label-\(messageID)")
        XCTAssertTrue(sender.waitToExist(timeout: 5) && accessibleLabelOrValue(of: sender).contains("Automatic message from Playhouse"),
                      "The continue's own bubble is labeled as sent by Playhouse.")
        XCTAssertTrue(waitUntil({ ["Review", "Waiting Response"].contains((try? self.taskRecord(id: taskID)?["status"] as? String) ?? "") }, timeout: 60),
                      "The continued turn finishes.")
        XCTAssertEqual(composer.value as? String, Self.usageLimitDraft, "The draft is still in the composer.")
        let continued = try XCTUnwrap(taskRecord(id: taskID))
        XCTAssertEqual(continued["savedPrompt"] as? String, Self.usageLimitDraft)
        XCTAssertNil(continued["limitContinueAt"] as? String, "Firing clears the continue.")
        attachScreenshot(named: "The automatic continue ran with the draft still in the composer")
        attachElementScreenshot(automatic, named: "Automatic continue message from Playhouse")
    }

    // case-contract: test_claude_usage_limit_auto_continues | A Claude turn that Claude Code rejects for the plan's usage limit (a rejected rate_limit_event with its reset, then an error result) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the reported reset, shown as limitContinueAt in task get. It is not a user schedule: schedule list leaves it out and the task has no schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the same session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    func test_claude_usage_limit_auto_continues() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-usage-limit")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", "Claude usage limit", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "Claude usage limit", environment: environment) {
            // No limit phrase in the result: only the rejected rate_limit_event marks it a usage limit.
            let limit: [String: Any] = ["resetsAt": Int(Date().timeIntervalSince1970) + 7200, "result": "Claude Code couldn't complete the request."]
            try JSONSerialization.data(withJSONObject: limit).write(to: URL(fileURLWithPath: executable + ".usage-limit"))
            _ = try runCLI(["conversation", "send", taskID, "--message", "Refactor the parser."], expectedStatus: 1, extraEnvironment: environment)
        }
        XCTAssertTrue(claudeFixturePrompts().contains { $0.contains(Self.usageLimitContinueMessage) }, "The continue reaches Claude.")
    }

    // case-contract: test_codex_usage_limit_auto_continues | A Codex turn that stops on the plan's usage limit (a non-retried error notification and a failed turn/completed carrying codexErrorInfo usageLimitExceeded, whose message says "try again at" a clock time) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after that time, read from the message. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message on the task's Codex thread, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. A continue whose turn can't start (Codex is gone when it fires) leaves the task Blocked saying the automatic continue couldn't start, with no continue pending and the draft untouched. A turn the limit stops while no daemon follows it is blocked, with a continue a minute after the reset, by the daemon that reattaches to it. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer, and after a continue that can't start the header says so.
    func test_codex_usage_limit_auto_continues() throws {
        let environment = try installCodexFixture(named: "codex-fixture-ui-usage-limit-success")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"])
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", "Codex usage limit", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "Codex usage limit", environment: environment) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "h:mm a"
            // No limit phrase in the message: only codexErrorInfo marks it a usage limit.
            let message = "Upgrade to Pro or try again at \(formatter.string(from: Date().addingTimeInterval(7200)))."
            try Data(message.utf8).write(to: URL(fileURLWithPath: executable + ".usage-limit"))
            _ = try runCLI(["conversation", "send", taskID, "--message", "Refactor the parser."], expectedStatus: 1, extraEnvironment: environment)
        }

        // A continue whose turn can't start (Codex is gone when it fires) says so in the header.
        try Data("Upgrade to Pro or try again at 11:59 PM.".utf8).write(to: URL(fileURLWithPath: executable + ".usage-limit"))
        _ = try runCLI(["conversation", "send", taskID, "--message", "Keep going."], expectedStatus: 1, extraEnvironment: environment)
        let continueAt = try XCTUnwrap(scheduleDate(try taskRecord(id: taskID)?["limitContinueAt"] as? String))
        let status = element("task-status-message")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: status) == self.usageLimitStatus(continueAt) }, timeout: 15))
        var missing = environment
        missing["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = "none"
        let fired = try XCTUnwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(120))], extraEnvironment: missing)["result"] as? [String: Any])
        XCTAssertEqual(fired["continued"] as? [String], [taskID])
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: status).hasPrefix("Usage limit reached. The automatic continue couldn't start: ") }, timeout: 30),
                      "The header stops promising a continue that couldn't start.")
        let failed = try XCTUnwrap(taskRecord(id: taskID))
        XCTAssertEqual(failed["status"] as? String, "Blocked")
        XCTAssertNil(failed["limitContinueAt"] as? String, "No continue is pending after it failed.")
        XCTAssertEqual(element("message-composer").value as? String, Self.usageLimitDraft, "The draft is still in the composer.")
        attachElementScreenshot(status, named: "Status line after an automatic continue couldn't start")
    }

    // case-contract: test_opencode_usage_limit_auto_continues | An OpenCode turn whose model request fails with a 429 rate limit (session.execution.failed with a Retry-After header of two hours) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the header's reset. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the task's OpenCode session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    func test_opencode_usage_limit_auto_continues() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-usage-limit")
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", "OpenCode usage limit", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "opencode",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
        try assertUsageLimitContinuesInWindow(taskID: taskID, title: "OpenCode usage limit", environment: environment) {
            _ = try runCLI(["conversation", "send", taskID, "--message", "[[usage-limit]] Refactor the parser."], expectedStatus: 1, extraEnvironment: environment)
        }
    }

    // case-contract: test_usage_limit_continue_skips_unblocked_task | A usage limit whose reset Playhouse can't learn (a Claude limit message with no reset, no rate_limit_event and no usage snapshot) leaves the task Blocked with the provider's own message and no continue. With a known reset, a turn the user sends meanwhile, here after switching the model, clears the pending continue, and a tick after the reset sends nothing. When the user instead moves the Blocked task (to Review), the continue still comes due but the task is no longer Blocked by that limit, so the tick reports it skipped, clears it, and sends no turn. In the window the Blocked task first shows the provider's message; after the limit with a reset it shows when it continues, and once the user has continued on another model the status line no longer mentions the automatic continue and the tick adds no automatic message.
    func test_usage_limit_continue_skips_unblocked_task() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-usage-limit-skip")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        func writeLimit(resetsAt: Int?, _ result: String) throws {
            let limit: [String: Any] = ["resetsAt": resetsAt.map { $0 as Any } ?? NSNull(), "result": result]
            try JSONSerialization.data(withJSONObject: limit).write(to: URL(fileURLWithPath: executable + ".usage-limit"))
        }
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", "Usage limit skip", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])

        // No reset anywhere: the provider's own message, and no continue.
        try writeLimit(resetsAt: nil, "You've hit your limit")
        _ = try runCLI(["conversation", "send", taskID, "--message", "Start the work."], expectedStatus: 1, extraEnvironment: environment)
        openTask(named: "Usage limit skip")
        let status = element("task-status-message")
        XCTAssertTrue(waitUntil({ status.exists && self.accessibleLabelOrValue(of: status) == "You've hit your limit" }, timeout: 15),
                      "Without a reset the header shows the provider's message.")
        XCTAssertNil(try taskRecord(id: taskID)?["limitContinueAt"] as? String, "Without a reset Playhouse doesn't continue on its own.")
        attachScreenshot(named: "Usage limit without a known reset")
        attachElementScreenshot(status, named: "Status line with the provider's message")

        // A known reset, then the user continues on another model from the window.
        try writeLimit(resetsAt: Int(Date().timeIntervalSince1970) + 3600, "You've hit your limit · resets 3pm")
        _ = try runCLI(["conversation", "send", taskID, "--message", "Try again."], expectedStatus: 1, extraEnvironment: environment)
        let continueAt = try XCTUnwrap(scheduleDate(try taskRecord(id: taskID)?["limitContinueAt"] as? String))
        let expectedStatus = usageLimitStatus(continueAt)
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: status) == expectedStatus }, timeout: 15),
                      "With a reset the header says when the task continues: \(expectedStatus)")
        attachScreenshot(named: "Usage limit with the automatic continue time")
        attachElementScreenshot(status, named: "Status line with the automatic continue time")
        _ = try runCLI(["conversation", "model", taskID, "set", "sonnet"], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Continue on Sonnet."], extraEnvironment: environment)
        XCTAssertTrue(waitUntil({ !(status.exists && self.accessibleLabelOrValue(of: status).contains("Continues automatically")) }, timeout: 15),
                      "Once the user continued, the status line no longer mentions the automatic continue.")
        XCTAssertNil(try taskRecord(id: taskID)?["limitContinueAt"] as? String, "The user's own turn clears the pending continue.")
        let prompts = claudeFixturePrompts().count
        let late = try XCTUnwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(continueAt.addingTimeInterval(120))], extraEnvironment: environment)["result"] as? [String: Any])
        XCTAssertEqual((late["continued"] as? [String])?.count, 0, "Nothing is left to continue.")
        XCTAssertEqual((late["skipped"] as? [String])?.count, 0)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(claudeFixturePrompts().count, prompts, "No second turn is sent.")
        let automatic = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "playhouse-message-")).firstMatch
        XCTAssertFalse(automatic.exists, "The tick adds no automatic message.")
        attachScreenshot(named: "Continued on another model, with no automatic continue")

        // A continue still recorded when the task left that Blocked status is skipped.
        try writeLimit(resetsAt: Int(Date().timeIntervalSince1970) + 3600, "You've hit your limit · resets 3pm")
        _ = try runCLI(["conversation", "send", taskID, "--message", "One more step."], expectedStatus: 1, extraEnvironment: environment)
        let secondContinueAt = try XCTUnwrap(scheduleDate(try taskRecord(id: taskID)?["limitContinueAt"] as? String))
        _ = try runCLI(["task", "move", taskID, "Review"], extraEnvironment: environment)
        XCTAssertNotNil(try taskRecord(id: taskID)?["limitContinueAt"] as? String, "Moving the task leaves the continue for the tick to judge.")
        let skippedPrompts = claudeFixturePrompts().count
        let skipped = try XCTUnwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(secondContinueAt.addingTimeInterval(120))], extraEnvironment: environment)["result"] as? [String: Any])
        XCTAssertEqual(skipped["skipped"] as? [String], [taskID], "A task no longer Blocked by the limit is skipped.")
        XCTAssertEqual((skipped["continued"] as? [String])?.count, 0)
        let after = try XCTUnwrap(taskRecord(id: taskID))
        XCTAssertEqual(after["status"] as? String, "Review")
        XCTAssertNil(after["limitContinueAt"] as? String, "A skipped continue is cleared.")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(claudeFixturePrompts().count, skippedPrompts, "A skipped continue sends no turn.")
        XCTAssertFalse(automatic.exists, "A skipped continue adds no automatic message.")
    }

    // MARK: - Suggested next prompts

    static let nativePromptSuggestion = "Run the fixture tests next"
    static let inlinePromptSuggestion = "Add a regression test for this"
    static let generatedPromptSuggestion = "Show me the generated diff"
    static let promptSuggestionDraft = "My own follow-up"
    static let promptSuggestionComment = "Unsent note"

    /// Creates a task on `provider`, opens it, and sends `message` from the composer.
    func openTaskAndSend(title: String, provider: String, message: String) throws -> String {
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
        openTask(named: title)
        sendFromComposer(message)
        return taskID
    }

    func storedPromptSuggestion(_ taskID: String) -> [String: Any]? {
        (try? runCLI(["conversation", "suggestion", taskID]))?["result"] as? [String: Any]
    }

    /// The chip once it shows `text`, after the turn that suggested it ended.
    func waitForPromptSuggestionChip(_ text: String, timeout: TimeInterval = 40) -> XCUIElement {
        let chip = element("prompt-suggestion-chip")
        XCTAssertTrue(waitUntil({ chip.exists && self.accessibleLabelOrValue(of: chip).contains(text) }, timeout: timeout),
                      "The suggestion \(text) should show above the composer.")
        return chip
    }

    // case-contract: test_prompt_suggestion_claude_native | A Claude task's turn launches Claude Code with --prompt-suggestions, and the prompt_suggestion Claude Code reports a moment after the turn's result becomes the task's suggested next prompt, with source native and the finished turn's ID, without any fallback call. `conversation suggestion --send` sends exactly that text as the next user message through the normal send path, and the next turn's own suggestion replaces it under the new turn's ID. A draft and an unsent comment saved before `--send` stay the task's saved prompt and pending comment and are not sent with the suggestion, and a typed `conversation send` replaces the suggestion it answered with its own turn's. In the visible UI the suggestion shows as a chip above the composer once the turn ends and stays while the user types and leaves an unsent comment; clicking it sends only the suggestion as the user's message and leaves the typed text in the composer and the comment unsent, the chip is gone while that turn runs, and sending the typed text afterwards sends the comment with it and clears the next chip too.
    func test_prompt_suggestion_claude_native() throws {
        let executable = try XCTUnwrap(try installClaudeFixture(named: "claude-fixture-ui-suggestions")["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend(title: "Claude suggestion", provider: "claude", message: "Tell me a very short dog story.")
        let chip = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        let stored = try XCTUnwrap(storedPromptSuggestion(taskID))
        XCTAssertEqual(stored["source"] as? String, "native", "The chip shows Claude's own suggestion.")
        attachScreenshot(named: "Claude's suggested next prompt above the composer")
        attachElementScreenshot(chip, named: "Suggested next prompt chip")

        // The chip stays while the user types, and clicking it sends only the suggestion.
        let composer = element("message-composer")
        replaceComposerText(with: Self.promptSuggestionDraft)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(chip.exists, "The chip stays while the user has typed text.")
        attachScreenshot(named: "The chip stays above the user's typed text")

        // An unsent comment on the answer waits for the typed send too.
        let answer = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant-message-"))
            .allElementsBoundByIndex.last?.descendants(matching: .staticText).firstMatch
        let answerText = try XCTUnwrap(answer)
        XCTAssertTrue(answerText.waitToExist(timeout: 10), "The agent's answer shows.")
        answerText.click()
        answerText.typeKey("a", modifierFlags: .command)
        addCommentFromSelection(Self.promptSuggestionComment)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 1 }, timeout: 10),
                      "The comment is saved as unsent.")
        XCTAssertTrue(chip.exists, "The chip stays while a comment is unsent.")
        attachScreenshot(named: "The chip stays with typed text and an unsent comment")

        let promptsBefore = claudeFixturePrompts().count
        // The fixture holds the sent turn as it starts, so the chip is checked while that turn runs.
        FileManager.default.createFile(atPath: executable + ".launch-pause", contents: Data())
        defer { try? FileManager.default.removeItem(atPath: executable + ".launch-pause") }
        chip.click()
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".launch-ready") }, timeout: 15), "The sent turn starts.")
        XCTAssertTrue(waitUntil({ !chip.exists }, timeout: 5), "The chip goes away once its suggestion is sent.")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(chip.exists, "No chip shows while the sent turn runs.")
        XCTAssertEqual(composer.value as? String, Self.promptSuggestionDraft, "The typed text stays in the composer.")
        attachScreenshot(named: "The suggestion's turn runs with the typed text still in the composer")
        try? FileManager.default.removeItem(atPath: executable + ".launch-pause")
        FileManager.default.createFile(atPath: executable + ".launch-release", contents: Data())
        XCTAssertTrue(waitUntil({ self.claudeFixturePrompts().dropFirst(promptsBefore).contains { $0.hasSuffix(Self.nativePromptSuggestion) } }, timeout: 30),
                      "Clicking the chip sends the suggestion to Claude.")
        XCTAssertFalse(claudeFixturePrompts().dropFirst(promptsBefore).contains { $0.contains(Self.promptSuggestionDraft) },
                       "The typed text is not sent with the suggestion.")
        XCTAssertFalse(claudeFixturePrompts().dropFirst(promptsBefore).contains { $0.contains(Self.promptSuggestionComment) || $0.contains("playhouse-comment-context") },
                       "The unsent comment is not sent with the suggestion.")
        XCTAssertEqual(try taskRecord(id: taskID)?["pendingCommentCount"] as? Int, 1, "The comment stays unsent after the suggestion goes.")
        XCTAssertTrue(waitUntil({ (try? self.historyTexts(taskID: taskID))?.contains(Self.nativePromptSuggestion) == true }, timeout: 30),
                      "The suggestion is the user's next message in the transcript.")
        let sent = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "user-message-", Self.nativePromptSuggestion)
        ).firstMatch
        XCTAssertTrue(sent.waitToExist(timeout: 15), "The sent suggestion shows as the user's message bubble.")
        attachScreenshot(named: "The suggestion sent as the user's message")
        attachElementScreenshot(sent, named: "The sent suggestion as the user's message")

        // The suggestion's turn suggests again; sending the typed text clears that chip too.
        let next = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        XCTAssertEqual(composer.value as? String, Self.promptSuggestionDraft, "The typed text is still in the composer.")
        for marker in [".launch-ready", ".launch-release"] { try? FileManager.default.removeItem(atPath: executable + marker) }
        FileManager.default.createFile(atPath: executable + ".launch-pause", contents: Data())
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".launch-ready") }, timeout: 15), "The typed turn starts.")
        XCTAssertTrue(waitUntil({ !next.exists }, timeout: 5), "A typed send clears the suggestion.")
        XCTAssertEqual(composer.value as? String ?? "", "", "The typed text is sent from the composer.")
        attachScreenshot(named: "No chip while the typed message's turn runs")
        try? FileManager.default.removeItem(atPath: executable + ".launch-pause")
        FileManager.default.createFile(atPath: executable + ".launch-release", contents: Data())
        XCTAssertTrue(waitUntil({ self.claudeFixturePrompts().contains { $0.contains(Self.promptSuggestionDraft) && $0.contains(Self.promptSuggestionComment) } }, timeout: 30),
                      "The typed send carries the comment the suggestion left unsent.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 0 }, timeout: 10),
                      "The typed send sends the comment.")
    }

    // case-contract: test_prompt_suggestion_codex_inline | A Codex task's instructions ask the agent to end its final answer with a <next-prompt> tag; the tag is removed from the answer the transcript stores and shows and is held back from the streamed text, and its text becomes the task's suggestion with source inline, without any fallback call. In the visible UI the answer shows without the tag and the suggestion shows as a chip above the empty composer.
    func test_prompt_suggestion_codex_inline() throws {
        _ = try installCodexFixture(named: "codex-fixture-ui-inline-suggestion-unique-turns-success")
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend(title: "Codex suggestion", provider: "codex", message: "Summarize the workspace.")
        let chip = waitForPromptSuggestionChip(Self.inlinePromptSuggestion)
        XCTAssertEqual(try XCTUnwrap(storedPromptSuggestion(taskID))["source"] as? String, "inline")
        let answers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant-message-"))
        XCTAssertTrue(answers.firstMatch.waitToExist(timeout: 15), "The agent's answer shows.")
        for answer in answers.allElementsBoundByIndex {
            let text = accessibleLabelOrValue(of: answer)
            for hidden in ["<next-prompt>", "</next-prompt>", Self.inlinePromptSuggestion] {
                XCTAssertFalse(text.contains(hidden), "The shown answer leaves out the suggestion line (\(hidden)): \(text)")
            }
        }
        let stored = try historyTexts(taskID: taskID)
        XCTAssertFalse(stored.contains { $0.contains("<next-prompt>") || $0.contains("</next-prompt>") || $0.contains(Self.inlinePromptSuggestion) },
                       "The stored answer has no suggestion line.")
        attachScreenshot(named: "Codex answer without its tag and the inline suggestion chip")
        attachElementScreenshot(chip, named: "Codex inline suggestion chip")
    }

    // case-contract: test_prompt_suggestion_generated_fallback_minimal_context | When a turn ends without its provider's own suggestion (a Codex answer with no tag, a Claude turn with no prompt_suggestion), Playhouse asks the provider's cheapest model once, and its answer becomes the suggestion with source generated. The call sends only the prompt-suggestion system prompt (a changed prompt-suggestion prompt is what it sends) and the agent's last message: on Codex an ephemeral, read-only thread in an empty folder whose base instructions are that prompt, on Codex's small model with no developer instructions, low effort, and the bare helper config an untitled task's title thread also uses: project docs, skill and app instructions, web search and the multi-agent, app, plugin and shell features turned off; on Claude Code a run on Haiku whose --system-prompt replaces Claude Code's own, with no tools, slash commands, setting sources or MCP servers, no appended instructions, settings or added folders, in an empty folder. The suggestion persists across a daemon restart. In the visible UI the generated suggestion shows as a chip above the composer.
    func test_prompt_suggestion_generated_fallback_minimal_context() throws {
        let environment = try installCodexFixture(named: "codex-fixture-ui-generated-suggestion-unique-turns-success")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"])
        FileManager.default.createFile(atPath: executable + ".no-inline", contents: Data())
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend(title: "Generated suggestion", provider: "codex", message: "Summarize the workspace.")
        let chip = waitForPromptSuggestionChip(Self.generatedPromptSuggestion)
        XCTAssertEqual(try XCTUnwrap(storedPromptSuggestion(taskID))["source"] as? String, "generated")
        let calls = (try? String(contentsOfFile: executable + ".minimal-calls", encoding: .utf8))?
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? []
        XCTAssertEqual(calls.count, 1, "One minimal call generated the suggestion.")
        let start = try XCTUnwrap(calls.first?["threadStart"] as? [String: Any])
        XCTAssertNotNil(start["baseInstructions"] as? String, "Playhouse's prompt replaces Codex's own.")
        XCTAssertNil(start["developerInstructions"] as? String, "No task instructions reach the call.")
        attachScreenshot(named: "Playhouse-generated suggestion above the composer")
        attachElementScreenshot(chip, named: "Generated suggestion chip")
    }

    // case-contract: test_prompt_suggestion_disabled_dismiss_and_failures | `settings get` reports prompt suggestions on by default, and `settings set-prompt-suggestions off` turns them off: a Claude turn then launches without --prompt-suggestions, a Codex thread's instructions carry no suggestion rule, no fallback call runs and no suggestion is shown; turning them on again restores them. `conversation suggestion --dismiss` clears a suggestion, after which `--send` fails with no_suggestion; an unknown task is rejected. A fallback call that fails (on Claude an error result, on Codex a failed turn) leaves no suggestion and records a diagnostic, and an OpenCode task never gets a suggestion. In the visible UI the chip ends in a send arrow and has no dismiss button, and a CLI dismiss removes the shown chip, and the Settings toggle turns suggestions off (no chip after the next turn) and back on (the chip returns after the next turn).
    func test_prompt_suggestion_disabled_dismiss_and_failures() throws {
        _ = try installClaudeFixture(named: "claude-fixture-ui-suggestions-off")
        launchApp(defaultParent: fixture.parent.path)
        func storedSetting() -> Bool? {
            (try? runCLI(["settings", "get"])["result"] as? [String: Any])?["promptSuggestions"] as? Bool
        }
        XCTAssertEqual(storedSetting(), true, "Suggestions are on by default.")
        let taskID = try openTaskAndSend(title: "Dismissed suggestion", provider: "claude", message: "Tell me a very short dog story.")
        let chip = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        XCTAssertTrue(element("prompt-suggestion-send-icon").waitToExist(timeout: 5), "The chip ends in a send arrow.")
        XCTAssertFalse(element("prompt-suggestion-dismiss").exists, "The chip has no dismiss button: clicking it sends.")
        attachElementScreenshot(chip, named: "Suggestion chip with its send arrow")
        _ = try runCLI(["conversation", "suggestion", taskID, "--dismiss"])
        XCTAssertTrue(waitUntil({ !chip.exists }, timeout: 10), "A CLI dismiss removes the shown chip.")
        XCTAssertTrue(waitUntil({ self.storedPromptSuggestion(taskID) == nil }, timeout: 10), "Dismissing clears the stored suggestion.")
        assertCLIError(try runCLI(["conversation", "suggestion", taskID, "--send"], expectedStatus: 1), code: "no_suggestion")

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settingsWindow.waitToExist(timeout: 10), "Workspace Settings did not open.")
        let toggle = settingsWindow.descendants(matching: .any).matching(identifier: "prompt-suggestions-toggle").firstMatch
        XCTAssertTrue(toggle.waitToExist(timeout: 5), "Settings should expose the prompt suggestions toggle.")
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 1)
        toggle.click()
        XCTAssertTrue(waitUntil({ storedSetting() == false }, timeout: 10), "The toggle turns suggestions off in the settings the CLI reads.")
        XCTAssertTrue(waitUntil({ (toggle.value as? NSNumber)?.intValue == 0 }, timeout: 5))
        attachScreenshot(named: "Workspace Settings with suggested next prompts turned off")
        attachElementScreenshot(toggle, named: "Suggested next prompt toggle turned off")
        let preferences = settingsWindow
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitUntil({ !preferences.exists }, timeout: 5))

        sendFromComposer("Another short story.")
        XCTAssertTrue(waitUntil({ (try? self.historyTexts(taskID: taskID))?.contains { $0.contains("Another short story.") } == true }, timeout: 30))
        XCTAssertTrue(waitUntil({ ["Review", "Waiting Response"].contains((try? self.taskRecord(id: taskID)?["status"] as? String) ?? "") }, timeout: 60))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(chip.exists, "No chip shows while suggestions are off.")
        XCTAssertNil(storedPromptSuggestion(taskID))
        attachScreenshot(named: "No suggestion chip while suggestions are off")

        // Back on through the same toggle: the next turn's suggestion shows again.
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settingsWindow.waitToExist(timeout: 10), "Workspace Settings did not reopen.")
        let reopened = settingsWindow.descendants(matching: .any).matching(identifier: "prompt-suggestions-toggle").firstMatch
        XCTAssertTrue(reopened.waitToExist(timeout: 5))
        XCTAssertEqual((reopened.value as? NSNumber)?.intValue, 0, "The toggle reopens showing suggestions off.")
        reopened.click()
        XCTAssertTrue(waitUntil({ storedSetting() == true }, timeout: 10), "The toggle turns suggestions back on in the settings the CLI reads.")
        XCTAssertTrue(waitUntil({ (reopened.value as? NSNumber)?.intValue == 1 }, timeout: 5))
        attachElementScreenshot(reopened, named: "Suggested next prompt toggle turned back on")
        let reopenedWindow = settingsWindow
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitUntil({ !reopenedWindow.exists }, timeout: 5))
        sendFromComposer("One more story.")
        let returned = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        attachElementScreenshot(returned, named: "The chip returns after turning suggestions back on")
    }
}
