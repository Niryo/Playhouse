import Foundation
import XCTest

extension PlayhouseUITests {
    func monitorResult(_ args: [String], environment: [String: String] = [:]) throws -> [String: Any] {
        try XCTUnwrap(runCLI(["monitor"] + args, extraEnvironment: environment)["result"] as? [String: Any])
    }

    func monitorConfig(
        name: String = "Issue monitor", stop: String = "exit 1",
        action: String = #""$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran""#,
        kind: String = "script", provider: String? = nil, timeout: Int = 60, ttl: Int? = nil,
        deleteWhenDone: Bool = false, eventTrigger: [String: Any]? = nil
    ) throws -> String {
        var config: [String: Any] = [
            "name": name, "workingDirectory": fixture.parent.path, "intervalSeconds": 60,
            "stopCondition": ["kind": kind, "text": stop], "action": ["kind": kind, "text": action],
            "timeoutSeconds": timeout, "deleteWhenDone": deleteWhenDone
        ]
        config["eventTrigger"] = eventTrigger
        config["provider"] = provider
        config["ttlSeconds"] = ttl
        let file = runDirectory.appendingPathComponent("monitor.json")
        try JSONSerialization.data(withJSONObject: config).write(to: file)
        return file.path
    }

    func monitorID(config: String, environment: [String: String] = [:]) throws -> String {
        try XCTUnwrap(monitorResult(["create", "--config", config], environment: environment)["id"] as? String)
    }

    func openMonitors() {
        if element("monitor-new").exists { return }
        let sidebar = element("monitors-sidebar")
        XCTAssertTrue(sidebar.waitToExist(timeout: 10))
        sidebar.click()
        XCTAssertTrue(element("monitor-new").waitToExist(timeout: 5))
    }

    private func monitorMenu(_ id: String, item: String, title: String) {
        openMonitors()
        let menu = element("monitor-actions-\(id)")
        XCTAssertTrue(menu.waitToExist(timeout: 10))
        menu.click()
        let item = app.menuItems.matching(NSPredicate(format: "identifier == %@ OR label == %@", "monitor-\(item)-\(id)", title)).firstMatch
        XCTAssertTrue(item.waitToExist(timeout: 5))
        item.click()
    }

    private func chooseMonitorOption(_ title: String, in pickerID: String) {
        let picker = element(pickerID)
        XCTAssertTrue(picker.waitToExist(timeout: 5))
        let option = picker.descendants(matching: .any).matching(identifier: title).firstMatch
        XCTAssertTrue(option.waitToExist(timeout: 5))
        option.click()
    }

    private func monitorStatus(_ text: String) -> XCUIElement {
        element(containingAccessibilityText: text)
    }

    private func tickMonitors(after seconds: TimeInterval, environment: [String: String] = [:]) throws {
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(seconds))
        _ = try runCLI(["schedule", "tick", "--now", date], extraEnvironment: environment)
    }

    // case-contract: test_monitor_configuration_and_history | Monitors can be created, validated, edited, disabled, enabled and removed. Hovering over the Monitors sidebar entry shows Set up recurring checks and jobs. The sidebar and monitor row count unread notifications without marking them as read, long messages open in full, opening history reads only the loaded messages, and removing the monitor deletes access to its history. While nothing changes, the window asks the bridge for the monitor list no more: for several seconds after the unread counts show, no monitor.list request of the window's reaches the bridge.
    func test_monitor_configuration_and_history() throws {
        launchApp(defaultParent: fixture.parent.path)
        let sidebar = element("monitors-sidebar")
        XCTAssertTrue(sidebar.waitToExist(timeout: 5))
        assertNativeHelpText(for: sidebar, equals: "Set up recurring checks and jobs")
        attachScreenshot(named: "Monitors hover help")
        let tooltip = app.descendants(matching: .helpTag).firstMatch
        if tooltip.exists {
            attachScreenshot(named: "Monitors hover help detail", around: [sidebar, tooltip])
        }
        openMonitors()
        XCTAssertTrue(element("monitors-empty").exists)
        element("monitor-new").click()
        XCTAssertTrue(element("monitor-save").waitToExist(timeout: 8))
        element("monitor-save").click()
        XCTAssertTrue(element("monitor-editor-error").waitToExist(timeout: 5))
        replaceText(element("monitor-name"), with: "Issue monitor")
        replaceText(element("monitor-directory"), with: fixture.parent.path)
        replaceText(element("monitor-interval"), with: "120")
        replaceText(element("monitor-timeout"), with: "45")
        let ttl = element("monitor-ttl")
        XCTAssertTrue(ttl.exists)
        // The visible empty field has a usable text inset even when XCTest cannot infer its hit point.
        ttl.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).click()
        app.typeText("3600")
        let deleteWhenDone = element("monitor-delete-when-done")
        XCTAssertTrue(deleteWhenDone.exists)
        deleteWhenDone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        replaceText(element("monitor-stop"), with: "exit 1")
        replaceText(element("monitor-action"), with: "echo action")
        element("monitor-save").click()
        XCTAssertTrue(element("monitor-new").waitToExist(timeout: 8))
        let list = try XCTUnwrap(runCLI(["monitor", "list"])["result"] as? [[String: Any]])
        let id = try XCTUnwrap(list.first?["id"] as? String)
        let configuration = try XCTUnwrap(list.first?["configuration"] as? [String: Any])
        XCTAssertEqual(configuration["workingDirectory"] as? String, fixture.parent.path)
        XCTAssertEqual(configuration["intervalSeconds"] as? Int, 120)
        XCTAssertEqual(configuration["timeoutSeconds"] as? Int, 45)
        XCTAssertEqual(configuration["ttlSeconds"] as? Int, 3600)
        XCTAssertEqual(configuration["deleteWhenDone"] as? Bool, true)
        XCTAssertTrue(element("monitor-name-\(id)").waitToExist(timeout: 5))

        monitorMenu(id, item: "edit", title: "Edit")
        XCTAssertTrue(element("monitor-name").waitToExist(timeout: 5))
        attachAppWindowScreenshot(named: "Monitor editor with Bash steps")
        replaceText(element("monitor-name"), with: "Renamed monitor")
        element("monitor-save").click()
        XCTAssertTrue(element("monitor-new").waitToExist(timeout: 8))
        XCTAssertTrue(monitorStatus("Renamed monitor").waitToExist(timeout: 5))
        monitorMenu(id, item: "toggle", title: "Disable")
        XCTAssertTrue(monitorStatus("Disabled").waitToExist(timeout: 5))
        XCTAssertTrue(element("monitor-indicator-idle-\(id)").exists)
        monitorMenu(id, item: "toggle", title: "Enable")
        XCTAssertTrue(monitorStatus("Enabled").waitToExist(timeout: 5))

        let message = "First notification " + String(repeating: "with details ", count: 20) + "end of message"
        let otherID = try monitorID(config: monitorConfig(name: "Other monitor"))
        _ = try monitorResult(["notify", otherID, "--message", "Other monitor notification"])
        _ = try monitorResult(["notify", id, "--message", message])
        _ = try monitorResult(["notify", id, "--message", "Second notification"])
        let unread = element("monitor-unread-\(id)")
        XCTAssertTrue(unread.waitToExist(timeout: 8))
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: unread) == "2" }, timeout: 8))
        let otherUnread = element("monitor-unread-\(otherID)")
        XCTAssertTrue(otherUnread.waitToExist(timeout: 8))
        XCTAssertEqual(accessibleLabelOrValue(of: otherUnread), "1")
        XCTAssertTrue(element("monitors-sidebar").label.contains("3 unread"))
        XCTAssertEqual(try monitorResult(["get", id])["unreadCount"] as? Int, 2)
        // The window reads the list again only when a monitor changes, never on a timer.
        let windowMonitorLists = {
            try self.diagnosticEvents().filter {
                $0["event"] as? String == "bridge.request.started" && $0["command"] as? String == "monitor.list"
                    && $0["argument.__guiRuntime"] as? String == "true"
            }.count
        }
        // The last notification's own refresh may still be on its way.
        Thread.sleep(forTimeInterval: 2)
        let listsBefore = try windowMonitorLists()
        Thread.sleep(forTimeInterval: 7)
        XCTAssertEqual(try windowMonitorLists(), listsBefore, "With nothing changing, the window should not read the monitor list again.")
        XCTAssertFalse(monitorStatus("First notification").exists)
        XCTAssertFalse(monitorStatus("Second notification").exists)
        attachScreenshot(named: "Monitors popover with unread progress")
        let idle = element("monitor-indicator-idle-\(id)")
        let name = element("monitor-name-\(id)")
        XCTAssertLessThan(idle.frame.midX, name.frame.minX)
        attachScreenshot(named: "Monitor row with unread count", around: [idle, name, unread])
        let messages = try XCTUnwrap(runCLI(["monitor", "history", id])["result"] as? [[String: Any]])
        let olderID = try XCTUnwrap(messages.last?["id"] as? Int)
        element("monitor-open-\(id)").click()
        let older = element("monitor-notification-\(olderID)")
        XCTAssertTrue(older.waitToExist(timeout: 8))
        older.click()
        let full = element("monitor-notification-full")
        XCTAssertTrue(full.waitToExist(timeout: 8))
        XCTAssertTrue(accessibleLabelOrValue(of: full).contains("end of message"))
        attachScreenshot(named: "Expanded monitor notification")
        element("monitor-history-back").click()
        XCTAssertTrue(monitorStatus("First notification").waitToExist(timeout: 5))
        XCTAssertTrue(waitUntil({ (try? self.monitorResult(["get", id])["unreadCount"] as? Int) == 0 }, timeout: 8))
        let first = monitorStatus("First notification")
        let second = monitorStatus("Second notification")
        XCTAssertTrue(second.waitToExist(timeout: 8))
        XCTAssertTrue(first.waitToExist(timeout: 5))
        XCTAssertLessThan(second.frame.minY, first.frame.minY)
        attachScreenshot(named: "Monitor notification history")
        _ = try monitorResult(["notify", id, "--message", "Notification received while history is open"])
        XCTAssertEqual(try monitorResult(["get", id])["unreadCount"] as? Int, 1)
        element("monitor-modal-close").click()
        openMonitors()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: unread) == "1" }, timeout: 8))
        element("monitor-open-\(id)").click()
        XCTAssertTrue(monitorStatus("Notification received while history is open").waitToExist(timeout: 8))
        XCTAssertTrue(waitUntil({ (try? self.monitorResult(["get", id])["unreadCount"] as? Int) == 0 }, timeout: 8))
        element("monitor-modal-close").click()
        openMonitors()
        XCTAssertTrue(waitForDisappearance(unread))
        XCTAssertEqual(accessibleLabelOrValue(of: otherUnread), "1")
        _ = try runCLI(["monitor", "remove", otherID])
        monitorMenu(id, item: "remove", title: "Remove…")
        XCTAssertTrue(element("monitor-confirm-remove").waitToExist(timeout: 5))
        element("monitor-confirm-remove").click()
        openMonitors()
        XCTAssertTrue(element("monitors-empty").waitToExist(timeout: 8))
        let removed = try runCLI(["monitor", "history", id], expectedStatus: 3)
        XCTAssertEqual((removed["error"] as? [String: Any])?["code"] as? String, "not_found")
    }

    // case-contract: test_monitor_poll_lifecycle | The scheduler waits one interval before the first poll. A continuing stop check runs the action and publishes progress. A missed polling interval reports an error and schedules a later retry without running the action. A failed stop check skips the action and reports the error. A successful stop check keeps existing history by default, deletes the monitor if configured, and TTL removes a disabled monitor.
    func test_monitor_poll_lifecycle() throws {
        let id = try monitorID(config: monitorConfig())
        launchApp(defaultParent: fixture.parent.path)
        openMonitors()
        try tickMonitors(after: 1)
        XCTAssertTrue(monitorStatus("Never run").waitToExist(timeout: 5))
        XCTAssertTrue(element("monitor-indicator-idle-\(id)").exists)
        try tickMonitors(after: 61)
        XCTAssertTrue(element("monitor-unread-\(id)").waitToExist(timeout: 8))
        XCTAssertTrue(element("monitor-indicator-success-\(id)").waitToExist(timeout: 8))
        let current = try monitorResult(["get", id])
        let lastRun = try XCTUnwrap(scheduleDate(current["lastRun"] as? String))
        let recorded = lastRun.formatted(date: .abbreviated, time: .shortened)
        XCTAssertTrue(element("monitor-status-\(id)").waitToExist(timeout: 5))
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: self.element("monitor-status-\(id)")).contains(recorded) }, timeout: 5))

        try tickMonitors(after: 185)
        XCTAssertTrue(monitorStatus("Missed polling interval").waitToExist(timeout: 8))
        XCTAssertTrue(element("monitor-indicator-failed-\(id)").exists)
        let missed = try monitorResult(["get", id])
        XCTAssertEqual(missed["lastRun"] as? String, current["lastRun"] as? String)
        XCTAssertGreaterThan(try XCTUnwrap(scheduleDate(missed["nextRun"] as? String)),
                             try XCTUnwrap(scheduleDate(current["nextRun"] as? String)))
        try tickMonitors(after: 186)
        XCTAssertEqual(try monitorResult(["get", id])["error"] as? String, "Missed polling interval")
        attachScreenshot(named: "Monitor with a missed polling interval")

        _ = try monitorResult(["edit", id, "--config", monitorConfig(stop: "exit 2")])
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("Stop check failed (exit 2)").waitToExist(timeout: 8))
        XCTAssertTrue(element("monitor-indicator-failed-\(id)").exists)
        _ = try monitorResult(["edit", id, "--config", monitorConfig(stop: "exit 0")])
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("Done ·").waitToExist(timeout: 8))
        XCTAssertTrue(element("monitor-indicator-success-\(id)").exists)
        element("monitor-open-\(id)").click()
        XCTAssertTrue(monitorStatus("Poll action ran").waitToExist(timeout: 8))
        let history = try XCTUnwrap(runCLI(["monitor", "history", id])["result"] as? [[String: Any]])
        XCTAssertEqual(history.compactMap { $0["message"] as? String }, ["Poll action ran"])
        element("monitor-modal-close").click()

        let deleted = try monitorID(config: monitorConfig(name: "Delete after stop", stop: "exit 0", deleteWhenDone: true))
        monitorMenu(deleted, item: "run", title: "Run Now")
        XCTAssertTrue(waitForDisappearance(element("monitor-name-\(deleted)")))
        let expiring = try monitorID(config: monitorConfig(name: "Short-lived monitor", ttl: 30))
        monitorMenu(expiring, item: "toggle", title: "Disable")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: self.element("monitor-status-\(expiring)")).contains("Disabled") }, timeout: 5))
        try tickMonitors(after: 31)
        XCTAssertTrue(waitForDisappearance(element("monitor-name-\(expiring)")))
        XCTAssertTrue(element("monitor-name-\(id)").exists)
    }

    // case-contract: test_monitor_resumes_task_on_done_event | An event monitor ignores Done transitions of other tasks and interval ticks, then sends a follow-up to a Waiting Response task once its specified prerequisite moves to Done. Repeating the transition leaves one follow-up, and monitor delivery works with the pull request mode service disabled.
    func test_monitor_resumes_task_on_done_event() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        func task(_ name: String) throws -> String {
            let response = try runCLI(["task", "create", "--title", name, "--prompt", Self.fixtureTaskPrompt, "--provider", "codex"])
            return try XCTUnwrap((response["result"] as? [String: Any])?["id"] as? String)
        }
        let source = try task("Prerequisite")
        let other = try task("Other task")
        let waiting = try task("Waiting task")
        try seedTaskStatus("Review", taskIDs: [source, other])
        _ = try runCLI(["plugin", "disable", "--id", "pull-request-mode"])
        let message = "Resume after the prerequisite"
        let action = #""$PLAYHOUSE_CLI" conversation send \#(waiting) --message "\#(message)" --answer color=Blue --answer token=fixture-secret"#
        let config = try monitorConfig(name: "Resume Waiting task", action: action, eventTrigger: [
            "name": "task.statusChanged", "fields": ["taskID": source, "to": "Done"], "once": true
        ])
        let id = try monitorID(config: config)
        launchApp(defaultParent: fixture.parent.path)
        openTask(named: "Waiting task")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Waiting task", reportCompletedOutcome: false)
        element("back-to-board-button").click()
        _ = try runCLI(["task", "move", other, "Done"])
        try tickMonitors(after: 61)
        openMonitors()
        let status = element("monitor-status-\(id)")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: status).contains("Never run") }, timeout: 5))
        element("monitors-sidebar").click()
        moveTaskToDone(taskID: source)
        openMonitors()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: status).hasPrefix("Done ·") }, timeout: 30))
        try seedTaskStatus("Review", taskIDs: [source])
        _ = try runCLI(["task", "move", source, "Done"])
        element("monitors-sidebar").click()
        openTask(named: "Waiting task")
        let followUp = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "user-message-", message)
        ).firstMatch
        XCTAssertTrue(followUp.waitToExist(timeout: 10))
        let history = try runCLI(["conversation", "history", waiting])["result"] as? [String: Any]
        let messages = history?["messages"] as? [[String: Any]] ?? []
        let count = messages.filter { $0["role"] as? String == "user" && $0["text"] as? String == message }.count
        XCTAssertEqual(count, 1)
        attachScreenshot(named: "The event monitor resumed the Waiting Response task")
    }

    // case-contract: test_monitor_subscribes_to_app_events | Named and wildcard monitors react to app launch, targeted plugin state changes and committed task creation, edits, status changes and deletion without interval polling. Payload filters ignore unrelated tasks, and actions receive the triggering event and its identifying fields.
    func test_monitor_subscribes_to_app_events() throws {
        func subscribe(_ name: String, event: String, expected: String, fields: [String: String]? = nil,
                       payloadValue: String? = nil) throws -> String {
            var action = #"""
                grep -Fq '"\#(expected)"' "$PLAYHOUSE_MONITOR_EVENT_FILE" || exit 1
                """#
            if let payloadValue {
                action += "\n" + #"grep -Fiq "\#(payloadValue)" "$PLAYHOUSE_MONITOR_EVENT_FILE""#
            }
            var trigger: [String: Any] = ["name": event, "once": true]
            trigger["fields"] = fields
            let config = try monitorConfig(name: name, action: action, eventTrigger: trigger)
            return try monitorID(config: config)
        }
        func status(_ id: String, contains text: String) {
            let status = element("monitor-status-\(id)")
            XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: status).contains(text) }, timeout: 20))
        }

        let launch = try subscribe("App launched", event: "app.launched", expected: "app.launched")
        launchApp(defaultParent: fixture.parent.path)
        let created = try subscribe("Task created", event: "task.created", expected: "task.created",
                                    fields: ["title": "Watched task"])
        try createTaskFixture(title: "Other task", roots: [])
        try tickMonitors(after: 61)
        openMonitors()
        status(launch, contains: "Done")
        status(created, contains: "Never run")
        attachScreenshot(named: "App launch delivered and unrelated task ignored")
        attachElementScreenshot(element("monitor-status-\(created)"), named: "Task filter waiting for a match")
        element("monitors-sidebar").click()
        let other = try taskID(named: "Other task")
        try seedTaskStatus("Review", taskIDs: [other])
        let moved = try subscribe("Task status changed", event: "*", expected: "task.statusChanged",
                                  fields: ["taskID": other], payloadValue: "Done")
        _ = try runCLI(["task", "move", other, "Done"])
        openMonitors()
        status(moved, contains: "Done")
        attachScreenshot(named: "Wildcard monitor received a status transition")
        element("monitors-sidebar").click()
        _ = try runCLI(["monitor", "remove", moved])
        try createTaskFixture(title: "Watched task", roots: [])
        let task = try taskID(named: "Watched task")
        openMonitors()
        status(created, contains: "Done")
        element("monitors-sidebar").click()
        let updated = try subscribe("Task updated", event: "*", expected: "task.updated",
                                    fields: ["title": "Renamed task"], payloadValue: task)
        _ = try runCLI(["task", "rename", task, "--title", "Renamed task"])
        openMonitors()
        status(updated, contains: "Done")
        element("monitors-sidebar").click()
        let deleted = try subscribe("Task deleted", event: "*", expected: "task.deleted",
                                    fields: ["taskID": task], payloadValue: task)
        deleteTaskFromContextMenu("Renamed task")
        let confirm = element("confirm-delete-task-button")
        XCTAssertTrue(confirm.waitToExist(timeout: 10))
        confirm.click()
        openMonitors()
        status(deleted, contains: "Done")
        attachScreenshot(named: "App event monitors completed")
        attachRegionScreenshot([launch, created, updated, deleted].flatMap {
            [element("monitor-name-\($0)"), element("monitor-status-\($0)")]
        }, named: "Completed launch and task event monitor rows")
        element("monitors-sidebar").click()
        let changed = try subscribe("Plugin state changed", event: "plugin.stateChanged", expected: "plugin.stateChanged",
                                    fields: ["pluginID": "pull-request-mode", "key": "monitor-fixture"],
                                    payloadValue: "value from plugin")
        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", "monitor-fixture",
                        "--value", #""value from plugin""#])
        openMonitors()
        status(changed, contains: "Done")
        attachScreenshot(named: "Targeted plugin state event delivered")
    }

    // case-contract: test_monitor_timeout_cancel_and_recover | A poll times out and reports an error, disabling a running monitor cancels it, and a daemon restart records an interrupted poll and waits until the next interval to retry.
    func test_monitor_timeout_cancel_and_recover() throws {
        let environment = restartServiceEnvironment()
        let script = #""$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll started"; sleep 30"#
        // The sandboxed runner can use its shared daemon. The window starts the private daemon.
        let id = try monitorID(config: monitorConfig(action: script, timeout: 2))
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("The monitor poll timed out.").waitToExist(timeout: 10))

        _ = try monitorResult(["edit", id, "--config", monitorConfig(action: script)], environment: environment)
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("Running").waitToExist(timeout: 8))
        XCTAssertTrue(element("monitor-indicator-running-\(id)").exists)
        attachScreenshot(named: "Monitor polling in progress")
        XCTAssertTrue(waitUntil({
            let result = try? self.runCLI(["monitor", "history", id], extraEnvironment: environment)["result"] as? [[String: Any]]
            return result?.count == 2
        }, timeout: 8))
        monitorMenu(id, item: "toggle", title: "Disable")
        XCTAssertTrue(monitorStatus("Disabled").waitToExist(timeout: 8))
        monitorMenu(id, item: "toggle", title: "Enable")
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("Running").waitToExist(timeout: 8))
        let published = waitUntil({
            let result = try? self.runCLI(["monitor", "history", id], extraEnvironment: environment)["result"] as? [[String: Any]]
            return result?.count == 3
        }, timeout: 8)
        XCTAssertTrue(published)
        try killDaemon(environment: environment)
        app.terminate()
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        openMonitors()
        XCTAssertTrue(monitorStatus("Poll interrupted").waitToExist(timeout: 8))
        let recovered = try monitorResult(["get", id], environment: environment)
        XCTAssertEqual(recovered["error"] as? String, "Poll interrupted")
        try tickMonitors(after: 1, environment: environment)
        XCTAssertEqual(try monitorResult(["get", id], environment: environment)["lastRun"] as? String, recovered["lastRun"] as? String)
    }

    private func assertMonitorPrompt(_ provider: String) throws {
        let source = WorkspaceFixture.root.appendingPathComponent(provider == "opencode" ? "opencode-fixture-ui" : "monitor-provider-fixture.py")
        let executable = runDirectory.appendingPathComponent("\(provider)-monitor")
        try FileManager.default.copyItem(at: source, to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let label = provider == "opencode" ? "OpenCode protocol" : provider == "claude" ? "Claude Code protocol" : "Codex protocol"
        try "Playhouse test owns this \(label) fixture (v1).\n".write(
            to: runDirectory.appendingPathComponent(".playhouse-\(provider)-fixture-owner"),
            atomically: true, encoding: .utf8)
        let environment = ["PLAYHOUSE_E2E_\(provider.uppercased())_EXECUTABLE": executable.path]
        func config(stop: String) throws -> String {
            try monitorConfig(stop: stop, action: "Publish progress", kind: "prompt", provider: provider)
        }
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        openMonitors()
        element("monitor-new").click()
        XCTAssertTrue(element("monitor-save").waitToExist(timeout: 8))
        replaceText(element("monitor-name"), with: "Issue monitor")
        chooseMonitorOption("Prompt", in: "monitor-stop-type")
        chooseMonitorOption("Prompt", in: "monitor-action-type")
        let displayName = provider == "opencode" ? "OpenCode" : provider.capitalized
        chooseMonitorOption(displayName, in: "monitor-provider")
        replaceText(element("monitor-stop"), with: "Keep monitoring")
        replaceText(element("monitor-action"), with: "Publish progress")
        element("monitor-save").click()
        XCTAssertTrue(element("monitor-new").waitToExist(timeout: 8))
        let list = try XCTUnwrap(runCLI(["monitor", "list"], extraEnvironment: environment)["result"] as? [[String: Any]])
        let id = try XCTUnwrap(list.first?["id"] as? String)
        let saved = try XCTUnwrap(list.first?["configuration"] as? [String: Any])
        XCTAssertEqual(saved["provider"] as? String, provider)
        XCTAssertEqual((saved["stopCondition"] as? [String: Any])?["kind"] as? String, "prompt")
        XCTAssertEqual((saved["action"] as? [String: Any])?["kind"] as? String, "prompt")
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(element("monitor-unread-\(id)").waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ (try? self.monitorResult(["get", id], environment: environment)["running"] as? Bool) == false }, timeout: 8))

        _ = try monitorResult(["edit", id, "--config", config(stop: "Request input")], environment: environment)
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("requested user input").waitToExist(timeout: 8))
        _ = try monitorResult(["edit", id, "--config", config(stop: "Finish monitoring")], environment: environment)
        monitorMenu(id, item: "run", title: "Run Now")
        XCTAssertTrue(monitorStatus("Done ·").waitToExist(timeout: 8))
        element("monitor-open-\(id)").click()
        XCTAssertTrue(monitorStatus("\(provider) action ran").waitToExist(timeout: 8))
        let messages = try XCTUnwrap(runCLI(["monitor", "history", id], extraEnvironment: environment)["result"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["message"] as? String }, ["\(provider) action ran"])
    }

    // case-contract: test_monitor_claude_unattended_prompt | A fresh unattended Claude stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    func test_monitor_claude_unattended_prompt() throws { try assertMonitorPrompt("claude") }

    // case-contract: test_monitor_codex_unattended_prompt | A fresh unattended Codex stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    func test_monitor_codex_unattended_prompt() throws { try assertMonitorPrompt("codex") }

    // case-contract: test_monitor_opencode_unattended_prompt | A fresh unattended OpenCode stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    func test_monitor_opencode_unattended_prompt() throws { try assertMonitorPrompt("opencode") }
}
