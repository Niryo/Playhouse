import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases11.swift.
extension LinuxUIFixture {
    // case-contract: test_composer_draft_autosaves_during_active_turn | Composer text typed while the agent responds is autosaved as an unsent draft together with its attached image, without ending the turn's submitted prompt or changing its status, and malformed draft images fail validation without changing the draft. A follow-up queued from elsewhere and dispatched after the turn does not replace the draft, which stays saved after the turn ends and is restored to the composer with its image after navigating away and after an app restart. Text steered or queued from the composer leaves the saved draft and does not reappear after the turn, and sending the draft clears it, its images leaving once the turn starts. A submitted prompt whose turn never started returns to the composer with its images, together with the draft typed after it. Draft clears record previous and stored byte counts without draft content, and revision-guarded composer clears correlate the queue handoff with the store write.
    func test_composer_draft_autosaves_during_active_turn() throws {
        let sharedFixture = fixture.root.appendingPathComponent("codex-fixture-draft-serial-success-wait")
        try assert(FileManager.default.isExecutableFile(atPath: sharedFixture.path), "The draft active-turn fixture should be prepared as an executable by the UI runner.")
        for suffix in ["resolve-ready", "resolve-continue", "serial-first-turn", "serial-second-turn-started", "history", "reject-next-steer"] {
            try? FileManager.default.removeItem(atPath: sharedFixture.path + ".\(suffix)")
        }
        codexFixtureExecutable = sharedFixture.path
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Draft beside an active turn"
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        let taskID = try taskID(named: title)
        try openTask(named: title)
        _ = try waitFor("model-prompt", timeout: .seconds(15))
        let composer = try waitFor("message-composer", timeout: .seconds(15))
        func composerValue() -> String? { (try? query("message-composer"))??.text }
        func savedPrompt() -> String? { (try? taskRecord(id: taskID))??["savedPrompt"] as? String }
        let firstPrompt = "Start the turn the draft is typed beside."
        let steeredText = "Steer this into the running turn."
        let queuedText = "Queue this follow-up for after the turn."
        let typedDraft = "Typed while the agent responds; keep me after the turn."
        try click(composer)
        try keys("ctrl+a")
        try keys("BackSpace")
        try type(firstPrompt)
        try click(waitFor("send-message-button"))
        let ready = sharedFixture.path + ".resolve-ready"
        let release = URL(fileURLWithPath: sharedFixture.path + ".resolve-continue")
        try waitUntil(timeout: .seconds(15), "The fixture should hold the turn active while the draft is typed.") { self.fileExists(ready) }
        defer { try? Data("release\n".utf8).write(to: release) }

        // Steered and queued text leaves the composer and the saved draft at once.
        try click(waitFor("message-composer"))
        try type(steeredText)
        try waitUntil(timeout: .seconds(10), "Text typed during a turn should autosave.") { savedPrompt() == steeredText }
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(10), "Ctrl-Return should steer the running turn.") { try self.transcriptMessage(steeredText) != nil }
        try waitUntil(timeout: .seconds(10), "Steering clears the composer.") { composerValue() == "" }
        try waitUntil(timeout: .seconds(10), "A steered draft should leave the saved draft.") { savedPrompt() == nil }
        try type(queuedText)
        try waitUntil(timeout: .seconds(10), "The draft should persist before queueing.") { savedPrompt() == queuedText }
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(10), "Queue should save the follow-up and clear the composer.") { composerValue() == "" }
        try waitUntil(timeout: .seconds(10), "A queued draft should leave the saved draft.") { savedPrompt() == nil }

        let diagnostics = dataDirectory.appendingPathComponent("Diagnostics.jsonl")
        func recordsQueuedClear() -> Bool {
            guard let log = try? String(contentsOf: diagnostics, encoding: .utf8) else { return false }
            let entries = log.split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String]
            }.filter { $0["taskID"] == taskID }
            guard let write = entries.last(where: {
                $0["event"] == "composer.draft" && $0["action"] == "write_requested" && $0["origin"] == "queue_accepted"
            }), let revision = write["writeRevision"], let expected = write["expectedRevision"] else { return false }
            return entries.contains {
                $0["event"] == "task.draft.write.succeeded" && $0["writeRevision"] == revision
                    && $0["previousRevision"] == expected && $0["storedDraftBytes"] == "0"
                    && $0["previousDraftBytes"] == String(queuedText.utf8.count)
                    && !$0.values.contains(where: { $0.contains(queuedText) })
            } && !write.values.contains(where: { $0.contains(queuedText) })
        }
        try waitUntil(timeout: .seconds(10), "The metadata-only write trace links the queue handoff to the stored clear.") { recordsQueuedClear() }

        let png = Self.onePixelPNG
        try setClipboardPNG(png)
        try type(typedDraft)
        try keys("ctrl+v")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Text and image typed while the agent responds should autosave together.") {
            guard let record = try self.taskRecord(id: taskID) else { return false }
            return record["savedPrompt"] as? String == typedDraft
                && record["hasUnsentDraft"] as? Bool == true
                && (record["draftImageDataURLs"] as? [String])?.count == 1
        }
        let running = try unwrap(try taskRecord(id: taskID))
        try assert(running["status"] as? String == "In Progress", "Autosaving a draft must not change the running task's status.")
        try assert(running["pendingSubmittedPrompt"] as? String == firstPrompt, "Autosaving a draft must not end the turn's submitted prompt.")
        let invalidImage = dataDirectory.appendingPathComponent("invalid-draft.png")
        try Data("not an image".utf8).write(to: invalidImage)
        try assertCLIError(try runCLI(["task", "draft", taskID, "--text", "Bad image", "--image", invalidImage.path], expectedStatus: 2), code: "invalid_argument")
        let validImage = dataDirectory.appendingPathComponent("valid-draft.png")
        try png.write(to: validImage)
        let excessImages = Array(repeating: ["--image", validImage.path], count: 9).flatMap { $0 }
        try assertCLIError(try runCLI(["task", "draft", taskID, "--text", "Too many images"] + excessImages, expectedStatus: 2), code: "invalid_argument")
        try assert(savedPrompt() == typedDraft, "A rejected draft must leave the saved draft unchanged.")
        try attach("Draft and image typed while the agent responds")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: title)
        try waitUntil(timeout: .seconds(10), "Reopening during the turn should restore the draft typed beside it.") { composerValue() == typedDraft }
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        // Leaving right after typing, before the autosave delay, must still save the text.
        let fullDraft = typedDraft + " Added just before leaving."
        try click(waitFor("message-composer"))
        try keys("ctrl+End")
        try type(" Added just before leaving.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Going back mid-turn should save text typed just before leaving.") { savedPrompt() == fullDraft }
        try openTask(named: title)
        try waitUntil(timeout: .seconds(10), "Reopening should restore text typed just before leaving.") { composerValue() == fullDraft }

        // The turn ends and the queued follow-up dispatches while the task is closed.
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try Data("release\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(30), "The turn and its queued follow-up should finish.") {
            guard let record = try self.taskRecord(id: taskID) else { return false }
            let queue = (try? self.runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]]) ?? nil
            return record["status"] as? String != "In Progress" && record["pendingSubmittedPrompt"] == nil && queue?.isEmpty == true
        }
        let settled = try unwrap(try taskRecord(id: taskID))
        try assert(settled["savedPrompt"] as? String == fullDraft, "A dispatched follow-up must not replace the unsent draft.")
        try assert((settled["draftImageDataURLs"] as? [String])?.count == 1, "The draft keeps its image after the turn.")
        try openTask(named: title)
        try waitUntil(timeout: .seconds(15), "The queued follow-up should have run as its own turn.") { try self.transcriptMessage(queuedText) != nil }
        try waitUntil(timeout: .seconds(10), "Reopening after the turn must restore the draft, not an empty or steered one.") { composerValue() == fullDraft }
        try assert(try query("pending-chat-images") != nil, "Reopening after the turn should restore the draft image.")
        try attach("Draft restored after the turn ends")

        terminateApp()
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try waitUntil(timeout: .seconds(15), "The draft typed during the turn should survive an app restart.") { composerValue() == fullDraft }
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try attach("Draft restored after restarting the app")

        try click(waitFor("send-message-button", timeout: .seconds(10)) { $0.enabled })
        try waitUntil(timeout: .seconds(15), "Sending should deliver the restored draft.") { try self.transcriptMessage(fullDraft) != nil }
        try waitUntil(timeout: .seconds(15), "Sending the draft should clear the saved draft.") {
            guard let record = try self.taskRecord(id: taskID) else { return false }
            return record["hasUnsentDraft"] as? Bool == false && (record["draftImageDataURLs"] as? [String])?.isEmpty == true
        }
        try waitUntil(timeout: .seconds(30), "The sent draft's turn ends.") { (try self.taskRecord(id: taskID)?["status"] as? String) != "In Progress" }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: title)
        try waitUntil(timeout: .seconds(15), "The sent draft shows in the transcript.") { try self.transcriptMessage(fullDraft) != nil }
        try assert(composerValue() == "", "A sent draft must not return to the composer.")
        try assert(try query("pending-chat-images") == nil, "A sent draft image must not return to the composer.")
        try attach("Sent draft leaves the composer empty")

        // An image-only send leaves the composer and the saved draft too.
        try setClipboardPNG(png)
        try click(waitFor("message-composer"))
        try keys("ctrl+v")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "An attached image should autosave.") {
            (try self.taskRecord(id: taskID)?["draftImageDataURLs"] as? [String])?.count == 1
        }
        try click(waitFor("send-message-button", timeout: .seconds(10)) { $0.enabled })
        try waitUntil(timeout: .seconds(30), "An image-only send should clear its image from the saved draft.") {
            guard let record = try self.taskRecord(id: taskID) else { return false }
            return record["hasUnsentDraft"] as? Bool == false && (record["draftImageDataURLs"] as? [String])?.isEmpty == true
                && record["status"] as? String != "In Progress"
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: title)
        // The reopened transcript pins the latest turn, the image-only send.
        _ = try waitFor("chat-image-*", timeout: .seconds(15))
        try assert(composerValue() == "", "An image-only send leaves the composer empty.")
        try assert(try query("pending-chat-images") == nil, "A sent image-only draft must not return to the composer.")

        let neverStarted = "Draft beside a turn that never started"
        try createTaskFixture(title: neverStarted, roots: [fixture.primary.path])
        let neverStartedID = try self.taskID(named: neverStarted)
        let submitted = "Submitted before Playhouse restarted."
        let laterDraft = "Typed after sending, before the restart."
        _ = try runCLI(["task", "prompt", neverStartedID, "--text", submitted, "--status", "In Progress", "--submitted", "true"], extraEnvironment: Self.submitWithoutTurn)
        _ = try runCLI(["task", "draft", neverStartedID, "--text", laterDraft])
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: neverStarted)
        try waitUntil(timeout: .seconds(15), "A prompt whose turn never started should return to the composer with the draft typed after it.") {
            composerValue() == submitted + "\n\n" + laterDraft
        }
        try assert(try taskRecord(id: neverStartedID)?["status"] as? String == "Waiting Response", "The never-started prompt's task waits for a response")
        try assert(try transcriptMessage(submitted) == nil, "A never-started prompt returns as a draft, not as a sent message.")
        try assert(try query("pause-response-button") == nil, "A recovered never-started prompt leaves no turn running.")
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.enabled }
        try attach("Never-started prompt returns with the later draft")

        let neverStartedImage = "Image prompt whose turn never started"
        try createTaskFixture(title: neverStartedImage, roots: [fixture.primary.path])
        let neverStartedImageID = try self.taskID(named: neverStartedImage)
        _ = try runCLI(["task", "prompt", neverStartedImageID, "--text", submitted, "--image", validImage.path, "--status", "In Progress", "--submitted", "true"], extraEnvironment: Self.submitWithoutTurn)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: neverStartedImage)
        try waitUntil(timeout: .seconds(15), "A never-started prompt should return to the composer.") { composerValue() == submitted }
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try assert(try transcriptMessage(submitted) == nil, "A never-started prompt returns as a draft, not as a sent message.")
        try assert(try query("pause-response-button") == nil, "A recovered never-started prompt leaves no turn running.")
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.enabled }
        try attach("Never-started prompt returns with its image")
    }

    // case-contract: test_entering_goal_mode_keeps_composer_draft | Entering and leaving Goal mode never discards the composer draft, on both providers that support goals (Codex and Claude). Through the CLI, a saved draft with its image stays the task's unsent draft after /goal runs through slash-commands, whose only effect is turning goal mode on and removing the typed command, and after reading the task's goal, and setting a goal from the kept draft makes it the objective (Codex reads it back; Claude receives it as its /goal command). In the window, a typed draft stays in the composer with its exact text and stays the saved task draft while the Goal button turns goal entry on, after it turns goal entry off again, after typing /goal after the draft, which removes only the typed command, when plan mode takes over from goal entry, and after reopening the task; sending it from goal entry makes it the goal's objective and clears the composer and the saved draft.
    func test_entering_goal_mode_keeps_composer_draft() throws {
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-goal-draft")
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-goal-success").path
        try FileManager.default.createDirectory(at: dataDirectory.appendingPathComponent("codex-home"), withIntermediateDirectories: true)
        try launchApp(defaultParent: fixture.parent.path)
        /// The objectives of the /goal commands the Claude fixture received.
        func claudeGoalCommands() -> [String] {
            let history = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: claude.path + ".history")))) as? [String: Any]
            return ((history?["turns"] as? [[String: Any]]) ?? []).compactMap { $0["goalCommand"] as? String }
        }
        let draft = "Keep this unsent draft: refactor the parser and cover its edge cases."
        for (provider, label) in [("codex", "Codex"), ("claude", "Claude")] {
            let title = "\(label) goal draft"
            let created = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.",
                                   "--root", fixture.primary.path, "--provider", provider])
            let taskID = try unwrap(created["id"] as? String)
            try openTask(named: title)
            _ = try waitFor("message-composer", timeout: .seconds(15))
            _ = try waitFor("conversation-goal-button", timeout: .seconds(10))
            try click(waitFor("message-composer"))
            try keys("ctrl+a", "BackSpace")
            try type(draft)
            func savedDraft() -> String? { (try? taskRecord(id: taskID)?["savedPrompt"] as? String) ?? nil }
            func hasUnsentDraft() -> Bool { ((try? taskRecord(id: taskID)?["hasUnsentDraft"] as? Bool) ?? nil) == true }
            try waitUntil("\(label): the typed draft is autosaved.") { savedDraft() == draft && hasUnsentDraft() }
            /// The composer shows `text` and the saved draft holds it, and both stay so past the autosave delay.
            func assertDraftKept(_ text: String, _ step: String) throws {
                try waitUntil(timeout: .seconds(5), "\(label): \(step) keeps the draft in the composer: \(composerText())") { self.composerText() == text }
                try assertStaysFalse(for: .seconds(2), "\(label): \(step) keeps the saved draft: \(String(describing: savedDraft()))") {
                    self.composerText() != text || savedDraft()?.trimmingCharacters(in: .whitespaces) != draft || !hasUnsentDraft()
                }
            }

            try click(waitFor("conversation-goal-button"))
            try waitUntil(timeout: .seconds(5), "\(label): the Goal button turns goal entry on.") { try self.isModeOn("conversation-goal-button") }
            try assertDraftKept(draft, "Turning goal entry on")
            try assert(try waitFor("send-message-button").enabled, "\(label): the kept draft can be sent as the goal.")
            try attach("\(label): Goal entry on keeps the typed draft")
            try click(waitFor("conversation-goal-button"))
            try waitUntil(timeout: .seconds(5), "\(label): the Goal button turns goal entry off.") { try !self.isModeOn("conversation-goal-button") }
            try assertDraftKept(draft, "Turning goal entry off")
            try attach("\(label): Goal entry off still shows the draft")

            try click(waitFor("message-composer"))
            try keys("ctrl+End")
            try type(" /go")
            try clickSlashRow("slash-command-goal")
            try waitUntil(timeout: .seconds(5), "\(label): choosing /goal turns goal entry on.") { try self.isModeOn("conversation-goal-button") }
            try assertDraftKept(draft + " ", "Choosing /goal")
            try attach("\(label): /goal removes only the typed command")

            try click(waitFor("conversation-plan-button"))
            try waitUntil(timeout: .seconds(5), "\(label): plan mode takes over from goal entry.") {
                try self.isModeOn("conversation-plan-button") && !self.isModeOn("conversation-goal-button")
            }
            try assertDraftKept(draft + " ", "Plan mode taking over")
            try click(waitFor("conversation-plan-button"))
            try waitUntil(timeout: .seconds(5), "\(label): plan mode turns off.") { try !self.isModeOn("conversation-plan-button") }

            try click(waitFor("back-to-board-button"))
            _ = try waitFor("board-title", timeout: .seconds(10))
            try openTask(named: title)
            try waitUntil(timeout: .seconds(15), "\(label): reopening the task restores the kept draft: \(composerText())") {
                self.composerText().trimmingCharacters(in: .whitespaces) == draft
            }
            try assert(savedDraft()?.trimmingCharacters(in: .whitespaces) == draft && hasUnsentDraft(), "\(label): the reopened task keeps its saved draft.")

            // Sent from goal entry, the kept draft is the goal's objective and leaves the composer.
            try click(waitFor("conversation-goal-button"))
            try waitUntil(timeout: .seconds(5), "\(label): goal entry turns on again.") { try self.isModeOn("conversation-goal-button") }
            try click(waitFor("send-message-button") { $0.enabled })
            if provider == "codex" {
                try waitUntil(timeout: .seconds(20), "Codex: the kept draft becomes the goal's objective.") {
                    ((try? self.runCLI(["conversation", "goal", taskID, "get"])["result"] as? [String: Any])?["objective"] as? String) == draft
                }
            } else {
                try waitUntil(timeout: .seconds(30), "Claude: the kept draft is sent as /goal with it as the objective.") { claudeGoalCommands().contains(draft) }
            }
            try waitUntil(timeout: .seconds(15), "\(label): the sent goal leaves the composer and the saved draft: \(composerText())") {
                self.composerText().isEmpty && !hasUnsentDraft()
            }
            try attach("\(label): the kept draft was sent as the goal")
            try click(waitFor("back-to-board-button"))
            _ = try waitFor("board-title", timeout: .seconds(10))
        }
    }
    // case-contract: test_conversation_composer_rejects_blank_and_supports_live_turn_controls | Shift+Enter inserts a newline at the caret without sending and Return submits; multiline drafts persist, expand to the editor limit, remain scrollable and editable across reopening, and submitted prompts persist in history. In the UI the transcript's scroller stays hidden while the pointer is over the composer, shows at a subdued opacity only while the transcript is hovered, and hides again when the pointer leaves. As content is typed in short increments through successive wrapped lines after a line break, the newest insertion remains inside the visible composer viewport while its internal document follows the caret without scrolling backward. Typed straight quotes, apostrophes, and double hyphens stay literal rather than being substituted. Blank drafts cannot be sent or stored. Sending requires a configured repository root, while a task with no selected repository can still be sent as standalone. If a submitted prompt has no Codex thread or active send reservation after restart, the task returns to Waiting Response, clears its pending marker, preserves the draft, and returns it to the composer. Sending to an Untitled auto-branch task derives its branch from the generated title or prompt fallback before preparing the worktree and starting the conversation; if it is concurrently renamed while title generation is pending, the custom title determines the auto branch. A standalone Untitled task starts and persists its provider thread while background title generation is still pending. Stop is enabled as soon as the message is sent, while the turn is still launching and not yet interruptible. Diagnostics correlate title generation with the task and thread while excluding prompt and title text. Queued follow-ups persist with task and thread identity, dispatch after a completed turn, and remain visible for explicit retry after interruption.
    func test_conversation_composer_rejects_blank_and_supports_live_turn_controls() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Blank message", roots: [fixture.primary.path])
        let longDraftTaskID = try taskID(named: "Blank message")
        let longDraft = "# Inspect subagents\n" + String(repeating: "Review child activity and preserve the complete result.\n", count: 160)
        _ = try runCLI(["task", "prompt", longDraftTaskID, "--text", longDraft])
        terminateApp()
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Blank message")
        func editor() throws -> AccessibleElement { try waitFor("message-composer") }
        func viewport() throws -> AccessibleElement { try waitFor("message-composer-scroll-view") }
        func editorText() -> String { ((try? query("message-composer")) ?? nil)?.text ?? "" }
        func savedPrompt() -> String? { (try? taskRecord(id: longDraftTaskID))??["savedPrompt"] as? String }
        _ = try waitFor("message-composer", timeout: .seconds(5))
        try assert(!(try queryInside("message-composer-scroll-view", id: "message-composer", role: "text")).isEmpty,
                   "The composer should use a native multiline text area.")
        try waitUntil(timeout: .seconds(5), "The saved long draft should return after restarting: \(editorText().prefix(80))") { editorText() == longDraft }
        // macOS's 12 lines are 205 to 216 points; GTK's font sets a shorter line, so the viewport
        // is checked against 12 of the editor's own lines (a character's height is its line's).
        let lineHeight = try characterBounds("message-composer", offset: 0)[3]
        func showsTwelveLines() throws -> Bool { try viewport().height >= 12 * lineHeight - 2 }
        try waitUntil(timeout: .seconds(5), "Opening a saved long draft must expand to the 12-line viewport immediately, before typing: \((try? viewport().height) ?? -1) for \(lineHeight)-px lines") {
            try showsTwelveLines()
        }
        try assert(try viewport().height <= 12 * lineHeight + 14, "A long draft must not expand the editor beyond its 12-line viewport cap: \(try viewport().height)")
        try attach("Long saved draft expands the native composer")
        // The document's top is its first character's: GTK's text view keeps its own frame.
        func documentTop() throws -> Int { try characterBounds("message-composer", offset: 0)[1] }
        let draftTopPosition = try documentTop()
        try scroll(over: viewport(), clicks: 5)
        _ = try unwrap(try queryInside("message-composer-scroll-view", role: "scroll bar").first, "the composer's own native scrollbar")
        try waitUntil(timeout: .seconds(5), "Scrolling down must reveal later draft content.") { try documentTop() < draftTopPosition - 20 }
        let draftLowerPosition = try documentTop()
        try scroll(over: viewport(), clicks: -3)
        try waitUntil(timeout: .seconds(5), "Scrolling up must reveal earlier draft content.") { try documentTop() > draftLowerPosition + 20 }
        try click(editor())
        try keys("ctrl+End")
        try type("Edited after reopening.")
        let editedDraft = longDraft + "Edited after reopening."
        try waitUntil(timeout: .seconds(5), "The reopened long draft must respond to editing.") { editorText() == editedDraft }
        let documentTopBeforeLineBreak = try documentTop()
        try keys("shift+Return")
        var typedAfterLineBreak = ""
        var previousDocumentTop = documentTopBeforeLineBreak
        // No trailing space: autosave trims the draft, as it does to tell a blank draft apart.
        let wrapText = String(repeating: "First characters stay visible across wrapped lines. ", count: 3).trimmingCharacters(in: .whitespaces)
        let wrapChunks = stride(from: 0, to: wrapText.count, by: 2).map { String(wrapText.dropFirst($0).prefix(2)) }
        for chunk in wrapChunks {
            try type(chunk)
            typedAfterLineBreak += chunk
            try waitUntil(timeout: .seconds(5), "Each increment after a line break must remain present in the composer.") { editorText().hasSuffix(typedAfterLineBreak) }
            let currentDocumentTop = try documentTop()
            let visible = try viewport()
            try assert(currentDocumentTop <= previousDocumentTop + 2, "Typing through successive wrapped lines must not scroll the document back and hide the newest characters.")
            // The newest character's middle, as macOS's document bottom less 5 points.
            let newest = try characterBounds("message-composer", offset: -1)
            let insertionPointY = newest[1] + newest[3] / 2
            try assert(insertionPointY >= visible.top, "The newest insertion must remain below the visible viewport's top edge at every wrap checkpoint.")
            try assert(insertionPointY <= visible.bottom + 2, "The newest insertion must remain inside the visible viewport at every wrap checkpoint.")
            previousDocumentTop = currentDocumentTop
        }
        try assert(previousDocumentTop < documentTopBeforeLineBreak - 20, "The composer's internal document must follow the caret as wrapped content grows.")
        let lineBreakDraft = editedDraft + "\n" + typedAfterLineBreak
        try waitUntil(timeout: .seconds(10), "The line-broken draft autosaves.") { savedPrompt() == lineBreakDraft }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        terminateApp()
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Blank message")
        try waitUntil(timeout: .seconds(5), "The saved draft should return after restarting.") { editorText() == lineBreakDraft }
        try waitUntil(timeout: .seconds(5), "The editor must also expand to its 12-line viewport after restarting with a saved draft.") { try showsTwelveLines() }
        try click(editor())
        try keys("ctrl+a")
        try type("Short")
        try waitUntil(timeout: .seconds(5), "Shortening the draft should shrink the editor.") { try viewport().height < 60 }
        let shortHeight = try viewport().height
        try keys("ctrl+a")
        // Pasted rather than typed: typing 960 characters takes most of the case's time budget.
        try pasteText(String(repeating: "Wrapped text without a newline. ", count: 30), into: editor())
        try waitUntil(timeout: .seconds(5), "Wrapping must grow the editor without explicit newlines.") { try viewport().height > shortHeight + 20 }
        try keys("ctrl+a")
        try keys("BackSpace")
        try waitUntil(timeout: .seconds(10), "Clearing the composer clears the saved draft.") { savedPrompt() == nil }
        let composer = try waitFor("message-composer", timeout: .seconds(10))
        let modelPicker = try waitFor("model-picker-menu", timeout: .seconds(10))
        let modelResult = try cli(["conversation", "models", longDraftTaskID])
        let availableModels = try unwrap(modelResult["models"] as? [[String: Any]], "models")
        let modelLabel = accessibleLabelOrValue(of: modelPicker)
        let selectedModelValue = modelLabel.components(separatedBy: ", effort:").first?
            .replacingOccurrences(of: "Model: ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? modelLabel
        try assert(availableModels.contains(where: {
            selectedModelValue.caseInsensitiveCompare($0["name"] as? String ?? "") == .orderedSame
                || selectedModelValue.caseInsensitiveCompare($0["id"] as? String ?? "") == .orderedSame
        }), "The selected composer model '\(selectedModelValue)' should match an available Codex model: \(availableModels).")
        try assert(try waitFor("send-message-button").enabled == false, "An empty composer can't send.")
        try click(composer)
        // Typed punctuation must reach the draft literally: GTK substitutes nothing, which this checks.
        let literalPunctuation = "Use \"straight\" quotes -- it's literal"
        try type(literalPunctuation)
        try waitUntil(timeout: .seconds(5), "The composer must not substitute smart quotes or dashes for typed punctuation.") { editorText() == literalPunctuation }
        try waitUntil(timeout: .seconds(10), "The saved draft must keep the typed punctuation literal.") { savedPrompt() == literalPunctuation }
        try keys("ctrl+a")
        try keys("BackSpace")
        try waitUntil(timeout: .seconds(5), "The composer clears.") { editorText().isEmpty }
        try type("First line")
        try keys("shift+Return")
        try waitUntil(timeout: .seconds(5), "The composer should reserve the empty caret line immediately after a trailing newline: \(shortHeight) -> \((try? viewport().height) ?? -1)") { try viewport().height > shortHeight }
        try assert(editorText() == "First line\n", "The trailing newline should remain in the editor before text is entered on the next line.")
        try type("Second line")
        try waitUntil(timeout: .seconds(5), "Shift+Enter should add a line without submitting the composer.") { editorText() == "First line\nSecond line" }
        try waitUntil(timeout: .seconds(5), "Two lines grow the composer.") { try viewport().height > shortHeight }
        let twoLineHeight = try viewport().height
        for index in 3...5 {
            try keys("shift+Return")
            try type("Line \(index)")
        }
        try waitUntil(timeout: .seconds(5), "Five lines grow the composer.") { try viewport().height > twoLineHeight }
        let fiveLineHeight = try viewport().height
        for index in 6...9 {
            try keys("shift+Return")
            try type("Line \(index)")
        }
        try waitUntil(timeout: .seconds(5), "The visible composer should grow as a draft gains lines.") { try viewport().height > twoLineHeight }
        try waitUntil(timeout: .seconds(5), "The visible composer should expand beyond the previous five-line limit.") { try viewport().height > fiveLineHeight }
        for index in 10...12 {
            try keys("shift+Return")
            try type("Line \(index)")
        }
        let twelveLineHeight = try viewport().height
        for index in 13...15 {
            try keys("shift+Return")
            try type("Line \(index)")
        }
        let expectedLongDraft = (["First line", "Second line"] + (3...15).map { "Line \($0)" }).joined(separator: "\n")
        try waitUntil(timeout: .seconds(5), "The composer should retain all lines after reaching its scroll limit.") { editorText() == expectedLongDraft }
        try assert(try viewport().height <= twelveLineHeight + 2, "The composer should stop growing at its 12-line limit and scroll the remaining draft.")
        try assert(try query("conversation-scroll-view") != nil, "The transcript should expose its scroll view for reading the full conversation.")
        try assert(try waitFor("send-message-button").enabled, "A draft with text can be sent.")
        try assert((try cli(["conversation", "history", longDraftTaskID])["messages"] as? [Any])?.count == 0, "Adding a line must not send a conversation message.")
        try keys("ctrl+a")
        try type("BeforeAfter")
        try keys("Home")
        for _ in 0..<6 { try keys("Right") }
        try keys("shift+Return")
        try waitUntil(timeout: .seconds(5), "Shift+Return must insert at the caret, not append to the draft.") { editorText() == "Before\nAfter" }
        try assert((try cli(["conversation", "history", longDraftTaskID])["messages"] as? [Any])?.count == 0, "Shift+Return sends nothing.")
        try keys("ctrl+a")
        try type("   ")
        try waitUntil(timeout: .seconds(5), "Whitespace-only messages must not be sent.") { try self.waitFor("send-message-button").enabled == false }

        let taskID = longDraftTaskID
        try assertCLIError(try runCLI(["task", "prompt", taskID, "--text", "Invalid submitted prompt", "--submitted", "true"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["task", "prompt", taskID, "--text", " ", "--status", "In Progress", "--submitted", "true"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["conversation", "send", taskID, "--message", " "], expectedStatus: 2), code: "invalid_argument")
        let history = try cli(["conversation", "history", taskID])
        try assert((history["activities"] as? [Any])?.count == 0, "A rejected send records no activity.")
        try assert((history["messages"] as? [Any])?.count == 0, "A rejected send records no message.")

        terminateApp()
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-title-success-wait").path
        let titleFixtureExecutable = try unwrap(codexFixtureExecutable)
        try launchApp(defaultParent: fixture.parent.path)
        let titleTask = try cli(["task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let titleTaskID = try unwrap(titleTask["id"] as? String)
        try assert(try repositoryRecord(taskID: titleTaskID, repositoryPath: fixture.primary.path)?["branch"] as? String == "auto", "An Untitled task starts on the auto branch.")
        try assert(try repositoryRecord(taskID: titleTaskID, repositoryPath: fixture.primary.path)?["isPending"] as? Bool == true, "The auto worktree waits for the title.")
        try openTask(named: "Untitled task")
        let titleComposer = try waitFor("message-composer", timeout: .seconds(10))
        let titlePrompt = "Transcript entry " + String(repeating: "Readable chat content for scrolling. ", count: 40)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try pasteText(titlePrompt, into: titleComposer) // Typing 1,500 characters exceeds the case budget.
        try keys("Return")
        let titleFixtureReady = titleFixtureExecutable + ".resolve-ready"
        try waitUntil(timeout: .seconds(15), "The title fixture should hold the task in its title-pending state.") { self.fileExists(titleFixtureReady) }
        try assert(try taskRecord(id: titleTaskID)?["title"] as? String == "Generating title…", "The title shows its placeholder while generating.")
        try assert(try taskRecord(id: titleTaskID)?["savedPrompt"] as? String == titlePrompt, "The sent prompt is saved.")
        try assert(try taskRecord(id: titleTaskID)?["pendingSubmittedPrompt"] as? String == titlePrompt, "The sent prompt is pending.")
        let backButton = try waitFor("back-to-board-button", timeout: .seconds(5)) { $0.enabled }
        try click(backButton)
        _ = try waitFor("task-card-\(titleTaskID.uppercased())", timeout: .seconds(10))
        try assert(try taskRecord(id: titleTaskID)?["title"] as? String == "Generating title…", "The board should retain the title placeholder while title generation is pending.")
        try clickTaskCardTitle(taskID: titleTaskID)
        try waitUntil(timeout: .seconds(10), "The active title-pending task should reopen from the board.") {
            try self.query("task-view-title") != nil || self.query("task-title-generating") != nil
        }
        try assert(editorText() == "", "A submitted prompt must not reappear as a draft after returning during title generation.")
        _ = try waitFor("user-message-*", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The submitted prompt should render as exactly one user bubble after reopening.") {
            try self.transcriptBubbles(containing: "Transcript entry").filter { ($0.id ?? "").hasPrefix("user-message-") }.count == 1
        }
        let launchingStop = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(launchingStop.enabled, "Stop must work while the turn is still launching, before Codex has an interruptible turn.")
        try assert(try query("send-message-button") == nil, "A second message must not be sent while the submitted prompt is still active.")
        try Data("continue\n".utf8).write(to: URL(fileURLWithPath: titleFixtureExecutable + ".resolve-continue"))
        try waitUntil(timeout: .seconds(20), "Sending a prompt from an empty task should persist the Codex-generated title.") {
            (try self.taskRecord(id: titleTaskID)?["title"] as? String) == "Generated fixture title"
        }
        try waitUntil(timeout: .seconds(20), "The auto worktree should use the generated task title.") {
            guard let repository = try self.repositoryRecord(taskID: titleTaskID, repositoryPath: self.fixture.primary.path) else { return false }
            return (repository["branch"] as? String)?.hasPrefix("generated-fixture-title") == true && repository["isPending"] as? Bool == false
        }
        let generatedTitleBranch = try unwrap(try repositoryRecord(taskID: titleTaskID, repositoryPath: fixture.primary.path)?["branch"] as? String)
        try runGit(fixture.primary, "show-ref", "--verify", "--quiet", "refs/heads/\(generatedTitleBranch)")
        try waitUntil(timeout: .seconds(10), "The generated title application should be logged.") {
            try self.diagnosticEvents().contains { $0["taskID"] as? String == titleTaskID && $0["event"] as? String == "task.title_apply.succeeded" }
        }
        try assert(try taskRecord(id: titleTaskID)?["savedPrompt"] as? String == titlePrompt, "The prompt stays saved.")
        let titleEvents = try diagnosticEvents().filter { $0["taskID"] as? String == titleTaskID }
        let generationStarted = try unwrap(titleEvents.first { $0["event"] as? String == "task.title_generation.started" }, "title_generation.started")
        let generationSucceeded = try unwrap(titleEvents.first { $0["event"] as? String == "task.title_generation.succeeded" }, "title_generation.succeeded")
        let titleApplied = try unwrap(titleEvents.first { $0["event"] as? String == "task.title_apply.succeeded" }, "title_apply.succeeded")
        try assert(generationStarted["threadID"] as? String == generationSucceeded["threadID"] as? String, "Title generation keeps one thread.")
        try assert((generationStarted["threadID"] as? String)?.isEmpty == false, "Title generation names its thread.")
        try assert((generationSucceeded["threadID"] as? String)?.isEmpty == false, "Title success names its thread.")
        try assert(titleApplied["titleSource"] as? String == "codex", "The title comes from Codex.")
        let serializedTitleEvents = String(decoding: try JSONSerialization.data(withJSONObject: titleEvents), as: UTF8.self)
        try assert(!serializedTitleEvents.contains(titlePrompt), "Title diagnostics must not include conversation text.")
        try assert(!serializedTitleEvents.contains("Generated fixture title"), "Title diagnostics must not include generated title text.")
        // The full long prompt should remain present in conversation history.
        let longPromptMessage = try waitFor("user-message-*", containing: "Transcript entry Readable chat content", timeout: .seconds(10))
        _ = try unwrap(try queryInside("conversation-scroll-view", role: "scroll bar").first, "An overflowing transcript should expose a visible scrollbar.")
        let latestPosition = longPromptMessage.top
        try scroll(over: waitFor("conversation-scroll-view"), clicks: -3)
        try waitUntil(timeout: .seconds(5), "Scrolling up should reveal earlier content in the long message.") {
            (try self.transcriptMessage("Transcript entry Readable chat content")?.top ?? latestPosition) > latestPosition + 20
        }
        let earlierPosition = try unwrap(try transcriptMessage("Transcript entry Readable chat content")).top
        try scroll(over: waitFor("conversation-scroll-view"), clicks: 3)
        try waitUntil(timeout: .seconds(5), "Scrolling down should return to later content in the long message.") {
            (try self.transcriptMessage("Transcript entry Readable chat content")?.top ?? earlierPosition) < earlierPosition - 20
        }
        _ = try assertScrollerRevealsOnlyOnHover("conversation-scroll-view", elsewhere: waitFor("message-composer"), named: "transcript")
        _ = try runCLI(["task", "rename", titleTaskID, "--title", "Generated title success"])
        try click(waitFor("back-to-board-button"))

        terminateApp()
        let activeTitleFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-root-title-success-wait").path
        try? FileManager.default.removeItem(atPath: activeTitleFixtureExecutable)
        try copyFixtureFile(at: URL(fileURLWithPath: titleFixtureExecutable), to: URL(fileURLWithPath: activeTitleFixtureExecutable))
        codexFixtureExecutable = activeTitleFixtureExecutable
        try launchApp(defaultParent: fixture.parent.path)
        let standaloneTitleTask = try cli(["task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let standaloneTitleTaskID = try unwrap(standaloneTitleTask["id"] as? String)
        try openTask(named: "Untitled task")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Persist the provider thread before this background title finishes.")
        try keys("Return")
        let standaloneTitleReady = activeTitleFixtureExecutable + ".resolve-ready"
        try waitUntil(timeout: .seconds(15), "The standalone title fixture should hold background title generation.") { self.fileExists(standaloneTitleReady) }
        try assert(try taskRecord(id: standaloneTitleTaskID)?["title"] as? String == "Generating title…", "The standalone title is generating.")
        try assert(try taskRecord(id: standaloneTitleTaskID)?["codexThreadID"] as? String != nil,
                   "A standalone task should persist its provider thread before background title generation finishes.")
        try Data("continue standalone title\n".utf8).write(to: URL(fileURLWithPath: activeTitleFixtureExecutable + ".resolve-continue"))
        try waitUntil(timeout: .seconds(20), "The standalone title is generated.") {
            (try self.taskRecord(id: standaloneTitleTaskID)?["title"] as? String) == "Generated fixture title"
        }
        try click(waitFor("back-to-board-button"))

        let concurrentTitleTask = try cli(["task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--repo", fixture.secondary.path])
        let concurrentTitleTaskID = try unwrap(concurrentTitleTask["id"] as? String)
        let concurrentTitle = "Concurrent custom branch title"
        let concurrentPrompt = "Use the concurrently selected task title for this worktree."
        let concurrentTitleReady = activeTitleFixtureExecutable + ".resolve-ready"
        let concurrentTitleRelease = URL(fileURLWithPath: activeTitleFixtureExecutable + ".resolve-continue")
        try? FileManager.default.removeItem(atPath: concurrentTitleReady)
        try? FileManager.default.removeItem(at: concurrentTitleRelease)
        try openTask(named: "Untitled task")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(concurrentPrompt)
        try keys("Return")
        try waitUntil(timeout: .seconds(15), "Title generation should remain pending during the concurrent rename.") { self.fileExists(concurrentTitleReady) }
        let renameResult = try cli(["task", "rename", concurrentTitleTaskID, "--title", concurrentTitle])
        try assert(renameResult["title"] as? String == concurrentTitle, "The rename is saved.")
        try Data("continue concurrent rename\n".utf8).write(to: concurrentTitleRelease)
        try waitUntil(timeout: .seconds(20), "A concurrent custom title should determine the prepared auto-worktree branch.") {
            guard let repository = try self.repositoryRecord(taskID: concurrentTitleTaskID, repositoryPath: self.fixture.secondary.path) else { return false }
            return repository["branch"] as? String == "concurrent-custom-branch-title" && repository["isPending"] as? Bool == false
        }
        try assert(try taskRecord(id: concurrentTitleTaskID)?["title"] as? String == concurrentTitle, "The custom title stays.")
        try click(waitFor("back-to-board-button"))

        // The send must end before reaching Codex: its branch-from is deleted while title generation is held.
        try runGit(fixture.primary, "branch", "recovery-base", "HEAD")
        let recoveryTask = try cli([
            "task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
            "--branch-from", "\(fixture.primary.path)=recovery-base",
        ])
        let recoveryTaskID = try unwrap(recoveryTask["id"] as? String)
        try openTask(id: recoveryTaskID)
        let recoveryPrompt = "Recover this prompt after Playhouse closes before Codex starts."
        // The app relaunched with the active title fixture, which holds this send's title generation.
        let recoveryFixtureReady = activeTitleFixtureExecutable + ".resolve-ready"
        try? FileManager.default.removeItem(atPath: recoveryFixtureReady)
        try? FileManager.default.removeItem(atPath: activeTitleFixtureExecutable + ".resolve-continue")
        try click(waitFor("message-composer"))
        try type(recoveryPrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The recovery send's title generation is held.") { self.fileExists(recoveryFixtureReady) }
        try assert(try taskRecord(id: recoveryTaskID)?["codexThreadID"] as? String == nil, "The held send has no Codex thread yet.")
        try assert(try taskRecord(id: recoveryTaskID)?["pendingSubmittedPrompt"] as? String == recoveryPrompt, "The held send's prompt is pending.")
        terminateApp()
        try runGit(fixture.primary, "branch", "-D", "recovery-base")
        try Data("continue recovery\n".utf8).write(to: URL(fileURLWithPath: activeTitleFixtureExecutable + ".resolve-continue"))
        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("task-card-\(recoveryTaskID.uppercased())", timeout: .seconds(10))
        try clickTaskCardTitle(taskID: recoveryTaskID)
        try waitUntil(timeout: .seconds(10), "The recovered task should reopen while its title is still being generated.") {
            try self.query("task-view-title") != nil || self.query("task-title-generating") != nil
        }
        // The daemon restores the send's earlier status when the send ends without reaching Codex.
        try waitUntil(timeout: .seconds(10), "Reopening a task whose send never reached Codex should clear the pending marker and leave the task ready to continue.") {
            guard let record = try self.taskRecord(id: recoveryTaskID) else { return false }
            return ["Waiting Response", "Backlog"].contains(record["status"] as? String ?? "")
                && (record["pendingSubmittedPrompt"] == nil || record["pendingSubmittedPrompt"] is NSNull)
        }
        try waitUntil(timeout: .seconds(10), "A stale submitted prompt should return to the composer for retry. record=\(draftStateSummary(recoveryTaskID))") {
            editorText() == recoveryPrompt
        }
        try assert(try transcriptMessage(recoveryPrompt) == nil, "A turn that never reached Codex should not be shown as a sent message.")

        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-title-failure").path
        terminateApp()
        try launchApp(defaultParent: fixture.parent.path)
        let failureTask = try cli(["task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let failureTaskID = try unwrap(failureTask["id"] as? String)
        try assert(try repositoryRecord(taskID: failureTaskID, repositoryPath: fixture.primary.path)?["branch"] as? String == "auto", "The failure task starts on auto.")
        try openTask(id: failureTaskID)
        let failurePrompt = "Explain how repository setup works for new contributors"
        let rpcFailureCountBeforeSend = try diagnosticEvents().filter {
            $0["event"] as? String == "codex.rpc.response.failed" && $0["errorCode"] as? String == "-32042"
        }.count
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(failurePrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "When title generation fails, the submitted prompt should become the persisted fallback title.") {
            (try self.taskRecord(id: failureTaskID)?["title"] as? String) == failurePrompt
        }
        try waitUntil(timeout: .seconds(20), "A failed title generation should derive the new auto branch from its prompt fallback.") {
            guard let repository = try self.repositoryRecord(taskID: failureTaskID, repositoryPath: self.fixture.primary.path) else { return false }
            return repository["branch"] as? String == "explain-how-repository-setup-works-for-new-contributors" && repository["isPending"] as? Bool == false
        }
        try runGit(fixture.primary, "show-ref", "--verify", "--quiet", "refs/heads/explain-how-repository-setup-works-for-new-contributors")
        try waitUntil(timeout: .seconds(10), "The prompt fallback application should be logged.") {
            try self.diagnosticEvents().contains { $0["taskID"] as? String == failureTaskID && $0["event"] as? String == "task.title_apply.succeeded" }
        }
        try assert(try taskRecord(id: failureTaskID)?["savedPrompt"] as? String == failurePrompt, "The failed-title prompt stays saved.")
        let failureTitleEvents = try diagnosticEvents().filter { $0["taskID"] as? String == failureTaskID }
        let titleGenerationFailure = try unwrap(failureTitleEvents.first { $0["event"] as? String == "task.title_generation.failed" }, "title_generation.failed")
        let fallbackApplied = try unwrap(failureTitleEvents.first { $0["event"] as? String == "task.title_apply.succeeded" }, "fallback title_apply.succeeded")
        try assert(titleGenerationFailure["phase"] as? String == "title-turn", "The failure is in the title turn.")
        try assert((titleGenerationFailure["threadID"] as? String)?.isEmpty == false, "The failure names its thread.")
        try assert((titleGenerationFailure["errorDescription"] as? String)?.contains("Fixture rejected task-title generation.") == true, "The failure says why.")
        let rpcFailures = try diagnosticEvents().filter {
            $0["event"] as? String == "codex.rpc.response.failed" && $0["errorCode"] as? String == "-32042"
        }
        try assert(rpcFailures.count == rpcFailureCountBeforeSend + 1, "The title turn server error should produce one RPC failure diagnostic.")
        let rpcFailure = try unwrap(rpcFailures.last)
        try assert(rpcFailure["errorDescription"] as? String == "Codex returned an RPC error.", "The RPC failure is described generically.")
        try assert(!String(decoding: try JSONSerialization.data(withJSONObject: rpcFailure), as: UTF8.self).contains(failurePrompt),
                   "RPC diagnostics must not store server errors that echo conversation text.")
        try assert(fallbackApplied["titleSource"] as? String == "prompt-fallback", "The title falls back to the prompt.")
        let serializedFailureTitleEvents = String(decoding: try JSONSerialization.data(withJSONObject: failureTitleEvents), as: UTF8.self)
        try assert(!serializedFailureTitleEvents.contains(failurePrompt), "Title diagnostics must not include conversation text.")
        let queuedText = "Follow up after the next turn."
        _ = try runCLI(["conversation", "queue", failureTaskID, "--message", queuedText])
        let reloadedQueue = try runCLI(["conversation", "queue-list", failureTaskID])["result"] as? [[String: Any]]
        try assert(reloadedQueue?.first?["text"] as? String == queuedText, "The queue should persist through a fresh CLI/XPC read.")
        let queuedMessageID = try unwrap(reloadedQueue?.first?["id"] as? String)
        terminateApp()
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(id: failureTaskID)
        let queuedMessageRow = try waitFor("queued-message-text-\(queuedMessageID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: queuedMessageRow) == queuedText || queuedMessageRow.value == queuedText,
                   "The saved queued follow-up should appear after reopening the conversation: \(queuedMessageRow)")
        terminateApp()
        // A plain fixture, never the installed Codex CLI.
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-ui").path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(id: longDraftTaskID)
        try attach("Blank composer leaves send disabled")
    }

    // case-contract: test_codex_stop_interrupts_thinking_turn_and_waits_for_response | Clicking Stop during Codex reasoning immediately moves the task to Waiting Response and sends Codex's turn-scoped turn/interrupt request. The accepted interruption settles the send without changing the task to Blocked, and a fresh CLI/XPC read confirms the status persisted. A fresh `conversation runtime` read from the daemon reports the turn active and interruptible while it thinks, and interrupted but no longer active once the stop settles. The turn's activity section starts expanded and a Thinking spinner is visible while the command runs. The activity section folds back once the stop settles with no final answer. The observed Codex message time survives interruption and reload. In the window Continue replaces Stop at once, before the provider acknowledges the interrupt. The fixture acknowledges Stop while withholding the terminal event. Playhouse settles the turn and allows a provider switch. Diagnostics link Send and Stop to their bridge requests by ID, include outcomes, and omit the submitted text.
    func test_codex_stop_interrupts_thinking_turn_and_waits_for_response() throws {
        try exerciseStopDuringThinking(provider: "codex", title: "Codex stop while thinking")
    }

    // case-contract: test_claude_stop_interrupts_thinking_turn_and_waits_for_response | Clicking Stop during Claude reasoning immediately moves the task to Waiting Response and sends Claude's session-scoped control interrupt. The accepted interruption settles the send without changing the task to Blocked, and a fresh CLI/XPC read confirms the status persisted. A fresh `conversation runtime` read from the daemon reports the turn active and interruptible while it thinks, and interrupted but no longer active once the stop settles. The turn's activity section starts expanded and a Thinking spinner is visible while the command runs. The activity section folds back once the stop settles with no final answer. In the window Continue replaces Stop at once, before the provider acknowledges the interrupt. The fixture acknowledges Stop while withholding the terminal event. Playhouse settles the turn and allows a provider switch. Diagnostics link Send and Stop to their bridge requests by ID, include outcomes, and omit the submitted text.
    func test_claude_stop_interrupts_thinking_turn_and_waits_for_response() throws {
        try exerciseStopDuringThinking(provider: "claude", title: "Claude stop while thinking")
    }

    // case-contract: test_claude_confirms_stop_of_background_process | Stopping a Claude turn with a running background process asks for confirmation. Declining keeps the turn and its process alive. Confirming stops the turn and kills its child even when the child is in a separate process group. A provider switch can then be saved, and a fresh task read keeps the selected provider and Waiting Response status.
    func test_claude_confirms_stop_of_background_process() throws {
        let title = "Claude background stop"
        let task = try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.",
            "--root", fixture.primary.path, "--provider", "claude",
        ])
        let taskID = try unwrap(task["id"] as? String)
        let executable = fixture.root.appendingPathComponent("claude-fixture-ui").path
        let childMarker = executable + ".stop-child"
        try? FileManager.default.removeItem(atPath: childMarker)
        // Two confirmation alerts pass before Stop All; under load they outlast the fixture's default 30 s hold.
        try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: URL(fileURLWithPath: executable + ".interrupt-hold-seconds"))
        claudeFixtureExecutable = executable
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold until stopped with a background process.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The background child starts.") { self.fileExists(childMarker) }
        let pid = try unwrap(Int32(try String(contentsOfFile: childMarker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)), "child pid")
        let stop = try waitFor("pause-response-button", timeout: .seconds(5)) { $0.enabled }
        try click(stop)
        // macOS allows 5 s; the click waits behind the opened transcript's relayout here.
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try attach("Claude background work confirmation")
        try attach("Claude confirmation in context")
        try attach("Claude confirmation choices", elementID: "alert")
        try dismissAlert("Keep Running")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "Keep Running leaves the turn running")
        try assert(kill(pid, 0) == 0 && !isZombie(pid), "Keep Running leaves the background process running")
        try click(waitFor("pause-response-button"))
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try dismissAlert("Stop All")
        try switchProviderAfterStop(taskID: taskID, provider: "codex")
        try waitUntil(timeout: .seconds(5), "Stop All kills the background child.") { kill(pid, 0) != 0 || self.isZombie(pid) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The stopped task waits for a response")
    }

    // case-contract: test_codex_confirms_stop_of_active_background_terminal | A running Codex turn with a background terminal requires confirmation before stopping. Declining keeps the terminal running. Confirming terminates that thread's terminal, settles the turn even if the interrupt is unanswered, and allows a switch to Claude while the shared Codex server stays alive.
    func test_codex_confirms_stop_of_active_background_terminal() throws {
        let title = "Codex active background stop"
        let task = try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.",
            "--root", fixture.primary.path, "--provider", "codex",
        ])
        let taskID = try unwrap(task["id"] as? String)
        let executable = fixture.root.appendingPathComponent("codex-fixture-hold-interrupt").path
        for suffix in ["interrupt-ready", "interrupt-received", "background-state", "history"] {
            try? FileManager.default.removeItem(atPath: "\(executable).\(suffix)")
        }
        let backgroundState = URL(fileURLWithPath: executable + ".background-state")
        func terminalState() -> [String: Any] {
            guard let data = try? Data(contentsOf: backgroundState) else { return [:] }
            return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        }
        codexFixtureExecutable = executable
        claudeFixtureExecutable = fixture.root.appendingPathComponent("claude-fixture-ui").path
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold until stopped with a Codex background command.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "Stop is offered while the background command runs.") {
            (try self.query("pause-response-button"))?.enabled == true && (terminalState()["running"] as? [String: Any])?.count == 1
        }
        let server = try unwrap(agentManifests().first {
            $0.kind == "codex" && agentIsAlive($0.manifest["process"] as? [String: Any])
        }?.manifest["process"] as? [String: Any], "codex server")
        try click(waitFor("pause-response-button"))
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try dismissAlert("Keep Running")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "Keep Running leaves the turn running")
        try assert((terminalState()["running"] as? [String: Any])?.count == 1, "Keep Running leaves the terminal running")
        try click(waitFor("pause-response-button"))
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try attach("Stop confirmation with a live Codex turn")
        try attach("Codex active turn confirmation choices", elementID: "alert")
        try dismissAlert("Stop All")
        try switchProviderAfterStop(taskID: taskID, provider: "claude")
        try assert(terminalState()["terminated"] as? [String] == ["49264"], "Stop All terminates the thread's terminal: \(terminalState())")
        try assert(agentIsAlive(server), "The same shared Codex server stays alive.")
    }

    // case-contract: test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle | The bridge daemon starts on the first request, exactly once even when callers race to start it, serves later requests from the same process, and stays alive while any connection (such as a window's runtime or CPU usage watcher) is open. A watcher receives the daemon's runtime snapshots as a turn starts and stops, and the daemon exits by itself once the last connection closes and no request is running; the next request starts a fresh daemon on demand without any manual step.
    func test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle() throws {
        // Its own daemon, separate from the one the UI runner keeps alive for every case.
        let service = "\(sharedBridgeServiceName).lifecycle-\(UUID().uuidString.prefix(8))"
        let graceEnvironment = [
            "PLAYHOUSE_BRIDGE_SERVICE_NAME": service,
            "PLAYHOUSE_BRIDGE_IDLE_GRACE_SECONDS": "3",
        ]
        let executable = fixture.root.appendingPathComponent("codex-fixture-hold-interrupt").path
        codexFixtureExecutable = executable
        let ready = executable + ".interrupt-ready"
        let received = executable + ".interrupt-received"
        let release = URL(fileURLWithPath: executable + ".interrupt-release")
        for marker in [ready, received, release.path] { try? FileManager.default.removeItem(atPath: marker) }
        func daemonPID() throws -> Int {
            try unwrap(try cli(["status"], extraEnvironment: graceEnvironment)["processID"] as? Int, "daemon pid")
        }
        func isRunning(_ pid: Int) -> Bool { kill(pid_t(pid), 0) == 0 && !isZombie(pid_t(pid)) }

        // The open window is a watcher: it starts the daemon and keeps it alive.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: graceEnvironment)
        let task = try cli([
            "task", "create", "--title", "Daemon watcher", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ], extraEnvironment: graceEnvironment)
        let taskID = try unwrap(task["id"] as? String)
        let firstPID = try daemonPID()
        try assert(isRunning(firstPID), "The window's first request should have started a daemon.")
        // The window sends several requests at once on launch; racing to start the daemon, they start exactly one.
        let started = try daemonLogProcessIDs(service: service)
        try assert(started == [firstPID], "Only one daemon should have been started: \(started)")
        try assert(try daemonPID() == firstPID, "Later requests should reuse the running daemon.")
        Thread.sleep(forTimeInterval: 4.5)
        try assert(isRunning(firstPID), "An open window keeps the daemon alive past its idle grace.")
        try assert(try daemonPID() == firstPID, "The daemon stays the same past its idle grace.")
        let idle = try cli(["conversation", "runtime"], extraEnvironment: graceEnvironment)
        try assert(idle["activeThreadIDs"] as? [String] == [], "A daemon with no turns reports nothing active.")

        // The window sees the daemon's turn start and stop.
        try openTask(named: "Daemon watcher")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold until stopped.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The held turn should be thinking.") { self.fileExists(ready) }
        let threadID = try unwrap(try cli(["task", "get", taskID], extraEnvironment: graceEnvironment)["codexThreadID"] as? String, "thread")
        let running = try cli(["conversation", "runtime"], extraEnvironment: graceEnvironment)
        try assert((running["activeThreadIDs"] as? [String] ?? []).contains(threadID), "The runtime reports the turn active.")
        try assert((running["interruptibleThreadIDs"] as? [String] ?? []).contains(threadID), "The runtime reports the turn interruptible.")
        _ = try waitFor("pause-response-button", timeout: .seconds(15)) { $0.enabled }
        _ = try cli(["conversation", "stop", taskID], extraEnvironment: graceEnvironment)
        try waitUntil(timeout: .seconds(10), "The interrupt reaches the fixture.") { self.fileExists(received) }
        try Data("acknowledge interrupt\n".utf8).write(to: release)
        _ = try waitFor("continue-response-button", timeout: .seconds(15))
        let stopped = try cli(["conversation", "runtime"], extraEnvironment: graceEnvironment)
        try assert(!(stopped["activeThreadIDs"] as? [String] ?? []).contains(threadID), "The stopped turn is no longer active.")
        try assert((stopped["interruptedThreadIDs"] as? [String] ?? []).contains(threadID), "The stopped turn is reported interrupted.")
        try attach("daemon-watcher-shows-the-stopped-turn")

        // Closing the last connection lets the daemon go; the next request starts a new one.
        terminateAppAndWait()
        try waitUntil(timeout: .seconds(20), "The daemon should exit by itself once its last connection closes and no request is running.") { !isRunning(firstPID) }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: graceEnvironment)
        let secondPID = try daemonPID()
        try assert(secondPID != firstPID, "The next request should start a fresh daemon on demand.")
        try assert(isRunning(secondPID), "The fresh daemon runs.")
    }

    /// Whether `pid` has exited but not been reaped yet (the container's init reaps it later).
    func isZombie(_ pid: pid_t) -> Bool {
        let stat = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)) ?? ""
        return stat.split(separator: ")").last?.split(separator: " ").first == "Z"
    }
}

extension LinuxUIFixture {
    static let cases11: [String: LinuxUICase] = [
        "test_composer_draft_autosaves_during_active_turn": { try $0.test_composer_draft_autosaves_during_active_turn() },
        "test_entering_goal_mode_keeps_composer_draft": { try $0.test_entering_goal_mode_keeps_composer_draft() },
        "test_conversation_composer_rejects_blank_and_supports_live_turn_controls": { try $0.test_conversation_composer_rejects_blank_and_supports_live_turn_controls() },
        "test_codex_stop_interrupts_thinking_turn_and_waits_for_response": { try $0.test_codex_stop_interrupts_thinking_turn_and_waits_for_response() },
        "test_claude_stop_interrupts_thinking_turn_and_waits_for_response": { try $0.test_claude_stop_interrupts_thinking_turn_and_waits_for_response() },
        "test_claude_confirms_stop_of_background_process": { try $0.test_claude_confirms_stop_of_background_process() },
        "test_codex_confirms_stop_of_active_background_terminal": { try $0.test_codex_confirms_stop_of_active_background_terminal() },
        "test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle": { try $0.test_bridge_daemon_starts_on_demand_serves_watchers_and_exits_when_idle() },
    ]
}
