import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases36.swift.
extension LinuxUIFixture {
    /// The JSON lines the OpenCode fixture `executable` wrote to its `suffix` log.
    func openCodeLog(_ executable: String, _ suffix: String) throws -> [[String: Any]] {
        try jsonLines(URL(fileURLWithPath: executable + suffix))
    }

    func openCodeTurns(_ executable: String) throws -> [[String: Any]] {
        try openCodeLog(executable, ".history")
    }

    /// The fixture's turn whose prompt contains `prompt`, once no turn runs, as the macOS `waitForOpenCodeTurn`.
    func waitForOpenCodeTurn(_ executable: String, containing prompt: String, timeout: Duration = .seconds(30)) throws -> [String: Any] {
        var found: [String: Any]?
        try waitUntil(timeout: timeout, "The OpenCode turn \(prompt) runs and settles.") {
            found = try self.openCodeTurns(executable).last { ($0["prompt"] as? String ?? "").contains(prompt) }
            return try found != nil && self.noTurnIsRunning()
        }
        return try unwrap(found, "OpenCode turn \(prompt)")
    }

    func createOpenCodeTask(title: String, roots: [String]) throws -> String {
        var command = ["task", "create", "--title", title, "--prompt", "Fixture task description.", "--provider", "opencode"]
        for root in roots { command += ["--root", root] }
        return try unwrap(try cli(command)["id"] as? String, "created OpenCode task ID")
    }

    /// The manifest of the one OpenCode server this case's data folder records.
    func openCodeServerManifest() -> [String: Any]? {
        agentManifests().first { $0.kind == "opencode" }?.manifest
    }

    /// The sessions an OpenCode server records turns for.
    func openCodeServerTurns() -> Set<String> {
        Set(agentManifests().filter { $0.kind == "opencode" }.flatMap { Array(($0.manifest["turns"] as? [String: Any] ?? [:]).keys) })
    }

    /// How many answers in the window read exactly `text`.
    func openCodeShownAnswers(_ text: String) throws -> Int {
        try queryAll("assistant-message-*", containing: text).filter { $0.label == text || $0.name == text }.count
    }

    /// The window's picker reading of the selected model.
    func openCodePickerText() throws -> String {
        guard let picker = try query("model-picker-menu") else { return "" }
        return [picker.value ?? "", picker.label, picker.name].joined(separator: " ")
    }

    /// Opens a settled turn's work, as the macOS `expandActivityDetails`.
    @discardableResult
    func openCodeExpandActivity(timeout: Duration = .seconds(10)) throws -> Bool {
        guard try query("codex-activity-disclosure") != nil else { return false }
        guard try revealInConversation("codex-activity-disclosure") else { return false }
        var expanded = false
        try? waitUntil(timeout: timeout, "The turn's work opens.") {
            guard let control = try self.query("codex-activity-disclosure") else { return false }
            let value = control.value ?? ""
            if value.hasPrefix("Expanded") { expanded = true; return true }
            if value.hasPrefix("Collapsed") {
                try self.click(control)
                Thread.sleep(forTimeInterval: 0.5)
            }
            expanded = (try self.query("codex-activity-disclosure")?.value ?? "").hasPrefix("Expanded")
            return expanded
        }
        return expanded
    }

    /// Picks `option` in the model picker and closes the picker if the choice left it open.
    func openCodePickModel(_ option: String) throws {
        try click(waitFor("model-picker-menu"))
        try click(waitFor("model-option-\(option)", timeout: .seconds(10)))
        if try query("model-option-\(option)") != nil { try click(waitFor("model-picker-menu")) }
        try waitForAbsence("model-option-\(option)", timeout: .seconds(5))
    }

    /// The providers the badge of the `kind` row keyed `key` names, as `rowProviders`, for a key
    /// that itself ends in a provider's name (`oc-global-claude`), which `rowBadge` would trim.
    func openCodeRowProviders(_ kind: String, _ key: String) throws -> Set<String> {
        let row = "\(kind)-row-\(key)"
        _ = try waitFor(row, timeout: .seconds(10))
        let badges = try queryInside(row, id: "\(kind)-provider-\(key)-*").compactMap(\.id)
        let providers = ["claude", "codex", "opencode"]
        for badge in badges {
            let suffix = String(badge.dropFirst("\(kind)-provider-\(key)-".count))
            if suffix == "both" { return Set(providers) }
            let named = suffix.split(separator: "-").map(String.init)
            if !named.isEmpty && named.allSatisfy(providers.contains) { return Set(named) }
        }
        return []
    }

    /// A failed CLI response's error message (its description escapes apostrophes).
    func openCodeErrorMessage(_ response: [String: Any]) -> String {
        (response["error"] as? [String: Any])?["message"] as? String ?? ""
    }

    /// The plugin's saved state, as the macOS `pluginState`.
    func openCodePluginState(_ pluginID: String) throws -> [String: Any] {
        try unwrap((try runCLI(["plugin", "state", "--id", pluginID])["result"] as? [String: Any])?["state"] as? [String: Any], "plugin state")
    }

    /// The macOS suite's `serviceAgentPluginSource` (PlayhouseUITests+Cases33.swift), verbatim.
    static let openCodeServiceAgentPluginSource = #"""
var TASK_SCHEMA = { type: "object", properties: { title: { type: "string" }, prompt: { type: "string" }, nothingNew: { type: "boolean" } }, required: ["title", "prompt", "nothingNew"] };
function onCreate(userId) {
  var jobs = (Playhouse.props.state || {}).jobs || {};
  // The plugin's "provider" setting picks the agent; each has its own model names.
  var provider = (Playhouse.props.state || {}).provider;
  Playhouse.agent.run({ prompt: "Read the DMs of " + userId + " and draft a task.", provider: provider, model: provider === "codex" ? "gpt-5.5" : provider === "opencode" ? "fixture/fast" : "opus",
    allowedTools: ["mcp__claude_ai_Slack__slack_read_channel", "mcp__claude_ai_Slack__slack_read_thread"],
    jsonSchema: TASK_SCHEMA, context: { kind: "slack-task", userId: userId } })
    .then(function (r) { var next = Object.assign({}, jobs); next[userId] = r.runID; return Playhouse.setState("jobs", next); });
}
function DMs() {
  var state = Playhouse.useProps().state || {};
  var finished = state.finished;
  return h(Stack, { spacing: 6 },
    h(Button, { style: "bordered", testID: "dm-create-U7", onPress: function () { onCreate("U7"); } }, h(Text, {}, "Create task for Dana")),
    h(Text, { testID: "dm-job" }, (state.jobs || {}).U7 ? "running" : "no job"),
    h(Text, { testID: "dm-finished" }, finished ? finished.status + " " + finished.userId + " " + (finished.error || finished.title || "") : "not finished"));
}
Playhouse.service.on("agent.finished", async function (e) {
  if (e.context.kind !== "slack-task") return;
  var title = null;
  if (e.status === "done" && !e.result.nothingNew) {
    var created = await Playhouse.bridge("task.create", { title: e.result.title, prompt: e.result.prompt, roots: [], repositories: [] });
    title = created.title;
  } else if (e.status !== "done") {
    // A run that didn't finish is put on the board, so the user sees it.
    await Playhouse.bridge("task.create", { title: "Slack task " + e.status + " for " + e.context.userId + (e.error ? ": " + e.error : ""),
      prompt: "Draft the Slack task for " + e.context.userId + " again.", roots: [], repositories: [] });
  }
  var jobs = Object.assign({}, (Playhouse.props.state || {}).jobs || {});
  if (jobs[e.context.userId] === e.runID) delete jobs[e.context.userId];
  await Playhouse.setState("jobs", jobs);
  await Playhouse.setState("finished", { status: e.status, userId: e.context.userId, runID: e.runID, error: e.error, title: title });
});
Playhouse.render(h(DMs));
"""#

    func openCodeEqual(_ value: Any?, _ expected: Any) -> Bool {
        guard let value = value as? NSObject, let expected = expected as? NSObject else { return false }
        return value.isEqual(expected)
    }

    // case-contract: test_opencode_turn_runs_tools_and_resumes_session | An OpenCode task lists the models OpenCode's server offers the task's folder once its list settles, never the built-in models OpenCode lists briefly while it loads, after the picker's own Default, without creating a session, and its selected model and effort reach the session, with Extra High asking for the model's strongest variant, high. A turn runs on the one `opencode serve` every task shares, started on a loopback port behind a password with OpenCode's self-update turned off and no skill, rule or MCP configuration of Playhouse's (no inline config, no config file, its Claude Code compatibility left on): the session works in the task's working folder, the task's other roots are allowed to it as external directories, and Playhouse's task instructions reach OpenCode as a session instruction entry, writing nothing into the repository, while code mode adds no permission rules over the user's own. The turn's commentary, shell and edit tool rows, real file edit and final answer are recorded, and the tokens of every step are added to the task's usage. The task keeps the OpenCode session ID, a second turn prompts that same session on the same server without handoff context or a new session, and a plan-mode turn runs OpenCode's plan agent. With automatic compaction on, switching a large session's model compacts it first through OpenCode's own compaction, recorded as an automatic compaction row and as the compaction in the task's token map. Playhouse passes OpenCode none of the gallery: a global rule OpenCode doesn't read itself isn't added to the session's instructions, and a skill turned off in Playhouse or a repository's .mcp.json server adds no permission rule or server, while the skills and `opencode.json` MCP servers of the task's working folder are what OpenCode finds itself. The @ mention menu lists an agent from .opencode/agents as an OpenCode agent. In the window the composer offers OpenCode, its model picker lists OpenCode's models with its default shown and saves the one picked, the conversation shows the commentary, the shell and edit rows labelled with their command or file and Completed, and the final answer, the second and plan answers appear after them, and a turn sent from the window carries only Playhouse's task instructions.
    func test_opencode_turn_runs_tools_and_resumes_session() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-turns")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        // OpenCode's first model list names only its built-in models, as it does while it loads.
        let transient = executable + ".transient-models"
        touch(transient)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOpenCodeTask(title: "OpenCode tools", roots: [fixture.primary.path, fixture.secondary.path])
        try waitUntil(timeout: .seconds(15), "Startup warms OpenCode models") {
            let cached = try? self.runCLI(["conversation", "models", taskID, "--cached"])
            let list = (cached?["result"] as? [String: Any])?["models"] as? [[String: Any]]
            return list?.contains { $0["id"] as? String == "fixture/fast" } == true
        }
        try openTask(named: "OpenCode tools")
        let providerMenu = try waitFor("conversation-provider-menu", timeout: .seconds(10)) { $0.label.contains("OpenCode") || $0.name.contains("OpenCode") }
        try click(providerMenu)
        let openCodeItem = try waitFor("conversation-provider-opencode", timeout: .seconds(5))
        try attach("opencode-1-provider-menu")
        try attachRegionScreenshot([openCodeItem], named: "opencode-1-provider-menu-item")
        try keys("Escape")
        try waitForAbsence("conversation-provider-opencode", timeout: .seconds(5))
        try moveMouseAway()

        // The model picker lists the models a new OpenCode session offers, OpenCode's own default checked.
        try waitUntil(timeout: .seconds(15), "The picker shows OpenCode's default model: \(try openCodePickerText())") {
            try self.openCodePickerText().contains("Fixture Fast")
        }
        try click(waitFor("model-picker-menu"))
        _ = try waitFor("model-option-fixture/deep", timeout: .seconds(10))
        try assert(try query("model-option-fixture/fast") != nil, "The picker lists OpenCode's models.")
        try assert(!fileExists(transient), "OpenCode answered once with only its built-in models.")
        try assert(try query("model-option-builtin/free") == nil, "The list OpenCode answered while it loaded isn't shown.")
        try attach("opencode-1-model-picker")
        try click(waitFor("model-option-fixture/deep"))
        if try query("model-option-fixture/deep") != nil { try click(waitFor("model-picker-menu")) }
        try waitUntil(timeout: .seconds(10), "Choosing a model in the picker saves it for the task.") {
            (try self.runCLI(["conversation", "model", taskID])["result"] as? [String: Any])?["modelID"] as? String == "fixture/deep"
        }
        try waitUntil(timeout: .seconds(10), "The picker shows Fixture Deep: \(try openCodePickerText())") { try self.openCodePickerText().contains("Fixture Deep") }

        let target = fixture.primary.appendingPathComponent("opencode-fixture.txt")
        try? FileManager.default.removeItem(at: target)
        defer { try? FileManager.default.removeItem(at: target) }
        try sendFromComposer("[[tools]] [[late-prompt-reply]] Update the fixture file.")
        let first = try waitForOpenCodeTurn(executable, containing: "[[tools]]")
        try assert(first["model"] as? String == "fixture/deep", "The turn runs on the picked model: \(first)")
        try assert(Set((first["additionalDirectories"] as? [String] ?? []).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
                   == [realPath(fixture.secondary)], "The task's other roots are allowed to the session.")
        try assert(first["instructionKeys"] as? [String] == ["playhouse"], "\(first)")
        try assert((first["instructions"] as? String ?? "").contains(taskID), "The task instructions reach OpenCode as a session instruction entry.")
        let launch = try unwrap(try openCodeLog(executable, ".launches").last, "launch record")
        try assert(launch["arguments"] as? [String] == ["serve", "--hostname", "127.0.0.1", "--port", "0"], "The turn runs on `opencode serve`.")
        try assert(launch["hasPassword"] as? Bool == true, "The server runs behind a password.")
        try assert(launch["configFile"] as? String == nil, "Playhouse gives the server no config file of its own.")
        try assert(launch["inlineConfig"] as? String == nil, "Playhouse gives the server no inline config.")
        try assert((first["permissions"] as? [[String: String]] ?? []).allSatisfy { $0["action"] == "external_directory" },
                   "Code mode keeps the user's own OpenCode permission rules.")
        try assert(try String(contentsOf: target, encoding: .utf8) == "Written by the OpenCode fixture.\n", "The fixture edited the file.")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture edited opencode-fixture.txt.", timeout: .seconds(15))
        try assert(try openCodeExpandActivity(), "The settled turn's work opens.")
        try waitUntil(timeout: .seconds(10), "The window shows the commentary OpenCode wrote before its tools.") {
            self.transcriptContains("Looking at the repository first.")
        }
        try openToolCallGroup("codex-activity-tool-group-call_shell")
        let shellRow = try waitFor("codex-activity-row-call_shell", timeout: .seconds(10))
        let editRow = try waitFor("codex-activity-row-call_edit", timeout: .seconds(10))
        try assert(shellRow.label == "Running echo fixture-shell, Completed" || shellRow.name == "Running echo fixture-shell, Completed",
                   "The shell row names its command and that it completed: \(shellRow)")
        try assert(editRow.label == "Editing 1 file, Completed" || editRow.name == "Editing 1 file, Completed",
                   "The edit row says it edited a file and completed: \(editRow)")
        try attach("opencode-2-tools-turn")
        try attach("opencode-2-shell-row", elementID: "codex-activity-row-call_shell")
        let session = try unwrap(try taskRecord(id: taskID)?["openCodeSessionID"] as? String, "OpenCode session ID")
        try waitForAbsence("pause-response-button", timeout: .seconds(10))
        let serverTurns = try unwrap(openCodeServerManifest()?["turns"] as? [String: Any], "server turns")
        try assert(serverTurns[session] == nil, "The delayed prompt reply must not restore the finished turn.")

        try sendFromComposer("Anything else?")
        let second = try waitForOpenCodeTurn(executable, containing: "Anything else?")
        try assert(second["sessionId"] as? String == session, "The second turn resumes the same OpenCode session.")
        try assert(!(second["prompt"] as? String ?? "").contains("<playhouse-handoff-context>"), "The second turn carries no handoff context.")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture answered in build mode with fixture/deep.", timeout: .seconds(15))

        try setPlanMode(true)
        try sendFromComposer("Plan the next change.")
        let planned = try waitForOpenCodeTurn(executable, containing: "Plan the next change.")
        try assert(planned["mode"] as? String == "plan", "The plan-mode turn runs OpenCode's plan agent: \(planned)")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture answered in plan mode with fixture/deep.", timeout: .seconds(15))
        try setPlanMode(false)
        try attach("opencode-3-resumed-and-plan")

        // Switching a large session's model compacts it first, through OpenCode's own compaction.
        _ = try runCLI(["settings", "set-auto-compaction", "--enabled", "true", "--minimum", "10000"])
        try openCodePickModel("fixture/fast")
        try waitUntil(timeout: .seconds(10), "The picker switches the task to Fixture Fast.") { try self.openCodePickerText().contains("Fixture Fast") }
        try sendFromComposer("After the model switch.")
        _ = try waitForOpenCodeTurn(executable, containing: "After the model switch.")
        try assert(try openCodeLog(executable, ".compactions").compactMap { $0["sessionId"] as? String } == [session], "OpenCode compacts the session once.")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture answered in build mode with fixture/fast.", timeout: .seconds(15))
        let compacted = try cli(["task", "token-waste", taskID])
        try assert((compacted["agents"] as? [[String: Any]])?.filter { $0["id"] as? String == "opencode" }.map { $0["compactions"] as? Int } == [1],
                   "The token map shows OpenCode's compaction.")
        let compactionRow = try unwrap(try scrollTranscriptUntilExists("context-compaction-row-*", containing: "Context compacted automatically"),
                                       "The window shows the automatic compaction row.")
        let switchedAnswer = try unwrap(try transcriptMessage("OpenCode fixture answered in build mode with fixture/fast."), "switched answer")
        try assert(compactionRow.top < switchedAnswer.top, "The compaction comes before the turn's answer.")
        try attach("opencode-3-compaction-row", elementID: try unwrap(compactionRow.id))
        try attach("opencode-3-compacted-on-model-switch")
        try assertOpenCodeLaunchSharesGallery(executable: executable)
    }

    /// Playhouse passes OpenCode none of the gallery for a turn sent from the window: OpenCode uses
    /// what it finds in the task's working folder itself.
    func assertOpenCodeLaunchSharesGallery(executable: String) throws {
        let root = dataDirectory.appendingPathComponent("opencode-shared", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".opencode/agents"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["mcpServers": ["oc-stdio": ["type": "stdio", "command": "node", "args": ["server.js"]]]])
            .write(to: root.appendingPathComponent(".mcp.json"))
        try JSONSerialization.data(withJSONObject: ["mcp": ["oc-own": ["type": "local", "command": ["node", "own.js"]]]])
            .write(to: root.appendingPathComponent("opencode.json"))
        try "---\nname: oc-planner\ndescription: Plans with OpenCode\n---\n\nPlan.\n".write(
            to: root.appendingPathComponent(".opencode/agents/oc-planner.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: skillsHome.appendingPathComponent(".agents"), withIntermediateDirectories: true)
        try "Shared OpenCode rule marker.\n".write(to: skillsHome.appendingPathComponent(".agents/AGENTS.md"), atomically: true, encoding: .utf8)
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills"), "oc-codex-own", "A Codex skill OpenCode doesn't read")
        try writeSkill(in: root.appendingPathComponent(".agents/skills"), "oc-native", "A skill OpenCode reads itself")
        try writeSkill(in: root.appendingPathComponent(".claude/skills"), "oc-off", "A skill turned off in Playhouse")
        let taskID = try createOpenCodeTask(title: "OpenCode shared gallery", roots: [root.path])
        let catalog = try cli(["skills", "list", "--task", taskID])
        let skills = ((catalog["repositories"] as? [[String: Any]])?.first?["skills"] as? [[String: Any]]) ?? []
        let offID = try unwrap(skills.first { $0["name"] as? String == "oc-off" }?["id"] as? String, "oc-off skill ID")
        _ = try cli(["skills", "disable", "--task", taskID, "--skill", offID])
        let mentions = try cli(["mentions", "list", "--task", taskID, "--query", "oc-planner"])
        let planner = try unwrap((mentions["items"] as? [[String: Any]])?.first { $0["id"] as? String == "agent:oc-planner" }, "oc-planner mention")
        try assert((planner["reference"] as? String ?? "").contains("the OpenCode agent `oc-planner`"), "\(planner)")
        try openTask(named: "OpenCode shared gallery")
        try sendFromComposer("Use the gallery.")
        let turn = try waitForOpenCodeTurn(executable, containing: "Use the gallery.")
        try assert(!(turn["instructions"] as? String ?? "").contains("Shared OpenCode rule marker."), "A rule OpenCode doesn't read itself isn't added.")
        try assert((turn["permissions"] as? [Any])?.count == 0, "A skill turned off in Playhouse adds no rule: OpenCode uses what it finds.")
        try assert(turn["skills"] as? [String] == ["oc-native", "oc-off"], "OpenCode finds the working folder's skills itself: \(turn)")
        try assert(openCodeEqual(turn["mcp"], ["oc-own": ["type": "local", "command": ["node", "own.js"]]]),
                   "OpenCode runs the folder's own opencode.json servers, and none from .mcp.json: \(String(describing: turn["mcp"]))")
        try assert(!fileExists(dataDirectory.appendingPathComponent("opencode-runs/shared-config").path), "Playhouse writes no OpenCode config.")
        try waitUntil(timeout: .seconds(15), "The gallery turn's answer shows.") { self.transcriptContains("OpenCode fixture answered in build mode") }
        try attach("opencode-3-gallery-turn")
    }

    // case-contract: test_opencode_tasks_share_one_server_with_native_discovery | Tasks on different repositories run on the one `opencode serve` every task shares, which Playhouse starts once with no skill, rule or MCP configuration of its own; a model catalog refresh, which the app runs at launch, racing the first turn uses that same server. Each task's turn sees only what OpenCode finds in its own working folder: that folder's committed .agents and .claude skills and the MCP servers of its own `opencode.json`, never the other task's, and OpenCode's MCP status for each task lists only its folder's servers. A global MCP server added in Playhouse writes no OpenCode configuration and starts no server. When the server process stops, the next turn starts one new server and continues the task's session, and the folder's skills and servers are there again with nothing for Playhouse to restore. In the window, the answers to the turns sent from the composer of each task, and after the server stopped, show in the conversation.
    func test_opencode_tasks_share_one_server_with_native_discovery() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-shared")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        let first = try makeSkillRepository("oc-shared-first", skills: [
            ".agents/skills/oc-first-skill/SKILL.md": skillManifest("oc-first-skill", "The first repository's skill"),
            "opencode.json": #"{"mcp": {"oc-first-mcp": {"type": "local", "command": ["node", "first.js"]}}}"#,
        ])
        let second = try makeSkillRepository("oc-shared-second", skills: [
            ".claude/skills/oc-second-skill/SKILL.md": skillManifest("oc-second-skill", "The second repository's skill"),
            "opencode.json": #"{"mcp": {"oc-second-mcp": {"type": "remote", "url": "https://example.test/mcp"}}}"#,
        ])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let firstID = try unwrap(try createSkillsTask("OpenCode shared first", repositories: [first], provider: "opencode")["id"] as? String)
        let secondID = try unwrap(try createSkillsTask("OpenCode shared second", repositories: [second], provider: "opencode")["id"] as? String)
        let answer = "OpenCode fixture answered in build mode with fixture/fast."
        try openTask(named: "OpenCode shared first")
        try sendFromComposer("First repository.")
        let firstTurn = try waitForOpenCodeTurn(executable, containing: "First repository.")
        _ = try waitFor("assistant-message-*", containing: answer, timeout: .seconds(15))
        try attach("opencode-13-first-task-turn")
        try openTask(named: "OpenCode shared second")
        try sendFromComposer("Second repository.")
        let secondTurn = try waitForOpenCodeTurn(executable, containing: "Second repository.")
        _ = try waitFor("assistant-message-*", containing: answer, timeout: .seconds(15))
        try attach("opencode-13-second-task-turn")
        try assert(firstTurn["cwd"] as? String != secondTurn["cwd"] as? String, "Each session works in its own task's folder.")
        try assert(firstTurn["skills"] as? [String] == ["oc-first-skill"], "\(firstTurn)")
        try assert(openCodeEqual(firstTurn["mcp"], ["oc-first-mcp": ["type": "local", "command": ["node", "first.js"]]]), "\(firstTurn)")
        try assert(secondTurn["skills"] as? [String] == ["oc-second-skill"], "The second task sees its own folder's skills, not the first's.")
        try assert(openCodeEqual(secondTurn["mcp"], ["oc-second-mcp": ["type": "remote", "url": "https://example.test/mcp"]]), "\(secondTurn)")
        let launches = try openCodeLog(executable, ".launches")
        try assert(launches.count == 1, "Both tasks run on one server.")
        try assert(launches.first?["configFile"] as? String == nil && launches.first?["inlineConfig"] as? String == nil, "The server gets no config of Playhouse's.")
        try assert(agentManifests().filter { $0.kind == "opencode" }.count == 1, "One OpenCode server manifest.")
        for (task, name) in [(firstID, "oc-first-mcp"), (secondID, "oc-second-mcp")] {
            let report = try cli(["mcp", "status", "--task", task, "--provider", "opencode"])
            try assert((report["opencode"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == [name], "OpenCode reports the task's own folder's servers.")
        }

        // A global server added in Playhouse changes nothing on OpenCode.
        _ = try cli(["mcp", "create", "--scope", "global", "--name", "oc-global-tool", "--command", "node", "--arg", "global.js"])
        try assert(!fileExists(dataDirectory.appendingPathComponent("opencode-runs/shared-config").path), "Playhouse writes no OpenCode config.")
        try openTask(named: "OpenCode shared first")
        try sendFromComposer("After the global change.")
        let changed = try waitForOpenCodeTurn(executable, containing: "After the global change.")
        try assert((changed["mcp"] as? [String: Any])?["oc-global-tool"] == nil, "The global server doesn't reach OpenCode.")
        try assert(try openCodeLog(executable, ".launches").count == 1, "The change starts no server.")
        try waitUntil(timeout: .seconds(15), "The answer after the global change shows.") { try self.openCodeShownAnswers(answer) >= 2 }

        // The server process stops: the next turn starts one new server, with nothing to restore.
        let session = try unwrap(try taskRecord(id: firstID)?["openCodeSessionID"] as? String)
        let manifest = try unwrap(openCodeServerManifest(), "OpenCode server manifest")
        let process = manifest["process"] as? [String: Any]
        let pid = try unwrap((process?["pid"] as? NSNumber)?.int32Value, "server pid")
        kill(pid, SIGKILL)
        try waitUntil(timeout: .seconds(15), "The OpenCode server process is gone.") { !self.agentIsAlive(process) }
        try sendFromComposer("After the server stopped.")
        let after = try waitForOpenCodeTurn(executable, containing: "After the server stopped.")
        try assert(try openCodeLog(executable, ".launches").count == 2, "The next turn starts one new server.")
        try assert(after["sessionId"] as? String == session, "The task continues its OpenCode session on the new server.")
        try assert(after["skills"] as? [String] == ["oc-first-skill"], "\(after)")
        try assert(openCodeEqual(after["mcp"], firstTurn["mcp"] as Any), "The folder's servers are there again with nothing restored.")
        try waitUntil(timeout: .seconds(15), "The answer after the server stopped shows.") { try self.openCodeShownAnswers(answer) >= 3 }
        try attach("opencode-14-after-server-stopped")
    }

    // case-contract: test_opencode_catalog_marks_what_opencode_cannot_use | The Skills, Rules and MCP pages mark OpenCode only on what it finds itself, since Playhouse passes its one shared server nothing. For a task on two repositories: the working repository's committed skill is every agent's; a skill committed in the second repository is Claude's and Codex's only, noting that OpenCode reads skills only from the task's working folder; a private skill is Claude's and Codex's only, noting that OpenCode reads only the repository's and the home folder's skills; a Codex-only global skill is Claude's and Codex's only, while global .agents and .claude skills are every agent's; and a working-folder skill turned off in Playhouse still lists OpenCode, noting that OpenCode still uses it. The repositories' .mcp.json servers are Claude's and Codex's only. The working repository's AGENTS.md reaches OpenCode, which still reads it when it is turned off, while ~/.agents/AGENTS.md, which Playhouse shares with Claude and Codex, doesn't; a CLAUDE.md reaches OpenCode only in the working folder with no AGENTS.md beside it, and the global CLAUDE.md only until OpenCode's own global AGENTS.md exists. A plugin editor can't run on OpenCode: one authored with OpenCode as its provider starts on Codex, and switching it to OpenCode is refused, saying plugin editors need Claude or Codex. In the window, the Skills page shows the two-agent mark and the note in each skill's hint and every agent's mark on the global .agents and .claude skills, the MCP page shows the two-agent mark, and a plugin editor's provider menu, once it lists the installed providers, doesn't offer OpenCode or its install.
    func test_opencode_catalog_marks_what_opencode_cannot_use() throws {
        let first = try makeSkillRepository("oc-catalog-first", skills: [
            ".agents/skills/oc-first-skill/SKILL.md": skillManifest("oc-first-skill", "Committed in the working repository"),
            ".claude/skills/oc-first-off/SKILL.md": skillManifest("oc-first-off", "Turned off in Playhouse"),
            "AGENTS.md": "Working repository rules.\n",
            "CLAUDE.md": "Claude rules beside AGENTS.md.\n",
            ".mcp.json": #"{"mcpServers": {"oc-first-server": {"type": "stdio", "command": "first"}}}"#,
        ])
        let second = try makeSkillRepository("oc-catalog-second", skills: [
            ".claude/skills/oc-second-skill/SKILL.md": skillManifest("oc-second-skill", "Committed in the second repository"),
            "CLAUDE.md": "The second repository's rules.\n",
            ".mcp.json": #"{"mcpServers": {"oc-second-server": {"type": "stdio", "command": "second"}}}"#,
        ])
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills"), "oc-codex-only", "A Codex-only global skill")
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "oc-global-agents", "A global .agents skill")
        try writeSkill(in: skillsHome.appendingPathComponent(".claude/skills"), "oc-global-claude", "A global .claude skill")
        try "Global Claude rules.\n".write(to: skillsHome.appendingPathComponent(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: skillsHome.appendingPathComponent(".agents"), withIntermediateDirectories: true)
        try "Shared global rules.\n".write(to: skillsHome.appendingPathComponent(".agents/AGENTS.md"), atomically: true, encoding: .utf8)
        // OpenCode and Codex are installed and Claude isn't, so the menu's Add Claude item shows only
        // once the daemon has reported what's installed.
        var environment = try installOpenCodeFixture(named: "opencode-fixture-ui-catalog")
        environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = try installCodexFixtureExecutable(named: "codex-fixture-ui-catalog").path
        environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] = "none"
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOpenCodeTask(title: "OpenCode catalog", roots: [first.path, second.path])
        _ = try cli(["skills", "create", "--task", taskID, "--scope", "private", "--root", first.path, "--name", "oc-private", "--description", "Private to the first repository"])
        let catalog = try cli(["skills", "list", "--task", taskID])
        let firstSkills = ((catalog["repositories"] as? [[String: Any]])?.first?["skills"] as? [[String: Any]]) ?? []
        let offID = try unwrap(firstSkills.first { $0["name"] as? String == "oc-first-off" }?["id"] as? String, "oc-first-off skill ID")
        _ = try cli(["skills", "disable", "--task", taskID, "--skill", offID])

        try openTask(named: "OpenCode catalog")
        try openSkillsPage()
        try assert(try rowProviders("skill-provider-oc-first-skill") == ["claude", "codex", "opencode"], "The working repository's skill keeps every agent.")
        try assert(!accessibleLabelOrValue(of: try query("skill-location-oc-first-skill")).contains("OpenCode"), "A skill every agent uses has no OpenCode note.")
        try assert(try openCodeRowProviders("skill", "oc-global-agents") == ["claude", "codex", "opencode"], "OpenCode reads global .agents skills itself.")
        try assert(try openCodeRowProviders("skill", "oc-global-claude") == ["claude", "codex", "opencode"], "OpenCode reads Claude Code's global skills itself.")
        try assert(try rowProviders("skill-provider-oc-second-skill") == ["claude", "codex"], "The second repository's skill is Claude's and Codex's only.")
        let secondHint = try revealSkillHint("oc-second-skill")
        try assert(accessibleLabelOrValue(of: try query("skill-location-oc-second-skill"))
            .contains("Not on OpenCode: it reads skills only from the task's working folder"), "The hint says why.")
        try attach("opencode-16-second-repository-skill-hint", elementID: try unwrap(secondHint.id))
        try assert(try rowProviders("skill-provider-oc-private") == ["claude", "codex"], "A private skill is Claude's and Codex's only.")
        let privateHint = try revealSkillHint("oc-private")
        try assert(accessibleLabelOrValue(of: try query("skill-location-oc-private")).contains("reads only skills in the repository and your home folder"), "The hint says why.")
        try attach("opencode-16-private-skill-hint", elementID: try unwrap(privateHint.id))
        try assert(try rowProviders("skill-provider-oc-codex-only") == ["claude", "codex"], "A Codex-only global skill is Claude's and Codex's only.")
        let codexHint = try revealSkillHint("oc-codex-only")
        try assert(accessibleLabelOrValue(of: try query("skill-location-oc-codex-only")).contains("doesn't read Codex's skill folder"), "The hint says why.")
        try attach("opencode-16-codex-only-skill-hint", elementID: try unwrap(codexHint.id))
        try assert(try rowProviders("skill-provider-oc-first-off").contains("opencode"), "OpenCode still uses a skill it finds itself.")
        let offHint = try revealSkillHint("oc-first-off")
        try assert(accessibleLabelOrValue(of: try query("skill-location-oc-first-off")).contains("OpenCode still uses it"), "The hint says OpenCode still uses it.")
        try attach("opencode-16-turned-off-skill-hint", elementID: try unwrap(offHint.id))
        try attach("opencode-16-skills-page")
        try moveMouseAway()
        try keys("Escape")
        try waitForAbsence("skills-page", timeout: .seconds(10))

        try openMcpPage()
        try assert(try rowProviders("mcp-provider-oc-catalog-first:oc-first-server") == ["claude", "codex"], "OpenCode doesn't read .mcp.json.")
        try assert(try rowProviders("mcp-provider-oc-catalog-second:oc-second-server") == ["claude", "codex"], "Nor the second repository's .mcp.json.")
        try attach("opencode-17-mcp-row-claude-and-codex", elementID: "mcp-row-oc-catalog-first:oc-first-server")
        try attach("opencode-17-mcp-page")
        try keys("Escape")
        try waitForAbsence("skills-page", timeout: .seconds(10))

        let rules = try cli(["rules", "list", "--task", taskID])
        let workingRules = ((rules["repositories"] as? [[String: Any]])?.first?["rules"] as? [[String: Any]]) ?? []
        let agents = try unwrap(workingRules.first { $0["name"] as? String == "AGENTS.md" }, "working AGENTS.md")
        try assert((agents["providers"] as? [String] ?? []).contains("opencode"), "The working AGENTS.md reaches OpenCode.")
        try assert(!(agents["sharedWith"] as? [String] ?? []).contains("opencode"), "OpenCode reads AGENTS.md itself.")
        let shared = try unwrap((rules["global"] as? [[String: Any]])?.first { ($0["name"] as? String ?? "").hasSuffix(".agents/AGENTS.md") }, "shared rule")
        try assert(shared["providers"] as? [String] == ["claude", "codex"], "Playhouse shares ~/.agents/AGENTS.md with Claude and Codex only.")
        func providers(_ rules: [[String: Any]]?, _ name: String) -> [String] {
            (rules ?? []).first { ($0["name"] as? String ?? "").hasSuffix(name) }?["providers"] as? [String] ?? []
        }
        try assert(!providers(workingRules, "CLAUDE.md").contains("opencode"), "OpenCode reads AGENTS.md, not a CLAUDE.md beside it.")
        let secondRules = (rules["repositories"] as? [[String: Any]])?.dropFirst().first?["rules"] as? [[String: Any]]
        try assert(!providers(secondRules, "CLAUDE.md").contains("opencode"), "OpenCode reads rules only from the working folder.")
        let aloneID = try createOpenCodeTask(title: "OpenCode catalog second alone", roots: [second.path])
        let aloneRules = try cli(["rules", "list", "--task", aloneID])
        try assert(providers((aloneRules["repositories"] as? [[String: Any]])?.first?["rules"] as? [[String: Any]], "CLAUDE.md").contains("opencode"),
                   "OpenCode reads the working folder's CLAUDE.md when it has no AGENTS.md.")
        try assert(providers(rules["global"] as? [[String: Any]], ".claude/CLAUDE.md").contains("opencode"), "OpenCode reads Claude Code's global CLAUDE.md.")
        try FileManager.default.createDirectory(at: skillsHome.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
        try "OpenCode's own global rules.\n".write(to: skillsHome.appendingPathComponent(".config/opencode/AGENTS.md"), atomically: true, encoding: .utf8)
        let replaced = try cli(["rules", "list", "--task", taskID])
        try assert(!providers(replaced["global"] as? [[String: Any]], ".claude/CLAUDE.md").contains("opencode"), "OpenCode's own global AGENTS.md replaces CLAUDE.md for it.")
        _ = try cli(["rules", "disable", "--task", taskID, "--rule", try unwrap(agents["id"] as? String)])
        let disabledRules = try cli(["rules", "list", "--task", taskID])
        let disabled = (((disabledRules["repositories"] as? [[String: Any]])?.first?["rules"] as? [[String: Any]]) ?? []).first { $0["name"] as? String == "AGENTS.md" }
        try assert((disabled?["alwaysOnFor"] as? [String] ?? []).contains("opencode"), "OpenCode still reads a turned-off AGENTS.md.")

        // A plugin editor isn't offered OpenCode.
        let authored = try cli(["plugin", "author", "--placement", "mainSidebar", "--name", "OC Plugin", "--presentation", "popover", "--provider", "opencode"])
        let editor = try unwrap(authored["task"] as? [String: Any], "plugin editor task")
        try assert(editor["conversationProvider"] as? String == "codex", "A plugin editor asked for on OpenCode starts on Codex.")
        let editorID = try unwrap(editor["id"] as? String)
        let refused = try runCLI(["conversation", "provider", editorID, "set", "opencode"], expectedStatus: 2)
        try assert(openCodeErrorMessage(refused).contains("Plugin editors can't use OpenCode"), "\(refused)")
        let sessions = try cli(["plugin", "sessions"])
        try assert((sessions["sessions"] as? [[String: Any]])?.first { $0["id"] as? String == editorID }?["conversationProvider"] as? String == "codex",
                   "The refused switch leaves the editor on Codex.")
        _ = try cli(["plugin", "mode", "--on"])
        try click(openPluginSubmenu("OC Plugin — Main sidebar (Unsaved)", showing: "Edit…"))
        try moveMouseAway()
        let providerMenu = try waitFor("conversation-provider-menu", timeout: .seconds(15))
        // Add Claude shows only once the daemon has reported what's installed.
        try waitUntil(timeout: .seconds(30), "The menu lists the installed providers and offers to add Claude.") {
            try self.click(self.waitFor("conversation-provider-menu"))
            if (try? self.waitFor("conversation-provider-install-claude", timeout: .seconds(2))) != nil { return true }
            try self.keys("Escape")
            try? self.waitForAbsence("conversation-provider-codex", timeout: .seconds(3))
            return false
        }
        _ = providerMenu
        let codexItem = try waitFor("conversation-provider-codex", timeout: .seconds(5))
        try assert(try query("conversation-provider-opencode") == nil, "A plugin editor's provider menu doesn't offer the installed OpenCode.")
        try assert(try query("conversation-provider-install-opencode") == nil, "Nor does it offer to install OpenCode.")
        try attachRegionScreenshot([codexItem, try waitFor("conversation-provider-install-claude")], named: "opencode-18-plugin-editor-provider-menu")
        try keys("Escape")
    }

    // case-contract: test_opencode_answers_questions_and_side_chat_stays_read_only | A question OpenCode's question tool asks through its form is shown as a structured question and answered through the form with the chosen option or with the user's own text, and OpenCode answers with what it received. In code mode every permission OpenCode asks for is allowed once. A side chat forks the task's OpenCode session into its own session and runs read-only: its session denies edits and asks before every command, so an edit is refused by the rule and shell commands are rejected except the Playhouse CLI's board commands, and the task's own session, status and prompt are left unchanged. In the window the question appears with its choices, the chosen answer and OpenCode's reply show in the conversation, and the side chat's reply reports the read-only decisions.
    func test_opencode_answers_questions_and_side_chat_stays_read_only() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-questions")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOpenCodeTask(title: "OpenCode questions", roots: [fixture.primary.path])
        try openTask(named: "OpenCode questions")
        try sendFromComposer("[[question]] Pick a color.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(20))
        try waitUntil(timeout: .seconds(5), "The question's text shows.") {
            try self.queryInside("conversation-user-input-request").contains {
                $0.label == "Which color should the fixture use?" || $0.name == "Which color should the fixture use?"
            }
        }
        try assert(!transcriptContains("Playhouse denied it"), "A question is not an approval Playhouse denied.")
        try attach("opencode-4-question")
        _ = try waitFor("ai-question-option-question-1-Blue", timeout: .seconds(5))
        try selectQuestionOption("Blue")
        try click(waitFor("submit-ai-answers-button"))
        let asked = try waitForOpenCodeTurn(executable, containing: "[[question]]")
        try assert(asked["formReply"] as? [String: String] == ["q0": "Blue"], "The answer goes through OpenCode's form: \(asked)")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture got the color Blue.", timeout: .seconds(15))
        try attach("opencode-5-question-answered")

        try sendFromComposer("[[permissions]] Check permissions.")
        let allowed = try waitForOpenCodeTurn(executable, containing: "Check permissions.")
        try assert(allowed["permissionDecisions"] as? [String: String] == ["shell": "once", "cli": "once", "edit": "once"], "\(allowed)")

        // The side chat opens on the reply and runs in its own read-only OpenCode session.
        let before = try unwrap(try taskRecord(id: taskID))
        let history = try cli(["conversation", "history", taskID])
        let reply = try unwrap((history["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "assistant" }, "reply")
        let replyID = try unwrap(reply["id"] as? String)
        _ = try waitFor("assistant-message-\(replyID)", timeout: .seconds(10))
        var replyText: AccessibleElement?
        var previous: [Int] = []
        try waitUntil(timeout: .seconds(10), "The reply's text should be visible and settle before it is selected.") {
            let current = try self.queryInside("assistant-message-\(replyID)", role: "label").first
            defer { previous = current?.bounds ?? [] }
            replyText = current
            return current.map { $0.width > 0 && $0.bounds == previous } ?? false
        }
        let text = try unwrap(replyText, "reply text")
        try click(text)
        try keys("ctrl+a")
        _ = try waitForSideChatBubble(at: text, hintScreenshot: "opencode-side-chat-pill")
        _ = try sendSideChatMessage("[[permissions]] Can you edit?", answerIndex: 1, containing: "Permissions: shell=reject, cli=once, edit=reject.")
        try attach("opencode-6-side-chat-read-only", elementID: "side-chat-assistant-message-1")
        let side = try unwrap(try openCodeTurns(executable).last, "side chat turn")
        try assert(side["sessionId"] as? String != before["openCodeSessionID"] as? String, "The side chat runs in its own session.")
        let sideRules = side["permissions"] as? [[String: String]] ?? []
        try assert(sideRules.contains(["action": "edit", "resource": "*", "effect": "deny"]), "The side chat's session denies edits: \(sideRules)")
        try assert(sideRules.contains(["action": "shell", "resource": "*", "effect": "ask"]), "The side chat's session asks before commands.")
        let after = try unwrap(try taskRecord(id: taskID))
        for field in ["status", "openCodeSessionID", "savedPrompt"] {
            try assert(after[field] as? String == before[field] as? String, "The side chat leaves the task's \(field) alone.")
        }
    }

    // case-contract: test_opencode_steer_and_stop_running_turn | While an OpenCode turn runs, the runtime lists its session, and a steer reaches the running execution through the session's inbox: the steer shows in the conversation below what OpenCode wrote before it, and OpenCode's answer to it ends the turn. Stopping a later running turn interrupts the session, settles the task in Waiting Response with no failure reason, and leaves the shared server running with no turn recorded for the session. While a turn holds a background job OpenCode started, Stop asks for confirmation and declining keeps the turn and its job running; confirming cancels the job through OpenCode's API, settles the task in Waiting Response, and keeps the shared server running. In the window the steered message and its answer appear in order, and Stop ends the held turn with the composer ready again; with a background job running Stop asks first, Keep Running leaves the turn going and Stop All ends it.
    func test_opencode_steer_and_stop_running_turn() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-hold")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        let ready = executable + ".hold-ready"
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOpenCodeTask(title: "OpenCode steering", roots: [fixture.primary.path])
        try openTask(named: "OpenCode steering")
        try sendFromComposer("[[hold]] [[late-steer-reply]] Work for a while.")
        try waitUntil(timeout: .seconds(20), "The OpenCode turn holds.") { self.fileExists(ready) }
        _ = try waitFor("assistant-message-*", containing: "Holding the OpenCode turn.", timeout: .seconds(10))
        try steerFromComposer("Also check the tests.")
        let steerText = "OpenCode fixture took the steer: Also check the tests."
        _ = try waitFor("assistant-message-*", containing: steerText, timeout: .seconds(20))
        // A settled turn may fold what OpenCode wrote before its answer into its work.
        if try query("codex-activity-disclosure") != nil { try assert(try openCodeExpandActivity(), "The settled turn's work opens.") }
        let steered = try waitFor("user-message-*", containing: "Also check the tests.", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "What OpenCode wrote before the steer shows in the turn.") { self.transcriptContains("Holding the OpenCode turn.") }
        let held = try unwrap(try query("assistant-message-*", containing: "Holding the OpenCode turn.")
            ?? query("codex-activity-*", containing: "Holding the OpenCode turn."), "What OpenCode wrote before the steer")
        let steerAnswer = try waitFor("assistant-message-*", containing: steerText)
        try assert(held.top < steered.top, "What OpenCode wrote before the steer stays above it.")
        try assert(steered.top < steerAnswer.top, "OpenCode's answer to the steer follows it.")
        let texts = try historyTexts(taskID: taskID)
        let steerIndex = try unwrap(texts.firstIndex(of: "Also check the tests."), "steer index")
        try assert(try unwrap(texts.firstIndex(of: "Holding the OpenCode turn.")) < steerIndex, "History keeps the commentary before the steer.")
        try assert(texts.last == steerText, "\(texts)")
        try waitUntil(timeout: .seconds(15), "The steered execution settled.") { try self.noTurnIsRunning() }
        try assert(try openCodeTurns(executable).count == 1, "The delivered steer never starts a second execution.")
        let steerRequests = try openCodeLog(executable, ".methods").filter {
            ($0["method"] as? String) == "POST" && ($0["path"] as? String ?? "").hasSuffix("/prompt") &&
                (($0["body"] as? [String: Any])?["text"] as? String) == "Also check the tests."
        }
        try assert(steerRequests.map { ($0["body"] as? [String: Any])?["delivery"] as? String } == ["steer"],
                   "The steer goes to the running execution's inbox once.")
        try attach("opencode-7-steered")

        try FileManager.default.removeItem(atPath: ready)
        try sendFromComposer("[[hold]] Keep going.")
        try waitUntil(timeout: .seconds(20), "The second turn holds.") { self.fileExists(ready) }
        try click(waitFor("pause-response-button", timeout: .seconds(10)))
        try waitForStatus(taskID, "Waiting Response")
        try waitUntil(timeout: .seconds(15), "No turn runs after Stop.") { try self.noTurnIsRunning() }
        let session = try unwrap(try taskRecord(id: taskID)?["openCodeSessionID"] as? String)
        try assert(try openCodeLog(executable, ".methods").contains {
            $0["method"] as? String == "POST" && $0["path"] as? String == "/api/session/\(session)/interrupt"
        }, "Stop interrupts the OpenCode session.")
        try waitUntil(timeout: .seconds(10), "No turn stays recorded on the server.") { !self.openCodeServerTurns().contains(session) }
        try assert(try query("codex-chat-error") == nil, "A stopped turn is not a failed turn.")
        _ = try waitFor("continue-response-button", timeout: .seconds(10))
        try assert(try query("pause-response-button") == nil, "Nothing is left to stop.")
        try attach("opencode-8-stopped")

        // With a background job running, Stop asks first.
        try FileManager.default.removeItem(atPath: ready)
        // A stopped turn offers Continue; the turn it resumes answers before the next message.
        try click(waitFor("continue-response-button"))
        try waitUntil(timeout: .seconds(20), "Continue resumes the conversation.") {
            (try self.historyTexts(taskID: taskID).last ?? "").hasPrefix("OpenCode fixture answered")
        }
        try waitUntil(timeout: .seconds(15), "The continued turn settles.") { try self.noTurnIsRunning() }
        try sendFromComposer("[[background-hold]] Start a background job.")
        try waitUntil(timeout: .seconds(20), "The background turn holds.") { self.fileExists(ready) }
        try click(waitFor("pause-response-button", timeout: .seconds(10)) { $0.enabled })
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try attach("opencode-8-background-confirmation", elementID: "alert")
        try dismissAlert("Keep Running")
        let keptUntil = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < keptUntil {
            try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress" && openCodeLog(executable, ".job-cancels").isEmpty,
                       "Keep Running leaves the turn and its job running.")
            Thread.sleep(forTimeInterval: 0.25)
        }
        try assert(try waitFor("pause-response-button").enabled, "The turn still shows Stop.")
        try assert(try query("continue-response-button") == nil, "Nothing was stopped.")
        try click(waitFor("pause-response-button"))
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try dismissAlert("Stop All")
        try waitForStatus(taskID, "Waiting Response")
        let job = try unwrap(try openCodeTurns(executable).last?["job"] as? String, "background job ID")
        try waitUntil(timeout: .seconds(10), "Stop All cancels the background job through OpenCode's API.") {
            try self.openCodeLog(executable, ".job-cancels").compactMap { $0["id"] as? String } == [job]
        }
        _ = try waitFor("continue-response-button", timeout: .seconds(10))
        try attach("opencode-8-background-stopped")
    }

    // case-contract: test_opencode_missing_session_and_unavailable_provider | When OpenCode no longer has a task's session after a daemon restart, the next turn starts a new OpenCode session seeded with Playhouse's own transcript of the conversation and the task keeps the new session ID. A prompt OpenCode can't run for want of a model provider fails with a message naming `opencode auth login`, an OpenCode release older than the minimum (OpenCode 1) is reported as too old, and a missing CLI reports OpenCode wasn't found. Providers list reports OpenCode with its product name, installed state and official OpenCode 2 curl installer. MCP status for OpenCode lists the servers OpenCode's server runs for the task from the folder's own opencode.json, with the one that needs a sign-in marked, and status for every provider includes them; signing in to that server starts OpenCode's own OAuth for its integration, returns its link, and waits for OpenCode to finish it, after which the server needs no sign-in. An out-of-turn MCP tool call is refused because OpenCode has no API for it. A plugin's background agent runs on OpenCode in a read-only session of its own that is removed when it ends, and its plugin hears its answer. An OpenCode subagent shows as a completed agent row whose history opens from its own child session. Usage reports OpenCode installed and signed out with no connected model provider, and once one is connected (as `opencode auth login`, which runs in Terminal, leaves it) a refresh shows it as OpenCode's account, with no plan. In the window the recovered answer appears after the earlier conversation, the failed turn shows its sign-in error, the MCP page marks the server that needs a sign-in with an OpenCode badge that is gone once it is signed in, the subagent row shows and opens its history, and the Agents info section shows an OpenCode block offering Log in until a model provider is connected, which then shows as its account.
    func test_opencode_missing_session_and_unavailable_provider() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-recovery")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOpenCodeTask(title: "OpenCode recovery", roots: [fixture.primary.path])
        try openTask(named: "OpenCode recovery")
        try sendFromComposer("Remember the word lantern.")
        _ = try waitForOpenCodeTurn(executable, containing: "lantern")
        let lost = try unwrap(try taskRecord(id: taskID)?["openCodeSessionID"] as? String)
        let sessionsURL = URL(fileURLWithPath: executable + ".sessions.json")
        var sessions = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: sessionsURL)) as? [String: Any], "fixture sessions")
        sessions.removeValue(forKey: lost)
        try JSONSerialization.data(withJSONObject: sessions).write(to: sessionsURL)
        try restartAppAndDaemon()
        _ = try waitFor("board-title", timeout: .seconds(30))
        try openTask(named: "OpenCode recovery")
        try sendFromComposer("What word?")
        let recovered = try waitForOpenCodeTurn(executable, containing: "What word?")
        try assert((recovered["prompt"] as? String ?? "").contains("Remember the word lantern."), "The new session starts with the earlier conversation.")
        let replaced = try unwrap(try taskRecord(id: taskID)?["openCodeSessionID"] as? String)
        try assert(replaced != lost, "The task keeps the new session ID.")
        try waitUntil(timeout: .seconds(10), "The earlier conversation shows.") { self.transcriptContains("Remember the word lantern.") }
        try assert(try historyTexts(taskID: taskID).filter { $0.hasPrefix("OpenCode fixture answered") }.count == 2, "The recovered answer follows the earlier one.")
        let recoveredHistory = try cli(["conversation", "history", taskID])
        let recoveredReply = try unwrap((recoveredHistory["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "assistant" }, "recovered reply")
        let recoveredAnswer = try waitFor("assistant-message-\(try unwrap(recoveredReply["id"] as? String))", timeout: .seconds(15))
        let recoveringMessage = try waitFor("user-message-*", containing: "What word?")
        try assert(recoveredAnswer.top > recoveringMessage.top, "The recovered answer follows the message that recovered it.")
        try attach("opencode-9-recovered-session")

        try sendFromComposer("[[auth]] Try.")
        let error = try waitFor("codex-chat-error", timeout: .seconds(20)) { ($0.label + " " + ($0.value ?? "")).contains("opencode auth login") }
        try attach("opencode-10-auth-error")
        try attach("opencode-10-auth-error-detail", elementID: try unwrap(error.id))
        try assertOpenCodeServerFeatures(executable: executable)
        try sendFromComposer("[[subagent]] Look around.")
        _ = try waitForOpenCodeTurn(executable, containing: "[[subagent]]")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture's explore agent reported back.", timeout: .seconds(15))
        try assert(try openCodeExpandActivity(), "The turn's work opens.")
        let subagentTurn = try cli(["conversation", "history", taskID])
        let agentActivity = try unwrap((subagentTurn["activities"] as? [[String: Any]])?.first { $0["agentPath"] as? String == "explore" }, "explore activity")
        let child = try unwrap(agentActivity["childThreadID"] as? String)
        let parent = try unwrap(try taskRecord(id: taskID)?["openCodeSessionID"] as? String)
        let fixtureSessions = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: sessionsURL)) as? [String: Any], "fixture sessions")
        try assert((fixtureSessions[child] as? [String: Any])?["parentID"] as? String == parent, "The row stands for the subagent's child session.")
        let agentRow = try unwrap(try scrollTranscriptUntilExists("codex-subagent-row-\(child)"), "OpenCode's explore agent shows under Agents used.")
        try assert(agentRow.label.hasPrefix("Explore") || agentRow.name.hasPrefix("Explore"), "The row names the agent: \(agentRow)")
        try assert(agentRow.label == "Explore finished working" || agentRow.name == "Explore finished working", "The finished agent shows as completed: \(agentRow)")
        try assert(transcriptContains("Agents used") || (try query("*", containing: "Agents used")) != nil, "Finished agents are listed under Agents used.")
        try attach("opencode-10-subagent-row", elementID: "codex-subagent-row-\(child)")
        // The row opens the subagent's own work, read from its child session.
        let chevron = try unwrap(try queryInside("codex-subagent-row-\(child)", id: "subagent-row-chevron").first, "subagent row chevron")
        try click(chevron)
        _ = try waitFor("subagent-conversation-panel", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(20), "The subagent's window loads its history from the child session and shows its answer.") {
            try self.queryInside("subagent-conversation-panel", id: "assistant-message-*")
                .contains { $0.label == "The README is at the repository root." || $0.name == "The README is at the repository root." }
        }
        try assert(!(try queryInside("subagent-conversation-panel")).contains { $0.label == "Loading agent conversation…" || $0.name == "Loading agent conversation…" },
                   "The subagent's window finished loading.")
        try attach("opencode-10-subagent-history")
        let subagent = try cli(["conversation", "subagent-history", taskID, "--activity",
                                String(decoding: try JSONSerialization.data(withJSONObject: agentActivity), as: UTF8.self)])
        try assert(((subagent["messages"] as? [[String: Any]])?.last)?["text"] as? String == "The README is at the repository root.", "\(subagent)")
        try click(waitFor("subagent-back-button"))
        try waitForAbsence("subagent-conversation-panel", timeout: .seconds(5))

        // Agents info, at the bottom of the board's sidebar, shows OpenCode with the model
        // providers it is connected to as its account.
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        _ = try waitFor("agents-info-opencode", timeout: .seconds(40))
        _ = try waitFor("agents-info-login-opencode", timeout: .seconds(40))
        try attach("opencode-11-agents-info-signed-out", elementID: "agents-info-opencode")
        // Log in opens `opencode auth login` in a terminal, which the test can't drive; it connects a
        // model provider the way that login would leave it, and the open window follows the refresh.
        try JSONSerialization.data(withJSONObject: [["integrationID": "anthropic", "type": "api"]])
            .write(to: URL(fileURLWithPath: executable + ".auth.json"))
        _ = try runCLI(["usage", "get", "--refresh"])
        try waitUntil(timeout: .seconds(40), "A connected model provider shows as OpenCode's account.") {
            try self.query("agents-info-login-opencode") == nil
                && self.queryInside("agents-info-opencode").contains { $0.label == "anthropic" || $0.name == "anthropic" }
        }
        try attach("opencode-11-agents-info-connected", elementID: "agents-info-opencode")
        let providers = try unwrap(try runCLI(["providers", "list"])["result"] as? [[String: Any]], "providers")
        let opencode = try unwrap(providers.first { $0["provider"] as? String == "opencode" }, "OpenCode provider")
        try assert(opencode["productName"] as? String == "OpenCode", "\(opencode)")
        try assert(opencode["isInstalled"] as? Bool == true, "\(opencode)")
        try assert(opencode["installCommand"] as? String == "curl -fsSL https://opencode.ai/v2/install | bash", "\(opencode)")
        let missing = try runCLI(["conversation", "send", taskID, "--message", "Hello?"], expectedStatus: 1,
                                 extraEnvironment: ["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE": "none"])
        try assert(openCodeErrorMessage(missing).contains("OpenCode wasn't found"), "\(missing)")
        let old = try installOpenCodeFixture(named: "opencode-fixture-ui-old")
        let tooOld = try runCLI(["conversation", "send", taskID, "--message", "Hello?"], expectedStatus: 1, extraEnvironment: old)
        try assert(openCodeErrorMessage(tooOld).contains("too old for Playhouse") && openCodeErrorMessage(tooOld).contains("2.4.0"), "\(tooOld)")
    }

    /// What OpenCode's server reports reaches Playhouse: MCP status and its OAuth sign-in, and a
    /// plugin's background agent; an out-of-turn MCP call is refused.
    func assertOpenCodeServerFeatures(executable: String) throws {
        let root = dataDirectory.appendingPathComponent("opencode-mcp", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let servers: [String: Any] = ["mcpServers": [
            "oc-local": ["type": "stdio", "command": "node", "args": ["server.js"]],
            "oc-remote": ["type": "http", "url": "https://example.test/mcp"],
        ]]
        // The page lists the servers Claude and Codex read; OpenCode runs the same ones from the
        // folder's own opencode.json, which it reads itself.
        try JSONSerialization.data(withJSONObject: servers).write(to: root.appendingPathComponent(".mcp.json"))
        try JSONSerialization.data(withJSONObject: ["mcp": [
            "oc-local": ["type": "local", "command": ["node", "server.js"]],
            "oc-remote": ["type": "remote", "url": "https://example.test/mcp"],
        ]]).write(to: root.appendingPathComponent("opencode.json"))
        let mcpTask = try createOpenCodeTask(title: "OpenCode MCP", roots: [root.path])
        func statuses() throws -> [String: [String: Any]] {
            let report = try cli(["mcp", "status", "--task", mcpTask, "--provider", "opencode"])
            return Dictionary(uniqueKeysWithValues: (report["opencode"] as? [[String: Any]] ?? []).compactMap { entry in
                (entry["name"] as? String).map { ($0, entry) }
            })
        }
        let before = try statuses()
        try assert(before["oc-local"]?["status"] as? String == "connected", "\(before)")
        try assert(before["oc-remote"]?["needsSignIn"] as? Bool == true, "\(before)")
        // The MCP page marks the server OpenCode can't start without a sign-in with an OpenCode badge.
        func openCodeBadge(_ server: String) throws -> AccessibleElement? {
            try queryAll("mcp-signin-*").first { ($0.id ?? "").hasSuffix("-opencode") && ($0.id ?? "").contains(server) }
        }
        try openTask(named: "OpenCode MCP")
        try openMcpPage()
        try waitUntil(timeout: .seconds(30), "The server that needs a sign-in has an OpenCode badge.") { try openCodeBadge("oc-remote") != nil }
        try assert(try openCodeBadge("oc-local") == nil, "A connected server has no sign-in badge.")
        try attach("opencode-10-mcp-signin-badge", elementID: try unwrap(try openCodeBadge("oc-remote")?.id))
        try attach("opencode-10-mcp-page", elementID: "skills-page")
        try keys("Escape")
        try waitForAbsence("skills-page", timeout: .seconds(10))
        let started = try cli(["mcp", "authenticate", "--provider", "opencode", "--name", "oc-remote", "--task", mcpTask])
        try assert((started["authorizationUrl"] as? String ?? "").hasPrefix("https://example.test/oauth/mcp-oc-remote?attempt="), "\(started)")
        touch(executable + ".oauth-complete")
        let finished = try cli(["mcp", "authenticate-wait", "--provider", "opencode", "--name", "oc-remote", "--task", mcpTask])
        try assert(finished["signedIn"] as? Bool == true, "\(finished)")
        try assert(try statuses()["oc-remote"]?["needsSignIn"] as? Bool == false, "The finished sign-in no longer needs one.")
        try openMcpPage()
        try waitUntil(timeout: .seconds(30), "The page finishes checking.") { try self.query("mcp-checking-status") == nil }
        try assert(try openCodeBadge("oc-remote") == nil, "The signed-in server no longer has a sign-in badge.")
        try attach("opencode-10-mcp-signed-in", elementID: "skills-page")
        try keys("Escape")
        try waitForAbsence("skills-page", timeout: .seconds(10))
        try openTask(named: "OpenCode recovery")
        let call = try runCLI(["mcp", "call", "--tool", "mcp__docs__search", "--provider", "opencode"], expectedStatus: 1)
        try assert((call["error"] as? [String: Any])?["code"] as? String == "unavailable", "\(call)")
        try writeInstalledPlugin("oc-agent", source: """
        Playhouse.service.on("agent.finished", function (e) { return Playhouse.setState("finished", { status: e.status, result: e.result, error: e.error }); });
        """, placement: "composerActions", presentation: "headless", extra: ["events": ["agent.finished"]])
        _ = try cli(["agent", "run", "--plugin", "oc-agent", "--provider", "opencode", "--prompt", "Summarize the board."])
        var agentFinished: [String: Any]?
        try waitUntil(timeout: .seconds(30), "The plugin hears its OpenCode agent finish.") {
            agentFinished = (try? self.openCodePluginState("oc-agent"))?["finished"] as? [String: Any]
            return agentFinished != nil
        }
        try assert(agentFinished?["status"] as? String == "done", "\(agentFinished ?? [:])")
        try assert(agentFinished?["result"] as? String == "OpenCode fixture answered in build mode with fixture/fast.", "\(agentFinished ?? [:])")
    }

    // case-contract: test_opencode_turn_survives_daemon_restart | An OpenCode turn runs on a shared server that outlives a daemon killed mid-turn and records the running turn in its manifest; the next daemon reconnects to the same server, rebuilds the turn from the session's messages and follows it live, and records the answer OpenCode gives after the restart exactly once, without repeating what was recorded before. The session's messages reach the token map's log while the turn runs, once a model request ends, and the reattached turn writes the rest when it finishes, so the map holds both of its requests. The finished turn leaves its server with no turn recorded, and the adopted server stops once it has been idle for the idle timeout, removing its manifest. In the window the answer given after the restart appears once in the conversation and the task leaves In Progress.
    func test_opencode_turn_survives_daemon_restart() throws {
        _ = try installOpenCodeFixture(named: "opencode-fixture-ui-reattach")
        let executable = try unwrap(openCodeFixtureExecutable)
        let environment = restartServiceEnvironment(["PLAYHOUSE_E2E_OPENCODE_SERVER_IDLE_SECONDS": "3"])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let task = try cli([
            "task", "create", "--title", "OpenCode restart", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "opencode",
        ], extraEnvironment: environment)
        let taskID = try unwrap(task["id"] as? String)
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        try openTask(id: taskID)
        try sendFromComposer("[[hold]] [[step]] Survive a restart.")
        try waitUntil(timeout: .seconds(20), "The OpenCode turn holds.") { self.fileExists(executable + ".hold-ready") }
        _ = try waitFor("assistant-message-*", containing: "Holding the OpenCode turn.", timeout: .seconds(10))
        let server = try unwrap(agentManifest(kind: "opencode", service: environment), "OpenCode server manifest")
        let session = try unwrap(try cli(["task", "get", taskID], extraEnvironment: environment)["openCodeSessionID"] as? String)
        try assert((server.manifest["turns"] as? [String: Any])?[session] != nil, "The running turn is recorded on its server.")
        let requestLog = dataDirectory.appendingPathComponent("opencode-request-logs/\(session).jsonl")
        func logged(_ text: String) -> Bool { ((try? String(contentsOf: requestLog, encoding: .utf8)) ?? "").contains(text) }
        try waitUntil(timeout: .seconds(15), "The running turn's finished model request reaches the token map's log.") { logged("Holding the OpenCode turn.") }
        let agent = try unwrap(server.manifest["process"] as? [String: Any], "server process")
        try attach("opencode-11-before-restart")

        let launchesBefore = try openCodeLog(executable, ".launches").count
        try killDaemon(environment: environment)
        try assert(agentIsAlive(agent), "The OpenCode server outlives the daemon that started it.")
        try waitForStatus(taskID, "In Progress", environment: environment)
        touch(executable + ".hold-release")
        _ = try waitFor("assistant-message-*", containing: "Released the OpenCode turn.", timeout: .seconds(30))
        try waitUntil(timeout: .seconds(30), "The task leaves In Progress.") {
            ((try? self.cli(["task", "get", taskID], extraEnvironment: environment))?["status"] as? String).map { $0 != "In Progress" } ?? false
        }
        if try query("codex-activity-disclosure") != nil { try assert(try openCodeExpandActivity(), "The settled turn's work opens.") }
        try assert(try openCodeShownAnswers("Released the OpenCode turn.") == 1, "The answer given after the restart appears once in the window.")
        try assert(try openCodeShownAnswers("Holding the OpenCode turn.") <= 1, "What OpenCode wrote before the restart isn't shown again.")
        let texts = try historyTexts(taskID: taskID, environment: environment)
        try assert(texts.filter { $0 == "Released the OpenCode turn." }.count == 1, "\(texts)")
        try assert(texts.filter { $0 == "Holding the OpenCode turn." }.count == 1, "\(texts)")
        try waitUntil(timeout: .seconds(15), "The reattached turn writes the rest of its messages when it finishes.") { logged("Released the OpenCode turn.") }
        let waste = try cli(["task", "token-waste", taskID], extraEnvironment: environment)
        try assert((waste["agents"] as? [[String: Any]])?.filter { $0["id"] as? String == "opencode" }.map { $0["requests"] as? Int } == [2],
                   "The map holds the request before the restart and the one after it: \(waste)")
        try assert(try openCodeLog(executable, ".launches").count == launchesBefore, "The next daemon reconnects to the same server instead of starting one.")
        try waitUntil(timeout: .seconds(15), "The finished turn leaves no turn on its server.") { !self.openCodeServerTurns().contains(session) }
        try waitUntil(timeout: .seconds(30), "The idle OpenCode server stops.") { !self.agentIsAlive(agent) }
        try waitUntil(timeout: .seconds(10), "The stopped server's manifest is removed.") { self.agentManifest(kind: "opencode", service: environment) == nil }
        try attach("opencode-12-after-restart")
    }

    // case-contract: test_opencode_turn_held_elsewhere_at_restart_is_followed_later | An OpenCode turn whose reservation another process still holds when the next daemon starts keeps its turn record on the shared server through that daemon's startup scan, so the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. Once the reservation is free, the next schedule tick follows the turn on the same server, and the answer OpenCode gives afterwards is recorded exactly once, without repeating what was recorded before; the task then leaves In Progress and its turn is no longer recorded on the server.
    func test_opencode_turn_held_elsewhere_at_restart_is_followed_later() throws {
        _ = try installOpenCodeFixture(named: "opencode-fixture-ui-reattach-held")
        let executable = try unwrap(openCodeFixtureExecutable)
        let environment = restartServiceEnvironment()
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let task = try cli([
            "task", "create", "--title", "OpenCode turn held elsewhere", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "opencode",
        ], extraEnvironment: environment)
        let taskID = try unwrap(task["id"] as? String)
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        try openTask(id: taskID)
        try sendFromComposer("[[hold]] [[step]] Keep working while another process holds the turn.")
        try waitUntil(timeout: .seconds(20), "The OpenCode turn holds.") { self.fileExists(executable + ".hold-ready") }
        _ = try waitFor("assistant-message-*", containing: "Holding the OpenCode turn.", timeout: .seconds(10))
        let session = try unwrap(try cli(["task", "get", taskID], extraEnvironment: environment)["openCodeSessionID"] as? String)
        try waitUntil(timeout: .seconds(15), "The running turn is recorded on its server.") { self.openCodeServerTurns().contains(session) }
        let launchesBefore = try openCodeLog(executable, ".launches").count

        let holder = try ConversationTurnLockWaiter(dataDirectory: dataDirectory, taskID: taskID)
        try killDaemon(environment: environment)
        try assert(holder.waitUntilHeld(timeout: 10), "The test holds the turn's reservation once the daemon is gone.")
        try waitForStatus(taskID, "In Progress", environment: environment)
        try assert(openCodeServerTurns().contains(session), "The scan keeps the turn record of a turn another process holds.")
        _ = try cli(["schedule", "tick"], extraEnvironment: environment)
        try assert(openCodeServerTurns().contains(session), "A tick doesn't take a turn another process still holds.")
        try waitForStatus(taskID, "In Progress", environment: environment)
        try attach("opencode-held-elsewhere-1-in-progress-while-held")

        holder.release()
        _ = try cli(["schedule", "tick"], extraEnvironment: environment)
        touch(executable + ".hold-release")
        _ = try waitFor("assistant-message-*", containing: "Released the OpenCode turn.", timeout: .seconds(30))
        try waitUntil(timeout: .seconds(30), "The task leaves In Progress.") {
            ((try? self.cli(["task", "get", taskID], extraEnvironment: environment))?["status"] as? String).map { $0 != "In Progress" } ?? false
        }
        if try query("codex-activity-disclosure") != nil { try assert(try openCodeExpandActivity(), "The settled turn's work opens.") }
        try assert(try openCodeShownAnswers("Released the OpenCode turn.") == 1, "The answer given after the tick appears once in the window.")
        try assert(try openCodeShownAnswers("Holding the OpenCode turn.") <= 1, "What OpenCode wrote before the restart isn't shown again.")
        try attach("opencode-held-elsewhere-2-followed-and-settled")
        let texts = try historyTexts(taskID: taskID, environment: environment)
        try assert(texts.filter { $0 == "Released the OpenCode turn." }.count == 1, "\(texts)")
        try assert(texts.filter { $0 == "Holding the OpenCode turn." }.count == 1, "\(texts)")
        try assert(try openCodeLog(executable, ".launches").count == launchesBefore, "The tick follows the turn on the same server instead of starting one.")
        try waitUntil(timeout: .seconds(15), "The finished turn is no longer recorded on its server.") { !self.openCodeServerTurns().contains(session) }
    }

    // case-contract: test_opencode_token_map_reads_session_messages | An OpenCode task with no turn has no token map. After an OpenCode turn that reads a long build log and runs an explore subagent, the token map reads the messages OpenCode's server lists for the task's session and the subagent's child session, which the turn wrote beside the store before it finished: each assistant message is a request that was sent every message before it, the build log the read tool returned is the largest item, OpenCode's system prompt and tool definitions, which its server doesn't return, are one hidden-overhead item sent with every request and measured at about the 2,000 tokens the fixture bills for them, the final transcript's tokens equal the last request's reported input, and the subagent's child session is its own agent. With --turn, the turn's map holds its three main requests and the subagent's one, and its summary lists 4 model calls. The raw input's single-request scope labels each request reconstructed, its items add up to the input OpenCode reported with the earlier request's share as cache read, the log's full text reads back exactly as OpenCode returned it, and the JSON export holds the messages the request was sent. The map still reads after the daemon restarts with OpenCode gone, and deleting the task removes the messages it saved. The Token Stats modal shows the build log as the largest waster and opens its full text, lists the hidden overhead and the subagent, and the raw input's latest request reads as reconstructed.
    func test_opencode_token_map_reads_session_messages() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-token-map")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try createOpenCodeTask(title: "OpenCode token map", roots: [fixture.primary.path])
        let empty = try cli(["task", "token-waste", taskID])
        try assert(empty["available"] as? Bool == false, "A task with no OpenCode turn has no token map.")
        try openTask(named: "OpenCode token map")
        try sendFromComposer("[[token-map]] Map the tokens.")
        let turn = try waitForOpenCodeTurn(executable, containing: "[[token-map]]")
        _ = try waitFor("assistant-message-*", containing: "OpenCode fixture mapped its tokens.", timeout: .seconds(15))
        let child = try unwrap(turn["child"] as? String)
        let log = try unwrap(turn["log"] as? String)
        let sessionID = try unwrap(try taskRecord(id: taskID)?["openCodeSessionID"] as? String)
        let logs = dataDirectory.appendingPathComponent("opencode-request-logs", isDirectory: true)
        try assert(fileExists(logs.appendingPathComponent("\(sessionID).jsonl").path), "The turn wrote its session's messages beside the store.")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTokenStats(ofTaskID: taskID)
        try showTokenStatsSection("wasters")
        try assertTokenText("token-stats-waster-0-label", equals: "read")
        try attach("OpenCode wasters rank the build log first")
        try click(waitFor("token-stats-waster-0-show"))
        try assertTokenText("raw-input-text-label", equals: "read")
        let firstLine = try waitFor("raw-input-text-line-1", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: firstLine).contains("fixture build log line 0000: compiled module 0"),
                   "The first line is the log exactly as OpenCode returned it: \(firstLine)")
        try attach("Showing the OpenCode waster opens the build log")
        try click(waitFor("close-raw-input-button"))
        try waitForAbsence("raw-input-text-line-1", timeout: .seconds(5))
        try showTokenStatsSection("overhead")
        _ = try waitFor("*", containing: "System prompt, tool definitions and other context OpenCode does not return", timeout: .seconds(5))
        _ = try waitFor("token-stats-agent-opencode/\(child)", timeout: .seconds(5))
        try attach("OpenCode overhead lists the hidden system prompt and the subagent")

        try click(waitFor("token-stats-raw-input-button"))
        try click(waitFor("raw-input-scope-request", timeout: .seconds(10)))
        try assertTokenText("raw-input-request-number", equals: "Request 3 of 3")
        try assertTokenText("raw-input-request-exactness", equals: "Reconstructed")
        try assert(accessibleLabelOrValue(of: try waitFor("raw-input-request-note")).hasPrefix("Reconstructed: OpenCode resends the session's messages"),
                   "The view says how the OpenCode request was rebuilt.")
        try attach("An OpenCode request rebuilt from the session's messages")
        try click(waitFor("close-raw-input-button"))
        try click(waitFor("close-token-stats-button"))

        let report = try cli(["task", "token-waste", taskID])
        let agents = try unwrap(report["agents"] as? [[String: Any]], "token map agents")
        try assert(agents.map { $0["id"] as? String } == ["opencode", "opencode/\(child)"], "\(agents)")
        try assert(agents.first?["requests"] as? Int == 3, "\(agents)")
        let hidden = try unwrap((report["overhead"] as? [[String: Any]])?.first { $0["kind"] as? String == "hiddenOverhead" }, "hidden overhead")
        try assert(hidden["everyRequest"] as? Bool == true, "\(hidden)")
        try assert((1_900...2_100).contains(hidden["tokens"] as? Int ?? 0), "The hidden overhead is about what the fixture bills: \(hidden)")
        let topItem = try unwrap((report["wasters"] as? [[String: Any]])?.first?["item"] as? Int, "top waster item")
        let text = try cli(["task", "raw-input-text", taskID, "--item", String(topItem), "--length", "100000"])
        try assert(text["text"] as? String == log, "The log reads back exactly as OpenCode returned it.")
        let page = try cli(["task", "raw-input", taskID, "--scope", "request"])
        let request = try unwrap(page["request"] as? [String: Any], "raw input request")
        try assert(request["itemTokens"] as? Int == request["contextTokens"] as? Int, "The items add up to the input OpenCode reported: \(request)")
        let exported = try cli(["task", "raw-input-export", taskID, "--request", "1", "--format", "json"])
        try assert(exported["text"] as? String == "{\n  \"messages\" : [\n    \"[[token-map]] Map the tokens.\"\n  ]\n}", "\(exported)")
        let history = try cli(["conversation", "history", taskID])
        let turnID = try unwrap((history["messages"] as? [[String: Any]])?.first {
            $0["role"] as? String == "user" && $0["text"] as? String == "[[token-map]] Map the tokens."
        }?["turnID"] as? String, "turn ID")
        let scoped = try cli(["task", "token-waste", taskID, "--turn", turnID])
        try assert((scoped["agents"] as? [[String: Any]])?.map { $0["requests"] as? Int } == [3, 1], "The turn's three main requests and its subagent's one.")
        let turnUsage = try cli(["task", "token-usage", taskID, "--turn", turnID])
        try assert((turnUsage["callUsage"] as? [String: Any])?["totalCalls"] as? Int == 4, "\(turnUsage)")

        // The written messages outlive the daemon and OpenCode's server.
        terminateApp()
        if let pid = try daemonProcessID(environment: environment) {
            kill(pid_t(pid), SIGKILL)
            try waitUntil(timeout: .seconds(10), "The killed daemon exits.") {
                guard kill(pid_t(pid), 0) == 0 else { return true }
                let stat = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)) ?? ""
                return stat.split(separator: ")").last?.split(separator: " ").first == "Z"
            }
        }
        let gone = try cli(["task", "token-waste", taskID], extraEnvironment: ["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE": "none"])
        try assert((gone["agents"] as? [[String: Any]])?.count == 2, "The map still reads with OpenCode gone.")
        _ = try cli(["task", "delete", taskID])
        let saved = [logs.appendingPathComponent("\(sessionID).jsonl"), logs.appendingPathComponent("\(sessionID).subagent.\(child).jsonl")]
        try assert(!saved.contains { fileExists($0.path) }, "Deleting the task removes the messages it saved.")
    }

    // case-contract: test_plugin_agent_run_opencode_json_schema | agent.run with provider opencode and a JSON schema (CLI agent run --provider opencode --json-schema, Playhouse.agent.run from the popover with the plugin's provider) sends the plugin's prompt with the schema and an instruction to answer with only matching JSON to a read-only OpenCode session of its own. An answer whose JSON matches the schema, inside a Markdown code block or not, is the run's structured result, which the plugin's handler uses to create a board task. An answer that isn't JSON or doesn't match is asked for once more in the same session, naming what was wrong, and a matching second answer is the result; a second mismatch fails the run with an error saying OpenCode's answer didn't match the JSON schema and why, which the plugin files on the board. Each run's session is removed when it ends. In the window the popover's run on OpenCode creates the task from the corrected answer and shows its result, and a run that never matched shows on the board as a failed task.
    func test_plugin_agent_run_opencode_json_schema() throws {
        let environment = try installOpenCodeFixture(named: "opencode-fixture-ui-json")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE"])
        let answers = URL(fileURLWithPath: executable + ".json-answers")
        let corrected = "```json\n" + #"{"title": "Reply to Omri", "prompt": "Answer Omri's question.", "nothingNew": false}"# + "\n```"
        try JSONSerialization.data(withJSONObject: ["I'll draft the task for Dana.", corrected]).write(to: answers)
        try writeInstalledPlugin("slack-dms", source: Self.openCodeServiceAgentPluginSource, placement: "mainSidebar", presentation: "popover",
                                 name: "Slack DMs", icon: "bubble.left.and.bubble.right", extra: ["events": ["agent.finished"]])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        _ = try cli(["plugin", "refresh"])
        _ = try cli(["plugin", "state", "--id", "slack-dms", "--key", "provider", "--value", #""opencode""#])
        func finished() -> [String: Any]? { (try? openCodePluginState("slack-dms"))?["finished"] as? [String: Any] }
        func boardCard(_ title: String) throws -> AccessibleElement? {
            guard let id = try taskRecord(named: title)?["id"] as? String else { return nil }
            return try query("task-card-\(id)")
        }
        func liveSessions() -> Set<String> {
            let data = (try? Data(contentsOf: URL(fileURLWithPath: executable + ".sessions.json"))) ?? Data("{}".utf8)
            return Set(((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]).keys)
        }

        // The popover runs the agent on OpenCode; its first answer isn't JSON, so it is asked again.
        try click(waitFor("plugin-entry-slack-dms", timeout: .seconds(10)))
        try click(waitFor("dm-create-U7", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(30), "The plugin hears the OpenCode agent finish: \(finished() ?? [:])") { finished()?["status"] as? String == "done" }
        try assert(finished()?["title"] as? String == "Reply to Omri", "\(finished() ?? [:])")
        let turns = try openCodeTurns(executable)
        try assert(turns.count == 2, "The answer that wasn't JSON is asked for once more.")
        let first = turns.first?["prompt"] as? String ?? ""
        try assert(first.hasPrefix("Read the DMs of U7 and draft a task.\n\nAnswer with only a JSON value that matches this JSON Schema"), first)
        try assert(first.contains("\"nothingNew\""), "The prompt carries the plugin's schema.")
        try assert(turns.first?["sessionId"] as? String == turns.last?["sessionId"] as? String, "The correction goes to the same session.")
        try assert((turns.last?["prompt"] as? String ?? "").hasPrefix("Your answer didn't match the JSON Schema: the answer isn't JSON."), "\(turns)")
        try assert(turns.last?["model"] as? String == "fixture/fast", "\(turns)")
        try assert((turns.first?["permissions"] as? [[String: String]] ?? []).contains(["action": "edit", "resource": "*", "effect": "deny"]),
                   "The run's session is read-only.")
        try assert(!liveSessions().contains(turns.first?["sessionId"] as? String ?? ""), "The run's session is removed when it ends.")
        try waitUntil(timeout: .seconds(15), "The task from the corrected answer is on the board.") { try boardCard("Reply to Omri") != nil }
        try waitUntil(timeout: .seconds(10), "The popover shows the result: \(pluginText((try? query("dm-finished")) ?? nil))") {
            self.pluginText(try self.query("dm-finished")) == "done U7 Reply to Omri"
        }
        try attach("The OpenCode agent's corrected answer created a task", elementID: "plugin-surface-slack-dms")
        try keys("Escape")
        try waitForAbsence("dm-create-U7", timeout: .seconds(5))
        try attach("The task from the OpenCode agent's structured answer", elementID: try unwrap(try boardCard("Reply to Omri")?.id))

        // Two answers that don't match fail the run, and the plugin files it on the board.
        try JSONSerialization.data(withJSONObject: [#"{"title": "Only a title"}"#, #"{"title": "Still", "prompt": "No flag."}"#]).write(to: answers)
        _ = try cli(["plugin", "state", "--id", "slack-dms", "--key", "finished", "--value", "null"])
        try click(waitFor("plugin-entry-slack-dms"))
        try click(waitFor("dm-create-U7", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(30), "The run fails after a second mismatch: \(finished() ?? [:])") { finished()?["status"] as? String == "failed" }
        let reason = #"OpenCode's answer didn't match the JSON schema: $ is missing the required property "nothingNew"."#
        try assert(finished()?["error"] as? String == reason, "\(finished() ?? [:])")
        try keys("Escape")
        try waitForAbsence("dm-create-U7", timeout: .seconds(5))
        let failedCard = "Slack task failed for U7: \(reason)"
        try waitUntil(timeout: .seconds(15), "The failed run is on the board.") { try boardCard(failedCard) != nil }
        try attach("An OpenCode run that never matched the schema is filed as failed", elementID: try unwrap(try boardCard(failedCard)?.id))
        try assert(try openCodeTurns(executable).count == 4, "Each run asked once more.")
        try assert(liveSessions().isDisjoint(with: try openCodeTurns(executable).compactMap { $0["sessionId"] as? String }), "Every run's session is removed.")
    }
}

extension LinuxUIFixture {
    static let cases36: [String: LinuxUICase] = [
        "test_opencode_turn_runs_tools_and_resumes_session": { try $0.test_opencode_turn_runs_tools_and_resumes_session() },
        "test_opencode_tasks_share_one_server_with_native_discovery": { try $0.test_opencode_tasks_share_one_server_with_native_discovery() },
        "test_opencode_catalog_marks_what_opencode_cannot_use": { try $0.test_opencode_catalog_marks_what_opencode_cannot_use() },
        "test_opencode_answers_questions_and_side_chat_stays_read_only": { try $0.test_opencode_answers_questions_and_side_chat_stays_read_only() },
        "test_opencode_steer_and_stop_running_turn": { try $0.test_opencode_steer_and_stop_running_turn() },
        "test_opencode_missing_session_and_unavailable_provider": { try $0.test_opencode_missing_session_and_unavailable_provider() },
        "test_opencode_turn_survives_daemon_restart": { try $0.test_opencode_turn_survives_daemon_restart() },
        "test_opencode_turn_held_elsewhere_at_restart_is_followed_later": { try $0.test_opencode_turn_held_elsewhere_at_restart_is_followed_later() },
        "test_opencode_token_map_reads_session_messages": { try $0.test_opencode_token_map_reads_session_messages() },
        "test_plugin_agent_run_opencode_json_schema": { try $0.test_plugin_agent_run_opencode_json_schema() },
    ]
}
