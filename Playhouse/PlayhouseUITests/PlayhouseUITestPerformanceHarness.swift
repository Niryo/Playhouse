import Foundation
import XCTest

/// The macOS reference for the Linux performance harness (docs/linux-performance.md). It is not
/// a contract case and runs only through scripts/perf/run-macos-tart.sh, which sets
/// PLAYHOUSE_PERF_HARNESS: it seeds the board scripts/linux/perf/fixture-layout.json describes
/// through the real CLI, then drives the Linux harness's scenarios. It times nothing itself:
/// before each input it writes a `scenario <t> <name>` marker, waits for the app to go quiet
/// and writes `end <t> <name>`, and scripts/perf/macos_report.py times the input to the app's
/// main-thread passes in its PLAYHOUSE_PERF_LOG (PerfHarnessLog.swift). Element lookups happen
/// before a marker or after its end, so the accessibility work they cost the app stays out.
extension PlayhouseUITests {
    private var perfDirectory: URL { WorkspaceFixture.root.appendingPathComponent("perf", isDirectory: true) }
    private var perfAppLog: URL { perfDirectory.appendingPathComponent("app-perf-\(perfSize).log") }
    private var perfMarkers: URL { perfDirectory.appendingPathComponent("markers-\(perfSize).log") }
    private var perfEnvironment: [String: String] { ProcessInfo.processInfo.environment }
    private var perfSize: String { perfEnvironment["PLAYHOUSE_PERF_SIZE"] ?? "small" }
    private var perfRuns: Int { Int(perfEnvironment["PLAYHOUSE_PERF_RUNS"] ?? "") ?? 5 }

    func testPerformanceHarness() throws {
        try XCTSkipUnless(perfEnvironment["PLAYHOUSE_PERF_HARNESS"] == "1", "Runs only through scripts/perf/run-macos-tart.sh.")
        let layout = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: perfDirectory.appendingPathComponent("fixture-layout.json"))) as? [String: Any])
        try? FileManager.default.removeItem(at: perfAppLog)
        try? FileManager.default.removeItem(at: perfMarkers)
        FileManager.default.createFile(atPath: perfMarkers.path, contents: nil)
        let seeded = try seedPerformanceBoard(layout: layout)
        let short = try XCTUnwrap(seeded["short"]), long = try XCTUnwrap(seeded["long"]), card = try XCTUnwrap(seeded["card"])
        let soakMinutes = Double(perfEnvironment["PLAYHOUSE_PERF_SOAK_MINUTES"] ?? "") ?? 10
        let idleSeconds = Double(perfEnvironment["PLAYHOUSE_PERF_IDLE_SECONDS"] ?? "") ?? 30
        codexFixtureExecutable = WorkspaceFixture.root.appendingPathComponent("codex-fixture-ui").path
        let launchEnvironment = ["PLAYHOUSE_PERF_LOG": perfAppLog.path]

        for _ in 0..<perfRuns {
            if app != nil, app.state != .notRunning { app.terminate() }
            perfMark("scenario", "cold_start")
            launchApp(defaultParent: fixture.parent.path, environmentOverrides: launchEnvironment)
            XCTAssertTrue(element("plugin-entry-scheduled-tasks").waitToExist(timeout: 30))
            perfWaitQuiet(1.0)
            perfMark("end", "cold_start")
        }
        perfMark("sample", "after_start")
        for _ in 0..<perfRuns {
            perfOpenConversation(short)
            perfStep("back_to_board", element("back-to-board-button")) { $0.click() }
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
            perfStep("chat_open", element("chat-sidebar-button")) { $0.click() }
            XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
            perfStep("chat_close", element("chat-sidebar-button")) { $0.click() }
            perfFitWindow()
            perfStep("settings_open", nil) { _ in self.app.typeKey(",", modifierFlags: .command) }
            XCTAssertTrue(settingsWindow.waitToExist(timeout: 10), "Workspace Settings opened.")
            perfStep("settings_close", nil) { _ in self.app.typeKey("w", modifierFlags: .command) }
            XCTAssertTrue(waitUntil({ !self.settingsWindow.exists }, timeout: 10), "Workspace Settings closed.")
            perfStep("new_task", element("new-task-button")) { $0.click() }
            XCTAssertTrue(element("message-composer").waitToExist(timeout: 10))
            element("back-to-board-button").click()
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
            perfStep("done_archive", element("done-archive-button")) { $0.click() }
            XCTAssertTrue(element("done-archive-panel").waitToExist(timeout: 10))
            element("close-done-archive-button").click()
            XCTAssertTrue(waitUntil({ !self.element("done-archive-panel").exists }, timeout: 10), "The Done archive closed.")
            perfStep("card_menu", element("task-title-\(card)")) { $0.rightClick() }
            app.typeKey(.escape, modifierFlags: [])
            perfStep("plugins_menu", app.menuBars.menuBarItems["Plugins"]) { $0.click() }
            app.typeKey(.escape, modifierFlags: [])
            perfStep("scheduled_popover", element("plugin-entry-scheduled-tasks")) { $0.click() }
            app.typeKey(.escape, modifierFlags: [])
            let column = element("column-review")
            perfStep("scroll_board", column) { $0.scroll(byDeltaX: 0, deltaY: -400) }
            perfStep("scroll_board", column) { $0.scroll(byDeltaX: 0, deltaY: 400) }
        }
        for (label, task) in [("short", short), ("long", long)] {
            perfOpenConversation(task, scenario: label == "long" ? "open_conversation_long" : "open_conversation")
            for _ in 0..<perfRuns {
                let composer = element("message-composer")
                composer.click()
                perfStep("keystroke_\(label)", nil) { _ in composer.typeKey("a", modifierFlags: []) }
                perfStep("backspace_\(label)", nil) { _ in composer.typeKey(.delete, modifierFlags: []) }
                perfStep("model_picker", element("model-picker-menu")) { $0.click() }
                app.typeKey(.escape, modifierFlags: [])
                if label == "long" {
                    let transcript = element("conversation-scroll-view")
                    perfStep("scroll_transcript", transcript) { $0.scroll(byDeltaX: 0, deltaY: 400) }
                    perfStep("scroll_transcript", transcript) { $0.scroll(byDeltaX: 0, deltaY: -400) }
                }
            }
            if label == "long" {
                for _ in 0..<perfRuns { perfIdle("idle_conversation", seconds: idleSeconds) }
            }
            element("back-to-board-button").click()
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
        }
        for _ in 0..<perfRuns { perfIdle("idle_board", seconds: idleSeconds) }
        let soakEnd = Date().addingTimeInterval(soakMinutes * 60)
        var loops = 0
        while Date() < soakEnd {
            perfOpenConversation(short, scenario: "soak")
            element("back-to-board-button").click()
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
            app.typeKey(",", modifierFlags: .command)
            XCTAssertTrue(settingsWindow.waitToExist(timeout: 10))
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(waitUntil({ !self.settingsWindow.exists }, timeout: 10))
            element("chat-sidebar-button").click()
            XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
            element("chat-sidebar-button").click()
            perfFitWindow()
            element("new-task-button").click()
            XCTAssertTrue(element("message-composer").waitToExist(timeout: 10))
            element("back-to-board-button").click()
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
            perfOpenConversation(long, scenario: "soak")
            element("back-to-board-button").click()
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
            loops += 1
        }
        perfWaitQuiet(1.0)
        perfMark("sample", "after_soak \(loops) \(soakMinutes)")
        app.terminate()
    }

    /// Writes the fixture's tasks, conversations, epic and labels through the CLI, as
    /// scripts/linux/perf/seed.py does, and returns the IDs the scenarios use.
    private func seedPerformanceBoard(layout: [String: Any]) throws -> [String: String] {
        let columns = try XCTUnwrap((layout["layouts"] as? [String: Any])?[perfSize] as? [[Any]])
        let words = try XCTUnwrap(layout["words"] as? [String]), subjects = try XCTUnwrap(layout["subjects"] as? [String])
        _ = try runCLI(["settings", "set-parent", fixture.parent.path])
        var tasks: [(id: String, status: String)] = []
        for column in columns {
            let status = try XCTUnwrap(column[0] as? String), count = try XCTUnwrap(column[1] as? Int)
            for _ in 0..<count {
                let index = tasks.count
                let title = "\(words[index % words.count]) \(subjects[(index * 7) % subjects.count]) #\(String(format: "%03d", index + 1))"
                let created = try XCTUnwrap(try runCLI(["task", "create", "--title", title, "--prompt",
                                                        "Perf fixture task \(index + 1). Keep the change small and measured; compare against the macOS app before and after.",
                                                        "--provider", "codex"])["result"] as? [String: Any])
                tasks.append((try XCTUnwrap(created["id"] as? String), status))
            }
        }
        let inColumn = { (status: String) in tasks.filter { $0.status == status }.map(\.id) }
        // A column lists its newest tasks first, as seed.py picks them.
        let waiting = inColumn("Waiting Response"), shorts = Array(inColumn("Review").suffix(3).reversed())
        guard waiting.count >= 2, !shorts.isEmpty else {
            struct LayoutTooSmall: Error {}
            XCTFail("fixture-layout.json needs at least two Waiting Response tasks and one Review task.")
            throw LayoutTooSmall()
        }
        let long = waiting[waiting.count - 1]
        codexFixtureExecutable = WorkspaceFixture.root.appendingPathComponent("codex-fixture-long-history-success").path
        func messageCount(_ id: String) throws -> Int {
            ((try runCLI(["conversation", "history", id, "--limit", "400"])["result"] as? [String: Any])?["messages"] as? [Any])?.count ?? 0
        }
        func send(_ id: String, _ message: String, adding added: Int) throws {
            let before = try messageCount(id)
            _ = try runCLI(["conversation", "send", id, "--message", message])
            XCTAssertTrue(waitUntil({ ((try? messageCount(id)) ?? 0) >= before + added }, timeout: 120), "The fixture turn for \(id) finished.")
        }
        for id in shorts {
            for message in layout["shortMessages"] as? [String] ?? [] { try send(id, message, adding: 2) }
        }
        for _ in 0..<(layout["longTurns"] as? Int ?? 3) {
            try send(long, layout["longMessage"] as? String ?? "Create a long history.", adding: 61)
        }
        let epicCount = (layout["epicTasks"] as? [String: Int])?[perfSize] ?? 0
        let epicTasks = Array(inColumn("Backlog").prefix(epicCount))
        if !epicTasks.isEmpty {
            let epic = try XCTUnwrap(try runCLI(["epic", "create", "--title", "Perf epic: smooth Linux board"] + epicTasks.flatMap { ["--task", $0] })["result"] as? [String: Any])
            _ = try runCLI(["epic", "expand", try XCTUnwrap(epic["id"] as? String)])
        }
        for (number, name) in ((layout["labels"] as? [String: [String]])?[perfSize] ?? []).enumerated() {
            let tagged = tasks.enumerated().filter { $0.offset % (number + 3) == 0 && $0.element.status != "Done" }.map(\.element.id)
            _ = try runCLI(["label", "create", "--name", name] + tagged.flatMap { ["--task", $0] })
        }
        // The provider controls a task's column, so the columns are written into the store, as
        // a finished turn would (seedTaskStatus, scripts/seed-task-status.swift).
        for column in columns {
            let status = try XCTUnwrap(column[0] as? String)
            try seedTaskStatus(status, taskIDs: inColumn(status))
        }
        return ["short": shorts[0], "long": long, "card": waiting[waiting.count - 2]]
    }

    /// Opening the chat sidebar widens the window past the VM's screen, so the board's top-right
    /// controls end up off it; Window ▸ Zoom fits it again, as `launchApp` does.
    private func perfFitWindow() {
        XCTAssertTrue(waitUntil({ !self.element("chat-sidebar").exists }, timeout: 10), "The chat sidebar closed.")
        guard !element("new-task-button").isHittable else { return }
        app.menuBars.menuBarItems["Window"].click()
        let zoom = app.menuItems["Zoom"]
        if zoom.waitToExist(timeout: 2) { zoom.click() } else { app.typeKey(.escape, modifierFlags: []) }
        XCTAssertTrue(waitUntil({ self.element("new-task-button").isHittable }, timeout: 10), "The board's controls are on screen again.")
    }

    private func perfOpenConversation(_ id: String, scenario: String = "open_conversation") {
        perfStep(scenario, element("task-title-\(id)")) { $0.click() }
        XCTAssertTrue(element("conversation-scroll-view").waitToExist(timeout: 20))
    }

    /// Looks `target` up, waits for a still app, then marks the scenario around `act`.
    private func perfStep(_ name: String, _ target: XCUIElement?, _ act: (XCUIElement) -> Void) {
        if let target { XCTAssertTrue(target.waitToExist(timeout: 20), "\(name): no target") }
        perfWaitQuiet(0.5)
        perfMark("scenario", name)
        act(target ?? app)
        perfWaitQuiet(0.5)
        perfMark("end", name)
    }

    private func perfIdle(_ name: String, seconds: Double) {
        perfWaitQuiet(0.5)
        perfMark("scenario", name)
        Thread.sleep(forTimeInterval: seconds)
        perfMark("end", name)
    }

    private func perfNow() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000 }

    private func perfMark(_ kind: String, _ name: String) {
        guard let handle = FileHandle(forWritingAtPath: perfMarkers.path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data("\(kind) \(perfNow()) \(name)\n".utf8))
        try? handle.close()
    }

    /// Waits until the app's log shows no main-thread pass for `quiet` seconds.
    private func perfWaitQuiet(_ quiet: Double, timeout: Double = 30) {
        let start = perfNow()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let text = (try? String(contentsOf: perfAppLog, encoding: .utf8)) ?? ""
            let lastBusy = text.split(separator: "\n").last { $0.hasPrefix("busy ") }
                .flatMap { $0.split(separator: " ").last.flatMap { UInt64($0) } } ?? 0
            if Double(perfNow() - max(start, lastBusy)) / 1_000_000 >= quiet { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        // macos_report.py leaves out a scenario whose app never went quiet.
        perfMark("noisy", "-")
    }
}
