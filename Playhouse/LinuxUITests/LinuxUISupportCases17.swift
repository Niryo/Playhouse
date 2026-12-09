import Foundation

/// Linux versions of the macOS helpers the Cases17 and Cases18 conversation cases share
/// (PlayhouseUITestSupport01/02).
extension LinuxUIFixture {
    /// Installs `fixtureSource` under `executableName` as the app's `provider` fixture.
    func installProviderFixture(provider: String, fixtureSource: String, executableName: String) throws -> URL {
        let executable = dataDirectory.appendingPathComponent(executableName)
        try copyFixtureFile(at: fixture.root.appendingPathComponent(fixtureSource), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        if provider == "claude" {
            claudeFixtureExecutable = executable.path
            try Data("Playhouse test owns this Claude Code protocol fixture (v1).\n".utf8)
                .write(to: dataDirectory.appendingPathComponent(".playhouse-claude-fixture-owner"))
        } else {
            codexFixtureExecutable = executable.path
            try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
                .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        }
        return executable
    }

    /// The macOS `assertTurnProgressReachesReopenedConversation`: a turn sent from the window is
    /// followed by a reopened conversation that no longer reads the send's stream.
    func assertTurnProgressReachesReopenedConversation(provider: String, fixtureSource: String, executableName: String,
                                                       activityID: String, modelID: String? = nil) throws {
        let display = provider == "claude" ? "Claude" : "Codex"
        let executable = try installProviderFixture(provider: provider, fixtureSource: fixtureSource, executableName: executableName)
        let started = URL(fileURLWithPath: executable.path + ".follow-turn-started")
        let resume = URL(fileURLWithPath: executable.path + ".follow-turn-continue")
        let ready = URL(fileURLWithPath: executable.path + ".follow-turn-ready")
        let release = URL(fileURLWithPath: executable.path + ".follow-turn-release")
        defer {
            try? Data("Release after assertion failure.\n".utf8).write(to: resume)
            try? Data("Release after assertion failure.\n".utf8).write(to: release)
        }
        let title = "\(display) followed turn"
        let prompt = "Please follow-active-turn."
        let progressText = "\(display) is partway through the followed turn."
        let finalText = "\(display) finished the followed turn."

        try launchApp(defaultParent: fixture.parent.path)
        try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider])
        let taskID = try taskID(named: title)
        if let modelID {
            try cli(["conversation", "model", taskID, "set", modelID])
        }
        func providerResumeCount() -> Int { fixtureHistory(executable)["threadResumeCount"] as? Int ?? 0 }
        try openTask(named: title)
        try sendTranscriptPrompt(prompt)
        try waitUntil(timeout: .seconds(20), "The \(display) fixture should hold the turn before any output.") {
            FileManager.default.fileExists(atPath: started.path)
        }
        if let modelID {
            try assert(fixtureHistoryTurns(executable).last?["modelID"] as? String == modelID,
                       "The window's send should run the turn with the task's selected model.")
        }
        // Counted from before the reopened view's first load, which is already a mid-turn read.
        let resumesBeforeReopen = providerResumeCount()

        // The window's reads of the newest page, which the test's own unlimited reads don't match.
        let followedTaskID = taskID.uppercased()
        func windowPageReads() -> Int {
            ((try? diagnosticEvents()) ?? []).filter {
                $0["event"] as? String == "conversation.history.read" && $0["taskID"] as? String == followedTaskID
                    && $0["messageLimit"] as? String == "80"
            }.count
        }
        let pageReadsBeforeReopen = windowPageReads()

        // A reopened conversation is a new view that no longer reads the send's stream.
        try click(waitFor("back-to-board-button"))
        try openTask(named: title)
        _ = try waitFor("user-message-*", containing: prompt, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Reopening should read the newest page.") { windowPageReads() > pageReadsBeforeReopen }
        try assert(staysFalse(for: 3) { windowPageReads() > pageReadsBeforeReopen + 1 },
                   "Following the held turn should not read the page the reopen just loaded again.")
        try assert(!transcriptContains(progressText), "No progress exists before the fixture continues.")
        func revision() throws -> Int {
            let runtime = try cli(["conversation", "runtime"])
            return ((runtime["conversationRevisions"] as? [String: Any])?[taskID] as? Int) ?? 0
        }
        let quietRevision = try revision()

        try Data("Show progress.\n".utf8).write(to: resume)
        try waitUntil(timeout: .seconds(20), "The \(display) fixture should hold the turn while its progress is visible.") {
            FileManager.default.fileExists(atPath: ready.path)
        }
        try waitUntil(timeout: .seconds(10), "The reopened conversation should show the running turn's commentary without waiting for the turn to end.") {
            transcriptContains(progressText)
        }
        let runningRow = try waitFor("codex-activity-row-\(activityID)", timeout: .seconds(10))
        try assert(runningRow.label.contains("In progress"), "The tool row should still be running while the turn holds: \(runningRow.label)")
        try assert(FileManager.default.fileExists(atPath: ready.path), "The turn should still be held while its progress shows.")
        try assert(!transcriptContains(finalText), "The final answer must not appear before the turn finishes.")
        try attach("\(provider)-reopened-conversation-follows-held-turn")
        let progressedRevision = try revision()
        try assert(progressedRevision > quietRevision, "The running turn's progress should raise the task's conversation revision (\(quietRevision) → \(progressedRevision)).")
        let history = try cli(["conversation", "history", taskID])
        let texts = (history["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(texts.contains(progressText), "Mid-turn history should hold the running turn's commentary.")
        try assert(!texts.contains(finalText), "Mid-turn history must not hold a final answer yet.")
        let activity = (history["activities"] as? [[String: Any]] ?? []).first { $0["id"] as? String == activityID }
        try assert(activity?["status"] as? String == "inProgress", "Mid-turn history should hold the running tool activity.")
        try assert(providerResumeCount() == resumesBeforeReopen,
                   "Following the running turn must read its thread as loaded, not resume it with history's default model.")

        try Data("Finish the turn.\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(30), "The reopened conversation should show the final answer once the turn settles.") {
            transcriptContains(finalText)
        }
        try waitUntil(timeout: .seconds(10), "The revision should rise again when the turn ends.") { try revision() > progressedRevision }
        try attach("\(provider)-reopened-conversation-shows-final-answer")
    }
}

extension LinuxUIFixture {
    /// The text an element shows: its label and its value, as the macOS `text(of:)`.
    func shownText(_ id: String) throws -> String {
        guard let element = try query(id) else { return "" }
        return [element.label, element.value ?? ""].joined(separator: " ")
    }

    /// The macOS `assertEarlierTurnToolCallsRenderInline`: an earlier turn's calls render inline
    /// between its messages once a later turn starts.
    func assertEarlierTurnToolCallsRenderInline(provider: String, executableName: String, callIDs: [String], summaries: [String]) throws {
        let display = provider == "claude" ? "Claude" : "Codex"
        _ = try installProviderFixture(provider: provider, fixtureSource: provider == "claude" ? "claude-fixture-ui" : "codex-fixture-ui",
                                       executableName: executableName)
        let title = "\(display) timeline tools"
        let introText = "I'll check the repository status first."
        let middleText = "The status is clean. Next I'll list the files and run the check."

        try launchApp(defaultParent: fixture.parent.path)
        try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider])
        let taskID = try taskID(named: title)
        try openTask(named: title)
        func turnIsActive() -> Bool {
            let runtime = try? cli(["conversation", "runtime"])
            let task = try? cli(["task", "get", taskID])
            guard let thread = task?[provider == "claude" ? "claudeSessionID" : "codexThreadID"] as? String else { return true }
            return (runtime?["activeThreadIDs"] as? [String] ?? []).contains(thread)
        }
        for (index, message) in ["Please show-tool-calls-inline.", "Please reply simply."].enumerated() {
            try sendTranscriptPrompt(message)
            try waitUntil(timeout: .seconds(40), "The \(display) fixture turn \(index + 1) should finish with an answer.") {
                let messages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
                guard let user = messages.lastIndex(where: { $0["role"] as? String == "user" && $0["text"] as? String == message }) else { return false }
                return messages[(user + 1)...].contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
                    && !turnIsActive()
            }
            if index == 0 {
                // While the turn ran, each call showed after its message; the window folds them
                // into Worked for with the turn's progress once it applies the finished turn.
                try waitUntil(timeout: .seconds(10), "While its turn is the latest, a call stays in Worked for instead of rendering inline.") {
                    try callIDs.allSatisfy { try query("conversation-tool-call-\($0)") == nil }
                }
            }
        }

        let scrollView = "conversation-scroll-view"
        try assert(try revealWholeTranscript(), "The earlier turn should load as the reader scrolls up.")
        let rows = callIDs.map { "conversation-tool-call-\($0)" }
        for row in rows {
            try assert(try scrollTranscriptUntilExists(row) != nil, "The earlier turn's call should render inline: \(row)")
        }
        try assert(try scrollFullyIntoView(rows[0], in: scrollView), "The first call should scroll into view.")
        let intro = try unwrap(try transcriptBubbles(containing: introText).first, "the message before the calls")
        let middle = try unwrap(try transcriptBubbles(containing: middleText).first, "the message between the calls")
        let frames = try rows.map { try waitFor($0) }
        try assert(intro.top < frames[0].top, "The first call should follow the message written before it.")
        try assert(frames[0].top < middle.top, "The first call should come before the next message.")
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            try assert(earlier.top < later.top, "Calls should render in the order they ran (\(earlier.bounds), \(later.bounds)).")
        }
        try assert(middle.top < frames[1].top, "Later calls should follow the second message.")

        try assert(frames[0].label.contains("Bash") && frames[0].label.contains("Completed"), frames[0].label)
        try assert(try shownText("conversation-tool-call-name-\(callIDs[0])").contains("Bash"), "The row names its tool.")
        // A shell call collapses to one line: its name and the start of its command, nothing else.
        let statusCommand = "conversation-tool-call-command-\(callIDs[0])"
        try assert(try shownText(statusCommand).contains("git status --short && echo fixture-status-done"),
                   "The collapsed row should show the start of the command: \(try shownText(statusCommand))")
        try assert(frames[0].height < 40, "A collapsed shell call should take a single line: \(frames[0].bounds)")
        for hidden in ["summary", "input", "output"] {
            try assert(try query("conversation-tool-call-\(hidden)-\(callIDs[0])") == nil, "A collapsed shell call hides its \(hidden).")
        }
        try assert(frames[2].label.contains("Failed"), "A failing command should render as failed: \(frames[2].label)")
        try assert(try shownText("conversation-tool-call-command-\(callIDs[2])").contains("exit 3"), "The failing row shows its command.")
        try assert(try query("conversation-tool-call-input-\(callIDs[3])") == nil, "An MCP call's arguments must stay private.")
        try assert(try query("conversation-tool-call-output-\(callIDs[3])") == nil, "An MCP call's raw result must stay private.")
        let mcpRow = try waitFor(rows[3])
        for privateText in ["timeline-private-argument", "timeline-private-result"] {
            try assert(!"\(mcpRow.label) \(mcpRow.value ?? "") \(mcpRow.text ?? "")".contains(privateText),
                       "The MCP row must not show its private arguments or result.")
            try assert(try queryInside(rows[3]).allSatisfy { !"\($0.label) \($0.value ?? "")".contains(privateText) },
                       "Nothing inside the MCP row shows \(privateText).")
        }
        try attach("\(provider)-earlier-turn-tool-calls-inline")

        // Expanding a shell call shows its purpose and full IN and OUT blocks, even a short one.
        try assert(try scrollFullyIntoView(rows[0], in: scrollView), "The first call should scroll into view.")
        try click(waitFor("conversation-tool-call-toggle-\(callIDs[0])"))
        let statusInput = "conversation-tool-call-input-\(callIDs[0])"
        _ = try waitFor(statusInput, timeout: .seconds(5))
        try assert(try query(statusCommand) == nil, "The expanded row replaces the one-line preview with the full blocks.")
        try assert(try shownText("conversation-tool-call-summary-\(callIDs[0])").contains(summaries[0]),
                   "The expanded row shows its purpose: \(try shownText("conversation-tool-call-summary-\(callIDs[0])"))")
        try assert(try shownText(statusInput).contains("git status --short && echo fixture-status-done"), "The IN block should show the exact command.")
        try assert(try shownText("conversation-tool-call-output-\(callIDs[0])").contains("fixture-status-done"),
                   "The OUT block should show what the command returned.")

        // A command longer than the row and spanning two lines still collapses to one line: only
        // its first line, cut at the row's edge, with an ellipsis marking the line that follows.
        let listingOutput = "conversation-tool-call-output-\(callIDs[1])"
        let listingCommand = "conversation-tool-call-command-\(callIDs[1])"
        try assert(try scrollFullyIntoView(rows[1], in: scrollView), "The listing call should scroll into view.")
        let collapsed = try waitFor(rows[1])
        try assert(collapsed.height < 40, "A long multi-line command should still collapse to a single line: \(collapsed.bounds)")
        let command = try waitFor(listingCommand)
        try assert(command.right <= collapsed.right + 1, "The preview is cut at the row's edge instead of overflowing it (\(command.bounds) in \(collapsed.bounds)).")
        let listingPreview = try shownText(listingCommand).trimmingCharacters(in: .whitespaces)
        try assert(listingPreview.hasPrefix("ls -1 -- . # lists every fixture file") && listingPreview.hasSuffix("…"),
                   "The preview should start with the command's first line and end with an ellipsis: \(listingPreview)")
        try assert(!listingPreview.contains("fixture-listing-done"), "The preview should not include the command's second line.")
        try assert(try query(listingOutput) == nil, "A collapsed shell call hides its output.")
        try attach("\(provider)-shell-calls-collapsed-to-one-line", elementID: rows[1])
        let toggle = try waitFor("conversation-tool-call-toggle-\(callIDs[1])", timeout: .seconds(5))
        try click(toggle)
        try waitUntil(timeout: .seconds(5), "Expanding should show the full output.") {
            guard try query(listingOutput) != nil, let row = try query(rows[1]) else { return false }
            return row.height > collapsed.height + 10
        }
        try assert(try shownText("conversation-tool-call-input-\(callIDs[1])").contains("fixture-listing-done"),
                   "The expanded IN block shows every line of the command.")
        try assert(try shownText(listingOutput).contains("fixture-four.txt"), "The expanded output is not clipped.")
        try assert(try scrollFullyIntoView(rows[1], in: scrollView), "The expanded call should scroll into view.")
        try attach("\(provider)-tool-call-output-expanded")
        try click(waitFor("conversation-tool-call-toggle-\(callIDs[1])"))
        try waitUntil(timeout: .seconds(5), "Collapsing returns the shell call to its one-line preview.") {
            try query(listingOutput) == nil && query(listingCommand) != nil
        }

        let firstStep = try unwrap(try scrollTranscriptUntilExists("assistant-markdown-ordered-list-item-*", containing: "git status --short was clean."),
                                   "A numbered list right under a paragraph line should render as list items, with its inline code text unchanged.")
        try assert(!firstStep.label.contains("Here is what ran"), "The list item should not be merged into the paragraph above it.")
        try assert(try query("assistant-markdown-ordered-list-item-*", containing: "The check exited with code 3.") != nil,
                   "The second numbered item should render as its own list item.")
        let bulletID = try unwrap(try query("assistant-markdown-list-item-*", containing: "Inline code is tinted")?.id,
                                  "The answer's bullets should render as list items.")
        try assert(try scrollFullyIntoView(bulletID, in: scrollView), "The bullet should scroll into view.")
        try assert(try scrollFullyIntoView(try unwrap(firstStep.id), in: scrollView), "The numbered item should scroll into view.")
        try attach("\(provider)-answer-with-inline-code-and-lists")

        try click(waitFor("back-to-board-button"))
        try openTask(named: title)
        try assert(try revealWholeTranscript(), "The reopened conversation should load the earlier turn as the reader scrolls up.")
        try assert(try scrollTranscriptUntilExists(rows[0]) != nil, "The earlier turn's calls should still render inline after reopening the task.")
        try assert(try shownText(statusCommand).contains("git status --short"), "The reopened row shows its command.")
    }
}

extension LinuxUIFixture {
    /// Replaces a conversation's stored turns with sixty settled question-and-answer turns, as the
    /// macOS `seedLongHistory(_:sentPrompt:midHistoryCommand:tallLatestAnswer:)` (the Linux
    /// `seedLongHistory(_:)` is its plain form).
    func seedStoredLongHistory(_ taskID: String, sentPrompt: Bool = false, midHistoryCommand: Bool = false,
                               tallLatestAnswer: Bool = false) throws {
        // The settled turn's conversation state can land in the store a moment after the turn.
        try waitUntil(timeout: .seconds(10), "The conversation's state should be stored before its history is seeded.") {
            try !storedConversationRows("SELECT 1 FROM conversation_state WHERE task_id = '\(taskID.uppercased())'").isEmpty
        }
        let script = """
            import json, sqlite3, sys
            db = sqlite3.connect(sys.argv[1], timeout=30)
            key, sent_prompt, mid_command, tall = sys.argv[2], sys.argv[3] == "1", sys.argv[4] == "1", sys.argv[5] == "1"
            state = json.loads(db.execute("SELECT payload FROM conversation_state WHERE task_id = ?", (key,)).fetchone()[0])
            segment = state["segments"][-1]
            for table in ("conversation_turns", "conversation_messages", "conversation_activities"):
                db.execute(f"DELETE FROM {table} WHERE task_id = ?", (key,))
            turns = []
            if sent_prompt:
                # The sent prompt is the first stored user message, outside the newest history page.
                turns.append(("turn_sent_prompt", [("item_sent_prompt", "user", "Create a long history.")], []))
            for index in range(1, 61):
                number = f"{index:02d}"
                answer = f"Long history assistant {number}."
                if index == 60 and tall:
                    # A newest answer taller than the transcript viewport.
                    answer = "\\n\\n".join([answer] + [f"Long history closing paragraph {n:02d}." for n in range(1, 31)])
                activities = []
                if index == 21 and mid_command:
                    # A mid-history call whose output runs past the clipped lines.
                    activities.append({
                        "id": "item_long_history_command_21", "tool": "Bash", "title": "Running ls fixture-history",
                        "input": "ls fixture-history", "detail": "ls fixture-history", "summary": "in /tmp/playhouse-fixture",
                        "status": "completed", "durationMs": 5, "isContextCompaction": False,
                        "afterMessageID": "item_long_history_user_21",
                        "output": "".join(f"history-file-{n}.txt\\n" for n in range(1, 7)),
                    })
                turns.append((f"turn_long_history_{index}", [(f"item_long_history_user_{index}", "user", f"Long history user {number}."),
                                                            (f"item_long_history_assistant_{index}", "assistant", answer)], activities))
            for seq, (turn, messages, activities) in enumerate(turns, start=1):
                db.execute("INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES (?, ?, ?, ?)", (key, turn, segment["id"], seq))
                for position, (mid, role, text) in enumerate(messages):
                    payload = {"id": mid, "role": role, "text": text, "turnID": turn, "imageDataURLs": [], "provider": segment["provider"]}
                    if role != "user": payload["phase"] = "final_answer"
                    db.execute("INSERT INTO conversation_messages (task_id, turn_id, id, position, payload) VALUES (?, ?, ?, ?, ?)",
                               (key, turn, mid, position, json.dumps(payload)))
                for position, activity in enumerate(activities):
                    payload = dict(activity, turnID=turn)
                    db.execute("INSERT INTO conversation_activities (task_id, turn_id, id, position, payload) VALUES (?, ?, ?, ?, ?)",
                               (key, turn, activity["id"], position, json.dumps(payload)))
            db.commit()
            """
        try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, taskID.uppercased(),
                                         sentPrompt ? "1" : "0", midHistoryCommand ? "1" : "0", tallLatestAnswer ? "1" : "0"])
    }

    /// The rows a query of the conversation store returns, as the macOS `conversationRows`.
    func storedConversationRows(_ sql: String) throws -> [[String?]] {
        let script = """
            import json, sqlite3, sys
            db = sqlite3.connect(sys.argv[1], timeout=30)
            rows = db.execute(sys.argv[2]).fetchall()
            print(json.dumps([[None if v is None else (v.decode() if isinstance(v, bytes) else str(v)) for v in row] for row in rows]))
            """
        let output = try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, sql])
        return try unwrap(try JSONSerialization.jsonObject(with: output) as? [[Any]]).map { $0.map { $0 as? String } }
    }

    /// Runs statements against the conversation store, as the macOS `conversationExecute`.
    func storedConversationExecute(_ sql: String) throws {
        let script = """
            import sqlite3, sys
            db = sqlite3.connect(sys.argv[1], timeout=30)
            db.executescript(sys.argv[2])
            db.commit()
            """
        try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, sql])
    }

    /// The transcript row's identifier for a history message, as the macOS `transcriptRow(for:)`.
    func transcriptRowID(for message: [String: Any]) throws -> String {
        let isAutomatic = (message["role"] as? String) == "user"
            && ((message["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:")
        let prefix = isAutomatic ? "playhouse-message-" : ((message["role"] as? String) == "assistant" ? "assistant-message-" : "user-message-")
        return prefix + (try unwrap(message["id"] as? String, "message ID"))
    }

    /// The row of the task's newest history message, as the macOS `latestMessageRow(titled:)`.
    func latestMessageRowID(titled title: String) throws -> String {
        let messages = try cli(["conversation", "history", try taskID(named: title)])["messages"] as? [[String: Any]] ?? []
        return try transcriptRowID(for: try unwrap(messages.last, "the newest message"))
    }

    /// Scrolls the transcript to its bottom and checks it ends at `lastRowID` with no blank
    /// overscroll, as the macOS `assertTranscriptEndsWithoutOverscroll`.
    func assertTranscriptEndsWithoutOverscroll(questionID: String, lastRowID: String, turnFitsViewport: Bool) throws {
        let view = try waitFor("conversation-scroll-view")
        // A wheel click scrolls about 50 points; the macOS version scrolls 5 × 600.
        try scroll(over: view, clicks: 60)
        var settled: Int?
        _ = try? waitUntil(timeout: .seconds(3)) {
            let bottom = try query(lastRowID)?.bottom
            defer { settled = bottom }
            return bottom != nil && bottom == settled
        }
        let viewport = try waitFor("conversation-scroll-view")
        let row = try unwrap(try query(lastRowID), "The bottom of the transcript should show its last row \(lastRowID).")
        try assert(row.top >= viewport.top - 2 && row.bottom <= viewport.bottom + 2,
                   "The bottom of the transcript should show its last row; row=\(row.bounds), viewport=\(viewport.bounds).")
        if turnFitsViewport {
            let question = try unwrap(try query(questionID), "the newest question")
            try assert(question.top >= viewport.top - 2 && question.top <= viewport.top + 120,
                       "Scrolled to the bottom, a newest turn that fits should keep its question pinned near the top; question=\(question.bounds), viewport=\(viewport.bounds).")
        } else {
            try assert(viewport.bottom - row.bottom <= 100,
                       "Scrolled to the bottom, a turn taller than the viewport should end at its last row instead of opening blank space below; row=\(row.bounds), viewport=\(viewport.bounds).")
        }
    }

    /// Scrolls the transcript up in long strides until every message is rendered, as the macOS
    /// `revealWholeTranscript(step:timeout:)` with a long step.
    @discardableResult
    func revealWholeTranscript(clicks: Int, timeout: Duration) throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        func counts() -> [Int] {
            ((try? query("conversation-scroll-view"))??.value ?? "").split(separator: " ").compactMap { Int($0) }
        }
        while ContinuousClock.now < deadline {
            let current = counts()
            if current.count == 2, current[0] == current[1] { return true }
            guard let view = try query("conversation-scroll-view") else { return false }
            // Fast wheel clicks: each stride only has to reach the oldest rendered message.
            try command("/usr/bin/xdotool", ["mousemove", "--sync", String(view.midX), String(view.midY)])
            try command("/usr/bin/xdotool", ["click", "--repeat", String(clicks), "--delay", "8", "4"])
            // A batch that needs its page read from the store is revealed a moment later.
            _ = try? waitUntil(timeout: .seconds(1)) { counts() != current }
        }
        let current = counts()
        return current.count == 2 && current[0] == current[1]
    }

    /// The number of messages the transcript renders ("Showing latest <n> of <total> messages").
    func renderedMessageCount() -> Int {
        (((try? query("conversation-scroll-view")) ?? nil)?.value ?? "").split(separator: " ").compactMap { Int($0) }.first ?? 0
    }

    /// Narrows the main window to its minimum width, as the macOS `narrowWindowToMinimumWidth`.
    func narrowMainWindowToMinimumWidth() throws {
        let window = try windowBounds()
        try command("/usr/bin/xdotool", ["windowsize", "--sync", try mainWindowID(), "200", String(window[3])], status: nil)
        var previous = try windowBounds()
        try waitUntil(timeout: .seconds(5), "The narrowed window settles") {
            Thread.sleep(forTimeInterval: 0.3)
            let current = try windowBounds()
            defer { previous = current }
            return current == previous && current[2] < window[2]
        }
    }

    /// The subagent row's metadata: its value and its button's label, as the macOS `subagentRowMetadata`.
    func subagentRowMetadata(_ id: String) throws -> String {
        let row = try waitFor(id)
        let button = try queryInside(id, id: "*").first { $0.id != id && !$0.name.isEmpty }
        return [row.value, row.text, button?.name].compactMap { $0 }.joined(separator: "\n")
    }

    /// Checks the robot icon's committed artwork at its expected spots, as the macOS
    /// `assertSubagentIconArtwork`: a white head and face, a blue eye and a dark slate outline.
    func assertSubagentIconArtwork(_ id: String) throws {
        let icon = try waitForStableFrame(id)
        try attach("subagent-icon-artwork-sample", elementID: id)
        let script = """
            import json, sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            def at(fx, fy):
                return image.getpixel((min(w - 1, max(0, int(w * fx))), min(h - 1, max(0, int(h * fy)))))
            def darkest_slate(fx, fy, radius=2):
                cx, cy = int(w * fx), int(h * fy)
                found = [image.getpixel((min(w - 1, max(0, cx + dx)), min(h - 1, max(0, cy + dy))))
                         for dx in range(-radius, radius + 1) for dy in range(-radius, radius + 1)]
                found = [c for c in found if c[2] > c[0] * 1.15]
                return list(min(found, key=max)) if found else None
            print(json.dumps({"head": at(0.5125, 0.2125), "eye": at(0.3625, 0.4875), "face": at(0.5125, 0.5125),
                              "outline": darkest_slate(0.2125, 0.7875)}))
            """
        let output = try command("/usr/bin/python3", ["-c", script] + icon.bounds.map(String.init))
        let colors = try unwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        func rgb(_ key: String) throws -> [Double] {
            try unwrap(colors[key] as? [Int], "the icon's \(key) sample").map { Double($0) / 255 }
        }
        for part in ["head", "face"] {
            try assert(try rgb(part).min() ?? 0 > 0.8, "The robot's \(part) should render white at its expected position: \(try rgb(part)).")
        }
        let eye = try rgb("eye"), outline = try rgb("outline")
        try assert(eye[2] > eye[0] * 1.4, "A blue eye should appear at the expected left-eye position: \(eye).")
        try assert(outline[2] > outline[0] * 1.15, "The lower-left outline should retain the icon's slate color: \(outline).")
        try assert(outline.max() ?? 1 < 0.6, "The lower-left outline should be dark: \(outline).")
    }
}

extension LinuxUIFixture {
    /// The visible element `id` once it shows. Unlike `waitFor`, which waits for two identical
    /// reads, it suits an element whose text changes on every read, as a live duration does.
    func waitForPresence(_ id: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "\(id) should show.") {
            found = try query(id)
            return found != nil
        }
        return try unwrap(found, id)
    }
}

/// Watches the accessibility tree from one long-lived process for an element that may show for
/// only a moment (a one-shot read starts a process and waits seconds, and even a poll of one
/// section waits for the app between its layout passes, longer than the element may show).
final class LinuxAccessibilityWatch {
    private let process = Process()
    private let stopFile: URL
    private let output: URL

    /// Watches for an element `id` added inside the first visible element `inside`.
    init(fixture: LinuxUIFixture, inside: String, id: String) throws {
        let directory = fixture.artifacts.appendingPathComponent("watch-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        stopFile = directory.appendingPathComponent("stop")
        output = directory.appendingPathComponent("matches.txt")
        // GTK reports each accessible it adds (AT-SPI's ChildrenChanged) as it adds it, so the
        // watcher follows what lands inside the container from those reports rather than reading
        // the container again and again: it reads each added subtree, and the container once
        // after each change, for their identifiers.
        let script = """
            import importlib.util, os, sys, time
            spec = importlib.util.spec_from_file_location("accessible_window", sys.argv[1])
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            from gi.repository import Gio, GLib
            stop, pid, inside, identifier = sys.argv[2], int(sys.argv[4]), sys.argv[5], sys.argv[6]
            class Subtree(module.Tree):
                def __init__(self, bus, bus_name, path):
                    self.bus, self.bus_name, self.nodes = bus, bus_name, {}
                    self.root = self.node(path)
                    self.read([self.root])
            bus, bus_name, container, inside_paths, added, reports = module.Bus(), None, None, None, [], 0
            def children_changed(connection, sender, path, interface, member, parameters, *rest):
                detail, _, _, child, *_ = parameters.unpack()
                if detail.startswith("add"):
                    added.append((path, child[1]))
            # Listeners register the events they want, and an application may report only those.
            for arguments in (GLib.Variant("(sass)", ("object:children-changed", [], "")), GLib.Variant("(s)", ("object:children-changed",))):
                try:
                    bus.connection.call_sync("org.a11y.atspi.Registry", "/org/a11y/atspi/registry", "org.a11y.atspi.Registry",
                                             "RegisterEvent", arguments, None, Gio.DBusCallFlags.NONE, 5000, None)
                    break
                except GLib.Error:
                    pass
            context = GLib.MainContext.default()
            with open(sys.argv[3], "w", buffering=1) as out:
                while not os.path.exists(stop):
                    try:
                        if inside_paths is None:
                            bus_name = module.application(bus, pid)
                            if bus_name is None:
                                time.sleep(0.05)
                                continue
                            bus.connection.signal_subscribe(bus_name, "org.a11y.atspi.Event.Object", "ChildrenChanged", None, None,
                                                            Gio.DBusSignalFlags.NONE, children_changed)
                            tree = module.Tree(bus, bus_name)
                            start = module.find_element(tree, tree.root, inside)
                            if start is None:
                                time.sleep(0.05)
                                continue
                            nodes = list(tree.descendants(start))
                            container, inside_paths = start.path, {node.path for node in nodes}
                            out.write("READY at %.2f\\n" % time.monotonic())
                            if any(node.accessible_id == identifier for node in nodes):
                                out.write("MATCH already inside at %.2f\\n" % time.monotonic())
                            continue
                        while context.pending():
                            context.iteration(False)
                        if not added:
                            context.iteration(True)
                            continue
                        batch, added[:] = list(added), []
                        changed = False
                        for parent, child in batch:
                            if parent not in inside_paths:
                                continue
                            reports, changed = reports + 1, True
                            nodes = list((lambda tree: tree.descendants(tree.root))(Subtree(bus, bus_name, child)))
                            inside_paths.update(node.path for node in nodes)
                            if any(node.accessible_id == identifier for node in nodes):
                                out.write("MATCH added inside after %d reports at %.2f\\n" % (reports, time.monotonic()))
                        # A row GTK keeps takes another row's identifier without being added again,
                        # so the container is read once its children have changed, as the app has
                        # just finished the pass that changed them.
                        if changed:
                            nodes = list((lambda tree: tree.descendants(tree.root))(Subtree(bus, bus_name, container)))
                            inside_paths.update(node.path for node in nodes)
                            if any(node.accessible_id == identifier for node in nodes):
                                out.write("MATCH inside after %d reports at %.2f\\n" % (reports, time.monotonic()))
                    except Exception as error:
                        out.write("error %r at %.2f\\n" % (error, time.monotonic()))
                        time.sleep(0.05)
                out.write("stopped after %d reports at %.2f\\n" % (reports, time.monotonic()))
            """
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script, "\(fixture.scripts)/accessible-window.py", stopFile.path, output.path,
                             String(fixture.app.processIdentifier), inside, id]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Whether the watcher has found the container and follows what is added inside it.
    var isReady: Bool {
        ((try? String(contentsOf: output, encoding: .utf8)) ?? "").contains("READY")
    }

    /// Whether the element has been seen inside the container.
    var matched: Bool {
        ((try? String(contentsOf: output, encoding: .utf8)) ?? "").contains("MATCH")
    }

    func stop() {
        try? Data().write(to: stopFile)
        process.waitUntilExit()
    }

    deinit { if process.isRunning { stop() } }
}

extension LinuxUIFixture {
    /// Clicks a disclosure until its value reads `state` ("Expanded" or "Collapsed"): a click
    /// sent while the streaming transcript moves it can land beside it.
    func toggleDisclosure(_ id: String, to state: String) throws {
        for _ in 0..<3 {
            if (try query(id)?.value ?? "").hasPrefix(state) { return }
            try click(waitForStableFrame(id))
            if (try? waitFor(id, timeout: .seconds(4)) { ($0.value ?? "").hasPrefix(state) }) != nil { return }
        }
        throw LinuxUITestFailure(message: "\(id) should read \(state): \(try query(id)?.value ?? "absent")")
    }
}
