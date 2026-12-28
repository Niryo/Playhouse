import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases17.swift.
extension LinuxUIFixture {
    // case-contract: test_conversation_artifact_previews | Agent declarations create ordered tabs scoped to one conversation. A declared deliverable shows Generating during its turn. Published PDF, self-contained HTML, and MP4 previews preserve their tabs, and a replacement refreshes the existing tab. Missing, invalid, linked, or cross-conversation publications fail without replacing a valid preview. The pane opens below a full-width conversation header, with tabs and a close button in its first row. Closing a tab keeps its artifact, and showing the sidebar again brings closed tabs back. Opening or resizing it preserves the header width. The sidebar controls name their actions, and the pane closes and reopens at the right edge, sliding in both directions on macOS. Published artifacts remain available after reopening or restarting.
    func test_conversation_artifact_previews() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-artifacts-serial-success-wait")
        let release = URL(fileURLWithPath: executable.path + ".resolve-continue")
        defer { try? Data().write(to: release) }
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Artifact previews"
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        try openTask(named: title)
        try sendTranscriptPrompt("Create my artifact previews.")
        try waitUntil(timeout: .seconds(20), "The representative agent is still generating its deliverables.") {
            FileManager.default.fileExists(atPath: executable.path + ".resolve-ready")
        }

        let task = try taskID(named: title)
        func declare(_ format: String, _ name: String) throws -> (id: String, path: URL) {
            let value = try cli(["conversation", "artifact", "begin", task, "--title", name, "--format", format])
            return (
                try unwrap(value["id"] as? String),
                URL(fileURLWithPath: try unwrap(value["stagingPath"] as? String))
            )
        }
        func publish(_ id: String) throws {
            _ = try cli(["conversation", "artifact", "publish", task, id])
        }
        let header = try waitFor("conversation-header")
        let html = try declare("html", "Overview")
        _ = try waitFor("artifact-status-message", containing: "Generating")
        let tabStrip = try waitFor("artifact-tab-strip")
        try assert(tabStrip.height <= 36, "Tabs leave the vertical space for the preview.")
        let initialPane = try waitFor("artifact-pane")
        let composer = try waitFor("message-composer")
        try assert(initialPane.left + 2 >= composer.left + composer.width, "The artifact pane belongs to the right of the composer.")
        let openHeader = try waitFor("conversation-header")
        try assert(initialPane.top + 2 >= openHeader.top + openHeader.height, "The pane begins below the header.")
        try assert(abs(initialPane.left + initialPane.width - openHeader.left - openHeader.width) <= 2,
                   "The full-width header extends over the pane.")
        try assert(abs(openHeader.width - header.width) <= 2, "Opening the pane preserves header width.")
        try assert(abs(tabStrip.top - initialPane.top) <= 4, "The tabs are the first row in the pane.")
        func assertPreviewColor(_ r: Double, _ g: Double, _ b: Double) throws {
            try waitUntil(timeout: .seconds(15), "The pane should draw the fixture’s content.") {
                let pane = try waitFor("artifact-pane")
                return try pixelCount(of: pane, where:
                    "abs(r - \(r)) < 0.08 and abs(g - \(g)) < 0.08 and abs(b - \(b)) < 0.08").matched > 1500
            }
        }
        try attach("Artifact generating")
        try Data("<body style=\"background:#9b350e\"><h1>Artifact overview</h1>".utf8).write(to: html.path)
        try publish(html.id)
        try assertPreviewColor(0.61, 0.21, 0.05)
        let pdf = try declare("pdf", "Report")
        let video = try declare("mp4", "Demo")
        for (artifact, format) in [(pdf, "pdf"), (video, "mp4")] {
            let asset = fixture.root.appendingPathComponent("artifact-preview.\(format)")
            try Data(contentsOf: asset).write(to: artifact.path)
            try publish(artifact.id)
        }
        let tabs = try [html.id, pdf.id, video.id].map { try waitFor("artifact-tab-\($0.uppercased())") }
        try assert(tabs[0].left < tabs[1].left && tabs[1].left < tabs[2].left, "Tabs follow declaration order.")
        try assertPreviewColor(0.61, 0.21, 0.05)
        try Data("<body style=\"background:#701c86\"><h1>Updated artifact overview</h1>".utf8).write(to: html.path, options: .atomic)
        try publish(html.id)
        try assertPreviewColor(0.44, 0.11, 0.53)
        let items = try cliList(["conversation", "artifact", "list", task])
        let latestPath = try unwrap(items.first?["previewPath"] as? String)
        try Data("invalid preview".utf8).write(to: html.path, options: .atomic)
        let rejected = try cliEnvelope(["conversation", "artifact", "publish", task, html.id], status: nil)
        try assert(rejected["ok"] as? Bool == false, "Invalid HTML should preserve the previous preview.")
        let persisted = try cliList(["conversation", "artifact", "list", task])
        try assert(persisted.first?["previewPath"] as? String == latestPath, "The updated preview stays published.")
        try assertPreviewColor(0.44, 0.11, 0.53)
        try attach("Artifact HTML preview and tabs")

        let handle = try waitFor("artifact-resize")
        let pane = try waitFor("artifact-pane")
        try drag(from: (handle.left + handle.width / 2, handle.top + handle.height / 2),
                 to: (handle.left + 70, handle.top + handle.height / 2))
        try waitUntil(timeout: .seconds(5), "Dragging right narrows the artifact pane.") {
            try waitFor("artifact-pane").width < pane.width - 20
        }
        try assert(abs(try waitFor("conversation-header").width - header.width) <= 2,
                   "Resizing the artifact pane preserves header width.")
        try click(waitFor("artifact-tab-\(pdf.id.uppercased())"))
        try assertPreviewColor(0.19, 0.35, 0.46)
        try attach("Artifact PDF preview")
        try click(waitFor("artifact-tab-\(video.id.uppercased())"))
        try assertPreviewColor(0.56, 0.85, 0.77)
        try attach("Artifact video preview")
        try click(waitFor("artifact-tab-\(html.id.uppercased())"))
        try assertPreviewColor(0.44, 0.11, 0.53)
        let hideSidebar = try waitFor("hide-artifacts")
        try assert(hideSidebar.label == "Hide artifacts sidebar", "The hide control describes its action.")
        try click(hideSidebar)
        try waitForAbsence("artifact-pane")
        let showSidebar = try waitFor("show-artifacts")
        try assert(showSidebar.label == "Show artifacts sidebar", "The show control describes its action.")
        try assert(abs(try waitFor("conversation-header").width - header.width) <= 2,
                   "Closing the artifact pane preserves header width.")
        try attach("Artifacts sidebar closed")
        let unfinished = try declare("pdf", "Unfinished")
        try assertStaysFalse(for: .seconds(1), "New declarations preserve manual dismissal.") {
            try query("artifact-pane") != nil
        }
        try click(waitFor("show-artifacts"))
        try waitForAbsence("show-artifacts")
        let reopenedPane = try waitFor("artifact-pane")
        let reopenedHeader = try waitFor("conversation-header")
        try assert(abs(reopenedPane.left + reopenedPane.width - reopenedHeader.left - reopenedHeader.width) <= 2,
                   "The reopened pane sits against the right edge.")
        try assert(abs(reopenedHeader.width - header.width) <= 2, "Reopening preserves header width.")
        try assertPreviewColor(0.44, 0.11, 0.53)
        try attach("Artifacts sidebar reopened")
        try click(waitFor("artifact-tab-\(unfinished.id.uppercased())"))
        _ = try waitFor("artifact-status-message", containing: "Generating")

        try Data().write(to: release)
        _ = try waitFor("artifact-status-message", containing: "Preview unavailable")
        try click(waitFor("back-to-board-button"))
        try openTask(named: title)
        try click(waitFor("artifact-tab-\(html.id.uppercased())"))
        try assertPreviewColor(0.44, 0.11, 0.53)
    }

    // case-contract: test_claude_running_turn_shows_tool_calls_after_their_messages | A Claude Code fixture turn that writes commentary, runs a shell call, writes more commentary and then runs further calls streams every update of each call with the message it follows, the same message Playhouse's transcript records, and CLI/XPC history read while the turn is still the latest returns each call with that message. Working for starts expanded and a Thinking spinner appears while a tool is running. The spinner disappears once the tools finish, before the answer, and stays gone when the turn settles. While the turn runs, the first call stays on its own line below its message. The next call also starts on its own line below the second message. A second call after that same message replaces both rows with a collapsed 2 tool calls disclosure. Expanding it reveals the original rows in order, with the second still running after the delay for showing a standalone process, and collapsing hides both again. Once the turn finishes, Worked for folds closed; opening it shows a collapsed 3 tool calls group, which reveals all three calls when expanded. A fresh CLI/XPC read retains the individual calls in order with the same message anchors.
    func test_claude_running_turn_shows_tool_calls_after_their_messages() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-timeline-tools")
        // The fixture holds its turn after the call that followed its second message.
        let ready = URL(fileURLWithPath: executable.path + ".timeline-tools-ready")
        let release = URL(fileURLWithPath: executable.path + ".timeline-tools-release")
        try Data("hold\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".timeline-tools-pause"))
        defer { try? Data("release\n".utf8).write(to: release) }
        let groupReady = URL(fileURLWithPath: executable.path + ".timeline-tools-group-ready")
        let groupRelease = URL(fileURLWithPath: executable.path + ".timeline-tools-group-release")
        try Data("hold\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".timeline-tools-group-pause"))
        defer { try? Data("release\n".utf8).write(to: groupRelease) }
        let toolsFinished = URL(fileURLWithPath: executable.path + ".timeline-tools-finished-ready")
        let answerRelease = URL(fileURLWithPath: executable.path + ".timeline-tools-finished-release")
        try Data("hold\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".timeline-tools-finished-pause"))
        defer { try? Data("release\n".utf8).write(to: answerRelease) }
        let callIDs = ["toolu_timeline_status", "toolu_timeline_list", "toolu_timeline_fail", "toolu_timeline_mcp"]
        let introText = "I'll check the repository status first."
        let middleText = "The status is clean. Next I'll list the files and run the check."
        try launchApp(defaultParent: fixture.parent.path)
        let task = try cli(["task", "create", "--title", "Running turn tool calls", "--prompt", "Fixture task description.",
                            "--root", fixture.primary.path, "--provider", "claude"])
        let id = try unwrap(task["id"] as? String, "task ID")
        try cli(["task", "draft", id, "--text", ""])
        try click(waitFor("task-card-\(id)"))
        try sendTranscriptPrompt("Please show-tool-calls-inline.")
        try waitUntil(timeout: .seconds(30), "The fixture should hold its turn after listing the files.") {
            FileManager.default.fileExists(atPath: ready.path)
        }

        // Each call joined its message's rows while it ran and settles there.
        let statusRowID = "conversation-tool-call-\(callIDs[0])"
        let listRowID = "conversation-tool-call-\(callIDs[1])"
        let secondRowID = "conversation-tool-call-\(callIDs[2])"
        let statusRow = try waitFor(statusRowID, timeout: .seconds(15)) { $0.label.contains("Completed") }
        let listRow = try waitFor(listRowID, timeout: .seconds(15)) { $0.label.contains("Completed") }
        let intro = try unwrap(try transcriptBubbles(containing: introText).first, "the first progress message")
        let middle = try unwrap(try transcriptBubbles(containing: middleText).first, "the second progress message")
        try assert(intro.top < statusRow.top, "The first call should render below the message written before it.")
        try assert(statusRow.top < middle.top, "The first call should render above the next message.")
        try assert(middle.top < listRow.top, "A call made after a progress message should render below it, not above it in Working for.")
        let disclosure = try waitFor("codex-activity-disclosure")
        try assert((disclosure.value ?? "").hasPrefix("Expanded"), "Working for starts expanded for tool calls.")
        for call in callIDs.prefix(2) {
            // This failed once in a -j 3 batch and never alone, so a failure keeps its evidence: the
            // window, the listed row and whether it is still there a second later.
            if let listed = try query("codex-activity-row-\(call)") {
                try attach("call-also-listed-in-working-for")
                Thread.sleep(forTimeInterval: 1)
                let later = try query("codex-activity-row-\(call)")
                let inline = try query("conversation-tool-call-\(call)")
                try assert(false, "A call shown after its message should not also be listed in Working for: \(call) "
                    + "(listed \(listed.bounds) '\(listed.label)'; a second later listed \(later.map { "\($0.bounds)" } ?? "nil"), "
                    + "inline \(inline.map { "\($0.bounds) '\($0.label)'" } ?? "nil"); message row \(listRow.bounds), disclosure \(disclosure.bounds))")
            }
        }
        try attach("running-turn-calls-after-their-messages")
        try attach("running-turn-listed-call", elementID: listRow.id)

        let groupID = "conversation-tool-group-\(callIDs[1])"
        try assert(try query(groupID) == nil, "A single call keeps its own row.")
        try Data("release\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(10), "The fixture issued two consecutive calls.") {
            FileManager.default.fileExists(atPath: groupReady.path)
        }
        let group = try waitFor(groupID)
        try assert(group.label == "2 tool calls" && group.value == "collapsed", "The two calls share one collapsed row.")
        try waitForAbsence(listRowID)
        try waitForAbsence(secondRowID)
        _ = try waitFor(statusRowID)
        _ = try revealInConversation(groupID)
        try attach("consecutive-tool-calls-collapsed", elementID: groupID)
        try openToolCallGroup(groupID)
        let expandedList = try waitFor(listRowID)
        let promotionDeadline = Date().addingTimeInterval(1.2)
        try waitUntil(timeout: .seconds(3), "The active row delay should elapse.") { Date() >= promotionDeadline }
        let running = try waitFor(secondRowID)
        _ = try waitFor("codex-activity-thinking", timeout: .seconds(10))
        try assert(expandedList.top < running.top && running.label.contains("In progress"), "Expanded calls retain order and status.")
        try assert(try query("codex-activity-row-\(callIDs[2])") == nil, "The running call stays in the group.")
        try attach("consecutive-tool-calls-expanded")
        _ = try revealInConversation(groupID)
        try click(waitFor(groupID))
        try waitForAbsence(listRowID)
        try waitForAbsence(secondRowID)
        try Data("release\n".utf8).write(to: groupRelease)
        try waitUntil(timeout: .seconds(10), "The fixture should hold before the answer.") {
            FileManager.default.fileExists(atPath: toolsFinished.path)
        }
        try waitForAbsence("codex-activity-thinking")
        _ = try waitFor("codex-activity-disclosure") { $0.label.hasPrefix("Working for") || $0.name.hasPrefix("Working for") }
        try Data("release\n".utf8).write(to: answerRelease)
        try waitUntil(timeout: .seconds(40), "The fixture turn should finish with an answer.") {
            let messages = try cli(["conversation", "history", id])["messages"] as? [[String: Any]] ?? []
            let idle = try noTurnIsRunning()
            return idle && messages.contains { $0["phase"] as? String == "final_answer" }
        }
        // The finished turn folds its progress, and the calls with it, into Worked for.
        for call in callIDs {
            try waitForAbsence("conversation-tool-call-\(call)")
        }
        try waitForAbsence(groupID)
        try waitForAbsence("codex-activity-thinking")
        let workedFor = try waitFor("codex-activity-disclosure", timeout: .seconds(15)) { $0.label.hasPrefix("Worked for") || $0.name.hasPrefix("Worked for") }
        try assert((workedFor.value ?? "").hasPrefix("Collapsed"), "The final answer folds Working for into a collapsed Worked for: \(workedFor.value ?? "")")
        try assert(try query("codex-activity-details") == nil, "The folded Worked for hides its calls.")
        // Playhouse's outcome nudge can follow the answer, leaving the header above the viewport.
        try assert(try revealInConversation("codex-activity-disclosure"), "The finished turn's Worked for should scroll into view.")
        try toggleDisclosure("codex-activity-disclosure", to: "Expanded")
        _ = try waitFor("codex-activity-details", timeout: .seconds(5))
        let workedGroupID = "codex-activity-tool-group-\(callIDs[1])"
        let workedGroup = try waitFor(workedGroupID)
        try assert(workedGroup.label == "3 tool calls" && workedGroup.value == "collapsed", "Worked for groups the three consecutive calls.")
        try openToolCallGroup(workedGroupID)
        for call in callIDs {
            _ = try waitFor("codex-activity-row-\(call)", timeout: .seconds(5))
        }
        try attach("finished-turn-folds-calls-into-worked-for")
    }

    // case-contract: test_codex_agent_image_published_during_active_turn | While a Codex turn is active, CLI/XPC image publication avoids requesting provider history; the assistant image is tied to that turn, is recorded in Playhouse's store when published, so it follows the turn's prompt and precedes the answer that arrives later and the next turn in ordered history, as for Claude, and remains visible after reopening the conversation.
    func test_codex_agent_image_published_during_active_turn() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-image-serial-success-wait")
        let ready = URL(fileURLWithPath: executable.path + ".resolve-ready")
        let release = URL(fileURLWithPath: executable.path + ".resolve-continue")
        let observeHistory = URL(fileURLWithPath: executable.path + ".observe-history-while-active")
        let historyRead = URL(fileURLWithPath: executable.path + ".history-read-while-active")
        for marker in [ready, release, observeHistory, historyRead] { try? FileManager.default.removeItem(at: marker) }
        defer { try? Data("Release Codex's turn.\n".utf8).write(to: release) }
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex active image", roots: [fixture.primary.path])
        try openTask(named: "Codex active image")
        try sendTranscriptPrompt("Please publish-image-during-active-turn.")
        try waitUntil(timeout: .seconds(15), "Codex should hold the active turn before its native response.") {
            FileManager.default.fileExists(atPath: ready.path)
        }

        let image = dataDirectory.appendingPathComponent("active-codex-agent-image.png")
        try Self.onePixelPNG.write(to: image)
        try Data().write(to: observeHistory)
        let taskID = try taskID(named: "Codex active image")
        let published = try cli(["conversation", "present-image", taskID, "--image", image.path, "--caption", "Generated while Codex was responding"])
        let imageID = try unwrap(published["id"] as? String, "published image ID")
        let publishedTurnID = try unwrap(published["turnID"] as? String, "published image turn ID")
        try assert(!publishedTurnID.isEmpty, "The published image should carry the active Codex turn ID.")
        try assert(!FileManager.default.fileExists(atPath: historyRead.path), "Publishing during a Codex turn must not request its busy provider history.")
        try FileManager.default.removeItem(at: observeHistory)
        try Data("Release Codex's turn.\n".utf8).write(to: release)
        _ = try waitFor("chat-image-\(imageID)-0", timeout: .seconds(20))

        let followupText = "Start a later turn after the generated image."
        try sendTranscriptPrompt(followupText)
        var visibleFollowup: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The later user turn should be visible in the transcript.") {
            visibleFollowup = try queryAll("user-message-*", containing: followupText).first
            return visibleFollowup != nil
        }
        let visibleImage = try waitFor("chat-image-\(imageID)-0")
        try assert(visibleImage.top < (try unwrap(visibleFollowup)).top, "The rendered generated image should appear before the later user turn.")

        let messages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
        let imageIndex = try unwrap(messages.firstIndex { $0["id"] as? String == imageID }, "image message")
        let answerIndex = try unwrap(messages.firstIndex { $0["text"] as? String == "Answers received: Blue / fixture-secret." }, "answer")
        let followupIndex = try unwrap(messages.firstIndex { $0["role"] as? String == "user" && $0["text"] as? String == followupText }, "follow-up")
        let promptIndex = try unwrap(messages.firstIndex {
            $0["role"] as? String == "user" && $0["text"] as? String == "Please publish-image-during-active-turn."
        }, "prompt")
        try assert(imageIndex > promptIndex, "The image should follow the prompt of the turn it was published in.")
        try assert(imageIndex < answerIndex, "Playhouse records the image when it is published, before the answer that arrives later.")
        try assert(publishedTurnID == messages[answerIndex]["turnID"] as? String, "The published image should share the active Codex response's turn ID.")
        try assert(messages[imageIndex]["turnID"] as? String == publishedTurnID, "History should preserve the published image's turn ID.")
        try assert(imageIndex < followupIndex, "The image should remain before the next Codex turn.")
        try attach("codex-active-turn-image")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Codex active image")
        try assert(try revealWholeTranscript(), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        try assert(try scrollTranscriptUntilExists("chat-image-\(imageID)-0") != nil, "Reopening the Codex conversation should render the exact published image.")
    }

    // case-contract: test_claude_turn_progress_reaches_other_windows_mid_turn | While a Claude Code fixture turn started by another caller is still running, its commentary and tool activity raise the task's conversation revision in the daemon's runtime snapshot, a held turn with no visible output yet leaves that revision unchanged, and mid-turn history, read from Playhouse's own Claude transcript, already returns the prompt, the commentary, and the in-progress tool activity before any final answer. A conversation reopened after its send, and so no longer reading that turn's stream, shows the commentary and the running tool row while the turn is still held, then the final answer once it settles; the revision rises again when the turn ends. Reopening it while the turn holds reads the newest page once: that read, with the task, already holds the running turn's prompt, so following the turn reads no second page.
    func test_claude_turn_progress_reaches_other_windows_mid_turn() throws {
        try assertTurnProgressReachesReopenedConversation(
            provider: "claude", fixtureSource: "claude-fixture-ui",
            executableName: "claude-fixture-follow-active-turn", activityID: "toolu_follow_active_step"
        )
    }

    // case-contract: test_codex_turn_progress_reaches_other_windows_mid_turn | While a Codex app-server fixture turn started by another caller is still running, its commentary and tool activity raise the task's conversation revision in the daemon's runtime snapshot, a held turn with no visible output yet leaves that revision unchanged, and mid-turn history, read from Playhouse's own transcript store while the turn holds, already returns the prompt, the commentary, and the in-progress tool activity before any final answer. A conversation reopened after its send, and so no longer reading that turn's stream, shows the commentary and the running tool row while the turn is still held, then the final answer once it settles; the revision rises again when the turn ends. With a non-default model selected, those mid-turn history reads never send thread/resume, since history comes from Playhouse's store. Reopening it while the turn holds reads the newest page once: that read, with the task, already holds the running turn's prompt, so following the turn reads no second page.
    func test_codex_turn_progress_reaches_other_windows_mid_turn() throws {
        try assertTurnProgressReachesReopenedConversation(
            provider: "codex", fixtureSource: "codex-fixture-ui",
            executableName: "codex-fixture-follow-active-turn", activityID: "item_follow_active_command", modelID: "gpt-6-sol"
        )
    }

    // case-contract: test_conversation_follows_latest_streamed_messages | While a Claude Code fixture reply streams in held stages below its question, mid-turn CLI/XPC history holds every streamed line before the newest, which Claude may still extend as its answer, once each and in order after the question, with no final line until the reply is released, and the settled turn ends with its final line after every streamed line. In the visible transcript, a reader at the bottom follows the reply: once it outgrows the viewport, the newest streamed line stays in view and the question scrolls away. Scrolling up stops following, so the next stage leaves the reader's position unchanged and its lines out of view; scrolling back to the bottom resumes following, so the next stage's newest line is in view while the turn is still running; reopening the conversation while that turn is still running opens it at that newest line instead of at the question and keeps following, so the next stage's newest line is in view while the turn is still running and the settled turn leaves its final line in view. A short follow-up with a tool call then becomes the newest turn, and the newest history page ends with its question, tool call, and answer after the streamed turn. Scrolled as far down as it goes, the transcript has no blank overscroll: while the held reply outgrows the viewport it ends at its newest line, and the settled reply, whose streamed lines fold into Worked for, and the short follow-up, both once it settles and after the settled conversation is reopened, keep the newest question pinned near the top. Following is shared transcript presentation, so one representative provider covers it.
    func test_conversation_follows_latest_streamed_messages() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-stream-follow")
        func ready(_ stage: Int) -> String { executable.path + ".stream-follow-ready-\(stage)" }
        func release(_ stage: Int) throws {
            try Data("Continue.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".stream-follow-release-\(stage)"))
        }
        defer {
            for stage in 1...5 where fileExists(ready(stage)) { try? release(stage) }
        }
        let title = "Streamed follow turn"
        let prompt = "Please stream-follow-latest."
        let scrollView = "conversation-scroll-view"
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude"])
        let taskID = try taskID(named: title)
        // The opening history load re-pins the newest turn when it lands; `openTask` waits for it
        // before the message is sent.
        try openTask(named: title)
        try sendTranscriptPrompt(prompt)
        // Every streamed line on screen, by its number, in one read of the tree.
        func lines() throws -> [Int: AccessibleElement] {
            var found: [Int: AccessibleElement] = [:]
            for element in try queryAll("assistant-message-*", containing: "Streamed follow line ") {
                for piece in element.label.components(separatedBy: "Streamed follow line ").dropFirst() {
                    if let number = Int(piece.prefix(2)), found[number] == nil || element.height < found[number]!.height { found[number] = element }
                }
            }
            return found
        }
        func line(_ number: Int) throws -> AccessibleElement? {
            try queryAll("assistant-message-*", containing: String(format: "Streamed follow line %02d:", number)).min { $0.height < $1.height }
        }
        func isInView(_ element: AccessibleElement?) throws -> Bool {
            guard let element, let viewport = try query(scrollView) else { return false }
            return element.top >= viewport.top - 2 && element.bottom <= viewport.bottom + 2
        }
        func isOutOfView(_ element: AccessibleElement?) throws -> Bool {
            guard let element, let viewport = try query(scrollView) else { return true }
            return element.bottom <= viewport.top || element.top >= viewport.bottom
        }
        func waitForStage(_ stage: Int) throws {
            try waitUntil(timeout: .seconds(20), "The fixture should hold streamed stage \(stage).") { fileExists(ready(stage)) }
        }
        var questionID = ""
        try waitUntil(timeout: .seconds(10), "History should hold the sent question.") {
            let messages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
            guard let id = messages.last(where: { $0["role"] as? String == "user" && $0["text"] as? String == prompt })?["id"] as? String else { return false }
            questionID = "user-message-" + id
            return true
        }

        // At the bottom when the reply starts, the transcript follows it past its question.
        // Claude's newest text is shown once something follows it, so each held stage shows
        // every line but its last.
        try waitForStage(1)
        try waitUntil(timeout: .seconds(20), "The first stage's lines should stream into the transcript.") { try line(19) != nil }
        try waitUntil(timeout: .seconds(5), "Following the bottom should keep the newest streamed line in view.") { try isInView(line(19)) }
        try assert(try isOutOfView(query(questionID)), "A reply taller than the viewport should carry the question out of view while following.")
        try attach("following-the-newest-streamed-line")

        try release(1)
        try waitForStage(2)
        try waitUntil(timeout: .seconds(20), "The second stage's lines should stream in.") { try line(27) != nil }
        try waitUntil(timeout: .seconds(5), "Following should continue as later lines arrive.") { try isInView(line(27)) }

        // Scrolling up stops following: the next stage leaves the reader where they were.
        for _ in 0..<10 {
            guard try !isOutOfView(line(27)) else { break }
            try scroll(over: try waitFor(scrollView), clicks: -4)
        }
        try assert(try isOutOfView(line(27)), "Scrolling up should move the newest line out of view.")
        // The lowest line still in view marks the reader's position; record it once the wheel settles.
        func readingLine() throws -> (Int, AccessibleElement)? {
            try lines().filter { $0.key <= 26 }.sorted { $0.key > $1.key }.first { try isInView($0.value) }.map { ($0.key, $0.value) }
        }
        var reading = try readingLine()
        _ = try? waitUntil(timeout: .seconds(3)) {
            let current = try readingLine()
            defer { reading = current }
            return current?.0 == reading?.0 && current?.1.top == reading?.1.top
        }
        let (readingNumber, readingFrame) = try unwrap(reading, "Scrolling up should leave earlier lines in view to read.")
        try release(2)
        try waitForStage(3)
        // The transcript can virtualize the new row while the reader is scrolled up.
        try waitUntil(timeout: .seconds(20), "The third stage should reach history while the reader stays above it.") {
            let history = try cli(["conversation", "history", taskID])
            let messages = history["messages"] as? [[String: Any]] ?? []
            return messages.contains { ($0["text"] as? String)?.hasPrefix("Streamed follow line 35:") == true }
        }
        // Give a wrongly resumed follow time to move the viewport before judging it.
        _ = try? waitUntil(timeout: .seconds(2)) { try !isOutOfView(line(35)) }
        try assert(try isOutOfView(line(35)), "After scrolling up, new lines should arrive below without pulling the reader down.")
        let readingAfter = try unwrap(try line(readingNumber), "the line being read")
        try assert(abs(readingAfter.top - readingFrame.top) <= 4,
                   "The line being read should stay where it was while new lines arrive below; before=\(readingFrame.bounds), after=\(readingAfter.bounds).")
        try attach("scrolled-up-while-the-reply-keeps-streaming")

        // Scrolling back to the bottom resumes following.
        for _ in 0..<30 {
            guard try !isInView(line(35)) else { break }
            try scroll(over: try waitFor(scrollView), clicks: 6)
        }
        for _ in 0..<3 { try scroll(over: try waitFor(scrollView), clicks: 6) }
        try assert(try isInView(line(35)), "Scrolling down should reach the newest line.")
        try release(3)
        try waitForStage(4)
        try waitUntil(timeout: .seconds(20), "The fourth stage's lines should stream in.") { try line(43) != nil }
        try waitUntil(timeout: .seconds(5), "Back at the bottom, following should resume and keep the newest line in view while the turn runs.") { try isInView(line(43)) }
        try attach("following-resumed-at-the-bottom")
        // The held reply is far taller than the viewport, so its bottom is its newest line.
        let line43ID = try unwrap(try line(43)?.id, "line 43's row")
        try assertTranscriptEndsWithoutOverscroll(questionID: questionID, lastRowID: line43ID, turnFitsViewport: false)
        // A conversation reopened while its turn is still running opens at the newest line, not at
        // the turn's question, and follows the reply from there.
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: title)
        try waitUntil(timeout: .seconds(15), "A conversation reopened mid-turn should open at its newest line.") { try isInView(line(43)) }
        try assert(try isOutOfView(query(questionID)), "A conversation reopened mid-turn should open at the end of the reply, past its question.")
        try attach("reopened-running-conversation-opens-at-its-newest-line")
        // Nothing scrolls from here on: only following keeps the next stage's lines in view.
        try release(4)
        try waitForStage(5)
        try waitUntil(timeout: .seconds(10), "The fifth stage's lines should stream into the reopened conversation.") { try line(51) != nil }
        try waitUntil(timeout: .seconds(5), "A conversation reopened mid-turn should keep following the reply while it runs.") { try isInView(line(51)) }
        try assert(try isOutOfView(line(35)), "Following the reopened reply should carry its earlier lines out of view.")
        try attach("reopened-running-conversation-keeps-following")
        try release(5)
        let finalLine = { try self.queryAll("assistant-message-*", containing: "Streamed follow reply finished.").min { $0.height < $1.height } }
        try waitUntil(timeout: .seconds(30), "The final line should arrive once the reply is released.") { try finalLine() != nil }
        try waitUntil(timeout: .seconds(10), "The settled turn should leave its final line in view.") { try isInView(finalLine()) }
        // Settling folds the streamed lines into Worked for, so the settled turn fits the viewport
        // again and its question returns to the top.
        try assertTranscriptEndsWithoutOverscroll(questionID: questionID, lastRowID: try latestMessageRowID(titled: title), turnFitsViewport: false)
        try attach("scrolled-to-the-bottom-of-the-settled-reply")

        // A follow-up whose turn fits the viewport is pinned to the top, and the space below it is
        // sized from the turn as it settles, tool row and answer included.
        let followUp = "Summarize the release notes."
        try sendTranscriptPrompt(followUp)
        try waitUntil(timeout: .seconds(30), "The follow-up turn should finish.") {
            try fixtureTurnCount(executable, containing: followUp) > 0 && noTurnIsRunning()
        }
        try waitUntil(timeout: .seconds(10), "The follow-up's answer should render.") { transcriptContains("Tell me if you want the upgrade command.") }
        let followUpMessages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
        let followUpID = "user-message-" + (try unwrap(followUpMessages.last { $0["role"] as? String == "user" && $0["text"] as? String == followUp }?["id"] as? String))
        try assertTranscriptEndsWithoutOverscroll(questionID: followUpID, lastRowID: try latestMessageRowID(titled: title), turnFitsViewport: false)
        try attach("scrolled-to-the-bottom-after-a-short-follow-up")

        // Reopening the settled conversation is a fresh view that opens on the newest turn, with
        // the earlier one held back above it; scrolling straight down must reach the same end.
        try click(waitFor("back-to-board-button"))
        try openTask(named: title)
        try waitUntil(timeout: .seconds(10), "The reopened conversation should show the newest answer.") { transcriptContains("Tell me if you want the upgrade command.") }
        try assertTranscriptEndsWithoutOverscroll(questionID: followUpID, lastRowID: try latestMessageRowID(titled: title), turnFitsViewport: false)
        try attach("reopened-conversation-scrolled-to-the-bottom")
    }

    // case-contract: test_conversation_loads_newest_messages_before_older_history | Reopening a 120-message conversation, whose turns Playhouse holds in its own store, immediately presents the latest user question, pinned to the top of the viewport with its answer below, which is taller than the viewport and runs on past its bottom. After the opening view is displayed, older messages render in small background batches up to a buffer of ten viewport heights above the pinned question. A short upward scroll uses the existing buffer, and scrolling farther replenishes it while preserving the reader's position and chronological order. A conversation that was empty when it opened establishes no window: when its sent turn streams 100 replies, each stored as its own message in order, it keeps the newest 40 of those 101 messages rendered once the turn settles. Reopened once that turn settles, its 100 replies, all the turn's own with none of them progress that collapses, make a newest turn far longer than what a conversation renders when it opens: it opens at its end on the newest reply, fills the viewport and buffers older replies in small batches, and scrolling up reveals the earlier replies and reaches that question. An in-place provider switch keeps the revealed history and the reader on the newest message, with the switch's divider below it; reopening the conversation after it opens on that same latest turn, pinned the same way, and keeps upward paging working: scrolling on to the top reveals every message, reading the stored page as needed, and reaches the first messages. CLI/XPC history remains complete and ordered across fresh reads and across an in-place provider switch, and a paged read returns only the newest 80 messages with the count of the 40 before them, while paging backward returns those earlier messages in order. While a single turn is held open past the newest history page, reopening during that turn fills the viewport from the newest replies and shows two later user messages in order without repeating the original prompt. The CLI page omits that stored prompt and returns no unrecorded stand-in while the task still marks the submission pending; the previous page preserves its original message ID and timestamp. An explicit submission check after the previous turn proves delivery even when the prompt is outside the page. An anchor at the prompt itself fails that check. The sending view also settles a turn longer than one page without appending its prompt as a new message. If the provider reports failure after writing a long turn, the latest replies remain visible and the delivered prompt stays out of the composer and saved draft.
    func test_conversation_loads_newest_messages_before_older_history() throws {
        let fixtureCopy = codexFixture(named: "codex-fixture-long-history-success")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureCopy.path), "The UI runner must prepare the long-history fixture before launch.")
        codexFixtureExecutable = fixtureCopy.path
        // The case switches provider to reload history in place; the Claude fixture keeps that
        // switch from reaching an installed Claude CLI.
        let claudeExecutable = fixture.root.appendingPathComponent("claude-fixture-ui")
        try assert(FileManager.default.isExecutableFile(atPath: claudeExecutable.path), "The UI runner must prepare the Claude fixture before launch.")
        claudeFixtureExecutable = claudeExecutable.path
        let title = "Long conversation history"
        try launchApp(defaultParent: fixture.primary.path)
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        try openTask(named: title)
        try sendTranscriptPrompt("Create a long history.")

        let scrollView = "conversation-scroll-view"
        let latest = "assistant-message-item_long_history_assistant_60"
        let latestQuestion = "user-message-item_long_history_user_60"
        let oldest = "user-message-item_long_history_user_1"
        func value() -> String { (((try? query(scrollView)) ?? nil)?.value) ?? "" }
        func isVisible(_ ids: String...) throws -> Bool {
            let elements = try queryEach(ids + [scrollView])
            guard let viewport = elements[scrollView] else { return false }
            return ids.allSatisfy { id in
                elements[id].map { $0.bottom > viewport.top && $0.top < viewport.bottom } ?? false
            }
        }
        func scrollTranscript(clicks: Int, until condition: () throws -> Bool, limit: Int = 40, settle: TimeInterval = 0) throws {
            let viewport = try waitFor(scrollView)
            for _ in 0..<limit {
                guard try !condition() else { return }
                try scroll(over: viewport, clicks: clicks)
                // Revealing messages and restoring their anchor is asynchronous; scrolling again
                // before it lands would move past the anchor. An intermediate miss is expected.
                if settle > 0, try !staysFalse(for: settle, condition) { return }
            }
        }
        // A conversation that was empty when it opened establishes no window, so the sent turn's
        // one hundred replies keep the newest batch rendered rather than collapsing to the turn being answered.
        // The bridge can settle while GTK is still applying the stream to the transcript.
        try waitUntil(timeout: .seconds(60), "The sending window applies the completed page; value=\(value()).") {
            try value() == "Showing latest 40 of 101 messages" && noTurnIsRunning()
        }
        try waitUntil(timeout: .seconds(10), "The newest live reply is rendered.") { try transcriptMessage("Live long history reply 100.") != nil }
        try attach("long-history-0-live-newest-batch")
        try waitUntil(timeout: .seconds(20), "The sent turn should settle before earlier history is seeded.") {
            try query("codex-working-duration") == nil && noTurnIsRunning()
        }
        // The settled turn's one hundred replies are its own, so the newest turn is far longer than what
        // a conversation renders when it opens. Reopened, it opens at its end on its newest messages.
        let taskID = try taskID(named: title)
        try assert(value().hasSuffix(" of 101 messages") && !transcriptContains("Create a long history."),
                   "After completion the off-page prompt is not appended to the latest page.")
        let liveMessages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
        let liveQuestion = "user-message-" + (try unwrap(liveMessages.first?["id"] as? String, "the live turn's question"))
        try openTask(named: title)
        func newestLiveReply() throws -> AccessibleElement? { try queryAll("assistant-message-*", containing: "Live long history reply 100.").first }
        try waitUntil(timeout: .seconds(20), "Reopening a long newest turn should show its newest reply; value=\(value()).") {
            guard value().hasSuffix(" of 101 messages"), let reply = try newestLiveReply(), let viewport = try query(scrollView) else { return false }
            return reply.bottom > viewport.top && reply.top < viewport.bottom
        }
        // The window fills the viewport and buffers older replies a few at a time, then rests.
        var settledCount = renderedMessageCount()
        var settledSince = Date()
        try waitUntil(timeout: .seconds(15), "The opening window should stop growing once the buffer is ready.") {
            let count = renderedMessageCount()
            if count != settledCount { settledCount = count; settledSince = Date() }
            return Date().timeIntervalSince(settledSince) >= 1.5
        }
        // Six messages open the window; one-line replies that short leave the viewport to fill.
        try assert(settledCount > 6, "The messages above the newest few should render to fill the viewport and its buffer; rendered=\(settledCount).")
        let reply = try unwrap(try newestLiveReply()), liveViewport = try waitFor(scrollView)
        try assert(reply.bottom >= liveViewport.bottom - 140, "The long turn opens at its end; reply=\(reply.bounds), viewport=\(liveViewport.bounds).")
        try assert(reply.bottom <= liveViewport.bottom + 4, "The newest reply is fully in view; reply=\(reply.bounds), viewport=\(liveViewport.bounds).")
        try attach("long-history-1-long-turn-opens-at-end")
        // Scroll on the first appearance of the tail, before waiting for a settled buffer.
        try openTask(named: title)
        try waitUntil(timeout: .seconds(15), "Reopened tail appears.") {
            guard let tail = try newestLiveReply(), let viewport = try query(scrollView) else { return false }
            return tail.bottom > viewport.top && tail.top < viewport.bottom
        }
        // Keep scrolling across the first layout passes, before the older buffer settles.
        let openingViewport = try waitFor(scrollView)
        for _ in 0..<3 {
            try scroll(over: openingViewport, clicks: -3)
        }
        try waitUntil(timeout: .seconds(10), "Immediate scrolling reveals earlier replies and leaves the end.") {
            guard let earlier = try queryAll("assistant-message-*", containing: "Live long history reply 93.").first,
                  let following = try queryAll("assistant-message-*", containing: "Live long history reply 94.").first,
                  let viewport = try query(scrollView), earlier.top < following.top else { return false }
            guard let newest = try newestLiveReply() else { return true }
            return newest.bottom > viewport.bottom
        }
        try scroll(over: try waitFor(scrollView), clicks: -30)
        try scroll(over: try waitFor(scrollView), clicks: -150)
        for _ in 0..<40 {
            guard try query(liveQuestion) == nil else { break }
            try scroll(over: try waitFor(scrollView), clicks: -30)
            _ = try? waitUntil(timeout: .milliseconds(500)) { try query(liveQuestion) != nil }
        }
        _ = try waitFor(liveQuestion, timeout: .seconds(5))
        try attach("long-history-2-long-turn-question-revealed")
        let heldPrompt = "Keep this long turn running."
        let release = URL(fileURLWithPath: fixtureCopy.path + ".resolve-continue")
        try backToBoard()
        let heldSend = try startCLIProcess(["conversation", "send", taskID, "--message", heldPrompt])
        defer { try? Data().write(to: release) }
        try waitUntil(timeout: .seconds(20), "The held turn must store its replies before the later user messages are sent.") {
            guard FileManager.default.fileExists(atPath: fixtureCopy.path + ".resolve-ready"),
                  let messages = try self.cli(["conversation", "history", taskID, "--limit", "1"])["messages"] as? [[String: Any]],
                  let latest = messages.last?["text"] as? String else { return false }
            return ["Live long history reply 99.", "Live long history reply 100."].contains(latest)
        }
        for text in ["Status check one.", "Status check two."] {
            let result = try cli(["conversation", "steer", taskID, "--message", text])
            try assert(result["accepted"] as? Bool == true, "The active turn accepts the status check.")
        }
        try openTask(named: title)
        try waitUntil(timeout: .seconds(10), "Both stored status checks are in order after reopening.") {
            guard let first = try transcriptMessage("Status check one."),
                  let second = try transcriptMessage("Status check two.") else { return false }
            return first.top < second.top
        }
        try assert(!transcriptContains(heldPrompt), "The stored prompt is above the newest page.")
        try attach("long-history-running-latest-messages")
        try Data().write(to: release)
        try assert(try finishCLIProcess(heldSend)["ok"] as? Bool == true, "The held send succeeds.")
        try waitUntil(timeout: .seconds(60), "The released turn settles.") { try noTurnIsRunning() }

        let eventsBeforeFailure = try diagnosticEvents().count
        try sendTranscriptPrompt("Fail after a long turn.")
        // Accessibility reads compete with GTK while it applies the remaining streamed replies.
        try waitUntil(timeout: .seconds(600), "The sending window consumes the provider failure.") {
            Thread.sleep(forTimeInterval: 1.0)
            return try self.diagnosticEvents().dropFirst(eventsBeforeFailure).contains {
                $0["event"] as? String == "app.command.failed"
                    && $0["command"] as? String == "conversation.send"
                    && $0["argument.taskID"] as? String == taskID
            }
        }
        _ = try waitFor("codex-chat-error", timeout: .seconds(15))
        try assert(composerText().isEmpty, "The prompt reached the transcript before the failure.")
        try assert(try transcriptMessage("Live long history reply 100.") != nil, "The last stored reply stays visible.")
        try attach("long-history-delivered-before-failure")

        // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
        try assert(terminateAppAndWait(), "Playhouse must stop before its stored history is seeded.")
        try seedStoredLongHistory(taskID, tallLatestAnswer: true)
        try launchApp(defaultParent: fixture.primary.path)
        try openTask(named: title)
        try waitUntil(timeout: .seconds(20), "Reopening should load the newest history; value=\(value()).") { value().hasSuffix(" of 120 messages") && renderedMessageCount() >= 2 }
        try assert(try isVisible(latestQuestion), "The latest question should be visible immediately.")
        try assert(try isVisible(latest), "The newest message should be visible as soon as the latest page loads.")
        // The newest answer is taller than the viewport, so a conversation opened at its end
        // rather than on its question would have carried the question out of view.
        func assertPinnedToLatestQuestion(_ context: String) throws {
            let viewport = try waitFor(scrollView), question = try waitFor(latestQuestion), answer = try waitFor(latest)
            let topGap = question.top - viewport.top
            try assert(topGap >= -30, "\(context): the latest question should not start above the viewport; gap=\(topGap).")
            try assert(topGap <= 120, "\(context): the latest question should be pinned to the top of the viewport; gap=\(topGap).")
            try assert(answer.top > question.top, "\(context): the latest answer should be rendered below the latest question.")
            try assert(answer.bottom > viewport.bottom, "\(context): the latest answer should run on past the bottom of the viewport; answer=\(answer.bounds), viewport=\(viewport.bounds).")
        }
        try assertPinnedToLatestQuestion("Reopening")
        let bufferedReply = "assistant-message-item_long_history_assistant_59"
        let buffered = try waitFor(bufferedReply, timeout: .seconds(10))
        try assert(buffered.bottom <= waitFor(scrollView).top + 20,
                   "The buffered reply should already be above the pinned question.")
        try assertPinnedToLatestQuestion("After buffering")
        try waitUntil(timeout: .seconds(5), "The latest turn must lay out alone before the first background batch.") {
            ((try? diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "conversation.history.prefetch_started"
                    && $0["firstMessageID"] as? String == "item_long_history_user_60"
                    && $0["laidOutMessages"] as? String == "2"
            }
        }
        try assert(try query(oldest) == nil, "The bounded opening buffer should leave the oldest message out of the window.")
        let allMessages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]])
        try assert(allMessages.count == 120, "The CLI should retain complete history while the UI renders a recent window.")
        let newestPage = try cli(["conversation", "history", taskID, "--limit", "80"])
        let newestMessages = try unwrap(newestPage["messages"] as? [[String: Any]])
        try assert(newestPage["earlierMessageCount"] as? Int == 40, "A paged read reports the messages left before it.")
        try assert(newestMessages.compactMap { $0["text"] as? String } == allMessages[40...].compactMap { $0["text"] as? String }, "The newest page holds the newest 80 messages.")
        let olderPage = try cli(["conversation", "history", taskID, "--limit", "80", "--before", try unwrap(newestMessages.first?["id"] as? String)])
        try assert(olderPage["earlierMessageCount"] as? Int == 0, "The older page is the first.")
        try assert((olderPage["messages"] as? [[String: Any]])?.compactMap { $0["text"] as? String } == allMessages[..<40].compactMap { $0["text"] as? String },
                   "Paging backward returns the earlier messages in order.")

        let intermediate = "user-message-item_long_history_user_21"
        let firstLoadedUser = "user-message-item_long_history_user_40"
        var bufferedCount = 0
        var bufferStableSince = Date()
        try waitUntil(timeout: .seconds(10), "The opening buffer should extend about ten viewport heights above the latest question.") {
            let count = renderedMessageCount()
            if count != bufferedCount {
                bufferedCount = count
                bufferStableSince = Date()
            }
            guard Date().timeIntervalSince(bufferStableSince) >= 0.75, (6..<80).contains(count), let viewport = try query(scrollView) else { return false }
            return try allMessages.suffix(count).prefix(4).contains { message in
                guard let row = try query(transcriptRowID(for: message)) else { return false }
                let distance = Double(viewport.top - row.top) / Double(viewport.bottom - viewport.top)
                return (9.5...11.0).contains(distance)
            }
        }
        try assert(try query(intermediate) == nil, "The first message in the excluded prior page should not be rendered before scrolling.")
        try attach("reopened-on-the-latest-question")
        try scroll(over: try waitFor(scrollView), clicks: -2)
        try waitUntil(timeout: .seconds(5), "A short upward scroll should enter the buffered history.") { try isVisible(bufferedReply) }
        try waitUntil(timeout: .seconds(5), "Revealing older messages should keep the message the reader was on in view instead of jumping.") { try isVisible(latestQuestion) }
        // Older messages are revealed a few at a time and only while the reader is near the oldest
        // rendered one, so a short scroll reveals a short stretch of them.
        try assert(abs(try waitFor(latestQuestion).top - waitFor(scrollView).top) <= 350,
                   "The message that was at the top should stay where the scroll left it when older messages are inserted above it.")
        try assert(staysFalse(for: 0.75) { renderedMessageCount() != bufferedCount },
                   "A short scroll should use the established buffer; rendered=\(renderedMessageCount()).")
        try assert(try !isVisible(oldest), "The first older messages should not yet reach the oldest message.")
        try attach("older-messages-revealed-above-the-latest-question")

        try scrollTranscript(clicks: -10, until: { try isVisible(firstLoadedUser) }, limit: 80, settle: 0.3)
        try waitUntil(timeout: .seconds(5), "Scrolling toward the top should keep revealing older messages to scroll into.") { try isVisible(firstLoadedUser) }
        // Messages keep being revealed above the reader while one they can see stays where it is.
        try waitUntil(timeout: .seconds(5), "The messages above the one the reader reached should be rendered ahead of them; rendered=\(renderedMessageCount()).") {
            renderedMessageCount() > bufferedCount
        }
        let restingTop = try waitFor(firstLoadedUser).top
        let restingCount = renderedMessageCount()
        try assert(staysFalse(for: 2) { abs(((try? self.query(firstLoadedUser)) ?? nil).map { $0.top - restingTop } ?? Int.max) > 20 },
                   "Revealing older messages should not move the message the reader is on.")
        try assert(renderedMessageCount() >= restingCount, "Revealed messages stay rendered.")
        try assert(renderedMessageCount() < 120, "Automatic pagination should stop while the reader rests away from the top; rendered=\(renderedMessageCount()).")
        try assert(try !isVisible(oldest), "The oldest page should still be out of view.")
        try attach("older-messages-keep-revealing-above-the-reader")
        try assert(try revealWholeTranscript(clicks: 100, timeout: .seconds(150)),
                   "Scrolling up reveals every message.")
        try assert(value() == "Showing latest 120 of 120 messages", "Scrolling up reveals every message; value=\(value()).")
        try scrollTranscript(clicks: -30, until: { try isVisible(oldest) })
        try waitUntil(timeout: .seconds(5), "Scrolling to the top should bring the oldest message into view.") { try isVisible(oldest) }
        let firstAssistant = "assistant-message-item_long_history_assistant_1"
        try waitUntil(timeout: .seconds(5), "The first answer is in view.") { try isVisible(firstAssistant) }
        try assert(try waitFor(oldest).top < waitFor(firstAssistant).top, "Older messages should retain chronological order after they are inserted.")
        let lastOlderAssistant = "assistant-message-item_long_history_assistant_59"
        // Cross the long answers in steps shorter than the viewport, then use smaller steps
        // where the previous answer and latest question share the screen.
        try scrollTranscript(clicks: 10, until: { try isVisible(lastOlderAssistant) }, limit: 60)
        try scrollTranscript(clicks: 4, until: { try isVisible(lastOlderAssistant, latestQuestion) }, settle: 0.2)
        try waitUntil(timeout: .seconds(5), "The last earlier answer should remain reachable after all pages load.") { try isVisible(lastOlderAssistant) }
        try waitUntil(timeout: .seconds(5), "The start of the initially rendered latest turn should be reachable.") { try isVisible(latestQuestion) }
        try assert(try waitFor(lastOlderAssistant).top < waitFor(latestQuestion).top,
                   "Earlier history should remain in chronological order across the boundary into the latest turn.")
        try attach("older-answer-remains-ordered-above-the-latest-question")
        // macOS steps by 1500 points, which lands at the end; here the newest answer can already
        // reach into view, so the reader scrolls on to the end, where following starts.
        try scrollTranscript(clicks: 30, until: { try isVisible(latest) })
        try scroll(over: try waitFor(scrollView), clicks: 30)
        try waitUntil(timeout: .seconds(5), "Loading earlier messages should preserve and return to the newest content.") { try isVisible(latest) }

        // A provider switch only decides who runs the next turn, so the transcript stays as the
        // reader left it: every revealed message, with the reader still at the newest one.
        func providerLabel() -> String { accessibleLabelOrValue(of: (try? query("conversation-provider-menu")) ?? nil) }
        try click(waitFor("conversation-provider-menu", timeout: .seconds(10)) { $0.enabled })
        try click(waitFor("conversation-provider-claude", timeout: .seconds(5)))
        try moveMouseAway()
        try waitUntil(timeout: .seconds(10), "The conversation switches to Claude in place.") { providerLabel().contains("Claude") }
        try assert(staysFalse(for: 3) { value() != "Showing latest 120 of 120 messages" }, "Switching providers keeps the revealed history; value=\(value()).")
        let divider = "provider-boundary-claude"
        try waitUntil(timeout: .seconds(5), "The switch's divider shows at the end of the transcript.") { try isVisible(divider) }
        try assert(try isVisible(latest), "Switching providers keeps the reader on the newest message.")
        let dividerFrame = try waitFor(divider), viewport = try waitFor(scrollView)
        try assert(dividerFrame.top > (try waitFor(latest)).bottom - 1, "The divider sits below the newest message.")
        try assert(dividerFrame.bottom <= viewport.bottom + 1, "The view stays at the end, with the divider fully in view; divider=\(dividerFrame.bounds), viewport=\(viewport.bounds).")
        // The menu shows a switch before it is saved and returns to Codex if saving fails, so the
        // switch counts only once the task records it and the menu still reads Claude.
        try waitUntil(timeout: .seconds(10), "The task records the switch to Claude.") {
            try taskRecord(id: taskID)?["conversationProvider"] as? String == "claude"
        }
        try assert(providerLabel().contains("Claude"), "The switch holds once saved.")
        try assert(try query("codex-chat-error") == nil, "The switch saves without an error.")
        try assert(value() == "Showing latest 120 of 120 messages", "Saving the switch keeps the revealed history too.")
        try attach("a-provider-switch-keeps-the-revealed-history")

        // Reopened, the conversation opens on the latest turn again and upward paging works from
        // that fresh window.
        try openTask(named: title)
        try waitUntil(timeout: .seconds(60), "Reopening after the switch should open on the latest turn; value=\(value()).") {
            value().hasSuffix(" of 120 messages") && (2..<120).contains(renderedMessageCount())
        }
        try assert(providerLabel().contains("Claude"), "The reopened conversation keeps the saved switch.")
        try waitUntil(timeout: .seconds(40), "The latest question should be visible again after reopening.") { try isVisible(latestQuestion) }
        try assertPinnedToLatestQuestion("Reopening after the switch")
        try attach("reopening-after-the-switch-opens-on-the-latest-question")
        try assert(try query(oldest) == nil, "Reopening should not keep older messages rendered.")
        _ = try waitFor(bufferedReply, timeout: .seconds(10))
        // Long upward scrolls each land on the oldest rendered message and reveal the messages
        // above it, including the page still in the store, until the first messages are reached.
        try assert(try revealWholeTranscript(clicks: 100, timeout: .seconds(150)), "Scrolling on to the top of the history should reveal every message above the window.")
        try assert(value() == "Showing latest 120 of 120 messages", "Every message is revealed; value=\(value()).")
        try scrollTranscript(clicks: -150, until: { try isVisible(oldest) }, limit: 5, settle: 1)
        try waitUntil(timeout: .seconds(5), "Scrolling on to the top of the history should land on its first messages.") { try isVisible(oldest) }
        try attach("scrolling-to-the-top-of-the-history-lands-on-the-first-messages")
    }

    // case-contract: test_claude_earlier_turn_tool_calls_render_inline | A Claude Code fixture turn that writes commentary, runs shell commands (one failing) and an MCP call, then answers keeps each call in Playhouse's own transcript placed after the message written before it. Once a later turn starts, CLI/XPC history still returns the earlier turn's calls as timeline activities, apart from the latest turn's activities: each shell call carries its stated purpose, its exact command and the output it returned, the failing call reports failed, and the MCP call exposes neither its arguments nor its raw result. A history page returns only the calls placed on its own messages, so the newest page carries none of them and the page before it carries them all. While its turn is the latest, a call stays in Worked for and is not shown inline. Once a later turn starts, the visible conversation shows a single earlier call inline and three consecutive calls in a collapsed group after the second message. Expanding the group reveals each earlier call in order, each shell call as one line with the tool's name and the start of its command, a command longer than the row or spanning several lines cut to its first line with an ellipsis, which expands to its purpose and full IN and OUT blocks; the MCP row has no IN or OUT block, the turn's answer renders a numbered list written right under a paragraph line as separate items whose inline code text is unchanged, and the group is collapsed again after reopening the task.
    func test_claude_earlier_turn_tool_calls_render_inline() throws {
        try assertEarlierTurnToolCallsRenderInline(
            provider: "claude", executableName: "claude-fixture-timeline-tools",
            callIDs: ["toolu_timeline_status", "toolu_timeline_list", "toolu_timeline_fail", "toolu_timeline_mcp"],
            summaries: ["Check repository status", "List fixture files"]
        )
    }

    // case-contract: test_codex_earlier_turn_tool_calls_render_inline | A Codex app-server fixture thread whose earlier turn reports commentary, command executions (one failing) and an MCP call between its messages keeps those items in their place in history: once a later turn starts, CLI/XPC history returns each earlier call as a timeline activity placed after the message the thread listed before it, with its working directory, exact command and aggregated output, the failing command reports failed, and the MCP call exposes neither its arguments nor its raw result. Commentary on either side of a call stays a separate message instead of merging across it. A history page returns only the calls placed on its own messages, so the newest page carries none of them and the page before it carries them all. While its turn is the latest, a call stays in Worked for and is not shown inline. Once a later turn starts, the visible conversation shows a single earlier call inline and three consecutive calls in a collapsed group after the second message. Expanding the group reveals each earlier call in order, each shell call as one line with the tool's name and the start of its command, a command longer than the row or spanning several lines cut to its first line with an ellipsis, which expands to its working directory and full IN and OUT blocks; the MCP row has no IN or OUT block, the turn's answer renders a numbered list written right under a paragraph line as separate items whose inline code text is unchanged, and the group is collapsed again after reopening the task.
    func test_codex_earlier_turn_tool_calls_render_inline() throws {
        try assertEarlierTurnToolCallsRenderInline(
            provider: "codex", executableName: "codex-fixture-unique-turns-timeline-tool-calls",
            callIDs: ["item_timeline_status", "item_timeline_list", "item_timeline_fail", "item_timeline_mcp"],
            summaries: ["in /tmp/playhouse-fixture", "in /tmp/playhouse-fixture"]
        )
    }

    // case-contract: test_conversation_rejects_invalid_image_attachments | Malformed image data is rejected with a visible composer error and an invalid_argument bridge response, without creating conversation history or advancing task status.
    func test_conversation_rejects_invalid_image_attachments() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Invalid image conversation", roots: [fixture.primary.path])
        try openTask(named: "Invalid image conversation")
        let invalid = dataDirectory.appendingPathComponent("invalid-chat-image.png")
        try Data("not an image".utf8).write(to: invalid)
        let composer = try waitFor("message-composer")
        try setClipboardPNG(Data("not an image".utf8))
        try click(composer)
        try keys("ctrl+v")
        let error = try waitFor("codex-chat-error", timeout: .seconds(5))
        try assert("\(error.label) \(error.value ?? "")".lowercased().contains("valid images"),
                   "Pasting malformed image bytes should show a visible validation error: \(error.label)")
        try assert(try waitFor("send-message-button").enabled == false, "An invalid image must not enable send.")
        try attach("invalid-image-rejected")

        let taskID = try taskID(named: "Invalid image conversation")
        let bridgeResult = try runCLI(["conversation", "send", taskID, "--image", invalid.path], expectedStatus: 2)
        try assert((bridgeResult["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "The bridge should reject the image: \(bridgeResult)")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Backlog", "Rejecting the image must not advance the task.")
        let history = try cli(["conversation", "history", taskID])
        try assert((history["messages"] as? [Any])?.count == 0, "Rejecting the image must not create history.")
    }

    // case-contract: test_conversation_shows_mcp_and_dynamic_tool_activity | MCP and dynamic tool lifecycle updates coalesce by stable item ID into distinct visible conversation rows; each call reports its start and measured duration, and completed durations persist through history reload. While a tool call holds the sent turn active, the transcript never shows blank space: the submitted user message is in view, or, once the turn's activity has outgrown the viewport and the transcript follows it, the message sits above the latest live activity, which is in view. The three MCP and dynamic calls start together in a collapsed group with the fixture's setup call. After the reader expands it, the long running command joins the group and the group stays expanded. The command stays inside the group while running and as it completes. The conversation header has no live activity line while responding. Working for starts expanded, with tool groups collapsed, including after reopening the task mid-turn. A Thinking spinner is visible while tools are running, whether the section is collapsed or open, and disappears once they finish. Every in-flight call is readable from mid-turn history. A collapse the reader performs mid-turn is honored and survives the activity updates that follow, and the final answer folds the section into a collapsed Worked for. The expanded Working for list shows each call's live duration; each finished call is one line until the reader expands it, which reveals its detail and completed duration, and collapsing returns it to one line. In-progress, completed, and failed statuses, server/tool identity, and safe result summaries render without duplicate rows in the live turn and in history reloaded from Playhouse's store. Arguments and raw result text are never exposed. Reopening the settled turn shows the settled call count before expansion, and the deferred history read carries only the group summary for those calls.
    func test_conversation_shows_mcp_and_dynamic_tool_activity() throws {
        let executable = codexFixture(named: "codex-fixture-tool-activity")
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The tool activity fixture should be installed.")
        codexFixtureExecutable = executable.path
        // Hold the long command until the reader opens the group.
        let commandStart = executable.path + ".tool-command-start"
        for suffix in ["-ready", "-release"] { try? FileManager.default.removeItem(atPath: commandStart + suffix) }
        try Data("hold\n".utf8).write(to: URL(fileURLWithPath: commandStart + "-pause"))
        let toolReady = URL(fileURLWithPath: executable.path + ".tool-ready")
        let toolReleaseLatest = URL(fileURLWithPath: executable.path + ".tool-release-latest")
        let toolRelease = URL(fileURLWithPath: executable.path + ".tool-release")
        defer {
            try? Data("release\n".utf8).write(to: URL(fileURLWithPath: commandStart + "-release"))
            try? FileManager.default.removeItem(atPath: commandStart + "-pause")
            try? Data("Release newest tool after assertion failure.\n".utf8).write(to: toolReleaseLatest)
            try? Data("Release tool completions after assertion failure.\n".utf8).write(to: toolRelease)
        }
        try launchApp(defaultParent: fixture.primary.path)
        try cli(["task", "create", "--title", "Tool activity", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try taskID(named: "Tool activity")
        try openTask(named: "Tool activity")
        try sendTranscriptPrompt("Show tool activity.")

        let commandID = "item_fixture_active_long_command"
        let latestActiveID = "codex-activity-row-\(commandID)"
        // Its text holds live durations that change on every read, so it is waited for by presence
        // rather than by `waitFor`, which waits for two identical reads.
        let details = "codex-activity-details"
        // Read a call inside the work disclosure.
        func listed(_ id: String) throws -> AccessibleElement? {
            (try? queryInside(details, id: "codex-activity-row-\(id)"))?.first
        }
        try waitUntil(timeout: .seconds(20), "The other tool calls should have started.") { fileExists(commandStart + "-ready") }
        let disclosure = "codex-activity-disclosure"
        let thinking = "codex-activity-thinking"
        _ = try waitFor(thinking, timeout: .seconds(20))
        _ = try waitFor(disclosure, timeout: .seconds(20)) { ($0.value ?? "").hasPrefix("Expanded") }
        let groupID = "codex-activity-tool-group-item_playhouse_subagent"
        let group = try waitFor(groupID, timeout: .seconds(30)) { $0.label == "4 tool calls" }
        try assert(group.value == "collapsed", "The setup call and three tool calls start collapsed.")
        try assert(try revealInConversation(groupID), "The tool group should be visible inside the open disclosure.")
        try attach("working-for-open-with-tool-calls-collapsed")
        try toggleDisclosure(groupID, to: "expanded")
        try Data("release\n".utf8).write(to: URL(fileURLWithPath: commandStart + "-release"), options: .atomic)
        try waitUntil(timeout: .seconds(20), "The fixture should pause after the tool start notifications.") { fileExists(toolReady.path) }
        let grownGroup = try waitFor(groupID, timeout: .seconds(30)) { $0.label == "5 tool calls" }
        try assert(grownGroup.value == "expanded", "An incoming call should leave the group expanded.")
        // After the delay for a standalone process, the command still belongs to the group.
        let standaloneRowDeadline = Date().addingTimeInterval(1.2)
        try waitUntil(timeout: .seconds(10), "The active command should stay in Working for after the standalone delay.") {
            guard Date() >= standaloneRowDeadline else { return false }
            return try listed(commandID) != nil
        }
        try assert(try queryAll(latestActiveID).count == 1, "A grouped command must not also get a compact live row.")
        try assert(try query("current-activity-indicator") == nil, "The conversation header should not show a live activity line while responding.")
        // The open Working for list can outgrow the viewport, and then the transcript follows
        // the live activity. Either way the viewport must show the turn, never blank space.
        try waitUntil(timeout: .seconds(5), "While the sent turn is still held active, the transcript must show the submitted message, or the latest live activity below it, instead of blank space.") {
            guard let viewport = try query("conversation-scroll-view"),
                  let message = try queryAll("user-message-*", containing: "Show tool activity.").first else { return false }
            if message.top >= viewport.top && message.bottom <= viewport.bottom { return true }
            guard let latest = try query(latestActiveID) else { return false }
            return message.bottom <= latest.top && latest.top >= viewport.top && latest.bottom <= viewport.bottom
        }
        try assert(try waitForPresence(latestActiveID).height < 45, "The long active command should remain a single truncated line.")
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10)) { ($0.value ?? "").hasPrefix("Expanded") }
        try waitUntil(timeout: .seconds(5), "Working for should list its activity.") { try query(details) != nil }
        _ = try waitForPresence("codex-activity-row-item_fixture_mcp_call", timeout: .seconds(10))
        _ = try waitFor(thinking, timeout: .seconds(10))
        try attach("expanded-tool-activity-with-thinking")
        // Activity rows stay one line until expanded; their details and durations are child
        // texts of the expanded row, so reading them expands it.
        func rowText(_ id: String) throws -> String {
            if let toggle = try query("codex-activity-toggle-\(id)"), toggle.value == "collapsed" {
                _ = try revealInConversation("codex-activity-toggle-\(id)")
                try click(waitFor("codex-activity-toggle-\(id)"))
                _ = try waitFor("codex-activity-duration-\(id)", timeout: .seconds(5))
            }
            return [try waitForPresence("codex-activity-row-\(id)").label,
                    // A static text's string is its value to XCUITest; GTK names it with the label.
                    try query("codex-activity-detail-\(id)").map { $0.value ?? $0.label } ?? "",
                    try query("codex-activity-duration-\(id)")?.value ?? ""].joined(separator: " ")
        }
        func containsPositiveDuration(_ value: String) -> Bool {
            value.range(of: #"Duration · [1-9][0-9]* ms"#, options: .regularExpression) != nil
        }
        func containsPositiveRunningDuration(_ value: String) -> Bool {
            value.range(of: #"Running · [1-9][0-9]* ms"#, options: .regularExpression) != nil
        }
        for id in ["item_fixture_mcp_call", "item_fixture_dynamic_call", "item_fixture_dynamic_legacy"] {
            try waitUntil(timeout: .seconds(10), "Older calls should remain inside expanded Working for: \(id)") { try listed(id) != nil }
        }
        try assert(try listed("item_fixture_active_long_command") != nil, "The active command stays inside its group.")
        try assert(try waitForPresence(latestActiveID).label.contains("In progress"), "The live command reads in progress.")
        for id in ["item_fixture_mcp_call", "item_fixture_dynamic_call"] {
            let liveDuration = try queryInside(details, id: "codex-activity-duration-\(id)").first
            try assert(liveDuration != nil, "Expanded Working for should show a live duration for \(id).")
            try assert(containsPositiveRunningDuration(liveDuration?.value ?? liveDuration?.label ?? ""),
                       "The live duration for \(id) should contain positive elapsed time in milliseconds: \(String(describing: liveDuration))")
        }
        try waitUntil(timeout: .seconds(5), "The MCP call reads in progress.") { try listed("item_fixture_mcp_call")?.label.contains("In progress") == true }
        try waitUntil(timeout: .seconds(5), "The dynamic call reads in progress.") { try listed("item_fixture_dynamic_call")?.label.contains("In progress") == true }
        // Leaving and reopening the task mid-turn lands on the same open section, with this
        // turn's calls still readable; a cold reopen cannot reconstruct the live elapsed time.
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "Tool activity")
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(20))
        _ = try waitFor(disclosure, timeout: .seconds(15)) { ($0.value ?? "").hasPrefix("Expanded") }
        _ = try waitFor(thinking, timeout: .seconds(15))
        try assert(try waitFor(groupID).value == "collapsed", "The reopened group starts collapsed.")
        try assert(try revealInConversation(groupID), "The tool group should be visible after reopening Working for.")
        try toggleDisclosure(groupID, to: "expanded")
        for id in ["item_fixture_mcp_call", "item_fixture_dynamic_call", "item_fixture_dynamic_legacy"] {
            try waitUntil(timeout: .seconds(10), "Reopening mid-turn should still show in-flight calls inside Working for: \(id)") { try listed(id) != nil }
        }
        try waitUntil(timeout: .seconds(5), "A reopened in-flight call should still read as in progress.") { try listed("item_fixture_mcp_call")?.label.contains("In progress") == true }
        try waitUntil(timeout: .seconds(10), "The reopened window should still show the latest call in its group.") {
            try listed("item_fixture_active_long_command") != nil
        }
        // The open section is a default, not a lock: a reader can fold it mid-turn, and it must
        // stay folded across the activity updates that follow.
        try assert(try revealInConversation("codex-activity-disclosure"), "The open section's disclosure should be in view before folding it.")
        try toggleDisclosure("codex-activity-disclosure", to: "Collapsed")
        try waitForAbsence(details, timeout: .seconds(5))
        try assert(try query("codex-activity-row-item_fixture_mcp_call") == nil, "Folding hides the MCP row.")
        try assert(try query("codex-activity-row-item_fixture_dynamic_call") == nil, "Folding hides the dynamic row.")
        _ = try waitFor(thinking, timeout: .seconds(5))
        try attach("a-reader-can-fold-the-section-while-the-turn-runs")
        try Data("Finish the newest call first.\n".utf8).write(to: toolReleaseLatest)
        try waitUntil(timeout: .seconds(10), "The fixture should finish the newest call.") {
            fileExists(executable.path + ".tool-active-command-completed")
        }
        try assert((try waitFor("codex-activity-disclosure").value ?? "").hasPrefix("Collapsed"),
                   "An activity update arriving mid-turn must not reopen a section the reader folded.")
        try assert(try query(details) == nil, "The reader's mid-turn collapse should survive the completing command.")
        try toggleDisclosure("codex-activity-disclosure", to: "Expanded")
        try waitUntil(timeout: .seconds(5), "Working for should list its activity.") { try query(details) != nil }
        try waitUntil(timeout: .seconds(10), "A completed command should move inside Working for.") {
            try listed("item_fixture_active_long_command") != nil
        }
        try waitUntil(timeout: .seconds(5),
                   "The command should read Completed once the section is reopened.") { try listed("item_fixture_active_long_command")?.label.contains("Completed") == true }
        for id in ["item_fixture_mcp_call", "item_fixture_dynamic_call", "item_fixture_dynamic_legacy"] {
            try assert(try queryAll("codex-activity-row-\(id)").count == 1, "One row for \(id).")
        }
        try Data("Release tool completions.\n".utf8).write(to: toolRelease)
        func activityRowShows(_ id: String, _ status: String) throws -> Bool {
            try queryAll("codex-activity-row-\(id)").contains { $0.label.contains(status) }
        }
        // The final answer folds the turn's activity into Worked for; reopen it once settled.
        let workedFor = try waitFor("codex-activity-disclosure", timeout: .seconds(30)) {
            $0.label.hasPrefix("Worked for") || $0.name.hasPrefix("Worked for")
        }
        try assert((workedFor.value ?? "").hasPrefix("Collapsed"), "The final answer should fold the open section back into a clean Worked for: \(workedFor.value ?? "")")
        try waitForAbsence(thinking)
        try attach("worked-for-closes-when-the-final-answer-arrives")
        var reopenAttempts = 0
        try waitUntil(timeout: .seconds(30), "Lifecycle completions should update the existing rows.") {
            if try query(details) == nil {
                try expandCollapsedWorkedFor(attempts: &reopenAttempts)
                return false
            }
            let shown = try activityRowShows("item_fixture_mcp_call", "Completed")
                && activityRowShows("item_fixture_dynamic_call", "Failed")
                && activityRowShows("item_fixture_dynamic_legacy", "Completed")
            // Expanded rows can extend below the visible transcript.
            if !shown, let view = try query("conversation-scroll-view") { try scroll(over: view, clicks: 4) }
            return shown
        }
        // A finished row is one line; expanding it shows its detail and duration.
        _ = try revealInConversation("codex-activity-row-item_fixture_dynamic_call")
        var listedDynamic: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The finished dynamic call should be listed inside Working for.") {
            listedDynamic = try listed("item_fixture_dynamic_call")
            return listedDynamic != nil
        }
        let collapsedDynamic = try unwrap(listedDynamic)
        try assert(collapsedDynamic.height < 45, "A collapsed tool row is a single line: \(collapsedDynamic.bounds)")
        try assert(try query("codex-activity-detail-item_fixture_dynamic_call") == nil, "A collapsed row hides its detail.")
        try assert(try query("codex-activity-duration-item_fixture_dynamic_call") == nil, "A collapsed row hides its duration.")
        let dynamicToggle = "codex-activity-toggle-item_fixture_dynamic_call"
        try assert(try waitFor(dynamicToggle).value == "collapsed", "The finished row's toggle reads collapsed: \(try waitFor(dynamicToggle).value ?? "nil")")
        try attach("collapsed-tool-row-is-one-line", elementID: "codex-activity-row-item_fixture_dynamic_call")
        try click(waitFor(dynamicToggle))
        let dynamicDetail = try waitFor("codex-activity-detail-item_fixture_dynamic_call", timeout: .seconds(5))
        try assert("\(dynamicDetail.label) \(dynamicDetail.value ?? "")".contains("Tool call failed"), "The detail says the call failed: \(dynamicDetail.label)")
        let duration = try waitFor("codex-activity-duration-item_fixture_dynamic_call")
        try assert((duration.value ?? duration.label) == "Duration · 37 ms", "Expanding a row shows its duration: \(duration.value ?? duration.label)")
        let expandedDynamic = try waitFor("codex-activity-row-item_fixture_dynamic_call")
        try assert(expandedDynamic.height > 45, "The expanded row grows past one line: \(expandedDynamic.bounds)")
        try attach("expanded-tool-row-shows-its-detail-and-duration", elementID: "codex-activity-row-item_fixture_dynamic_call")
        try click(waitFor(dynamicToggle))
        try waitUntil(timeout: .seconds(5), "Collapsing returns the row to one line.") {
            try query("codex-activity-detail-item_fixture_dynamic_call") == nil
                && (query("codex-activity-row-item_fixture_dynamic_call")?.height ?? 100) < 45
        }
        func assertCompletedRows(_ context: String) throws {
            try assert(try listed(commandID)?.label.contains("Completed") == true,
                       "\(context): the completed command should stay inside the disclosure.")
            let mcp = try waitFor("codex-activity-row-item_fixture_mcp_call", timeout: .seconds(20))
            let dynamic = try waitFor("codex-activity-row-item_fixture_dynamic_call", timeout: .seconds(10))
            let legacy = try waitFor("codex-activity-row-item_fixture_dynamic_legacy", timeout: .seconds(10))
            try assert(mcp.label.contains("MCP · lookup") && mcp.label.contains("Completed"), "\(context): the MCP row: \(mcp.label)")
            let mcpText = try rowText("item_fixture_mcp_call")
            try assert(mcpText.contains("fixture-server"), "\(context): the MCP row names its server: \(mcpText)")
            try assert(mcpText.contains("Returned 1 result item"), "\(context): the MCP row summarizes its result: \(mcpText)")
            try assert(containsPositiveDuration(mcpText), "\(context): the completed MCP call should display its positive measured duration: \(mcpText)")
            try assert(dynamic.label.contains("Tool · summarize") && dynamic.label.contains("Failed"), "\(context): the dynamic row: \(dynamic.label)")
            let dynamicText = try rowText("item_fixture_dynamic_call")
            try assert(dynamicText.contains("Tool call failed"), "\(context): the dynamic row's detail: \(dynamicText)")
            try assert(dynamicText.contains("Duration · 37 ms"), "\(context): the dynamic row's duration: \(dynamicText)")
            try assert(legacy.label.contains("Tool · legacySummary") && legacy.label.contains("Completed"), "\(context): the legacy row: \(legacy.label)")
            let legacyText = try rowText("item_fixture_dynamic_legacy")
            try assert(legacyText.contains("Returned 1 result item"), "\(context): the legacy row's summary: \(legacyText)")
            try assert(containsPositiveDuration(legacyText), "\(context): the legacy call's positive duration: \(legacyText)")
            let rendered = [mcp.label, mcpText, dynamic.label, dynamicText, legacy.label, legacyText].joined(separator: " ")
            try assert(!rendered.contains("RAW_ARGUMENT_SECRET") && !rendered.contains("RAW_RESULT_SECRET"), "\(context): arguments and raw results stay private.")
            try assert(!transcriptContains("RAW_ARGUMENT_SECRET") && !transcriptContains("RAW_RESULT_SECRET"), "\(context): the transcript shows no raw text.")
            for id in ["item_fixture_mcp_call", "item_fixture_dynamic_call", "item_fixture_dynamic_legacy"] {
                try assert(try queryAll("codex-activity-row-\(id)").count == 1, "\(context): one row for \(id).")
            }
        }
        try assertCompletedRows("Live turn")

        let savedActivities = try cli(["conversation", "history", taskID])["activities"] as? [[String: Any]] ?? []
        try assert(savedActivities.filter { $0["id"] as? String == "item_fixture_mcp_call" }.count == 1, "History holds one MCP call.")
        try assert(savedActivities.filter { $0["id"] as? String == "item_fixture_dynamic_call" }.count == 1, "History holds one dynamic call.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Tool activity")
        _ = try revealInConversation("codex-activity-disclosure")
        try toggleDisclosure("codex-activity-disclosure", to: "Expanded")
        try waitUntil(timeout: .seconds(5), "Working for should list its activity.") { try query(details) != nil }
        try assert(try revealInConversation(groupID), "The tool group should be visible inside the open disclosure.")
        let setup = try unwrap(savedActivities.first { $0["id"] as? String == "item_playhouse_subagent" })
        let count = savedActivities.filter {
            $0["afterMessageID"] as? String == setup["afterMessageID"] as? String
                && $0["turnID"] as? String == setup["turnID"] as? String
                && $0["childThreadID"] == nil && $0["isContextCompaction"] as? Bool != true
        }.count
        try assert(try waitFor(groupID).label == "\(count) tool calls", "The reopened group names all settled calls.")
        try assert(try query("codex-activity-row-item_fixture_mcp_call") == nil, "The collapsed group hides individual calls.")
        try toggleDisclosure(groupID, to: "expanded")
        try assertCompletedRows("Reloaded history")
        try attach("tool-activity-after-history-reload")
    }

    // case-contract: test_conversation_shows_context_compaction | contextCompaction item/started and item/completed coalesce into one concise timeline event; missing summaries ignore malformed opaque payload fields and never render their data, and the event survives a fresh history reload from Playhouse's transcript store with correct prompt/response ordering. While the compaction runs, its row shows a running time that moves every second and a note that new messages wait until it finishes; both go away when it ends.
    func test_conversation_shows_context_compaction() throws {
        let executable = codexFixture(named: "codex-fixture-context-compaction")
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The context compaction fixture should be installed.")
        codexFixtureExecutable = executable.path
        let ready = URL(fileURLWithPath: executable.path + ".compaction-ready")
        let release = URL(fileURLWithPath: executable.path + ".compaction-release")
        defer { try? Data("Release compaction after assertion failure.\n".utf8).write(to: release) }
        try launchApp(defaultParent: fixture.primary.path)
        try cli(["task", "create", "--title", "Context compaction", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try taskID(named: "Context compaction")
        try openTask(named: "Context compaction")
        try sendTranscriptPrompt("Compact the context.")

        let rowID = "context-compaction-row-item_playhouse_compaction"
        let sentinel = "COMPACTION_OPAQUE_SENTINEL"
        try waitUntil(timeout: .seconds(20), "The fixture should hold the compaction.") { FileManager.default.fileExists(atPath: ready.path) }
        let row = try waitFor(rowID, timeout: .seconds(10))
        try assert(row.label.contains("In progress"), "The running compaction reads in progress: \(row.label)")
        try assert(try queryAll(rowID).count == 1, "The compaction is one row.")
        try assert(!"\(row.label) \(row.value ?? "")".contains(sentinel), "The compaction row must not render its opaque payload.")
        try assert(!transcriptContains(sentinel), "The transcript must not render the opaque payload.")
        let elapsedID = "context-compaction-elapsed-item_playhouse_compaction"
        let noteID = "context-compaction-note-item_playhouse_compaction"
        let firstElapsed = try waitFor(elapsedID, timeout: .seconds(5)).value ?? ""
        try assert(firstElapsed.hasSuffix("s"), "The running time reads in seconds: \(firstElapsed)")
        try waitUntil(timeout: .seconds(5), "The running time moves while the compaction runs.") {
            try (query(elapsedID)?.value ?? firstElapsed) != firstElapsed
        }
        try assert(accessibleLabelOrValue(of: try query(noteID)).contains("New messages wait until it finishes."),
                   "A running compaction says that new messages wait for it.")
        try attach("compaction-in-progress")
        try Data("Release context compaction.\n".utf8).write(to: release)
        _ = try waitFor(rowID, timeout: .seconds(20)) { $0.label.contains("Completed") }
        // The turn's end reloads the transcript; the row is briefly absent while that happens.
        try waitUntil(timeout: .seconds(5), "The completed compaction should remain exactly one row after the transcript reloads.") {
            try queryAll(rowID).count == 1
        }
        let completed = try waitFor(rowID)
        try assert(try query(elapsedID) == nil, "A finished compaction shows no running time.")
        try assert(try query(noteID) == nil, "A finished compaction holds no message back.")
        try assert(!"\(completed.label) \(completed.value ?? "")".contains(sentinel), "The completed row must not render its opaque payload.")
        try assert(!transcriptContains(sentinel), "The transcript must not render the opaque payload once completed.")
        let finalMessage = try waitFor("assistant-message-*", containing: "Context compaction completed.", timeout: .seconds(10))
        try assert(completed.top < finalMessage.top, "The compaction precedes the answer.")
        try attach("compaction-completed")
        let activities = try cli(["conversation", "history", taskID])["activities"] as? [[String: Any]] ?? []
        try assert(activities.filter { $0["isContextCompaction"] as? Bool == true }.count == 1, "History holds one compaction.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Context compaction")
        let reloaded = try waitFor(rowID, timeout: .seconds(20))
        try assert(reloaded.label.contains("Completed"), "The reloaded compaction reads completed: \(reloaded.label)")
        try assert(try queryAll(rowID).count == 1, "The reloaded compaction is one row.")
        try assert(!"\(reloaded.label) \(reloaded.value ?? "")".contains(sentinel), "The reloaded row must not render its opaque payload.")
        try assert(!transcriptContains(sentinel), "The reloaded transcript must not render the opaque payload.")
        let reloadedAnswer = try waitFor("assistant-message-*", containing: "Context compaction completed.")
        try assert(reloaded.top < reloadedAnswer.top, "The reloaded compaction precedes the answer.")
    }
}

extension LinuxUIFixture {
    static let cases17: [String: LinuxUICase] = [
        "test_conversation_artifact_previews": { try $0.test_conversation_artifact_previews() },
        "test_codex_agent_image_published_during_active_turn": { try $0.test_codex_agent_image_published_during_active_turn() },
        "test_conversation_rejects_invalid_image_attachments": { try $0.test_conversation_rejects_invalid_image_attachments() },
        "test_conversation_shows_context_compaction": { try $0.test_conversation_shows_context_compaction() },
        "test_conversation_shows_mcp_and_dynamic_tool_activity": { try $0.test_conversation_shows_mcp_and_dynamic_tool_activity() },
        "test_conversation_follows_latest_streamed_messages": { try $0.test_conversation_follows_latest_streamed_messages() },
        "test_conversation_loads_newest_messages_before_older_history": { try $0.test_conversation_loads_newest_messages_before_older_history() },
        "test_claude_turn_progress_reaches_other_windows_mid_turn": { try $0.test_claude_turn_progress_reaches_other_windows_mid_turn() },
        "test_codex_turn_progress_reaches_other_windows_mid_turn": { try $0.test_codex_turn_progress_reaches_other_windows_mid_turn() },
        "test_claude_earlier_turn_tool_calls_render_inline": { try $0.test_claude_earlier_turn_tool_calls_render_inline() },
        "test_codex_earlier_turn_tool_calls_render_inline": { try $0.test_codex_earlier_turn_tool_calls_render_inline() },
        "test_claude_running_turn_shows_tool_calls_after_their_messages": { try $0.test_claude_running_turn_shows_tool_calls_after_their_messages() },
    ]
}
