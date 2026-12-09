import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases14.swift.
extension LinuxUIFixture {
    /// Opens `title`'s conversation after its first turn, selects all of the reply's text and
    /// returns the task ID, the reply's text element and the side chat bubble that opened on it,
    /// as the macOS `openSideChatOnReply`.
    fileprivate func openSideChatOnReply14(
        title: String, beforeOpening: (String) throws -> Void = { _ in }
    ) throws -> (taskID: String, reply: AccessibleElement, bubble: AccessibleElement) {
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        let taskID = try taskID(named: title)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Explain the design of the parser."])
        try beforeOpening(taskID)
        let history = try cli(["conversation", "history", taskID])
        let reply = try unwrap(ordinaryMessages(try unwrap(history["messages"] as? [[String: Any]], "messages"))
            .last { ($0["role"] as? String) == "assistant" }, "the reply")
        let replyID = try unwrap(reply["id"] as? String, "the reply ID")
        try openTask(named: title)
        _ = try waitFor("assistant-message-\(replyID)", timeout: .seconds(10))
        var replyText: AccessibleElement?
        var previous: [Int] = []
        try waitUntil(timeout: .seconds(10), "The reply should settle before its text is selected.") {
            let current = try self.queryInside("assistant-message-\(replyID)", role: "label").first
            defer { previous = current?.bounds ?? [] }
            replyText = current
            return current.map { $0.width > 0 && $0.bounds == previous } ?? false
        }
        let text = try unwrap(replyText, "the reply's text")
        try click(text)
        try keys("ctrl+a")
        let bubble: AccessibleElement
        do {
            bubble = try waitForSideChatBubble(at: text, hintScreenshot: "Comment and Side chat pill above the selected reply",
                                         columnsWithin: try waitFor("assistant-message-\(replyID)"))
        } catch {
            let pill = try? queryAll("selection-actions-pill").map(\.bounds)
            throw LinuxUITestFailure(message: "\(error.localizedDescription) [transcript \(String(describing: try? query("conversation-scroll-view")?.bounds)), message \(String(describing: try? query("assistant-message-\(replyID)")?.bounds)), pill \(String(describing: pill)), comment \(String(describing: try? query("selection-comment-button")?.bounds))]")
        }
        return (taskID, text, bubble)
    }

    // case-contract: test_side_chat_forks_claude_conversation_read_only | Selecting text in a Claude task's reply shows a divided Comment and Side chat pill centered above the selection, and no bubble opens until its Side chat is clicked; clicking it hides the pill and opens a side chat bubble above the selection that starts compact and grows to wrap its conversation, wider once it has messages and taller with each exchange, until the chat reaches its maximum height and scrolls, keeping its text clear of the scroller. The bubble shows its messages in 14-point text, the selected text and a compact chat with no subtitle, whose composer has the conversation's model picker and a send button but no Comment button, Skills button or Plan and Goal buttons. Choosing another model and effort in the bubble applies to the side chat's next messages only: the task keeps its own model. The first side chat message forks the task's Claude session with --resume and --fork-session under a new session ID, read-only (Edit, MultiEdit, Write and NotebookEdit disallowed), with side chat instructions that list the Playhouse CLI and forbid reporting the task's progress or outcome, and the selected text quoted in the prompt; its answer streams and shows the source session's context in the bubble. A follow-up resumes the forked session without forking again, with the model and effort chosen for it. Asking it to create a task lets only the Playhouse CLI's board commands run, checked by a PreToolUse hook Playhouse passes in the launch settings (ahead of the user's own allow rules) and by its permission handler: a Write, an ordinary shell command, the CLI chained with & to another command and the CLI's task prompt with the options that would start a task are denied, while the CLI's task create, whose quoted description contains shell punctuation, really creates the task, and no file is written. The task's own conversation, Claude session, status and history are unchanged by the side chat. A side chat needs a conversation to fork, a selection, a non-empty message and a valid model and effort; an unknown side chat rejects follow-ups, and closing the bubble with Escape ends its live session without adding a comment, while the saved side chat's next follow-up continues the same forked session. An answer written in Markdown renders formatted in the bubble (a heading and list items without their marks, the heading larger than the items) while the CLI reply keeps the raw Markdown.
    func test_side_chat_forks_claude_conversation_read_only() throws {
        let claudeExecutable = try installClaudeFixtureExecutable(named: "claude-fixture-side-chat")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        claudeFixtureExecutable = claudeExecutable.path
        try launchApp(defaultParent: fixture.parent.path)
        // The task runs on a model other than the default, so the side chat starting on it shows.
        var taskModelID = ""
        let opened = try openSideChatOnReply14(title: "Claude side chat") { taskID in
            let models = try self.unwrap((try self.cli(["conversation", "models", taskID]))["models"] as? [[String: Any]], "the models")
            taskModelID = try self.unwrap(models.first { ($0["isDefault"] as? Bool) != true }?["id"] as? String, "The fixture should list a non-default model.")
            _ = try self.runCLI(["conversation", "model", taskID, "set", taskModelID])
        }
        let taskBefore = try unwrap(try taskRecord(id: opened.taskID), "the task")
        let historyBefore = try unwrap(try cli(["conversation", "history", opened.taskID])["messages"] as? [[String: Any]], "the history")
        let selected = try waitFor("side-chat-selected-text", timeout: .seconds(5))
        let selection = accessibleLabelOrValue(of: opened.reply)
        try assert(!selection.isEmpty, "The reply should expose its selectable text.")
        try assert(accessibleLabelOrValue(of: selected).trimmingCharacters(in: .whitespacesAndNewlines)
                   == selection.trimmingCharacters(in: .whitespacesAndNewlines), "The bubble should show the selected text.")
        try assert(try queryInside("side-chat-bubble", role: "label").allSatisfy { !$0.label.hasPrefix("Ask about the selected text") },
                   "A new side chat shows no subtitle.")
        let compact = opened.bubble
        try assert(compact.bottom <= opened.reply.top + 4,
                   "The bubble should open above the selected text (bubble \(compact.bounds), selection \(opened.reply.bounds)).")
        try assert((440...470).contains(compact.width), "A new side chat bubble should start compact, 480 points wide with its padding (\(compact.bounds)).")
        try assert(compact.height < 300, "A new side chat bubble should start compact (\(compact.bounds)).")
        try assert(try queryInside("side-chat-bubble", id: "add-comment-button").isEmpty,
                   "The side chat composer has no Comment button: comments are added from the pill's Comment popover.")
        try assert(try query("selection-comment-button") == nil, "Opening the side chat hides the selection pill's Comment button.")
        try assert(!(try queryInside("side-chat-bubble", id: "side-chat-send-button")).isEmpty, "The bubble has a send button.")
        try assert(try queryInside("side-chat-bubble", id: "open-skills-button").isEmpty, "The side chat composer has no Skills button.")
        for identifier in ["conversation-plan-button", "conversation-goal-button", "composer-attach-button"] {
            try assert(try queryInside("side-chat-bubble", id: identifier).isEmpty,
                       "The side chat composer has no Plan, Goal or attach button (\(identifier)).")
        }
        try assert(try waitFor("side-chat-send-button").enabled == false, "An empty side chat message can't be sent.")
        try attach("Side chat bubble opened on the selected reply")

        let sourceSession = try unwrap(taskBefore["claudeSessionID"] as? String, "the task's Claude session")
        let answer = try sendSideChatMessage("What does this mean?", answerIndex: 1, containing: "forked from \(sourceSession)")
        try assert(answer.label.contains("which asked: Explain the design of the parser."),
                   "The side chat should answer with the task conversation's context.")
        try waitUntil(timeout: .seconds(5), "The bubble should grow to wrap the conversation (compact \(compact.bounds)).") {
            guard let now = try self.query("side-chat-bubble") else { return false }
            return now.width > compact.width + 60 && now.height > compact.height + 40
        }
        let afterFirstAnswer = try waitForStableFrame("side-chat-bubble")
        // The one-line question sits in a bubble 6 points above and below its text, so the row's
        // height tells 14-point text from the 12.5-point text the side chat used to have. GTK's
        // line heights differ from AppKit's, so the row is held to the 14-point text's line.
        let question = try waitFor("side-chat-user-message-0")
        try assert(question.height > 12 + 16, "The side chat's messages should use 14-point text (question row \(question.bounds)).")
        try attach("Side chat answer with the task's context")
        // The bubble's own model picker: another model for the side chat, not for the task.
        let taskModelBefore = String(describing: try cli(["conversation", "model", opened.taskID]))
        let modelMenu = try waitFor("side-chat-model-picker-menu", timeout: .seconds(5))
        try assert(!(try queryInside("side-chat-bubble", id: "side-chat-model-picker-menu")).isEmpty, "The model picker is inside the bubble.")
        try click(modelMenu)
        let taskModelOption = try waitFor("side-chat-model-option-\(taskModelID)", timeout: .seconds(5))
        try assert(taskModelOption.value == "Selected" || taskModelOption.selected || taskModelOption.checked == true,
                   "The side chat should start on the task's own model: \(taskModelOption).")
        var otherModel: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The side chat model picker should list the provider's other models.") {
            otherModel = try self.queryAll("side-chat-model-option-*").first { $0.value == "Not selected" || (!$0.selected && $0.checked != true) }
            return otherModel != nil
        }
        let chosen = try unwrap(otherModel, "another model")
        let chosenModelID = String(try unwrap(chosen.id, "its ID").dropFirst("side-chat-model-option-".count))
        try click(chosen)
        try attach("Side chat model picker with another model chosen")
        try click(modelMenu)
        try waitForAbsence("side-chat-model-option-\(chosenModelID)", timeout: .seconds(5))
        let markdownAnswer = try sendSideChatMessage("And the second point, as a Markdown list?", answerIndex: 3, containing: "Side chat follow-up 2 on")
        // A Markdown answer renders formatted: its heading and list items without their marks. GTK exposes
        // a run of prose as one label, not a text per block, so the blocks are read from that label's
        // lines and the heading's size from the rows of its drawn text.
        var proseLabel: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The answer's heading renders without its ## marks.") {
            proseLabel = try self.queryInside("side-chat-bubble")
                .filter { $0.label.contains("Points") && $0.label.contains("First point") }
                .min { $0.width * $0.height < $1.width * $1.height }
            return proseLabel != nil
        }
        let prose = try unwrap(proseLabel, "the answer's text")
        let proseLines = prose.label.components(separatedBy: "\n").filter { !$0.isEmpty }
        // List items are drawn after a bullet, as macOS's text view draws them.
        try assert(Array(proseLines.suffix(3)) == ["Points", "•\tFirst point", "•\tSecond point"],
                   "The answer's heading and list items render without their marks: \(proseLines)")
        try assert(!prose.label.contains("## ") && !prose.label.contains("- First point"), "The answer's raw Markdown marks don't show.")
        // The heading is drawn in a larger font than the list items, read from the label's own text attributes.
        let tail = "Points\n•\tFirst point\n•\tSecond point"
        try assert(prose.label.hasSuffix(tail), "The answer's text ends with its heading and list: \(prose.label)")
        let heading = try sideChatTextAttributes14(containing: tail, offsetFromEnd: -tail.count)
        let item = try sideChatTextAttributes14(containing: tail, offsetFromEnd: -"First point\n•\tSecond point".count)
        try assert((Double(heading["size"] ?? "") ?? 0) > (Double(item["size"] ?? "") ?? .infinity),
                   "The answer's heading is larger than its list items: \(heading) vs \(item)")
        _ = markdownAnswer
        try attach("Side chat answer rendered as Markdown", elementID: "side-chat-bubble")
        let claudeHistory = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: claudeExecutable.path + ".history"))) as? [String: Any]
        let followUpArguments = try unwrap(((claudeHistory?["turns"] as? [[String: Any]])?.last)?["arguments"] as? [String], "the follow-up's arguments")
        let modelFlag = try unwrap(followUpArguments.firstIndex(of: "--model"), "The side chat should send its chosen model: \(followUpArguments)")
        try assert(followUpArguments[modelFlag + 1] == chosenModelID, "The side chat should run its next message on the chosen model.")
        try assert(String(describing: try cli(["conversation", "model", opened.taskID])) == taskModelBefore,
                   "Choosing a model in the side chat must not change the task's model.")
        let created = try sendSideChatMessage("Please create a task for this.", answerIndex: 5, containing: "Created task ")
        try waitUntil(timeout: .seconds(5), "The bubble should keep growing with each exchange.") {
            guard let now = try self.query("side-chat-bubble") else { return false }
            return now.height > afterFirstAnswer.height + 20
        }
        // More exchanges than fit: the chat stops at its maximum height and scrolls.
        var answerIndex = 7
        func transcriptHeight() throws -> Int { try query("side-chat-transcript")?.height ?? 0 }
        repeat {
            _ = try sendSideChatMessage("Another point, number \(answerIndex)?", answerIndex: answerIndex, containing: "Side chat follow-up")
            answerIndex += 2
        } while answerIndex <= 15 && !((try? waitUntil(timeout: .seconds(2)) { (438...442).contains(try transcriptHeight()) }) != nil)
        try waitUntil(timeout: .seconds(5), "A long side chat should reach the transcript's maximum height.") { (438...442).contains(try transcriptHeight()) }
        let capped = try waitForStableFrame("side-chat-bubble")
        try assert((620...645).contains(capped.width), "A side chat with messages should be 660 points wide with its padding, room for its bigger text (\(capped.bounds)).")
        // The scroller floats over the transcript's trailing edge (8 points on GTK), so the messages stop short of it.
        let transcript = try waitFor("side-chat-transcript")
        for identifier in ["side-chat-user-message-0", "side-chat-assistant-message-1"] {
            let message = try waitFor(identifier)
            try assert(message.right <= transcript.right - 8 + 1,
                       "\(identifier) should stay clear of the scroller (message \(message.bounds), transcript \(transcript.bounds)).")
        }
        let lastAnswer = try sendSideChatMessage("One more point?", answerIndex: answerIndex, containing: "Side chat follow-up")
        let bubbleAtMaximum = try waitForStableFrame("side-chat-bubble")
        try assert(abs(bubbleAtMaximum.height - capped.height) <= 2, "At its maximum the bubble stops growing.")
        var scrolledState = ""
        do {
            try waitUntil(timeout: .seconds(5), "The newest answer should be scrolled into view.") {
                guard let answer = try self.query("side-chat-assistant-message-\(answerIndex)"), let transcript = try self.query("side-chat-transcript") else { return false }
                scrolledState = "answer \(answer.bounds), transcript \(transcript.bounds)"
                return answer.midX >= transcript.left && answer.midX <= transcript.right && answer.bottom - 2 >= transcript.top && answer.bottom - 2 <= transcript.bottom
            }
        } catch {
            throw LinuxUITestFailure(message: "The newest answer should be scrolled into view (\(scrolledState)).")
        }
        _ = lastAnswer
        let firstQuestion = try waitFor("side-chat-user-message-0")
        try assert(firstQuestion.bottom < transcript.top + 1, "The first exchange should have scrolled out of view.")
        try hover(transcript)
        Thread.sleep(forTimeInterval: 0.4)
        try attach("Side chat bubble at its maximum height, scrolled to the newest answer", elementID: "side-chat-bubble")
        try waitUntil(timeout: .seconds(10), "Scrolling the side chat up should bring back its first exchange.") {
            try self.scroll(over: try self.waitFor("side-chat-transcript"), clicks: -8)
            guard let first = try self.query("side-chat-user-message-0"), let transcript = try self.query("side-chat-transcript") else { return false }
            return first.midY >= transcript.top && first.midY <= transcript.bottom
        }
        try attach("Side chat bubble scrolled back to its first exchange", elementID: "side-chat-bubble")
        let createdID = String(created.label.split(separator: " ").last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let createdTask = try unwrap(try taskRecord(id: createdID), "The side chat should create a real task through the CLI.")
        try assert(createdTask["title"] as? String == "Side chat follow-up", "\(createdTask)")
        try assert(!FileManager.default.fileExists(atPath: fixture.primary.appendingPathComponent("side-chat-forbidden.txt").path),
                   "The read-only side chat must not write files.")
        // The hook and the permission handler decide each tool call the create-a-task turn tried.
        let sideChatHistory = try unwrap(FileManager.default.contents(atPath: claudeExecutable.path + ".history"), "the fixture's history")
        let sideChatTurns = try unwrap((try JSONSerialization.jsonObject(with: sideChatHistory) as? [String: Any])?["turns"] as? [[String: Any]], "the turns")
        let createTurn = try unwrap(sideChatTurns.last { $0["hookDecisions"] != nil }, "The fixture should record the side chat's tool decisions.")
        try assert(createTurn["hookDecisions"] as? [String: String] == [
            "side-chat-write": "deny", "side-chat-shell": "deny", "side-chat-chained": "deny", "side-chat-cli": "pass", "side-chat-start": "deny",
        ], "\(String(describing: createTurn["hookDecisions"]))")
        try assert(createTurn["permissionDecisions"] as? [String: String] == [
            "side-chat-write": "deny", "side-chat-shell": "deny", "side-chat-chained": "deny", "side-chat-cli": "allow", "side-chat-start": "deny",
        ], "\(String(describing: createTurn["permissionDecisions"]))")
        try attach("Side chat created a task through the Playhouse CLI")

        let taskAfter = try unwrap(try taskRecord(id: opened.taskID), "the task after")
        try assert(taskAfter["status"] as? String == taskBefore["status"] as? String, "The side chat must not change the task's status.")
        try assert(taskAfter["claudeSessionID"] as? String == sourceSession, "The task keeps its own Claude session.")
        let historyAfter = try unwrap(try cli(["conversation", "history", opened.taskID])["messages"] as? [[String: Any]], "the history after")
        try assert(historyAfter.compactMap { $0["text"] as? String } == historyBefore.compactMap { $0["text"] as? String },
                   "The side chat's messages must not reach the task's conversation.")

        let sideChatID = try waitFor("side-chat-send-button").value ?? ""
        try assert(!sideChatID.isEmpty, "The bubble should name the side chat its first message opened.")
        // That side chat is live while the bubble is open, so the rejection after Escape is the close.
        let live = try cli(["conversation", "side-chat", opened.taskID, "--side-chat", sideChatID, "--message", "Still open?"])
        try assert((live["reply"] as? String ?? "").contains("Side chat follow-up"), "The bubble's side chat should still answer before it closes: \(live)")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        try assert(try waitFor("send-message-button").enabled == false, "Closing the side chat adds no comment.")
        try assert(try query("pending-comment-count") == nil, "Closing the side chat adds no pending comment.")
        try attach("Side chat closed with Escape and no pending comment")
        // The bubble ends its live session as it goes away, in a request of its own; the side
        // chat stays saved, so its next message continues the same forked session.
        Thread.sleep(forTimeInterval: 1.5)
        let continued = try cli(["conversation", "side-chat", opened.taskID, "--side-chat", sideChatID, "--message", "Still there?"])
        let forkSession = try unwrap((continued["sideChat"] as? [String: Any])?["threadID"] as? String, "the fork's session")
        try assert(forkSession != sourceSession, "The side chat has its own session.")
        try assert((continued["reply"] as? String ?? "").hasSuffix("on \(forkSession): Still there?"),
                   "A closed side chat should continue its forked session: \(continued)")

        // Clicking its text, now side-chatted, reopens the bubble with the saved exchanges.
        let highlighted = try unwrap(try queryInside("assistant-message-\(try unwrap(ordinaryMessages(historyAfter).last { ($0["role"] as? String) == "assistant" }?["id"] as? String, "the reply ID"))", role: "label").first, "the reply's text")
        // On its first word, the side-chatted selection, 12 points in as the macOS case clicks it.
        try click(highlighted, atX: 12.0 / Double(max(highlighted.width, 1)), y: 0.5)
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try assert(try waitFor("side-chat-user-message-0").label == "What does this mean?", "The saved exchange shows again.")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
    }

    // case-contract: test_side_chat_forks_codex_conversation_read_only | The first side chat message on a Codex task's selected text forks the task's Codex thread with thread/fork into Codex's read-only sandbox (excluding turns from the response, with approvals off and the side chat developer instructions), and every side chat turn names a read-only sandbox policy with network access, so the Playhouse CLI still reaches the bridge daemon. The answer streams, names the forked source thread and quotes the selected text; a follow-up continues the same forked thread with the model and effort chosen for it, reloading the fork in the read-only sandbox when the model changes, and asking it to create a task really creates one through the CLI, run inside the read-only sandbox, where the daemon accepts only board requests from a sandboxed caller, so the same side chat's task delete is refused as forbidden and the task stays. The task's own conversation, Codex thread, status and history are unchanged. In the app the bubble opens on the selection from the pill's Side chat button, has no Comment button, shows the question and the answer below the selected text, and a follow-up adds a second exchange. Closing a side chat keeps it saved, and its next follow-up continues the same forked thread.
    func test_side_chat_forks_codex_conversation_read_only() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-success").path
        // The fixture runs the Playhouse CLI inside the read-only sandbox it finds beside itself (Landlock on Linux).
        _ = try command("/usr/bin/clang", ["\(scripts)/test-read-only.c", "-o", fixture.root.appendingPathComponent("playhouse-read-only").path])
        try launchApp(defaultParent: fixture.parent.path)
        let opened = try openSideChatOnReply14(title: "Codex side chat")
        let taskBefore = try unwrap(try taskRecord(id: opened.taskID), "the task")
        let sourceThread = try unwrap(taskBefore["codexThreadID"] as? String, "the Codex thread")
        let historyBefore = try unwrap(try cli(["conversation", "history", opened.taskID])["messages"] as? [[String: Any]], "the history")
        let answer = try sendSideChatMessage("What does this mean?", answerIndex: 1, containing: "forked from \(sourceThread): What does this mean?")
        try assert(answer.label.hasPrefix("Side chat about \""), "The answer should quote the selected text.")
        try assert(answer.top > (try waitFor("side-chat-selected-text")).bottom, "The answer should appear below the selected text.")
        try attach("Codex side chat answer below the selected text")
        _ = try sendSideChatMessage("And the second point?", answerIndex: 3, containing: "Side chat follow-up 2 on fork-")
        let created = try sendSideChatMessage("Please create a task for this.", answerIndex: 5, containing: "Created task ")
        let createdID = String(created.label.split(separator: " ").last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        try assert(try taskRecord(id: createdID)?["title"] as? String == "Side chat follow-up", "The side chat should create a real task.")
        try attach("Codex side chat follow-ups")
        let sideChatID = try waitFor("side-chat-send-button").value ?? ""
        try assert(!sideChatID.isEmpty, "The bubble should name the side chat its first message opened.")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        // Closing ends only the live session; the saved side chat continues the same forked thread.
        Thread.sleep(forTimeInterval: 1.5)
        let continued = try cli(["conversation", "side-chat", opened.taskID, "--side-chat", sideChatID, "--message", "Still there?"])
        let forkThread = try unwrap((continued["sideChat"] as? [String: Any])?["threadID"] as? String, "the fork's thread")
        try assert(forkThread.hasPrefix("fork-"), "The side chat should keep its forked thread: \(continued)")
        try assert((continued["reply"] as? String ?? "").hasSuffix("on \(forkThread): Still there?"),
                   "A closed side chat should continue its forked thread: \(continued)")
        let taskAfter = try unwrap(try taskRecord(id: opened.taskID), "the task after")
        try assert(taskAfter["status"] as? String == taskBefore["status"] as? String, "The side chat must not change the task's status.")
        try assert(taskAfter["codexThreadID"] as? String == sourceThread, "The task keeps its own Codex thread.")
        let historyAfter = try unwrap(try cli(["conversation", "history", opened.taskID])["messages"] as? [[String: Any]], "the history after")
        try assert(historyAfter.compactMap { $0["text"] as? String } == historyBefore.compactMap { $0["text"] as? String },
                   "The side chat's messages must not reach the task's conversation.")
    }

    // case-contract: test_conversation_adds_ordered_text_annotations | Selecting text in assistant and user messages, including wrapped multiline selections, shows a divided pill above the selected lines, Comment on the left and Side chat on the right, which opens nothing until clicked; Side chat opens the side chat bubble at the selected lines, and Comment opens a comment popover whose field, with the placeholder "Add an optional comment…", adds what is typed as a comment on the selection with its arrow or Return, closes, and never sends it to a side chat. Added ranges render orange and persist after reopening. The composer shows the pending comment count. Structurally recognized comment context is hidden while similar ordinary text remains visible; comments are sent in insertion order with source ranges alongside ordinary composer text. Multiple comments can be added before one send, comment-only sends are enabled, and closing the popover with Escape leaves none to submit. Pending comments take precedence over Goal-entry mode: submission sends them to the conversation, exits Goal-entry mode, and does not store the comment payload as a Goal objective. The agent is instructed to start each comment response line with the provider-neutral indexed protocol marker; the transcript renders that marker as a numbered prefix (1., 2.) whose hover opens a medium-sized hint with highlighted text and the user's comment, truncating long values while keeping them identifiable. The serialized payload and ordered response survive CLI/XPC history reload. Legacy Codex markers, response-annotations payloads, and annotation fields still restore their reply details. Consecutive paragraphs, headings, and list items of a reply form one selectable text: the comment reply's lines share one text with a paragraph each, and selecting across them adds one comment that highlights every covered paragraph, records the block it ends in alongside its start block and offsets (a comment inside one block keeps the original source fields), and is restored after reopening the conversation; the cross-block source survives CLI/XPC history reload. User messages render in a neutral gray, input-style bubble with a thin light border and light text rather than the blue accent fill.
    func test_conversation_adds_ordered_text_annotations() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-goal-success").path
        let fixtureStateDirectory = dataDirectory.appendingPathComponent("comment-goal-fixture-state", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureStateDirectory, withIntermediateDirectories: true)
        codexFixtureStateDirectory = fixtureStateDirectory
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Comment source", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Comment source")
        let sourceText = "Long response fixture input. A user message with selectable words. Literal # Response comments: stays visible. "
            + String(repeating: "Additional context spans across multiple visual lines. ", count: 5)
        _ = try runCLI(["conversation", "send", taskID, "--message", sourceText])
        let legacyComment = "A detail from older saved history"
        let legacyPayload = try JSONSerialization.data(withJSONObject: [[
            "text": "legacy highlighted words", "annotation": legacyComment,
            "source": ["messageId": "legacy-source", "blockID": 0, "startOffset": 0, "endOffset": 24],
        ]])
        let legacyPayloadText = try unwrap(String(data: legacyPayload, encoding: .utf8), "the legacy payload")
        let legacyPrompt = "# Response annotations:\nThe following JSON contains comments on selected conversation text, in array order.\n"
            + "<response-annotations>\(legacyPayloadText)</response-annotations>"
        _ = try runCLI(["conversation", "send", taskID, "--message", legacyPrompt])
        let history = try cli(["conversation", "history", taskID])
        let messages = try unwrap(history["messages"] as? [[String: Any]], "the messages")
        let sourceMessage = try unwrap(messages.first { $0["role"] as? String == "user" }, "the source message")
        let sourceID = try unwrap(sourceMessage["id"] as? String, "the source ID")
        let assistantMessage = try unwrap(messages.first { $0["role"] as? String == "assistant" }, "the assistant message")
        let assistantID = try unwrap(assistantMessage["id"] as? String, "the assistant ID")
        try assert(!(try unwrap(assistantMessage["text"] as? String, "its text")).isEmpty, "The assistant answered.")
        // Double-clicking the first word selects it in one step, as the side chat bubble opens
        // once a selection settles.
        let userSelection = "Long"
        var assistantSelection = ""
        try openTask(named: "Comment source")
        let seededHistory = try cli(["conversation", "history", taskID])
        let seededMessages = try unwrap(seededHistory["messages"] as? [[String: Any]], "the seeded messages")
        let seededLegacyMessage = try unwrap(seededMessages.first {
            ($0["role"] as? String) == "assistant" && (($0["text"] as? String)?.contains("legacy highlighted words") ?? false)
        }, "the legacy reply")
        let seededLegacyID = try unwrap(seededLegacyMessage["id"] as? String, "the legacy reply ID")
        func commentLink(in messageID: String) throws -> AccessibleElement? {
            try queryInside("assistant-message-\(messageID)", role: "label").first { $0.label.contains("Comment 1") }
        }
        var seededLegacyLink: AccessibleElement?
        var previous: [Int] = []
        try waitUntil(timeout: .seconds(10), "The seeded comment link should show and stop moving before its glyphs are measured.") {
            let current = try commentLink(in: seededLegacyID)
            defer { previous = current?.bounds ?? [] }
            seededLegacyLink = current
            return current.map { $0.width > 0 && $0.bounds == previous } ?? false
        }
        let legacyLink = try unwrap(seededLegacyLink, "the seeded comment link")
        // Locate the rendered marker glyphs directly, as the macOS case does.
        let blue = try blueGlyphClusters14(in: legacyLink)
        try assert(!blue.isEmpty && blue[0].maxY - blue[0].minY > 3, "The screenshot should locate the rendered blue comment glyphs.")
        // GTK wraps the reply's text where macOS's wider text view keeps it on one line, so the
        // marker's drawn glyphs stand in for the text view's edges (GTK labels report no
        // character extents).
        let markerMidX = (blue[0].minX + blue[0].maxX) / 2
        let markerMidY = (blue[0].minY + blue[0].maxY) / 2
        let offCommentPoint = (x: legacyLink.left + legacyLink.width / 10, y: legacyLink.midY)
        func movePointer(_ point: (x: Int, y: Int)) throws {
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(point.x), String(point.y)])
        }
        // The hint is drawn over the transcript above the link, so a probe grabs that region and times
        // when it changes: appearing after the pointer enters, going when it leaves, and never for a
        // pointer that leaves before the delay (macOS watches the app's window list the same way).
        let probe = """
            import subprocess, sys, time
            from PIL import ImageGrab
            tx, ty, ox, oy, rx, ry, rw, rh = (int(v) for v in sys.argv[1:9])
            box = (rx, ry, rx + rw, ry + rh)
            def grab(): return ImageGrab.grab(bbox=box).tobytes()
            def move(x, y): subprocess.run(["xdotool", "mousemove", "--sync", str(x), str(y)], check=True)
            def wait(changed_from, want_changed, limit):
                start = time.time()
                while time.time() - start < limit:
                    if (grab() != changed_from) == want_changed: return time.time() - start
                return None
            move(ox, oy); time.sleep(0.6); base = grab()
            move(tx, ty); started = time.time()
            appeared = wait(base, True, 3)
            appeared = None if appeared is None else time.time() - started
            move(ox, oy); gone = wait(base, False, 2)
            time.sleep(0.6)
            move(tx, ty); time.sleep(0.04); move(ox, oy); time.sleep(0.7)
            late = grab() != base
            print(appeared, gone, int(late))
            """
        let region = [legacyLink.left - 20, max(0, legacyLink.top - 260), legacyLink.width + 360, 260 + legacyLink.height]
        let probeOutput = String(decoding: try command("/usr/bin/python3", ["-c", probe,
            String(markerMidX), String(markerMidY), String(offCommentPoint.x), String(offCommentPoint.y)] + region.map(String.init)), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        try assert(probeOutput.count == 3, "The timing probe's result: \(probeOutput)")
        let hintAppearedAfter = Double(probeOutput[0])
        if hintAppearedAfter == nil {
            try movePointer((markerMidX, markerMidY))
            Thread.sleep(forTimeInterval: 1)
            try attach("probe-diagnostic-hover")
            throw LinuxUITestFailure(message: "The timing probe must observe the hint; link \(legacyLink.bounds) marker \((markerMidX, markerMidY)) region \(region) hint \(String(describing: try query("response-comment-hover-card")?.bounds)).")
        }
        try assert(hintAppearedAfter != nil, "The timing probe must observe the hint.")
        try assert((hintAppearedAfter ?? 0) >= 0.19, "The hint should wait about 200 ms after pointer entry (\(String(describing: hintAppearedAfter))).")
        print("Comment hint timing probe: appeared \(probeOutput[0]) s, gone \(probeOutput[1]) s, late \(probeOutput[2])")
        // macOS allows 0.2 s; the probe here reads the screen, each grab taking tens of milliseconds,
        // so it can see the close up to one grab late (it measured 0.11 to 0.19 s).
        try assert((Double(probeOutput[1]) ?? 9) < 0.25, "The comment hint should close as soon as the pointer leaves its link (\(probeOutput[1])).")
        try assert(probeOutput[2] == "0", "A brief hover should not create a late hint.")
        try movePointer((markerMidX, markerMidY))
        let seededCommentHint = try waitFor("response-comment-hover-card", timeout: .seconds(5))
        try attach("Focused seeded response comment hover popover")
        try assert(seededCommentHint.label.contains("legacy highlighted words"), "The hint names the highlighted text: \(seededCommentHint.label)")
        try assert(seededCommentHint.label.contains(legacyComment), "The hint carries the comment.")
        try assert(seededCommentHint.bottom <= blue[0].minY, "The comment hint should open above its anchor text (\(seededCommentHint.bounds) vs marker top \(blue[0].minY)).")
        try assert(abs(seededCommentHint.midX - markerMidX) <= 16, "The comment hint should be horizontally aligned to the hovered comment label.")
        try movePointer(offCommentPoint)
        try waitForAbsence("response-comment-hover-card", timeout: .seconds(1))
        try assert(try query("response-comment-hover-card") == nil, "A brief hover should not show a late hint after exit.")
        // The transparent inset above and below the blue text also triggers the hint. macOS probes its
        // one-line text view's edges; GTK wraps the reply, so the marker's own line box stands in. A GTK
        // label has no inset below its last line (macOS's text view has 5 points), so the lower probe is
        // 2 pixels inside the line, below the marker's dotted underline.
        let markerLine = try textLineBox14(in: legacyLink, around: markerMidY)
        for edgeY in [markerLine.top + 2, markerLine.bottom - 2] {
            try assert(edgeY > legacyLink.top && edgeY < legacyLink.bottom, "The padded probe stays inside the text.")
            try assert(edgeY < blue[0].minY || edgeY > blue[0].maxY, "The probe should be in the inset around the blue text (line \(markerLine), marker \(blue[0])).")
            try movePointer((markerMidX, edgeY))
            _ = try waitFor("response-comment-hover-card", timeout: .seconds(5))
            try movePointer(offCommentPoint)
            try waitForAbsence("response-comment-hover-card", timeout: .seconds(1))
        }

        try attach("Comment test conversation before hover")
        try assert(try revealWholeTranscript(timeout: .seconds(45)), "The source turn should load as the reader scrolls up.")
        try assert(try scrollTranscriptUntilExists("user-message-\(sourceID)") != nil, "The source message is reachable.")
        // The message is the transcript's first, so its top is the transcript's.
        try assert(try scrollTranscriptToTop14(), "The transcript should scroll to its top.")
        let userView = try waitForStableFrame("user-message-\(sourceID)")
        let transcript = try waitFor("conversation-scroll-view")
        try assert(userView.midY > transcript.top + 20, "The earlier user message should be visible before selecting its text.")
        try attach("User message bubble element", elementID: "user-message-\(sourceID)")
        try assertGrayBorderedUserBubble14(userView)
        try attach("User message gray bordered bubble")
        func userText() throws -> AccessibleElement {
            try unwrap(try queryInside("user-message-\(sourceID)", role: "label").first ?? queryInside("user-message-\(sourceID)").first { ($0.text ?? "").contains("Long response") },
                       "The user message should expose its selectable text.")
        }
        func selectAllText(_ element: AccessibleElement) throws {
            try click(element)
            try keys("ctrl+a")
        }
        try assert(userView.height > 40, "The selected text should wrap across multiple lines.")
        try selectAllText(userText())
        // The multiline selection's divided pill is centred above it; Side chat opens the bubble.
        // This message is the transcript's first, at its top edge, where a pill above it would be
        // clipped; the helper checks that it is pinned inside the transcript's top edge instead.
        try assert((try userText()).top < (try waitFor("conversation-scroll-view")).top + 45,
                   "The transcript's first message should start at its top edge (text \(try userText().bounds)).")
        let initialPill = try waitForSelectionActionsPill()
        try assert(initialPill.sideChat.bottom <= (try userText()).top + 8, "The selection pill should sit above the selected text.")
        Thread.sleep(forTimeInterval: 0.8)
        try assert(try query("side-chat-bubble") == nil, "A selection alone opens nothing.")
        try assert(try query("comment-popover") == nil, "A selection alone opens nothing.")
        try attach("Comment and Side chat pill above a multiline selection")
        _ = try waitFor("selection-actions-pill")
        try attach("Divided Comment and Side chat pill", elementID: "selection-actions-pill")
        try attach("Selection pill pinned above the transcript's first message (transcript)", elementID: "conversation-scroll-view")
        let initialBubble = try waitForSideChatBubble(at: try userText(), isUserText: true, centered: true)
        _ = initialBubble
        _ = try waitFor("side-chat-input", timeout: .seconds(5))
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        // Comment opens the comment popover instead; Escape closes it without adding anything.
        try selectAllText(userText())
        try click(waitForSelectionActionsPill().comment)
        _ = try waitFor("comment-popover", timeout: .seconds(8))
        try assert(try query("side-chat-bubble") == nil, "Comment must not open the side chat bubble.")
        try click(waitFor("comment-input-field", timeout: .seconds(5)))
        try type("Discard this comment")
        try keys("Escape")
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try assert(try waitFor("send-message-button").enabled == false, "Closing the popover should leave no pending comment to submit.")
        try assert(try query("pending-comment-count") == nil, "Closing the popover adds no comment.")

        for (index, comment) in ["Explain this phrase",
                                 String(repeating: "Please clarify this response in detail, including how each part connects to the question. ", count: 8)].enumerated() {
            var source: AccessibleElement
            if index == 0 {
                source = try userText()
            } else {
                func paragraph() throws -> AccessibleElement {
                    try unwrap(try queryInside("assistant-message-\(assistantID)", role: "label").first, "the assistant paragraph")
                }
                // Its first line in view, clear of the composer, so the click lands on it, as XCUITest
                // scrolls an element it clicks into view.
                source = try paragraph()
                let viewport = try waitFor("conversation-scroll-view")
                for _ in 0..<12 {
                    guard source.top < viewport.top || source.top + 30 > viewport.bottom else { break }
                    try scroll(over: viewport, clicks: source.top + 30 > viewport.bottom ? 2 : -2)
                    _ = try? waitForStableFrame("assistant-message-\(assistantID)", timeout: .seconds(2))
                    source = try paragraph()
                }
                try assert(source.top >= viewport.top && source.top + 30 <= viewport.bottom, "The assistant paragraph's first line should be in view: \(source.bounds), viewport \(viewport.bounds).")
            }
            let orangeBefore = try orangePixelCount(source)
            if index == 1 {
                assistantSelection = accessibleLabelOrValue(of: source).trimmingCharacters(in: .whitespacesAndNewlines)
                try assert(!assistantSelection.isEmpty, "The assistant paragraph should expose its selectable text.")
                try click(source, atX: 0.3, y: 12.0 / Double(max(source.height, 1)))
                try keys("ctrl+a")
            } else {
                // A double click on the text's first word, on its first line: the bubble's padding
                // around it takes no clicks.
                try click(source, atX: 4.0 / Double(max(source.width, 1)), y: 12.0 / Double(max(source.height, 1)), repeat: 2)
            }
            // The popover's arrow adds the comment on both message kinds; Return is covered by the
            // comment-only selection below.
            try addCommentFromSelection(comment, screenshot: index == 0 ? "Comment popover with a comment typed before Add comment" : nil)
            try assert(try waitFor("send-message-button").enabled, "A comment without freeform text should enable sending.")
            let expectedCountLabel = index == 0 ? "1 comment" : "2 comments"
            try waitUntil(timeout: .seconds(5), "The composer should indicate the number of pending comments.") {
                self.accessibleLabelOrValue(of: try self.query("pending-comment-count")).contains(expectedCountLabel)
            }
            let refreshed = try unwrap(index == 0 ? try userText() : try queryInside("assistant-message-\(assistantID)", role: "label").first, "the source text")
            try assert(try orangePixelCount(refreshed) > orangeBefore + 5, "The selected range should visibly render in orange.")
            try assert(try orangePixelFillRatio14(refreshed) < 0.55, "Orange should cover the glyphs, not form a selection background marker.")
        }
        // Back in view after the assistant paragraph scrolled it away, as the macOS element screenshot sees it.
        _ = try revealInConversation("user-message-\(sourceID)")
        try assert(try orangePixelCount(userText()) > 5, "Adding a second comment should preserve the first orange comment highlight.")
        try click(waitFor("conversation-goal-button"))
        try waitUntil(timeout: .seconds(5), "The composer should enter Goal mode before sending pending comments.") { try self.isModeOn("conversation-goal-button") }
        let composer = try waitFor("message-composer", timeout: .seconds(5))
        try click(composer)
        try type("Keep this freeform follow-up.")
        try assert((try waitFor("message-composer").text ?? "").contains("Keep this freeform follow-up."),
                   "The freeform follow-up should be present in the editable composer before sending.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(5), "Sending pending comments should exit temporary Goal-entry mode.") { try !self.isModeOn("conversation-goal-button") }
        let goalQueryResponse = try runCLI(["conversation", "goal", taskID, "get"])
        try assert(goalQueryResponse["ok"] as? Bool == true, "The Goal query should succeed: \(goalQueryResponse)")
        let goalAfterCommentSubmission = goalQueryResponse["result"]
        try assert(goalAfterCommentSubmission == nil || goalAfterCommentSubmission is NSNull,
                   "Submitting pending comments in Goal mode should not create a Goal from the serialized comment payload. Response: \(goalQueryResponse)")
        try waitUntil(timeout: .seconds(10), "The prompt is saved.") {
            ((try? self.taskRecord(id: taskID)?["savedPrompt"] as? String) ?? "").contains("Keep this freeform follow-up.")
        }
        let savedPrompt = try unwrap(try taskRecord(id: taskID)?["savedPrompt"] as? String, "the saved prompt")
        let firstComment = try unwrap(savedPrompt.range(of: "Explain this phrase"), "the first comment")
        let secondComment = try unwrap(savedPrompt.range(of: "Please clarify this response in detail"), "the second comment")
        try assert(firstComment.lowerBound < secondComment.lowerBound, "Comments should be sent in the order they were added.")
        try assert(savedPrompt.contains("\"messageId\":\"\(sourceID)\""), "The user message is the first source.")
        try assert(savedPrompt.contains("\"messageId\":\"\(assistantID)\""), "The assistant message is the second source.")
        try assert(savedPrompt.contains("\"startOffset\":0"), "A range starts at 0.")
        try assert(savedPrompt.contains("\"endOffset\":4"), "The user's range ends at 4.")
        try assert(savedPrompt.contains("\"text\":\"\(userSelection)\""), "The user's selected text is sent.")
        try assert(savedPrompt.contains("\"text\":\"\(assistantSelection)\""), "The assistant's selected text is sent.")
        try assert(savedPrompt.contains("\"comment\":\"Explain this phrase\""), "The first comment is sent.")
        try assert(savedPrompt.contains("start a separate response line with :playhouse-annotation{index=\"N\"}"), "The agent is told the marker protocol.")
        try assert(savedPrompt.contains("Do not combine comment responses on one line"), "The agent is told not to combine lines.")
        try waitUntil(timeout: .seconds(60), "The fixture turn should finish before reopening to verify persisted comments.") {
            guard (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response" else { return false }
            guard let history = try? self.cli(["conversation", "history", taskID]),
                  let messages = history["messages"] as? [[String: Any]],
                  let finalReply = self.ordinaryMessages(messages).last(where: { ($0["role"] as? String) == "assistant" }) else { return false }
            return (finalReply["text"] as? String ?? "").contains(":playhouse-annotation{index=\"1\"}")
        }
        try relaunchApp()
        try openTask(named: "Comment source")
        let reloadedHistory = try cli(["conversation", "history", taskID])
        let reloadedMessages = try unwrap(reloadedHistory["messages"] as? [[String: Any]], "the reloaded messages")
        let annotatedUserMessage = try unwrap(ordinaryMessages(reloadedMessages).last { $0["role"] as? String == "user" }, "the annotated message")
        let annotatedUserID = try unwrap(annotatedUserMessage["id"] as? String, "its ID")
        let annotatedAssistantMessage = try unwrap(ordinaryMessages(reloadedMessages).last { $0["role"] as? String == "assistant" }, "the comment reply")
        let annotatedAssistantID = try unwrap(annotatedAssistantMessage["id"] as? String, "its ID")
        let restoredLegacyAssistant = try unwrap(reloadedMessages.first {
            ($0["role"] as? String) == "assistant" && (($0["text"] as? String)?.contains("legacy highlighted words") ?? false)
        }, "the legacy reply")
        let restoredLegacyAssistantID = try unwrap(restoredLegacyAssistant["id"] as? String, "its ID")
        _ = try waitFor("assistant-message-\(annotatedAssistantID)", timeout: .seconds(10))
        // Scroll up only until both restored messages sit where the checks below need them.
        try assert(try scrollTranscriptUntilExists("user-message-\(sourceID)") != nil, "The source message restores.")
        let reloadedTranscript = try waitFor("conversation-scroll-view")
        // Both restored messages' tops in view before their colors are read, as the macOS case scrolls to them.
        // The transcript is read again each time: the window can still be laying it out after the
        // reopen, which moves its frame.
        func restoredTopsInView() throws -> Bool {
            guard let user = try query("user-message-\(sourceID)"), let assistant = try query("assistant-message-\(assistantID)"),
                  let transcript = try query("conversation-scroll-view") else { return false }
            return [user, assistant].allSatisfy { $0.top >= transcript.top + 8 && $0.top < transcript.bottom - 40 }
        }
        // The source message is the transcript's first, so the transcript's top puts both tops in
        // view; single wheel clicks from wherever the reopen left it didn't always get there.
        if try !restoredTopsInView() { _ = try scrollTranscriptToTop14() }
        for _ in 0..<12 {
            guard !(try restoredTopsInView()) else { break }
            // A wheel click scrolls about 50 points; step by the distance left, as `revealInConversation` does.
            let transcript = try query("conversation-scroll-view") ?? reloadedTranscript
            let userTop = try query("user-message-\(sourceID)")?.top ?? transcript.top
            let assistantTop = try query("assistant-message-\(assistantID)")?.top ?? transcript.bottom
            let up = userTop < transcript.top + 8
            let distance = up ? transcript.top + 8 - userTop : assistantTop - (transcript.bottom - 40)
            let clicks = max(1, min(4, distance / 50))
            try scroll(over: transcript, clicks: up ? -clicks : clicks)
            Thread.sleep(forTimeInterval: 0.2)
        }
        if !(try restoredTopsInView()) { try? attach("failure-window") }
        try assert(try restoredTopsInView(), "The restored user and assistant messages should start inside the transcript: user \(String(describing: try query("user-message-\(sourceID)")?.bounds)), assistant \(String(describing: try query("assistant-message-\(assistantID)")?.bounds)), transcript \(String(describing: try query("conversation-scroll-view")?.bounds))")
        let restoredUserText = try unwrap(try queryInside("user-message-\(sourceID)", role: "label").first, "the restored user text")
        try assert(accessibleLabelOrValue(of: try waitFor("user-message-\(sourceID)")).contains("Literal # Response comments: stays visible.")
                   || accessibleLabelOrValue(of: restoredUserText).contains("Literal # Response comments: stays visible."),
                   "Ordinary user text that resembles the comment heading should remain visible.")
        try assert(try orangePixelCount(restoredUserText) > 5, "Reloading history should restore the user's orange range.")
        let restoredAssistantText = try unwrap(try queryInside("assistant-message-\(assistantID)", role: "label").first, "the restored assistant text")
        try assert(try orangePixelCount(restoredAssistantText) > 5, "Reloading history should restore the assistant's orange range.")
        _ = reloadedTranscript
        var legacyCommentLink: AccessibleElement?
        // The Linux tree lists only what is on screen, so the legacy reply is brought into view first.
        try assert(try scrollTranscriptUntilExists("assistant-message-\(restoredLegacyAssistantID)") != nil, "The legacy reply restores.")
        _ = try scrollFullyIntoView("assistant-message-\(restoredLegacyAssistantID)", in: "conversation-scroll-view")
        try waitUntil(timeout: .seconds(5), "The legacy comment link restores.") { legacyCommentLink = try commentLink(in: restoredLegacyAssistantID); return legacyCommentLink != nil }
        let legacyRestored = try unwrap(legacyCommentLink, "the legacy link")
        try assert(try scrollFullyIntoView("assistant-message-\(restoredLegacyAssistantID)", in: "conversation-scroll-view"), "The legacy reply scrolls into view.")
        let legacyRestoredLink = try unwrap(try commentLink(in: restoredLegacyAssistantID), "the legacy link")
        _ = legacyRestored
        let legacyMarker = try unwrap(try blueGlyphClusters14(in: legacyRestoredLink).first, "the legacy marker glyphs")
        try movePointer(((legacyMarker.minX + legacyMarker.maxX) / 2, legacyRestoredLink.top + legacyRestoredLink.height * 8 / 10))
        let legacyHint = try waitFor("response-comment-hover-card", timeout: .seconds(5))
        try assert(legacyHint.label.contains("legacy highlighted words"), "Older saved comment payloads should still restore reply details.")
        try assert(legacyHint.label.contains(legacyComment), "The legacy hint carries its comment.")
        try movePointer(offCommentPoint)
        try waitForAbsence("response-comment-hover-card", timeout: .seconds(1))
        _ = try waitFor("user-message-\(annotatedUserID)", timeout: .seconds(10))
        try assert(try scrollFullyIntoView("user-message-\(annotatedUserID)", in: "conversation-scroll-view"), "The annotated message scrolls into view.")
        let renderedCommentText = accessibleLabelOrValue(of: try waitFor("user-message-\(annotatedUserID)"))
        try assert(renderedCommentText.contains("Keep this freeform follow-up."), "Ordinary composer text should remain visible.")
        try assert(!renderedCommentText.contains("Response comments"), "Comment guidance should be hidden in the transcript.")
        try assert(!renderedCommentText.contains("<response-comments>"), "The comment payload should be hidden in the transcript.")
        try assert(!renderedCommentText.contains("Explain this phrase"), "Comment details should be hidden in the transcript.")
        // The reply's prose is one selectable text; each response line is its own paragraph in it.
        _ = try waitFor("assistant-message-\(annotatedAssistantID)", timeout: .seconds(10))
        // Brought into view to be read, as the macOS case reads it once it exists: the newest reply
        // can sit closer to the composer than the full-view margin.
        _ = try scrollFullyIntoView("assistant-message-\(annotatedAssistantID)", in: "conversation-scroll-view")
        var responseTexts = try queryInside("assistant-message-\(annotatedAssistantID)", role: "label")
        // Its first line, the first comment's number, in view: the reply is taller than the transcript.
        let replyViewport = try waitFor("conversation-scroll-view")
        for _ in 0..<12 {
            guard let first = responseTexts.first, first.top < replyViewport.top + 8 else { break }
            try scroll(over: replyViewport, clicks: -1)
            Thread.sleep(forTimeInterval: 0.2)
            responseTexts = try queryInside("assistant-message-\(annotatedAssistantID)", role: "label")
        }
        try assert(responseTexts.count == 1, "The reply's lines should share one selectable text (\(responseTexts.count)).")
        let replyLabel = try unwrap(responseTexts.first, "the reply's text")
        let assistantResponseLines = (replyLabel.text ?? replyLabel.label).components(separatedBy: "\n")
        try assert(assistantResponseLines.count == 2, "Each comment response should render on its own line: \(assistantResponseLines)")
        try assert(assistantResponseLines[0].hasPrefix("1. "), "The first response should begin with its numbered comment link.")
        try assert(assistantResponseLines[1].hasPrefix("2. "), "The second response should begin with its numbered comment link.")
        try assert(!assistantResponseLines.joined(separator: "\n").contains(":playhouse-annotation"), "Protocol markers should be replaced by visible comment labels.")
        let markers = try blueGlyphClusters14(in: replyLabel, visibleIn: replyViewport)
        try assert(markers.count >= 2, "The reply should show blue 1. and 2. glyphs (\(markers.count)).")
        let firstMarker = markers[0], secondMarker = markers[1]
        try movePointer(((firstMarker.minX + firstMarker.maxX) / 2, (firstMarker.minY + firstMarker.maxY) / 2))
        let commentHint = try waitFor("response-comment-hover-card", timeout: .seconds(5))
        try attach("First response comment hover popover")
        try assert(abs(commentHint.width - 320) <= 2, "The details hint is 320 points wide: wide enough to read both fields, still medium-sized (\(commentHint.width)).")
        try assert(commentHint.label.contains(userSelection), "The hint should identify the highlighted text.")
        try assert(commentHint.label.contains("Explain this phrase"), "The hint should show the user's comment.")
        let firstOff = (x: replyLabel.left + replyLabel.width / 10, y: (firstMarker.minY + firstMarker.maxY) / 2)
        for _ in 0..<2 {
            try movePointer(firstOff)
            try waitForAbsence("response-comment-hover-card", timeout: .seconds(1))
            try movePointer(((firstMarker.minX + firstMarker.maxX) / 2, (firstMarker.minY + firstMarker.maxY) / 2))
            try waitUntil(timeout: .seconds(5), "The first comment link should reliably reopen after pointer reentry.") {
                (try self.query("response-comment-hover-card")?.label ?? "").contains("Explain this phrase")
            }
        }
        // The second response is the label's last paragraph: it wraps over more than 40 points below
        // its number, which starts its first line where the first response's does.
        try assert(replyLabel.bottom - secondMarker.minY > 40 && abs(secondMarker.minX - firstMarker.minX) <= 4,
                   "The second response should wrap while its numbered link stays at the start.")
        let secondPoint = (x: (secondMarker.minX + secondMarker.maxX) / 2, y: (secondMarker.minY + secondMarker.maxY) / 2)
        try movePointer(secondPoint)
        try waitUntil(timeout: .seconds(5), "Hovering the second comment number should open its own details hint.") {
            (try self.query("response-comment-hover-card")?.label ?? "").contains("Please clarify this response")
        }
        try attach("Second response comment hover popover")
        let secondHint = try waitFor("response-comment-hover-card")
        try assert(secondHint.height <= 240, "Long comment details should remain within a medium-sized hint (\(secondHint.height)).")
        try assert(secondHint.label.contains(String(assistantSelection.prefix(30))), "Long highlighted text should remain identifiable in the hint.")
        try assert(secondHint.label.contains("Please clarify this response"), "Long comment details should remain identifiable when truncated.")
        let secondOff = (x: replyLabel.left + replyLabel.width / 10, y: secondPoint.y)
        for _ in 0..<2 {
            try movePointer(secondOff)
            try waitForAbsence("response-comment-hover-card", timeout: .seconds(1))
            try movePointer(secondPoint)
            try waitUntil(timeout: .seconds(5), "The second comment link should reliably reopen after pointer reentry.") {
                (try self.query("response-comment-hover-card")?.label ?? "").contains("Please clarify this response")
            }
        }
        try movePointer(secondOff)
        try waitForAbsence("response-comment-hover-card", timeout: .seconds(1))

        try assert((try waitFor("message-composer").text ?? "").isEmpty || (try waitFor("message-composer").text) == (try waitFor("message-composer").placeholder), "The composer is empty.")
        // Selecting all of the reply's text spans both response paragraphs, so this comment covers more than one block.
        // GTK shows the reply as one label, so its paragraphs are the rows from each comment number down.
        let paragraphsBefore = try unwrap(try replyParagraphs14(replyLabel, visibleIn: replyViewport), "the reply's two paragraphs")
        let firstLineOrangeBefore = try orangePixels14(in: paragraphsBefore.first)
        let secondLineOrangeBefore = try orangePixels14(in: paragraphsBefore.second)
        // On a line in view (the reply reaches below the transcript), the line after the second number.
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(replyLabel.midX), String(secondPoint.y + 25), "click", "1"])
        try keys("ctrl+a")
        let commentOnlyPill = try waitForSelectionActionsPill()
        let window = try windowBounds()
        try assert(commentOnlyPill.comment.top >= window[1] && commentOnlyPill.comment.bottom <= window[1] + window[3],
                   "The selection pill should show on screen when the selection starts above the visible transcript.")
        try click(commentOnlyPill.comment)
        let commentOnlyPopover = try waitFor("comment-popover", timeout: .seconds(8))
        try assert(commentOnlyPopover.top >= window[1] && commentOnlyPopover.bottom <= window[1] + window[3], "The comment popover should open on screen.")
        let transcriptFrame = try waitFor("conversation-scroll-view")
        try assert([commentOnlyPopover.top, commentOnlyPopover.bottom].contains { $0 >= transcriptFrame.top - 40 && $0 <= transcriptFrame.bottom + 40 },
                   "The popover should point at the selection's visible part, inside the transcript (popover \(commentOnlyPopover.bounds), transcript \(transcriptFrame.bounds)).")
        try click(waitFor("comment-input-field", timeout: .seconds(5)))
        try type("Explain this reply")
        // Return adds the comment, like the popover's arrow.
        try keys("Return")
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try assert(try query("side-chat-bubble") == nil, "Adding a comment must not open a side chat.")
        _ = try waitFor("pending-comment-count", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: try query("pending-comment-count")).contains("1 comment"),
                   "A selection across paragraphs should add one comment, not one per paragraph.")
        let spanning = try unwrap(try queryInside("assistant-message-\(annotatedAssistantID)", role: "label").first, "the reply's text")
        let spanningParagraphs = try unwrap(try replyParagraphs14(spanning, visibleIn: replyViewport), "the reply's two paragraphs")
        try assert(try orangePixels14(in: spanningParagraphs.first) > firstLineOrangeBefore + 5, "A comment across paragraphs should highlight its first paragraph.")
        try assert(try orangePixels14(in: spanningParagraphs.second) > secondLineOrangeBefore + 5, "A comment across paragraphs should highlight its last paragraph.")
        try attach("Comment spanning two reply paragraphs")
        try assert((try waitFor("message-composer").text ?? "").isEmpty || (try waitFor("message-composer").text) == (try waitFor("message-composer").placeholder), "The composer is still empty.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "A comment-only turn should reach the provider and produce a linked reply.") {
            guard let history = try? self.cli(["conversation", "history", taskID]),
                  let messages = history["messages"] as? [[String: Any]],
                  let answer = self.ordinaryMessages(messages).last(where: { ($0["role"] as? String) == "assistant" }) else { return false }
            return (answer["id"] as? String) != annotatedAssistantID
                && (answer["text"] as? String ?? "").contains(":playhouse-annotation{index=\"0\"}")
        }
        let commentOnlyHistory = try cli(["conversation", "history", taskID])
        let commentOnlyMessages = try unwrap(commentOnlyHistory["messages"] as? [[String: Any]], "the messages")
        let commentOnlyRequest = try unwrap(ordinaryMessages(commentOnlyMessages).last(where: { ($0["role"] as? String) == "user" }), "the comment-only request")
        let commentOnlyPayload = try unwrap(commentOnlyRequest["text"] as? String, "its text")
        try assert(commentOnlyPayload.hasPrefix("<playhouse-comment-context>"), "An empty-composer send should contain only the structured comment context.")
        try assert(commentOnlyPayload.contains("Explain this reply"), "The comment is sent.")
        let spanningPayload = try unwrap(commentOnlyPayload.components(separatedBy: "<response-comments>").last?
            .components(separatedBy: "</response-comments>").first, "the payload")
        let spanningComments = try unwrap(try JSONSerialization.jsonObject(with: Data(spanningPayload.utf8)) as? [[String: Any]], "the comments")
        try assert(spanningComments.count == 1, "A selection across paragraphs should send one comment.")
        let spanningSource = try unwrap(spanningComments.first?["source"] as? [String: Any], "its source")
        try assert(spanningSource["messageId"] as? String == annotatedAssistantID, "The source is the comment reply.")
        let spanningStartBlock = try unwrap(spanningSource["blockID"] as? Int, "the start block")
        let spanningEndBlock = try unwrap(spanningSource["endBlockID"] as? Int, "A comment across paragraphs should record the block it ends in.")
        try assert(spanningStartBlock < spanningEndBlock, "The end block follows the start block.")
        try assert(spanningSource["startOffset"] as? Int == 0, "The selection starts at 0.")
        let spanningText = try unwrap(spanningComments.first?["text"] as? String, "its text")
        try assert(spanningText.contains("1. ") && spanningText.contains("2. "), "The commented text should include both paragraphs.")

        // The cross-paragraph highlight is restored from the sent payload after reopening.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Comment source")
        try assert(try revealWholeTranscript(timeout: .seconds(45)), "The reopened conversation loads its earlier turns.")
        try assert(try scrollTranscriptUntilExists("assistant-message-\(annotatedAssistantID)") != nil, "The commented reply should be reachable after reopening.")
        func restoredReply() throws -> AccessibleElement {
            try unwrap(try queryInside("assistant-message-\(annotatedAssistantID)", role: "label").first, "the reply's text")
        }
        // Its first lines, where the highlight starts, in view: the reply is taller than the transcript.
        var restoredSpanning = try restoredReply()
        let reopenedViewport = try waitFor("conversation-scroll-view")
        for _ in 0..<24 {
            guard restoredSpanning.top < reopenedViewport.top + 8 || restoredSpanning.top + 120 > reopenedViewport.bottom else { break }
            // A wheel click scrolls about 50 points.
            let distance = restoredSpanning.top < reopenedViewport.top + 8
                ? -(reopenedViewport.top + 40 - restoredSpanning.top) : restoredSpanning.top - (reopenedViewport.top + 40)
            try scroll(over: reopenedViewport, clicks: distance < 0 ? -max(1, min(6, -distance / 50)) : max(1, min(6, distance / 50)))
            Thread.sleep(forTimeInterval: 0.2)
            restoredSpanning = try restoredReply()
        }
        let restoredParagraphs = try unwrap(try replyParagraphs14(restoredSpanning, visibleIn: reopenedViewport),
                                            "the reopened reply's two paragraphs (reply \(restoredSpanning.bounds), transcript \(reopenedViewport.bounds), numbers \(try blueGlyphClusters14(in: restoredSpanning, visibleIn: reopenedViewport)))")
        try assert(try orangePixels14(in: restoredParagraphs.first) > firstLineOrangeBefore + 5,
                   "Reopening should restore the cross-paragraph highlight on its first paragraph.")
        try assert(try orangePixels14(in: restoredParagraphs.second) > secondLineOrangeBefore + 5,
                   "Reopening should restore the cross-paragraph highlight on its last paragraph.")
        try attach("Restored comment spanning two reply paragraphs")
    }

    /// The text attributes (AT-SPI's: `size`, `weight`, …) that GTK reports for the character
    /// `offset` from the end of the side chat bubble's text holding `text` (GTK's prose labels carry
    /// no identifier, and report no character extents).
    fileprivate func sideChatTextAttributes14(containing text: String, offsetFromEnd offset: Int) throws -> [String: String] {
        // The text control itself, not a container whose descendants' text holds `text` too.
        let script = """
        import importlib.util, json, sys
        from gi.repository import GLib
        spec = importlib.util.spec_from_file_location("aw", sys.argv[1]); aw = importlib.util.module_from_spec(spec); spec.loader.exec_module(aw)
        bus = aw.Bus()
        bus_name = aw.application(bus, int(sys.argv[2]))
        tree = aw.Tree(bus, bus_name) if bus_name else None
        bubble = aw.find_element(tree, tree.root, "side-chat-bubble") if tree else None
        nodes = [node for node in tree.descendants(bubble, showing_only=True) if aw.TEXT in node.interfaces] if bubble else []
        texts = aw.text_of(tree, nodes)
        found = next(((node, value) for node, value in zip(nodes, texts) if value and sys.argv[3] in value), None)
        result = None
        if found:
            node, value = found
            offset = len(value) + int(sys.argv[4])
            reply = tree.call_all([(node.path, aw.TEXT, "GetAttributes", GLib.Variant("(i)", (offset,)))])[0]
            result = dict(reply[0]) if reply else None
        print(json.dumps(result))
        """
        let data = try command("/usr/bin/python3", ["-c", script, "\(scripts)/accessible-window.py", String(app.processIdentifier), text, String(offset)])
        guard let attributes = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            throw LinuxUITestFailure(message: "No text attributes in the side chat at \(offset): \(String(decoding: data, as: UTF8.self))")
        }
        return attributes
    }

    /// The box of the drawn line of text in `element` that holds screen row `y`: from halfway across the
    /// gap to the line above to halfway across the gap to the line below (the element's own edge for
    /// its first or last line), as a text view's line fragment spans its line spacing.
    fileprivate func textLineBox14(in element: AccessibleElement, around y: Int) throws -> (top: Int, bottom: Int) {
        let script = """
            import sys
            from PIL import ImageGrab
            x, top, w, h, row = (int(v) for v in sys.argv[1:6])
            image = ImageGrab.grab(bbox=(x, top, x + w, top + h)).convert('RGB')
            background = image.getpixel((1, h - 2))
            def ink(p): return sum(abs(a - b) for a, b in zip(p, background)) > 90
            rows = [any(ink(image.getpixel((px, py))) for px in range(0, w, 2)) for py in range(h)]
            bands = []; start = None
            for py, on in enumerate(rows + [False]):
                if on and start is None: start = py
                if not on and start is not None: bands.append((start, py - 1)); start = None
            index = next(i for i, (a, b) in enumerate(bands) if a <= row - top <= b)
            upper = 0 if index == 0 else (bands[index - 1][1] + bands[index][0]) // 2
            lower = h - 1 if index == len(bands) - 1 else (bands[index][1] + bands[index + 1][0]) // 2
            print(top + upper, top + lower)
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + element.bounds.map(String.init) + [String(y)]), as: UTF8.self)
        let values = output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard values.count == 2 else { throw LinuxUITestFailure(message: "No line of text at \(y) in \(element.bounds): \(output)") }
        return (values[0], values[1])
    }

    /// The two paragraphs of a comment reply's label, each from its blue comment number down to the
    /// next one (the second to the label's or the transcript's bottom), as screen boxes.
    fileprivate func replyParagraphs14(_ label: AccessibleElement, visibleIn viewport: AccessibleElement) throws -> (first: [Int], second: [Int])? {
        let markers = try blueGlyphClusters14(in: label, visibleIn: viewport)
        guard markers.count >= 2 else { return nil }
        let firstTop = markers[0].minY - 4, secondTop = markers[1].minY - 4
        let bottom = min(label.bottom, viewport.bottom)
        guard secondTop > firstTop, bottom > secondTop else { return nil }
        return ([label.left, firstTop, label.width, secondTop - firstTop], [label.left, secondTop, label.width, bottom - secondTop])
    }

    /// The orange pixels in a screen box, as `orangePixelCount` counts them in an element.
    fileprivate func orangePixels14(in bounds: [Int]) throws -> Int {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            print(sum(1 for (r, g, b) in image.getdata() if r / 255 > 0.45 and r / 255 > g / 255 + 0.08 and g / 255 > b / 255 + 0.08))
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + bounds.map(String.init)), as: UTF8.self)
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// The blue glyphs inside `element` (the comment markers), one cluster per run of lines, as screen
    /// boxes, found from a capture as the macOS case does with the element's screenshot.
    fileprivate func blueGlyphClusters14(in element: AccessibleElement, visibleIn viewport: AccessibleElement? = nil) throws -> [(minX: Int, maxX: Int, minY: Int, maxY: Int)] {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            rows = {}
            for py in range(h):
                for px in range(w):
                    r, g, b = (c / 255 for c in image.getpixel((px, py)))
                    if b > 0.6 and b > r + 0.25 and b > g + 0.08:
                        low, high = rows.get(py, (px, px))
                        rows[py] = (min(low, px), max(high, px))
            clusters = []
            for py in sorted(rows):
                low, high = rows[py]
                if clusters and py - clusters[-1][3] <= 6:
                    c = clusters[-1]
                    clusters[-1] = [min(c[0], low), max(c[1], high), c[2], py]
                else:
                    clusters.append([low, high, py, py])
            for c in clusters: print(x + c[0], x + c[1], y + c[2], y + c[3])
            """
        // Only the part of the element its scroll view shows: below it lie the composer's blue controls.
        var bounds = element.bounds
        if let viewport {
            let top = max(element.top, viewport.top), bottom = min(element.bottom, viewport.bottom)
            bounds = [element.left, top, element.width, max(1, bottom - top)]
        }
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + bounds.map(String.init)), as: UTF8.self)
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let values = line.split(separator: " ").compactMap { Int($0) }
            return values.count == 4 ? (values[0], values[1], values[2], values[3]) : nil
        }
    }

    /// The share of the orange pixels' bounding box that is orange, as the macOS `orangePixelFillRatio`.
    fileprivate func orangePixelFillRatio14(_ element: AccessibleElement) throws -> Double {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            count = 0; min_x = w; max_x = 0; min_y = h; max_y = 0
            for py in range(h):
                for px in range(w):
                    r, g, b = (c / 255 for c in image.getpixel((px, py)))
                    if r > 0.45 and r > g + 0.08 and g > b + 0.08:
                        count += 1; min_x = min(min_x, px); max_x = max(max_x, px); min_y = min(min_y, py); max_y = max(max_y, py)
            print(0.0 if count == 0 else count / max(1, (max_x - min_x + 1) * (max_y - min_y + 1)))
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + element.bounds.map(String.init)), as: UTF8.self)
        return Double(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Scrolls the whole transcript to its top, as the macOS `scrollTranscriptToTop`.
    fileprivate func scrollTranscriptToTop14() throws -> Bool {
        let revealed = try revealWholeTranscript(timeout: .seconds(45))
        // Scrolls up until the topmost message holds still: where revealing the earlier turns
        // stopped can leave the first message partly above the viewport.
        var lastTop: Int?
        for _ in 0..<40 {
            guard let view = try query("conversation-scroll-view") else { break }
            let first = try queryAll("user-message-*").sorted { $0.top < $1.top }.first
            if let first, first.top == lastTop, first.top >= view.top { break }
            lastTop = first?.top
            try scroll(over: view, clicks: -20)
            Thread.sleep(forTimeInterval: 0.3)
        }
        return revealed
    }

    /// Checks the user bubble's pixels as the macOS `assertGrayBorderedUserBubble`: no blue accent
    /// fill, a gray fill lighter than the transcript that dominates, light text and a thin light border.
    fileprivate func assertGrayBorderedUserBubble14(_ element: AccessibleElement) throws {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            def px(a, b): return tuple(c / 255 for c in image.getpixel((a, b)))
            def neutral(c):
                return sum(c) / 3 if max(c) - min(c) < 0.04 else None
            buckets = {}; sampled = 0; blue = 0
            for a in range(0, w, 2):
                for b in range(0, h, 2):
                    r, g, bl = px(a, b); sampled += 1
                    if bl > r + 0.25 and bl > g + 0.1: blue += 1
                    n = neutral((r, g, bl))
                    if n is not None and n < 0.5: buckets[int(n * 50)] = buckets.get(int(n * 50), 0) + 1
            problems = []
            if blue: problems.append("User messages should no longer render a blue accent bubble.")
            if not buckets: problems.append("The user bubble should have a neutral gray fill.")
            else:
                bucket, count = max(buckets.items(), key=lambda kv: kv[1])
                fill = (bucket + 0.5) / 50
                background = neutral(px(2, h - 2))
                if count / max(sampled, 1) <= 0.3: problems.append("The gray fill should dominate the user bubble.")
                if background is None or fill <= background + 0.05: problems.append(f"The bubble fill ({fill}) should be lighter than the background ({background}).")
                light = sum(1 for a in range(0, w, 2) for b in range(0, h, 2) if (neutral(px(a, b)) or 0) > fill + 0.4)
                if light <= 20: problems.append("User message text should stay light on the gray bubble.")
                def stroked(row, xs):
                    return any((neutral(px(a, row)) or 0) > fill + 0.05 and (neutral(px(a, row)) or 9) < fill + 0.3 for a in xs)
                left = range(0, min(6, w)); right = [w - 1 - a for a in left]
                rows = range(h * 15 // 100, h * 65 // 100, max(1, h // 20))
                if not any(stroked(row, left) and stroked(row, right) for row in rows):
                    problems.append("The user bubble should have a thin light border on both sides of its gray fill.")
            print("\\n".join(problems))
            """
        let problems = String(decoding: try command("/usr/bin/python3", ["-c", script] + element.bounds.map(String.init)), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try assert(problems.isEmpty, problems)
    }

    // @@NEW-CASES@@
}

extension LinuxUIFixture {
    static let cases14: [String: LinuxUICase] = [
        "test_conversation_adds_ordered_text_annotations": { try $0.test_conversation_adds_ordered_text_annotations() },
        // @@NEW-TABLE@@
        "test_side_chat_forks_claude_conversation_read_only": { try $0.test_side_chat_forks_claude_conversation_read_only() },
        "test_side_chat_forks_codex_conversation_read_only": { try $0.test_side_chat_forks_codex_conversation_read_only() },
    ]
}
