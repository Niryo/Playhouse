import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases15.swift.
extension LinuxUIFixture {
    // case-contract: test_conversation_persists_unsent_comments | Unsent conversation comments are saved with the task draft. Through CLI/XPC, a saved comment list reports its count on a fresh read, malformed input is rejected with invalid_argument and leaves the saved comments unchanged, a later draft save keeps them, appending a list adds only comments not already saved (how a send that ends without delivering its comments returns them without overwriting newer ones), and an empty list clears them, as the composer chip's Discard comments badge does. Saving comments after a sent prompt leaves hasUnsentDraft false, so the sent prompt never returns to the composer as a draft. In the app, comments added to a conversation through the selection pill's Comment popover are saved as they are added and survive switching to another task and back and quitting and relaunching: the composer shows the pending comment count and the highlights are restored. Sending them delivers their source ranges, clears the saved comments, and reopening the task shows no pending comment and no duplicate. Once sent, a comment can no longer be edited (task comments edit reports not_found), and clicking its text reopens it read-only in the comment popover, whose field can still add a new comment there. The comment chip's X badge (Discard comments) discards every unsent comment at once: the chip and their highlights go, the sent comment stays, and pendingCommentCount is 0 on a fresh read. In the app, a comment sent from the composer leaves the chip as soon as it is sent: while the turn carrying it still runs, the chip and its badge are gone and pendingCommentCount is 0, and the comment does not return to the chip when that turn ends.
    func test_conversation_persists_unsent_comments() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-goal-success").path
        let fixtureStateDirectory = dataDirectory.appendingPathComponent("unsent-comments-fixture-state", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureStateDirectory, withIntermediateDirectories: true)
        codexFixtureStateDirectory = fixtureStateDirectory
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Unsent comments", roots: [fixture.primary.path])
        try createTaskFixture(title: "Other task", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Unsent comments")
        let sourceText = "Comment on these words in a user message."
        _ = try runCLI(["conversation", "send", taskID, "--message", sourceText])
        // The fixture turn and its outcome nudge settle before the message ids are read.
        try waitStatus(taskID, "Waiting Response", timeout: .seconds(60))
        try openTask(named: "Unsent comments")
        let messages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]], "messages")
        // The latest turn's final answer: the transcript opens on that turn.
        let sourceMessage = try unwrap(ordinaryMessages(messages).last {
            $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" && !($0["text"] as? String ?? "").isEmpty
        }, "source reply")
        let sourceID = try unwrap(sourceMessage["id"] as? String)
        let source = "assistant-message-\(sourceID)"
        _ = try waitFor(source, timeout: .seconds(10))
        let sourceView = try messageText(source)
        let orangeBefore = try orangePixelCount(sourceView)
        let selectedText = (sourceView.text ?? sourceView.name).trimmingCharacters(in: .whitespacesAndNewlines)
        try assert(!selectedText.isEmpty, "The reply should expose its selectable text.")
        try click(sourceView)
        try keys("ctrl+a")
        try addCommentFromSelection("Keep this unsent comment")
        try waitUntil(timeout: .seconds(10), "An added comment should be saved with the task draft.") {
            (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 1
        }
        try assert(try taskRecord(id: taskID)?["hasUnsentDraft"] as? Bool == false, "A comment must not turn the last sent prompt into a draft.")
        try attach("Unsent comment added")

        func assertCommentRestored(_ context: String) throws {
            _ = try waitFor(source, timeout: .seconds(10))
            try waitUntil(timeout: .seconds(10), "The composer should show the restored pending comment \(context).") {
                (self.pendingCommentChipText() ?? "").contains("1 comment")
            }
            let text = try messageText(source)
            try waitUntil(timeout: .seconds(5), "The restored comment should highlight its text \(context).") {
                try self.orangePixelCount(text) > orangeBefore + 5
            }
            try assert(try waitFor("send-message-button").enabled, "A restored comment should be sendable \(context).")
            try assert((try waitFor("message-composer").text ?? "").isEmpty, "The sent prompt must not return to the composer \(context).")
        }

        try click(waitFor("back-to-board-button"))
        try openTask(named: "Other task")
        Thread.sleep(forTimeInterval: 2)
        try assert(try query("pending-comment-count") == nil, "Another task should not show these comments.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Unsent comments")
        try assertCommentRestored("after switching tasks")
        try attach("Unsent comment restored after switching tasks")

        try relaunchApp()
        try openTask(named: "Unsent comments")
        try assertCommentRestored("after relaunching")
        try attach("Unsent comment restored after relaunch")

        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(60), "The restored comment should be sent and its turn should finish.") {
            guard (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response",
                  let messages = (try? self.cli(["conversation", "history", taskID]))?["messages"] as? [[String: Any]] else { return false }
            return self.ordinaryMessages(messages).contains {
                ($0["role"] as? String) == "user" && ($0["text"] as? String ?? "").contains("Keep this unsent comment")
            }
        }
        let sentMessages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]], "messages")
        let sentPrompt = try unwrap(ordinaryMessages(sentMessages).last(where: { ($0["role"] as? String) == "user" })?["text"] as? String, "sent prompt")
        try assert(sentPrompt.contains("\"messageId\":\"\(sourceID)\""), "The restored comment should keep its source message.")
        try assert(sentPrompt.contains("\"startOffset\":0") && sentPrompt.contains("\"text\":\"\(selectedText.prefix { $0 != "/" })"),
                   "The restored comment should keep its source range and quoted text: \(sentPrompt)")
        try assert(sentPrompt.components(separatedBy: "Keep this unsent comment").count - 1 == 1, "The comment should be sent once.")
        try waitUntil(timeout: .seconds(10), "Sending should clear the saved comments.") {
            (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 0
        }
        try waitForAbsence("pending-comment-count", timeout: .seconds(5))
        // The sent comment stays orange; clicking it reopens it read-only in the comment popover,
        // whose field still adds a new comment.
        if try query(source) == nil { try revealWholeTranscript() }
        func openSentCommentPopover() throws {
            try clickHighlightedText(source)
            _ = try waitFor("comment-popover", timeout: .seconds(8))
            try assert(try query("side-chat-bubble") == nil, "Text with only a comment opens no side chat bubble.")
        }
        try openSentCommentPopover()
        let sentComment = try waitFor("sent-comment-text", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: sentComment).contains("Keep this unsent comment"), "The popover shows the sent comment: \(sentComment)")
        let sentField = try waitFor("comment-input-field", timeout: .seconds(5))
        try assert(sentField.placeholder == "Add an optional comment…", "The field beside a sent comment adds a new one: \(String(describing: sentField.placeholder))")
        try assert(!(sentField.text ?? "").contains("Keep this unsent comment"), "A sent comment can't be edited.")
        try assert(try waitFor("add-comment-button").name == "Add comment", "The popover's button adds a comment.")
        try assert(try query("discard-comment-button") == nil, "A sent comment can't be discarded.")
        try attach("Sent comment reopened read-only in the comment popover", elementID: "comment-popover")
        try keys("Escape")
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try assert(try query("pending-comment-count") == nil, "Reopening a sent comment adds no pending comment.")

        // A new comment on the sent text and one on the latest reply are discarded together by the
        // X badge on the composer's comment chip.
        try openSentCommentPopover()
        try click(waitFor("comment-input-field", timeout: .seconds(5)))
        try type("A second look")
        try keys("Return")
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "A comment added beside a sent one should be saved as unsent.") {
            (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 1
        }
        let latestMessages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]], "messages")
        let commentSendIndex = try unwrap(latestMessages.lastIndex {
            $0["role"] as? String == "user" && ($0["text"] as? String ?? "").contains("<response-comments>")
        }, "The sent comment should be in the history.")
        let latestReply = try unwrap(latestMessages[(commentSendIndex + 1)...].first {
            $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" && !($0["text"] as? String ?? "").isEmpty
        }, "The comment send should produce a new reply.")
        let latest = "assistant-message-\(try unwrap(latestReply["id"] as? String))"
        var latestView = try revealedMessageText(latest)
        let latestOrangeBefore = try orangePixelCount(latestView)
        try click(latestView)
        try keys("ctrl+a")
        try addCommentFromSelection("And this reply")
        try waitUntil(timeout: .seconds(10), "The composer should count both unsent comments.") { (self.pendingCommentChipText() ?? "").contains("2 comments") }
        try waitUntil(timeout: .seconds(10), "Both comments are saved.") { (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 2 }
        latestView = try messageText(latest)
        try waitUntil(timeout: .seconds(5), "The new comment should highlight the latest reply.") { try self.orangePixelCount(latestView) > latestOrangeBefore + 5 }
        let discardAll = try waitFor("discard-pending-comments-button", timeout: .seconds(5))
        try assert(discardAll.name == "Discard comments", "The chip's badge discards the comments: \(discardAll.name)")
        try attach("Comment chip with its Discard comments badge")
        try attach("Two unsent comments in the composer chip", elementID: "pending-comment-count")
        try click(discardAll)
        try waitForAbsence("pending-comment-count", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Discarding all comments should clear the saved comments.") {
            (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 0
        }
        try waitUntil(timeout: .seconds(5), "A discarded comment's highlight should go.") {
            try self.orangePixelCount(self.messageText(latest)) <= latestOrangeBefore + 5
        }
        try assert(!(try waitFor("send-message-button").enabled), "No comment is left to send.")
        try attach("Unsent comments discarded from the chip badge")
        // The sent comment is not unsent, so it stays.
        try openSentCommentPopover()
        _ = try waitFor("sent-comment-text", timeout: .seconds(5))
        try assert(try query("discard-comment-button") == nil, "The discarded unsent comment should not reopen.")
        try keys("Escape")
        try waitForAbsence("comment-popover", timeout: .seconds(5))

        // A sent comment leaves the composer chip as soon as it is sent, while its reply still runs.
        let fixtureExecutable = try unwrap(codexFixtureExecutable)
        let holdMarker = URL(fileURLWithPath: fixtureExecutable + ".hold-release")
        let turnActive = fixtureExecutable + ".turn-active"
        let turnRelease = URL(fileURLWithPath: fixtureExecutable + ".turn-release")
        for marker in [turnActive, turnRelease.path] { try? FileManager.default.removeItem(atPath: marker) }
        defer { for marker in [holdMarker.path, turnActive, turnRelease.path] { try? FileManager.default.removeItem(atPath: marker) } }
        latestView = try revealedMessageText(latest)
        try click(latestView)
        try keys("ctrl+a")
        try addCommentFromSelection("Sent while the reply runs")
        try waitUntil(timeout: .seconds(10), "The chip counts the new comment.") { (self.pendingCommentChipText() ?? "").contains("1 comment") }
        try waitUntil(timeout: .seconds(10), "The new comment is saved.") { (try? self.taskRecord(id: taskID)?["pendingCommentCount"] as? Int) == 1 }
        try Data("hold\n".utf8).write(to: holdMarker)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "The turn carrying the comment should be running.") { self.fileExists(turnActive) }
        // Later turns, such as Playhouse's outcome reminder, are not held.
        try? FileManager.default.removeItem(at: holdMarker)
        try waitForAbsence("pending-comment-count", timeout: .seconds(5))
        try assert(try query("discard-pending-comments-button") == nil, "The chip's badge goes with it.")
        try assert(try taskRecord(id: taskID)?["pendingCommentCount"] as? Int == 0, "A comment the running turn carries is not saved as unsent.")
        try assert(fileExists(turnActive), "The reply should still be running.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The task runs while its reply is held.")
        try attach("Sent comment gone from the composer while its reply runs")
        try Data("release\n".utf8).write(to: turnRelease)
        try waitStatus(taskID, "Waiting Response", timeout: .seconds(60))
        Thread.sleep(forTimeInterval: 2)
        try assert(try query("pending-comment-count") == nil, "The sent comment should not return to the chip when its turn ends.")

        try click(waitFor("back-to-board-button"))
        try openTask(named: "Unsent comments")
        if try query(source) == nil { try revealWholeTranscript() }
        Thread.sleep(forTimeInterval: 3)
        try assert(try query("pending-comment-count") == nil, "Reopening after the send should show no stale pending comment.")
        try assert(try taskRecord(id: taskID)?["pendingCommentCount"] as? Int == 0, "No comment is saved as unsent.")
        try attach("Sent comment reopened without a pending duplicate")
    }

    // case-contract: test_side_chat_and_comment_reopen_from_highlighted_text | Clicking commented or side-chatted conversation text, without selecting any, reopens what it holds: text with only a comment opens its comment popover, text with only a side chat opens its side chat bubble, and text with both shows the Comment and Side chat pill to choose between them. A side chat opened on a selection is saved on the task with its source range, selected text, provider conversation, model and every answered exchange; closing its bubble keeps it, its text renders purple while no comment covers it and orange once a comment does, and reopening it shows its history and continues the same forked conversation, so its next answer is saved after the earlier ones. A comment is added on side-chatted text by selecting it and choosing the pill's Comment. An unsent comment opens in the comment popover prefilled to edit, with a Save comment button that stays disabled until the text changes and a Discard comment button: saving changed text keeps the comment with the new text, Escape closes it unchanged, Discard deletes only that comment, leaving the side chat and its purple text, and saving it emptied deletes it. Through CLI/XPC, conversation side-chats lists the saved side chats, a side chat's source must name a message and a non-empty range, task comments edit changes an unsent comment's text, empty text deletes it (as Discard does) leaving the other comments, and an unknown comment is not_found. Edits and side chats survive a fresh read and relaunching the app.
    func test_side_chat_and_comment_reopen_from_highlighted_text() throws {
        _ = try installClaudeFixture(named: "claude-fixture-side-chat")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Reopen side chat"
        let opened = try openSideChatOnReply(title: title)
        let messages = try unwrap(try cli(["conversation", "history", opened.taskID])["messages"] as? [[String: Any]], "messages")
        let reply = "assistant-message-\(opened.replyID)"
        let orangeBefore = try orangePixelCount(messageText(reply))
        let purpleBefore = try purplePixelCount(messageText(reply))
        func savedSideChats() throws -> [[String: Any]] {
            try unwrap(try runCLI(["conversation", "side-chats", opened.taskID])["result"] as? [[String: Any]], "side chats")
        }
        func pendingCount() -> Int? { (try? taskRecord(id: opened.taskID)?["pendingCommentCount"] as? Int) ?? nil }

        try sendSideChatMessage("What does this mean?", answerIndex: 1, containing: "Side chat about")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "With its bubble closed, a side chat without a comment should color its text purple.") {
            try self.purplePixelCount(self.messageText(reply)) > purpleBefore + 5
        }
        let saved = try unwrap(try savedSideChats().first, "Closing the bubble should keep its side chat saved.")
        try assert((saved["messages"] as? [[String: Any]])?.count == 2, "The side chat saves its exchange.")
        try assert((saved["source"] as? [String: Any])?["messageID"] as? String == opened.replyID, "The side chat should save where its text is.")

        // The side chat's text is purple, and clicking it, with only a side chat, reopens the bubble
        // with its history and no comment UI.
        try clickHighlightedText(reply)
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try assert(try query("comment-popover") == nil, "Text with only a side chat opens no comment popover.")
        try assert(try purplePixelCount(messageText(reply)) > purpleBefore + 5, "A side chat without a comment should color its text purple.")
        try assert(try orangePixelCount(messageText(reply)) < orangeBefore + 5, "Side-chatted text without a comment is not orange.")
        try assert(accessibleLabelOrValue(of: try waitFor("side-chat-user-message-0")) == "What does this mean?", "The reopened bubble should show the saved question.")
        try assert(accessibleLabelOrValue(of: try waitFor("side-chat-assistant-message-1")).contains("Side chat about"), "The reopened bubble should show the saved answer.")
        try assert(try queryInside("side-chat-bubble", id: "add-comment-button").isEmpty, "The side chat bubble has no comment UI.")
        try attach("Side chat reopened from its purple text")
        try sendSideChatMessage("And then?", answerIndex: 3, containing: "Side chat follow-up 2 on")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))

        // Selecting the same text by dragging across it (a click would reopen the bubble) shows the
        // pill, whose Comment adds a comment on the side-chatted text, turning it orange.
        let dragged = try messageText(reply)
        try drag(from: (dragged.left + 1, dragged.top + 10), to: (dragged.right - 1, dragged.bottom - 3))
        try addCommentFromSelection("Explain the parser here")
        try waitUntil(timeout: .seconds(10), "The comment is saved.") { pendingCount() == 1 }
        try waitUntil(timeout: .seconds(5), "Text with both a comment and a side chat should be orange.") {
            try self.orangePixelCount(self.messageText(reply)) > orangeBefore + 5
        }
        try assert(try purplePixelCount(messageText(reply)) < purpleBefore + 5, "The comment's orange should cover the side chat's purple.")
        try attach("Commented side chat text renders orange", elementID: reply)

        // Text holding both shows the pill on click; its Comment opens the unsent comment to edit.
        func clickBothAndChoose(_ choice: String, context: String) throws {
            try clickHighlightedText(reply)
            let pill = try waitForSelectionActionsPill()
            Thread.sleep(forTimeInterval: 0.5)
            try assert(try query("side-chat-bubble") == nil, "Text with a comment and a side chat opens nothing until a pill action is chosen \(context).")
            try assert(try query("comment-popover") == nil, "Text with a comment and a side chat opens nothing until a pill action is chosen \(context).")
            try click(choice == "Comment" ? pill.comment : pill.sideChat)
        }
        try clickHighlightedText(reply)
        _ = try waitForSelectionActionsPill()
        Thread.sleep(forTimeInterval: 0.5)
        try assert(try query("side-chat-bubble") == nil, "Text with a comment and a side chat shows the pill instead of the bubble.")
        try assert(try query("comment-popover") == nil, "Text with a comment and a side chat shows the pill instead of the popover.")
        try attach("Comment and Side chat pill on text holding both")
        try click(waitForSelectionActionsPill().comment)
        _ = try waitFor("comment-popover", timeout: .seconds(8))
        let commentField = try waitFor("comment-input-field", timeout: .seconds(5))
        try assert(commentField.text == "Explain the parser here", "The unsent comment should open prefilled to edit: \(String(describing: commentField.text))")
        try assert(commentField.placeholder == "Empty, saving deletes the comment", "The edit field's placeholder: \(String(describing: commentField.placeholder))")
        let saveComment = try waitFor("add-comment-button")
        try assert(saveComment.name == "Save comment", "The popover's button saves the comment: \(saveComment.name)")
        try assert(!saveComment.enabled, "An unchanged comment has nothing to save.")
        let discardComment = try waitFor("discard-comment-button")
        try assert(discardComment.name == "Discard comment", "An unsent comment can be discarded from its popover: \(discardComment.name)")
        try assert(try query("sent-comment-text") == nil, "An unsent comment is not shown as sent.")
        try attach("Unsent comment reopened to edit with Save and Discard", elementID: "comment-popover")
        try replaceText(in: commentField, with: "Explain it again")
        _ = try waitFor("add-comment-button", timeout: .seconds(3)) { $0.enabled }
        try attach("Comment edited in the comment popover", elementID: "comment-popover")
        try click(waitFor("add-comment-button"))
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try assert((pendingCommentChipText() ?? "").contains("1 comment"), "Editing keeps the one comment.")
        // The pill's Side chat opens the bubble with the side chat's history and no comment UI.
        try clickBothAndChoose("Side chat", context: "before choosing Side chat")
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try assert(accessibleLabelOrValue(of: try waitFor("side-chat-assistant-message-3")).contains("Side chat follow-up 2 on"), "The side chat history should reopen.")
        try assert(try queryInside("side-chat-bubble", id: "add-comment-button").isEmpty, "The side chat bubble has no comment UI.")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))

        // The edit and the side chat survive relaunching.
        Thread.sleep(forTimeInterval: 1)
        try relaunchApp()
        try openTask(named: title)
        if try query(reply) == nil { try revealWholeTranscript() }
        _ = try messageText(reply)
        // The saved side chats load beside the transcript; the pill opens with what is loaded.
        Thread.sleep(forTimeInterval: 1)
        try clickBothAndChoose("Comment", context: "after relaunching")
        _ = try waitFor("comment-popover", timeout: .seconds(8))
        let reopenedField = try waitFor("comment-input-field", timeout: .seconds(5))
        try assert(reopenedField.text == "Explain it again", "The edited comment should be saved: \(String(describing: reopenedField.text))")
        try keys("Escape")
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try assert((pendingCommentChipText() ?? "").contains("1 comment"), "Escape keeps the comment.")
        try clickBothAndChoose("Side chat", context: "after relaunching")
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        _ = try waitFor("side-chat-assistant-message-3", timeout: .seconds(5))
        try attach("Side chat reopened from the pill after relaunching")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))

        // Discard deletes the comment; the side chat stays, purple again.
        try clickBothAndChoose("Comment", context: "before discarding")
        try click(waitFor("discard-comment-button", timeout: .seconds(8)))
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Discard should delete the comment.") { pendingCount() == 0 }
        try waitForAbsence("pending-comment-count", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "Discarding the comment should leave the side chat's purple text.") {
            try self.purplePixelCount(self.messageText(reply)) > purpleBefore + 5
        }
        try assert(try orangePixelCount(messageText(reply)) < orangeBefore + 5, "The discarded comment's orange goes.")
        try attach("Discarded comment leaves the side chat purple", elementID: reply)
        try clickHighlightedText(reply)
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try assert(accessibleLabelOrValue(of: try waitFor("side-chat-user-message-2")) == "And then?", "The side chat should still reopen with its history.")
        try assert((try savedSideChats().first?["messages"] as? [[String: Any]])?.count == 4, "The side chat keeps both exchanges.")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))

        // Text with only a comment opens its popover on click; saving it emptied deletes it.
        let questionID = try unwrap(ordinaryMessages(messages).first { ($0["role"] as? String) == "user" }?["id"] as? String, "question ID")
        let question = "user-message-\(questionID)"
        let questionText = try revealedMessageText(question)
        try click(questionText)
        try keys("ctrl+a")
        try addCommentFromSelection("Clarify the question")
        try waitUntil(timeout: .seconds(10), "The question's comment is saved.") { pendingCount() == 1 }
        try clickHighlightedText(question)
        _ = try waitFor("comment-popover", timeout: .seconds(8))
        try assert(try query("side-chat-bubble") == nil, "Text with only a comment opens no side chat bubble.")
        let questionField = try waitFor("comment-input-field", timeout: .seconds(5))
        try assert(questionField.text == "Clarify the question", "The comment opens prefilled: \(String(describing: questionField.text))")
        try replaceText(in: questionField, with: "")
        _ = try waitFor("add-comment-button", timeout: .seconds(3)) { $0.enabled }
        try keys("Return")
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Saving an empty comment should delete it.") { pendingCount() == 0 }
        try waitForAbsence("pending-comment-count", timeout: .seconds(5))
    }

    // case-contract: test_side_chat_keeps_answering_after_bubble_closes | A side chat keeps answering in the background after its bubble closes. Through CLI/XPC, a first side chat message whose answer the provider holds completes once released and is saved with its exchange; closing the side chat with side-chat-close while a held follow-up is still answering does not stop it, and another message meanwhile is rejected as still answering rather than starting a second turn: once released the follow-up's answer is returned, saved after the earlier exchange and listed by conversation side-chats, and a further follow-up continues the same forked session, leaving the task's own session alone. In the app, the selected text turns purple as soon as the first question is sent; closing the bubble with Escape before the answer arrives and clicking the text reopens it with the question and Thinking, which the answer replaces once it arrives; after closing it while a held follow-up answers, going back to the board and reopening the task, clicking the text shows the answer that arrived meanwhile, and a further follow-up continues the same saved side chat.
    func test_side_chat_keeps_answering_after_bubble_closes() throws {
        _ = try installClaudeFixture(named: "claude-fixture-side-chat-hold")
        let executable = try unwrap(claudeFixtureExecutable)
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Background side chat"
        let opened = try openSideChatOnReply(title: title)
        let reply = "assistant-message-\(opened.replyID)"
        let purpleBefore = try purplePixelCount(messageText(reply))
        let ready = executable + ".side-chat-hold-ready"
        let release = URL(fileURLWithPath: executable + ".side-chat-hold-release")
        try? FileManager.default.removeItem(atPath: ready)
        try? FileManager.default.removeItem(at: release)
        // A failure below must not leave the fixture holding its answer.
        defer { try? Data().write(to: release) }
        func savedMessageCount() -> Int {
            let chats = (try? self.runCLI(["conversation", "side-chats", opened.taskID]))?["result"] as? [[String: Any]]
            return (chats?.first?["messages"] as? [[String: Any]])?.count ?? 0
        }

        let question = "Please hold-side-chat until released."
        try click(waitFor("side-chat-input", timeout: .seconds(5)))
        try type(question)
        try keys("Return")
        let sent = try waitFor("side-chat-user-message-0", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: sent) == question, "The bubble should show the question it sent: \(sent)")
        try waitUntil(timeout: .seconds(30), "The fixture should hold the side chat's answer.") { self.fileExists(ready) }
        _ = try waitFor("side-chat-responding", timeout: .seconds(5))
        try attach("Side chat thinking before its answer arrives", elementID: "side-chat-bubble")

        // Closing the bubble before the answer arrives keeps the side chat answering, and its text
        // turns purple as soon as the question is sent.
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The selected text should turn purple once the first question is sent.") {
            try self.purplePixelCount(self.messageText(reply)) > purpleBefore + 5
        }
        try assert(!FileManager.default.fileExists(atPath: release.path), "The answer should still be held.")
        try attach("Side-chatted text purple while its answer is held", elementID: reply)
        try clickHighlightedText(reply)
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try assert(accessibleLabelOrValue(of: try waitFor("side-chat-user-message-0")) == question, "The reopened bubble should show the question.")
        _ = try waitFor("side-chat-responding", timeout: .seconds(5))
        try assert(try query("side-chat-assistant-message-1") == nil, "The held answer has not arrived yet.")
        try attach("Reopened side chat still thinking in the background")

        // Released while the reopened bubble shows it, the answer replaces Thinking there.
        try Data().write(to: release)
        try waitUntil(timeout: .seconds(30), "The reopened bubble should show the answer once it arrives.") {
            accessibleLabelOrValue(of: try self.query("side-chat-assistant-message-1")).contains("Side chat about")
        }
        try waitForAbsence("side-chat-responding", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "The answered exchange should be saved.") { savedMessageCount() == 2 }
        try attach("Reopened side chat shows the answer replacing Thinking", elementID: "side-chat-bubble")

        // A held follow-up answers while the task is not even open, and is saved with its exchange.
        try? FileManager.default.removeItem(atPath: ready)
        try? FileManager.default.removeItem(at: release)
        let followUp = "Please hold-side-chat on the follow-up."
        try click(waitFor("side-chat-input"))
        try type(followUp)
        try keys("Return")
        _ = try waitFor("side-chat-user-message-2", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(30), "The fixture should hold the follow-up's answer.") { self.fileExists(ready) }
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try Data().write(to: release)
        try waitUntil(timeout: .seconds(30), "The side chat should save the follow-up's exchange once it answers in the background.") { savedMessageCount() == 4 }
        try openTask(named: title)
        if try query(reply) == nil { try revealWholeTranscript() }
        try clickHighlightedText(reply)
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try waitUntil(timeout: .seconds(10), "The reopened bubble should show the answer that arrived in the background.") {
            accessibleLabelOrValue(of: try self.query("side-chat-assistant-message-3")).contains("Side chat follow-up 2 on")
        }
        try assert(try query("side-chat-responding") == nil, "The side chat is no longer answering.")
        try attach("Reopened side chat shows the answer that arrived in the background")
        try sendSideChatMessage("And after that?", answerIndex: 5, containing: "Side chat follow-up 3 on")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        try assert(savedMessageCount() == 6, "The follow-up continues the same saved side chat.")
    }

    // case-contract: test_claude_auto_branch_uses_generated_title_and_fallback | An Untitled Claude task with a pending auto repository branch uses its selected provider to generate the title before worktree creation; the branch and title persist across fresh CLI/XPC reads and the visible task. If Claude title generation returns no title, the prompt becomes the title and branch fallback, and the conversation still starts in that worktree. A fresh `task title` request reproduces the generated title and provider (null when generation yields nothing), and `task reconcile` returns the settled task unchanged.
    func test_claude_auto_branch_uses_generated_title_and_fallback() throws {
        let source = fixture.root.appendingPathComponent("claude-fixture-ui")
        try assert(FileManager.default.isExecutableFile(atPath: source.path), "The Claude fixture is installed.")
        try Data("Playhouse test owns this Claude Code protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-claude-fixture-owner"))
        for (index, variant) in ["title-success", "title-failure"].enumerated() {
            let executable = dataDirectory.appendingPathComponent("claude-fixture-\(variant)")
            try copyFixtureFile(at: source, to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            claudeFixtureExecutable = executable.path
            if index == 0 { try launchApp(defaultParent: fixture.parent.path) } else { try relaunchApp() }
            let created = try cli([
                "task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", "claude",
            ])
            let taskID = try unwrap(created["id"] as? String, "task ID")
            try assert((created["repositoryWorktrees"] as? [[String: Any]])?.first?["branch"] as? String == "auto", "The new task's branch is auto.")
            try openTask(named: "Untitled task")
            let prompt = variant == "title-success" ? "Explain the selected Claude task." : "Explain Claude fallback title"
            let expectedTitle = variant == "title-success" ? "Generated Claude title" : prompt
            let expectedBranch = variant == "title-success" ? "generated-claude-title" : "explain-claude-fallback-title"
            let composer = try waitFor("message-composer", timeout: .seconds(10))
            try click(composer)
            try type(prompt)
            try click(waitFor("send-message-button"))
            try waitUntil(timeout: .seconds(20), "Claude's generated or fallback title should determine the auto branch before the turn.") {
                guard let record = try? self.taskRecord(id: taskID),
                      let worktree = (record["repositoryWorktrees"] as? [[String: Any]])?.first else { return false }
                return record["title"] as? String == expectedTitle
                    && worktree["branch"] as? String == expectedBranch
                    && worktree["isPending"] as? Bool == false
            }
            let record = try unwrap(try taskRecord(id: taskID), "task")
            let worktree = try unwrap((record["repositoryWorktrees"] as? [[String: Any]])?.first, "worktree")
            let worktreePath = try unwrap(worktree["worktreePath"] as? String, "worktree path")
            try assert(FileManager.default.fileExists(atPath: worktreePath), "The worktree exists at \(worktreePath).")
            try runGit(fixture.primary, "show-ref", "--verify", "--quiet", "refs/heads/\(expectedBranch)")
            try assert(record["savedPrompt"] as? String == prompt, "The prompt is saved: \(String(describing: record["savedPrompt"]))")
            try assert(record["conversationProvider"] as? String == "claude", "The task's provider is Claude.")
            try waitUntil(timeout: .seconds(10), "The sent prompt shows in the transcript.") { try self.transcriptMessage(prompt) != nil }
            let messages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
            try assert(messages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == prompt }, "History holds the prompt.")
            let generated = try runCLI(["task", "title", taskID, "--prompt", prompt])["result"]
            if variant == "title-success" {
                let generatedTitle = try unwrap(generated as? [String: Any], "generated title")
                try assert(generatedTitle["title"] as? String == expectedTitle, "task title reproduces the title: \(generatedTitle)")
                try assert(generatedTitle["provider"] as? String == "claude", "task title names Claude: \(generatedTitle)")
            } else {
                try assert(generated == nil || generated is NSNull, "A provider that returns no title leaves the caller to fall back.")
            }
            try waitUntil(timeout: .seconds(15), "The Claude turn should settle before reconciling.") {
                (try? self.taskRecord(id: taskID)?["status"] as? String) != "In Progress"
            }
            let settled = try unwrap(try taskRecord(id: taskID), "settled task")
            let reconciled = try cli(["task", "reconcile", taskID])
            try assert(reconciled["id"] as? String == taskID, "reconcile returns the task")
            try assert(reconciled["status"] as? String == settled["status"] as? String, "reconcile keeps the status")
            try assert(reconciled["title"] as? String == expectedTitle, "reconcile keeps the title")
            try click(waitFor("back-to-board-button"))
            _ = try waitFor("name:\(expectedTitle)", timeout: .seconds(10))
        }
    }

    // case-contract: test_conversation_runs_concurrent_claude_sends_in_parallel | Claude turns for different conversations run at the same time instead of queueing on a shared turn slot. While one task's turn is held active, a second task's send starts in its own Claude process, runs its own tool, and completes with its own user and assistant messages before the held turn is released. Each turn's process uses its own task working directory, each conversation keeps only its own activity rows and measured durations, diagnostics record no queued-slot event and no prompt text, and the second conversation's answer is available while the first turn is still running. The held conversation first completes a turn with a tool call. Before the held turn reports anything, its mid-turn history has only its question after that turn, with no assistant message or activity of its own, and it shows only a Thinking row with a spinner in place of an empty Working for, despite the earlier turn's tool call; once the turn settles, opening its Worked for shows no Thinking row.
    func test_conversation_runs_concurrent_claude_sends_in_parallel() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-parallel-sends")
        try launchApp(defaultParent: fixture.parent.path)
        let firstID = try unwrap(try cli([
            "task", "create", "--title", "Held Claude conversation", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        let secondID = try unwrap(try cli([
            "task", "create", "--title", "Parallel Claude conversation", "--prompt", "Fixture task description.", "--repo", fixture.secondary.path, "--provider", "claude",
        ])["id"] as? String)
        let ready = executable.path + ".concurrent-turn-ready"
        let release = URL(fileURLWithPath: executable.path + ".concurrent-turn-release")
        defer {
            if fileExists(ready) { try? "Release the first Claude turn.\n".write(to: release, atomically: true, encoding: .utf8) }
        }
        let firstPrompt = "Please hold-claude-turn-for-concurrency."
        let secondPrompt = "Inspect the workspace while the other conversation is busy."
        try openTask(named: "Held Claude conversation")
        // An earlier turn with a tool call stays inline above the held turn; it is not this turn's activity.
        let earlierPrompt = "Summarize the release notes."
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(earlierPrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "The earlier tool-using turn should finish before the held turn starts.") {
            try self.fixtureTurnCount(executable, containing: earlierPrompt) > 0 && self.noTurnIsRunning()
        }
        let earlierActivityIDs = Set((try cli(["conversation", "history", firstID])["activities"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        try assert(earlierActivityIDs.contains("toolu_chat_read"), "The earlier turn should record its tool call.")
        try click(waitFor("message-composer"))
        try type(firstPrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The first Claude turn should be active before the second conversation starts.") { self.fileExists(ready) }
        _ = try waitFor("conversation-tool-call-toolu_chat_read", timeout: .seconds(10))
        // Nothing has been reported yet, so Thinking stands in for an empty Working for.
        let thinking = try waitFor("codex-activity-thinking", timeout: .seconds(10))
        try assert(thinking.label == "Thinking…" || thinking.name == "Thinking…", "The row reads Thinking…: \(thinking)")
        try assert(try query("codex-activity-disclosure") == nil, "An empty Working for should not render beside Thinking.")
        let heldHistory = try cli(["conversation", "history", firstID])
        let heldMessages = heldHistory["messages"] as? [[String: Any]] ?? []
        let heldQuestionIndex = try unwrap(heldMessages.lastIndex { ($0["role"] as? String) == "user" && ($0["text"] as? String) == firstPrompt }, "held question")
        try assert(heldMessages[(heldQuestionIndex + 1)...].allSatisfy { ($0["role"] as? String) != "assistant" }, "The held turn should have no assistant message yet.")
        try assert(Set((heldHistory["activities"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }).isSubset(of: earlierActivityIDs),
                   "The held turn should have no activity of its own yet.")
        try attach("Thinking before the turn reports progress")

        // Both turns run inside this one Playhouse process: the second conversation must be usable
        // and answer while the first is held.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Parallel Claude conversation")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(secondPrompt)
        let parallelSend = try waitFor("send-message-button")
        try assert(parallelSend.enabled, "A Claude turn in another conversation must not block this conversation's composer.")
        try click(parallelSend)
        try waitUntil(timeout: .seconds(30), "The parallel conversation should show its own answer while the other turn is held.") {
            self.transcriptContains("Inspection done: the workspace is ready.")
        }
        try assert(try taskRecord(id: firstID)?["status"] as? String == "In Progress", "The held turn must still be running when the parallel conversation finishes.")
        try waitStatus(secondID, "Waiting Response", timeout: .seconds(15))
        let diagnosticText = String(decoding: try JSONSerialization.data(withJSONObject: try diagnosticEvents()), as: UTF8.self)
        try assert(!diagnosticText.contains("claude.turn.queued"), "Parallel Claude turns must not wait on a shared turn slot.")
        try assert(!diagnosticText.contains(firstPrompt) && !diagnosticText.contains(secondPrompt), "Diagnostics hold no prompt text.")

        try "Release the first Claude turn.\n".write(to: release, atomically: true, encoding: .utf8)
        try waitStatus(firstID, "Waiting Response", timeout: .seconds(20))
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Held Claude conversation")
        try waitUntil(timeout: .seconds(20), "The held conversation should show its own answer once released.") { try self.transcriptMessage("OK.") != nil }
        // Opening the settled, still empty Worked for must not bring Thinking back.
        let disclosure = try waitFor("codex-activity-disclosure", timeout: .seconds(10)) { $0.label.hasPrefix("Worked for") }
        try click(disclosure)
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(5)) { $0.value == "Expanded, down chevron" }
        try assert(try query("codex-activity-thinking") == nil, "Thinking should disappear once the turn settles.")

        let firstHistory = try cli(["conversation", "history", firstID])
        let firstMessages = firstHistory["messages"] as? [[String: Any]] ?? []
        try assert(firstMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == firstPrompt }, "The held history keeps its prompt.")
        try assert(firstMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "OK." }, "The held history keeps its answer.")
        let secondHistory = try cli(["conversation", "history", secondID])
        let secondMessages = secondHistory["messages"] as? [[String: Any]] ?? []
        try assert(secondMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == secondPrompt }, "The parallel history keeps its prompt.")
        try assert(secondMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "Inspection done: the workspace is ready." },
                   "The parallel history keeps its answer.")
        // Activity rows and their measured durations belong to the conversation that ran them.
        let parallelRows = (secondHistory["activities"] as? [[String: Any]] ?? []).filter { ($0["id"] as? String) == "toolu_read" }
        try assert(parallelRows.count == 1, "The parallel conversation should keep its own activity row.")
        try assert(parallelRows.first?["status"] as? String == "completed", "The parallel row completed.")
        try assert(parallelRows.first?["durationMs"] as? Int ?? 0 > 0, "The parallel conversation's activity should persist its measured duration.")
        try assert((firstHistory["activities"] as? [[String: Any]] ?? []).allSatisfy { ($0["id"] as? String) != "toolu_read" },
                   "The held conversation must not inherit the parallel conversation's activity.")

        // Each turn ran its CLI process inside its own task worktree.
        let turns = fixtureHistoryTurns(executable)
        func workingDirectory(forPrompt prompt: String) -> String? {
            turns.first { ($0["userText"] as? String) == prompt }.flatMap { $0["cwd"] as? String }
        }
        let firstWorktree = try unwrap((try taskRecord(id: firstID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String)
        let secondWorktree = try unwrap((try taskRecord(id: secondID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String)
        try assert(workingDirectory(forPrompt: firstPrompt).map { realPath(URL(fileURLWithPath: $0)) } == realPath(URL(fileURLWithPath: firstWorktree)),
                   "The held turn runs in its own worktree.")
        try assert(workingDirectory(forPrompt: secondPrompt).map { realPath(URL(fileURLWithPath: $0)) } == realPath(URL(fileURLWithPath: secondWorktree)),
                   "The parallel turn runs in its own worktree.")
    }

    // case-contract: test_conversation_isolates_failing_claude_turn_from_parallel_send | A failing Claude turn does not disturb a conversation running in parallel. While one task's turn is held and then fails, a second task's send from a separate process completes on its own session and reaches Waiting Response; the failing task keeps its user message in its conversation, where the open and reopened task show it, with an empty composer and no unsent draft, records no final answer, and its provider process exit is the only failure in diagnostics. The UI shows the parallel answer after reopening its task with fresh history. While the failing task's conversation is open and its turn held, the parallel turn starts, finishes and advances only its own revision: CLI/XPC runtime still reports the held session active and interruptible and the parallel session inactive, and the open conversation still offers an enabled Stop and never shows the parallel answer.
    func test_conversation_isolates_failing_claude_turn_from_parallel_send() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-parallel-failure")
        try launchApp(defaultParent: fixture.parent.path)
        let firstID = try unwrap(try cli([
            "task", "create", "--title", "Failing Claude conversation", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        let secondID = try unwrap(try cli([
            "task", "create", "--title", "Unaffected Claude conversation", "--prompt", "Fixture task description.", "--repo", fixture.secondary.path, "--provider", "claude",
        ])["id"] as? String)
        let ready = executable.path + ".concurrent-turn-ready"
        let release = URL(fileURLWithPath: executable.path + ".concurrent-turn-release")
        defer {
            if fileExists(ready) { try? "Fail the first Claude turn.\n".write(to: release, atomically: true, encoding: .utf8) }
        }
        let firstPrompt = "Please fail-after-hold-claude-turn-for-concurrency."
        let secondPrompt = "Second Claude turn after failure."
        try openTask(named: "Failing Claude conversation")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(firstPrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The failing turn should be held.") { self.fileExists(ready) }
        let secondProcess = try startCLIProcess(["conversation", "send", secondID, "--message", secondPrompt],
                                                extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": executable.path])
        let secondResult = try finishCLIProcess(secondProcess)
        try assert(secondResult["ok"] as? Bool == true, "The parallel send succeeds: \(secondResult)")
        try assert(try taskRecord(id: firstID)?["status"] as? String == "In Progress", "The failing turn must still be held while the parallel conversation completes.")
        try waitStatus(secondID, "Waiting Response", timeout: .seconds(10))
        // The open conversation follows only its own runtime state: its held turn still shows as
        // running and can be stopped, and the other answer stays out.
        let heldSessionID = try unwrap(try taskRecord(id: firstID)?["claudeSessionID"] as? String, "held session")
        let parallelSessionID = try unwrap(try taskRecord(id: secondID)?["claudeSessionID"] as? String, "parallel session")
        try assert(heldSessionID != parallelSessionID, "Each conversation has its own session.")
        let runtime = try cli(["conversation", "runtime"])
        try assert((runtime["activeThreadIDs"] as? [String] ?? []).contains(heldSessionID), "The held turn stays active.")
        try assert((runtime["interruptibleThreadIDs"] as? [String] ?? []).contains(heldSessionID), "The held turn stays interruptible.")
        try assert(!(runtime["activeThreadIDs"] as? [String] ?? []).contains(parallelSessionID), "The parallel turn has ended.")
        try assert((runtime["conversationRevisions"] as? [String: Any])?[secondID] != nil, "The parallel turn advanced its own revision.")
        let heldStop = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(heldStop.enabled, "Stop stays enabled while the open conversation's own turn is held.")
        try assert(try transcriptMessage("OK.") == nil, "The parallel conversation's answer must not appear in the open one.")
        try attach("Open conversation keeps its held turn after a parallel task answers")

        try "Fail the first Claude turn.\n".write(to: release, atomically: true, encoding: .utf8)
        func failures() -> [[String: Any]] {
            ((try? diagnosticEvents()) ?? []).filter { $0["event"] as? String == "claude.process.exited" && $0["exitStatus"] as? String == "1" }
        }
        try waitUntil(timeout: .seconds(15), "The failing Claude process exit should be recorded.") { !failures().isEmpty }
        let firstSessionID = try unwrap(try taskRecord(id: firstID)?["claudeSessionID"] as? String)
        try assert(Set(failures().compactMap { $0["activeThreadID"] as? String }) == [firstSessionID],
                   "Only the failing conversation's Claude process should exit with a failure.")
        // The failed send keeps its prompt in the conversation, so it isn't also returned to the composer.
        _ = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(try transcriptMessage(firstPrompt) != nil, "The failing turn's prompt stays in its conversation.")
        try assert((try waitFor("message-composer").text ?? "").isEmpty, "The failing turn's prompt must not return to the composer.")
        try assert(try taskRecord(id: firstID)?["hasUnsentDraft"] as? Bool == false, "The failing turn's prompt must not be saved as an unsent draft.")
        try attach("Failed Claude turn keeps its prompt in the conversation with an empty composer")

        let firstMessages = try cli(["conversation", "history", firstID])["messages"] as? [[String: Any]] ?? []
        try assert(firstMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == firstPrompt }, "The failing history keeps its prompt.")
        try assert(!firstMessages.contains { $0["phase"] as? String == "final_answer" }, "The failing history records no final answer.")
        let secondMessages = try cli(["conversation", "history", secondID])["messages"] as? [[String: Any]] ?? []
        try assert(secondMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == secondPrompt }, "The parallel history keeps its prompt.")
        try assert(secondMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "OK." }, "The parallel history keeps its answer.")

        try click(waitFor("back-to-board-button"))
        try openTask(named: "Failing Claude conversation")
        try waitUntil(timeout: .seconds(15), "Reopening keeps the failing prompt in the conversation.") { try self.transcriptMessage(firstPrompt) != nil }
        try assert((try waitFor("message-composer").text ?? "").isEmpty, "Reopening must not restore the failing prompt to the composer.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Unaffected Claude conversation")
        try waitUntil(timeout: .seconds(15), "The reopened UI should show the parallel answer from persisted history.") { try self.transcriptMessage("OK.") != nil }
    }

    // case-contract: test_claude_stop_leaves_parallel_conversation_running | Stopping one Claude turn pauses only that conversation while a second Claude conversation runs in parallel. The parallel conversation answers and keeps its own activity rows and measured durations while the first turn is still thinking; the stopped task moves to Waiting Response with no failure reason, records no answer, and leaves the parallel task's Waiting Response result untouched. A fresh CLI/XPC read confirms both results.
    func test_claude_stop_leaves_parallel_conversation_running() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-parallel-stop")
        try launchApp(defaultParent: fixture.parent.path)
        let stoppedID = try unwrap(try cli([
            "task", "create", "--title", "Stopped Claude conversation", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        let runningID = try unwrap(try cli([
            "task", "create", "--title", "Running Claude conversation", "--prompt", "Fixture task description.", "--repo", fixture.secondary.path, "--provider", "claude",
        ])["id"] as? String)
        let ready = executable.path + ".interrupt-ready"
        let received = executable.path + ".interrupt-received"
        let release = URL(fileURLWithPath: executable.path + ".interrupt-release")
        defer {
            if fileExists(ready) { try? "acknowledge interrupt\n".write(to: release, atomically: true, encoding: .utf8) }
        }
        // The parallel conversation's steps take longer than the fixture's default 30-second hold.
        try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: URL(fileURLWithPath: executable.path + ".interrupt-hold-seconds"))
        let parallelPrompt = "Inspect the workspace while the other conversation is busy."
        try openTask(named: "Stopped Claude conversation")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Hold until stopped.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "Claude should be actively thinking in the first conversation before the second one starts.") { self.fileExists(ready) }

        // The second conversation runs its own Claude turn in this same process.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Running Claude conversation")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(parallelPrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "The parallel conversation should answer while the other turn is still thinking.") {
            self.transcriptContains("Inspection done: the workspace is ready.")
        }
        try waitStatus(runningID, "Waiting Response", timeout: .seconds(15))
        try assert(try taskRecord(id: stoppedID)?["status"] as? String == "In Progress", "The first turn still thinks.")

        try click(waitFor("back-to-board-button"))
        try openTask(named: "Stopped Claude conversation")
        let stop = try waitFor("pause-response-button", timeout: .seconds(10)) { $0.enabled }
        try click(stop)
        try waitStatus(stoppedID, "Waiting Response", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Claude should receive its native interrupt for the stopped conversation.") { self.fileExists(received) }
        try Data("acknowledge interrupt\n".utf8).write(to: release)
        _ = try waitFor("continue-response-button", timeout: .seconds(20))

        // Only the stopped conversation carries the paused result.
        try assert(try taskRecord(id: stoppedID)?["status"] as? String == "Waiting Response", "The stopped task waits.")
        try assert(try taskRecord(id: stoppedID)?["statusMessage"] as? String == nil, "A user-requested stop should not leave a failure reason.")
        try assert(try taskRecord(id: runningID)?["status"] as? String == "Waiting Response", "The parallel task waits.")
        try assert(try taskRecord(id: runningID)?["statusMessage"] as? String == nil, "Stopping one conversation must not mark the parallel conversation as failed.")
        let stoppedHistory = try cli(["conversation", "history", stoppedID])
        try assert(!(stoppedHistory["messages"] as? [[String: Any]] ?? []).contains { $0["phase"] as? String == "final_answer" },
                   "The stopped conversation must not record an answer.")
        let runningHistory = try cli(["conversation", "history", runningID])
        let runningMessages = runningHistory["messages"] as? [[String: Any]] ?? []
        try assert(runningMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == parallelPrompt }, "The parallel history keeps its prompt.")
        try assert(runningMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "Inspection done: the workspace is ready." },
                   "The parallel history keeps its answer.")
        let runningRows = (runningHistory["activities"] as? [[String: Any]] ?? []).filter { ($0["id"] as? String) == "toolu_read" }
        try assert(runningRows.count == 1, "The parallel conversation should keep its own activity row.")
        try assert(runningRows.first?["durationMs"] as? Int ?? 0 > 0, "The parallel row keeps its measured duration.")
        try assert((stoppedHistory["activities"] as? [[String: Any]] ?? []).allSatisfy { ($0["id"] as? String) != "toolu_read" },
                   "The stopped conversation must not inherit the parallel conversation's activity.")
    }

    // case-contract: test_conversation_serializes_concurrent_sends | Two concurrent sends for the same task are serialized across the app and CLI/XPC paths against the local Codex app-server fixture; the second waits for the first, both complete on the persisted thread, the task remains In Progress while a send is active, and successful turns without outcome calls finish in Waiting Response.
    func test_conversation_serializes_concurrent_sends() throws {
        let sharedFixture = fixture.root.appendingPathComponent("codex-fixture-concurrent-serial-success-wait")
        try assert(FileManager.default.isExecutableFile(atPath: sharedFixture.path), "The serial Codex fixture is installed.")
        for suffix in ["resolve-ready", "resolve-continue", "serial-second-turn-started", "history"] {
            try? FileManager.default.removeItem(atPath: sharedFixture.path + ".\(suffix)")
        }
        codexFixtureExecutable = sharedFixture.path
        try launchApp(defaultParent: fixture.parent.path)
        let task = try cli(["task", "create", "--title", "Concurrent conversation sends", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let taskID = try unwrap(task["id"] as? String)
        try assert(task["status"] as? String == "Backlog", "The task starts in Backlog.")
        let firstPrompt = "First serialized message."
        let secondPrompt = "Second serialized message."
        let firstReady = sharedFixture.path + ".resolve-ready"
        let firstRelease = URL(fileURLWithPath: sharedFixture.path + ".resolve-continue")
        let secondStarted = sharedFixture.path + ".serial-second-turn-started"
        var secondTurn: RunningCLIProcess?
        defer {
            if fileExists(firstReady) { try? "Release the first serialized turn.\n".write(to: firstRelease, atomically: true, encoding: .utf8) }
            if let secondTurn, secondTurn.process.isRunning { secondTurn.process.terminate(); secondTurn.process.waitUntilExit() }
        }
        try openTask(named: "Concurrent conversation sends")
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type(firstPrompt)
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The first UI send should pause in the local app-server fixture before the CLI send begins.") { self.fileExists(firstReady) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The active UI send should keep the task In Progress.")
        secondTurn = try startCLIProcess(["conversation", "send", taskID, "--message", secondPrompt],
                                         extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": sharedFixture.path])
        Thread.sleep(forTimeInterval: 0.25)
        try assert(secondTurn?.process.isRunning == true, "The second send should wait for the conversation-turn reservation held by the first send.")
        try assert(!fileExists(secondStarted), "The shared app-server fixture must not receive the second turn until the first send releases its reservation.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "A queued same-task send must not mark the task Blocked.")

        try "Release the first serialized turn.\n".write(to: firstRelease, atomically: true, encoding: .utf8)
        _ = try waitFor("send-message-button", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(15), "The CLI send should start after the UI turn releases its reservation.") { self.fileExists(secondStarted) }
        let secondResponse = try finishCLIProcess(try unwrap(secondTurn))
        try assert(secondResponse["ok"] as? Bool == true, "The second send succeeds: \(secondResponse)")

        let savedHistory = fixtureHistory(sharedFixture)
        // Playhouse's private outcome reminders are separate turns, not user messages.
        let persistedTurns = try unwrap(savedHistory["messages"] as? [[String: Any]], "fixture messages")
        let persistedPrompts = persistedTurns.compactMap { $0["userMessage"] as? String }.filter { !$0.hasPrefix("Playhouse internal outcome nudge:") }
        try assert(persistedPrompts == [firstPrompt, secondPrompt], "Both messages should persist in the same local Codex thread history: \(persistedPrompts)")
        let threadID = try unwrap(savedHistory["threadID"] as? String, "thread ID")
        let protocolEvents = try unwrap(savedHistory["events"] as? [[String: Any]], "events")
        let threadMethods = protocolEvents.compactMap { $0["method"] as? String }.filter { $0.hasPrefix("thread/") }
        try assert(threadMethods.filter { $0 == "thread/start" }.count == 1, "One thread start: \(threadMethods)")
        try assert(threadMethods.filter { $0 == "thread/resume" }.count >= 1, "At least one thread resume: \(threadMethods)")
        try assert(protocolEvents.allSatisfy { $0["threadID"] as? String == threadID }, "Every event is on the one thread.")
        try assert(persistedTurns.allSatisfy { $0["threadID"] as? String == threadID }, "Every turn is on the one thread.")
        let turnIDs = persistedTurns.filter { ($0["userMessage"] as? String)?.hasPrefix("Playhouse internal outcome nudge:") != true }.compactMap { $0["turnID"] as? String }
        try assert(turnIDs.count == 2 && Set(turnIDs).count == 2, "Each concurrent send should use a distinct Codex turn ID: \(turnIDs)")
        try assert(protocolEvents.filter { $0["method"] as? String == "turn/start" }.compactMap { $0["turnID"] as? String }
                   == persistedTurns.compactMap { $0["turnID"] as? String }, "turn/start events match the persisted turns.")
        let completed = try unwrap(try taskRecord(id: taskID))
        try assert(completed["codexThreadID"] as? String == threadID, "The task keeps the thread.")
        try assert(completed["status"] as? String == "Waiting Response", "The task finishes in Waiting Response: \(String(describing: completed["status"]))")

        try relaunchApp()
        try assertTaskVisible("Concurrent conversation sends", inColumn: "Waiting Response")
        try openTask(named: "Concurrent conversation sends")
        try assert(try revealWholeTranscript(), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        try assert(try scrollTranscriptUntilExists("user-message-*", containing: firstPrompt) != nil,
                   "Reopening the task should retain the first completed send in conversation history.")
        try assert(try scrollTranscriptUntilExists("user-message-*", containing: secondPrompt) != nil,
                   "Reopening the task should load the completed second send from the real app-server thread.")
    }

    /// Waits for the task's stored status, as the macOS cases' `waitUntil { status == … }`.
    func waitStatus(_ taskID: String, _ status: String, timeout: Duration) throws {
        try waitUntil(timeout: timeout, "The task should reach \(status); it is \(String(describing: try? taskRecord(id: taskID)?["status"])).") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == status
        }
    }
}

extension LinuxUIFixture {
    static let cases15: [String: LinuxUICase] = [
        "test_conversation_persists_unsent_comments": { try $0.test_conversation_persists_unsent_comments() },
        "test_side_chat_and_comment_reopen_from_highlighted_text": { try $0.test_side_chat_and_comment_reopen_from_highlighted_text() },
        "test_side_chat_keeps_answering_after_bubble_closes": { try $0.test_side_chat_keeps_answering_after_bubble_closes() },
        "test_claude_auto_branch_uses_generated_title_and_fallback": { try $0.test_claude_auto_branch_uses_generated_title_and_fallback() },
        "test_conversation_runs_concurrent_claude_sends_in_parallel": { try $0.test_conversation_runs_concurrent_claude_sends_in_parallel() },
        "test_conversation_isolates_failing_claude_turn_from_parallel_send": { try $0.test_conversation_isolates_failing_claude_turn_from_parallel_send() },
        "test_claude_stop_leaves_parallel_conversation_running": { try $0.test_claude_stop_leaves_parallel_conversation_running() },
        "test_conversation_serializes_concurrent_sends": { try $0.test_conversation_serializes_concurrent_sends() },
    ]
}
