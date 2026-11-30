import Foundation

/// Board, alert and composer-mode helpers of the macOS suite (PlayhouseUITestSupport02/03),
/// under the same names where they can be.
extension LinuxUIFixture {
    func isModeOn(_ identifier: String) throws -> Bool {
        try query(identifier)?.value == "On"
    }

    /// Turns the composer's Plan mode on or off, as the macOS `setPlanMode`.
    func setPlanMode(_ on: Bool) throws {
        let planButton = try waitFor("conversation-plan-button")
        if try isModeOn("conversation-plan-button") != on { try click(planButton) }
        try waitUntil(timeout: .seconds(5), "The Plan button should turn plan mode \(on ? "on" : "off")") {
            try isModeOn("conversation-plan-button") == on
        }
    }

    /// Waits until the element's frame has held still for 0.4 seconds, as the macOS helper.
    @discardableResult
    func waitForStableFrame(_ id: String, timeout: Duration = .seconds(5)) throws -> AccessibleElement {
        var previous: [Int] = []
        var stableSince = ContinuousClock.now
        var last: AccessibleElement?
        try waitUntil(timeout: timeout, "\(id) should settle") {
            guard let current = try query(id) else { previous = []; stableSince = .now; return false }
            last = current
            if current.bounds != previous { previous = current.bounds; stableSince = .now }
            return current.width > 0 && ContinuousClock.now - stableSince >= .milliseconds(400)
        }
        return try unwrap(last, id)
    }

    /// The status sounds the task has played, in order.
    func statusSounds(_ taskID: String) throws -> [String] {
        try diagnosticEvents().filter {
            $0["event"] as? String == "task.status_sound.played" && ($0["taskID"] as? String)?.uppercased() == taskID.uppercased()
        }.compactMap { $0["sound"] as? String }
    }

    /// Waits for the alert titled `title` and returns its message text.
    @discardableResult
    func waitForAlert(title: String, timeout: Duration = .seconds(10)) throws -> String {
        _ = try waitFor("alert", timeout: timeout)
        _ = try waitFor("alert-title", timeout: timeout) { $0.label == title }
        return try waitFor("alert-message").label
    }

    /// Presses the open alert's button named `button` and waits for the alert to close.
    func dismissAlert(_ button: String = "OK") throws {
        try click(waitFor("name:\(button)"))
        try waitForAbsence("alert")
    }

    /// Presses a task card and drags it onto a board column, as the macOS
    /// `press(forDuration: 0.5, thenDragTo: column(0.5, 0.6))`.
    func dragCard(_ taskID: String, toColumn column: String) throws {
        let card = try waitForStableFrame("task-card-\(taskID)")
        let target = try waitFor(column)
        try drag(card, to: target, targetX: 0.5, targetY: 0.6, press: 0.5, hold: 0.5)
    }

    /// The Done drawer rests as a sliver at the window's trailing edge, beside the columns, as
    /// the macOS `assertDoneDrawerResting`.
    func assertDoneDrawerResting(_ moment: String) throws {
        let board = try waitFor("board-columns-scroll-view")
        let window = try windowBounds()
        let windowRight = window[0] + window[2]
        try waitUntil(timeout: .seconds(3), "The Done drawer should rest as a sliver near the window edge \(moment)") {
            guard let drawer = try query("task-done-drop-target") else { return false }
            return drawer.left >= windowRight - 24
        }
        let drawer = try waitFor("task-done-drop-target")
        try assert(drawer.left <= windowRight - 14, "The Done drawer must leave the window edge to the board scroller \(moment): \(drawer.bounds) in \(window)")
        try assert(board.right >= windowRight - 1, "The board, and so its vertical scroller, must reach the window edge \(moment): \(board.bounds) in \(window)")
        // In a window narrower than the columns the board scrolls sideways; at its trailing end
        // the gutter keeps the last column clear of the drawer.
        for _ in 0..<10 {
            guard let last = try query("column-review"), last.right > drawer.left else { break }
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(board.midX), String(board.top + 8),
                                                 "click", "--repeat", "5", "--delay", "30", "7"])
            Thread.sleep(forTimeInterval: 0.2)
        }
        if let last = try query("column-review") {
            try assert(drawer.left >= last.right, "The Done drawer must sit beside the board columns, never over them \(moment): drawer \(drawer.bounds), column \(last.bounds)")
        }
    }
}
