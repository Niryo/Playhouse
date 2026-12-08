import Foundation

/// Linux versions of the macOS helpers the Cases15 and Cases16 ports use.
extension LinuxUIFixture {
    /// The macOS `purplePixelCount`: pixels that are clearly purple (a side chat's highlight).
    func purplePixelCount(_ element: AccessibleElement) throws -> Int {
        try pixelCount(of: element, where: "b > 0.5 and r > g + 0.15 and b > g + 0.25").matched
    }

    /// The first text of message bubble `container` once its frame has settled, as the macOS
    /// `element(container).descendants(matching: .staticText).firstMatch` after `waitForStableFrame`.
    /// A message's text carries no identifier of its own.
    func messageText(_ container: String, role: String = "label", timeout: Duration = .seconds(10)) throws -> AccessibleElement {
        var text: AccessibleElement?
        var previous: [Int] = []
        try waitUntil(timeout: timeout, "The text of \(container) should be visible and settle.") {
            let current = try queryInside(container, role: role).first { $0.width > 0 && $0.height > 0 }
            defer { previous = current?.bounds ?? [] }
            text = current
            return current.map { $0.bounds == previous } ?? false
        }
        return try unwrap(text, "text of \(container)")
    }

    /// Scrolls message `container` fully into the transcript and returns its settled text, as the
    /// macOS `scrollFullyIntoView` followed by `waitForStableFrame` on the message's text.
    func revealedMessageText(_ container: String, role: String = "label") throws -> AccessibleElement {
        if try query(container) == nil { _ = try scrollTranscriptUntilExists(container) }
        try assert(try revealInConversation(container), "\(container) should scroll into view.")
        return try messageText(container, role: role)
    }

    /// Clicks commented or side-chatted text without selecting any, 12 points into its first
    /// line, as the macOS `clickHighlightedText`.
    func clickHighlightedText(_ container: String, role: String = "label") throws {
        let text = try revealedMessageText(container, role: role)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(text.left + 12), String(text.top + 12), "click", "1"])
    }

    /// Creates a task, gets a reply from the provider, selects the reply's text and opens a side
    /// chat on it from the selection pill, as the macOS `openSideChatOnReply`.
    func openSideChatOnReply(title: String) throws -> (taskID: String, replyID: String) {
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        let taskID = try taskID(named: title)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Explain the design of the parser."])
        let messages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]], "messages")
        let replyID = try unwrap(ordinaryMessages(messages).last { ($0["role"] as? String) == "assistant" }?["id"] as? String, "reply ID")
        try openTask(named: title)
        _ = try waitFor("assistant-message-\(replyID)", timeout: .seconds(10))
        let replyText = try messageText("assistant-message-\(replyID)")
        try click(replyText)
        try keys("ctrl+a")
        // The pill offers Comment beside Side chat; its Side chat half opens the bubble.
        try waitForSideChatBubble(at: replyText, hintScreenshot: "Comment and Side chat pill above the selected reply")
        return (taskID, replyID)
    }

    /// Writes a `width`×`height` image to `url`, as the macOS cases' `NSBitmapImageRep`: filled
    /// with `color` (0–255 RGB), with random pixels when `random`, else transparent. `format` is a
    /// PIL format name (PNG or JPEG).
    func writeImage(_ url: URL, width: Int, height: Int, color: (Int, Int, Int)? = nil, random: Bool = false,
                    format: String = "PNG") throws {
        let script = """
            import os, sys
            from PIL import Image
            path, w, h, fill, rand, fmt = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5] == '1', sys.argv[6]
            if rand:
                image = Image.frombytes('RGB', (w, h), os.urandom(w * h * 3))
            elif fill:
                image = Image.new('RGB', (w, h), tuple(int(v) for v in fill.split(',')))
            else:
                image = Image.new('RGBA', (w, h), (0, 0, 0, 0))
            if fmt == 'JPEG': image = image.convert('RGB')
            image.save(path, fmt)
            """
        let fill = color.map { "\($0.0),\($0.1),\($0.2)" } ?? ""
        _ = try command("/usr/bin/python3", ["-c", script, url.path, String(width), String(height), fill, random ? "1" : "0", format])
    }

    /// The bounds (x, y, width, height) of the window that has the keyboard, such as an open
    /// sheet, as the macOS `app.sheets.firstMatch.frame`.
    func activeWindowBounds() throws -> [Int] {
        let id = String(decoding: try command("/usr/bin/xdotool", ["getactivewindow"]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return try xWindowGeometry(id)
    }

    /// The bounds of the app's largest visible window other than the one at `excluded`, as the
    /// macOS `app.windows.firstMatch.frame` beside an open sheet.
    func windowBounds(excluding excluded: [Int]) throws -> [Int] {
        let ids = String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)]), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        let candidates = try ids.map(xWindowGeometry).filter { $0 != excluded && $0[2] > 0 }
        return try unwrap(candidates.max { $0[2] * $0[3] < $1[2] * $1[3] }, "the main window")
    }

    private func xWindowGeometry(_ id: String) throws -> [Int] {
        let shape = String(decoding: try command("/usr/bin/xdotool", ["getwindowgeometry", "--shell", id]), as: UTF8.self)
        var values: [String: Int] = [:]
        for line in shape.split(separator: "\n") {
            let parts = line.split(separator: "=")
            if parts.count == 2 { values[String(parts[0])] = Int(parts[1]) }
        }
        return [values["X"] ?? 0, values["Y"] ?? 0, values["WIDTH"] ?? 0, values["HEIGHT"] ?? 0]
    }

    /// The number of comments the composer's chip reads, or nil when it is absent.
    func pendingCommentChipText() -> String? {
        ((try? query("pending-comment-count")) ?? nil).map { accessibleLabelOrValue(of: $0) }
    }
}
