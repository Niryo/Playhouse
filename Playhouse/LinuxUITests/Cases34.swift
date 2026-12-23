import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases34.swift.
extension LinuxUIFixture {
    /// The luminance (0 to 1) of every screen pixel in column `x` from `top` to `bottom`,
    /// top to bottom.
    fileprivate func screenColumnLuminance(x: Int, top: Int, bottom: Int) throws -> [Double] {
        let script = """
            import sys, json
            from PIL import ImageGrab
            x, y0, y1 = map(int, sys.argv[1:4])
            image = ImageGrab.grab(bbox=(x, y0, x + 1, y1 + 1)).convert('RGB')
            print(json.dumps([(0.299 * r + 0.587 * g + 0.114 * b) / 255 for r, g, b in (image.getpixel((0, yy)) for yy in range(y1 - y0 + 1))]))
            """
        let output = try command("/usr/bin/python3", ["-c", script, String(x), String(top), String(bottom)])
        return try JSONDecoder().decode([Double].self, from: output)
    }

    /// The luminance (0 to 1) of every screen pixel in row `y` from `left` to `right`, left to right.
    fileprivate func screenRowLuminance(y: Int, left: Int, right: Int) throws -> [Double] {
        let script = """
            import sys, json
            from PIL import ImageGrab
            y, x0, x1 = map(int, sys.argv[1:4])
            image = ImageGrab.grab(bbox=(x0, y, x1 + 1, y + 1)).convert('RGB')
            print(json.dumps([(0.299 * r + 0.587 * g + 0.114 * b) / 255 for r, g, b in (image.getpixel((xx, 0)) for xx in range(x1 - x0 + 1))]))
            """
        let output = try command("/usr/bin/python3", ["-c", script, String(y), String(left), String(right)])
        return try JSONDecoder().decode([Double].self, from: output)
    }

    // case-contract: test_standalone_chat_new_page_skips_last_page_context | A standalone chat's next message can start a new page, so it runs without the last page's context. Without it, a message continues the active page and resumes that page's provider session. The CLI's conversation send --new-page, and in the chat the small New page plus button, centered on the line between the chat and its composer (absent from an empty chat), open a page titled "New page" that Playhouse marks as the user's own, before the turn, whose turn starts a fresh provider session, never resuming the last page's: its prompt carries a Playhouse page header naming that "New page" as the current page, telling the agent the user started it for a new topic and to name it in close-turn, and listing the earlier page by title and ID only so it can still be read, while none of the last page's turns travel with it. While the turn runs it is already on that page, still titled "New page" with no messages, and the chat shows a "New page" separator without a remove button above the sent message and no plus button. The agent's close-turn --new-title names that page instead of opening another one, so the chat gains exactly one page, holding the turn, the earlier page keeps its own messages, and the next message without New page resumes the new page's session; a close-turn with --continues true and no title leaves the page to the fallback classifier, which names it from the message, so it never keeps its placeholder title. A New page send that fails leaves its empty page, which another New page send reuses, running there in a fresh session that opens with the New page header again and names it, and a send without New page instead removes it and continues the page before it, resuming that page's session; in the chat, a New page send that fails keeps its removable New page separator, so the next message still starts that page. In the chat, pressing the button replaces it with a "New page" separator with a remove button; removing it brings the button back and the next message continues the active page, and once a message is sent with it the turn sits under the page's separator showing its real title and the button comes back; no plus button shows while any turn runs, a plain one included. --new-page on a board task is invalid_argument. The page is opened in Playhouse's provider-neutral turn path before the provider session is chosen and the header reaches either provider as the same seeded context, so one representative provider (Claude) covers the case.
    func test_standalone_chat_new_page_skips_last_page_context() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-chat-new-page")
        let executable = URL(fileURLWithPath: try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture"))
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try openStandaloneChatSidebar()
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")
        let firstPrompt = "Name the largest moon of Jupiter."
        let newPagePrompt = "Suggest a quick pasta dinner."
        let newPageAnswer = "Cacio e pepe takes fifteen minutes."
        let headerLine = "The user started this new page for their message"
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try assert(try query("new-chat-page-button") == nil, "An empty chat has no page to leave, so it offers no New page button.")

        func fixtureTurns(endingWith prompt: String) -> [[String: Any]] {
            fixtureHistoryTurns(executable).filter {
                let text = ($0["userText"] as? String) ?? ""
                return text.hasSuffix(prompt) && !text.hasPrefix("Classify the latest user message")
            }
        }
        func typeAndSend(_ prompt: String) throws {
            try typeIntoField("message-composer", text: prompt)
            try click(waitFor("send-message-button"))
        }
        func send(_ prompt: String) throws {
            let before = fixtureTurns(endingWith: prompt).count
            try typeAndSend(prompt)
            try waitUntil(timeout: .seconds(30), "The chat turn \(prompt) should finish.") {
                fixtureTurns(endingWith: prompt).count > before && ((try? self.noTurnIsRunning()) ?? false)
            }
        }
        func status() throws -> [String: Any] { try cli(["chat", "status"]) }
        func activePage() throws -> [String: Any] { try unwrap(try status()["activePage"] as? [String: Any], "active page") }
        func page(_ id: String) throws -> [String: Any] {
            try unwrap(try cli(["chat", "page", "read", id])["page"] as? [String: Any], "page")
        }
        func pageTexts(_ id: String) throws -> [String] {
            try unwrap(try cli(["chat", "page", "read", id])["messages"] as? [[String: Any]], "page messages")
                .compactMap { $0["text"] as? String }
        }
        func pageIDs() throws -> [String] {
            try unwrap(try cli(["chat", "page", "list"])["pages"] as? [[String: Any]], "pages").compactMap { $0["id"] as? String }
        }
        func newestSentMessage() throws -> AccessibleElement {
            try unwrap(try transcriptBubbles(containing: newPagePrompt).max { $0.top < $1.top }, "sent message")
        }

        try send(firstPrompt)
        let firstPage = try activePage()
        let firstSession = try unwrap(fixtureTurns(endingWith: firstPrompt).last?["sessionID"] as? String, "first session")
        var button = try waitFor("new-chat-page-button", timeout: .seconds(10))
        var composer = try waitFor("message-composer")
        try assert(button.bottom < composer.top, "The button sits above the composer.")
        let buttonRule = try waitFor("new-chat-page-rule")
        try assert(buttonRule.width > button.width * 4, "The rule runs across the chat on both sides of the button.")
        // The composer's box sits inside 28 points of side padding; the line between the chat and
        // the composer runs past it on both sides, which a rule inside the composer could not.
        // GTK's accessible frame of chat-composer takes in that padding (macOS's is the box's
        // own), so the box's edges are read from where its border is drawn: along the editor's
        // middle row, inward from the padded frame's sides, and down the column 40 points inside
        // the box's left edge, below the rule.
        let composerArea = try waitFor("chat-composer")
        let editor = try waitFor("message-composer")
        let row = try screenRowLuminance(y: editor.midY, left: composerArea.left, right: composerArea.right - 1)
        // The background a few pixels inside each side of the padded frame, whose own edge can be a border.
        let inside = 4
        let boxLeftOffset = try unwrap(row.indices.dropFirst(inside).first { abs(row[$0] - row[inside]) > 0.03 }, "the composer box's left border")
        let boxRightOffset = try unwrap(row.indices.dropLast(inside + 1).last { abs(row[$0] - row[row.count - 1 - inside]) > 0.03 }, "the composer box's right border")
        let boxLeft = composerArea.left + boxLeftOffset, boxRight = composerArea.left + boxRightOffset + 1
        let boxColumn = try screenColumnLuminance(x: boxLeft + 40, top: buttonRule.bottom, bottom: max(editor.top, buttonRule.bottom + 40))
        let boxTopOffset = try unwrap(boxColumn.indices.first { abs(boxColumn[$0] - boxColumn[0]) > 0.03 }, "the composer box's top border")
        let composerBox = (left: boxLeft, right: boxRight, top: buttonRule.bottom + boxTopOffset,
                           bounds: [boxLeft, buttonRule.bottom + boxTopOffset, boxRight - boxLeft, 0])
        try attach("standalone-chat-new-page-button")
        try assert(composerBox.left - composerArea.left >= 20 && composerArea.right - composerBox.right >= 20,
                   "The composer's box sits inside its side padding: box \(composerBox.bounds) area \(composerArea.bounds)")
        try assert(buttonRule.left <= composerBox.left - 20, "The plus sits on the line between the chat and its composer, which runs past the composer's left edge: rule \(buttonRule.bounds) composer \(composerBox.bounds)")
        try assert(buttonRule.right >= composerBox.right + 20, "The plus sits on the line between the chat and its composer, which runs past the composer's right edge: rule \(buttonRule.bounds) composer \(composerBox.bounds)")
        try assert(abs(buttonRule.midX - button.midX) <= 2, "The button sits centered on its rule: \(buttonRule.bounds) \(button.bounds)")
        try assert(abs(buttonRule.midY - button.midY) <= 2, "The rule passes through the button's middle: \(buttonRule.bounds) \(button.bounds)")
        // The rule's hairlines are drawn: halfway between each end of the rule and the button, the
        // pixel column holds one line that stands out from the background, level with the button's middle.
        let sideColumns = [("left", (buttonRule.left + button.left) / 2), ("right", (button.right + buttonRule.right) / 2)]
        for (side, x) in sideColumns {
            let column = try screenColumnLuminance(x: x, top: buttonRule.top, bottom: buttonRule.bottom - 1)
            let background = column[0]
            let deltas = column.map { abs($0 - background) }
            let lineRow = try unwrap(deltas.indices.max { deltas[$0] < deltas[$1] }, "line row")
            try assert(deltas[lineRow] > 0.03, "The \(side) hairline of the page rule is drawn.")
            try assert(abs(Double(buttonRule.top + lineRow) - Double(button.top) - Double(button.height) / 2) <= 1.5,
                       "The \(side) hairline passes through the button's middle.")
            try assert(deltas.filter { $0 > 0.03 }.count <= 2, "The \(side) side shows one thin line, not a filled band.")
        }
        // That line is the only one: in the same columns, nothing is drawn between it and the top
        // border of the composer's box, where the chat-composer element's frame begins.
        let firstRow = button.midY + 2
        let lastRow = composerBox.top - 3
        try assert(lastRow > firstRow, "The composer's box sits below the plus's line.")
        for (side, x) in sideColumns {
            let column = try screenColumnLuminance(x: x, top: firstRow, bottom: lastRow)
            let background = column[column.count - 1]
            try assert((column.map { abs($0 - background) }.max() ?? 0) <= 0.03,
                       "No second line sits on the \(side) between the plus's line and the composer.")
        }
        try attachRegionScreenshot([buttonRule, composer], named: "standalone-chat-new-page-button-close-up")

        // Pressing it adds the New page separator in its place; removing it brings the button back.
        try click(button)
        var separator = try waitFor("new-chat-page-separator", timeout: .seconds(5))
        let title = try waitFor("new-chat-page-title")
        try assert((title.value ?? title.label) == "New page" || title.label == "New page", "The separator is titled New page: \(title)")
        _ = try waitFor("new-chat-page-remove")
        try assert(try query("new-chat-page-button") == nil, "The button gives way to the new page's separator.")
        composer = try waitFor("message-composer")
        try assert(separator.bottom < composer.top, "The separator sits above the composer.")
        try attach("standalone-chat-new-page-separator")
        try attachRegionScreenshot([separator, composer], named: "standalone-chat-new-page-separator-close-up")
        try click(waitFor("new-chat-page-remove"))
        _ = try waitFor("new-chat-page-button", timeout: .seconds(5))
        try assert(try query("new-chat-page-separator") == nil, "Removing the new page removes its separator.")

        // With the page removed, the message continues the active page in its session.
        try send(newPagePrompt)
        let continued = try unwrap(fixtureTurns(endingWith: newPagePrompt).last, "continued turn")
        try assert(continued["resumed"] as? Bool == true, "A message without New page resumes the active page's session.")
        try assert(continued["sessionID"] as? String == firstSession, "The continued message keeps the first session.")
        try assert(!(continued["userText"] as? String ?? "").contains(headerLine), "A continued message carries no page header.")
        try assert(try activePage()["id"] as? String == firstPage["id"] as? String, "The message continues the active page.")

        // New page, then a message: a fresh session without the last page's turns. While the
        // turn runs, its page's separator stays above it, without a remove button or the plus.
        button = try waitFor("new-chat-page-button", timeout: .seconds(10))
        try click(button)
        _ = try waitFor("new-chat-page-separator", timeout: .seconds(5))
        let hold = URL(fileURLWithPath: executable.path + ".hold-new-page")
        let active = URL(fileURLWithPath: executable.path + ".new-page-active")
        let release = URL(fileURLWithPath: executable.path + ".new-page-release")
        try Data("Hold the New page turn.\n".utf8).write(to: hold)
        let before = fixtureTurns(endingWith: newPagePrompt).count
        try typeAndSend(newPagePrompt)
        try waitUntil(timeout: .seconds(30), "The New page turn is held.") { FileManager.default.fileExists(atPath: active.path) }
        separator = try waitFor("new-chat-page-separator", timeout: .seconds(10))
        try assert(try query("new-chat-page-remove") == nil, "A sent message's page can no longer be removed.")
        try assert(try query("new-chat-page-button") == nil, "No New page button while the turn runs.")
        try waitUntil(timeout: .seconds(10), "The separator sits above the sent message.") {
            guard let separator = try self.query("new-chat-page-separator") else { return false }
            return separator.bottom < (try newestSentMessage()).top
        }
        let running = try activePage()
        try assert(running["title"] as? String == "New page", "The running turn is on the user's page.")
        try assert(running["messageCount"] as? Int == 0, "The running page has no messages yet.")
        try attach("standalone-chat-new-page-turn-running")
        try attachRegionScreenshot([try waitFor("new-chat-page-separator"), try newestSentMessage()], named: "standalone-chat-new-page-turn-running-close-up")
        try Data("Release the New page turn.\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(30), "The New page turn should finish.") {
            fixtureTurns(endingWith: newPagePrompt).count > before && ((try? self.noTurnIsRunning()) ?? false)
        }
        let fresh = try unwrap(fixtureTurns(endingWith: newPagePrompt).last, "fresh turn")
        let freshText = fresh["userText"] as? String ?? ""
        try assert(fresh["resumed"] as? Bool == false, "A New page message never resumes the last page's session.")
        try assert(fresh["sessionID"] as? String != firstSession, "A New page message starts a fresh session.")
        try assert(freshText.contains("Current page: \"New page\" (id: "), "The header names the user's new page.")
        try assert(freshText.contains(headerLine), "The header tells the agent the user started a new topic.")
        try assert(freshText.contains("- \"\(firstPage["title"] as? String ?? "")\" (id: \(firstPage["id"] as? String ?? ""), "),
                   "The earlier page stays listed by title and ID.")
        for earlier in ["Ganymede", newPageAnswer, firstPrompt] {
            try assert(!freshText.contains(earlier), "None of the last page's turns travel with a New page message: \(earlier)")
        }
        try assert(try status()["missedPreviousPageSignal"] as? Bool == false, "The New page turn closed its page.")
        let newPage = try activePage()
        try assert(newPage["id"] as? String == running["id"] as? String, "The turn is filed on the page it ran on.")
        try assert(newPage["title"] as? String == "Pasta dinner", "close-turn names the user's page.")
        try assert(try pageIDs() == [newPage["id"] as? String, firstPage["id"] as? String].compactMap { $0 },
                   "close-turn names the user's page rather than opening another one.")
        try assert(try pageTexts(newPage["id"] as? String ?? "") == [newPagePrompt, newPageAnswer], "The New page turn is filed on the new page.")
        try assert(try pageTexts(firstPage["id"] as? String ?? "").count == 4, "The earlier page keeps its own messages.")
        try assert(try page(firstPage["id"] as? String ?? "")["closedAt"] as? String != nil, "The earlier page is closed.")
        try waitUntil(timeout: .seconds(10), "The sent turn sits under its page's separator, showing the page's real title.") {
            self.chatPageSeparatorIsVisible("Pasta dinner")
        }
        try waitUntil(timeout: .seconds(10), "The answer shows under the Pasta dinner page.") {
            self.chatTranscriptShows(newPageAnswer, belowPage: "Pasta dinner")
        }
        try assert(try query("new-chat-page-separator") == nil, "Sending the message uses up the new page.")
        button = try waitFor("new-chat-page-button", timeout: .seconds(10))
        try attach("standalone-chat-new-page-titled-after-send")
        if let titled = chatPageSeparators("Pasta dinner").last {
            try attachRegionScreenshot([titled, try newestSentMessage(), button], named: "standalone-chat-new-page-titled-close-up")
        }

        // The next message without New page continues the new page's session. No plus button
        // shows while any turn runs, a plain one included.
        try Data("Hold the plain turn.\n".utf8).write(to: hold)
        let beforeFollowUp = fixtureTurns(endingWith: newPagePrompt).count
        try typeAndSend(newPagePrompt)
        try waitUntil(timeout: .seconds(30), "The plain turn is held.") { FileManager.default.fileExists(atPath: active.path) }
        try assert(try query("new-chat-page-button") == nil, "No New page button while a plain turn runs.")
        try assert(try query("new-chat-page-separator") == nil, "A plain turn starts no new page.")
        try Data("Release the plain turn.\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(30), "The plain turn should finish.") {
            fixtureTurns(endingWith: newPagePrompt).count > beforeFollowUp && ((try? self.noTurnIsRunning()) ?? false)
        }
        let followUp = try unwrap(fixtureTurns(endingWith: newPagePrompt).last, "follow-up turn")
        try assert(followUp["resumed"] as? Bool == true, "The plain follow-up resumes the new page's session.")
        try assert(followUp["sessionID"] as? String == fresh["sessionID"] as? String, "The plain follow-up keeps the new page's session.")
        try assert(try activePage()["id"] as? String == newPage["id"] as? String, "The plain follow-up stays on the new page.")

        // A New page send that fails leaves its empty page; trying New page again reuses it.
        func failedNewPageSend() throws -> [String: Any] {
            try Data("Fail the New page turn.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".fail-new-page"))
            _ = try runCLI(["conversation", "send", chatID, "--message", newPagePrompt, "--new-page"], expectedStatus: 1)
            return try activePage()
        }
        let failed = try failedNewPageSend()
        try assert(failed["title"] as? String == "New page", "A failed New page send leaves its page titled New page.")
        try assert(failed["messageCount"] as? Int == 0, "A failed New page send leaves its page empty.")
        try assert(try failedNewPageSend()["id"] as? String == failed["id"] as? String, "Retrying New page reuses its unfilled page.")
        try assert(try pageIDs().count == 3, "The failed sends opened one page.")
        // Sending from the chat without New page then undoes that page and continues the page before it.
        _ = try waitFor("new-chat-page-button", timeout: .seconds(10))
        try assert(try query("new-chat-page-separator") == nil, "A CLI-opened New page leaves the chat's button in place.")
        try send(newPagePrompt)
        let undone = try unwrap(fixtureTurns(endingWith: newPagePrompt).last, "undone turn")
        try assert(undone["resumed"] as? Bool == true, "Without New page the message continues the earlier page's session.")
        try assert(undone["sessionID"] as? String == fresh["sessionID"] as? String, "The message resumes the earlier page's session.")
        try assert(!(undone["userText"] as? String ?? "").contains(headerLine), "A continued message carries no page header.")
        try assert(try activePage()["id"] as? String == newPage["id"] as? String, "The message continues the page before it.")
        try assert(try pageIDs() == [newPage["id"] as? String, firstPage["id"] as? String].compactMap { $0 }, "The unfilled New page is gone.")

        // A New page send from the chat that fails keeps its New page, so the next message
        // still starts it, on the same page, in a fresh session.
        try Data("Fail the New page turn.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".fail-new-page"))
        try click(waitFor("new-chat-page-button", timeout: .seconds(10)))
        _ = try waitFor("new-chat-page-separator", timeout: .seconds(5))
        try send(newPagePrompt)
        _ = try waitFor("new-chat-page-separator", timeout: .seconds(10))
        // The send's own separator shows until the failure returns the New page, which can be removed.
        _ = try waitFor("new-chat-page-remove", timeout: .seconds(10))
        try assert(try query("new-chat-page-button") == nil, "The kept New page takes the button's place.")
        let failedInChat = try activePage()
        try assert(failedInChat["title"] as? String == "New page", "The failed chat send keeps its New page.")
        try assert(failedInChat["messageCount"] as? Int == 0, "The kept New page is empty.")
        try attach("standalone-chat-new-page-kept-after-failed-send")
        try send(newPagePrompt)
        let retried = try unwrap(fixtureTurns(endingWith: newPagePrompt).last, "retried turn")
        try assert(retried["resumed"] as? Bool == false, "The retried New page message starts a fresh session.")
        try assert(retried["sessionID"] as? String != fresh["sessionID"] as? String, "The retry has its own session.")
        try assert((retried["userText"] as? String ?? "").contains(headerLine), "The retry opens with the New page header again.")
        try assert(!(retried["userText"] as? String ?? "").contains(newPageAnswer), "The retry carries none of the earlier page's turns.")
        let retriedPage = try activePage()
        try assert(retriedPage["id"] as? String == failedInChat["id"] as? String, "The retry lands on the kept page.")
        try assert(retriedPage["title"] as? String == "Pasta dinner", "The retry names the kept page.")
        try assert(try pageIDs().count == 3, "The retry opened no other page.")

        // An agent that closes a New page turn with --continues true and no title leaves the
        // page to the fallback classifier, which names it from the message.
        try Data("Continue the New page turn.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".continue-new-page"))
        try click(waitFor("new-chat-page-button", timeout: .seconds(10)))
        _ = try waitFor("new-chat-page-separator", timeout: .seconds(5))
        try send(newPagePrompt)
        try waitUntil(timeout: .seconds(30), "The user's page never keeps its placeholder title.") {
            ((try? status())?["missedPreviousPageSignal"] as? Bool) == false
                && ((try? activePage())?["title"] as? String) == "Classified pasta"
        }
        let named = try activePage()
        try assert(named["id"] as? String != retriedPage["id"] as? String, "The classified page is a page of its own.")
        try assert(try pageTexts(named["id"] as? String ?? "") == [newPagePrompt, newPageAnswer], "The classified page holds its turn.")
        try assert(try pageIDs().count == 4, "The chat has four pages.")
        try waitUntil(timeout: .seconds(10), "The classifier's title replaces New page in the transcript.") {
            self.chatPageSeparatorIsVisible("Classified pasta")
        }

        // Chat pages belong to the standalone chat only.
        let boardTask = try unwrap(try cli(["task", "create", "--title", "New page rejection", "--prompt", "Fixture task description."])["id"] as? String, "board task")
        try assertCLIError(try runCLI(["conversation", "send", boardTask, "--message", "Hello", "--new-page"], expectedStatus: 2), code: "invalid_argument")
    }
}

// MARK: - Optimized context helpers, as the macOS ones in PlayhouseUITests+Cases34.swift
extension LinuxUIFixture {
    fileprivate func createOptimizedTask(title: String, provider: String) throws -> String {
        let created = try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
        ])
        let id = try unwrap(created["id"] as? String, "task ID")
        _ = try waitFor("task-card-\(id)", timeout: .seconds(10))
        return id
    }

    fileprivate func sendOptimizedComposerMessage(_ text: String) throws {
        let composer = try waitFor("message-composer", timeout: .seconds(10))
        try click(composer)
        try type(text)
        try click(waitFor("send-message-button"))
    }

    fileprivate func optimizedClaudeTurns(executable: String) throws -> [[String: Any]] {
        fixtureHistoryTurns(URL(fileURLWithPath: executable)).filter {
            !(($0["userText"] as? String) ?? "").hasPrefix("Write a concise task title")
        }
    }

    fileprivate func optimizedClaudeTurn(executable: String, ending message: String) throws -> [String: Any] {
        try unwrap(try optimizedClaudeTurns(executable: executable).last { (($0["userText"] as? String) ?? "").hasSuffix(message) },
                   "The Claude fixture never received a turn ending with \(message).")
    }

    fileprivate func waitForOptimizedTurn(executable: String, ending message: String, taskID: String) throws {
        try waitUntil(timeout: .seconds(45), "The turn for \(message) should finish.") {
            ((try? self.optimizedClaudeTurns(executable: executable)) ?? []).contains { (($0["userText"] as? String) ?? "").hasSuffix(message) }
                && (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
                && ((try? self.query("pause-response-button")) ?? nil) == nil
        }
    }

    fileprivate func optimizedInstructions(_ turn: [String: Any]) -> String {
        let arguments = turn["arguments"] as? [String] ?? []
        guard let index = arguments.firstIndex(of: "--append-system-prompt"), index + 1 < arguments.count else { return "" }
        return arguments[index + 1]
    }

    fileprivate func optimizedContextMode(_ taskID: String) -> String? {
        (try? cli(["conversation", "context-mode", taskID]))?["mode"] as? String
    }

    /// Scrolls the transcript until the user message with this text is rendered and fully
    /// visible, as the macOS `revealOptimizedTranscriptMessage`.
    fileprivate func revealOptimizedTranscriptMessage(_ text: String) throws -> Bool {
        var found: AccessibleElement?
        _ = try transcriptScan {
            found = try transcriptMessage(text)
            return found != nil
        }
        guard let id = found?.id else { return false }
        return try revealInConversation(id)
    }

    // case-contract: test_claude_optimized_follow_up_starts_fresh_seeded_session | With optimized context on, a Claude task's follow-up starts a brand-new Claude session (launched with --session-id, never --resume) that becomes the task's session, while the first message, sent in Plan mode, started the conversation's original session. The fresh session's prompt begins with a Playhouse optimized context block, not part of the user's message, that maps the whole conversation by position (each turn's user message, agent message and tool-call counts, plan or final answer position), lists every message the user wrote in order with its position, leaves out the plan's text (the outline only gives its position), states the conversation's total messages, tool calls and turns, and ends with the user's new message; a later follow-up rotates again, lists both earlier user messages and the latest final answer but still not the plan, and never repeats the agent's commentary. Its system prompt says the task uses optimized context, that the block is a summary, and points the agent at conversation read and conversation outline. Playhouse's own outcome nudges keep the session they nudge. With the mode back on full, the next follow-up resumes the latest session without a context block. Every turn stays in the visible transcript, and the plan turn is still recorded as a plan in conversation outline.
    func test_claude_optimized_follow_up_starts_fresh_seeded_session() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-optimized-follow-up")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOptimizedTask(title: "Optimized Claude follow-up", provider: "claude")
        try openTask(named: "Optimized Claude follow-up")

        let optimizedButton = try waitFor("conversation-optimized-context-button", timeout: .seconds(10))
        let planButton = try waitFor("conversation-plan-button")
        try assert(planButton.right <= optimizedButton.left + 1, "The Optimized context button sits right after the Plan button.")
        try assert(optimizedButton.left - planButton.right < 30, "The Optimized context button sits next to the Plan button.")
        try assert(try !isModeOn("conversation-optimized-context-button"), "A task starts on full context.")
        try assert(try orangePixelCount(optimizedButton) < 5, "The button has no orange highlight while off.")

        let firstMessage = "Inspect the readme and plan the change."
        try setPlanMode(true)
        try sendOptimizedComposerMessage(firstMessage)
        try waitForOptimizedTurn(executable: executable, ending: firstMessage, taskID: taskID)
        try waitUntil(timeout: .seconds(10), "The transcript shows the first message.") { try self.transcriptMessage(firstMessage) != nil }
        let first = try optimizedClaudeTurn(executable: executable, ending: firstMessage)
        let originalSession = try unwrap(try taskRecord(id: taskID)?["claudeSessionID"] as? String, "original session")
        try assert(first["sessionID"] as? String == originalSession, "The first message started the original session.")
        try assert(!optimizedInstructions(first).contains("This task uses optimized context"), "A full-context turn has no optimized guidance.")
        try setPlanMode(false)

        try click(waitFor("conversation-optimized-context-button"))
        try waitUntil(timeout: .seconds(5), "Clicking the button turns optimized context on.") { try self.isModeOn("conversation-optimized-context-button") }
        try waitUntil(timeout: .seconds(10), "The task saves optimized context.") { self.optimizedContextMode(taskID) == "optimized" }
        try assert(try !isModeOn("conversation-plan-button"), "Optimized context does not turn Plan mode on.")
        try waitUntil(timeout: .seconds(3), "The button is highlighted orange while on.") {
            try self.orangePixelCount(self.waitFor("conversation-optimized-context-button")) > 20
        }
        try attachRegionScreenshot([try waitFor("composer-attach-button"), try waitFor("conversation-optimized-context-button")],
                                   named: "Composer close-up: Optimized context on, next to Plan")
        try attach("The Optimized context button while on", elementID: "conversation-optimized-context-button")

        let secondMessage = "Second request: keep the summary short."
        try sendOptimizedComposerMessage(secondMessage)
        try waitForOptimizedTurn(executable: executable, ending: secondMessage, taskID: taskID)
        let second = try optimizedClaudeTurn(executable: executable, ending: secondMessage)
        let secondSession = try unwrap(try taskRecord(id: taskID)?["claudeSessionID"] as? String, "second session")
        try assert(secondSession != originalSession, "An optimized follow-up starts a session of its own.")
        try assert(second["sessionID"] as? String == secondSession, "The follow-up ran in the task's new session.")
        try assert(second["resumed"] as? Bool == false, "An optimized follow-up launches with --session-id, never --resume.")
        let prompt = try unwrap(second["userText"] as? String, "second prompt")
        try assert(prompt.hasPrefix("<playhouse-handoff-context>"), "The prompt opens with the context block.")
        try assert(prompt.contains("Playhouse optimized context, not part of the user's message."), "The block says it is Playhouse's.")
        try assert(prompt.contains("Read anything else of task \(taskID.uppercased()) with conversation read"), "The block points at conversation read.")
        try assert(prompt.contains("run help conversation --for task for its options"),
                   "The seed points at help for the command's options instead of copying them.")
        try assert(prompt.contains("@1: \(firstMessage)"), "The seed lists the user's messages with their positions.")
        try assert(prompt.contains("- Turn 1 (Plan mode): user @1; 1 agent message, 1 tool call; plan @3; ends @3"), prompt)
        try assert(!prompt.contains("Inspection done: the workspace is ready."), "The plan is not seeded; the outline gives its position.")
        try assert(!prompt.contains("The latest plan"), "The seed has no latest plan.")
        try assert(!prompt.contains("I'll inspect the workspace first."), "The agent's commentary is read on demand, not seeded.")
        try assert(prompt.hasSuffix("</playhouse-handoff-context>\n\n\(secondMessage)"), "The prompt ends with the user's new message.")
        let instructions = optimizedInstructions(second)
        try assert(instructions.contains("This task uses optimized context."), "The system prompt names optimized context.")
        try assert(instructions.contains("It is a summary, not the whole conversation"), "The system prompt calls the block a summary.")
        try assert(instructions.contains(" conversation read "), "The system prompt points at conversation read.")
        try assert(instructions.contains(" conversation outline "), "The system prompt points at conversation outline.")
        let nudges = try optimizedClaudeTurns(executable: executable).filter {
            (($0["userText"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:")
        }
        try assert(!nudges.isEmpty, "Turns that report no outcome get Playhouse's nudge.")
        for nudge in nudges {
            try assert(nudge["resumed"] as? Bool == true, "A Playhouse nudge resumes the session it nudges.")
            try assert([originalSession, secondSession].contains(nudge["sessionID"] as? String ?? ""), "A nudge keeps a session it nudges.")
        }

        let thirdMessage = "Third request: list the next steps."
        let beforeThird = try cli(["conversation", "outline", taskID])
        try sendOptimizedComposerMessage(thirdMessage)
        try waitForOptimizedTurn(executable: executable, ending: thirdMessage, taskID: taskID)
        let third = try optimizedClaudeTurn(executable: executable, ending: thirdMessage)
        let thirdSession = try unwrap(try taskRecord(id: taskID)?["claudeSessionID"] as? String, "third session")
        try assert(![originalSession, secondSession].contains(thirdSession), "Every optimized follow-up rotates the session.")
        let outline = try cli(["conversation", "outline", taskID])
        let outlineTurns = try unwrap(outline["turns"] as? [[String: Any]], "outline turns")
        let secondPosition = try unwrap(outlineTurns.first {
            $0["startedBy"] as? String == "user" && ($0["turn"] as? Int ?? 0) > 1
        }?["userPositions"] as? [String], "second position").first
        let thirdPrompt = try unwrap(third["userText"] as? String, "third prompt")
        try assert(thirdPrompt.contains("@1: \(firstMessage)"), "The later seed lists the first message.")
        try assert(thirdPrompt.contains("@\(secondPosition ?? ""): \(secondMessage)"), "The later seed lists the second message.")
        try assert(!thirdPrompt.contains("Inspection done: the workspace is ready."), "Later follow-ups never carry the plan either.")
        try assert(thirdPrompt.contains("The latest final answer (@"), "The later seed carries the latest final answer.")
        func counted(_ value: Any?, _ noun: String) -> String {
            let number = value as? Int ?? -1
            return "\(number) \(noun)\(number == 1 ? "" : "s")"
        }
        try assert(thirdPrompt.contains(
            "Conversation outline: \(counted(beforeThird["totalMessages"], "message")) and \(counted(beforeThird["totalToolCalls"], "tool call")) in \(counted(beforeThird["totalTurns"], "turn"))."
        ), "The seed states the conversation's total messages, tool calls and turns.")
        try assert(outlineTurns.first?["plan"] as? Bool == true, "The Plan mode turn stays recorded as a plan.")
        try assert(outlineTurns.filter { $0["freshSession"] as? Bool == true }.count == 2, "Two turns ran in fresh sessions.")

        try click(waitFor("conversation-optimized-context-button"))
        try waitUntil(timeout: .seconds(5), "Clicking again turns optimized context off.") { try !self.isModeOn("conversation-optimized-context-button") }
        try waitUntil(timeout: .seconds(3), "The button loses its highlight when turned off.") {
            try self.orangePixelCount(self.waitFor("conversation-optimized-context-button")) < 5
        }
        try waitUntil(timeout: .seconds(10), "The task saves full context.") { self.optimizedContextMode(taskID) == "full" }
        let fourthMessage = "Fourth request: wrap up."
        try sendOptimizedComposerMessage(fourthMessage)
        try waitForOptimizedTurn(executable: executable, ending: fourthMessage, taskID: taskID)
        let fourth = try optimizedClaudeTurn(executable: executable, ending: fourthMessage)
        try assert(fourth["resumed"] as? Bool == true, "Back on full context, a follow-up resumes the latest session.")
        try assert(fourth["sessionID"] as? String == thirdSession, "The full-context follow-up resumes the third session.")
        try assert(!(fourth["userText"] as? String ?? "").contains("<playhouse-handoff-context>"), "A full-context follow-up has no context block.")

        for message in [firstMessage, secondMessage, thirdMessage, fourthMessage] {
            try assert(try revealOptimizedTranscriptMessage(message), "Rotating sessions never hides a turn from the transcript: \(message)")
        }
        try assert(try transcriptBubbles(containing: "<playhouse-handoff-context>").isEmpty, "The transcript shows what the user typed, not the seed.")
        try attach("Claude optimized context: every follow-up stays in the transcript")
    }

    // case-contract: test_codex_optimized_follow_up_starts_fresh_seeded_session | With optimized context on, a Codex task's follow-up starts a new Codex thread with thread/start instead of resuming the old one with thread/resume, runs its turn/start on that new thread, and the task's Codex thread ID follows it. The new thread's developer instructions carry the optimized-context guidance, and the turn's input begins with the Playhouse optimized context block listing the earlier user messages and the Plan mode turn's plan by position only, without the plan's text, followed by the user's new message; the Plan mode turn's commentary, command and plan are numbered as for Claude, so conversation read at 2.1 returns the command. While a Codex goal is set, a follow-up keeps the goal's thread with no context block and no thread/start, and once the goal is cleared the next follow-up rotates again. A follow-up sent with the mode back on full resumes the latest thread with thread/resume and no context block. With the mode on again, switching the task to Claude gives Claude's first session the optimized seed, listing the messages Codex answered, instead of the full provider-switch handoff.
    func test_codex_optimized_follow_up_starts_fresh_seeded_session() throws {
        let executable = dataDirectory.appendingPathComponent("codex-fixture-optimized-goal-fresh-threads-unique-turns-success")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-unique-turns-success"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        codexFixtureExecutable = executable.path
        let claudeEnvironment = try installClaudeFixture(named: "claude-fixture-ui-optimized-after-switch")
        let claudeExecutable = try unwrap(claudeEnvironment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: claudeEnvironment)
        let taskID = try createOptimizedTask(title: "Optimized Codex follow-up", provider: "codex")
        try openTask(named: "Optimized Codex follow-up")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        // Read leniently: polling runs before the fixture has written its history.
        func history() throws -> [String: Any] {
            guard FileManager.default.fileExists(atPath: historyURL.path) else { return [:] }
            return try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any] ?? [:]
        }
        func turn(ending message: String) throws -> [String: Any] {
            try unwrap((try history()["turns"] as? [[String: Any]])?.last { ($0["userMessage"] as? String ?? "").hasSuffix(message) },
                       "The Codex fixture never received a turn ending with \(message).")
        }
        func waitForTurn(_ message: String) throws {
            try waitUntil(timeout: .seconds(30), "The Codex turn for \(message) should finish.") {
                ((try? history()["turns"] as? [[String: Any]]) ?? []).contains { ($0["userMessage"] as? String ?? "").hasSuffix(message) }
                    && (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
            }
        }

        let optimizedButton = try waitFor("conversation-optimized-context-button", timeout: .seconds(10))
        let goalButton = try waitFor("conversation-goal-button", timeout: .seconds(10))
        let planButton = try waitFor("conversation-plan-button")
        try assert(planButton.right <= optimizedButton.left + 1, "Optimized context sits right after Plan.")
        try assert(optimizedButton.right <= goalButton.left + 1, "Goal follows Optimized context.")

        let firstMessage = "Draft the rollout plan. Run one command first."
        try setPlanMode(true)
        try sendOptimizedComposerMessage(firstMessage)
        try waitForTurn(firstMessage)
        let originalThread = try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String, "original thread")
        try assert(try turn(ending: firstMessage)["turnThreadID"] as? String == originalThread, "The first turn ran on the original thread.")
        let startsBefore = (try history()["threadStarts"] as? [[String: Any]])?.count ?? 0
        try setPlanMode(false)

        try click(waitFor("conversation-optimized-context-button"))
        try waitUntil(timeout: .seconds(5), "Optimized context turns on.") { try self.isModeOn("conversation-optimized-context-button") }
        try waitUntil(timeout: .seconds(10), "The task saves optimized context.") { self.optimizedContextMode(taskID) == "optimized" }
        try assert(try isModeOn("conversation-optimized-context-button") && !isModeOn("conversation-goal-button"),
                   "Optimized context is independent of Goal.")
        try attachRegionScreenshot([try waitFor("conversation-plan-button"), try waitFor("conversation-goal-button")],
                                   named: "Codex composer: Plan, Optimized context (on) and Goal")

        let secondMessage = "Now estimate the rollout effort."
        try sendOptimizedComposerMessage(secondMessage)
        try waitForTurn(secondMessage)
        let newThread = try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String, "new thread")
        try assert(newThread != originalThread, "An optimized follow-up starts a new Codex thread.")
        let starts = try unwrap(try history()["threadStarts"] as? [[String: Any]], "thread starts")
        try assert(starts.count == startsBefore + 1, "The follow-up sent thread/start once.")
        try assert(starts.last?["threadID"] as? String == newThread, "thread/start opened the task's new thread.")
        try assert((starts.last?["developerInstructions"] as? String ?? "").contains("This task uses optimized context."),
                   "The new thread's developer instructions carry the optimized-context guidance.")
        // The window then loads the new thread itself to follow it (a thread/resume of its own), so
        // the fresh start is proven by thread/start and the turn's thread, not by resume counts.
        let second = try turn(ending: secondMessage)
        try assert(second["turnThreadID"] as? String == newThread, "turn/start runs on the new thread.")
        let prompt = try unwrap(second["userMessage"] as? String, "second prompt")
        try assert(prompt.hasPrefix("<playhouse-handoff-context>"), "The turn's input opens with the context block.")
        try assert(prompt.contains("@1: \(firstMessage)"), "The seed lists the first message.")
        try assert(prompt.contains("- Turn 1 (Plan mode): user @1; 1 agent message, 1 tool call; plan @3; ends @3"),
                   "Codex's commentary, command and plan are numbered the same way as Claude's: \(prompt)")
        let command = try unwrap(try cli(["conversation", "read", taskID, "--at", "2.1"])["entries"] as? [[String: Any]], "entries")
        try assert(command.first?["kind"] as? String == "tool", "The Codex command follows its commentary, message 2.")
        try assert("\(command.first?["title"] ?? "") \(command.first?["text"] ?? "")".contains("git status"), "Position 2.1 is the git status command.")
        try assert(!prompt.contains("The latest plan"), "The plan is not seeded; the outline gives its position.")
        let plan = try unwrap(try cli(["conversation", "read", taskID, "--at", "3"])["entries"] as? [[String: Any]], "plan entries").first
        try assert(plan?["kind"] as? String == "plan", "Position 3 is the plan.")
        try assert(!prompt.contains(try unwrap(plan?["text"] as? String, "plan text")), "The Codex plan's text is not seeded either.")
        try assert(prompt.hasSuffix("</playhouse-handoff-context>\n\n\(secondMessage)"), "The input ends with the user's new message.")
        try waitUntil(timeout: .seconds(10), "The transcript shows the typed message.") { try self.transcriptMessage(secondMessage) != nil }

        // A Codex goal belongs to its thread, so while one is set a follow-up keeps that thread.
        _ = try runCLI(["conversation", "goal", taskID, "set", "--text", "Ship the rollout."])
        let goalMessage = "Keep going toward the goal."
        try sendOptimizedComposerMessage(goalMessage)
        try waitForTurn(goalMessage)
        try assert(try taskRecord(id: taskID)?["codexThreadID"] as? String == newThread, "A follow-up keeps the thread that holds the goal.")
        try assert(try turn(ending: goalMessage)["turnThreadID"] as? String == newThread, "The goal follow-up runs on the goal's thread.")
        try assert(!(try turn(ending: goalMessage)["userMessage"] as? String ?? "").contains("<playhouse-handoff-context>"),
                   "A goal follow-up has no context block.")
        try assert((try history()["threadStarts"] as? [[String: Any]])?.count == startsBefore + 1, "No thread starts while the goal is set.")
        _ = try runCLI(["conversation", "goal", taskID, "clear"])
        let clearedMessage = "The goal is done; summarize the rollout."
        try sendOptimizedComposerMessage(clearedMessage)
        try waitForTurn(clearedMessage)
        let clearedThread = try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String, "cleared thread")
        try assert(clearedThread != newThread, "Once the goal is cleared, follow-ups rotate again.")
        try assert((try turn(ending: clearedMessage)["userMessage"] as? String ?? "").hasPrefix("<playhouse-handoff-context>"),
                   "The rotated follow-up carries the context block.")

        try click(waitFor("conversation-optimized-context-button"))
        try waitUntil(timeout: .seconds(10), "The task saves full context.") { self.optimizedContextMode(taskID) == "full" }
        let thirdMessage = "Confirm the estimate."
        try sendOptimizedComposerMessage(thirdMessage)
        try waitForTurn(thirdMessage)
        try assert(try taskRecord(id: taskID)?["codexThreadID"] as? String == clearedThread, "Back on full context, the task keeps its latest thread.")
        try assert(try turn(ending: thirdMessage)["turnThreadID"] as? String == clearedThread, "The full-context turn runs on the latest thread.")
        try assert((try history()["threadResumes"] as? [String] ?? []).contains(clearedThread), "A full-context follow-up resumes the latest thread.")
        try assert(!(try turn(ending: thirdMessage)["userMessage"] as? String ?? "").contains("<playhouse-handoff-context>"),
                   "A full-context follow-up has no context block.")

        // A provider's first session in an optimized task gets the optimized seed, not the full handoff.
        try click(waitFor("conversation-optimized-context-button"))
        try waitUntil(timeout: .seconds(10), "The task saves optimized context again.") { self.optimizedContextMode(taskID) == "optimized" }
        try click(waitFor("conversation-provider-menu"))
        try click(waitFor("conversation-provider-claude", timeout: .seconds(5)))
        try moveMouseAway()
        try waitUntil(timeout: .seconds(10), "The task switches to Claude.") {
            (try? self.taskRecord(id: taskID)?["conversationProvider"] as? String) == "claude"
        }
        let switchMessage = "Claude, take over from here."
        try sendOptimizedComposerMessage(switchMessage)
        try waitForOptimizedTurn(executable: claudeExecutable, ending: switchMessage, taskID: taskID)
        let switched = try optimizedClaudeTurn(executable: claudeExecutable, ending: switchMessage)
        let switchedPrompt = switched["userText"] as? String ?? ""
        try assert(switched["resumed"] as? Bool == false, "Claude's first session is a fresh one.")
        try assert(switchedPrompt.hasPrefix("<playhouse-handoff-context>\nPlayhouse optimized context"), "The new provider's first session gets the optimized seed.")
        try assert(switchedPrompt.contains("@1: \(firstMessage)"), "The seed lists the first message.")
        try assert(switchedPrompt.contains(": \(thirdMessage)"), "The seed lists the messages Codex answered.")
        try assert(!switchedPrompt.contains("continued with another assistant while you were not active"),
                   "The optimized seed replaces the full provider-switch handoff.")
        for message in [firstMessage, secondMessage, goalMessage, clearedMessage, thirdMessage, switchMessage] {
            try assert(try revealOptimizedTranscriptMessage(message), "Every Codex turn stays in the transcript: \(message)")
        }
        try attach("Codex optimized context: the follow-ups after a fresh thread")
    }

    // case-contract: test_conversation_read_positions_messages_and_tools | conversation outline and conversation read share one numbering of a task's whole conversation: messages take whole-number positions from 1 in order (the user's message, the agent's commentary, its final answer) and each tool call takes a decimal position under the message it followed, such as 2.1. The outline reports totals and, for each turn, its user message, agent message and tool-call counts, its final answer position and whether it ran in Plan mode. read --at returns exactly the listed entries with their kind and text, a range returns messages only unless --include-tools adds the tool calls with their title and status, and --kinds final lists every turn's final answer without the work before it. A position that is not a number, a position past the end, a range whose start follows its end, --at combined with a range, and an unknown kind are each rejected with a clear error.
    func test_conversation_read_positions_messages_and_tools() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-conversation-read")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOptimizedTask(title: "Conversation positions", provider: "claude")
        try openTask(named: "Conversation positions")
        let firstMessage = "Inspect the readme for the positions check."
        let secondMessage = "Reply briefly for the positions check."
        try setPlanMode(true)
        try sendOptimizedComposerMessage(firstMessage)
        try waitForOptimizedTurn(executable: executable, ending: firstMessage, taskID: taskID)
        try setPlanMode(false)
        try sendOptimizedComposerMessage(secondMessage)
        try waitForOptimizedTurn(executable: executable, ending: secondMessage, taskID: taskID)

        let outline = try cli(["conversation", "outline", taskID])
        try assert(outline["totalTurns"] as? Int == 2, "\(outline)")
        let turns = try unwrap(outline["turns"] as? [[String: Any]], "turns")
        try assert(turns[0]["userPositions"] as? [String] == ["1"], "The first turn's user message is at 1.")
        try assert(turns[0]["agentMessages"] as? Int == 1, "The first turn has one agent message.")
        try assert(turns[0]["toolCalls"] as? Int == 2, "The first turn has two tool calls.")
        try assert(turns[0]["plan"] as? Bool == true, "The first turn ran in Plan mode.")
        try assert(turns[0]["finalAnswerPositions"] as? [String] == ["3"], "The first turn's plan is at 3.")
        try assert(outline["latestPlanPosition"] as? String == "3", "The latest plan is at 3.")
        try assert(turns[1]["userPositions"] as? [String] == ["4"], "The second turn's user message is at 4.")
        try assert(turns[1]["plan"] as? Bool == false, "The second turn did not run in Plan mode.")
        try assert(outline["totalToolCalls"] as? Int == (turns[0]["toolCalls"] as? Int ?? 0) + (turns[1]["toolCalls"] as? Int ?? 0),
                   "The outline totals every turn's tool calls.")
        try assert(outline["totalMessages"] as? Int == Int(turns[1]["lastPosition"] as? String ?? ""), "The outline totals the messages.")

        func read(_ arguments: [String]) throws -> [[String: Any]] {
            try unwrap(try cli(["conversation", "read", taskID] + arguments)["entries"] as? [[String: Any]], "entries")
        }
        let picked = try read(["--at", "1,3"])
        try assert(picked.map { "\($0["position"] ?? "")/\($0["kind"] ?? "")" } == ["1/user", "3/plan"], "read --at returns the listed entries.")
        // What read returns is what the transcript shows at those positions.
        for entry in picked {
            let text = try unwrap(entry["text"] as? String, "entry text")
            var row: AccessibleElement?
            _ = try transcriptScan {
                row = entry["kind"] as? String == "user"
                    ? try transcriptMessage(text)
                    : try queryAll("assistant-message-*").first { ($0.text ?? $0.name).contains(text) || $0.name.contains(text) }
                return row != nil
            }
            try assert(try row?.id.map(revealInConversation) == true, "The transcript shows the entry read at position \(entry["position"] ?? ""): \(text)")
        }
        try attach("The transcript entries conversation read returns at positions 1 and 3")
        let messages = try read(["--from", "1", "--to", "3"])
        try assert(messages.compactMap { $0["position"] as? String } == ["1", "2", "3"], "A range holds messages only by default.")
        try assert(messages[1]["kind"] as? String == "agent", "Position 2 is the agent's commentary.")
        try assert(messages[1]["text"] as? String == "I'll inspect the workspace first.", "Position 2 reads the commentary.")
        let withTools = try read(["--from", "1", "--to", "3", "--include-tools"])
        let tools = withTools.filter { $0["kind"] as? String == "tool" }
        try assert(tools.count == 2, "--include-tools adds both tool calls.")
        try assert(tools.compactMap { $0["position"] as? String } == ["2.1", "2.2"],
                   "The Read call follows the commentary, message 2, and the outcome report follows it.")
        try assert((tools.first?["title"] as? String ?? "").contains("README.md"), "The Read call's title names README.md.")
        try assert(!(tools.first?["status"] as? String ?? "").isEmpty, "A tool call has a status.")
        let positions = withTools.compactMap { $0["position"] as? String }
        try assert(try unwrap(positions.firstIndex(of: "2.1"), "2.1") < unwrap(positions.firstIndex(of: "3"), "3"), "2.1 comes before 3.")
        try assert((try read(["--at", "2.1"]).first?["title"] as? String ?? "").contains("README.md"), "read --at 2.1 returns the Read call.")
        let finals = try read(["--kinds", "final,plan"])
        try assert(finals.compactMap { $0["position"] as? String }
                   == (turns[0]["finalAnswerPositions"] as? [String] ?? []) + (turns[1]["finalAnswerPositions"] as? [String] ?? []),
                   "--kinds final lists every turn's final answer.")
        try assert(Set(finals.compactMap { $0["kind"] as? String }) == ["plan", "final"], "The finals are the plan and the final answer.")

        for (arguments, code, fragment) in [
            (["--at", "two"], "invalid_argument", "is not a conversation position"),
            (["--at", "999"], "not_found", "Nothing is at position 999"),
            (["--from", "999"], "not_found", "past the end of the conversation"),
            (["--from", "3", "--to", "1"], "invalid_argument", "comes after"),
            (["--at", "1", "--from", "1"], "invalid_argument", "choose one"),
            (["--kinds", "thinking"], "invalid_argument", "Unknown entry kind"),
        ] {
            // The CLI exits 3 when the bridge reports something not found, 2 for invalid input.
            let failed = try runCLI(["conversation", "read", taskID] + arguments, expectedStatus: code == "not_found" ? 3 : 2)
            let error = try unwrap(failed["error"] as? [String: Any], "error")
            try assert(error["code"] as? String == code, "\(arguments)")
            try assert((error["message"] as? String ?? "").contains(fragment), "\(arguments): \(error)")
        }
    }

    // case-contract: test_optimized_context_steer_and_queued_follow_ups | With optimized context on, a steer joins the running turn in that turn's own session instead of starting a new one, and follow-ups queued while the turn runs are each delivered afterwards in a fresh seeded session of their own, including the second one, which was queued against a session the first follow-up replaced, so no queued follow-up is stranded. The queued follow-ups are listed while they wait. The context mode is one setting shared by every board task, reported by task get and conversation context-mode: turning it on in one task turns it on in another task, including one created afterwards, turning it off there turns it off in the first task too, and it survives a restart (of the daemon from the CLI, of the app in the window, where the button is still on in both tasks); an unknown mode is rejected, and the standalone chat, which pages its own context, has no context mode to set and no Optimized context button in its composer.
    func test_optimized_context_steer_and_queued_follow_ups() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-optimized-steer-queue")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOptimizedTask(title: "Optimized steer and queue", provider: "claude")
        let rejected = try runCLI(["conversation", "context-mode", taskID, "set", "compact"], expectedStatus: 2)
        try assert((rejected["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "An unknown mode is invalid_argument.")
        try assert(((rejected["error"] as? [String: Any])?["message"] as? String ?? "").contains("full, optimized"), "The error names the modes.")
        try assert(try taskRecord(id: taskID)?["conversationContextMode"] as? String == "full", "The rejected mode leaves full context.")
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")
        let chatRejected = try runCLI(["conversation", "context-mode", chatID, "set", "optimized"], expectedStatus: 2)
        try assert((chatRejected["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "The chat has no context mode.")
        try assert(((chatRejected["error"] as? [String: Any])?["message"] as? String ?? "").contains("already splits its context into pages"),
                   "The error says the chat pages its context.")

        try openTask(named: "Optimized steer and queue")
        try sendOptimizedComposerMessage("Start the conversation.")
        try waitForOptimizedTurn(executable: executable, ending: "Start the conversation.", taskID: taskID)
        try click(waitFor("conversation-optimized-context-button", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(10), "The task saves optimized context.") { self.optimizedContextMode(taskID) == "optimized" }
        try assert(try taskRecord(id: taskID)?["conversationContextMode"] as? String == "optimized", "task get reports optimized.")

        let heldMessage = "Hold for a steer while optimized."
        try Data("Hold the steered answer.\n".utf8).write(to: URL(fileURLWithPath: executable + ".steer-answer-pause"))
        try sendOptimizedComposerMessage(heldMessage)
        try waitUntil(timeout: .seconds(30), "The held turn waits for a steer.") { FileManager.default.fileExists(atPath: executable + ".steer-ready") }
        let heldSession = try unwrap(try taskRecord(id: taskID)?["claudeSessionID"] as? String, "held session")
        let steerText = "Steer: keep it short."
        try click(waitFor("message-composer"))
        try type(steerText)
        try keys("Return")
        try waitUntil(timeout: .seconds(10), "The steer joins the running turn's transcript.") { try self.transcriptMessage(steerText) != nil }
        try waitUntil(timeout: .seconds(30), "The steer reached the held turn.") { FileManager.default.fileExists(atPath: executable + ".steer-answer-ready") }
        func queueList() -> [[String: Any]]? {
            (try? runCLI(["conversation", "queue-list", taskID]))?["result"] as? [[String: Any]]
        }
        for text in ["First queued follow-up.", "Second queued follow-up."] {
            let before = queueList()?.count ?? 0
            try click(waitFor("message-composer"))
            try type(text)
            try click(waitFor("composer-queue-message-button"))
            try waitUntil(timeout: .seconds(10), "The Queue button queues \(text)") { (queueList()?.count ?? 0) > before }
        }
        try waitUntil(timeout: .seconds(10), "The Queue button queues both follow-ups.") { queueList()?.count == 2 }
        let queued = try unwrap(queueList(), "queue")
        for text in ["First queued follow-up.", "Second queued follow-up."] {
            let id = try unwrap(queued.first { $0["text"] as? String == text }?["id"] as? String, "queued \(text)")
            let row = try waitFor("queued-message-text-\(id)", timeout: .seconds(10))
            try assert(row.value == text || row.label == text, "The window lists the queued follow-up: \(text) (\(row))")
        }
        try attach("Optimized context: a steer in the running turn and two queued follow-ups")
        try Data("Release.\n".utf8).write(to: URL(fileURLWithPath: executable + ".steer-answer-release"))
        try waitUntil(timeout: .seconds(60), "Every queued follow-up is delivered, none stranded on a replaced session.") {
            (queueList()?.count ?? 1) == 0
        }
        try waitForOptimizedTurn(executable: executable, ending: "Second queued follow-up.", taskID: taskID)

        let held = try optimizedClaudeTurn(executable: executable, ending: heldMessage)
        try assert(held["sessionID"] as? String == heldSession, "The steered turn keeps its session.")
        // A seed legitimately repeats the steer; what matters is that no turn was sent for it.
        try assert(try optimizedClaudeTurns(executable: executable).allSatisfy {
            ((($0["userText"] as? String) ?? "").components(separatedBy: "</playhouse-handoff-context>").last ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines) != steerText
        }, "The steer is never sent as a turn of its own.")
        let first = try optimizedClaudeTurn(executable: executable, ending: "First queued follow-up.")
        let second = try optimizedClaudeTurn(executable: executable, ending: "Second queued follow-up.")
        try assert(Set([heldSession, first["sessionID"] as? String ?? "", second["sessionID"] as? String ?? ""]).count == 3,
                   "Each queued follow-up starts its own fresh session.")
        for turn in [first, second] {
            try assert(turn["resumed"] as? Bool == false, "A queued follow-up starts a fresh session.")
            try assert((turn["userText"] as? String ?? "").contains(heldMessage), "The seed lists the earlier user messages.")
        }
        try assert((second["userText"] as? String ?? "").contains("(steer): \(steerText)"), "The seed marks a steer the user sent.")
        try assert((second["userText"] as? String ?? "").contains("First queued follow-up."), "The second seed lists the first follow-up.")
        try assert(try taskRecord(id: taskID)?["claudeSessionID"] as? String == second["sessionID"] as? String, "The task follows the latest session.")
        for text in [heldMessage, steerText, "First queued follow-up.", "Second queued follow-up."] {
            try assert(try revealOptimizedTranscriptMessage(text), "The transcript keeps \(text)")
        }
        try attach("Optimized context: both queued follow-ups delivered after the steered turn")

        try relaunchApp()
        try openTask(named: "Optimized steer and queue")
        _ = try waitFor("conversation-optimized-context-button", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The task's optimized context stays on after the app restarts.") {
            try self.isModeOn("conversation-optimized-context-button")
        }
        try attach("Optimized context stays on after relaunch", elementID: "conversation-optimized-context-button")

        // One setting shared by every board task: a task created afterwards opens with it on,
        // and turning it off there turns it off in the first task as well.
        try backToBoardIfNeeded()
        _ = try waitFor("board-title", timeout: .seconds(15))
        let otherTitle = "Optimized shared by another task"
        let otherID = try createOptimizedTask(title: otherTitle, provider: "claude")
        try assert(optimizedContextMode(otherID) == "optimized", "A task created afterwards reports optimized context.")
        try openTask(named: otherTitle)
        _ = try waitFor("conversation-optimized-context-button", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Optimized context is on in another task once turned on in one.") {
            try self.isModeOn("conversation-optimized-context-button")
        }
        try attach("Optimized context is already on in a task created afterwards")
        try attachRegionScreenshot([try waitFor("conversation-optimized-context-button"), try waitFor("message-composer")],
                                   named: "Optimized context button on in the task created afterwards")
        try click(waitFor("conversation-optimized-context-button"))
        try waitUntil(timeout: .seconds(5), "Clicking turns optimized context off.") { try !self.isModeOn("conversation-optimized-context-button") }
        try waitUntil(timeout: .seconds(10), "Turning optimized context off in one task turns it off in every task.") {
            self.optimizedContextMode(taskID) == "full"
        }
        try openTask(named: "Optimized steer and queue")
        _ = try waitFor("conversation-optimized-context-button", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The first task's button is off after it was turned off in the other task.") {
            try !self.isModeOn("conversation-optimized-context-button")
        }
        try assert(try taskRecord(id: taskID)?["conversationContextMode"] as? String == "full", "task get reports full.")
        try attach("Optimized context off in the first task after turning it off in the other")
        try attachRegionScreenshot([try waitFor("conversation-optimized-context-button"), try waitFor("message-composer")],
                                   named: "Optimized context button off in the first task")

        // The standalone chat pages its own context, so its composer has no Optimized context button.
        // Its sidebar opens from the board.
        try backToBoardIfNeeded()
        try click(waitFor("chat-sidebar-button", timeout: .seconds(15)))
        let chatSidebar = try waitFor("chat-sidebar", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The chat sidebar shows its composer.") {
            try self.queryAll("message-composer").contains { $0.left >= chatSidebar.left && $0.right <= chatSidebar.right + 1 }
        }
        try assert(try queryAll("conversation-optimized-context-button").isEmpty,
                   "The standalone chat's composer has no Optimized context button.")
        try attach("The standalone chat composer has no Optimized context button")
    }
}

extension LinuxUIFixture {
    // case-contract: test_conversation_open_reads_reconciled_history_and_shows_loading | Opening a task reads its newest history page and the task as that read reconciled it in one request: conversation history --include-task returns the task record beside the messages, which a plain read leaves out, so a submitted prompt whose turn never started comes back from that read as Waiting Response with the prompt in its saved draft, while a task that doesn't exist fails as not found with no record. On macOS a task card opens directly into the conversation with its title, usable Back button and visible composer while loading, accepting text after history arrives, without a shell or shell diagnostics. Linux first shows a light shell with title, Back and loading state, then mounts the full conversation once (conversation.opening.shell_shown followed by conversation.opening.mounted). New tasks mount directly on both platforms. While the opening read hasn't answered (held by PLAYHOUSE_E2E_HISTORY_READ_DELAY_SECONDS), the transcript shows Loading conversation… and never the empty conversation prompt; once it answers the stored messages replace the loading state, and a task with no messages shows its empty conversation prompt only then. A brand-new task shows its empty state at once, never the loading state, and the standalone chat opens through the same read: its opening read returns the chat beside its messages, and the chat shows the loading state until they arrive. Opening is shared presentation over one daemon read, so one representative provider (Codex) covers it. Diagnostics record the draft recovery reason and the old and new task statuses.
    func test_conversation_open_reads_reconciled_history_and_shows_loading() throws {
        // The success fixture answers a turn without asking questions, so a CLI send returns.
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-success").path
        // Leave room for the GTK accessibility snapshots to find and capture the held state,
        // including when the board is busy laying out a second task. Under load the steps from the
        // loading state to its screenshots have taken over 25 seconds.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ["PLAYHOUSE_E2E_HISTORY_READ_DELAY_SECONDS": "45"])
        // A brand-new task has nothing to load: it shows its empty state at once.
        try click(waitFor("new-task-button", timeout: .seconds(15)))
        _ = try waitFor("empty-conversation", timeout: .seconds(4))
        try assert(try query("conversation-history-loading") == nil, "A new task never shows the loading state.")
        try assert(try query("conversation-opening") == nil, "A new task opens its conversation without the opening shell.")
        try attach("A new task shows its empty state at once, never the loading state")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assert(try diagnosticEvents().filter { $0["event"] as? String == "conversation.opening.shell_shown" }.isEmpty,
                   "A new task mounts its conversation directly, never through the opening shell.")

        let title = "Opened history"
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        let taskID = try self.taskID(named: title)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Say hello."])
        let plain = try cli(["conversation", "history", taskID])
        try assert(plain["task"] == nil, "A plain read returns only the conversation.")
        let reply = try unwrap((plain["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "assistant" }?["text"] as? String, "reply")
        let opened = try cli(["conversation", "history", taskID, "--limit", "80", "--defer-images", "--include-task"])
        try assert((opened["task"] as? [String: Any])?["id"] as? String == taskID, "The read returns the task beside its messages.")
        try assert((opened["task"] as? [String: Any])?["status"] as? String == (try taskRecord(id: taskID)?["status"] as? String),
                   "The read's task carries the task's status.")

        func open(_ id: String) throws {
            _ = try waitFor("task-card-\(id)", timeout: .seconds(10))
            try clickTaskCardTitle(taskID: id)
            _ = try waitFor("task-view-title", timeout: .seconds(40))
        }
        func showsLoading(_ context: String) throws {
            let loading = try waitFor("conversation-history-loading", timeout: .seconds(4))
            try assert(try query("empty-conversation") == nil, "\(context): a conversation that is still loading never claims to be empty.")
            let composer = try waitFor("message-composer")
            try assert(abs(loading.midX - composer.midX) < 4,
                       "\(context): the loading state is centered over the composer, not pushed to the transcript's leading edge: \(loading.bounds) \(composer.bounds)")
            try attach("\(context): a held history read shows Loading conversation, not the empty state")
            try attach("\(context): the loading state", elementID: "conversation-history-loading")
            try assert(try query("conversation-history-loading") != nil, "\(context): the screenshots were taken while the read was still held.")
        }
        try open(taskID)
        try showsLoading("Task")
        try assert(try query("conversation-scroll-view")?.value == "Loading conversation history", "The transcript reads as loading.")
        // The click's own frame shows the conversation's light shell; the full conversation replaces it after.
        func openingEvents() throws -> [String] {
            try diagnosticEvents().filter {
                ($0["event"] as? String)?.hasPrefix("conversation.opening.") == true && ($0["taskID"] as? String)?.uppercased() == taskID.uppercased()
            }.compactMap { $0["event"] as? String }
        }
        try waitUntil(timeout: .seconds(5), "Both opening events are written.") { try openingEvents().count >= 2 }
        let opening = try openingEvents()
        try assert(opening == ["conversation.opening.shell_shown", "conversation.opening.mounted"],
                   "Opening shows the conversation's shell first, then mounts the full conversation once: \(opening)")
        try assert(try query("conversation-opening") == nil, "The shell is gone once the conversation is built.")
        try waitUntil(timeout: .seconds(45), "The stored messages replace the loading state.") { try self.transcriptMessage(reply) != nil }
        try assert(try query("conversation-history-loading") == nil, "The loading state is gone once the messages are in.")
        try assert(try query("empty-conversation") == nil, "A conversation with messages is not empty.")
        _ = try waitFor("message-composer")
        _ = try waitFor("composer-attach-button")
        try waitUntil(timeout: .seconds(10), "Task sidebar appears") {
            try self.query("task-sidebar") != nil || self.query("task-sidebar-collapsed") != nil
        }
        try attach("The stored messages replace the loading state")
        try replaceComposerText(with: "Return to task")
        try click(waitFor("back-to-board-button"))
        try waitForAbsence("message-composer", timeout: .seconds(10))
        try open(taskID)
        try waitUntil(timeout: .seconds(65), "The task reply survives reopening.") {
            try self.transcriptMessage(reply) != nil || self.transcriptContains(reply)
        }
        _ = try waitFor("message-composer") { $0.text == "Return to task" || $0.value == "Return to task" }
        try replaceComposerText(with: "Resumed task")
        _ = try waitFor("composer-attach-button")
        try waitUntil(timeout: .seconds(10), "Task sidebar appears") {
            try self.query("task-sidebar") != nil || self.query("task-sidebar-collapsed") != nil
        }
        try attach("Reopened task accepts input alongside the latest reply")
        try click(waitFor("back-to-board-button"))
        try waitForAbsence("message-composer", timeout: .seconds(10))
        let externalImage = fixture.root.appendingPathComponent("reopen.png")
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=")?.write(to: externalImage)
        _ = try cli(["task", "draft", taskID, "--text", "External task", "--image", externalImage.path])
        try open(taskID)
        try waitUntil(timeout: .seconds(65), "Newer task draft is restored") {
            let field = try self.query("message-composer")
            return field?.value == "External task" || field?.text == "External task"
        }
        try click(waitFor("pending-chat-image-*"))
        _ = try waitFor("chat-image-full-size")
        try attach("Externally restored attachment opens from the composer")
        try click(waitFor("close-chat-image-viewer"))
        try waitForAbsence("chat-image-full-size", timeout: .seconds(10))
        try click(waitFor("back-to-board-button"))
        try waitForAbsence("message-composer", timeout: .seconds(10))
        let externalTask = try cli(["conversation", "history", taskID, "--include-task"])
        try assert((externalTask["task"] as? [String: Any])?["savedPrompt"] as? String == "External task", "Closing preserves the newer task draft.")
        try assert(((externalTask["task"] as? [String: Any])?["draftImageDataURLs"] as? [String])?.count == 1, "Back preserves the attachment.")
        try open(taskID)

        // A task with no messages loads too, and shows its empty state only once it has.
        let neverStarted = "Opened never-started prompt"
        try createTaskFixture(title: neverStarted, roots: [fixture.primary.path])
        let neverStartedID = try self.taskID(named: neverStarted)
        let submitted = "Submitted before Playhouse restarted."
        _ = try runCLI(["task", "draft", neverStartedID, "--text", ""])
        _ = try runCLI(["task", "prompt", neverStartedID, "--text", submitted, "--status", "In Progress", "--submitted", "true"], extraEnvironment: Self.submitWithoutTurn)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try open(neverStartedID)
        try showsLoading("Empty task")
        _ = try waitFor("empty-conversation", timeout: .seconds(45))
        try assert(try query("conversation-history-loading") == nil, "The empty state replaces the loading state.")
        // The record that read reconciled restores the never-started prompt to the composer.
        try waitUntil(timeout: .seconds(10), "The reconciled record returns the never-started prompt to the composer.") {
            let composer = try self.query("message-composer")
            return composer?.value == submitted || composer?.text == submitted
        }
        try assert(try taskRecord(id: neverStartedID)?["status"] as? String == "Waiting Response", "The never-started task waits for a response.")
        let reopened = try cli(["conversation", "history", neverStartedID, "--include-task"])
        try assert((reopened["messages"] as? [Any])?.count == 0, "The never-started task has no messages.")
        try assert((reopened["task"] as? [String: Any])?["status"] as? String == "Waiting Response", "The read reconciles the status.")
        try assert((reopened["task"] as? [String: Any])?["savedPrompt"] as? String == submitted, "The read keeps the prompt as the saved draft.")
        try assert(try diagnosticEvents().contains {
            $0["event"] as? String == "task.lifecycle_reconcile.succeeded"
                && $0["taskID"] as? String == neverStartedID
                && $0["reason"] as? String == "restore_submitted_draft"
                && $0["previousStatus"] as? String == "In Progress"
                && $0["status"] as? String == "Waiting Response"
                && $0["bridgeRequestID"] is String
        }, "The reconciled history read records the draft recovery.")
        // Opening a task that doesn't exist fails without a task record.
        let missing = try runCLI(["conversation", "history", "A8AC713C-BDD7-4B54-9B4A-6D6CCD7F957C", "--include-task"], expectedStatus: 3)
        try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "A missing task is not_found.")
        try assert(missing["result"] == nil, "A failed opening read returns no task.")
        try attach("An empty conversation shows its empty state once loaded")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))

        // The standalone chat opens through the same read.
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")
        _ = try runCLI(["conversation", "send", chatID, "--message", "Say hello in the chat."])
        let chat = try cli(["conversation", "history", chatID, "--include-task"])
        try assert((chat["task"] as? [String: Any])?["id"] as? String == chatID, "A chat's opening read returns the chat beside its messages.")
        let chatReply = try unwrap((chat["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "assistant" }?["text"] as? String, "standalone chat reply")
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        try showsLoading("Standalone chat")
        try waitForAbsence("conversation-history-loading", timeout: .seconds(45))
        defer { try? attach("Standalone chat after the history read") }
        try waitUntil(timeout: .seconds(20), "The chat's stored messages replace the loading state.") {
            // Follow mode anchors on the reply. Earlier bubbles can be outside the narrow
            // sidebar's GTK accessibility viewport at that point.
            try self.transcriptMessage(chatReply) != nil || self.transcriptContains(chatReply)
        }
        try assert(try query("conversation-history-loading") == nil, "The loading state is gone once the chat's messages are in.")
        try assert(try query("empty-conversation") == nil, "A chat with messages never shows its empty state.")
        _ = try waitFor("message-composer")
        _ = try waitFor("composer-attach-button")
        try attach("The standalone chat's messages replace the loading state")
        try replaceComposerText(with: "Return to chat")
        try click(waitFor("chat-sidebar-button"))
        try waitForAbsence("message-composer", timeout: .seconds(10))
        try click(waitFor("chat-sidebar-button"))
        try waitUntil(timeout: .seconds(65), "The chat reply survives reopening.") {
            try self.transcriptMessage(chatReply) != nil || self.transcriptContains(chatReply)
        }
        _ = try waitFor("message-composer") { $0.text == "Return to chat" || $0.value == "Return to chat" }
        try replaceComposerText(with: "Resumed chat")
        _ = try waitFor("composer-attach-button")
        try attach("Reopened chat accepts input alongside the latest reply")
        try replaceComposerText(with: "Resumed chatx")
        try replaceComposerText(with: "Resumed chat")
        try click(waitFor("chat-sidebar-button"))
        try waitForAbsence("message-composer", timeout: .seconds(10))
        _ = try cli(["task", "draft", chatID, "--text", "External chat", "--image", externalImage.path])
        try click(waitFor("chat-sidebar-button"))
        try waitUntil(timeout: .seconds(65), "Newer chat draft is restored") {
            let field = try self.query("message-composer")
            return field?.value == "External chat" || field?.text == "External chat"
        }
        try click(waitFor("chat-sidebar-button"))
        try waitForAbsence("message-composer", timeout: .seconds(10))
        let externalChat = try cli(["conversation", "history", chatID, "--include-task"])
        try assert((externalChat["task"] as? [String: Any])?["savedPrompt"] as? String == "External chat", "Closing preserves the newer chat draft.")
        try assert(((externalChat["task"] as? [String: Any])?["draftImageDataURLs"] as? [String])?.count == 1, "Back preserves the attachment.")
    }
}

extension LinuxUIFixture {
    /// The app's tooltip window beside `element`: a popup window within 80 pixels of it that
    /// doesn't hold it, as the popover a control sits in (the schedule hint) does.
    fileprivate func shortcutTooltipWindow(near element: AccessibleElement) throws -> [Int]? {
        let main = try mainWindowID()
        let ids = String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)], status: nil), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { $0 != main }
        for id in ids {
            let frame = try xWindowFrame(id)
            let (x, y, width, height) = (frame[0], frame[1], frame[2], frame[3])
            guard width > 1, height > 1 else { continue }
            let holdsElement = x <= element.left && y <= element.top && x + width >= element.right && y + height >= element.bottom
            let horizontalGap = max(0, max(element.left - (x + width), x - element.right))
            let verticalGap = max(0, max(element.top - (y + height), y - element.bottom))
            if !holdsElement && horizontalGap <= 80 && verticalGap <= 80 { return [x, y, width, height] }
        }
        return nil
    }

    /// Hovers `id` until its tooltip shows, requires its help to read exactly `help`, shortcut
    /// included, keeps a close-up, then moves away so the tooltip closes, as the macOS
    /// `assertShortcutHelpText`. GTK shows the accessible help text as the tooltip.
    fileprivate func assertShortcutHelpText(for id: String, equals help: String) throws {
        var tooltip: [Int]?
        for attempt in 0..<3 where tooltip == nil {
            let element = try waitFor(id)
            try moveMouseAway()
            Thread.sleep(forTimeInterval: 1)
            try hover(element)
            for dx in [0.35, 0.65, 0.45, 0.55] {
                Thread.sleep(forTimeInterval: 0.15)
                _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.left + Int(Double(element.width) * dx)),
                                                     String(element.top + Int(Double(element.height) * (0.5 + Double(attempt) * 0.05)))])
            }
            _ = try? waitUntil(timeout: .seconds(6), "") {
                tooltip = try self.shortcutTooltipWindow(near: element)
                return tooltip != nil
            }
        }
        let shown = try unwrap(tooltip, "Hovering should present the native help text ‘\(help)’ beside \(id).")
        let element = try waitFor(id)
        try assert(element.help == help, "The tooltip shows the control's help ‘\(help)’: \(String(describing: element.help))")
        let left = min(element.left, shown[0]), top = min(element.top, shown[1])
        let right = max(element.right, shown[0] + shown[2]), bottom = max(element.bottom, shown[1] + shown[3])
        let script = "import sys\nfrom PIL import ImageGrab\nx0, y0, x1, y1 = map(int, sys.argv[2:6])\nImageGrab.grab(bbox=(max(0, x0), max(0, y0), x1, y1)).save(sys.argv[1])\n"
        let fileName = String("Hover hint: \(help)".map { "\":<>|*?\r\n/\\".contains($0) ? "-" : $0 })
        _ = try? command("/usr/bin/python3", ["-c", script, artifacts.appendingPathComponent(fileName + ".png").path]
                        + [left - 16, top - 16, right + 16, bottom + 16].map(String.init))
        // Moving away closes the tooltip; inside a popover the pointer first moves off the
        // control within the popover's own surface.
        let window = try windowBounds()
        let away = [(element.midX, max(0, element.top - 30)), (window[0] + window[2] * 35 / 100, window[1] + window[3] * 85 / 100)]
        for (x, y) in away {
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(x), String(y)])
            if (try? waitUntil(timeout: .seconds(4), "") { try self.shortcutTooltipWindow(near: element) == nil }) != nil { return }
        }
        throw LinuxUITestFailure(message: "Moving away should close the tooltip ‘\(help)’.")
    }

    // case-contract: test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints | Important buttons have keyboard shortcuts that press them, and every button with a shortcut names it at the end of its hover hint, which reads exactly that text, keys and modifiers included. On the board, Command-N opens a new task, which the CLI lists as Untitled task, Shift-Command-C opens and closes the standalone chat and Shift-Command-D opens and closes the Done archive, and their hover hints read Create a new task (⌘N), Open the standalone chat (⇧⌘C) and Browse completed tasks (⇧⌘D). On Linux, Control takes Command's place in both the keys and the hints, which name them as GTK does (Ctrl+N, Shift+Ctrl+C, Shift+Ctrl+D), and macOS's Control beside Command is Super (Ctrl+Super+S). In the new task, Shift-Command-P turns Plan mode on and off (hint Plan before making changes (⇧⌘P)), Shift-Command-R opens the Add repository picker (hint Add a repository (⇧⌘R)), the schedule hint's Done button names Return, its default-action key (Use this schedule; Send then schedules the task (Return)), Control-Command-S hides and shows the task sidebar (hint Hide sidebar (⌃⌘S)), Shift-Command-K opens the Skills page (hint Skills, Rules & MCP (⇧⌘K)), whose close button, a Button atom with the cancel shortcut, reads Close (Esc) and, opened from a focused composer, closes it on Escape, after which typing still goes to the composer, and Command-[ returns to the board (hint Back to Kanban (⌘[)). In a Codex task with a repository worktree, Control-` opens the terminal (hint Open a terminal in this task's worktree (⌃`)) and hides it again while the shell has focus, and Command-. stops a running turn (hint Pause Codex response (⌘.)), which then offers Continue and leaves the task Waiting Response. A Button atom's shortcut prop takes default, cancel, or cmd, ctrl or option with any other modifiers and a key, joined by +: the Plugin Catalog's Button page has a Shortcut button that Shift-Command-B presses (Pressed 1 times) and whose hover hint reads Shift-Command-B presses it (⇧⌘B); `plugin render` reports that button's shortcut prop and runs its onPress, renders default, cancel and key combinations (cmd+shift+b, ctrl+option+t, option+`, cmd+], cmd+;, ctrl+return, cmd++) without errors, and reports in errors with exit 1, naming the shortcut, an invalid shortcut (empty, a modifier with no key, an unknown or repeated modifier, a key that is neither one character nor a key name, or a key with no cmd, ctrl or option, such as n, shift+n or return, which would take it from typing) and one Playhouse uses itself, whatever the order of its modifiers (cmd+n, shift+cmd+d, ctrl+`, or the menu bar's cmd+q). Diagnostics identify the Stop shortcut and join it to the daemon command, record the Plugin Catalog menu press and atom dispatch, and record CLI command outcomes.
    func test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints() throws {
        // On Linux Cmd is Ctrl, and with Cmd taken by Ctrl, macOS's Ctrl is Super when the two are
        // combined (GTKAtomControls' `applyShortcut`); a lone macOS Ctrl stays Ctrl.
        let executable = fixture.root.appendingPathComponent("codex-fixture-hold-interrupt").path
        codexFixtureExecutable = executable
        let ready = URL(fileURLWithPath: executable + ".interrupt-ready")
        let received = URL(fileURLWithPath: executable + ".interrupt-received")
        let release = URL(fileURLWithPath: executable + ".interrupt-release")
        for marker in [ready, received, release] { try? FileManager.default.removeItem(at: marker) }
        // A titled task with a repository gets its worktree at once, so its terminal can open.
        let workTaskID = try unwrap(try cli([
            "task", "create", "--title", "Shortcut work", "--prompt", "Fixture task description.", "--provider", "codex",
        ])["id"] as? String, "work task")
        _ = try runCLI(["task", "repository", "add", workTaskID, "--repo", fixture.primary.path])

        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("new-task-button", timeout: .seconds(15))
        try assertShortcutHelpText(for: "new-task-button", equals: "Create a new task (Ctrl+N)")
        try assertShortcutHelpText(for: "chat-sidebar-button", equals: "Open the standalone chat (Shift+Ctrl+C)")
        try assertShortcutHelpText(for: "done-archive-button", equals: "Browse completed tasks (Shift+Ctrl+D)")

        try keys("ctrl+shift+d")
        _ = try waitFor("done-archive-title", timeout: .seconds(5))
        try attach("Shift-Command-D opened the Done archive")
        try keys("ctrl+shift+d")
        try waitForAbsence("done-archive-title", timeout: .seconds(5))

        try keys("ctrl+n")
        _ = try waitFor("back-to-board-button", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(10), "The new task is saved, and the CLI lists it beside the fixture task.") {
            let tasks = (try? self.cli(["task", "list"]))?["tasks"] as? [[String: Any]] ?? []
            return Set(tasks.compactMap { $0["title"] as? String }) == ["Shortcut work", "Untitled task"]
        }

        let plan = try waitFor("conversation-plan-button", timeout: .seconds(10))
        try assert(plan.value == "Off", "The new task starts with Plan mode off.")
        try assertShortcutHelpText(for: "conversation-plan-button", equals: "Plan before making changes (Shift+Ctrl+P)")
        try keys("ctrl+shift+p")
        try waitUntil(timeout: .seconds(5), "Shift-Command-P turns Plan mode on.") { try self.isModeOn("conversation-plan-button") }
        try attach("Shift-Command-P turned Plan mode on")
        try keys("ctrl+shift+p")
        try waitUntil(timeout: .seconds(5), "Shift-Command-P turns it off again.") { try self.query("conversation-plan-button")?.value == "Off" }

        _ = try waitFor("add-conversation-repository-button", timeout: .seconds(5))
        try assertShortcutHelpText(for: "add-conversation-repository-button", equals: "Add a repository (Shift+Ctrl+R)")
        try keys("ctrl+shift+r")
        _ = try waitFor("conversation-repository-search", timeout: .seconds(5))
        try attach("Shift-Command-R opened the repository picker")
        try keys("Escape")
        try waitForAbsence("conversation-repository-search", timeout: .seconds(5))

        // A native button whose shortcut is the window's default action names Return.
        _ = try openScheduleHint()
        try assertShortcutHelpText(for: "schedule-done-button", equals: "Use this schedule; Send then schedules the task (Return)")
        try keys("Escape")
        try waitForAbsence("schedule-hint", timeout: .seconds(10))

        _ = try waitFor("hide-task-sidebar-button", timeout: .seconds(5))
        try assertShortcutHelpText(for: "hide-task-sidebar-button", equals: "Hide sidebar (Ctrl+Super+S)")
        try keys("ctrl+super+s")
        _ = try waitFor("task-sidebar-collapsed", timeout: .seconds(5))
        try attach("Control-Command-S hid the task sidebar")
        try keys("ctrl+super+s")
        _ = try waitFor("task-sidebar", timeout: .seconds(5))

        try assertShortcutHelpText(for: "open-skills-button", equals: "Skills, Rules & MCP (Shift+Ctrl+K)")
        // From a focused composer, whose editor would otherwise keep Escape from the page.
        try click(waitFor("message-composer"))
        try keys("ctrl+shift+k")
        _ = try waitFor("skills-back-button", timeout: .seconds(10))
        // The Button atom names its cancel shortcut, Escape, after the hint's own text.
        try assertShortcutHelpText(for: "skills-back-button", equals: "Close (Esc)")
        try keys("Escape")
        try waitForAbsence("skills-back-button", timeout: .seconds(10))
        try type("q")
        try waitUntil(timeout: .seconds(5), "After the Skills page closes, typing still goes to the composer.") {
            let composer = try self.query("message-composer")
            return composer?.text == "q" || composer?.value == "q"
        }
        try keys("BackSpace")
        try waitUntil(timeout: .seconds(5), "The typed letter is deleted again.") {
            let composer = try self.query("message-composer")
            return (composer?.text ?? "").isEmpty
        }

        try assertShortcutHelpText(for: "back-to-board-button", equals: "Back to Kanban (Ctrl+[)")
        try keys("ctrl+bracketleft")
        _ = try waitFor("new-task-button", timeout: .seconds(10))
        try assert(try query("back-to-board-button") == nil, "Command-[ leaves the task.")

        try openTask(named: "Shortcut work")
        _ = try waitFor("toggle-terminal-button", timeout: .seconds(15), matching: { $0.enabled })
        try assertShortcutHelpText(for: "toggle-terminal-button", equals: "Open a terminal in this task's worktree (Ctrl+`)")
        try keys("ctrl+grave")
        let terminal = try waitFor("task-terminal-view", timeout: .seconds(10))
        try attach("Control-backtick opened the terminal")
        // From inside the shell too: the terminal doesn't keep the key for itself.
        try click(terminal)
        // Linux: the app's other Ctrl chords stay the shell's. Ctrl+[ is the mounted Back to Kanban
        // button's shortcut and a shell's Escape, so it must reach the shell and leave the task
        // open; only the toggle's Ctrl+` is taken ahead of the focused terminal.
        try keys("ctrl+bracketleft")
        try assertStaysFalse(for: .seconds(2), "Ctrl+[ in a focused shell stays the shell's and leaves the task open.") {
            ((try? self.query("back-to-board-button")) ?? nil) == nil || ((try? self.query("task-terminal-view")) ?? nil) == nil
        }
        try keys("ctrl+grave")
        try waitForAbsence("task-terminal-panel", timeout: .seconds(10))

        try sendFromComposer("Hold until stopped by a shortcut.")
        try waitUntil(timeout: .seconds(20), "The turn is running.") { FileManager.default.fileExists(atPath: ready.path) }
        _ = try waitFor("pause-response-button", timeout: .seconds(20), matching: { $0.enabled })
        try assertShortcutHelpText(for: "pause-response-button", equals: "Pause Codex response (Ctrl+.)")
        try keys("ctrl+period")
        try waitUntil(timeout: .seconds(10), "Command-. stops the turn.") { FileManager.default.fileExists(atPath: received.path) }
        try Data("acknowledge interrupt\n".utf8).write(to: release)
        _ = try waitFor("continue-response-button", timeout: .seconds(15))
        try waitForStatus(workTaskID, "Waiting Response")
        for marker in [ready, received, release] { try? FileManager.default.removeItem(at: marker) }

        try clickPluginsMenuItem("Plugin Catalog")
        try click(waitFor("plugin-catalog-atom-Button", timeout: .seconds(15)))
        let pressCount = try waitFor("button-press-count", timeout: .seconds(10))
        try assert(pluginText(pressCount) == "Pressed 0 times", "The Button page starts at no presses: \(pluginText(pressCount))")
        _ = try waitFor("button-shortcut")
        try assertShortcutHelpText(for: "button-shortcut", equals: "Shift-Command-B presses it (Shift+Ctrl+B)")
        try keys("ctrl+shift+b")
        try waitUntil(timeout: .seconds(5), "Shift-Command-B presses the Shortcut button, which runs its onPress.") {
            self.pluginText(try self.query("button-press-count")) == "Pressed 1 times"
        }

        try waitUntil(timeout: .seconds(5), "Diagnostics identify keyboard Stop, the catalog menu, and plugin dispatch.") {
            let events = (try? self.diagnosticEvents()) ?? []
            guard let stop = events.first(where: {
                $0["event"] as? String == "ui.interaction.started" &&
                $0["kind"] as? String == "stop" && $0["taskID"] as? String == workTaskID &&
                $0["inputSource"] as? String == "keyboard_shortcut"
            }), let actionID = stop["actionID"] as? String else { return false }
            let stopped = events.contains {
                $0["event"] as? String == "bridge.request.succeeded" &&
                $0["command"] as? String == "conversation.stop" && $0["actionID"] as? String == actionID &&
                $0["result.interrupted"] as? String == "true"
            }
            let openedCatalog = events.contains {
                $0["event"] as? String == "ui.interaction.started" &&
                $0["control"] as? String == "open-plugin-catalog"
            }
            let dispatched = events.contains {
                $0["event"] as? String == "ui.interaction.started" &&
                $0["kind"] as? String == "atom_event" &&
                $0["atom"] as? String == "Button" && $0["handler"] as? String == "onPress"
            }
            return stopped && openedCatalog && dispatched
        }

        // Last, back on the board, as on macOS. The Plugin Catalog is a page of the main window
        // on Linux rather than a window of its own, so Escape, its Back button's cancel shortcut,
        // stands in for macOS's Command-W.
        try moveMouseAway()
        try keys("Escape")
        try waitForAbsence("button-press-count", timeout: .seconds(10))
        try keys("ctrl+bracketleft")
        _ = try waitFor("new-task-button", timeout: .seconds(10))
        try keys("ctrl+shift+c")
        _ = try waitFor("chat-sidebar", timeout: .seconds(15))
        try attach("Shift-Command-C opened the standalone chat")
        try keys("ctrl+shift+c")
        try waitForAbsence("chat-sidebar", timeout: .seconds(5))
    }
}

extension LinuxUIFixture {
    /// Whether `container` shows a text reading exactly `text`, as macOS
    /// `container.staticTexts[text].exists`. GTK exposes a run of prose as one label rather than a
    /// text per block, so a line of a label counts too (a list's tab after its marker read as a space).
    fileprivate func markdownShows(_ container: String, _ text: String) -> Bool {
        ((try? queryInside(container)) ?? []).contains { element in
            guard element.width > 0 else { return false }
            if element.label == text || element.name == text { return true }
            return element.label.components(separatedBy: "\n").contains {
                $0.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespaces) == text
            }
        }
    }

    /// The text attributes (Pango's, as AT-SPI reports them) at `offset` of the first text control
    /// inside `container` whose text holds `text`.
    fileprivate func markdownTextAttributes(inside container: String, containing text: String, offset: Int) throws -> [String: String] {
        let script = """
        import importlib.util, json, sys
        from gi.repository import GLib
        spec = importlib.util.spec_from_file_location("aw", sys.argv[1]); aw = importlib.util.module_from_spec(spec); spec.loader.exec_module(aw)
        bus = aw.Bus()
        bus_name = aw.application(bus, int(sys.argv[2]))
        tree = aw.Tree(bus, bus_name) if bus_name else None
        box = aw.find_element(tree, tree.root, sys.argv[3]) if tree else None
        nodes = [node for node in tree.descendants(box, showing_only=True) if aw.TEXT in node.interfaces] if box else []
        texts = aw.text_of(tree, nodes)
        found = next(((node, value) for node, value in zip(nodes, texts) if value and sys.argv[4] in value), None)
        result = None
        if found:
            node, value = found
            reply = tree.call_all([(node.path, aw.TEXT, "GetAttributes", GLib.Variant("(i)", (value.index(sys.argv[4]) + int(sys.argv[5]),)))])[0]
            result = dict(reply[0]) if reply else None
        print(json.dumps(result))
        """
        let data = try command("/usr/bin/python3", ["-c", script, "\(scripts)/accessible-window.py", String(app.processIdentifier), container, text, String(offset)])
        guard let attributes = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            throw LinuxUITestFailure(message: "No text attributes in \(container) at \(text): \(String(decoding: data, as: UTF8.self))")
        }
        return attributes
    }

    /// How many selections AT-SPI reports in the first text control inside `container` whose
    /// text holds `text`.
    fileprivate func markdownSelectionCount(inside container: String, containing text: String) throws -> Int {
        let script = """
        import importlib.util, json, sys
        spec = importlib.util.spec_from_file_location("aw", sys.argv[1]); aw = importlib.util.module_from_spec(spec); spec.loader.exec_module(aw)
        bus = aw.Bus()
        bus_name = aw.application(bus, int(sys.argv[2]))
        tree = aw.Tree(bus, bus_name) if bus_name else None
        box = aw.find_element(tree, tree.root, sys.argv[3]) if tree else None
        nodes = [node for node in tree.descendants(box, showing_only=True) if aw.TEXT in node.interfaces] if box else []
        texts = aw.text_of(tree, nodes)
        found = next((node for node, value in zip(nodes, texts) if value and sys.argv[4] in value), None)
        reply = tree.call_all([(found.path, aw.TEXT, "GetNSelections", None)])[0] if found else None
        print(json.dumps(reply[0] if reply else None))
        """
        let data = try command("/usr/bin/python3", ["-c", script, "\(scripts)/accessible-window.py", String(app.processIdentifier), container, text])
        return try unwrap((try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? Int,
                          "selection count in \(container): \(String(decoding: data, as: UTF8.self))")
    }

    fileprivate func renderMarkdownPlugin(_ source: String, expectedStatus: Int32 = 0) throws -> [String: Any] {
        let file = dataDirectory.appendingPathComponent("plugin-markdown-\(UUID().uuidString.prefix(8)).js")
        try source.write(to: file, atomically: true, encoding: .utf8)
        return try unwrap(try runCLI(["plugin", "render", "--file", file.path], expectedStatus: expectedStatus)["result"] as? [String: Any], "render result")
    }

    fileprivate func markdownNode(_ testID: String, in tree: [String: Any]) -> [String: Any]? {
        if (tree["props"] as? [String: Any])?["testID"] as? String == testID { return tree }
        for child in tree["children"] as? [[String: Any]] ?? [] {
            if let found = markdownNode(testID, in: child) { return found }
        }
        return nil
    }

    fileprivate func markdownStrings(_ node: [String: Any]) -> String {
        (node["children"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "#text" }.compactMap { $0["text"] as? String }.joined()
    }

    // case-contract: test_markdown_atom_renders_formatted_markdown | The Plugin Catalog lists the Markdown atom, whose page renders Markdown atoms into formatted native text with no plugin error: its skill sample shows its frontmatter as a table of its entries (release-notes) with no raw --- fences, a heading without its # marks that is taller than the body text, a paragraph whose bold, italic and inline code show without their markers, bullet and numbered list items, a quote with a leading bar, all in one selectable text view whose select-all copy takes the heading, list and quote together as shown text (no Markdown marks, frontmatter or code), while a Markdown without selectable lets nothing be selected or copied; a Swift code block card, a table with its cells and the text after a rule; a Markdown whose frontmatter is hide shows only its body, and a Markdown given raw string children renders them as Markdown (a heading without its ## marks). `plugin render` reports a Markdown atom from its text prop or from its string children with no errors and its props as given, including the raw quote marker in the catalog source, while a frontmatter other than table or hide, a mistyped size or selectable, an atom child, or an event the atom doesn't raise is reported in errors with exit 1.
    func test_markdown_atom_renders_formatted_markdown() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try clickPluginsMenuItem("Plugin Catalog")
        try click(waitFor("plugin-catalog-atom-Markdown", timeout: .seconds(15)))
        _ = try waitFor("markdown-skill", timeout: .seconds(10))
        try assert(try query("plugin-error") == nil, "The Markdown page renders without a plugin error.")
        try assert(markdownShows("markdown-skill-frontmatter", "release-notes"), "The frontmatter shows as a table of its entries.")
        try assert(!markdownShows("markdown-skill", "---"), "The raw frontmatter fences don't show.")
        try assert(markdownShows("markdown-skill", "Release notes"), "The heading shows without its # marks.")
        try assert(!markdownShows("markdown-skill", "# Release notes"), "The heading's marks don't show.")
        try assert(markdownShows("markdown-skill", "Summarize merged changes from git log, briefly."),
                   "Bold, italic and inline code show without their markers.")
        try assert(markdownShows("markdown-skill", "Group changes by area."), "A bullet list item renders.")
        // The heading is drawn in a larger font than the body text, read from the label's own text attributes.
        let heading = try markdownTextAttributes(inside: "markdown-skill", containing: "Release notes", offset: 0)
        let item = try markdownTextAttributes(inside: "markdown-skill", containing: "Group changes by area.", offset: 0)
        try assert((Double(heading["size"] ?? "") ?? 0) > (Double(item["size"] ?? "") ?? .infinity),
                   "The heading is larger than the body text: \(heading) vs \(item)")
        try assert(markdownShows("markdown-skill", "1. Collect the changes"), "A numbered list item renders with its number.")
        // The heading, paragraph, list items and quote share one text view, so a selection runs
        // across them, while the code block stays in its own card.
        let prose = try unwrap(try queryInside("markdown-skill", id: "markdown-skill-prose-*").first { $0.width > 0 }, "The prose renders as one text view.")
        let proseID = try unwrap(prose.id, "prose ID")
        let proseText = prose.value.flatMap { $0.isEmpty ? nil : $0 } ?? prose.label
        for text in ["Release notes", "Summarize merged changes", "Group changes by area.", "Collect the changes", "Keep it short."] {
            try assert(proseText.contains(text), "The prose run holds \(text): \(proseText)")
        }
        try assert(!proseText.contains("changes.map"), "The code block is not part of the prose text.")
        try assert(markdownShows("markdown-skill", "Keep it short."), "A quote renders without its > mark.")
        // Sample the middle of the 3-point bar and the blank gutter before the quote text, on the
        // quote's line.
        // The quote's own accessibility block gives its line.
        let quoteBlock = try unwrap(try queryInside("markdown-skill", id: "markdown-skill-quote-*").first { $0.width > 0 }, "the quote's block")
        let quoteMidY = quoteBlock.midY
        let bar = try screenColumnLuminance(x: prose.left + 1, top: quoteMidY, bottom: quoteMidY)
        let gutter = try screenColumnLuminance(x: prose.left + 7, top: quoteMidY, bottom: quoteMidY)
        try assert(abs(bar[0] - gutter[0]) > 0.08,
                   "The quote's leading bar contrasts with its gutter: bar \(bar) gutter \(gutter), quote block \(quoteBlock.bounds) in prose \(prose.bounds)")
        try setClipboard("")
        try click(prose)
        // The label takes the keyboard on the render after the click.
        try waitUntil(timeout: .seconds(5), "Selecting the prose and copying takes its text: \((try? clipboard) ?? "")") {
            try self.keys("ctrl+a")
            Thread.sleep(forTimeInterval: 0.3)
            try self.keys("ctrl+c")
            Thread.sleep(forTimeInterval: 0.3)
            return try !self.clipboard.isEmpty
        }
        try attach("The Markdown atom's prose selected across heading, paragraph, lists and quote", elementID: "markdown-skill")
        let copied = try clipboard
        try assert(copied.contains("Release notes") && copied.contains("Group changes by area.") && copied.contains("Keep it short."),
                   "Selecting the prose and copying takes the heading, the list and the quote together: \(copied)")
        try assert(!(copied.contains("# ") || copied.contains("name:") || copied.contains("**") || copied.contains("changes.map")),
                   "The copy is the text as shown, without Markdown marks, frontmatter or the code card: \(copied)")
        // A Markdown without selectable shows its text but doesn't let it be selected.
        let unselectable = try unwrap(try queryInside("markdown-hidden-frontmatter", id: "markdown-hidden-frontmatter-prose-*").first { $0.width > 0 },
                                      "The non-selectable Markdown's prose renders as a text view.")
        try setClipboard("unselectable-sentinel")
        try doubleClick(unselectable)
        try keys("ctrl+a")
        try keys("ctrl+c")
        Thread.sleep(forTimeInterval: 0.5)
        // GTK leaves the keyboard with the selectable prose clicked above (a click on a label that
        // takes no focus doesn't move it), so the copy may still be that prose's selection; what
        // matters is that the non-selectable Markdown itself selects and copies nothing.
        let afterUnselectable = try clipboard
        try assert(afterUnselectable == "unselectable-sentinel" || afterUnselectable == copied,
                   "Double-clicking and selecting all in a non-selectable Markdown selects nothing to copy: \(afterUnselectable)")
        try assert(!afterUnselectable.contains("Only the body shows"), "Nothing of the non-selectable Markdown is copied: \(afterUnselectable)")
        try assert(try markdownSelectionCount(inside: "markdown-hidden-frontmatter", containing: "Only the body shows") == 0,
                   "The non-selectable Markdown holds no selection.")
        try assert(markdownShows("markdown-skill", "Swift"), "A fenced block shows as a code card named for its language.")
        try assert(markdownShows("markdown-skill", "Area") && markdownShows("markdown-skill", "App"), "A table shows its header and cells.")
        try assert(markdownShows("markdown-skill", "The end."), "The text after a rule renders.")
        try assert(markdownShows("markdown-hidden-frontmatter", "Only the body shows."), "A Markdown with frontmatter hide shows its body.")
        try assert(!markdownShows("markdown-hidden-frontmatter", "hidden") && (try query("markdown-hidden-frontmatter-frontmatter")) == nil,
                   "Hidden frontmatter doesn't show.")
        try assert(markdownShows("markdown-children", "From string children"), "Raw string children render as Markdown.")
        try attach("The Markdown atom renders formatted Markdown")
        try attach("The Markdown atom's skill sample", elementID: "markdown-skill")

        let page = try cli(["plugin", "render", "--page", "Markdown"])
        try assert((page["errors"] as? [String])?.isEmpty == true, "The Markdown catalog page renders without errors: \(page)")
        let tree = try unwrap(page["tree"] as? [String: Any], "tree")
        let skillProps = try unwrap(markdownNode("markdown-skill", in: tree)?["props"] as? [String: Any], "skill props")
        try assert(skillProps["frontmatter"] as? String == "table", "The skill sample's frontmatter is table.")
        try assert(skillProps["selectable"] as? Bool == true, "The skill sample is selectable.")
        try assert((skillProps["text"] as? String)?.hasPrefix("---\nname: release-notes\n") == true, "The skill sample's text is its raw source.")
        let hiddenProps = try unwrap(markdownNode("markdown-hidden-frontmatter", in: tree)?["props"] as? [String: Any], "hidden props")
        try assert(hiddenProps["frontmatter"] as? String == "hide", "The hidden sample's frontmatter is hide.")
        try assert(hiddenProps["size"] as? Double == 11, "The hidden sample's size is 11.")
        try assert(hiddenProps["color"] as? String == "secondary", "The hidden sample's color is secondary.")
        let childrenNode = try unwrap(markdownNode("markdown-children", in: tree), "children node")
        try assert(childrenNode["type"] as? String == "Markdown", "The children sample is a Markdown atom.")
        try assert(markdownStrings(childrenNode) == "## From string children\nA Markdown atom also reads its raw strings.",
                   "A Markdown's raw string children are its source.")

        let rendered = try renderMarkdownPlugin(##"Playhouse.render(h(Markdown, { text: "# Title\n**bold** and `code`", size: 14, testID: "doc" }));"##)
        try assert((rendered["errors"] as? [String])?.isEmpty == true, "A plugin renders a Markdown atom from its text prop: \(rendered)")
        let doc = try unwrap(markdownNode("doc", in: try unwrap(rendered["tree"] as? [String: Any], "tree")), "doc")
        try assert(doc["type"] as? String == "Markdown", "The rendered node is a Markdown atom.")
        try assert((doc["props"] as? [String: Any])?["text"] as? String == "# Title\n**bold** and `code`", "The text prop is kept as given.")
        try assert((doc["props"] as? [String: Any])?["size"] as? Double == 14, "The size prop is kept as given.")
        let fromStrings = try renderMarkdownPlugin(#"Playhouse.render(h(Markdown, { testID: "doc" }, "- one\n", "- two"));"#)
        try assert((fromStrings["errors"] as? [String])?.isEmpty == true, "A plugin renders a Markdown atom from string children: \(fromStrings)")
        try assert(markdownStrings(try unwrap(markdownNode("doc", in: try unwrap(fromStrings["tree"] as? [String: Any], "tree")), "doc")) == "- one\n- two",
                   "The string children are kept as given.")

        for (source, message) in [
            (#"Playhouse.render(h(Markdown, { frontmatter: "show" }, "x"));"#, #"<Markdown> has an invalid prop: frontmatter: expected "table" or "hide", found "show""#),
            (#"Playhouse.render(h(Markdown, { size: "large" }, "x"));"#, "<Markdown> has an invalid prop: size: expected a number, found a string"),
            (#"Playhouse.render(h(Markdown, { selectable: "yes" }, "x"));"#, "<Markdown> has an invalid prop: selectable: expected a boolean, found a string"),
            (#"Playhouse.render(h(Markdown, null, h(Text, null, "x")));"#, "<Markdown> can't hold <Text>"),
            (#"Playhouse.render(h(Markdown, { onLink: function () {} }, "x"));"#, #"<Markdown> has no event "onLink""#),
        ] {
            let failed = try renderMarkdownPlugin(source, expectedStatus: 1)
            try assert((failed["errors"] as? [String] ?? []).contains { $0.contains(message) }, "\(source) reports \(message): \(failed)")
        }
    }
}

extension LinuxUIFixture {
    static let cases34: [String: LinuxUICase] = [
        "test_standalone_chat_new_page_skips_last_page_context": { try $0.test_standalone_chat_new_page_skips_last_page_context() },
        "test_claude_optimized_follow_up_starts_fresh_seeded_session": { try $0.test_claude_optimized_follow_up_starts_fresh_seeded_session() },
        "test_codex_optimized_follow_up_starts_fresh_seeded_session": { try $0.test_codex_optimized_follow_up_starts_fresh_seeded_session() },
        "test_conversation_read_positions_messages_and_tools": { try $0.test_conversation_read_positions_messages_and_tools() },
        "test_markdown_atom_renders_formatted_markdown": { try $0.test_markdown_atom_renders_formatted_markdown() },
        "test_optimized_context_steer_and_queued_follow_ups": { try $0.test_optimized_context_steer_and_queued_follow_ups() },
        "test_conversation_open_reads_reconciled_history_and_shows_loading": { try $0.test_conversation_open_reads_reconciled_history_and_shows_loading() },
        "test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints": { try $0.test_keyboard_shortcuts_press_buttons_and_name_them_in_hover_hints() },
    ]
}
