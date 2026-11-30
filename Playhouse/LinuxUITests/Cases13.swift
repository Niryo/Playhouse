import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases13.swift.
extension LinuxUIFixture {
    // case-contract: test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary | After a completed Codex fixture turn, switching providers is rejected while a follow-up is queued or a turn is active, and the provider menu is disabled during the turn. A settled switch to Claude records a boundary after the last Codex reply that persists across fresh reads and an app relaunch, keeps the Codex thread, and keeps earlier replies labeled Codex; switching back before any Claude turn removes the empty boundary, and the next Codex turn completes in the same thread. The switch is shown at once from what is cached, and its settled check reads only the newest page of history instead of composing the whole transcript: while Claude's live model list and capabilities are still loading, the switched task already reads Claude's cached models and the remembered Claude model, and the window shows the divider, that model and an enabled provider menu, with Claude's notice following once its capabilities load. A rejected switch leaves the provider unchanged. A saved switch returns the dividers it recorded, and switching back returns none.
    func test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary() throws {
        let executablePath = try makeCodexFixture(emptyQuestions: false).path
        codexFixtureExecutable = executablePath
        let claudeExecutable = try installClaudeFixtureExecutable(named: "claude-fixture-provider-switch")
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Provider switch UI", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Provider switch UI")
        try openTask(named: "Provider switch UI")
        _ = try waitFor("conversation-provider-menu", timeout: .seconds(10))

        let hold = URL(fileURLWithPath: executablePath + ".outcome-hold")
        let active = URL(fileURLWithPath: executablePath + ".outcome-active")
        let release = URL(fileURLWithPath: executablePath + ".outcome-release")
        try? FileManager.default.removeItem(at: active)
        try? FileManager.default.removeItem(at: release)
        // The fixture waits this long for the release (empty = 30 s); the held steps read GTK's
        // accessibility tree, slower than XCUITest.
        try Data("180".utf8).write(to: hold, options: .atomic)
        defer {
            try? "Release the held fixture turn.\n".write(to: release, atomically: true, encoding: .utf8)
            _ = try? waitUntil(timeout: .seconds(10)) { !FileManager.default.fileExists(atPath: active.path) }
            try? FileManager.default.removeItem(at: hold)
            try? FileManager.default.removeItem(at: active)
            try? FileManager.default.removeItem(at: release)
        }
        try click(waitFor("message-composer"))
        try type("Start with Codex.")
        try click(waitFor("send-message-button") { $0.enabled })
        // The question form's row lays out the whole transcript on Linux (see batch C's findings).
        _ = try waitFor("ai-question-form-title", timeout: .seconds(40))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "The fixture turn should stay active.") { FileManager.default.fileExists(atPath: active.path) }
        try waitUntil(timeout: .seconds(10), "The provider menu is disabled during an active turn.") {
            try query("conversation-provider-menu")?.enabled == false
        }
        let blockedByTurn = try runCLI(["conversation", "provider", taskID, "set", "claude"], expectedStatus: 1)
        try assert((blockedByTurn["error"] as? [String: Any])?["code"] as? String == "invalid_transition", "\(blockedByTurn)")
        try assert(((blockedByTurn["error"] as? [String: Any])?["message"] as? String ?? "").contains("current turn"), "\(blockedByTurn)")
        _ = try runCLI(["task", "outcome", taskID, "completed"])
        try "Release the held fixture turn.\n".write(to: release, atomically: true, encoding: .utf8)
        let codexReply = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.", timeout: .seconds(20))
        try waitForStatus(taskID, "Review", timeout: .seconds(20))
        let codexThread = try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String, "the Codex thread")

        let queued = try unwrap(try runCLI(["conversation", "queue", taskID, "--message", "Queued before switching."])["result"] as? [String: Any], "the queued follow-up")
        let blockedByQueue = try runCLI(["conversation", "provider", taskID, "set", "claude"], expectedStatus: 1)
        try assert(((blockedByQueue["error"] as? [String: Any])?["message"] as? String ?? "").contains("queued follow-ups"), "\(blockedByQueue)")
        try assert(try taskRecord(id: taskID)?["conversationProvider"] as? String == "codex", "A rejected switch leaves the provider unchanged.")
        _ = try runCLI(["conversation", "queue-remove", taskID, try unwrap(queued["id"] as? String, "the queued ID")])

        // Claude's model list and a remembered Claude model, cached by an earlier Claude task.
        let claudeEnvironment = ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": claudeExecutable.path]
        let claudeSeed = try unwrap(try runCLI([
            "task", "create", "--title", "Claude models seed", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any], "the Claude seed task")
        let claudeSeedID = try unwrap(claudeSeed["id"] as? String, "the Claude seed ID")
        let claudeModels = try unwrap((try runCLI(
            ["conversation", "models", claudeSeedID], extraEnvironment: claudeEnvironment
        )["result"] as? [String: Any])?["models"] as? [[String: Any]], "Claude's models")
        let remembered = try unwrap(claudeModels.first { ($0["isDefault"] as? Bool) == false }, "a non-default Claude model")
        let rememberedName = try unwrap(remembered["name"] as? String, "the remembered model's name")
        _ = try runCLI(["conversation", "model", claudeSeedID, "set", try unwrap(remembered["id"] as? String, "the model ID")], extraEnvironment: claudeEnvironment)
        // Claude's live model list and capabilities stay loading until the test releases them.
        let metadataPause = URL(fileURLWithPath: claudeExecutable.path + ".metadata-pause")
        let metadataReady = URL(fileURLWithPath: claudeExecutable.path + ".metadata-ready")
        let metadataRelease = URL(fileURLWithPath: claudeExecutable.path + ".metadata-release")
        try Data().write(to: metadataPause, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: metadataPause)
            try? Data().write(to: metadataRelease, options: .atomic)
        }

        let providerMenu = try waitFor("conversation-provider-menu", timeout: .seconds(10)) { $0.enabled }
        func modelPickerLabel() throws -> String { try query("model-picker-menu")?.label ?? "" }

        try click(providerMenu)
        try click(waitFor("conversation-provider-claude", timeout: .seconds(5)))
        let boundary = try waitFor("provider-boundary-claude", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Claude's live model list starts loading after the switch.") {
            FileManager.default.fileExists(atPath: metadataReady.path)
        }
        var pickerLabel = ""
        try waitUntil(timeout: .seconds(3), "While Claude's models still load, the composer shows the remembered Claude model from the cached list: \(pickerLabel)") {
            pickerLabel = try modelPickerLabel()
            return pickerLabel.hasPrefix("Model: \(rememberedName),")
        }
        var menuLabel = ""
        try waitUntil(timeout: .seconds(3), "The switch is done without waiting for Claude's models or capabilities: \(menuLabel)") {
            guard let menu = try query("conversation-provider-menu") else { return false }
            menuLabel = menu.label
            return menu.enabled && menu.label.contains("Claude")
        }
        try assert(try query("provider-capabilities-notice") == nil, "Claude's notice waits for its capabilities.")
        try attach("Switched to Claude while its models and capabilities still load")
        try attachRegionScreenshot([try waitFor("conversation-provider-menu"), try waitFor("model-picker-menu")],
                                   named: "Composer controls switched to Claude while loading")
        try Data().write(to: metadataRelease, options: .atomic)
        var notice = try waitFor("provider-capabilities-notice", timeout: .seconds(15))
        // The notice's text is its accessibility value (on Linux, also its label's text).
        try waitUntil(timeout: .seconds(5), "The notice is Claude's: \(notice)") {
            guard let current = try query("provider-capabilities-notice") else { return false }
            notice = current
            return accessibleLabelOrValue(of: current).hasPrefix("Claude uses its own settings")
                || (current.value ?? "").hasPrefix("Claude uses its own settings")
        }
        try? FileManager.default.removeItem(at: metadataPause)
        try waitUntil(timeout: .seconds(15), "Claude's live model list loads after the release.") {
            ((try? self.diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "conversation.models.read.succeeded" && $0["taskID"] as? String == taskID && $0["provider"] as? String == "claude"
            }
        }
        // The window applies the live list just after the daemon returns it, so a reset would show within a moment.
        let resetDeadline = ContinuousClock.now + .seconds(1.5)
        while ContinuousClock.now < resetDeadline {
            pickerLabel = try modelPickerLabel()
            try assert(pickerLabel.hasPrefix("Model: \(rememberedName),"), "Claude's live model list keeps the remembered model: \(pickerLabel)")
            Thread.sleep(forTimeInterval: 0.1)
        }
        try attach("Claude's notice after its capabilities load")
        try attachRegionScreenshot([try waitFor("conversation-provider-menu"), try waitFor("model-picker-menu"), notice],
                                   named: "Composer controls with Claude's notice")
        let cachedModels = try unwrap((try runCLI(
            ["conversation", "models", taskID, "--cached"], extraEnvironment: claudeEnvironment
        )["result"] as? [String: Any])?["models"] as? [[String: Any]], "the cached models")
        try assert(cachedModels.compactMap { $0["id"] as? String } == claudeModels.compactMap { $0["id"] as? String }, "The switched task reads Claude's cached models.")
        let events = try diagnosticEvents()
        let started = try unwrap(events.lastIndex {
            $0["event"] as? String == "conversation.provider.switch.started" && $0["taskID"] as? String == taskID
        }, "the switch's start event")
        let succeeded = try unwrap(events[started...].firstIndex {
            $0["event"] as? String == "conversation.provider.switch.succeeded" && $0["taskID"] as? String == taskID
        }, "the switch's success event")
        let settledReads = events[started..<succeeded].filter {
            $0["event"] as? String == "conversation.history.read" && $0["taskID"] as? String == taskID
        }
        let reads = settledReads.map { "\($0["source"] as? String ?? "")/\($0["messageLimit"] as? String ?? "")" }
        try assert(reads == ["stored-page/80"],
                   "The switch checks that the conversation settled from its newest page, without composing the whole transcript: \(reads)")
        try assert(boundary.label == "Conversation switched to Claude" || boundary.value == "Conversation switched to Claude", "The boundary's label: \(boundary)")
        let settledBoundary = try waitFor("provider-boundary-claude")
        let settledReply = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.")
        try assert(settledBoundary.top > settledReply.bottom - 1, "The boundary follows the last Codex reply (\(settledBoundary.bounds) vs \(settledReply.bounds), first read \(codexReply.bounds)).")
        try assert(try queryAll("assistant-provider-*").contains { $0.label == "Codex · Luna" }, "Earlier replies stay labeled Codex.")
        let switched = try unwrap(try taskRecord(id: taskID), "the switched task")
        try assert(switched["conversationProvider"] as? String == "claude", "The task is on Claude: \(switched)")
        try assert(switched["codexThreadID"] as? String == codexThread, "Switching keeps the Codex thread.")

        try click(waitFor("back-to-board-button"))
        try relaunchApp()
        try openTask(named: "Provider switch UI")
        _ = try waitFor("provider-boundary-claude", timeout: .seconds(10))
        try assert(try query("assistant-message-*", containing: "Answers received: Blue / fixture-secret.") != nil, "The Codex reply shows after the relaunch.")

        let reopenedMenu = try waitFor("conversation-provider-menu", timeout: .seconds(10)) { $0.enabled }
        try click(reopenedMenu)
        try click(waitFor("conversation-provider-codex", timeout: .seconds(5)))
        try waitForAbsence("provider-boundary-claude", timeout: .seconds(10))
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Provider switch UI", prompt: "Continue with Codex.")
        try assert(try taskRecord(id: taskID)?["codexThreadID"] as? String == codexThread, "The next Codex turn completes in the same thread.")
        try assert(try query("provider-boundary-claude") == nil, "No Claude boundary remains.")
        try assert(!transcriptContains("playhouse-handoff-context"), "No handoff context shows in the transcript.")
    }

    // case-contract: test_conversation_provider_switch_rejected_by_daemon_rolls_back | With a Codex fixture turn ended on an unanswered non-blocking question and the task Waiting Response, the daemon rejects a switch to Claude with its pending-question reason, leaves the task on Codex, and fresh history shows no provider divider. The window, whose provider menu stays enabled in that state, shows the daemon's reason after the click and returns to Codex: the menu reads Codex, no divider remains, and the model picker shows the Codex model it showed before the click.
    func test_conversation_provider_switch_rejected_by_daemon_rolls_back() throws {
        let created = try runCLI(["task", "create", "--title", "Rejected provider switch", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String, "the task ID")
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-async-question-queued").path
        // Claude is installed, so the menu offers it as a provider rather than as Add Claude.
        try installClaudeFixtureExecutable(named: "claude-fixture-rejected-switch")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Rejected provider switch")
        try click(waitFor("message-composer"))
        try type("Ask a queued async question.")
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("async-question-item_playhouse_async_question", timeout: .seconds(40))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(10))
        var menuLabel = ""
        try waitUntil(timeout: .seconds(10), "The window offers the switch while the question waits: \(menuLabel)") {
            guard let menu = try query("conversation-provider-menu") else { return false }
            menuLabel = menu.label
            return menu.enabled && menu.label.contains("Codex")
        }
        let codexModelLabel = try waitFor("model-picker-menu").label
        try click(waitFor("conversation-provider-menu"))
        try click(waitFor("conversation-provider-claude", timeout: .seconds(5)))
        let switchError = try waitFor("codex-chat-error", timeout: .seconds(10))
        let errorText = accessibleLabelOrValue(of: switchError) + " " + (switchError.value ?? "")
        try assert(errorText.contains("pending question"), errorText)
        try waitUntil(timeout: .seconds(5), "A rejected switch returns to Codex: \(menuLabel)") {
            guard let menu = try query("conversation-provider-menu") else { return false }
            menuLabel = menu.label
            return menu.label.contains("Codex") && menu.enabled
        }
        try waitForAbsence("provider-boundary-claude", timeout: .seconds(5))
        var pickerLabel = ""
        try waitUntil(timeout: .seconds(5), "A rejected switch restores the Codex model: \(pickerLabel) vs \(codexModelLabel)") {
            pickerLabel = try query("model-picker-menu")?.label ?? ""
            return pickerLabel == codexModelLabel
        }
        try assert(try taskRecord(id: taskID)?["conversationProvider"] as? String == "codex", "A rejected switch leaves the task on Codex.")
        let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "the history")
        try assert((history["providerBoundaries"] as? [Any])?.count == 0, "A rejected switch records no divider.")
        try attach("A rejected switch returns to Codex with the reason")
        try attachRegionScreenshot([switchError, try waitFor("conversation-provider-menu"), try waitFor("model-picker-menu")],
                                   named: "Composer controls after the rejected switch")
    }
}

extension LinuxUIFixture {
    static let cases13: [String: LinuxUICase] = [
        "test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary": { try $0.test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary() },
        "test_conversation_provider_switch_rejected_by_daemon_rolls_back": { try $0.test_conversation_provider_switch_rejected_by_daemon_rolls_back() },
    ]
}
