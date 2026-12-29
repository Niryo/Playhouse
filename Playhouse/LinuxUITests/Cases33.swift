import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases33.swift.
extension LinuxUIFixture {
    // case-contract: test_plugin_service_events_targeting_and_state | A plugin.json may list "events" (app events from PluginEvent's names, agent.finished included) for a background half next to any presentation, and a headless plugin is valid with only events; an unknown or repeated event, an mcpTools entry that isn't mcp__<server>__<tool>, or a headless plugin with neither commands nor events is reported in its errors. `plugin service --file` runs the script's Playhouse.service.on handlers headlessly in a fresh service runtime per event, where Playhouse.render does nothing: bridge calls are answered, ui calls are refused as unavailable, plugin.services is refused as invalid_argument, mcp.call and agent.run are unavailable unless --mock answers them (also by tool), agent.finished is injected with a fake result whose fields and context reach the handler beside payload, an unknown event is invalid_argument, and the report lists each event's handler count, the bridge calls, the state written and a throwing handler's error (exit 1). In a mounted UI (plugin render) Playhouse.service.on does nothing and mcp.call or agent.run is unavailable unless mocked. In the daemon, app.focus (from the window's activation or plugin event) wakes only the enabled plugins whose manifest lists it, collapsing quick repeats into one trailing run after the cooldown; a plugin's state change is targeted at it, so its own service hears a change made elsewhere while another plugin's service doesn't, and a service never hears its own writes, so a handler that saves on every change doesn't loop; two services that each write the other's state whenever their own changes stop after a bounded chain of events, each running four times for the eight events a chain may reach, instead of waking each other for as long as the daemon lives; the service writes state that the popover shows from its props, and a disabled plugin's service isn't woken by a focus that still reaches an enabled one. The first schedule tick of each minute delivers plugin.timer only to subscribed services. The popover shows two ticks after three calls across two minutes. A service whose previous timer run is still going skips that minute, so its runs never overlap, and hears the next one after it finishes. A timer sent with plugin event reaches the same services, and no domain event subscriber or mounted UI hears it. An enabled plugin that lists the timer counts as scheduled work in schedule agent, enabling or disabling a plugin rechecks the scheduler, and with every such plugin disabled no scheduled work is left.
    func test_plugin_service_events_targeting_and_state() throws {
        try writeInstalledPlugin("bad-events", source: Self.serviceQuietPluginSource, placement: "composerActions", presentation: "headless",
                                 extra: ["events": ["app.focus", "app.focus", "nope"], "mcpTools": ["slack_read"]])
        try writeInstalledPlugin("bare-headless", source: Self.serviceQuietPluginSource, placement: "composerActions", presentation: "headless")
        try writeInstalledPlugin("headless-service", source: Self.serviceQuietPluginSource, placement: "composerActions", presentation: "headless",
                                 extra: ["events": ["task.statusChanged", "agent.finished"], "mcpTools": ["mcp__claude_ai_Slack__slack_read_channel"]])
        try writeInstalledPlugin("focus-service", source: Self.serviceFocusPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Focus Service", icon: "bolt", extra: ["events": ["app.focus", "plugin.stateChanged"]])
        try writeInstalledPlugin("other-service", source: Self.serviceQuietPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Other Service", icon: "moon", extra: ["events": ["plugin.stateChanged", "task.statusChanged"]])
        try writeInstalledPlugin("focus-control", source: Self.serviceFocusPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Focus Control", icon: "bolt.circle", extra: ["events": ["app.focus"]])
        // macOS uses a 5 s cooldown. Each activation here (xdotool's synced window switches) and
        // each diagnostics read take longer than with XCUITest, so two quick activations could
        // spill past 5 s; what the case checks doesn't depend on the cooldown's length.
        let cooldownSeconds = 10.0
        let cooldown = ["PLAYHOUSE_E2E_PLUGIN_SERVICE_COOLDOWN_SECONDS": String(Int(cooldownSeconds))]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: cooldown)
        let listed = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]], "the plugins")
        func plugin(_ id: String) throws -> [String: Any] { try unwrap(listed.first { $0["id"] as? String == id }, id) }
        let badErrors = try plugin("bad-events")["errors"] as? [String] ?? []
        try assert(try plugin("bad-events")["valid"] as? Bool == false, "bad-events is invalid.")
        try assert(badErrors.contains { $0.contains(#"Unknown event "nope""#) } && badErrors.contains { $0.contains("app.focus is listed twice") }
                   && badErrors.contains { $0.contains(#""slack_read" in "mcpTools""#) }, "\(badErrors)")
        try assert((try plugin("bare-headless")["errors"] as? [String] ?? []).contains { $0.contains(#"an event in "events""#) }, "A bare headless plugin needs an event.")
        try assert(try plugin("headless-service")["valid"] as? Bool == true, "A headless plugin with only events is valid.")
        try assert(try plugin("headless-service")["events"] as? [String] == ["task.statusChanged", "agent.finished"], "headless-service's events.")

        // Headless runs of a file, with faked provider calls.
        let file = dataDirectory.appendingPathComponent("service-handlers.js")
        try Self.serviceHeadlessHandlersSource.write(to: file, atomically: true, encoding: .utf8)
        let finished = #"agent.finished:{"runID":"run-1","status":"done","result":{"title":"Reply to Dana"},"error":null,"context":{"kind":"slack-task","userId":"U7"}}"#
        let report = try unwrap(try runCLI(["plugin", "service", "--file", file.path, "--event", "app.focus", "--event", finished])["result"] as? [String: Any], "the report")
        try assert((report["errors"] as? [Any])?.count == 0, "\(report)")
        let state = try unwrap(report["state"] as? [String: Any], "the report's state")
        try assert(state["ui"] as? String == "unavailable", "A background half has no window.")
        try assert(state["mcp"] as? String == "unavailable", "mcp.call is faked headlessly.")
        try assert(state["run"] as? String == "unavailable", "agent.run is faked headlessly.")
        try assert(state["internal"] as? String == "invalid_argument", "Only the daemon delivers events to background halves.")
        let heardFinish = try unwrap(state["finished"] as? [String: Any], "the finished state")
        try assert(heardFinish["kind"] as? String == "slack-task", "\(heardFinish)")
        try assert(heardFinish["same"] as? Bool == true, "The injected result's fields sit beside payload.")
        let mocked = try unwrap(try runCLI(["plugin", "service", "--file", file.path, "--event", "app.focus",
                                            "--mock", #"mcp.call:mcp__claude_ai_Slack__slack_read_user_profile={"content":[{"type":"text","text":"Nir"}]}"#,
                                            "--mock", #"agent.run={"runID":"run-mocked"}"#])["result"] as? [String: Any], "the mocked report")
        try assert((mocked["state"] as? [String: Any])?["mcp"] as? String == "Nir", "\(mocked)")
        try assert((mocked["state"] as? [String: Any])?["run"] as? String == "run-mocked", "\(mocked)")
        let broken = try runCLI(["plugin", "service", "--file", file.path, "--event", #"task.statusChanged:{"taskID":"t","from":"Backlog","to":"Review"}"#], expectedStatus: 1)
        try assert(((broken["result"] as? [String: Any])?["errors"] as? [String] ?? []).contains { $0.contains("The move handler broke.") }, "\(broken)")
        try assert(cliErrorCode(try runCLI(["plugin", "service", "--file", file.path, "--event", "app.nope"], expectedStatus: 2)) == "invalid_argument", "An unknown event is refused.")
        // A mounted UI's provider calls need a mock too, and its service.on does nothing.
        let popover = dataDirectory.appendingPathComponent("popover-calls.js")
        try Self.servicePopoverCallsSource.write(to: popover, atomically: true, encoding: .utf8)
        func callResult(_ options: [String]) throws -> String {
            let rendered = try unwrap(try runCLI(["plugin", "render", "--file", popover.path] + options)["result"] as? [String: Any], "the render")
            return try unwrap(pluginTreeText(rendered["tree"], testID: "call-result"), "call-result")
        }
        try assert(try callResult(["--event", "call-mcp:onPress", "--event", "@app.focus"]) == "mcp unavailable", "A mounted UI's mcp.call is unavailable unmocked.")
        try assert(try callResult(["--event", "call-agent:onPress", "--mock", #"agent.run={"runID":"run-ui"}"#]) == "run run-ui", "A mocked agent.run answers.")
        let services = try unwrap((try runCLI(["plugin", "services"])["result"] as? [String: Any])?["services"] as? [[String: Any]], "the services")
        try assert(Set(services.compactMap { $0["pluginID"] as? String }) == ["focus-service", "other-service", "focus-control", "headless-service"],
                   "Only valid, enabled plugins with events have a background half: \(services)")

        func focusCount(_ id: String = "focus-service") -> Int { ((try? pluginState(id))?["focused"] as? Int) ?? 0 }
        // The launch's own focus may run first; once any trailing run is over, start from a known count.
        try refocusApp()
        try waitUntil(timeout: .seconds(20), "The window's focus reaches the service.") { focusCount() >= 1 }
        // A trailing run restarts the cooldown, so wait until the count holds still past one.
        var base = focusCount()
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: cooldownSeconds + 0.5)
            let now = focusCount()
            if now == base { break }
            base = now
        }
        try assert(try pluginState("other-service")["focused"] == nil, "A plugin whose manifest doesn't list app.focus isn't woken by it.")
        try assert(try pluginState("headless-service")["focused"] == nil, "headless-service doesn't list app.focus.")
        // Two quick activations: one run at once, one trailing run after the cooldown, no more.
        // Each must reach the daemon as its own app.focus, or the collapse below can't be judged.
        func focusTimeline() -> [String] {
            ((try? diagnosticEvents()) ?? []).compactMap { event in
                let kind = event["event"] as? String
                guard event["name"] as? String == "app.focus",
                      kind == "plugin.event.published" || (kind == "plugin.service.handled" && event["pluginID"] as? String == "focus-service")
                else { return nil }
                return "\(kind ?? "") \(event["timestamp"] ?? "")"
            }
        }
        func publishedCount() -> Int { focusTimeline().filter { $0.hasPrefix("plugin.event.published") }.count }
        let publishedBefore = publishedCount()
        // The second activation waits for the first to reach the app. Each takes well under the
        // cooldown, so both still fall within it.
        let quickRepeatStart = Date()
        try refocusApp()
        try waitUntil(timeout: .seconds(10), "The first quick activation publishes app.focus: \(focusTimeline())") { publishedCount() >= publishedBefore + 1 }
        try refocusApp()
        try waitUntil(timeout: .seconds(10), "Each quick activation publishes app.focus: \(focusTimeline())") { publishedCount() >= publishedBefore + 2 }
        let quickRepeat = Date().timeIntervalSince(quickRepeatStart)
        try assert(quickRepeat < cooldownSeconds, "Both activations fall within one cooldown, so the second can only run as the trailing run: \(quickRepeat) s")
        try waitUntil(timeout: .seconds(cooldownSeconds + 15), "Quick repeats collapse into one trailing run: \(focusCount()) from \(base), \(focusTimeline())") {
            self.focusCountIs(base + 2, of: "focus-service")
        }
        Thread.sleep(forTimeInterval: cooldownSeconds + 1)
        try assert(focusCount() == base + 2, "Two activations in one cooldown run the service twice, not more: \(focusCount()) from \(base)")
        // The second run trails the first by the cooldown, rather than running at once.
        let runs = focusTimeline().filter { $0.hasPrefix("plugin.service.handled") }
            .compactMap { ISO8601DateFormatter().date(from: String($0.split(separator: " ").last ?? "")) }.suffix(2)
        try assert(runs.count == 2, "Both runs are in the timeline: \(focusTimeline())")
        if let first = runs.first, let last = runs.last {
            // Diagnostics timestamps are whole seconds, so the cooldown reads as at least a second less.
            try assert(last.timeIntervalSince(first) >= cooldownSeconds - 1, "Quick repeats run once at once and once after the cooldown: \(focusTimeline())")
        }
        let entry = try waitFor("plugin-entry-focus-service", timeout: .seconds(10))
        try click(entry)
        _ = try waitForStableFrame("plugin-surface-focus-service", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The popover shows the service's state: \(pluginText(try? query("service-focused")))") {
            pluginText(try query("service-focused")) == "focused \(focusCount())"
        }
        try assert(pluginText(try query("service-active")) == "service false", "Playhouse.service.on does nothing in the mounted UI.")
        try attach("The popover shows the focus count its background half saved")
        // A state change is targeted at its plugin: its own service hears it and the open popover re-renders.
        _ = try runCLI(["plugin", "state", "--id", "focus-service", "--key", "note", "--value", #""hello""#])
        try waitUntil(timeout: .seconds(15), "The service heard its own state change: \(pluginText(try? query("service-heard")))") {
            pluginText(try query("service-heard")) == "heard focus-service:note"
        }
        try attach("The service's reaction to its state change reaches the open popover", elementID: "plugin-surface-focus-service")
        Thread.sleep(forTimeInterval: 1)
        try assert(try pluginState("focus-service")["heard"] as? [String] == ["focus-service:note"], "A service never hears its own writes, so it doesn't loop.")
        try assert(try pluginState("other-service")["heard"] == nil, "Another plugin's state change doesn't wake this service.")
        // Two services that keep waking each other stop once their chain of events is long enough.
        for pinger in ["ping-service", "pong-service"] {
            try writeInstalledPlugin(pinger, source: Self.servicePingPongSource, placement: "composerActions", presentation: "headless",
                                     extra: ["events": ["plugin.stateChanged"]])
        }
        _ = try runCLI(["plugin", "state", "--id", "ping-service", "--key", "ball", "--value", "0"])
        func hits(_ id: String) -> Int? { (try? pluginState(id))?["hits"] as? Int }
        try waitUntil(timeout: .seconds(30), "Each service runs four times in the chain: \(String(describing: hits("ping-service"))), \(String(describing: hits("pong-service")))") {
            hits("ping-service") == 4 && hits("pong-service") == 4
        }
        Thread.sleep(forTimeInterval: 2)
        try assert([hits("ping-service"), hits("pong-service")] == [4, 4], "The chain ends rather than looping for as long as the daemon lives.")
        // A move reaches the plugins that list it.
        _ = try runCLI(["plugin", "event", "task.statusChanged", "--payload", #"{"taskID":"t-1","from":"Backlog","to":"Review"}"#])
        try waitUntil(timeout: .seconds(15), "other-service hears the move.") { (try? self.pluginState("other-service"))?["moved"] as? String == "Review" }
        try waitUntil(timeout: .seconds(15), "headless-service hears the move.") { (try? self.pluginState("headless-service"))?["moved"] as? String == "Review" }
        try assert(try pluginState("other-service")["focused"] == nil, "Still never woken by focus.")
        try closePopover("plugin-surface-focus-service")
        // Disabled, its service isn't woken, while the same focus reaches an enabled plugin.
        _ = try runCLI(["plugin", "disable", "--id", "focus-service"])
        try waitForAbsence("plugin-entry-focus-service", timeout: .seconds(10))
        let before = focusCount()
        let control = focusCount("focus-control")
        Thread.sleep(forTimeInterval: cooldownSeconds + 0.5)
        try refocusApp()
        try waitUntil(timeout: .seconds(15), "The focus reaches an enabled plugin.") { focusCount("focus-control") > control }
        Thread.sleep(forTimeInterval: cooldownSeconds + 1)
        try assert(focusCount() == before, "A disabled plugin's service isn't woken.")
    }

    // case-contract: test_plugin_mcp_call_warm_session_and_allowlist | mcp.call (CLI mcp call, Playhouse.mcp.call) calls a fully qualified MCP tool through Claude Code's mcp_call control request with result_not_for_model and no model turn, answering the tool's {content, structuredContent, isError}; a burst of calls reuses one warm Claude Code session, which shuts down once idle, so the next call starts another. A tool Claude Code can't reach fails as tool_failed with its message, a tool slower than the call's timeout as timeout, a name that isn't mcp__<server>__<tool> is invalid_argument, a Claude Code that doesn't advertise mcp_call_result_not_for_model_v1 or no Claude Code at all is unavailable, and a plugin whose manifest lists mcpTools is refused any other tool as permission_denied, both from the CLI and from its own Playhouse.mcp.call, which sends its plugin id. An installed plugin's background half calls mcp.call on app.focus in the daemon and saves the result in its state, which its popover shows. A task move doesn't wait for a script handler stuck on a slow tool, which still finishes; a handler past the service timeout is given up on with its runtime and reported in diagnostics.
    func test_plugin_mcp_call_warm_session_and_allowlist() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-mcp")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        let profile = "mcp__claude_ai_Slack__slack_read_user_profile", search = "mcp__claude_ai_Slack__slack_search_public_and_private"
        try JSONSerialization.data(withJSONObject: [
            profile: ["content": [["type": "text", "text": "Nir Yosef"]]],
            search: ["content": [["type": "text", "text": "Dana"], ["type": "text", "text": "Omri"]], "structuredContent": ["count": 2], "isError": false],
        ]).write(to: URL(fileURLWithPath: executable + ".mcp-results"))
        // The window starts Claude Code sessions of its own (models, MCP status), so the
        // direct calls' sessions are told apart by the process each call reached.
        func sessions() -> Int { Set(fixtureLines(executable + ".mcp-calls").compactMap { $0["pid"] as? Int }).count }
        try writeInstalledPlugin("slack-reader", source: Self.serviceMcpPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Slack Reader", icon: "bubble.left", extra: ["events": ["app.focus"], "mcpTools": [search]])
        try writeInstalledPlugin("slow-service", source: Self.serviceSlowPluginSource, placement: "composerActions", presentation: "headless",
                                 extra: ["events": ["task.statusChanged"]])
        try launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["plugin", "refresh"])

        // The window's focus wakes the background half, which calls the tool with no model turn.
        try refocusApp()
        try waitUntil(timeout: .seconds(30), "The service saves the tool's result.") { ((try? self.pluginState("slack-reader"))?["people"] as? [String]) == ["Dana", "Omri"] }
        try click(waitFor("plugin-entry-slack-reader", timeout: .seconds(10)))
        _ = try waitForStableFrame("plugin-surface-slack-reader", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The popover shows what the service read: \(pluginText(try? query("mcp-people")))") {
            pluginText(try query("mcp-people")) == "Dana, Omri"
        }
        try attach("The popover shows the people its background half read with mcp.call")
        try attach("Slack DMs read by mcp.call, with no model turn", elementID: "plugin-surface-slack-reader")
        try closePopover("plugin-surface-slack-reader")
        let calls = fixtureLines(executable + ".mcp-calls")
        try assert(calls.last?["tool"] as? String == search, "\(calls)")
        try assert(calls.last?["resultNotForModel"] as? Bool == true, "\(calls)")
        try waitUntil(timeout: .seconds(15), "Playhouse.mcp.call sends the plugin's id, so its mcpTools refuse an unlisted tool.") {
            (try? self.pluginState("slack-reader"))?["denied"] as? String == "permission_denied"
        }

        // More calls reuse the warm session.
        let answer = try unwrap(try runCLI(["mcp", "call", "--tool", profile, "--arguments", #"{"user":"U1"}"#])["result"] as? [String: Any], "the answer")
        try assert(((answer["content"] as? [[String: Any]])?.first)?["text"] as? String == "Nir Yosef", "\(answer)")
        try assert(sessions() == 1, "A burst of calls starts Claude Code once: \(sessions())")
        try assert(!FileManager.default.fileExists(atPath: executable + ".history"), "No model turn ran.")
        let failed = try runCLI(["mcp", "call", "--tool", "mcp__linear__list_issues"], expectedStatus: 1)
        try assert(cliErrorCode(failed) == "tool_failed", "\(failed)")
        try assert(((failed["error"] as? [String: Any])?["message"] as? String ?? "").contains("MCP server not connected: linear"), "\(failed)")
        _ = try runCLI(["mcp", "call", "--tool", "slack_read"], expectedStatus: 2)
        let denied = try runCLI(["mcp", "call", "--tool", profile, "--plugin", "slack-reader"], expectedStatus: 1)
        try assert(cliErrorCode(denied) == "permission_denied", "A plugin's mcpTools catch a tool it didn't list.")

        // Idle, the session shuts down; the next call starts Claude Code again.
        _ = try runCLI(["mcp", "call", "--tool", profile], extraEnvironment: ["PLAYHOUSE_E2E_MCP_SESSION_IDLE_SECONDS": "1"])
        let pid = try unwrap(fixtureLines(executable + ".mcp-calls").last?["pid"] as? Int, "the session's pid")
        try waitUntil(timeout: .seconds(15), "The idle session's Claude Code exits.") { kill(pid_t(pid), 0) != 0 }
        _ = try runCLI(["mcp", "call", "--tool", profile])
        try assert(sessions() == 2, "After the idle shutdown, a call starts a new session: \(sessions())")

        // A slow tool: mcp.call's timeout, a move that doesn't wait for script handlers, and the handlers' own timeout.
        let channel = "mcp__claude_ai_Slack__slack_read_channel"
        try JSONSerialization.data(withJSONObject: [
            profile: ["content": [["type": "text", "text": "Nir Yosef"]]], channel: ["content": [["type": "text", "text": "hi"]]],
        ]).write(to: URL(fileURLWithPath: executable + ".mcp-results"))
        try JSONSerialization.data(withJSONObject: [channel: 4]).write(to: URL(fileURLWithPath: executable + ".mcp-call-delay"))
        let timedOut = try runCLI(["mcp", "call", "--tool", channel, "--timeout", "1"], expectedStatus: 1)
        try assert(cliErrorCode(timedOut) == "timeout", "\(timedOut)")
        let moved = try unwrap((try runCLI(["task", "create", "--title", "Slow plugin move", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["result"] as? [String: Any])?["id"] as? String)
        let started = Date()
        _ = try runCLI(["plugin", "event", "task.statusChanged", "--payload", #"{"taskID":"\#(moved)","from":"In Progress","to":"Review"}"#])
        try assert(Date().timeIntervalSince(started) < 3, "A move waits for the built-ins' reactions, not for script handlers.")
        try waitUntil(timeout: .seconds(30), "The slow handler still finishes.") { (try? self.pluginState("slow-service"))?["after"] as? String == "Review" }
        _ = try runCLI(["plugin", "event", "task.statusChanged", "--payload", #"{"taskID":"\#(moved)","from":"Review","to":"Done"}"#],
                       extraEnvironment: ["PLAYHOUSE_E2E_PLUGIN_SERVICE_TIMEOUT_SECONDS": "1"])
        try waitUntil(timeout: .seconds(15), "The handler starts.") { (try? self.pluginState("slow-service"))?["before"] as? String == "Done" }
        try waitUntil(timeout: .seconds(15), "The timed-out handlers are reported in diagnostics.") {
            ((try? self.diagnosticEvents()) ?? []).contains { $0["event"] as? String == "plugin.service.failed" && ($0["errors"] as? String ?? "").contains("didn't finish within 1 seconds") }
        }
        Thread.sleep(forTimeInterval: 5)
        try assert(try pluginState("slow-service")["after"] as? String == "Review", "A handler past its timeout is given up on, with its runtime.")

        // A Claude Code that can't call tools directly.
        let unsupported = try installClaudeFixture(named: "claude-fixture-ui-no-mcp-call")
        let refused = try runCLI(["mcp", "call", "--tool", profile], expectedStatus: 1, extraEnvironment: unsupported)
        try assert(cliErrorCode(refused) == "unavailable", "\(refused)")
        try assert(((refused["error"] as? [String: Any])?["message"] as? String ?? "").contains("can't call MCP tools directly"), "\(refused)")
        let none = try runCLI(["mcp", "call", "--tool", profile], expectedStatus: 1, extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"])
        try assert(cliErrorCode(none) == "unavailable", "\(none)")
    }

    // case-contract: test_plugin_agent_run_finishes_and_recovers | agent.run (CLI agent run, Playhouse.agent.run from the popover, which fills pluginID from props and passes its model, allowed tools, JSON schema and context) starts a non-persisted Claude Code run in the daemon with the given prompt, model, allowed tools and JSON schema and returns its runID at once; agent runs lists it as running, and nothing is heard while it runs. As many further runs held at once as the machine has CPUs, from another plugin, all start and are listed running, and the bridge still answers other requests at once while they run. When it ends, only that plugin's background half hears agent.finished with {runID, status, result, error, context}, never another plugin that listens for agent.finished: done with the schema's structured output as result, which the plugin's handler uses to create a board task, failed with Claude Code's error or after the run timeout, or cancelled after agent cancel (an unknown run is not_found); the run then leaves agent runs. A run cut off by its daemon dying, which it outlives, is reported failed with the error "interrupted" by the next daemon, with its context intact, and its orphaned Claude Code process is stopped; deleting a plugin stops its runs with no event. agent.run is refused for a plugin that doesn't list agent.finished or a missing prompt (invalid_argument), an unknown plugin (not_found) and a disabled plugin (unavailable).
    func test_plugin_agent_run_finishes_and_recovers() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-agent")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        try JSONSerialization.data(withJSONObject: ["title": "Reply to Dana", "prompt": "Answer Dana's question.", "nothingNew": false])
            .write(to: URL(fileURLWithPath: executable + ".agent-output"))
        let hold = URL(fileURLWithPath: executable + ".agent-hold")
        defer { try? FileManager.default.removeItem(at: hold) }
        try writeInstalledPlugin("slack-dms", source: Self.serviceAgentPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Slack DMs", icon: "bubble.left.and.bubble.right", extra: ["events": ["agent.finished"]])
        try writeInstalledPlugin("deaf-plugin", source: Self.serviceAgentPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Deaf Plugin", icon: "ear", extra: ["events": ["app.focus"]])
        try writeInstalledPlugin("listener-plugin", source: Self.serviceListenerPluginSource, placement: "composerActions", presentation: "headless",
                                 extra: ["events": ["agent.finished"]])
        try writeInstalledPlugin("burst-plugin", source: Self.serviceAgentPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Burst Plugin", icon: "bolt", extra: ["events": ["agent.finished"]])
        // Its own daemon, so killing it leaves the UI runner's shared one alone.
        let daemon = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).agents-\(UUID().uuidString.prefix(8))"]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemon)
        _ = try runCLI(["plugin", "refresh"], extraEnvironment: daemon)
        func finished() -> [String: Any]? { (try? pluginState("slack-dms", environment: daemon))?["finished"] as? [String: Any] }
        func agentRuns() throws -> [[String: Any]] {
            try unwrap((try runCLI(["agent", "runs"], extraEnvironment: daemon)["result"] as? [String: Any])?["runs"] as? [[String: Any]], "agent runs")
        }
        func runs() -> [[String: Any]] { fixtureLines(executable + ".agent-runs") }
        let schema = #"{"type":"object","properties":{"title":{"type":"string"}},"required":["title"]}"#
        func run(_ plugin: String = "slack-dms", user: String, kind: String = "slack-task", expectedStatus: Int32 = 0, extra: [String: String] = [:]) throws -> [String: Any] {
            try runCLI(["agent", "run", "--plugin", plugin, "--prompt", "Draft a task for \(user).", "--model", "opus",
                        "--allowed-tool", "mcp__claude_ai_Slack__slack_read_channel", "--json-schema", schema,
                        "--context", #"{"kind":"\#(kind)","userId":"\#(user)"}"#], expectedStatus: expectedStatus, extraEnvironment: daemon.merging(extra) { _, new in new })
        }
        try assert(cliErrorCode(try run("deaf-plugin", user: "U1", expectedStatus: 2)) == "invalid_argument", "A plugin must list agent.finished to run an agent.")
        try assert(cliErrorCode(try run("no-such-plugin", user: "U1", expectedStatus: 3)) == "not_found", "An unknown plugin is not_found.")
        try assert(cliErrorCode(try runCLI(["agent", "run", "--plugin", "slack-dms", "--prompt", "  "], expectedStatus: 2, extraEnvironment: daemon)) == "invalid_argument", "A prompt is required.")
        // The popover's Playhouse.agent.run fills its plugin id and passes every option.
        let pressed = try unwrap(try runCLI(["plugin", "render", "--plugin", "slack-dms", "--event", "dm-create-U7:onPress", "--mock", #"agent.run={"runID":"run-popover"}"#],
                                            extraEnvironment: daemon)["result"] as? [String: Any], "the render")
        let popoverCall = try unwrap((pressed["hostCalls"] as? [[String: Any]])?.first { $0["name"] as? String == "agent.run" }?["arguments"] as? [String: Any], "the agent.run call")
        try assert(popoverCall["pluginID"] as? String == "slack-dms", "\(popoverCall)")
        try assert(popoverCall["model"] as? String == "opus", "\(popoverCall)")
        try assert(popoverCall["allowedTools"] as? [String] == ["mcp__claude_ai_Slack__slack_read_channel", "mcp__claude_ai_Slack__slack_read_thread"], "\(popoverCall)")
        try assert((popoverCall["context"] as? [String: Any])?["userId"] as? String == "U7", "\(popoverCall)")
        try assert((popoverCall["jsonSchema"] as? [String: Any])?["required"] as? [String] == ["title", "prompt", "nothingNew"], "\(popoverCall)")
        _ = try runCLI(["plugin", "state", "--id", "slack-dms", "--key", "jobs", "--value", "null"], extraEnvironment: daemon)
        _ = try runCLI(["plugin", "disable", "--id", "deaf-plugin"], extraEnvironment: daemon)
        try assert(cliErrorCode(try run("deaf-plugin", user: "U1", expectedStatus: 1)) == "unavailable", "A disabled plugin can't run an agent.")
        func boardCardID(_ title: String) -> String? {
            guard let id = (try? taskRecord(named: title))??["id"] as? String else { return nil }
            return "task-card-\(id)"
        }

        // The popover's button starts the run; its background half creates the task when it ends.
        try Data().write(to: hold)
        let popoverID = "plugin-surface-slack-dms"
        try click(waitFor("plugin-entry-slack-dms", timeout: .seconds(10)))
        _ = try waitForStableFrame(popoverID, timeout: .seconds(10))
        try click(waitFor("dm-create-U7", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(15), "agent.run answers at once with its runID: \(pluginText(try? query("dm-job")))") { pluginText(try query("dm-job")) == "running" }
        let listed = try agentRuns()
        try assert(listed.count == 1, "\(listed)")
        try assert(listed.first?["running"] as? Bool == true, "\(listed)")
        try assert((listed.first?["context"] as? [String: Any])?["userId"] as? String == "U7", "\(listed)")
        let runID = try unwrap(listed.first?["runID"] as? String, "the runID")
        try waitUntil(timeout: .seconds(15), "The agent started.") { !runs().isEmpty }
        try assert(finished() == nil, "Nothing is heard while the agent runs.")
        try assert(runs().last?["model"] as? String == "opus", "\(runs())")
        try assert(runs().last?["allowedTools"] as? String == "mcp__claude_ai_Slack__slack_read_channel,mcp__claude_ai_Slack__slack_read_thread", "\(runs())")
        try assert(runs().last?["persisted"] as? Bool == false, "\(runs())")
        try attach("The popover started an agent run, which is still running", elementID: popoverID)
        // Closing the popover doesn't stop the run.
        try closePopover(popoverID)
        // As many more held runs as CPUs, from another plugin, leave the bridge answering at once.
        let burst = ProcessInfo.processInfo.activeProcessorCount
        // A kind its service ignores, so the burst leaves nothing on the board.
        for index in 0..<burst { _ = try run("burst-plugin", user: "B\(index)", kind: "burst") }
        try waitUntil(timeout: .seconds(120), "Every held run started: \(runs().count)") { runs().count == 1 + burst }
        let statusStarted = Date()
        _ = try runCLI(["status"], extraEnvironment: daemon)
        try assert(Date().timeIntervalSince(statusStarted) < 10, "The bridge answers at once while \(1 + burst) agent runs are held.")
        let held = try agentRuns()
        try assert(held.count == 1 + burst && held.allSatisfy { $0["running"] as? Bool == true }, "\(held)")
        try FileManager.default.removeItem(at: hold)
        try waitUntil(timeout: .seconds(30), "The plugin's service hears agent.finished.") { finished()?["status"] as? String == "done" }
        try assert(finished()?["runID"] as? String == runID, "\(String(describing: finished()))")
        try assert(finished()?["title"] as? String == "Reply to Dana", "\(String(describing: finished()))")
        let card = try unwrap(try taskRecord(named: "Reply to Dana"), "The service created the task from the structured result.")
        _ = try waitFor("task-card-\(try unwrap(card["id"] as? String))", timeout: .seconds(15))
        try click(waitFor("plugin-entry-slack-dms", timeout: .seconds(10)))
        _ = try waitForStableFrame(popoverID, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The reopened popover shows the result: \(pluginText(try? query("dm-finished")))") {
            pluginText(try query("dm-finished")) == "done U7 Reply to Dana"
        }
        try assert(pluginText(try query("dm-job")) == "no job", pluginText(try query("dm-job")))
        try attach("The agent's result created a task, and the popover shows it")
        try closePopover(popoverID)
        try waitUntil(timeout: .seconds(60), "Every run leaves agent runs once it ends.") { (try? agentRuns())?.isEmpty == true }

        // Failed, cancelled, and cut off with the daemon.
        try Data().write(to: URL(fileURLWithPath: executable + ".agent-fail"))
        let failedID = try unwrap((try run(user: "U8")["result"] as? [String: Any])?["runID"] as? String)
        try waitUntil(timeout: .seconds(30), "The failed run is reported.") { finished()?["runID"] as? String == failedID }
        try assert(finished()?["status"] as? String == "failed", "\(String(describing: finished()))")
        try assert(finished()?["error"] as? String == "The fixture agent failed on purpose.", "\(String(describing: finished()))")
        try assert(try taskRecord(named: "Slack task failed for U8: The fixture agent failed on purpose.") != nil, "The service files the failed run on the board.")
        try FileManager.default.removeItem(at: URL(fileURLWithPath: executable + ".agent-fail"))
        try Data().write(to: hold)
        let cancelledID = try unwrap((try run(user: "U9")["result"] as? [String: Any])?["runID"] as? String)
        try assert(cliErrorCode(try runCLI(["agent", "cancel", "--plugin", "slack-dms", "--run", "agent-run-nope"], expectedStatus: 3, extraEnvironment: daemon)) == "not_found", "An unknown run is not_found.")
        _ = try runCLI(["agent", "cancel", "--plugin", "slack-dms", "--run", cancelledID], extraEnvironment: daemon)
        try waitUntil(timeout: .seconds(30), "The cancelled run is reported.") { finished()?["runID"] as? String == cancelledID }
        try assert(finished()?["status"] as? String == "cancelled", "\(String(describing: finished()))")
        // Past its timeout, a run is stopped and fails.
        let timedID = try unwrap((try run(user: "U12", extra: ["PLAYHOUSE_E2E_PLUGIN_AGENT_TIMEOUT_SECONDS": "1"])["result"] as? [String: Any])?["runID"] as? String)
        try waitUntil(timeout: .seconds(30), "The timed-out run is reported.") { finished()?["runID"] as? String == timedID }
        try assert(finished()?["status"] as? String == "failed", "\(String(describing: finished()))")
        try assert(finished()?["error"] as? String == "The agent didn't finish within 1 seconds.", "\(String(describing: finished()))")
        try assert(try pluginState("listener-plugin", environment: daemon)["finished"] == nil, "Another plugin listening for agent.finished never hears slack-dms's runs.")
        let interruptedID = try unwrap((try run(user: "U10")["result"] as? [String: Any])?["runID"] as? String)
        func pid(of user: String) -> Int? { runs().first { ($0["prompt"] as? String ?? "").contains(user) }?["pid"] as? Int }
        try waitUntil(timeout: .seconds(15), "The U10 agent started.") { pid(of: "U10") != nil }
        let orphan = try unwrap(pid(of: "U10"))
        let firstPID = try unwrap(try daemonProcessID(environment: daemon), "the daemon's pid")
        kill(pid_t(firstPID), SIGKILL)
        try assert(kill(pid_t(orphan), 0) == 0, "The agent outlives its daemon.")
        try waitUntil(timeout: .seconds(20), "A fresh daemon takes over.") { ((try? self.daemonProcessID(environment: daemon)) ?? firstPID) != firstPID }
        // The service files it on the board (a test store's settings can't be read back across daemons).
        // The new daemon checks the store on its first event or listing.
        _ = try agentRuns()
        let interruptedTitle = "Slack task failed for U10: interrupted"
        try waitUntil(timeout: .seconds(30), "The next daemon reports the cut-off run, with its context, and the board shows it.") {
            guard let id = boardCardID(interruptedTitle) else { return false }
            return try query(id) != nil
        }
        try assert(!(try agentRuns().contains { $0["runID"] as? String == interruptedID }), "The cut-off run left the list.")
        try waitUntil(timeout: .seconds(10), "The orphaned agent is stopped.") { kill(pid_t(orphan), 0) != 0 }
        try attach("A run cut off with its daemon is reported as interrupted", elementID: try unwrap(boardCardID(interruptedTitle)))

        // Deleting the plugin stops its runs, with no event.
        _ = try run(user: "U11")
        try waitUntil(timeout: .seconds(15), "The U11 agent started.") { pid(of: "U11") != nil }
        let last = try unwrap(pid(of: "U11"))
        _ = try runCLI(["plugin", "delete", "--id", "slack-dms"], extraEnvironment: daemon)
        try assert(try agentRuns().count == 0, "Deleting the plugin stops its runs.")
        try waitUntil(timeout: .seconds(10), "The deleted plugin's agent is stopped.") { kill(pid_t(last), 0) != 0 }
        Thread.sleep(forTimeInterval: 1)
        try assert(try taskRecord(named: "Slack task cancelled for U11: The run was cancelled.") == nil, "A deleted plugin hears nothing of its stopped run.")
    }

    // case-contract: test_plugin_mcp_call_codex | mcp.call with provider codex (CLI mcp call --provider codex, Playhouse.mcp.call with {provider: "codex"}) calls the tool through the shared Codex app-server's mcpServer/tool/call on one ephemeral, read-only thread that a burst of calls reuses and that is released (thread/unsubscribe) once idle, with no turn, answering the tool's {content, structuredContent, isError}. A tool Codex can't reach fails as tool_failed with its message, one slower than the call's timeout as timeout, a Codex without mcpServer/tool/call or no Codex at all is unavailable, and a plugin's mcpTools refuse any other tool as permission_denied. A plugin's background half calls it on app.focus and saves the result in its state, which its popover shows.
    func test_plugin_mcp_call_codex() throws {
        let environment = try installCodexFixture(named: "codex-fixture-ui-mcp")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"])
        let profile = "mcp__claude_ai_Slack__slack_read_user_profile", search = "mcp__claude_ai_Slack__slack_search_public_and_private"
        try JSONSerialization.data(withJSONObject: [
            profile: ["content": [["type": "text", "text": "Nir Yosef"]]],
            search: ["content": [["type": "text", "text": "Dana"], ["type": "text", "text": "Omri"]], "structuredContent": ["count": 2], "isError": false],
        ]).write(to: URL(fileURLWithPath: executable + ".mcp-results"))
        func lines(_ suffix: String) -> [[String: Any]] { fixtureLines(executable + suffix) }
        try writeInstalledPlugin("codex-reader", source: Self.serviceCodexMcpPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Codex Reader", icon: "bubble.left", extra: ["events": ["app.focus"], "mcpTools": [search]])
        try launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["plugin", "refresh"])

        // The window's focus wakes the background half, which calls the tool through Codex with no turn.
        try refocusApp()
        try waitUntil(timeout: .seconds(30), "The service saves the Codex tool's result.") { ((try? self.pluginState("codex-reader"))?["people"] as? [String]) == ["Dana", "Omri"] }
        try click(waitFor("plugin-entry-codex-reader", timeout: .seconds(10)))
        _ = try waitForStableFrame("plugin-surface-codex-reader", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The popover shows what the service read: \(pluginText(try? query("mcp-people")))") {
            pluginText(try query("mcp-people")) == "Dana, Omri"
        }
        try attach("The popover shows the people its background half read through Codex")
        try attach("Slack DMs read by Codex's mcpServer-tool-call", elementID: "plugin-surface-codex-reader")
        try closePopover("plugin-surface-codex-reader")
        try assert(lines(".mcp-calls").last?["server"] as? String == "claude_ai_Slack", "\(lines(".mcp-calls"))")
        try assert(lines(".mcp-calls").last?["tool"] as? String == "slack_search_public_and_private", "\(lines(".mcp-calls"))")

        let answer = try unwrap(try runCLI(["mcp", "call", "--provider", "codex", "--tool", profile, "--arguments", #"{"user":"U1"}"#])["result"] as? [String: Any], "the answer")
        try assert(((answer["content"] as? [[String: Any]])?.first)?["text"] as? String == "Nir Yosef", "\(answer)")
        try assert((lines(".mcp-calls").last?["arguments"] as? [String: Any])?["user"] as? String == "U1", "\(lines(".mcp-calls"))")
        try assert(lines(".ephemeral-threads").count == 1, "A burst of calls reuses one ephemeral thread: \(lines(".ephemeral-threads"))")
        try assert(lines(".ephemeral-threads").first?["sandbox"] as? String == "read-only", "\(lines(".ephemeral-threads"))")
        try assert(Set(lines(".mcp-calls").compactMap { $0["threadId"] as? String }).count == 1, "\(lines(".mcp-calls"))")
        try assert(!FileManager.default.fileExists(atPath: executable + ".turn-starts"), "No turn ran.")
        let warm = try unwrap(lines(".ephemeral-threads").first?["threadId"] as? String, "the warm thread")
        _ = try runCLI(["mcp", "call", "--provider", "codex", "--tool", profile], extraEnvironment: ["PLAYHOUSE_E2E_MCP_SESSION_IDLE_SECONDS": "1"])
        try waitUntil(timeout: .seconds(15), "The idle thread is released.") { lines(".unsubscribed").contains { $0["threadId"] as? String == warm } }
        _ = try runCLI(["mcp", "call", "--provider", "codex", "--tool", profile])
        try assert(lines(".ephemeral-threads").count == 2, "After the release, a call starts a new thread.")
        let failed = try runCLI(["mcp", "call", "--provider", "codex", "--tool", "mcp__linear__list_issues"], expectedStatus: 1)
        try assert(cliErrorCode(failed) == "tool_failed", "\(failed)")
        try assert(((failed["error"] as? [String: Any])?["message"] as? String ?? "").contains("MCP server not connected: linear"), "\(failed)")
        try assert(cliErrorCode(try runCLI(["mcp", "call", "--provider", "codex", "--tool", profile, "--plugin", "codex-reader"], expectedStatus: 1)) == "permission_denied",
                   "A plugin's mcpTools refuse another tool.")

        let channel = "mcp__claude_ai_Slack__slack_read_channel"
        try JSONSerialization.data(withJSONObject: [channel: ["content": [["type": "text", "text": "hi"]]]]).write(to: URL(fileURLWithPath: executable + ".mcp-results"))
        try JSONSerialization.data(withJSONObject: [channel: 4]).write(to: URL(fileURLWithPath: executable + ".mcp-call-delay"))
        try assert(cliErrorCode(try runCLI(["mcp", "call", "--provider", "codex", "--tool", channel, "--timeout", "1"], expectedStatus: 1)) == "timeout", "A slow tool times out.")

        let unsupported = try installCodexFixture(named: "codex-fixture-ui-no-mcp-call")
        let refused = try runCLI(["mcp", "call", "--provider", "codex", "--tool", profile], expectedStatus: 1, extraEnvironment: unsupported)
        try assert(cliErrorCode(refused) == "unavailable", "\(refused)")
        try assert(((refused["error"] as? [String: Any])?["message"] as? String ?? "").contains("can't call MCP tools directly"), "\(refused)")
        try assert(cliErrorCode(try runCLI(["mcp", "call", "--provider", "codex", "--tool", profile], expectedStatus: 1, extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": "none"])) == "unavailable",
                   "No Codex is unavailable.")
        try assert(cliErrorCode(try runCLI(["mcp", "call", "--provider", "gemini", "--tool", profile], expectedStatus: 2)) == "invalid_argument", "An unknown provider is refused.")
    }

    // case-contract: test_plugin_agent_run_codex | agent.run with provider codex (CLI agent run --provider codex, Playhouse.agent.run from the popover with the plugin's provider) starts one turn on an ephemeral, read-only Codex thread of the shared app-server with no approvals, the prompt, the model and the JSON schema as outputSchema, and returns its runID at once; agent runs lists it as a running Codex run, and its thread is released (thread/unsubscribe) when the turn ends. When it ends, only that plugin's background half hears agent.finished: done with the final message parsed as the schema's structured output, which the plugin's handler uses to create a board task, failed with Codex's error, when the message isn't JSON for the schema, or after the run timeout, or cancelled after agent cancel, which interrupts the turn. A run cut off by its daemon dying is reported failed with the error "interrupted" by the next daemon, which also interrupts the orphaned turn on the app-server that outlived it. With no Codex installed, agent.run with provider codex is unavailable.
    func test_plugin_agent_run_codex() throws {
        let environment = try installCodexFixture(named: "codex-fixture-ui-agent")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"])
        let output = URL(fileURLWithPath: executable + ".agent-output")
        let answer = try JSONSerialization.data(withJSONObject: ["title": "Reply to Omri", "prompt": "Answer Omri's question.", "nothingNew": false])
        try answer.write(to: output)
        let hold = URL(fileURLWithPath: executable + ".agent-hold")
        defer { try? FileManager.default.removeItem(at: hold) }
        try writeInstalledPlugin("slack-dms", source: Self.serviceAgentPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Slack DMs", icon: "bubble.left.and.bubble.right", extra: ["events": ["agent.finished"]])
        try writeInstalledPlugin("listener-plugin", source: Self.serviceListenerPluginSource, placement: "composerActions", presentation: "headless",
                                 extra: ["events": ["agent.finished"]])
        // Its own daemon, so killing it leaves the UI runner's shared one alone.
        let daemon = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).codex-agents-\(UUID().uuidString.prefix(8))"]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemon)
        _ = try runCLI(["plugin", "refresh"], extraEnvironment: daemon)
        func finished() -> [String: Any]? { (try? pluginState("slack-dms", environment: daemon))?["finished"] as? [String: Any] }
        func runs() -> [[String: Any]] { fixtureLines(executable + ".agent-runs") }
        func interrupts() -> Int { ((try? String(contentsOfFile: executable + ".methods", encoding: .utf8)) ?? "").components(separatedBy: "\n").filter { $0 == "turn/interrupt" }.count }
        let schema = #"{"type":"object","properties":{"title":{"type":"string"}},"required":["title"]}"#
        func run(_ user: String, extra: [String: String] = [:]) throws -> String {
            try unwrap((try runCLI(["agent", "run", "--plugin", "slack-dms", "--provider", "codex", "--prompt", "Draft a task for \(user).", "--model", "gpt-5.5",
                                    "--json-schema", schema, "--context", #"{"kind":"slack-task","userId":"\#(user)"}"#],
                                   extraEnvironment: daemon.merging(extra) { _, new in new })["result"] as? [String: Any])?["runID"] as? String, "\(user)'s runID")
        }
        func boardCardID(_ title: String) -> String? {
            guard let id = (try? taskRecord(named: title))??["id"] as? String else { return nil }
            return "task-card-\(id)"
        }
        func boardShows(_ title: String) -> Bool {
            guard let id = boardCardID(title) else { return false }
            return ((try? query(id)) ?? nil) != nil
        }

        // The popover's button runs the agent on the plugin's provider; its background half creates the task.
        _ = try runCLI(["plugin", "state", "--id", "slack-dms", "--key", "provider", "--value", #""codex""#], extraEnvironment: daemon)
        try Data().write(to: hold)
        let popoverID = "plugin-surface-slack-dms"
        try click(waitFor("plugin-entry-slack-dms", timeout: .seconds(10)))
        _ = try waitForStableFrame(popoverID, timeout: .seconds(10))
        try click(waitFor("dm-create-U7", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(15), "agent.run answers at once with its runID: \(pluginText(try? query("dm-job")))") { pluginText(try query("dm-job")) == "running" }
        let listed = try unwrap((try runCLI(["agent", "runs"], extraEnvironment: daemon)["result"] as? [String: Any])?["runs"] as? [[String: Any]], "agent runs")
        try assert(listed.first?["provider"] as? String == "codex", "\(listed)")
        try assert(listed.first?["running"] as? Bool == true, "\(listed)")
        let runID = try unwrap(listed.first?["runID"] as? String, "the runID")
        try waitUntil(timeout: .seconds(15), "The Codex turn started.") { !runs().isEmpty }
        try assert(runs().last?["model"] as? String == "gpt-5.5", "\(runs())")
        try assert(runs().last?["sandbox"] as? String == "readOnly", "\(runs())")
        try assert(runs().last?["approvalPolicy"] as? String == "never", "\(runs())")
        try assert(((runs().last?["outputSchema"] as? [String: Any])?["required"] as? [String]) == ["title", "prompt", "nothingNew"], "\(runs())")
        try assert((runs().last?["threadId"] as? String ?? "").hasPrefix("ephemeral-"), "The run has an ephemeral thread of its own.")
        try assert(finished() == nil, "Nothing is heard while the agent runs.")
        try attach("The popover started a Codex agent run, which is still running", elementID: popoverID)
        try closePopover(popoverID)
        try FileManager.default.removeItem(at: hold)
        try waitUntil(timeout: .seconds(30), "The plugin's service hears agent.finished.") { finished()?["status"] as? String == "done" }
        try assert(finished()?["runID"] as? String == runID, "\(String(describing: finished()))")
        try assert(finished()?["title"] as? String == "Reply to Omri", "\(String(describing: finished()))")
        try waitUntil(timeout: .seconds(15), "The new task is on the board.") { boardShows("Reply to Omri") }
        let runThread = try unwrap(runs().first?["threadId"] as? String, "the run's thread")
        try waitUntil(timeout: .seconds(15), "The finished run's thread is released.") {
            fixtureLines(executable + ".unsubscribed").contains { $0["threadId"] as? String == runThread }
        }
        try click(waitFor("plugin-entry-slack-dms", timeout: .seconds(10)))
        _ = try waitForStableFrame(popoverID, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The reopened popover shows the result: \(pluginText(try? query("dm-finished")))") {
            pluginText(try query("dm-finished")) == "done U7 Reply to Omri"
        }
        try attach("The Codex agent's result created a task, and the popover shows it")
        try closePopover(popoverID)

        // Failed, unparsable, cancelled and timed out.
        try Data().write(to: URL(fileURLWithPath: executable + ".agent-fail"))
        let failedID = try run("U8")
        try waitUntil(timeout: .seconds(30), "The failed run is reported.") { finished()?["runID"] as? String == failedID }
        try assert(finished()?["status"] as? String == "failed", "\(String(describing: finished()))")
        try assert(finished()?["error"] as? String == "The fixture agent failed on purpose.", "\(String(describing: finished()))")
        try FileManager.default.removeItem(at: URL(fileURLWithPath: executable + ".agent-fail"))
        try Data("not json".utf8).write(to: output)
        let unparsedID = try run("U9")
        try waitUntil(timeout: .seconds(30), "The unparsable run is reported.") { finished()?["runID"] as? String == unparsedID }
        try assert(finished()?["status"] as? String == "failed", "\(String(describing: finished()))")
        try assert(finished()?["error"] as? String == "Codex returned no structured output for the JSON schema.", "\(String(describing: finished()))")
        try answer.write(to: output)
        try Data().write(to: hold)
        var before = interrupts()
        let cancelledID = try run("U10")
        _ = try runCLI(["agent", "cancel", "--plugin", "slack-dms", "--run", cancelledID], extraEnvironment: daemon)
        try waitUntil(timeout: .seconds(30), "The cancelled run is reported.") { finished()?["runID"] as? String == cancelledID }
        try assert(finished()?["status"] as? String == "cancelled", "\(String(describing: finished()))")
        try assert(interrupts() > before, "Cancelling interrupts the Codex turn.")
        let timedID = try run("U11", extra: ["PLAYHOUSE_E2E_PLUGIN_AGENT_TIMEOUT_SECONDS": "1"])
        try waitUntil(timeout: .seconds(30), "The timed-out run is reported.") { finished()?["runID"] as? String == timedID }
        try assert(finished()?["status"] as? String == "failed", "\(String(describing: finished()))")
        try assert(finished()?["error"] as? String == "The agent didn't finish within 1 seconds.", "\(String(describing: finished()))")
        try assert(try pluginState("listener-plugin", environment: daemon)["finished"] == nil, "Another plugin never hears slack-dms's runs.")

        // Cut off with its daemon; the app-server outlives it, and the next daemon interrupts the orphaned turn.
        before = interrupts()
        _ = try run("U12")
        try waitUntil(timeout: .seconds(15), "The U12 turn started.") { runs().contains { ($0["prompt"] as? String ?? "").contains("U12") } }
        let firstPID = try unwrap(try daemonProcessID(environment: daemon), "the daemon's pid")
        kill(pid_t(firstPID), SIGKILL)
        try waitUntil(timeout: .seconds(20), "A fresh daemon takes over.") { ((try? self.daemonProcessID(environment: daemon)) ?? firstPID) != firstPID }
        _ = try runCLI(["agent", "runs"], extraEnvironment: daemon)
        // The service files it on the board (a test store's settings can't be read back across daemons).
        let interruptedTitle = "Slack task failed for U12: interrupted"
        try waitUntil(timeout: .seconds(30), "The next daemon reports the cut-off run, and the board shows it.") { boardShows(interruptedTitle) }
        try waitUntil(timeout: .seconds(15), "The next daemon interrupts the orphaned Codex turn.") { interrupts() > before }
        try attach("A Codex run cut off with its daemon is reported as interrupted", elementID: try unwrap(boardCardID(interruptedTitle)))
        try assert(cliErrorCode(try runCLI(["agent", "run", "--plugin", "slack-dms", "--provider", "codex", "--prompt", "Go."], expectedStatus: 1,
                                           extraEnvironment: daemon.merging(["PLAYHOUSE_E2E_CODEX_EXECUTABLE": "none"]) { _, new in new })) == "unavailable",
                   "With no Codex installed, agent.run with provider codex is unavailable.")
    }

    // case-contract: test_provider_install_from_composer | With no CLI installed, providers list reports Claude Code, Codex CLI and OpenCode missing with their official curl installers, and the composer shows an Install AI provider button whose menu lists Claude, Codex and OpenCode instead of the provider picker, with no model and effort picker beside it. Installing Codex runs its installer once; Codex is then listed as installed and runs the task's turn without a restart, and the provider menu shows Codex with an Add Claude entry, with the model and effort picker back beside it. A new task whose default provider (Claude) is missing starts on the installed Codex instead, without changing the saved default. A failing installer reports its output and leaves Claude missing; adding Claude again installs it and switches the task to Claude, and adding OpenCode then installs it the same way and switches the task to OpenCode, leaving nothing to add. Installing a provider that is already installed doesn't rerun its installer, and an unknown provider is rejected.
    func test_provider_install_from_composer() throws {
        // The installer fixture installs each provider's CLI fixture into this folder, where the
        // provider executables point; until it runs, both providers read as not installed.
        let directory = dataDirectory.appendingPathComponent("provider-install", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("Playhouse bridge tests own this deterministic fixture (v1).\n".utf8).write(to: directory.appendingPathComponent(".playhouse-bridge-fixture"))
        let installer = directory.appendingPathComponent("provider-installer")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("provider-installer-fixture"), to: installer)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installer.path)
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: directory.appendingPathComponent("codex.payload"))
        try copyFixtureFile(at: fixture.root.appendingPathComponent("claude-fixture-ui"), to: directory.appendingPathComponent("claude.payload"))
        try copyFixtureFile(at: fixture.root.appendingPathComponent("opencode-fixture-ui"), to: directory.appendingPathComponent("opencode.payload"))
        codexFixtureExecutable = directory.appendingPathComponent("codex").path
        claudeFixtureExecutable = directory.appendingPathComponent("claude").path
        openCodeFixtureExecutable = directory.appendingPathComponent("opencode").path
        let installerEnvironment = ["PLAYHOUSE_E2E_PROVIDER_INSTALLER": installer.path]
        let installs = directory.appendingPathComponent("installs.log")
        func installLog() -> [String] {
            ((try? String(contentsOf: installs, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func statuses() throws -> [String: [String: Any]] {
            let listed = try unwrap(try runCLI(["providers", "list"])["result"] as? [[String: Any]], "the providers")
            return Dictionary(uniqueKeysWithValues: listed.compactMap { status in (status["provider"] as? String).map { ($0, status) } })
        }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: installerEnvironment)
        let missing = try statuses()
        try assert(missing["claude"]?["isInstalled"] as? Bool == false, "\(missing)")
        try assert(missing["codex"]?["isInstalled"] as? Bool == false, "\(missing)")
        try assert(missing["claude"]?["installCommand"] as? String == "curl -fsSL https://claude.ai/install.sh | bash", "\(missing)")
        try assert(missing["codex"]?["installCommand"] as? String == "curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh", "\(missing)")
        try assert(missing["opencode"]?["isInstalled"] as? Bool == false, "\(missing)")
        try assert(missing["opencode"]?["installCommand"] as? String == "curl -fsSL https://opencode.ai/v2/install | bash", "\(missing)")

        try openNewTaskConversation()
        var installTaskID = try taskID(named: "Untitled task")
        func providerLabel() -> String { ((try? query("conversation-provider-menu")) ?? nil)?.label ?? "" }
        func providerEnabled() -> Bool { ((try? query("conversation-provider-menu")) ?? nil)?.enabled == true }
        try waitUntil(timeout: .seconds(15), "With no provider installed the provider picker becomes Install AI provider: \(providerLabel())") {
            providerLabel() == "Install AI provider"
        }
        try assert(try query("provider-capabilities-notice") == nil, "No grey provider notice explains a missing CLI.")
        try assert(try query("model-picker-menu") == nil, "With no provider installed the model and effort picker is hidden.")
        try attachRegionScreenshot([try waitFor("conversation-provider-menu"), try waitFor("send-message-button")], named: "Install AI provider stands alone, with no model and effort picker")
        try click(waitFor("conversation-provider-menu"))
        let installClaude = try waitFor("conversation-provider-install-claude", timeout: .seconds(5))
        let installCodex = try waitFor("conversation-provider-install-codex")
        let installOpenCode = try waitFor("conversation-provider-install-opencode")
        try assert(installClaude.label == "Claude", "Install AI provider lists Claude: \(installClaude.label)")
        try assert(installCodex.label == "Codex", "Install AI provider lists Codex: \(installCodex.label)")
        try assert(installOpenCode.label == "OpenCode", "Install AI provider lists OpenCode: \(installOpenCode.label)")
        try assert(try query("conversation-provider-codex") == nil, "Nothing to switch to before an install.")
        try attach("Install AI provider lists the providers to install")
        try attachRegionScreenshot([installClaude, installCodex, installOpenCode], named: "Install AI provider menu: Claude, Codex and OpenCode")
        try click(installCodex)
        try moveMouseAway()
        try waitUntil(timeout: .seconds(30), "Installing Codex makes it the task's provider: \(providerLabel())") {
            providerLabel() == "Provider: Codex" && providerEnabled()
        }
        try assert(installLog() == ["codex"], "\(installLog())")
        try assert(try statuses()["codex"]?["isInstalled"] as? Bool == true, "Codex is installed.")
        try assert(try statuses()["claude"]?["isInstalled"] as? Bool == false, "Claude stays missing.")
        try assert(try taskRecord(id: installTaskID)?["conversationProvider"] as? String == "codex", "The task is on Codex.")
        _ = try waitFor("model-picker-menu", timeout: .seconds(10))

        try click(waitFor("conversation-provider-menu"))
        let codexRow = try waitFor("conversation-provider-codex", timeout: .seconds(5))
        try assert(try query("conversation-provider-claude") == nil, "Claude isn't offered to switch to while it's missing.")
        let addClaude = try waitFor("conversation-provider-install-claude")
        try assert(addClaude.label == "Add Claude", "The install entry reads Add Claude: \(addClaude.label)")
        try attach("Provider menu shows Codex and Add Claude")
        try attachRegionScreenshot([codexRow, addClaude], named: "Provider menu: Codex, then Add Claude")
        try keys("Escape")
        try waitForAbsence("conversation-provider-codex", timeout: .seconds(5))
        try moveMouseAway()

        // The installed Codex runs the turn, with no restart.
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Untitled task", prompt: "Hello from a freshly installed Codex.")
        try assert(FileManager.default.fileExists(atPath: directory.appendingPathComponent("codex.history").path), "The installed Codex ran the turn.")
        try attach("Installed Codex answers the turn")

        // A new task whose default provider is missing starts on the installed one, and the
        // saved default stays.
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        let firstTaskID = installTaskID
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openNewTaskConversation()
        installTaskID = try unwrap(try tasksFromBoardList().compactMap { $0["id"] as? String }.first { $0 != firstTaskID }, "the new task")
        try waitUntil(timeout: .seconds(15), "A new task on the missing Claude should move to the installed Codex.") {
            (try? self.taskRecord(id: installTaskID)?["conversationProvider"] as? String) == "codex"
        }
        try waitUntil(timeout: .seconds(10), providerLabel()) { providerLabel() == "Provider: Codex" && providerEnabled() }
        let keptDefault = try unwrap(try runCLI(["settings", "get"])["result"] as? [String: Any], "the settings")
        try assert(keptDefault["defaultProvider"] as? String == "claude", "Moving to the installed provider isn't the user's choice of default.")
        try attach("A new task on a missing default starts on the installed Codex")

        // A failing installer reports its output and leaves Claude missing.
        try "curl: (6) Could not resolve host: claude.ai\n".write(to: directory.appendingPathComponent("claude.install-fails"), atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(10), "The provider menu is enabled.") { providerEnabled() }
        try click(waitFor("conversation-provider-menu"))
        try click(waitFor("conversation-provider-install-claude", timeout: .seconds(5)))
        try moveMouseAway()
        func errorLabel() -> String { accessibleLabelOrValue(of: (try? query("codex-chat-error")) ?? nil) }
        try waitUntil(timeout: .seconds(20), "The installer's failure is shown: \(errorLabel())") { errorLabel().contains("Could not resolve host: claude.ai") }
        try assert(errorLabel().contains("Couldn't install Claude Code"), errorLabel())
        try assert(providerLabel() == "Provider: Codex", "A failed install keeps the task's provider: \(providerLabel())")
        try assert(try statuses()["claude"]?["isInstalled"] as? Bool == false, "Claude stays missing.")
        try attach("A failed Claude install shows the installer's error")
        try attachRegionScreenshot([try waitFor("codex-chat-error"), try waitFor("conversation-provider-menu")], named: "The installer's error above the composer")

        try FileManager.default.removeItem(at: directory.appendingPathComponent("claude.install-fails"))
        _ = try runCLI(["settings", "set-default-provider", "codex"])
        try click(waitFor("conversation-provider-menu"))
        try click(waitFor("conversation-provider-install-claude", timeout: .seconds(5)))
        try moveMouseAway()
        try waitUntil(timeout: .seconds(30), "Adding Claude installs it and switches to it: \(providerLabel())") { providerLabel() == "Provider: Claude" }
        try waitUntil(timeout: .seconds(10), "The task is on Claude.") { (try? self.taskRecord(id: installTaskID)?["conversationProvider"] as? String) == "claude" }
        try assert(installLog() == ["codex", "claude", "claude"], "\(installLog())")
        try assert(try query("codex-chat-error") == nil, "A successful install clears the error.")
        let chosenDefault = try unwrap(try runCLI(["settings", "get"])["result"] as? [String: Any], "the settings")
        try assert(chosenDefault["defaultProvider"] as? String == "claude", "\(chosenDefault)")
        try click(waitFor("conversation-provider-menu"))
        let addOpenCode = try waitFor("conversation-provider-install-opencode", timeout: .seconds(5))
        try assert(addOpenCode.label == "Add OpenCode", "OpenCode is still offered to add: \(addOpenCode.label)")
        try click(addOpenCode)
        try moveMouseAway()
        try waitUntil(timeout: .seconds(30), "Adding OpenCode installs it and switches to it: \(providerLabel())") { providerLabel() == "Provider: OpenCode" }
        try assert(installLog() == ["codex", "claude", "claude", "opencode"], "\(installLog())")
        try click(waitFor("conversation-provider-menu"))
        let claudeRow = try waitFor("conversation-provider-claude", timeout: .seconds(5))
        let codexRowAll = try waitFor("conversation-provider-codex")
        let openCodeRow = try waitFor("conversation-provider-opencode")
        try assert(try query("conversation-provider-install-claude") == nil && query("conversation-provider-install-codex") == nil
                   && query("conversation-provider-install-opencode") == nil, "With every provider installed there is nothing to add.")
        try attach("Every provider installed and OpenCode selected")
        try attachRegionScreenshot([claudeRow, codexRowAll, openCodeRow], named: "Provider menu with every provider installed")
        try keys("Escape")
        try waitForAbsence("conversation-provider-claude", timeout: .seconds(5))
        try moveMouseAway()

        _ = try runCLI(["providers", "install", "codex"], extraEnvironment: installerEnvironment)
        try assert(installLog() == ["codex", "claude", "claude", "opencode"], "An installed provider isn't installed again: \(installLog())")
        let unknown = try runCLI(["providers", "install", "gemini"], expectedStatus: 2, extraEnvironment: installerEnvironment)
        try assert(cliErrorCode(unknown) == "invalid_argument", "\(unknown)")
    }
}

extension LinuxUIFixture {
    static let cases33: [String: LinuxUICase] = [
        "test_plugin_service_events_targeting_and_state": { try $0.test_plugin_service_events_targeting_and_state() },
        "test_plugin_mcp_call_warm_session_and_allowlist": { try $0.test_plugin_mcp_call_warm_session_and_allowlist() },
        "test_plugin_agent_run_finishes_and_recovers": { try $0.test_plugin_agent_run_finishes_and_recovers() },
        "test_plugin_mcp_call_codex": { try $0.test_plugin_mcp_call_codex() },
        "test_plugin_agent_run_codex": { try $0.test_plugin_agent_run_codex() },
        "test_provider_install_from_composer": { try $0.test_provider_install_from_composer() },
    ]
}
