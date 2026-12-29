import Foundation
import XCTest

extension PlayhouseUITests {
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

    /// The automatic message bubble with `text`, and whether its sender label says Playhouse.
    func automaticPlayhouseMessage(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "playhouse-message-", text)
        ).firstMatch
    }

    /// The window side of a usage limit: the Blocked header says when the task continues, a
    /// draft typed meanwhile stays in the composer, and the tick's automatic continue appears as
    /// a message from Playhouse while the draft is still there. With `expectedContinueAt`, the
    /// continue is at that time.
    func assertUsageLimitContinuesInWindow(
        taskID: String, title: String, environment: [String: String], expectedContinueAt: Date? = nil, sendLimited: () throws -> Void
    ) throws {
        try sendLimited()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) == "Blocked" }, timeout: 30), "The usage limit blocks the task.")
        let blocked = try XCTUnwrap(taskRecord(id: taskID))
        let continueAt = try XCTUnwrap(scheduleDate(blocked["limitContinueAt"] as? String), "The task holds its automatic continue.")
        if let expectedContinueAt {
            XCTAssertEqual(continueAt.timeIntervalSince1970, expectedContinueAt.timeIntervalSince1970, accuracy: 1,
                           "The continue is a minute after the reset of the window that blocks.")
        }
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
        // The row is drawn again as the transcript reloads around the new turn, so its label can
        // leave the hierarchy for a moment right after it first appears; its text is waited for.
        XCTAssertTrue(waitUntil({ sender.exists && self.accessibleLabelOrValue(of: sender).contains("Automatic message from Playhouse") }, timeout: 5),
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

    // case-contract: test_claude_usage_limit_auto_continues | A Claude turn that Claude Code rejects for the plan's usage limit (a rejected rate_limit_event naming the 5-hour session window as the limiting one, whose per-window breakdown also shows a weekly window with capacity that resets days later, then an error result) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the blocking session window's reset, not the weekly window's, shown as limitContinueAt in task get. It is not a user schedule: schedule list leaves it out and the task has no schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the same session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    func test_claude_usage_limit_auto_continues() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-usage-limit")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try XCTUnwrap((try runCLI([
            "task", "create", "--title", "Claude usage limit", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["task", "draft", taskID, "--text", ""])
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

    /// Pixels drawn in the accent (blue) color in the trailing quarter of a capture's interior,
    /// clear of its border.
    func trailingAccentPixels(_ image: NSImage) -> Int {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        let bitmap = NSBitmapImageRep(cgImage: cg)
        let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
        var count = 0
        for x in (width * 7 / 10)..<(width * 95 / 100) {
            for y in (height / 5)..<(height * 4 / 5) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.blueComponent - color.redComponent > 0.3 { count += 1 }
            }
        }
        return count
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

    // case-contract: test_prompt_suggestion_edit_into_draft | `conversation suggestion --edit` puts the task's suggested next prompt in the composer draft without sending it: with no draft the task's saved prompt becomes the suggestion's text as an unsent draft, no turn starts and the suggestion stays. With a typed draft `--edit` fails with draft_exists and leaves the draft as it was, and `--edit --replace-draft` replaces the draft's text with the suggestion and keeps its image. With no suggestion `--edit` fails with no_suggestion, and an unknown task is rejected. Editing is Playhouse-owned and provider neutral (the suggestion and the draft are stored the same way for every provider), so one representative provider (Claude) covers it. In the visible UI the chip has an edit button beside its send arrow. With an empty composer clicking it puts the suggestion in the composer without sending it, and the draft is saved. With typed text it first asks whether to replace the draft: Keep Draft leaves the typed text, and Replace puts the suggestion in the composer and saves it as the draft. Nothing is sent until the user changes the text and sends it, which sends the edited text as the user's message.
    func test_prompt_suggestion_edit_into_draft() throws {
        _ = try installClaudeFixture(named: "claude-fixture-ui-suggestion-edit")
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend(title: "Edit a suggestion", provider: "claude", message: "Tell me a very short dog story.")
        let chip = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        let edit = element("prompt-suggestion-edit-button")
        XCTAssertTrue(edit.waitToExist(timeout: 5), "The chip has an edit button beside its send arrow.")
        XCTAssertEqual(edit.label, "Edit suggested prompt")
        XCTAssertLessThan(abs(edit.frame.midY - chip.frame.midY), 4, "The edit button sits in the chip's row.")
        XCTAssertGreaterThanOrEqual(edit.frame.minX, chip.frame.maxX - 2, "The edit button follows the send arrow.")
        attachScreenshot(named: "Suggestion chip with its edit button")
        attachRegionScreenshot([chip, edit], named: "Send arrow and edit button in the suggestion chip")

        // With an empty composer, editing puts the suggestion there at once and sends nothing.
        let composer = element("message-composer")
        let promptsBefore = claudeFixturePrompts().count
        edit.click()
        XCTAssertTrue(waitUntil({ composer.value as? String == Self.nativePromptSuggestion }, timeout: 5),
                      "Editing puts the suggestion in the empty composer.")
        XCTAssertFalse(app.sheets.containing(.staticText, identifier: "Replace your draft?").firstMatch.exists,
                       "An empty composer is filled without asking.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["savedPrompt"] as? String) == Self.nativePromptSuggestion }, timeout: 10),
                      "The edited suggestion is saved as the draft.")
        XCTAssertTrue(chip.exists, "The chip stays until the next send.")
        XCTAssertEqual(claudeFixturePrompts().count, promptsBefore, "Editing the suggestion sends nothing.")
        attachScreenshot(named: "The suggestion in the composer, ready to edit")

        // Typed text is replaced only after the user confirms.
        replaceComposerText(with: Self.promptSuggestionDraft)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["savedPrompt"] as? String) == Self.promptSuggestionDraft }, timeout: 10),
                      "The typed text is saved as the draft before the edit.")
        edit.click()
        let confirmation = app.sheets.containing(.staticText, identifier: "Replace your draft?").firstMatch
        XCTAssertTrue(confirmation.waitToExist(timeout: 5), "Editing over typed text asks before replacing it.")
        attachScreenshot(named: "Replace your draft? confirmation")
        attachElementScreenshot(confirmation, named: "Replace draft confirmation choices")
        element("keep-draft-for-suggestion-button").click()
        XCTAssertTrue(waitForDisappearance(confirmation, timeout: 5))
        XCTAssertEqual(composer.value as? String, Self.promptSuggestionDraft, "Keep Draft leaves the typed text.")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try taskRecord(id: taskID)?["savedPrompt"] as? String, Self.promptSuggestionDraft, "Keep Draft leaves the saved draft.")
        edit.click()
        XCTAssertTrue(confirmation.waitToExist(timeout: 5))
        element("replace-draft-with-suggestion-button").click()
        XCTAssertTrue(waitUntil({ composer.value as? String == Self.nativePromptSuggestion }, timeout: 5),
                      "Replace puts the suggestion in the composer.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["savedPrompt"] as? String) == Self.nativePromptSuggestion }, timeout: 10),
                      "The replaced draft is saved.")
        attachScreenshot(named: "Replace puts the suggestion in the composer")
        XCTAssertEqual(claudeFixturePrompts().count, promptsBefore, "Replacing the draft sends nothing.")

        // The user changes the suggestion and sends it themselves.
        let edited = Self.nativePromptSuggestion + " and report any failures"
        replaceComposerText(with: edited)
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.claudeFixturePrompts().dropFirst(promptsBefore).contains { $0.hasSuffix(edited) } }, timeout: 30),
                      "Sending sends the edited suggestion.")
        XCTAssertTrue(waitUntil({ (try? self.historyTexts(taskID: taskID))?.contains(edited) == true }, timeout: 30),
                      "The edited text is the user's next message.")
        let sent = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "user-message-", edited)
        ).firstMatch
        XCTAssertTrue(sent.waitToExist(timeout: 15), "The edited suggestion shows as the user's message bubble.")
        attachScreenshot(named: "The edited suggestion sent as the user's message")
    }

    // case-contract: test_prompt_suggestion_codex_missing_updates | A Codex update after dismissal leaves no chip. Failed, null and absent updates each yield one generated suggestion for the new turn.
    func test_prompt_suggestion_codex_missing_updates() throws {
        let environment = try installCodexFixture(named: "codex-fixture-ui-missing-updates-unique-turns-success")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"])
        let base = executable
        let control = base + ".prediction-mode"
        try "hold".write(toFile: control, atomically: true, encoding: .utf8)
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend(title: "Missing updates", provider: "codex", message: "Check hold")
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: base + ".held") }, timeout: 30))
        _ = try runCLI(["conversation", "suggestion", taskID, "--dismiss"])
        try FileManager.default.removeItem(atPath: control)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: base + ".released") }, timeout: 10))
        Thread.sleep(forTimeInterval: 2)  // several resolver polls, so a late store would show
        XCTAssertNil(storedPromptSuggestion(taskID))
        XCTAssertFalse(element("prompt-suggestion-chip").exists)
        attachAppWindowScreenshot(named: "Late prediction dismissed")
        var turns = Set<String>()
        for mode in ["failed", "null", "absent"] {
            try mode.write(toFile: control, atomically: true, encoding: .utf8)
            sendFromComposer("Check " + mode)
            XCTAssertTrue(waitUntil({
                guard let current = self.storedPromptSuggestion(taskID), current["source"] as? String == "generated",
                      let turn = current["turnID"] as? String else { return false }
                return turns.insert(turn).inserted
            }, timeout: 30))
            _ = waitForPromptSuggestionChip(Self.generatedPromptSuggestion)
        }
        attachAppWindowScreenshot(named: "Generated after absent prediction")
        let calls = try String(contentsOfFile: base + ".minimal-calls", encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(calls.count, 3)
    }

    // case-contract: test_prompt_suggestion_codex_native | Codex receives one prediction request for the completed thread and turn without an inline rule. Only the first matching update becomes a native suggestion. The chip waits for a click before it sends the suggested text.
    func test_prompt_suggestion_codex_native() throws {
        let environment = try installCodexFixture(named: "codex-fixture-ui-native-suggestion-unique-turns-success")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"])
        launchApp(defaultParent: fixture.parent.path)
        let taskID = try openTaskAndSend(title: "Codex suggestion", provider: "codex", message: "Summarize the workspace.")
        let chip = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        XCTAssertEqual(try XCTUnwrap(storedPromptSuggestion(taskID))["source"] as? String, "native")
        XCTAssertFalse(try historyTexts(taskID: taskID).contains(Self.nativePromptSuggestion))
        let methods = try String(contentsOfFile: executable + ".methods", encoding: .utf8).split(separator: "\n")
        let data = try Data(contentsOf: URL(fileURLWithPath: executable + ".history"))
        let history = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let instructions = history?["threadStartDeveloperInstructions"] as? String ?? ""
        XCTAssertEqual(methods.filter { $0 == "thread/prediction/request" }.count, 1)
        XCTAssertFalse(instructions.contains("<next-prompt>"))
        attachElementScreenshot(chip, named: "Native prediction")
        attachAppWindowScreenshot(named: "Codex native suggestion")
        chip.click()
        XCTAssertTrue(waitUntil({ (try? self.historyTexts(taskID: taskID))?.contains(Self.nativePromptSuggestion) == true }, timeout: 30))
        let sent = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "user-message-", Self.nativePromptSuggestion)
        ).firstMatch
        XCTAssertTrue(sent.waitToExist(timeout: 15))
        attachElementScreenshot(sent, named: "Sent prediction")
        attachAppWindowScreenshot(named: "Codex suggestion sent")
    }

    // case-contract: test_prompt_suggestion_codex_inline | A legacy Codex answer carries a <next-prompt> tag without an instruction. When the server rejects prediction requests, Playhouse hides the tag from the stream and transcript and shows its text as an inline suggestion above the composer.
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

    // case-contract: test_prompt_suggestion_disabled_dismiss_and_failures | `settings get` reports prompt suggestions on by default, and `settings set-prompt-suggestions off` turns them off: a Claude turn then launches without --prompt-suggestions, a Codex thread's instructions carry no suggestion rule, no fallback call runs and no suggestion is shown; turning them on again restores them. `conversation suggestion --dismiss` clears a suggestion, after which `--send` fails with no_suggestion; an unknown task is rejected. A fallback call that fails (on Claude an error result, on Codex a failed turn) leaves no suggestion and records a diagnostic, and an OpenCode task never gets a suggestion. In the visible UI the chip ends in a send arrow and has no dismiss button, and a CLI dismiss removes the shown chip, and the Settings toggle turns suggestions off (no chip after the next turn) and back on (the chip returns after the next turn). Reopening an unanswered conversation recovers a missing suggestion as generated without a send. Recovery respects dismissal and the off switch.
    func test_prompt_suggestion_disabled_dismiss_and_failures() throws {
        _ = try installClaudeFixture(named: "claude-fixture-ui-suggestions-off")
        launchApp(defaultParent: fixture.parent.path)
        func storedSetting() -> Bool? {
            (try? runCLI(["settings", "get"])["result"] as? [String: Any])?["promptSuggestions"] as? Bool
        }
        XCTAssertEqual(storedSetting(), true, "Suggestions are on by default.")
        let taskID = try openTaskAndSend(title: "Dismissed suggestion", provider: "claude", message: "Tell me a very short dog story.")
        let chip = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        // The chip's send part is one labeled button, which macOS exposes without its children, so the
        // arrow is checked where it is drawn: the only accent-colored mark at the chip's end
        // (its text is primary and its fill and border are faint accent tints).
        XCTAssertTrue(waitUntil({ self.trailingAccentPixels(chip.screenshot().image) > 10 }, timeout: 5), "The chip ends in a send arrow.")
        XCTAssertFalse(element("prompt-suggestion-dismiss").exists, "The chip has no dismiss button: clicking it sends.")
        attachElementScreenshot(chip, named: "Suggestion chip with its send arrow")
        _ = try runCLI(["conversation", "suggestion", taskID, "--dismiss"])
        XCTAssertTrue(waitUntil({ !chip.exists }, timeout: 10), "A CLI dismiss removes the shown chip.")
        XCTAssertTrue(waitUntil({ self.storedPromptSuggestion(taskID) == nil }, timeout: 10), "Dismissing clears the stored suggestion.")
        assertCLIError(try runCLI(["conversation", "suggestion", taskID, "--send"], expectedStatus: 1), code: "no_suggestion")
        element("back-to-board-button").click()
        openTask(named: "Dismissed suggestion")
        waitForConversationLoad()
        XCTAssertFalse(element("prompt-suggestion-chip").waitForExistence(timeout: 3))
        XCTAssertNil(storedPromptSuggestion(taskID))
        attachScreenshot(named: "Dismissed suggestion stays hidden after reopen")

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
        // Reopening while suggestions are off must not recover one either.
        element("back-to-board-button").click()
        openTask(named: "Dismissed suggestion")
        waitForConversationLoad()
        XCTAssertFalse(element("prompt-suggestion-chip").waitForExistence(timeout: 3), "Reopening while suggestions are off recovers no chip.")
        XCTAssertNil(storedPromptSuggestion(taskID), "Recovery respects the off switch.")
        attachScreenshot(named: "No recovered suggestion while suggestions are off")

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
        element("back-to-board-button").click()
        openTask(named: "Dismissed suggestion")
        let recovered = waitForPromptSuggestionChip(Self.generatedPromptSuggestion)
        XCTAssertEqual(storedPromptSuggestion(taskID)?["source"] as? String, "generated")
        XCTAssertFalse(try historyTexts(taskID: taskID).contains(Self.generatedPromptSuggestion))
        attachScreenshot(named: "Conversation with recovered suggestion")
        attachElementScreenshot(recovered, named: "Recovered suggestion after reopen")
        sendFromComposer("One more story.")
        let returned = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        attachElementScreenshot(returned, named: "The chip returns after turning suggestions back on")

        // A fresh view recovers too: an answer left without a suggestion, then a relaunch, so
        // the conversation opens through its first load rather than a kept-alive panel.
        _ = try runCLI(["settings", "set-prompt-suggestions", "off"])
        sendFromComposer("A last story.")
        XCTAssertTrue(waitUntil({ (try? self.historyTexts(taskID: taskID))?.contains { $0.contains("A last story.") } == true }, timeout: 30))
        XCTAssertTrue(waitForStatus(taskID, "Waiting Response", timeout: 60))
        XCTAssertTrue(waitUntil({ self.storedPromptSuggestion(taskID) == nil }, timeout: 10), "The last answer has no suggestion.")
        _ = try runCLI(["settings", "set-prompt-suggestions", "on"])
        relaunchApp()
        openTask(named: "Dismissed suggestion")
        let fresh = waitForPromptSuggestionChip(Self.generatedPromptSuggestion)
        XCTAssertEqual(storedPromptSuggestion(taskID)?["source"] as? String, "generated", "A fresh open recovers the suggestion.")
        XCTAssertFalse(try historyTexts(taskID: taskID).contains(Self.generatedPromptSuggestion), "Recovery never sends.")
        attachElementScreenshot(fresh, named: "Recovered suggestion after a relaunch")
    }

    // MARK: Epics

    /// The result of a CLI call that must succeed.
    func epicCLI(_ arguments: [String]) throws -> [String: Any] {
        try XCTUnwrap(try runCLI(arguments)["result"] as? [String: Any], "CLI \(arguments) returned no object.")
    }

    // case-contract: test_epic_groups_backlog_tasks_and_reports_progress | An epic groups board tasks under a title and can be renamed (in the window from its right-click menu): tasks join it at creation or later, a task added to another epic leaves its first one, and removed tasks stay on the board as ordinary tasks; every task record names its epic. The epic counts its tasks as waiting (Backlog), in progress (In Progress, Waiting Response, Review or Blocked) and done, keeps started and done tasks as members with their statuses (in the window its in progress and done counts list those titles, and a title opens its task), and saves whether it is open across fresh CLI reads (in the window, opening it from its header leaves the Backlog column where it was, and the header's help tag doesn't come back over the counts the click uncovered while the pointer stays on the header). It can be marked done only once every task is done, which takes it off the epic list (epic list --all still shows it); a task of it leaving Done, a task added to it, or reopening it returns it to the list. Blank titles, unknown epics, removing a task that isn't a member, and marking an unfinished or empty epic done are rejected without changing anything.
    func test_epic_groups_backlog_tasks_and_reports_progress() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        launchApp(defaultParent: fixture.parent.path)
        let titles = ["Design welcome screen", "Add sample repository picker", "Write first-run tips", "Audit onboarding flow"]
        for title in titles { try createTaskFixture(title: title, roots: [fixture.primary.path]) }
        let ids = try titles.map { try taskID(named: $0) }
        let cards = ids.map { element("task-card-\($0.uppercased())") }
        assertCLIError(try runCLI(["epic", "create", "--title", " "], expectedStatus: 2), code: "invalid_argument")
        let epic = try epicCLI(["epic", "create", "--title", "Onboarding", "--task", ids[0], "--task", ids[1], "--task", ids[2]])
        let epicID = try XCTUnwrap(epic["id"] as? String)
        let epicTasks = element("epic-tasks-\(epicID)")
        func isInsideEpic(_ index: Int) -> Bool { epicTasks.exists && epicTasks.descendants(matching: .any)["task-card-\(ids[index].uppercased())"].exists }

        // Closed, the epic is just its title: its tasks' cards and its progress header stay inside it.
        let backlog = element("column-backlog")
        let toggle = element("epic-toggle-\(epicID)")
        XCTAssertTrue(element("epic-\(epicID)").waitToExist(timeout: 10), "The epic should appear in the Backlog.")
        XCTAssertEqual(toggle.label, "Onboarding, 3 tasks", "The header names the epic and counts its tasks.")
        XCTAssertEqual(element("epic-card-\(epicID)").label, "Onboarding", "The closed epic's card is named by its title.")
        let waiting = element("epic-waiting-\(epicID)")
        let started = element("epic-started-\(epicID)")
        let done = element("epic-done-\(epicID)")
        XCTAssertFalse(element("epic-progress-\(epicID)").exists, "A closed epic shows no progress header.")
        XCTAssertFalse(waiting.exists, "The counts are inside the open epic only.")
        XCTAssertFalse(element("epic-actions-\(epicID)").exists, "The epic has no actions button; its menu is the right-click menu.")
        let tileTexts = element("epic-\(epicID)").descendants(matching: .staticText).allElementsBoundByIndex.map { accessibleLabelOrValue(of: $0) }
        XCTAssertFalse(tileTexts.contains { $0 == "EPIC" || $0.hasSuffix("tasks") }, "The closed tile shows no EPIC label and no task counter: \(tileTexts).")
        for card in cards.prefix(3) { XCTAssertFalse(card.exists, "A closed epic hides its waiting tasks.") }
        XCTAssertTrue(backlog.buttons[titles[3]].waitToExist(timeout: 5), "A task outside the epic stays a Backlog card.")

        // Renamed from its right-click menu, like any card.
        element("epic-card-\(epicID)").rightClick()
        let renameItem = app.menuItems.matching(identifier: "rename-epic-menu-item-\(epicID)").firstMatch
        XCTAssertTrue(renameItem.waitToExist(timeout: 5), "The epic's right-click menu offers Rename Epic.")
        renameItem.click()
        let renameField = element("rename-task-title-field")
        XCTAssertTrue(renameField.waitToExist(timeout: 5))
        renameField.click()
        renameField.typeKey("a", modifierFlags: .command)
        renameField.typeText("Onboarding revamp")
        element("save-task-rename-button").click()
        XCTAssertTrue(waitUntil({ toggle.label == "Onboarding revamp, 3 tasks" }, timeout: 5), "The renamed title shows on the epic.")
        XCTAssertEqual(try epicCLI(["epic", "get", epicID])["title"] as? String, "Onboarding revamp")

        try seedTaskStatus("In Progress", taskIDs: [ids[0]])
        try seedTaskStatus("Blocked", taskIDs: [ids[1]])
        assertTaskVisible(titles[0], inColumn: "In Progress")
        assertTaskVisible(titles[1], inColumn: "Blocked")
        let blockedTag = element("task-epic-tag-\(ids[1].uppercased())")
        XCTAssertTrue(blockedTag.waitToExist(timeout: 5), "A started task of an epic carries the epic's tag in its column, Blocked too.")
        XCTAssertEqual(blockedTag.label, "Epic: Onboarding revamp", "The tag names the epic by its current title.")
        XCTAssertFalse(element("epic-mark-done-\(epicID)").exists, "An unfinished epic can't be marked done.")
        assertCLIError(try runCLI(["epic", "done", epicID], expectedStatus: 1), code: "invalid_transition")
        attachScreenshot(named: "Closed epic")
        attachScreenshot(named: "Closed epic close-up", around: [element("epic-\(epicID)")])

        // The header opens the epic, and the choice is saved: its progress header counts the
        // started tasks as in progress, over its waiting task's card.
        let backlogLeft = backlog.frame.minX
        toggle.click()
        XCTAssertTrue(waitUntil({ isInsideEpic(2) }, timeout: 5), "Opening the epic shows its waiting task inside it.")
        XCTAssertEqual(backlog.frame.minX, backlogLeft, accuracy: 1, "Opening the epic leaves the Backlog column where it was.")
        // The pointer rests on the header: its help tag, hidden by the click, stays away from the counts below it.
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertFalse(app.descendants(matching: .helpTag).firstMatch.exists, "The header's help tag doesn't come back over the epic's counts after the click.")
        XCTAssertEqual(toggle.value as? String, "Expanded")
        XCTAssertTrue(waitUntil({ (try? self.epicCLI(["epic", "get", epicID]))?["isExpanded"] as? Bool == true }, timeout: 5), "Opening the epic is saved.")
        XCTAssertTrue(element("epic-progress-\(epicID)").exists, "The open epic heads its tasks with its progress.")
        XCTAssertFalse(element("task-epic-tag-\(ids[2].uppercased())").exists, "A card inside its own epic carries no epic tag.")
        XCTAssertTrue(waitUntil({ started.label == "2 in progress" && waiting.label == "1 waiting" && done.label == "0 done" }, timeout: 10),
                      "The epic counts its started tasks as in progress: \(waiting.label), \(started.label), \(done.label).")
        XCTAssertFalse(done.isEnabled, "With no done task there is nothing to list.")
        attachScreenshot(named: "Open epic with its progress header and waiting task")
        attachScreenshot(named: "Open epic close-up", around: [element("epic-\(epicID)")])

        // Waiting closes the open epic, and that is saved too; the header opens it again.
        waiting.click()
        XCTAssertTrue(waitUntil({ !cards[2].exists && !epicTasks.exists && !waiting.exists }, timeout: 5), "Waiting closes the open epic.")
        XCTAssertTrue(waitUntil({ (try? self.epicCLI(["epic", "get", epicID]))?["isExpanded"] as? Bool == false }, timeout: 5))
        toggle.click()
        XCTAssertTrue(waitUntil({ isInsideEpic(2) }, timeout: 5))

        // In progress lists the started tasks' titles, and a title opens its task.
        started.click()
        XCTAssertTrue(element("epic-list-started").waitToExist(timeout: 5), "In progress opens the list of started tasks.")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: self.element("epic-list-title")) == "In progress" }, timeout: 5), "The list is titled In progress.")
        XCTAssertTrue(element("epic-list-row-\(ids[0].uppercased())").exists)
        XCTAssertTrue(element("epic-list-row-\(ids[1].uppercased())").exists)
        XCTAssertFalse(element("epic-list-row-\(ids[2].uppercased())").exists, "A waiting task isn't in progress.")
        attachScreenshot(named: "In progress list modal")
        element("epic-list-close").click()
        XCTAssertTrue(waitUntil({ !self.element("epic-list-started").exists }, timeout: 5))
        started.click()
        element("epic-list-row-\(ids[1].uppercased())").click()
        XCTAssertTrue(waitUntil({ !self.element("epic-list-started").exists }, timeout: 5), "Opening a task closes the list.")
        XCTAssertTrue(waitUntil({ accessibleLabelOrValue(of: self.element("task-view-title")) == titles[1] }, timeout: 10), "A title in the list opens its task.")
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 5))

        // Add to Epic: into another epic, which takes the task out of this one; out of an epic; into a new epic.
        let other = try XCTUnwrap(try epicCLI(["epic", "create", "--title", "Polish"])["id"] as? String)
        XCTAssertTrue(element("epic-\(other)").waitToExist(timeout: 5))
        cards[2].rightClick()
        element("move-task-to-epic-menu-item").click()
        XCTAssertTrue(element("epic-picker").waitToExist(timeout: 5), "Add to Epic opens the epic picker.")
        XCTAssertEqual(accessibleLabelOrValue(of: element("epic-picker-title")), "Add to Epic", "The picker is titled Add to Epic.")
        XCTAssertFalse(element("epic-picker-choice-\(epicID)").isEnabled, "The task's own epic can't be chosen again.")
        attachScreenshot(named: "Add to Epic picker")
        // The sheet's scroll view reports its rows unhittable to XCUI, so click the row's centre.
        element("epic-picker-choice-\(other)").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: ids[2]))?["epicID"] as? String == other }, timeout: 5), "Choosing another epic moves the task into it.")
        XCTAssertTrue(waitUntil({ self.element("epic-toggle-\(epicID)").label == "Onboarding revamp, 2 tasks" && self.element("epic-toggle-\(other)").label == "Polish, 1 task" }, timeout: 5),
                      "The task leaves its first epic for the new one.")
        XCTAssertFalse(isInsideEpic(2), "The moved task is no longer inside its first epic.")
        XCTAssertFalse(cards[2].exists, "The moved task is inside the closed second epic, not loose in the Backlog.")
        _ = try epicCLI(["epic", "add", epicID, "--task", ids[2], "--task", ids[3]])
        XCTAssertTrue(waitUntil({ isInsideEpic(3) && isInsideEpic(2) }, timeout: 5))
        cards[3].rightClick()
        element("move-task-to-epic-menu-item").click()
        XCTAssertTrue(element("epic-picker-remove").waitToExist(timeout: 5), "A task in an epic can be taken out of it.")
        element("epic-picker-remove").click()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: ids[3]))?["epicID"] == nil }, timeout: 5), "Remove from Epic takes the task out.")
        XCTAssertTrue(waitUntil({ !isInsideEpic(3) && cards[3].exists && self.element("epic-toggle-\(epicID)").label == "Onboarding revamp, 3 tasks" }, timeout: 5),
                      "The removed task is a loose Backlog card again.")
        assertCLIError(try runCLI(["epic", "remove", epicID, "--task", ids[3]], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["epic", "get", UUID().uuidString], expectedStatus: 3), code: "not_found")
        assertCLIError(try runCLI(["epic", "done", other], expectedStatus: 1), code: "invalid_transition")
        cards[3].rightClick()
        element("move-task-to-epic-menu-item").click()
        let newTitle = element("epic-picker-new-title")
        XCTAssertTrue(newTitle.waitToExist(timeout: 5))
        newTitle.click()
        newTitle.typeText("Side project")
        element("epic-picker-create").click()
        var sideProject: [String: Any]?
        XCTAssertTrue(waitUntil({
            sideProject = (try? self.runCLI(["epic", "list"])["result"] as? [[String: Any]])?.first { $0["title"] as? String == "Side project" }
            return sideProject != nil
        }, timeout: 5), "Create makes a new epic with the task in it.")
        let created = try XCTUnwrap(sideProject)
        XCTAssertEqual((created["tasks"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [ids[3]])
        XCTAssertTrue(element("epic-\(try XCTUnwrap(created["id"] as? String))").waitToExist(timeout: 5), "The new epic appears in the Backlog.")
        XCTAssertTrue(waitUntil({ !cards[3].exists }, timeout: 5), "The task is inside the closed new epic, not loose in the Backlog.")

        // Every task done: the green check marks the epic done, which takes it off the Backlog.
        try seedTaskStatus("Done", taskIDs: Array(ids.prefix(3)))
        let markDone = element("epic-mark-done-\(epicID)")
        XCTAssertTrue(markDone.waitToExist(timeout: 10), "A finished epic shows the green check.")
        XCTAssertEqual(accessibleLabelOrValue(of: element("epic-finished-\(epicID)")), "All 3 tasks done")
        done.click()
        XCTAssertTrue(element("epic-list-done").waitToExist(timeout: 5), "Done lists the done tasks.")
        for id in ids.prefix(3) { XCTAssertTrue(element("epic-list-row-\(id.uppercased())").exists) }
        attachScreenshot(named: "Done list modal")
        element("epic-list-close").click()
        XCTAssertTrue(waitUntil({ !self.element("epic-list-done").exists }, timeout: 5))
        attachScreenshot(named: "Finished epic with the green check", around: [element("epic-\(epicID)")])
        toggle.click()
        XCTAssertTrue(waitUntil({ !epicTasks.exists && (toggle.value as? String) == "Collapsed" }, timeout: 5), "The header closes the epic.")
        XCTAssertTrue(markDone.exists, "The closed finished epic still shows the green check.")
        XCTAssertTrue(waitUntil({ (try? self.epicCLI(["epic", "get", epicID]))?["isExpanded"] as? Bool == false }, timeout: 5), "Closing the epic from its header is saved.")
        markDone.click()
        XCTAssertTrue(waitUntil({ !self.element("epic-\(epicID)").exists }, timeout: 5), "A done epic leaves the Backlog.")
        XCTAssertNotNil(try epicCLI(["epic", "get", epicID])["completedAt"], "Marking the epic done is saved.")
        assertCLIError(try runCLI(["epic", "done", epicID], expectedStatus: 1), code: "invalid_transition")
        XCTAssertEqual((try runCLI(["epic", "list", "--all"])["result"] as? [[String: Any]])?.contains { $0["id"] as? String == epicID }, true)

        // A follow-up on a done task brings the epic back; finishing the task again shows the
        // check, and the epic stays until it is marked done again.
        element("done-archive-button").click()
        let archived = element("done-archive-task-\(ids[1].uppercased())")
        XCTAssertTrue(archived.waitToExist(timeout: 10))
        archived.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        try completeCurrentTaskWithFixtureAnswers(taskTitle: titles[1], prompt: "One more fix.")
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 5))
        XCTAssertTrue(element("epic-\(epicID)").waitToExist(timeout: 10), "A task leaving Done returns its epic to the Backlog.")
        XCTAssertNil(try epicCLI(["epic", "get", epicID])["completedAt"])
        XCTAssertEqual(toggle.value as? String, "Collapsed", "The returning epic is closed, as it was left.")
        toggle.click()
        XCTAssertTrue(waitUntil({ started.label == "1 in progress" && done.label == "2 done" }, timeout: 10), "The reopened task counts as in progress.")
        moveTaskToDone(taskID: ids[1].uppercased())
        XCTAssertTrue(markDone.waitToExist(timeout: 10), "Finishing the task again shows the check instead of marking the epic done by itself.")
        XCTAssertNil(try epicCLI(["epic", "get", epicID])["completedAt"])
        markDone.click()
        XCTAssertTrue(waitUntil({ !self.element("epic-\(epicID)").exists }, timeout: 5))
        _ = try epicCLI(["epic", "reopen", epicID])
        XCTAssertTrue(element("epic-\(epicID)").waitToExist(timeout: 10), "A reopened epic returns to the Backlog.")
    }

    // case-contract: test_epic_colors_are_distinct_and_recycled | Each new epic takes the next of the palette's 10 colors that no epic on the Backlog holds, so the Backlog's epics all differ (the window tints each epic in its color, and tags a task of it in every column with the epic's name in that color). Marking an epic done frees its color: once the palette has wrapped, the next new epic takes it. An epic returning to the Backlog keeps its color while it is free, and moves to the next free color when a newer epic took it. With every color on the Backlog taken, a new epic repeats the color after the newest epic's.
    func test_epic_colors_are_distinct_and_recycled() throws {
        launchApp(defaultParent: fixture.parent.path)
        let titles = ["Colored task one", "Colored task two", "Colored task three"]
        for title in titles { try createTaskFixture(title: title, roots: [fixture.primary.path]) }
        let ids = try titles.map { try taskID(named: $0) }
        var epics = [
            try epicCLI(["epic", "create", "--title", "Epic 1", "--task", ids[0]]),
            try epicCLI(["epic", "create", "--title", "Epic 2", "--task", ids[1]]),
        ]
        for index in 3...10 { epics.append(try epicCLI(["epic", "create", "--title", "Epic \(index)"])) }
        XCTAssertEqual(epics.compactMap { $0["colorIndex"] as? Int }, Array(0..<10), "Each new epic takes the next color.")
        let colors = epics.compactMap { $0["color"] as? String }
        XCTAssertEqual(Set(colors).count, 10, "The Backlog's epics all have different colors.")
        let epicIDs = try epics.map { try XCTUnwrap($0["id"] as? String) }
        func epicColor(_ index: Int) -> String? { element("epic-card-\(epicIDs[index])").value as? String }

        // The window tints each epic in its own color, and tags its started task with it.
        for index in 0..<3 {
            XCTAssertTrue(element("epic-\(epicIDs[index])").waitToExist(timeout: 10))
            XCTAssertTrue(waitUntil({ epicColor(index) == colors[index] }, timeout: 5), "Epic \(index + 1) shows its color: \(epicColor(index) ?? "none").")
        }
        try seedTaskStatus("In Progress", taskIDs: [ids[0]])
        assertTaskVisible(titles[0], inColumn: "In Progress")
        let firstTag = element("task-epic-tag-\(ids[0].uppercased())")
        XCTAssertTrue(firstTag.waitToExist(timeout: 10), "A started task of an epic carries the epic's tag.")
        // macOS exposes no value on the tag (not a control), so the tag's color is its epic's
        // card value, which the tag reads from the same epic.
        XCTAssertEqual(firstTag.label, "Epic: Epic 1")
        attachScreenshot(named: "Epics in their own colors, and an In Progress task tagged with its epic")
        attachScreenshot(named: "Epic colors close-up", around: [element("epic-\(epicIDs[0])"), element("epic-\(epicIDs[1])"), element("task-card-\(ids[0].uppercased())")])

        // Marking Epic 2 done with its check frees its color, which the next new epic takes.
        try seedTaskStatus("Done", taskIDs: [ids[1]])
        let markDone = element("epic-mark-done-\(epicIDs[1])")
        XCTAssertTrue(markDone.waitToExist(timeout: 10))
        markDone.click()
        XCTAssertTrue(waitUntil({ !self.element("epic-\(epicIDs[1])").exists }, timeout: 5), "The done epic leaves the Backlog.")
        XCTAssertTrue(waitUntil({ (try? self.epicCLI(["epic", "get", epicIDs[1]]))?["completedAt"] != nil }, timeout: 20), "Marking the epic done is saved.")
        let recycled = try epicCLI(["epic", "create", "--title", "Recycled", "--task", ids[2]])
        XCTAssertEqual(recycled["colorIndex"] as? Int, 1, "A done epic's color goes to the next new epic.")
        try seedTaskStatus("In Progress", taskIDs: [ids[2]])
        let recycledTag = element("task-epic-tag-\(ids[2].uppercased())")
        XCTAssertTrue(recycledTag.waitToExist(timeout: 10))
        XCTAssertEqual(recycledTag.label, "Epic: Recycled")
        let recycledCard = element("epic-card-\(try XCTUnwrap(recycled["id"] as? String))")
        XCTAssertTrue(waitUntil({ recycledCard.value as? String == colors[1] }, timeout: 5), "The new epic shows the recycled color.")
        XCTAssertFalse(element("empty-state-backlog").exists, "A Backlog of epics with no waiting task isn't empty.")

        // Epic 2 returns while Recycled holds its color, so it moves to the next free one: Epic 6's, deleted.
        _ = try epicCLI(["epic", "delete", epicIDs[5]])
        XCTAssertEqual(try epicCLI(["epic", "reopen", epicIDs[1]])["colorIndex"] as? Int, 5)
        XCTAssertTrue(element("epic-\(epicIDs[1])").waitToExist(timeout: 10), "The reopened epic returns to the Backlog.")
        XCTAssertTrue(waitUntil({ epicColor(1) == colors[5] }, timeout: 5), "A returning epic whose color was taken shows the next free color.")
        let listed = try XCTUnwrap(try runCLI(["epic", "list"])["result"] as? [[String: Any]])
        XCTAssertEqual(Set(listed.compactMap { $0["color"] as? String }).count, 10, "The Backlog's epics still all differ.")

        // Epic 1 returns with its own color while nobody took it.
        try seedTaskStatus("Done", taskIDs: [ids[0]])
        let markFirstDone = element("epic-mark-done-\(epicIDs[0])")
        XCTAssertTrue(markFirstDone.waitToExist(timeout: 10))
        markFirstDone.click()
        XCTAssertTrue(waitUntil({ !self.element("epic-\(epicIDs[0])").exists }, timeout: 5))
        XCTAssertTrue(waitUntil({ (try? self.epicCLI(["epic", "get", epicIDs[0]]))?["completedAt"] != nil }, timeout: 20), "Marking the epic done is saved.")
        XCTAssertEqual(try epicCLI(["epic", "reopen", epicIDs[0]])["colorIndex"] as? Int, 0)
        XCTAssertTrue(element("epic-\(epicIDs[0])").waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ epicColor(0) == colors[0] }, timeout: 5), "A returning epic keeps its free color.")

        // Every color is taken, so a new epic repeats the one after the newest epic's (Recycled's).
        XCTAssertEqual(try epicCLI(["epic", "create", "--title", "Crowded"])["colorIndex"] as? Int, 2)
    }

    // case-contract: test_epic_delete_keeps_or_deletes_its_tasks | Deleting an epic keeps its tasks by default: they stay on the board as ordinary tasks with no epic. Deleting it with its Backlog tasks deletes only Backlog members through the task delete path. Fresh CLI reads find In Progress, Review and Done members at their original statuses with no epic, and tasks outside the epic stay. A member given a repeating schedule is off the board, so its epic neither lists nor counts it until the schedule is removed, and deleting the epic with its Backlog tasks keeps it scheduled, with no epic. An epic marked done without its repeating schedule returns to the Backlog, needing a new Mark Done, once that schedule becomes a task again. Deleting an unknown epic is rejected.
    func test_epic_delete_keeps_or_deletes_its_tasks() throws {
        launchApp(defaultParent: fixture.parent.path)
        let keptTitles = ["Kept task one", "Kept task two"]
        let memberTitles = ["Backlog member", "Review member", "Done member", "In Progress member"]
        for title in keptTitles + memberTitles + ["Bystander task", "Scheduled member"] { try createTaskFixture(title: title, roots: [fixture.primary.path]) }
        let kept = try keptTitles.map { try taskID(named: $0) }
        let members = try memberTitles.map { try taskID(named: $0) }
        let scheduled = try taskID(named: "Scheduled member")
        let keeping = try XCTUnwrap(try epicCLI(["epic", "create", "--title", "Keep my tasks", "--task", kept[0], "--task", kept[1]])["id"] as? String)
        let deleting = try XCTUnwrap(try epicCLI(["epic", "create", "--title", "Delete my tasks", "--task", members[0], "--task", members[1], "--task", members[2], "--task", members[3], "--task", scheduled])["id"] as? String)
        try seedTaskStatus("Review", taskIDs: [members[1]])
        try seedTaskStatus("Done", taskIDs: [members[2]])
        try seedTaskStatus("In Progress", taskIDs: [members[3]])
        XCTAssertTrue(element("epic-\(deleting)").waitToExist(timeout: 10))
        element("epic-toggle-\(deleting)").click()
        XCTAssertTrue(waitUntil({ self.element("epic-done-\(deleting)").label == "1 done" }, timeout: 10), "The done member still counts in its epic.")
        // A member that becomes a repeating schedule leaves the board, and its epic until it is one no more.
        let waiting = element("epic-waiting-\(deleting)"), scheduledCard = element("task-card-\(scheduled.uppercased())")
        XCTAssertTrue(waitUntil({ waiting.label == "2 waiting" && scheduledCard.exists }, timeout: 10))
        let schedule = ["schedule", "set", scheduled, "--prompt", "Summarize the day.", "--repeat", "daily", "--time", "09:00", "--title", "Scheduled member"]
        _ = try runCLI(schedule)
        XCTAssertTrue(waitUntil({ waiting.label == "1 waiting" && !scheduledCard.exists }, timeout: 10), "The epic neither counts nor shows a repeating schedule.")
        attachAppWindowScreenshot(named: "Open epic without its repeating schedule")
        _ = try runCLI(["schedule", "clear", scheduled])
        XCTAssertTrue(waitUntil({ waiting.label == "2 waiting" && scheduledCard.exists }, timeout: 10), "Removing the schedule returns the task to its epic.")
        _ = try runCLI(schedule)
        XCTAssertTrue(waitUntil({ waiting.label == "1 waiting" && !scheduledCard.exists }, timeout: 10))
        element("epic-toggle-\(deleting)").click()
        XCTAssertTrue(waitUntil({ !self.element("epic-tasks-\(deleting)").exists }, timeout: 5), "The epic closes again, so its card's right-click is the epic's.")
        assertTaskVisible(memberTitles[1], inColumn: "Review")
        assertCLIError(try runCLI(["epic", "delete", UUID().uuidString], expectedStatus: 3), code: "not_found")

        func openDelete(_ epicID: String) {
            element("epic-card-\(epicID)").rightClick()
            let item = app.menuItems.matching(identifier: "delete-epic-menu-item-\(epicID)").firstMatch
            XCTAssertTrue(item.waitToExist(timeout: 5), "The epic's right-click menu offers Delete Epic.")
            item.click()
        }

        // Cancel leaves everything as it was.
        XCTAssertTrue(element("epic-\(keeping)").waitToExist(timeout: 10))
        openDelete(keeping)
        XCTAssertTrue(element("confirm-delete-epic-keep-tasks-button").waitToExist(timeout: 5), "Deleting an epic asks what to do with its tasks.")
        XCTAssertTrue(element("confirm-delete-epic-and-tasks-button").exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("cancel-delete-epic-button").waitForNonExistence(timeout: 5))
        openDelete(keeping)
        element("cancel-delete-epic-button").click()
        XCTAssertTrue(element("epic-\(keeping)").exists)
        XCTAssertNotNil(try epicCLI(["epic", "get", keeping])["id"])

        // Keep Tasks: the epic goes and its tasks are ordinary Backlog cards.
        openDelete(keeping)
        XCTAssertTrue(element("confirm-delete-epic-keep-tasks-button").waitToExist(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !self.element("epic-\(keeping)").exists }, timeout: 10), "The deleted epic leaves the Backlog.")
        for (id, title) in zip(kept, keptTitles) {
            assertTaskVisible(title, inColumn: "Backlog")
            XCTAssertNil(try taskRecord(id: id)?["epicID"], "A kept task has no epic.")
        }
        assertCLIError(try runCLI(["epic", "get", keeping], expectedStatus: 3), code: "not_found")

        openDelete(deleting)
        let deleteBacklog = element("confirm-delete-epic-and-tasks-button")
        XCTAssertTrue(deleteBacklog.waitToExist(timeout: 5))
        XCTAssertEqual(deleteBacklog.label, "Delete Epic and Backlog Tasks")
        attachScreenshot(named: "Epic deletion offers to delete Backlog tasks")
        attachElementScreenshot(deleteBacklog, named: "Delete Epic and Backlog Tasks button")
        deleteBacklog.click()
        XCTAssertTrue(waitUntil({ !self.element("epic-\(deleting)").exists }, timeout: 10))
        assertCLIError(try runCLI(["epic", "get", deleting], expectedStatus: 3), code: "not_found")
        assertCLIError(try runCLI(["task", "get", members[0]], expectedStatus: 3), code: "not_found")
        XCTAssertEqual((try XCTUnwrap(taskRecord(id: scheduled))["schedule"] as? [String: Any])?["kind"] as? String, "recurring", "Deleting the Backlog tasks keeps the repeating schedule.")
        XCTAssertNil(try taskRecord(id: scheduled)?["epicID"])
        XCTAssertFalse(element("task-card-\(members[0].uppercased())").exists)
        assertTaskVisible(memberTitles[1], inColumn: "Review")
        assertTaskVisible(memberTitles[3], inColumn: "In Progress")
        for (id, status) in zip(members.dropFirst(), ["Review", "Done", "In Progress"]) {
            let task = try XCTUnwrap(taskRecord(id: id))
            XCTAssertEqual(task["status"] as? String, status)
            XCTAssertNil(task["epicID"])
        }
        assertTaskVisible("Bystander task", inColumn: "Backlog")
        revealOnBoard(element("task-card-\(members[1].uppercased())"))
        attachAppWindowScreenshot(named: "Review task remains after deleting its epic")

        // An epic can be marked done without its repeating schedule; the task returning once the
        // schedule is removed is work again, so the epic returns too and needs a new Mark Done.
        _ = try runCLI(["schedule", "clear", scheduled])
        let finished = try XCTUnwrap(try epicCLI(["epic", "create", "--title", "Finish without it", "--task", kept[0], "--task", scheduled])["id"] as? String)
        try seedTaskStatus("Done", taskIDs: [kept[0]])
        _ = try runCLI(schedule)
        let markDone = element("epic-mark-done-\(finished)")
        XCTAssertTrue(markDone.waitToExist(timeout: 10), "A repeating schedule doesn't keep its epic unfinished.")
        markDone.click()
        XCTAssertTrue(waitUntil({ !self.element("epic-\(finished)").exists }, timeout: 10), "A done epic leaves the Backlog.")
        XCTAssertTrue(waitUntil({ (try? self.epicCLI(["epic", "get", finished]))?["completedAt"] != nil }, timeout: 20), "Marking the epic done is saved.")
        _ = try runCLI(["schedule", "clear", scheduled])
        XCTAssertTrue(waitUntil({ self.element("epic-\(finished)").exists && !markDone.exists }, timeout: 10), "The returning task brings its epic back, unfinished.")
        try seedTaskStatus("Done", taskIDs: [scheduled])
        XCTAssertTrue(markDone.waitToExist(timeout: 10), "Finishing the returned task offers Mark Done instead of marking the epic done by itself.")
        XCTAssertNil(try epicCLI(["epic", "get", finished])["completedAt"])
        attachAppWindowScreenshot(named: "Reopened epic asks to be marked done again")
    }

    /// The board's labels by name, from `label list`.
    func labelsByName() -> [String: [String: Any]] {
        let labels = ((try? runCLI(["label", "list"]))?["result"] as? [[String: Any]]) ?? []
        return Dictionary(labels.compactMap { label in (label["name"] as? String).map { ($0, label) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The average color of an element's saturated pixels: a tag's tinted text and icon, without
    /// the card behind it. macOS exposes no value on a tag (it isn't a control), so its color is read here.
    func inkColor(of element: XCUIElement) -> (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        var sum = (red: CGFloat(0), green: CGFloat(0), blue: CGFloat(0))
        let count = pixelCount(in: element.screenshot().image) { color in
            guard color.saturationComponent > 0.35, color.brightnessComponent > 0.25 else { return false }
            sum = (sum.red + color.redComponent, sum.green + color.greenComponent, sum.blue + color.blueComponent)
            return true
        }
        guard count >= 8 else { return nil }
        return (sum.red / CGFloat(count), sum.green / CGFloat(count), sum.blue / CGFloat(count))
    }

    func colorDistance(_ lhs: (red: CGFloat, green: CGFloat, blue: CGFloat)?, _ rhs: (red: CGFloat, green: CGFloat, blue: CGFloat)?) -> CGFloat {
        guard let lhs, let rhs else { return .infinity }
        return max(abs(lhs.red - rhs.red), abs(lhs.green - rhs.green), abs(lhs.blue - rhs.blue))
    }

    /// A pull request link's number is colored by its state: green open, purple merged, grey closed.
    func assertPullRequestNumberColor(_ link: XCUIElement, state: String, file: StaticString = #filePath, line: UInt = #line) {
        let color = inkColor(of: link)
        switch state {
        case "closed":
            XCTAssertNil(color, "A closed pull request's number is grey.", file: file, line: line)
        case "merged":
            let ink = color ?? (0, 1, 0)
            XCTAssertTrue(ink.red > ink.green && ink.blue > ink.green, "A merged pull request's number is purple: \(String(describing: color)).", file: file, line: line)
        default:
            let ink = color ?? (1, 0, 1)
            XCTAssertTrue(ink.green > ink.red + 0.1 && ink.green > ink.blue + 0.1, "An open pull request's number is green: \(String(describing: color)).", file: file, line: line)
        }
    }

    // case-contract: test_task_labels_tag_cards_beside_their_epic | Labels belong to the board, like epics: label create makes one, trimmed, with its own color, optionally on tasks, and label add and label remove put it on any task or take it off, a task keeping its labels in the order they were added and adding one it has being skipped; every task record (task get and task list) lists its label IDs across fresh CLI reads, an empty list for a task with none, and label get lists the label's tasks. In the window, Labels in a card's right-click menu lists every board label with its task count, creates a new label on the task from its field (by Create or Return), and puts an existing label on another task or takes it off by its row; the card's menu names its items Add to Epic, Labels, Rename, Token Stats and Delete, none ending in an ellipsis; each card shows its labels as tags in the label's color on its epic tag's row, to the right of the epic's tag, or on their own for a task with no epic, so two tasks with one label show the same tag in the same color, and renaming the epic renames its tag on the card while the labels stay to its right (the task keeping its epic and labels across fresh CLI reads). Taking a label off its last task, by label remove or by its row, deletes the label, so the board keeps no empty label. Blank, overlong and duplicate names (in any letter case), taking a label off a task that lacks it, and unknown labels and tasks are rejected without changing anything.
    func test_task_labels_tag_cards_beside_their_epic() throws {
        launchApp(defaultParent: fixture.parent.path)
        for title in ["Labeled task", "Other task", "Plain task"] { try createTaskFixture(title: title, roots: [fixture.primary.path]) }
        let labeled = try taskID(named: "Labeled task")
        let other = try taskID(named: "Other task")
        let plain = try taskID(named: "Plain task")
        func labelIDs(_ id: String) -> [String]? { (try? self.taskRecord(id: id))?["labelIDs"] as? [String] }
        func labelID(_ name: String) -> String? { labelsByName()[name]?["id"] as? String }
        let labelEpic = try XCTUnwrap(try epicCLI(["epic", "create", "--title", "Label epic", "--task", labeled])["id"] as? String)
        // A started task of the epic carries the epic's tag on its card.
        try seedTaskStatus("In Progress", taskIDs: [labeled])
        assertTaskVisible("Labeled task", inColumn: "In Progress")
        let card = element("task-card-\(labeled.uppercased())")
        let epicTag = element("task-epic-tag-\(labeled.uppercased())")
        XCTAssertTrue(epicTag.waitToExist(timeout: 10))
        XCTAssertEqual(labelIDs(labeled), [], "A task starts with no labels.")

        // The card's menu names its items without ellipses.
        card.rightClick()
        let menuTitles = ["move-task-to-epic-menu-item": "Add to Epic", "edit-task-labels-menu-item": "Labels", "rename-task-menu-item": "Rename", "token-stats-task-menu-item": "Token Stats", "delete-task-menu-item": "Delete"]
        for (id, title) in menuTitles {
            let item = element(id)
            XCTAssertTrue(item.waitToExist(timeout: 5), "The card's menu offers \(title).")
            XCTAssertEqual(item.title.isEmpty ? item.label : item.title, title)
        }
        XCTAssertFalse(app.menus.firstMatch.menuItems.allElementsBoundByIndex.contains { ($0.title.isEmpty ? $0.label : $0.title).hasSuffix("…") }, "No menu item ends in an ellipsis.")
        attachElementScreenshot(app.menus.firstMatch, named: "Task card menu without ellipses")

        // On a board with no labels, Labels creates the first from its field, by Create and by Return.
        element("edit-task-labels-menu-item").click()
        XCTAssertTrue(element("task-labels").waitToExist(timeout: 5), "Labels opens the labels sheet.")
        XCTAssertTrue(element("task-labels-empty").exists, "A board with no labels says so.")
        let create = element("task-labels-create")
        XCTAssertFalse(create.isEnabled, "An empty name can't be created.")
        let field = element("task-labels-new-label")
        field.click()
        field.typeText("   ")
        XCTAssertFalse(create.isEnabled, "A blank name can't be created.")
        field.typeKey("a", modifierFlags: .command)
        field.typeText("tests")
        create.click()
        XCTAssertTrue(waitUntil({ labelID("tests") != nil && labelIDs(labeled) == [labelID("tests")!] }, timeout: 5), "Create makes the label on the task: \(labelIDs(labeled) ?? [])")
        let tests = try XCTUnwrap(labelID("tests"))
        field.click()
        field.typeText("frontend\r")
        XCTAssertTrue(waitUntil({ labelID("frontend") != nil && labelIDs(labeled) == [tests, labelID("frontend")!] }, timeout: 5), "Return creates the label after the others: \(labelIDs(labeled) ?? [])")
        var frontend = try XCTUnwrap(labelID("frontend"))
        let testsChoice = element("task-labels-choice-\(tests)")
        var frontendChoice = element("task-labels-choice-\(frontend)")
        XCTAssertTrue(frontendChoice.waitToExist(timeout: 5), "The sheet lists every board label.")
        XCTAssertEqual(testsChoice.label, "tests")
        XCTAssertEqual(testsChoice.value as? String, "On, 1 task", "A label on the task is checked, with its task count.")
        field.click()
        field.typeText("TESTS")
        XCTAssertFalse(create.isEnabled, "A label's name can't be created twice, in any letter case.")
        field.typeKey("a", modifierFlags: .command)
        field.typeText(String(repeating: "x", count: 41))
        XCTAssertFalse(create.isEnabled, "An overlong name can't be created.")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        attachScreenshot(named: "Labels sheet with two labels on the task")

        // A label's row takes it off the task; off its last task, the label is deleted and leaves the sheet.
        frontendChoice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(waitUntil({ labelIDs(labeled) == [tests] }, timeout: 5), "A checked row takes the label off: \(labelIDs(labeled) ?? [])")
        XCTAssertTrue(waitUntil({ !frontendChoice.exists && self.labelsByName()["frontend"] == nil }, timeout: 5), "A label off its last task is deleted.")
        XCTAssertEqual(Array(labelsByName().keys), ["tests"], "The board keeps no empty label.")
        XCTAssertTrue(waitUntil({ !self.element("task-label-tag-\(labeled.uppercased())-1").exists }, timeout: 5), "The deleted label leaves the card.")
        attachScreenshot(named: "Labels sheet after taking a label off its last task")
        field.click()
        field.typeText("frontend\r")
        XCTAssertTrue(waitUntil({ labelID("frontend") != nil && labelIDs(labeled) == [tests, labelID("frontend")!] }, timeout: 5), "The label is made again: \(labelIDs(labeled) ?? [])")
        frontend = try XCTUnwrap(labelID("frontend"))
        frontendChoice = element("task-labels-choice-\(frontend)")
        XCTAssertTrue(frontendChoice.waitToExist(timeout: 5))
        element("task-labels-close").click()
        XCTAssertTrue(waitUntil({ !self.element("task-labels").exists }, timeout: 5))

        // Another task's Labels offers the board's labels, so one label goes on any task.
        let otherCard = element("task-card-\(other.uppercased())")
        XCTAssertTrue(otherCard.waitToExist(timeout: 5))
        otherCard.rightClick()
        element("edit-task-labels-menu-item").click()
        XCTAssertTrue(testsChoice.waitToExist(timeout: 5), "Labels lists the labels other tasks made.")
        XCTAssertEqual(testsChoice.value as? String, "Off, 1 task", "A label the task lacks is unchecked, with the other tasks it tags counted.")
        attachScreenshot(named: "Labels sheet offering the board's labels to another task")
        testsChoice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(waitUntil({ labelIDs(other) == [tests] }, timeout: 5), "Choosing a label puts it on the task: \(labelIDs(other) ?? [])")
        XCTAssertEqual(Set(((try epicCLI(["label", "get", tests]))["tasks"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }), Set([labeled, other]), "label get lists the label's tasks.")
        XCTAssertTrue(waitUntil({ testsChoice.value as? String == "On, 2 tasks" }, timeout: 5), "The open sheet recounts the label's tasks: \(testsChoice.value as? String ?? "none")")
        element("task-labels-close").click()
        XCTAssertTrue(waitUntil({ !self.element("task-labels").exists }, timeout: 5))

        // The card tags each label on the epic tag's row, to its right, in the label's color.
        let firstLabel = element("task-label-tag-\(labeled.uppercased())-0")
        let secondLabel = element("task-label-tag-\(labeled.uppercased())-1")
        XCTAssertTrue(secondLabel.waitToExist(timeout: 5), "The card shows the task's labels.")
        XCTAssertEqual(firstLabel.label, "Label: tests")
        XCTAssertEqual(secondLabel.label, "Label: frontend")
        XCTAssertEqual(epicTag.frame.midY, firstLabel.frame.midY, accuracy: 3, "A label sits on the epic tag's row.")
        XCTAssertGreaterThanOrEqual(firstLabel.frame.minX, epicTag.frame.maxX - 1, "A label sits to the right of the epic's tag.")
        XCTAssertGreaterThanOrEqual(secondLabel.frame.minX, firstLabel.frame.maxX - 1, "Labels follow in the order they were added.")
        let otherLabel = element("task-label-tag-\(other.uppercased())-0")
        XCTAssertTrue(otherLabel.waitToExist(timeout: 5))
        XCTAssertEqual(otherLabel.label, "Label: tests", "Two tasks with one label show the same tag.")
        XCTAssertFalse(element("task-epic-tag-\(other.uppercased())").exists, "A task with no epic shows its labels on their own.")
        XCTAssertLessThanOrEqual(otherLabel.frame.maxY, element("task-title-\(other.uppercased())").frame.minY + 1, "The labels' row sits above the title.")
        XCTAssertLessThan(colorDistance(inkColor(of: firstLabel), inkColor(of: otherLabel)), 0.08, "One label has one color on every card.")
        XCTAssertGreaterThan(colorDistance(inkColor(of: firstLabel), inkColor(of: secondLabel)), 0.15, "Different labels have different colors.")
        attachScreenshot(named: "Two cards with the tests label in its color", around: [card, otherCard])
        attachScreenshot(named: "Card with its epic tag and two labels", around: [card])
        // Renaming the epic renames the tag on the card the board keeps, its labels still to its right.
        _ = try epicCLI(["epic", "rename", labelEpic, "--title", "Renamed label epic"])
        XCTAssertTrue(waitUntil({ epicTag.label == "Epic: Renamed label epic" }, timeout: 10), "The card's epic tag follows the epic's rename.")
        XCTAssertEqual(firstLabel.label, "Label: tests")
        XCTAssertGreaterThanOrEqual(firstLabel.frame.minX, epicTag.frame.maxX - 1, "The labels stay to the right of the renamed epic's tag.")
        attachScreenshot(named: "Card after its epic is renamed", around: [card])

        // A label added from the CLI reaches the card.
        _ = try epicCLI(["label", "add", frontend, "--task", plain])
        let plainLabel = element("task-label-tag-\(plain.uppercased())-0")
        XCTAssertTrue(plainLabel.waitToExist(timeout: 10), "A label added from the CLI shows on the card.")
        XCTAssertEqual(plainLabel.label, "Label: frontend")

        // Rejected changes leave the labels as they were.
        assertCLIError(try runCLI(["label", "create", "--name", " "], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["label", "create", "--name", String(repeating: "x", count: 41)], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["label", "create", "--name", "Tests", "--task", plain], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["label", "remove", tests, "--task", plain], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["label", "add", UUID().uuidString, "--task", plain], expectedStatus: 3), code: "not_found")
        assertCLIError(try runCLI(["label", "add", tests, "--task", UUID().uuidString], expectedStatus: 3), code: "not_found")
        XCTAssertEqual(labelsByName().count, 2, "Rejected creates add no label.")
        XCTAssertEqual(labelIDs(labeled), [tests, frontend])
        XCTAssertEqual(labelIDs(plain), [frontend])
    }

    // case-contract: test_labels_keep_board_wide_colors_and_names | Each new label takes the next of the label palette's colors, so labels differ until the palette runs out and then repeat in order, and a label keeps its color across fresh reads. Renaming a label renames it on every task it tags and keeps its color; renaming it to another label's name is rejected. Deleting a label takes it off every task it tagged, leaving the tasks and their other labels, and the window's cards follow each change; deleting an unknown label is rejected. Deleting a task deletes the labels no other task carries and leaves the ones it shares.
    func test_labels_keep_board_wide_colors_and_names() throws {
        launchApp(defaultParent: fixture.parent.path)
        for title in ["Tagged task 1", "Tagged task 2"] { try createTaskFixture(title: title, roots: [fixture.primary.path]) }
        let first = try taskID(named: "Tagged task 1")
        let second = try taskID(named: "Tagged task 2")
        func labelIDs(_ id: String) -> [String]? { (try? self.taskRecord(id: id))?["labelIDs"] as? [String] }
        var labels = [try epicCLI(["label", "create", "--name", "tests", "--task", first, "--task", second])]
        labels.append(try epicCLI(["label", "create", "--name", "docs", "--task", first]))
        for index in 3...10 { labels.append(try epicCLI(["label", "create", "--name", "Label \(index)"])) }
        XCTAssertEqual(labels.compactMap { $0["colorIndex"] as? Int }, Array(0..<10), "Each new label takes the next color.")
        let colors = labels.compactMap { $0["color"] as? String }
        XCTAssertEqual(Set(colors).count, 10, "Labels all differ until the palette runs out.")
        let repeated = try epicCLI(["label", "create", "--name", "Label 11"])
        XCTAssertEqual(repeated["colorIndex"] as? Int, 0, "With every color taken, colors repeat in order.")
        XCTAssertEqual(repeated["color"] as? String, colors[0])
        let ids = labels.compactMap { $0["id"] as? String }
        XCTAssertEqual(try epicCLI(["label", "get", ids[0]])["color"] as? String, colors[0], "A label keeps its color across fresh reads.")

        // Both cards tag the tests label in one color; the docs label has its own.
        let firstTests = element("task-label-tag-\(first.uppercased())-0")
        let firstDocs = element("task-label-tag-\(first.uppercased())-1")
        let secondTests = element("task-label-tag-\(second.uppercased())-0")
        XCTAssertTrue(firstDocs.waitToExist(timeout: 10) && secondTests.waitToExist(timeout: 10), "The cards show their labels.")
        XCTAssertEqual(firstTests.label, "Label: tests")
        XCTAssertEqual(secondTests.label, "Label: tests")
        XCTAssertEqual(firstDocs.label, "Label: docs")
        XCTAssertLessThan(colorDistance(inkColor(of: firstTests), inkColor(of: secondTests)), 0.08, "One label has one color on every card.")
        XCTAssertGreaterThan(colorDistance(inkColor(of: firstTests), inkColor(of: firstDocs)), 0.15, "Different labels have different colors.")
        let testsColor = inkColor(of: firstTests)
        attachScreenshot(named: "Two tasks sharing a label's color", around: [element("task-card-\(first.uppercased())"), element("task-card-\(second.uppercased())")])

        // Renaming renames the label on every card and keeps its color.
        let renamed = try epicCLI(["label", "rename", ids[0], "--name", " unit tests "])
        XCTAssertEqual(renamed["name"] as? String, "unit tests")
        XCTAssertEqual(renamed["color"] as? String, colors[0], "Renaming keeps the label's color.")
        XCTAssertTrue(waitUntil({ firstTests.label == "Label: unit tests" && secondTests.label == "Label: unit tests" }, timeout: 5), "Every card shows the new name.")
        XCTAssertLessThan(colorDistance(inkColor(of: secondTests), testsColor), 0.08, "The renamed label keeps its color on the cards.")
        assertCLIError(try runCLI(["label", "rename", ids[0], "--name", "DOCS"], expectedStatus: 2), code: "invalid_argument")
        XCTAssertEqual(try epicCLI(["label", "get", ids[0]])["name"] as? String, "unit tests", "A rejected rename leaves the name.")
        attachScreenshot(named: "A renamed label on both cards", around: [element("task-card-\(first.uppercased())"), element("task-card-\(second.uppercased())")])

        // Deleting the label takes it off every card, leaving the tasks and their other labels in their colors.
        let docsColor = inkColor(of: firstDocs)
        let deleted = try epicCLI(["label", "delete", ids[0]])
        XCTAssertEqual(Set(deleted["untaggedTaskIDs"] as? [String] ?? []), Set([first, second]))
        XCTAssertTrue(waitUntil({ !secondTests.exists }, timeout: 5), "The deleted label leaves the card.")
        XCTAssertTrue(waitUntil({ firstTests.label == "Label: docs" && !firstDocs.exists }, timeout: 5), "The task's other label stays.")
        XCTAssertLessThan(colorDistance(inkColor(of: firstTests), docsColor), 0.08, "The remaining label keeps its color.")
        attachScreenshot(named: "Cards after deleting a label", around: [element("task-card-\(first.uppercased())"), element("task-card-\(second.uppercased())")])
        XCTAssertEqual(labelIDs(first), [ids[1]])
        XCTAssertEqual(labelIDs(second), [])
        assertTaskVisible("Tagged task 2", inColumn: "Backlog")
        assertCLIError(try runCLI(["label", "delete", ids[0]], expectedStatus: 3), code: "not_found")

        // Deleting a task deletes the labels only it carried and keeps the ones it shared.
        _ = try epicCLI(["label", "add", ids[2], "--task", first, "--task", second])
        let secondShared = element("task-label-tag-\(second.uppercased())-0")
        XCTAssertTrue(waitUntil({ secondShared.label == "Label: Label 3" }, timeout: 5))
        XCTAssertEqual(try epicCLI(["task", "delete", first])["deleted"] as? Bool, true)
        XCTAssertTrue(waitUntil({ !self.element("task-card-\(first.uppercased())").exists }, timeout: 10), "The deleted task leaves the board.")
        XCTAssertNil(labelsByName()["docs"], "Deleting a task deletes the labels no other task carries.")
        XCTAssertEqual(((labelsByName()["Label 3"]?["tasks"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }, [second], "A label the task shared stays on the others.")
        XCTAssertEqual(secondShared.label, "Label: Label 3", "The other card keeps the shared label.")
        XCTAssertEqual(labelIDs(second), [ids[2]])
    }

    /// A bare repository standing in for a GitHub repository: `main` and each of `branches`
    /// one commit ahead of it, as open pull requests' heads.
    func makeGitHubRemote(_ name: String, branches: [String]) throws -> URL {
        let seed = dataDirectory.appendingPathComponent("\(name)-seed", isDirectory: true)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        let identity = ["-c", "user.email=playhouse-ui-test@example.invalid", "-c", "user.name=Playhouse UI Test"]
        _ = try runGitOutput(seed, ["init", "-q", "--initial-branch=main"])
        try "\(name) baseline.\n".write(to: seed.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try runGitOutput(seed, ["add", "README.md"])
        _ = try runGitOutput(seed, identity + ["commit", "-q", "-m", "Baseline"])
        for branch in branches {
            _ = try runGitOutput(seed, ["checkout", "-q", "-b", branch, "main"])
            try "\(branch) change.\n".write(to: seed.appendingPathComponent("\(branch).txt"), atomically: true, encoding: .utf8)
            _ = try runGitOutput(seed, ["add", "\(branch).txt"])
            _ = try runGitOutput(seed, identity + ["commit", "-q", "-m", "Work on \(branch)"])
        }
        _ = try runGitOutput(seed, ["checkout", "-q", "main"])
        let bare = dataDirectory.appendingPathComponent("\(name).git", isDirectory: true)
        _ = try runGitOutput(dataDirectory, ["clone", "-q", "--bare", seed.path, bare.path])
        return bare
    }

    /// A local clone whose origin reads as https://github.com/<repository>.git, as a real
    /// clone's does, while fetches and pushes go to the bare repository.
    func cloneAsGitHub(_ bare: URL, to destination: URL, repository: String) throws {
        _ = try runGitOutput(dataDirectory, ["clone", "-q", bare.path, destination.path])
        _ = try runGitOutput(destination, ["remote", "set-url", "origin", "https://github.com/\(repository).git"])
        _ = try runGitOutput(destination, ["config", "url.\(bare.path).insteadOf", "https://github.com/\(repository).git"])
    }

    func linkedPullRequestNumbers(_ taskID: String) throws -> [Int] {
        ((try taskRecord(id: taskID)?["linkedPullRequests"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int }
    }

    // case-contract: test_task_pr_link_by_url_without_worktree | `task pr link <task-id> --url <pr-url>` with no `--worktree` or `--repo` links any GitHub pull request to the task by its URL alone, reading it from GitHub without a checkout, and `task get` lists it under linkedPullRequests with its repository (owner/name), number and head branch while no worktree holds it; a URL that isn't a GitHub pull request is rejected as invalid_argument and one GitHub can't find fails, each leaving the task unchanged, and linking the same URL again keeps one record. `task pr status` lists it as linkOnly with its checks and health read from GitHub by URL (red for failing checks), and one GitHub reports closed is listed closed; `task pr conflicts` names a conflicting one as owner/name#N. The task card shows it as a #N link valued by that health, and the task header shows it beside the repository chips in a chip like theirs that shows the GitHub repository's name without its owner, `linked`, as text before its #N link, one chip per repository holding each of that repository's URL-linked pull requests. `task repository add-worktree --existing-branch <branch>` checks out the branch origin already has, tracking it, with no new branch, and the link-only pull request of that repository and branch moves onto the new worktree so one record remains, after which the header links it inside that worktree's chip; linking a pull request whose repository and branch match a worktree the task already has attaches it to that worktree at once. `task pr unlink` removes a link-only pull request and refuses one a worktree holds. Moving the task to Done is refused while a link-only pull request is unmerged, naming it, and `--allow-unmerged` moves it to Done. A confirmed merge stays a single event when its linked record moves onto a worktree, and a closed unmerged link emits no merge event.
    func test_task_pr_link_by_url_without_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let detectLogURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"]))
        let bare = try makeGitHubRemote("linked-remote", branches: ["feature-731", "feature-735"])
        let local = dataDirectory.appendingPathComponent("linked-local", isDirectory: true)
        try cloneAsGitHub(bare, to: local, repository: "playhouse-test/linked")
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try XCTUnwrap(try runCLI(["task", "create", "--title", "Link by URL UI", "--prompt", "Fixture task description."])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        openTask(named: "Link by URL UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Link by URL UI")
        element("back-to-board-button").click()
        let base = "https://github.com/playhouse-test/linked/pull/"
        let states = "head.feature-731=731\n731.checks=failure\nhead.gone-branch=732\n732.closed=true\nhead.feature-735=735\nhead.elsewhere=736\n"
        try states.write(to: stateURL, atomically: true, encoding: .utf8)
        func watch(_ number: Int) throws -> String {
            let config = try monitorConfig(name: "Confirmed merge #\(number)", eventTrigger: [
                "name": "task.pullRequestMerged", "fields": ["taskID": taskID, "number": number]
            ])
            return try monitorID(config: config)
        }
        let mergedEvent = try watch(731)
        let closedEvent = try watch(732)
        let link = ["task", "pr", "link", taskID, "--url"]

        assertCLIError(try runCLI(link + ["https://github.com/playhouse-test/linked/issues/731"], expectedStatus: 2, extraEnvironment: ghEnvironment), code: "invalid_argument")
        let missing = try runCLI(link + [base + "799"], expectedStatus: 1, extraEnvironment: ghEnvironment)
        XCTAssertEqual(missing["ok"] as? Bool, false)
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [], "Failed links change nothing.")

        let linked = try XCTUnwrap(try runCLI(link + [base + "731"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertEqual((linked["repositoryWorktrees"] as? [Any])?.count, 0, "A URL-only link needs no worktree.")
        let record = try XCTUnwrap((linked["linkedPullRequests"] as? [[String: Any]])?.first)
        XCTAssertEqual(record["repository"] as? String, "playhouse-test/linked")
        XCTAssertEqual(record["number"] as? Int, 731)
        XCTAssertEqual(record["headRefName"] as? String, "feature-731")
        XCTAssertTrue(((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "").contains("\tpr view \(base)731 --json"), "The pull request is read from GitHub by its URL.")
        _ = try runCLI(link + [base + "731"], extraEnvironment: ghEnvironment)
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [731], "Linking the same URL again keeps one record.")
        _ = try runCLI(link + [base + "732"], extraEnvironment: ghEnvironment)
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [731, 732])

        let status = try XCTUnwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])
        let open = try XCTUnwrap(status.first { $0["number"] as? Int == 731 })
        XCTAssertEqual(open["linkOnly"] as? Bool, true)
        XCTAssertEqual(open["worktreePath"] as? String, "")
        XCTAssertEqual(open["repositoryPath"] as? String, "playhouse-test/linked")
        XCTAssertEqual(open["branch"] as? String, "feature-731")
        XCTAssertEqual(open["health"] as? String, "red")
        XCTAssertEqual(open["failingChecks"] as? [String], ["fixture-ci"])
        XCTAssertEqual(status.first { $0["number"] as? Int == 732 }?["closed"] as? Bool, true, "A closed link-only pull request is listed closed.")
        try (states + "731=conflicting\n").write(to: stateURL, atomically: true, encoding: .utf8)
        let conflicts = try XCTUnwrap(try runCLI(["task", "pr", "conflicts", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertEqual(conflicts["repositories"] as? [String], ["playhouse-test/linked#731"])
        try states.write(to: stateURL, atomically: true, encoding: .utf8)

        // The card shows the link-only pull request, valued by the checks GitHub reports.
        let cardLink = app.links["task-pr-link-\(taskID)-731"]
        XCTAssertTrue(cardLink.waitToExist(timeout: 15), app.debugDescription)
        XCTAssertTrue(waitUntil({ cardLink.value as? String == "red" }, timeout: 20), "Failing checks colour the link-only pull request red: \(String(describing: cardLink.value))")
        revealOnBoard(cardLink)
        attachScreenshot(named: "Link-only pull request on the card")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "The card's link-only pull request, red for failing checks")

        // The header shows them in one chip like a repository's, naming their GitHub
        // repository before their numbers, since no worktree holds them.
        openTask(named: "Link by URL UI")
        let headerLink = app.links["task-header-pr-link-731"]
        XCTAssertTrue(headerLink.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(headerLink.value as? String, "open")
        XCTAssertEqual(headerLink.label, "Pull request #731")
        XCTAssertFalse(element("conversation-repository-chip-linked-local").exists, "No worktree holds it yet.")
        let linkOnlyChip = element("task-header-pr-chip-linked")
        let linkOnlyName = element("task-header-pr-repository-linked")
        XCTAssertTrue(linkOnlyChip.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(accessibleLabelOrValue(of: linkOnlyName), "linked", "The chip names the GitHub repository, without its owner.")
        XCTAssertTrue(linkOnlyChip.frame.insetBy(dx: -1, dy: -1).contains(headerLink.frame), "The number is linked inside the chip.")
        XCTAssertTrue(linkOnlyChip.frame.insetBy(dx: -1, dy: -1).contains(linkOnlyName.frame))
        XCTAssertLessThanOrEqual(linkOnlyName.frame.maxX, headerLink.frame.minX + 1, "The name comes before the number.")
        let secondLink = app.links["task-header-pr-link-732"]
        XCTAssertTrue(linkOnlyChip.frame.insetBy(dx: -1, dy: -1).contains(secondLink.frame), "Both of the repository's pull requests share its one chip.")
        XCTAssertLessThanOrEqual(headerLink.frame.maxX, secondLink.frame.minX + 1, "In the order they were linked.")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "task-header-pr-repository-linked").count, 1, "One chip for the repository.")
        attachScreenshot(named: "Task header shows the link-only pull request in a repository chip")
        attachElementScreenshot(linkOnlyChip, named: "The header's link-only pull request chip")

        try (states + "731=merged\n").write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)

        XCTAssertTrue(waitUntil({
            (try? self.monitorResult(["get", mergedEvent])["unreadCount"] as? Int) == 1
        }, timeout: 10))

        // A worktree added by hand on the pull request's existing branch takes it over.
        let added = try XCTUnwrap(try runCLI([
            "task", "repository", "add-worktree", taskID, "--repo", local.path, "--existing-branch", "feature-731",
        ], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        let worktree = try XCTUnwrap((added["repositoryWorktrees"] as? [[String: Any]])?.first)
        XCTAssertEqual(worktree["branch"] as? String, "feature-731")
        XCTAssertEqual(worktree["pullRequestNumber"] as? Int, 731)
        XCTAssertEqual(worktree["pullRequestURL"] as? String, base + "731")
        XCTAssertEqual(((added["linkedPullRequests"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int }, [732], "The attached pull request has one record.")
        let worktreeURL = URL(fileURLWithPath: try XCTUnwrap(worktree["worktreePath"] as? String))
        XCTAssertEqual(try runGitOutput(worktreeURL, "branch", "--show-current"), "feature-731", "No new branch is made.")
        XCTAssertEqual(try runGitOutput(worktreeURL, "rev-parse", "HEAD"), try runGitOutput(bare, "rev-parse", "refs/heads/feature-731"), "The worktree is origin's branch.")
        XCTAssertEqual(try runGitOutput(worktreeURL, "rev-parse", "--abbrev-ref", "@{upstream}"), "origin/feature-731")
        let chip = element("conversation-repository-chip-linked-local")
        XCTAssertTrue(chip.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitUntil({ chip.frame.insetBy(dx: -1, dy: -1).contains(headerLink.frame) }, timeout: 10), "The header now links the pull request inside the worktree's chip.")
        XCTAssertEqual(app.links.matching(identifier: "task-header-pr-link-731").count, 1, "One record, one link.")
        // The closed URL-linked pull request keeps the repository's chip, beside the worktree's and alike.
        let closedChip = element("task-header-pr-chip-linked")
        XCTAssertTrue(waitUntil({ !closedChip.frame.insetBy(dx: -1, dy: -1).contains(headerLink.frame) }, timeout: 10), "The attached pull request left the URL-linked chip.")
        XCTAssertTrue(closedChip.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(accessibleLabelOrValue(of: element("task-header-pr-repository-linked")), "linked")
        XCTAssertEqual(app.links["task-header-pr-link-732"].value as? String, "closed")
        XCTAssertTrue(closedChip.frame.insetBy(dx: -1, dy: -1).contains(app.links["task-header-pr-link-732"].frame))
        XCTAssertEqual(closedChip.frame.height, chip.frame.height, accuracy: 1, "Both kinds of chip have the same height.")
        XCTAssertEqual(closedChip.frame.midY, chip.frame.midY, accuracy: 1, "Both kinds of chip sit on one line.")
        attachScreenshot(named: "The attached pull request moves into the worktree's chip")
        attachElementScreenshot(chip, named: "The worktree's chip links the attached pull request")
        attachElementScreenshot(element("conversation-header"), named: "The header's worktree chip beside a URL-linked pull request's chip")
        element("back-to-board-button").click()

        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        // A pull request whose branch a worktree already has attaches to it at once.
        let withWorktree = try XCTUnwrap(try runCLI([
            "task", "repository", "add-worktree", taskID, "--repo", local.path, "--existing-branch", "feature-735",
        ], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertNil((withWorktree["repositoryWorktrees"] as? [[String: Any]])?[1]["pullRequestNumber"] as? Int)
        let attached = try XCTUnwrap(try runCLI(link + [base + "735"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertEqual((attached["repositoryWorktrees"] as? [[String: Any]])?[1]["pullRequestNumber"] as? Int, 735)
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [732])

        assertCLIError(try runCLI(["task", "pr", "unlink", taskID, "--url", base + "731"], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["task", "pr", "unlink", taskID, "--url", base + "798"], expectedStatus: 3), code: "not_found")
        _ = try runCLI(["task", "pr", "unlink", taskID, "--url", base + "732"])
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [], "Unlinking persists.")

        // An unmerged link-only pull request holds Done back like any other.
        _ = try runCLI(link + [base + "736"], extraEnvironment: ghEnvironment)
        try (states + "731=merged\n735=merged\n").write(to: stateURL, atomically: true, encoding: .utf8)
        let refused = try runCLI(["task", "move", taskID, "Done"], expectedStatus: 1, extraEnvironment: ghEnvironment)
        assertCLIError(refused, code: "invalid_transition")
        XCTAssertTrue(cliErrorMessage(refused).contains("#736"), cliErrorMessage(refused))
        XCTAssertFalse(cliErrorMessage(refused).contains("#731"), cliErrorMessage(refused))
        let done = try XCTUnwrap(try runCLI(["task", "move", taskID, "Done", "--allow-unmerged"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertEqual(done["status"] as? String, "Done")
        XCTAssertEqual(((done["linkedPullRequests"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int }, [736], "The Done task keeps its link-only pull request listed.")
        openMonitors()
        XCTAssertTrue(element("monitor-unread-\(mergedEvent)").waitToExist(timeout: 10))
        let history = try runCLI(["monitor", "history", mergedEvent])["result"] as? [[String: Any]]
        XCTAssertEqual(history?.compactMap { $0["message"] as? String }, ["Poll action ran"])
        XCTAssertTrue(accessibleLabelOrValue(of: element("monitor-status-\(closedEvent)")).contains("Never run"))
        attachScreenshot(named: "Only the confirmed linked pull request merge woke its monitor")
    }

    // case-contract: test_task_pr_autopilot_checks_out_link_only_pull_request | When autopilot must change a red pull request linked by URL alone, it finds the pull request's repository among those under the repository suggestions folder by its origin, or clones it there with `gh repo clone`, adds a task worktree that checks out the pull request's existing head branch as origin has it (no new branch, so pushes update the pull request), moves the pull request onto that worktree, and sends its fix turn naming the pull request, with the worktree among the task's workspace roots. A link-only pull request whose head lives in a fork is not checked out: the pass reports stalled, the task moves to Waiting Response with a reason naming the fork, and the pull request stays linked by URL with that problem, which `task pr status` reports and the task header's status message shows; a repository the clone can't reach does the same with GitHub's error. A green link-only pull request beside a red one, even a fork's, stays linked by URL and doesn't stop the fix. A merged link-only pull request shows merged and autopilot leaves it alone. The task card shows the mode picker for an open URL-linked pull request both without a worktree and alongside a merged PR on a worktree. Choosing Green in Review clones the missing repository and runs the fix turn when checkout succeeds, and reports the clone error when it fails. A URL-linked pull request shows as #N on the card, the same as a pull request on a worktree, and in the task header as a repository chip that shows its GitHub repository's name, `autopilot`, as text before #N, also beside a worktree's chip. Beside the merged worktree pull request, the two open URL-linked ones don't fit on the card, so all three move into the popover of its "3 PRs" button, the open ones first and the merged one last, while the mode picker stays on the card.
    func test_task_pr_autopilot_checks_out_link_only_pull_request() throws {
        let executable = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = executable.path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let detectLogURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"]))
        let holdRelease = URL(fileURLWithPath: executable.path + ".hold-release")
        let turnActive = URL(fileURLWithPath: executable.path + ".turn-active")
        let turnRelease = URL(fileURLWithPath: executable.path + ".turn-release")
        defer {
            try? "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: holdRelease)
        }
        let suggestions = dataDirectory.appendingPathComponent("suggestions", isDirectory: true)
        try FileManager.default.createDirectory(at: suggestions, withIntermediateDirectories: true)
        let clonedRemote = try makeGitHubRemote("autopilot-remote", branches: ["pr-741"])
        let localRemote = try makeGitHubRemote("existing-remote", branches: ["pr-744"])
        let existing = suggestions.appendingPathComponent("existing-clone", isDirectory: true)
        try cloneAsGitHub(localRemote, to: existing, repository: "playhouse-test/existing")
        launchApp(defaultParent: suggestions.path, environmentOverrides: ghEnvironment)
        let created = try XCTUnwrap(try runCLI(["task", "create", "--title", "Autopilot link-only UI", "--prompt", "Fixture task description."])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        openTask(named: "Autopilot link-only UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Autopilot link-only UI")
        let link = ["task", "pr", "link", taskID, "--url"]
        func autopilot() throws -> [String: Any] {
            try XCTUnwrap(try runCLI(["task", "pr", "autopilot", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        }
        func clones() -> [String] {
            ((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "").components(separatedBy: "\n").filter { $0.hasPrefix("clone\t") }
        }
        /// Runs one autopilot pass whose fix turn the fixture holds, checks the task while it
        /// runs, then completes the turn and returns the pass's result.
        func heldAutopilotPass(fromPill: Bool = false, whileHeld: () throws -> Void) throws {
            try Data().write(to: holdRelease, options: .atomic)
            defer { try? FileManager.default.removeItem(at: holdRelease) }
            if fromPill {
                element("back-to-board-button").click()
                revealOnBoard(element("task-pr-mode-\(taskID)"))
                try selectPullRequestMode("autopilot", taskID: taskID)
            }
            var result: [String: Any]?
            let finished = DispatchGroup()
            if !fromPill {
                DispatchQueue.global().async(group: finished) {
                    result = (try? self.runCLI(["task", "pr", "autopilot", taskID], extraEnvironment: ghEnvironment))?["result"] as? [String: Any]
                }
            }
            XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: turnActive.path) }, timeout: 60), "Autopilot should send a fix turn.")
            if fromPill {
                try setPullRequestMode(nil, taskID: taskID)
                openTask(named: "Autopilot link-only UI")
            }
            try whileHeld()
            _ = try runCLI(["task", "outcome", taskID, "completed"])
            try "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            XCTAssertEqual(finished.wait(timeout: .now() + 60), .success)
            XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: turnActive.path) }, timeout: 10))
            if fromPill {
                XCTAssertTrue(waitUntil({
                    ((try? self.diagnosticEvents()) ?? []).contains {
                        $0["event"] as? String == "plugin.pull_request_mode.followed" && $0["taskID"] as? String == taskID
                            && $0["trigger"] as? String == "mode" && $0["action"] as? String == "fixed"
                    }
                }, timeout: 30), "The Green mode pass finishes.")
            }
            if !fromPill { XCTAssertEqual(result?["action"] as? String, "fixed") }
        }

        // A merged link-only pull request is shown merged and left alone.
        try "head.finished=743\n743=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let mergedURL = "https://github.com/playhouse-test/autopilot/pull/743"
        let mergedTask = try XCTUnwrap(try runCLI(link + [mergedURL], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertEqual((mergedTask["linkedPullRequests"] as? [[String: Any]])?.first?["isPullRequestMerged"] as? Bool, true)
        XCTAssertEqual(try autopilot()["action"] as? String, "merged")
        XCTAssertEqual(try worktreeRecords(taskID).count, 0, "A merged pull request is never checked out.")
        let mergedLink = app.links["task-header-pr-link-743"]
        XCTAssertTrue(mergedLink.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitUntil({ mergedLink.value as? String == "merged" }, timeout: 10), "The header shows the link-only pull request merged: \(String(describing: mergedLink.value))")
        attachElementScreenshot(mergedLink, named: "A merged link-only pull request in the header")
        _ = try runCLI(["task", "pr", "unlink", taskID, "--url", mergedURL])

        // A fork's head branch is in another repository: autopilot doesn't check it out.
        try "head.fork-feature=742\n742.fork=true\n742.checks=failure\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let forkURL = "https://github.com/playhouse-test/autopilot/pull/742"
        let forkTask = try XCTUnwrap(try runCLI(link + [forkURL], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        XCTAssertEqual((forkTask["linkedPullRequests"] as? [[String: Any]])?.first?["isCrossRepository"] as? Bool, true)
        let stalled = try autopilot()
        XCTAssertEqual(stalled["action"] as? String, "stalled")
        XCTAssertTrue((stalled["reason"] as? String ?? "").contains("fork"), String(describing: stalled["reason"]))
        let stalledTask = try XCTUnwrap(try taskRecord(id: taskID))
        XCTAssertEqual(stalledTask["status"] as? String, "Waiting Response")
        XCTAssertEqual(try worktreeRecords(taskID).count, 0)
        XCTAssertTrue(((stalledTask["linkedPullRequests"] as? [[String: Any]])?.first?["autopilotProblem"] as? String ?? "").contains("fork"), "The problem is recorded on the pull request.")
        let forkStatus = try XCTUnwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])
        XCTAssertTrue((forkStatus.first?["problem"] as? String ?? "").contains("fork"))
        XCTAssertEqual(clones(), [])
        let statusMessage = element("task-status-message")
        XCTAssertTrue(waitUntil({ statusMessage.exists && "\(statusMessage.label) \(statusMessage.value as? String ?? "")".contains("fork") }, timeout: 15), "The task header shows why autopilot stopped: \(app.debugDescription)")
        attachScreenshot(named: "Autopilot stops at a fork's pull request and says why")
        attachElementScreenshot(statusMessage, named: "The header's reason names the fork")
        _ = try runCLI(["task", "pr", "unlink", taskID, "--url", forkURL])

        // A repository the clone can't reach stalls the same way, with GitHub's error.
        let clonedURL = "https://github.com/playhouse-test/autopilot/pull/741"
        let states = "head.pr-741=741\n741.checks=failure\n741.base=main\n741.remote=\(clonedRemote.path)\n"
        try states.write(to: stateURL, atomically: true, encoding: .utf8)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Autopilot link-only UI")
        _ = try runCLI(link + [clonedURL], extraEnvironment: ghEnvironment)
        let headerLink = app.links["task-header-pr-link-741"]
        XCTAssertTrue(headerLink.waitToExist(timeout: 10))
        XCTAssertEqual(headerLink.label, "Pull request #741")
        XCTAssertEqual(accessibleLabelOrValue(of: element("task-header-pr-repository-autopilot")), "autopilot", "The header names the pull request's repository.")
        XCTAssertTrue(element("task-header-pr-chip-autopilot").frame.insetBy(dx: -1, dy: -1).contains(headerLink.frame))
        attachScreenshot(named: "URL-linked pull request in the header")
        attachElementScreenshot(element("task-header-pr-chip-autopilot"), named: "URL-linked PR chip in the header")
        element("back-to-board-button").click()
        let cardLink = app.links["task-pr-link-\(taskID)-741"]
        XCTAssertTrue(cardLink.waitToExist(timeout: 10))
        XCTAssertEqual(cardLink.label, "#741")
        revealOnBoard(element("task-pr-mode-\(taskID)"))
        attachScreenshot(named: "URL-linked pull request and its mode picker on the card")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "URL-linked PR and mode picker on the card")
        try selectPullRequestMode("autopilot", taskID: taskID)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response" }, timeout: 20))
        XCTAssertTrue((try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("Could not resolve to a Repository"))
        try setPullRequestMode(nil, taskID: taskID)
        openTask(named: "Autopilot link-only UI")
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [741], "It stays linked by URL.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: suggestions.appendingPathComponent("autopilot").path))

        // With access, autopilot clones the repository into the suggestions folder and
        // checks out the pull request's existing branch before its fix turn.
        let cloneLine = "clone.playhouse-test/autopilot=\(clonedRemote.path)\n"
        try (states + cloneLine).write(to: stateURL, atomically: true, encoding: .utf8)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Autopilot link-only UI")
        let clone = suggestions.appendingPathComponent("autopilot", isDirectory: true)
        var during: [String: Any] = [:]
        try heldAutopilotPass(fromPill: true) {
            during = try XCTUnwrap(try self.taskRecord(id: taskID))
            try (states.replacingOccurrences(of: "741.checks=failure", with: "741.checks=pending") + cloneLine).write(to: stateURL, atomically: true, encoding: .utf8)
            // The pull request now sits in the cloned worktree's chip.
            let chip = self.element("conversation-repository-chip-autopilot")
            XCTAssertTrue(chip.waitToExist(timeout: 15), self.app.debugDescription)
            let headerLink = self.app.links["task-header-pr-link-741"]
            XCTAssertTrue(headerLink.waitToExist(timeout: 10), self.app.debugDescription)
            XCTAssertTrue(self.waitUntil({ chip.frame.insetBy(dx: -1, dy: -1).contains(headerLink.frame) }, timeout: 10), "The pull request moved into the cloned worktree's chip.")
            self.attachScreenshot(named: "Autopilot checked out the link-only pull request and is fixing it")
            self.attachElementScreenshot(chip, named: "The cloned worktree's chip links the pull request")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.appendingPathComponent(".git").path), "The missing repository is cloned into the suggestions folder.")
        let cloned = clones().map { $0.components(separatedBy: "\t") }
        // The unreachable attempt before it is logged too, at the same destination.
        XCTAssertEqual(cloned.map { $0[1] }, ["playhouse-test/autopilot", "playhouse-test/autopilot"])
        XCTAssertEqual(cloned.map { URL(fileURLWithPath: $0[2]).resolvingSymlinksInPath().path }, Array(repeating: clone.resolvingSymlinksInPath().path, count: 2))
        XCTAssertEqual(during["status"] as? String, "In Progress")
        XCTAssertEqual(((during["linkedPullRequests"] as? [[String: Any]]) ?? []).count, 0, "The pull request moved onto the worktree.")
        let record = try XCTUnwrap((during["repositoryWorktrees"] as? [[String: Any]])?.first)
        XCTAssertEqual((record["repositoryPath"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, clone.resolvingSymlinksInPath().path)
        XCTAssertEqual(record["branch"] as? String, "pr-741")
        XCTAssertEqual(record["pullRequestNumber"] as? Int, 741)
        XCTAssertEqual(record["mergeTarget"] as? String, "main")
        let worktreePath = try XCTUnwrap(record["worktreePath"] as? String)
        XCTAssertTrue((during["workspaceRoots"] as? [String] ?? []).contains(worktreePath))
        let worktreeURL = URL(fileURLWithPath: worktreePath)
        XCTAssertEqual(try runGitOutput(worktreeURL, "branch", "--show-current"), "pr-741", "The existing branch is checked out, not a new one.")
        XCTAssertEqual(try runGitOutput(worktreeURL, "rev-parse", "HEAD"), try runGitOutput(clonedRemote, "rev-parse", "refs/heads/pr-741"))
        XCTAssertEqual(try runGitOutput(worktreeURL, "rev-parse", "--abbrev-ref", "@{upstream}"), "origin/pr-741")
        let history = try XCTUnwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        let prompt = try XCTUnwrap((history["messages"] as? [[String: Any]])?.last(where: { $0["role"] as? String == "user" })?["text"] as? String)
        XCTAssertTrue(prompt.hasPrefix("Playhouse autopilot:"), prompt)
        XCTAssertTrue(prompt.contains("#741"), prompt)

        // A repository already under the suggestions folder is found by its origin, not cloned.
        try (states.replacingOccurrences(of: "741.checks=failure", with: "741=merged") + cloneLine
            + "head.pr-744=744\n744.checks=failure\n744.remote=\(localRemote.path)\nhead.fork-green=745\n745.fork=true\n745.checks=success\n").write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(link + ["https://github.com/playhouse-test/existing/pull/744"], extraEnvironment: ghEnvironment)
        // A green fork's pull request beside it is left linked by URL and doesn't stop the fix.
        _ = try runCLI(link + ["https://github.com/playhouse-test/autopilot/pull/745"], extraEnvironment: ghEnvironment)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        // Beside the worktree's chip, each URL-linked pull request names its GitHub repository.
        let existingName = element("task-header-pr-repository-existing")
        XCTAssertTrue(waitUntil({ existingName.exists && self.element("task-header-pr-repository-autopilot").exists }, timeout: 10), app.debugDescription)
        XCTAssertEqual(accessibleLabelOrValue(of: existingName), "existing", "GitHub's name, not the local folder's.")
        XCTAssertEqual(accessibleLabelOrValue(of: element("task-header-pr-repository-autopilot")), "autopilot")
        for (repository, number) in [("existing", 744), ("autopilot", 745)] {
            XCTAssertTrue(element("task-header-pr-chip-\(repository)").frame.insetBy(dx: -1, dy: -1).contains(app.links["task-header-pr-link-\(number)"].frame), "Each repository's chip holds its own pull request.")
        }
        XCTAssertTrue(element("conversation-repository-chip-autopilot").exists)
        attachElementScreenshot(element("conversation-header"), named: "Header with a worktree chip and URL-linked PR chips")
        element("back-to-board-button").click()
        // Two open URL-linked PRs and the merged one don't fit on the card: all three move into its list.
        let listButton = element("task-pr-list-button-\(taskID)")
        XCTAssertTrue(waitUntil({ listButton.exists && listButton.value as? String == "all" }, timeout: 20), app.debugDescription)
        XCTAssertEqual(listButton.label, "3 PRs. Show pull requests")
        XCTAssertFalse(app.links["task-pr-link-\(taskID)-741"].exists, "The merged PR leaves the card for the list.")
        revealOnBoard(element("task-pr-mode-\(taskID)"))
        XCTAssertTrue(element("task-pr-mode-\(taskID)").exists)
        attachScreenshot(named: "Mode picker stays visible beside the list of a merged worktree PR and open URL-linked PRs")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "Mode picker on a mixed PR card")
        listButton.click()
        let mergedListedLink = app.links["task-pr-link-\(taskID)-741"]
        XCTAssertTrue(waitUntil({ mergedListedLink.exists && mergedListedLink.value as? String == "merged" }, timeout: 10), app.debugDescription)
        let listedOrder = [744, 745, 741].map { app.links["task-pr-link-\(taskID)-\($0)"].frame.minY }
        XCTAssertEqual(listedOrder, listedOrder.sorted(), "The open URL-linked PRs come first, the merged one last: \(listedOrder)")
        attachElementScreenshot(element("task-pr-list-\(taskID)"), named: "The card's list: open URL-linked PRs above the merged one")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !mergedListedLink.exists }, timeout: 5), "Escape closes the list.")
        openTask(named: "Autopilot link-only UI")
        try heldAutopilotPass {}
        XCTAssertEqual(clones().count, 2, "The repository found locally isn't cloned.")
        let second = try XCTUnwrap(try worktreeRecords(taskID).first { $0["pullRequestNumber"] as? Int == 744 })
        XCTAssertEqual((second["repositoryPath"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, existing.resolvingSymlinksInPath().path)
        XCTAssertEqual(second["branch"] as? String, "pr-744")
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [745], "The green fork's pull request stays linked by URL.")
    }

    // case-contract: test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails | A worktree whose pull request can't be opened (its branch has no remote to publish to) doesn't stop Green or Merge from acting on a pull request the task already links by URL. Without such a link, choosing Merge in Review records the failed creation and follows nothing. With an open link-only pull request whose repository isn't checked out anywhere, choosing Merge still records the failed creation, then its pass clones the repository into the repository suggestions folder, adds a worktree on the pull request's existing head branch tracking origin, moves the pull request onto it and merges it once green; the task's own worktree keeps no pull request and the task stays in Review.
    func test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let detectLogURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"]))
        let createLogURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"]))
        let suggestions = dataDirectory.appendingPathComponent("suggestions", isDirectory: true)
        try FileManager.default.createDirectory(at: suggestions, withIntermediateDirectories: true)
        let remote = try makeGitHubRemote("mode-link-remote", branches: ["pr-751"])
        launchApp(defaultParent: suggestions.path, environmentOverrides: ghEnvironment)
        let created = try XCTUnwrap(try runCLI([
            "task", "create", "--title", "Merge URL-linked PR UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        func events(_ name: String, _ fields: [String: String] = [:]) -> [[String: Any]] {
            ((try? self.diagnosticEvents()) ?? []).filter { event in
                event["event"] as? String == name && event["taskID"] as? String == taskID
                    && fields.allSatisfy { event[$0.key] as? String == $0.value }
            }
        }
        openTask(named: "Merge URL-linked PR UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Merge URL-linked PR UI")
        let own = try XCTUnwrap(try worktreeRecords(taskID).first?["worktreePath"] as? String)
        element("back-to-board-button").click()
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Review")

        // With nothing linked, a pull request that couldn't be opened isn't followed.
        try selectPullRequestMode("merge", taskID: taskID)
        XCTAssertTrue(waitUntil({ !events("task.review.auto_pr.failed", ["trigger": "mode"]).isEmpty }, timeout: 15), "Choosing Merge tries to open the task's pull request.")
        XCTAssertTrue((events("task.review.auto_pr.failed", ["trigger": "mode"]).first?["error"] as? String ?? "").contains("no Git remote configured for publishing"))
        XCTAssertFalse(waitUntil({ !events("plugin.pull_request_mode.follow", ["trigger": "mode"]).isEmpty }, timeout: 2), "Nothing is followed while no pull request is linked.")
        try setPullRequestMode(nil, taskID: taskID)

        // An open pull request linked by URL alone, in a repository nothing has checked out.
        try "head.pr-751=751\n751=unmerged\n751.base=main\n751.remote=\(remote.path)\nclone.playhouse-test/mode-link=\(remote.path)\n"
            .write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "link", taskID, "--url", "https://github.com/playhouse-test/mode-link/pull/751"], extraEnvironment: ghEnvironment)
        let cardLink = app.links["task-pr-link-\(taskID)-751"]
        XCTAssertTrue(cardLink.waitToExist(timeout: 10))
        XCTAssertEqual(cardLink.label, "#751")
        revealOnBoard(element("task-pr-mode-\(taskID)"))
        element("task-create-pr-\(taskID)").hover()
        attachScreenshot(named: "Review card with an unpublishable worktree and a URL-linked PR")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "URL-linked PR and mode picker before Merge")
        try selectPullRequestMode("merge", taskID: taskID)
        XCTAssertTrue(waitUntil({ events("task.review.auto_pr.failed", ["trigger": "mode"]).count == 2 }, timeout: 15), "The task's own pull request still can't be opened.")
        XCTAssertTrue(waitUntil({ !events("plugin.pull_request_mode.followed", ["trigger": "mode"]).isEmpty }, timeout: 60), "Merge goes on to the URL-linked pull request.")
        XCTAssertEqual(events("plugin.pull_request_mode.followed", ["trigger": "mode"]).last?["action"] as? String, "merged")
        // Its only pull request merged, the card shows the merged checkmark in place of the link.
        XCTAssertTrue(element("task-complete-merged-pr-\(taskID)").waitToExist(timeout: 20), "The card shows the pull request merged.")
        XCTAssertFalse(app.links["task-pr-link-\(taskID)-751"].exists)
        revealOnBoard(element("task-card-\(taskID)"))
        attachScreenshot(named: "Merge cloned, checked out and merged the URL-linked PR")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "Merged URL-linked PR completes the card")
        let createLog = (try? String(contentsOf: createLogURL, encoding: .utf8)) ?? ""
        XCTAssertTrue(createLog.contains("merged\t751\t"), createLog)
        XCTAssertFalse(createLog.contains("created\t"), "The failed branch never reached gh pr create.")

        let clone = suggestions.appendingPathComponent("mode-link", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.appendingPathComponent(".git").path), "The missing repository is cloned into the suggestions folder.")
        let cloned = ((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            .filter { $0.hasPrefix("clone\t") }.map { $0.components(separatedBy: "\t") }
        XCTAssertEqual(cloned.map { $0[1] }, ["playhouse-test/mode-link"])
        XCTAssertEqual(cloned.map { URL(fileURLWithPath: $0[2]).resolvingSymlinksInPath().path }, [clone.resolvingSymlinksInPath().path])
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Review")
        XCTAssertEqual(try linkedPullRequestNumbers(taskID), [], "The pull request moved onto its new worktree.")
        let records = try worktreeRecords(taskID)
        XCTAssertNil(records.first { $0["worktreePath"] as? String == own }?["pullRequestNumber"] as? Int)
        let record = try XCTUnwrap(records.first { $0["pullRequestNumber"] as? Int == 751 })
        XCTAssertEqual((record["repositoryPath"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, clone.resolvingSymlinksInPath().path)
        XCTAssertEqual(record["branch"] as? String, "pr-751")
        XCTAssertEqual(record["mergeTarget"] as? String, "main")
        XCTAssertEqual(record["isPullRequestMerged"] as? Bool, true)
        let worktreeURL = URL(fileURLWithPath: try XCTUnwrap(record["worktreePath"] as? String))
        XCTAssertEqual(try runGitOutput(worktreeURL, "rev-parse", "--abbrev-ref", "@{upstream}"), "origin/pr-751")
        XCTAssertEqual(try runGitOutput(worktreeURL, "rev-parse", "HEAD"), try runGitOutput(remote, "rev-parse", "refs/heads/pr-751"))
    }

    // case-contract: test_task_todos_float_beside_the_conversation | A task's agent keeps todos, checkpoints of its work, with `task todo`: Playhouse's task instructions (the same text Claude and Codex get) tell it to break multi-step work into small todos, work them one at a time, complete each when done, cancel unneeded ones, list them before finishing and skip them for small work, and once they use todos to keep at least one open while still working, unset a todo they go back to instead of leaving everything checked, add one for new work before completing the last open one and complete the last only when the work is finished, just before reporting the outcome, expect task outcome completed to be rejected while any todo is pending or in progress, start a todo (mark it in progress) when they begin it and unset one they set aside unfinished, giving the add, start, complete, cancel, unset and list commands. A Claude agent following them adds three todos in one call, completes the first and cancels the second, and those commands show in the conversation history as timeline tool rows like any other call, while the text written before and after them still reads as one answer. `task todo add` numbers new todos after the last one (1, 2, 3…), several per call; complete and cancel set a todo's status in place (completed, cancelled), start marks a todo in progress in place until it is completed, cancelled or unset (starting a completed one moves it to the bottom, in progress), and unset makes a completed or cancelled todo pending again and moves it to the bottom of the list with its number (an in-progress one turns pending in place and a pending one stays put), a leading # being accepted; each answers with every todo, and `task todo list` and `task get` list them in order across fresh CLI reads. A blank or overlong title, more todos than a task holds (50), a todo number the task lacks or that isn't a number, a missing --title and an unknown task are rejected without changing the todos, the old `task todo reopen` is refused as undeclared, and a Done task's todos can't change. In the window, the task's conversation shows its todos as a bare, spaced list with no panel or header floating at the transcript's leading edge, centered on its height, counting done ones (completed or cancelled) against all, each row valued by its status with cancelled ones crossed out and an in-progress one's circle a spinner, and the transcript's messages make room for it instead of running under it; it stays in place while the transcript scrolls and follows todo changes the CLI makes while the task is open, showing an unset todo pending at the bottom, a started todo in progress, an unset in-progress todo pending again in place, and an in-progress todo checked once completed, and orders done todos above the rest (pending or in progress), each in list order, so a todo cancelled below pending ones moves up above them. It shows at most 12 todos: past that, done todos (never in-progress ones) drop off the top, only as many as needed, so no undone todo drops while a done one shows, and an "N more" count below the last one shown counts the rest, so completing the top todos reveals the bottom ones until none wait. It is still there after a relaunch, and a task with no todos shows no list. Board turns receive a hidden snapshot of the current todo IDs, titles and statuses. A turn without todos, a standalone chat turn and an active steer have no snapshot. An optimized queued follow-up gets the updated status and no earlier snapshot in its seed. The transcript shows the actual messages, and long lists summarize completed and cancelled todos by count while keeping the open rows.
    func test_task_todos_float_beside_the_conversation() throws {
        executionTimeAllowance = 360 // Six Claude turns (about 20 s each in the VM), a relaunch and a dozen todo states.
        let environment = try installClaudeFixture(named: "claude-fixture-ui-todos")
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let executable = try XCTUnwrap(claudeFixtureExecutable)
        let historyURL = URL(fileURLWithPath: executable + ".history")
        let todoTag = "<playhouse-todo-state>"
        func input(ending text: String) -> String? {
            let history = (try? JSONSerialization.jsonObject(with: Data(contentsOf: historyURL))) as? [String: Any]
            let turns = history?["turns"] as? [[String: Any]] ?? []
            return turns.compactMap { $0["userText"] as? String }.last { $0.hasSuffix(text) }
        }
        let title = "Todo checkpoints"
        _ = try runCLI(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--provider", "claude"])
        let taskID = try taskID(named: title)
        openTask(named: title)
        let card = element("conversation-todos")
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 15), "The composer should accept a message.")
        XCTAssertFalse(card.exists, "A task with no todos shows no todo list.")

        func send(_ text: String) {
            composer.click()
            composer.typeText(text)
            element("send-message-button").click()
            XCTAssertTrue(waitUntil({
                input(ending: text) != nil && self.noTurnIsRunning()
            }, timeout: 30), "The Claude turn \"\(text)\" should run and finish.")
        }
        // A row reads as "<status>: <title>"; the list counts the done ones.
        func rowStatus(_ number: Int) -> String? {
            let row = element("conversation-todo-\(number)")
            guard row.exists else { return nil }
            return ["To do": "pending", "In progress": "in_progress", "Completed": "completed", "Cancelled": "cancelled"][row.label.components(separatedBy: ": ").first ?? ""]
        }
        func counts(_ done: Int, _ total: Int) -> Bool { card.exists && card.label == "Todos, \(done) of \(total) done" }

        // The agent adds three todos, completes the first and crosses out the second.
        send("Keep todo checkpoints for this work.")
        XCTAssertFalse(try XCTUnwrap(input(ending: "Keep todo checkpoints for this work.")).contains(todoTag))
        XCTAssertTrue(waitUntil({ counts(2, 3) }, timeout: 15), "The agent's todos float beside the conversation.")
        XCTAssertEqual([rowStatus(1), rowStatus(2), rowStatus(3)], ["completed", "cancelled", "pending"])
        XCTAssertEqual(element("conversation-todo-2").label, "Cancelled: Rewrite the parser")
        let transcript = element("conversation-scroll-view")
        XCTAssertLessThan(card.frame.minX - transcript.frame.minX, 40, "The list sits at the transcript's leading edge.")
        XCTAssertLessThan(abs(card.frame.midY - transcript.frame.midY), 40, "The list is centered on the transcript's height.")
        let firstReply = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant-message-")).firstMatch
        let firstPrompt = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "user-message-")).firstMatch
        XCTAssertTrue(firstReply.waitToExist(timeout: 5) && waitForStableFrame(firstReply) && waitForStableFrame(card))
        XCTAssertGreaterThanOrEqual(firstReply.frame.minX, card.frame.maxX, "The agent's reply starts right of the list, not under it.")
        XCTAssertGreaterThanOrEqual(firstPrompt.frame.minX, card.frame.maxX, "The prompt starts right of the list, not under it.")
        let firstRow = element("conversation-todo-1")
        XCTAssertLessThanOrEqual(abs(firstRow.frame.minY - card.frame.minY), 2, "The first todo starts the list: no title or panel around it.")
        XCTAssertLessThanOrEqual(abs(firstRow.frame.minX - card.frame.minX), 2, "The todos start at the list's edge: no panel around them.")
        attachScreenshot(named: "The agent's todos float beside the conversation")
        attachElementScreenshot(card, named: "Todos: one completed, one crossed out, one pending")

        // The list stays put while the transcript scrolls under it.
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        let chat = try XCTUnwrap(try runCLI(["chat", "open"])["result"] as? [String: Any])
        let chatID = try XCTUnwrap(chat["id"] as? String)
        let chatText = "Say hello in the chat."
        _ = try runCLI(["conversation", "send", chatID, "--message", chatText])
        XCTAssertFalse(try XCTUnwrap(input(ending: chatText)).contains(todoTag))

        _ = try runCLI(["conversation", "context-mode", taskID, "set", "optimized"])
        let heldText = "Hold for a steer during the todo check."
        // Keep the handoff messages close together. The long turns below exercise scrolling.
        let queuedText = "Check the current todo status."
        composer.click()
        composer.typeText(heldText)
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".steer-ready") }, timeout: 30))
        _ = try runCLI(["conversation", "queue", taskID, "--message", queuedText])
        _ = try runCLI(["task", "todo", "start", taskID, "3"])
        composer.click()
        composer.typeText("Keep going.")
        composer.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(waitUntil({ input(ending: queuedText) != nil && self.noTurnIsRunning() }, timeout: 45))
        let heldInput = try XCTUnwrap(input(ending: heldText))
        for line in ["#1 [completed] \"Read the fixture\"", "#2 [cancelled] \"Rewrite the parser\"", "#3 [pending] \"Run the checks\""] {
            XCTAssertTrue(heldInput.contains(line))
        }
        let queuedInput = try XCTUnwrap(input(ending: queuedText))
        let parts = queuedInput.components(separatedBy: "</playhouse-handoff-context>")
        XCTAssertEqual(parts.count, 2)
        XCTAssertFalse(parts.first?.contains(todoTag) ?? true)
        XCTAssertTrue(parts.last?.contains("#3 [in_progress] \"Run the checks\"") == true)
        for text in [heldText, "Keep going.", "STEERED: Keep going.", queuedText] {
            XCTAssertTrue(revealOptimizedTranscriptMessage(text), "The transcript shows exactly \(text)")
        }
        assertTranscriptLacks("The todo state stays out of message bubbles.") {
            self.transcriptContains(todoTag)
        }
        XCTAssertTrue(revealOptimizedTranscriptMessage(queuedText))
        attachAppWindowScreenshot(named: "Queued follow-up with the updated todo beside the transcript")
        _ = try runCLI(["task", "todo", "unset", taskID, "3"])
        _ = try runCLI(["conversation", "context-mode", taskID, "set", "full"])
        for turn in 2...5 { send("long history turn \(turn)") }
        // The last reply on screen once it holds still: a finished turn folds its earlier replies
        // a moment later, so a reply picked too soon can leave the transcript. The replies are read
        // in one snapshot, since one bound by index that is gone by the time it is read fails the test.
        // The reply is found by its text: the reload after the turn ends replaces the streamed
        // reply's identifier with the saved message's.
        func lastReplyText() -> String? {
            guard let snapshot = try? transcript.snapshot() else { return nil }
            func descendants(of node: XCUIElementSnapshot) -> [XCUIElementSnapshot] { node.children.flatMap { [$0] + descendants(of: $0) } }
            return descendants(of: snapshot).last { $0.identifier.hasPrefix("assistant-message-") }?.label
        }
        var lastReply = firstReply
        XCTAssertTrue(waitUntil({
            guard let text = lastReplyText() else { return false }
            lastReply = transcript.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'assistant-message-' AND label == %@", text)).firstMatch
            return self.waitForStableFrame(lastReply, timeout: 2)
        }, timeout: 20), "The long turns' last reply settles.")
        XCTAssertTrue(waitForStableFrame(card))
        let cardFrame = card.frame
        let replyTop = try XCTUnwrap((try? lastReply.snapshot())?.frame.minY, "The settled reply is still shown.")
        for _ in 0..<6 { transcript.scroll(byDeltaX: 0, deltaY: 120) }
        // A reply scrolled out of the lazy list is gone, which counts as scrolled.
        XCTAssertTrue(waitUntil({ (try? lastReply.snapshot()).map { $0.frame.minY > replyTop + 200 } ?? true }, timeout: 5), "The transcript scrolls.")
        XCTAssertTrue(waitForStableFrame(card))
        XCTAssertEqual(card.frame, cardFrame, "The todo list doesn't move with the transcript.")
        attachScreenshot(named: "The todo list stays in place over a scrolled transcript")

        // It follows todo changes the CLI makes while the task is open.
        _ = try runCLI(["task", "todo", "add", taskID, "--title", "Ship it"])
        _ = try runCLI(["task", "todo", "unset", taskID, "2"])
        XCTAssertTrue(waitUntil({ counts(1, 4) && rowStatus(4) == "pending" && rowStatus(2) == "pending" }, timeout: 10),
                      "The list follows todos changed while the task is open.")
        // An unset todo is pending again at the bottom of the list, below the one added after it.
        XCTAssertTrue(waitForStableFrame(card))
        let unsetRow = element("conversation-todo-2")
        XCTAssertEqual(unsetRow.label, "To do: Rewrite the parser")
        XCTAssertGreaterThan(unsetRow.frame.minY, element("conversation-todo-4").frame.maxY, "The unset todo moves to the bottom.")
        XCTAssertGreaterThan(element("conversation-todo-4").frame.minY, element("conversation-todo-3").frame.maxY)
        XCTAssertLessThanOrEqual(abs(unsetRow.frame.maxY - card.frame.maxY), 2, "The unset todo is the list's last row.")
        attachElementScreenshot(card, named: "The unset todo is pending again at the bottom of the list")
        _ = try runCLI(["task", "todo", "cancel", taskID, "2"])
        XCTAssertTrue(waitUntil({ counts(2, 4) && rowStatus(2) == "cancelled" }, timeout: 10))
        // Done todos sit above pending ones: the cancelled todo moves up from the bottom, below todo 1.
        XCTAssertTrue(waitForStableFrame(card))
        XCTAssertGreaterThan(element("conversation-todo-2").frame.minY, element("conversation-todo-1").frame.maxY)
        XCTAssertGreaterThan(element("conversation-todo-3").frame.minY, element("conversation-todo-2").frame.maxY, "The cancelled todo moves above the pending ones.")
        XCTAssertGreaterThan(element("conversation-todo-4").frame.minY, element("conversation-todo-3").frame.maxY)
        attachElementScreenshot(card, named: "Done todos sit above the pending ones")

        // Starting a todo turns its circle into a spinner until it is unset or completed; an
        // in-progress todo isn't done and stays in place.
        _ = try runCLI(["task", "todo", "start", taskID, "4"])
        XCTAssertTrue(waitUntil({ counts(2, 4) && rowStatus(4) == "in_progress" }, timeout: 10), "The started todo shows in progress.")
        XCTAssertEqual(element("conversation-todo-4").label, "In progress: Ship it")
        XCTAssertTrue(waitForStableFrame(card))
        XCTAssertGreaterThan(element("conversation-todo-3").frame.minY, element("conversation-todo-2").frame.maxY)
        XCTAssertGreaterThan(element("conversation-todo-4").frame.minY, element("conversation-todo-3").frame.maxY, "The in-progress todo stays below the done ones.")
        attachScreenshot(named: "A started todo shows a spinner in place of its circle")
        attachElementScreenshot(card, named: "The started todo's circle is a spinner")
        _ = try runCLI(["task", "todo", "unset", taskID, "4"])
        XCTAssertTrue(waitUntil({ counts(2, 4) && rowStatus(4) == "pending" }, timeout: 10), "Unsetting it shows its circle again.")
        XCTAssertTrue(waitForStableFrame(card))
        XCTAssertGreaterThan(element("conversation-todo-4").frame.minY, element("conversation-todo-3").frame.maxY, "The unset todo stays in place.")
        XCTAssertGreaterThan(element("conversation-todo-3").frame.minY, element("conversation-todo-2").frame.maxY, "The cancelled todo stays above the undone ones.")
        attachElementScreenshot(card, named: "Unsetting the in-progress todo shows its empty circle again")
        // Todo 3 stays in progress until the 12-todo window below completes it.
        _ = try runCLI(["task", "todo", "start", taskID, "3"])
        XCTAssertTrue(waitUntil({ counts(2, 4) && rowStatus(3) == "in_progress" }, timeout: 10))

        XCTAssertEqual(element("conversation-todos-collapse").label, "Hide todos", "The button above the list folds it.")

        // Past 12 todos it shows the first 12 it has room for and counts the rest below them.
        func more() -> String? {
            let label = element("conversation-todos-more")
            return label.exists ? label.label : nil
        }
        func shows(_ numbers: ClosedRange<Int>) -> Bool { (1...16).allSatisfy { (rowStatus($0) != nil) == numbers.contains($0) } }
        let wrappedTitle = "Review the completed work and verify the results before sharing the final report"
        _ = try runCLI(["task", "todo", "add", taskID, "--title", wrappedTitle]
                       + (6...16).flatMap { ["--title", "Step \($0)"] })
        send("long history turn 6")
        let summary = try XCTUnwrap(input(ending: "long history turn 6"))
        XCTAssertTrue(summary.contains("Completed: 1. Cancelled: 1."))
        XCTAssertTrue(summary.contains("#16 [pending] \"Step 16\""))
        XCTAssertFalse(summary.contains("[completed]"))
        XCTAssertFalse(summary.contains("[cancelled]"))
        XCTAssertTrue(waitUntil({ counts(2, 16) && shows(3...14) && more() == "2 more" }, timeout: 10),
                      "Done todos 1 and 2 make room, todos 3 to 14 show and 2 more wait below.")
        XCTAssertEqual(rowStatus(3), "in_progress", "An in-progress todo doesn't drop off the top like a done one.")
        let lastRow = element("conversation-todo-14")
        XCTAssertTrue(waitForStableFrame(card))
        XCTAssertGreaterThan(element("conversation-todos-more").frame.minY, lastRow.frame.maxY, "The count sits below the last todo shown.")
        XCTAssertGreaterThanOrEqual(lastRow.frame.minY - element("conversation-todo-13").frame.maxY, 14, "The todos have room between them.")
        attachScreenshot(named: "Twelve todos float beside the conversation with two more below")
        attachElementScreenshot(card, named: "Twelve todos show and two more wait below")

        // Finishing the top todos reveals the bottom ones.
        _ = try runCLI(["task", "todo", "complete", taskID, "3"])
        XCTAssertTrue(waitUntil({ counts(3, 16) && shows(4...15) && more() == "1 more" }, timeout: 10),
                      "Completing the in-progress todo 3 checks it, and it makes room for todo 15.")
        attachElementScreenshot(card, named: "Completing the top todo reveals the next one below")
        _ = try runCLI(["task", "todo", "complete", taskID, "4"])
        XCTAssertTrue(waitUntil({ counts(4, 16) && shows(5...16) && more() == nil }, timeout: 10), "Completing todo 4 reveals the last todo.")
        attachElementScreenshot(card, named: "Every remaining todo shows once the top ones are done")

        // The todos are still there after a relaunch.
        relaunchApp()
        openTask(named: title)
        XCTAssertTrue(waitUntil({ counts(4, 16) && shows(5...16) }, timeout: 15), "The todos persist across a relaunch.")
        XCTAssertEqual(rowStatus(5), "pending")
        attachScreenshot(named: "The todos after a relaunch")

        // A todo started after the relaunch spins until it is completed, then shows its check.
        _ = try runCLI(["task", "todo", "start", taskID, "5"])
        XCTAssertTrue(waitUntil({ counts(4, 16) && rowStatus(5) == "in_progress" }, timeout: 10), "Todo 5 shows in progress.")
        _ = try runCLI(["task", "todo", "complete", taskID, "5"])
        XCTAssertTrue(waitUntil({ counts(5, 16) && shows(5...16) && rowStatus(5) == "completed" }, timeout: 10),
                      "Completing the in-progress todo checks it in place.")
        let wrappedRow = element("conversation-todo-5")
        XCTAssertEqual(wrappedRow.label, "Completed: \(wrappedTitle)")
        XCTAssertTrue(waitForStableFrame(card))
        XCTAssertGreaterThan(wrappedRow.frame.height, element("conversation-todo-6").frame.height,
                             "The completed title wraps.")
        let screenshot = wrappedRow.screenshot()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation))
        // The white disc spans the leftmost 14 points. Sample inside its left edge,
        // away from the black check and the title.
        let scale = CGFloat(bitmap.pixelsWide) / wrappedRow.frame.width
        let discColumn = Int(4 * scale)
        let backgroundColumn = Int(16 * scale)
        let discRows = (0..<bitmap.pixelsHigh).filter { y in
            guard let disc = bitmap.colorAt(x: discColumn, y: y)?.usingColorSpace(.deviceRGB),
                  let background = bitmap.colorAt(x: backgroundColumn, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return disc.brightnessComponent > 0.95 && disc.brightnessComponent - background.brightnessComponent > 0.05
        }
        let firstDiscRow = try XCTUnwrap(discRows.first)
        let lastDiscRow = try XCTUnwrap(discRows.last)
        XCTAssertEqual(Double(firstDiscRow + lastDiscRow) / 2, Double(bitmap.pixelsHigh - 1) / 2,
                       accuracy: Double(2 * scale), "The checkmark is centered on the wrapped title.")
        attachScreenshot(named: "Completed checkmark centered on a wrapped todo title")
        attachElementScreenshot(card, named: "Centered checkmark in the todo list")
    }

    // MARK: Task dependencies

    /// The saved description a dependent task starts with. Not `fixtureTaskPrompt`, which
    /// `runCLI` clears right after `task create`.
    static let dependentTaskPrompt = "Start the next step."
    /// The statuses a started task settles in once its fixture turn ends.
    static let settledAfterTurn: Set<String> = ["Review", "Waiting Response"]

    func createClaudeTask(_ title: String) throws -> String {
        try XCTUnwrap((try runCLI([
            "task", "create", "--title", title, "--prompt", Self.dependentTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String)
    }

    func dependencyIDs(_ taskID: String) -> [String]? {
        (try? taskRecord(id: taskID))?["dependencyIDs"] as? [String]
    }

    func dependencyCLI(_ arguments: [String], environment: [String: String] = [:]) throws -> [String: Any] {
        let response = try runCLI(["task", "dependency"] + arguments, extraEnvironment: environment)
        return try XCTUnwrap(response["result"] as? [String: Any], "task dependency \(arguments) failed: \(response)")
    }

    func dependencyLink(_ taskID: String) -> XCUIElement {
        element("task-header-dependency-\(taskID.uppercased())")
    }

    // Auto-start sends through the shared ConversationManager.send, the same path a one-time
    // schedule uses, so one representative provider (Claude) covers it.
    // case-contract: test_task_dependencies_start_the_task_once_all_are_done | task dependency add makes a task wait for other tasks, in the order they were added, skipping one it already waits for; task get lists its dependencyIDs across fresh CLI reads (an empty list for a task with none), and task dependency list names each dependency with its status, the tasks that depend on a task, and whether the task is still waiting. In the window, the Dependencies button beside the task status opens a popover with an empty state or a vertical list of status-colored task links. A link opens its task. Add dependencies opens a dialog that saves multiple selected tasks in selection order, confirmed by fresh CLI reads. While any dependency isn't Done the task stays in Backlog and no turn starts; once the last one moves to Done (by task move, or by dragging its card to Done in the window) the task starts by itself with its saved description, records when its dependencies were met, keeps its dependencies listed and follows the ordinary lifecycle, and the header shows each link as Done. It starts once: a later start-ready starts nothing. A Backlog task given dependencies that are all Done already starts at once. Agents can reach the API: task dependency add, remove and list are in the task and chat agents' help (start-ready is internal and isn't), and the auto-started turn's injected instructions tell its agent that tasks can be sequenced with task dependency.
    func test_task_dependencies_start_the_task_once_all_are_done() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-dependencies")
        launchApp(defaultParent: fixture.parent.path)
        let first = try createClaudeTask("First step")
        let second = try createClaudeTask("Second step")
        let waiting = try createClaudeTask("Waiting step")
        XCTAssertEqual(dependencyIDs(waiting), [], "A task starts with no dependencies.")

        openTask(named: "Waiting step")
        let dependencies = element("task-header-dependencies")
        XCTAssertTrue(dependencies.waitToExist(timeout: 10))
        XCTAssertFalse(dependencyLink(first).exists)
        XCTAssertTrue(dependencies.wait(for: \.label, toEqual: "Dependencies (0)", timeout: 10))
        attachAppWindowScreenshot(named: "Dependency count 0 empty")
        attachElementScreenshot(dependencies, named: "Counter 0 empty")
        dependencies.click()
        XCTAssertTrue(element("task-dependencies-empty").waitToExist(timeout: 5))
        attachScreenshot(named: "Empty dependencies popover")
        attachElementScreenshot(element("task-dependencies-popover"), named: "Empty dependencies")
        element("task-dependencies-add").click()
        let picker = element("task-dependencies-picker")
        XCTAssertTrue(picker.waitToExist(timeout: 5))
        let save = element("task-dependencies-save")
        XCTAssertFalse(save.isEnabled)
        let firstChoice = element("task-dependencies-choice-\(first.uppercased())")
        let secondChoice = element("task-dependencies-choice-\(second.uppercased())")
        XCTAssertTrue(firstChoice.waitToExist(timeout: 5))
        XCTAssertFalse(element("task-dependencies-choice-\(waiting.uppercased())").exists)
        firstChoice.click()
        secondChoice.click()
        attachScreenshot(named: "Add dependencies dialog with two tasks selected")
        attachElementScreenshot(picker, named: "Two tasks selected")
        save.click()
        XCTAssertTrue(waitForDisappearance(picker, timeout: 10))
        XCTAssertEqual(dependencyIDs(waiting), [first, second])

        _ = try dependencyCLI(["add", waiting, "--on", first], environment: environment)
        XCTAssertEqual(dependencyIDs(waiting), [first, second], "Adding a dependency the task has is skipped; the order stays.")
        let listed = try XCTUnwrap((try runCLI(["task", "list"])["result"] as? [String: Any])?["tasks"] as? [[String: Any]])
        XCTAssertEqual(listed.first { $0["id"] as? String == waiting }?["dependencyIDs"] as? [String], [first, second], "task list carries the dependencies too.")
        XCTAssertEqual(listed.first { $0["id"] as? String == first }?["dependencyIDs"] as? [String], [])
        XCTAssertEqual((try dependencyCLI(["list", first])["dependents"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [waiting], "A task lists the tasks that wait for it.")
        XCTAssertNil(try taskRecord(id: waiting)?["dependenciesMetAt"] as? String)

        // The popover lists the dependencies in order, with their current status.
        XCTAssertTrue(dependencies.waitToExist(timeout: 10), "The header shows the task's dependencies.")
        let status = element("task-header-status")
        XCTAssertTrue(status.exists)
        XCTAssertLessThan(abs(dependencies.frame.midY - status.frame.midY), 10, "The dependencies sit on the status's row.")
        XCTAssertGreaterThan(dependencies.frame.minX, status.frame.maxX, "The dependencies follow the status.")
        XCTAssertTrue(dependencies.wait(for: \.label, toEqual: "Dependencies (2)", timeout: 10))
        attachAppWindowScreenshot(named: "Dependency count 2 added")
        attachElementScreenshot(dependencies, named: "Counter 2 added")
        dependencies.click()
        let firstLink = dependencyLink(first)
        let secondLink = dependencyLink(second)
        XCTAssertTrue(firstLink.waitToExist(timeout: 5) && secondLink.exists, "Each dependency has its link.")
        XCTAssertEqual(firstLink.label, "First step")
        XCTAssertEqual(firstLink.value as? String, "Backlog", "A link carries its task's status.")
        XCTAssertLessThan(firstLink.frame.midY, secondLink.frame.midY, "Links follow the order the dependencies were added.")
        attachElementScreenshot(element("task-dependencies-popover"), named: "Dependency links in Backlog")
        attachScreenshot(named: "Dependencies popover with two tasks")
        let populatedAdd = element("task-dependencies-add")
        XCTAssertGreaterThan(populatedAdd.frame.midY, secondLink.frame.midY)
        populatedAdd.click()
        XCTAssertTrue(element("task-dependencies-no-choices").waitToExist(timeout: 5))
        element("task-dependencies-picker-close").click()
        XCTAssertTrue(waitForDisappearance(picker, timeout: 5))
        XCTAssertEqual(dependencyIDs(waiting), [first, second])
        dependencies.click()
        XCTAssertTrue(firstLink.waitToExist(timeout: 5))

        try seedTaskStatus("Review", taskIDs: [first, second])
        XCTAssertEqual((try runCLI(["task", "move", first, "Done"], extraEnvironment: environment)["result"] as? [String: Any])?["status"] as? String, "Done")
        XCTAssertTrue(waitUntil({ firstLink.value as? String == "Done" }, timeout: 10), "A link follows its task to Done.")
        XCTAssertTrue(waitUntil({ secondLink.value as? String == "Review" }, timeout: 10))
        let state = try dependencyCLI(["list", waiting])
        XCTAssertEqual((state["dependencies"] as? [[String: Any]])?.compactMap { $0["status"] as? String }, ["Done", "Review"])
        XCTAssertEqual(state["waiting"] as? Bool, true, "One unfinished dependency keeps the task waiting.")
        XCTAssertEqual(try taskRecord(id: waiting)?["status"] as? String, "Backlog")
        XCTAssertEqual(claudeFixturePrompts(), [], "No turn starts while a dependency is unfinished.")
        attachElementScreenshot(element("task-dependencies-popover"), named: "Dependency links colored Done and Review")

        // Dragging the last dependency to Done in the window starts the waiting task.
        app.typeKey(.escape, modifierFlags: [])
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 5))
        moveTaskToDone(taskID: second)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: waiting)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60), "The waiting task starts and follows the ordinary lifecycle.")
        XCTAssertTrue(claudeFixturePrompts().contains(Self.dependentTaskPrompt), "The task starts with its saved description.")
        let finished = try XCTUnwrap(taskRecord(id: waiting))
        XCTAssertNotNil(finished["dependenciesMetAt"] as? String, "The task records when its dependencies were met.")
        XCTAssertEqual(finished["dependencyIDs"] as? [String], [first, second], "A started task keeps its dependencies listed.")
        XCTAssertEqual(try dependencyCLI(["start-ready"], environment: environment)["startedTaskIDs"] as? [String], [], "A task starts after its dependencies once.")
        XCTAssertEqual(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count, 1)

        openTask(named: "Waiting step")
        XCTAssertTrue(dependencies.waitToExist(timeout: 10))
        XCTAssertTrue(dependencies.wait(for: \.label, toEqual: "Dependencies (2)", timeout: 10))
        attachAppWindowScreenshot(named: "Dependency count 2 done")
        attachElementScreenshot(dependencies, named: "Counter 2 done")
        dependencies.click()
        XCTAssertTrue(waitUntil({ firstLink.value as? String == "Done" && secondLink.value as? String == "Done" }, timeout: 10), "Both links show Done.")
        attachElementScreenshot(element("task-dependencies-popover"), named: "Dependency links after both tasks are Done")
        attachScreenshot(named: "Started task header with its Done dependencies")
        firstLink.click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: self.element("task-view-title")) == "First step" }, timeout: 10), "A link opens its task.")
        XCTAssertTrue(waitForDisappearance(element("task-dependencies-popover"), timeout: 5))
        attachScreenshot(named: "Dependency link opened its task")

        // The agents can reach the API: their help lists it and the started turn's instructions name it.
        for audience in ["task", "chat"] {
            let process = Process()
            process.executableURL = cliURL
            process.arguments = ["help", "--for", audience]
            var helpEnvironment = ProcessInfo.processInfo.environment
            helpEnvironment["PLAYHOUSE_DATA_DIRECTORY"] = dataDirectory.path
            helpEnvironment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] = serviceName
            process.environment = helpEnvironment
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let help = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            for line in ["playhouse task dependency add <task-id> --on <task-id> [--on <task-id>...]",
                         "playhouse task dependency remove <task-id> --on <task-id> [--on <task-id>...]",
                         "playhouse task dependency list <task-id>"] {
                XCTAssertTrue(help.contains(line), "The \(audience) agent's help lists \(line).")
            }
            XCTAssertFalse(help.contains("dependency start-ready"), "start-ready is internal.")
        }
        let history = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(claudeFixtureExecutable) + ".history"))) as? [String: Any])
        let startedTurn = try XCTUnwrap((history["turns"] as? [[String: Any]])?.first { $0["userText"] as? String == Self.dependentTaskPrompt })
        let turnArguments = try XCTUnwrap(startedTurn["arguments"] as? [String])
        let instructions = turnArguments[try XCTUnwrap(turnArguments.firstIndex(of: "--append-system-prompt")) + 1]
        XCTAssertTrue(instructions.contains("task dependency"), "The task agent's instructions tell it tasks can be sequenced.")

        let late = try createClaudeTask("Late step")
        openTask(named: "Late step")
        dependencies.click()
        element("task-dependencies-add").click()
        XCTAssertTrue(firstChoice.waitToExist(timeout: 5))
        let search = element("task-dependencies-search")
        search.click()
        search.typeText("First")
        XCTAssertTrue(waitForDisappearance(secondChoice, timeout: 5))
        firstChoice.click()
        save.click()
        XCTAssertTrue(waitForDisappearance(picker, timeout: 10))
        XCTAssertEqual(dependencyIDs(late), [first])
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: late)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60))
    }

    // case-contract: test_task_dependencies_start_after_all_pull_requests_merge | A task waits in Backlog while any linked pull request on its prerequisite remains unmerged, even after another pull request has merged. Refreshing the final merge starts the dependent exactly once with its saved description and persists its dependency claim while the prerequisite stays in Review. The board refresh shows the green checkmark on the prerequisite and the dependent leaves Backlog without clicking the checkmark. A closed unmerged pull request still prevents readiness and the checkmark, even if the prerequisite is moved to Done.
    func test_task_dependencies_start_after_all_pull_requests_merge() throws {
        let gh = try makeGitHubStateFixture(expectedNumbers: [])
        let claude = try installClaudeFixture(named: "claude-fixture-ui-merge-dependency")
        var environment = gh.merging(claude) { $1 }.merging(Self.prCheckCooldownEnvironment) { $1 }
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(gh["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let heads = "head.first=731\nhead.second=732\nhead.abandoned=733\n733.closed=true\n"
        try heads.write(to: stateURL, atomically: true, encoding: .utf8)
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let prerequisite = try createClaudeTask("Merge prerequisite")
        let dependent = try createClaudeTask("After merge")
        _ = try runCLI(["task", "pr", "link", prerequisite, "--url", "https://github.com/playhouse-test/linked/pull/731"],
                       extraEnvironment: environment)
        _ = try runCLI(["task", "repository", "add-worktree", prerequisite, "--repo", fixture.primary.path, "--branch", "second"],
                       extraEnvironment: environment)
        let linked = try runCLI(["task", "pr", "link", prerequisite, "--repo", fixture.primary.path,
                                 "--url", "https://github.com/playhouse-test/fixture/pull/732"], extraEnvironment: environment)
        let worktrees = (linked["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]]
        XCTAssertEqual(worktrees?.first?["pullRequestNumber"] as? Int, 732)
        _ = try dependencyCLI(["add", dependent, "--on", prerequisite], environment: environment)
        try seedTaskStatus("Review", taskIDs: [prerequisite])

        let checkmark = element("task-complete-merged-pr-\(prerequisite)")
        let dependentCard = element("column-backlog").buttons["task-card-\(dependent.uppercased())"]
        XCTAssertTrue(dependentCard.waitToExist(timeout: 10))
        func refresh(_ first: String, _ second: String) throws {
            try (heads + "731=\(first)\n732=\(second)\n").write(to: stateURL, atomically: true, encoding: .utf8)
            activateOtherAppThenReturn()
        }

        try refresh("merged", "unmerged")
        let merged = app.links["task-pr-link-\(prerequisite)-731"]
        XCTAssertTrue(waitUntil({ merged.value as? String == "merged" }, timeout: 15))
        XCTAssertFalse(checkmark.exists)
        XCTAssertEqual(try taskRecord(id: dependent)?["status"] as? String, "Backlog")
        XCTAssertEqual(claudeFixturePrompts(), [])
        attachScreenshot(named: "Dependent waits while a pull request remains open")

        try refresh("merged", "merged")
        XCTAssertTrue(checkmark.waitToExist(timeout: 20))
        XCTAssertTrue(waitUntil({
            (try? self.taskRecord(id: dependent)?["status"] as? String).map(Self.settledAfterTurn.contains) == true
        }, timeout: 60))
        XCTAssertTrue(waitUntil({ !dependentCard.exists }, timeout: 10))
        XCTAssertEqual(try taskRecord(id: prerequisite)?["status"] as? String, "Review")
        XCTAssertNotNil(try taskRecord(id: dependent)?["dependenciesMetAt"] as? String)
        attachScreenshot(named: "Green checkmark with the dependent out of Backlog")
        attachElementScreenshot(element("task-card-\(prerequisite)"), named: "Prerequisite card with all pull requests merged")
        _ = try runCLI(["task", "pr", "status", prerequisite], extraEnvironment: environment)
        XCTAssertEqual(claudeFixturePrompts(), [Self.dependentTaskPrompt])

        let abandoned = try createClaudeTask("Abandoned prerequisite")
        let stillWaiting = try createClaudeTask("Wait for abandoned prerequisite")
        for number in [731, 733] {
            _ = try runCLI(["task", "pr", "link", abandoned, "--url", "https://github.com/playhouse-test/linked/pull/\(number)"],
                           extraEnvironment: environment)
        }
        _ = try dependencyCLI(["add", stillWaiting, "--on", abandoned], environment: environment)
        try seedTaskStatus("Review", taskIDs: [abandoned])
        let closed = app.links["task-pr-link-\(abandoned)-733"]
        XCTAssertTrue(waitUntil({ closed.value as? String == "closed" }, timeout: 15))
        // The board shows the prerequisite where it was moved, with both of its links.
        assertTaskVisible("Abandoned prerequisite", inColumn: "Review")
        XCTAssertTrue(app.links["task-pr-link-\(abandoned)-731"].exists)
        XCTAssertFalse(element("task-complete-merged-pr-\(abandoned)").exists)
        XCTAssertEqual(try dependencyCLI(["list", stillWaiting])["waiting"] as? Bool, true)
        attachScreenshot(named: "Closed unmerged pull request keeps the dependent waiting")
        _ = try runCLI(["task", "move", abandoned, "Done", "--allow-unmerged"], extraEnvironment: environment)
        XCTAssertEqual(try taskRecord(id: abandoned)?["status"] as? String, "Done")
        XCTAssertEqual(try taskRecord(id: stillWaiting)?["status"] as? String, "Backlog")
        XCTAssertEqual(claudeFixturePrompts(), [Self.dependentTaskPrompt])
    }

    // case-contract: test_task_dependencies_reject_cycles_and_can_be_removed | A task can't depend on itself or on a task that depends on it, directly or only through other tasks (a chain C→B→A rejects A depending on C); an unknown task is not_found, and dependency add or remove without --on is rejected; each leaves the dependencies as they were. task dependency remove stops a task waiting for the named tasks, keeping the rest in order, and rejects a task it doesn't wait for; the Dependencies popover drops the removed link and shows an empty state when there are no dependencies. The add dialog reports a cycle and leaves the saved list empty. Removing the last unfinished dependency starts the task when the rest are Done. Deleting a task's last unfinished dependency starts it when the rest are Done. Deleting a task takes it off every task that depended on it. A task whose dependencies are all Done but that has no description is left Blocked saying so, and no turn starts.
    func test_task_dependencies_reject_cycles_and_can_be_removed() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-dependency-removal")
        launchApp(defaultParent: fixture.parent.path)
        let base = try createClaudeTask("Base step")
        let middle = try createClaudeTask("Middle step")
        let top = try createClaudeTask("Top step")
        _ = try dependencyCLI(["add", middle, "--on", base])
        _ = try dependencyCLI(["add", top, "--on", middle, "--on", base])

        assertCLIError(try runCLI(["task", "dependency", "add", base, "--on", base], expectedStatus: 2), code: "invalid_argument")
        let cycle = try runCLI(["task", "dependency", "add", base, "--on", top], expectedStatus: 2)
        assertCLIError(cycle, code: "invalid_argument")
        XCTAssertTrue(((cycle["error"] as? [String: Any])?["message"] as? String)?.contains(top) == true, "A cycle names the task that already depends on it.")
        // A cycle only a path through other tasks reveals: C waits for B, B for A.
        let chainA = try createClaudeTask("Chain A")
        let chainB = try createClaudeTask("Chain B")
        let chainC = try createClaudeTask("Chain C")
        _ = try dependencyCLI(["add", chainB, "--on", chainA])
        _ = try dependencyCLI(["add", chainC, "--on", chainB])
        assertCLIError(try runCLI(["task", "dependency", "add", chainA, "--on", chainC], expectedStatus: 2), code: "invalid_argument")
        XCTAssertEqual(dependencyIDs(chainA), [], "An indirect cycle is rejected without changing anything.")
        assertCLIError(try runCLI(["task", "dependency", "add", base, "--on", UUID().uuidString], expectedStatus: 3), code: "not_found")
        assertCLIError(try runCLI(["task", "dependency", "add", UUID().uuidString, "--on", base], expectedStatus: 3), code: "not_found")
        assertCLIError(try runCLI(["task", "dependency", "add", base], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["task", "dependency", "remove", top], expectedStatus: 2), code: "invalid_argument")
        assertCLIError(try runCLI(["task", "dependency", "remove", middle, "--on", top], expectedStatus: 2), code: "invalid_argument")
        XCTAssertEqual(dependencyIDs(base), [], "Rejected changes add nothing.")
        XCTAssertEqual(dependencyIDs(middle), [base])
        XCTAssertEqual(dependencyIDs(top), [middle, base])

        openTask(named: "Base step")
        XCTAssertTrue(element("task-header-status").waitToExist(timeout: 10))
        element("task-header-dependencies").click()
        XCTAssertTrue(element("task-dependencies-empty").waitToExist(timeout: 5))
        element("task-dependencies-add").click()
        let topChoice = element("task-dependencies-choice-\(top.uppercased())")
        XCTAssertTrue(topChoice.waitToExist(timeout: 5))
        topChoice.click()
        element("task-dependencies-save").click()
        let error = element("task-dependencies-error")
        XCTAssertTrue(error.waitToExist(timeout: 10))
        XCTAssertTrue(accessibleLabelOrValue(of: error).contains("already depends on"))
        XCTAssertEqual(dependencyIDs(base), [])
        attachScreenshot(named: "Add dependencies dialog after rejecting a cycle")
        attachElementScreenshot(element("task-dependencies-picker"), named: "Dependency cycle error")
        element("task-dependencies-picker-close").click()
        XCTAssertTrue(waitForDisappearance(element("task-dependencies-picker"), timeout: 5))
        openTask(named: "Top step")
        let dependencies = element("task-header-dependencies")
        XCTAssertTrue(dependencies.waitToExist(timeout: 10))
        dependencies.click()
        XCTAssertTrue(dependencyLink(middle).waitToExist(timeout: 5) && dependencyLink(base).exists)
        attachElementScreenshot(element("task-dependencies-popover"), named: "Top step depends on Middle and Base")

        let removed = try dependencyCLI(["remove", top, "--on", middle])
        XCTAssertEqual((removed["dependencies"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [base], "Removing one dependency keeps the rest.")
        XCTAssertTrue(waitForDisappearance(dependencyLink(middle), timeout: 10), "The header drops the removed dependency's link.")
        XCTAssertTrue(dependencyLink(base).exists)
        XCTAssertEqual((try dependencyCLI(["list", middle])["dependents"] as? [[String: Any]])?.count, 0, "The removed dependency no longer lists the task.")
        attachElementScreenshot(element("task-dependencies-popover"), named: "Header after removing the Middle dependency")

        // Deleting a dependency takes it off its dependents.
        _ = try dependencyCLI(["add", top, "--on", middle])
        let doomed = try createClaudeTask("Doomed step")
        _ = try dependencyCLI(["add", top, "--on", doomed])
        XCTAssertTrue(dependencyLink(doomed).waitToExist(timeout: 10))
        _ = try runCLI(["task", "delete", doomed])
        XCTAssertEqual(dependencyIDs(top), [base, middle], "A deleted task leaves the tasks that depended on it.")
        XCTAssertTrue(waitForDisappearance(dependencyLink(doomed), timeout: 10), "The deleted task's link leaves the header.")

        // Removing the last unfinished dependency starts the task once the rest are Done.
        try seedTaskStatus("Review", taskIDs: [base])
        _ = try runCLI(["task", "move", base, "Done"], extraEnvironment: environment)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: middle)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60), "Middle waited only for Base, so Base's Done started it.")
        XCTAssertNotNil(try taskRecord(id: middle)?["dependenciesMetAt"] as? String)
        XCTAssertEqual(try taskRecord(id: top)?["status"] as? String, "Backlog", "Top still waits for Middle, which isn't Done.")
        XCTAssertNil(try taskRecord(id: top)?["dependenciesMetAt"] as? String)
        XCTAssertEqual(try dependencyCLI(["remove", top, "--on", middle], environment: environment)["startedTaskIDs"] as? [String], [top], "Removing the last unfinished dependency starts the task.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: top)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60))
        XCTAssertTrue(waitUntil({ !self.dependencyLink(middle).exists && self.dependencyLink(base).value as? String == "Done" }, timeout: 10))
        attachElementScreenshot(element("task-dependencies-popover"), named: "Top step started once its remaining dependency was Done")

        // Deleting a task's last unfinished dependency starts it once the rest are Done.
        let released = try createClaudeTask("Released step")
        let dropped = try createClaudeTask("Dropped step")
        _ = try dependencyCLI(["add", released, "--on", base, "--on", dropped], environment: environment)
        XCTAssertEqual(try taskRecord(id: released)?["status"] as? String, "Backlog", "Dropped step isn't Done yet.")
        let promptsBeforeDelete = claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count
        _ = try runCLI(["task", "delete", dropped], extraEnvironment: environment)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: released)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60), "Deleting the last unfinished dependency starts the task.")
        XCTAssertEqual(dependencyIDs(released), [base], "The deleted task leaves the dependent's list.")
        XCTAssertEqual(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count, promptsBeforeDelete + 1)

        // A task with no description has nothing to start with.
        let blank = try createClaudeTask("Blank step")
        _ = try runCLI(["task", "prompt", blank, "--text", ""])
        let promptsBefore = claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count
        _ = try dependencyCLI(["add", blank, "--on", base], environment: environment)
        let blocked = try XCTUnwrap(taskRecord(id: blank))
        XCTAssertEqual(blocked["status"] as? String, "Blocked", "A task with no description can't start by itself.")
        XCTAssertTrue((blocked["statusMessage"] as? String)?.contains("no description") == true)
        XCTAssertEqual(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count, promptsBefore, "No turn starts for it.")
        app.typeKey(.escape, modifierFlags: [])
        openTask(named: "Blank step")
        let message = element("task-status-message")
        XCTAssertTrue(waitUntil({ message.exists && self.accessibleLabelOrValue(of: message).contains("no description") }, timeout: 15), "The header says why the task is Blocked.")
        attachElementScreenshot(message, named: "Blocked status message naming the missing description")
        attachScreenshot(named: "Task with no description left Blocked after its dependencies")
    }

    // MARK: Starting a Backlog task from its card

    // The card's Send button and `task start` both reach TaskScheduler.startFromBacklog, which
    // sends through the shared ConversationManager.send as a dependency start does, so one
    // representative provider (Claude) covers it.
    /// Moves the pointer across a card, as a person would: the card's hover is told by pointer movement inside it.
    private func hoverBoardCard(_ card: XCUIElement) {
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).hover()
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45)).hover()
    }

    // case-contract: test_task_start_sends_backlog_task_with_its_description | task start <task-id> starts a Backlog task at once with its saved description: it answers with the task In Progress, its description as the submitted prompt and no unsent draft, the turn runs with the task's provider and the task follows the ordinary lifecycle, keeping its description. Starting it again is refused as invalid_transition and sends nothing; a Backlog task with no description is refused as invalid_argument and stays in Backlog with no turn; an unknown task is not_found. In the window every Backlog card whose task hasn't started shows a Send arrow on its time row only while the pointer is over the card, anywhere on it (its padding and the arrow included), hiding it when the pointer moves away; the arrow's place in the row is kept while it is hidden, so showing it moves neither the card nor its time row, and clicking the middle of the card (its title) still opens the task without starting it. Clicking it on a card with no description raises the Couldn't start task alert saying the task has no description, and the task stays in Backlog with no turn; clicking it on a card with a description, also near its edge, anywhere in its target of at least 24 points each way around the 10-point arrow, starts the task without opening it: the card leaves Backlog with no Send arrow and the turn sends the description once. A start whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, which its card shows, and its description back as the unsent draft. The task and chat agents' help lists task start.
    func test_task_start_sends_backlog_task_with_its_description() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-backlog-start")
        launchApp(defaultParent: fixture.parent.path)
        let ready = try createClaudeTask("Ready step")
        let blank = try createClaudeTask("Blank step")
        _ = try runCLI(["task", "prompt", blank, "--text", ""])

        // Every unstarted Backlog card shows the Send arrow on its time row.
        let readyCard = element("task-card-\(ready.uppercased())")
        let blankCard = element("task-card-\(blank.uppercased())")
        let send = element("task-start-button-\(ready.uppercased())")
        XCTAssertTrue(element("column-backlog").waitToExist(timeout: 10))
        XCTAssertTrue(readyCard.waitToExist(timeout: 10) && blankCard.waitToExist(timeout: 10))
        XCTAssertTrue(element("column-backlog").buttons["task-card-\(ready.uppercased())"].waitToExist(timeout: 10), "Both tasks wait in Backlog.")
        let away = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        away.hover()
        XCTAssertTrue(waitUntil({ !send.exists }, timeout: 5), "Send stays hidden until the pointer is over the card.")

        // Clicking the middle of the card, its title, opens the task: nothing over the card's
        // open button takes the click.
        let title = element("task-title-\(ready.uppercased())")
        XCTAssertTrue(title.waitToExist(timeout: 5))
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(element("back-to-board-button").waitToExist(timeout: 10), "Clicking the card's title opens the task.")
        XCTAssertEqual(try taskRecord(id: ready)?["status"] as? String, "Backlog", "Opening the task doesn't start it.")
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
        XCTAssertTrue(readyCard.waitToExist(timeout: 10))
        away.hover()
        XCTAssertTrue(waitUntil({ !send.exists }, timeout: 5))

        // The pointer anywhere on the card, its padding included, shows Send, and Send keeps its
        // place in the row reserved, so the card doesn't move.
        let createdTime = element("task-created-time-\(ready.uppercased())")
        XCTAssertTrue(createdTime.exists)
        let cardFrameBefore = readyCard.frame
        let timeFrameBefore = createdTime.frame
        readyCard.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).hover()
        XCTAssertTrue(send.waitToExist(timeout: 10), "The pointer in the card's padding shows Send.")
        XCTAssertEqual(send.label, "Send")
        XCTAssertEqual(readyCard.frame, cardFrameBefore, "Showing Send doesn't resize the card.")
        XCTAssertEqual(createdTime.frame, timeFrameBefore, "Showing Send doesn't move the time row.")
        XCTAssertLessThan(abs(send.frame.midY - createdTime.frame.midY), 12, "Send sits on the card's time row.")
        XCTAssertGreaterThan(send.frame.minX, createdTime.frame.maxX, "Send follows the time, on the right.")
        XCTAssertGreaterThanOrEqual(send.frame.width, 24, "Send's target is wider than its 10-point arrow: \(send.frame).")
        XCTAssertGreaterThanOrEqual(send.frame.height, 24, "Send's target is taller than its 10-point arrow: \(send.frame).")
        for point in [CGVector(dx: 0.3, dy: 0.3), CGVector(dx: 0.5, dy: 0.5), CGVector(dx: 0.9, dy: 0.15), CGVector(dx: 0.5, dy: 0.95)] {
            readyCard.coordinate(withNormalizedOffset: point).hover()
            XCTAssertFalse(waitUntil({ !send.exists }, timeout: 0.5), "Send stays while the pointer moves over the card (\(point)).")
        }
        hoverBoardCard(readyCard)
        attachElementScreenshot(readyCard, named: "Hovered Backlog card with its Send arrow")
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        XCTAssertFalse(waitUntil({ !send.exists }, timeout: 0.5), "Send stays while the pointer is over it.")
        attachElementScreenshot(readyCard, named: "Pointer over the Send arrow")
        let blankSend = element("task-start-button-\(blank.uppercased())")
        hoverBoardCard(blankCard)
        XCTAssertTrue(blankSend.waitToExist(timeout: 10), "A card with no description shows Send too while hovered.")
        XCTAssertTrue(waitUntil({ !send.exists }, timeout: 5), "Moving the pointer to another card hides the first card's Send.")
        attachElementScreenshot(blankCard, named: "Hovered Backlog card with no description, also with its Send arrow")
        attachScreenshot(named: "Board with sendable Backlog tasks")

        // Send on a task with no description says so and starts nothing.
        let promptsBeforeBlank = claudeFixturePrompts()
        blankSend.click()
        let alert = app.sheets.matching(NSPredicate(format: "label == %@", "alert")).firstMatch
        XCTAssertTrue(alert.waitToExist(timeout: 15), "Send on a task with no description raises the board's alert.")
        XCTAssertTrue(alert.staticTexts["Couldn't start task"].exists)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "no description")).firstMatch.exists,
                      "The alert says the task has no description.")
        attachScreenshot(named: "Send on a task with no description raises the alert")
        alert.buttons["OK"].click()
        XCTAssertTrue(waitForDisappearance(alert))
        XCTAssertEqual(try taskRecord(id: blank)?["status"] as? String, "Backlog", "The task stays in Backlog.")
        XCTAssertEqual(claudeFixturePrompts(), promptsBeforeBlank, "No turn starts for it.")
        hoverBoardCard(blankCard)
        XCTAssertTrue(blankSend.waitToExist(timeout: 5), "Its card keeps the Send arrow.")

        // Send starts the task without opening it, with its saved description, once.
        // A click near the arrow's edge, inside its padded target, still presses Send.
        hoverBoardCard(readyCard)
        XCTAssertTrue(send.waitToExist(timeout: 5))
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 9, dy: -6)).click()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: ready)?["status"] as? String) != "Backlog" }, timeout: 15), "Send moves the task out of Backlog.")
        XCTAssertTrue(element("board-title").exists, "Send doesn't open the task.")
        XCTAssertTrue(waitUntil({ !self.element("column-backlog").buttons["task-card-\(ready.uppercased())"].exists }, timeout: 10), "The card leaves Backlog.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: ready)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60), "The started task follows the ordinary lifecycle.")
        XCTAssertEqual(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count, 1, "The turn sends the saved description once.")
        let finished = try XCTUnwrap(taskRecord(id: ready))
        XCTAssertEqual(finished["conversationProvider"] as? String, "claude")
        XCTAssertEqual(finished["savedPrompt"] as? String, Self.dependentTaskPrompt, "The task keeps its description.")
        XCTAssertTrue(readyCard.waitToExist(timeout: 10))
        hoverBoardCard(readyCard)
        XCTAssertFalse(send.waitToExist(timeout: 2), "A started task's card shows no Send.")
        attachElementScreenshot(readyCard, named: "Started card without its Send button")
        attachScreenshot(named: "Board after Send started the task")

        // The CLI refuses a second start, a task with no description and an unknown task.
        assertCLIError(try runCLI(["task", "start", ready], expectedStatus: 1, extraEnvironment: environment), code: "invalid_transition")
        XCTAssertEqual(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count, 1, "A started task isn't sent twice.")
        let promptsBefore = claudeFixturePrompts()
        let empty = try runCLI(["task", "start", blank], expectedStatus: 2, extraEnvironment: environment)
        assertCLIError(empty, code: "invalid_argument")
        XCTAssertTrue(((empty["error"] as? [String: Any])?["message"] as? String)?.contains("no description") == true)
        XCTAssertEqual(try taskRecord(id: blank)?["status"] as? String, "Backlog", "A task with no description stays in Backlog.")
        XCTAssertEqual(claudeFixturePrompts(), promptsBefore, "No turn starts for it.")
        assertCLIError(try runCLI(["task", "start", UUID().uuidString], expectedStatus: 3), code: "not_found")

        // A start whose turn can't begin leaves the task Blocked, its card saying why, with its
        // description back as the draft.
        let failing = try createClaudeTask("Missing provider step")
        let failingCard = element("task-card-\(failing.uppercased())")
        XCTAssertTrue(failingCard.waitToExist(timeout: 10))
        hoverBoardCard(failingCard)
        XCTAssertTrue(element("task-start-button-\(failing.uppercased())").waitToExist(timeout: 10))
        let claimed = try runCLI(["task", "start", failing], extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"])
        XCTAssertEqual((claimed["result"] as? [String: Any])?["status"] as? String, "In Progress", "task start failed: \(claimed)")
        // The send's own failure handling can show Blocked first; the start's message follows it.
        XCTAssertTrue(waitUntil({
            let record = try? self.taskRecord(id: failing)
            return record?["status"] as? String == "Blocked" && (record?["statusMessage"] as? String)?.hasPrefix("It couldn't start") == true
        }, timeout: 30), "A start whose turn can't begin leaves the task Blocked saying so.")
        let failed = try XCTUnwrap(taskRecord(id: failing))
        XCTAssertTrue((failed["statusMessage"] as? String)?.contains("Claude Code wasn't found") == true, "The message names why it couldn't start.")
        XCTAssertEqual(failed["savedPrompt"] as? String, Self.dependentTaskPrompt)
        XCTAssertEqual(failed["hasUnsentDraft"] as? Bool, true, "The description waits as the draft for a retry.")
        XCTAssertNil(failed["pendingSubmittedPrompt"] as? String)
        let failureMessage = element("task-status-message-\(failing.uppercased())")
        XCTAssertTrue(waitUntil({ failureMessage.exists && self.accessibleLabelOrValue(of: failureMessage).hasPrefix("It couldn't start") }, timeout: 15), "The card shows why it couldn't start.")
        hoverBoardCard(failingCard)
        XCTAssertFalse(element("task-start-button-\(failing.uppercased())").waitToExist(timeout: 2), "A Blocked card shows no Send.")
        attachElementScreenshot(failingCard, named: "Blocked card saying it couldn't start")

        // The task and chat agents' help lists it.
        for audience in ["task", "chat"] {
            let process = Process()
            process.executableURL = cliURL
            process.arguments = ["help", "--for", audience]
            var helpEnvironment = ProcessInfo.processInfo.environment
            helpEnvironment["PLAYHOUSE_DATA_DIRECTORY"] = dataDirectory.path
            helpEnvironment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] = serviceName
            process.environment = helpEnvironment
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let help = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            XCTAssertTrue(help.contains("playhouse task start <task-id>"), "The \(audience) agent's help lists task start.")
        }
    }

    // Only Codex starts turns of its own: a Claude goal continues inside the turn Playhouse
    // sent, so this case covers the Codex path alone (see ConversationSelfStartedTurns.swift).
    // The window is open on the task throughout; the CLI case covers the same with no window.
    // case-contract: test_codex_self_started_goal_turn_runs_as_the_tasks_turn | When a Codex turn reports waiting-response and ends and Codex at once starts the thread's next turn on its own (a Goal's work turn, which no send asked for), the earlier turn's outcome is superseded: the send returns with the task still In Progress and no status message, and no private outcome nudge is sent. While that turn runs the task stays In Progress across fresh CLI reads, a progress report is accepted and shows on the task (and on its board card, which shows the agent running), and the turn's commentary is in the conversation history. When it ends, the task follows the outcome reported during it (completed moves it to Review, which persists across fresh reads). A Codex-started turn that ends with no outcome as Codex starts the next one gets no recovery prompt, and the newer turn's outcome settles the task (blocked, with its reason); a Codex-started turn that ends with no outcome and no newer turn gets the one private recovery prompt a sent turn gets, whose waiting-response report leaves the task in Waiting Response. Stop during such a turn interrupts it and leaves the task in Waiting Response with no status message, the Stop control goes away, and a progress report afterwards is rejected because the task is no longer In Progress. A Done task stays Done while Codex runs a turn of its own on its thread, with no recovery prompt. All of it works from the CLI alone, with no window open.
    func test_codex_self_started_goal_turn_runs_as_the_tasks_turn() throws {
        let executable = WorkspaceFixture.root.appendingPathComponent("codex-fixture-unique-turns-goal-continuation")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))
        codexFixtureExecutable = executable.path
        let turnsLog = URL(fileURLWithPath: executable.path + ".goal-continuation-turns")
        let finish = URL(fileURLWithPath: executable.path + ".goal-continuation-finish")
        let startsLog = URL(fileURLWithPath: executable.path + ".turn-starts")
        for marker in [turnsLog, finish, startsLog] { try? FileManager.default.removeItem(at: marker) }
        func continuationCount() -> Int {
            ((try? String(contentsOf: turnsLog, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).count
        }
        func nudgeCount() -> Int {
            ((try? String(contentsOf: startsLog, encoding: .utf8)) ?? "").lowercased()
                .components(separatedBy: "playhouse internal outcome nudge:").count - 1
        }
        launchApp(defaultParent: fixture.parent.path)
        let title = "Find the Contrail app source"
        let taskID = try openTaskAndSend(title: title, provider: "codex", message: "Find the Contrail app source.")
        func status() -> String? { (try? taskRecord(id: taskID))?["status"] as? String }
        // The message rows carry their text as their label; matching them by identifier keeps the
        // query off every other element in the window.
        func assistantMessages(_ text: String) -> XCUIElementQuery {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "assistant-message-", text
            ))
        }

        // The sent turn reports waiting-response and ends; Codex starts its next turn at once.
        XCTAssertTrue(waitUntil({ continuationCount() == 1 }, timeout: 30), "Codex should start one turn of its own after the sent turn.")
        XCTAssertTrue(assistantMessages("Continuing toward the goal on my own.").firstMatch.waitToExist(timeout: 15),
                      "The Codex-started turn's commentary should show in the open conversation.")
        XCTAssertTrue(assistantMessages("Waiting for your review of the first step.").firstMatch.exists)
        let watchUntil = Date().addingTimeInterval(2)
        while Date() < watchUntil {
            XCTAssertEqual(status(), "In Progress", "The sent turn's waiting-response outcome must not win over the turn Codex started after it.")
        }
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String)
        XCTAssertTrue(element("pause-response-button").waitToExist(timeout: 10), "Stop shows while Codex runs its own turn.")
        let progress = try XCTUnwrap(try runCLI([
            "task", "progress", "publish", taskID, "--type", "testing", "--detail", "Goal turn checks the build",
        ])["result"] as? [String: Any])
        XCTAssertEqual(progress["progressLabel"] as? String, "Testing")
        assertTaskVisible(title, inColumn: "In Progress")
        let report = element("task-progress-report-\(taskID.uppercased())")
        XCTAssertTrue(waitUntil({
            report.exists && report.label.contains("Testing") && report.label.contains("Goal turn checks the build")
        }, timeout: 10), "The card shows the agent running with the Codex-started turn's progress.")
        attachScreenshot(named: "goal-turn-board-in-progress")
        attachScreenshot(named: "goal-turn-card-progress", around: [app.buttons[title].firstMatch, report])
        XCTAssertEqual(status(), "In Progress", "A fresh read keeps the task In Progress while Codex works.")

        // The turn ends with the outcome it reported.
        try "completed".write(to: finish, atomically: true, encoding: .utf8)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        XCTAssertTrue(waitUntil({ status() == "Review" }, timeout: 30), "The Codex-started turn's completed outcome moves the task to Review.")
        assertTaskVisible(title, inColumn: "Review")
        XCTAssertEqual(status(), "Review", "The Review status persists across fresh reads.")
        XCTAssertEqual(nudgeCount(), 0, "A superseded turn and a turn that reported its outcome get no recovery prompt.")

        // A Codex-started turn that ends with no outcome as Codex starts the next one is superseded
        // by it: no recovery prompt, and the newer turn's outcome settles the task.
        let start = URL(fileURLWithPath: executable.path + ".goal-continuation-start")
        openTask(named: title)
        sendFromComposer("Continue with the lexer.")
        XCTAssertTrue(waitUntil({ continuationCount() == 2 }, timeout: 30))
        // One trigger ends the turn and starts the next, so the window's own Goal reads can't split them.
        try "\nstart-next".write(to: finish, atomically: true, encoding: .utf8)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        XCTAssertTrue(waitUntil({ continuationCount() == 3 }, timeout: 10), "Codex chained its next turn right after the last one ended.")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(status(), "In Progress", "The chained turn keeps the task In Progress.")
        XCTAssertEqual(nudgeCount(), 0, "A Codex-started turn superseded by the next one gets no recovery prompt.")
        try "blocked|Needs the staging credentials".write(to: finish, atomically: true, encoding: .utf8)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        XCTAssertTrue(waitUntil({ status() == "Blocked" }, timeout: 30), "The newer turn's blocked outcome settles the task.")
        XCTAssertEqual(try taskRecord(id: taskID)?["statusMessage"] as? String, "Needs the staging credentials")
        assertTaskVisible(title, inColumn: "Blocked")

        // A Codex-started turn that ends without an outcome gets the recovery prompt a sent turn gets.
        openTask(named: title)
        sendFromComposer("Continue with the parser.")
        XCTAssertTrue(waitUntil({ continuationCount() == 4 }, timeout: 30))
        XCTAssertTrue(waitUntil({ status() == "In Progress" }, timeout: 10))
        try "".write(to: finish, atomically: true, encoding: .utf8)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        XCTAssertTrue(waitUntil({ status() == "Waiting Response" }, timeout: 30), "The recovery prompt's waiting-response report settles the task.")
        XCTAssertEqual(nudgeCount(), 1, "The Codex-started turn that reported nothing gets exactly one recovery prompt.")

        // Stop interrupts the Codex-started turn and the task waits for the user.
        sendFromComposer("Now check the tests.")
        XCTAssertTrue(waitUntil({ continuationCount() == 5 }, timeout: 30))
        XCTAssertTrue(waitUntil({ status() == "In Progress" }, timeout: 10))
        let stop = element("pause-response-button")
        XCTAssertTrue(stop.waitToExist(timeout: 10), "Stop shows while Codex runs its own turn.")
        let runningTurnID = try XCTUnwrap(((try? String(contentsOf: turnsLog, encoding: .utf8)) ?? "")
            .split(whereSeparator: \.isNewline).last
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["turnId"] as? String)
        let runningCommentary = element("assistant-message-\(runningTurnID)-commentary")
        XCTAssertTrue(runningCommentary.waitToExist(timeout: 15), "The open conversation shows the running Codex-started turn's commentary.")
        attachScreenshot(named: "goal-turn-conversation-running")
        attachScreenshot(named: "goal-turn-stop-button", around: [stop, runningCommentary])
        stop.click()
        XCTAssertTrue(waitUntil({ !self.element("pause-response-button").exists }, timeout: 10),
                      "Stop goes away once the Codex-started turn is stopped.")
        XCTAssertTrue(waitUntil({ status() == "Waiting Response" }, timeout: 20), "Stop leaves the Codex-started turn's task waiting for the user.")
        XCTAssertNil(try taskRecord(id: taskID)?["statusMessage"] as? String, "A stopped turn leaves no failure message.")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(status(), "Waiting Response", "Nothing moves the stopped task back afterwards.")
        assertCLIError(try runCLI(["task", "progress", "publish", taskID, "--type", "testing"], expectedStatus: 1), code: "invalid_transition")
        assertTaskVisible(title, inColumn: "Waiting Response")
        attachScreenshot(named: "goal-turn-stopped-waiting-response")
        attachScreenshot(named: "goal-turn-stopped-card", around: [app.buttons[title].firstMatch])

        // An archived task stays Done while Codex runs a turn of its own on its thread.
        moveTaskToDone(title)
        try "".write(to: start, atomically: true, encoding: .utf8)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        XCTAssertEqual(continuationCount(), 6)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(status(), "Done", "A Codex-started turn doesn't reopen a Done task.")
        try "".write(to: finish, atomically: true, encoding: .utf8)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(status(), "Done")
        XCTAssertEqual(nudgeCount(), 1, "The Done task's Codex-started turn gets no recovery prompt.")
        try assertTaskArchived(title)
    }

    // The submitted prompt starts through the shared ConversationManager.send, as task start does,
    // so one representative provider (Claude) covers it.
    // case-contract: test_task_prompt_submitted_starts_its_turn | task prompt <task-id> --text <prompt> --status "In Progress" --submitted true starts the task's turn at once: it answers with the task In Progress and the prompt as its submitted prompt, and the turn sends that prompt once with the task's provider. A history read while the turn launches never takes it for a prompt a restart left behind. Prompts submitted this way to several tasks one after another each run their turn to its end (Review or Waiting Response) with a thread and no restart notice, and none is left In Progress. In the window, a task started this way while the app is open shows its prompt in the transcript and finishes its turn, and its board card leaves In Progress. A submission whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, and the prompt back as the unsent draft, not In Progress.
    func test_task_prompt_submitted_starts_its_turn() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-submitted-prompt")
        launchApp(defaultParent: fixture.parent.path)
        let restartNotice = "Playhouse restarted before"
        let taskIDs = try (1...3).map { try createClaudeTask("Submitted step \($0)") }
        XCTAssertTrue(element("column-backlog").waitToExist(timeout: 10))
        for (index, taskID) in taskIDs.enumerated() {
            let started = try XCTUnwrap(try runCLI([
                "task", "prompt", taskID, "--text", "Submitted prompt \(index + 1)", "--status", "In Progress", "--submitted", "true",
            ], extraEnvironment: environment)["result"] as? [String: Any])
            XCTAssertEqual(started["status"] as? String, "In Progress", "The submitted prompt answers with the task In Progress.")
            XCTAssertEqual(started["pendingSubmittedPrompt"] as? String, "Submitted prompt \(index + 1)")
        }
        // Opening the first task right away reconciles it while its turn launches.
        openTask(named: "Submitted step 1")
        XCTAssertTrue(transcriptMessage("Submitted prompt 1").waitToExist(timeout: 20), "The task shows the prompt the CLI submitted.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskIDs[0])?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60),
                      "The submitted prompt's turn runs to its end.")
        XCTAssertFalse(element(containingAccessibilityText: restartNotice).exists, "A launching turn isn't taken for one a restart left behind.")
        XCTAssertTrue(transcriptMessage("Submitted prompt 1").exists, "The sent prompt stays in the transcript.")
        attachScreenshot(named: "Task started by the CLI shows its turn")
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
        for (index, taskID) in taskIDs.enumerated() {
            XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String).map(Self.settledAfterTurn.contains) == true }, timeout: 60),
                          "Submitted step \(index + 1) runs its turn to its end.")
            let record = try XCTUnwrap(taskRecord(id: taskID))
            XCTAssertNotNil(record["claudeSessionID"] as? String, "The submitted prompt's turn started a thread.")
            XCTAssertFalse((record["statusMessage"] as? String ?? "").contains(restartNotice))
            XCTAssertTrue(waitUntil({ !self.element("column-in-progress").buttons["task-card-\(taskID.uppercased())"].exists }, timeout: 10),
                          "The card leaves In Progress.")
        }
        for index in 1...3 {
            XCTAssertEqual(claudeFixturePrompts().filter { $0 == "Submitted prompt \(index)" }.count, 1, "Each submitted prompt is sent once.")
        }
        attachScreenshot(named: "Board after the CLI-started turns finished")

        // A submission whose turn can't begin leaves the task Blocked, its card saying why, with
        // its prompt back as the draft.
        let failing = try createClaudeTask("Missing provider submission")
        _ = try runCLI(["task", "draft", failing, "--text", ""])
        let claimed = try runCLI(["task", "prompt", failing, "--text", "Never runs", "--status", "In Progress", "--submitted", "true"],
                                 extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"])
        XCTAssertEqual((claimed["result"] as? [String: Any])?["status"] as? String, "In Progress", "task prompt failed: \(claimed)")
        XCTAssertTrue(waitUntil({
            ((try? self.taskRecord(id: failing)?["statusMessage"] as? String) ?? nil)?.hasPrefix("It couldn't start") == true
        }, timeout: 30), "A submission whose turn can't begin says it couldn't start.")
        let failed = try XCTUnwrap(taskRecord(id: failing))
        XCTAssertEqual(failed["status"] as? String, "Blocked")
        XCTAssertTrue((failed["statusMessage"] as? String ?? "").contains("Claude Code wasn't found"), "The message names why it couldn't start.")
        XCTAssertEqual(failed["savedPrompt"] as? String, "Never runs")
        XCTAssertEqual(failed["hasUnsentDraft"] as? Bool, true, "The prompt waits as the draft for a retry.")
        XCTAssertNil(failed["pendingSubmittedPrompt"] as? String)
        let failedCardMessage = element("task-status-message-\(failing.uppercased())")
        XCTAssertTrue(failedCardMessage.waitToExist(timeout: 10), "The card shows why the task couldn't start.")
        attachElementScreenshot(element("task-card-\(failing.uppercased())"), named: "Card of a submission whose turn couldn't start")
    }
}
