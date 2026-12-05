import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Helpers and plugin sources for the Linux ports of PlayhouseUITests+Cases33.swift's script
// plugins' background halves (the macOS suite keeps these beside the cases).
extension LinuxUIFixture {
    static let serviceFocusPluginSource = #"""
function Panel() {
  var props = Playhouse.useProps();
  var state = props.state || {};
  return h(Stack, { spacing: 4 },
    h(Text, { testID: "service-focused" }, "focused " + (state.focused || 0)),
    h(Text, { testID: "service-heard" }, "heard " + (state.heard || []).join(",")),
    h(Text, { testID: "service-active" }, "service " + Playhouse.service.active));
}
Playhouse.service.on("app.focus", async function (event) {
  var state = Playhouse.props.state || {};
  await Playhouse.setState("focused", (state.focused || 0) + 1);
});
// No guard against its own writes: a service never hears those, so this can't loop.
Playhouse.service.on("plugin.stateChanged", async function (event) {
  var heard = (Playhouse.props.state || {}).heard || [];
  await Playhouse.setState("heard", heard.concat([event.payload.pluginID + ":" + event.key]));
});
Playhouse.render(h(Panel));
"""#
    static let serviceQuietPluginSource = #"""
Playhouse.service.on("app.focus", function () { return Playhouse.setState("focused", true); });
Playhouse.service.on("task.statusChanged", function (event) { return Playhouse.setState("moved", event.to); });
Playhouse.service.on("plugin.stateChanged", function (event) {
  if (event.key !== "heard") return Playhouse.setState("heard", event.payload.pluginID + ":" + event.key);
});
"""#
    // Writes the other plugin's state whenever its own "ball" changes, so two of them would
    // wake each other forever if a chain of events had no end.
    static let servicePingPongSource = #"""
Playhouse.service.on("plugin.stateChanged", async function (event) {
  if (event.key !== "ball") return;
  var self = Playhouse.props.plugin.id;
  var hits = ((Playhouse.props.state || {}).hits || 0) + 1;
  await Playhouse.setState("hits", hits);
  await Playhouse.bridge("plugin.state.set", { pluginID: self === "ping-service" ? "pong-service" : "ping-service", key: "ball", value: hits });
});
"""#
    static let serviceHeadlessHandlersSource = #"""
Playhouse.service.on("app.focus", async function () {
  var tasks = await Playhouse.bridge("task.list", {});
  await Playhouse.setState("tasks", tasks.tasks.length);
  try { await Playhouse.ui.close(); } catch (error) { await Playhouse.setState("ui", error.code); }
  try { await Playhouse.bridge("plugin.services", {}); } catch (error) { await Playhouse.setState("internal", error.code); }
  try {
    var answer = await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_read_user_profile", { user: "U1" });
    await Playhouse.setState("mcp", answer.content[0].text);
  } catch (error) { await Playhouse.setState("mcp", error.code); }
  try {
    var run = await Playhouse.agent.run({ prompt: "Summarize", context: { kind: "probe" } });
    await Playhouse.setState("run", run.runID);
  } catch (error) { await Playhouse.setState("run", error.code); }
});
Playhouse.service.on("agent.finished", async function (e) {
  await Playhouse.setState("finished", { status: e.status, kind: e.context.kind, title: e.result.title, runID: e.runID, same: e.payload.runID === e.runID });
});
Playhouse.service.on("task.statusChanged", function () { throw new Error("The move handler broke."); });
Playhouse.render(h(Text, { testID: "never" }, "never rendered"));
"""#
    static let servicePopoverCallsSource = #"""
function Calls() {
  var result = React.useState("idle");
  function call() {
    Playhouse.mcp.call("mcp__claude_ai_Slack__slack_read_user_profile", {}).then(
      function (answer) { result[1]("mcp " + answer.content[0].text); },
      function (error) { result[1]("mcp " + error.code); });
  }
  function run() {
    Playhouse.agent.run({ prompt: "Go", context: { kind: "ui" } }).then(
      function (answer) { result[1]("run " + answer.runID); },
      function (error) { result[1]("run " + error.code); });
  }
  var off = Playhouse.service.on("app.focus", function () { result[1]("service handler ran in the UI"); });
  return h(Stack, {},
    h(Button, { testID: "call-mcp", onPress: call }, h(Text, {}, "MCP")),
    h(Button, { testID: "call-agent", onPress: run }, h(Text, {}, "Agent")),
    h(Text, { testID: "call-result" }, result[0] + (Playhouse.service.active ? " (service)" : "")));
}
Playhouse.render(h(Calls));
"""#
    static let serviceMcpPluginSource = #"""
Playhouse.service.on("app.focus", async function () {
  var answer = await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_search_public_and_private", { query: "to:me", channel_types: "im" });
  await Playhouse.setState("people", answer.content.map(function (block) { return block.text; }));
  // Not in the manifest's mcpTools: refused before Claude Code is asked.
  try { await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_read_user_profile", {}); } catch (error) { await Playhouse.setState("denied", error.code); }
});
function People() {
  var people = (Playhouse.useProps().state || {}).people || [];
  return h(Text, { testID: "mcp-people" }, people.length ? people.join(", ") : "nobody yet");
}
Playhouse.render(h(People));
"""#
    static let serviceCodexMcpPluginSource = #"""
Playhouse.service.on("app.focus", async function () {
  var answer = await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_search_public_and_private", { query: "to:me" }, { provider: "codex" });
  await Playhouse.setState("people", answer.content.map(function (block) { return block.text; }));
});
function People() {
  var people = (Playhouse.useProps().state || {}).people || [];
  return h(Text, { testID: "mcp-people" }, people.length ? people.join(", ") : "nobody yet");
}
Playhouse.render(h(People));
"""#
    static let serviceSlowPluginSource = #"""
Playhouse.service.on("task.statusChanged", async function (event) {
  await Playhouse.setState("before", event.to);
  await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_read_channel", { channel_id: "D1" });
  await Playhouse.setState("after", event.to);
});
"""#
    static let serviceListenerPluginSource = #"""
Playhouse.service.on("agent.finished", function (e) { return Playhouse.setState("finished", e.runID); });
"""#
    static let serviceAgentPluginSource = #"""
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

    func pluginState(_ pluginID: String, environment: [String: String] = [:]) throws -> [String: Any] {
        try unwrap((try runCLI(["plugin", "state", "--id", pluginID], extraEnvironment: environment)["result"] as? [String: Any])?["state"] as? [String: Any],
                   "\(pluginID)'s state")
    }

    /// Makes the app inactive and active again, as the user coming back to it does: the window
    /// raises app.focus. The macOS helper switches to Finder and back; here another X client's
    /// window takes the focus for a moment.
    func refocusApp() throws {
        try activateOtherAppThenReturn()
    }

    func focusCountIs(_ count: Int, of pluginID: String) -> Bool {
        ((try? pluginState(pluginID))?["focused"] as? Int) == count
    }

    /// The text of the atom with `testID` in a `plugin render` tree.
    func pluginTreeText(_ tree: Any?, testID: String) -> String? {
        guard let node = tree as? [String: Any] else { return nil }
        let children = node["children"] as? [[String: Any]] ?? []
        if (node["props"] as? [String: Any])?["testID"] as? String == testID {
            return children.filter { $0["type"] as? String == "#text" }.compactMap { $0["text"] as? String }.joined()
        }
        return children.lazy.compactMap { self.pluginTreeText($0, testID: testID) }.first
    }

    /// The CLI error code of a response.
    func cliErrorCode(_ response: [String: Any]) -> String? { (response["error"] as? [String: Any])?["code"] as? String }

    /// A copy of the Codex app-server fixture under this case's data folder, owned by this case,
    /// as the macOS `installCodexFixture(named:)`.
    func installCodexFixture(named name: String) throws -> [String: String] {
        ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": try installCodexFixtureExecutable(named: name).path]
    }

    /// The JSON lines of the file beside a provider fixture's executable.
    func fixtureLines(_ path: String) -> [[String: Any]] { (try? jsonLines(URL(fileURLWithPath: path))) ?? [] }

    /// Closes an open popover with Escape and moves the pointer off it (see "Known pitfalls").
    func closePopover(_ surfaceID: String) throws {
        try keys("Escape")
        try waitForAbsence(surfaceID, timeout: .seconds(10))
        try moveMouseAway()
    }
}
