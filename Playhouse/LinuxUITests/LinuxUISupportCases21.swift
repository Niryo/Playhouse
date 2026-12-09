import Foundation

// Helpers for the Linux ports of PlayhouseUITests+Cases21.swift and +Cases22.swift.
extension LinuxUIFixture {
    /// Whether `condition` holds within `timeout`, without failing the case, as the macOS
    /// `waitUntil` that returns a Bool (`XCTAssertFalse(waitUntil(...))` checks that something
    /// does not happen for a while).
    func holdsWithin(_ timeout: Duration, _ condition: () throws -> Bool) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            let started = ContinuousClock.now
            if (try? condition()) == true { return true }
            if started >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Whether any visible element in the window shows `text`, as the macOS `app.staticTexts[text].exists`.
    func windowShows(_ text: String) -> Bool {
        ((try? query("*", containing: text)) ?? nil) != nil
    }

    /// Whether the open agent window's transcript shows `text` (macOS `transcriptContains` reads
    /// every static text of the window, so it covers the agent window too).
    func agentWindowContains(_ text: String) -> Bool {
        ((try? queryAll("subagent-conversation-scroll-view")) ?? []).contains { ($0.text ?? "").contains(text) || $0.name.contains(text) }
    }

    /// Types `text` into the composer and presses Send, as the macOS cases' composer click,
    /// `typeText` and Send click.
    func typeAndSend(_ text: String) throws {
        try click(waitFor("message-composer", timeout: .seconds(15)) { $0.enabled })
        try type(text)
        try waitUntil(timeout: .seconds(5), "The composer holds the typed prompt before Send.") { self.composerText() == text }
        try click(waitFor("send-message-button") { $0.enabled })
    }

    /// Goes back to the board, as the macOS cases' Back click and `board-title` wait.
    func backToBoard() throws {
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
    }

    /// Selects a question option by its identifier, as the macOS `selectQuestionOption(identifier:)`.
    func selectQuestionOption(identifier: String) throws {
        _ = try waitFor(identifier, timeout: .seconds(5))
        let option = try waitForStableFrame(identifier)
        try assert(try revealInConversation(identifier), "Question option should be scrolled into the conversation's visible area: \(identifier)")
        try click(try query(identifier) ?? option)
        try waitUntil(timeout: .seconds(3), "Clicking the question option should select it: \(identifier)") {
            try self.query(identifier)?.value == "selected"
        }
    }

    /// Presses the enabled Submit of the question form.
    func submitQuestionAnswers() throws {
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
    }

    /// Whether the fixture marker `executable.<suffix>` exists.
    func markerExists(_ executable: URL, _ suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: executable.path + ".\(suffix)")
    }

    func writeMarker(_ executable: URL, _ suffix: String, _ text: String = "Playhouse test marker.\n") throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: executable.path + ".\(suffix)"), options: .atomic)
    }

    /// The conversation's fresh history, read through the CLI with `executable` as the provider.
    func conversationHistory(_ taskID: String, provider executable: [String: String] = [:]) throws -> [String: Any] {
        try unwrap(try runCLI(["conversation", "history", taskID], extraEnvironment: executable)["result"] as? [String: Any], "history")
    }

    /// The task's status, or nil when the read fails.
    func taskStatus(_ taskID: String) -> String? {
        (try? taskRecord(id: taskID))??["status"] as? String
    }

    /// Seconds from the task's latest accepted send to the last provider turn that ended after
    /// it, from the daemon's diagnostics (to the second): how long the send held its turns open.
    func sendSettledSeconds(taskID: String) throws -> TimeInterval {
        let formatter = ISO8601DateFormatter()
        let events = try diagnosticEvents()
        let accepted = try unwrap(events.lastIndex {
            $0["event"] as? String == "conversation.send.accepted" && ($0["taskID"] as? String)?.uppercased() == taskID.uppercased()
        }, "the send's accepted event")
        let start = try unwrap((events[accepted]["timestamp"] as? String).flatMap(formatter.date(from:)), "the send's time")
        let ended = try unwrap(events[accepted...].last {
            ($0["event"] as? String ?? "").hasSuffix(".turn.ended")
        }.flatMap { ($0["timestamp"] as? String).flatMap(formatter.date(from:)) }, "a turn that ended after the send")
        return ended.timeIntervalSince(start)
    }

    /// Opens the latest turn's collapsed Worked for, as the macOS `expandLatestWorkedFor`.
    func expandLatestWorkedFor() -> Bool {
        guard holdsWithin(.seconds(15), {
            guard let disclosure = try self.query("codex-activity-disclosure") else { return false }
            return disclosure.label.hasPrefix("Worked for") || disclosure.name.hasPrefix("Worked for")
        }) else { return false }
        if (((try? query("codex-activity-disclosure")) ?? nil)?.value ?? "").hasPrefix("Collapsed") {
            guard (try? revealInConversation("codex-activity-disclosure")) == true,
                  let disclosure = (try? query("codex-activity-disclosure")) ?? nil else { return false }
            try? click(disclosure)
        }
        return holdsWithin(.seconds(5)) { try self.query("codex-activity-details") != nil }
    }

    /// Opens a settled turn's work, as the macOS `expandActivityDetails`.
    func expandActivityDetails(timeout: Duration = .seconds(10)) -> Bool {
        guard ((try? query("codex-activity-disclosure")) ?? nil) != nil,
              (try? revealInConversation("codex-activity-disclosure")) == true else { return false }
        return holdsWithin(timeout) {
            guard let control = try self.query("codex-activity-disclosure") else { return false }
            let value = control.value ?? ""
            if value.hasPrefix("Expanded") { return true }
            if value.hasPrefix("Collapsed") {
                try self.click(control)
                Thread.sleep(forTimeInterval: 0.5)
            }
            return (try self.query("codex-activity-disclosure")?.value ?? "").hasPrefix("Expanded")
        }
    }

    /// Clicks a collapsed Worked for open, at most `attempts` times over the case, so a section
    /// that folds while the turn settles is opened again but a slow toggle is not clicked shut.
    func expandCollapsedWorkedFor(attempts: inout Int, limit: Int = 3) throws {
        guard attempts < limit, let disclosure = try query("codex-activity-disclosure"),
              (disclosure.value ?? "").hasPrefix("Collapsed") else { return }
        // The settled transcript can leave the disclosure scrolled under the header.
        if try revealInConversation("codex-activity-disclosure"), let control = try query("codex-activity-disclosure") {
            try click(control)
        }
        attempts += 1
        _ = holdsWithin(.seconds(2)) { (try self.query("codex-activity-disclosure")?.value ?? "").hasPrefix("Expanded") }
    }

    /// Sends a later ordinary turn and checks the nudged turn's call renders inline, as the macOS
    /// `sendLaterTurnAndAssertNudgedCallInline`.
    func sendLaterTurnAndAssertNudgedCallInline(taskID: String, callID: String, visibleTexts: [String]) throws {
        let message = "Thanks, that's all."
        try click(waitFor("message-composer", timeout: .seconds(10)) { $0.enabled })
        try type(message)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(60), "The later ordinary turn should finish with an answer.") {
            let messages = (try? self.conversationHistory(taskID))?["messages"] as? [[String: Any]] ?? []
            guard let user = messages.lastIndex(where: { $0["role"] as? String == "user" && $0["text"] as? String == message }) else { return false }
            let answered = messages[(user + 1)...].contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
            return try answered && self.noTurnIsRunning()
        }
        try assert(try revealWholeTranscript(), "The earlier nudged turn should load as the reader scrolls up.")
        let input = try unwrap(try scrollTranscriptUntilExists("conversation-tool-call-command-\(callID)"),
                               "After a later turn, the nudged turn's call should render inline.")
        try assert([input.label, input.value ?? ""].joined(separator: " ").contains("echo NUDGED CHECK PASSED"),
                   "The inline call should show the nudged turn's exact command: \(input)")
        // Earlier rows render only near the viewport, so each check scans the whole transcript.
        for text in visibleTexts {
            try assert(try transcriptScan { self.transcriptContains(text) }, "A later turn keeps the nudged turn's message: \(text)")
        }
        try assert(try transcriptScan { self.transcriptContains("ended without reporting a task outcome") }, "A later turn keeps the nudge Playhouse sent shown.")
        try assert(!transcriptContains("Playhouse private outcome"), "No placeholder replaces the nudge.")
        let texts = (try conversationHistory(taskID)["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(texts.contains { $0.contains("ended without reporting a task outcome") }, "History after a later turn keeps the nudge shown.")
        try assert(!texts.contains { $0.contains("private outcome") }, "No placeholder replaces the nudge.")
        for text in visibleTexts {
            try assert(texts.contains(text), "History after a later turn keeps: \(text)")
        }
    }

    /// Assistant message bubbles reading exactly `text`, as the macOS `assistantBubbles(labeled:)`
    /// (the bubbles, not the markdown paragraphs inside them).
    func assistantBubbles(labeled text: String) throws -> [AccessibleElement] {
        try queryAll("assistant-message-*", containing: text).filter {
            ($0.label == text || $0.name == text) && !($0.id ?? "").hasSuffix("-paragraph") && $0.width > 0
        }
    }

    /// A steered message reads in order: the turn's work and the answer before it sit above its
    /// bubble, and what the turn did after it sits below, as the macOS `assertSteerFollowsEarlierWork`.
    func assertSteerFollowsEarlierWork(_ steer: String, earlierAnswer: String?, laterAnswer: String, state: String) throws {
        var bubble: AccessibleElement?, later: AccessibleElement?, work: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The steer, the answer after it, and the turn's work are all shown \(state).") {
            bubble = try self.transcriptMessage(steer)
            later = try self.transcriptMessage(laterAnswer)
            work = try self.query("codex-activity-disclosure")
            return bubble != nil && later != nil && work != nil
        }
        try assert(try unwrap(work).bottom <= (try unwrap(bubble)).top,
                   "The work the turn did before the steer stays above the steered message \(state).")
        if let earlierAnswer {
            var earlier: AccessibleElement?
            try waitUntil(timeout: .seconds(10), "The answer given before the steer is shown \(state).") {
                earlier = try self.transcriptMessage(earlierAnswer)
                return earlier != nil
            }
            try assert(try unwrap(earlier).bottom <= (try unwrap(bubble)).top, "The answer given before the steer stays above it \(state).")
            try assert(try assistantBubbles(labeled: earlierAnswer).count == 1, "The answer given before the steer is shown once \(state).")
        }
        try assert(try unwrap(bubble).bottom <= (try unwrap(later)).top, "What the turn said after the steer renders below it \(state).")
    }

    /// The height and line count Pango gives `text` wrapped at `width` pixels in the default
    /// sans-serif face at `size` pixels, to tell how a GTK label laid it out.
    func renderedTextLayout(_ text: String, size: Double, width: Int) throws -> (height: Int, lines: Int) {
        let script = """
            import sys, gi
            gi.require_version('Pango', '1.0')
            gi.require_version('PangoCairo', '1.0')
            from gi.repository import Pango, PangoCairo
            context = PangoCairo.FontMap.get_default().create_context()
            context.set_round_glyph_positions(False)
            layout = Pango.Layout.new(context)
            font = Pango.FontDescription.from_string('Sans')
            font.set_absolute_size(float(sys.argv[2]) * Pango.SCALE)
            layout.set_font_description(font)
            layout.set_wrap(Pango.WrapMode.WORD_CHAR)
            layout.set_width(int(sys.argv[3]) * Pango.SCALE)
            layout.set_text(sys.argv[1], -1)
            print(layout.get_pixel_extents()[1].height, layout.get_line_count())
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, text, String(size), String(width)]), as: UTF8.self)
        let parts = output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard parts.count == 2 else { throw LinuxUITestFailure(message: "Pango gave no layout: \(output)") }
        return (parts[0], parts[1])
    }

    /// The task's stored conversation state, as the macOS `conversationState` (read with Python's
    /// sqlite3 module, since the image has no sqlite3 shell).
    func conversationState(_ taskID: String) throws -> [String: Any]? {
        let store = dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path
        guard FileManager.default.fileExists(atPath: store) else { return nil }
        let script = """
        import sqlite3, sys
        c = sqlite3.connect(sys.argv[1], timeout=10)
        row = c.execute("SELECT payload FROM conversation_state WHERE task_id = ?", (sys.argv[2],)).fetchone()
        sys.stdout.write(row[0] if row else "")
        """
        let data = try command("/usr/bin/python3", ["-c", script, store, taskID.uppercased()])
        guard !data.isEmpty else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Replaces the task's stored conversation state, as the macOS `writeConversationState`.
    func writeConversationState(_ taskID: String, _ state: [String: Any]) throws {
        let store = dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: state), as: UTF8.self)
        let script = """
        import sqlite3, sys
        c = sqlite3.connect(sys.argv[1], timeout=10)
        c.execute("INSERT INTO conversation_state (task_id, payload) VALUES (?, ?) ON CONFLICT(task_id) DO UPDATE SET payload = excluded.payload", (sys.argv[2], sys.argv[3]))
        c.commit()
        c.close()
        """
        try command("/usr/bin/python3", ["-c", script, store, taskID.uppercased(), payload])
    }
}
