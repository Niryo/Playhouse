import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases19.swift.
extension LinuxUIFixture {
    // case-contract: test_plan_mode_renders_markdown_in_conversation | Selecting Plan mode keeps planning active across completed turns and reopening; follow-up instructions start another plan turn, and Start Implementing is hidden until a first message is sent and while the agent waits on answers to its questions, then stays enabled with an empty composer, switches to Code mode, and starts an implementation turn; subsequent composer messages remain Code turns. The plan renders automatically as Markdown with visible spacing, remains selectable and copyable as one complete text view, and CLI events and bridge history preserve the exact plan text and latest implementation handoff. Ordered list items stay on separate lines instead of being merged, including a list that starts on the line right after a paragraph without a blank line, a list that starts at 2 after a heading (rendered as items 2-5 with their real numbers, while a "3. " line inside a paragraph stays prose), and a fenced code block renders as a distinct block with its declared language label and a copy action that places its exact source on the pasteboard. A Markdown pipe table renders as a distinct bordered grid with a header row and data rows instead of raw pipe/dash text, preserving cell content and column alignment and wrapping a long cell onto every line it needs instead of cutting it off with an ellipsis, while CLI/XPC history preserves the exact raw table source text. A table cell's text is selectable: selecting a word in a cell and copying places that word on the pasteboard, and the cell it came from appears unchanged in the CLI/XPC history's raw table source. Multiple plan deltas are summarized per item with count and byte totals at turn completion, with no per-delta notification records and no plan text in diagnostics. While the first plan is still streaming in and fits the viewport, the question that started it stays pinned near the top of the transcript, consistent with the user message preceding its final answer in CLI/XPC history. The plan streams in four held deltas that end inside a paragraph, inside a list item after it, and inside the fenced code block; CLI/XPC events carry exactly those deltas in order, and at each held stage the plan's one prose text view and its code block show exactly the text streamed so far, with nothing repeated or left over from an earlier stage, before the completed plan shows its whole code block. A `>` quote renders as its own quote block without its marker and a `---` line between blocks as a rule rather than text, while history keeps both as raw Markdown.
    func test_plan_mode_renders_markdown_in_conversation() throws {
        let fixtureOwnerMarker = fixture.root.appendingPathComponent(".playhouse-bridge-fixture")
        try assert(try String(contentsOf: fixtureOwnerMarker, encoding: .utf8) == "Playhouse bridge tests own this deterministic fixture (v1).\n",
                   "Refusing to use a Codex fixture in a directory Playhouse does not own.")
        let fixtureCopy = fixture.root.appendingPathComponent("codex-fixture-markdown")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureCopy.path), "The UI runner must prepare the Markdown fixture before launch.")
        let deltaHold = URL(fileURLWithPath: fixtureCopy.path + ".plan-delta-hold")
        func deltaReady(_ stage: Int) -> URL { URL(fileURLWithPath: fixtureCopy.path + ".plan-delta-ready-\(stage)") }
        func releaseDelta(_ stage: Int) throws {
            try Data().write(to: URL(fileURLWithPath: fixtureCopy.path + ".plan-delta-release-\(stage)"))
        }
        try Data().write(to: deltaHold)
        codexFixtureExecutable = fixtureCopy.path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Plan mode Markdown", roots: [fixture.primary.path])
        try openTask(named: "Plan mode Markdown")
        try setPlanMode(true)

        let taskID = try taskID(named: "Plan mode Markdown")
        let emptyConversation = try runCLI(["conversation", "history", taskID])["result"] as? [String: Any]
        try assert((emptyConversation?["messages"] as? [[String: Any]])?.count ?? 0 == 0, "The handoff availability check should start with an empty conversation.")
        try assert(try waitFor("message-composer").label.isEmpty, "The composer starts empty.")
        try assertStaysFalse(for: .seconds(2), "Plan mode should not offer Start Implementing before a first message exists.") {
            try self.query("start-implementing-button") != nil
        }

        let goalButton = try waitFor("conversation-goal-button", timeout: .seconds(5))
        let planButton = try waitFor("conversation-plan-button")
        try assert(planButton.right < goalButton.left + 1, "The Goal button sits right of the Plan button: \(planButton.bounds) \(goalButton.bounds)")
        func highlight(_ id: String) throws -> Int { try orangePixelCount(try waitFor(id)) }
        func tint(_ id: String) throws -> Double { try modeBackgroundTintFraction(try waitFor(id)) }
        try assert(try highlight("conversation-plan-button") > 20, "The Plan button is highlighted orange while plan mode is on.")
        try assert(try highlight("conversation-goal-button") < 5, "The Goal button has no orange highlight while it is off.")
        try assert(try tint("conversation-plan-button") > 0.25, "The Plan button's background is tinted orange while on.")
        try assert(try tint("conversation-goal-button") < 0.05, "The Goal button's background has no orange tint while off.")
        try attachRegionScreenshot([try waitFor("composer-attach-button"), goalButton], named: "Composer close-up: Plan mode on")
        try click(goalButton)
        try waitUntil(timeout: .seconds(5), "The composer should enter Goal mode.") { try self.isModeOn("conversation-goal-button") }
        try waitUntil(timeout: .seconds(5), "Entering Goal mode should turn plan mode off.") { try !self.isModeOn("conversation-plan-button") }
        try assert(try query("start-implementing-button") == nil, "Entering Goal mode should not reveal Start Implementing in an empty conversation.")
        try waitUntil(timeout: .seconds(3), "The Goal button is highlighted orange while goal entry is on.") { try highlight("conversation-goal-button") > 20 }
        try assert(try highlight("conversation-plan-button") < 5, "The Plan button loses its highlight when Goal turns on.")
        try assert(try tint("conversation-goal-button") > 0.25, "The Goal button's background is tinted orange while on.")
        try assert(try tint("conversation-plan-button") < 0.05, "The Plan button's background has no orange tint while off.")
        try attachRegionScreenshot([try waitFor("composer-attach-button"), try waitFor("conversation-goal-button")], named: "Composer close-up: Goal on")
        try click(try waitFor("conversation-goal-button"))
        try waitUntil(timeout: .seconds(5), "Clicking the Goal button again should turn goal entry off.") { try !self.isModeOn("conversation-goal-button") }
        try assert(try !isModeOn("conversation-plan-button"), "Turning Goal off should not turn plan mode on.")
        try waitUntil(timeout: .seconds(3), "The Goal button loses its highlight when turned off.") { try highlight("conversation-goal-button") < 5 }
        try click(try waitFor("conversation-goal-button"))
        try waitUntil(timeout: .seconds(5), "The Goal button turns goal entry back on.") { try self.isModeOn("conversation-goal-button") }
        try click(try waitFor("conversation-plan-button"))
        try waitUntil(timeout: .seconds(5), "Plan mode should be selectable again after Goal.") { try self.isModeOn("conversation-plan-button") }
        try waitUntil(timeout: .seconds(5), "Turning plan mode on should leave Goal mode.") { try !self.isModeOn("conversation-goal-button") }
        try click(try waitFor("conversation-plan-button"))
        try waitUntil(timeout: .seconds(5), "Clicking the Plan button again should turn plan mode off.") { try !self.isModeOn("conversation-plan-button") }
        try click(try waitFor("conversation-plan-button"))
        try waitUntil(timeout: .seconds(5), "Clicking the Plan button once more should turn plan mode back on.") { try self.isModeOn("conversation-plan-button") }

        try typeIntoField("message-composer", text: "Plan the task.")
        try click(try waitFor("send-message-button") { $0.enabled })
        let markdownReply = "## Implementation plan\n\nStart with the **workspace model**.\n\nA separate paragraph confirms readable spacing between plan sections.\n\n" + (1...29).map {
            String(format: "- Implementation detail %02d: verify the saved conversation state and rendered result\n", $0)
        }.joined() + "- Final verification: confirm the latest message is visible after reopening\n\nTwo numbered steps follow on the very next lines:\n1. First numbered step: capture the baseline state before changes.\n\n2. Second numbered step: apply the fix and confirm there are no regressions.\n\n```javascript\nconsole.log(\"Hello, world!\");\n```\n\n| Step | Status |\n| --- | :---: |\n| Verify fixture | Done |\n| Render table | Pending |\n| Wrap long cell | This status note is deliberately long so that it has to wrap onto several lines inside its column instead of being cut off with an ellipsis, and it keeps going for a while longer so that even a wide window still needs at least three lines to show every word of it |\n\n> A quoted note: keep the fixture deterministic.\n\n---\n\n## Still open\n\n2. Open question two: should the installed app differ from the dev build?\n3. Open question three: when should the app restart?\n4. Open question four: which version numbers do we use?\n5. Open question five: may we use the local test feed?\n\nModel sizes vary a lot in practice, and\n3. 5 billion parameters is a common size."
        try waitUntil(timeout: .seconds(10), "The fixture should pause after the first plan delta.") { FileManager.default.fileExists(atPath: deltaReady(1).path) }
        // The streamed message can be replaced by its persisted item; read the partial plan once.
        let assistantMarkdown = try waitFor("assistant-message-*", containing: "Implementation plan", timeout: .seconds(20))
        let partialPlan = assistantMarkdown.label
        try assert(partialPlan.contains("workspace model"), "The partial plan should show its streamed content: \(partialPlan)")
        try assert(partialPlan.contains("\n\n"), "Distinct Markdown paragraphs should retain visible spacing: \(partialPlan)")
        try assert(!partialPlan.contains("Final verification"), "The rest of the plan should wait for the fixture release.")
        try waitUntil(timeout: .seconds(10), "While the partial plan still fits below it, the question that started the turn should stay pinned near the top of the transcript.") {
            guard let question = try self.transcriptMessage("Plan the task."), let viewport = try self.query("conversation-scroll-view") else { return false }
            return question.top >= viewport.top - 4 && question.top <= viewport.top + 120
        }

        // The streaming plan grows in place: each held stage shows exactly the text streamed so
        // far, ending inside a paragraph, then a list item after it, then the code block.
        func streamingProse() -> String? {
            ((try? queryAll("assistant-markdown-prose-*", containing: "Implementation plan")) ?? []).first?.label
        }
        // The code card's own label also names its language, so read the code's text view in it.
        var lastCode: String?
        func streamingCode() -> String? {
            // Read inside the code card only: a read of the whole window takes seconds here.
            guard let language = ((try? query("assistant-markdown-code-block-language-*")) ?? nil)?.id,
                  let block = language.split(separator: "-").last else { lastCode = nil; return nil }
            lastCode = ((try? queryInside("assistant-markdown-code-block-\(block)")) ?? []).last { $0.label.hasPrefix("console.log(") }?.label
            return lastCode
        }
        func shownCode() -> String { "\(String(describing: lastCode)) \(lastCode.map { $0.unicodeScalars.map { String($0.value, radix: 16) } } ?? [])" }
        // The Linux tree lists only what is on screen, so the transcript is nudged down to the
        // code card below the pinned question.
        func waitForCode(_ expected: String, _ message: String) throws {
            do {
                try waitUntil(timeout: .seconds(20), message) {
                    if streamingCode() == nil, let transcript = try self.query("conversation-scroll-view") { try self.scroll(over: transcript, clicks: 2) }
                    return lastCode == expected
                }
            } catch { throw LinuxUITestFailure(message: "\(message) shown=\(shownCode())") }
        }
        let planOpening = ["Implementation plan", "Start with the workspace model."]
        let fullSecondParagraph = "A separate paragraph confirms readable spacing between plan sections."
        func detail(_ number: Int) -> String {
            String(format: "•\tImplementation detail %02d: verify the saved conversation state and rendered result", number)
        }
        func assertStreamedProse(_ lines: [String], stage: Int) throws {
            let expected = lines.joined(separator: "\n")
            try waitUntil(timeout: .seconds(20), "Stage \(stage) should show exactly the plan streamed so far, with nothing repeated or left over from earlier stages; shown=\(String(describing: streamingProse())), expected=\(expected)") {
                streamingProse() == expected
            }
        }
        try assertStreamedProse(planOpening + ["A s"], stage: 1)
        try releaseDelta(1)
        try waitUntil(timeout: .seconds(10), "The fixture should pause after the second plan delta.") { FileManager.default.fileExists(atPath: deltaReady(2).path) }
        try assertStreamedProse(planOpening + [fullSecondParagraph] + (1...10).map(detail) + ["•\tImplementation detail 11: verify"], stage: 2)
        try attach("Plan grown into its list while streaming")
        try releaseDelta(2)
        try waitUntil(timeout: .seconds(10), "The fixture should pause after the third plan delta.") { FileManager.default.fileExists(atPath: deltaReady(3).path) }
        try assertStreamedProse(planOpening + [fullSecondParagraph] + (1...29).map(detail) + [
            "•\tFinal verification: confirm the latest message is visible after reopening",
            "Two numbered steps follow on the very next lines:",
            "1.\tFirst numbered step: capture the baseline state before changes.",
            "2.\tSecond numbered step: apply the fix and confirm there are no regressions.",
        ], stage: 3)
        try waitForCode("console.log(\"Hello", "The code block should show the code streamed so far.")
        try releaseDelta(3)
        try waitUntil(timeout: .seconds(30), "The completed plan should replace the partial plan.") { self.transcriptContains("Final verification") }
        try waitForCode("console.log(\"Hello, world!\");", "The completed code block should show all of its code.")
        try FileManager.default.removeItem(at: deltaHold)
        try assert(try isModeOn("conversation-plan-button"), "Plan mode should stay selected after a planning response completes.")
        try assert(!transcriptContains("<proposed_plan>"), "The plan should be shown automatically without its protocol wrapper.")
        try assert(!transcriptContains("</proposed_plan>"), "The closing protocol wrapper should not be visible.")

        try typeIntoField("message-composer", text: "Revise the plan to clarify the persistence step.")
        try click(try waitFor("send-message-button") { $0.enabled })
        func history() -> [[String: Any]] {
            (try? runCLI(["conversation", "history", taskID], extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": fixtureCopy.path])["result"] as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        }
        func turnFollows(_ userText: String, mode: String) -> Bool {
            let messages = history()
            guard let userIndex = messages.firstIndex(where: { $0["role"] as? String == "user" && $0["text"] as? String == userText }),
                  let finalIndex = messages.lastIndex(where: { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" })
            else { return false }
            return finalIndex > userIndex && fixtureHistoryTurns(fixtureCopy).last?["conversationMode"] as? String == mode
        }
        try waitUntil(timeout: .seconds(45), "A follow-up instruction should complete another plan turn.") {
            turnFollows("Revise the plan to clarify the persistence step.", mode: "plan")
        }
        try assert(try isModeOn("conversation-plan-button"), "A follow-up plan should leave Plan mode enabled.")

        try click(try waitFor("back-to-board-button"))
        try openTask(named: "Plan mode Markdown")
        _ = try waitFor("conversation-plan-button", timeout: .seconds(10))
        try assert(try isModeOn("conversation-plan-button"), "Reopening the task should preserve its planning mode.")
        let reloadedMessages = history()
        try assert(reloadedMessages.contains { $0["role"] as? String == "assistant" && $0["text"] as? String == markdownReply },
                   "The exact Markdown source should persist after reopening the plan conversation.")
        // The store records each outcome nudge Playhouse sends after a turn as sent; this fixture
        // completes it without a reply, so only nudges may follow the latest response.
        let nudgePrefix = "Playhouse internal outcome nudge:"
        let lastReply = try unwrap(reloadedMessages.lastIndex { $0["role"] as? String == "assistant" })
        try assert(reloadedMessages[(lastReply + 1)...].filter {
            !($0["role"] as? String == "user" && ($0["text"] as? String ?? "").hasPrefix(nudgePrefix))
        }.isEmpty, "The latest response should be last in bridge history, followed only by outcome nudges.")
        let prompts = reloadedMessages.filter {
            $0["role"] as? String == "user" && !($0["text"] as? String ?? "").hasPrefix(nudgePrefix)
        }.compactMap { $0["text"] as? String }
        try assert(prompts == ["Plan the task.", "Revise the plan to clarify the persistence step."], "Each sent prompt is stored once, in order: \(prompts)")
        let planDiagnostics = try diagnosticEvents()
        let planSummary = try unwrap(planDiagnostics.first {
            $0["event"] as? String == "codex.notification.summary" && $0["method"] as? String == "item/plan/delta"
        }, "the plan delta summary")
        try assert((Int(planSummary["notificationCount"] as? String ?? "0") ?? 0) >= 2, "The summary counts the deltas: \(planSummary)")
        try assert((Int(planSummary["payloadBytes"] as? String ?? "0") ?? 0) > 0, "The summary counts the bytes: \(planSummary)")
        try assert(planSummary["flushReason"] as? String == "turn_completed", "The summary flushes at turn completion: \(planSummary)")
        try assert(!planDiagnostics.contains { $0["event"] as? String == "codex.notification" && $0["method"] as? String == "item/plan/delta" },
                   "No per-delta notification records.")
        let serializedPlanDiagnostics = String(data: try JSONSerialization.data(withJSONObject: planDiagnostics), encoding: .utf8) ?? ""
        try assert(!serializedPlanDiagnostics.contains(markdownReply), "Plan text must not be persisted in diagnostics.")
        try waitUntil(timeout: .seconds(10), "The completed plan should appear automatically after reopening.") { self.transcriptContains("Implementation plan") }
        try assert(transcriptContains("Start with the workspace model.") && transcriptContains("A separate paragraph confirms readable spacing"),
                   "Both paragraphs should render after reopening.")
        try assert(!transcriptContains("<proposed_plan>"), "The reloaded plan should hide its opening protocol wrapper.")
        try assert(!transcriptContains("</proposed_plan>"), "The reloaded plan should hide its closing protocol wrapper.")
        let sharedProse = try unwrap(try scrollTranscriptUntilExists("assistant-markdown-prose-*", containing: "Implementation plan"),
                                     "The plan should render as one selectable Markdown text view.").label
        for text in ["Start with the workspace model.", "A separate paragraph confirms readable spacing", "Implementation detail 01", "Second numbered step"] {
            try assert(sharedProse.contains(text), "The heading, paragraphs, and list items should share one selectable text: \(text)")
        }
        try assert(!sharedProse.contains("console.log"), "A fenced code block should stay in its own card.")
        // The shared text is taller than the viewport; click a line that is on screen.
        let firstItemID = "assistant-markdown-ordered-list-item-*"
        _ = try unwrap(try scrollTranscriptUntilExists(firstItemID, containing: "First numbered step"), "The first ordered item renders.")
        try assert(try scrollFullyIntoView(firstItemID, in: "conversation-scroll-view"), "The first ordered item scrolls into view.")
        try setClipboard("")
        try click(try waitFor(firstItemID, containing: "First numbered step"))
        // The label takes the keyboard on the render after the click.
        try waitUntil(timeout: .seconds(5), "Selecting all and copying copies the plan: \((try? clipboard) ?? "")") {
            try self.keys("ctrl+a")
            Thread.sleep(forTimeInterval: 0.3)
            try self.keys("ctrl+c")
            Thread.sleep(forTimeInterval: 0.3)
            return try !self.clipboard.isEmpty
        }
        let copiedPlan = try clipboard
        for text in ["Implementation plan", "Implementation detail 01", "Implementation detail 15",
                     "Final verification: confirm the latest message is visible after reopening",
                     "First numbered step", "Second numbered step", "console.log"] {
            try assert(copiedPlan.contains(text), "Selecting all should include \(text): \(copiedPlan)")
        }

        func orderedItem(_ text: String) throws -> AccessibleElement? { try query("assistant-markdown-ordered-list-item-*", containing: text) }
        let firstOrderedItem = try unwrap(try orderedItem("First numbered step"), "The first ordered list item should render as its own block.")
        try assert(!firstOrderedItem.label.contains("Second numbered step"), "Ordered list items should stay on separate lines instead of being merged.")
        try assert(!firstOrderedItem.label.contains("Two numbered steps follow"), "A list right under a paragraph line should not merge into that paragraph.")
        try assert(try orderedItem("Second numbered step") != nil, "The second ordered list item should render as its own block.")

        // A list that starts at 2 after a heading renders as its own numbered items 2-5, keeping
        // its numbers, while a "3. 5 billion" line inside a paragraph stays prose.
        try assert(try scrollTranscriptUntilExists("assistant-markdown-ordered-list-item-*", containing: "Open question two") != nil,
                   "A list starting at 2 should render as an ordered list.")
        for (number, word) in [(2, "two"), (3, "three"), (4, "four"), (5, "five")] {
            let item = try unwrap(try orderedItem("Open question \(word)"), "Question \(number) should render as its own list item.")
            try assert(item.label.hasPrefix("\(number). "), "The list should keep its real numbers; label=\(item.label)")
            try assert(item.label.components(separatedBy: "Open question").count == 2, "Each list item should stay on its own line instead of merging with its neighbors.")
        }
        try assert(try orderedItem("5 billion parameters") == nil, "A '3. ' line inside a paragraph must stay prose, not a list item.")
        try attach("Ordered list starting at 2 in the plan")

        let language = try unwrap(try scrollTranscriptUntilExists("assistant-markdown-code-block-language-*"),
                                  "The fenced code block should render with a visible language label.")
        try assert(accessibleLabelOrValue(of: language) == "Javascript", "The fenced code block's declared language should be displayed: \(accessibleLabelOrValue(of: language))")
        _ = try waitFor("assistant-markdown-code-block-copy-*", timeout: .seconds(5))
        // Scrolled to just inside the viewport's top, the button sits under the "Working in" bar
        // drawn over the transcript, which would take the click.
        try assert(try scrollFullyIntoView("assistant-markdown-code-block-copy-*", in: "conversation-scroll-view", margin: 60),
                   "The code block's copy button should scroll clear of the transcript's top bar.")
        try click(try waitFor("assistant-markdown-code-block-copy-*"))
        try waitUntil(timeout: .seconds(5), "Copying the code block should place its exact source on the clipboard: \((try? clipboard) ?? "")") {
            try self.clipboard == "console.log(\"Hello, world!\");"
        }

        let tableID = try unwrap(try scrollTranscriptUntilExists("assistant-markdown-table-*").flatMap { _ in
            try queryAll("assistant-markdown-table-*").compactMap(\.id).first { $0.range(of: #"^assistant-markdown-table-[0-9]+$"#, options: .regularExpression) != nil }
        }, "A Markdown pipe table should render as its own grid block.")
        func tableCell(_ suffix: String) throws -> AccessibleElement? { try query("\(tableID)-\(suffix)") }
        for (suffix, text) in [("header-0", "Step"), ("header-1", "Status"), ("cell-0-0", "Verify fixture"), ("cell-0-1", "Done"),
                               ("cell-1-0", "Render table"), ("cell-1-1", "Pending")] {
            try assert(accessibleLabelOrValue(of: try tableCell(suffix)) == text, "The table's \(suffix) should read \(text): \(accessibleLabelOrValue(of: try tableCell(suffix)))")
        }
        _ = try scrollFullyIntoView("\(tableID)-cell-2-1", in: "conversation-scroll-view", margin: 20)
        let longCell = try unwrap(try tableCell("cell-2-1"))
        let longCellText = accessibleLabelOrValue(of: longCell)
        try assert(longCellText.hasPrefix("This status note is deliberately long"), "The table's long cell should render in its own column.")
        // A cell's accessible frame is its text's own frame, so the text measured at that width
        // shows how tall the cell must be to show every line.
        let longCellTextHeight = try textHeight20(longCellText, size: 14, width: longCell.width + 1)
        try assert(longCellTextHeight > (try textHeight20("Pending", size: 14, width: longCell.width + 1)) * 2.5,
                   "The long cell's text should need several lines at the rendered column width: \(longCellTextHeight) at \(longCell.width)")
        try assert(Double(longCell.height) >= longCellTextHeight - 1,
                   "A long table cell should wrap onto every line its text needs instead of being cut off with an ellipsis: \(longCell.height) < \(longCellTextHeight)")
        try assert(!transcriptContains("| Verify fixture |"), "The table's raw pipe source should not be shown as text.")
        try assert(!transcriptContains("| --- |"), "The table's raw separator row should not be shown as text.")
        try attach("Markdown table renders as a bordered grid")

        // The border overlay covers the cell. The pointer must reach the text beneath it.
        try assert(try scrollFullyIntoView("\(tableID)-cell-0-0", in: "conversation-scroll-view", margin: 60),
                   "The table cell should scroll clear of the transcript's top bar.")
        try setClipboard("")
        // On Linux a cell's accessible frame includes its 8-point padding (macOS reports the
        // text's own frame), so the double click lands just inside the text's first word.
        let firstCell = try unwrap(try tableCell("cell-0-0"))
        try click(firstCell, atX: 14.0 / Double(firstCell.width), y: 0.5, repeat: 2)
        try waitUntil(timeout: .seconds(5), "Double-clicking through the table border and copying should place the cell's first word on the clipboard: \((try? clipboard) ?? "")") {
            Thread.sleep(forTimeInterval: 0.3)
            try self.keys("ctrl+c")
            Thread.sleep(forTimeInterval: 0.3)
            return try self.clipboard.trimmingCharacters(in: .whitespacesAndNewlines) == "Verify"
        }
        try attach("Markdown table cell word selected", elementID: tableID)

        // After the table, a quote renders as its own block without its marker, and a rule as a rule.
        let quote = try unwrap(try scrollTranscriptUntilExists("assistant-markdown-quote-*"), "A > quote should render as its own quote block.")
        try assert(accessibleLabelOrValue(of: quote) == "A quoted note: keep the fixture deterministic.", "The quote shows its text without the > marker: \(accessibleLabelOrValue(of: quote))")
        try assert(try scrollTranscriptUntilExists("assistant-markdown-rule-*") != nil, "A --- line between blocks should render as a rule.")
        try assert(!transcriptContains("> A quoted note"), "The quote's raw marker should not be shown as text.")
        try assert(!transcriptContains("---"), "The rule's raw dashes should not be shown as text.")
        try assert(try scrollFullyIntoView("assistant-markdown-quote-*", in: "conversation-scroll-view"), "The rendered quote should be visible for the screenshot.")
        try attach("Markdown quote and rule in the plan")
        try attachRegionScreenshot([try waitFor("assistant-markdown-quote-*"), try waitFor("assistant-markdown-rule-*")], named: "Markdown quote bar in the transcript")

        // The reply's last block is the closing paragraph after the table. A reopened
        // conversation opens at its newest question, not its end, so the paragraph is scrolled to.
        try assert(try scrollTranscriptUntilExists("assistant-markdown-prose-*", containing: "5 billion parameters") != nil,
                   "The reply's closing paragraph should be reachable below the table.")
        let startImplementing = try waitFor("start-implementing-button", timeout: .seconds(5))
        try assert(try waitFor("message-composer").label.isEmpty, "The handoff should be available while the composer is empty.")
        try assert(startImplementing.enabled, "Start Implementing should not require draft text.")
        try assert(try query("start-implementing-unavailable-reason") == nil, "A task with a working folder shows no missing-repository warning.")
        try click(startImplementing)
        try waitUntil(timeout: .seconds(20), "Starting implementation should switch the composer to Code mode (Plan off).") {
            try !self.isModeOn("conversation-plan-button")
        }
        try waitUntil(timeout: .seconds(45), "The handoff should start an implementation turn with the plan context.") {
            turnFollows("Start implementing the plan.", mode: "default")
        }
        try attach("Plan mode stays active until implementation starts")
    }

    // case-contract: test_assistant_reply_copy_message_copies_full_markdown | A reply whose Markdown holds a heading, bold text, a list, a pipe table and a fenced code block, which render as separate views a text selection cannot span, shows a Copy message button in its header only while the pointer is over that reply, its header or its body such as the table: with the reply still on screen, moving the pointer off it hides the button and hovering it reveals the button again. Clicking it places the reply's exact Markdown source on the pasteboard, table pipes, code fence and bold markers included, replacing what was there, and the button confirms the copy as Copied before returning to its resting state; the next reply's button copies only its own text. CLI/XPC history returns the same exact Markdown text for each reply, after a fresh read. Every provider's final reply renders through the one shared assistant reply view that holds the button and copies the message's stored text, so one representative provider (Codex) covers the case.
    func test_assistant_reply_copy_message_copies_full_markdown() throws {
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-success").path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Copy message", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Copy message")
        let markdownReply = "## Release summary\n\nThe **build** passed on every target.\n\n- Shipped the copy action\n- Kept the table intact\n\n| Target | Result |\n| --- | :---: |\n| macOS | Passed |\n| Daemon | Passed |\n\n```swift\nprint(\"copied\")\n```\n\nThat is everything in this reply."
        let followUpReply = "Answers received: Blue / fixture-secret."
        _ = try runCLI(["conversation", "send", taskID, "--message", "Copy message fixture input."])
        _ = try runCLI(["conversation", "send", taskID, "--message", "Copy message follow-up."])
        let history = try unwrap((try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])?["messages"] as? [[String: Any]])
        let replies = history.filter { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
        let markdownID = try unwrap(replies.first { $0["text"] as? String == markdownReply }?["id"] as? String,
                                    "History should hold the reply's exact Markdown: \(replies)")
        let followUpID = try unwrap(replies.first { $0["text"] as? String == followUpReply }?["id"] as? String)

        try openTask(named: "Copy message")
        let scrollView = "conversation-scroll-view"
        let markdownHeader = "assistant-provider-\(markdownID)", followUpHeader = "assistant-provider-\(followUpID)"
        let markdownCopy = "assistant-copy-message-\(markdownID)", followUpCopy = "assistant-copy-message-\(followUpID)"
        // The transcript opens at its latest turn, and earlier rows render only near the viewport.
        try assert(try scrollTranscriptUntilExists("assistant-message-\(markdownID)") != nil, "The Markdown reply should render.")
        let markdownTable = "assistant-markdown-table-*"
        let table = try waitFor(markdownTable, timeout: .seconds(5))
        let reply = try waitFor("assistant-message-\(markdownID)")
        try assert(table.top >= reply.top && table.bottom <= reply.bottom,
                   "The reply's table renders as its own grid, apart from the prose a selection covers: \(table.bounds) in \(reply.bounds)")

        let composer = try waitFor("message-composer")
        // Hiding is checked on the same reply while it is on screen: earlier rows render only near
        // the viewport, so another reply's missing button would prove nothing.
        try assert(try scrollTranscriptUntilExists(followUpHeader) != nil, "The follow-up header renders.")
        try assert(try scrollFullyIntoView(followUpHeader, in: scrollView, margin: 60), "The follow-up header scrolls into view.")
        try hover(composer)
        try waitForAbsence(followUpCopy, timeout: .seconds(5))
        try assert(try query(followUpHeader) != nil, "The follow-up reply stays on screen while its button is hidden.")
        try hover(try waitFor(followUpHeader))
        _ = try waitFor(followUpCopy, timeout: .seconds(5))
        try hover(composer)
        try waitForAbsence(followUpCopy, timeout: .seconds(5))

        try assert(try scrollTranscriptUntilExists(markdownHeader) != nil, "The Markdown header renders.")
        try assert(try scrollFullyIntoView(markdownHeader, in: scrollView, margin: 60), "The Markdown header scrolls into view.")
        try assert(try scrollFullyIntoView(markdownTable, in: scrollView, margin: 60), "The Markdown table scrolls into view.")
        try hover(composer)
        try waitForAbsence(markdownCopy, timeout: .seconds(5))
        try assert(try query(markdownHeader) != nil && query(markdownTable) != nil, "The Markdown reply stays on screen while its button is hidden.")
        // The body, not just the header: the pointer usually rests on the reply's text or table.
        try hover(try waitFor(markdownTable))
        let copyButton = try waitFor(markdownCopy, timeout: .seconds(5))
        let copyPath = try unwrap(copyButton.accessibilityPath, "the copy button's accessibility path")
        let header = try waitFor(markdownHeader)
        try assert(copyButton.label == "Copy message" || copyButton.name == "Copy message", "The button is Copy message: \(copyButton)")
        try attach("Copy message button revealed on hover")
        try attachRegionScreenshot([header, copyButton], named: "Copy message button close-up", padding: 24)

        try setClipboard("Earlier clipboard text")
        try click(copyButton)
        // Read the known button within the 1.5-second confirmation without walking the transcript.
        var copied: AccessibleElement?
        try waitUntil(timeout: .seconds(1), "The button should confirm the copy.") {
            copied = try self.query(markdownCopy, subtree: copyPath)
            return copied?.value == "Copied"
        }
        let confirmed = try unwrap(copied)
        try attachRegionScreenshot([header, confirmed], named: "Copy message confirms the copy", padding: 24)
        try attach("Copy message after the copy")
        try assert(try clipboard == markdownReply,
                   "Copy message should place the reply's exact Markdown, table pipes and code fence included, on the clipboard: \(try clipboard)")
        try waitUntil(timeout: .seconds(5), "The confirmation should return to the resting button.") {
            (try self.query(markdownCopy)?.value ?? "") != "Copied"
        }

        try assert(try scrollTranscriptUntilExists(followUpHeader) != nil, "The follow-up header renders again.")
        try assert(try scrollFullyIntoView(followUpHeader, in: scrollView, margin: 60), "The follow-up header scrolls into view again.")
        try hover(try waitFor(followUpHeader))
        try click(try waitFor(followUpCopy, timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(5), "Each reply's button copies only its own text: \((try? clipboard) ?? "")") { try self.clipboard == followUpReply }
    }

    // case-contract: test_start_implementing_explains_missing_repository | A task with neither a repository nor a working folder can still plan, but once the plan exists its Start Implementing button is disabled and explains why: its tooltip and accessibility value read "Add a repository to this task to start implementing.", and a visible No repository warning beside it carries the same reason and opens the repository picker. Bridge state for the planned task has no workspace roots and no repository worktrees. Adding a repository gives the task a workspace root; in the still-open conversation the warning disappears and Start Implementing enables without reopening the task, then switches to Code mode and starts an implementation turn recorded after the plan turn, which runs in the task's created repository worktree as its only workspace root.
    func test_start_implementing_explains_missing_repository() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-plan-handoff-markdown")
        let created = try runCLI(["task", "create", "--title", "Plan without repository", "--prompt", "Fixture task description."])
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String)
        func turnModes() -> [String] {
            fixtureHistoryTurns(executable)
                .filter { !(($0["userMessage"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:") }
                .compactMap { $0["conversationMode"] as? String }
        }
        func conversationMessages() -> [[String: Any]] {
            (try? self.runCLI(["conversation", "history", taskID])["result"] as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        }
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Plan without repository")

        try setPlanMode(true)
        try typeIntoField("message-composer", text: "Plan the task.")
        try click(try waitFor("send-message-button") { $0.enabled })

        let reason = "Add a repository to this task to start implementing."
        // macOS allows 30 s; a debug-build relayout of the whole transcript is slower here.
        _ = try waitFor("start-implementing-button", timeout: .seconds(60))
        try waitUntil(timeout: .seconds(30), "The plan turn completes without a repository or folder.") {
            conversationMessages().contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
        }
        try assert(turnModes() == ["plan"], "The plan turn ran in Plan mode: \(turnModes())")
        let startImplementing = try waitFor("start-implementing-button") { $0.value == reason }
        try assert(!startImplementing.enabled, "Implementing needs somewhere to change, so the handoff stays disabled.")
        let warning = try waitFor("start-implementing-unavailable-reason", timeout: .seconds(5))
        try assert(warning.label == "No repository" || warning.name == "No repository", "The warning reads No repository: \(warning)")
        try assert(warning.value == reason, "The warning carries the same reason as the button: \(String(describing: warning.value))")
        try assert(abs(warning.midY - startImplementing.midY) < 4, "The warning sits beside the button in the composer toolbar: \(warning.bounds) \(startImplementing.bounds)")
        try assertNativeHelpText(for: "start-implementing-button", equals: reason, afterHint: "Switches to Code mode and starts implementing this plan")
        try moveMouseAway()
        try waitUntil(timeout: .seconds(6), "Moving away dismisses the Start Implementing tooltip.") {
            try self.visibleTooltipWindow(near: try self.waitFor("start-implementing-button")) == nil
        }
        let task = try unwrap(try taskRecord(id: taskID))
        try assert((task["workspaceRoots"] as? [String] ?? []).isEmpty, "The task has no workspace root to implement in.")
        try assert((task["repositoryWorktrees"] as? [[String: Any]])?.count ?? 0 == 0, "The task has no repository worktree.")
        try attach("Start Implementing explains the missing repository")

        // The warning is the way to fix it: it opens the header's repository picker.
        try click(warning)
        _ = try waitFor("conversation-repository-search", timeout: .seconds(5))
        try chooseRepositorySuggestion("primary")
        // The header picker adds the repository as the task's root; its worktree is named and
        // created by the next send, so the handoff below is what creates it.
        try waitUntil(timeout: .seconds(20), "Adding the repository gives the task a workspace root.") {
            let record = try? self.taskRecord(id: taskID)
            let repositories = (record?["repositoryWorktrees"] as? [[String: Any]] ?? []).compactMap { $0["repositoryPath"] as? String }
            return repositories == [self.fixture.primary.path] && !(record?["workspaceRoots"] as? [String] ?? []).isEmpty
        }
        try waitUntil(timeout: .seconds(10), "The open conversation drops the warning and enables the handoff without reopening.") {
            try self.query("start-implementing-unavailable-reason") == nil && self.query("start-implementing-button")?.enabled == true
        }
        try assert(try waitFor("start-implementing-button").value == "Available", "The handoff reads Available.")
        try attach("Start Implementing enabled once a repository is added")

        try click(try waitFor("start-implementing-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "Starting implementation switches the composer to Code mode (Plan off).") {
            try !self.isModeOn("conversation-plan-button")
        }
        try waitUntil(timeout: .seconds(45), "The handoff starts an implementation turn that answers.") {
            // The fixture reuses one user item ID per thread, so the handoff's user item replaces
            // the plan's in history; the fixture's own turn log below records their order.
            let history = conversationMessages()
            guard let handoffIndex = history.firstIndex(where: { $0["role"] as? String == "user" && $0["text"] as? String == "Start implementing the plan." }),
                  let finalIndex = history.lastIndex(where: { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" })
            else { return false }
            return finalIndex > handoffIndex
        }
        try waitUntil(timeout: .seconds(30), "The handoff turn runs in Code mode after the plan turn: \(turnModes())") { turnModes() == ["plan", "default"] }
        // Paths are compared resolved, since /tmp fixtures can be reported through a link.
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        var lastRecord: [String: Any]?
        try waitUntil(timeout: .seconds(20), "The implementation turn runs in the task's created worktree: \(String(describing: lastRecord?["repositoryWorktrees"])) roots \(String(describing: lastRecord?["workspaceRoots"]))") {
            lastRecord = try? self.taskRecord(id: taskID)
            guard let record = lastRecord,
                  let worktree = (record["repositoryWorktrees"] as? [[String: Any]])?.first,
                  worktree["isPending"] as? Bool == false,
                  let path = worktree["worktreePath"] as? String,
                  resolved(path) != resolved(self.fixture.primary.path) else { return false }
            return (record["workspaceRoots"] as? [String] ?? []).map(resolved) == [resolved(path)]
        }
    }

    // case-contract: test_start_implementing_sends_composer_draft | With a plan in a task that has a working folder, a draft typed in the composer goes with Start Implementing: the click switches to Code mode and starts an implementation turn whose message is "Start implementing the plan." followed by a blank line and the draft, the draft leaves the composer, and the transcript shows the sent draft. CLI/XPC history keeps that exact message after the plan turn, and the provider's turn log records it in a Code-mode turn after the Plan-mode turn. Playhouse composes the handoff before the shared send that both providers take, so one representative provider (Codex) covers the case.
    func test_start_implementing_sends_composer_draft() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-plan-handoff-markdown")
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Plan handoff with draft", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Plan handoff with draft")
        func turnModes() -> [String] {
            fixtureHistoryTurns(executable)
                .filter { !(($0["userMessage"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:") }
                .compactMap { $0["conversationMode"] as? String }
        }
        func conversationMessages() -> [[String: Any]] {
            (try? cli(["conversation", "history", taskID]))?["messages"] as? [[String: Any]] ?? []
        }
        try openTask(named: "Plan handoff with draft")

        try setPlanMode(true)
        try typeIntoField("message-composer", text: "Plan the task.")
        try click(waitFor("send-message-button") { $0.enabled })
        // macOS allows 30 s; a debug-build relayout of the whole transcript is slower here.
        _ = try waitFor("start-implementing-button", timeout: .seconds(60)) { $0.enabled }
        try waitUntil(timeout: .seconds(30), "The plan turn completes.") {
            conversationMessages().contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
        }
        try assert(turnModes() == ["plan"], "The plan turn ran in Plan mode: \(turnModes())")

        let instructions = "Skip the persistence step for now."
        let handoff = "Start implementing the plan.\n\n\(instructions)"
        try replaceText(in: waitFor("message-composer"), with: instructions)
        _ = try waitFor("message-composer") { $0.label == instructions }
        try assert(try isModeOn("conversation-plan-button"), "Plan mode is still on before the handoff.")
        try attach("Draft typed before Start Implementing")

        try click(try waitFor("start-implementing-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "Starting implementation switches the composer to Code mode (Plan off).") {
            try !isModeOn("conversation-plan-button")
        }
        _ = try waitFor("message-composer", timeout: .seconds(20)) { !$0.label.contains(instructions) }
        try waitUntil(timeout: .seconds(45), "The handoff and the draft go out as one message that starts an implementation turn.") {
            let history = conversationMessages()
            guard let handoffIndex = history.firstIndex(where: { $0["role"] as? String == "user" && $0["text"] as? String == handoff }),
                  let finalIndex = history.lastIndex(where: { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" })
            else { return false }
            return finalIndex > handoffIndex
        }
        try waitUntil(timeout: .seconds(30), "The handoff turn runs in Code mode after the plan turn.") { turnModes() == ["plan", "default"] }
        let lastPrompt = fixtureHistoryTurns(executable).last {
            !(($0["userMessage"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:")
        }?["userMessage"] as? String ?? ""
        try assert(lastPrompt.contains(handoff), "The provider receives the draft with the handoff: \(lastPrompt)")
        // An outcome nudge can follow the handoff's reply and scroll the sent message out of view,
        // and the Linux tree lists only what is on screen (XCUITest finds it off screen too).
        try waitUntil(timeout: .seconds(30), "The transcript shows the draft in the sent message.") {
            if transcriptContains(instructions) { return true }
            return try self.scrollTranscriptUntilExists("user-message-*", containing: instructions) != nil
        }
        try attach("Start Implementing sent the draft in Code mode")
    }
    // case-contract: test_thread_goal_lifecycle_persists_through_cli_xpc | CLI/XPC Goal set/get/pause/resume/clear persist the objective and lifecycle state across fresh connections and enable the Goals app-server feature; setting a first Goal on an Untitled task generates and persists its title from the objective before the Goal starts, while title failure uses the first eight objective words as fallback; setting the same active Goal preserves its timer generation, clearing then setting another Goal creates a new generation with a fresh baseline, setting a Goal moves the task to In Progress, and invalid blank objectives preserve the current Goal. The UI shows the generated title after reopening the task and restores saved Goals; the opt-in live Codex integration confirms native startup, verifies the first Goal retains its elapsed duration, restores a legacy completion without timing metadata, and confirms a second Goal timer begins near zero; renders each achieved summary as a conversation item that visibly moves with scrolling and is anchored to its completing turn, verifies a later user follow-up appears after the prior achievement through turn completion, and preserves both items and their ordering in the read-only Done archive. Native turn activation is owned by the retained GUI runtime. Resuming a paused Goal in a fresh Codex provider loads the thread with the task's instructions and model.
    func test_thread_goal_lifecycle_persists_through_cli_xpc() throws {
        // The live Codex half of this case runs only in the macOS opt-in live integration; the
        // Linux suite runs the fixture half, as the macOS suite does by default.
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-goal-success").path
        try FileManager.default.createDirectory(at: dataDirectory.appendingPathComponent("codex-home"), withIntermediateDirectories: true)
        try launchApp(defaultParent: fixture.parent.path)
        let initialTaskTitle = "Untitled task"
        let displayedTaskTitle = "Generated fixture title"
        try createTaskFixture(title: initialTaskTitle, roots: [fixture.primary.path])
        let taskID = try taskID(named: initialTaskTitle)
        let objective = "Write a short two-line song about a dog, mark this Goal complete, and finish the task with no follow-up needed."
        _ = try runCLI(["conversation", "goal", taskID, "set", "--text", objective])
        _ = try runCLI(["conversation", "goal", taskID, "pause"])
        try openTask(named: displayedTaskTitle)
        try waitUntil(timeout: .seconds(10), "The first Goal should generate and display the task title.") {
            self.accessibleLabelOrValue(of: try self.query("task-view-title")) == displayedTaskTitle
        }
        try attach("First Codex Goal generates the task title")
        try attach("Generated task title close up", elementID: "task-view-title")

        _ = try waitFor("active-goal-progress-row", timeout: .seconds(10))
        func goalTitle() -> String { self.accessibleLabelOrValue(of: (try? self.query("active-goal-title")) ?? nil) }
        try assert(goalTitle().contains("Paused goal"), "Unexpected Goal title: \(goalTitle())")
        try assert(goalTitle().contains(objective), "Unexpected Goal objective: \(goalTitle())")
        try click(try waitFor("goal-expand-button"))
        try waitUntil(timeout: .seconds(5), "The expanded Goal shows its objective.") {
            self.accessibleLabelOrValue(of: try self.query("active-goal-details")).contains(objective)
        }
        try click(try waitFor("goal-expand-button"))

        try enterGoalMode()
        try click(try waitFor("send-message-button"))
        let error = try waitFor("codex-chat-error", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: error).contains("4,000 characters") || error.label.contains("4,000 characters"),
                   "Blank Goal text shows the validation error: \(error.label)")
        try assert(goalTitle().contains(objective), "The paused Goal keeps its objective: \(goalTitle())")
        try assert(goalTitle().contains("Paused goal"), "The Goal stays paused: \(goalTitle())")

        try click(try waitFor("goal-clear-button"))
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(5))
        terminateApp()
        let replacementObjective = "Write a short rhyme about a cat."
        _ = try runCLI(["conversation", "goal", taskID, "set", "--text", replacementObjective])
        _ = try runCLI(["conversation", "goal", taskID, "pause"])
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: displayedTaskTitle)
        _ = try waitFor("active-goal-progress-row", timeout: .seconds(10))
        try assert(goalTitle().contains(replacementObjective), "A replacement Goal should be restored after a CLI/XPC set: \(goalTitle())")
        let replacementTimer = try waitFor("goal-elapsed-time", timeout: .seconds(10))
        let replacementTimerText = accessibleLabelOrValue(of: replacementTimer)
        let replacementSeconds = Int(replacementTimerText.replacingOccurrences(of: "s", with: ""))
        try assert(replacementSeconds != nil, "Expected a replacement Goal timer in seconds, got: \(replacementTimerText)")
        try assert((replacementSeconds ?? Int.max) <= 5, "A Goal created after clearing should not inherit the cleared Goal's time: \(replacementTimerText)")
        try click(try waitFor("goal-clear-button"))
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(5))
        terminateApp()
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: displayedTaskTitle)
        try assertStaysFalse(for: .seconds(3), "A cleared Goal must stay cleared after reopening the task.") {
            try self.query("active-goal-progress-row") != nil
        }

        // Resuming a paused Goal in a fresh provider is what loads the thread, and the turns the Goal
        // then runs on its own use what it was loaded with: the task's instructions and model.
        _ = try runCLI(["conversation", "goal", taskID, "set", "--text", replacementObjective])
        _ = try runCLI(["conversation", "goal", taskID, "pause"])
        _ = try runCLI(["conversation", "model", taskID, "set", "gpt-6-sol"])
        try waitUntil(timeout: .seconds(10), "The open window shows the Goal the CLI set and paused.") { goalTitle().contains("Paused goal") }
        let executable = try unwrap(codexFixtureExecutable, "the Codex fixture")
        try restartFixtureProvider(URL(fileURLWithPath: executable))
        func fixtureHistory() -> [String: Any] {
            guard let data = FileManager.default.contents(atPath: executable + ".history") else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        func resumedModels() -> [Any] { fixtureHistory()["threadResumeModels"] as? [Any] ?? [] }
        let resumesBefore = resumedModels().count
        try click(waitFor("goal-pause-resume-button"))
        try waitUntil(timeout: .seconds(15), "Resuming the Goal in a fresh provider loads the thread.") { resumedModels().count > resumesBefore }
        try assert(resumedModels().last as? String == "gpt-6-sol", "A resumed Goal's thread loads with the task's model.")
        try assert(((fixtureHistory()["threadResumeDeveloperInstructions"] as? [Any])?.last as? String ?? "").contains("task outcome"),
                   "A resumed Goal's thread loads with the task's instructions.")
        try waitUntil(timeout: .seconds(10), "The Goal is no longer paused.") { !goalTitle().contains("Paused goal") }
        try attach("Goal resumed in a fresh provider")
    }

    // case-contract: test_codex_window_and_cli_share_one_app_server | A window and the CLI use one Codex app-server per Codex home. Every Codex request against one data folder (sends on two tasks, Goal set/get/pause/clear, history, usage and model-catalog refreshes, including the catalog refresh the app runs at launch, from the CLI and, in the UI, from an open window as well) runs on the same recorded server process, which listens on the shared unix socket with features.goals=true and the caller's CODEX_HOME and is the one live Codex manifest; it keeps running after every CLI Goal call, including a rejected blank objective, and a CLI call that spells the same CODEX_HOME differently reuses it. A send on the second task while the first task's Goal is active leaves that Goal active. The work turn Codex runs for the Goal is active and interruptible whether the window or the CLI set it; a history read, during it or after pausing the Goal ends it, and even with another model selected, never resumes the thread, because history is read from Playhouse's store. Each completed Goal commentary message appears in order in CLI history and the open conversation while the turn remains active, and reopening the task restores both messages during the turn. When pausing ends the turn, its final answer and terminal command activity join the existing commentary on the same provider turn exactly once and without a synthetic user message or a Codex thread read. Stop preserves a second turn's commentary and final item when the provider acknowledges interruption without a terminal event. A usage read the server never answers times out without stopping the server and keeps the last known Codex account, and the next refresh reads it again. In the UI, the window sets a Goal and follows the turn Codex starts for it, which stays active and interruptible while the CLI sends on the second task and ends when the window pauses the Goal; a Goal the CLI sets appears in the open window without reopening the task, the window's pause and clear reach the CLI's Goal reads, and the Agents info block shows the Codex account read through that server.
    func test_codex_window_and_cli_share_one_app_server() throws {
        let fixtureName = "codex-fixture-single-server-goal-success"
        codexFixtureExecutable = fixture.root.appendingPathComponent(fixtureName).path
        let stateDirectory = dataDirectory.appendingPathComponent("single-server-fixture-state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        codexFixtureStateDirectory = stateDirectory
        let codexHome = dataDirectory.appendingPathComponent("codex-home").path
        try FileManager.default.createDirectory(atPath: codexHome, withIntermediateDirectories: true)
        let launches = stateDirectory.appendingPathComponent("\(fixtureName).app-servers")
        // The app-servers the fixture recorded: socket servers, and stdio launches that are not a
        // socket server's own stdio child.
        func recordedServers() -> [[String: Any]] {
            let records = (try? jsonLines(launches)) ?? []
            let socketServers = Set(records.filter { ($0["listen"] as? String)?.hasPrefix("unix://") == true }.compactMap { $0["pid"] as? Int })
            return records.filter {
                ($0["listen"] as? String)?.hasPrefix("unix://") == true || !socketServers.contains($0["parentPID"] as? Int ?? -1)
            }
        }
        // Running and not a zombie.
        func isRunning(_ pid: Int) -> Bool {
            guard let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let nameEnd = line.lastIndex(of: ")") else { return false }
            return !["Z", "X"].contains(line[line.index(nameEnd, offsetBy: 2)])
        }
        @discardableResult
        func assertOneLiveServer(_ context: String, pid expectedPID: Int? = nil) throws -> [String: Any] {
            let servers = recordedServers()
            try assert(servers.count == 1, "\(context): one app-server runs per Codex home, got \(servers)")
            let server = try unwrap(servers.first)
            let pid = try unwrap(server["pid"] as? Int)
            try assert(isRunning(pid), "\(context): the shared app-server keeps running.")
            let live = agentManifests().filter { $0.kind == "codex" && agentIsAlive($0.manifest["process"] as? [String: Any]) }
            try assert(live.compactMap { (($0.manifest["process"] as? [String: Any])?["pid"] as? NSNumber)?.intValue } == [pid],
                       "\(context): the one live Codex manifest is the recorded server: \(live.map(\.manifest))")
            if let expectedPID { try assert(pid == expectedPID, "\(context): the same app-server serves the window and the CLI.") }
            return server
        }
        func cliGoal(_ arguments: [String], environment: [String: String] = [:]) throws -> [String: Any]? {
            try runCLI(["conversation", "goal"] + arguments, extraEnvironment: environment)["result"] as? [String: Any]
        }
        func runtimeState() throws -> [String: Any] {
            try unwrap(try runCLI(["conversation", "runtime"])["result"] as? [String: Any])
        }
        func codexUsage(_ environment: [String: String] = [:]) throws -> [String: Any]? {
            let providers = (try runCLI(["usage", "get", "--refresh"], extraEnvironment: environment)["result"] as? [String: Any])?["providers"] as? [[String: Any]]
            return providers?.first { $0["provider"] as? String == "codex" }
        }
        // The transcript rows reading exactly `text`, as the macOS `transcriptMessages(_:)` count.
        func transcriptMessages(_ text: String) throws -> [AccessibleElement] {
            try transcriptBubbles(containing: text).filter { $0.label == text || $0.name == text }
        }
        func goalWorking() -> Bool { ((try? query("pause-response-button")) ?? nil) != nil }
        func goalTitle() -> String { self.accessibleLabelOrValue(of: (try? self.query("active-goal-title")) ?? nil) }

        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Shared Codex server", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "codex",
        ])["result"] as? [String: Any])
        let taskID = try unwrap(created["id"] as? String)
        try openTask(named: "Shared Codex server")
        try sendFromComposer("Hello from the window.")
        try waitUntil(timeout: .seconds(15), "The window's message shows.") { try self.transcriptMessage("Hello from the window.") != nil }
        try waitUntil(timeout: .seconds(30), "The window's Codex turn should finish.") { !goalWorking() }
        let server = try assertOneLiveServer("After the window's send")
        let pid = try unwrap(server["pid"] as? Int)
        try assert((server["listen"] as? String)?.hasPrefix("unix://") == true, "The shared app-server listens on its unix socket.")
        try assert((server["arguments"] as? [String])?.contains("features.goals=true") == true, "The one app-server always enables Codex Goals.")
        try assert(server["codexHome"] as? String == codexHome, "The app-server runs on the window's and the CLI's Codex home: \(String(describing: server["codexHome"]))")
        let threadID = try unwrap(try taskRecord(id: taskID)?["codexThreadID"] as? String)
        func historyMessages() throws -> [[String: Any]] {
            let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
            return try unwrap(history["messages"] as? [[String: Any]])
        }
        let userMessageIDs = try historyMessages().filter { $0["role"] as? String == "user" }.compactMap { $0["id"] as? String }
        try attach("shared-codex-server-1-window-turn")

        // The window sets a Goal and follows the turn Codex starts for it.
        let objective = "Keep the shared server running."
        try enterGoalMode()
        try typeIntoField("message-composer", text: objective)
        try click(try waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("active-goal-progress-row", timeout: .seconds(10))
        // The window shows the followed Goal turn running with its stop control.
        try waitUntil(timeout: .seconds(30), "The window should follow the Goal's work turn.") { goalWorking() }
        try assert(try cliGoal([taskID, "get"])?["objective"] as? String == objective, "The CLI reads the window's Goal.")
        try assertOneLiveServer("After the window's Goal set", pid: pid)

        let firstProgress = "Checking the shared server."
        let secondProgress = "Verified the shared server."
        let goalReply = "Goal work: \(objective)"
        try waitUntil(timeout: .seconds(15), "Completed commentary appears in the open conversation during the Goal turn.") {
            try self.transcriptMessage(firstProgress) != nil
        }
        let firstMessage = try unwrap(try historyMessages().first { $0["text"] as? String == firstProgress })
        let goalTurnID = try unwrap(firstMessage["turnID"] as? String)
        func assertGoalMessages(_ expected: [String], turnID: String, checkGlobalCounts: Bool = true) throws {
            let messages = try historyMessages()
            let goalMessages = messages.filter { $0["turnID"] as? String == turnID }
            try assert(goalMessages.compactMap { $0["text"] as? String } == expected, "The Goal turn's messages: \(goalMessages)")
            try assert(goalMessages.compactMap { $0["role"] as? String } == expected.map { _ in "assistant" }, "The Goal turn's messages are the assistant's.")
            try assert(messages.filter { $0["role"] as? String == "user" }.compactMap { $0["id"] as? String } == userMessageIDs, "No synthetic user message: \(messages)")
            for text in expected where checkGlobalCounts {
                try assert(messages.filter { $0["text"] as? String == text }.count == 1, "\(text) is stored once.")
            }
        }
        try assertGoalMessages([firstProgress], turnID: goalTurnID)
        touch(stateDirectory.appendingPathComponent("release-goal-progress").path)
        _ = try cliGoal([taskID, "get"])
        try waitUntil(timeout: .seconds(15), "The next completed message appears before the Goal turn ends.") {
            try self.transcriptMessage(secondProgress) != nil
        }
        try assertGoalMessages([firstProgress, secondProgress], turnID: goalTurnID)
        let firstRow = try unwrap(try transcriptMessage(firstProgress)), secondRow = try unwrap(try transcriptMessage(secondProgress))
        try assert(firstRow.top < secondRow.top, "The commentary shows in order.")
        try assert(goalWorking(), "The Goal turn is still working.")
        try attach("shared-codex-server-live-goal-commentary")
        try attachRegionScreenshot([secondRow], named: "shared-codex-server-live-goal-message")

        try click(try waitFor("back-to-board-button"))
        try openTask(named: "Shared Codex server")
        try waitUntil(timeout: .seconds(15), "Reopening restores the first commentary.") { try self.transcriptMessage(firstProgress) != nil }
        try assert(try transcriptMessage(secondProgress) != nil, "Reopening restores the second commentary.")
        try waitUntil(timeout: .seconds(15), "Reopening restores the commentary while the Goal turn is still active.") { goalWorking() }
        try attach("shared-codex-server-reopened-live-goal")

        // A CLI send on another task, on the same server, leaves the followed Goal turn running.
        let other = try unwrap(try runCLI([
            "task", "create", "--title", "Second Codex task", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "codex",
        ])["result"] as? [String: Any])
        let otherID = try unwrap(other["id"] as? String)
        try assert(try runCLI(["conversation", "send", otherID, "--message", "Hello from the second task."])["ok"] as? Bool == true, "The second task's send succeeds.")
        try assert(try taskRecord(id: otherID)?["codexThreadID"] as? String != threadID, "The second task has its own thread.")
        let runtime = try runtimeState()
        try assert((runtime["activeThreadIDs"] as? [String] ?? []).contains(threadID), "The followed Goal turn stays active: \(runtime)")
        try assert((runtime["interruptibleThreadIDs"] as? [String] ?? []).contains(threadID), "The followed Goal turn stays interruptible: \(runtime)")
        try assert(goalWorking(), "The window still shows the Goal working.")
        try assertOneLiveServer("After a CLI send on the second task", pid: pid)
        // A history read meanwhile, even with another model selected, never resumes the thread
        // under the Goal's turn.
        let resumes = stateDirectory.appendingPathComponent("\(fixtureName).resumes")
        let threadResumes = { ((try? self.jsonLines(resumes)) ?? []).filter { $0["threadId"] as? String == threadID } }
        try assert(try runCLI(["conversation", "model", taskID, "set", "gpt-6-sol"])["ok"] as? Bool == true, "Sol is selected.")
        let resumedBefore = threadResumes().count
        try assert(try historyTexts(taskID: taskID).contains("Hello from the window."), "History holds the window's message.")
        try assert(threadResumes().count == resumedBefore, "A history read never resumes a thread under its running Goal turn.")
        try assert((try runtimeState()["interruptibleThreadIDs"] as? [String] ?? []).contains(threadID), "The Goal turn keeps running.")
        try attach("shared-codex-server-2-window-goal-working-after-cli-send")

        // The window pauses the Goal, which ends its turn; the CLI reads it, and a rejected CLI set
        // leaves the server running.
        try click(try waitFor("goal-pause-resume-button"))
        try waitUntil(timeout: .seconds(10), "The window's pause should reach the CLI's Goal read.") {
            (try? cliGoal([taskID, "get"]))?["status"] as? String == "paused"
        }
        try waitUntil(timeout: .seconds(10), "Pausing the Goal ends the turn the window followed.") {
            ((try? runtimeState())?["activeThreadIDs"] as? [String])?.contains(threadID) == false
        }
        try waitUntil(timeout: .seconds(10), "The window shows the followed turn ending.") { !goalWorking() }
        try waitUntil(timeout: .seconds(10), "The window shows the paused Goal: \(goalTitle())") { goalTitle().contains("Paused goal") }
        let blank = try runCLI(["conversation", "goal", taskID, "set", "--text", "   "], expectedStatus: 2)
        try assertCLIError(blank, code: "invalid_argument")
        try assertOneLiveServer("After a window pause and a rejected CLI Goal set", pid: pid)
        try attach("shared-codex-server-3-window-paused-goal")

        // CLI history, usage refreshes (one the server never answers) and a CLI call with
        // CODEX_HOME spelled differently use the same server.
        try assert(try historyTexts(taskID: taskID).contains("Hello from the window."), "History holds the window's message.")
        try assert(threadResumes().count == resumedBefore, "History is read from Playhouse's store, so it never resumes the thread, even once the turn ends.")
        // The Goal's work turn, which no send streamed, is recorded once from its streamed items
        // and shows in the window, without reading Codex's thread.
        try waitUntil(timeout: .seconds(15), "The final answer is merged when the Goal turn ends.") {
            (try? self.historyTexts(taskID: taskID))?.contains(goalReply) == true
        }
        try assertGoalMessages([firstProgress, secondProgress, goalReply], turnID: goalTurnID)
        try waitUntil(timeout: .seconds(15), "The window shows the recorded Goal turn.") { try self.transcriptMessage(goalReply) != nil }
        for text in [firstProgress, secondProgress, goalReply] {
            try assert(try transcriptMessages(text).count == 1, "The completed Goal shows one row for \(text)")
        }
        try assert(try openCodeExpandActivity(), "The finalized Goal shows its command activity.")
        let activityID = "codex-activity-title-\(goalTurnID)-check"
        let activity = try waitFor(activityID, timeout: .seconds(10))
        try assert(try queryAll(activityID).count == 1, "The command activity shows once.")
        try assert(accessibleLabelOrValue(of: activity).contains("echo goal-check"), "The activity is the Goal's command: \(accessibleLabelOrValue(of: activity))")
        let requested = ((try? String(contentsOfFile: try unwrap(codexFixtureExecutable) + ".methods", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        try assert(requested.contains("thread/goal/set"), "The method log saw this case's Goal requests.")
        for method in ["thread/read", "thread/turns/list", "thread/items/list"] {
            try assert(!requested.contains(method), "Recording the Goal turn never reads Codex's thread (\(method)).")
        }
        try attach("shared-codex-server-4-recorded-goal-turn")
        try assert(try codexUsage()?["account"] as? String == "codex-fixture@example.com", "The usage refresh reads the Codex account.")
        let hang = stateDirectory.appendingPathComponent("\(fixtureName).account-read-hang").path
        touch(hang)
        let readStarted = Date()
        let timedOut = try codexUsage(["PLAYHOUSE_E2E_CODEX_ACCOUNT_READ_TIMEOUT_SECONDS": "2"])
        try assert(Date().timeIntervalSince(readStarted) < 15, "An unanswered usage read gives up after its timeout.")
        try assert(!FileManager.default.fileExists(atPath: hang), "The refresh asked the shared server for the account.")
        try assert(timedOut?["account"] as? String == "codex-fixture@example.com", "A timed-out read keeps the last known account.")
        try assertOneLiveServer("After an unanswered usage read", pid: pid)
        try assert(try codexUsage()?["account"] as? String == "codex-fixture@example.com", "The next refresh reads the account again.")
        try assert(try cliGoal([taskID, "get"], environment: ["CODEX_HOME": codexHome + "/."])?["status"] as? String == "paused",
                   "A respelled CODEX_HOME reads the same Goal.")
        try assertOneLiveServer("After CLI history, usage refreshes and a respelled CODEX_HOME", pid: pid)

        // The window clears the Goal; the CLI reads that it is gone.
        try click(try waitFor("goal-clear-button"))
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The window's clear should reach the CLI's Goal read.") {
            (try? self.runCLI(["conversation", "goal", taskID, "get"])).map { $0["ok"] as? Bool == true && !($0["result"] is [String: Any]) } == true
        }
        try assertOneLiveServer("After a window Goal clear", pid: pid)

        // A Goal the CLI sets on the shared server reaches the open window without reopening the task.
        let cliObjective = "Set from the command line."
        try assert(try cliGoal([taskID, "set", "--text", cliObjective])?["objective"] as? String == cliObjective, "The CLI sets a Goal.")
        _ = try waitFor("active-goal-progress-row", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The open window shows the Goal the CLI set: \(goalTitle())") { goalTitle().contains(cliObjective) }
        try assertOneLiveServer("After a CLI Goal set", pid: pid)
        try attach("shared-codex-server-4-cli-goal-in-window")
        try waitUntil(timeout: .seconds(15), "The second Goal turn's commentary appears before Stop.") {
            try transcriptMessages(firstProgress).count == 2
        }
        let stopMessage = try unwrap(try historyMessages().last { $0["text"] as? String == firstProgress })
        let stopTurnID = try unwrap(stopMessage["turnID"] as? String)
        try assertGoalMessages([firstProgress], turnID: stopTurnID, checkGlobalCounts: false)
        try click(try waitFor("pause-response-button"))
        let stoppedReply = "Goal work: \(cliObjective)"
        try waitUntil(timeout: .seconds(15), "Stop preserves the last item without a terminal event.") { try self.transcriptMessage(stoppedReply) != nil }
        try assertGoalMessages([firstProgress, stoppedReply], turnID: stopTurnID, checkGlobalCounts: false)
        try assert(try transcriptMessages(firstProgress).count == 2, "Each Goal turn's commentary shows once.")
        try assert(try transcriptMessages(stoppedReply).count == 1, "The stopped reply shows once.")
        try attach("shared-codex-server-stopped-goal")
        try assert(try cliGoal([taskID, "clear"]) == nil, "The CLI clears the Goal.")
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(10))

        try click(try waitFor("back-to-board-button"))
        let account = try waitFor("agents-info-codex-account", timeout: .seconds(15))
        try assert(accessibleLabelOrValue(of: account).contains("codex-fixture@example.com") || account.label.contains("codex-fixture@example.com"),
                   "Agents info shows the Codex account read through the shared app-server: \(account.label)")
        try assertOneLiveServer("With the window and the CLI both done", pid: pid)
        try attach("shared-codex-server-5-board-agents-info")
    }
}

extension LinuxUIFixture {
    static let cases19: [String: LinuxUICase] = [
        "test_plan_mode_renders_markdown_in_conversation": { try $0.test_plan_mode_renders_markdown_in_conversation() },
        "test_assistant_reply_copy_message_copies_full_markdown": { try $0.test_assistant_reply_copy_message_copies_full_markdown() },
        "test_start_implementing_explains_missing_repository": { try $0.test_start_implementing_explains_missing_repository() },
        "test_thread_goal_lifecycle_persists_through_cli_xpc": { try $0.test_thread_goal_lifecycle_persists_through_cli_xpc() },
        "test_codex_window_and_cli_share_one_app_server": { try $0.test_codex_window_and_cli_share_one_app_server() },
        "test_start_implementing_sends_composer_draft": { try $0.test_start_implementing_sends_composer_draft() },
    ]
}
