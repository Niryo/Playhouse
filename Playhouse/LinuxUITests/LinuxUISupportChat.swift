import Foundation

/// Linux versions of the macOS suite's standalone chat helpers (PlayhouseUITestSupport02/03).
extension LinuxUIFixture {
    /// Seeds a standalone chat stored as a hidden board task, as before the split, with the
    /// task-store seeder `scripts/seed-legacy-standalone-chat-task.swift`.
    func seedLegacyStandaloneChatTask(sessionID: String = "legacy-chat-session") throws -> String {
        let executable = dataDirectory.appendingPathComponent("seed-legacy-standalone-chat-task").path
        if !FileManager.default.isExecutableFile(atPath: executable) {
            let repository = URL(fileURLWithPath: scripts).deletingLastPathComponent().deletingLastPathComponent()
            try command("/usr/bin/env", [
                "swiftc", "-parse-as-library", "-swift-version", "5", "-O",
                "-I", repository.appendingPathComponent("Vendor/GRDB.swift/Sources/GRDBSQLite").path,
                repository.appendingPathComponent("scripts/task-store-seeding.swift").path,
                repository.appendingPathComponent("scripts/seed-legacy-standalone-chat-task.swift").path,
                "-o", executable,
            ])
        }
        // The seeder writes into the store a Playhouse process has opened. Listing tasks with
        // none stored yet migrates nothing.
        _ = try runCLI(["task", "list"])
        let output = String(decoding: try command(executable, [dataDirectory.path, sessionID]), as: UTF8.self)
        guard let id = output.split(whereSeparator: \.isNewline).last.map(String.init) else {
            throw LinuxUITestFailure(message: "The legacy hidden chat task should be seeded: \(output)")
        }
        return id
    }

    /// Hides the chat with its board entry, relaunches the app and shows the chat again, as
    /// the macOS `refreshStandaloneChatSidebar`.
    func refreshStandaloneChatSidebar() throws {
        try click(waitFor("chat-sidebar-button", timeout: .seconds(5)))
        try waitForAbsence("chat-sidebar", timeout: .seconds(5))
        try relaunchApp()
        try click(waitFor("chat-sidebar-button", timeout: .seconds(5)))
        _ = try waitFor("chat-sidebar")
        try waitForConversationLoad()
        // The chat slides out from the sidebar's edge; callers click its composer next.
        _ = try waitFor("message-composer")
    }

    /// Opens the chat sidebar from the board's Chat entry.
    func openStandaloneChatSidebar() throws {
        try click(waitFor("chat-sidebar-button", timeout: .seconds(5)))
        _ = try waitFor("chat-sidebar")
    }

    /// Whether a chat page separator titled `title` is visible in the chat transcript.
    func chatPageSeparatorIsVisible(_ title: String) -> Bool {
        ((try? queryAll("chat-page-separator")) ?? []).contains { $0.label == title || $0.value == title }
    }

    /// The fixture's recorded turns, without the background page classifier's.
    func fixtureTurnCount(_ executable: URL, containing text: String) -> Int {
        fixtureHistoryTurns(executable).filter {
            let prompt = ($0["userText"] ?? $0["userMessage"]) as? String ?? ""
            return prompt.contains(text) && !prompt.hasPrefix("Classify the latest user message")
        }.count
    }

    func fixtureHistory(_ executable: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: executable.path + ".history")),
              let history = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return history
    }

    func fixtureHistoryTurns(_ executable: URL) -> [[String: Any]] {
        fixtureHistory(executable)["turns"] as? [[String: Any]] ?? []
    }

    /// Clicks the field, selects its text and types `text` in its place, as the macOS
    /// `typeIntoField` on an empty composer.
    func typeIntoField(_ id: String, text: String) throws {
        let field = try waitFor(id)
        try click(field)
        try type(text)
    }

    /// The transcript bubble whose text contains `text` (a message's accessible label is its text).
    func transcriptMessage(_ text: String) throws -> AccessibleElement? {
        let messages = try queryAll("user-message-*", containing: text) + queryAll("assistant-message-*", containing: text)
            + queryAll("playhouse-message-*", containing: text)
        return messages.first
    }

    /// Every transcript message bubble whose text contains `text`, top to bottom (macOS reads them
    /// as groups labeled with their text).
    func transcriptBubbles(containing text: String) throws -> [AccessibleElement] {
        let bubbles = try queryAll("user-message-*", containing: text) + queryAll("assistant-message-*", containing: text)
            + queryAll("playhouse-message-*", containing: text).filter { !($0.id ?? "").hasPrefix("playhouse-message-label-") }
        return bubbles.sorted { $0.top < $1.top }
    }

    /// Whether the rendered transcript shows `text` anywhere (the scroll view's text is all its
    /// descendants' text).
    func transcriptContains(_ text: String) -> Bool {
        ((try? queryAll("conversation-scroll-view")) ?? []).contains { ($0.text ?? "").contains(text) || $0.name.contains(text) }
    }

    /// Asserts the history's latest user-side message containing `text` renders as an
    /// automatic message from `sender`, not as the user's own bubble.
    @discardableResult
    func assertAutomaticMessageBubble(taskID: String, containing text: String, sender: String = "Playhouse") throws -> AccessibleElement {
        let history = try cli(["conversation", "history", taskID])
        let messages = history["messages"] as? [[String: Any]] ?? []
        guard let sent = messages.last(where: { ($0["role"] as? String) == "user" && (($0["text"] as? String) ?? "").contains(text) }),
              let id = sent["id"] as? String else {
            throw LinuxUITestFailure(message: "History should hold the Playhouse-sent message containing: \(text)")
        }
        let bubble = try waitFor("playhouse-message-\(id)")
        let label = try waitFor("playhouse-message-label-\(id)", timeout: .seconds(5))
        try assert(label.label.contains("Automatic message from \(sender)") || (label.value ?? "").contains("Automatic message from \(sender)"),
                   "The label says the message is automatic from \(sender): \(label.label)")
        try assert(try query("user-message-\(id)") == nil, "An automatic message is not rendered as the user's own bubble.")
        return bubble
    }

    /// Scrolls the transcript up until every message is rendered, as the macOS `revealWholeTranscript`:
    /// the transcript's value reads "<rendered> <total>".
    @discardableResult
    func revealWholeTranscript(timeout: Duration = .seconds(20)) throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        func counts() -> [Int] {
            ((try? query("conversation-scroll-view"))??.value ?? "").split(separator: " ").compactMap { Int($0) }
        }
        while ContinuousClock.now < deadline {
            let current = counts()
            if current.count == 2, current[0] == current[1] { return true }
            guard let view = try query("conversation-scroll-view") else { return false }
            try scroll(over: view, clicks: -5)
            Thread.sleep(forTimeInterval: 0.3)
        }
        let current = counts()
        return current.count == 2 && current[0] == current[1]
    }

    /// Scrolls the transcript up, then down, until `found` holds, as the macOS `transcriptScan`.
    func transcriptScan(_ found: () throws -> Bool) throws -> Bool {
        if try found() { return true }
        guard let view = try query("conversation-scroll-view") else { return false }
        for clicks in [-3, 3] {
            for _ in 0..<40 {
                try scroll(over: view, clicks: clicks)
                Thread.sleep(forTimeInterval: 0.15)
                if try found() { return true }
            }
        }
        return try found()
    }

    /// Scrolls the transcript until an element `id` shows, as `scrollTranscriptUntilExists`.
    func scrollTranscriptUntilExists(_ id: String, containing: String? = nil) throws -> AccessibleElement? {
        var match: AccessibleElement?
        _ = try transcriptScan {
            match = try query(id, containing: containing)
            return match != nil
        }
        return match
    }
}

extension LinuxUIFixture {
    /// Every visible element of AT-SPI role `role` ("progress bar") inside the element `id`, as
    /// the macOS `element(id).descendants(matching: .progressIndicator)`.
    func descendants(ofRole role: String, inside id: String) throws -> [AccessibleElement] {
        guard let container = try query(id) else { return [] }
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", "*", "--all", "--role", role,
        ])
        return try JSONDecoder().decode([AccessibleElement].self, from: data).filter {
            $0.width > 0 && $0.height > 0 && $0.left >= container.left && $0.right <= container.right
                && $0.top >= container.top && $0.bottom <= container.bottom
        }
    }
}

/// Linux versions of the macOS suite's side chat helpers (PlayhouseUITestSupport01/03).
extension LinuxUIFixture {
    /// The visible elements inside the first visible element `container` whose identifier matches
    /// `id` (a trailing `*` matches a prefix), optionally only those of AT-SPI `role` ("label"),
    /// as macOS `element.descendants(matching:)`. A message's text labels carry no identifier.
    func queryInside(_ container: String, id: String = "*", role: String? = nil) throws -> [AccessibleElement] {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--inside", container, "--id", id, "--all",
        ] + (role.map { ["--role", $0] } ?? []))
        return try JSONDecoder().decode([AccessibleElement].self, from: data)
    }

    /// The history without Playhouse's internal outcome nudges and their replies, as the macOS `ordinaryMessages`.
    func ordinaryMessages(_ messages: [[String: Any]]) -> [[String: Any]] {
        var kept: [[String: Any]] = []
        var inNudge = false
        for message in messages {
            if (message["role"] as? String) == "user" {
                inNudge = ((message["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:")
            }
            if !inNudge { kept.append(message) }
        }
        return kept
    }

    /// The selection pill's Comment and Side chat buttons, Comment on the left.
    @discardableResult
    func waitForSelectionActionsPill() throws -> (comment: AccessibleElement, sideChat: AccessibleElement) {
        let sideChat = try waitFor("side-chat-hint-button", timeout: .seconds(8))
        let comment = try waitFor("selection-comment-button", timeout: .seconds(3))
        try assert(sideChat.name == "Side chat", "The selection pill should show its Side chat button: \(sideChat.name)")
        try assert(comment.name == "Comment", "The selection pill should show its Comment button beside Side chat: \(comment.name)")
        try assert(comment.left < sideChat.left,
                   "Comment is the pill's left half and Side chat its right (comment \(comment.bounds), side chat \(sideChat.bounds)).")
        return (comment, sideChat)
    }

    /// Clicks the selection pill's Side chat half and returns the side chat bubble, checking the hint
    /// and bubble placement against `selection` (the selected text's element), as the macOS
    /// `waitForSideChatBubble`. `isUserText` marks a user message's text, whose hint sits 16 points higher.
    @discardableResult
    func waitForSideChatBubble(at selection: AccessibleElement? = nil, isUserText: Bool = false, centered: Bool = false,
                               hintScreenshot: String? = nil, columnsWithin container: AccessibleElement? = nil) throws -> AccessibleElement {
        let pill = try waitForSelectionActionsPill()
        let hint = pill.sideChat
        if let selection {
            let transcript = try query("conversation-scroll-view")
            let transcriptTop = transcript?.top ?? Int.min
            // The hint's accessibility frame is its button; the pill around it adds 7 points of padding.
            if let transcript {
                try assert(hint.top >= transcriptTop && hint.bottom <= transcript.bottom,
                           "The Side chat hint should be inside the transcript (hint \(hint.bounds), transcript \(transcript.bounds)).")
            }
            let lift = isUserText ? 53 : 37
            if isUserText && selection.top - lift < transcriptTop + 4 {
                try assert(hint.top <= transcriptTop + 12,
                           "Without room above, the Side chat hint should be pinned to the transcript's top edge (hint \(hint.bounds), selection \(selection.bounds)).")
            } else if isUserText {
                try assert(hint.bottom <= selection.top + 8,
                           "The Side chat hint should sit above the selected text (hint \(hint.bounds), selection \(selection.bounds)).")
            } else {
                try assert(hint.top <= max(selection.top + 4, transcriptTop + 12),
                           "The Side chat hint should start above the selected text (hint \(hint.bounds), selection \(selection.bounds)).")
            }
            // A short text's pill is clamped 107 points from its text view's leading edge; macOS reports the
            // hint's frame clipped to that view, which spans the reply's bubble, so `container` (the reply's
            // message row, as wide as that bubble) stands for the columns.
            let columns = container ?? selection
            try assert(hint.right > columns.left - 60 && hint.left < columns.right + 60,
                       "The Side chat hint should be over the selected text's columns (hint \(hint.bounds), selection \(columns.bounds)).")
            if centered {
                let pillMidX = (pill.comment.left + hint.right) / 2
                try assert(abs(pillMidX - selection.midX) < 70,
                           "The selection pill should be centred over the selection (pill centre \(pillMidX), selection \(selection.bounds)).")
                try assert(hint.top >= selection.top - 60 && hint.bottom <= selection.bottom + 60,
                           "The Side chat hint should sit just above the selection or at its start (hint \(hint.bounds), selection \(selection.bounds)).")
            }
        }
        Thread.sleep(forTimeInterval: 0.8)
        try assert(try query("side-chat-bubble") == nil, "A selection alone must not open the side chat bubble.")
        try assert(try query("comment-popover") == nil, "A selection alone must not open the comment popover.")
        if let hintScreenshot { try attach(hintScreenshot) }
        try click(hint)
        _ = try waitFor("side-chat-bubble", timeout: .seconds(8))
        try waitUntil(timeout: .seconds(3), "The selection pill should go away once its bubble is open.") {
            try query("side-chat-hint-button") == nil && query("selection-comment-button") == nil
        }
        try assert(try query("comment-popover") == nil, "Side chat must not open the comment popover.")
        try assert(try queryInside("side-chat-bubble", id: "add-comment-button").isEmpty, "The side chat bubble has no Comment button.")
        let bubble = try waitForStableFrame("side-chat-bubble")
        try assert((440...645).contains(bubble.width), "The side chat bubble should be 480 to 660 points wide with its padding (\(bubble.bounds)).")
        try assert((100...600).contains(bubble.height), "The side chat bubble should fit its chat, up to its maximum height (\(bubble.bounds)).")
        if let selection {
            try assert(bubble.right > selection.left && bubble.left < selection.right,
                       "The bubble should open over the selected text's columns (bubble \(bubble.bounds), selection \(selection.bounds)).")
            let gap = min(abs(bubble.top - selection.bottom), abs(bubble.bottom - selection.top), abs(bubble.top - selection.top))
            try assert(gap < 60, "The bubble should open right at the selection (bubble \(bubble.bounds), selection \(selection.bounds)).")
        }
        return bubble
    }

    /// Sends `message` in the open side chat and waits for its answer at `index`, as the macOS `sendSideChatMessage`.
    @discardableResult
    func sendSideChatMessage(_ message: String, answerIndex index: Int, containing expected: String) throws -> AccessibleElement {
        let input = try waitFor("side-chat-input", timeout: .seconds(5))
        try click(input)
        try type(message)
        try keys("Return")
        let question = try waitFor("side-chat-user-message-\(index - 1)", timeout: .seconds(10))
        try assert(question.label == message || question.name == message, "The side chat should show the question it sent: \(question)")
        var answer: AccessibleElement?
        try waitUntil(timeout: .seconds(30), "The side chat should answer with \(expected); it showed \(String(describing: answer)).") {
            answer = try query("side-chat-assistant-message-\(index)")
            return answer.map { $0.label.contains(expected) || $0.name.contains(expected) } ?? false
        }
        let composer = try waitFor("side-chat-input")
        try assert((composer.text ?? "").isEmpty, "Sending should clear the side chat composer: \(String(describing: composer.text))")
        return try unwrap(answer, "side chat answer")
    }
}

extension LinuxUIFixture {
    /// Scrolls the conversation until the element `id` lies fully inside its viewport, as the
    /// macOS `revealInConversation`.
    func revealInConversation(_ id: String) throws -> Bool {
        guard try query("conversation-scroll-view") != nil else { return true }
        for _ in 0..<8 {
            guard let target = try query(id), let viewport = try query("conversation-scroll-view") else { return false }
            if target.top >= viewport.top && target.bottom <= viewport.bottom { return true }
            // A wheel click scrolls about 50 points; the macOS version scrolls up to 200 at a time.
            let distance = target.top < viewport.top ? viewport.top - target.top + 24 : target.bottom - viewport.bottom + 24
            let clicks = max(1, min(4, distance / 50))
            try scroll(over: viewport, clicks: target.top < viewport.top ? -clicks : clicks)
            _ = try? waitForStableFrame(id, timeout: .seconds(2))
        }
        guard let target = try query(id), let viewport = try query("conversation-scroll-view") else { return false }
        return target.top >= viewport.top && target.bottom <= viewport.bottom
    }

    /// Adds a comment on the current transcript selection through the selection pill's Comment
    /// button and the comment popover, as the macOS `addCommentFromSelection`.
    func addCommentFromSelection(_ comment: String, submitWithReturn: Bool = false, screenshot: String? = nil) throws {
        let pill = try waitForSelectionActionsPill()
        try assert(try query("comment-popover") == nil, "A selection alone must not open the comment popover.")
        try click(pill.comment)
        _ = try waitFor("comment-popover", timeout: .seconds(8))
        try assert(try query("side-chat-bubble") == nil, "Comment must not open the side chat bubble.")
        let field = try waitFor("comment-input-field", timeout: .seconds(5))
        try assert(field.placeholder == "Add an optional comment…", "The comment field's placeholder: \(String(describing: field.placeholder))")
        let initial = field.text ?? ""
        try assert(initial.isEmpty || initial == field.placeholder, "A new comment's field starts empty (\(initial)).")
        let submit = try waitFor("add-comment-button")
        try assert(submit.name == "Add comment", "The comment popover should show its submit arrow: \(submit.name)")
        try assert(try query("discard-comment-button") == nil, "A new comment has nothing to discard.")
        try click(field)
        if !comment.isEmpty { try type(comment) }
        if let screenshot { try attach(screenshot) }
        if submitWithReturn { try keys("Return") } else { try click(waitFor("add-comment-button")) }
        try waitForAbsence("comment-popover", timeout: .seconds(5))
        try assert(try query("side-chat-user-message-0") == nil, "A comment is never sent to a side chat.")
    }
}
