import Foundation

extension LinuxUIFixture {
    static let casesMonitors: [String: LinuxUICase] = [
        "test_monitor_configuration_and_history": { try $0.test_monitor_configuration_and_history() },
        "test_monitor_resumes_task_on_done_event": { try $0.test_monitor_resumes_task_on_done_event() },
        "test_monitor_subscribes_to_app_events": { try $0.test_monitor_subscribes_to_app_events() },
        "test_monitor_poll_lifecycle": { try $0.test_monitor_poll_lifecycle() },
        "test_monitor_timeout_cancel_and_recover": { try $0.test_monitor_timeout_cancel_and_recover() },
        "test_monitor_claude_unattended_prompt": { try $0.test_monitor_claude_unattended_prompt() },
        "test_monitor_codex_unattended_prompt": { try $0.test_monitor_codex_unattended_prompt() },
        "test_monitor_opencode_unattended_prompt": { try $0.test_monitor_opencode_unattended_prompt() },
    ]

    func monitorConfig(
        name: String = "Issue monitor", stop: String = "exit 1",
        action: String = #""$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran""#,
        kind: String = "script", provider: String? = nil, timeout: Int = 60, ttl: Int? = nil, deleteWhenDone: Bool = false, eventTrigger: [String: Any]? = nil
    ) throws -> String {
        var value: [String: Any] = [
            "name": name, "workingDirectory": workspace, "intervalSeconds": 60,
            "stopCondition": ["kind": kind, "text": stop], "action": ["kind": kind, "text": action],
            "timeoutSeconds": timeout, "deleteWhenDone": deleteWhenDone
        ]
        value["eventTrigger"] = eventTrigger
        value["provider"] = provider
        value["ttlSeconds"] = ttl
        let path = dataDirectory.appendingPathComponent("monitor-config.json")
        try JSONSerialization.data(withJSONObject: value).write(to: path)
        return path.path
    }

    func createMonitor(_ config: String, environment: [String: String] = [:]) throws -> String {
        try unwrap(cli(["monitor", "create", "--config", config], extraEnvironment: environment)["id"] as? String, "Monitor ID")
    }

    func monitorHistory(_ id: String, environment: [String: String] = [:]) throws -> [String] {
        let response = try runCLI(["monitor", "history", id], extraEnvironment: environment)
        return (response["result"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
    }

    func monitorsPopover() throws {
        if try query("monitor-new") == nil { try click(waitFor("monitors-sidebar")) }
        _ = try waitFor("monitor-new")
    }

    private func monitorAction(_ id: String, _ action: String, title: String) throws {
        try monitorsPopover()
        try clickMenuItem(opening: "monitor-actions-\(id)", item: "monitor-\(action)-\(id)", title: title)
    }

    private func monitorField(_ id: String, _ value: String) throws {
        _ = try waitFor(id)
        try assert(scrollFullyIntoView(id, in: "monitor-editor-scroll"), "Expose the editor field \(id)")
        try click(waitFor(id))
        try keys("ctrl+a")
        _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", value])
        _ = try waitFor(id) { $0.text == value || $0.value == value }
    }

    private func monitorTick(_ offset: TimeInterval, environment: [String: String] = [:]) throws {
        let now = ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset))
        _ = try cli(["schedule", "tick", "--now", now], extraEnvironment: environment)
    }

    // case-contract: test_monitor_configuration_and_history | Monitors can be created, validated, edited, disabled, enabled and removed. Hovering over the Monitors sidebar entry shows Set up recurring checks and jobs. The sidebar and monitor row count unread notifications without marking them as read, long messages open in full, opening history reads only the loaded messages, and removing the monitor deletes access to its history. While nothing changes, the window asks the bridge for the monitor list no more: for several seconds after the unread counts show, no monitor.list request of the window's reaches the bridge.
    func test_monitor_configuration_and_history() throws {
        try launchApp()
        try assertNativeHelpText(for: "monitors-sidebar", equals: "Set up recurring checks and jobs")
        try attach("monitor-hover-help")
        try monitorsPopover()
        _ = try waitFor("monitors-empty")
        try click(waitFor("monitor-new"))
        try click(waitFor("monitor-save"))
        _ = try waitFor("monitor-editor-error")
        try monitorField("monitor-name", "Issue monitor")
        try monitorField("monitor-directory", workspace)
        try monitorField("monitor-stop", "exit 1")
        try monitorField("monitor-action", "echo action")
        try attach("monitor-editor")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        let list = try unwrap(runCLI(["monitor", "list"])["result"] as? [[String: Any]], "Monitor list")
        let id = try unwrap(list.first?["id"] as? String, "Created monitor")

        try monitorAction(id, "edit", title: "Edit")
        try monitorField("monitor-name", "Renamed monitor")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        _ = try waitFor("monitor-name-\(id)", containing: "Renamed monitor")
        try monitorAction(id, "toggle", title: "Disable")
        _ = try waitFor("monitor-status-\(id)", containing: "Disabled")
        _ = try waitFor("monitor-indicator-idle-\(id)")
        try monitorAction(id, "toggle", title: "Enable")
        _ = try waitFor("monitor-status-\(id)", containing: "Enabled")

        let message = "First notification " + String(repeating: "with details ", count: 20) + "end of message"
        let otherID = try createMonitor(monitorConfig(name: "Other monitor"))
        _ = try cli(["monitor", "notify", otherID, "--message", "Other monitor notification"])
        _ = try cli(["monitor", "notify", id, "--message", message])
        _ = try cli(["monitor", "notify", id, "--message", "Second notification"])
        _ = try waitFor("monitor-unread-\(id)", containing: "2")
        _ = try waitFor("monitor-unread-\(otherID)", containing: "1")
        _ = try waitFor("monitors-sidebar") { $0.name.contains("3 unread") }
        try assert(cli(["monitor", "get", id])["unreadCount"] as? Int == 2, "Opening the popover leaves two unread")
        // The window reads the list again only when a monitor changes, never on a timer (the store
        // signal's 3-second reconciliation used to make it read the list every 3 seconds).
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
        try assert(try windowMonitorLists() == listsBefore, "With nothing changing, the window should not read the monitor list again")
        try attach("monitor-unread-popover")
        try click(waitFor("monitor-open-\(id)"))
        try click(waitFor("monitor-notification-*", containing: "First notification"))
        _ = try waitFor("monitor-notification-full", containing: "end of message")
        try attach("monitor-expanded-notification")
        try click(waitFor("monitor-history-back"))
        try waitUntil { try self.cli(["monitor", "get", id])["unreadCount"] as? Int == 0 }
        let newer = try waitFor("monitor-notification-*", containing: "Second notification")
        let older = try waitFor("monitor-notification-*", containing: "First notification")
        try assert(newer.top < older.top, "The visible history shows the newest notification first")
        try assert(monitorHistory(id) == ["Second notification", message], "Both messages persist in newest-first order")
        try attach("monitor-notification-history")
        _ = try cli(["monitor", "notify", id, "--message", "Notification received while history is open"])
        try assert(cli(["monitor", "get", id])["unreadCount"] as? Int == 1, "An unread message arrived after history loaded")
        try click(waitFor("monitor-modal-close"))
        try monitorsPopover()
        _ = try waitFor("monitor-unread-\(id)", containing: "1")
        try click(waitFor("monitor-open-\(id)"))
        _ = try waitFor("monitor-notification-*", containing: "Notification received while history is open")
        try waitUntil { try self.cli(["monitor", "get", id])["unreadCount"] as? Int == 0 }
        try click(waitFor("monitor-modal-close"))
        try monitorsPopover()
        try waitForAbsence("monitor-unread-\(id)")
        _ = try waitFor("monitor-unread-\(otherID)", containing: "1")
        _ = try runCLI(["monitor", "remove", otherID])
        try monitorAction(id, "remove", title: "Remove…")
        try click(waitFor("monitor-confirm-remove"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        _ = try waitFor("monitors-empty")
        let removed = try runCLI(["monitor", "history", id], expectedStatus: 3)
        try assert((removed["error"] as? [String: Any])?["code"] as? String == "not_found", "Removal deletes access to history")
    }

    // case-contract: test_monitor_poll_lifecycle | The scheduler waits one interval before the first poll. A continuing stop check runs the action and publishes progress. A missed polling interval reports an error and schedules a later retry without running the action. A failed stop check skips the action and reports the error. A successful stop check keeps existing history by default, deletes the monitor if configured, and TTL removes a disabled monitor.
    func test_monitor_poll_lifecycle() throws {
        let id = try createMonitor(monitorConfig())
        try launchApp()
        try monitorsPopover()
        try monitorTick(1)
        _ = try waitFor("monitor-status-\(id)", containing: "Never run")
        _ = try waitFor("monitor-indicator-idle-\(id)")
        try monitorTick(65)
        _ = try waitFor("monitor-unread-\(id)", containing: "1")
        _ = try waitFor("monitor-indicator-success-\(id)")
        _ = try waitFor("monitor-status-\(id)") { !$0.label.contains("Never run") }
        let lastRun = try cli(["monitor", "get", id])["lastRun"] as? String
        try monitorTick(190)
        _ = try waitFor("monitor-error-\(id)", containing: "Missed polling interval")
        _ = try waitFor("monitor-indicator-failed-\(id)")
        try assert(cli(["monitor", "get", id])["lastRun"] as? String == lastRun, "The missed interval did not run a poll")
        try attach("monitor-missed-interval")
        _ = try cli(["monitor", "edit", id, "--config", monitorConfig(stop: "exit 2")])
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-error-\(id)", containing: "Stop check failed (exit 2)")
        _ = try waitFor("monitor-indicator-failed-\(id)")
        _ = try cli(["monitor", "edit", id, "--config", monitorConfig(stop: "exit 0")])
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-status-\(id)", containing: "Done")
        _ = try waitFor("monitor-indicator-success-\(id)")
        try click(waitFor("monitor-open-\(id)"))
        try assert(monitorHistory(id) == ["Poll action ran"], "Only the continuing poll ran the action")
        _ = try waitFor("monitor-notification-*", containing: "Poll action ran")
        try click(waitFor("monitor-modal-close"))

        let disposable = try createMonitor(monitorConfig(name: "Delete after stop", stop: "exit 0", deleteWhenDone: true))
        try monitorAction(disposable, "run", title: "Run Now")
        try waitUntil { try self.query("monitor-name-\(disposable)") == nil }
        let expiring = try createMonitor(monitorConfig(name: "Short-lived monitor", ttl: 30))
        try monitorAction(expiring, "toggle", title: "Disable")
        _ = try waitFor("monitor-status-\(expiring)", containing: "Disabled")
        try monitorTick(31)
        try waitUntil { try self.query("monitor-name-\(expiring)") == nil }
        _ = try waitFor("monitor-name-\(id)")
    }

    // case-contract: test_monitor_resumes_task_on_done_event | An event monitor ignores Done transitions of other tasks and interval ticks, then sends a follow-up to a Waiting Response task once its specified prerequisite moves to Done. Repeating the transition leaves one follow-up, and monitor delivery works with the pull request mode service disabled.
    func test_monitor_resumes_task_on_done_event() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        func task(_ name: String) throws -> String {
            try unwrap(try cli(["task", "create", "--title", name, "--prompt", Self.fixtureTaskPrompt, "--provider", "codex"])["id"] as? String, "Task ID")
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
        let id = try createMonitor(config)
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Waiting task")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Waiting task", reportCompletedOutcome: false)
        try click(waitFor("back-to-board-button"))
        _ = try runCLI(["task", "move", other, "Done"])
        try monitorTick(61)
        try monitorsPopover()
        _ = try waitFor("monitor-status-\(id)", containing: "Never run")
        try click(waitFor("monitors-sidebar"))
        try moveTaskToDone(taskID: source)
        try monitorsPopover()
        _ = try waitFor("monitor-status-\(id)", containing: "Done", timeout: .seconds(30))
        try seedTaskStatus("Review", taskIDs: [source])
        _ = try runCLI(["task", "move", source, "Done"])
        try click(waitFor("monitors-sidebar"))
        try openTask(named: "Waiting task")
        _ = try waitFor("user-message-*", containing: message)
        let history = try runCLI(["conversation", "history", waiting])["result"] as? [String: Any]
        let messages = history?["messages"] as? [[String: Any]] ?? []
        let count = messages.filter { $0["role"] as? String == "user" && $0["text"] as? String == message }.count
        try assert(count == 1, "The monitor submitted one follow-up")
        try attach("The event monitor resumed the Waiting Response task")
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
            return try createMonitor(config)
        }
        func status(_ id: String, contains text: String) throws {
            _ = try waitFor("monitor-status-\(id)", containing: text, timeout: .seconds(20))
        }

        let launch = try subscribe("App launched", event: "app.launched", expected: "app.launched")
        try launchApp(defaultParent: fixture.parent.path)
        let created = try subscribe("Task created", event: "task.created", expected: "task.created",
                                    fields: ["title": "Watched task"])
        try createTaskFixture(title: "Other task", roots: [])
        try monitorTick(61)
        try monitorsPopover()
        try status(launch, contains: "Done")
        try status(created, contains: "Never run")
        try attach("App launch delivered and unrelated task ignored")
        try click(waitFor("monitors-sidebar"))
        let other = try taskID(named: "Other task")
        try seedTaskStatus("Review", taskIDs: [other])
        let moved = try subscribe("Task status changed", event: "*", expected: "task.statusChanged",
                                  fields: ["taskID": other], payloadValue: "Done")
        _ = try runCLI(["task", "move", other, "Done"])
        try monitorsPopover()
        try status(moved, contains: "Done")
        try attach("Wildcard monitor received a status transition")
        try click(waitFor("monitors-sidebar"))
        _ = try runCLI(["monitor", "remove", moved])
        try createTaskFixture(title: "Watched task", roots: [])
        let task = try taskID(named: "Watched task")
        try monitorsPopover()
        try status(created, contains: "Done")
        try click(waitFor("monitors-sidebar"))
        let updated = try subscribe("Task updated", event: "*", expected: "task.updated",
                                    fields: ["title": "Renamed task"], payloadValue: task)
        _ = try runCLI(["task", "rename", task, "--title", "Renamed task"])
        try monitorsPopover()
        try status(updated, contains: "Done")
        try click(waitFor("monitors-sidebar"))
        let deleted = try subscribe("Task deleted", event: "*", expected: "task.deleted",
                                    fields: ["taskID": task], payloadValue: task)
        try rightClick(waitFor("task-card-\(task)"))
        try click(waitFor("delete-task-menu-item"))
        try click(waitFor("confirm-delete-task-button"))
        try monitorsPopover()
        try status(deleted, contains: "Done")
        try attach("App event monitors completed")
        try click(waitFor("monitors-sidebar"))
        let changed = try subscribe("Plugin state changed", event: "plugin.stateChanged", expected: "plugin.stateChanged",
                                    fields: ["pluginID": "pull-request-mode", "key": "monitor-fixture"],
                                    payloadValue: "value from plugin")
        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", "monitor-fixture",
                        "--value", #""value from plugin""#])
        try monitorsPopover()
        try status(changed, contains: "Done")
        try attach("Targeted plugin state event delivered")
    }

    // case-contract: test_monitor_timeout_cancel_and_recover | A poll times out and reports an error, disabling a running monitor cancels it, and a daemon restart records an interrupted poll and waits until the next interval to retry.
    func test_monitor_timeout_cancel_and_recover() throws {
        let environment = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "playhouse.monitor.\(UUID().uuidString.prefix(8))"]
        let action = #""$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll started"; sleep 30"#
        let id = try createMonitor(monitorConfig(action: action, timeout: 2), environment: environment)
        try launchApp(environmentOverrides: environment)
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-error-\(id)", containing: "timed out")
        _ = try cli(["monitor", "edit", id, "--config", monitorConfig(action: action)], extraEnvironment: environment)
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-status-\(id)", containing: "Running")
        _ = try waitFor("monitor-indicator-running-\(id)")
        try attach("monitor-poll-in-progress")
        try waitUntil { try self.monitorHistory(id, environment: environment).count == 2 }
        try monitorAction(id, "toggle", title: "Disable")
        _ = try waitFor("monitor-status-\(id)", containing: "Disabled")
        try monitorAction(id, "toggle", title: "Enable")
        try monitorAction(id, "run", title: "Run Now")
        try waitUntil { try self.monitorHistory(id, environment: environment).count == 3 }
        try killDaemon(environment: environment)
        let recovered = try cli(["monitor", "get", id], extraEnvironment: environment)
        _ = try waitFor("monitor-error-\(id)", containing: "Poll interrupted")
        try monitorTick(1, environment: environment)
        let check = try cli(["monitor", "get", id], extraEnvironment: environment)
        try assert(check["lastRun"] as? String == recovered["lastRun"] as? String, "The next interval is still pending")
    }

    private func monitorPrompt(_ provider: String) throws {
        let environment: [String: String]
        switch provider {
        case "claude":
            environment = try installClaudeFixture(named: "claude-monitor")
        case "codex":
            let executable = try installCodexFixtureExecutable(named: "codex-monitor")
            environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        default:
            environment = try installOpenCodeFixture(named: "opencode-monitor")
        }
        if provider != "opencode" {
            let path = try unwrap(environment["PLAYHOUSE_E2E_\(provider.uppercased())_EXECUTABLE"], "Monitor prompt fixture path")
            let payload = try Data(contentsOf: fixture.root.appendingPathComponent("monitor-provider-fixture.py"))
            try payload.write(to: URL(fileURLWithPath: path))
        }
        func config(_ stop: String) throws -> String {
            try monitorConfig(stop: stop, action: "Publish progress", kind: "prompt", provider: provider)
        }
        try launchApp(environmentOverrides: environment)
        try monitorsPopover()
        try click(waitFor("monitor-new"))
        _ = try waitFor("monitor-save")
        try monitorField("monitor-name", "Issue monitor")
        try click(waitFor("monitor-stop-type-*", containing: "Prompt"))
        try click(waitFor("monitor-action-type-*", containing: "Prompt"))
        let displayName = provider == "opencode" ? "OpenCode" : provider.capitalized
        let providerOption = try waitFor("monitor-provider-*", containing: displayName)
        let optionID = try unwrap(providerOption.id, "The \(displayName) provider control")
        try assert(scrollFullyIntoView(optionID, in: "monitor-editor-scroll"), "Expose the \(displayName) provider control")
        try hover(waitFor(optionID))
        try click(waitFor(optionID))
        _ = try waitFor("monitor-provider") { $0.value == displayName }
        try monitorField("monitor-stop", "Keep monitoring")
        try monitorField("monitor-action", "Publish progress")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        let monitors = try unwrap(runCLI(["monitor", "list"], extraEnvironment: environment)["result"] as? [[String: Any]], "Monitor list")
        let id = try unwrap(monitors.first?["id"] as? String, "Created prompt monitor")
        let saved = try unwrap(monitors.first?["configuration"] as? [String: Any], "Saved prompt configuration")
        try assert(saved["provider"] as? String == provider, "The selected provider was saved")
        try assert((saved["stopCondition"] as? [String: Any])?["kind"] as? String == "prompt", "Stop is a prompt")
        try assert((saved["action"] as? [String: Any])?["kind"] as? String == "prompt", "Action is a prompt")
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-unread-\(id)", containing: "1")
        _ = try waitFor("monitor-status-\(id)", containing: "Enabled")
        _ = try cli(["monitor", "edit", id, "--config", config("Request input")], extraEnvironment: environment)
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-error-\(id)", containing: "requested user input")
        _ = try cli(["monitor", "edit", id, "--config", config("Finish monitoring")], extraEnvironment: environment)
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-status-\(id)", containing: "Done")
        try click(waitFor("monitor-open-\(id)"))
        _ = try waitFor("monitor-notification-*", containing: "\(provider) action ran")
        try assert(monitorHistory(id, environment: environment) == ["\(provider) action ran"], "Only the continuing prompt ran the action")
    }

    // case-contract: test_monitor_claude_unattended_prompt | A fresh unattended Claude stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    func test_monitor_claude_unattended_prompt() throws { try monitorPrompt("claude") }

    // case-contract: test_monitor_codex_unattended_prompt | A fresh unattended Codex stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    func test_monitor_codex_unattended_prompt() throws { try monitorPrompt("codex") }

    // case-contract: test_monitor_opencode_unattended_prompt | A fresh unattended OpenCode stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    func test_monitor_opencode_unattended_prompt() throws { try monitorPrompt("opencode") }
}
