import Foundation

// Helpers for the Linux ports of PlayhouseUITests+Cases32.swift.
extension LinuxUIFixture {
    /// Points the provider at a shared fixture and clears the launch markers earlier cases left,
    /// as the macOS `prepareLaunchFixture`.
    func prepareLaunchFixture(provider: String, name: String) throws -> String {
        let executable = fixture.root.appendingPathComponent(name).path
        try assert(FileManager.default.isExecutableFile(atPath: executable), "The UI runner should have prepared \(name).")
        clearLaunchMarkers(executable)
        try? FileManager.default.removeItem(atPath: executable + ".history")
        if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }
        return executable
    }

    /// Removes the hold markers a launch case leaves beside a shared fixture when it fails midway,
    /// as the macOS `clearLaunchMarkers`.
    func clearLaunchMarkers(_ executable: String) {
        for suffix in ["thread-start-pause", "thread-start-ready", "thread-start-release", "turn-start-pause", "turn-start-ready", "turn-start-release",
                       "launch-pause", "launch-ready", "launch-release", "interrupt-ready", "interrupt-received", "interrupt-release",
                       "steer-ready", "steer-answer-pause", "steer-answer-ready", "steer-answer-release", "resolve-ready", "resolve-continue", "reject-next-steer", "steers-received", "held-turns",
                       "serial-first-turn", "serial-second-turn-started"] {
            try? FileManager.default.removeItem(atPath: executable + ".\(suffix)")
        }
    }

    func createLaunchTask(title: String, provider: String) throws -> String {
        let task = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider])
        return try unwrap(task["id"] as? String)
    }

    /// A pause marker names how long the fixture waits for its release: the steps a case takes
    /// while a launch is held read GTK's accessibility tree, slower than the fixtures' 30- or
    /// 60-second defaults allow.
    func writeLaunchMarker(_ executable: String, _ suffix: String) throws {
        let contents = suffix.hasSuffix("-pause") ? Self.linuxFixtureHoldSeconds : suffix
        try Data("\(contents)\n".utf8).write(to: URL(fileURLWithPath: executable + ".\(suffix)"))
    }

    func launchMarkerExists(_ executable: String, _ suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: executable + ".\(suffix)")
    }

    /// The ids of the task's queued follow-ups, in order.
    func queuedMessages(_ taskID: String) -> [[String: Any]] {
        (try? runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]]) ?? []
    }

    /// Waits for the queued follow-up reading `text` and returns its id.
    func waitForQueuedMessage(_ taskID: String, text: String, _ message: String) throws -> String {
        var id = ""
        try waitUntil(timeout: .seconds(5), message) {
            id = self.queuedMessages(taskID).first { $0["text"] as? String == text }?["id"] as? String ?? ""
            return !id.isEmpty
        }
        return id
    }

    func activeThreadIDs() -> [String]? {
        (try? runCLI(["conversation", "runtime"])["result"] as? [String: Any])?["activeThreadIDs"] as? [String]
    }

    /// Every user bubble whose label is exactly `text`.
    func userBubbles(labeled text: String) throws -> [AccessibleElement] {
        try queryAll("user-message-*", containing: text).filter { $0.label == text || $0.name == text }
    }

    /// Each steer's bubble renders above `commentary`'s.
    func assertSteersPrecede(_ commentary: String, steers: [String], state: String) throws {
        var written: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The turn's commentary is shown \(state).") {
            written = try self.transcriptMessage(commentary)
            return written != nil
        }
        for steer in steers {
            var bubble: AccessibleElement?
            try waitUntil(timeout: .seconds(10), "The steer \(steer.debugDescription) is shown \(state).") {
                bubble = try self.transcriptMessage(steer)
                return bubble != nil
            }
            try assert(try unwrap(bubble).bottom <= (try unwrap(written)).top,
                       "The steer \(steer.debugDescription) renders above the commentary \(state).")
        }
    }

    /// The work a turn did before a steer stays above the steer, even when no reply came before it.
    /// A running turn with no work yet shows its Thinking row in the same place as the work list.
    func assertWorkStaysAboveSteer(_ steer: String, state: String) throws {
        var bubble: AccessibleElement?, work: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The steer and the turn's work are both shown \(state).") {
            bubble = try self.transcriptMessage(steer)
            work = try self.query("codex-activity-disclosure") ?? self.query("codex-activity-thinking")
            return bubble != nil && work != nil
        }
        try assert(try unwrap(work).bottom <= (try unwrap(bubble)).top, "The turn's work stays above the steered message \(state).")
    }

    /// Empties the composer, as the macOS cases' Command-A and Delete.
    func clearComposer() throws {
        try click(waitFor("message-composer"))
        try keys("ctrl+a")
        try keys("BackSpace")
        try waitUntil(timeout: .seconds(5), "The composer empties: \(composerText())") { self.composerText().isEmpty }
    }

    /// The command menu's command rows, top to bottom, by command name.
    func slashRows() -> [String] {
        (((try? queryAll("slash-command-*")) ?? []).filter { $0.width > 0 }.sorted { $0.top < $1.top })
            .map { String(($0.id ?? "").dropFirst("slash-command-".count)) }
    }

    /// Clicks a row of the floating command menu once it shows and has stopped moving: typing
    /// narrows the menu, which lays its rows out again, and a click meanwhile is lost.
    func clickSlashRow(_ id: String) throws {
        _ = try waitFor(id, timeout: .seconds(10))
        // Over the row first, as a person's pointer is, so GTK has moved its hover to the row.
        try hover(waitForStableFrame(id))
        Thread.sleep(forTimeInterval: 0.3)
        try click(waitForStableFrame(id))
    }

    /// The first visible element of each identifier, from one read of the window's tree (a page
    /// whose every read takes seconds checks many elements at once). An absent one is left out.
    func queryEach(_ ids: [String], subtree: String? = nil) throws -> [String: AccessibleElement] {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier),
        ] + ids.flatMap { ["--each", $0] } + (subtree.map { ["--subtree", $0] } ?? []))
        return try JSONDecoder().decode([String: AccessibleElement?].self, from: data).compactMapValues { $0 }
    }
}
