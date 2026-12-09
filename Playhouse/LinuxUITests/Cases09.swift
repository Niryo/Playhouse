import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases09.swift.
extension LinuxUIFixture {
    // case-contract: test_standalone_chat_legacy_hidden_task_migrates | A standalone chat left in the store as a hidden board task is converted once into its own model: it keeps its ID so the existing conversation transcript stays attached, keeps its provider session, carries its in-flight turn state across with the status message and progress report that explain it, is removed from the board so it never lists or resolves as a task, and reopening the chat returns that same migrated chat rather than creating a second one.
    func test_standalone_chat_legacy_hidden_task_migrates() throws {
        let legacyID = try seedLegacyStandaloneChatTask()
        try launchApp(defaultParent: fixture.parent.path)

        // The board renders from its own task-store query, so this is where a leftover hidden
        // task would actually surface as a card.
        try assert((try? waitFor("task-card-\(legacyID)", timeout: .seconds(3))) == nil,
                   "A chat migrated off the board must not render as a card.")
        try assert(try tasksFromBoardList().isEmpty, "The migrated chat must no longer be a board task.")
        try assertCLIError(try runCLI(["task", "get", legacyID], expectedStatus: 3), code: "not_found")

        let opened = try cli(["chat", "open"])
        try assert(opened["id"] as? String == legacyID, "The migrated chat must keep its ID so its existing transcript stays attached: \(opened)")
        try assert(opened["claudeSessionID"] as? String == "legacy-chat-session", "The chat's provider session must survive migration.")
        // The turn state must arrive with its explanation, not just the raw status.
        try assert(opened["status"] as? String == "In Progress", "status: \(opened)")
        try assert(opened["statusMessage"] as? String == "Carried from the legacy chat task.", "statusMessage: \(opened)")
        try assert(opened["progressType"] as? String == "searching", "progressType: \(opened)")
        try assert(opened["progressLabel"] as? String == "Searching", "progressLabel: \(opened)")
        try assert(opened["progressDetail"] as? String == "Looking into volcanoes", "progressDetail: \(opened)")

        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar")
        try attach("Migrated standalone chat")

        let reopened = try cli(["chat", "open"])
        try assert(reopened["id"] as? String == legacyID, "Migration must run once, not create a second chat.")
    }

    // case-contract: test_standalone_chat_separate_model_and_pages_round_trip | A Chat entry at the top of the board's main sidebar, drawn like the plugin entries below it and replacing the header's Chat button, opens the standalone chat — its own model rather than a board task — in a sliding sidebar that never appears on the board, task commands cannot reach it by ID, and the bridge rejects any attempt to add a repository or worktree root to it. The GUI composer works without a configured repository parent and omits task status, repository controls, the Changes sidebar, and the no-repository-selected banner. Its CLI page close-turn signal keeps a continuing reply on the active page and starts a new titled page on a topic change, a completed turn's user and assistant messages persist onto the active page without leaking onto other pages, and pages are findable by search. Each page is also stored in a separate atomic JSON file in a discoverable archive directory; pages already present before file archiving are backfilled once, and each file tracks current metadata and messages. A turn that omits close-turn is tracked as missed, then a background low-effort Luna fallback rejects one malformed classification and retries, moves both messages to its correctly titled page, keeps page evaluation visually quiet while the primary answer remains usable, then updates the transcript separator with the title when classification completes; a following send waits for that decision, and preserves chronological order on a later append. An explicit page start during a pending fallback cancels its stale result, keeps the missed turn on its original page, and clears the warning. If all helper results are invalid, the pending decision remains durable, blocks the next provider send, and retries after the helper recovers; the UI keeps the unresolved state visually quiet and sends successfully once recovery completes. Earlier pages stay visible in the transcript after their page session rotates, and a board task conversation rejects a chat page as turn context. While a chat turn is held active, queuing a follow-up on the chat resolves the chat rather than a board task and the queued message can be removed, and selecting the provider the chat already uses returns the chat unchanged instead of failing. The chat's own turn state changes (In Progress, then Waiting Response) during a send, and it never renders as a card on the visible Kanban board in any state. A chat turn that ran close-turn gets no nudge, and a Codex chat turn that skipped it gets exactly one nudge through the shared recovery loop, asking for close-turn on its reply and never for a task outcome, because the chat has no board status; its developer instructions teach it that task language means Playhouse's own board and give it the Playhouse task CLI, and they never ask it to write the page title into its visible answer. Opening a board task while the chat sidebar is showing replaces it with that task's conversation view instead of showing both at once, and returning to the board reveals the chat sidebar again, with the chat's own model left untouched by the unrelated task. The visible chat panel opens to the right of the board sidebar at the sidebar's full height, starting just under the header, aligned with the top of the main sidebar, never covering the sidebar or the header, so they stay in place and in accessibility navigation while it is open; the Chat entry then shows as selected, the chat has no header, so no title, back or close button, and pressing the entry again hides the chat and deselects it, and pressing it once more shows the chat again; it raises the board's minimum width by the main sidebar's and the chat panel's widths, so the window grows to keep the shifted columns visible; it pushes the columns to the panel’s right edge; closing chat leaves the sidebar in place while the window keeps its grown width, and the columns center in the board, now wider than they are. Dragging the chat sidebar's right border resizes it, between a 320-point minimum and the larger of its default width and the screen width the main sidebar and the board's minimum width leave free; at that minimum the composer keeps inside the chat, its provider, model and send moving to a row under its actions, while a task's wider composer keeps them on the actions' row, and reopening the sidebar, even after an app relaunch, keeps the dragged width. The border's grab strip extends only out over the board, never over the transcript's scroller along its inner side, so pressing and dragging just inside the border leaves the width unchanged; hovering the border shows the left-right resize cursor, and hovering just inside it does not. While the edge moves, the chat keeps the width it was last laid out at, clipped to the panel, and its transcript reflows to the panel's width when the drag ends.
    func test_standalone_chat_separate_model_and_pages_round_trip() throws {
        let fixtureSource = codexFixture(named: "codex-fixture-success")
        try assert(FileManager.default.isExecutableFile(atPath: fixtureSource.path), "The prepared Codex fixture is missing or not executable.")
        // The `.hold-release` marker holds the one turn that needs it; a `-hold-release` name
        // would hold every later turn too, including the GUI send the classifier waits on.
        let chatFixtureExecutable = dataDirectory.appendingPathComponent("codex-fixture-chat-unique-turns-success")
        try copyFixtureFile(at: fixtureSource, to: chatFixtureExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chatFixtureExecutable.path)
        // Without the owner marker the app ignores this copy and falls back to the installed Codex CLI.
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        codexFixtureExecutable = chatFixtureExecutable.path
        try launchApp(defaultParent: fixture.parent.path)
        let chatEntry = try waitFor("chat-sidebar-button", timeout: .seconds(5))
        try assert(try query("chat-sidebar") == nil, "The chat sidebar should be closed by default.")

        // The Linux window opens wide enough for the open chat; narrow it to the macOS window's
        // default width, too narrow for the board beside the chat, so opening the chat has to grow it.
        let launchedWindow = try windowBounds()
        try command("/usr/bin/xdotool", ["windowsize", "--sync", try mainWindowID(), "1280", String(launchedWindow[3])], status: nil)
        try waitUntil(timeout: .seconds(5), "The window narrows to 1280 points.") { try windowBounds()[2] == 1280 }
        _ = try waitForStableFrame("column-review")
        let windowBeforeOpeningChat = try windowBounds()
        let headerBeforeOpeningChat = try waitFor("name:Kanban header")
        // Where `element` sits in the main window. A window grown to the screen's width can be moved
        // by the window manager to stay on screen, which macOS's never is, so places are compared
        // in the window rather than on the screen.
        func inWindow(_ element: AccessibleElement) throws -> [Int] {
            let window = try windowBounds()
            return [element.left - window[0], element.top - window[1], element.width, element.height]
        }
        let headerInWindowBeforeOpeningChat = try inWindow(headerBeforeOpeningChat)
        let sidebarBeforeOpeningChat = try waitFor("name:Kanban sidebar")
        let sidebarInWindowBeforeOpeningChat = try inWindow(sidebarBeforeOpeningChat)
        let backlogBeforeOpeningChat = try waitFor("column-backlog")
        // The Chat entry replaces the header's Chat button: the first row inside the main sidebar,
        // spanning its width like the plugin entries below it.
        try assert(chatEntry.left >= sidebarBeforeOpeningChat.left && chatEntry.right <= sidebarBeforeOpeningChat.right
                   && chatEntry.top >= sidebarBeforeOpeningChat.top && chatEntry.bottom <= sidebarBeforeOpeningChat.bottom,
                   "The Chat entry should sit inside the main sidebar: entry=\(chatEntry.bounds), sidebar=\(sidebarBeforeOpeningChat.bounds)")
        try assert(chatEntry.top - sidebarBeforeOpeningChat.top < 30, "The Chat entry should sit at the top of the sidebar: entry=\(chatEntry.bounds)")
        try assert(chatEntry.width > sidebarBeforeOpeningChat.width - 40, "The Chat entry should span the sidebar like a sidebar row: \(chatEntry.bounds)")
        try assert(chatEntry.name == "Chat", "The entry is named Chat: \(chatEntry.name)")
        try assert(chatEntry.value == "Hidden", "The Chat entry is not selected while the chat is hidden: \(String(describing: chatEntry.value))")
        try assert(try queryInside("name:Kanban header", id: "chat-sidebar-button").isEmpty, "The header no longer has a Chat button.")
        try attach("Board sidebar with its Chat entry", elementID: "name:Kanban sidebar")
        try attach("Chat entry at the top of the board sidebar")

        try click(chatEntry)
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "Opening chat should grow the window to fit the columns beside the chat.") {
            try windowBounds()[2] > windowBeforeOpeningChat[2] + 1
        }
        _ = try waitFor("column-review", timeout: .seconds(5))
        // Read the geometry once the slide-in and window growth have settled.
        try waitUntil(timeout: .seconds(5), "Growing the window should keep the rightmost board column fully inside the board viewport and window.") {
            guard let review = try query("column-review"), let viewport = try query("board-columns-scroll-view") else { return false }
            let window = try windowBounds()
            return review.width >= 260 && review.left >= viewport.left && review.right <= viewport.right && review.right <= window[0] + window[2]
        }
        let chatFrame = try waitForStableFrame("chat-sidebar")
        try assert(abs(chatFrame.top - sidebarBeforeOpeningChat.top) <= 1,
                   "The chat panel should begin at the top of the main sidebar, just under the header: chat=\(chatFrame.bounds), sidebar=\(sidebarBeforeOpeningChat.bounds)")
        try assert(chatFrame.top >= headerBeforeOpeningChat.bottom, "The chat panel should leave the header uncovered: chat=\(chatFrame.bounds), header=\(headerBeforeOpeningChat.bounds)")
        try assert(try query("board-title") != nil && query("name:Let the show begin.") != nil, "The board title and tagline should stay above the open chat.")
        // The header spans the window, so it widens as the window grows; its place and height stay.
        let headerWhileOpen = try waitFor("name:Kanban header")
        try assert(try inWindow(headerWhileOpen).prefix(2) == headerInWindowBeforeOpeningChat.prefix(2), "Opening chat should leave the header in place.")
        try assert(headerWhileOpen.height == headerBeforeOpeningChat.height, "Opening chat should leave the header's height unchanged.")
        let newTaskButton = try waitFor("new-task-button")
        try assert(newTaskButton.bottom <= chatFrame.top, "The header's New Task button should stay above the chat, uncovered: button=\(newTaskButton.bounds), chat=\(chatFrame.bounds)")
        try assert(abs(chatFrame.bottom - sidebarBeforeOpeningChat.bottom) <= 1, "The chat panel should extend to the bottom of the board content: chat=\(chatFrame.bounds), sidebar=\(sidebarBeforeOpeningChat.bounds)")
        try assert(chatFrame.left >= sidebarBeforeOpeningChat.right - 1, "The chat panel should open to the right of the board sidebar, never over it: chat=\(chatFrame.bounds), sidebar=\(sidebarBeforeOpeningChat.bounds)")
        try assert(chatFrame.left <= sidebarBeforeOpeningChat.right + 2, "The chat panel should start right at the sidebar's edge: chat=\(chatFrame.bounds)")
        try assert(try inWindow(waitFor("name:Kanban sidebar")) == sidebarInWindowBeforeOpeningChat, "Opening chat should leave the sidebar in place.")
        try assert(try query("name:Playhouse logo") != nil, "The uncovered logo should stay in accessibility navigation while chat is open.")
        try assert(try waitFor("chat-sidebar-button").bounds == chatEntry.bounds, "The Chat entry should stay in place in the sidebar while chat is open.")
        _ = try waitFor("chat-sidebar-button", timeout: .seconds(5)) { $0.value == "Shown" }
        try assert(try queryInside("chat-sidebar", id: "back-to-board-button").isEmpty, "The chat has no back button: the sidebar's Chat entry hides it.")
        try assert(try queryInside("chat-sidebar", id: "task-view-title").isEmpty, "The chat has no title header: the sidebar's Chat entry names it.")
        let backlogWhileChatOpen = try waitFor("column-backlog")
        try assert(backlogWhileChatOpen.left > backlogBeforeOpeningChat.left, "Opening chat should push the board columns to the right: \(backlogWhileChatOpen.bounds) vs \(backlogBeforeOpeningChat.bounds)")
        // The chat's slide-in offset unclips the containers around it, so GTK reports the panel's
        // accessible extent out to the board's right edge; the panel ends at its 1-point border,
        // where its resize handle's strip starts.
        let chatRight = try waitFor("chat-sidebar-resize-handle").left + 1
        try assert(abs(chatRight - chatFrame.left - 460) <= 2, "The open chat panel is 460 points wide: border at \(chatRight), chat \(chatFrame.bounds)")
        try assert(backlogWhileChatOpen.left >= chatRight, "The board columns should begin at or to the right of the chat panel: backlog \(backlogWhileChatOpen.bounds), chat border at \(chatRight)")
        let reviewColumn = try waitFor("column-review")
        let viewportWhileOpen = try waitFor("board-columns-scroll-view")
        let windowWhileOpen = try windowBounds()
        try assert(reviewColumn.width >= 260, "The review column should be fully visible rather than clipped by the scroll viewport.")
        try assert(reviewColumn.left >= viewportWhileOpen.left, "The review column should begin within the board viewport.")
        try assert(reviewColumn.right <= viewportWhileOpen.right, "The review column should end within the board viewport.")
        try assert(reviewColumn.right <= windowWhileOpen[0] + windowWhileOpen[2], "Growing the window should keep the rightmost board column inside the visible window.")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try assert(try query("task-status-message") == nil, "Standalone chat must not show task status.")
        try assert(try queryInside("chat-sidebar", id: "name:Backlog").isEmpty, "Standalone chat must not show a board status label.")
        try assert(try query("conversation-repository-search") == nil, "Standalone chat must not show repository controls.")
        try assert(try query("add-conversation-repository-button") == nil, "Standalone chat must not expose Add repository.")
        try assert(try queryAll("conversation-repository-badge-*").isEmpty, "Standalone chat must not show repository badges.")
        try assert(try query("workspace-changes-list") == nil, "Standalone chat must not mount the task Changes sidebar.")
        try assert(try query("workspace-changes-empty") == nil, "Standalone chat must not show task workspace changes.")
        // Anchor on the rendered placeholder first: while history loads neither it nor the
        // title exists, so an unanchored absence check would pass even without the fix.
        _ = try waitFor("empty-conversation", timeout: .seconds(10))
        try assert(try query("model-prompt") != nil, "The placeholder should keep its send-a-message prompt.")
        try assert(try query("empty-conversation-add-repository-button") == nil, "Standalone chat must not offer the add-repository +.")
        try assert(try query("empty-conversation-repository-title") == nil, "Standalone chat must not show the no-repository-selected banner.")
        try attach("Standalone chat sidebar opened")
        try attach("Chat under the header beside the board sidebar, with Chat selected, close up")

        // The Chat entry hides the chat and shows it again.
        try click(waitFor("chat-sidebar-button"))
        try waitForAbsence("chat-sidebar", timeout: .seconds(5))
        _ = try waitFor("chat-sidebar-button", timeout: .seconds(5)) { $0.value == "Hidden" }
        try assert(try inWindow(waitFor("name:Kanban sidebar")) == sidebarInWindowBeforeOpeningChat, "Hiding chat should leave the sidebar in place.")
        try attach("Chat hidden with the Chat entry deselected, close up", elementID: "name:Kanban sidebar")
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        _ = try waitFor("message-composer", timeout: .seconds(10))
        _ = try waitFor("chat-sidebar-button", timeout: .seconds(5)) { $0.value == "Shown" }

        // Dragging the sidebar's right border resizes it, within limits, and the width is remembered.
        _ = try waitFor("chat-sidebar-resize-handle", timeout: .seconds(5))
        // The handle's grab strip starts at the sidebar's 1-point border and extends out over the board.
        func chatWidth() throws -> Int {
            try waitFor("chat-sidebar-resize-handle").left + 1 - waitFor("chat-sidebar").left
        }
        // The reopened chat slides out from the sidebar's edge; read its width once the slide ends.
        _ = try waitForStableFrame("chat-sidebar-resize-handle")
        try assert(abs(try chatWidth() - 460) <= 2, "The resize handle is the sidebar's right border: \(try chatWidth())")
        let chatWidthBefore = try chatWidth()
        // The transcript's scroller runs along the border's inner side, so the grab strip must not reach inside the
        // chat: pressing there and dragging leaves the width alone (and the pointer is not a resize pointer).
        let chatTranscript = try unwrap(try queryInside("chat-sidebar", id: "conversation-scroll-view").first,
                                        "The chat transcript should be present beside its resize border.")
        let handle = try waitFor("chat-sidebar-resize-handle")
        try assert(handle.left >= chatTranscript.right - 1, "The resize strip must not overlap the transcript's scroller: handle=\(handle.bounds), transcript=\(chatTranscript.bounds)")
        let insideBorder = (handle.left - 5, handle.midY)
        try hover(handle)
        try waitUntil(timeout: .seconds(3), "Hovering the chat's border should show the resize cursor: \((try? systemCursorName()) ?? "")") {
            try cursorIsColumnResize()
        }
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(insideBorder.0), String(insideBorder.1)])
        try waitUntil(timeout: .seconds(3), "Just inside the border, over the transcript, the pointer is not a resize pointer: \((try? systemCursorName()) ?? "")") {
            try !cursorIsColumnResize()
        }
        try drag(from: insideBorder, to: (insideBorder.0 - 60, insideBorder.1), press: 0.2, hold: 0.3)
        Thread.sleep(forTimeInterval: 0.5)
        try assert(abs(try chatWidth() - chatWidthBefore) <= 1, "Dragging over the transcript's scroller must not resize the chat: \(try chatWidth())")
        // While the edge moves, the chat keeps the width it was last laid out at and the panel clips it; once a drag
        // ends, the transcript must have reflowed to the panel, ending the same distance from the border as before.
        func transcriptGapToBorder() throws -> Int? {
            guard let transcript = try queryInside("chat-sidebar", id: "conversation-scroll-view").first,
                  let border = try query("chat-sidebar-resize-handle") else { return nil }
            return border.left + 1 - transcript.right
        }
        let restingTranscriptGap = try unwrap(try transcriptGapToBorder(), "resting transcript gap")
        func chatContentFillsPanel() throws -> Bool {
            guard let gap = try transcriptGapToBorder() else { return false }
            return abs(gap - restingTranscriptGap) <= 2
        }
        try attach("Standalone chat keeps its width after a drag over the transcript scroller")
        func dragChatBorder(by dx: Int) throws {
            let border = try waitFor("chat-sidebar-resize-handle")
            // xdotool reads a negative coordinate as an option; X stops the pointer at the screen's edge anyway.
            try drag(from: (border.midX, border.midY), to: (max(1, border.midX + dx), border.midY), press: 0.2, hold: 0.3)
        }
        try dragChatBorder(by: -60)
        try waitUntil(timeout: .seconds(5), "Dragging left narrows the chat: \((try? chatWidth()) ?? 0)") {
            abs(try chatWidth() - (chatWidthBefore - 60)) <= 6
        }
        let chatNarrowed = try chatWidth()
        try attach("Standalone chat narrowed by dragging its right border")
        try dragChatBorder(by: -900)
        try waitUntil(timeout: .seconds(5), "The chat stops at its minimum width: \((try? chatWidth()) ?? 0)") { abs(try chatWidth() - 320) <= 3 }
        try waitUntil(timeout: .seconds(5), "The narrowed chat's transcript reflows to the panel once the drag ends: gap \(String(describing: try? transcriptGapToBorder())) vs \(restingTranscriptGap)") {
            try chatContentFillsPanel()
        }
        // Too narrow for one toolbar row, the composer moves its provider, model and send under its actions
        // instead of squeezing the model button's name a few letters to a line and widening the chat.
        let chatModelButton = try waitForStableFrame("model-picker-menu")
        let narrowAttach = try waitFor("composer-attach-button")
        try assert(chatModelButton.top >= narrowAttach.bottom, "At its minimum width the chat's model button sits on a row under the composer's actions: model=\(chatModelButton.bounds), attach=\(narrowAttach.bounds)")
        try assert(chatModelButton.height <= 40, "The model button's name wraps onto at most a second line: \(chatModelButton.bounds)")
        try assert(try waitFor("send-message-button").right <= waitFor("chat-sidebar-resize-handle").left + 1, "Send stays inside the chat panel.")
        try attach("Standalone chat at its minimum width with the composer's controls on their own row")
        try attach("Chat composer at its minimum width, close up", elementID: "message-composer")
        try dragChatBorder(by: chatNarrowed - 320)
        try waitUntil(timeout: .seconds(5), "Dragging right widens the chat again: \((try? chatWidth()) ?? 0)") { abs(try chatWidth() - chatNarrowed) <= 6 }
        // The chat widens only until it, the 217-point main sidebar and the board's 980-point minimum fill the screen,
        // and never below its 460-point default. The drag spans the whole screen so it reaches that limit on any screen size.
        let screenWidth = try displayWidth()
        let expectedMaximum = max(460, screenWidth - 980 - 217)
        try dragChatBorder(by: screenWidth)
        try waitUntil(timeout: .seconds(5), "Dragging far right stops at \(expectedMaximum) on a \(screenWidth)-point screen: \((try? chatWidth()) ?? 0)") {
            abs(try chatWidth() - expectedMaximum) <= 6
        }
        try waitUntil(timeout: .seconds(5), "The widened chat's transcript reflows to the panel once the drag ends: gap \(String(describing: try? transcriptGapToBorder()))") {
            try chatContentFillsPanel()
        }
        try dragChatBorder(by: chatNarrowed - expectedMaximum)
        try waitUntil(timeout: .seconds(5), "Dragging back narrows the chat again: \((try? chatWidth()) ?? 0)") { abs(try chatWidth() - chatNarrowed) <= 6 }
        try refreshStandaloneChatSidebar()
        try waitUntil(timeout: .seconds(5), "Reopening after a relaunch keeps the dragged width: \((try? chatWidth()) ?? 0)") {
            try query("chat-sidebar") != nil && abs(try chatWidth() - chatNarrowed) <= 6
        }
        try waitUntil(timeout: .seconds(5), "The reopened chat's transcript fills its remembered width: gap \(String(describing: try? transcriptGapToBorder()))") {
            try chatContentFillsPanel()
        }
        try attach("Standalone chat reopened at its dragged width with the transcript reflowed")
        // The rest of the case asserts exact header positions at the default width. Dragging to the far right clamps to the
        // cap, which is exactly the default when the screen has no spare width; a hand-measured drag would leave a fractional width.
        try dragChatBorder(by: screenWidth)
        try waitUntil(timeout: .seconds(5), "Dragging far right again stops at the cap: \((try? chatWidth()) ?? 0)") {
            abs(try chatWidth() - expectedMaximum) <= 6
        }

        try assert(try tasksFromBoardList().isEmpty, "The standalone chat must never appear on the board.")

        let coveringTask = try cli(["task", "create", "--title", "Covers standalone chat", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let coveringTaskID = try unwrap(coveringTask["id"] as? String, "covering task ID")
        _ = try waitFor("task-card-\(coveringTaskID.uppercased())", timeout: .seconds(10))
        try clickTaskCardTitle(taskID: coveringTaskID.uppercased())
        _ = try waitFor("task-view-title", timeout: .seconds(10))
        try assert(try query("chat-sidebar") == nil, "Entering a task must cover the standalone chat, not show both at once.")
        try attach("Task view covers standalone chat sidebar")
        // A task's wide composer keeps the provider, model and send on the actions' row.
        try waitUntil(timeout: .seconds(10), "The task view shows its composer.") {
            try query("composer-attach-button") != nil && query("model-picker-menu") != nil && query("send-message-button") != nil
        }
        let taskAttach = try waitForStableFrame("composer-attach-button")
        for control in ["model-picker-menu", "send-message-button"] {
            let frame = try waitFor(control)
            try assert(abs(frame.midY - taskAttach.midY) <= 2, "Where it fits, \(control) shares the composer's one toolbar row: \(frame.bounds), attach=\(taskAttach.bounds)")
        }

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))

        let opened = try cli(["chat", "open"])
        let chatTaskID = try unwrap(opened["id"] as? String, "chat ID")
        try assert(opened["title"] as? String == "Chat", "The chat is titled Chat: \(opened)")
        try assert((opened["repositoryWorktrees"] as? [Any])?.count == 0, "The chat has no repositories: \(opened)")

        // The chat is its own model, not a task, so task commands cannot reach it by ID.
        try assertCLIError(try runCLI(["task", "get", chatTaskID], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["task", "move", chatTaskID, "Done"], expectedStatus: 3), code: "not_found")

        let kyoto = try unwrap(try cli(["chat", "page", "new", "--title", "Trip to Kyoto"])["page"] as? [String: Any], "Kyoto page")
        let continued = try unwrap(try cli(["chat", "page", "close-turn", chatTaskID, "--continues", "true"])["page"] as? [String: Any], "continued page")
        try assert(continued["id"] as? String == kyoto["id"] as? String, "Continuing must append to the already-active page.")
        let recipes = try unwrap(
            try cli(["chat", "page", "close-turn", chatTaskID, "--continues", "false", "--new-title", "Dinner recipes"])["page"] as? [String: Any],
            "recipes page")
        try assert(recipes["id"] as? String != kyoto["id"] as? String, "A topic change must start a new page.")
        _ = try runCLI(["chat", "page", "close-turn", chatTaskID, "--continues", "false"], expectedStatus: 2)

        let pageListing = try cli(["chat", "page", "list"])
        let archiveDirectory = URL(fileURLWithPath: try unwrap(pageListing["archiveDirectory"] as? String, "archive directory"))
        try assert(archiveDirectory.standardizedFileURL == dataDirectory.appendingPathComponent("StandaloneChat-Pages", isDirectory: true).standardizedFileURL,
                   "The page archive lives in the data directory: \(archiveDirectory.path)")
        let kyotoID = try unwrap(kyoto["id"] as? String, "Kyoto ID")
        let recipesID = try unwrap(recipes["id"] as? String, "recipes ID")
        let kyotoFile = archiveDirectory.appendingPathComponent("\(kyotoID).json")
        let recipesFile = archiveDirectory.appendingPathComponent("\(recipesID).json")
        try assert(kyotoFile != recipesFile, "Each page must have its own filesystem file.")
        try assert(FileManager.default.fileExists(atPath: kyotoFile.path), "The Kyoto page has its file")
        try assert(FileManager.default.fileExists(atPath: recipesFile.path), "The recipes page has its file")
        // Recreate the pre-archive database state so opening the manager proves
        // it backfills pages that existed before the one-time file migration.
        // The image has no sqlite3 shell; Python's sqlite3 module runs the same statement on the store.
        try command("/usr/bin/python3", ["-c", "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2]); c.commit(); c.close()",
                                         dataDirectory.appendingPathComponent("StandaloneChat-v1.sqlite").path,
                                         "DELETE FROM chat_archive_migrations WHERE version = 1;"])
        try FileManager.default.removeItem(at: kyotoFile)
        _ = try runCLI(["chat", "page", "list"])
        try assert(FileManager.default.fileExists(atPath: kyotoFile.path), "Opening a pre-archive database should backfill missing page files once.")
        let matches = try unwrap(try cli(["chat", "page", "search", "Kyoto"])["matches"] as? [[String: Any]], "search matches")
        try assert(matches.contains { (($0["page"] as? [String: Any])?["id"] as? String) == kyotoID },
                   "Searching the old page's title should find it even after a newer page is active.")

        // Drive one real provider turn and verify the user/assistant text actually lands on
        // the active page via chat page read, and does not leak onto an unrelated page.
        let holdMarker = URL(fileURLWithPath: chatFixtureExecutable.path + ".hold-release")
        let activeMarker = URL(fileURLWithPath: chatFixtureExecutable.path + ".turn-active")
        let releaseMarker = URL(fileURLWithPath: chatFixtureExecutable.path + ".turn-release")
        try Data().write(to: holdMarker)
        try? FileManager.default.removeItem(at: activeMarker)
        try? FileManager.default.removeItem(at: releaseMarker)

        let sendProcess = Process()
        sendProcess.executableURL = URL(fileURLWithPath: cliPath)
        sendProcess.arguments = ["conversation", "send", chatTaskID, "--message", "What's a good side dish?"]
        var sendEnvironment = baseEnvironment()
        sendEnvironment["PLAYHOUSE_WORKTREE_LABEL"] = "Playhouse UI Test Worktree"
        sendEnvironment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = chatFixtureExecutable.path
        sendProcess.environment = sendEnvironment
        sendProcess.standardOutput = FileHandle.nullDevice
        sendProcess.standardError = FileHandle.nullDevice
        try sendProcess.run()
        defer {
            if sendProcess.isRunning {
                try? "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
                sendProcess.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: activeMarker)
            try? FileManager.default.removeItem(at: releaseMarker)
        }
        try waitUntil(timeout: .seconds(10), "The fixture should hold the standalone chat turn open for a close-turn report.") {
            FileManager.default.fileExists(atPath: activeMarker.path)
        }
        // Queuing is a conversation action, so it must resolve the chat rather than look for a
        // board task. The turn is held active here, which is exactly when a follow-up queues.
        let queuedInChat = try cli(["conversation", "queue", chatTaskID, "--message", "Queue this for after the chat turn."])
        try assert(queuedInChat["text"] as? String == "Queue this for after the chat turn.", "The queued text: \(queuedInChat)")
        try assert(queuedInChat["taskID"] as? String == chatTaskID, "The queued message belongs to the chat: \(queuedInChat)")
        _ = try runCLI(["conversation", "queue-remove", chatTaskID, try unwrap(queuedInChat["id"] as? String, "queued ID")])
        // Selecting the provider the chat already uses is a no-op that must return the chat.
        let unchangedProvider = try cli(["conversation", "provider", chatTaskID, "set", "codex"])
        try assert(unchangedProvider["id"] as? String == chatTaskID, "The provider no-op returns the chat: \(unchangedProvider)")
        try assert(unchangedProvider["conversationProvider"] as? String == "codex", "The chat keeps Codex: \(unchangedProvider)")
        _ = try runCLI(["chat", "page", "close-turn", chatTaskID, "--continues", "true"])
        try "Release the completed fixture turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
        sendProcess.waitUntilExit()
        try assert(sendProcess.terminationStatus == 0, "The standalone chat turn should complete successfully.")
        try? FileManager.default.removeItem(at: holdMarker)

        // A send moves the chat's own turn state away from Backlog (In Progress, then Waiting
        // Response). The chat is no longer a BoardTask at all, so confirm the rendered board still
        // has no card for it in that state.
        try assert(try query("task-card-\(chatTaskID)") == nil && query("task-card-\(chatTaskID.uppercased())") == nil,
                   "The standalone chat must never render as a card on the visible Kanban board.")

        // A chat turn that ran close-turn is settled, so no nudge follows it.
        let chatFixtureHistory = fixtureHistory(chatFixtureExecutable)
        let chatFixtureTurns = fixtureHistoryTurns(chatFixtureExecutable)
        try assert(!chatFixtureTurns.isEmpty, "The chat fixture should have recorded its turns.")
        try assert(!chatFixtureTurns.contains { (($0["userMessage"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:") },
                   "A standalone chat turn that ran close-turn must not get a nudge.")
        // The chat must know it is Playhouse's own chat and own the board through the CLI,
        // instead of reaching for an unrelated task tool that the user can never see.
        let chatInstructions = (chatFixtureHistory["threadStartDeveloperInstructions"] as? String) ?? ""
        try assert(chatInstructions.contains("task create"), "The chat must be taught the Playhouse task CLI.")
        try assert(chatInstructions.contains("they always mean Playhouse"), "Task language means Playhouse")
        try assert(chatInstructions.contains("`task create` requires --prompt"), "The chat must create tasks with a full description.")
        // Its capabilities come from the CLI's own help, never from a copied command list that
        // drifts from the CLI, and it may call something impossible only after checking help.
        try assert(chatInstructions.contains("\(cliPath)' help --for chat"), "The chat must be sent to the CLI's own help.")
        try assert(chatInstructions.contains("Say that something isn't possible only after its help shows no command for it."), "Help before impossible")
        try assert(!chatInstructions.contains("task create --title \"<title>\""), "No copied command list")
        try assert(!chatInstructions.contains("say so plainly"), "No old wording")
        try assert(chatInstructions.contains("Never start, move or schedule a task unless the user asks you to"), "No unrequested task actions")
        try assert(chatInstructions.contains("Before you delete anything, such as a task, skill, rule or MCP server, confirm with the user."), "Confirm deletes")
        // Page titles reach the user as transcript separators, parsed from close-turn.
        try assert(chatInstructions.contains("never write the page name"), "The page name stays out of the answer")
        try assert(!chatInstructions.contains("Page: <current page title>"), "No page line in the answer")

        let recipesArchive = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: recipesFile)) as? [String: Any], "recipes archive")
        try assert((recipesArchive["page"] as? [String: Any])?["title"] as? String == "Dinner recipes", "The archive keeps the page's title")
        let archivedRecipes = recipesArchive["messages"] as? [[String: Any]] ?? []
        try assert(archivedRecipes.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == "What's a good side dish?" },
                   "The completed user turn should be written to its page file before any later page read.")
        let recipesRead = try cli(["chat", "page", "read", recipesID])
        let recipesMessages = recipesRead["messages"] as? [[String: Any]] ?? []
        try assert(recipesMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == "What's a good side dish?" },
                   "The user's message should be persisted on the page the agent's close-turn call selected.")
        try assert(recipesMessages.contains { ($0["role"] as? String) == "assistant" && !(($0["text"] as? String) ?? "").isEmpty },
                   "The assistant's reply should also be persisted on that page.")
        try assert(recipesRead["filePath"] as? String == recipesFile.path, "The read reports the page's file: \(String(describing: recipesRead["filePath"]))")
        try assert(archivedRecipes.compactMap { $0["text"] as? String } == recipesMessages.compactMap { $0["text"] as? String },
                   "The page file should stay synchronized with its persisted transcript.")
        let kyotoMessages = try cli(["chat", "page", "read", kyotoID])["messages"] as? [[String: Any]] ?? []
        try assert(kyotoMessages.isEmpty, "Messages from the recipes turn must not leak onto an unrelated page.")

        let compliantStatus = try cli(["chat", "status"])
        try assert(compliantStatus["missedPreviousPageSignal"] as? Bool == false, "A turn that called close-turn must not be flagged as missed.")

        try assertCLIError(try runCLI(["task", "repository", "add", chatTaskID, "--repo", fixture.primary.path], expectedStatus: 2), code: "invalid_argument")
        _ = try runCLI(["settings", "clear-parent"])
        try assert(try cli(["settings", "get"])["defaultParentFolder"] as? String == nil, "The parent folder is cleared")

        // Exercise the actual sidebar composer without a default repository root. The
        // background fallback must update the visible page title after the GUI send returns.
        try? FileManager.default.removeItem(at: activeMarker)
        try? FileManager.default.removeItem(at: releaseMarker)
        let classifierHold = URL(fileURLWithPath: chatFixtureExecutable.path + ".hold-classifier")
        let classifierActive = URL(fileURLWithPath: chatFixtureExecutable.path + ".classifier-active")
        let classifierRelease = URL(fileURLWithPath: chatFixtureExecutable.path + ".classifier-release")
        try Data().write(to: classifierHold)
        try typeIntoField("message-composer", text: "Tell me about Saturn's rings")
        try assert(try waitFor("send-message-button").enabled, "Standalone chat should send without a configured repository root.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The fallback classifier should run after the primary answer and be held independently.") {
            FileManager.default.fileExists(atPath: classifierActive.path)
        }
        // The same shared recovery loop nudges a Codex chat turn that skipped close-turn: once,
        // for the page signal, never for a task outcome.
        let codexNudges = fixtureHistoryTurns(chatFixtureExecutable).compactMap { $0["userMessage"] as? String }
            .filter { $0.lowercased().contains("playhouse internal outcome nudge:") }
        try assert(codexNudges.count == 1, "A Codex chat turn that skipped close-turn gets exactly one nudge: \(codexNudges.count)")
        try assert(codexNudges.first?.contains("chat page close-turn \(chatTaskID)") == true, "The nudge asks for close-turn on the chat")
        try assert(!(codexNudges.first?.contains("task outcome") ?? true), "The nudge never asks for a task outcome")
        try assertAutomaticMessageBubble(taskID: chatTaskID, containing: "This is the only reminder for that reply.")
        try assert(try query("codex-chat-error") == nil, "The Codex chat nudge turn completes without an error.")
        try assert(try query("chat-active-page-title") == nil, "Page titles should appear in transcript separators, not the header.")
        try assert(try query("chat-missed-page-signal-notice") == nil, "Page evaluation should stay visually quiet while pending.")
        try assert(try descendants(ofRole: "progress bar", inside: "chat-sidebar").isEmpty, "Page evaluation should not show a loader in the chat sidebar.")
        try waitUntil(timeout: .seconds(10), "The primary answer should render before the background classifier is released.") {
            try transcriptMessage("Answers received: Blue / fixture-secret.") != nil
        }
        try waitUntil(timeout: .seconds(10), "The background classifier must not keep the chat turn running.") { try noTurnIsRunning() }
        // The chat starts under the header, so the separator can sit above the transcript's viewport: scroll to it.
        try assert(try transcriptScan { chatPageSeparatorIsVisible("Dinner recipes") },
                   "The current title should remain in its transcript separator until classification completes.")
        try typeIntoField("message-composer", text: "One more thought about Saturn")
        try click(waitFor("send-message-button"))
        Thread.sleep(forTimeInterval: 3)
        try assert(fixtureTurnCount(chatFixtureExecutable, containing: "One more thought about Saturn") == 0,
                   "A new send should queue behind the held fallback decision.")
        try Data("Release classifier.\n".utf8).write(to: classifierRelease)
        let movedMessages = ["Tell me about Saturn's rings", "Answers received: Blue / fixture-secret.",
                             "One more thought about Saturn", "Answers received: Blue / fixture-secret."]
        try waitUntil(timeout: .seconds(30), "The background fallback should update the active page title and clear the missed-signal warning: \((try? cli(["chat", "status"])) ?? [:])") {
            guard let status = try? cli(["chat", "status"]),
                  status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any],
                  page["title"] as? String == "Saturn Rings",
                  let pageID = page["id"] as? String,
                  let messages = (try? cli(["chat", "page", "read", pageID]))?["messages"] as? [[String: Any]] else { return false }
            return chatPageSeparatorIsVisible("Saturn Rings") && messages.compactMap { $0["text"] as? String } == movedMessages
        }
        try assert(try query("chat-active-page-title") == nil, "The page title should remain in the transcript, not the header.")
        try assert(try query("chat-missed-page-signal-notice") == nil, "The warning should disappear after the fallback persists its result.")
        let fallbackPage = try unwrap(try cli(["chat", "status"])["activePage"] as? [String: Any], "fallback page")
        let fallbackPageID = try unwrap(fallbackPage["id"] as? String, "fallback page ID")
        let fallbackMessages = try cli(["chat", "page", "read", fallbackPageID])["messages"] as? [[String: Any]] ?? []
        try assert(fallbackMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String) == "Tell me about Saturn's rings" },
                   "The fallback-classified turn's messages should be moved onto its new page.")
        try assert(fallbackMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "Answers received: Blue / fixture-secret." },
                   "The assistant reply must move with its user message onto the new page.")
        let priorPageMessages = try cli(["chat", "page", "read", recipesID])["messages"] as? [[String: Any]] ?? []
        // The fixture answers every turn with the same text, so the moved turn is identified
        // by its turn ID: none of its messages, user or assistant, may remain on the prior page.
        let movedTurnID = try unwrap(
            fallbackMessages.first { ($0["role"] as? String) == "user" && ($0["text"] as? String) == "Tell me about Saturn's rings" }?["turnID"] as? String,
            "moved turn ID")
        try assert(!priorPageMessages.contains { ($0["turnID"] as? String) == movedTurnID },
                   "The fallback-classified turn must not remain duplicated on the prior page.")

        // A later turn was queued while the first fallback was held; both turns must
        // now appear in order on the fallback-selected page.
        let orderedMessages = try cli(["chat", "page", "read", fallbackPageID])["messages"] as? [[String: Any]] ?? []
        try assert(orderedMessages.map { $0["text"] as? String } == movedMessages,
                   "A later appended turn must follow the moved messages in chronological order.")
        let classifierTurns = fixtureHistoryTurns(chatFixtureExecutable).filter {
            ($0["userMessage"] as? String)?.hasPrefix("Classify the latest user message for Playhouse's continuous chat page index.") == true
        }
        try assert(classifierTurns.count == 3, "The fallback should reject one malformed result, retry once, then classify the later turn: \(classifierTurns.count)")
        let classifierTurn = try unwrap(classifierTurns.last, "classifier turn")
        try assert(classifierTurn["modelID"] as? String == "gpt-6-luna", "The Codex fallback should use Luna: \(String(describing: classifierTurn["modelID"]))")
        try assert(classifierTurn["reasoningEffort"] as? String == "low", "The background classifier should use low effort.")

        // An explicit page start supersedes a held classifier. Reopen the sidebar
        // to refresh its persisted status, then ensure the late result stays stale.
        try? FileManager.default.removeItem(at: classifierActive)
        try? FileManager.default.removeItem(at: classifierRelease)
        // Hold only Neptune's classifier: a generic hold is taken by whichever classifier runs
        // next, which can be the previous turn's still-running decision.
        try Data().write(to: URL(fileURLWithPath: chatFixtureExecutable.path + ".hold-neptune-classifier"))
        try typeIntoField("message-composer", text: "Tell me about Neptune")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The Neptune classifier is held") { FileManager.default.fileExists(atPath: classifierActive.path) }
        let explicitPage = try unwrap(try cli(["chat", "page", "new", "--title", "Explicit topic"])["page"] as? [String: Any], "explicit page")
        try refreshStandaloneChatSidebar()
        // A page's title separator is drawn before its first message, so the new page shows
        // once a turn lands on it (asserted after the Mars send below).
        try assert(try query("chat-missed-page-signal-notice") == nil, "No missed-signal notice after the explicit page")
        try Data("Release classifier.\n".utf8).write(to: classifierRelease)
        try waitUntil(timeout: .seconds(30), "The late classifier must not replace the explicit page.") {
            ((try? cli(["chat", "status"]))?["activePage"] as? [String: Any])?["id"] as? String == explicitPage["id"] as? String
        }
        let explicitMessages = try cli(["chat", "page", "read", try unwrap(explicitPage["id"] as? String, "explicit ID")])["messages"] as? [[String: Any]] ?? []
        try assert(explicitMessages.isEmpty, "The explicit page starts empty")
        let oldPageMessages = try cli(["chat", "page", "read", fallbackPageID])["messages"] as? [[String: Any]] ?? []
        try assert(oldPageMessages.contains { ($0["text"] as? String) == "Tell me about Neptune" }, "Neptune stays on its original page")
        try assert(oldPageMessages.contains { ($0["role"] as? String) == "assistant" && ($0["text"] as? String) == "Answers received: Blue / fixture-secret." },
                   "Its answer stays too")

        let classifierFailure = URL(fileURLWithPath: chatFixtureExecutable.path + ".fail-classifier")
        try Data().write(to: classifierFailure)
        // The pointer's path from the board's Chat entry to the composer can cross the page labels'
        // handle, sliding the labels out and reflowing the composer under the click; rest on the
        // composer until the labels fold back and it stops moving.
        try hover(waitFor("message-composer"))
        try waitUntil(timeout: .seconds(5), "The page labels fold once the pointer rests on the composer.") {
            (try query("chat-page-anchors-handle"))?.value != "open"
        }
        _ = try waitForStableFrame("message-composer")
        try typeIntoField("message-composer", text: "Tell me about Mars")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "Malformed helper results should keep the pending decision visible and durable.") {
            (try? cli(["chat", "status"]))?["missedPreviousPageSignal"] as? Bool == true
        }
        try waitUntil(timeout: .seconds(10), "The explicit page's title should appear with its first message.") { chatPageSeparatorIsVisible("Explicit topic") }
        try assert(try query("chat-active-page-title") == nil, "Unresolved classification should not add a page title to the header.")
        try assert(try query("chat-missed-page-signal-notice") == nil, "Unresolved classification should remain visually quiet.")
        try assert(try descendants(ofRole: "progress bar", inside: "chat-sidebar").isEmpty, "Unresolved classification should not show a loader.")
        try waitUntil(timeout: .seconds(10), "The Mars turn should finish before the next send.") { try noTurnIsRunning() }
        try typeIntoField("message-composer", text: "Do not overtake Mars")
        try click(waitFor("send-message-button"))
        _ = try waitFor("codex-chat-error", timeout: .seconds(15))
        try assert(!fixtureHistoryTurns(chatFixtureExecutable).contains { ($0["userMessage"] as? String) == "Do not overtake Mars" },
                   "The blocked follow-up must not reach the provider.")
        try FileManager.default.removeItem(at: classifierFailure)
        _ = try runCLI(["chat", "status"])
        let retryStatus = try cli(["chat", "status"])
        try assert(!(retryStatus["missedPreviousPageSignal"] as? Bool ?? true), "The decision recovers once the helper does")
        try assert((retryStatus["activePage"] as? [String: Any])?["title"] as? String == "Mars", "The recovered decision titles Mars: \(retryStatus)")
        try refreshStandaloneChatSidebar()
        try waitUntil(timeout: .seconds(10), "The Mars separator shows") { chatPageSeparatorIsVisible("Mars") }
        try assert(try query("chat-active-page-title") == nil, "The resolved title should remain in the transcript, not the header.")
        try assert(try query("chat-missed-page-signal-notice") == nil, "No missed-signal notice after recovery")
        // The composer was just reopened after a relaunch: its draft is replaced.
        try replaceText(in: waitFor("message-composer"), with: "Another thought about Mars")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "A new send should work once the pending page decision has recovered.") {
            guard let status = try? cli(["chat", "status"]),
                  status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any],
                  page["title"] as? String == "Mars",
                  let pageID = page["id"] as? String,
                  let messages = (try? cli(["chat", "page", "read", pageID]))?["messages"] as? [[String: Any]] else { return false }
            return messages.contains { ($0["text"] as? String) == "Another thought about Mars" }
        }

        // Page sessions rotate, so earlier pages must stay visible rather than disappearing.
        // Fast strides, as Cases18 reveals a reopened transcript since its paging change.
        try assert(try revealWholeTranscript(clicks: 40, timeout: .seconds(150)), "The reopened chat should load its earlier pages as the reader scrolls up.")
        // Earlier pages render only near the viewport, so scroll to them as a reader would.
        try assert(try transcriptScan { chatPageSeparatorIsVisible("Dinner recipes") }, "An earlier page stays visible after its session rotated.")
        try assert(try scrollTranscriptUntilExists("user-message-*", containing: "What's a good side dish?") != nil,
                   "An earlier page keeps its messages in the chat transcript.")
        let boardTask = try unwrap(try cli(["task", "create", "--title", "Context page rejection", "--prompt", "Fixture task description."])["id"] as? String, "board task")
        let activePageID = try unwrap((try cli(["chat", "status"])["activePage"] as? [String: Any])?["id"] as? String, "active page ID")
        try assertCLIError(try runCLI(["conversation", "send", boardTask, "--message", "Hello", "--context-page", activePageID], expectedStatus: 2),
                           code: "invalid_argument")

        // The relaunched window opens at Linux's 1680-point default; the chat, reopened at the width
        // dragged to its cap, grew it past that to fit the board beside it.
        let grownWindowWidth = try windowBounds()[2]
        try assert(grownWindowWidth > 1680, "The reopened chat at its widest grows the relaunched window past its default width: \(grownWindowWidth)")
        // The chat has no back button; the sidebar's Chat entry hides it.
        try click(waitFor("chat-sidebar-button"))
        try waitForAbsence("chat-sidebar", timeout: .seconds(5))
        _ = try waitFor("chat-sidebar-button", timeout: .seconds(5)) { $0.value == "Hidden" }
        // As before the board sidebar existed, the window keeps the width it grew to.
        try assert(try windowBounds()[2] == grownWindowWidth && grownWindowWidth > windowBeforeOpeningChat[2] + 1,
                   "Closing chat should keep the window's grown width: \(try windowBounds()[2]) vs \(grownWindowWidth)")
        let headerAfterClosing = try waitFor("name:Kanban header")
        try assert(try inWindow(headerAfterClosing).prefix(2) == headerInWindowBeforeOpeningChat.prefix(2),
                   "Closing chat should leave the logo header in place: \(headerAfterClosing.bounds) vs \(headerBeforeOpeningChat.bounds), window \(try windowBounds())")
        try assert(headerAfterClosing.height == headerBeforeOpeningChat.height, "Closing chat should leave the logo header's height unchanged.")
        _ = try waitFor("name:Kanban sidebar", timeout: .seconds(5))
        try assert(try query("name:Playhouse logo") != nil, "Closing chat should keep the logo in accessibility navigation.")
        // The sidebar's frame keeps settling for a moment after the chat slides away.
        try waitUntil(timeout: .seconds(5), "Closing chat should leave the sidebar in its original position.") {
            try query("name:Kanban sidebar").map(inWindow) == sidebarInWindowBeforeOpeningChat
        }
        // The kept width leaves the board wider than its columns, so they center in it
        // rather than return to their original x beside the sidebar.
        try assert(try waitFor("board-columns-scroll-view").width > 948 + 100,
                   "The kept width should leave the board wider than its columns and margins: board=\(try waitFor("board-columns-scroll-view").bounds).")
        try waitUntil(timeout: .seconds(5), "Closing chat should center the board columns in the wider board.") {
            guard let backlog = try query("column-backlog"), let review = try query("column-review"),
                  let viewport = try query("board-columns-scroll-view") else { return false }
            let leadingGap = backlog.left - viewport.left
            let trailingGap = viewport.right - review.right
            return backlog.left < backlogWhileChatOpen.left - 1 && leadingGap > 31 + 40 && abs(leadingGap - trailingGap) <= 4
        }
        try attach("Board columns centered below the header after closing chat")
    }

    /// The X screen's width, which the chat's widest width leaves room for.
    func displayWidth() throws -> Int {
        let words = String(decoding: try command("/usr/bin/xdotool", ["getdisplaygeometry"]), as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        return try unwrap(words.first, "display width")
    }
}

extension LinuxUIFixture {
    static let cases09: [String: LinuxUICase] = [
        "test_standalone_chat_legacy_hidden_task_migrates": { try $0.test_standalone_chat_legacy_hidden_task_migrates() },
        "test_standalone_chat_separate_model_and_pages_round_trip": { try $0.test_standalone_chat_separate_model_and_pages_round_trip() },
    ]
}
