import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases10.swift.
extension LinuxUIFixture {
    // case-contract: test_standalone_chat_page_sessions_isolate_context | Each standalone chat page is its own provider session: the first turn of a page starts a fresh session carrying the system prompt, which explains the page metadata header and tells the agent to run chat page read only for a page the message continues, plus a Playhouse page metadata header, never a User line, that names the current page by title and ID with a shortened excerpt of its latest exchange and lists recent pages newest first by title and ID only. Later turns on that page resume it without repeating the header, and a different page never shares it, so an earlier page's turns never reach a later page. An annotation that quotes an earlier page carries that whole page into the current turn, marked as a Playhouse page. A page whose latest answer is long sends only the start of that answer, and the agent loads the whole page itself with the real chat page read command. Rotating sessions still leaves every page's messages visible in the transcript.
    func test_standalone_chat_page_sessions_isolate_context() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-chat-page-sessions")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil)
        try openStandaloneChatSidebar()
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")

        func waitForPage(_ title: String) throws -> [String: Any] {
            var active: [String: Any] = [:]
            try waitUntil(timeout: .seconds(30), "The chat never settled on page \(title).") {
                guard let status = try? cli(["chat", "status"]),
                      let page = status["activePage"] as? [String: Any],
                      (status["missedPreviousPageSignal"] as? Bool) == false,
                      page["title"] as? String == title else { return false }
                active = page
                return true
            }
            return active
        }

        func sendFromSidebar(_ prompt: String) throws {
            _ = try waitFor("message-composer")
            let receivedBefore = fixtureTurnCount(executable, containing: prompt)
            try typeIntoField("message-composer", text: prompt)
            try click(waitFor("send-message-button"))
            try waitUntil(timeout: .seconds(30), "The turn should finish.") {
                try fixtureTurnCount(executable, containing: prompt) > receivedBefore && noTurnIsRunning()
            }
        }

        func answerTurns() -> [[String: Any]] {
            fixtureHistoryTurns(executable).filter { !(($0["userText"] as? String) ?? "").hasPrefix("Classify the latest user message") }
        }

        func turn(endingWith message: String) throws -> [String: Any] {
            try unwrap(answerTurns().last { (($0["userText"] as? String) ?? "").hasSuffix(message) },
                       "The fixture never received a turn ending with \(message).")
        }

        try sendFromSidebar("Tell me about volcanoes")
        let volcanoes = try waitForPage("Volcanoes")
        try sendFromSidebar("Tell me about Saturn's rings")
        let saturn = try waitForPage("Saturn Rings")
        try sendFromSidebar("One more thought about Saturn")
        _ = try waitForPage("Saturn Rings")

        let first = try turn(endingWith: "Tell me about volcanoes")
        let second = try turn(endingWith: "Tell me about Saturn's rings")
        let third = try turn(endingWith: "One more thought about Saturn")
        // The turn that opens a page still answers in the page it was sent into; only once the
        // classifier moves it does the next turn get that new page's own session.
        try assert(first["sessionID"] as? String == second["sessionID"] as? String, "One page answers in one session.")
        try assert(third["sessionID"] as? String != first["sessionID"] as? String,
                   "A different page must never share another page's provider session.")
        for pageTurn in [first, third] {
            try assert(pageTurn["resumed"] as? Bool == false, "A page's first turn starts that page's own session.")
            let arguments = try unwrap(pageTurn["arguments"] as? [String], "arguments")
            let promptIndex = try unwrap(arguments.firstIndex(of: "--append-system-prompt"), "--append-system-prompt")
            try assert(arguments[promptIndex + 1].contains("chat page close-turn"),
                       "Every page session must carry the standalone chat system prompt.")
        }
        try assert(second["resumed"] as? Bool == true, "A turn sent into an existing page resumes its session.")
        let volcanoesID = try unwrap(volcanoes["id"] as? String, "volcanoes ID")
        let saturnID = try unwrap(saturn["id"] as? String, "saturn ID")
        let thirdArguments = try unwrap(third["arguments"] as? [String], "third arguments")
        let thirdInstructions = thirdArguments[try unwrap(thirdArguments.firstIndex(of: "--append-system-prompt"), "prompt flag") + 1]
        try assert(thirdInstructions.contains("Playhouse page metadata block"), "The chat instructions explain the page metadata header.")
        try assert(thirdInstructions.contains("chat page read <page-id> to load that page before answering"),
                   "The chat instructions tell the agent to load a continued page itself.")
        let thirdText = try unwrap(third["userText"] as? String, "third text")
        try assert(thirdText.contains("User: Tell me about Saturn's rings"), "A fresh page session gets its own page's latest exchange as an excerpt.")
        try assert(thirdText.contains("Playhouse chat page metadata, not part of the user's message."), "The header is marked as metadata")
        try assert(thirdText.contains("Current page: \"Saturn Rings\" (id: \(saturnID), "), "The header names the current page by title and ID.")
        try assert(thirdText.contains("Recent pages, newest first:\n- \"Volcanoes\" (id: \(volcanoesID), "),
                   "The header lists earlier pages by title and ID.")
        try assert(!thirdText.contains("[Page:"), "A page title is never written as a user line.")
        try assert(!thirdText.contains("Tell me about volcanoes"),
                   "An earlier page's turns are never sent as context for a later page, only its title and ID.")

        try sendFromSidebar("Another thought about Mars")
        _ = try waitForPage("Saturn Rings")
        let fourth = try turn(endingWith: "Another thought about Mars")
        try assert(fourth["sessionID"] as? String == third["sessionID"] as? String, "The same page keeps one session.")
        try assert(fourth["resumed"] as? Bool == true, "A continuing turn resumes the page's session.")
        try assert(!(try unwrap(fourth["userText"] as? String, "fourth text")).contains("<playhouse-handoff-context>"),
                   "A resumed page session must not repeat its page context.")

        // Commenting on a message from an earlier page must carry that page into this turn.
        // Driven through the visible select -> Add comment -> send flow, not the CLI flag, so
        // the composer's own annotation-to-page mapping is what is exercised.
        let archived = try cli(["chat", "page", "read", volcanoesID])["messages"] as? [[String: Any]] ?? []
        try assert(!archived.isEmpty, "The earlier page should still hold its own turns.")
        let historyMessages = try unwrap(try cli(["conversation", "history", chatID])["messages"] as? [[String: Any]], "history")
        let volcanoMessage = try unwrap(historyMessages.first { ($0["text"] as? String) == "Tell me about volcanoes" },
                                        "The earlier page's message should still be in the visible transcript.")
        let volcanoMessageID = try unwrap(volcanoMessage["id"] as? String, "volcano message ID")
        let volcanoViewID = "user-message-\(volcanoMessageID)"
        try assert(try scrollTranscriptUntilExists(volcanoViewID) != nil, "An earlier page's message stays visible after rotation.")
        try assert(try revealInConversation(volcanoViewID), "The earlier page's message should scroll fully into view before it is clicked.")
        try click(waitFor(volcanoViewID))
        try keys("ctrl+a")
        // The selection pill's Comment opens the comment popover; its arrow adds a comment on a user message.
        try addCommentFromSelection("What did we say before?")
        try waitUntil(timeout: .seconds(5), "A comment alone should be sendable.") { try waitFor("send-message-button").enabled }
        try waitUntil(timeout: .seconds(5), "The arrow adds exactly one comment on a user message.") {
            accessibleLabelOrValue(of: try query("pending-comment-count")).contains("1 comment")
        }
        let annotatedBefore = fixtureTurnCount(executable, containing: "What did we say before?")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "The annotated turn should finish.") {
            try fixtureTurnCount(executable, containing: "What did we say before?") > annotatedBefore && noTurnIsRunning()
        }
        _ = try waitForPage("Saturn Rings")
        let annotated = try unwrap(answerTurns().last { (($0["userText"] as? String) ?? "").contains("What did we say before?") },
                                   "The annotated turn never reached the provider.")
        let annotatedText = try unwrap(annotated["userText"] as? String, "annotated text")
        try assert(annotatedText.contains("User: Tell me about volcanoes"), "A page quoted by a comment travels whole with the turn that quotes it.")
        try assert(annotatedText.contains("Playhouse page \"Volcanoes\" (id: \(volcanoesID), "),
                   "An attached page is marked as a Playhouse page, not as a user line.")
        try assert(!annotatedText.contains("[Page:"), "No page user line")

        // A page whose answer is long: the next turn, in that page's fresh session, gets only a
        // shortened excerpt of the latest exchange, and loads the whole page with chat page read.
        try sendFromSidebar("Open a lava page long-answer-page:Lava-Flows")
        let lavaID = try unwrap(try waitForPage("Lava Flows")["id"] as? String, "lava ID")
        let recall = "recall-earlier-pages page-id:\(lavaID)"
        try sendFromSidebar(recall)
        _ = try waitForPage("Lava Flows")
        let recalled = try turn(endingWith: recall)
        try assert(recalled["resumed"] as? Bool == false, "The new page's first turn starts that page's own session.")
        let header = try unwrap(recalled["userText"] as? String, "recalled text")
        try assert(header.contains("Current page: \"Lava Flows\" (id: \(lavaID), "), "The header names Lava Flows")
        let saturnLine = try unwrap(header.range(of: "- \"Saturn Rings\" (id: \(saturnID), "), "Recent pages are listed.")
        let volcanoesLine = try unwrap(header.range(of: "- \"Volcanoes\" (id: \(volcanoesID), "), "Volcanoes is listed")
        try assert(saturnLine.lowerBound < volcanoesLine.lowerBound, "Recent pages are listed newest first.")
        try assert(header.contains("Claude: Lava Flows full answer: lava detail"), "The excerpt keeps the start of the latest answer.")
        try assert(header.contains(" […]"), "A long answer is shortened in the excerpt.")
        try assert(!header.contains("END-OF-LONG-ANSWER"), "The whole answer is not sent until the agent reads the page.")
        try assert(!header.contains("Lava Flows opening note."), "Only the latest exchange is excerpted.")
        try assert(!header.contains("One more thought about Saturn"), "Another page's turns never travel with the header.")
        try assert(header.count - recall.count < 3_500, "The header stays small however long the page is.")
        let reads = ((recalled["reportCommands"] as? [[String: Any]]) ?? []).filter {
            (($0["command"] as? String) ?? "").contains(" chat page read ")
        }
        try assert(reads.count == 1, "The agent loads the continued page itself.")
        let readOutput = try unwrap(reads.first?["output"] as? String, "read output")
        let loaded = try unwrap((try JSONSerialization.jsonObject(with: Data(readOutput.utf8)) as? [String: Any])?["result"] as? [String: Any], "read result")
        try assert((loaded["page"] as? [String: Any])?["id"] as? String == lavaID, "The read loads the Lava page")
        try assert(((loaded["messages"] as? [[String: Any]]) ?? []).contains { (($0["text"] as? String) ?? "").hasSuffix("END-OF-LONG-ANSWER") },
                   "chat page read returns the whole page, long answer included.")

        // The transcript renders a window that starts at the latest turn, so earlier pages are
        // revealed before checking that rotating sessions kept every one of them.
        try assert(try revealWholeTranscript(), "The whole chat transcript should load.")
        // Earlier pages render only near the viewport, so each check scans the transcript.
        try assert(try transcriptScan { chatPageSeparatorIsVisible("Volcanoes") }, "Rotating sessions must not hide earlier pages.")
        try assert(try transcriptScan { chatPageSeparatorIsVisible("Saturn Rings") }, "Saturn Rings stays visible")
        try assert(try transcriptScan { chatPageSeparatorIsVisible("Lava Flows") }, "Lava Flows stays visible")
        try assert(try transcriptScan { try query("user-message-*", containing: "Tell me about volcanoes") != nil },
                   "Earlier pages stay visible in the chat transcript.")
        try attach("Standalone chat pages keep separate sessions")
    }

    // case-contract: test_standalone_chat_answer_stays_final_around_close_turn | A standalone chat reports no task outcome, so it ends every turn with Playhouse's own chat page close-turn signal. When Claude runs that signal after its answer and before its closing line, the answer and closing line form one final answer, not commentary, in the streamed final answer, fresh CLI/XPC history, and the visible transcript, so the response is never left buried inside the Worked for disclosure; text written before an ordinary tool earlier in the same turn still stays commentary there, and the close-turn command really runs and succeeds. The chat instructions ask for close-turn before the final reply, which must end the turn, keep exactly one real close-turn per turn and no page bookkeeping in the answer, and carry no hidden escalation. A turn that runs close-turn first and answers after it shows exactly one final answer, filed onto the active page, with no nudge. When the turn ends on close-turn and Claude Code adds its own no-visible-output notice to the same turn, the notice streams once as a user-side message and stays in fresh history between the answer and what Claude writes after it, rendering as an automatic message from Claude Code rather than the user's bubble; that later text is a separate final message, so no bubble holds the answer twice, and the notice is never filed into a chat page. This classification is Claude-specific because Playhouse derives each message's phase from Claude's tool stream and only Claude Code adds such a notice inside a turn, while Codex reports the phase in its own protocol and never injects a hidden message into a turn.
    func test_standalone_chat_answer_stays_final_around_close_turn() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-chat-close-turn")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil)
        try openStandaloneChatSidebar()
        _ = try runCLI(["chat", "open"])

        let intent = "Let me check the newer release first."
        let answer = "Confirmed: 2.1.309 registers the new model and 2.1.308 does not."
        let closing = "Tell me if you want the upgrade command."
        let prompt = "Summarize the release notes."
        func waitForBubble(containing text: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
            var found: AccessibleElement?
            try waitUntil(timeout: timeout, "A transcript message should show: \(text)") {
                found = try transcriptBubbles(containing: text).first
                return found != nil
            }
            return found!
        }

        try typeIntoField("message-composer", text: prompt)
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(30), "The chat turn should finish.") {
            try fixtureTurnCount(executable, containing: prompt) > 0 && noTurnIsRunning()
        }
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(20)) { $0.label.hasPrefix("Worked for") || $0.name.hasPrefix("Worked for") }

        // Settling re-renders the transcript (commentary folds into Worked for), so the answer can briefly be mid-layout.
        _ = try waitForBubble(containing: answer)
        _ = try waitForBubble(containing: closing, timeout: .seconds(5))
        try assert(try transcriptBubbles(containing: intent).isEmpty, "Text written before an ordinary tool stays collapsed commentary.")
        try attach("standalone-chat-answer-is-the-response")

        try click(waitFor("codex-activity-disclosure"))
        let activityDetails = try waitFor("codex-activity-details", timeout: .seconds(5))
        // A progress bubble is a Markdown atom identified by the provider message it was built from.
        func progressBubbles(forMessageID messageID: String) throws -> [AccessibleElement] {
            try queryAll("codex-progress-message-\(messageID)*").filter {
                $0.top >= activityDetails.top - 1 && $0.bottom <= activityDetails.bottom + 1
            }
        }
        try assert(try progressBubbles(forMessageID: "msg_chat_answer").isEmpty,
                   "The answer must never be demoted into a Worked for progress entry.")
        let intentBubbles = try progressBubbles(forMessageID: "msg_chat_intent")
        try assert(!intentBubbles.isEmpty, "The text written before an ordinary tool belongs inside Worked for.")
        try assert(intentBubbles.contains { $0.label.contains(intent) || ($0.value ?? "").contains(intent) },
                   "The Worked for progress entry should carry the commentary Claude wrote before its tool call: \(intentBubbles)")
        try attach("standalone-chat-worked-for-holds-only-commentary")
        try click(waitFor("codex-activity-disclosure"))

        let status = try cli(["chat", "status"])
        try assert(status["missedPreviousPageSignal"] as? Bool == false,
                   "A close-turn signal that really ran must satisfy the page signal instead of falling back to the classifier.")

        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")
        func fixtureTurns() -> [[String: Any]] {
            fixtureHistoryTurns(executable).filter {
                !((($0["userText"] as? String) ?? "").hasPrefix("Classify the latest user message"))
            }
        }
        func nudgeCount() -> Int {
            fixtureTurns().filter { (($0["userText"] as? String) ?? "").contains("Playhouse internal outcome nudge:") }.count
        }
        func turnMessages(prompt: String) throws -> [String] {
            let messages = try cli(["conversation", "history", chatID])["messages"] as? [[String: Any]] ?? []
            let turnID = try unwrap(messages.first { ($0["role"] as? String) == "user" && ($0["text"] as? String) == prompt }?["turnID"] as? String, "turn of \(prompt)")
            return messages.filter { ($0["turnID"] as? String) == turnID }.map {
                "\(($0["role"] as? String) ?? "")|\(($0["phase"] as? String) ?? "")|\(($0["text"] as? String) ?? "")"
            }
        }
        func send(_ prompt: String) throws {
            try typeIntoField("message-composer", text: prompt)
            try click(waitFor("send-message-button") { $0.enabled })
            try waitUntil(timeout: .seconds(30), "The chat turn \(prompt) should finish.") {
                try fixtureTurnCount(executable, containing: prompt) > 0 && noTurnIsRunning()
            }
        }
        let arguments = try unwrap(fixtureTurns().last?["arguments"] as? [String], "turn arguments")
        let instructions = arguments[try unwrap(arguments.firstIndex(of: "--append-system-prompt"), "system prompt") + 1]
        try assert(instructions.contains("before you write your final reply"), "The instructions must put close-turn before the final reply.")
        try assert(instructions.contains("never end a turn on a tool call"), "never end a turn on a tool call")
        try assert(instructions.contains("Run exactly one close-turn per turn"), "Run exactly one close-turn per turn")
        try assert(instructions.contains("never just write it as text in your reply"), "never just write it as text in your reply")
        try assert(instructions.contains("never write the page name"), "never write the page name")
        try assert(instructions.contains("previous response had no visible output but you already answered in this turn, do not repeat the answer"),
                   "The instructions cover Claude Code's no-visible-output notice")
        try assert(!instructions.contains("At the end of every single turn"), "No end-of-turn wording")
        try assert(!instructions.contains("CRITICAL, READ FIRST"), "No hidden escalation is prepended to the chat instructions.")

        // close-turn first, then the reply: one visible final answer, filed, and no nudge.
        let closeFirstPrompt = "Name the largest moon of Jupiter."
        let closeFirstAnswer = "Ganymede is the largest moon of Jupiter."
        try send(closeFirstPrompt)
        _ = try waitForBubble(containing: closeFirstAnswer)
        try assert(try turnMessages(prompt: closeFirstPrompt) == ["user||\(closeFirstPrompt)", "assistant|final_answer|\(closeFirstAnswer)"],
                   "The close-turn-first turn holds exactly one final answer: \(try turnMessages(prompt: closeFirstPrompt))")
        try assert(nudgeCount() == 0, "A turn whose close-turn ran is settled, so Playhouse sends it no nudge.")
        let activePageID = try unwrap((try cli(["chat", "status"])["activePage"] as? [String: Any])?["id"] as? String, "active page")
        func pageTexts() throws -> [String] {
            (try cli(["chat", "page", "read", activePageID])["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        }
        try assert(try pageTexts().contains(closeFirstAnswer), "The close-turn-first turn is filed onto the active page.")
        try attach("standalone-chat-close-turn-first-single-answer")

        // Claude Code's own no-visible-output notice: an automatic message from Claude Code,
        // between the answer and a separate reply, never merged into one bubble.
        let noticePrompt = "Name the largest moon of Saturn."
        let noticeAnswer = "Titan is the largest moon of Saturn."
        let noticeReply = "I already answered above."
        let noticeText = "[Your previous response had no visible output. Please continue and produce a user-visible response.]"
        try send(noticePrompt)
        let answerBubble = try waitForBubble(containing: noticeAnswer)
        let replyBubble = try waitForBubble(containing: noticeReply, timeout: .seconds(5))
        let noticeBubble = try assertAutomaticMessageBubble(taskID: chatID, containing: noticeText, sender: "Claude Code")
        try assert(answerBubble.top < noticeBubble.top, "The notice follows the answer.")
        try assert(noticeBubble.top < replyBubble.top, "The reply follows the notice.")
        try assert(!transcriptContains("Claude Code automatic notice:"), "The notice's internal marker line is never shown.")
        try assert(try transcriptBubbles(containing: noticeAnswer).allSatisfy { !$0.label.contains(noticeReply) },
                   "No bubble may hold the answer together with what Claude wrote after the notice.")
        try assert(try turnMessages(prompt: noticePrompt) == [
            "user||\(noticePrompt)",
            "assistant|final_answer|\(noticeAnswer)",
            "user||Claude Code automatic notice:\n\(noticeText)",
            "assistant|final_answer|\(noticeReply)",
        ], "Fresh history keeps the answer, the notice and the reply apart, in turn order: \(try turnMessages(prompt: noticePrompt))")
        try assert(!(try pageTexts().contains { $0.contains(noticeText) }), "Claude Code's notice is never filed into a chat page.")
        try assert(try pageTexts().contains(noticeReply), "The reply is filed onto the page")
        try assert(nudgeCount() == 0, "The notice turn ran close-turn, so it gets no Playhouse nudge.")
        try attach("standalone-chat-claude-code-notice-is-automatic")
    }

    // case-contract: test_standalone_chat_missed_close_turn_gets_visible_nudge | When a standalone chat turn ends without its chat page close-turn signal, Playhouse sends exactly one follow-up turn through the same unsettled-turn recovery loop task conversations use. Its prompt starts with the Playhouse nudge marker, asks for close-turn on the previous reply and never for a task outcome, and stays in the chat transcript as an automatic message from Playhouse, followed by the agent's reply. A close-turn run in that nudge settles the turn and classifies the user's turn, which moves to the new titled page without the fallback classifier; the nudge turn and its reply are never filed into a chat page or replayed into a page's seeded context. A nudge that goes unanswered is not retried, the background classifier then decides the page, the chat never gets a board status such as Blocked, and task outcome is rejected for the chat. The nudge loop, the close-turn CLI and the turn outcome store are shared by Claude and Codex, so one representative provider (Claude) covers this case, and the round-trip case shows a Codex chat turn reaching the same nudge.
    func test_standalone_chat_missed_close_turn_gets_visible_nudge() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-chat-close-turn-nudge")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil)
        try openStandaloneChatSidebar()
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")
        let prompt = "Plan a weekend hiking trip."
        let answer = "Pick a loop trail under 15 km and start early."
        func waitForBubble(containing text: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
            var found: AccessibleElement?
            try waitUntil(timeout: timeout, "A transcript message should show: \(text)") {
                found = try transcriptBubbles(containing: text).first
                return found != nil
            }
            return found!
        }
        func fixtureTurns() -> [[String: Any]] {
            fixtureHistoryTurns(executable).filter {
                !((($0["userText"] as? String) ?? "").hasPrefix("Classify the latest user message"))
            }
        }
        func nudgeTurns() -> [[String: Any]] {
            fixtureTurns().filter { (($0["userText"] as? String) ?? "").contains("Playhouse internal outcome nudge:") }
        }
        func chatStatus() throws -> [String: Any] { try cli(["chat", "status"]) }
        func send(_ text: String) throws {
            try typeIntoField("message-composer", text: text)
            try click(waitFor("send-message-button") { $0.enabled })
        }

        // The turn answers but never runs close-turn: one visible nudge follows, which the
        // agent answers by running close-turn for that reply.
        try send(prompt)
        try waitUntil(timeout: .seconds(30), "A chat turn that skipped close-turn gets exactly one nudge, and the chat settles.") {
            try nudgeTurns().count == 1 && noTurnIsRunning()
        }
        let nudge = try unwrap(nudgeTurns().first, "nudge turn")
        let nudgeText = (nudge["userText"] as? String) ?? ""
        try assert(nudgeText.contains("chat page close-turn \(chatID)"), "The chat nudge asks for close-turn on the previous reply.")
        try assert(!nudgeText.contains("task outcome"), "A chat is never asked for a task outcome.")
        try assert(((nudge["reportCommands"] as? [[String: Any]])?.first?["output"] as? String ?? "").contains("\"ok\":true"),
                   "The nudge's close-turn really runs and succeeds")
        _ = try waitForBubble(containing: answer)
        let nudgeBubble = try assertAutomaticMessageBubble(taskID: chatID, containing: "This is the only reminder for that reply.")
        let replyBubble = try waitForBubble(containing: "Filed.", timeout: .seconds(5))
        let answerBubble = try waitForBubble(containing: answer)
        try assert(answerBubble.top < nudgeBubble.top, "The nudge follows the answer it is about.")
        try assert(nudgeBubble.top < replyBubble.top, "The agent's reply follows the nudge.")
        try assert(!transcriptContains("Playhouse internal outcome nudge:"), "The nudge's internal marker line is never shown.")
        try waitUntil("The nudge's close-turn moves the user's turn to its new titled page.") { chatPageSeparatorIsVisible("Hiking trip") }
        // The turn is filed after the nudge loop, so its page contents can land just after the turn settles.
        var hikingPage: [String: Any] = [:]
        var pageTexts: [String] = []
        try waitUntil(timeout: .seconds(15), "Only the user's turn is filed on its page, never the nudge or its reply") {
            guard let status = try? chatStatus(),
                  status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any],
                  page["title"] as? String == "Hiking trip",
                  let pageID = page["id"] as? String,
                  let messages = (try? cli(["chat", "page", "read", pageID]))?["messages"] as? [[String: Any]] else { return false }
            hikingPage = page
            pageTexts = messages.compactMap { $0["text"] as? String }
            return pageTexts == [prompt, answer]
        }
        try assert(hikingPage["title"] as? String == "Hiking trip", "The page is titled Hiking trip")
        let history = try Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))
        try assert(!String(decoding: history, as: UTF8.self).contains("Classify the latest user message"),
                   "A nudge that got close-turn run leaves nothing for the fallback classifier.")
        let chatState = try unwrap(try cli(["chat", "open"])["status"] as? String, "chat status")
        try assert(["In Progress", "Waiting Response"].contains(chatState), "A chat nudge never sets a board status such as Blocked: \(chatState)")
        try assertCLIError(try runCLI(["task", "outcome", chatID, "completed"], expectedStatus: 2), code: "invalid_argument")
        try attach("standalone-chat-close-turn-nudge-is-visible")

        // A second missed turn whose nudge goes unanswered: one nudge, no Blocked, and the
        // background classifier decides the page. The new page's session is seeded with its own
        // turn, never with the nudge or its reply.
        try send("Tell me about volcanoes")
        try waitUntil(timeout: .seconds(45), "An unanswered nudge leaves the page to the fallback classifier.") {
            guard nudgeTurns().count == 2, try noTurnIsRunning(),
                  let status = try? chatStatus(),
                  status["missedPreviousPageSignal"] as? Bool == false,
                  (status["activePage"] as? [String: Any])?["title"] as? String == "Volcanoes" else { return false }
            return true
        }
        try assert((nudgeTurns().last?["reportCommands"] as? [Any])?.count == 0, "This nudge goes unanswered.")
        let seeded = try unwrap(fixtureTurns().first { (($0["userText"] as? String) ?? "").hasSuffix("Tell me about volcanoes") }?["userText"] as? String, "seeded turn")
        try assert(seeded.contains(prompt) && seeded.contains(answer), "The new page's session is seeded with its own turn.")
        try assert(!seeded.contains("Playhouse internal outcome nudge:"), "A nudge is never replayed into page context.")
        try assert(!seeded.contains("Filed."), "A nudge's reply is never replayed into page context.")
        try waitUntil("The Volcanoes page separator shows") { chatPageSeparatorIsVisible("Volcanoes") }
        try assertAutomaticMessageBubble(taskID: chatID, containing: "This is the only reminder for that reply.")
        try assert(nudgeTurns().count == 2, "An unanswered chat nudge is not retried.")
        let laterState = try unwrap(try cli(["chat", "open"])["status"] as? String, "chat status")
        try assert(["In Progress", "Waiting Response"].contains(laterState), "An unanswered chat nudge never marks the chat Blocked.")
        try attach("standalone-chat-unanswered-nudge-falls-back")
    }

    // case-contract: test_standalone_chat_claude_fallback_classifier | When a standalone chat uses Claude, a missed page signal invokes the Haiku helper at low effort; a malformed result is rejected and retried, an unrelated later question and its assistant reply move to a new titled page, the UI keeps page evaluation visually quiet without blocking the primary answer, updates the transcript separator when classification completes, and holds a following send until the decision resolves, and appends the related follow-up in chronological order. The Claude-specific model and effort arguments are verified through the real CLI/XPC path. An explicit page start during a pending fallback cancels its stale result, keeps the missed turn on its original page, and clears the warning. If all helper results are invalid, the pending decision remains durable, blocks the next provider send, and retries after the helper recovers; the UI keeps the unresolved state visually quiet and sends successfully once recovery completes.
    func test_standalone_chat_claude_fallback_classifier() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-chat-page-fallback")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil)
        try openStandaloneChatSidebar()
        let opened = try cli(["chat", "open"])
        try assert(opened["id"] as? String != nil, "The chat opens")
        try assert(opened["conversationProvider"] as? String == "claude", "The chat uses Claude: \(opened)")
        let firstPage = try unwrap(try cli(["chat", "page", "new", "--title", "General chat"])["page"] as? [String: Any], "first page")
        let hold = URL(fileURLWithPath: executable.path + ".hold-classifier")
        let active = URL(fileURLWithPath: executable.path + ".classifier-active")
        let release = URL(fileURLWithPath: executable.path + ".classifier-release")
        func activePage() -> [String: Any]? { (try? cli(["chat", "status"]))?["activePage"] as? [String: Any] }
        func pageMessages(_ id: String) throws -> [[String: Any]] {
            try cli(["chat", "page", "read", id])["messages"] as? [[String: Any]] ?? []
        }

        func sendFromSidebar(_ prompt: String, expectedTitle: String) throws {
            _ = try waitFor("message-composer")
            if prompt == "Tell me about volcanoes" { try Data().write(to: hold) }
            try typeIntoField("message-composer", text: prompt)
            try assert(try waitFor("send-message-button").enabled, "Standalone chat should remain sendable without a repository parent.")
            try click(waitFor("send-message-button"))
            if prompt == "Tell me about volcanoes" {
                try waitUntil(timeout: .seconds(15), "The Haiku fallback should remain held after the primary Claude turn finishes.") {
                    FileManager.default.fileExists(atPath: active.path)
                }
                try assert(try query("chat-active-page-title") == nil, "Page titles should appear in transcript separators, not the header.")
                try assert(try query("chat-missed-page-signal-notice") == nil, "Page evaluation should stay visually quiet while pending.")
                try assert(try descendants(ofRole: "progress bar", inside: "chat-sidebar").isEmpty, "Page evaluation should not show a loader in the chat sidebar.")
                try waitUntil("The primary Claude answer should be visible while fallback classification is pending.") {
                    try !transcriptBubbles(containing: "OK.").isEmpty
                }
                try waitUntil("A background classifier must not keep the chat turn running.") { try noTurnIsRunning() }
                try assert(chatPageSeparatorIsVisible("General chat"), "The General chat separator stays while the decision is pending")
                return
            }
            if prompt == "Tell me about Saturn's rings" {
                Thread.sleep(forTimeInterval: 3)
                try assert(fixtureTurnCount(executable, containing: prompt) == 0, "The queued Claude turn should wait for the prior page decision.")
                try Data("Release classifier.\n".utf8).write(to: release)
            }
            do {
                try waitUntil(timeout: .seconds(30), "The Haiku fallback should persist and visibly show the title \(expectedTitle).") {
                    guard chatPageSeparatorIsVisible(expectedTitle), let status = try? cli(["chat", "status"]) else { return false }
                    return status["missedPreviousPageSignal"] as? Bool == false
                }
            } catch {
                throw LinuxUITestFailure(message: "\(error.localizedDescription) separators=\((try? queryAll("chat-page-separator").map { $0.label }) ?? []) status=\((try? cli(["chat", "status"])) ?? [:])")
            }
            try assert(try query("chat-missed-page-signal-notice") == nil, "No missed-signal notice once the decision persisted")
        }

        try sendFromSidebar("Tell me about volcanoes", expectedTitle: "Volcanoes")
        try sendFromSidebar("Tell me about Saturn's rings", expectedTitle: "Saturn Rings")
        try sendFromSidebar("One more thought about Saturn", expectedTitle: "Saturn Rings")

        try waitUntil(timeout: .seconds(30), "The related follow-up must finish on the selected page in transcript order.") {
            guard let status = try? cli(["chat", "status"]),
                  status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any],
                  page["title"] as? String == "Saturn Rings",
                  let pageID = page["id"] as? String,
                  let messages = try? pageMessages(pageID) else { return false }
            return messages.compactMap { $0["text"] as? String } == ["Tell me about Saturn's rings", "OK.", "One more thought about Saturn", "OK."]
        }

        let current = try unwrap(activePage(), "active page")
        try assert(current["id"] as? String != firstPage["id"] as? String, "The active page moved off the first page")
        let firstMessages = try pageMessages(try unwrap(firstPage["id"] as? String, "first page ID"))
        let activeMessages = try pageMessages(try unwrap(current["id"] as? String, "active page ID"))
        try assert(firstMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == "Tell me about volcanoes" }, "Volcanoes stays on the first page")
        try assert(firstMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "OK." }, "Its answer stays too")
        try assert(firstMessages.filter { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "OK." }.count == 1,
                   "The Saturn assistant reply must not remain duplicated on the Volcanoes page.")
        try assert(activeMessages.map { $0["text"] as? String } == ["Tell me about Saturn's rings", "OK.", "One more thought about Saturn", "OK."],
                   "A related turn after fallback must append in chronological order.")
        try assert(!firstMessages.contains { ($0["text"] as? String) == "Tell me about Saturn's rings" }, "Saturn moved off the first page")
        let pages = try cli(["chat", "page", "list"])["pages"] as? [[String: Any]] ?? []
        try assert(pages.count == 2, "Two pages: \(pages)")
        try assert(Set(pages.compactMap { $0["title"] as? String }) == Set(["Volcanoes", "Saturn Rings"]), "Pages are titled by the fallback: \(pages)")
        let turns = fixtureHistoryTurns(executable)
        let classifications = turns.filter { ($0["userText"] as? String)?.hasPrefix("Classify the latest user message for Playhouse's continuous chat page index.") == true }
        try assert(classifications.count == 4, "The fallback should retry one malformed result and classify a later follow-up: \(classifications.count)")
        for turn in classifications {
            try assert(turn["effort"] as? String == "low", "The classifier runs at low effort")
            let arguments = try unwrap(turn["arguments"] as? [String], "classifier arguments")
            let modelIndex = try unwrap(arguments.firstIndex(of: "--model"), "--model")
            try assert(arguments[modelIndex + 1] == "haiku", "The classifier uses Haiku")
        }

        let priorPageID = try unwrap(current["id"] as? String, "prior page ID")
        try? FileManager.default.removeItem(at: active)
        try? FileManager.default.removeItem(at: release)
        try Data().write(to: hold)
        try typeIntoField("message-composer", text: "Tell me about Neptune")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The Neptune classifier is held") { FileManager.default.fileExists(atPath: active.path) }
        let explicitPage = try unwrap(try cli(["chat", "page", "new", "--title", "Explicit topic"])["page"] as? [String: Any], "explicit page")
        try refreshStandaloneChatSidebar()
        // A page's title separator is drawn before its first message, so the new page shows
        // once a turn lands on it (asserted after the Mars send below).
        try assert(try query("chat-missed-page-signal-notice") == nil, "No missed-signal notice after the explicit page")
        try Data("Release classifier.\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(30), "The late classifier must not replace the explicit page.") {
            activePage()?["id"] as? String == explicitPage["id"] as? String
        }
        try assert(try pageMessages(try unwrap(explicitPage["id"] as? String, "explicit page ID")).isEmpty, "The explicit page starts empty")
        let oldPageMessages = try pageMessages(priorPageID)
        try assert(oldPageMessages.contains { ($0["text"] as? String) == "Tell me about Neptune" }, "Neptune stays on its original page")
        try assert(oldPageMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "OK." }, "Its answer stays too")

        let classifierFailure = URL(fileURLWithPath: executable.path + ".fail-classifier")
        try Data().write(to: classifierFailure)
        try typeIntoField("message-composer", text: "Tell me about Mars")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "Malformed helper results keep the pending decision durable") {
            (try? cli(["chat", "status"]))?["missedPreviousPageSignal"] as? Bool == true
        }
        try waitUntil("The explicit page's title should appear with its first message.") { chatPageSeparatorIsVisible("Explicit topic") }
        try waitUntil("The Mars turn should finish before the next send.") { try noTurnIsRunning() }
        try typeIntoField("message-composer", text: "Do not overtake Mars")
        try click(waitFor("send-message-button"))
        _ = try waitFor("codex-chat-error", timeout: .seconds(15))
        try assert(!fixtureHistoryTurns(executable).contains { ($0["userText"] as? String) == "Do not overtake Mars" },
                   "The blocked follow-up must not reach the provider.")
        try FileManager.default.removeItem(at: classifierFailure)
        _ = try runCLI(["chat", "status"])
        let retryStatus = try cli(["chat", "status"])
        try assert(!(retryStatus["missedPreviousPageSignal"] as? Bool ?? true), "The decision recovers once the helper does")
        try assert((retryStatus["activePage"] as? [String: Any])?["title"] as? String == "Mars", "The recovered decision titles Mars: \(retryStatus)")
        try refreshStandaloneChatSidebar()
        try waitUntil("The Mars separator shows") { chatPageSeparatorIsVisible("Mars") }
        try assert(try query("chat-missed-page-signal-notice") == nil, "No missed-signal notice after recovery")
        try click(waitFor("message-composer"))
        try keys("ctrl+a")
        try type("Another thought about Mars")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "A new send should work once the pending page decision has recovered.") {
            guard let status = try? cli(["chat", "status"]),
                  status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any],
                  page["title"] as? String == "Mars",
                  let pageID = page["id"] as? String,
                  let messages = try? pageMessages(pageID) else { return false }
            return messages.contains { ($0["text"] as? String) == "Another thought about Mars" }
        }
    }

    // case-contract: test_standalone_chat_recalls_loaded_pages | When a standalone chat's agent loads an earlier page into its context with `chat page read`, the conversation renders one deterministic "Recalling <page title>" line per loaded page, titled from the page archive rather than from anything the agent wrote, in the order the pages were read. The lines are visible in the turn that read them without opening the Worked for disclosure, stay once the turn settles and after a later turn and a reopen, and the read commands really run and succeed so the history carries each call and the page's own title. The line is derived from Playhouse's own provider-neutral command activity (a shell call titled "Running <command>" for both Claude and Codex) and the page store, so provider selection cannot change it; one representative provider (Claude) covers the shared path.
    func test_standalone_chat_recalls_loaded_pages() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-chat-recall")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil)
        try openStandaloneChatSidebar()
        _ = try runCLI(["chat", "open"])
        let titles = ["Volcano research", "Saturn notes"]
        var pageIDs: [String] = []
        for title in titles {
            let page = try unwrap((try cli(["chat", "page", "new", "--title", title]))["page"] as? [String: Any], "page")
            pageIDs.append(try unwrap(page["id"] as? String, "page ID"))
        }
        _ = try runCLI(["chat", "page", "new", "--title", "Current topic"])

        func recallRowID(_ index: Int) -> String { "conversation-chat-page-recall-toolu_recall_\(index)" }
        func send(_ prompt: String) throws {
            try typeIntoField("message-composer", text: prompt)
            try click(waitFor("send-message-button") { $0.enabled })
        }
        func waitForRecallLabel(_ index: Int, _ title: String) -> Bool {
            (try? waitFor(recallRowID(index)) { $0.label == "Recalling \(title)" || $0.name == "Recalling \(title)" }) != nil
        }
        // The fixture holds the live turn for a minute, and each accessibility read of the whole
        // window takes a second or two, so the live lines are read together in one query.
        func liveRecallRows() throws -> [AccessibleElement] {
            try queryAll("conversation-chat-page-recall-toolu_recall_*")
        }
        let hold = URL(fileURLWithPath: executable.path + ".recall-hold")
        let ready = URL(fileURLWithPath: executable.path + ".recall-ready")
        let release = URL(fileURLWithPath: executable.path + ".recall-release")
        try Data().write(to: hold)
        let prompt = "recall-earlier-pages " + pageIDs.map { "page-id:\($0)" }.joined(separator: " ")
        try send(prompt)
        try waitUntil(timeout: .seconds(30), "The recalling turn should be held open after its reads.") {
            FileManager.default.fileExists(atPath: ready.path)
        }
        try assert(try query("pause-response-button") != nil && !(cli(["conversation", "runtime"])["activeThreadIDs"] as? [String] ?? []).isEmpty,
                   "The turn is still running while the lines are checked.")
        var live: [AccessibleElement] = []
        try waitUntil("A Recalling line for each page should render the moment its read is seen, while the turn runs.") {
            live = try liveRecallRows()
            return live.map { $0.label } == titles.map { "Recalling \($0)" } || live.map { $0.name } == titles.map { "Recalling \($0)" }
        }
        try assert(live.map { $0.id ?? "" } == [recallRowID(0), recallRowID(1)] && live[0].top < live[1].top,
                   "Lines render in the order the pages were read: \(live)")
        // The list holds exactly one row per read, so a live read renders as one Recalling line,
        // not again as a command row in the work list.
        if let details = try query("codex-activity-details") {
            let row = live[0]
            try assert(details.width == 0 || !(row.top >= details.top && row.bottom <= details.bottom && row.left >= details.left && row.right <= details.right),
                       "The line stands on its own rather than inside the work disclosure.")
        }
        try attach("standalone-chat-recalling-lines-live")
        try Data().write(to: release)
        try waitUntil(timeout: .seconds(30), "The recalling turn should finish.") {
            try fixtureTurnCount(executable, containing: "recall-earlier-pages") > 0 && noTurnIsRunning()
        }
        for (index, title) in titles.enumerated() {
            try assert(waitForRecallLabel(index, title), "The line for \(title) stays once the turn settles.")
        }
        let disclosure = try waitFor("codex-activity-disclosure", timeout: .seconds(20))
        try assert((disclosure.value ?? "").hasPrefix("Collapsed"), "Worked for stays collapsed while the lines are visible: \(String(describing: disclosure.value))")
        try attach("standalone-chat-recalling-lines")

        try send("recall-earlier-pages")
        try waitUntil(timeout: .seconds(30), "A later turn should finish.") {
            try fixtureTurnCount(executable, containing: "recall-earlier-pages") > 1 && noTurnIsRunning()
        }
        try assert(try revealWholeTranscript(), "The earlier turn should load as the reader scrolls up.")
        for (index, title) in titles.enumerated() {
            _ = try scrollTranscriptUntilExists(recallRowID(index))
            try assert(waitForRecallLabel(index, title), "The Recalling line for \(title) should stay after a later turn.")
        }
        try attach("standalone-chat-recalling-lines-after-later-turn")

        try refreshStandaloneChatSidebar()
        try assert(try revealWholeTranscript(), "The reopened chat should load its earlier turn as the reader scrolls up.")
        for (index, title) in titles.enumerated() {
            _ = try scrollTranscriptUntilExists(recallRowID(index))
            try assert(waitForRecallLabel(index, title), "The Recalling line for \(title) should survive reopening the chat.")
        }
    }

    // case-contract: test_task_prompt_draft_persists_after_back | Creating a repository task leaves its selected branch pending while the composer automatically saves an unsent prompt as it is typed; clearing the composer clears the stored draft, backing out needs no Save button, and reopening restores the draft without creating a branch or worktree. Blank drafts cannot be stored, and invalid status changes are rejected without mutation. Backing out of an Untitled task with a draft reserves Generating title… on its card while the provider names it from the draft, then shows the generated title, with the draft still unsent and the task still in Backlog; a named task is not named again, and an emptied draft gives back Untitled task. If the title is renamed while delayed title generation is in flight, the late result is skipped, the renamed title persists, and diagnostics record the skip reason without prompt or title text. A prompt saved through the CLI without submitting is an unsent draft, so the composer shows it when the task is reopened. A send that fails before any turn starts, such as one into a folder that no longer exists, returns its prompt to the composer as the draft, clears the pending marker and leaves the task out of In Progress.
    func test_task_prompt_draft_persists_after_back() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-title-success-wait").path
        try launchApp(defaultParent: fixture.parent.path)
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        _ = try waitFor("message-composer")
        try assert(try query("save-task-prompt-button") == nil, "Drafts should save automatically without a separate Save button.")
        guard let initialTask = try tasksFromBoardList().first,
              let worktree = (initialTask["repositoryWorktrees"] as? [[String: Any]])?.first,
              let taskID = initialTask["id"] as? String else {
            throw LinuxUITestFailure(message: "Task creation should store one pending repository task")
        }
        try assert(worktree["repositoryPath"] as? String == fixture.primary.path, "The selected repository is primary: \(worktree)")
        try assert(worktree["branch"] as? String == "auto", "The selected branch stays auto: \(worktree)")
        try assert(worktree["isPending"] as? Bool == true, "The repository stays pending: \(worktree)")
        try assert(worktree["worktreePath"] as? String == fixture.primary.path, "No worktree is created yet: \(worktree)")
        let prompt = "Please update the README and explain the change."
        try click(waitFor("message-composer"))
        try type(prompt)
        try waitUntil("The draft should persist while it is being typed.") {
            (try? taskRecord(id: taskID)?["savedPrompt"] as? String) == prompt
        }
        try keys("ctrl+a", "BackSpace")
        try waitUntil("Clearing the composer should clear the persisted draft.") {
            (try? taskRecord(id: taskID))?["savedPrompt"] as? String == nil
        }
        try type(prompt)
        try waitUntil("Typing again should autosave the replacement draft.") {
            (try? taskRecord(id: taskID)?["savedPrompt"] as? String) == prompt
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let titleGenerationReady = URL(fileURLWithPath: codexFixtureExecutable! + ".resolve-ready")
        let titleGenerationContinue = URL(fileURLWithPath: codexFixtureExecutable! + ".resolve-continue")
        try waitUntil("The real app-server fixture should confirm that title generation is in flight.") {
            FileManager.default.fileExists(atPath: titleGenerationReady.path)
        }
        let tasks = try tasksFromBoardList()
        try assert(tasks.first?["id"] as? String == taskID, "The board lists the drafted task")
        let response = try taskRecord(id: taskID)
        try assert(response?["savedPrompt"] as? String == prompt, "The draft is stored")
        try assert(response?["status"] as? String == "Backlog", "The drafted task stays in Backlog")
        try assertCLIError(try runCLI(["task", "prompt", taskID, "--text", "Changed", "--status", "Not a status"], expectedStatus: 2),
                           code: "invalid_argument")
        try assertCLIError(try runCLI(["task", "prompt", taskID, "--text", "Changed", "--status", "Done"], expectedStatus: 2),
                           code: "invalid_argument")
        let unchanged = try taskRecord(id: taskID)
        try assert(unchanged?["savedPrompt"] as? String == prompt && unchanged?["status"] as? String == "Backlog",
                   "Rejected prompt changes leave the task unchanged: \(String(describing: unchanged))")

        _ = try runCLI(["task", "rename", taskID, "--title", "Stable draft title"])
        try Data("continue\n".utf8).write(to: titleGenerationContinue)
        try waitUntil("The fixture should finish the delayed title turn.") {
            !FileManager.default.fileExists(atPath: titleGenerationReady.path)
        }
        try waitUntil("A late title response must not overwrite a title that was renamed while generation was pending.") {
            (try? taskRecord(id: taskID)?["title"] as? String) == "Stable draft title"
        }
        try waitUntil("The late result should be logged as skipped after the user renames the task.") {
            (try? diagnosticEvents().contains { $0["taskID"] as? String == taskID && $0["event"] as? String == "task.title_apply.skipped" }) == true
        }
        let titleEvents = try diagnosticEvents().filter { $0["taskID"] as? String == taskID }
        guard let skippedTitle = titleEvents.first(where: { $0["event"] as? String == "task.title_apply.skipped" }) else {
            throw LinuxUITestFailure(message: "Missing the skipped title event")
        }
        try assert(skippedTitle["reason"] as? String == "title_changed", "Skip reason: \(skippedTitle)")
        try assert(skippedTitle["currentTitleState"] as? String == "custom", "Current title state: \(skippedTitle)")
        try assert(skippedTitle["titleSource"] as? String == "codex", "Title source: \(skippedTitle)")
        let serializedTitleEvents = String(decoding: try JSONSerialization.data(withJSONObject: titleEvents), as: UTF8.self)
        try assert(!serializedTitleEvents.contains(prompt), "Title diagnostics must not include conversation text.")
        try assert(!serializedTitleEvents.contains("Stable draft title"), "Title diagnostics must not include a user-renamed title.")
        try openTask(named: "Stable draft title")
        _ = try waitFor("message-composer", timeout: .seconds(5)) { $0.label == prompt }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        // A prompt written through the CLI without submitting is the composer's unsent draft too.
        _ = try runCLI(["task", "prompt", taskID, "--text", "Written by the CLI."])
        try openTask(named: "Stable draft title")
        _ = try waitFor("message-composer") { $0.label == "Written by the CLI." }
        try attach("Prompt written through the CLI is restored to the composer")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        try assert(try taskRecord(id: taskID)?["title"] as? String == "Stable draft title",
                   "Returning with the saved draft should not restart title generation.")
        try attach("Unsent task prompt is saved after returning to backlog")

        // A send that fails before any turn starts returns its prompt to the composer as the draft.
        let goneRoot = fixture.parent.appendingPathComponent("failed-send-root", isDirectory: true)
        try FileManager.default.createDirectory(at: goneRoot, withIntermediateDirectories: true)
        try createTaskFixture(title: "Failed send draft", roots: [goneRoot.path])
        try FileManager.default.removeItem(at: goneRoot)
        let failedTaskID = try self.taskID(named: "Failed send draft")
        let failedPrompt = "Send this to a folder that is gone."
        _ = try runCLI(["conversation", "send", failedTaskID, "--message", failedPrompt], expectedStatus: 1)
        guard let returnedRecord = try taskRecord(id: failedTaskID) else {
            throw LinuxUITestFailure(message: "The failed-send task is missing")
        }
        try assert(returnedRecord["hasUnsentDraft"] as? Bool == true, "A send that never started a turn returns its prompt as the draft.")
        try assert(returnedRecord["savedPrompt"] as? String == failedPrompt, "The returned draft is the failed prompt")
        try assert(returnedRecord["pendingSubmittedPrompt"] as? String == nil, "The pending marker is cleared")
        try assert(returnedRecord["status"] as? String != "In Progress", "The task stays out of In Progress")
        try openTask(named: "Failed send draft")
        _ = try waitFor("message-composer") { $0.label == failedPrompt }
        try attach("Prompt from a send that never started is back in the composer")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Stable draft title")
        _ = try waitFor("message-composer") { $0.label == "Written by the CLI." }
        try attach("First draft after switching conversations")
    }
}

extension LinuxUIFixture {
    static let cases10: [String: LinuxUICase] = [
        "test_standalone_chat_page_sessions_isolate_context": { try $0.test_standalone_chat_page_sessions_isolate_context() },
        "test_standalone_chat_claude_fallback_classifier": { try $0.test_standalone_chat_claude_fallback_classifier() },
        "test_standalone_chat_missed_close_turn_gets_visible_nudge": { try $0.test_standalone_chat_missed_close_turn_gets_visible_nudge() },
        "test_standalone_chat_answer_stays_final_around_close_turn": { try $0.test_standalone_chat_answer_stays_final_around_close_turn() },
        "test_standalone_chat_recalls_loaded_pages": { try $0.test_standalone_chat_recalls_loaded_pages() },
        "test_task_prompt_draft_persists_after_back": { try $0.test_task_prompt_draft_persists_after_back() },
    ]
}
