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

    // case-contract: test_claude_resume_recovers_visible_history | A Claude turn that fails after Claude Code created its session leaves that session in place, and the next turn resumes it instead of claiming the same session ID again. After a Claude turn and Playhouse restart, if Claude cannot find its native resumed session, the retried fresh session receives the prior visible conversation from Playhouse's persisted transcript together with the new prompt. Claude completes the turn, and fresh CLI/XPC history and the visible UI retain both turns. A normal Claude resume continues using the native session without receiving duplicate handoff context. If a task has todos, the retry carries its current snapshot and the recovered history carries no old snapshot.
    func test_claude_resume_recovers_visible_history() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-resume-recovery")
        claudeFixtureExecutable = executable.path
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try cli([
            "task", "create", "--title", "Claude resume recovery UI", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ]), "the task")
        let taskID = try unwrap(created["id"] as? String, "the task ID")
        try openTask(named: "Claude resume recovery UI")
        func send(_ text: String) throws {
            let composer = try waitFor("message-composer", timeout: .seconds(15))
            try click(composer)
            // A prior failed turn restores its text as a pending draft so the user
            // can retry it; clear that before typing the next message.
            try keys("ctrl+a")
            try type(text)
            try click(waitFor("send-message-button") { $0.enabled })
        }
        let story = "BISCUIT-7 waited by the gate every evening. One night the boy finally came home."
        let fixtureHistoryURL = URL(fileURLWithPath: executable.path + ".history")
        func fixtureTurns() throws -> [[String: Any]] {
            let history = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureHistoryURL)) as? [String: Any]
            return try unwrap(history?["turns"] as? [[String: Any]], "the fixture's turns")
        }

        // A first turn that fails after Claude Code created the session must not
        // leave the conversation unresumable: the retry resumes that session
        // instead of claiming its ID again.
        try send("Please fail-this-claude-turn.")
        try waitForStatus(taskID, "Blocked", timeout: .seconds(20))
        try assert((try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("Claude Code stopped unexpectedly"),
                   "The Blocked reason should name the provider failure.")
        try attach("Claude turn failed after its session was created")
        let sessionAfterFailure = try unwrap(try taskRecord(id: taskID)?["claudeSessionID"] as? String, "the session")

        try send("Tell me a very short dog story.")
        try waitUntil(timeout: .seconds(20), "The story should show.") { self.transcriptContains(story) }
        try attach("The next turn resumes the session the failed turn left behind")
        let afterFailureTurn = try unwrap(try fixtureTurns().last { $0["userText"] as? String == "Tell me a very short dog story." }, "the retried turn")
        try assert(afterFailureTurn["resumed"] as? Bool == true, "A session left behind by a failed turn must be resumed, not claimed again.")
        try assert(afterFailureTurn["sessionID"] as? String == sessionAfterFailure, "The retry keeps the session.")
        try waitForStatus(taskID, "Review", timeout: .seconds(20))
        _ = try cli(["task", "todo", "add", taskID, "--title", "Review recovery"])
        try send("Please inspect the workspace.")
        try waitUntil(timeout: .seconds(20), "The inspection answer should show.") { self.transcriptContains("Inspection done: the workspace is ready.") }
        try waitUntil(timeout: .seconds(20), "The normal resumed Claude turn should finish.") { try self.query("pause-response-button") == nil }
        let normalResume = try unwrap(try fixtureTurns().first { ($0["userText"] as? String ?? "").hasSuffix("Please inspect the workspace.") }, "the normal turn")
        try assert(normalResume["resumed"] as? Bool == true, "A normal resume continues the native session.")
        try assert(!(normalResume["userText"] as? String ?? "").contains("<playhouse-handoff-context>"), "A normal resume carries no handoff context.")

        try relaunchApp()
        try openTask(named: "Claude resume recovery UI")
        // A relaunched debug build reads the earlier turns slower than one already running.
        try assert(try revealWholeTranscript(timeout: .seconds(45)), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        try waitUntil(timeout: .seconds(10), "The first Claude answer should restore from Playhouse's persisted transcript.") { self.transcriptContains(story) }
        try waitUntil(timeout: .seconds(10), "The previous user prompt should remain in the reopened transcript.") {
            try self.transcriptMessage("Please inspect the workspace.") != nil
        }
        try waitUntil(timeout: .seconds(10), "The second Claude answer should also restore from Playhouse's persisted transcript.") {
            self.transcriptContains("Inspection done: the workspace is ready.")
        }
        try assert(!FileManager.default.fileExists(atPath: executable.path + ".missing-resume"), "The trigger is not armed yet.")
        try Data("Playhouse test owns this missing-session trigger.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".missing-resume"))

        _ = try cli(["task", "todo", "start", taskID, "1"])
        try send("What happened earlier?")
        // Earlier status nudges already show "OK." replies, so wait for the recovered turn itself.
        try waitUntil(timeout: .seconds(20), "Claude should complete after rebuilding its session from saved history.") {
            ((try? fixtureTurns()) ?? []).contains { (($0["userText"] as? String) ?? "").hasSuffix("What happened earlier?") }
        }
        try waitUntil(timeout: .seconds(30), "The recovered turn and its status nudges should finish.") { try self.noTurnIsRunning() }
        let recoveredTurn = try unwrap(try fixtureTurns().last { !(($0["userText"] as? String ?? "").localizedCaseInsensitiveContains("Playhouse internal outcome nudge:")) }, "the recovered turn")
        try assert(!(recoveredTurn["resumed"] as? Bool ?? true), "A missing native session should retry as a new Claude session.")
        let recoveryPrompt = try unwrap(recoveredTurn["userText"] as? String, "the recovery prompt")
        try assert(recoveryPrompt.contains("<playhouse-handoff-context>"), "The recovery prompt carries the handoff context.")
        try assert(recoveryPrompt.contains("User: Tell me a very short dog story."), "It carries the first prompt.")
        try assert(recoveryPrompt.contains("Claude: \(story)"), "It carries the first answer.")
        try assert(recoveryPrompt.contains("User: Please inspect the workspace."), "It carries the second prompt.")
        try assert(recoveryPrompt.contains("Claude: Inspection done: the workspace is ready."), "It carries the second answer.")
        let todoParts = recoveryPrompt.components(separatedBy: "</playhouse-handoff-context>")
        try assert(todoParts.first?.contains("Review recovery") == false, "The history seed carries no old todo.")
        try assert(todoParts.last?.contains("#1 [in_progress] \"Review recovery\"") == true, "The retry keeps the current todo.")
        try assert(!transcriptContains("playhouse-todo-state"), "The todo state is hidden.")
        try assert(recoveryPrompt.hasSuffix("What happened earlier?"), "It ends with the new prompt.")

        let history = try cli(["conversation", "history", taskID])
        let texts = (history["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(texts.contains("Tell me a very short dog story."), "History keeps the first prompt.")
        try assert(texts.contains("What happened earlier?"), "History keeps the recovered prompt.")
        try assert(texts.contains("OK."), "History keeps the nudge replies.")
    }

    // case-contract: test_codex_resume_recovers_visible_history | After a Codex turn and a provider restart, a normal Codex send resumes the saved thread without handoff context. If Codex then reports that it no longer has the thread, Playhouse starts a new Codex thread, saves its ID on the task, and sends the prior visible conversation from Playhouse's persisted transcript together with the new prompt; Codex completes the turn, the replacement is recorded in diagnostics, the next send continues on the new thread without handoff context, and fresh CLI/XPC history and the visible UI retain every turn.
    func test_codex_resume_recovers_visible_history() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-resume-recovery")
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Codex resume recovery UI"
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        let taskID = try taskID(named: title)
        let turnStartsURL = URL(fileURLWithPath: executable.path + ".turn-starts")
        let reply = "Answers received: Blue / fixture-secret."
        func lastTurnStart(endingWith message: String) throws -> [String: Any] {
            let lines = try String(contentsOf: turnStartsURL, encoding: .utf8).split(separator: "\n")
            let starts = try lines.map { try unwrap(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any], "a turn start") }
            return try unwrap(starts.last { ($0["text"] as? String ?? "").hasSuffix(message) }, "Codex never started a turn for \(message).")
        }
        func codexThreadID() throws -> String {
            try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String, "the Codex thread")
        }

        try openTask(named: title)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: title, prompt: "Start with Codex.")
        let originalThread = try codexThreadID()

        // A working resume after a restart keeps the thread and sends no transcript.
        try restartFixtureProvider13(executable)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: title, prompt: "Continue normally.")
        let normal = try lastTurnStart(endingWith: "Continue normally.")
        try assert(normal["threadId"] as? String == originalThread, "A working resume keeps the thread.")
        try assert(normal["text"] as? String == "Continue normally.", "A working resume must not receive duplicate transcript context.")

        // Codex loses the thread while Playhouse is closed; the reopened conversation still shows it.
        let missing = URL(fileURLWithPath: executable.path + ".missing-thread")
        try assert(!FileManager.default.fileExists(atPath: missing.path), "The trigger is not armed yet.")
        try restartFixtureProvider13(executable)
        try relaunchApp()
        try openTask(named: title)
        // A relaunched debug build reads the earlier turns slower than one already running.
        try assert(try revealWholeTranscript(timeout: .seconds(45)), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        try assert(try scrollTranscriptUntilExists("user-message-*", containing: "Start with Codex.") != nil, "The first prompt should restore from Playhouse's persisted transcript.")
        try assert(try scrollTranscriptUntilExists("user-message-*", containing: "Continue normally.") != nil, "The second prompt should restore from Playhouse's persisted transcript.")
        try attach("Codex conversation reopened before its thread went missing")
        // Armed only now, so the send's resume is the one that finds the thread gone.
        try Data("Playhouse test owns this missing-thread trigger.\n".utf8).write(to: missing)

        try completeCurrentTaskWithFixtureAnswers(taskTitle: title, prompt: "What happened earlier?")
        try assert(!FileManager.default.fileExists(atPath: missing.path), "Codex should have been asked to resume the missing thread.")
        let replacement = try codexThreadID()
        try assert(replacement != originalThread, "A missing thread is replaced by a new one saved on the task.")
        let recovered = try lastTurnStart(endingWith: "What happened earlier?")
        try assert(recovered["threadId"] as? String == replacement, "The recovered turn runs on the replacement.")
        let recoveryPrompt = try unwrap(recovered["text"] as? String, "the recovery prompt")
        try assert(recoveryPrompt.contains("<playhouse-handoff-context>"), "The new thread receives the context.")
        try assert(recoveryPrompt.contains("User: Start with Codex."), "It carries the first prompt.")
        try assert(recoveryPrompt.contains("User: Continue normally."), "It carries the second prompt.")
        try assert(recoveryPrompt.contains("Codex: \(reply)"), "It carries Codex's reply.")
        try assert(!recoveryPrompt.contains("User: What happened earlier?"), "The new prompt is not repeated inside its own context.")
        try assert(recoveryPrompt.hasSuffix("What happened earlier?"), "It ends with the new prompt.")
        let replaced = try diagnosticEvents().filter {
            $0["event"] as? String == "conversation.thread.replaced_missing" && $0["taskID"] as? String == taskID
        }
        try assert(replaced.map { [$0["provider"] as? String, $0["missingThreadID"] as? String, $0["threadID"] as? String] }
                   == [["codex", originalThread, replacement]], "The replacement is recorded in diagnostics: \(replaced)")
        try waitUntil(timeout: .seconds(10), "The transcript shows the user's own prompt.") { try self.transcriptMessage("What happened earlier?") != nil }
        try assert(!transcriptContains("<playhouse-handoff-context>"), "The transcript does not show the context sent with it.")
        try attach("Codex thread replaced after it went missing")

        try completeCurrentTaskWithFixtureAnswers(taskTitle: title, prompt: "And after that?")
        let following = try lastTurnStart(endingWith: "And after that?")
        try assert(following["threadId"] as? String == replacement, "The next send continues on the new thread.")
        try assert(following["text"] as? String == "And after that?", "The replacement thread already has the conversation.")

        try relaunchApp()
        try openTask(named: title)
        // A relaunched debug build reads the earlier turns slower than one already running.
        try assert(try revealWholeTranscript(timeout: .seconds(45)), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        let prompts = ["Start with Codex.", "Continue normally.", "What happened earlier?", "And after that?"]
        for prompt in prompts {
            try assert(try scrollTranscriptUntilExists("user-message-*", containing: prompt) != nil, "\(prompt) should remain in the reopened transcript.")
        }
        try attach("Every turn remains after the replaced thread continues")
        let history = try cli(["conversation", "history", taskID])
        let messages = try unwrap(history["messages"] as? [[String: Any]], "the messages")
        let userTexts = messages.filter { $0["role"] as? String == "user" }.compactMap { $0["text"] as? String }
        for prompt in prompts {
            try assert(userTexts.contains(prompt), "\(prompt) should persist in fresh CLI/XPC history.")
        }
        try assert(!userTexts.contains { $0.contains("<playhouse-handoff-context>") }, "No handoff context in history.")
        try assert(messages.filter { $0["role"] as? String == "assistant" && $0["text"] as? String == reply }.count == 4, "Four Codex replies persist.")
    }

    /// Stops the fixture's Codex app-server so the next turn starts a fresh one, as the macOS `restartProvider`.
    fileprivate func restartFixtureProvider13(_ executable: URL) throws {
        _ = try command("/usr/bin/pkill", ["-f", executable.path], status: nil)
        try waitUntil(timeout: .seconds(10), "The fixture provider did not stop: \(executable.path)") {
            (try? command("/usr/bin/pgrep", ["-f", executable.path], status: nil))?.isEmpty ?? false
        }
    }

    // case-contract: test_claude_answer_stays_final_around_outcome_report | Against the Claude Code protocol fixture, the answer Claude writes before running its Playhouse progress and outcome commands and the closing line it adds afterward form one final answer, not commentary, in the streamed final answer, fresh history, and transcript, and the reported outcome moves the task to Review. Text Claude writes before an ordinary tool stays commentary, and a turn that leaves every status nudge unanswered ends in Blocked. The fixture records the single private recovery prompt for each unreported turn; fresh history shows the nudge prompts and their replies. Switching to Codex hands off the whole Claude answer, excludes answered-turn commentary and private nudge prompts and replies including their redacted placeholders, and hands off only the last commentary from the turn that recorded no answer. A new Claude conversation with no explicit model pick dispatches to Sonnet and shows Sonnet as the picker default. The first Codex turn after switching receives the current todo snapshot outside the handoff history, which omits the old todo state.
    func test_claude_answer_stays_final_around_outcome_report() throws {
        let claudeExecutable = fixture.root.appendingPathComponent("claude-fixture-ui")
        let codexExecutable = fixture.root.appendingPathComponent("codex-fixture-success")
        try assert(FileManager.default.isExecutableFile(atPath: claudeExecutable.path), "The prepared Claude Code fixture is missing or not executable.")
        claudeFixtureExecutable = claudeExecutable.path
        codexFixtureExecutable = codexExecutable.path
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: codexExecutable.path + ".history"))
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try cli(["task", "create", "--title", "Claude answer UI", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude"]), "the task")
        let taskID = try unwrap(created["id"] as? String, "the task ID")
        try openTask(named: "Claude answer UI")
        try waitUntil(timeout: .seconds(10), "A new Claude conversation defaults the picker to the listed Sonnet release without an explicit pick.") {
            let picker = try self.query("model-picker-menu")
            return self.accessibleLabelOrValue(of: picker).contains("Sonnet 5.5") || (picker?.value ?? "").contains("Sonnet 5.5")
        }
        let story = "BISCUIT-7 waited by the gate every evening. One night the boy finally came home."
        func send(_ text: String) throws {
            let composer = try waitFor("message-composer", timeout: .seconds(15))
            try click(composer)
            try type(text)
            try click(waitFor("send-message-button") { $0.enabled })
        }
        // Transcript messages are labeled groups.
        func visibleTexts(containing text: String) throws -> [AccessibleElement] {
            try queryAll("user-message-*", containing: text) + queryAll("assistant-message-*", containing: text)
                + queryAll("playhouse-message-*", containing: text)
        }
        // The live turn shows every message inline; only once the turn settles does
        // the transcript collapse commentary into Worked for.
        func waitForSettledTurn() throws {
            try waitUntil(timeout: .seconds(20), "The turn should settle into its Worked for summary.") {
                guard let disclosure = try self.query("codex-activity-disclosure") else { return false }
                let paused = try self.query("pause-response-button")
                return disclosure.label.hasPrefix("Worked for") && paused == nil
            }
        }

        try send("Tell me a very short dog story.")
        try waitForStatus(taskID, "Review", timeout: .seconds(20))
        try waitForSettledTurn()
        let firstTurnHistory = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: claudeExecutable.path + ".history"))) as? [String: Any], "the fixture's history")
        let firstTurnArguments = try unwrap((firstTurnHistory["turns"] as? [[String: Any]])?.first?["arguments"] as? [String], "the first turn's arguments")
        let firstTurnModelArgumentIndex = try unwrap(firstTurnArguments.firstIndex(of: "--model"), "the model argument")
        try assert(firstTurnArguments[firstTurnModelArgumentIndex + 1] == "claude-sonnet-5-5", "Sending without an explicit pick should dispatch to the Sonnet release the picker shows.")
        // Settling re-renders the transcript (commentary folds into Worked for), so the answer can briefly be mid-layout.
        try waitUntil(timeout: .seconds(5), "The story should be the visible answer, not collapsed commentary.") { !(try visibleTexts(containing: story)).isEmpty }
        try waitUntil(timeout: .seconds(5), "The closing line belongs to the same answer.") { !(try visibleTexts(containing: "The story is above.")).isEmpty }
        try click(waitFor("codex-activity-disclosure"))
        _ = try waitFor("codex-activity-details", timeout: .seconds(5))
        try assert(try queryInside("codex-activity-details", role: "label").filter { $0.label.contains(story) }.isEmpty, "The story must not be inside Worked for.")
        try click(waitFor("codex-activity-disclosure"))

        _ = try cli(["task", "todo", "add", taskID, "--title", "Review before switch"])
        try send("Please inspect the workspace.")
        try waitUntil(timeout: .seconds(20), "The inspection answer should show.") { !(try visibleTexts(containing: "Inspection done: the workspace is ready.")).isEmpty }
        try waitForStatus(taskID, "Blocked", timeout: .seconds(60))
        try waitForSettledTurn()
        try assert(try visibleTexts(containing: "I'll inspect the workspace first.").isEmpty, "Text before an ordinary tool stays collapsed commentary.")

        try send("Start the checks.")
        try waitUntil(timeout: .seconds(10), "The prompt should show.") { !(try visibleTexts(containing: "Start the checks.")).isEmpty }
        try waitUntil(timeout: .seconds(20), "The commentary-only turn should finish.") { try self.query("pause-response-button") == nil }

        _ = try cli(["task", "todo", "start", taskID, "1"])
        let providerMenu = try waitFor("conversation-provider-menu", timeout: .seconds(10)) { $0.enabled }
        try click(providerMenu)
        try click(waitFor("conversation-provider-codex", timeout: .seconds(5)))
        _ = try waitFor("provider-boundary-codex", timeout: .seconds(10))
        try send("Continue the story.")
        try waitUntil(timeout: .seconds(20), "The Codex turn should complete.") { self.transcriptContains("Answers received: Blue / fixture-secret.") }
        let claudeHistory = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: claudeExecutable.path + ".history"))) as? [String: Any], "the Claude history")
        let claudeTurns = try unwrap(claudeHistory["turns"] as? [[String: Any]], "the Claude turns")
        let nudgeTurns = claudeTurns.filter { (($0["userText"] as? String) ?? "").localizedCaseInsensitiveContains("Playhouse internal outcome nudge:") }
        try assert(nudgeTurns.count == 2 * Self.outcomeRecoveryPrompts13, "Each no-outcome turn should receive exactly one private recovery prompt.")
        let visibleHistory = try cli(["conversation", "history", taskID])
        let visibleMessages = try unwrap(visibleHistory["messages"] as? [[String: Any]], "the messages")
        try assert(visibleMessages.contains { ($0["role"] as? String) == "user" && (($0["text"] as? String) ?? "").localizedCaseInsensitiveContains("Playhouse internal outcome nudge:") }, "Nudges Playhouse sent are shown in history.")
        try assert(!visibleMessages.contains { (($0["text"] as? String) ?? "").localizedCaseInsensitiveContains("private outcome reminder hidden") }, "Redacted reminders stay hidden.")
        try assert(!visibleMessages.contains { (($0["text"] as? String) ?? "").localizedCaseInsensitiveContains("private outcome response hidden") }, "Redacted replies stay hidden.")
        let codexHistory = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: codexExecutable.path + ".history"))) as? [String: Any], "the Codex history")
        let handoff = try unwrap((codexHistory["turns"] as? [[String: Any]])?
            .compactMap { $0["userMessage"] as? String }
            .last { $0.hasSuffix("Continue the story.") }, "The Codex fixture should record this task's handoff turn.")
        let todoParts = handoff.components(separatedBy: "</playhouse-handoff-context>")
        try assert(todoParts.first?.contains("Review before switch") == false, "The handoff has no old todo state.")
        try assert(todoParts.last?.contains("#1 [in_progress] \"Review before switch\"") == true, "The new provider receives the current todo.")
        try assert(!transcriptContains("playhouse-todo-state"), "The todo state is hidden.")
        try assert(handoff.contains("Claude: \(story)\n\nThe story is above."), "Codex must receive the whole Claude answer: \(handoff)")
        try assert(handoff.contains("Claude: Inspection done: the workspace is ready."), "Codex receives the second answer.")
        try assert(!handoff.contains("I'll inspect the workspace first."), "Commentary of an answered turn stays with the provider that produced it.")
        try assert(handoff.contains("Claude: Checks are running; results will follow."), "A turn without an answer hands off its last commentary.")
        try assert(!handoff.contains("Starting the checks."), "Only the unanswered turn's last commentary is handed off.")
        try assert(!handoff.contains("Playhouse internal outcome nudge:"), "Private status nudges must not cross provider boundaries.")
        try assert(!handoff.contains("[Playhouse private outcome reminder hidden]"), "Redacted reminder prompts must not cross provider boundaries.")
        try assert(!handoff.contains("private outcome response hidden"), "Redacted reminder replies must not enter handoff context.")
        try assert(try visibleTexts(containing: "playhouse-handoff-context").isEmpty, "The handoff block stays hidden in the transcript.")

        try relaunchApp()
        try openTask(named: "Claude answer UI")
        // A relaunched debug build reads the earlier turns slower than one already running.
        try assert(try revealWholeTranscript(timeout: .seconds(45)), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        // Earlier turns render only near the viewport, so scroll to each row as a reader would.
        try assert(try transcriptScan { !(try visibleTexts(containing: story)).isEmpty }, "The saved Claude answer should persist across a relaunch.")
        try assert(try scrollTranscriptUntilExists("provider-boundary-codex") != nil, "The Codex boundary persists across a relaunch.")
    }

    fileprivate static let outcomeRecoveryPrompts13 = 1

    // case-contract: test_conversation_provider_switch_hands_pending_async_answer_to_new_provider | With a Codex fixture turn ended on an unanswered non-blocking question and the task Waiting Response, switching to Claude succeeds, records a Claude divider and leaves the question unanswered and its card answerable. Answering it afterwards sends exactly one Claude turn whose prompt carries the Codex handoff with the question Codex asked and ends with a reply that names each question beside its answer; fresh history lists the question as answered, keeps the reply as a Claude user message without the handoff block, followed by Claude's response, and a second answer is rejected. The window shows the divider, then the card marked Answered with the reply and Claude's response.
    func test_conversation_provider_switch_hands_pending_async_answer_to_new_provider() throws {
        let created = try cli(["task", "create", "--title", "Switch with a pending question", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try unwrap(created["id"] as? String, "the task ID")
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-async-question-queued").path
        // Claude is installed, so the menu offers it as a provider rather than as Add Claude.
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-async-answer")
        claudeFixtureExecutable = claude.path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Switch with a pending question")
        try click(waitFor("message-composer"))
        try type("Ask a queued async question.")
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("async-question-item_playhouse_async_question", timeout: .seconds(20))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The window offers the switch while the question waits.") {
            guard let menu = try self.query("conversation-provider-menu") else { return false }
            return menu.enabled && menu.label.contains("Codex")
        }
        try click(waitFor("conversation-provider-menu"))
        try click(waitFor("conversation-provider-claude", timeout: .seconds(5)))
        _ = try waitFor("provider-boundary-claude", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The menu shows Claude.") { try self.query("conversation-provider-menu")?.label.contains("Claude") == true }
        try assert(try query("codex-chat-error") == nil, "The switch is not refused.")
        try assert(try taskRecord(id: taskID)?["conversationProvider"] as? String == "claude", "The task is on Claude.")
        let noOptionID = "async-question-option-item_playhouse_async_question-0-1"
        let detailID = "async-question-answer-item_playhouse_async_question-1"
        let submitID = "submit-async-questions-item_playhouse_async_question"
        try assert(try revealInConversation(submitID), "The question card stays answerable after the switch.")
        try assert(try query(noOptionID) != nil && query(detailID) != nil, "The card keeps its choices and answer field.")
        try attach("Switched to Claude with the Codex question still open")
        try attachRegionScreenshot([try waitFor("async-question-item_playhouse_async_question")], named: "The open question card after the switch")

        _ = try waitForStableFrame(noOptionID)
        try assert(try revealInConversation(noOptionID), "The question option should be scrolled into the conversation's visible area.")
        try click(waitFor(noOptionID))
        var optionState = ""
        try waitUntil(timeout: .seconds(3), "Clicking the question option should select it: \(optionState)") {
            let option = try self.query(noOptionID)
            optionState = "\(String(describing: option))"
            return option?.value == "selected"
        }
        try click(waitFor(detailID))
        try type("Hand it to Claude.")
        try click(waitFor(submitID))
        let reply = "Test and verify: No, leave tests and verification for later\nAdditional detail: Hand it to Claude."
        try waitUntil(timeout: .seconds(15), "The reply is sent.") { self.transcriptContains("Additional detail: Hand it to Claude.") }
        try waitUntil(timeout: .seconds(20), "Claude's turn finishes.") { try self.noTurnIsRunning() }
        try assert(try transcriptScan { try self.queryInside("async-question-item_playhouse_async_question", role: "label").contains { $0.label == "Answered" } },
                   "The card is marked Answered.")
        try assert(try query(submitID) == nil, "An answered card takes no second answer.")
        let historyURL = URL(fileURLWithPath: claude.path + ".history")
        let turns = (try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any])?["turns"] as? [[String: Any]] ?? []
        let answerTurns = turns.compactMap { $0["userText"] as? String }.filter { $0.hasSuffix(reply) }
        try assert(answerTurns.count == 1, "The answer is sent to Claude exactly once.")
        let handoff = answerTurns.first?.components(separatedBy: "</playhouse-handoff-context>").first ?? ""
        try assert(handoff.contains("<playhouse-handoff-context>") && handoff.contains("Test and verify"),
                   "Claude receives the question Codex asked with the answer.")
        let history = try cli(["conversation", "history", taskID])
        try assert(history["answeredAsyncQuestionIDs"] as? [String] == ["item_playhouse_async_question"], "Fresh history lists the question as answered.")
        let messages = history["messages"] as? [[String: Any]] ?? []
        let sentIndex = try unwrap(messages.firstIndex { ($0["role"] as? String) == "user" && ($0["text"] as? String) == reply }, "the reply message")
        try assert(messages[sentIndex]["provider"] as? String == "claude", "The reply is a Claude user message.")
        let claudeReply = try unwrap(messages[(sentIndex + 1)...].first {
            ($0["role"] as? String) == "assistant" && ($0["provider"] as? String) == "claude"
        }, "Claude answers after the reply.")
        let replyID = try unwrap(claudeReply["id"] as? String, "the reply ID")
        try assert(try scrollTranscriptUntilExists("assistant-message-\(replyID)") != nil, "Claude's response is shown.")
        try assert(!transcriptContains("playhouse-handoff-context"), "The handoff block stays hidden.")
        try attach("The answered question and Claude's response")
        if let card = try query("async-question-item_playhouse_async_question"), let replyBubble = try query("assistant-message-\(replyID)") {
            try attachRegionScreenshot([card, replyBubble], named: "The answered card beside Claude's response")
        } else {
            try attachRegionScreenshot([try waitFor("assistant-message-\(replyID)")], named: "The answered card beside Claude's response")
        }
    }

    // case-contract: test_transcript_rows_stay_with_older_messages | A provider divider and a goal achievement stay right after the message they were recorded after. A long Claude history whose switch from Codex sits on its older page, with a switch to Claude and back that sent nothing stored on the same message, has one Codex-to-Claude divider after the last Codex message in complete and paged CLI/XPC history, the empty switch pair dropped, and the newest page leaves that message out; another turn leaves the divider where it was. Opened on its newest page, the visible transcript draws neither that divider nor a goal achievement recorded after the last Codex message, at the bottom or anywhere after a newer message, and they stay hidden after a new message is sent from the composer; a goal achievement recorded after the latest turn's folded commentary follows that turn's question, above its answer, not the newest message. Scrolling up loads the older page and shows the one divider, then that goal achievement, right after the last Codex message and before the next question, with no Switched to Codex divider. The placement is Playhouse-owned and the same for both providers, so one switch from Codex to Claude covers the case.
    func test_transcript_rows_stay_with_older_messages() throws {
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-row-anchors")
        claudeFixtureExecutable = dataDirectory.appendingPathComponent("claude-fixture-row-anchors").path
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-success").path
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Rows with older messages"
        let created = try unwrap(try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ]), "the task")
        let taskID = try unwrap(created["id"] as? String, "the task ID")
        _ = try runCLI(["conversation", "send", taskID, "--message", "Start with Codex."])
        _ = try runCLI(["conversation", "provider", taskID, "set", "claude"])
        // Earlier sessions' turns are already in Playhouse's own store, and Goal achievements in the
        // app's preferences, as an earlier Goal recorded them.
        try assert(terminateAppAndWait(), "Playhouse must stop before its stored history is seeded.")
        try seedLongHistoryWithSwitch13(taskID, switchAfterTurn: 10)
        let anchor = "item_long_history_assistant_10"
        let olderGoal = "Goal achieved after the Codex turns"
        let foldedGoal = "Goal achieved during the latest turn"
        let goalEntries: [[String: String]] = [
            ["id": "goal-row-older", "summary": olderGoal, "afterMessageID": anchor],
            ["id": "goal-row-folded", "summary": foldedGoal, "afterMessageID": "item_long_history_commentary_60"],
        ]
        let entriesJSON = String(decoding: try JSONSerialization.data(withJSONObject: goalEntries), as: UTF8.self)
        let writeGoals = """
            import plistlib, sys, os
            path = sys.argv[1] + ".plist"
            data = {}
            if os.path.exists(path):
                with open(path, 'rb') as f:
                    try: data = plistlib.load(f)
                    except Exception: data = {}
            data[sys.argv[2]] = sys.argv[3].encode()
            with open(path, 'wb') as f: plistlib.dump(data, f)
            """
        _ = try command("/usr/bin/python3", ["-c", writeGoals, preferencesSuiteName.hasSuffix(".plist") ? String(preferencesSuiteName.dropLast(6)) : preferencesSuiteName,
                                              "playhouse.codex.goal-achievement-timeline.\(taskID.uppercased())", entriesJSON])
        try relaunchApp()
        _ = try waitFor("board-title", timeout: .seconds(30))

        func boundaries(_ history: [String: Any]) -> [String] {
            ((history["providerBoundaries"] as? [[String: Any]]) ?? []).map { "\($0["provider"] ?? "")|\($0["afterMessageID"] ?? "")" }
        }
        let full = try cli(["conversation", "history", taskID])
        let messages = try unwrap(full["messages"] as? [[String: Any]], "the messages")
        let anchorIndex = try unwrap(messages.firstIndex { $0["id"] as? String == anchor }, "the anchor message")
        try assert(messages[anchorIndex + 1]["text"] as? String == "Long history user 11.", "The next question follows the anchor.")
        try assert(boundaries(full) == ["claude|\(anchor)"], "The undone switch pair leaves no dividers of its own: \(boundaries(full))")
        let newest = try cli(["conversation", "history", taskID, "--limit", "80"])
        try assert(!((newest["messages"] as? [[String: Any]]) ?? []).contains { $0["id"] as? String == anchor }, "The divider's message sits on the older page.")
        try assert(boundaries(newest) == ["claude|\(anchor)"], "The newest page keeps the divider: \(boundaries(newest))")

        try openTask(named: title)
        func claudeDividers() throws -> [AccessibleElement] { try queryAll("provider-boundary-claude") }
        func goalRow(_ summary: String) throws -> AccessibleElement? {
            try queryAll("goal-achieved-banner").first { $0.label == summary || $0.value == summary }
        }
        try waitUntil(timeout: .seconds(20), "Reopening renders the newest page's latest turn.") {
            guard let view = try self.query("conversation-scroll-view"), (view.value ?? "").hasPrefix("Showing latest") else { return false }
            return try self.query("assistant-message-item_long_history_assistant_60") != nil
        }
        let latestAnswer = try waitFor("assistant-message-item_long_history_assistant_60")
        let latestQuestion = try waitFor("user-message-item_long_history_user_60")
        try assert(try query("assistant-message-item_long_history_commentary_60") == nil, "The latest turn's commentary is folded.")
        var folded: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "A goal achievement after folded commentary is still shown.") { folded = try goalRow(foldedGoal); return folded != nil }
        let foldedRow = try unwrap(folded, "the folded goal row")
        try assert(latestQuestion.bottom <= foldedRow.top, "It follows the latest question.")
        try assert(foldedRow.bottom <= latestAnswer.top, "It sits above the answer, not after the newest message.")
        try assert(try claudeDividers().isEmpty, "A divider whose message is not loaded is not drawn.")
        try assert(try goalRow(olderGoal) == nil, "A goal achievement whose message is not loaded is not drawn.")
        try attach("Newest page without rows from older messages")

        try click(waitFor("message-composer", timeout: .seconds(15)))
        try type("Tell me a very short dog story.")
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("assistant-message-*", containing: "BISCUIT-7", timeout: .seconds(20))
        try waitUntil(timeout: .seconds(60), "The new turn settles.") { try self.noTurnIsRunning() }
        try assert(try claudeDividers().isEmpty, "A new message does not pull the older divider after it.")
        try assert(try goalRow(olderGoal) == nil, "A new message does not pull the older goal achievement after it.")
        try assert(boundaries(try cli(["conversation", "history", taskID])) == ["claude|\(anchor)"], "The divider stays after its message.")
        try attach("New message without rows from older messages below it")

        let divider = try unwrap(try scrollTranscriptUntilExists("provider-boundary-claude"), "Scrolling up loads the older page and shows the divider.")
        var codexAnswer: AccessibleElement?
        var nextQuestion: AccessibleElement?
        var older: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The divider's neighbours and goal achievement render with it.") {
            codexAnswer = try self.query("assistant-message-\(anchor)")
            nextQuestion = try self.query("user-message-item_long_history_user_11")
            older = try goalRow(olderGoal)
            return codexAnswer != nil && nextQuestion != nil && older != nil
        }
        let current = try unwrap(try query("provider-boundary-claude"), "the divider")
        _ = divider
        try assert(try unwrap(codexAnswer, "answer").bottom <= current.top, "The divider follows the last Codex message.")
        try assert(current.bottom <= (try unwrap(older, "goal")).top, "The goal achievement follows the divider recorded with it.")
        try assert(try unwrap(older, "goal").bottom <= (try unwrap(nextQuestion, "question")).top, "Both sit before the next question.")
        try assert(try claudeDividers().count == 1, "The undone switch pair adds no second divider.")
        try assert(try query("provider-boundary-codex") == nil, "No Switched to Codex divider is drawn for the undone switch.")
        try attach("Divider and goal achievement after the last Codex message")
        try attach("Conversation switched to Claude divider", elementID: "provider-boundary-claude")
    }

    /// Replaces the conversation's stored turns with sixty settled question-and-answer turns, the
    /// first `switchAfterTurn` in the Codex segment, then an undone switch pair stored on the same
    /// message and the rest in the Claude segment, the newest turn with folded commentary, as the
    /// macOS `seedLongHistory(_, switchAfterTurn:, latestCommentary: true)`.
    fileprivate func seedLongHistoryWithSwitch13(_ taskID: String, switchAfterTurn: Int) throws {
        let script = """
            import json, sqlite3, sys
            db = sqlite3.connect(sys.argv[1], timeout=30)
            key = sys.argv[2]
            switch_after = int(sys.argv[3])
            state = json.loads(db.execute("SELECT payload FROM conversation_state WHERE task_id = ?", (key,)).fetchone()[0])
            segments = state["segments"]
            segment = segments[-1]
            earlier = segments[-2]
            undone = []
            for source, ident in ((segment, "segment_undone_switch"), (earlier, "segment_undone_switch_back")):
                copy = dict(source)
                copy.update({"id": ident, "codexTurnIDs": [], "codexTurnModelIDs": {}})
                undone.append(copy)
            segments[len(segments) - 1:len(segments) - 1] = undone
            state["segments"] = segments
            db.execute("UPDATE conversation_state SET payload = ? WHERE task_id = ?", (json.dumps(state), key))
            for table in ("conversation_turns", "conversation_messages", "conversation_activities"):
                db.execute(f"DELETE FROM {table} WHERE task_id = ?", (key,))
            for index in range(1, 61):
                number = f"{index:02d}"
                turn = f"turn_long_history_{index}"
                turn_segment = earlier if index <= switch_after else segment
                db.execute("INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES (?, ?, ?, ?)", (key, turn, turn_segment["id"], index))
                rows = [(f"item_long_history_user_{index}", "user", f"Long history user {number}.")]
                if index == 60:
                    rows.append(("item_long_history_commentary_60", "commentary", "Long history commentary 60."))
                rows.append((f"item_long_history_assistant_{index}", "assistant", f"Long history assistant {number}."))
                for position, (mid, role, text) in enumerate(rows):
                    payload = {"id": mid, "role": "assistant" if role == "commentary" else role, "text": text, "turnID": turn,
                               "imageDataURLs": [], "provider": turn_segment["provider"]}
                    if role != "user": payload["phase"] = "commentary" if role == "commentary" else "final_answer"
                    db.execute("INSERT INTO conversation_messages (task_id, turn_id, id, position, payload) VALUES (?, ?, ?, ?, ?)",
                               (key, turn, mid, position, json.dumps(payload)))
            db.commit()
            """
        _ = try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, taskID.uppercased(), String(switchAfterTurn)])
    }

    // case-contract: test_codex_standalone_chat_resume_recovers_page_history | A Codex standalone chat page keeps its own thread: after a provider restart, a send on the page resumes that thread without page context. If Codex then reports that it no longer has the page's thread, Playhouse starts a new Codex thread, saves it as the page's provider session, and sends only that page's turns from Playhouse's stored chat pages as context together with the new prompt, never an earlier page's turns or the new prompt itself; the replacement is recorded in diagnostics, the next send on the page continues on the new thread without context, and the page keeps every turn in fresh CLI/XPC reads and the visible chat.
    func test_codex_standalone_chat_resume_recovers_page_history() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat(provider: "codex")
        func activePage() throws -> [String: Any] {
            try unwrap(restartChatStatus(environment)?["activePage"] as? [String: Any], "the active page")
        }
        func send(_ text: String, newTitle: String? = nil) throws -> [String: Any] {
            _ = try sendFiledRestartChatTurn(executable, text, newTitle: newTitle, environment: environment)
            let ready = try String(contentsOfFile: executable + ".reattach-ready", encoding: .utf8)
            return try unwrap(try JSONSerialization.jsonObject(with: Data(ready.utf8)) as? [String: Any], "the turn's record")
        }

        _ = try send("Name a moon of Mars.")
        let earlierPageID = try unwrap(try activePage()["id"] as? String, "the first page")
        _ = try send("Tell me about volcanoes.", newTitle: "Volcanoes")
        try waitUntil(timeout: .seconds(20), "The new page's separator shows.") { self.chatPageSeparatorIsVisible("Volcanoes") }
        let pageID = try unwrap(try activePage()["id"] as? String, "the second page")
        try assert(pageID != earlierPageID, "The title opened a new page.")
        let seeded = try send("What about lava?")
        let pageThread = try unwrap(try activePage()["providerSessionID"] as? String, "the page's thread")
        try assert(seeded["threadId"] as? String == pageThread, "The page's first turn starts the page's own thread.")

        // A working resume after a restart keeps the page's thread and sends no page context.
        let serverBefore = agentManifest(kind: "codex", service: environment)?.manifest["process"] as? NSDictionary
        try assert(serverBefore != nil, "The chat's turns run on a shared Codex app-server.")
        try restartFixtureProvider13(URL(fileURLWithPath: executable))
        let normal = try send("Continue normally.")
        let serverAfter = try unwrap(agentManifest(kind: "codex", service: environment)?.manifest["process"] as? NSDictionary, "the new app-server")
        try assert(serverAfter != serverBefore, "The send after a provider restart runs on a new app-server, which has to resume the page's thread.")
        try assert(normal["threadId"] as? String == pageThread, "A working resume keeps the page's thread.")
        try assert(!(normal["text"] as? String ?? "").contains("<playhouse-handoff-context>"), "A working resume must not receive the page again.")

        try restartFixtureProvider13(URL(fileURLWithPath: executable))
        let missing = executable + ".missing-thread"
        try Data("Playhouse test owns this missing-thread trigger.\n".utf8).write(to: URL(fileURLWithPath: missing))
        let recovered = try send("What happened earlier?")
        try assert(!FileManager.default.fileExists(atPath: missing), "Codex should have been asked to resume the page's missing thread.")
        let replacement = try activePage()
        try assert(replacement["id"] as? String == pageID, "The page stays the same.")
        let replacementThread = try unwrap(replacement["providerSessionID"] as? String, "the replacement thread")
        try assert(replacementThread != pageThread, "The page's missing thread is replaced by a new one saved on the page.")
        try assert(recovered["threadId"] as? String == replacementThread, "The recovered turn runs on the replacement.")
        let prompt = try unwrap(recovered["text"] as? String, "the recovery prompt")
        try assert(prompt.contains("<playhouse-handoff-context>"), "The new thread receives the page's context.")
        for earlier in ["Tell me about volcanoes.", "What about lava?", "Continue normally.", "After restart."] {
            try assert(prompt.contains(earlier), "The new thread receives the page's own turn \(earlier).")
        }
        try assert(!prompt.contains("Name a moon of Mars."), "An earlier page's turns never reach this page's thread.")
        try assert(!prompt.contains("User: What happened earlier?"), "The new prompt is not repeated inside its own context.")
        try assert(prompt.hasSuffix("What happened earlier?"), "It ends with the new prompt.")
        let replaced = try diagnosticEvents().filter {
            $0["event"] as? String == "conversation.thread.replaced_missing" && $0["taskID"] as? String == chatID
        }
        try assert(replaced.map { [$0["provider"] as? String, $0["missingThreadID"] as? String, $0["threadID"] as? String] }
                   == [["codex", pageThread, replacementThread]], "The replacement is recorded in diagnostics: \(replaced)")
        try waitUntil(timeout: .seconds(20), "The chat shows the user's own prompt under its page's earlier turns.") {
            self.chatTranscriptShows13("What happened earlier?", after: "Continue normally.")
        }
        try assert(!transcriptContains("<playhouse-handoff-context>"), "The chat does not show the context sent with it.")
        try attach("Codex chat page thread replaced after it went missing")

        let following = try send("And after that?")
        try assert(following["threadId"] as? String == replacementThread, "The next send continues on the new thread.")
        try assert(!(following["text"] as? String ?? "").contains("<playhouse-handoff-context>"), "The replacement thread already has the page.")
        try assert(restartChatPageTexts(pageID, environment: environment).filter { $0 != "Before restart." && $0 != "After restart." }
                   == ["Tell me about volcanoes.", "What about lava?", "Continue normally.", "What happened earlier?", "And after that?"],
                   "The page keeps every turn, with the user's own prompts.")
        try assert(restartChatPageTexts(earlierPageID, environment: environment) == ["Name a moon of Mars.", "Before restart.", "After restart."],
                   "The earlier page keeps its turns.")

        try relaunchApp(environmentOverrides: environment)
        try openStandaloneChatSidebar()
        // The relaunched chat opens on its newest turn; earlier turns load as the reader scrolls up.
        try waitUntil(timeout: .seconds(20), "The newest prompt shows.") { try self.transcriptMessage("And after that?") != nil }
        for (prompt, earlier) in [("What happened earlier?", "Continue normally."), ("And after that?", "What happened earlier?")] {
            try assert(try transcriptScan { self.chatTranscriptShows13(prompt, after: earlier) },
                       "\(prompt) should remain under its page after a relaunch.")
        }
        try attach("Codex chat page keeps every turn after a relaunch")
    }

    /// Whether a message containing `text` shows below one containing `earlier` with no page
    /// separator between them, as the macOS `chatTranscriptShows(_:after:)`.
    fileprivate func chatTranscriptShows13(_ text: String, after earlier: String) -> Bool {
        guard let earlierFrame = ((try? transcriptBubbles(containing: earlier)) ?? []).first,
              let frame = ((try? transcriptBubbles(containing: text)) ?? []).first(where: { $0.top > earlierFrame.top })
        else { return false }
        return !((try? queryAll("chat-page-separator")) ?? []).contains { $0.top > earlierFrame.top && $0.top < frame.top }
    }

    // case-contract: test_standalone_chat_stays_loaded_behind_open_task | With the standalone chat sidebar open on a chat longer than one history window (the CLI's newest window holds 80 of its 100 messages, with 20 earlier), scrolled up so its earlier messages have loaded, opening a board task hides the chat behind the task's conversation instead of removing it: it is invisible, unclickable and out of accessibility, so only the task's transcript and composer are found (the board behind the task is out of accessibility too: its task card isn't found), and typing goes to the task's composer, never the hidden chat's. Going back to the board shows its cards again and the chat at once with the same rendered messages and scroll position, never Loading conversation history, because it was neither rebuilt nor read again. Opening the task doesn't rebuild the covered board as a whole, nor does a task added while it is covered (macOS records no board.built_while_covered), and the board's shortcuts are off as if it were gone: the Done archive's opens no archive, then or on going back; going back shows the added task's card, and fresh CLI task lists include it beside the covering task. Going back tears the task's conversation down once, after the board shows (its composer records disappeared once, and not before). A chat turn that completes while a task is open lands in the chat's history, not the task's (the chat's newest window ends with its reply and the task's history stays empty), and shows in the chat on going back. Fresh CLI task lists still include the board task and exclude the standalone chat. Keeping the chat mounted is Playhouse-owned presentation shared by Claude and Codex, so one representative provider (Claude) covers the case.
    func test_standalone_chat_stays_loaded_behind_open_task() throws {
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-chat-behind-task")
        claudeFixtureExecutable = claude.path
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "the chat ID")
        // Four long pages: more messages than the chat's first history window holds.
        for title in ["Fjords", "Glaciers", "Harbor", "Icebergs"] {
            _ = try runCLI(["conversation", "send", chatID, "--message", "anchor-page:\(title):24"])
        }
        let task = try unwrap(try cli(
            ["task", "create", "--title", "Covers the loaded chat", "--prompt", "Fixture task description.", "--repo", fixture.primary.path]
        ), "the task")
        let taskID = try unwrap(task["id"] as? String, "the task ID")

        try launchApp(defaultParent: nil)
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        func transcriptValue() throws -> String { try query("conversation-scroll-view")?.value ?? "" }
        func renderedCount() throws -> Int { try transcriptValue().split(separator: " ").compactMap { Int($0) }.first ?? 0 }
        func chatHistoryReads() throws -> [[String: Any]] {
            try diagnosticEvents().filter {
                $0["event"] as? String == "conversation.history.read" && $0["taskID"] as? String == chatID.uppercased()
            }
        }
        try waitUntil(timeout: .seconds(15), "The chat opens on its newest window: \(try transcriptValue())") {
            try transcriptValue().hasPrefix("Showing latest ") && renderedCount() > 0
        }
        let firstWindow = try renderedCount()
        // The accessibility count excludes the newest completed turn's collapsed progress rows.
        // The daemon records the stored window and its full earlier count.
        try assert(try chatHistoryReads().contains {
            $0["returnedMessageCount"] as? String == "80" && $0["earlierMessageCount"] as? String == "20"
        }, "The initial window reads the latest 80 of 100 stored messages.")

        // Scrolling up loads the earlier messages: state that only the open view holds.
        try assert(try scrollTranscriptUntilExists("assistant-message-*", containing: "Fjords reply 3.") != nil, "Scrolling up should load the chat's earliest page.")
        try waitUntil(timeout: .seconds(5), "The earlier messages join the rendered transcript: \(try transcriptValue())") { try renderedCount() > firstWindow }
        let loadedValue = try transcriptValue()
        let chatComposer = try waitFor("message-composer", timeout: .seconds(5))
        try click(chatComposer)
        let chatFrame = try waitFor("chat-sidebar")
        try attach("Chat scrolled up to its earliest page, composer focused")
        func boardAppearances() throws -> Int {
            try diagnosticEvents().filter { $0["event"] as? String == "board.columns.appeared" }.count
        }
        let initialAppearances = try boardAppearances()
        try assert(initialAppearances > 0, "The board columns appeared before navigation.")
        let historyBeforeOpeningTask = try chatHistoryReads()
        try assert(historyBeforeOpeningTask.contains { $0["beforeMessageProvided"] as? String == "true" }, "Scrolling up read an earlier history page.")

        _ = try waitFor("task-card-\(taskID.uppercased())", timeout: .seconds(10))
        // Read the settled position immediately before navigation, relative to the scroll viewport.
        func earlyReplyOffset() throws -> Int {
            let reply = try unwrap(try query("assistant-message-*", containing: "Fjords reply 3."), "the early reply")
            return reply.top - (try waitFor("conversation-scroll-view")).top
        }
        let offsetBefore = try earlyReplyOffset()
        try clickTaskCardTitle(taskID: taskID)
        _ = try waitFor("task-view-title", timeout: .seconds(10))
        try waitForAbsence("chat-sidebar", timeout: .seconds(5))
        try assert(try transcriptMessage("Fjords reply 3.") == nil, "The hidden chat's messages are out of accessibility too.")
        try assert(try query("chat-page-anchors-handle") == nil, "No control of the hidden chat can be reached.")
        try waitUntil(timeout: .seconds(5), "Only the task's transcript and composer are found.") {
            try self.queryAll("conversation-scroll-view").count == 1 && self.queryAll("message-composer").count == 1
        }
        try assert(try query("task-card-\(taskID.uppercased())") == nil, "The board behind the task is out of accessibility too: its task card isn't found.")
        // The task's composer lies partly under where the chat is drawn, so a click there reaching
        // it shows the hidden chat takes no clicks, and the keyboard the chat had goes to the task.
        let taskComposer = try waitForStableFrame("message-composer", timeout: .seconds(15))
        let underLeft = max(taskComposer.left, chatFrame.left), underRight = min(taskComposer.right, chatFrame.right)
        let underTop = max(taskComposer.top, chatFrame.top), underBottom = min(taskComposer.bottom, chatFrame.bottom)
        try assert(underRight > underLeft && underBottom > underTop,
                   "The task's composer lies under the hidden chat: composer=\(taskComposer.bounds), chat=\(chatFrame.bounds)")
        try click(atScreenX: (underLeft + underRight) / 2, y: (underTop + underBottom) / 2)
        try type("Typed into the task.")
        try waitUntil(timeout: .seconds(5), "Typing reaches the task's composer.") {
            (try self.query("message-composer")?.text ?? "").contains("Typed into the task.")
        }
        try attach("Task open with the chat hidden behind it")

        // The covered board isn't rebuilt while the task is open, even when its tasks change, and
        // its shortcuts are off as if it were gone: the Done archive's doesn't open it, now or on going back.
        // GTK's replacing page keeps the board its own way (macOS records board.built_while_covered
        // should it rebuild the covered board); here the board catching up on going back is checked.
        let addedWhileCovered = try unwrap(try cli(
            ["task", "create", "--title", "Added behind the task", "--prompt", "Fixture task description.", "--repo", fixture.primary.path]
        ), "the task added while covered")
        let addedWhileCoveredID = try unwrap(addedWhileCovered["id"] as? String, "the added task's ID")
        try keys("ctrl+shift+d")
        Thread.sleep(forTimeInterval: 2)
        try assert(try query("done-archive-panel") == nil, "The covered board's Done archive shortcut does nothing.")
        try assert(try diagnosticEvents().filter { $0["event"] as? String == "board.built_while_covered" }.isEmpty,
                   "Opening a task, and a task added meanwhile, never rebuild the covered board.")

        func taskConversationTeardowns() throws -> Int {
            try diagnosticEvents().filter {
                $0["event"] as? String == "composer.draft" && $0["action"] as? String == "disappeared"
                    && $0["origin"] as? String == "view" && ($0["taskID"] as? String)?.uppercased() == taskID.uppercased()
            }.count
        }
        try assert(try taskConversationTeardowns() == 0, "The open task's conversation is still mounted.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(5))
        _ = try waitFor("task-card-\(taskID.uppercased())", timeout: .seconds(5))
        // The closing conversation is torn down once on going back.
        try waitUntil(timeout: .seconds(5), "Going back tears the task's conversation down once.") { try taskConversationTeardowns() == 1 }
        _ = try waitFor("task-card-\(addedWhileCoveredID.uppercased())", timeout: .seconds(5))
        Thread.sleep(forTimeInterval: 1)
        try assert(try query("done-archive-panel") == nil, "The shortcut pressed while covered didn't open the Done archive behind the task.")
        // Read at once: a rebuilt chat would be reading its history, then show only its newest window.
        try assert(try transcriptValue() == loadedValue, "The chat shows the same rendered messages, without loading again.")
        try assert(try transcriptValue() != "Loading conversation history", "No loading shows in the chat.")
        try assert(try transcriptMessage("Fjords reply 3.") != nil, "The earlier messages are still rendered.")
        try assert(abs(try earlyReplyOffset() - offsetBefore) <= 2, "The chat keeps its scroll position within its viewport.")
        let chatDraft = try waitFor("message-composer").text ?? ""
        try assert(!chatDraft.contains("Typed into the task."), "No typing reached the hidden chat: \(chatDraft)")
        try assert(try chatHistoryReads().count == historyBeforeOpeningTask.count, "Switching to a task and back issues no chat history request.")
        try assert(try boardAppearances() == initialAppearances, "Back should reveal the mounted board without rebuilding its columns.")
        try attach("Back on the board, the chat as it was left")

        // A chat turn that completes while a task is open shows on going back.
        try clickTaskCardTitle(taskID: taskID)
        _ = try waitFor("task-view-title", timeout: .seconds(10))
        _ = try runCLI(["conversation", "send", chatID, "--message", "anchor-page:Late-tide:1"])
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(5))
        try assert(try transcriptValue() != "Loading conversation history", "The chat shows without reading its history again.")
        try waitUntil(timeout: .seconds(5), "The chat has the reply that completed while it was hidden: \(try transcriptValue())") {
            try transcriptValue().hasSuffix("of 102 messages")
        }
        try assert(try scrollTranscriptUntilExists("assistant-message-*", containing: "Late tide reply 1.") != nil, "The late reply shows in the chat.")
        try attach("Chat shows the reply that completed behind the task")
    }

    // case-contract: test_standalone_chat_page_labels_search | Above the standalone chat's page labels, a small search field narrows them to the pages whose titles contain its text, read from the whole chat rather than only the newest ten labels, matching case-insensitively and literally: `chat page list --title <text>` returns those pages newest first, its --limit counting matches, surrounding spaces ignored, message text not searched, % and _ matching only themselves, no match an empty list, blank text the same as no filter, and --title without a value invalid_argument. In the chat, the field sits just above the labels the handle slides out, inside their hovered area; typing filters the labels, including a page older than the labels first read, and clicking a match jumps to that page; while the field has the keyboard, unlocked labels stay out after the pointer leaves them. Text that matches nothing shows No matching pages, and the clear button, or Escape, restores every label. The search is Playhouse-owned and shared by Claude and Codex, so one representative provider (Claude) covers the case.
    func test_standalone_chat_page_labels_search() throws {
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-chat-page-search")
        claudeFixtureExecutable = claude.path
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "the chat ID")

        // The oldest page lies beyond the newest ten the labels read at first.
        let topics = ["Kyoto temples"] + (1...42).map { String(format: "Topic %02d", $0) } + ["Kyoto ramen", "Harbor"]
        for title in topics {
            _ = try runCLI(["conversation", "send", chatID, "--message", "anchor-page:\(title.replacingOccurrences(of: " ", with: "-")):1"])
        }
        let listed = try unwrap(try cli(["chat", "page", "list", "--limit", "100"])["pages"] as? [[String: Any]], "the pages")
        var pageIDs: [String: String] = [:]
        for page in listed where (page["messageCount"] as? Int ?? 0) > 0 {
            pageIDs[try unwrap(page["title"] as? String, "a title")] = try unwrap(page["id"] as? String, "an ID")
        }
        try assert(pageIDs.count == topics.count, "Each turn opens its own titled page: \(pageIDs.count)")

        try launchApp(defaultParent: nil)
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        try waitForConversationLoad()

        func label(_ title: String) throws -> AccessibleElement? { try query("chat-page-anchor-\(pageIDs[title] ?? "missing")") }
        func shownTitles() throws -> [String] {
            try queryAll("chat-page-anchor-*").sorted { $0.top < $1.top }.map(\.label)
        }
        func moveOffLabels() throws {
            let view = try waitFor("conversation-scroll-view")
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(view.left + view.width * 85 / 100), String(view.midY)])
        }
        func anchors() throws -> AccessibleElement? { try query("chat-page-anchors") }

        // The search sits just above the labels the handle slides out.
        let handle = try waitFor("chat-page-anchors-handle", timeout: .seconds(10))
        try assert(try query("chat-page-anchors-search") == nil, "The search folds away with the labels.")
        try hover(handle)
        try waitUntil(timeout: .seconds(5), "Hovering the handle shows the labels and their search.") {
            try anchors() != nil && self.query("chat-page-anchors-search") != nil
        }
        let search = try waitFor("chat-page-anchors-search")
        let column = try waitFor("chat-page-anchors")
        try assert(search.bottom <= column.top + 1, "The search sits above the labels: search=\(search.bounds), labels=\(column.bounds)")
        try assert(search.bottom > column.top - 12, "The search sits just above the labels: search=\(search.bounds), labels=\(column.bounds)")
        // The field's text starts after the magnifying glass at the labels' leading edge.
        try assert(search.left >= column.left - 1, "The search starts within the labels' column: search=\(search.bounds), labels=\(column.bounds)")
        // 6 points of padding, the glass at its SF Symbol's frame (11 points at 9) and 4 of spacing.
        try assert(search.left <= column.left + 22, "The search starts at the labels' leading edge: search=\(search.bounds), labels=\(column.bounds)")
        try assert(search.right <= column.right + 1, "The search is no wider than the labels.")
        try assert(try label("Kyoto temples") == nil, "The oldest page is not among the labels read first.")
        try assert(try label("Harbor") != nil, "The newest page's label shows.")
        // The search is inside the labels' hovered area: resting on it keeps unlocked labels out.
        try hover(search)
        Thread.sleep(forTimeInterval: 0.8)
        try assert(try anchors() != nil && query("chat-page-anchors-handle")?.value == "open", "Hovering the search keeps the labels out.")
        try attach("chat-page-labels-search-empty")
        try attachRegionScreenshot([search, column], named: "chat-page-labels-search-empty-closeup")

        // Typing narrows the labels to matching titles from the whole chat.
        try click(search)
        try type("kyoto")
        try waitUntil(timeout: .seconds(5), "The search shows only matching pages, oldest at the top; shown \(try shownTitles()).") {
            try shownTitles() == ["Kyoto temples", "Kyoto ramen"]
        }
        try assert(try query("chat-page-anchors-search-clear") != nil, "Typed text offers a clear button.")
        try attach("chat-page-labels-search-matches")
        try attachRegionScreenshot([try waitFor("chat-page-anchors-search"), try waitFor("chat-page-anchors")], named: "chat-page-labels-search-matches-closeup")

        // While the search has the keyboard, unlocked labels stay out after the pointer leaves.
        try moveOffLabels()
        Thread.sleep(forTimeInterval: 0.8)
        try assert(try anchors() != nil && query("chat-page-anchors-handle")?.value == "open", "Labels stay out while their search has the keyboard.")

        // A match jumps to its page, even one older than the labels first read.
        try click(try unwrap(try label("Kyoto temples"), "the Kyoto temples label"))
        let view = try waitFor("conversation-scroll-view")
        try waitUntil(timeout: .seconds(15), "Clicking a match shows its page from its first message.") {
            guard let separator = self.chatPageSeparators("Kyoto temples").first else { return false }
            return separator.top - view.top < 80
        }
        try assert((try waitFor("conversation-scroll-view").value ?? "").hasPrefix("Showing earlier"), "The transcript shows an earlier page: \(String(describing: try query("conversation-scroll-view")?.value))")

        // Text that matches nothing says so; clearing shows every label again.
        try hover(waitFor("chat-page-anchors-handle"))
        _ = try waitFor("chat-page-anchors-search", timeout: .seconds(5))
        try click(waitFor("chat-page-anchors-search"))
        try type(" zzz")
        try waitUntil(timeout: .seconds(5), "Text matching no title shows No matching pages; shown \(try shownTitles()).") {
            try self.query("chat-page-anchors-no-matches") != nil && shownTitles().isEmpty
        }
        try attach("chat-page-labels-search-no-matches")
        try attachRegionScreenshot([try waitFor("chat-page-anchors-search"), try waitFor("chat-page-anchors")], named: "chat-page-labels-search-no-matches-closeup")
        try click(waitFor("chat-page-anchors-search-clear"))
        try waitUntil(timeout: .seconds(5), "Clearing restores every label.") {
            try self.query("chat-page-anchors-no-matches") == nil && label("Harbor") != nil && self.query("chat-page-anchors-search-clear") == nil
        }
        try assert((try waitFor("chat-page-anchors-search").text ?? "").isEmpty || (try waitFor("chat-page-anchors-search").text) == (try waitFor("chat-page-anchors-search").placeholder), "Clearing empties the search.")

        // Escape clears too.
        try click(waitFor("chat-page-anchors-search"))
        try type("ramen")
        try waitUntil(timeout: .seconds(5), "shown \(try shownTitles())") { try shownTitles() == ["Kyoto ramen"] }
        try keys("Escape")
        try waitUntil(timeout: .seconds(5), "Escape restores every label.") { try label("Harbor") != nil && label("Topic 42") != nil }
        let cleared = try waitFor("chat-page-anchors-search")
        try assert((cleared.text ?? "").isEmpty || cleared.text == cleared.placeholder, "Escape empties the search: \(String(describing: cleared.text)).")
        try assert(try query("chat-page-anchors-search-clear") == nil, "An empty search offers no clear button.")
    }

    // case-contract: test_standalone_chat_page_anchors_jump_and_recall | The standalone chat's pages can be read one at a time: `conversation history --page <page-id> --limit N` returns the window that starts at that page's first message, with earlierMessageCount and laterMessageCount telling how much of the chat lies before and after it, and `--after <message-id>` continues the window forward, so jumping to an old page reads only that page's window rather than every page around it. The windows match the same slices of the full history; an unknown page or message is not_found, combining --before, --after and --page is invalid_argument, and --page on a board task is invalid_argument. In the chat, a compact column of page labels left of the transcript, centered on its height, lists the pages by title (long titles truncated), newest at the bottom, well apart, at most 10 in view at a time with no scroll bar, reading only the 10 newest labels at first and older ones, 10 at a time, only as the column is scrolled up, and shown as soon as the chat opens without waiting for the provider's model list, with the store's pages indexed by chat and age so reading the newest few never sorts the whole chat; clicking a label shows that page from its first message with only its window loaded (the transcript reports Showing earlier), scrolling down loads the following messages, the label of the page at the top of the transcript is marked current, and Latest returns to the newest messages, as does the Jump to bottom arrow centered below the labels, from an earlier page or after scrolling up the newest messages, at once and without the labels moving off the transcript's middle. Unlocked, which is the default, the labels are folded into a long thin handle at the transcript's leading edge halfway down it, and the messages keep their width: a quick pass over the handle leaves the labels folded, and resting the pointer on it slides the labels out and pushes the messages right without narrowing them, widening the chat sidebar by the labels' room, which pushes the board's columns right, instead of reflowing the messages' text, the handle's target reaches the chat's leading edge, so with the chat against the main board sidebar's border, a pointer pushed against that border beside the handle slides them out too, they stay out as the pointer moves from the handle onto them, and moving the pointer off them folds them back in, once, even when the pointer rests beside them where the folding labels pass. The handle stays beside the open labels, thicker, under a small open lock icon that is absent while they are folded, and clicking it locks them open after the pointer leaves, closing the lock while the handle keeps its color, which persists across a relaunch; clicking it again unlocks them, opening the lock, so they fold back into the handle when the pointer leaves; agent replies end at the same right edge as the user's messages. A page separator's Recall button, with a hint that it references that conversation, returns to the bottom of the chat and shows Recalling <title> in the composer; the next message carries that page into the turn through the provider-neutral context-page seeding (the CLI's --context-page), and the indication can be removed and clears after sending. Page windows, labels and recall are Playhouse-owned and shared by Claude and Codex, so one representative provider (Claude) covers the case.
    func test_standalone_chat_page_anchors_jump_and_recall() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-chat-page-anchors")
        claudeFixtureExecutable = executable.path
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "the chat ID")

        // Forty-two short pages, then three long ones: more pages than the labels read at
        // once, and more messages than the transcript loads at once.
        let longTitle = "Deep ocean currents and the thermohaline circulation"
        let topics = (1...42).map { (String(format: "Topic %02d", $0), 1) } + [(longTitle, 19), ("Glaciers", 19), ("Harbor", 19)]
        for (title, replies) in topics {
            _ = try runCLI(["conversation", "send", chatID, "--message", "anchor-page:\(title.replacingOccurrences(of: " ", with: "-")):\(replies)"])
        }
        let listed = try unwrap(try cli(["chat", "page", "list", "--limit", "100"])["pages"] as? [[String: Any]], "the pages")
        var pageIDs: [String: String] = [:]
        for page in listed where (page["messageCount"] as? Int ?? 0) > 0 {
            pageIDs[try unwrap(page["title"] as? String, "a title")] = try unwrap(page["id"] as? String, "an ID")
        }
        try assert(pageIDs.count == 45, "Each turn opens its own titled page: \(pageIDs.count)")

        // A cold start's model list can take seconds; this one takes 8. The chat's pages are
        // read without waiting for it.
        let modelsDelay = URL(fileURLWithPath: executable.path + ".models-delay")
        try Data().write(to: modelsDelay)
        try launchApp(defaultParent: nil)
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        try waitForConversationLoad()

        func scrollView() throws -> AccessibleElement { try waitFor("conversation-scroll-view") }
        func anchors() throws -> AccessibleElement? { try query("chat-page-anchors") }
        func label(_ title: String) throws -> AccessibleElement? { try query("chat-page-anchor-\(pageIDs[title] ?? "missing")") }
        func transcriptValue() throws -> String { try query("conversation-scroll-view")?.value ?? "" }
        func renderedCount(in value: String) -> Int { value.split(separator: " ").compactMap { Int($0) }.first ?? 0 }
        func renderedCount() throws -> Int { try renderedCount(in: transcriptValue()) }
        func currentLabelTitle() throws -> String? {
            let current = try queryAll("chat-page-anchor-*").filter { $0.value == "current" }
            return current.count == 1 ? current[0].label : nil
        }
        /// Scrolls the labels with the pointer resting at their middle.
        func scrollLabels(up clicks: Int) throws {
            let column = try waitFor("chat-page-anchors")
            try hover(column)
            try scroll(over: column, clicks: -clicks)
        }
        func labelAndColumn(_ title: String) throws -> (label: AccessibleElement?, column: AccessibleElement?) {
            let id = "chat-page-anchor-\(pageIDs[title] ?? "missing")"
            let elements = try queryEach([id, "chat-page-anchors"])
            return (elements[id], elements["chat-page-anchors"])
        }
        func labelIsReady(_ title: String) throws -> Bool {
            let (target, column) = try labelAndColumn(title)
            guard let target, let column else { return false }
            return target.top >= column.top && target.bottom <= column.bottom
        }
        /// Uses the label's position from the same accessibility snapshot as the viewport.
        /// A label with no row loaded yet is reached by paging toward the start.
        func revealLabel(_ title: String) throws -> AccessibleElement? {
            for fallback in [-3, 3] {
                for _ in 0..<24 {
                    let (target, column) = try labelAndColumn(title)
                    guard let column else { return nil }
                    if let target {
                        if target.top >= column.top && target.bottom <= column.bottom { return target }
                        let direction = target.midY < column.midY ? -1 : 1
                        let distance = abs(target.midY - column.midY)
                        try scroll(over: column, clicks: direction * min(8, max(1, distance / 100)))
                    } else {
                        try scroll(over: column, clicks: fallback)
                    }
                }
            }
            return nil
        }
        func jump(to title: String) throws {
            let target = try unwrap(try revealLabel(title), "The label for \(title) should be reachable by scrolling the labels.")
            try click(target)
            try waitUntil(timeout: .seconds(15), "Clicking \(title)'s label should mark it current and scroll to its first message.") {
                let view = try scrollView()
                let separatorIsAtTop = chatPageSeparators(title).contains {
                    $0.bottom > view.top && $0.top < view.top + 80
                }
                return try separatorIsAtTop && currentLabelTitle() == title
            }
        }
        func wideReply() throws -> AccessibleElement? { try queryAll("assistant-message-*", containing: "Harbor reply 19.").first { $0.label.hasPrefix("Harbor reply 19.") } }
        func replyInView() throws -> Bool {
            guard let reply = try wideReply(), let view = try query("conversation-scroll-view") else { return false }
            return reply.bottom > view.top && reply.top < view.bottom
        }
        func moveOffLabels() throws {
            let view = try scrollView()
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(view.left + view.width * 85 / 100), String(view.midY)])
        }
        /// The most saturated pixel across the middle of the handle's line: near zero for a gray
        /// line, high for one in the accent color.
        func lineSaturation(of handle: AccessibleElement) throws -> Double {
            let script = """
                import sys, colorsys
                from PIL import ImageGrab
                x, y, w, h = map(int, sys.argv[1:5])
                image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert("RGB")
                best = 0.0
                for px in range(image.width):
                    for py in range(max(0, image.height // 2 - 4), min(image.height, image.height // 2 + 5)):
                        r, g, b = [c / 255 for c in image.getpixel((px, py))]
                        best = max(best, max(r, g, b) - min(r, g, b))
                print(best)
                """
            let output = try command("/usr/bin/python3", ["-c", script] + handle.bounds.map(String.init))
            return Double(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        }

        // Unlocked by default, the labels fold into a thin handle halfway down the transcript's
        // leading edge, and the messages keep their width.
        let handle = try waitFor("chat-page-anchors-handle", timeout: .seconds(4))
        try? FileManager.default.removeItem(at: modelsDelay)
        func lock() throws -> AccessibleElement? { try query("chat-page-anchors-lock") }
        func handleValue() throws -> String? { try query("chat-page-anchors-handle")?.value }
        try assert(try lock() == nil, "The folded handle shows no lock.")
        try assert(try anchors() == nil, "Unlocked labels stay folded until the handle is hovered.")
        try assert(handle.value == "folded", "The handle starts folded: \(String(describing: handle.value))")
        try assert(handle.width <= 20, "The handle is thin.")
        try assert(abs(handle.height - 108) <= 2, "The handle is a long target: \(handle.bounds)")
        let view = try scrollView()
        try assert(handle.left - view.left < 40, "The handle sits at the transcript's leading edge.")
        try assert(abs(handle.midY - view.midY) <= 4, "The handle sits halfway down the transcript.")
        try assert(try scrollTranscriptUntilExists("assistant-message-*", containing: "Harbor reply 19.") != nil, "The newest page's last reply should be reachable.")
        let foldedReply = try unwrap(try wideReply(), "the newest reply")
        let foldedReplyLeft = foldedReply.left
        let foldedSidebarWidth = try waitFor("chat-sidebar").width
        let foldedColumnLeft = try waitFor("column-backlog").left
        let handleX = String(handle.midX)
        let aboveHandle = String(handle.top - 20)
        _ = try command("/usr/bin/xdotool", [
            "mousemove", handleX, aboveHandle, "mousemove", handleX, String(handle.midY),
            "sleep", "0.1", "mousemove", handleX, aboveHandle
        ])
        try assert(try handleValue() == "folded", "A quick pass over the handle leaves the titles folded.")
        Thread.sleep(forTimeInterval: 0.6)
        try assert(try anchors() == nil, "Leaving the handle cancels the pending reveal.")
        try attach("chat-page-anchors-folded-into-handle")
        try attach("chat-page-anchors-handle-folded-closeup", elementID: "chat-page-anchors-handle")

        // Hovering the handle slides the labels out beside it and pushes the messages right; the
        // handle stays, thicker, as the way to lock them. Leaving folds them.
        try hover(handle)
        try waitUntil(timeout: .seconds(5), "Hovering the handle slides the labels out and pushes the messages right; reply left \(foldedReplyLeft).") {
            guard try anchors() != nil, let reply = try wideReply() else { return false }
            return reply.left > foldedReplyLeft + 60
        }
        let openAnchors = try waitFor("chat-page-anchors")
        let pushed = try unwrap(try wideReply(), "the pushed reply")
        try assert(pushed.left > openAnchors.right, "The pushed messages start right of the labels.")
        // The labels push the chat aside rather than squeeze it: the sidebar widens into the board,
        // pushing its columns right, and the reply keeps its width and height, so its text did not reflow.
        // GTK reports the chat sidebar's accessible frame as the whole content area beside the main
        // sidebar, which never changes, so its widening reads from the board's columns moving right.
        var widened = ""
        do {
            try waitUntil(timeout: .seconds(5), "The open labels widen the chat sidebar and push the board's columns right.") {
                guard let sidebar = try self.query("chat-sidebar"), let column = try self.query("column-backlog") else { return false }
                widened = "sidebar \(foldedSidebarWidth) then \(sidebar.bounds), column left \(foldedColumnLeft) then \(column.left)"
                _ = sidebar; return column.left > foldedColumnLeft + 40
            }
        } catch {
            throw LinuxUITestFailure(message: "\(error.localizedDescription) \(widened)")
        }
        try assert(pushed.width == foldedReply.width || abs(pushed.width - foldedReply.width) <= 1, "The pushed reply keeps its width.")
        try assert(abs(pushed.height - foldedReply.height) <= 1, "The pushed reply's text does not reflow.")
        let openHandle = try waitFor("chat-page-anchors-handle")
        try assert(openHandle.value == "open", "The handle stays beside the open labels: \(String(describing: openHandle.value))")
        try assert(openHandle.label == "Lock chat pages open", "The handle's label: \(openHandle.label)")
        try assert(openHandle.right <= openAnchors.left + 1, "The handle sits left of the labels.")
        try assert(abs(openHandle.midY - openAnchors.midY) <= 4, "The handle stays centered on the labels.")
        let openLock = try waitFor("chat-page-anchors-lock", timeout: .seconds(2))
        try assert(openLock.value == "unlocked", "The lock shows open while the labels are unlocked.")
        try assert(openLock.bottom <= openHandle.midY - 32, "The lock sits above the handle's line.")
        try assert(openLock.top >= openHandle.top - 1, "The lock sits inside the handle's target.")
        try assert(abs(openLock.midX - openHandle.midX) <= 3, "The lock is centered over the handle.")
        try assert(try query("chat-page-anchors-pin") == nil, "The handle alone locks the labels; there is no separate pin.")
        Thread.sleep(forTimeInterval: 0.6)
        try assert(try anchors() != nil && handleValue() == "open", "Labels slid out under a still pointer stay open past the collapse grace.")
        try attach("chat-page-anchors-revealed-from-handle")
        try attach("chat-page-anchors-handle-open-closeup", elementID: "chat-page-anchors-handle")
        // Crossing from the handle onto the labels keeps them out, past the collapse grace.
        try hover(openAnchors)
        Thread.sleep(forTimeInterval: 0.6)
        try assert(try anchors() != nil && handleValue() == "open", "Labels stay open while the pointer moves from the handle onto them.")
        // Folding, the labels slide left across the strip beside them; a pointer resting there, off
        // the open labels, lets them fold without catching them and bringing them back out, over and over.
        try assert(openAnchors.top + 12 < openHandle.top, "The labels reach above the handle.")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(openHandle.midX), String(openAnchors.top + 12)])
        var foldStates: [String] = []
        func sampleFoldState() throws -> String {
            let value = try handleValue() ?? "?"
            if foldStates.last != value { foldStates.append(value) }
            return value
        }
        // A full AT-SPI read can take longer than the fold animation on a busy Docker host.
        // Allow that first observation before checking that the fold stays put.
        try waitUntil(timeout: .seconds(8), "Moving beside the labels folds them.") {
            try sampleFoldState() == "folded"
        }
        let foldStart = Date()
        while Date().timeIntervalSince(foldStart) < 3 { _ = try sampleFoldState() }
        try assert(Array(foldStates.drop(while: { $0 == "open" })) == ["folded"],
                   "Labels left with the pointer beside them fold once and stay folded; states \(foldStates).")
        try assert(try anchors() == nil, "The folded labels stay folded.")
        try hover(waitFor("chat-page-anchors-handle"))
        try waitUntil(timeout: .seconds(5), "The labels slide out again.") { try anchors() != nil && handleValue() == "open" }
        try hover(waitFor("chat-page-anchors"))
        try moveOffLabels()
        try waitUntil(timeout: .seconds(5), "Moving the pointer off the labels folds them back and returns the messages to their place.") {
            guard try anchors() == nil, try handleValue() == "folded", let reply = try wideReply() else { return false }
            return abs(reply.left - foldedReplyLeft) < 2
        }
        try waitUntil(timeout: .seconds(3), "Folded labels return the chat sidebar to its width and the board's columns to their place.") {
            guard let sidebar = try self.query("chat-sidebar"), let column = try self.query("column-backlog") else { return false }
            _ = sidebar; return abs(column.left - foldedColumnLeft) < 2
        }

        // The chat opens beside the board's main sidebar, and the handle's target reaches the chat's leading
        // edge, so a pointer pushed against the sidebar's border beside the handle still slides the labels out.
        let mainSidebar = try waitFor("name:Kanban sidebar")
        let chatSidebar = try waitFor("chat-sidebar")
        try assert(abs(chatSidebar.left - (mainSidebar.right + 1)) <= 2, "The chat sits against the main sidebar's border: \(chatSidebar.bounds) vs \(mainSidebar.bounds).")
        let foldedHandle = try waitFor("chat-page-anchors-handle")
        try assert(abs(foldedHandle.left - (try scrollView()).left) <= 1, "The handle's target reaches the transcript's leading edge.")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(chatSidebar.left), String(foldedHandle.midY)])
        // Waits for the slide to end, with the labels fully out beside the handle, before the screenshot.
        var edgeState = ""
        do {
            try waitUntil(timeout: .seconds(5), "A pointer at the chat's leading edge beside the handle slides the labels out.") {
                // The widened chat shows, as above, in the board's columns moving right.
                let column = try anchors(), handle = try self.query("chat-page-anchors-handle"), board = try self.query("column-backlog")
                edgeState = "labels \(column?.bounds ?? []) handle \(handle?.bounds ?? []) \(handle?.value ?? "nil") column left \(board?.left ?? -1)"
                guard let column, let handle, let board else { return false }
                return handle.value == "open" && board.left > foldedColumnLeft + 40 && column.left >= handle.right - 1
            }
        } catch {
            throw LinuxUITestFailure(message: "A pointer at the chat's leading edge beside the handle slides the labels out: \(edgeState); folded chat \(chatSidebar.bounds) handle \(foldedHandle.bounds).")
        }
        try attach("chat-page-anchors-revealed-from-chat-edge")
        try moveOffLabels()
        try waitUntil(timeout: .seconds(5), "Labels revealed from the chat's edge fold back when the pointer leaves.") { try anchors() == nil && handleValue() == "folded" }

        // Clicking the handle locks the labels open after the pointer leaves, and closes the lock above it.
        try hover(waitFor("chat-page-anchors-handle"))
        try waitUntil(timeout: .seconds(5), "The labels slide out.") { try anchors() != nil && handleValue() == "open" }
        // The handle settles beside the labels it slid out, then is pressed and released as a
        // person clicks: xdotool's instant click, sent as the labels finish sliding out, reached
        // the handle without activating it.
        let lockTarget = try waitForStableFrame("chat-page-anchors-handle")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(lockTarget.midX), String(lockTarget.midY)])
        Thread.sleep(forTimeInterval: 0.3)
        _ = try command("/usr/bin/xdotool", ["mousedown", "1"])
        Thread.sleep(forTimeInterval: 0.1)
        _ = try command("/usr/bin/xdotool", ["mouseup", "1"])
        try waitUntil(timeout: .seconds(5), "Clicking the handle locks the labels open.") { try handleValue() == "locked" }
        try assert(try waitFor("chat-page-anchors-handle").label == "Unlock chat pages", "The locked handle's label.")
        try moveOffLabels()
        Thread.sleep(forTimeInterval: 1.5)
        try assert(try anchors() != nil, "Locked labels stay open after the pointer leaves them.")
        try assert(try handleValue() == "locked", "The handle stays, marked locked, beside the locked labels.")
        try assert(try lock()?.value == "locked", "The lock above the handle closes when the labels are locked.")
        try assert(try lineSaturation(of: waitFor("chat-page-anchors-handle")) < 0.12, "The locked handle keeps its gray line; the lock alone marks it locked.")
        try attach("chat-page-anchors-locked-open")
        try attach("chat-page-anchors-handle-locked-closeup", elementID: "chat-page-anchors-handle")

        // The labels sit left of the transcript: newest pages only, compact, long titles cut.
        let column = try waitFor("chat-page-anchors", timeout: .seconds(10))
        try assert(column.value == "10 pages, older pages above", "Only the 10 newest pages' labels are read at first: \(String(describing: column.value))")
        // The newest turn's 18 earlier replies fold into its Worked for row, leaving 126 of the 144.
        try waitUntil(timeout: .seconds(10), "The transcript reports its newest window: \(try transcriptValue())") {
            try transcriptValue().hasPrefix("Showing latest ") && transcriptValue().hasSuffix(" of 126 messages")
        }
        try waitUntil(timeout: .seconds(5), "The newest pages' labels are in view.") { try label("Harbor") != nil && label(longTitle) != nil }
        try assert(try unwrap(try label("Harbor"), "Harbor").label == "Harbor", "A label is its page's title.")
        try assert(try unwrap(try label(longTitle), "long").label == longTitle, "A long title's label carries the whole title.")
        try assert(column.width <= 130, "The labels stay compact: \(column.bounds)")
        try assert(column.width >= 100, "The labels have room for a short title: \(column.bounds)")
        // A window tall enough that the 10 labels, not the transcript's height, bound the column. The Linux
        // test window is already taller than the 418 points 11 labels and the search need (the macOS case
        // drags the window's bottom edge down to get there).
        let tall = try scrollView()
        try assert(tall.height >= 418, "The transcript should have room for more than 10 labels; transcript height \(tall.height).")
        try assert(abs(column.midY - tall.midY) <= 4, "The labels sit halfway down the transcript.")
        func labelsInView() throws -> Int {
            guard let column = try anchors() else { return 0 }
            return try queryAll("chat-page-anchor-*").filter { $0.midY >= column.top && $0.midY <= column.bottom }.count
        }
        try assert(try labelsInView() == 10, "Exactly the 10 newest labels are in view: \(try labelsInView())")
        try assert(abs(column.height - 332) <= 3, "The column is as tall as 10 labels: \(column.bounds)")
        try assert(column.height < tall.height - 52 - 8, "The column stops at 10 labels with transcript height to spare.")
        try assert(try descendants(ofRole: "scroll bar", inside: "chat-page-anchors").isEmpty, "The labels scroll without a scroll bar.")
        let longLabel = try unwrap(try label(longTitle), "long")
        try assert(longLabel.right <= column.right + 1, "A long title is cut to the labels' width instead of running under the messages.")
        let harbor = try unwrap(try label("Harbor"), "Harbor")
        let glaciers = try unwrap(try label("Glaciers"), "Glaciers")
        try assert(abs(longLabel.height - harbor.height) <= 1, "A long title stays on one line, cut with an ellipsis.")
        try assert(abs((harbor.top - glaciers.bottom) - 20) <= 1, "Labels are well apart from each other, newest lowest: \(harbor.top - glaciers.bottom)")
        try assert(try label("Topic 03") == nil, "An older page has no label until the labels are scrolled up to it.")
        try waitUntil(timeout: .seconds(10), "The label of the page in view is marked; current=\(String(describing: try currentLabelTitle())).") { try currentLabelTitle() == "Harbor" }
        try assert(try query("chat-jump-to-latest") == nil, "No Latest while on the newest messages.")
        try assert(try anchors()?.value == "10 pages, older pages above", "Growing the window reads no more labels.")
        try attach("chat-page-anchors-newest-ten")
        try attach("chat-page-anchors-newest-ten-closeup", elementID: "chat-page-anchors")
        // Scrolling up past the oldest label read so far reads the next 10, and no more.
        try scrollLabels(up: 1)
        try waitUntil(timeout: .seconds(5), "Scrolling the labels up reads 10 older ones; labels \(String(describing: try anchors()?.value)).") {
            try anchors()?.value == "20 pages, older pages above"
        }
        Thread.sleep(forTimeInterval: 1)
        try assert(try anchors()?.value == "20 pages, older pages above", "One scroll reads one batch; labels \(String(describing: try anchors()?.value)).")
        // With 20 read, and the transcript room for 11, the column still holds at most 10.
        try assert(abs(try waitFor("chat-page-anchors").height - 332) <= 3, "With more labels read, the column stays as tall as 10 labels.")
        try assert(try labelsInView() <= 10, "At most 10 labels are in view with more read.")

        // Agent replies end where the user's messages end, which is the room the labels use.
        try assert(try scrollTranscriptUntilExists("assistant-message-*", containing: "Harbor reply 19.") != nil, "The newest page's last reply should be reachable.")
        let replyRight = try unwrap(try wideReply(), "the newest reply").right
        try assert(try unwrap(try wideReply(), "the newest reply").left > (try waitFor("chat-page-anchors")).right, "Messages start right of the labels.")
        try attach("chat-page-anchors-beside-latest-messages")
        try assert(try scrollTranscriptUntilExists("user-message-*", containing: "anchor-page:Harbor:19") != nil, "The newest page's question should be reachable.")
        let question = try unwrap(try queryAll("user-message-*", containing: "anchor-page:Harbor:19").first, "the question")
        try assert(abs(question.right - replyRight) < 60,
                   "A wrapped agent reply should reach the user's messages' right edge; question=\(question.bounds), reply right=\(replyRight).")

        // An old page is read on its own: the labels first read the older pages' titles.
        try jump(to: "Topic 03")
        try assert(try anchors()?.value == "45 pages", "Scrolling the labels up reads the older pages' labels: \(String(describing: try anchors()?.value))")
        try assert(try transcriptValue().hasPrefix("Showing earlier ") && transcriptValue().hasSuffix(" of 126 messages"), try transcriptValue())
        try assert(try renderedCount() <= 40, "A jump renders the page's own window, not the pages around it: \(try renderedCount())")
        try assert(transcriptContains("Topic 03 reply 1."), "The page's messages are shown.")
        try assert(!chatPageSeparatorIsVisible("Harbor"), "The newest page is not rendered below a page jumped to.")
        try assert(!chatPageSeparatorIsVisible("Topic 02"), "The page before it is not rendered until the reader scrolls up to it.")
        let latest = try unwrap(try query("chat-jump-to-latest"), "An earlier page offers a way back to the newest messages.")
        let newPageButton = try waitFor("new-chat-page-button")
        try assert(latest.bottom <= newPageButton.top, "Latest floats clear of the New page plus.")
        try attach("chat-page-anchors-jumped-to-old-page")

        // Scrolling on from there loads what follows, and the labels follow the transcript.
        let renderedAfterJump = try renderedCount()
        for _ in 0..<80 {
            let view = try scrollView()
            guard renderedCount(in: view.value ?? "") <= 44 else { break }
            try scroll(over: view, clicks: 8)
            // Let GTK finish handling the wheel before reading the next viewport.
            Thread.sleep(forTimeInterval: 0.5)
        }
        try assert(try renderedCount() > 44, "Scrolling down past the page's window should load the messages after it; rendered \(renderedAfterJump) then \(try renderedCount()).")
        try assert(try transcriptValue().hasPrefix("Showing earlier "), try transcriptValue())
        try waitUntil(timeout: .seconds(10), "The marked label follows the page at the top of the transcript; current=\(String(describing: try currentLabelTitle())).") {
            (try currentLabelTitle() ?? "Topic 03") > "Topic 03"
        }
        try attach("chat-page-anchors-scrolled-on-from-old-page")

        func labelIsInView(_ title: String) throws -> Bool { try labelIsReady(title) }
        try assert(try !labelIsInView("Harbor"), "With an old page in view, the newest page's label is scrolled out of the labels.")
        try click(waitFor("chat-jump-to-latest"))
        try waitUntil(timeout: .seconds(10), "Latest returns to the newest messages; transcript=\(try transcriptValue()).") {
            try transcriptValue().hasPrefix("Showing latest ") && self.query("chat-jump-to-latest") == nil
        }
        try waitUntil(timeout: .seconds(10), "The labels scroll by themselves to the page now in view; current=\(String(describing: try currentLabelTitle())).") {
            try currentLabelTitle() == "Harbor" && labelIsInView("Harbor")
        }
        try waitUntil(timeout: .seconds(10), "The newest reply is in view again.") { try replyInView() }

        // Below the labels, Jump to bottom takes an earlier page straight to the chat's end.
        let jumpToBottom = try waitFor("chat-page-anchors-jump-to-bottom")
        let labelColumn = try waitFor("chat-page-anchors")
        try assert(jumpToBottom.label == "Jump to bottom of chat", "The arrow's label: \(jumpToBottom.label)")
        try assert(jumpToBottom.top >= labelColumn.bottom, "The button sits below the labels.")
        try assert(jumpToBottom.top - labelColumn.bottom < 16, "The button sits right under the last label.")
        try assert(abs(jumpToBottom.midX - labelColumn.midX) <= 2, "The arrow is centered across the labels.")
        try assert(jumpToBottom.width <= 30, "The button is an arrow alone, without text.")
        try assert(jumpToBottom.bottom < (try scrollView()).bottom, "The button stays over the transcript.")
        try assert(abs(labelColumn.midY - (try scrollView()).midY) <= 4, "The button leaves the labels halfway down the transcript.")
        try jump(to: "Topic 40")
        try assert(try transcriptValue().hasPrefix("Showing earlier "), try transcriptValue())
        try assert(try !replyInView(), "An earlier page is in view, away from the bottom.")
        try attach("chat-page-anchors-jump-to-bottom-button")
        try attach("chat-page-anchors-labels-closeup", elementID: "chat-page-anchors")
        try attach("chat-page-anchors-jump-to-bottom-button-closeup", elementID: "chat-page-anchors-jump-to-bottom")
        try click(waitFor("chat-page-anchors-jump-to-bottom"))
        try waitUntil(timeout: .seconds(3), "Jump to bottom shows the chat's last reply at once; transcript=\(try transcriptValue()).") {
            try transcriptValue().hasPrefix("Showing latest ") && self.query("chat-jump-to-latest") == nil && replyInView()
        }
        try waitUntil(timeout: .seconds(10), "The newest page's label is marked again; current=\(String(describing: try currentLabelTitle())).") { try currentLabelTitle() == "Harbor" }
        try attach("chat-page-anchors-after-jump-to-bottom")
        // It also returns from the newest messages scrolled up, where Latest is not offered.
        try scroll(over: scrollView(), clicks: -60)
        for _ in 0..<5 {
            guard try replyInView() else { break }
            try scroll(over: scrollView(), clicks: -30)
        }
        try assert(try !replyInView(), "Scrolling up should take the last reply out of view.")
        try assert(try transcriptValue().hasPrefix("Showing latest "), try transcriptValue())
        try assert(try query("chat-jump-to-latest") == nil, "Latest is only offered on an earlier page.")
        try click(waitFor("chat-page-anchors-jump-to-bottom"))
        try waitUntil(timeout: .seconds(3), "Jump to bottom returns from the scrolled-up newest messages to the last reply at once; transcript=\(try transcriptValue()).") { try replyInView() }

        // A page whose messages are already loaded is shown without reading it again, and its
        // title offers Recall; the page the next message continues does not.
        let glaciersID = try unwrap(pageIDs["Glaciers"], "the Glaciers page")
        try jump(to: "Glaciers")
        try assert(try transcriptValue().hasPrefix("Showing earlier "), try transcriptValue())
        let recallGlaciers = try waitFor("chat-page-recall-\(glaciersID)", timeout: .seconds(5))
        try assert(recallGlaciers.label == "Recall this conversation", "An earlier page's title carries a Recall button: \(recallGlaciers.label)")
        let recallHint = recallGlaciers.help ?? recallGlaciers.value ?? ""
        try assert(recallHint.contains("Reference this conversation"), "Recall explains what the next message includes: \(recallHint)")
        try hover(recallGlaciers)
        Thread.sleep(forTimeInterval: 2)
        try attach("chat-page-recall-button-hint")
        try click(recallGlaciers)
        try waitUntil(timeout: .seconds(10), "Recall returns to the bottom of the chat and notes the page in the composer; transcript=\(try transcriptValue()).") {
            try self.query("composer-recalled-page-\(glaciersID)") != nil && transcriptValue().hasPrefix("Showing latest ") && self.query("chat-jump-to-latest") == nil
        }
        try assert(try waitFor("composer-recalled-page-\(glaciersID)").label == "Recalling Glaciers", "The composer's note names the page.")
        try waitUntil(timeout: .seconds(10), "The chat is at its newest reply.") { try replyInView() }
        try assert(try query("chat-page-recall-\(try unwrap(pageIDs["Harbor"], "Harbor"))") == nil, "The page being continued has nothing to recall.")
        try attach("chat-page-recalling-in-composer")
        try click(waitFor("composer-recalled-page-remove-\(glaciersID)"))
        try waitForAbsence("composer-recalled-page-\(glaciersID)", timeout: .seconds(5))

        // Recalling an old page sends it, and only it, with the next message.
        let topicID = try unwrap(pageIDs["Topic 03"], "the Topic 03 page")
        try jump(to: "Topic 03")
        // The jump reads the page's history and lays the transcript out again after it lands;
        // press Recall once it holds still, as XCUITest waits for a hittable, idle element.
        var recallTopic = try waitFor("chat-page-recall-\(topicID)", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Topic 03's Recall button should hold still") {
            let current = try self.waitFor("chat-page-recall-\(topicID)", timeout: .seconds(5))
            defer { recallTopic = current }
            return current.bounds == recallTopic.bounds
        }
        try hover(recallTopic)
        try click(waitFor("chat-page-recall-\(topicID)", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(10), "The recalled page is noted and the chat is at the bottom; \(try transcriptValue())") {
            try self.query("composer-recalled-page-\(topicID)") != nil && transcriptValue().hasPrefix("Showing latest ")
        }
        try assert(try waitFor("composer-recalled-page-\(topicID)").label == "Recalling Topic 03", "The composer's note names the page.")
        // The turn is held while it starts, so the transcript shows a turn running.
        let launchPause = URL(fileURLWithPath: executable.path + ".launch-pause")
        let launchReady = URL(fileURLWithPath: executable.path + ".launch-ready")
        let launchRelease = URL(fileURLWithPath: executable.path + ".launch-release")
        try Data("300\n".utf8).write(to: launchPause, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: launchPause)
            try? Data().write(to: launchRelease)
        }
        try click(waitFor("message-composer"))
        try type("What did we say before?")
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(30), "The recalling turn starts and is held.") { FileManager.default.fileExists(atPath: launchReady.path) }
        try waitForAbsence("composer-recalled-page-\(topicID)", timeout: .seconds(5))
        // While a turn runs, an earlier page offers no Recall; it does again once the turn settles.
        try jump(to: "Glaciers")
        try assert(try query("chat-page-recall-\(glaciersID)") == nil, "An earlier page offers no Recall while a turn runs.")
        try attach("chat-page-recall-hidden-while-turn-runs")
        try Data().write(to: launchRelease)
        try waitUntil(timeout: .seconds(60), "The recalling turn should finish.") {
            let turnRan = self.fixtureTurnCount(executable, containing: "What did we say before?") > 0
            let idle = try self.noTurnIsRunning()
            return turnRan && idle
        }
        try? FileManager.default.removeItem(at: launchPause)
        try jump(to: "Glaciers")
        _ = try waitFor("chat-page-recall-\(glaciersID)", timeout: .seconds(10))
        let historyData = try Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))
        let turns = try unwrap((try JSONSerialization.jsonObject(with: historyData) as? [String: Any])?["turns"] as? [[String: Any]], "the turns")
        // The page classifier's own turns quote the message too; the chat's turn is not one of them.
        let recalled = try unwrap(turns.compactMap { $0["userText"] as? String }
            .last { $0.hasSuffix("What did we say before?") && !$0.hasPrefix("Classify the latest user message") }, "the recalling turn")
        try assert(recalled.contains("anchor-page:Topic-03:1"), "The recalled page travels with the turn.")
        try assert(recalled.contains("Topic 03 reply 1."), "Its reply travels too.")
        try assert(!recalled.contains("Topic 04 reply 1."), "Only the recalled page is carried.")
        try assert(!recalled.contains("Glaciers reply 1."), "A page dropped from the composer is not carried.")

        // The lock persists across a relaunch; unlocked from the handle, the labels fold into it
        // once the pointer leaves them, and stay folded after a relaunch.
        try refreshStandaloneChatSidebar()
        try waitUntil(timeout: .seconds(10), "Locked labels stay open after a relaunch.") { try anchors() != nil && handleValue() == "locked" }
        try assert(try lock()?.value == "locked", "The lock stays closed after a relaunch.")
        try waitUntil(timeout: .seconds(5), "The newest labels show again.") { try label("Harbor") != nil }
        try click(waitFor("chat-page-anchors-handle"))
        try waitUntil(timeout: .seconds(5), "Clicking the locked handle unlocks the labels.") { try handleValue() == "open" }
        try assert(try waitFor("chat-page-anchors-handle").label == "Lock chat pages open", "The unlocked handle's label.")
        try waitUntil(timeout: .seconds(2), "Unlocking opens the lock above the handle.") { try lock()?.value == "unlocked" }
        try assert(try anchors() != nil, "Unlocking under the pointer leaves the labels open until it leaves them.")
        try moveOffLabels()
        try waitUntil(timeout: .seconds(5), "Unlocked labels fold back into the handle when the pointer leaves.") { try anchors() == nil && handleValue() == "folded" }
        try waitUntil(timeout: .seconds(2), "The lock goes with the folded labels.") { try lock() == nil }
        try attach("chat-page-anchors-unlocked-folded")
        try refreshStandaloneChatSidebar()
        try waitUntil(timeout: .seconds(10), "Unlocked labels stay folded into the handle after a relaunch.") { try handleValue() == "folded" }
        try assert(try anchors() == nil, "The labels stay folded after the relaunch.")
    }

    // @@NEW-CASES@@
}

extension LinuxUIFixture {
    static let cases13: [String: LinuxUICase] = [
        "test_claude_resume_recovers_visible_history": { try $0.test_claude_resume_recovers_visible_history() },
        "test_codex_resume_recovers_visible_history": { try $0.test_codex_resume_recovers_visible_history() },
        "test_claude_answer_stays_final_around_outcome_report": { try $0.test_claude_answer_stays_final_around_outcome_report() },
        "test_conversation_provider_switch_hands_pending_async_answer_to_new_provider": { try $0.test_conversation_provider_switch_hands_pending_async_answer_to_new_provider() },
        "test_transcript_rows_stay_with_older_messages": { try $0.test_transcript_rows_stay_with_older_messages() },
        "test_codex_standalone_chat_resume_recovers_page_history": { try $0.test_codex_standalone_chat_resume_recovers_page_history() },
        "test_standalone_chat_stays_loaded_behind_open_task": { try $0.test_standalone_chat_stays_loaded_behind_open_task() },
        "test_standalone_chat_page_labels_search": { try $0.test_standalone_chat_page_labels_search() },
        "test_standalone_chat_page_anchors_jump_and_recall": { try $0.test_standalone_chat_page_anchors_jump_and_recall() },
        // @@NEW-TABLE@@
        "test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary": { try $0.test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary() },
    ]
}
