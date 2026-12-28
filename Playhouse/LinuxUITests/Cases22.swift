import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases22.swift.
extension LinuxUIFixture {
    // case-contract: test_claude_settles_turn_after_consumed_wake_notification | When Claude Code starts the provider turn that would deliver a finished background task's notification and then says nothing at all, Playhouse settles that turn on its own instead of leaving it open and the task In Progress forever: a follow-up queued while the turn was still parked stays queued through the silent wake, the send finishes and the task reaches Review, and that follow-up is then delivered in its own turn rather than stranded in the queue. A woken turn that is alive and merely slow to speak is not cut off by that backstop: it stays quiet past the grace a consumed notification gets and still ends the turn on its own answer.
    func test_claude_settles_turn_after_consumed_wake_notification() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-consumed-wake")
        try writeMarker(executable, "consumed-wake-pause", "")
        defer {
            try? writeMarker(executable, "consumed-wake-release", "Release the consumed-wake fixture pause.\n")
            try? FileManager.default.removeItem(atPath: executable.path + ".consumed-wake-pause")
        }
        // Short graces keep the case inside the runner's time allowance; which silence settles
        // the turn and which one waits for Claude does not depend on their lengths.
        let graceEnvironment = [
            "PLAYHOUSE_E2E_CLAUDE_WAKE_GRACE_SECONDS": "4",
            "PLAYHOUSE_E2E_CLAUDE_WOKEN_SILENCE_GRACE_SECONDS": "24",
            "PLAYHOUSE_E2E_CLAUDE_SLOW_WOKEN_SILENCE_SECONDS": "8",
        ]
        let taskID = try createLaunchTask(title: "Claude consumed wake", provider: "claude")
        let slowTaskID = try createLaunchTask(title: "Claude slow woken turn", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: graceEnvironment)
        try openTask(named: "Claude consumed wake")
        try typeAndSend("Park a shell and then consumed wake notification.")
        try waitUntil(timeout: .seconds(20), "The fixture should park the turn after its result while the shell runs.") {
            self.markerExists(executable, "consumed-wake-ready")
        }
        _ = try waitFor("pause-response-button", timeout: .seconds(10))

        // The turn is still active, so this follow-up queues rather than sends; only a settled
        // turn can ever deliver it.
        let stranded = "Then tell the story of the VM run."
        try click(waitFor("message-composer"))
        try type(stranded)
        try click(waitFor("composer-queue-message-button"))
        let queuedID = try waitForQueuedMessage(taskID, text: stranded, "The follow-up should be queued behind the parked turn.")
        _ = try waitFor("queued-message-text-\(queuedID)", timeout: .seconds(10))

        try writeMarker(executable, "consumed-wake-release", "Release the consumed-wake fixture pause.\n")
        try waitUntil(timeout: .seconds(20), "The fixture should start the woken turn and then stay silent.") {
            self.markerExists(executable, "consumed-wake-woken")
        }
        try assert(try query("pause-response-button") != nil,
                   "The silently consumed wake leaves the turn active until Playhouse's own grace period settles it.")
        try assert(try query("queued-message-text-\(queuedID)") != nil, "A stranded turn takes no further input, so the follow-up is still waiting here.")
        try attach("Turn still active and the follow-up still queued after the silently consumed wake")

        // Only the woken-turn silence grace can end this turn, so wait past it.
        try waitForAbsence("pause-response-button", timeout: .seconds(60))
        try assert(transcriptContains("WAKE SHELL STARTED"), "Settling a stranded turn must keep the answer it already gave.")
        try attach("Playhouse settled the stranded turn by itself")

        try waitUntil(timeout: .seconds(60), "A follow-up queued while the turn was stranded must be delivered once Playhouse settles it.") {
            self.transcriptContains("BISCUIT-7")
        }
        try waitUntil(timeout: .seconds(30), "The delivered follow-up must leave the queue.") {
            !self.queuedMessages(taskID).contains { $0["id"] as? String == queuedID }
        }
        try waitForStatus(taskID, "Review", timeout: .seconds(60))
        try attach("Delivered follow-up answered and the task out of In Progress")

        // A woken turn that is alive and merely slow to speak must not be cut off by that same
        // backstop: it gets its own, far longer grace.
        try openTask(named: "Claude slow woken turn")
        try typeAndSend("Park a shell and then a slow woken turn.")
        try waitUntil(timeout: .seconds(30), "The fixture should announce the woken turn before going quiet.") {
            self.markerExists(executable, "slow-woken-announced")
        }
        // The fixture announces within moments of the send, so give the window a beat to draw
        // the active turn; the woken turn stays quiet for far longer than this.
        _ = try waitFor("pause-response-button", timeout: .seconds(5))
        try attach("Slow woken turn announced itself and is still the active turn while it stays quiet")
        try waitUntil(timeout: .seconds(60), "A woken turn quiet past the consumed-notification grace must still end on its own answer.") {
            self.transcriptContains("SLOW WOKEN HANDLED")
        }
        try waitForAbsence("pause-response-button", timeout: .seconds(30))
        try attach("Slow woken turn answered instead of being cut off by the backstop")
        try waitForStatus(slowTaskID, "Review", timeout: .seconds(60))
    }

    // case-contract: test_claude_stopping_outcome_decides_over_background_work | A Claude turn that reports completed and then leaves a background shell running, a dev server, settles in Review as soon as Claude's result arrives, without waiting for a notification that never comes and without a recovery prompt. A completed outcome reported while a background agent is still running does not settle the turn: the task stays In Progress while the agent runs, and when the woken parent turn then does more work and ends without a new report, the earlier outcome is treated as stale, so the task does not reach Review; Playhouse sends exactly one recovery prompt and the outcome reported in it places the task in Waiting Response. When Claude Code starts the woken turn for a finished background shell and then stays silent, with no outcome reported and no queued follow-up, Playhouse's backstop ends the wait and the same single recovery prompt decides the task's column instead of leaving it In Progress. The UI shows each task in the matching column and the recovery prompt in the transcript.
    func test_claude_stopping_outcome_decides_over_background_work() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-stopping-outcome")
        try writeMarker(executable, "early-report-pause", "")
        defer {
            try? writeMarker(executable, "early-report-release", "Release the early-report fixture pause.\n")
            try? FileManager.default.removeItem(atPath: executable.path + ".early-report-pause")
        }
        let graceEnvironment = [
            "PLAYHOUSE_E2E_CLAUDE_WAKE_GRACE_SECONDS": "2",
            "PLAYHOUSE_E2E_CLAUDE_WOKEN_SILENCE_GRACE_SECONDS": "3",
        ]
        func nudges() -> [String] {
            fixtureHistoryTurns(executable).compactMap { $0["userText"] as? String }
                .filter { $0.lowercased().contains("playhouse internal outcome nudge:") }
        }
        func send(_ text: String) throws {
            try typeAndSend(text)
            // The fixture can answer before the composer clears the sent draft, and while the
            // draft is there the composer's button is Send, not Stop.
            try waitUntil(timeout: .seconds(5), "Sending clears the composer's draft.") { self.composerText().isEmpty }
        }
        let serverID = try createLaunchTask(title: "Claude dev server", provider: "claude")
        let earlyID = try createLaunchTask(title: "Claude early report", provider: "claude")
        let silentID = try createLaunchTask(title: "Claude silent wake", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: graceEnvironment)

        // A reported outcome settles the turn even with a shell left running.
        try openTask(named: "Claude dev server")
        try send("Please leave-dev-server-running.")
        try waitUntil(timeout: .seconds(20), "The fixture should report its outcome and result with the dev server still running.") {
            self.markerExists(executable, "dev-server-result-sent")
        }
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        try waitForStatus(serverID, "Review", timeout: .seconds(20))
        try waitUntil(timeout: .seconds(10), "The dev server turn's answer shows.") { self.transcriptContains("DEV SERVER RUNNING") }
        try assert(nudges().isEmpty, "A reported stopping outcome needs no recovery prompt.")
        try attach("Completed outcome ends the turn with the dev server still running")
        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Claude dev server", inColumn: "Review")

        // An outcome reported while a background agent runs does not settle the turn.
        try openTask(named: "Claude early report")
        try send("Please report-early-then-continue.")
        try waitUntil(timeout: .seconds(20), "The fixture should pause after its early outcome and result.") { self.markerExists(executable, "early-report-ready") }
        try waitUntil(timeout: .seconds(10), "The early report shows.") { self.transcriptContains("REPORTED EARLY") }
        _ = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(taskStatus(earlyID) == "In Progress", "The early outcome must not move the task while the agent runs.")
        try attach("Turn stays active while the background agent runs after an early outcome")
        try writeMarker(executable, "early-report-release", "Finish the background agent.\n")
        try waitUntil(timeout: .seconds(30), "The woken parent turn's further work belongs in the conversation.") { self.transcriptContains("MORE WORK FOUND") }
        try waitForStatus(earlyID, "Waiting Response", timeout: .seconds(60))
        try assert(nudges().count == 1, "The woken turn that ended unreported earns exactly one recovery prompt: \(nudges())")
        try assert(try unwrap(nudges().first).contains("This is the only recovery prompt"), "The recovery prompt is the only one.")
        try assertAutomaticMessageBubble(taskID: earlyID, containing: "ended without reporting a task outcome")
        try attach("Recovery prompt after the woken turn ended without a new outcome")
        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Claude early report", inColumn: "Waiting Response")

        // A silently consumed wake ends in the single recovery prompt, not In Progress forever.
        try openTask(named: "Claude silent wake")
        try send("Park a shell and then consumed wake notification.")
        try waitUntil(timeout: .seconds(20), "The fixture should start the woken turn and then stay silent.") { self.markerExists(executable, "consumed-wake-woken") }
        try waitForStatus(silentID, "Waiting Response", timeout: .seconds(90))
        try assert(nudges().count == 2, "The lost wake earns exactly one recovery prompt of its own: \(nudges())")
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Claude silent wake", inColumn: "Waiting Response")
        try assertTaskVisible("Claude dev server", inColumn: "Review")
        try attach("Board after the Claude stopping outcomes settle")
    }

    // case-contract: test_claude_private_recovery_failure_fails_closed | If Claude fails while applying an answer after restart and echoes the answer or recovery instructions, Playhouse returns a generic error, preserves the pending question for retry while the task stays in Waiting Response, stores and shows the prompt that carried the answer as sent, and keeps it out of saved task state and diagnostics.
    func test_claude_private_recovery_failure_fails_closed() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-recovery-failure")
        let taskID = try createLaunchTask(title: "Claude private recovery failure", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude private recovery failure")
        try typeAndSend("Ask a restart-safe structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try relaunchApp()
        try openTask(named: "Claude private recovery failure")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try writeMarker(executable, "recovery-error", "Playhouse owns this Claude fixture marker.\n")
        try selectQuestionOption(identifier: "ai-question-option-question-1-Green")
        try submitQuestionAnswers()
        let error = try waitFor("codex-chat-error", timeout: .seconds(15))
        try assert(accessibleLabelOrValue(of: error) == "The private answer could not be applied. Please answer the question again.",
                   "The failed recovery shows a generic error: \(error)")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(5))
        // The prompt that carried the answer was sent, so it is stored and shown as sent.
        try waitUntil(timeout: .seconds(10), "The prompt that carried the answer is shown as sent.") { self.transcriptContains("Answer: Green") }
        try assert(taskStatus(taskID) == "Waiting Response", "An unanswered question stays available for retry after a failed recovery attempt.")
        try assert(!((try taskRecord(id: taskID)?["savedPrompt"] as? String ?? "").contains("Answer: Green")), "Saved task state stays free of the private answer.")
        try backToBoard()
        try assertTaskVisible("Claude private recovery failure", inColumn: "Waiting Response")
        try openTask(named: "Claude private recovery failure")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try relaunchApp()
        try openTask(named: "Claude private recovery failure")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(15))
        try backToBoard()
        try assertTaskVisible("Claude private recovery failure", inColumn: "Waiting Response")
        try openTask(named: "Claude private recovery failure")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The sent prompt survives an app restart.") { self.transcriptContains("Answer: Green") }
    }

    // case-contract: test_codex_pending_question_recovers_after_provider_process_restarts | Codex's pending structured question persists after its provider process exits and leaves the task in Waiting Response while unanswered; Playhouse restores it from fresh CLI/XPC history, keeps provider switching blocked, requires the user to re-enter the secret once, and applies the answers in one recovery turn. The live recovery stream and the stored transcript carry the recovery prompt, assistant response, activities, and diffs exactly as sent, including the re-entered secret with its surrounding whitespace, and the visible UI shows them immediately and after app restart; saved task state stays free of the secret. A later Codex turn keeps its own diff and response visible in refreshed CLI/UI history alongside the earlier recovery response. In one task, a no-secret recovery response remains visible after a later secret recovery. The first prompt, delivered before the provider exited although its send reported failure, is in history, never returns to the composer, and is not saved as an unsent draft.
    func test_codex_pending_question_recovers_after_provider_process_restarts() throws {
        let executable = fixture.root.appendingPathComponent("codex-fixture-restart-question")
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The restart-question fixture is installed.")
        codexFixtureExecutable = executable.path
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8).write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let taskID = try unwrap(try cli(["task", "create", "--title", "Restart-safe Codex question", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Restart-safe Codex question")
        try typeAndSend("Ask a restart-safe structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))
        // The fixture exits right after asking, so the send reports failure; wait until the app
        // has handled it, or the checks below could pass before the handler runs.
        _ = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(try transcriptMessage("Ask a restart-safe structured question.") != nil,
                   "The prompt Codex received stays in the conversation after its send reports failure.")
        try assert(composerText() == "", "The prompt Codex received must not return to the composer.")
        try attach("Delivered prompt stays in the conversation while the composer is empty")
        try relaunchApp()
        try openTask(named: "Restart-safe Codex question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(windowShows("Which color should I use?"), "The restored question shows its text.")
        try assert(try taskRecord(id: taskID)?["hasUnsentDraft"] as? Bool == false,
                   "A prompt the provider received before it exited must not be saved as an unsent draft.")
        try assert(try transcriptMessage("Ask a restart-safe structured question.") != nil, "After restart the delivered prompt is still in the conversation.")
        try attach("After restart the pending question shows with the delivered prompt")
        try assert(try waitFor("conversation-provider-menu").enabled == false, "A saved structured question must block provider switching after restart.")
        try assert(taskStatus(taskID) == "Waiting Response", "The unanswered question keeps the task in Waiting Response.")
        try backToBoard()
        try assertTaskVisible("Restart-safe Codex question", inColumn: "Waiting Response")
        try openTask(named: "Restart-safe Codex question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))

        func showsSecretPrompt() -> Bool {
            (((try? queryAll("*", containing: "Question: What is the private token?")) ?? [])).contains {
                ($0.label + " " + ($0.value ?? "")).contains("fixture-secret")
            }
        }
        try selectQuestionOption(identifier: "ai-question-option-color-Green")
        try typeIntoField("ai-question-answer-token", text: " fixture-secret ")
        try submitQuestionAnswers()
        let recoveryAnswer = "Recovered answer: Green; private token fixture-secret was applied."
        try waitUntil(timeout: .seconds(15), "The recovery response is shown as Codex sent it.") { try self.transcriptMessage(recoveryAnswer) != nil }
        // The answer can show a moment before the transcript settles the turn's rows around it.
        try waitUntil(timeout: .seconds(5), "The prompt that carried the re-entered answers is shown as sent.") {
            self.transcriptContains("Question: What is the private token?")
        }
        try waitUntil(timeout: .seconds(5), "The shown recovery prompt carries the re-entered answer as sent.") { showsSecretPrompt() }
        let storedPrompts = (try conversationHistory(taskID)["messages"] as? [[String: Any]] ?? [])
            .filter { $0["role"] as? String == "user" }.compactMap { $0["text"] as? String }
            .filter { $0.contains("Question: What is the private token?") }
        try assert(storedPrompts.count == 1, "The recovery prompt is stored once: \(storedPrompts)")
        try assert(storedPrompts.first?.contains("Answer:  fixture-secret") == true, "The re-entered answer is stored exactly as sent: \(storedPrompts)")
        try assert(!((try taskRecord(id: taskID)?["savedPrompt"] as? String ?? "").contains("fixture-secret")), "Saved task state stays free of the secret.")
        try assert(try query("conversation-user-input-request") == nil, "The applied answers clear the question.")
        let providerHistory = try String(contentsOf: URL(fileURLWithPath: executable.path + ".history"), encoding: .utf8)
        try assert(providerHistory.contains("Green") && providerHistory.contains("fixture-secret"), "Codex receives the answers.")
        try attach("Recovery prompt and response are shown as sent")
        try assert(taskStatus(taskID) == "Waiting Response", "The recovered turn ends in Waiting Response.")
        try relaunchApp()
        try openTask(named: "Restart-safe Codex question")
        try waitUntil(timeout: .seconds(15), "After restart, the stored transcript shows the recovery response as sent.") {
            try self.transcriptMessage(recoveryAnswer) != nil
        }
        try assert(transcriptContains("Question: What is the private token?"), "After restart, the stored transcript shows the recovery prompt as sent.")
        try assert(expandActivityDetails(), "The reloaded check must inspect expanded activity details.")
        try waitUntil(timeout: .seconds(5), "Recovery activities are stored and shown as Codex sent them.") { self.windowShows("printf fixture-secret") }
        try attach("After restart the stored recovery turn and its activity are shown as sent")

        try assert(composerText() == "", "The delivered first prompt must not come back to the composer after restarts.")
        try typeAndSend("Follow up after private recovery.")
        try waitUntil(timeout: .seconds(15), "A normal follow-up after recovery should remain visible in the refreshed conversation.") {
            self.windowShows("Follow-up after private recovery complete.")
        }
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(30))
        let followUpMessages = try unwrap(try conversationHistory(taskID)["messages"] as? [[String: Any]], "messages")
        try assert(followUpMessages.contains { ($0["text"] as? String) == "Follow-up after private recovery complete." },
                   "Fresh UI-backed history should retain the follow-up response.")
        try assert(followUpMessages.contains { ($0["text"] as? String) == recoveryAnswer }, "Fresh history after a later turn keeps the earlier recovery response.")
        try relaunchApp()
        try openTask(named: "Restart-safe Codex question")
        try waitUntil(timeout: .seconds(15), "The follow-up response should remain visible after reopening the stored transcript.") {
            self.windowShows("Follow-up after private recovery complete.")
        }

        let noSecretExecutable = fixture.root.appendingPathComponent("codex-fixture-restart-question-no-secret")
        try assert(FileManager.default.isExecutableFile(atPath: noSecretExecutable.path), "The no-secret fixture is installed.")
        codexFixtureExecutable = noSecretExecutable.path
        try relaunchApp()
        try createTaskFixture(title: "Codex recovery without a secret", roots: [fixture.primary.path])
        let noSecretTaskID = try self.taskID(named: "Codex recovery without a secret")
        try openTask(named: "Codex recovery without a secret")
        try typeAndSend("Ask a restart-safe non-secret question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(windowShows("Which color should I use?"), "The question shows its text.")
        try relaunchApp()
        try openTask(named: "Codex recovery without a secret")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(!windowShows("private token"), "A no-secret question asks for no token.")
        try selectQuestionOption(identifier: "ai-question-option-color-Blue")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(15), "Codex recovery without secret answers should preserve its response.") {
            try self.transcriptMessage("Recovered answer: Blue; no secret was required.") != nil
        }
        try waitForStatus(noSecretTaskID, "Waiting Response", timeout: .seconds(10))
        try relaunchApp()
        try openTask(named: "Codex recovery without a secret")
        try waitUntil(timeout: .seconds(15), "The safe answer should remain visible after reopening a non-secret recovery conversation.") {
            try self.transcriptMessage("Recovered answer: Blue; no secret was required.") != nil
        }

        try typeAndSend("Ask a second restart-safe structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(windowShows("What is the private token?"), "The second question asks for the token.")
        try selectQuestionOption(identifier: "ai-question-option-color-Green")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(15), "The second recovery answers.") {
            try self.transcriptMessage("Recovered answer: Green; private token fixture-secret was applied.") != nil
        }
        try relaunchApp()
        try openTask(named: "Codex recovery without a secret")
        try assert(try revealWholeTranscript(), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        // Earlier rows render only near the viewport, so these checks scan the whole transcript.
        try assert(try transcriptScan { try self.transcriptMessage("Recovered answer: Blue; no secret was required.") != nil },
                   "A later secret recovery must leave the earlier no-secret response visible after restart.")
        try assert(try transcriptScan { try self.transcriptMessage("Recovered answer: Green; private token fixture-secret was applied.") != nil },
                   "The later recovery response stays stored as sent after restart.")
    }

    // case-contract: test_codex_secret_recovery_redaction_fails_closed | When Codex fails while applying recovered answers, Playhouse preserves the pending question while the task stays in Waiting Response, uses a generic visible error, stores and shows the sent recovery prompt as sent, and keeps the secret out of saved task state, diagnostics, and error text; later Codex thread read and resume failures do not affect history, which loads from Playhouse's own transcript store across fresh CLI/XPC reads and app restarts.
    func test_codex_secret_recovery_redaction_fails_closed() throws {
        let executable = fixture.root.appendingPathComponent("codex-fixture-unassociated-restart-question")
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The unassociated restart fixture is installed.")
        codexFixtureExecutable = executable.path
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8).write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let taskID = try unwrap(try cli(["task", "create", "--title", "Fail-closed secret recovery", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Fail-closed secret recovery")
        try typeAndSend("Ask a restart-safe structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try relaunchApp()
        try openTask(named: "Fail-closed secret recovery")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try writeMarker(executable, "provider-error-async", "Playhouse owns this Codex fixture failure marker.\n")
        try selectQuestionOption(identifier: "ai-question-option-color-Green")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try submitQuestionAnswers()
        let error = try waitFor("codex-chat-error", timeout: .seconds(15))
        try assert(accessibleLabelOrValue(of: error) == "The private answer could not be applied. Please answer the question again.",
                   "The failed recovery shows a generic error: \(error)")
        func showsSecretPrompt() -> Bool {
            (((try? queryAll("*", containing: "Question: What is the private token?")) ?? [])).contains {
                ($0.label + " " + ($0.value ?? "")).contains("fixture-secret")
            }
        }
        try waitUntil(timeout: .seconds(10), "The prompt that carried the answers was sent, so it is shown as sent, secret included.") { showsSecretPrompt() }
        let failedPrompts = (try conversationHistory(taskID)["messages"] as? [[String: Any]] ?? [])
            .filter { $0["role"] as? String == "user" }.compactMap { $0["text"] as? String }
        try assert(failedPrompts.contains { $0.contains("Question: What is the private token?\nAnswer: fixture-secret") },
                   "The prompt that carried the answers is stored as sent: \(failedPrompts)")
        try assert(try query("conversation-user-input-request") != nil, "A failed recovery must leave the question available to retry.")
        try assert(taskStatus(taskID) == "Waiting Response", "An unanswered question stays available for retry after a failed recovery attempt.")
        try assert(!((try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("fixture-secret")), "The status message stays free of the secret.")
        try assert(!((try taskRecord(id: taskID)?["savedPrompt"] as? String ?? "").contains("fixture-secret")), "Saved task state stays free of the secret.")
        try backToBoard()
        try assertTaskVisible("Fail-closed secret recovery", inColumn: "Waiting Response")
        try openTask(named: "Fail-closed secret recovery")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))

        try relaunchApp()
        try openTask(named: "Fail-closed secret recovery")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(10), "The stored transcript keeps the sent prompt after app restart.") { showsSecretPrompt() }
        // History comes from Playhouse's own transcript store, so Codex thread read and resume
        // failures cannot break it.
        try writeMarker(executable, "history-error", "Playhouse owns this Codex fixture history failure marker.\n")
        try writeMarker(executable, "resume-error", "Playhouse owns this Codex fixture resume failure marker.\n")
        try relaunchApp()
        try openTask(named: "Fail-closed secret recovery")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(10), "The stored transcript loads without reading the Codex thread.") { showsSecretPrompt() }
        try assert(try query("codex-chat-error") == nil, "Opening a conversation does not depend on the Codex thread.")
        try attach("Stored transcript loads while Codex cannot resume the thread")
    }

    // case-contract: test_claude_questions_can_be_answered_after_switching_conversations | Claude AskUserQuestion requests are delivered through the control path and move the task to Waiting Response while pending; the question's Markdown, including a long paragraph, header, and option descriptions reach the client unchanged, and the UI renders the question inline with its Markdown formatted at the reply text size and its long paragraph wrapped in full across several lines without truncation, its header, and each option's description, preserves it across conversation switching, and sends a later answer to Claude before the turn ends in Waiting Response.
    func test_claude_questions_can_be_answered_after_switching_conversations() throws {
        try installClaudeFixtureExecutable(named: "claude-fixture-question")
        let taskID = try createLaunchTask(title: "Claude question", provider: "claude")
        _ = try cli(["task", "create", "--title", "Other provider conversation", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude question")
        try typeAndSend("Ask a structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))
        try backToBoard()
        try assertTaskVisible("Claude question", inColumn: "Waiting Response")
        try openTask(named: "Other provider conversation")
        _ = try waitFor("message-composer", timeout: .seconds(5))
        try backToBoard()
        try assertTaskVisible("Claude question", inColumn: "Waiting Response")
        try openTask(named: "Claude question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(5))
        // The question renders its Markdown at the reply size, under its header, with each option's description.
        _ = try waitFor("ai-question-text-question-1")
        // GTK lays the question's Markdown out as one rich label, its paragraphs separated by line
        // breaks, where macOS has a static text per paragraph; the label's text and height show the
        // same things the macOS case reads from each paragraph.
        let questionLabel = try unwrap(try queryInside("ai-question-text-question-1", role: "label").filter { $0.width > 0 }
            .max { $0.height < $1.height }, "The question text should render in its own container.")
        let paragraphs = questionLabel.label.components(separatedBy: "\n").filter { !$0.isEmpty }
        let longQuestion = "When the user clicks an \"Add here\" placeholder, which conversation should open: the task's active "
            + "conversation, a new conversation started just for that placeholder, or the conversation the placeholder "
            + "was originally added from?"
        let expected = ["Which color should I use for the primary button?", "It also tints LinkText.", longQuestion]
        // The bold first paragraph and the inline code render without their markers, and the long
        // paragraph carries its full text, below the first.
        try assert(paragraphs == expected, "The question's Markdown should render without its markers, in order and in full: \(paragraphs)")
        try assert(!questionLabel.label.contains("**") && !questionLabel.label.contains("`"), "Raw Markdown markers must not show in the question.")
        // The label's height is its laid-out text: at the 16-point reply size the long paragraph
        // wraps across several lines, and at the 13-point default the same text is far shorter.
        // A paragraph cut to one line would leave the label one or two lines tall.
        let reply = try renderedTextLayout(expected.joined(separator: "\n"), size: 16, width: questionLabel.width)
        let fallback = try renderedTextLayout(expected.joined(separator: "\n"), size: 13, width: questionLabel.width)
        try assert(reply.lines >= 5, "The long paragraph needs several lines at the form's width: \(reply)")
        try assert(fallback.height < reply.height - 4, "The height tells the reply size from the 13-point default: \(reply) vs \(fallback)")
        try assert(questionLabel.height >= reply.height - 4,
                   "The long paragraph should wrap across several lines instead of truncating to one, at the 16-point reply size: \(questionLabel.bounds) vs \(reply) (13-point: \(fallback))")
        try assert(try waitFor("ai-question-option-question-1-Blue").top > questionLabel.bottom,
                   "The options should lay out below the whole multi-line question.")
        func shownText(_ identifier: String) throws -> String {
            let element = try waitFor(identifier)
            return element.label + (element.value ?? "")
        }
        try assert(try shownText("ai-question-header-question-1").uppercased() == "COLOR", "The question shows its header.")
        try assert(try shownText("ai-question-option-description-question-1-Blue") == "Use blue.", "The Blue option shows its description.")
        try assert(try shownText("ai-question-option-description-question-1-Green") == "Use green.", "The Green option shows its description.")
        try attach("Claude question with Markdown, a long wrapped paragraph, header, and option descriptions")
        try selectQuestionOption(identifier: "ai-question-option-question-1-Blue")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(10), "Claude receives the answer.") { try self.transcriptMessage("Answer received: Blue.") != nil }
        // The answer renders as it streams; the status moves once the turn ends.
        try waitForStatus(taskID, "Waiting Response")
    }

    // case-contract: test_claude_outcome_reminder_rejects_user_questions | A successful Claude turn with an unanswered AskUserQuestion stays In Progress without outcome nudges; after the user answers, the next successful turn receives a hidden CLI status nudge. A question raised during that nudge is rejected through Claude's control protocol with completed, waiting-response, and keep-working instructions, which fails the private turn; the rejected question and the private rejection instructions stay out of the transcript, while a prompt that applied the user's answer is stored and shown as sent. Playhouse then stops driving the work and marks the task Blocked naming that reason.
    func test_claude_outcome_reminder_rejects_user_questions() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-outcome-reminder-question")
        let taskID = try createLaunchTask(title: "Claude reminder question", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude reminder question")
        try typeAndSend("Finish while a structured question remains pending.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        // The question flips the task to Waiting Response at once; the turn then ends with no
        // outcome and restores In Progress so the outcome reminder decides. Read the settled state.
        try waitForStatus(taskID, "In Progress", timeout: .seconds(10))
        try assert(try conversationHistory(taskID)["pendingUserInputRequest"] != nil, "The question is pending.")
        let pendingTurns = fixtureHistoryTurns(executable)
        try assert(pendingTurns.count == 1, "One turn ran: \(pendingTurns.count)")
        try assert(!pendingTurns.contains { ($0["userText"] as? String)?.contains("Playhouse internal outcome nudge:") == true },
                   "A successful turn with a pending question must not receive outcome nudges.")
        try selectQuestionOption(identifier: "ai-question-option-question-1-Blue")
        try submitQuestionAnswers()
        // The answered turn already settled, so the answer arrives as a recovery turn.
        try waitUntil(timeout: .seconds(10), "The recovery turn answers.") { try self.transcriptMessage("Recovered answer: Blue.") != nil }
        try waitForAbsence("conversation-user-input-request", timeout: .seconds(5))
        try typeAndSend("Continue after answering.")
        try waitForStatus(taskID, "Blocked", timeout: .seconds(60))
        try assert((try taskRecord(id: taskID)?["statusMessage"] as? String)?.contains("couldn't run the private turn") == true,
                   "The Blocked reason must name why Playhouse stopped driving the work.")

        let nudges = fixtureHistoryTurns(executable).filter { ($0["userText"] as? String)?.contains("Playhouse internal outcome nudge:") == true }
        try assert(nudges.count == 1, "Rejecting the question fails the private turn, so Playhouse stops driving the task: \(nudges.count)")
        try assert(nudges.allSatisfy { ($0["userText"] as? String)?.contains("task outcome command") == true }, "The nudge names the outcome command.")
        let rejectionText = try String(contentsOfFile: executable.path + ".private-reminder-question-rejection", encoding: .utf8)
        let rejections = rejectionText.split(whereSeparator: \.isNewline)
        try assert(rejections.count == 1, "One question was rejected: \(rejections)")
        try assert(rejections.allSatisfy { $0.contains("completed") && $0.contains("waiting-response") && $0.contains("keep working in this turn") },
                   "The rejection names the outcomes: \(rejections)")
        try assert(try query("conversation-user-input-request") == nil, "Nudge questions must not become visible answer cards.")
        try assert(!holdsWithin(.seconds(1)) { try self.query("name:Which color should I use?") != nil }, "The rejected question is not shown.")
        // The recovery turn shows the prompt that carried the answer, as sent, and stores it once.
        try assert(transcriptContains("Question: Which color should I use?"), "The answer's prompt is shown as sent.")
        let reminderPrompts = (try conversationHistory(taskID)["messages"] as? [[String: Any]] ?? [])
            .filter { $0["role"] as? String == "user" }.compactMap { $0["text"] as? String }
            .filter { $0.contains("Answer: Blue") }
        try assert(reminderPrompts.count == 1, "The prompt that applied the answer is stored once: \(reminderPrompts)")
        try assert(reminderPrompts.first?.contains("Question: Which color should I use?") == true, "The answer's prompt is stored as sent.")
        try assert(!windowShows("This is a private Playhouse status nudge."), "Claude's private rejection instructions must not appear in the visible transcript.")
        try assert(!windowShows("Playhouse internal outcome nudge:"), "The nudge prompt is not shown as text.")
        try backToBoard()
        try assertTaskVisible("Claude reminder question", inColumn: "Blocked")
    }

    // case-contract: test_pending_question_repair_restores_thread_owner | A misplaced pending question can be repaired through CLI/XPC only into its owning conversation. Repair rejects a wrong owner and a conflicting destination without mutation, applies both tasks' state atomically, preserves request identity and mode, clears only the misplaced source, and is retryable. Fresh history and the visible UI restore the question only on the original task; answering it clears pending state, and the recovery prompt and response are stored and shown as sent and survive reopening. Retrying an interrupted repair after the destination question was answered rejects the stale source without resurrecting the question.
    func test_pending_question_repair_restores_thread_owner() throws {
        let restartFixture = dataDirectory.appendingPathComponent("codex-fixture-restart-question")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-restart-question"), to: restartFixture)
        codexFixtureExecutable = restartFixture.path
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8).write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        func create(_ title: String, _ root: URL) throws -> String {
            try unwrap(try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", root.path])["id"] as? String)
        }
        // Compares stored states by their canonical JSON, as macOS compares NSDictionaries.
        func canonical(_ state: [String: Any]?) throws -> Data {
            try JSONSerialization.data(withJSONObject: try unwrap(state, "conversation state"), options: [.sortedKeys])
        }
        let target = try create("Repair original question", fixture.primary)
        let source = try create("Repair misplaced question", fixture.secondary)
        let stranger = try create("Repair wrong destination", fixture.alternate)
        _ = try runCLI(["conversation", "send", target, "--message", "Ask a restart-safe question.", "--mode", "plan"], expectedStatus: 1)
        let strangerFixture = dataDirectory.appendingPathComponent("codex-fixture-title-success")
        try copyFixtureFile(at: restartFixture, to: strangerFixture)
        _ = try runCLI(["conversation", "send", stranger, "--message", "Start another real conversation."],
                       extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": strangerFixture.path])
        var original = try unwrap(try conversationState(target), "target state")
        let request = try unwrap(original.removeValue(forKey: "pendingUserInputRequest") as? [String: Any], "pending request")
        try writeConversationState(target, original)
        let displaced: [String: Any] = ["version": 1, "segments": [Any](), "turns": [Any](), "pendingUserInputRequest": request]
        try writeConversationState(source, displaced)
        let originalState = try canonical(try conversationState(target))
        let misplacedState = try canonical(try conversationState(source))
        let wrong = try runCLI(["conversation", "repair-user-input", stranger, "--from-task", source], expectedStatus: 1)
        try assert((wrong["error"] as? [String: Any])?["code"] as? String == "invalid_transition", "Repair rejects a wrong owner: \(wrong)")
        try assert(try canonical(try conversationState(target)) == originalState, "A rejected repair leaves the target untouched.")
        try assert(try canonical(try conversationState(source)) == misplacedState, "A rejected repair leaves the source untouched.")
        var conflict = request
        conflict["id"] = "a-different-pending-request"
        original["pendingUserInputRequest"] = conflict
        try writeConversationState(target, original)
        let conflictState = try canonical(try conversationState(target))
        _ = try runCLI(["conversation", "repair-user-input", target, "--from-task", source], expectedStatus: 1)
        try assert(try canonical(try conversationState(target)) == conflictState, "A conflicting destination is left untouched.")
        try assert(try canonical(try conversationState(source)) == misplacedState, "A rejected repair leaves both tasks' state untouched.")
        original.removeValue(forKey: "pendingUserInputRequest")
        try writeConversationState(target, original)
        let repaired = try runCLI(["conversation", "repair-user-input", target, "--from-task", source])
        try assert((repaired["result"] as? [String: Any])?["id"] as? String == request["id"] as? String, "Repair keeps the request's identity: \(repaired)")
        try assert((repaired["result"] as? [String: Any])?["mode"] as? String == "plan", "Repair keeps the request's mode: \(repaired)")
        try assert(try unwrap(try conversationState(source))["pendingUserInputRequest"] == nil, "Repair clears the misplaced source.")
        let repairedTarget = try unwrap(try conversationState(target))
        try assert((repairedTarget["pendingUserInputRequest"] as? [String: Any])?["id"] as? String == request["id"] as? String, "The target owns the question again.")
        let receipts = try unwrap(repairedTarget["userInputRepairs"] as? [[String: Any]], "repair receipts")
        try assert(receipts.count == 1, "The destination records a receipt of the repair in the same transaction.")
        try assert(receipts.first?["sourceTaskID"] as? String == source.uppercased(), "The receipt names the source: \(receipts)")
        try assert(!FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent("conversation-transcripts").path),
                   "Repairs no longer write JSON transcript backups; SQLite applies both tasks atomically.")
        _ = try runCLI(["conversation", "repair-user-input", target, "--from-task", source])
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Repair misplaced question")
        try assert(try query("conversation-user-input-request") == nil, "The misplaced task no longer shows the question.")
        try backToBoard()
        try openTask(named: "Repair original question")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(10))
        try assert(windowShows("Which color should I use?"), "The original task shows its question.")
        try selectQuestionOption(identifier: "ai-question-option-color-Green")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try submitQuestionAnswers()
        let recoveryAnswer = "Recovered answer: Green; private token fixture-secret was applied."
        try waitUntil(timeout: .seconds(15), "The recovery answers.") { try self.transcriptMessage(recoveryAnswer) != nil }
        try relaunchApp()
        try openTask(named: "Repair original question")
        try assert(try query("ai-question-form-title") == nil, "The answered question does not return.")
        try waitUntil(timeout: .seconds(10), "The recovery response is stored and shown as sent.") { try self.transcriptMessage(recoveryAnswer) != nil }
        try assert(transcriptContains("Continue this conversation by applying"), "The prompt that carried the answers is shown as sent.")
        let historyBytes = try JSONSerialization.data(withJSONObject: try conversationHistory(target))
        try assert(String(decoding: historyBytes, as: UTF8.self).contains("Answer: fixture-secret"), "History stores the answer's prompt as sent.")
        try writeConversationState(source, displaced)
        _ = try runCLI(["conversation", "repair-user-input", target, "--from-task", source], expectedStatus: 1)
        try assert(try unwrap(try conversationState(target))["pendingUserInputRequest"] == nil, "A stale retry does not resurrect the question.")
    }

    // case-contract: test_codex_questions_can_be_answered_over_cli_xpc | MCP tool/requestUserInput structured questions raised in Plan mode remain in the conversation and move the task to Waiting Response while unanswered; leaving and reopening the conversation preserves the pending question, keyed answers resume the provider turn in In Progress, and the answered turn reports no outcome, so Playhouse drives a private status nudge; when that private turn cannot complete, the task settles in Blocked naming that reason instead of Waiting Response. A parallel conversation retains its own question and thread; the original conversation receives and answers a second question in its original Plan mode, and completing either conversation preserves the other pending request.
    func test_codex_questions_can_be_answered_over_cli_xpc() throws {
        let created = try runCLI(["task", "create", "--title", "Codex questions", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        try assert(created["ok"] as? Bool == true, "The task is created: \(created)")
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String)
        let parallelID = try unwrap(try cli(["task", "create", "--title", "Another conversation", "--prompt", "Fixture task description.", "--root", fixture.secondary.path])["id"] as? String)
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-question-isolation-plan-slow").path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Codex questions")
        try setPlanMode(true)
        try typeAndSend("Please share your plan.")

        _ = try waitFor("ai-question-form-title", timeout: .seconds(10))
        try assert(windowShows("Which color should I use?"), "The question shows its text.")
        try assert(try query("conversation-user-input-request") != nil, "The question should appear inline in the conversation.")
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))
        try keys("Escape")
        try waitForAbsence("ai-question-confirmation-sheet", timeout: .seconds(5))
        try backToBoard()
        try assert(taskStatus(taskID) == "Waiting Response", "Leaving keeps the task in Waiting Response.")
        try assertTaskVisible("Codex questions", inColumn: "Waiting Response")
        try attach("Pending question remains part of its active conversation")
        try openTask(named: "Another conversation")
        try typeAndSend("Please ask parallel questions.")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(10))
        let parallelThread = try unwrap(try taskRecord(id: parallelID)?["codexThreadID"] as? String, "parallel thread")
        let originalThread = try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String, "original thread")
        try assert(parallelThread != originalThread, "Each conversation keeps its own thread.")
        try backToBoard()
        try openTask(named: "Codex questions")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(5))
        try assert(taskStatus(taskID) == "Waiting Response", "Returning keeps the task in Waiting Response.")
        try assert(try waitFor("submit-ai-answers-button").enabled == false, "Blank answers must not be submitted.")
        try click(waitFor("ai-question-option-color-Green"))
        try waitUntil(timeout: .seconds(3), "Clicking Green selects it.") { try self.query("ai-question-option-color-Green")?.value == "selected" }
        try assert(try query("ai-question-option-color-Blue")?.value == "not selected", "Blue stays unselected.")
        try click(waitFor("ai-question-option-color-Blue"))
        try waitUntil(timeout: .seconds(3), "Selecting another option must switch the answer like a radio button instead of adding to it.") {
            try self.query("ai-question-option-color-Blue")?.value == "selected"
        }
        try assert(try query("ai-question-option-color-Green")?.value == "not selected",
                   "Options must behave as a single-select radio group, not independently toggled checkboxes.")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try attach("Codex structured questions with option and private answer fields")
        try submitQuestionAnswers()

        var resumedStatus: String?
        _ = holdsWithin(.seconds(5)) {
            resumedStatus = self.taskStatus(taskID)
            return resumedStatus == "In Progress"
        }
        try assert(resumedStatus == "In Progress", "The unanswered question must not move the active task out of In Progress: \(String(describing: resumedStatus))")

        try waitUntil(timeout: .seconds(10), "A second question must return to the original task after the other task replaced the shared callback.") {
            self.windowShows("Which color should I use next?")
        }
        func pendingQuestion(_ owner: String) throws -> [String: Any] {
            try unwrap(try unwrap(try conversationState(owner))["pendingUserInputRequest"] as? [String: Any], "pending question of \(owner)")
        }
        try assert(try pendingQuestion(taskID)["threadID"] as? String == originalThread, "The original question keeps its thread.")
        try assert(try pendingQuestion(taskID)["mode"] as? String == "plan", "The original question keeps Plan mode.")
        try assert(try pendingQuestion(parallelID)["threadID"] as? String == parallelThread, "The parallel question keeps its thread.")
        try assert(try pendingQuestion(parallelID)["mode"] as? String == "default", "The parallel question keeps its mode.")
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try submitQuestionAnswers()

        try waitForStatus(taskID, "Blocked", timeout: .seconds(90))
        try assert((try taskRecord(id: taskID)?["statusMessage"] as? String)?.contains("couldn't run the private turn") == true,
                   "The Blocked reason must name why Playhouse stopped driving the work.")
        try waitUntil(timeout: .seconds(10), "Wait for A's completed provider response before checking B still owns its question.") {
            self.windowShows("Answers received: Blue / fixture-secret.")
        }
        try assert(try unwrap(try conversationState(taskID))["pendingUserInputRequest"] == nil, "The answered question is no longer pending.")
        try assert(try query("ai-question-form-title") == nil, "The answered form leaves.")
        try backToBoard()
        try assertTaskVisible("Codex questions", inColumn: "Blocked")
        try openTask(named: "Another conversation")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(5))
        try selectQuestionOption(identifier: "ai-question-option-color-Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try submitQuestionAnswers()
        try waitForStatus(parallelID, "Blocked", timeout: .seconds(90))
        try assert((try taskRecord(id: parallelID)?["statusMessage"] as? String)?.contains("couldn't run the private turn") == true,
                   "The parallel conversation records the same Blocked reason.")
        try waitForAbsence("ai-question-form-title", timeout: .seconds(10))
        try assert(try unwrap(try conversationState(parallelID))["pendingUserInputRequest"] == nil, "The parallel question is answered.")
        try waitUntil(timeout: .seconds(10), "The parallel answer shows.") { self.windowShows("Answers received: Blue / fixture-secret.") }
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Another conversation")
        try assert(try query("ai-question-form-title") == nil, "Reopening does not bring the question back.")
        try waitUntil(timeout: .seconds(10), "Reopening keeps the answer.") { self.windowShows("Answers received: Blue / fixture-secret.") }
    }

    // case-contract: test_standalone_chat_saved_question_controls | After the provider exits, a standalone chat accepts a saved answer. Pause dismisses a second saved question even with a draft, and sending the draft reaches the provider.
    func test_standalone_chat_saved_question_controls() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-restart-question-no-secret").path
        try launchApp(defaultParent: fixture.parent.path)
        try openStandaloneChatSidebar()
        try sendFromComposer("Ask a restart-safe non-secret question.")
        let form = "conversation-user-input-request"
        _ = try waitFor(form, timeout: .seconds(15))
        try relaunchApp()
        try openStandaloneChatSidebar()
        _ = try waitFor(form, timeout: .seconds(15))
        try assert(try !waitFor("submit-ai-answers-button").enabled, "A blank answer cannot be submitted.")
        try selectQuestionOption(identifier: "ai-question-option-color-Blue")
        _ = try waitFor("submit-ai-answers-button") { $0.enabled }
        try attach("Answer restored question")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(20), "The saved answer reaches the provider.") {
            try self.transcriptMessage("Recovered answer: Blue; no secret was required.") != nil
        }
        try waitForAbsence(form, timeout: .seconds(10))
        try attach("Saved answer applied")
        try sendFromComposer("Ask a second restart-safe structured question.")
        _ = try waitFor("ai-question-answer-token", timeout: .seconds(15))
        try click(waitFor("message-composer"))
        try type("Proceed without it.")
        _ = try waitFor("pause-response-button") { $0.enabled }
        try attach("Pause with draft and saved question")
        try attach("Pause remains available", elementID: "pause-response-button")
        try click(waitFor("pause-response-button") { $0.enabled })
        try waitForAbsence(form, timeout: .seconds(10))
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(10), "The typed draft appears in chat.") {
            try self.transcriptMessage("Proceed without it.") != nil
        }
        try waitUntil(timeout: .seconds(15), "The provider answers the draft.") {
            try self.transcriptMessage("Follow-up after private recovery.") != nil
        }
        try attach("Draft delivered after dismissal")
    }

    // case-contract: test_standalone_chat_stop_dismisses_question | Stopping a standalone chat while a question waits dismisses the saved question. Send replaces Stop without Play and the exact typed follow-up reaches a new provider turn.
    func test_standalone_chat_stop_dismisses_question() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-question-isolation-plan-slow").path
        try launchApp(defaultParent: fixture.parent.path)
        try openStandaloneChatSidebar()
        let chat = try unwrap(try cli(["chat", "open"])["id"] as? String)
        try sendFromComposer("Ask before proceeding.")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(15))
        try click(waitFor("pause-response-button") { $0.enabled })
        try waitForAbsence("ai-question-form-title", timeout: .seconds(15))
        try assert(try query("continue-response-button") == nil, "Play stays absent.")
        try click(waitFor("message-composer"))
        try type("Use a different approach.")
        _ = try waitFor("send-message-button") { $0.enabled }
        try attach("Standalone chat after stopping a question")
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(10), "The typed message reaches chat.") {
            try self.transcriptMessage("Use a different approach.") != nil
        }
        _ = try waitFor("ai-question-form-title", timeout: .seconds(15))
        _ = try cli(["conversation", "stop", chat])
        try waitForAbsence("ai-question-form-title", timeout: .seconds(15))
    }

    // case-contract: test_codex_empty_question_request_is_rejected | A failed turn preserves its blocked reason and appears in the compact Blocked section above Backlog with a user-intervention indication; retrying clears that section, and the successful retry returns to Waiting Response without an explicit completed outcome.
    func test_codex_empty_question_request_is_rejected() throws {
        let taskID = try unwrap(try cli(["task", "create", "--title", "Empty Codex questions", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["id"] as? String)
        let emptyFixture = try makeCodexFixture(emptyQuestions: true).path
        let failedTurn = try runCLI(["conversation", "send", taskID, "--message", "Please ask your questions."], expectedStatus: 1,
                                    extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": emptyFixture])
        try assert(failedTurn["ok"] as? Bool == false, "The empty question request fails the turn: \(failedTurn)")
        try assert(try taskRecord(named: "Empty Codex questions")?["status"] as? String == "Blocked", "The failed turn blocks the task.")
        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("column-heading-blocked", timeout: .seconds(5))
        try assert(try query("blocked-waiting-indicator") != nil, "The Blocked section shows its user-intervention indication.")
        try assertTaskVisible("Empty Codex questions", inColumn: "Blocked")
        let boardViewport = try waitFor("board-columns-scroll-view")
        let blockedColumn = try waitFor("column-blocked")
        let backlogColumn = try waitFor("column-backlog")
        try assert(blockedColumn.bottom < backlogColumn.top, "The Blocked section sits above Backlog.")
        try assert(blockedColumn.top >= boardViewport.top, "The Blocked section starts inside the board.")
        try assert(backlogColumn.bottom <= boardViewport.bottom, "Backlog stays inside the board.")
        try attach("Blocked task appears above Backlog while waiting for user intervention")
        let retryFixture = try makeCodexFixture(emptyQuestions: false).path
        _ = try runCLI(["conversation", "send", taskID, "--message", "Retry this task.", "--answer", "color=Blue", "--answer", "token=fixture-secret"],
                       extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": retryFixture])
        try assert(try taskRecord(named: "Empty Codex questions")?["status"] as? String == "Waiting Response", "The successful retry returns to Waiting Response.")
        try waitForAbsence("column-heading-blocked", timeout: .seconds(10))
        try assert(try query("blocked-waiting-indicator") == nil, "The intervention indication leaves with the Blocked section.")
        try assertTaskVisible("Empty Codex questions", inColumn: "Waiting Response")
    }
}

extension LinuxUIFixture {
    static let cases22: [String: LinuxUICase] = [
        "test_claude_settles_turn_after_consumed_wake_notification": { try $0.test_claude_settles_turn_after_consumed_wake_notification() },
        "test_claude_stopping_outcome_decides_over_background_work": { try $0.test_claude_stopping_outcome_decides_over_background_work() },
        "test_claude_private_recovery_failure_fails_closed": { try $0.test_claude_private_recovery_failure_fails_closed() },
        "test_codex_pending_question_recovers_after_provider_process_restarts": { try $0.test_codex_pending_question_recovers_after_provider_process_restarts() },
        "test_codex_secret_recovery_redaction_fails_closed": { try $0.test_codex_secret_recovery_redaction_fails_closed() },
        "test_claude_questions_can_be_answered_after_switching_conversations": { try $0.test_claude_questions_can_be_answered_after_switching_conversations() },
        "test_claude_outcome_reminder_rejects_user_questions": { try $0.test_claude_outcome_reminder_rejects_user_questions() },
        "test_pending_question_repair_restores_thread_owner": { try $0.test_pending_question_repair_restores_thread_owner() },
        "test_standalone_chat_saved_question_controls": { try $0.test_standalone_chat_saved_question_controls() },
        "test_standalone_chat_stop_dismisses_question": { try $0.test_standalone_chat_stop_dismisses_question() },
        "test_codex_questions_can_be_answered_over_cli_xpc": { try $0.test_codex_questions_can_be_answered_over_cli_xpc() },
        "test_codex_empty_question_request_is_rejected": { try $0.test_codex_empty_question_request_is_rejected() },
    ]
}
