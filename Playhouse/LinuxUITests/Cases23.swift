import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases23.swift.
extension LinuxUIFixture {
    // case-contract: test_codex_nonblocking_question_keeps_task_in_progress | Non-blocking structured questions render inline, remain pending after switching to another conversation, and keep the task In Progress through fresh CLI/XPC history reconciliation after provider exit until answered. Free-text questions expose a selectable Other choice, select it when text is entered, keep it exclusive of listed answers, and deliver the free-text answer through CLI/XPC and visible UI. Answering resumes the provider turn without status nudges while its own pending question is still being resolved; the resumed turn returns to Waiting Response once the pending question clears, and the recovery prompt and response, including the secret answer, are stored and shown as sent.
    func test_codex_nonblocking_question_keeps_task_in_progress() throws {
        _ = try cli(["task", "create", "--title", "Non-blocking question", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        _ = try cli(["task", "create", "--title", "Another non-blocking conversation", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-nonblocking-restart-question").path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Non-blocking question")
        try click(waitFor("message-composer"))
        try type("Ask non-blocking questions.")
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("ai-question-form-title", timeout: .seconds(20))
        try assert(try query("conversation-user-input-request") != nil, "The non-blocking question should be inline, not presented in a modal.")
        try assert(try taskRecord(named: "Non-blocking question")?["status"] as? String == "In Progress", "The asking task is In Progress.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assertTaskVisible("Non-blocking question", inColumn: "In Progress")
        try openTask(named: "Another non-blocking conversation")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assertTaskVisible("Non-blocking question", inColumn: "In Progress")
        try openTask(named: "Non-blocking question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(try taskRecord(named: "Non-blocking question")?["status"] as? String == "In Progress", "The task stays In Progress after returning.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assertTaskVisible("Non-blocking question", inColumn: "In Progress")
        try openTask(named: "Non-blocking question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        // The Other choice carries no identifier; GTK lists its label beside the button, so take
        // the widest match, which is the button.
        func otherOption() throws -> AccessibleElement? {
            try queryAll("name:Other").max { $0.width < $1.width }
        }
        func otherValue() throws -> String? { try otherOption()?.value }
        try assert(try otherOption() != nil, "An allowed free-text answer must have an explicit Other radio choice.")
        try click(unwrap(otherOption(), "the Other choice"))
        try waitUntil(timeout: .seconds(3), "Clicking Other selects it.") { try otherValue() == "selected" }
        let blueID = "ai-question-option-color-Blue"
        try click(waitFor(blueID))
        try waitUntil(timeout: .seconds(3), "Selecting a listed choice must replace Other.") {
            try self.query(blueID)?.value == "selected" && otherValue() == "not selected"
        }
        let otherField = try unwrap(try queryAll("*").first { $0.placeholder == "Other answer" }, "the Other answer field")
        try click(otherField)
        try type("Custom approach")
        try waitUntil(timeout: .seconds(3), "Typing an Other answer must select Other and clear listed choices.") {
            try otherValue() == "selected" && self.query(blueID)?.value == "not selected"
        }
        try click(waitFor("ai-question-answer-token"))
        try type("fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        var nonblockingStatus: String?
        let nonblockingDeadline = Date().addingTimeInterval(5)
        while Date() < nonblockingDeadline {
            nonblockingStatus = try taskRecord(named: "Non-blocking question")?["status"] as? String
            if nonblockingStatus == "In Progress" { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        try assert(nonblockingStatus == "In Progress", "A non-blocking recovery answer should leave the task active until the resumed turn completes.")
        // The recovered turn and the prompt that carried its answers are shown as sent, as in CLI/XPC history.
        try waitUntil(timeout: .seconds(15), "The recovered turn's answer is shown.") {
            try self.transcriptMessage("Answers received: Custom approach / fixture-secret.") != nil
        }
        try waitUntil(timeout: .seconds(10), "The prompt that carried the answers is shown as sent.") { self.transcriptContains("Answer: Custom approach") }
        try waitStatus23(taskName: "Non-blocking question", "Waiting Response", timeout: .seconds(20))
        let fixturePath = try unwrap(codexFixtureExecutable)
        let fixtureTurns = fixtureHistoryTurns(URL(fileURLWithPath: fixturePath))
        let reminders = fixtureTurns.filter { ($0["userMessage"] as? String)?.contains("Playhouse internal outcome nudge:") == true }
        try assert(reminders.isEmpty, "A pending question still being resolved during the recovered turn must suppress private outcome reminders.")
        try assert(!transcriptContains("Playhouse internal outcome nudge:"), "No outcome nudge is shown.")
        try assert(try query("conversation-user-input-request") == nil, "The answered question leaves the conversation.")
        try attach("The answered non-blocking question shown as sent")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assertTaskVisible("Non-blocking question", inColumn: "Waiting Response")
    }

    // case-contract: test_codex_async_questions_render_and_reply_as_followup | Async agentMessage questions retain choices and a free-text prompt in live updates and fresh CLI/XPC history, retain accepted-turn model attribution during an active history reload, stay separate from later assistant text, and receive validated answers through the shared manager during and after an active turn. The UI shows inline answer cards instead of raw bullet text, blocks incomplete answers, preserves answered cards across reopening, and displays both submitted answers and responses. History and answers remain available before the goal reply. An answer explicitly submitted in Code after its Plan turn ends starts a fresh Codex turn in default mode.
    func test_codex_async_questions_render_and_reply_as_followup() throws {
        _ = try cli(["task", "create", "--title", "Async Codex question", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-async-question").path
        // The steps below run while the fixture holds the first turn for the steered answer, and
        // under load they take longer than its 120-second default.
        try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: fixture.root.appendingPathComponent("codex-fixture-async-question.question-hold-seconds"))
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Async Codex question")
        try setPlanMode(true)
        try click(waitFor("message-composer"))
        try type("Ask an async question.")
        try click(waitFor("send-message-button") { $0.enabled })

        let cardID = "async-question-item_playhouse_async_question"
        let yesID = "async-question-option-item_playhouse_async_question-0-0"
        let noID = "async-question-option-item_playhouse_async_question-0-1"
        let detailID = "async-question-answer-item_playhouse_async_question-1"
        let submitID = "submit-async-questions-item_playhouse_async_question"
        _ = try waitFor(cardID, timeout: .seconds(20))
        try assert(try waitFor(yesID).label == "Yes, update paired tests and run required verification", "The Yes choice keeps its text.")
        try assert(try waitFor(noID).label == "No, leave tests and verification for later", "The No choice keeps its text.")
        try assert(try query(detailID) != nil, "The free-text question has an answer field.")
        try assert(try query("assistant-message-item_playhouse_async_question") == nil,
                   "Structured choices should appear in an answer card instead of a Markdown bubble.")
        try assert(try waitFor(submitID).enabled == false, "An unanswered card can't be sent.")
        try waitUntil(timeout: .seconds(10), "The assistant message after the question must remain separate.") {
            try self.transcriptMessage("I can continue while you decide.") != nil
        }
        try assert(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("codex-fixture-async-question.question-ready").path),
                   "The question fixture must still have an active turn.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Async Codex question")
        try waitUntil(timeout: .seconds(10), "Reopening during the active turn must load Codex history, not only restore the pending question request.") {
            try self.transcriptMessage("I can continue while you decide.") != nil
        }
        try assert(transcriptContains("Codex · Luna"), "The reopened active history message must retain its accepted-turn model label.")
        try assert(try query(cardID) != nil, "The pending question remains visible after the active history reload.")
        try assert(try waitFor(yesID).value == "not selected", "No async option is chosen before the click.")
        _ = try waitForStableFrame(yesID)
        try assert(try revealInConversation(yesID), "The Yes option scrolls into view.")
        try click(waitFor(yesID))
        try waitUntil(timeout: .seconds(3), "Clicking the async Yes option selects it.") { try self.query(yesID)?.value == "selected" }
        try assert(try query(noID)?.value == "not selected", "Choosing one async option leaves the other unselected.")
        try assert(try waitFor(submitID).enabled == false, "Every async question needs an answer before submission.")
        try click(waitFor(detailID))
        try type("Keep the draft intact.")
        try click(waitFor("message-composer"))
        try type("An unsent draft stays here.")
        try waitUntil(timeout: .seconds(10), "The goal reply must still be pending.") {
            FileManager.default.fileExists(atPath: self.fixture.root.appendingPathComponent("codex-fixture-async-question.goal-held").path)
        }
        try click(waitFor(submitID) { $0.enabled })

        // The transcript renders only the rows near the reader, and the answer's turn can push the
        // sent reply out of them, so scan for it as for the response below.
        var replySent = (try? waitUntil(timeout: .seconds(20)) { self.transcriptContains("Additional detail: Keep the draft intact.") }) != nil
        if !replySent { replySent = try transcriptScan { self.transcriptContains("Additional detail: Keep the draft intact.") } }
        try assert(replySent, "The full two-answer reply must be sent.")
        // Playhouse names stored messages after its own turns, so find the steered answer by content.
        let firstAnswer = "Answers received: Test and verify: Yes, update paired tests and run required verification"
        var response: AccessibleElement?
        try waitUntil(timeout: .seconds(15), "The steered answer should be in the transcript.") {
            response = try self.query("assistant-message-*", containing: firstAnswer)
            if response == nil { response = try self.scrollTranscriptUntilExists("assistant-message-*", containing: firstAnswer) }
            return response != nil
        }
        try assert(response?.label.contains("Additional detail: Keep the draft intact.") == true, "The response carries the detail answer: \(String(describing: response?.label))")
        try assert(try transcriptScan { try self.cardShows23(cardID, "Answered") }, "The answered card should stay in the transcript.")
        try assert(try waitFor("message-composer").text == "An unsent draft stays here.", "The unsent draft stays in the composer.")
        let laterCardID = "async-question-item_playhouse_async_later_question"
        try assert((try? waitFor(laterCardID, timeout: .seconds(10))) != nil || scrollTranscriptUntilExists(laterCardID) != nil, "The later question should be in the transcript.")
        try waitUntil(timeout: .seconds(15), "The later answer must be submitted after the first turn completes.") { try self.noTurnIsRunning() }
        let laterAnswerID = "async-question-answer-item_playhouse_async_later_question-0"
        // Later replies below the card can carry its field out of view; bring it back before typing.
        if try query(laterAnswerID) == nil { _ = try scrollTranscriptUntilExists(laterAnswerID) }
        try assert(try revealInConversation(laterAnswerID), "The later question's answer field should scroll into view.")
        try click(waitFor(laterAnswerID))
        try type("Finish after the turn.")
        try setPlanMode(false)
        try click(waitFor("submit-async-questions-item_playhouse_async_later_question") { $0.enabled })
        let laterAnswer = "Answers received: One more check: Finish after the turn."
        try waitUntil(timeout: .seconds(15), "A question answered after its original turn must refresh the visible conversation.") {
            try self.query("assistant-message-*", containing: laterAnswer) != nil
                || self.scrollTranscriptUntilExists("assistant-message-*", containing: laterAnswer) != nil
        }
        try assert(try waitFor("message-composer").text == "An unsent draft stays here.", "The draft survives the later answer.")
        let fixtureHistory = fixture.root.appendingPathComponent("codex-fixture-async-question.history")
        let turns = codexFixtureHistory(fixtureHistory)["messages"] as? [[String: Any]] ?? []
        try assert(turns.first { $0["userMessage"] as? String == "Ask an async question." }?["conversationMode"] as? String == "plan",
                   "The original async question was asked in Plan.")
        try assert(turns.first { $0["userMessage"] as? String == "One more check: Finish after the turn." }?["conversationMode"] as? String == "default",
                   "The later answer starts in explicitly selected Code mode.")
        try attach("Both async questions answered with their responses")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Async Codex question")
        try waitForTranscriptCounts23()
        // Fast strides, as Cases18 reveals a reopened transcript: each only has to reach the oldest rendered message.
        try assert(try revealWholeTranscript(clicks: 40, timeout: .seconds(150)), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        try assert(try transcriptScan { try self.cardShows23(cardID, "Answered") }, "The first question must stay answered after reopening.")
        try assert(try transcriptScan { try self.cardShows23(laterCardID, "Answered") }, "The later question must stay answered after reopening.")
        try assert(try waitFor("message-composer").text == "An unsent draft stays here.", "The draft survives reopening.")
    }

    // case-contract: test_codex_async_question_queued_answer_retries | An async question answered after its turn ends stays Pending when the first follow-up fails, rejects duplicate answers across fresh CLI/XPC connections, and becomes Answered only after an explicit queued retry succeeds. The paired UI keeps the card and queue action visible across reopening and then displays the delivered response. A fresh `conversation answered-async` read lists no answered questions while the answer is pending and lists the question once it is delivered. The failed answer is not kept in the conversation as a sent message, and the retry sends it exactly once. The first attempt and retry both start in Plan, and the queued answer retains Plan across reopening and a subsequent composer mode change. When a legacy queue entry lacks the mode, retry recovers Plan from the originating question's turn.
    func test_codex_async_question_queued_answer_retries() throws {
        let created = try cli(["task", "create", "--title", "Queued async question", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try unwrap(created["id"] as? String, "the task ID")
        let executable = fixture.root.appendingPathComponent("codex-fixture-async-question-queued")
        codexFixtureExecutable = executable.path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Queued async question")
        try setPlanMode(true)
        try click(waitFor("message-composer"))
        try type("Ask a queued async question.")
        try click(waitFor("send-message-button") { $0.enabled })
        let cardID = "async-question-item_playhouse_async_question"
        _ = try waitFor(cardID, timeout: .seconds(20))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(10))
        FileManager.default.createFile(atPath: executable.path + ".fail-next-turn-start", contents: Data())
        // The transcript reloads as the turn ends, so wait for the option to settle and confirm the
        // click chose it; a click that lands on the neighbouring option would queue the wrong answer.
        let yesID = "async-question-option-item_playhouse_async_question-0-0"
        _ = try waitForStableFrame(yesID)
        try assert(try revealInConversation(yesID), "The Yes option scrolls into view.")
        try click(waitFor(yesID))
        try waitUntil(timeout: .seconds(3), "Clicking the Yes option selects it.") { try self.query(yesID)?.value == "selected" }
        try click(waitFor("async-question-answer-item_playhouse_async_question-1"))
        try type("Retry this answer.")
        try click(waitFor("submit-async-questions-item_playhouse_async_question") { $0.enabled })
        try waitUntil(timeout: .seconds(10), "The card shows Pending.") { try self.cardShows23(cardID, "Pending") }
        let queueResult = try runCLI(["conversation", "queue-list", taskID])
        let queued = try unwrap((queueResult["result"] as? [[String: Any]])?.first, "the queued answer")
        try assert(queued["asyncQuestionItemID"] as? String == "item_playhouse_async_question", "The queued answer names its question.")
        let queuedID = try unwrap(queued["id"] as? String, "the queued ID")
        try assert(queued["state"] as? String == "needsAction", "The queued answer needs action.")
        try assert(queued["asyncAnswerMode"] as? String == "plan", "The queue persists the submitted mode.")
        let rejectedMode = try String(contentsOfFile: executable.path + ".rejected-turn-mode", encoding: .utf8)
        try assert(rejectedMode == "plan", "The first attempt starts in Plan.")
        let pendingAnswered = try cli(["conversation", "answered-async", taskID])
        try assert(pendingAnswered["itemIDs"] as? [String] == [], "A pending async answer is not answered yet.")
        let queuedReply = "Test and verify: Yes, update paired tests and run required verification\nAdditional detail: Retry this answer."
        let pendingMessages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
        try assert(!pendingMessages.contains { $0["role"] as? String == "user" && $0["text"] as? String == queuedReply },
                   "The answer stays in the queue as needs-action, so the conversation doesn't show it as sent.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Queued async question")
        try assert(try transcriptScan { try self.cardShows23(cardID, "Pending") }, "The answered question stays Pending after reopening.")
        // The answer's text stays on its card and queued row; only a sent bubble would claim it reached Codex.
        func sentAnswerBubbles() throws -> Int { try queryAll("user-message-*", containing: "Additional detail: Retry this answer.").count }
        try assert(try !transcriptScan { try sentAnswerBubbles() > 0 }, "The pending answer is not shown as a sent message.")
        let retryID = "retry-queued-message-\(queuedID.uppercased())"
        _ = try waitFor(retryID, timeout: .seconds(10))
        // The scans end at the bottom; bring the Pending card back into view for the screenshot.
        try assert(try transcriptScan { try self.query(cardID) != nil } && revealInConversation(cardID), "The Pending card can be shown beside its retry action.")
        try attach("Queued async answer pending with its retry action")
        try setPlanMode(false)
        let rejectedModeFile = URL(fileURLWithPath: executable.path + ".rejected-turn-mode")
        try FileManager.default.removeItem(at: rejectedModeFile)
        FileManager.default.createFile(atPath: executable.path + ".fail-next-turn-start", contents: Data())
        try click(waitFor(retryID))
        try waitUntil(timeout: .seconds(10), "The provider rejects the first retry.") {
            FileManager.default.fileExists(atPath: rejectedModeFile.path)
        }
        try assert(try String(contentsOf: rejectedModeFile, encoding: .utf8) == "plan", "The first retry uses the saved Plan mode.")
        try waitUntil(timeout: .seconds(10), "The failed retry returns to the queue.") {
            let result = try self.runCLI(["conversation", "queue-list", taskID])
            return (result["result"] as? [[String: Any]])?.first?["state"] as? String == "needsAction"
        }

        let queueFile = dataDirectory.appendingPathComponent("queued-conversation-messages.json")
        var storedQueue = try unwrap(JSONSerialization.jsonObject(with: Data(contentsOf: queueFile)) as? [String: [[String: Any]]], "the queue file")
        let key = taskID.uppercased()
        try assert(storedQueue[key]?.first?["id"] as? String == queuedID, "The queue contains the same answer.")
        let savedMode = storedQueue[key]?[0].removeValue(forKey: "asyncAnswerMode") as? String
        try assert(savedMode == "plan", "The saved answer had Plan before simulating an older queue.")
        try JSONSerialization.data(withJSONObject: storedQueue).write(to: queueFile, options: .atomic)
        try click(waitFor(retryID))
        // Playhouse names stored messages after its own turns, so find the answer by content.
        var response: AccessibleElement?
        try waitUntil(timeout: .seconds(15), "The retried answer gets its response.") {
            response = try self.query("assistant-message-*", containing: "Answers received: Test and verify")
            return response != nil
        }
        try assert(response?.label.contains("Answers received: Test and verify: Yes, update paired tests and run required verification") == true,
                   "The response names the chosen answer: \(String(describing: response?.label))")
        try assert(response?.label.contains("Additional detail: Retry this answer.") == true, "The response names the detail.")
        // The response and the outcome nudge can push the card out of the viewport, so scan for it.
        try waitUntil(timeout: .seconds(15), "The queued answer should settle as Answered after its response appears.") {
            try self.transcriptScan { try self.cardShows23(cardID, "Answered") }
        }
        let deliveredAnswered = try cli(["conversation", "answered-async", taskID])
        try assert(deliveredAnswered["itemIDs"] as? [String] == ["item_playhouse_async_question"], "The delivered async answer should be recorded as answered.")
        try assert(try transcriptScan { try sentAnswerBubbles() > 0 }, "The retried answer shows as sent.")
        try assert(try !transcriptScan { try sentAnswerBubbles() > 1 }, "The retried answer shows as sent once, not twice.")
        try attach("Queued async answer delivered once and answered")
        let turns = codexFixtureHistory(URL(fileURLWithPath: executable.path + ".history"))["messages"] as? [[String: Any]] ?? []
        try assert(turns.first { $0["userMessage"] as? String == queuedReply }?["conversationMode"] as? String == "plan",
                   "Retry uses the submitted Plan mode after switching the composer to Code.")
        let deliveredMessages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
        try assert(deliveredMessages.filter { $0["role"] as? String == "user" && $0["text"] as? String == queuedReply }.count == 1,
                   "The retried answer is sent once.")
    }

    // case-contract: test_codex_async_question_skipped_after_later_message | When Codex leaves two separate async questions open, answering one through CLI/XPC leaves the other open: it is not marked skipped and still takes an answer (a blank answer is refused only as blank). Once the user sends a later message of their own, the remaining question is skipped: the transcript keeps its question text, answering it is rejected as an invalid transition naming it skipped, it is not recorded as answered, and the refused answer adds no message and never reaches Codex. The window keeps the remaining card answerable after the first answer, then shows it marked Skipped with no answer choices, answer fields or Send answers button, also after reopening the task, while the answered card stays Answered.
    func test_codex_async_question_skipped_after_later_message() throws {
        let created = try cli(["task", "create", "--title", "Skipped async question", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try unwrap(created["id"] as? String, "the task ID")
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-async-question-pair").path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Skipped async question")
        try click(waitFor("message-composer"))
        try type("Ask two async questions.")
        try click(waitFor("send-message-button") { $0.enabled })
        let cardID = "async-question-item_playhouse_async_question"
        let submitID = "submit-async-questions-item_playhouse_async_question"
        let laterCardID = "async-question-item_playhouse_async_later_question"
        _ = try waitFor(cardID, timeout: .seconds(20))
        try assert(try query(laterCardID) != nil || scrollTranscriptUntilExists(laterCardID) != nil, "The second question is shown.")
        try waitUntil(timeout: .seconds(15), "The questions' turn ends.") { try self.noTurnIsRunning() }

        let laterAnswerID = "async-question-answer-item_playhouse_async_later_question-0"
        if try query(laterAnswerID) == nil { _ = try scrollTranscriptUntilExists(laterAnswerID) }
        try assert(try revealInConversation(laterAnswerID), "The later answer field scrolls into view.")
        try click(waitFor(laterAnswerID))
        try type("Finish later.")
        try click(waitFor("submit-async-questions-item_playhouse_async_later_question") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "The first answer gets its reply.") {
            try self.query("assistant-message-*", containing: "Answers received: One more check: Finish later.") != nil
                || self.scrollTranscriptUntilExists("assistant-message-*", containing: "Answers received: One more check: Finish later.") != nil
        }
        try waitUntil(timeout: .seconds(15), "The answer's turn ends.") { try self.noTurnIsRunning() }
        try assert(try transcriptScan { try self.cardShows23(laterCardID, "Answered") }, "The answered card is marked Answered.")
        // The reply and the outcome nudge that follows it can push the first card far enough up
        // that it no longer shows, so find it as a reader scrolling back would.
        try assert(try scrollTranscriptUntilExists(submitID) != nil && revealInConversation(submitID), "Answering one question leaves the other answerable.")
        try assert(try !cardShows23(cardID, "Skipped"), "Answering one question doesn't skip the other.")
        let blank = try runCLI([
            "conversation", "answer-async", taskID, "item_playhouse_async_question", "--answer", " ", "--answer", " ",
        ], expectedStatus: 2)
        let blankError = try unwrap(blank["error"] as? [String: Any], "the blank answer's error")
        try assert(blankError["code"] as? String == "invalid_argument", "A blank answer is invalid: \(blankError)")
        try assert((blankError["message"] as? String ?? "").contains("blank"), "\(blankError)")
        try attachRegionScreenshot([try waitFor(cardID)], named: "The other question stays open after one is answered")

        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Move on without that answer.")
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "The later message gets its reply.") {
            try self.query("assistant-message-*", containing: "Answers received: Move on without that answer.") != nil
                || self.scrollTranscriptUntilExists("assistant-message-*", containing: "Answers received: Move on without that answer.") != nil
        }
        try waitUntil(timeout: .seconds(15), "The later message's turn ends.") { try self.noTurnIsRunning() }

        func assertSkipped(_ context: String) throws {
            try assert(try transcriptScan { try self.cardShows23(cardID, "Skipped") }, "The card is marked Skipped \(context).")
            try assert(try cardShows23(cardID, "Test and verify"), "A skipped card keeps its question \(context).")
            try assert(try query(submitID) == nil, "A skipped card offers no Send answers button \(context).")
            try assert(try query("async-question-option-item_playhouse_async_question-0-0") == nil, "A skipped card offers no choices \(context).")
            try assert(try query("async-question-other-item_playhouse_async_question-0") == nil, "A skipped card offers no Other field \(context).")
            try assert(try query("async-question-answer-item_playhouse_async_question-1") == nil, "A skipped card offers no answer field \(context).")
            try assert(try transcriptScan { try self.cardShows23(laterCardID, "Answered") }, "The answered card stays Answered \(context).")
        }
        try assertSkipped("after the later message")
        if try query(cardID) == nil { _ = try scrollTranscriptUntilExists(cardID) }
        // The card can sit thousands of points above the viewport; each reveal scrolls a bounded distance.
        var cardShown = false
        for _ in 0..<5 {
            guard !cardShown else { break }
            cardShown = try revealInConversation(cardID)
        }
        try assert(cardShown, "The skipped card scrolls into view for its screenshot.")
        try attach("A question skipped by a later message")
        try attachRegionScreenshot([try waitFor(cardID)], named: "The skipped question card")

        let refused = try runCLI([
            "conversation", "answer-async", taskID, "item_playhouse_async_question",
            "--answer", "Yes, update paired tests and run required verification", "--answer", "Too late.",
        ], expectedStatus: 1)
        let error = try unwrap(refused["error"] as? [String: Any], "the refused answer's error")
        try assert(error["code"] as? String == "invalid_transition", "A skipped question's answer is an invalid transition: \(error)")
        try assert((error["message"] as? String ?? "").contains("skipped"), "\(error)")
        let answered = try cli(["conversation", "answered-async", taskID])
        try assert(answered["itemIDs"] as? [String] == ["item_playhouse_async_later_question"], "A skipped question is not recorded as answered.")
        let saved = fixtureHistory(URL(fileURLWithPath: try unwrap(codexFixtureExecutable)))
        let codexTurns = saved["messages"] as? [[String: Any]] ?? []
        try assert(!codexTurns.contains { ($0["userMessage"] as? String ?? "").contains("Too late.") }, "A refused answer never reaches Codex.")
        try assert(!transcriptContains("Too late."), "A refused answer adds no message.")

        try click(waitFor("back-to-board-button"))
        try openTask(named: "Skipped async question")
        // The reopened transcript can mount again after the conversation loads; wait until it
        // reports how many messages it shows, which `revealWholeTranscript` reads.
        try waitForTranscriptCounts23()
        try assert(try revealWholeTranscript(clicks: 40, timeout: .seconds(150)),
                   "The reopened conversation loads its earlier turns: \(String(describing: try query("conversation-scroll-view")?.value))")
        try assertSkipped("after reopening")
    }

    // case-contract: test_codex_interrupted_turn_blocks_with_reason_and_can_retry | Turn start persists In Progress; a genuine interrupted outcome remains Blocked with its reason, while restart recovery returns stale In Progress work to Waiting Response with its prompt and conversation available. A saved prompt whose turn never started returns to Waiting Response with its draft intact and can be continued; a turn running when the window quits cleanly or is killed keeps running in the bridge daemon, stays In Progress with its prompt visible after relaunch, finishes, and allows a follow-up. Interrupted outcomes and diagnostics persist across connections; a new prompt can finish in Review. The live turn's activity section starts expanded and folds away when the interrupted turn settles with commentary but no answer, on the conversation that stayed open; the interrupted turn adds no final answer and keeps the activity it reported. A queued follow-up remains visible as needing action after interruption, survives reopening, and is dispatched only after an explicit retry; the completed retry becomes the task's latest saved prompt. Recovering a never-started turn into Waiting Response starts Ping once.
    func test_codex_interrupted_turn_blocks_with_reason_and_can_retry() throws {
        _ = try cli(["task", "create", "--title", "Interrupted turn", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-interrupted").path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Interrupted turn")
        try click(waitFor("message-composer"))
        try type("Start work that will be interrupted.")
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("ai-question-form-title", timeout: .seconds(20))
        try waitUntil(timeout: .seconds(10), "The interrupted turn reports commentary.") {
            try self.transcriptMessage("Checking the repository before proceeding.") != nil
        }
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10))
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10)) { $0.value == "Expanded, down chevron" }
        _ = try revealInConversation("codex-activity-disclosure")
        // The lone reported activity is still running, so it occupies the live slot
        // outside the section.
        _ = try waitFor("codex-activity-row-item_fixture_interrupted_command", timeout: .seconds(10))
        let interruptedID = try taskID(named: "Interrupted turn")
        let queuedText = "Follow up after I review the interrupted turn."
        let queued = try cli(["conversation", "queue", interruptedID, "--message", queuedText])
        let queuedID = try unwrap(queued["id"] as? String, "the queued ID").uppercased()
        // The queued follow-up bar shortens the transcript; answer once it is in place.
        _ = try waitFor("steer-queued-message-\(queuedID)", timeout: .seconds(10))
        try selectQuestionOption("Blue")
        try assert(try revealInConversation("ai-question-answer-token"), "The token field should scroll above the queued follow-up bar.")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try assert(try revealInConversation("submit-ai-answers-button"), "The submit button should scroll above the queued follow-up bar.")
        try submitQuestionAnswers()

        _ = try waitFor("codex-chat-error", timeout: .seconds(15))
        // The turn settles with no answer. Its reported activity keeps the section mounted on the
        // same conversation, so it must be folded rather than gone: asserting the section still
        // exists is what makes the collapse meaningful.
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10)) { $0.value == "Collapsed, right chevron" }
        try assert(try query("codex-activity-details") == nil, "A settled interrupted turn should not rest on expanded activity details.")
        try assert(try query("pause-response-button") == nil, "The interrupted turn should no longer be responding.")
        try attach("Activity folds away when an interrupted turn settles")
        let needsAction = try waitFor("queued-message-needs-action-\(queuedID)", timeout: .seconds(10))
        // macOS's accessibility label is the GTK accessible name; the indicator draws "Needs action".
        try assert(needsAction.name == "Follow-up needs your action", "An interrupted turn must retain its queued message for an explicit retry: \(needsAction)")
        let blocked = try unwrap(taskRecord(named: "Interrupted turn"))
        try assert(blocked["status"] as? String == "Blocked", "The interrupted task is Blocked.")
        try assert((blocked["statusMessage"] as? String)?.localizedCaseInsensitiveContains("interrupted") == true, "The block names the interruption.")
        let sendFailure = try unwrap(diagnosticEvents().first {
            $0["event"] as? String == "conversation.send.failed" && $0["taskID"] as? String == interruptedID
        }, "the send failure diagnostic")
        try assert(sendFailure["phase"] as? String == "codex-turn", "The failure is the Codex turn's: \(sendFailure)")
        try assert(sendFailure["storePath"] as? String == dataDirectory.appendingPathComponent("Playhouse-v3.sqlite").path, "The failure names the store: \(sendFailure)")

        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try relaunchApp()
        try openTask(named: "Interrupted turn")
        let reopened = try unwrap(taskRecord(named: "Interrupted turn"))
        try assert(reopened["status"] as? String == "Blocked", "The task stays Blocked across a relaunch.")
        try assert((reopened["statusMessage"] as? String)?.localizedCaseInsensitiveContains("interrupted") == true, "The reason survives a relaunch.")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Interrupted turn", prompt: "Retry the interrupted task.")
        try assert(try taskRecord(named: "Interrupted turn")?["status"] as? String == "Review", "A new prompt finishes in Review.")
        let retryID = "retry-queued-message-\(queuedID)"
        _ = try waitFor(retryID, timeout: .seconds(10))
        try click(waitFor(retryID))
        _ = try waitFor("ai-question-form-title", timeout: .seconds(15))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        try waitUntil(timeout: .seconds(15), "The retried follow-up gets its answer.") {
            try self.transcriptMessage("Answers received: Blue / fixture-secret.") != nil || self.transcriptContains("Answers received: Blue / fixture-secret.")
        }
        try waitUntil(timeout: .seconds(10), "A completed explicit retry should remove the queued item.") {
            ((try? self.runCLI(["conversation", "queue-list", interruptedID])["result"] as? [[String: Any]]) ?? [["pending": true]]).isEmpty
        }
        try assert(try taskRecord(id: interruptedID)?["savedPrompt"] as? String == queuedText, "The successfully retried follow-up should become the latest saved prompt.")

        _ = try cli(["task", "create", "--title", "Reopen active turn", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let holdExecutable = fixture.root.appendingPathComponent("codex-fixture-hold").path
        codexFixtureExecutable = holdExecutable
        try? FileManager.default.removeItem(atPath: holdExecutable + ".hold-used")
        try relaunchApp()
        try openTask(named: "Reopen active turn")
        try click(waitFor("message-composer"))
        try type("Leave this turn active while Playhouse closes.")
        try click(waitFor("send-message-button") { $0.enabled })
        try waitStatus23(taskName: "Reopen active turn", "In Progress", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Codex should reach the deliberate held turn before the app closes.") {
            FileManager.default.fileExists(atPath: holdExecutable + ".hold-used")
        }
        try attach("Task remains In Progress while the Codex turn is active")

        try relaunchApp()
        try openTask(named: "Reopen active turn")
        // The bridge daemon owns the turn, so quitting the window leaves it running.
        try assert(try taskRecord(named: "Reopen active turn")?["status"] as? String == "In Progress", "A clean quit should leave the daemon-owned turn running.")
        try waitUntil(timeout: .seconds(10), "The visible transcript should restore the prompt after a clean quit.") {
            try self.transcriptMessage("Leave this turn active while Playhouse closes.") != nil
        }
        _ = try waitFor("name:In Progress", timeout: .seconds(10))
        let activeHistory = try cli(["conversation", "history", try taskID(named: "Reopen active turn")])
        try assert((activeHistory["messages"] as? [[String: Any]] ?? []).contains {
            $0["role"] as? String == "user" && $0["text"] as? String == "Leave this turn active while Playhouse closes."
        }, "The running turn's prompt should be in the saved conversation after a clean quit.")
        try Data("Finish the turn that outlived the window.\n".utf8).write(to: URL(fileURLWithPath: holdExecutable + ".turn-release"), options: .atomic)
        try waitUntil(timeout: .seconds(15), "The turn that outlived the window should finish.") {
            (try? self.taskRecord(named: "Reopen active turn")?["status"] as? String) != "In Progress"
        }
        _ = try waitFor("send-message-button", timeout: .seconds(10))
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Reopen active turn", prompt: "Continue the saved work after relaunch.", reportCompletedOutcome: false)
        try assert(try taskRecord(named: "Reopen active turn")?["status"] as? String == "Waiting Response", "The follow-up leaves the task Waiting Response.")
        try attach("Playhouse resumes the saved conversation after a clean quit")

        let neverStarted = try cli(["task", "create", "--title", "Never started recovery", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let neverStartedID = try unwrap(neverStarted["id"] as? String, "the never-started task ID")
        _ = try cli(["task", "prompt", neverStartedID, "--text", "Recover this prompt", "--status", "In Progress", "--submitted", "true"], extraEnvironment: Self.submitWithoutTurn)
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Never started recovery")
        try waitForStatus(neverStartedID, "Waiting Response", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(15), "A prompt whose turn never started should return to the composer.") {
            (try self.query("message-composer")?.text ?? "").contains("Recover this prompt")
        }
        try assert(try transcriptMessage("Recover this prompt") == nil, "A never-started prompt returns as a draft, not as a sent message.")
        try assert(try query("pause-response-button") == nil, "A recovered never-started prompt leaves no turn running.")
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.enabled }
        var sounds: [String] = []
        try waitUntil(timeout: .seconds(5), "Recovering the never-started turn plays Ping once: \(sounds)") {
            sounds = try self.statusSounds(neverStartedID)
            return !sounds.isEmpty
        }
        try assert(sounds == ["Ping"], "Recovering the never-started turn plays Ping once: \(sounds)")
        try click(waitFor("back-to-board-button"))

        let unexpectedTask = try cli(["task", "create", "--title", "Unexpected restart", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let unexpectedTaskID = try unwrap(unexpectedTask["id"] as? String, "the unexpected restart task ID")
        codexFixtureExecutable = holdExecutable
        try? FileManager.default.removeItem(atPath: holdExecutable + ".hold-used")
        try? FileManager.default.removeItem(atPath: holdExecutable + ".turn-release")
        try relaunchApp()
        try openTask(named: "Unexpected restart")
        let unexpectedPrompt = "Keep this work available after an unexpected restart."
        try click(waitFor("message-composer"))
        try type(unexpectedPrompt)
        try click(waitFor("send-message-button") { $0.enabled })
        try waitForStatus(unexpectedTaskID, "In Progress", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Codex should reach the deliberate held turn before simulated process loss.") {
            FileManager.default.fileExists(atPath: holdExecutable + ".hold-used")
        }
        let appProcessID = app.processIdentifier
        try assert(appProcessID > 0, "The app process should be running before simulating unexpected termination.")
        try assert(kill(appProcessID, SIGKILL) == 0, "The app should be terminated without running its quit cleanup.")
        try waitUntil(timeout: .seconds(10), "Playhouse should stop after the simulated unexpected termination.") { !self.app.isRunning }

        try relaunchApp()
        try openTask(named: "Unexpected restart")
        try assert(try taskRecord(id: unexpectedTaskID)?["status"] as? String == "In Progress", "The daemon-owned turn should survive the window's unexpected termination.")
        try waitUntil(timeout: .seconds(10), "The visible transcript should restore the prompt after unexpected termination.") {
            try self.transcriptMessage(unexpectedPrompt) != nil
        }
        let unexpectedHistory = try cli(["conversation", "history", unexpectedTaskID])
        try assert((unexpectedHistory["messages"] as? [[String: Any]] ?? []).contains {
            $0["role"] as? String == "user" && $0["text"] as? String == unexpectedPrompt
        }, "The unexpected restart should preserve the last submitted message in conversation history.")
        try Data("Finish the turn that survived the window.\n".utf8).write(to: URL(fileURLWithPath: holdExecutable + ".turn-release"), options: .atomic)
        try waitUntil(timeout: .seconds(15), "The turn that survived the window should finish.") {
            (try? self.taskRecord(id: unexpectedTaskID)?["status"] as? String) != "In Progress"
        }
        _ = try waitFor("send-message-button", timeout: .seconds(10))
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Unexpected restart", prompt: "Continue after an unexpected restart.", reportCompletedOutcome: false)
        try assert(try taskRecord(id: unexpectedTaskID)?["status"] as? String == "Waiting Response", "The follow-up after the unexpected restart leaves the task Waiting Response.")
        try attach("Playhouse recovers and continues work after an unexpected restart")
    }

    // case-contract: test_task_workspace_changes_group_staged_and_unstaged_diffs | The task view lists every file changed from the task branch's recorded base in a Changes section below a collapsed Viewed section, including committed branch changes and current staged, unstaged, and untracked edits, and excluding commits unique to the base branch. Marking a file viewed saves its current contents, stages the file in Git, and adds a Viewed entry that keeps showing the reviewed work from the branch base to that snapshot. Work done after that review is listed again under Changes and diffed against the saved snapshot, so one file can appear in both sections at once; a path with no content in the branch base and no current file is zero net change and is hidden entirely, even with a stale viewed snapshot, rather than showing a ghost entry. Selecting text or JSON files opens a calculated side-by-side diff whose header names the baseline used. Viewed snapshots persist across fresh CLI/XPC connections. Files that aren't current Changes entries, including already-viewed and unknown paths, are rejected by the mark-viewed CLI operation, and the UI offers that action only for Changes entries. Uncommitted filenames are green. Opening one diff after another serves each file's own content from the side-by-side editor the app loads once per session, so a later diff reuses that warm editor instead of starting Monaco again. Diagnostics record inventory and file-read outcomes without logging file contents.
    func test_task_workspace_changes_group_staged_and_unstaged_diffs() throws {
        _ = try cli(["task", "create", "--title", "Git changes", "--prompt", "Fixture task description.", "--root", fixture.changes.path])
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Git changes")

        _ = try waitFor("unviewed-changes-section", timeout: .seconds(10))
        try assertText23("unviewed-changes-title", equals: "Changes")
        try assertText23("viewed-changes-title", equals: "Viewed")
        let viewedSection = try waitFor("viewed-changes-section")
        try assert(viewedSection.top < (try waitFor("unviewed-changes-section")).top, "Viewed sits above Changes.")
        for path in ["shared.txt", "untracked.txt", "deleted.txt", "syntax.json"] {
            try assert(try query("workspace-change-unviewed-\(path)") != nil, "\(path) is listed under Changes.")
        }
        try assert(try query("mark-viewed-shared.txt") != nil, "A modified file offers mark-viewed.")
        try assert(try query("mark-viewed-deleted.txt") != nil, "A deleted file offers mark-viewed.")
        try assert(try query("mark-viewed-stale.txt") == nil, "A path without a change offers nothing.")
        try assert(try queryAll("workspace-change-unviewed-shared.txt").count == 1, "shared.txt is listed once.")

        let taskID = try taskID(named: "Git changes")
        let inventory = try cli(["task", "changes", "list", taskID])
        try assert((inventory["unviewed"] as? [[String: Any]])?.count == 7, "Seven files are pending: \(inventory)")
        try assert((inventory["viewed"] as? [[String: Any]])?.count == 0, "Nothing is viewed yet.")
        let shared = try cli(["task", "changes", "diff", taskID, "--repository", fixture.changes.path, "--path", "shared.txt", "--group", "unviewed"])
        try assert(shared["original"] as? String == "Shared baseline.\n", "The diff starts at the branch base.")
        try assert(shared["modified"] as? String == "Shared working version.\n", "The diff ends at the working tree.")
        try assertCLIError(try runCLI(["task", "changes", "diff", taskID, "--repository", fixture.changes.path, "--path", "stale.txt", "--group", "unviewed"],
                                      expectedStatus: 3), code: "not_found")

        try click(waitFor("workspace-change-unviewed-shared.txt"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        try assertText23("workspace-diff-title", equals: "shared.txt")
        try assertText23("workspace-diff-source", equals: "suggested-parent/changes · Since branch base")
        try assertText23("workspace-diff-editor-status", equals: "Side-by-side")
        let firstEditorStatus = try diffEditorStatus23()
        try assert(firstEditorStatus.hasPrefix("Editor 1 ") && firstEditorStatus.hasSuffix(", showing shared.txt"),
                   "The first diff must render in the editor's first load. The editor reported ‘\(firstEditorStatus)’.")
        try attach("The first diff opens in the side-by-side editor")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))

        try click(waitFor("mark-viewed-shared.txt"))
        // Marking saves a snapshot and stages the file asynchronously.
        var marked: [String: Any]?
        try waitUntil(timeout: .seconds(10), "Marking a file viewed should persist its Viewed entry.") {
            marked = try? self.cli(["task", "changes", "list", taskID])
            return ((marked?["viewed"] as? [[String: Any]]) ?? []).contains { $0["path"] as? String == "shared.txt" }
        }
        try assert(!((marked?["unviewed"] as? [[String: Any]]) ?? []).contains { $0["path"] as? String == "shared.txt" }, "A viewed file leaves Changes.")
        try click(waitFor("viewed-changes-section"))
        _ = try waitFor("workspace-change-viewed-shared.txt", timeout: .seconds(10))
        try assert(try query("mark-viewed-shared.txt") == nil, "Viewed entries must not offer the mark-viewed action.")
        try "Edited after viewing.\n".write(to: fixture.changes.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try click(waitFor("refresh-workspace-changes-button"))
        _ = try waitFor("workspace-change-unviewed-shared.txt", timeout: .seconds(10))
        try assert(try query("workspace-change-viewed-shared.txt") != nil, "The already-reviewed work should stay listed under Viewed.")
        try click(waitFor("workspace-change-viewed-shared.txt"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        try assertText23("workspace-diff-source", equals: "suggested-parent/changes · Since branch base")
        let reviewedValue = try renderedDiffValue23()
        try assert(reviewedValue.contains("Original:\nShared baseline.\n"), "The viewed diff starts at the base: \(reviewedValue)")
        try assert(reviewedValue.contains("Modified:\nShared working version.\n"), "The viewed diff must stay at the reviewed snapshot, not follow later edits: \(reviewedValue)")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))
        try click(waitFor("workspace-change-unviewed-shared.txt"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        try assertText23("workspace-diff-source", equals: "suggested-parent/changes · Since last viewed")
        try assertText23("workspace-diff-editor-status", equals: "Side-by-side")
        try assertText23("workspace-diff-highlight-status", equals: "1 change highlighted")
        let viewedValue = try renderedDiffValue23(containing: "Edited after viewing.")
        try assert(viewedValue.contains("Original:\nShared working version.\n"), "The later diff starts at the snapshot: \(viewedValue)")
        try assert(viewedValue.contains("Modified:\nEdited after viewing.\n"), "The later diff ends at the edit: \(viewedValue)")
        try assert(try query("workspace-change-unviewed-shared.txt")?.value == "Uncommitted, green", "An uncommitted pending file is green.")
        try assert(try query("workspace-change-viewed-shared.txt")?.value == "Uncommitted, green", "An uncommitted viewed file is green.")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))
        try attach("A re-edited file is listed under both Viewed and Changes")

        try click(waitFor("mark-viewed-untracked.txt"))
        _ = try waitFor("workspace-change-viewed-untracked.txt", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Marking a new file viewed should stage it so later edits are detected.") {
            try self.runGitOutput(self.fixture.changes, "status", "--porcelain", "--", "untracked.txt").trimmingCharacters(in: .whitespacesAndNewlines) == "A  untracked.txt"
        }
        try "Untracked file, edited after viewing.\n".write(to: fixture.changes.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        try click(waitFor("refresh-workspace-changes-button"))
        _ = try waitFor("workspace-change-unviewed-untracked.txt", timeout: .seconds(10))
        try assert(try query("workspace-change-viewed-untracked.txt") != nil, "The reviewed new file stays under Viewed.")
        try click(waitFor("workspace-change-unviewed-untracked.txt"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        let recreatedUntrackedValue = try renderedDiffValue23(containing: "Untracked file, edited after viewing.")
        try assert(recreatedUntrackedValue.contains("Original:\nUntracked file.\n"), "The edit is diffed against the snapshot: \(recreatedUntrackedValue)")
        try assert(recreatedUntrackedValue.contains("Modified:\nUntracked file, edited after viewing.\n"), "The edit is shown: \(recreatedUntrackedValue)")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))

        try click(waitFor("mark-viewed-deleted.txt"))
        // The viewed snapshot is saved asynchronously; recreating the file first would be reviewed too.
        try waitUntil(timeout: .seconds(10), "Marking the deletion viewed should persist before the file is recreated.") {
            let inventory = try? self.cli(["task", "changes", "list", taskID])
            return ((inventory?["viewed"] as? [[String: Any]]) ?? []).contains { $0["path"] as? String == "deleted.txt" }
        }
        try "Recreated after viewing.\n".write(to: fixture.changes.appendingPathComponent("deleted.txt"), atomically: true, encoding: .utf8)
        try click(waitFor("refresh-workspace-changes-button"))
        _ = try waitFor("workspace-change-unviewed-deleted.txt", timeout: .seconds(10))
        try assert(try query("workspace-change-viewed-deleted.txt") != nil, "The reviewed deletion stays under Viewed.")
        try assertText23("workspace-change-viewed-deleted.txt", equals: "deleted.txt, deleted, reviewed")
        try assertText23("workspace-change-unviewed-deleted.txt", equals: "deleted.txt, added, pending")
        try click(waitFor("workspace-change-unviewed-deleted.txt"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        let recreatedValue = try renderedDiffValue23(containing: "Recreated after viewing.")
        try assert(recreatedValue.contains("Original:\n\nModified:\nRecreated after viewing.\n"), "A recreated file is diffed against nothing: \(recreatedValue)")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))
        try assertCLIError(try runCLI(["task", "changes", "mark-viewed", taskID, "--repository", fixture.changes.path, "--path", "stale.txt"], expectedStatus: 3),
                           code: "not_found")

        // A file that never existed in the branch base, created then renamed away by two
        // separate file operations (not `git mv`, which Git would recognize as one rename),
        // nets to zero change once both the deletion and the replacement are reviewed.
        try "Ephemeral content.\n".write(to: fixture.changes.appendingPathComponent("ephemeral.txt"), atomically: true, encoding: .utf8)
        try click(waitFor("refresh-workspace-changes-button"))
        try click(waitFor("mark-viewed-ephemeral.txt", timeout: .seconds(10)))
        _ = try waitFor("workspace-change-viewed-ephemeral.txt", timeout: .seconds(10))
        try FileManager.default.removeItem(at: fixture.changes.appendingPathComponent("ephemeral.txt"))
        try click(waitFor("refresh-workspace-changes-button"))
        _ = try waitFor("workspace-change-unviewed-ephemeral.txt", timeout: .seconds(10))
        try click(waitFor("mark-viewed-ephemeral.txt"))
        // The viewed snapshot is saved asynchronously; a refresh started before it lands still lists the old entry.
        try waitUntil(timeout: .seconds(10), "Reviewing the deletion of a never-committed file should leave it out of the persisted inventory.") {
            guard let inventory = try? self.cli(["task", "changes", "list", taskID]) else { return false }
            let listed = ((inventory["viewed"] as? [[String: Any]]) ?? []) + ((inventory["unviewed"] as? [[String: Any]]) ?? [])
            return !listed.contains { $0["path"] as? String == "ephemeral.txt" }
        }
        try click(waitFor("refresh-workspace-changes-button"))
        try waitForAbsence("workspace-change-viewed-ephemeral.txt", timeout: .seconds(10))
        try assert(try query("workspace-change-unviewed-ephemeral.txt") == nil, "A reviewed file with no base content and no current file is zero net change, not a ghost entry.")
        try "Reborn content.\n".write(to: fixture.changes.appendingPathComponent("ephemeral.txt"), atomically: true, encoding: .utf8)
        try click(waitFor("refresh-workspace-changes-button"))
        _ = try waitFor("workspace-change-unviewed-ephemeral.txt", timeout: .seconds(10))

        // The reborn file and its reviewed entry lengthen the list past its visible area.
        try click(revealInChangesList23("workspace-change-unviewed-untracked.txt"))
        try assertText23("workspace-diff-title", equals: "untracked.txt")
        try assertText23("workspace-diff-editor-status", equals: "Side-by-side")
        try assert(try diffEditorStatus23(showing: "untracked.txt") == "Editor 1 reused, showing untracked.txt",
                   "Reopening a diff must reuse the editor's first load instead of loading the editor again.")
        try click(revealInChangesList23("workspace-change-unviewed-syntax.json"))
        // Opening a diff selects it and clears the presentation together, so once the title names
        // the new file the status no longer presents the previous one.
        try assertText23("workspace-diff-title", equals: "syntax.json")
        try assert(try query("workspace-diff-editor-status")?.value != "Editor 1 reused, showing untracked.txt",
                   "The warm editor must stop presenting the previous file as soon as another one is opened.")
        try assertText23("workspace-diff-editor-status", equals: "Side-by-side")
        try assert(try diffEditorStatus23(showing: "syntax.json") == "Editor 1 reused, showing syntax.json", "Switching files keeps rendering in the same warm editor.")
        let reusedValue = try renderedDiffValue23(containing: "working version")
        try assert(reusedValue.contains("Modified:\n{\"value\":\"working version\"}"), "The reused editor must show the newly opened file, not the previous diff: \(reusedValue)")
        try assertText23("workspace-diff-highlight-status", equals: "1 change highlighted")
        try attach("A later diff opens in the already-loaded side-by-side editor")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))
        try assert(try query("empty-conversation") != nil, "Closing the diff should reveal the conversation again.")

        let changeDiagnostics = try diagnosticEvents()
        try assert(changeDiagnostics.contains {
            $0["event"] as? String == "workspace.files.inventory.succeeded" && Int($0["unviewedCount"] as? String ?? "0") ?? 0 > 0
        }, "Diagnostics record the inventory.")
        try assert(changeDiagnostics.contains { $0["event"] as? String == "workspace.file.read.succeeded" }, "Diagnostics record file reads.")
        try assert(!String(describing: changeDiagnostics).contains("Shared working version."), "Diagnostics must not log changed file contents.")
    }

    // case-contract: test_task_workspace_changes_mark_all_viewed_and_unview | The Changes section header offers Mark all as viewed while it lists files: one action saves a viewed snapshot of every current Changes entry and stages each in Git, so Changes empties and every file is listed under Viewed, and the operation reports how many files it marked, zero when nothing is pending. Each Viewed entry offers Mark as unviewed, which drops that file's snapshot without touching the Git index, so its whole change from the branch base is listed under Changes again; unviewing a file that isn't a current Viewed entry, including one already unviewed and an unknown path, is rejected. These results persist across fresh CLI/XPC connections. The Changes section collapses inside the task sidebar, hiding its Viewed and Changes lists while its header and pending count stay visible and the sidebar stays open for other sections; separately, the whole sidebar hides to a narrow rail that still shows how many files are pending. Each collapsed or expanded state is its own global preference, so opening another task keeps it. Once loaded, refreshing a task with no changes keeps its No changes state on screen instead of flashing the loading placeholder.
    func test_task_workspace_changes_mark_all_viewed_and_unview() throws {
        let cleanRepository = runDirectory.appendingPathComponent("clean-changes", isDirectory: true)
        try FileManager.default.createDirectory(at: cleanRepository, withIntermediateDirectories: true)
        try "Baseline.\n".write(to: cleanRepository.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(cleanRepository, "init", "--initial-branch=main")
        try runGit(cleanRepository, "config", "user.name", "Playhouse UI Test")
        try runGit(cleanRepository, "config", "user.email", "playhouse-ui-test@example.invalid")
        try runGit(cleanRepository, "add", "tracked.txt")
        try runGit(cleanRepository, "commit", "-m", "Baseline")
        // This case builds its own changed repository: the shared fixture is prepared only for
        // the staged/unstaged case.
        let changes = runDirectory.appendingPathComponent("review-parent/changes", isDirectory: true)
        try FileManager.default.createDirectory(at: changes, withIntermediateDirectories: true)
        let baseline = [
            "staged.txt": "Staged baseline.\n",
            "shared.txt": "Shared baseline.\n",
            "working.txt": "Working baseline.\n",
            "deleted.txt": "Deleted baseline.\n",
            "staged-deleted.txt": "Staged deletion baseline.\n",
            "syntax.json": "{\"value\":\"baseline\"}\n",
        ]
        for (path, contents) in baseline {
            try contents.write(to: changes.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try runGit(changes, "init", "--initial-branch=main")
        try runGit(changes, "config", "user.name", "Playhouse UI Test")
        try runGit(changes, "config", "user.email", "playhouse-ui-test@example.invalid")
        try runGit(changes, "add", ".")
        try runGit(changes, "commit", "-m", "Baseline")
        try "Staged index version.\n".write(to: changes.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        try "Shared index version.\n".write(to: changes.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try "{\"value\":\"working version\"}\n".write(to: changes.appendingPathComponent("syntax.json"), atomically: true, encoding: .utf8)
        try runGit(changes, "add", "staged.txt", "shared.txt")
        try "Shared working version.\n".write(to: changes.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try "Working tree version.\n".write(to: changes.appendingPathComponent("working.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: changes.appendingPathComponent("deleted.txt"))
        try "Untracked file.\n".write(to: changes.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        try runGit(changes, "rm", "--quiet", "staged-deleted.txt")
        _ = try cli(["task", "create", "--title", "Mark all viewed", "--prompt", "Fixture task description.", "--root", changes.path])
        _ = try cli(["task", "create", "--title", "Clean changes", "--prompt", "Fixture task description.", "--root", cleanRepository.path])
        let taskID = try taskID(named: "Mark all viewed")
        let pendingPaths: Set<String> = ["deleted.txt", "shared.txt", "staged-deleted.txt", "staged.txt", "syntax.json", "untracked.txt", "working.txt"]

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Mark all viewed")
        _ = try waitFor("workspace-change-unviewed-shared.txt", timeout: .seconds(10))
        try assert(try query("mark-all-viewed-button") != nil, "The Changes header offers Mark all as viewed while it lists files.")
        try assert(try query("mark-unviewed-shared.txt") == nil, "Changes entries offer mark-viewed, not unview.")
        try attach("The Changes header offers Mark all as viewed")

        try click(waitFor("mark-all-viewed-button"))
        var inventory: [String: Any]?
        try waitUntil(timeout: .seconds(15), "Mark all as viewed should leave nothing pending.") {
            inventory = try? self.cli(["task", "changes", "list", taskID])
            return (inventory?["unviewed"] as? [[String: Any]])?.isEmpty == true
        }
        try assert(Set(((inventory?["viewed"] as? [[String: Any]]) ?? []).compactMap { $0["path"] as? String }) == pendingPaths, "Every file is viewed.")
        try assert(try runGitOutput(changes, "status", "--porcelain", "--", "untracked.txt").trimmingCharacters(in: .whitespacesAndNewlines) == "A  untracked.txt",
                   "Mark all as viewed should stage each file.")
        try assert(try runGitOutput(changes, "status", "--porcelain", "--", "staged-deleted.txt").trimmingCharacters(in: .whitespacesAndNewlines) == "D  staged-deleted.txt",
                   "An already staged deletion is accepted and stays staged.")
        try waitForAbsence("workspace-change-unviewed-shared.txt", timeout: .seconds(10))
        try assert(try query("mark-all-viewed-button") == nil, "With nothing pending, the header no longer offers Mark all as viewed.")
        try click(waitFor("viewed-changes-section"))
        _ = try waitFor("workspace-change-viewed-shared.txt", timeout: .seconds(10))
        let shown = try queryEach(pendingPaths.flatMap { ["workspace-change-viewed-\($0)", "mark-unviewed-\($0)"] })
        for path in pendingPaths {
            try assert(shown["workspace-change-viewed-\(path)"] != nil, "\(path) should be listed under Viewed.")
            try assert(shown["mark-unviewed-\(path)"] != nil, "Each Viewed entry offers Mark as unviewed (\(path)).")
        }
        try assert(try query("mark-viewed-shared.txt") == nil, "A viewed entry offers no mark-viewed.")
        try attach("Every file is listed under Viewed with an unview action")

        try click(waitFor("mark-unviewed-shared.txt"))
        _ = try waitFor("workspace-change-unviewed-shared.txt", timeout: .seconds(10))
        try waitForAbsence("workspace-change-viewed-shared.txt", timeout: .seconds(10))
        try assert(try query("mark-viewed-shared.txt") != nil, "The unviewed file offers mark-viewed again.")
        try assert(try query("mark-all-viewed-button") != nil, "Mark all as viewed returns with a pending file.")
        let afterUnview = try cli(["task", "changes", "list", taskID])
        let pendingAfterUnview = (afterUnview["unviewed"] as? [[String: Any]]) ?? []
        try assert(pendingAfterUnview.compactMap { $0["path"] as? String } == ["shared.txt"], "Only shared.txt is pending.")
        try assert(pendingAfterUnview.first?["hasViewedSnapshot"] as? Bool == false, "The unviewed file has no snapshot.")
        try assert((afterUnview["viewed"] as? [[String: Any]])?.count == pendingPaths.count - 1, "The other files stay viewed.")
        try assert(try runGitOutput(changes, "status", "--porcelain", "--", "shared.txt").trimmingCharacters(in: .whitespacesAndNewlines) == "M  shared.txt",
                   "Unviewing leaves the Git index as it was.")
        try click(waitFor("workspace-change-unviewed-shared.txt"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        try assertText23("workspace-diff-source", equals: "review-parent/changes · Since branch base")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))
        try attach("An unviewed file is listed under Changes again")
        try assertCLIError(try runCLI(["task", "changes", "mark-unviewed", taskID, "--repository", changes.path, "--path", "shared.txt"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["task", "changes", "mark-unviewed", taskID, "--repository", changes.path, "--path", "missing.txt"], expectedStatus: 3), code: "not_found")

        // The Changes section collapses inside the sidebar, which stays open for other sections.
        try assertText23("toggle-workspace-changes-section-button", equals: "Expanded")
        try click(waitFor("toggle-workspace-changes-section-button"))
        try waitForAbsence("workspace-change-unviewed-shared.txt", timeout: .seconds(5))
        try assert(try query("unviewed-changes-section") == nil, "Collapsing hides Changes.")
        try assert(try query("viewed-changes-section") == nil, "Collapsing hides Viewed.")
        let sidebar = try waitFor("task-sidebar")
        try assert(try query("task-sidebar-collapsed") == nil, "Collapsing the section keeps the sidebar open.")
        try assertText23("workspace-changes-title", equals: "Changes")
        try assertText23("toggle-workspace-changes-section-button", equals: "Collapsed")
        try assertText23("collapsed-workspace-changes-section-count", equals: "Changes to review: 1")
        try assert(sidebar.width > 200, "The sidebar stays open (\(sidebar.bounds)).")
        try attach("The collapsed Changes section keeps its header and pending count")

        try openTask(named: "Clean changes")
        _ = try waitFor("workspace-changes-title", timeout: .seconds(10))
        try assertText23("toggle-workspace-changes-section-button", equals: "Collapsed")
        try assert(try query("workspace-changes-empty") == nil, "The collapsed section state is global, so another task opens with it collapsed.")
        try assert(try query("collapsed-workspace-changes-section-count") == nil, "A task with nothing pending shows no count.")
        // The chevron's whole frame toggles, not only the drawn glyph at its center.
        try click(waitFor("toggle-workspace-changes-section-button"), atX: 0.05, y: 0.5)
        _ = try waitFor("workspace-changes-empty", timeout: .seconds(10))
        try assertText23("toggle-workspace-changes-section-button", equals: "Expanded")
        try click(waitFor("toggle-workspace-changes-section-button"), atX: 0.95, y: 0.5)
        try waitForAbsence("workspace-changes-empty", timeout: .seconds(5))
        try assertText23("toggle-workspace-changes-section-button", equals: "Collapsed")
        try click(waitFor("workspace-changes-title"))
        _ = try waitFor("workspace-changes-empty", timeout: .seconds(10))
        try assertText23("toggle-workspace-changes-section-button", equals: "Expanded")

        // Every refresh used to swap No changes for the loading placeholder while Git ran.
        var sawLoadingPlaceholder = false
        for _ in 0..<3 {
            try click(waitFor("refresh-workspace-changes-button"))
            let deadline = Date().addingTimeInterval(0.6)
            repeat {
                if try query("workspace-changes-loading") != nil || query("workspace-changes-empty") == nil { sawLoadingPlaceholder = true }
            } while Date() < deadline
        }
        try assert(!sawLoadingPlaceholder, "Refreshing a loaded task must keep No changes on screen instead of flashing the loading placeholder.")
        try attach("No changes stays on screen across refreshes")

        // Separately, the whole sidebar hides to a narrow rail.
        try click(waitFor("hide-task-sidebar-button"))
        let rail = try waitFor("task-sidebar-collapsed", timeout: .seconds(5))
        try assert(try query("workspace-changes-title") == nil, "The rail hides the Changes header.")
        try assert(try query("collapsed-task-sidebar-count") == nil, "A task with nothing pending shows no count.")
        try assert(rail.width < 60, "The rail is narrow (\(rail.bounds)).")

        try openTask(named: "Mark all viewed")
        _ = try waitFor("task-sidebar-collapsed", timeout: .seconds(10))
        try assertText23("collapsed-task-sidebar-count", equals: "Changes to review: 1")
        try attach("The hidden sidebar keeps the pending count")
        try click(waitFor("show-task-sidebar-button"))
        _ = try waitFor("workspace-changes-title", timeout: .seconds(10))
        try assert(try query("task-sidebar-collapsed") == nil, "Showing the sidebar removes the rail.")
        try assertText23("toggle-workspace-changes-section-button", equals: "Expanded")
        _ = try waitFor("workspace-change-unviewed-shared.txt", timeout: .seconds(10))
    }
}

extension LinuxUIFixture {
    /// Waits for `id`'s label, value or name to be `expected`, as the macOS `assertText`.
    func assertText23(_ id: String, equals expected: String) throws {
        var last = "absent"
        try waitUntil(timeout: .seconds(5), "Unexpected text for \(id): \(last)") {
            guard let element = try self.query(id) else { return false }
            last = "label=\(element.label) value=\(element.value ?? "nil") name=\(element.name)"
            return element.label == expected || element.value == expected || element.name == expected
        }
    }

    /// Scrolls the sidebar's Changes list until row `id` lies inside its visible area, as
    /// XCUITest scrolls an element into view before clicking it. The list shares the sidebar's
    /// spare height with the spacer below it, so a long list scrolls with room left under it.
    func revealInChangesList23(_ id: String) throws -> AccessibleElement {
        let list = try waitFor("workspace-changes-list", timeout: .seconds(10))
        var target = try waitFor(id, timeout: .seconds(10))
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(list.midX), String(list.midY)])
        for _ in 0..<40 {
            guard target.top < list.top || target.bottom > list.bottom else { break }
            _ = try command("/usr/bin/xdotool", ["click", target.top < list.top ? "4" : "5"])
            Thread.sleep(forTimeInterval: 0.15)
            target = try waitFor(id)
        }
        try assert(target.top >= list.top && target.bottom <= list.bottom, "\(id) should scroll into the Changes list: \(target.bounds) in \(list.bounds)")
        return target
    }

    /// The side-by-side editor's presentation, as the macOS `monacoEditorStatus`.
    func diffEditorStatus23(showing path: String? = nil) throws -> String {
        var status = ""
        _ = try? waitUntil(timeout: .seconds(10)) {
            status = try self.query("workspace-diff-editor-status")?.value ?? ""
            return status.hasPrefix("Editor ") && (path.map { status.hasSuffix("showing \($0)") } ?? true)
        }
        return status
    }

    /// The diff the side-by-side editor rendered, as the macOS `renderedDiffValue`.
    func renderedDiffValue23(containing text: String? = nil) throws -> String {
        var value = ""
        _ = try? waitUntil(timeout: .seconds(10)) {
            value = try self.query("diff-editor")?.value ?? ""
            return value.contains("Original:") && (text.map { value.contains($0) } ?? true)
        }
        return value
    }

    /// Whether the async question card `cardID` shows a text label `text` (its state, such as
    /// Answered, or its question), as macOS `card.staticTexts[text].exists`.
    func cardShows23(_ cardID: String, _ text: String) throws -> Bool {
        guard try query(cardID) != nil else { return false }
        return try queryInside(cardID, role: "label").contains { $0.label == text || $0.name == text }
    }

    /// Waits for the open transcript to report the messages it shows ("… 7 of 7 …").
    func waitForTranscriptCounts23() throws {
        _ = try waitFor("conversation-scroll-view", timeout: .seconds(20)) {
            ($0.value ?? "").split(separator: " ").compactMap { Int($0) }.count == 2
        }
    }

    func waitStatus23(taskName: String, _ status: String, timeout: Duration) throws {
        try waitUntil(timeout: timeout, "\(taskName) reaches \(status).") {
            try self.taskRecord(named: taskName)?["status"] as? String == status
        }
    }
}

extension LinuxUIFixture {
    static let cases23: [String: LinuxUICase] = [
        "test_codex_nonblocking_question_keeps_task_in_progress": { try $0.test_codex_nonblocking_question_keeps_task_in_progress() },
        "test_codex_async_questions_render_and_reply_as_followup": { try $0.test_codex_async_questions_render_and_reply_as_followup() },
        "test_codex_async_question_queued_answer_retries": { try $0.test_codex_async_question_queued_answer_retries() },
        "test_codex_async_question_skipped_after_later_message": { try $0.test_codex_async_question_skipped_after_later_message() },
        "test_codex_interrupted_turn_blocks_with_reason_and_can_retry": { try $0.test_codex_interrupted_turn_blocks_with_reason_and_can_retry() },
        "test_task_workspace_changes_group_staged_and_unstaged_diffs": { try $0.test_task_workspace_changes_group_staged_and_unstaged_diffs() },
        "test_task_workspace_changes_mark_all_viewed_and_unview": { try $0.test_task_workspace_changes_mark_all_viewed_and_unview() },
    ]
}
