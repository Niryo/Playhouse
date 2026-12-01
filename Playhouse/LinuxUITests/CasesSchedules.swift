import Foundation

extension LinuxUIFixture {
    static let schedulesPageSource = """
        function Page() {
          var props = Playhouse.useProps();
          var id = props.plugin.id;
          var result = React.useState("idle");
          var schedules = props.schedules;
          var tasks = schedules ? schedules.tasks : [];
          function act(name, call) {
            return h(Button, { testID: id + "-" + name, style: "bordered", onPress: function () {
              call().then(function (value) { result[1](name + ": " + JSON.stringify(value)); }, function (error) { result[1](name + ": " + error.code); });
            } }, h(Text, { size: 11 }, name));
          }
          return h(Stack, { spacing: 4, align: "leading" },
            h(Text, { size: 11, testID: id + "-count" }, schedules ? tasks.length + " scheduled" : "no schedules"),
            h(Text, { size: 11, testID: id + "-ids" }, tasks.map(function (task) { return task.id; }).join(",")),
            h(Text, { size: 11, testID: id + "-kinds" }, tasks.map(function (task) { return task.schedule.kind + (task.schedule.paused ? " paused" : ""); }).join(",")),
            h(Text, { size: 11, testID: id + "-approval" }, schedules ? "approval " + schedules.needsLoginItemsApproval : "no approval"),
            h(Text, { size: 11, testID: id + "-result" }, result[0]),
            h(Stack, { axis: "h", spacing: 4 },
              act("new-recurring", function () { return Playhouse.ui.newTask({ schedule: "recurring" }); }),
              act("new-once", function () { return Playhouse.ui.newTask({ schedule: "once" }); }),
              act("new-plain", function () { return Playhouse.ui.newTask(); }),
              act("new-weekly", function () { return Playhouse.ui.newTask({ schedule: "weekly" }); }),
              act("login-items", function () { return Playhouse.ui.openLoginItems(); })));
        }
        Playhouse.render(h(Page));
        """
    // case-contract: test_plugin_main_sidebar_schedules_context_and_new_task | A plugin at the board's mainSidebar placement gets `props.schedules`: `tasks`, the scheduled tasks exactly as `schedule list` returns them (soonest first, each with its schedule's kind and paused state), and `needsLoginItemsApproval`; with no schedules the list is empty, and a conversation sidebar plugin gets no schedules. ui.newTask (with schedule "recurring", "once" or none) and ui.openLoginItems are host calls only the board answers: a conversation sidebar plugin is refused as unavailable, and any other schedule is invalid_argument. The board's Scheduled Tasks button and popover are the built-in scheduled-tasks popover plugin, which can't be rendered headlessly (invalid_argument). In the window, a mainSidebar page plugin lists the schedules and follows them live as one is paused, and its ui.newTask opens a new task with the schedule picker up; disabling the built-in Scheduled Tasks removes its sidebar button, and enabling it brings back the button, which opens the Scheduled Tasks popover.

    func test_plugin_main_sidebar_schedules_context_and_new_task() throws {
        try launchApp()
        let plugin = dataDirectory.appendingPathComponent("plugins/schedules-probe", isDirectory: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        let manifest = ["id": "schedules-probe", "name": "Schedules Probe", "icon": "calendar",
                        "placement": "mainSidebar", "presentation": "page"]
        try JSONSerialization.data(withJSONObject: manifest).write(to: plugin.appendingPathComponent("plugin.json"))
        try Self.schedulesPageSource.write(to: plugin.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        _ = try cli(["plugin", "refresh"])

        let page = "plugin-surface-schedules-probe"
        let entry = "plugin-entry-schedules-probe"
        try click(waitFor(entry))
        _ = try waitFor(page)
        func probe(_ name: String, text: String) throws {
            _ = try waitFor("schedules-probe-" + name) { $0.text == text }
        }
        try probe("count", text: "0 scheduled")
        try probe("approval", text: "approval false")

        let once = try createTask("Plugin one-time schedule")
        let recurring = try createTask("Plugin daily schedule")
        let due = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 86_400))
        _ = try cli(["schedule", "set", once, "--prompt", "Tell me a story.", "--once", due])
        _ = try cli(["schedule", "set", recurring, "--prompt", "Summarize the day.", "--repeat", "daily",
                     "--time", "09:00", "--title", "Daily summary"])
        let tasks = try cli(["schedule", "list"])["tasks"] as? [[String: Any]] ?? []
        let listed = tasks.compactMap { $0["id"] as? String }
        try assert(Set(listed) == Set([once, recurring]), "The list contains both actual scheduled tasks")
        try probe("count", text: "2 scheduled")
        try probe("ids", text: listed.joined(separator: ","))
        let kinds = [once: "once", recurring: "recurring"]
        try probe("kinds", text: listed.compactMap { kinds[$0] }.joined(separator: ","))
        _ = try cli(["schedule", "pause", recurring])
        _ = try waitFor("schedules-probe-kinds") { $0.text?.contains("recurring paused") == true }
        try attach("live-schedules")
        try attach("live-schedules-page", elementID: page)

        try click(waitFor("schedules-probe-new-weekly"))
        try probe("result", text: "new-weekly: invalid_argument")
        try click(waitFor("schedules-probe-new-recurring"))
        _ = try waitFor("schedule-hint")
        _ = try waitFor("schedule-title-field")
        try attach("plugin-opens-recurring-schedule")
        try keys("Escape")
        try waitForScheduleElementToClose("schedule-hint")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor(page)
        try probe("count", text: "2 scheduled")
        try click(waitFor("plugin-surface-close"))
        try waitForScheduleElementToClose(page)

        let nativeEntry = "plugin-entry-scheduled-tasks"
        _ = try waitFor(nativeEntry)
        _ = try cli(["plugin", "disable", "--id", "scheduled-tasks"])
        try waitForScheduleElementToClose(nativeEntry)
        try attach("scheduled-tasks-disabled")
        _ = try cli(["plugin", "enable", "--id", "scheduled-tasks"])
        try click(waitFor(nativeEntry))
        _ = try waitFor("scheduled-task-row-\(once)")
        _ = try waitFor("scheduled-task-row-\(recurring)")
        try attach("scheduled-tasks-enabled")
    }

    private func waitForScheduleElementToClose(_ id: String) throws {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            if try query(id) == nil { return }
            Thread.sleep(forTimeInterval: 0.1)
        } while ContinuousClock.now < deadline
        try? attach("failure-window")
        throw LinuxUITestFailure(message: "Visible element did not close: \(id)")
    }

    // case-contract: test_schedule_one_time_task_fires_when_due | A task whose conversation hasn't started is scheduled once (the composer's schedule hint, or schedule set --once); scheduling saves the prompt as the schedule's own payload without starting a turn, keeps the task in Backlog with a clock badge, and lists it in schedule list. A task with its own title keeps it, while an untitled task scheduled once (from the composer or schedule set) shows Generating title… and is then named from its prompt by the provider's title turn, as a first send would, without starting a conversation turn. Removing the schedule in the hint before Send turns the clock button off and returns Send to sending. A time in the past or a blank prompt is rejected with invalid_argument. A tick before the time does nothing; a tick 30 minutes after it, inside the one-hour grace period, sends the scheduled prompt to the provider, clears the schedule, and the task follows the ordinary board lifecycle. A second tick doesn't run it again. An existing conversation still shows scheduling, offers one-time messages only, preserves its lifecycle state, keeps the scheduled message in the composer as its unsent draft while Send returns to sending, and sends the due message, including edits made to that draft since it was scheduled, to that same task and conversation, preserving its Claude session or Codex thread identifier; once it is sent, the draft is cleared from storage and from the open composer. The app bundle carries the scheduler LaunchAgent (<bundle-id>.scheduler.plist running playhouse-cli schedule tick every 60 seconds), and a plain tick on the real clock fires a schedule that has come due.
    func test_schedule_one_time_task_fires_when_due() throws {
        try launchApp()
        try cli(["settings", "set-parent", URL(fileURLWithPath: workspace).deletingLastPathComponent().path])
        let data = ProcessInfo.processInfo.environment
        guard let executable = data["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] else {
            throw LinuxUITestFailure(message: "Missing Claude protocol fixture")
        }
        let formatter = ISO8601DateFormatter()
        let schedule = "schedule-task-button"
        let send = "send-message-button"
        let composer = "message-composer"
        let hint = "schedule-hint"
        let date = "schedule-date-picker"

        func setup(_ title: String, prompt: String) throws -> String {
            let created = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.",
                                   "--root", workspace, "--provider", "claude"])
            guard let id = created["id"] as? String else { throw LinuxUITestFailure(message: "Missing task ID") }
            try click(waitFor("task-card-\(id)"))
            try editScheduleField(composer, value: prompt)
            _ = try waitFor(send) { $0.enabled && $0.name == "Send message" }
            return id
        }
        func armSchedule() throws {
            try click(waitFor(schedule))
            _ = try waitFor(date)
            try click(waitFor("schedule-done-button") { $0.enabled })
            try waitForScheduleElementToClose(hint)
        }
        func task(_ id: String) throws -> [String: Any] { try cli(["task", "get", id]) }
        func tick(_ at: Date? = nil) throws -> [String] {
            var args = ["schedule", "tick"]
            if let at { args += ["--now", formatter.string(from: at)] }
            return (try cli(args)["fired"] as? [[String: Any]] ?? []).compactMap { $0["taskID"] as? String }
        }
        func recordedPrompts() throws -> [String] {
            let file = URL(fileURLWithPath: executable + ".history")
            guard FileManager.default.fileExists(atPath: file.path) else { return [] }
            let contents = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            return (contents?["turns"] as? [[String: Any]] ?? []).compactMap { $0["userText"] as? String }
        }

        let prompt = "Tell me a story."
        let first = try setup("Scheduled once", prompt: prompt)
        let badge = "task-schedule-badge-\(first)"
        _ = try waitFor(schedule) { $0.value == "Off" }
        try click(waitFor(schedule))
        let initialDate = try waitFor(date)
        guard let validDateText = initialDate.text else { throw LinuxUITestFailure(message: "Missing default schedule date") }
        try assert(try query("schedule-title-field") == nil, "Only a recurring task asks for a title")
        try editScheduleField(date, value: "2000-01-01 09:00")
        _ = try waitFor("schedule-done-button") { !$0.enabled }
        try attach("schedule-past-date-rejected")
        try editScheduleField(date, value: validDateText)
        try attach("one-time-schedule-picker")
        try click(waitFor("schedule-done-button") { $0.enabled })
        try waitForScheduleElementToClose(hint)
        _ = try waitFor(send) { $0.name == "Schedule task" }
        _ = try waitFor(schedule) { $0.value == "On" }
        try assert(try task(first)["schedule"] == nil, "Selecting a schedule does not save it until Send")
        try attach("send-changes-to-schedule")

        try click(waitFor(schedule))
        try click(waitFor("schedule-remove-button"))
        try waitForScheduleElementToClose(hint)
        _ = try waitFor(send) { $0.name == "Send message" }
        _ = try waitFor(schedule) { $0.value == "Off" }
        try attach("schedule-removed-before-send")

        try armSchedule()
        try click(waitFor(send) { $0.name == "Schedule task" && $0.enabled })
        _ = try waitFor(badge)
        let queued = try task(first)
        guard let once = queued["schedule"] as? [String: Any],
              let time = once["scheduledAt"] as? String, let due = formatter.date(from: time) else {
            throw LinuxUITestFailure(message: "The committed task has no schedule date")
        }
        try assert(queued["status"] as? String == "Backlog" && queued["title"] as? String == "Scheduled once" &&
                   once["kind"] as? String == "once" && once["prompt"] as? String == prompt, "The scheduled payload and title are persisted")
        try assert(try recordedPrompts().isEmpty, "Scheduling a named task does not start a provider turn")
        try attach("scheduled-task-on-board")
        try attach("scheduled-task-clock", elementID: badge)

        let titlePrompt = "Summarize the release notes."
        let untitled = try setup("Untitled task", prompt: titlePrompt)
        try armSchedule()
        try click(waitFor(send) { $0.name == "Schedule task" && $0.enabled })
        let namedCard = "task-card-\(untitled)"
        _ = try waitFor(namedCard) { $0.name == "Generated Claude title" }
        _ = try waitFor("task-schedule-badge-\(untitled)")
        let titled = try task(untitled)
        try assert(titled["status"] as? String == "Backlog" &&
                   (titled["schedule"] as? [String: Any])?["prompt"] as? String == titlePrompt, "Generating a title preserves the scheduled task")
        let turns = try recordedPrompts()
        try assert(turns.count == 1 && turns[0].hasPrefix("Write a concise task title") && turns[0].hasSuffix(titlePrompt) &&
                   !turns[0].contains("Fixture task description."), "Exactly one title turn uses the scheduled text")
        try attach("scheduled-title-generated", elementID: namedCard)
        _ = try cli(["schedule", "clear", untitled])

        for (text, at) in [(prompt, Date().addingTimeInterval(-300)), (" ", Date().addingTimeInterval(7200))] {
            let result = try cliEnvelope(["schedule", "set", first, "--prompt", text, "--once", formatter.string(from: at)], status: 2)
            try assert((result["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "Invalid schedule arguments are rejected")
        }
        try assert(try tick(due.addingTimeInterval(-600)).isEmpty, "The schedule is not sent early")
        try assert(try tick(due.addingTimeInterval(1800)) == [first], "The schedule fires inside the grace period")
        let delivered = try waitForScheduledTask(first) { $0["status"] as? String == "Review" }
        guard let session = delivered["claudeSessionID"] as? String else { throw LinuxUITestFailure(message: "Missing first Claude session") }
        try waitForScheduleElementToClose(badge)
        try assert(try recordedPrompts().contains(prompt), "The scheduled prompt reached Claude")
        try assert(try tick(due.addingTimeInterval(2400)).isEmpty, "The first scheduled turn only fires once")
        try attach("scheduled-task-after-delivery")

        try click(waitFor("task-card-\(first)"))
        let followUp = "Send a scheduled follow-up."
        let revised = "Send an edited scheduled follow-up."
        try editScheduleField(composer, value: followUp)
        try click(waitFor(schedule))
        _ = try waitFor("schedule-one-time-only")
        _ = try waitFor(date)
        try assert(try query("schedule-kind-picker") == nil, "An existing conversation only schedules one-time messages")
        try attach("one-time-follow-up-picker", elementID: hint)
        try click(waitFor("schedule-done-button"))
        try click(waitFor(send) { $0.name == "Schedule message" && $0.enabled })
        let pending = try waitForScheduledTask(first) { ($0["schedule"] as? [String: Any])?["prompt"] as? String == followUp }
        guard let followUpTime = (pending["schedule"] as? [String: Any])?["scheduledAt"] as? String,
              let next = formatter.date(from: followUpTime) else { throw LinuxUITestFailure(message: "Missing follow-up date") }
        try assert(pending["status"] as? String == "Review" && pending["savedPrompt"] as? String == followUp, "The follow-up remains a draft and preserves Review")
        _ = try waitFor(send) { $0.name == "Send message" }
        _ = try waitFor(composer) { $0.text == followUp }
        _ = try waitFor(schedule) { $0.value == "On" }
        try attach("scheduled-follow-up-waits")
        print("One-time GTK 2/4: edit saved follow-up")
        try editScheduleField(composer, value: revised)
        _ = try waitForScheduledTask(first) { $0["savedPrompt"] as? String == revised }
        print("One-time GTK 3/4: deliver edited follow-up")
        try assert(try tick(next.addingTimeInterval(600)) == [first], "The follow-up runs the original task")
        let completed = try waitForScheduledTask(first) {
            $0["hasUnsentDraft"] as? Bool == false && $0["schedule"] == nil
        }
        try assert(completed["claudeSessionID"] as? String == session, "The follow-up keeps the original Claude session")
        // The schedule clears when the run is claimed, before the fixture records the turn it receives.
        _ = try waitUntil(timeout: .seconds(30), "The edited follow-up reaches Claude") { try recordedPrompts().contains(revised) }
        try assert(!recordedPrompts().contains(followUp), "Only the edited scheduled draft reaches Claude")
        let history = (try cli(["conversation", "history", first])["messages"] as? [[String: Any]] ?? [])
        try assert(history.contains { $0["role"] as? String == "user" && $0["text"] as? String == revised },
                   "The delivered follow-up is in history")
        // The GTK window re-lays out the whole transcript after each streamed change (see "What a
        // Linux port still has to do"), so its rows take longer to settle than on macOS.
        _ = try waitFor("user-message-*", containing: revised, timeout: .seconds(20))
        _ = try waitFor(composer) { ($0.text ?? "").isEmpty }
        try attach("scheduled-follow-up-delivered")
        try attach("delivered-draft-clears", elementID: composer)

        print("One-time GTK 4/4: run real-clock tick")
        let real = try cli(["task", "create", "--title", "Due on the real clock", "--prompt", prompt, "--provider", "claude", "--root", workspace])
        guard let realID = real["id"] as? String else { throw LinuxUITestFailure(message: "Missing real-clock task ID") }
        let soon = Date().addingTimeInterval(3)
        _ = try cli(["schedule", "set", realID, "--prompt", prompt, "--once", formatter.string(from: soon)])
        Thread.sleep(forTimeInterval: max(0, soon.timeIntervalSinceNow) + 1)
        try assert(try tick() == [realID], "A plain tick uses the clock")
        _ = try waitForScheduledTask(realID) { $0["status"] as? String == "Review" }

        // The package's systemd user timer is Linux's counterpart of the Mac bundle's LaunchAgent.
        let service = try String(contentsOfFile: "\(scripts)/playhouse-scheduler.service", encoding: .utf8)
        let timer = try String(contentsOfFile: "\(scripts)/playhouse-scheduler.timer", encoding: .utf8)
        func lines(_ unit: String) -> Set<String> {
            Set(unit.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        }
        try assert(lines(service).contains("ExecStart=/usr/bin/playhouse-cli schedule tick"), "The scheduler service runs schedule tick")
        try assert(lines(timer).isSuperset(of: ["OnActiveSec=60s", "OnUnitActiveSec=60s", "WantedBy=timers.target"]),
                   "The scheduler timer ticks every 60 seconds in the user's session")
    }

    private func editScheduleField(_ id: String, value: String) throws {
        try click(waitFor(id))
        try keys("ctrl+a")
        _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", value])
        _ = try waitFor(id) { $0.text == value }
    }

    private func waitForScheduledTask(_ id: String, where condition: ([String: Any]) throws -> Bool) throws -> [String: Any] {
        let deadline = ContinuousClock.now + .seconds(25)
        var last: [String: Any] = [:]
        repeat {
            last = try cli(["task", "get", id])
            if try condition(last) { return last }
            Thread.sleep(forTimeInterval: 0.1)
        } while ContinuousClock.now < deadline
        try? attach("failure-scheduling-state")
        let fields = ["title", "status", "savedPrompt", "hasUnsentDraft", "schedule"].map { "\($0)=\(String(describing: last[$0]))" }
        throw LinuxUITestFailure(message: "Task did not reach the expected scheduling state: \(id). \(fields.joined(separator: ", "))")
    }

    // case-contract: test_schedule_missed_beyond_grace_is_blocked | A scheduled run more than one hour late is not started. A one-time task lands in Blocked with a 'Missed scheduled run' message and its prompt kept as an unsent draft, and sending that draft starts it. A recurring schedule ticked a week late creates exactly one Blocked run task linked to its schedule, skips the older missed occurrences, and moves its next run into the future. A due run whose provider can't start lands in Blocked saying the scheduled run couldn't start, with its prompt kept as the draft.
    func test_schedule_missed_beyond_grace_is_blocked() throws {
        try launchApp()
        try cli(["settings", "set-parent", URL(fileURLWithPath: workspace).deletingLastPathComponent().path])
        guard let executable = ProcessInfo.processInfo.environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] else {
            throw LinuxUITestFailure(message: "Missing Claude protocol fixture")
        }
        let formatter = ISO8601DateFormatter()
        let prompt = "Tell me a story."
        func make(_ title: String) throws -> String {
            let result = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.",
                                  "--root", workspace, "--provider", "claude"])
            guard let id = result["id"] as? String else { throw LinuxUITestFailure(message: "Missing scheduled task ID") }
            return id
        }
        func setOnce(_ id: String, at date: Date) throws {
            _ = try cli(["schedule", "set", id, "--prompt", prompt, "--once", formatter.string(from: date)])
        }
        func blockedCard(_ id: String, reason: String) throws -> AccessibleElement {
            let column = try waitFor("column-blocked")
            let card = try waitFor("task-card-\(id)")
            _ = try waitFor("task-status-message-\(id)") { ($0.text ?? $0.name).hasPrefix(reason) }
            try assert(card.top >= column.top && card.bottom <= column.bottom &&
                       card.left >= column.left && card.right <= column.right, "The task is visibly in Blocked")
            return card
        }
        let once = try make("Missed once")
        let at = Date().addingTimeInterval(3600)
        try setOnce(once, at: at)
        let late = try cli(["schedule", "tick", "--now", formatter.string(from: at.addingTimeInterval(7200))])
        let dropped = (late["dropped"] as? [[String: Any]] ?? []).compactMap { $0["taskID"] as? String }
        try assert(dropped == [once], "An out-of-grace one-time task is dropped")
        let onceCard = try blockedCard(once, reason: "Missed scheduled run")
        try assert(!FileManager.default.fileExists(atPath: executable + ".history"), "The missed run starts no provider turn")
        try attach("missed-once-blocked")
        try attach("missed-once-reason", elementID: "task-status-message-\(once)")
        try click(onceCard)
        _ = try waitFor("message-composer") { $0.text == prompt }
        try attach("missed-once-draft")
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitForScheduledTask(once) { $0["status"] as? String == "Review" }
        let history = try cli(["conversation", "history", once])["messages"] as? [[String: Any]] ?? []
        try assert(history.contains { $0["role"] as? String == "user" && $0["text"] as? String == prompt }, "Sending the draft starts the missed task")
        try click(waitFor("back-to-board-button"))

        let recurring = try make("Weekly template")
        let template = try cli(["schedule", "set", recurring, "--prompt", prompt, "--repeat", "weekly",
                                "--weekday", "mon", "--time", "09:00", "--title", "Weekly report"])
        guard let firstRunTime = (template["schedule"] as? [String: Any])?["scheduledAt"] as? String,
              let firstRun = formatter.date(from: firstRunTime) else { throw LinuxUITestFailure(message: "Missing weekly occurrence") }
        let weekLate = firstRun.addingTimeInterval(7 * 86_400 + 7_200)
        let missed = try cli(["schedule", "tick", "--now", formatter.string(from: weekLate)])
        let missedRuns = missed["dropped"] as? [[String: Any]] ?? []
        guard missedRuns.count == 1, let run = missedRuns.first?["taskID"] as? String else {
            throw LinuxUITestFailure(message: "Older missed recurring runs did not collapse to one")
        }
        _ = try blockedCard(run, reason: "Missed scheduled run")
        let recorded = try cli(["task", "get", run])
        try assert(recorded["title"] as? String == "Weekly report" &&
                   recorded["scheduleSourceTaskID"] as? String == recurring &&
                   recorded["savedPrompt"] as? String == prompt && recorded["hasUnsentDraft"] as? Bool == true,
                   "One Blocked run retains its template and unsent draft")
        let advanced = try cli(["task", "get", recurring])
        let next = ((advanced["schedule"] as? [String: Any])?["scheduledAt"] as? String).flatMap { formatter.date(from: $0) }
        try assert(next.map { $0 > weekLate } == true, "The next recurrence advances beyond the tick")
        try attach("missed-weekly-blocked")
        try attach("missed-weekly-card", elementID: "task-card-\(run)")

        let unavailable = try make("Provider missing")
        let later = Date().addingTimeInterval(3600)
        try setOnce(unavailable, at: later)
        let response = try command("/usr/bin/env", ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE=none", cliPath, "schedule", "tick",
                                                      "--now", formatter.string(from: later.addingTimeInterval(300))])
        let envelope = try JSONSerialization.jsonObject(with: response) as? [String: Any]
        let fired = ((envelope?["result"] as? [String: Any])?["fired"] as? [[String: Any]] ?? []).compactMap { $0["taskID"] as? String }
        try assert(envelope?["ok"] as? Bool == true && fired == [unavailable], "The due run attempts to start the provider")
        _ = try waitForScheduledTask(unavailable) { $0["status"] as? String == "Blocked" }
        _ = try blockedCard(unavailable, reason: "The scheduled run couldn't start")
        let missing = try cli(["task", "get", unavailable])
        try assert(missing["savedPrompt"] as? String == prompt && missing["hasUnsentDraft"] as? Bool == true,
                   "The unavailable provider's prompt is still the draft")
        try attach("failed-scheduled-run")
        try attach("failed-scheduled-run-reason", elementID: "task-status-message-\(unavailable)")
    }
}

extension LinuxUIFixture {
    static let casesSchedules: [String: LinuxUICase] = [
        "test_plugin_main_sidebar_schedules_context_and_new_task": { try $0.test_plugin_main_sidebar_schedules_context_and_new_task() },
        "test_schedule_one_time_task_fires_when_due": { try $0.test_schedule_one_time_task_fires_when_due() },
        "test_schedule_missed_beyond_grace_is_blocked": { try $0.test_schedule_missed_beyond_grace_is_blocked() },
    ]
}
