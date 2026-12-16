import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases18.swift.
extension LinuxUIFixture {
    // case-contract: test_conversation_settled_history_renders_lazily | In a 120-message conversation whose history has been revealed, the messages before the newest turn render lazily: once the reader is back at the latest turn, the oldest messages that scrolled far out of view are no longer kept as views, and they render again, in order, when the reader scrolls back to them. A message scrolled away and back by the same distance lands where it was. A command an earlier turn ran stays inline after the message it followed, with its whole output in fresh CLI/XPC history, and a call the reader expanded is still expanded when its row renders again. A history read that defers tool calls returns a count without the individual calls for both earlier and latest settled turns; expanding the count shows the first calls in order and loading more reveals the rest. The CLI can still request bounded eager history. A message holding an open side chat keeps rendering while the reader scrolls far away, so its bubble and unsent draft are still there when the reader returns. Changing the transcript's width keeps the reader on the message they were reading, with the older messages above still in order.
    func test_conversation_settled_history_renders_lazily() throws {
        let fixtureCopy = codexFixture(named: "codex-fixture-long-history-lazy-success")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureCopy.path), "The UI runner must prepare the lazy long-history fixture before launch.")
        codexFixtureExecutable = fixtureCopy.path
        try launchApp(defaultParent: fixture.primary.path)
        let title = "Lazy long history"
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        try openTask(named: title)
        try sendTranscriptPrompt("Create a long history.")
        try waitUntil(timeout: .seconds(30), "The sent turn should settle before earlier history is seeded.") {
            try query("codex-working-duration") == nil && noTurnIsRunning()
        }
        let taskID = try taskID(named: title)
        // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
        try assert(terminateAppAndWait(), "Playhouse must stop before its stored history is seeded.")
        try seedStoredLongHistory(taskID, midHistoryCommand: true)
        try launchApp(defaultParent: fixture.primary.path)
        let history = try cli(["conversation", "history", taskID])
        try assert((history["messages"] as? [[String: Any]])?.count == 120, "CLI/XPC history stays complete while the transcript renders lazily.")
        let call = try unwrap((history["timelineActivities"] as? [[String: Any]])?.first { $0["id"] as? String == "item_long_history_command_21" },
                              "The earlier turn's command should be a timeline activity in fresh history.")
        try assert(call["afterMessageID"] as? String == "item_long_history_user_21", "The command follows the question of its own turn.")
        try assert((call["output"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").count == 6,
                   "Fresh history keeps the command's whole output.")
        try openTask(named: title)

        let scrollView = "conversation-scroll-view"
        let latest = "assistant-message-item_long_history_assistant_60"
        let oldest = "user-message-item_long_history_user_1"
        let firstAssistant = "assistant-message-item_long_history_assistant_1"
        let intermediate = "user-message-item_long_history_user_21"
        let callRow = "conversation-tool-call-item_long_history_command_21"
        let callOutput = "conversation-tool-call-output-item_long_history_command_21"
        // Each check reads the tree once for the viewport and its elements together: a read of
        // this transcript takes over a second, and the scrolling below checks after every step.
        func frames(_ ids: [String]) throws -> (viewport: AccessibleElement, elements: [String: AccessibleElement])? {
            var found = try queryEach(ids + [scrollView])
            guard let viewport = found.removeValue(forKey: scrollView) else { return nil }
            return (viewport, found)
        }
        func isVisible(_ ids: String...) throws -> Bool {
            guard let (viewport, elements) = try frames(ids) else { return false }
            return ids.allSatisfy { id in elements[id].map { $0.bottom > viewport.top && $0.top < viewport.bottom } ?? false }
        }
        func topInViewport(_ id: String) throws -> Int { try waitFor(id).top - waitFor(scrollView).top }
        // The scroll view stays put until the window is resized, so wheel steps reuse its frame.
        var scrollFrame: AccessibleElement?
        func scrollTarget() throws -> AccessibleElement {
            if let scrollFrame { return scrollFrame }
            let frame = try waitFor(scrollView)
            scrollFrame = frame
            return frame
        }
        // A wheel click scrolls about 50 points: the macOS 1500-point step is 30 clicks.
        func scrollTranscript(clicks: Int, until condition: () throws -> Bool, limit: Int = 40, settle: Duration = .zero) throws {
            for _ in 0..<limit {
                guard try !condition() else { break }
                try scroll(over: try scrollTarget(), clicks: clicks)
                if settle > .zero { _ = try? waitUntil(timeout: settle) { try condition() } }
            }
        }
        /// Coarse steps until `target` is rendered, then into view, then short steps toward the
        /// 160-point band below the viewport's top from whichever side `target` is on.
        func bringNearTop(_ target: String, coarseClicks: Int) throws {
            try scrollTranscript(clicks: coarseClicks, until: { try query(target) != nil }, settle: .milliseconds(200))
            _ = try revealInConversation(target)
            // Where `target` sits from the viewport's top, nil while it isn't rendered.
            func offset() throws -> Int? {
                guard let (viewport, elements) = try frames([target]), let frame = elements[target] else { return nil }
                return frame.top - viewport.top
            }
            func nearTop(_ top: Int?) -> Bool { top.map { $0 < 160 && $0 >= 0 } ?? false }
            var aboveBand = false
            for _ in 0..<20 {
                let top = try offset()
                guard !nearTop(top) else { break }
                // A row carried far past the band stops rendering; it lies on the side it was last seen.
                if let top { aboveBand = top < 0 }
                try scroll(over: try scrollTarget(), clicks: aboveBand ? -2 : 2)
                _ = try? waitUntil(timeout: .milliseconds(200)) { nearTop(try offset()) }
            }
        }
        _ = try waitFor(scrollView, timeout: .seconds(20)) { $0.value == "Showing latest 2 of 120 messages" }
        // A short scroll reveals the first older messages; long upward scrolls then each land on
        // the oldest rendered message and reveal the messages above it.
        try scroll(over: try scrollTarget(), clicks: -4)
        _ = try waitFor(scrollView, timeout: .seconds(10)) { $0.value != "Showing latest 2 of 120 messages" }
        try assert(try revealWholeTranscript(clicks: 40, timeout: .seconds(150)), "Scrolling up should reveal every earlier message; value=\((try? query(scrollView))??.value ?? "nil").")
        try assert(try waitFor(scrollView).value == "Showing latest 120 of 120 messages", "Every message is revealed.")
        try scrollTranscript(clicks: -30, until: { try isVisible(oldest) })
        try waitUntil(timeout: .seconds(5), "The top of the revealed history should show its first messages.") {
            try isVisible(oldest, firstAssistant)
        }

        // Back at the newest turn, the oldest rows are far out of view and no longer exist as views.
        try scrollTranscript(clicks: 30, until: { try isVisible(latest) })
        try waitUntil(timeout: .seconds(5), "The newest answer is in view again.") { try isVisible(latest) }
        try waitUntil(timeout: .seconds(5), "Rows scrolled far out of view should not stay rendered once the reader returns to the latest turn.") {
            try query(oldest) == nil && query(firstAssistant) == nil
        }
        try assert(try waitFor(scrollView).value == "Showing latest 120 of 120 messages", "Lazy rendering must keep every revealed message in the transcript's window.")
        // The discarded rows are rebuilt when the reader returns to them, still in order.
        try scrollTranscript(clicks: -30, until: { try isVisible(oldest) })
        try waitUntil(timeout: .seconds(5), "Scrolling back up should render the oldest messages again.") { try isVisible(oldest, firstAssistant) }
        try assert(try waitFor(oldest).top < waitFor(firstAssistant).top, "Rebuilt rows should keep chronological order.")
        try assert(try waitFor(scrollView).value == "Showing latest 120 of 120 messages", "Returning to discarded rows must not reload or shrink the window.")

        let group = "conversation-tool-group-item_long_history_script_1"
        let firstScript = "conversation-tool-call-item_long_history_script_1"
        let secondScript = "conversation-tool-call-item_long_history_script_2"
        let thirdScript = "conversation-tool-call-item_long_history_script_3"
        try scrollTranscript(clicks: 18, until: { try query(group) != nil }, settle: .milliseconds(200))
        try assert(try shownText(group).contains("3 tool calls"), "The group names all three calls.")
        try assert(try query(firstScript) == nil, "The collapsed group has no individual calls.")
        try assert(try scrollFullyIntoView(group, in: scrollView), "The collapsed group is reachable.")
        try click(waitFor(group))
        let firstRow = try waitFor(firstScript)
        let secondRow = try waitFor(secondScript)
        try assert(firstRow.top < secondRow.top, "The first page shows the calls in order.")
        try assert(try query(thirdScript) == nil, "The third call waits for the next page.")
        let more = "conversation-tool-calls-more-item_long_history_script_1"
        try assert(try scrollFullyIntoView(more, in: scrollView), "The next page button is reachable.")
        try click(waitFor(more))
        _ = try waitFor(thirdScript)
        try scrollTranscript(clicks: 30, until: { try query(group) == nil })
        try assert(try query(group) == nil, "The expanded group scrolls out of the rendered window.")
        try scrollTranscript(clicks: -18, until: { try query(thirdScript) != nil }, settle: .milliseconds(200))
        _ = try waitFor(thirdScript)

        // The earlier turn's command renders inline after its question; expanding it shows every line.
        try bringNearTop(intermediate, coarseClicks: 18)
        try assert(try isVisible(intermediate), "A mid-history message should be reachable once every batch is revealed.")
        try waitUntil(timeout: .seconds(5), "The earlier turn's command should render inline after its question.") { try isVisible(callRow) }
        try assert(try waitFor(intermediate).top < waitFor(callRow).top, "The command should follow the message it came after.")
        try assert(try scrollFullyIntoView(callRow, in: scrollView), "The command row should scroll into view.")
        try assert(try query(callOutput) == nil, "A collapsed shell call shows only its one-line command preview.")
        try click(waitFor("conversation-tool-call-toggle-item_long_history_command_21", timeout: .seconds(5)))
        let expandedOutput = try waitFor(callOutput, timeout: .seconds(5)) { $0.height > 60 }
        try bringNearTop(intermediate, coarseClicks: -6)

        // A row that leaves the viewport's surroundings becomes a box of its measured height, so
        // scrolling away and back by the same distance lands it exactly where it was, and the
        // call the reader expanded is still expanded when its row is rebuilt. X wheel clicks are
        // always delivered, unlike macOS's synthesized wheel events, so equal click counts are
        // the same distance and no scroller calibration is needed.
        func settledTop() throws -> Int { try waitForStableFrame(intermediate, timeout: .seconds(1)).top - waitFor(scrollView).top }
        let intermediateTop = try settledTop()
        for _ in 0..<2 { try scroll(over: try scrollTarget(), clicks: 30) }
        try waitUntil(timeout: .seconds(5), "Rows scrolled far away should no longer be rendered.") {
            try query(intermediate) == nil && query(callRow) == nil
        }
        for _ in 0..<2 { try scroll(over: try scrollTarget(), clicks: -30) }
        try waitUntil(timeout: .seconds(5), "Scrolling back should render the message again.") { try isVisible(intermediate) }
        let returnedTop = try settledTop()
        try assert(abs(returnedTop - intermediateTop) <= 20,
                   "Unrendered messages must keep their real heights, so a round trip lands the message where it was (\(intermediateTop) → \(returnedTop)).")
        try waitUntil(timeout: .seconds(5), "A call the reader expanded should still be expanded when its row is rebuilt.") {
            guard let output = try query(callOutput) else { return false }
            return abs(output.height - expandedOutput.height) <= 2
        }
        try attach("rebuilt-rows-land-where-they-were-with-the-call-still-expanded")

        // A message holding an open side chat keeps rendering however far the reader scrolls, so
        // its bubble, which is anchored in the message's text, keeps its unsent draft.
        let userText = try unwrap(try queryInside(intermediate, role: "label").first, "the mid-history question's text")
        try click(userText)
        try keys("ctrl+a")
        try waitForSideChatBubble(at: userText, isUserText: true)
        try click(waitFor("side-chat-input", timeout: .seconds(5)))
        try type("Keep this side chat draft.")
        // Scroll from below the bubble, so the wheel reaches the transcript rather than the bubble.
        func wheelBelowBubble(_ clicks: Int) throws {
            let viewport = try waitFor(scrollView)
            try command("/usr/bin/xdotool", ["mousemove", "--sync", String(viewport.midX), String(viewport.top + viewport.height * 92 / 100)])
            try command("/usr/bin/xdotool", ["click", "--repeat", String(abs(clicks)), "--delay", "30", clicks > 0 ? "5" : "4"])
        }
        for _ in 0..<2 { try wheelBelowBubble(30) }
        try waitUntil(timeout: .seconds(5), "The rows around the selected message should still turn into boxes once far away.") {
            try query("user-message-item_long_history_user_22") == nil
        }
        try assert(try query(intermediate) != nil, "The message holding the side chat should keep rendering while far away.")
        try assert(try query("side-chat-bubble") != nil, "The side chat bubble should stay open while its message is scrolled away.")
        for _ in 0..<2 { try wheelBelowBubble(-30) }
        try waitUntil(timeout: .seconds(5), "Back at the message, its side chat should still be open.") {
            try isVisible(intermediate) && query("side-chat-bubble") != nil
        }
        let draft = try waitFor("side-chat-input")
        try assert((draft.text ?? draft.value) == "Keep this side chat draft.", "The side chat keeps its unsent draft: \(draft.text ?? "nil")")
        try attach("side-chat-stays-open-on-a-message-scrolled-far-away-and-back")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))

        // A width change keeps the reader on the message they were reading, and the older
        // messages above, whose heights were taken at the old width, still render in order. The
        // rows are only as wide as the transcript's column, capped at 820 points, so first narrow
        // the window to its minimum width, where the shown sidebar leaves the column under the
        // cap and hiding the sidebar widens it.
        func columnWidth(_ scrollWidth: Int) -> Int { min(scrollWidth, 820) }
        try narrowMainWindowToMinimumWidth()
        scrollFrame = nil
        try waitUntil(timeout: .seconds(5), "Narrowing the window should bring the transcript's column under its cap.") {
            columnWidth(try waitFor(scrollView).width) < 790
        }
        _ = try waitForStableFrame(scrollView)
        let deepMessage = "user-message-item_long_history_user_50"
        try bringNearTop(deepMessage, coarseClicks: 18)
        try assert(try isVisible(deepMessage), "A message deep in the history should be reachable.")
        let widthBeforeResize = try waitFor(scrollView).width
        let readingTop = try topInViewport(deepMessage)
        try click(waitFor("hide-task-sidebar-button", timeout: .seconds(5)))
        scrollFrame = nil
        try waitUntil(timeout: .seconds(5), "Hiding the task sidebar should change the width of the transcript's column.") {
            abs(columnWidth(try waitFor(scrollView).width) - columnWidth(widthBeforeResize)) > 20
        }
        // The sidebar animates away, so judge the position once the width has settled.
        Thread.sleep(forTimeInterval: 0.8)
        _ = try waitForStableFrame(deepMessage)
        try assert(try isVisible(deepMessage) && abs(topInViewport(deepMessage) - readingTop) <= 100,
                   "A resize should keep the message being read in place; it moved from \(readingTop) to \((try? topInViewport(deepMessage)) ?? -1).")
        try attach("a-resize-keeps-the-message-being-read-in-place")
        try scrollTranscript(clicks: -30, until: { try isVisible(oldest) })
        try waitUntil(timeout: .seconds(5), "The oldest messages should render after a resize.") { try isVisible(oldest, firstAssistant) }
        try assert(try waitFor(oldest).top < waitFor(firstAssistant).top, "Messages measured at the old width should keep chronological order after a resize.")
        try click(waitFor("show-task-sidebar-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(5), "Showing the task sidebar again should restore the transcript's width.") {
            abs(try waitFor(scrollView).width - widthBeforeResize) <= 2
        }
    }

    // case-contract: test_sent_prompt_stays_out_of_composer_past_history_page | A sent prompt followed by 120 stored messages, so that it lies outside the newest history page, never returns to the composer when the task is reopened: the composer is empty, the task keeps hasUnsentDraft false and its last sent prompt as the saved prompt, and the CLI newest page of 80 messages leaves out the earlier messages. Only the saved draft flag decides draft restoration, so the same task restores a real unsent draft after it is typed.
    func test_sent_prompt_stays_out_of_composer_past_history_page() throws {
        let fixtureCopy = codexFixture(named: "codex-fixture-long-history-with-prompt-success")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureCopy.path), "The UI runner must prepare the long-history fixture before launch.")
        codexFixtureExecutable = fixtureCopy.path
        let title = "Sent prompt past history page"
        try launchApp(defaultParent: fixture.primary.path)
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        try openTask(named: title)
        try sendTranscriptPrompt("Create a long history.")
        let taskID = try taskID(named: title)
        // A status that is not In Progress also holds before the turn starts, so wait for the
        // turn's answer to be stored too.
        try waitUntil(timeout: .seconds(20), "The sent turn should settle before the conversation is reopened.") {
            guard let record = try taskRecord(named: title) else { return false }
            let messages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
            guard record["status"] as? String != "In Progress", (record["pendingSubmittedPrompt"] as? String) == nil,
                  messages.contains(where: { $0["role"] as? String == "assistant" }) else { return false }
            return try noTurnIsRunning()
        }
        // The 120 messages that follow the sent prompt are seeded into Playhouse's own store,
        // which holds the transcript; the provider holds none of it.
        try assert(terminateAppAndWait(), "Playhouse must stop before its stored history is seeded.")
        try seedStoredLongHistory(taskID, sentPrompt: true)
        try launchApp(defaultParent: fixture.primary.path)

        try openTask(named: title)
        _ = try waitFor("conversation-scroll-view", timeout: .seconds(20)) { $0.value == "Showing latest 2 of 121 messages" }
        // The composer restores drafts asynchronously after the history loads, so keep checking
        // that it stays empty for a moment rather than trusting the first frame.
        func composerDraft() -> String {
            guard let composer = (try? query("message-composer")) ?? nil else { return "" }
            let text = composer.text ?? ""
            return text == composer.placeholder ? "" : text
        }
        try assert(staysFalse(for: 2) { !composerDraft().isEmpty }, "A sent prompt must not return to the composer as an unsent draft: \(composerDraft())")
        try attach("sent-prompt-stays-out-of-composer")
        let sentRecord = try unwrap(try taskRecord(id: taskID))
        try assert(sentRecord["hasUnsentDraft"] as? Bool == false, "The task must not be marked as holding an unsent draft.")
        try assert(sentRecord["savedPrompt"] as? String == "Create a long history.", "The last sent prompt stays the saved prompt: \(sentRecord["savedPrompt"] ?? "nil")")
        let newestPage = try cli(["conversation", "history", taskID, "--limit", "80"])
        let pageTexts = (newestPage["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(pageTexts.count == 80 && !pageTexts.contains("Create a long history."), "The newest page of 80 leaves out the earlier messages.")

        // A real draft typed on the same long conversation still survives reopening.
        try click(waitFor("message-composer"))
        try type("Keep this draft.")
        try waitUntil(timeout: .seconds(10), "The typed draft should be saved as an unsent draft.") {
            try taskRecord(id: taskID)?["hasUnsentDraft"] as? Bool == true
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: title)
        try waitUntil(timeout: .seconds(10), "Reopening should restore the real unsent draft: \(composerDraft())") {
            composerDraft() == "Keep this draft."
        }
        try attach("real-unsent-draft-restored")
        try click(waitFor("back-to-board-button"))
    }

    // case-contract: test_conversation_history_pages_claude_transcript_from_store | Claude turns are stored row by row in the SQLite conversation store: a user image is kept out of the message text payload, and recording a later turn writes only that turn's own rows without rewriting earlier turns. CLI/XPC history stays complete by default; with --limit it reads only the stored turns covering the newest messages and returns those messages plus the count of earlier ones, and --before pages backward to the first message, with pages that join into the complete ordered history, carry its activities, and fill in the image only on the page that holds its message; this still holds after another turn completes. A non-positive or non-numeric limit fails with invalid_argument, an unknown --before message fails with not_found, and an empty conversation returns an empty page. Reopening the conversation in the visible UI reads only the newest page and pins the latest turn, scrolling straight down from that pin keeps the latest question near the top and the latest answer below it with no blank overscroll, and scrolling up then reads the older page from the store ahead of the reader, while loaded messages still remain above the rendered ones, until the first turn and its image are shown, and a turn sent afterwards from the composer keeps the earlier pages loaded without reading them again. A Claude conversation that never chose a model resolves it from its stored turns, in CLI/XPC reads and in the reopened composer’s picker: the newest assistant message that names a model, not an older turn’s model or the provider-wide remembered selection.
    func test_conversation_history_pages_claude_transcript_from_store() throws {
        try installClaudeFixtureExecutable(named: "claude-fixture-long-history")
        try launchApp(defaultParent: fixture.parent.path)
        let created = try cli(["task", "create", "--title", "Claude paged history", "--prompt", "Fixture task description.",
                               "--root", fixture.primary.path, "--provider", "claude"])
        let taskID = try unwrap(created["id"] as? String, "task ID")
        let empty = try cli(["conversation", "history", taskID, "--limit", "10"])
        try assert((empty["messages"] as? [Any])?.count == 0, "An empty conversation is an empty page.")
        try assert(empty["earlierMessageCount"] as? Int == 0, "An empty page has no earlier messages.")

        let image = dataDirectory.appendingPathComponent("first-turn.png")
        try command("/usr/bin/python3", ["-c", "import sys\nfrom PIL import Image\nImage.new('RGBA', (48, 48), (26, 153, 179, 255)).save(sys.argv[1])", image.path])
        try cli(["conversation", "send", taskID, "--message", "Long history turn 1.", "--image", image.path])
        let key = taskID.uppercased()
        let storedTurnsBefore = Set(try storedConversationRows("SELECT id FROM conversation_turns WHERE task_id = '\(key)'").map { $0[0] ?? "" })
        try assert(!storedTurnsBefore.isEmpty, "The first Claude turn is stored as rows.")
        let imageRows = try storedConversationRows("SELECT payload, image_data_urls FROM conversation_messages WHERE task_id = '\(key)' AND image_data_urls IS NOT NULL")
        try assert(imageRows.count == 1, "The user image is stored once, in its own column.")
        let imagePayload = try unwrap(try JSONSerialization.jsonObject(with: Data(try unwrap(imageRows.first?[0]).utf8)) as? [String: Any])
        try assert((imagePayload["imageDataURLs"] as? [Any])?.count == 0, "Image data stays out of the message text payload.")
        let storedImages = try unwrap(try JSONSerialization.jsonObject(with: Data(try unwrap(imageRows.first?[1]).utf8)) as? [String])
        try assert(storedImages.first?.hasPrefix("data:image/png;base64,") == true, "The image column holds the image data URL.")
        // Every later row write is logged, so the next turn proves it left earlier turns alone.
        try storedConversationExecute("""
            CREATE TABLE test_row_writes (kind TEXT NOT NULL, turn_id TEXT NOT NULL);
            CREATE TRIGGER test_message_insert AFTER INSERT ON conversation_messages BEGIN INSERT INTO test_row_writes VALUES ('message', NEW.turn_id); END;
            CREATE TRIGGER test_message_update AFTER UPDATE ON conversation_messages BEGIN INSERT INTO test_row_writes VALUES ('message', NEW.turn_id); END;
            CREATE TRIGGER test_message_delete AFTER DELETE ON conversation_messages BEGIN INSERT INTO test_row_writes VALUES ('message', OLD.turn_id); END;
            CREATE TRIGGER test_activity_write AFTER UPDATE ON conversation_activities BEGIN INSERT INTO test_row_writes VALUES ('activity', NEW.turn_id); END;
            CREATE TRIGGER test_turn_write AFTER UPDATE ON conversation_turns BEGIN INSERT INTO test_row_writes VALUES ('turn', NEW.id); END;
            """)
        try cli(["conversation", "send", taskID, "--message", "Long history turn 2."])
        let writes = try storedConversationRows("SELECT kind, turn_id FROM test_row_writes")
        try storedConversationExecute("""
            DROP TRIGGER test_message_insert; DROP TRIGGER test_message_update; DROP TRIGGER test_message_delete;
            DROP TRIGGER test_activity_write; DROP TRIGGER test_turn_write; DROP TABLE test_row_writes;
            """)
        try assert(writes.filter { $0[0] == "message" }.count >= 31, "The second turn records its own messages.")
        try assert(writes.filter { storedTurnsBefore.contains($0[1] ?? "") }.isEmpty, "Recording a later turn must not rewrite any row of an earlier turn.")
        try cli(["conversation", "send", taskID, "--message", "Long history turn 3."])
        try cli(["conversation", "send", taskID, "--message", "Say hello."])

        // Playhouse's outcome nudges follow the last turn; read the history once they settle.
        var settledCount = -1
        try waitUntil(timeout: .seconds(60), "The conversation's turns and outcome nudges should settle.") {
            let count = (try cli(["conversation", "history", taskID])["messages"] as? [Any])?.count ?? 0
            defer { settledCount = count }
            guard count == settledCount, try noTurnIsRunning() else { return false }
            return try staysTrue(for: 3) { ((try cli(["conversation", "history", taskID])["messages"] as? [Any])?.count ?? 0) == count }
        }
        let full = try cli(["conversation", "history", taskID])
        try assert(full["earlierMessageCount"] == nil, "Default history is complete, not a page.")
        let allMessages = try unwrap(full["messages"] as? [[String: Any]])
        // The status nudges Playhouse sent are messages too, so the window counts include them.
        let messages = ordinaryMessages(allMessages)
        try assert(messages.count == 95, "The ordinary messages: \(messages.count)")
        let total = allMessages.count
        // macOS counts 99: a nudge after each of the four turns. A nudge is sent only when the
        // next message has not already arrived, so how many there are depends on how fast the
        // next send follows; every message beyond the 95 ordinary ones belongs to a nudge.
        let nudges = allMessages.filter { (($0["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:") }.count
        try assert((1...4).contains(nudges) && total == messages.count + nudges, "Every message: \(total); \(allMessages.map { "\($0["role"] ?? "")/\($0["phase"] ?? "-"): \(String((($0["text"] as? String) ?? "").prefix(40)))" })")
        let latestStart = try unwrap(allMessages.lastIndex {
            ($0["role"] as? String) == "user" && !(($0["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:")
        })
        let latestWindow = total - latestStart
        try assert(messages.first?["text"] as? String == "Long history turn 1.", "The first message.")
        try assert(messages.last?["text"] as? String == "OK.", "The last message.")
        try assert((messages.first?["imageDataURLs"] as? [Any])?.count == 1, "Complete history includes the stored image.")
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
        func historyReads() throws -> [[String: Any]] {
            try diagnosticEvents().filter { $0["event"] as? String == "conversation.history.read" && $0["taskID"] as? String == key }
        }
        func readPages(matching full: [String: Any]) throws -> [[String: Any]] {
            let readsBefore = try historyReads().count
            var pages = [try cli(["conversation", "history", taskID, "--limit", "40"])]
            while (pages[0]["earlierMessageCount"] as? Int ?? 0) > 0 {
                let before = try unwrap(((pages[0]["messages"] as? [[String: Any]])?.first)?["id"] as? String)
                pages.insert(try cli(["conversation", "history", taskID, "--limit", "40", "--before", before]), at: 0)
            }
            let joined = pages.flatMap { $0["messages"] as? [[String: Any]] ?? [] }
            try assert(try json(joined) == json(try unwrap(full["messages"] as? [[String: Any]])), "Pages join into the complete ordered history, images included.")
            for page in pages {
                try assert(try json(page["activities"] as? [Any] ?? []) == json(full["activities"] as? [Any] ?? []), "Every page carries the conversation's activities.")
                try assert(try json(page["providerBoundaries"] as? [Any] ?? []) == json(full["providerBoundaries"] as? [Any] ?? []), "Every page carries the provider boundaries.")
            }
            try assert(pages.dropFirst().allSatisfy { page in
                (page["messages"] as? [[String: Any]] ?? []).allSatisfy { ($0["imageDataURLs"] as? [Any])?.isEmpty ?? true }
            }, "Only the page holding the image message carries image data.")
            let reads = try historyReads().dropFirst(readsBefore)
            try assert(Set(reads.compactMap { $0["source"] as? String }) == ["stored-page"],
                       "A Claude page is read from the stored turns it covers, not by composing the whole history.")
            try assert(reads.compactMap { $0["hydratedImageMessageCount"] as? String } == Array(repeating: "0", count: pages.count - 1) + ["1"],
                       "Only the oldest page hydrates the image.")
            return pages
        }
        let pages = try readPages(matching: full)
        // [16, 40, 40] and [0, 16, 56] for macOS's 96 messages.
        try assert(pages.map { ($0["messages"] as? [Any])?.count ?? -1 } == [total - 80, 40, 40], "The page sizes: \(total).")
        try assert(pages.map { $0["earlierMessageCount"] as? Int ?? -1 } == [0, total - 80, total - 40], "The earlier counts: \(total).")
        for limit in ["0", "-3", "many"] {
            try assertCLIError(try runCLI(["conversation", "history", taskID, "--limit", limit], expectedStatus: 2), code: "invalid_argument")
        }
        try assertCLIError(try runCLI(["conversation", "history", taskID, "--limit", "5", "--before", "no-such-message"], expectedStatus: 3), code: "not_found")

        let firstUserID = try unwrap(messages.first?["id"] as? String)
        let latestUserID = try unwrap(messages[messages.count - 2]["id"] as? String)
        let readsBeforeOpen = try historyReads().count
        try openTask(named: "Claude paged history")
        let scrollView = "conversation-scroll-view"
        let latestQuestion = "user-message-\(latestUserID)"
        let oldest = "user-message-\(firstUserID)"
        _ = try waitFor(scrollView, timeout: .seconds(20)) { $0.value == "Showing latest \(latestWindow) of \(total) messages" }
        func isVisible(_ id: String) throws -> Bool {
            guard let viewport = try query(scrollView), let element = try query(id) else { return false }
            return element.bottom > viewport.top && element.top < viewport.bottom
        }
        try waitUntil(timeout: .seconds(5), "The latest question is visible on open.") { try isVisible(latestQuestion) }
        try assert(try query(oldest) == nil, "The first turn is not loaded with the newest page.")
        let openReads = try historyReads().dropFirst(readsBeforeOpen)
        try assert(openReads.contains {
            $0["messageLimit"] as? String == "80" && $0["returnedMessageCount"] as? String == "80"
                && $0["earlierMessageCount"] as? String == "\(total - 80)" && $0["source"] as? String == "stored-page"
        }, "Opening reads only the newest 80 messages from the stored turns.")
        try assert(!openReads.contains { $0["returnedMessageCount"] as? String == "\(total)" }, "Opening never reads the whole conversation.")
        try attach("paged-claude-history-opens-on-the-latest-turn")
        // Scrolling straight down from the pinned turn must find its end, not blank space below it.
        try assertTranscriptEndsWithoutOverscroll(questionID: latestQuestion, lastRowID: try transcriptRowID(for: try unwrap(allMessages.last)), turnFitsViewport: false)
        try attach("paged-claude-history-scrolled-to-the-bottom")
        func scrollUp(until condition: () throws -> Bool) throws {
            for _ in 0..<40 {
                guard try !condition() else { break }
                // About 400 points, as the macOS step.
                try scroll(over: try waitFor(scrollView), clicks: -8)
                _ = try? waitUntil(timeout: .seconds(1)) { try condition() }
            }
        }
        /// Once every message is loaded there is no page left to reveal on the way, so one long
        /// scroll reaches the first turn.
        func scrollTowardFirstTurn() throws { try scroll(over: try waitFor(scrollView), clicks: -150) }
        func olderPageWasRead(after readCount: Int) -> Bool {
            ((try? historyReads()) ?? []).dropFirst(readCount).contains {
                $0["beforeMessageProvided"] as? String == "true" && $0["returnedMessageCount"] as? String == "\(total - 80)"
                    && $0["earlierMessageCount"] as? String == "0" && $0["deferredImageMessageCount"] as? String == "1"
            }
        }
        let readsBeforeOlderPage = try historyReads().count
        try scroll(over: try waitFor(scrollView), clicks: -4)
        try waitUntil(timeout: .seconds(10), "Scrolling up reveals older messages already loaded.") { renderedMessageCount() > latestWindow }
        try assert(!olderPageWasRead(after: readsBeforeOlderPage), "The older page is not read while most of the loaded page is still unrevealed above the reader.")
        // The older page is read while loaded messages remain above the rendered window, so the
        // reader does not arrive at the oldest loaded message and wait there for it.
        try scrollUp { olderPageWasRead(after: readsBeforeOlderPage) }
        try assert(olderPageWasRead(after: readsBeforeOlderPage), "Scrolling toward the oldest loaded message reads the older page from the store, leaving its image to load when shown.")
        try assert(renderedMessageCount() < 80, "The older page is read before the reader runs out of loaded messages; rendered=\(renderedMessageCount()).")
        try attach("older-claude-page-read-from-the-store")
        try scrollUp { renderedMessageCount() > 80 }
        try assert(renderedMessageCount() > 80, "Scrolling on reveals the messages of the older page.")
        try revealWholeTranscript(clicks: 40, timeout: .seconds(150))
        try assert(try waitFor(scrollView).value == "Showing latest \(total) of \(total) messages", "Every message is revealed.")
        try scrollTowardFirstTurn()
        try scrollUp { try isVisible(oldest) }
        try waitUntil(timeout: .seconds(5), "Scrolling to the top shows the first turn.") { try isVisible(oldest) }
        let firstImage = "chat-image-\(firstUserID)-0"
        _ = try waitFor(firstImage, timeout: .seconds(5))
        // The image renders above its message's text, so scroll until it is in view too.
        try scrollUp { try isVisible(firstImage) }
        try waitUntil(timeout: .seconds(5), "The first turn's image is shown in the transcript.") { try isVisible(firstImage) }
        let firstAnswer = "assistant-message-\(try unwrap(messages[1]["id"] as? String))"
        try waitUntil(timeout: .seconds(5), "The first answer is in view.") { try isVisible(firstAnswer) }
        try assert(try waitFor(oldest).top < waitFor(firstAnswer).top, "Older pages keep chronological order.")
        try attach("first-claude-turn-and-its-image-loaded-from-the-store")

        // A turn sent from the composer keeps the earlier pages already loaded.
        let readsBeforeSend = try historyReads().count
        try sendTranscriptPrompt("Say hello again.")
        func historyMessageCount() -> Int {
            ((try? cli(["conversation", "history", taskID]))?["messages"] as? [[String: Any]])?.count ?? 0
        }
        try waitUntil(timeout: .seconds(60), "The new turn and its status nudges should finish.") { try historyMessageCount() > total && noTurnIsRunning() }
        let grownTotal = historyMessageCount()
        _ = try waitFor(scrollView, timeout: .seconds(30)) { $0.value == "Showing latest \(grownTotal) of \(grownTotal) messages" }
        // Rows far above the viewport are not realized, so scroll back up to confirm the first
        // turn and its image are still loaded.
        try scrollTowardFirstTurn()
        try scrollUp { try isVisible(firstImage) }
        try waitUntil(timeout: .seconds(5), "The first turn and its image stay loaded after the turn completes.") {
            try isVisible(oldest) && isVisible(firstImage)
        }
        let sendReads = try historyReads().dropFirst(readsBeforeSend)
        try assert(!sendReads.contains { $0["beforeMessageProvided"] as? String == "true" }, "Earlier pages are not read again.")
        try assert(sendReads.contains {
            $0["messageLimit"] as? String == "80" && $0["returnedMessageCount"] as? String == "80" && (Int($0["earlierMessageCount"] as? String ?? "") ?? 0) >= 17
        }, "The completed turn brings back only the newest page.")
        let grown = try cli(["conversation", "history", taskID])
        let grownOrdinary = ordinaryMessages(try unwrap(grown["messages"] as? [[String: Any]]))
        try assert(grownOrdinary.count == 97, "The grown ordinary messages: \(grownOrdinary.count)")
        try assert(try json(Array(grownOrdinary[..<95])) == json(messages), "A later turn does not change earlier messages.")
        try assert(try readPages(matching: grown).map { $0["earlierMessageCount"] as? Int ?? -1 } == [0, grownTotal - 80, grownTotal - 40],
                   "The grown history pages backward the same way.")

        // A conversation that never chose a model resolves it from its stored turns: the newest
        // assistant message that names one, read without loading the whole conversation.
        try click(waitForStableFrame("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        let modelTask = try cli(["task", "create", "--title", "Claude history model", "--prompt", "Fixture task description.",
                                 "--root", fixture.primary.path, "--provider", "claude"])
        let modelTaskID = try unwrap(modelTask["id"] as? String)
        for _ in 0..<3 { try cli(["conversation", "send", modelTaskID, "--message", "Say hello."]) }
        let modelKey = modelTaskID.uppercased()
        let modelTurnIDs = try storedConversationRows("SELECT id FROM conversation_turns WHERE task_id = '\(modelKey)' ORDER BY seq").compactMap { $0[0] }
        try assert(modelTurnIDs.count >= 3, "Three stored turns.")
        // The oldest turn ran on one model, the later ones on another, and the newest turn
        // predates recording a model at all.
        try storedConversationExecute("""
            UPDATE conversation_messages SET payload = json_set(payload, '$.modelID', 'claude-history-newer')
                WHERE task_id = '\(modelKey)' AND json_extract(payload, '$.role') = 'assistant';
            UPDATE conversation_messages SET payload = json_set(payload, '$.modelID', 'claude-history-older')
                WHERE task_id = '\(modelKey)' AND turn_id = '\(try unwrap(modelTurnIDs.first))' AND json_extract(payload, '$.role') = 'assistant';
            UPDATE conversation_messages SET payload = json_remove(payload, '$.modelID')
                WHERE task_id = '\(modelKey)' AND turn_id = '\(try unwrap(modelTurnIDs.last))';
            """)
        // The provider-wide remembered selection moves elsewhere; the conversation keeps its own.
        try cli(["conversation", "model", taskID, "set", "claude-preference-choice"])
        for _ in 0..<2 {
            try assert(try cli(["conversation", "model", modelTaskID])["modelID"] as? String == "claude-history-newer",
                       "The model comes from the newest stored assistant message that names one, not the oldest turn or the remembered selection.")
        }
        try openTask(named: "Claude history model")
        _ = try waitFor("model-picker-menu", timeout: .seconds(10)) { "\($0.label) \($0.value ?? "")".contains("claude-history-newer") }
        try attach("model-resolved-from-stored-turns", elementID: "model-picker-menu")
    }
    // case-contract: test_conversation_history_pages_compacted_claude_transcript | A Claude conversation whose older turn compacted its context twice mid-turn stores every message, tool call and compaction with its own place in the conversation as it is written, and is read page by page from the stored turns each page covers, never by composing the whole conversation: CLI/XPC pages read with --limit and --before join into the complete ordered history with the timeline order the complete read gives every message, and every page carries both compaction rows placed between the messages they came between, the newest page included although it holds neither. A conversation stored before rows had a place, its compaction rows recorded without the message they follow, is numbered once on its next read in the order its history showed, each compaction placed by when it finished, and then pages from the stored turns without being numbered again; a timeline position a stored row's own payload carries no longer moves it. A bridge daemon also numbers every such conversation in the background shortly after its first history read of the store, without that conversation being read, so reopening it in the visible UI reads its newest page by the stored order and numbers nothing again. Reopening such a conversation in the visible UI numbers it and reads only the newest page from the stored turns, which leaves out the compacting turn and its rows, and scrolling up reads the older page from the stored turns and reveals each compaction row after the prompt or the summary before it and before the summary Claude Code continued from.
    func test_conversation_history_pages_compacted_claude_transcript() throws {
        try installClaudeFixtureExecutable(named: "claude-fixture-compacted-history")
        try launchApp(defaultParent: fixture.parent.path)
        let created = try cli(["task", "create", "--title", "Compacted paged history", "--prompt", "Fixture task description.",
                               "--root", fixture.primary.path, "--provider", "claude"])
        let taskID = try unwrap(created["id"] as? String, "task ID")
        for message in ["Long history turn 1.", "compact twice mid turn", "Long history turn 2.", "Long history turn 3.", "Long history turn 4.", "Say hello."] {
            try cli(["conversation", "send", taskID, "--message", message])
        }
        let key = taskID.uppercased()
        let unplacedOnWrite = try ["conversation_messages", "conversation_activities"].reduce(0) { total, table in
            total + ((try storedConversationRows("SELECT COUNT(*) FROM \(table) WHERE task_id = '\(key)' AND seq IS NULL").first?.first ?? nil).flatMap { Int($0) } ?? -1)
        }
        try assert(unplacedOnWrite == 0, "Each row takes its place as it is written, before any history read.")
        // Playhouse's outcome nudges follow the last turn; read the history once they settle.
        var settledCount = -1
        try waitUntil(timeout: .seconds(60), "The conversation's turns and outcome nudges should settle.") {
            let count = (try cli(["conversation", "history", taskID])["messages"] as? [Any])?.count ?? 0
            defer { settledCount = count }
            guard count == settledCount, try noTurnIsRunning() else { return false }
            return try staysTrue(for: 3) { ((try cli(["conversation", "history", taskID])["messages"] as? [Any])?.count ?? 0) == count }
        }
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
        func compactions(_ history: [String: Any]) -> [[String: Any]] {
            (history["activities"] as? [[String: Any]] ?? []).filter { $0["isContextCompaction"] as? Bool == true }
        }
        func historyReads() throws -> [[String: Any]] {
            try diagnosticEvents().filter { $0["event"] as? String == "conversation.history.read" && $0["taskID"] as? String == key }
        }
        func readPages(matching full: [String: Any], source: String) throws -> [[String: Any]] {
            let readsBefore = try historyReads().count
            var pages = [try cli(["conversation", "history", taskID, "--limit", "40"])]
            while (pages[0]["earlierMessageCount"] as? Int ?? 0) > 0 {
                let before = try unwrap(((pages[0]["messages"] as? [[String: Any]])?.first)?["id"] as? String)
                pages.insert(try cli(["conversation", "history", taskID, "--limit", "40", "--before", before]), at: 0)
            }
            let joined = pages.flatMap { $0["messages"] as? [[String: Any]] ?? [] }
            try assert(try json(joined) == json(try unwrap(full["messages"] as? [[String: Any]])),
                       "Pages join into the complete ordered history, timeline order included.")
            for page in pages {
                try assert(try json(page["activities"] as? [Any] ?? []) == json(full["activities"] as? [Any] ?? []),
                           "Every page carries the conversation's activities and its compactions.")
            }
            let sources = Set(try historyReads().dropFirst(readsBefore).compactMap { $0["source"] as? String })
            try assert(sources == [source], "Pages are read as \(source): \(sources)")
            return pages
        }
        let full = try cli(["conversation", "history", taskID])
        let rows = compactions(full)
        try assert(rows.compactMap { ($0["compaction"] as? [String: Any])?["preTokens"] as? Int } == [170000, 168000], "Both mid-turn compactions are rows.")
        let total = (full["messages"] as? [Any])?.count ?? 0
        let promptIndex = try unwrap((full["messages"] as? [[String: Any]] ?? []).firstIndex { $0["text"] as? String == "compact twice mid turn" })
        try assert(promptIndex < total - 80, "The compacting turn lies before the newest 80 messages a reader opens on: \(promptIndex) of \(total).")
        let pages = try readPages(matching: full, source: "stored-page")
        try assert(pages.count >= 3, "The conversation spans at least three pages: \(pages.count)")
        try assert(!(pages.last?["messages"] as? [[String: Any]] ?? []).contains { $0["text"] as? String == "compact twice mid turn" },
                   "The compacting turn lies before the newest page.")
        try assert(try json(compactions(try unwrap(pages.last))) == json(rows), "The newest page places the compactions of turns it does not hold.")
        func orderEvents() throws -> [[String: Any]] {
            try diagnosticEvents().filter { $0["event"] as? String == "conversation.order.assigned" && $0["taskID"] as? String == key }
        }
        func unplacedRows() throws -> Int {
            try ["conversation_messages", "conversation_activities"].reduce(0) { total, table in
                let count = try storedConversationRows("SELECT COUNT(*) FROM \(table) WHERE task_id = '\(key)' AND seq IS NULL").first?.first ?? nil
                return total + (count.flatMap { Int($0) } ?? -1)
            }
        }
        func timeline(_ history: [String: Any]) -> [String] {
            let messages = (history["messages"] as? [[String: Any]] ?? []).map { ($0["timelineOrder"] as? Int ?? -1, $0["id"] as? String ?? "") }
            let rows = compactions(history).map { ($0["timelineOrder"] as? Int ?? -1, $0["id"] as? String ?? "") }
            return (messages + rows).sorted { $0.0 < $1.0 }.map(\.1)
        }
        // Every message and activity took its place as it was written, so nothing is numbered on read.
        try assert(try unplacedRows() == 0, "Live rows are stored with their place in the conversation.")
        try assert(try orderEvents().isEmpty, "A conversation recorded with its places is never numbered again.")

        // A conversation stored before rows had a place, its compactions recorded without the message they
        // follow, is numbered once on its next read, in the order its history showed: each compaction where it finished.
        var strippedRows = 0
        for row in try storedConversationRows("SELECT turn_id, id, payload FROM conversation_activities WHERE task_id = '\(key)'") {
            guard let turnID = row[0], let rowID = row[1], let payload = row[2],
                  var activity = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                  activity["isContextCompaction"] as? Bool == true else { continue }
            try assert(activity.removeValue(forKey: "afterMessageID") != nil, "A new compaction row records the message it follows.")
            let stripped = String(decoding: try JSONSerialization.data(withJSONObject: activity), as: UTF8.self)
            strippedRows += 1
            try storedConversationExecute("""
                UPDATE conversation_activities SET payload = '\(stripped.replacingOccurrences(of: "'", with: "''"))'
                WHERE task_id = '\(key)' AND turn_id = '\(turnID)' AND id = '\(rowID)'
                """)
        }
        try assert(strippedRows == 2, "Both compaction rows are stored without the message they follow.")
        // A call recorded before calls kept the message they follow is left out of the derived order and still gets a place.
        try storedConversationExecute("""
            UPDATE conversation_activities SET payload = json_remove(payload, '$.afterMessageID') WHERE task_id = '\(key)' AND id =
            (SELECT id FROM conversation_activities WHERE task_id = '\(key)' AND is_compaction = 0 ORDER BY seq LIMIT 1)
            """)
        try storedConversationExecute("UPDATE conversation_messages SET seq = NULL WHERE task_id = '\(key)'")
        try storedConversationExecute("UPDATE conversation_activities SET seq = NULL WHERE task_id = '\(key)'")
        try assert(try unplacedRows() > total, "Every row of the conversation is stored without its place.")

        let readsBeforeOpen = try historyReads().count
        try openTask(named: "Compacted paged history")
        _ = try waitFor("conversation-scroll-view", timeout: .seconds(20)) { $0.value?.hasSuffix(" of \(total) messages") == true }
        let openReads = try historyReads().dropFirst(readsBeforeOpen)
        try assert(openReads.contains {
            $0["messageLimit"] as? String == "80" && $0["returnedMessageCount"] as? String == "80"
                && $0["earlierMessageCount"] as? String == "\(total - 80)" && $0["source"] as? String == "stored-page"
        }, "Opening reads only the newest 80 messages from the stored turns, not the whole compacted conversation.")
        try assert(!openReads.contains { $0["source"] as? String == "composed" }, "Opening never composes the whole conversation.")
        try assert(try orderEvents().count == 1, "Opening numbers the conversation stored without places, once.")
        try assert(try unplacedRows() == 0, "Numbering leaves no row without its place.")
        let firstRowID = "context-compaction-row-\(try unwrap(rows[0]["id"] as? String))"
        let secondRowID = "context-compaction-row-\(try unwrap(rows[1]["id"] as? String))"
        try assert(try query(firstRowID) == nil && query(secondRowID) == nil && transcriptMessage("compact twice mid turn") == nil,
                   "The compacting turn and its rows are not on the newest page.")
        try attach("compacted-claude-history-opens-on-the-newest-page")

        let readsBeforePaging = try historyReads().count
        try assert(try scrollTranscriptUntilExists(secondRowID) != nil, "Scrolling up reveals the second compaction of the older turn.")
        try assert(try scrollTranscriptUntilExists(firstRowID) != nil, "Scrolling up reveals the first compaction of the older turn.")
        let pagingReads = try historyReads().dropFirst(readsBeforePaging)
        try assert(pagingReads.contains { $0["beforeMessageProvided"] as? String == "true" && $0["source"] as? String == "stored-page" },
                   "Scrolling up reads the older page from the stored turns it covers.")
        try assert(!pagingReads.contains { $0["source"] as? String == "composed" }, "Paging never composes the whole conversation.")
        let prompt = try unwrap(try transcriptMessage("compact twice mid turn"), "the prompt")
        let firstRow = try waitFor(firstRowID)
        let secondRow = try waitFor(secondRowID)
        let firstSummary = try unwrap(try transcriptMessage("Continued after the first compaction."), "the first summary")
        let secondSummary = try unwrap(try transcriptMessage("Continued after the second compaction."), "the second summary")
        try assert(prompt.top < firstRow.top, "The first compaction follows the prompt.")
        try assert(firstRow.top < firstSummary.top, "The first compaction comes before the message it was summarized into.")
        try assert(firstSummary.top < secondRow.top, "The second compaction follows the messages written after the first one.")
        try assert(secondRow.top < secondSummary.top, "The second compaction comes before the message it was summarized into.")
        try attach("compaction-rows-of-an-older-page-between-their-messages")
        try attach("first-compaction-row-of-the-older-turn", elementID: firstRowID)

        let numbered = try cli(["conversation", "history", taskID])
        try assert(timeline(numbered) == timeline(full), "Numbering keeps every message and compaction where history showed it.")
        _ = try readPages(matching: numbered, source: "stored-page")
        try assert(try orderEvents().count == 1, "The conversation is numbered once, not on every read.")

        // A position a row's own payload carries no longer moves it: its stored place decides.
        try storedConversationExecute("""
            UPDATE conversation_activities SET payload = json_set(payload, '$.timelineOrder', 0)
            WHERE task_id = '\(key)' AND id = '\(try unwrap(rows[0]["id"] as? String))'
            """)
        try storedConversationExecute("""
            UPDATE conversation_messages SET payload = json_set(payload, '$.timelineOrder', 0)
            WHERE task_id = '\(key)' AND id = '\(try unwrap((full["messages"] as? [[String: Any]])?.last?["id"] as? String))'
            """)
        let positioned = try cli(["conversation", "history", taskID])
        try assert(timeline(positioned) == timeline(full), "A stored row's own position does not move it.")
        _ = try readPages(matching: positioned, source: "stored-page")

        // A daemon numbers every conversation stored without places in the background, shortly after its first
        // history read of the store, without that conversation being read; reopening it then reads it by that order.
        try backToBoard()
        // Without stored places a row's own position would order it again, so the positions written above go.
        try storedConversationExecute("UPDATE conversation_messages SET payload = json_remove(payload, '$.timelineOrder'), seq = NULL WHERE task_id = '\(key)'")
        try storedConversationExecute("UPDATE conversation_activities SET payload = json_remove(payload, '$.timelineOrder'), seq = NULL WHERE task_id = '\(key)'")
        try assert(try unplacedRows() > total, "Every row of the conversation is stored without its place.")
        let otherID = try unwrap(try cli([
            "task", "create", "--title", "Background numbering trigger", "--prompt", "Fixture task description.", "--root", fixture.primary.path,
        ])["id"] as? String, "trigger task ID")
        let freshDaemon = restartServiceEnvironment()
        let eventsBefore = try orderEvents().count
        let readsBefore = try historyReads().count
        _ = try cli(["conversation", "history", otherID], extraEnvironment: freshDaemon)
        _ = try waitUntil(timeout: .seconds(30), "The fresh daemon numbers the conversation in the background.") { try orderEvents().count > eventsBefore }
        try assert(try orderEvents().last?["trigger"] as? String == "background", "The conversation is numbered by the background pass.")
        try assert(try historyReads().count == readsBefore, "The conversation is numbered without being read.")
        try assert(try unplacedRows() == 0, "The background pass leaves no row without its place.")
        _ = try waitUntil(timeout: .seconds(10), "The background pass reports the conversation it numbered.") {
            try diagnosticEvents().contains { $0["event"] as? String == "conversation.order.background" && $0["numberedConversationCount"] as? String == "1" }
        }
        try openTask(named: "Compacted paged history")
        _ = try waitFor("conversation-scroll-view", timeout: .seconds(20)) { $0.value?.hasSuffix(" of \(total) messages") == true }
        let reopenReads = try historyReads().dropFirst(readsBefore)
        try assert(reopenReads.contains { $0["source"] as? String == "stored-page" }, "Reopening reads the newest page by the stored order.")
        try assert(!reopenReads.contains { $0["source"] as? String == "composed" }, "Reopening never composes the whole conversation.")
        let background = try cli(["conversation", "history", taskID])
        try assert(timeline(background) == timeline(full), "The background pass keeps every message and compaction where history showed it.")
        _ = try readPages(matching: background, source: "stored-page")
        try assert(try orderEvents().count == eventsBefore + 1, "Reads after the background pass number nothing.")
    }

    // case-contract: test_conversation_shows_subagent_delegation | During a parent turn, Working for renders open and active agents appear as individual named rows, each with an arrow that opens it, outside it, with available path/model/reasoning metadata and started-working wording; a mid-turn collapse the reader performs is honored. When the final answer arrives, Worked for folds closed; opening it shows the finished agents folded into one collapsed row naming how many agents ran, alongside other Codex activity, and expanding that row reveals every agent row, each still clickable. The UI fixture pauses after the final answer to verify this before turn completion while Stop response remains available. Completed, interrupted, and unknown states survive history reload and remain inspectable after reopening. The child thread opens as read-only through thread/read, thread/turns/list, and thread/items/list without editable controls or thread/resume, and diagnostics retain safe RPC outcomes while excluding conversation text, command output, and diffs. Multiple Codex message deltas and command-output deltas are summarized per item with counts and byte totals, flushed at turn completion, and excluded from individual notification records; lifecycle notifications remain individually logged, and diagnostics exclude conversation text, command output, and diffs. A fresh `conversation subagent-history` read returns the completed child's stored conversation content.
    func test_conversation_shows_subagent_delegation() throws {
        let marker = fixture.root.appendingPathComponent(".playhouse-bridge-fixture")
        try assert((try? String(contentsOf: marker, encoding: .utf8)) == "Playhouse bridge tests own this deterministic fixture (v1).\n",
                   "Refusing to place the Codex fixture in a directory Playhouse does not own.")
        let fixtureCopy = codexFixture(named: "codex-fixture-subagent")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureCopy.path), "The UI runner must prepare the subagent fixture before launch.")
        codexFixtureExecutable = fixtureCopy.path
        let finalAnswerPause = URL(fileURLWithPath: fixtureCopy.path + ".final-answer-pause")
        let finalAnswerReady = URL(fileURLWithPath: fixtureCopy.path + ".final-answer-ready")
        let finalAnswerRelease = URL(fileURLWithPath: fixtureCopy.path + ".final-answer-release")
        let subagentReady = URL(fileURLWithPath: fixtureCopy.path + ".subagent-ready")
        let subagentRelease = URL(fileURLWithPath: fixtureCopy.path + ".subagent-release")
        try? FileManager.default.removeItem(at: finalAnswerReady)
        try? FileManager.default.removeItem(at: finalAnswerRelease)
        try Data("Pause final answer until the UI checks the collapsed disclosure.\n".utf8).write(to: finalAnswerPause)
        defer {
            try? Data("Release the final answer fixture.\n".utf8).write(to: finalAnswerRelease)
            try? FileManager.default.removeItem(at: finalAnswerPause)
            try? Data("Release active child fixture.\n".utf8).write(to: subagentRelease)
        }
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["task", "create", "--title", "Subagent delegation", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try taskID(named: "Subagent delegation")
        try openTask(named: "Subagent delegation")
        let prompt = "Delegate this task."
        try sendTranscriptPrompt(prompt)

        let childIDs = ["00000000-0000-0000-0000-000000000002", "00000000-0000-0000-0000-000000000003", "00000000-0000-0000-0000-000000000004"]
        let disclosure = "codex-activity-disclosure"
        let firstChild = "codex-subagent-row-\(childIDs[0])", secondChild = "codex-subagent-row-\(childIDs[1])"
        // The turn's finished agents fold into one row, collapsed until opened.
        func waitForCollapsedAgentGroup(_ context: String) throws -> String {
            let group = try waitFor("codex-activity-agent-group-*", timeout: .seconds(10))
            try assert(try queryAll("codex-activity-agent-group-*").count == 1, "\(context): the finished agents share one row.")
            try assert(group.label == "3 agents" || group.name == "3 agents", "\(context): the row counts the three finished agents: \(group.label)")
            try assert(group.value == "collapsed", "\(context): the agent row starts collapsed: \(group.value ?? "nil")")
            for child in childIDs {
                try assert(try query("codex-subagent-row-\(child)") == nil, "\(context): a collapsed agent row hides each agent: \(child)")
            }
            return try unwrap(group.id, "the agent group's identifier")
        }
        try waitUntil(timeout: .seconds(20), "The fixture should expose the active child interval before completion.") { fileExists(subagentReady.path) }
        _ = try waitFor(disclosure, timeout: .seconds(10))
        // Every activity in flight here renders outside the section, so the open section has
        // nothing inside it yet; its state is the chevron, not content.
        _ = try waitFor(disclosure, timeout: .seconds(10)) { ($0.value ?? "").hasPrefix("Expanded") }
        let activeChild = try waitFor(firstChild, timeout: .seconds(10))
        try assert(try queryInside(disclosure, id: firstChild).isEmpty, "Active agents should not be nested inside Working for.")
        try assert(activeChild.label.contains("Sandbox review") && activeChild.label.contains("started working"), "The running child row: \(activeChild.label)")
        let iconID = "name:Sandbox review agent icon"
        try waitUntil(timeout: .seconds(5), "The requested robot icon should render in the child timeline row.") {
            try !queryInside(firstChild, id: iconID).isEmpty
        }
        try assertSubagentIconArtwork(iconID)
        _ = try waitFor(secondChild, timeout: .seconds(5))
        // The open section is a default, not a lock: folding it mid-turn sticks.
        try toggleDisclosure(disclosure, to: "Collapsed")
        // Folding the section is what proves the active agents render outside it.
        try assert(try query(firstChild) != nil && query(secondChild) != nil, "Active agents render outside the section, so folding it must not hide them.")
        try toggleDisclosure(disclosure, to: "Expanded")
        try assert(try queryAll(firstChild).count == 1, "The interacted update should update the single timeline row instead of creating a duplicate.")
        let childMetadata = try subagentRowMetadata(firstChild)
        for expected in ["/agents/Sandbox review", "gpt-6-sol", "high"] {
            try assert(childMetadata.contains(expected), "The child row's metadata should hold \(expected): \(childMetadata)")
        }
        let second = try waitFor(secondChild)
        try assert(second.label.contains("Some agent"), "Underscored agent names should render with spaces and sentence capitalization: \(second.label)")
        try assert(second.label.contains("started working"), "The second child reads started working: \(second.label)")
        let secondMetadata = try subagentRowMetadata(secondChild)
        try assert(secondMetadata.contains("/agents/some_agent"), "The second child's path: \(secondMetadata)")
        try assert(!secondMetadata.contains("gpt-"), "Optional child model metadata may be absent: \(secondMetadata)")
        try assert(try queryAll("subagent-row-chevron").contains { "\($0.label) \($0.name)".contains("Some agent") },
                   "Each agent row should show an arrow that opens it.")
        try attach("active-agents-outside-working-for")
        try click(waitFor(firstChild))
        _ = try waitFor("subagent-conversation-panel", timeout: .seconds(5))
        try Data("Release child to finish and answer read-only inspection requests.\n".utf8).write(to: subagentRelease)
        _ = try waitFor("subagent-back-button")
        _ = try waitFor("name:Read only")
        try assert(try query("message-composer") == nil, "The child conversation must not expose the parent composer.")
        try assert(try query("send-message-button") == nil, "The child conversation must not expose a send action.")
        try waitUntil(timeout: .seconds(20), "The child view should render its stored conversation content.") {
            try queryInside("subagent-conversation-panel", id: "assistant-message-*").contains {
                ($0.text ?? "").contains("found the required profile") || $0.name.contains("found the required profile")
            }
        }
        try attach("read-only-child-conversation")
        try click(waitFor("subagent-back-button"))
        try waitForAbsence("subagent-conversation-panel", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(20), "The fixture should pause after the final answer appears but before the turn completes.") {
            fileExists(finalAnswerReady.path)
        }
        try waitUntil(timeout: .seconds(10), "The final answer should immediately produce a clean collapsed Worked for section.") {
            guard let section = try query(disclosure) else { return false }
            return "\(section.label) \(section.name)".contains("Worked for") && (section.value ?? "").hasPrefix("Collapsed")
                && transcriptContains("The subagent inspected the project structure")
        }
        let stop = try waitFor("pause-response-button")
        try assert(stop.label == "Stop response" || stop.name == "Stop response", "The final-answer transition should be checked while the turn is still responding: \(stop.label)")
        for child in childIDs {
            try assert(try query("codex-subagent-row-\(child)") == nil, "Agent rows should move inside Worked for as soon as the final answer arrives.")
        }
        try attach("worked-for-folds-when-the-final-answer-arrives")
        try assert(try revealInConversation(disclosure), "Worked for should scroll into view.")
        try toggleDisclosure(disclosure, to: "Expanded")
        let agentGroup = try waitForCollapsedAgentGroup("Final answer")
        try assert(try revealInConversation(agentGroup), "The agent row should scroll into view.")
        try attach("finished-agents-folded-into-one-row", elementID: agentGroup)
        try toggleDisclosure(agentGroup, to: "expanded")
        for child in childIDs {
            _ = try waitFor("codex-subagent-row-\(child)")
        }
        try attach("finished-agents-row-expanded")
        // Fold both again, so the completed turn shows how the final answer left them.
        try assert(try revealInConversation(agentGroup), "The agent row should scroll into view before folding it.")
        try toggleDisclosure(agentGroup, to: "collapsed")
        try assert(try revealInConversation(disclosure), "Worked for should scroll into view before folding it.")
        try toggleDisclosure(disclosure, to: "Collapsed")
        try Data("Allow the parent turn to complete.\n".utf8).write(to: finalAnswerRelease)
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(20))
        try waitUntil(timeout: .seconds(5), "Codex diagnostics should be flushed before checking turn and notification details.") {
            try diagnosticEvents().contains { $0["event"] as? String == "codex.rpc.response.succeeded" && $0["method"] as? String == "turn/start" }
        }
        let diagnostics = try diagnosticEvents()
        let summaries = diagnostics.filter { $0["event"] as? String == "codex.notification.summary" }
        try assert(!summaries.isEmpty, "Streamed Codex deltas should be summarized rather than logged individually.")
        let messageSummary = try unwrap(summaries.first { $0["method"] as? String == "item/agentMessage/delta" }, "the message delta summary")
        try assert((Int(messageSummary["notificationCount"] as? String ?? "0") ?? 0) >= 2, "The message summary counts its deltas.")
        try assert((Int(messageSummary["payloadBytes"] as? String ?? "0") ?? 0) > 0, "The message summary counts its bytes.")
        try assert(messageSummary["flushReason"] as? String == "turn_completed", "The message summary flushes at turn completion.")
        let outputSummary = try unwrap(summaries.first { $0["method"] as? String == "item/commandExecution/outputDelta" }, "the output delta summary")
        try assert((Int(outputSummary["notificationCount"] as? String ?? "0") ?? 0) == 2, "The output summary counts its deltas.")
        try assert((Int(outputSummary["payloadBytes"] as? String ?? "0") ?? 0) > 0, "The output summary counts its bytes.")
        try assert(outputSummary["flushReason"] as? String == "turn_completed", "The output summary flushes at turn completion.")
        try assert(!diagnostics.contains {
            $0["event"] as? String == "codex.notification"
                && ["item/agentMessage/delta", "item/plan/delta", "item/commandExecution/outputDelta"].contains($0["method"] as? String ?? "")
        }, "High-volume delta notifications should not each occupy a diagnostics record.")
        for event in ["codex.rpc.request.started", "codex.rpc.response.succeeded"] {
            try assert(diagnostics.contains { $0["event"] as? String == event && $0["method"] as? String == "turn/start" }, "Diagnostics log \(event) for turn/start.")
        }
        let commandDiagnostic = try unwrap(diagnostics.first {
            $0["event"] as? String == "codex.notification" && $0["method"] as? String == "item/completed" && $0["itemType"] as? String == "commandExecution"
        }, "the command diagnostic")
        try assert(commandDiagnostic["command"] as? String == "git status --short", "The command diagnostic names its command.")
        let loggedDirectory = try unwrap(commandDiagnostic["workingDirectory"] as? String, "the logged working directory")
        try assert(realPath(URL(fileURLWithPath: loggedDirectory)) == realPath(fixture.primary), "The command ran in the task's repository: \(loggedDirectory)")
        try assert((Int(commandDiagnostic["outputBytes"] as? String ?? "0") ?? 0) > 0, "The command diagnostic counts its output.")
        let fileDiagnostic = try unwrap(diagnostics.first {
            $0["event"] as? String == "codex.notification" && $0["method"] as? String == "item/completed" && $0["itemType"] as? String == "fileChange"
        }, "the file change diagnostic")
        try assert(fileDiagnostic["changedPathCount"] as? String == "1", "One changed path.")
        try assert(fileDiagnostic["changedPaths"] as? String == "README.md", "The changed path.")
        try assert(fileDiagnostic["changeKinds"] as? String == "update", "The change kind.")
        let serialized = String(decoding: try JSONSerialization.data(withJSONObject: diagnostics), as: UTF8.self)
        for secret in ["CODEX_OUTPUT_NOT_LOGGED", "CODEX_DIFF_NOT_LOGGED", "CODEX_STREAMED_OUTPUT_NOT_LOGGED", prompt] {
            try assert(!serialized.contains(secret), "Diagnostics must not store \(secret).")
        }

        let workedFor = try waitFor(disclosure, timeout: .seconds(20))
        try assert("\(workedFor.label) \(workedFor.name)".contains("Worked for"), "The completed turn should use the Worked for disclosure.")
        try assert((workedFor.value ?? "").hasPrefix("Collapsed"), "The completed turn keeps all Codex activity collapsed.")
        try assert(transcriptContains("The subagent inspected the project structure"), "The final answer should remain visible while agent details are collapsed.")
        for child in childIDs {
            try assert(try query("codex-subagent-row-\(child)") == nil, "Agent rows should be hidden inside the collapsed Worked for disclosure.")
        }
        func assertFinishedRows(_ context: String) throws {
            try assert(try waitFor(firstChild, timeout: .seconds(10)).label.contains("finished working"), "\(context): the completed child reads finished working.")
            try assert(try waitFor(secondChild).label.contains("was interrupted"), "\(context): the interrupted child reads was interrupted.")
            _ = try waitFor("codex-subagent-row-\(childIDs[2])")
        }
        _ = try revealInConversation(disclosure)
        try toggleDisclosure(disclosure, to: "Expanded")
        let groupID = "codex-activity-tool-group-item_playhouse_subagent"
        _ = try unwrap(try scrollTranscriptUntilExists(groupID), "The delegation and following tools should share a group.")
        try assert(try revealInConversation(groupID), "The delegation group should scroll into the viewport.")
        try toggleDisclosure(groupID, to: "expanded")
        let activityRowID = "codex-activity-row-item_playhouse_subagent"
        _ = try unwrap(try scrollTranscriptUntilExists(activityRowID), "The delegation row should remain available above the last message.")
        let activityRow = try waitFor(activityRowID, timeout: .seconds(10))
        try assert(activityRow.label.contains("Task delegated to subagent") && activityRow.label.contains("Completed"), "The delegation row: \(activityRow.label)")
        _ = try waitFor("name:Agents used")
        let expandedAgentGroup = try waitForCollapsedAgentGroup("Completed")
        try assert(try revealInConversation(expandedAgentGroup), "The agent row should scroll into view.")
        try toggleDisclosure(expandedAgentGroup, to: "expanded")
        try assertFinishedRows("Expanded Worked for")
        try assert(try query("codex-activity-detail-item_playhouse_subagent") == nil, "The collapsed row hides its detail.")
        let delegationToggle = "codex-activity-toggle-item_playhouse_subagent"
        try assert(try revealInConversation(delegationToggle), "The delegation toggle should scroll into view before clicking it.")
        try click(waitFor(delegationToggle))
        let detail = try waitFor("codex-activity-detail-item_playhouse_subagent", timeout: .seconds(5))
        try assert("\(detail.label) \(detail.value ?? "")".contains("Inspect the project structure and report relevant files."), "The delegation detail: \(detail.label)")
        let childThreadID = childIDs[0]
        for method in ["thread/read", "thread/turns/list", "thread/items/list"] {
            try assert(diagnostics.contains {
                $0["event"] as? String == "codex.rpc.request.started" && $0["method"] as? String == method && $0["parameter.threadId"] as? String == childThreadID
            }, "Child inspection should call \(method) for the child thread.")
        }
        try assert(!diagnostics.contains {
            $0["event"] as? String == "codex.rpc.request.started" && $0["method"] as? String == "thread/resume" && $0["parameter.threadId"] as? String == childThreadID
        }, "Inspecting a child thread must not resume it.")
        try attach("agents-inside-worked-for")

        try assert(try revealInConversation(firstChild), "The finished agent row should scroll into view.")
        try click(waitFor(firstChild))
        _ = try waitFor("subagent-conversation-panel", timeout: .seconds(5))
        _ = try waitFor("name:Read only")
        try assert(try query("message-composer") == nil, "An opened finished agent has no composer.")
        try click(waitFor("subagent-back-button"))
        try waitForAbsence("subagent-conversation-panel", timeout: .seconds(5))

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "Subagent delegation")
        let reopened = try waitFor(disclosure, timeout: .seconds(10))
        try assert("\(reopened.label) \(reopened.name)".contains("Worked for"), "The reopened final answer should retain the Worked for disclosure.")
        try assert((reopened.value ?? "").hasPrefix("Collapsed"), "The reopened Worked for is collapsed.")
        for child in childIDs {
            try assert(try query("codex-subagent-row-\(child)") == nil, "Agent rows should remain collapsed inside Worked for after reopening.")
        }
        _ = try revealInConversation(disclosure)
        try toggleDisclosure(disclosure, to: "Expanded")
        let reopenedAgentGroup = try waitForCollapsedAgentGroup("Reopened")
        try assert(try revealInConversation(reopenedAgentGroup), "The reopened agent row should scroll into view.")
        try toggleDisclosure(reopenedAgentGroup, to: "expanded")
        try assertFinishedRows("Reopened")
        let activities = try cli(["conversation", "history", taskID])["activities"] as? [[String: Any]] ?? []
        let sandbox = try unwrap(activities.first { $0["childThreadID"] as? String == childThreadID }, "the sandbox child's activity")
        let sandboxJSON = String(decoding: try JSONSerialization.data(withJSONObject: sandbox), as: UTF8.self)
        let inspected = try cli(["conversation", "subagent-history", taskID, "--activity", sandboxJSON])
        try assert((inspected["messages"] as? [[String: Any]] ?? []).contains { ($0["text"] as? String)?.contains("found the required profile") == true },
                   "A fresh read-only subagent inspection should return the child conversation's stored content.")
        try attach("conversation-shows-and-opens-a-subagent")
    }
}

extension LinuxUIFixture {
    static let cases18: [String: LinuxUICase] = [
        "test_conversation_settled_history_renders_lazily": { try $0.test_conversation_settled_history_renders_lazily() },
        "test_sent_prompt_stays_out_of_composer_past_history_page": { try $0.test_sent_prompt_stays_out_of_composer_past_history_page() },
        "test_conversation_shows_subagent_delegation": { try $0.test_conversation_shows_subagent_delegation() },
        "test_conversation_history_pages_claude_transcript_from_store": { try $0.test_conversation_history_pages_claude_transcript_from_store() },
        "test_conversation_history_pages_compacted_claude_transcript": { try $0.test_conversation_history_pages_compacted_claude_transcript() },
    ]
}
