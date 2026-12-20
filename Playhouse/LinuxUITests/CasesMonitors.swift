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
        name: String = "Issue monitor", stop: String? = "exit 1",
        action: String = #""$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran""#,
        kind: String = "script", provider: String? = nil, timeout: Int = 60, ttl: Int? = nil, deleteWhenDone: Bool = false, interval: Int = 60, eventTrigger: [String: Any]? = nil
    ) throws -> String {
        var value: [String: Any] = [
            "name": name, "workingDirectory": workspace, "intervalSeconds": interval,
            "action": ["kind": kind, "text": action],
            "timeoutSeconds": timeout, "deleteWhenDone": deleteWhenDone
        ]
        value["stopCondition"] = stop.map { ["kind": kind, "text": $0] }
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

    // case-contract: test_monitor_configuration_and_history | Monitors can be created, validated, edited, disabled, enabled and removed. Hovering over the Monitors sidebar entry shows Set up recurring checks and jobs. The sidebar and monitor row count unread notifications without marking them as read, long messages open in full, opening history reads only the loaded messages, and removing the monitor deletes access to its history. While nothing changes, the window asks the bridge for the monitor list no more: for several seconds after the unread counts show, no monitor.list request of the window's reaches the bridge. The trigger can switch between interval and multiple app events, shows only the selected trigger inputs, rejects an empty event selection, keeps the wildcard exclusive, reopens with its saved selections, and retains notification history.
    func test_monitor_configuration_and_history() throws {
        try launchApp()
        try assertNativeHelpText(for: "monitors-sidebar", equals: "Set up recurring checks and jobs")
        try attach("monitor-hover-help")
        try monitorsPopover()
        _ = try waitFor("monitors-empty")
        try click(waitFor("monitor-new"))
        _ = try waitFor("monitor-save", containing: "Save")
        let triggerHeading = try waitFor("monitor-heading-trigger", containing: "Trigger")
        let actionHeading = try waitFor("monitor-heading-action", containing: "Action")
        _ = try waitFor("monitor-heading-options", containing: "Options")
        let headingControls = [("name", "monitor-name"), ("trigger", "monitor-trigger-type-0"),
                               ("action", "monitor-action"), ("options", "monitor-directory")]
        let headingLeft = try waitFor("monitor-heading-name", containing: "Name").left
        for (section, controlID) in headingControls {
            let heading = try waitFor("monitor-heading-\(section)")
            try assert(abs(heading.left - headingLeft) <= 1, "\(section) heading alignment")
            try assert(try waitFor(controlID).left > headingLeft + 8, "\(section) control inset")
        }
        try waitForAbsence("monitor-stop")
        try assert(try waitFor("monitor-name").midY < triggerHeading.midY, "The monitor name is above Trigger")
        _ = try waitFor("monitor-trigger-type-0") { $0.label == "On interval" }
        _ = try waitFor("monitor-trigger-type-1") { $0.label == "On event" }
        let actionTabs = try waitFor("monitor-action-type")
        try assert(actionHeading.midY < actionTabs.midY, "Action is above the action tabs")
        try assert(try actionTabs.midY < waitFor("monitor-action").midY, "The action tabs are above the editor")
        try assert(try waitFor("monitor-action").height > waitFor("monitor-name").height, "The action has a multiline text area")
        try click(waitFor("monitor-save"))
        _ = try waitFor("monitor-editor-error")
        try monitorField("monitor-name", "Issue monitor")
        try monitorField("monitor-directory", workspace)
        try monitorField("monitor-interval", "120")
        try monitorField("monitor-timeout", "45")
        try monitorField("monitor-ttl", "3600")
        try assert(scrollFullyIntoView("monitor-delete-when-done", in: "monitor-editor-scroll", margin: 0), "Expose completion setting")
        try click(waitFor("monitor-delete-when-done"))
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
        try exerciseMonitorTriggerEditor(id)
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

    private func exerciseMonitorTriggerEditor(_ id: String) throws {
        func saved() throws -> [String: Any] { try cli(["monitor", "get", id]) }
        func trigger() throws -> [String: Any]? {
            (try saved()["configuration"] as? [String: Any])?["eventTrigger"] as? [String: Any]
        }
        func chooseEvent(_ name: String) throws {
            try monitorField("monitor-events", name == "*" ? "All app events" : name)
            try click(waitFor("monitor-event-\(name == "*" ? "all" : name)"))
        }
        try monitorAction(id, "edit", title: "Edit")
        try attach("Monitor builder — Interval")
        try click(waitFor("monitor-trigger-type-1"))
        try waitForAbsence("monitor-interval")
        try click(waitFor("monitor-save"))
        _ = try waitFor("monitor-editor-error", containing: "Choose at least one app event")
        try monitorField("monitor-events", "no-such-event")
        try waitForAbsence("monitor-event-task.created")
        try monitorField("monitor-events", "task.cre")
        _ = try waitFor("monitor-event-task.created")
        try waitForAbsence("monitor-event-task.updated")
        try attach("monitor-event-autocomplete")
        try click(waitFor("monitor-event-task.created"))
        try chooseEvent("*")
        _ = try waitFor("monitor-remove-event-*", containing: "All app events")
        try waitForAbsence("monitor-remove-event-task.created")
        try chooseEvent("task.created")
        try chooseEvent("task.updated")
        try click(waitFor("monitor-trigger-type-0"))
        try waitForAbsence("monitor-events")
        _ = try waitFor("monitor-interval") { $0.value == "120" || $0.text == "120" }
        try click(waitFor("monitor-trigger-type-1"))
        try waitForAbsence("monitor-interval")
        _ = try waitFor("monitor-remove-event-task.updated")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try assert(try trigger()?["names"] as? [String] == ["task.created", "task.updated"], "Both selections persist")
        try assert(try saved()["nextRun"] == nil, "Event monitors have no next poll")

        try monitorAction(id, "edit", title: "Edit")
        _ = try waitFor("monitor-remove-event-task.created")
        _ = try waitFor("monitor-remove-event-task.updated")
        try attach("Monitor builder — Events")
        try click(waitFor("monitor-remove-event-task.created"))
        try waitForAbsence("monitor-remove-event-task.created")
        _ = try waitFor("monitor-remove-event-task.updated")
        try click(waitFor("monitor-modal-close"))
        try assert(try trigger()?["names"] as? [String] == ["task.created", "task.updated"], "Cancel retains the saved selection")

        _ = try cli(["monitor", "disable", id])
        try monitorAction(id, "edit", title: "Edit")
        try click(waitFor("monitor-trigger-type-0"))
        try waitForAbsence("monitor-events")
        try monitorField("monitor-interval", "0")
        try click(waitFor("monitor-save"))
        _ = try waitFor("monitor-editor-error", containing: "at least 1 second")
        try monitorField("monitor-interval", "1")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        try assert(try trigger() == nil, "Switching to interval clears the event trigger")
        let configuration = try saved()["configuration"] as? [String: Any]
        try assert(configuration?["intervalSeconds"] as? Int == 1, "The edited polling interval persists")
        try assert(configuration?["timeoutSeconds"] as? Int == 45 && configuration?["ttlSeconds"] as? Int == 3600
                   && configuration?["deleteWhenDone"] as? Bool == true, "Unchanged settings persist across both trigger types")
        try assert(try saved()["unreadCount"] as? Int == 2, "Editing preserves notification history")
        try monitorAction(id, "edit", title: "Edit")
        try monitorField("monitor-interval", "180")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        _ = try cli(["monitor", "enable", id])
    }

    // case-contract: test_monitor_poll_lifecycle | The scheduler waits one interval before the first poll. A continuing stop check runs the action and publishes progress. A missed polling interval reports an error and schedules a later retry without running the action. A failed stop check skips the action and reports the error. An action can complete the monitor and preserve its history, disable a one-second monitor on its first scheduled run, or delete a monitor. TTL removes a disabled monitor.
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
        _ = try cli(["monitor", "edit", id, "--config", monitorConfig(stop: nil, action: #""$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" stop"#)])
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-status-\(id)", containing: "Done")
        _ = try waitFor("monitor-indicator-success-\(id)")
        try click(waitFor("monitor-open-\(id)"))
        try assert(monitorHistory(id) == ["Poll action ran"], "Only the continuing poll ran the action")
        _ = try waitFor("monitor-notification-*", containing: "Poll action ran")
        try click(waitFor("monitor-modal-close"))

        let fast = try createMonitor(monitorConfig(name: "One-second check", stop: nil, action: "sleep 2"))
        try monitorAction(fast, "run", title: "Run Now")
        _ = try cli(["monitor", "edit", fast, "--config", monitorConfig(name: "One-second check", stop: nil,
                    action: #""$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" disable"#, interval: 1)])
        _ = try waitFor("monitor-status-\(fast)", containing: "Disabled")
        let disposable = try createMonitor(monitorConfig(name: "Delete after action", stop: nil,
                                                         action: #""$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" delete"#))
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

    // case-contract: test_monitor_subscribes_to_app_events | Named and wildcard monitors react to app launch, targeted plugin state changes and committed task creation, edits, status changes and deletion without interval polling. Payload filters ignore unrelated tasks, and actions receive the triggering event and its identifying fields. Legacy payload filters survive edits and can be cleared. A multi-event monitor receives each selected event and its payload, ignores an unselected event, and completes after its next successful action when switched to Run once.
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
        try monitorAction(changed, "edit", title: "Edit")
        _ = try waitFor("monitor-unfilter-events")
        try waitForAbsence("monitor-stop")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        func readTrigger() throws -> [String: Any]? {
            (try cli(["monitor", "get", changed])["configuration"] as? [String: Any])?["eventTrigger"] as? [String: Any]
        }
        try assert((try readTrigger()?["fields"] as? [String: String])?["key"] == "monitor-fixture", "An unchanged legacy filter is retained")
        try monitorAction(changed, "edit", title: "Edit")
        try click(waitFor("monitor-unfilter-events"))
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try assert(try readTrigger()?["names"] as? [String] == ["plugin.stateChanged"] && readTrigger()?["fields"] == nil,
                   "Clearing the filter keeps the event")

        let action = #""$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "$(cat "$PLAYHOUSE_MONITOR_EVENT_FILE")""#
        let names = ["task.created", "task.updated"]
        let multi = try createMonitor(monitorConfig(name: "Multiple events", action: action, eventTrigger: ["names": names]))
        let unrelated = try subscribe("Unselected event", event: "app.launched", expected: "app.launched")
        _ = try runCLI(["plugin", "event", "app.launched"])
        try monitorsPopover()
        try status(unrelated, contains: "Done")
        try status(multi, contains: "Never run")
        try click(waitFor("monitors-sidebar"))
        try createTaskFixture(title: "Multi-event task", roots: [])
        let multiTask = try taskID(named: "Multi-event task")
        func unread(_ count: Int) throws {
            try monitorsPopover()
            _ = try waitFor("monitor-unread-\(multi)", containing: String(count))
            try waitUntil { try self.cli(["monitor", "get", multi])["running"] as? Bool == false }
            try click(waitFor("monitors-sidebar"))
        }
        try unread(1)
        _ = try runCLI(["task", "rename", multiTask, "--title", "Multi-event renamed"])
        try unread(2)
        let messages = try monitorHistory(multi)
        try assert(messages.count == 2, "Both selected events notify")
        try assert(messages.first?.contains("task.updated") == true && messages.first?.contains("Multi-event renamed") == true,
                   "The update delivered the new title")
        try assert(messages.last?.contains("task.created") == true && messages.last?.contains("Multi-event task") == true,
                   "Creation delivered the original title")
        try assert(messages.allSatisfy { $0.localizedCaseInsensitiveContains(multiTask) }, "Both payloads identify the task")
        try monitorAction(multi, "edit", title: "Edit")
        try assert(scrollFullyIntoView("monitor-run-once", in: "monitor-editor-scroll"), "Expose Run once")
        try click(waitFor("monitor-run-once"))
        try waitForAbsence("monitor-stop")
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        let savedOnce = (try cli(["monitor", "get", multi])["configuration"] as? [String: Any])?["eventTrigger"] as? [String: Any]
        try assert(savedOnce?["once"] as? Bool == true, "The Run once setting persists")
        _ = try runCLI(["task", "rename", multiTask, "--title", "Multi-event final"])
        try monitorsPopover()
        try status(multi, contains: "Done")
        let afterCompletion = try subscribe("Event after completion", event: "task.created", expected: "task.created",
                                            fields: ["title": "Ignored after completion"])
        try createTaskFixture(title: "Ignored after completion", roots: [])
        try waitUntil { try self.cli(["monitor", "get", afterCompletion])["completed"] as? Bool == true }
        try assert(try cli(["monitor", "get", multi])["unreadCount"] as? Int == 3, "Run once completes across the selection")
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
            try FileManager.default.copyItem(
                at: fixture.root.appendingPathComponent("monitor-provider-fixture.py"),
                to: executable.deletingLastPathComponent().appendingPathComponent("codex-monitor-action")
            )
            environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        default:
            environment = try installOpenCodeFixture(named: "opencode-monitor")
        }
        if provider == "claude" {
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
        let pickerID = "monitor-model-picker-menu"
        try waitForAbsence(pickerID)
        try click(waitFor("monitor-action-type-*", containing: "Prompt"))
        let displayName = provider == "opencode" ? "OpenCode" : provider.capitalized
        try assert(scrollFullyIntoView("monitor-provider", in: "monitor-editor-scroll"), "Expose the provider menu")
        try clickMenuItem(opening: "monitor-provider", item: "monitor-provider-\(provider)", title: displayName)
        _ = try waitFor("monitor-provider") { $0.value == displayName }
        try monitorField("monitor-name", "Issue monitor")
        try monitorField("monitor-action", "Publish progress with prompt settings")
        let (model, modelName) = switch provider {
        case "opencode": ("fixture/deep", "Fixture Deep")
        case "codex": ("gpt-6-sol", "GPT-6 Sol")
        default: ("monitor-test-model", "Claude Monitor Model")
        }
        try assert(scrollFullyIntoView(pickerID, in: "monitor-editor-scroll"), "Expose the model picker")
        try click(waitFor(pickerID))
        func enterCustomModel(_ value: String) throws {
            try click(waitFor("monitor-custom-model"))
            try keys("ctrl+a")
            _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", value])
            _ = try waitFor("monitor-custom-model") { $0.text == value || $0.value == value }
        }
        let slider = "monitor-model-effort-slider"
        if provider == "opencode" {
            try enterCustomModel("malformed")
            try keys("Escape")
            try waitForAbsence(slider)
            try click(waitFor("monitor-save"))
            _ = try waitFor("monitor-editor-error", containing: "provider/model")
            let list = try unwrap(runCLI(["monitor", "list"], extraEnvironment: environment)["result"] as? [[String: Any]], "Monitor list")
            try assert(list.isEmpty, "A malformed model does not create a monitor")
            try click(waitFor(pickerID))
        }
        try click(waitFor("monitor-model-option-\(model)", containing: modelName))
        _ = try waitFor("monitor-model-option-\(model)") { $0.value == "Selected" }
        try click(waitFor(slider), atX: provider == "opencode" ? 0.97 : 0.75, y: 0.5)
        _ = try waitFor("monitor-selected-model-effort", containing: "High")
        try keys("Escape")
        try waitForAbsence(slider)
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        let monitors = try unwrap(runCLI(["monitor", "list"], extraEnvironment: environment)["result"] as? [[String: Any]], "Monitor list")
        let id = try unwrap(monitors.first?["id"] as? String, "Created prompt monitor")
        let saved = try unwrap(monitors.first?["configuration"] as? [String: Any], "Saved prompt configuration")
        try assert(saved["model"] as? String == model && saved["effort"] as? String == "high", "Save model and effort")
        try assert(saved["provider"] as? String == provider, "The selected provider was saved")
        try assert(saved["stopCondition"] == nil, "Prompt monitors save without a stop check")
        try assert((saved["action"] as? [String: Any])?["kind"] as? String == "prompt", "Action is a prompt")
        try monitorAction(id, "edit", title: "Edit")
        _ = try waitFor(pickerID) { $0.value == modelName && $0.name.contains("effort: High") }
        try click(waitFor("monitor-save"))
        try waitForAbsence("monitor-modal")
        try monitorsPopover()
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-unread-\(id)", containing: "1")
        _ = try waitFor("monitor-status-\(id)", containing: "Enabled")
        let edited = try cli(["monitor", "edit", id, "--config", config("Request input")], extraEnvironment: environment)
        let cleared = try unwrap(edited["configuration"] as? [String: Any], "Replacement prompt configuration")
        try assert(cleared["model"] == nil && cleared["effort"] == nil, "Clear model and effort")
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-error-\(id)", containing: "requested user input")
        _ = try cli(["monitor", "edit", id, "--config", config("Finish monitoring")], extraEnvironment: environment)
        try monitorAction(id, "run", title: "Run Now")
        _ = try waitFor("monitor-status-\(id)", containing: "Done")
        try click(waitFor("monitor-open-\(id)"))
        _ = try waitFor("monitor-notification-*", containing: "\(provider) action ran")
        try assert(monitorHistory(id, environment: environment) == ["\(provider) action ran"], "Only the continuing prompt ran the action")
    }

    // case-contract: test_monitor_claude_unattended_prompt | A fresh unattended Claude action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
    func test_monitor_claude_unattended_prompt() throws { try monitorPrompt("claude") }

    // case-contract: test_monitor_codex_unattended_prompt | A fresh unattended Codex action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
    func test_monitor_codex_unattended_prompt() throws { try monitorPrompt("codex") }

    // case-contract: test_monitor_opencode_unattended_prompt | An invalid OpenCode model ID prevents creation. A fresh unattended OpenCode action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
    func test_monitor_opencode_unattended_prompt() throws { try monitorPrompt("opencode") }
}
