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
}
