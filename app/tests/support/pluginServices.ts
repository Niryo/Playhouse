/**
 * Helpers for the plugin placement, service and agent cases (PlayhouseUITests+Cases31/32/33/36):
 * the fetch fixture server (PluginFetchServer), a plugin's saved state, the window's focus coming
 * back (refocusApp), a `plugin render` tree's text, and the plugin sources those cases install.
 */
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'

/** The fetch fixture's routes (scripts/fixtures/plugin-fetch-server.py), served from the test process. */
export async function startPluginFetchServer(): Promise<{ base: string; closed: string; requests: (path: string) => number; close: () => Promise<void> }> {
  const counts = new Map<string, number>()
  const server = createServer((request, response) => {
    let body = ''
    request.on('data', chunk => { body += chunk })
    request.on('end', () => {
      const path = request.url ?? '/'
      counts.set(path, (counts.get(path) ?? 0) + 1)
      const send = (status: number, text: string, type = 'text/plain', headers: Record<string, string> = {}) => {
        response.writeHead(status, { 'Content-Type': type, 'Content-Length': Buffer.byteLength(text), Connection: 'close', ...headers })
        response.end(text)
      }
      if (request.method === 'GET' && path === '/greeting') send(200, JSON.stringify({ message: 'hello from the fixture' }), 'application/json', { 'X-Fixture': 'playhouse' })
      else if (request.method === 'POST' && path === '/echo') {
        send(200, JSON.stringify({ method: request.method, token: request.headers['x-token'] ?? null, contentType: request.headers['content-type'] ?? null, body }), 'application/json')
      } else if (request.method === 'GET' && path === '/missing') send(404, 'nothing here')
      else if (request.method === 'GET' && path === '/redirect') send(302, '', 'text/plain', { Location: '/greeting' })
      else send(404, 'unexpected')
    })
  })
  const port = await listen(server)
  // A loopback port nothing listens on: bound, read, then released.
  const probe = createServer()
  const closedPort = await listen(probe)
  await new Promise<void>(resolve => probe.close(() => resolve()))
  return {
    base: `http://127.0.0.1:${port}`, closed: `http://127.0.0.1:${closedPort}`,
    requests: path => counts.get(path) ?? 0,
    close: () => new Promise<void>(resolve => { server.closeAllConnections(); server.close(() => resolve()) })
  }
}

function listen(server: Server): Promise<number> {
  return new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(0, '127.0.0.1', () => resolve((server.address() as AddressInfo).port))
  })
}

/** runCLI with expectedStatus: the CLI's exit status and whole JSON response, whatever the status. */
export function cliResponse(playhouse: Playhouse, args: string[], environment: NodeJS.ProcessEnv = {}): { status: number | null; response: Record<string, any> } {
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), args, { env: { ...playhouse.env, ...environment }, encoding: 'utf8', timeout: 60_000, maxBuffer: 64 * 1024 * 1024 })
  let response: Record<string, any> = {}
  try { response = JSON.parse(result.stdout.trim().split('\n').pop() ?? '') } catch {}
  return { status: result.status, response }
}

/** jsonLines: each JSON line of a fixture's log, skipping lines that don't parse. */
export function jsonLines(path: string): any[] {
  if (!existsSync(path)) return []
  return readFileSync(path, 'utf8').split('\n').filter(Boolean).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

/** Whether a process is alive (kill(pid, 0) == 0). */
export function alive(pid: number): boolean {
  try { process.kill(pid, 0); return true } catch { return false }
}

/** pluginState: a plugin's saved values (`plugin state --id`). */
export function pluginState(playhouse: Playhouse, pluginID: string, environment: NodeJS.ProcessEnv = {}): Record<string, any> {
  return playhouse.cliWith<{ state: Record<string, any> }>(environment, 'plugin', 'state', '--id', pluginID).state ?? {}
}

/** pluginState that tolerates a daemon starting over (a waitUntil's `try?`). */
export function pluginStateOrEmpty(playhouse: Playhouse, pluginID: string, environment: NodeJS.ProcessEnv = {}): Record<string, any> {
  try { return pluginState(playhouse, pluginID, environment) } catch { return {} }
}

/** The plugins `plugin list` reports, by ID. */
export function pluginRecords(playhouse: Playhouse): Record<string, Record<string, any>> {
  const plugins = playhouse.cli<{ plugins: Record<string, any>[] }>('plugin', 'list').plugins
  return Object.fromEntries(plugins.map(plugin => [plugin.id as string, plugin]))
}

/**
 * refocusApp / activateOtherAppThenReturn: the app gives up the front and comes back. The window
 * is minimized until no window of the app's own has focus, then restored and focused, so the main
 * process raises app.focus for the daemon's services and the window's own focus event reaches the
 * mounted plugins.
 */
export async function refocusApp(app: ElectronApplication) {
  const left = await app.evaluate(async ({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    // Only a window that has shown itself can be left: until then the app is still launching.
    const shown = Date.now() + 10_000
    while (!window.isVisible() && Date.now() < shown) await new Promise(resolve => setTimeout(resolve, 50))
    window.minimize()
    const deadline = Date.now() + 5_000
    while (BrowserWindow.getFocusedWindow() && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 50))
    const unfocused = BrowserWindow.getFocusedWindow() === null
    // Let the app's blur handler see that no window of its own has focus.
    await new Promise(resolve => setTimeout(resolve, 200))
    window.restore()
    window.show()
    window.focus()
    const back = Date.now() + 5_000
    while (BrowserWindow.getFocusedWindow() !== window && Date.now() < back) await new Promise(resolve => setTimeout(resolve, 50))
    return unfocused
  })
  expect(left, 'Another app comes to the front.').toBe(true)
}

/** pluginTreeText: the text of the atom with `testID` in a `plugin render` tree. */
export function pluginTreeText(tree: any, testID: string): string | undefined {
  if (!tree || typeof tree !== 'object') return undefined
  const children: any[] = tree.children ?? []
  if (tree.props?.testID === testID) return children.filter(child => child.type === '#text').map(child => child.text ?? '').join('')
  for (const child of children) {
    const text = pluginTreeText(child, testID)
    if (text !== undefined) return text
  }
  return undefined
}

/** waitForStableFrame: the element's frame held still for 150 ms. */
export async function waitForStableFrame(locator: Locator, message = 'The element settles.') {
  let last = ''
  await expect.poll(async () => {
    const frame = JSON.stringify(await locator.boundingBox())
    await new Promise(resolve => setTimeout(resolve, 150))
    const stable = frame === JSON.stringify(await locator.boundingBox()) && frame === last && frame !== 'null'
    last = frame
    return stable
  }, { timeout: 10_000, message }).toBe(true)
}

export const box = async (locator: Locator) => (await locator.boundingBox())!

export async function sleep(milliseconds: number) {
  await new Promise(resolve => setTimeout(resolve, milliseconds))
}

/** A board card by its task's title (the native boardCard): undefined until the task exists. */
export function boardCard(playhouse: Playhouse, page: Page, title: string): Locator | undefined {
  const task = playhouse.tasks().find(candidate => candidate.title === title)
  return task ? page.getByTestId(`task-card-${task.id}`) : undefined
}

/** waitUntil over a board card that may not exist yet. */
export async function expectBoardCard(playhouse: Playhouse, page: Page, title: string, message: string, timeout = 15_000) {
  await expect.poll(async () => {
    const card = boardCard(playhouse, page, title)
    return card ? await card.count() > 0 : false
  }, { timeout, message }).toBe(true)
  return boardCard(playhouse, page, title)!
}

/** PlayhouseUITests.pluginShellSource. */
export const pluginShellSource = `function ShellRunner() {
  var props = Playhouse.useProps();
  var greeting = React.useState("loading");
  var status = React.useState("idle");
  function report(promise) {
    promise.then(function (text) { status[1](text); }, function (error) { status[1]("error: " + error.code); });
  }
  React.useEffect(function () {
    Playhouse.shell.run("cat greeting.txt; echo ran >> runs.txt", { cwd: FOLDER })
      .then(function (r) { greeting[1](r.stdout.trim()); }, function (error) { greeting[1]("error: " + error.code); });
  }, []);
  return h(Stack, { spacing: 6 },
    h(Text, { testID: "shell-greeting" }, greeting[0]),
    h(Text, { testID: "shell-status" }, status[0]),
    h(Text, { testID: "shell-background" }, (props.state || {}).answer || "not asked"),
    h(Button, { testID: "shell-values", onPress: function () {
      report(Playhouse.shell.run('printf "%s, %s, " "$1" "$GREETING"; cat', { args: ["a b $(exit 9)"], env: { GREETING: "hi" }, stdin: "piped" })
        .then(function (r) { return r.stdout; }));
    } }, h(Text, null, "Values")),
    h(Button, { testID: "shell-fail", onPress: function () {
      report(Playhouse.shell.run("echo partial; echo broken >&2; exit 3")
        .then(function (r) { return r.exitCode + " " + r.stdout.trim() + " " + r.stderr.trim(); }));
    } }, h(Text, null, "Fail")),
    h(Button, { testID: "shell-write", onPress: function () {
      report(Playhouse.shell.run('echo "$1" > made.txt', { args: ["made by bash"], cwd: FOLDER }).then(function (r) { return "wrote " + r.exitCode; }));
    } }, h(Text, null, "Write")),
    h(Button, { testID: "shell-timeout", onPress: function () {
      report(Playhouse.shell.run("sleep 60 & echo $! > sleeper.txt; wait", { cwd: FOLDER, timeout: 1 }).then(function () { return "finished"; }));
    } }, h(Text, null, "Timeout")),
    h(Button, { testID: "shell-invalid", onPress: function () {
      report(Playhouse.shell.run("pwd", { cwd: FOLDER + "/missing" }).then(function () { return "ran"; }));
    } }, h(Text, null, "Invalid")),
    h(Button, { testID: "shell-ask", onPress: function () { report(Playhouse.setState("ask", "background").then(function () { return "asked"; })); } }, h(Text, null, "Ask")));
}
Playhouse.service.on("plugin.stateChanged", async function (e) {
  if (e.key !== "ask") return;
  var r = await Playhouse.shell.run('echo "$1 half"', { args: [e.value] });
  await Playhouse.setState("answer", r.stdout.trim());
});
Playhouse.render(h(ShellRunner));
`

/** PlayhouseUITests.pluginFetchSource. */
export const pluginFetchSource = `function Fetcher() {
  var greeting = React.useState("loading");
  var status = React.useState("idle");
  React.useEffect(function () {
    fetch(BASE + "/greeting").then(function (response) { return response.json(); })
      .then(function (body) { greeting[1](body.message); }, function (error) { greeting[1]("error: " + error.code); });
  }, []);
  function report(promise) {
    promise.then(function (text) { status[1](text); }, function (error) { status[1]("error: " + error.code); });
  }
  return h(Stack, { spacing: 6 },
    h(Text, { testID: "fetch-greeting" }, greeting[0]),
    h(Text, { testID: "fetch-status" }, status[0]),
    h(Button, { testID: "fetch-get", onPress: function () {
      report(fetch(BASE + "/greeting").then(function (r) {
        return r.json().then(function (body) { return r.status + " " + r.headers.get("X-Fixture") + " " + body.message; });
      }));
    } }, h(Text, null, "Get")),
    h(Button, { testID: "fetch-post", onPress: function () {
      report(fetch(BASE + "/echo", { method: "POST", headers: { "X-Token": "secret", "Content-Type": "application/json" }, body: JSON.stringify({ n: 1 }) })
        .then(function (r) { return r.json(); })
        .then(function (echo) { return echo.method + " " + echo.token + " " + echo.body; }));
    } }, h(Text, null, "Post")),
    h(Button, { testID: "fetch-missing", onPress: function () {
      report(fetch(BASE + "/missing").then(function (r) {
        return r.text().then(function (text) { return r.status + " " + r.ok + " " + text; });
      }));
    } }, h(Text, null, "Missing")),
    h(Button, { testID: "fetch-redirect", onPress: function () {
      report(fetch(BASE + "/redirect").then(function (r) { return r.redirected + " " + r.url.split("/").pop() + " " + r.status; }));
    } }, h(Text, null, "Redirect")),
    h(Button, { testID: "fetch-bare", onPress: function () {
      report(fetch(BASE).then(function (r) { return r.redirected + " " + r.status; }));
    } }, h(Text, null, "Bare")),
    h(Button, { testID: "fetch-refused", onPress: function () {
      report(fetch(CLOSED + "/greeting").then(function () { return "reached"; }));
    } }, h(Text, null, "Refused")),
    h(Button, { testID: "fetch-file", onPress: function () {
      report(fetch("file:///etc/hosts").then(function () { return "read"; }));
    } }, h(Text, null, "File")));
}
Playhouse.render(h(Fetcher));
`

/** PlayhouseUITests.taskCardPluginSource. */
export const taskCardPluginSource = `function Card() {
  var props = Playhouse.useProps();
  var log = React.useState([]);
  var probes = React.useState(0);
  var focusProbes = React.useState(0);
  React.useEffect(function () {
    var note = function (entry) { log[1](function (entries) { return entries.concat([entry]); }); };
    var probe = Playhouse.throttle(function (reason) {
      probes[1](function (count) { return count + 1; });
      if (reason === "focus") focusProbes[1](function (count) { return count + 1; });
      note("probe " + reason);
    }, 10);
    var offMove = Playhouse.on("task.statusChanged", function (event) { note(event.from + " to " + event.to); probe("move"); });
    var offFocus = Playhouse.on("app.focus", function () { probe("focus"); });
    var offState = Playhouse.on("plugin.stateChanged", function (event) { note("state " + event.key); offMove(); });
    return function () { offMove(); offFocus(); offState(); };
  }, []);
  return h(Stack, { axis: "h", spacing: 4 },
    h(Text, { size: 10, testID: "card-status" }, props.task ? props.task.status : "no task"),
    h(Text, { size: 10, testID: "card-probes" }, "probes " + probes[0]),
    h(Text, { size: 10, testID: "card-focus" }, "focus " + focusProbes[0]),
    h(Text, { size: 10, lineLimit: 1, testID: "card-log" }, log[0].slice(-3).join(", ")));
}
Playhouse.render(h(Card));
`

/** PlayhouseUITests.taskCardButtonSource. */
export const taskCardButtonSource = `function CardButton() {
  var props = Playhouse.useProps();
  var result = React.useState("idle");
  var id = props.task ? props.task.id : "none";
  function act(testID, label, call) {
    return h(Button, { testID: testID, style: "bordered", onPress: function () {
      call().then(function () { result[1](label + ": ok"); }, function (error) { result[1](label + ": " + error.code); });
    } }, h(Text, { size: 11 }, label));
  }
  return h(Stack, { spacing: 6, align: "leading" },
    h(Text, { testID: "button-task" }, props.task ? props.task.title : "no task"),
    h(Text, { size: 11, testID: "button-api" }, "resolveConflicts: " + typeof Playhouse.ui.resolveConflicts),
    h(Text, { size: 11, testID: "button-result" }, result[0]),
    act("button-alert", "alert", function () { return Playhouse.ui.alert("Card plugin alert", "Raised from the task card."); }),
    act("button-diff", "openDiff", function () { return Playhouse.ui.openDiff({}); }),
    act("button-refresh", "refreshWorkspace", function () { return Playhouse.ui.refreshWorkspace(); }),
    act("button-compose", "composer", function () { return Playhouse.ui.composer.setDraft("from the card"); }),
    act("button-move", "moveTask", function () { return Playhouse.ui.moveTask(id, "Review"); }));
}
Playhouse.render(h(CardButton));
`

/** PlayhouseUITests.sidebarSectionSource. */
export const sidebarSectionSource = `function Section() {
  var props = Playhouse.useProps();
  var id = props.plugin.id;
  var launches = React.useState(0);
  var late = React.useState(0);
  var result = React.useState("idle");
  var agents = props.agents || {};
  React.useEffect(function () {
    return Playhouse.on("app.launched", function () { launches[1](function (count) { return count + 1; }); });
  }, []);
  function act(name, call) {
    return h(Button, { testID: id + "-" + name, style: "bordered", onPress: function () {
      call().then(function (value) { result[1](name + ": " + JSON.stringify(value)); }, function (error) { result[1](name + ": " + error.code); });
    } }, h(Text, { size: 11 }, name));
  }
  var running = agents.runningTasks ? "claude " + agents.runningTasks.claude + ", codex " + agents.runningTasks.codex : "no agents";
  var usage = agents.usage ? agents.usage.providers.map(function (entry) { return entry.provider + (entry.installed ? " installed" : " missing"); }).join(", ") : "no usage";
  return h(Stack, { spacing: 4, align: "leading" },
    h(Text, { size: 11, testID: id + "-running" }, running),
    h(Text, { size: 11, testID: id + "-usage" }, usage),
    h(Text, { size: 11, testID: id + "-launches" }, "launches " + launches[0] + ", late " + late[0]),
    h(Text, { size: 11, testID: id + "-result" }, result[0]),
    h(Stack, { axis: "h", spacing: 4 },
      h(Button, { testID: id + "-listen", style: "bordered", onPress: function () {
        Playhouse.on("app.launched", function () { late[1](function (count) { return count + 1; }); });
      } }, h(Text, { size: 11 }, "listen")),
      act("confirm", function () { return Playhouse.ui.confirm({ title: "Run " + id + "?", message: "Asked from the sidebar bottom.", confirm: "Run It", destructive: true }); })),
    h(Stack, { axis: "h", spacing: 4 },
      act("open", function () { return Playhouse.ui.openURL("https://example.com/usage"); }),
      act("open-file", function () { return Playhouse.ui.openURL("file:///etc/hosts"); })));
}
Playhouse.render(h(Section));
`

/** PlayhouseUITests.schedulesPageSource. */
export const schedulesPageSource = `function Page() {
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
`

/** PlayhouseUITests.serviceFocusPluginSource. */
export const serviceFocusPluginSource = `function Panel() {
  var props = Playhouse.useProps();
  var state = props.state || {};
  return h(Stack, { spacing: 4 },
    h(Text, { testID: "service-timer" }, "ticks " + (state.ticks || 0)),
    h(Text, { testID: "service-focused" }, "focused " + (state.focused || 0)),
    h(Text, { testID: "service-heard" }, "heard " + (state.heard || []).join(",")),
    h(Text, { testID: "service-active" }, "service " + Playhouse.service.active));
}
Playhouse.service.on("plugin.timer", function () {
  return Playhouse.setState("ticks", ((Playhouse.props.state || {}).ticks || 0) + 1);
});
// Never runs: the timer is for background halves only.
Playhouse.on("plugin.timer", function () { return Playhouse.setState("mountedTicks", true); });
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
`

/** PlayhouseUITests.serviceSlowTimerPluginSource: holds its timer run open while the server at its state's `holdURL` accepts but never answers. */
export const serviceSlowTimerPluginSource = `Playhouse.service.on("plugin.timer", async function () {
  var state = Playhouse.props.state || {};
  await Playhouse.setState("started", (state.started || 0) + 1);
  try { await fetch(state.holdURL, { timeout: 50 }); } catch (error) {}
  await Playhouse.setState("finished", (state.finished || 0) + 1);
});
`

/** PlayhouseUITests.serviceQuietPluginSource. */
export const serviceQuietPluginSource = `Playhouse.service.on("app.focus", function () { return Playhouse.setState("focused", true); });
Playhouse.service.on("task.statusChanged", function (event) { return Playhouse.setState("moved", event.to); });
Playhouse.service.on("plugin.stateChanged", function (event) {
  if (event.key !== "heard") return Playhouse.setState("heard", event.payload.pluginID + ":" + event.key);
});
`

/** PlayhouseUITests.servicePingPongSource. */
export const servicePingPongSource = `Playhouse.service.on("plugin.stateChanged", async function (event) {
  if (event.key !== "ball") return;
  var self = Playhouse.props.plugin.id;
  var hits = ((Playhouse.props.state || {}).hits || 0) + 1;
  await Playhouse.setState("hits", hits);
  await Playhouse.bridge("plugin.state.set", { pluginID: self === "ping-service" ? "pong-service" : "ping-service", key: "ball", value: hits });
});
`

/** PlayhouseUITests.serviceHeadlessHandlersSource. */
export const serviceHeadlessHandlersSource = `Playhouse.service.on("app.focus", async function () {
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
`

/** PlayhouseUITests.servicePopoverCallsSource. */
export const servicePopoverCallsSource = `function Calls() {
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
`

/** PlayhouseUITests.serviceMcpPluginSource. */
export const serviceMcpPluginSource = `Playhouse.service.on("app.focus", async function () {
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
`

/** PlayhouseUITests.serviceCodexMcpPluginSource. */
export const serviceCodexMcpPluginSource = `Playhouse.service.on("app.focus", async function () {
  var answer = await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_search_public_and_private", { query: "to:me" }, { provider: "codex" });
  await Playhouse.setState("people", answer.content.map(function (block) { return block.text; }));
});
function People() {
  var people = (Playhouse.useProps().state || {}).people || [];
  return h(Text, { testID: "mcp-people" }, people.length ? people.join(", ") : "nobody yet");
}
Playhouse.render(h(People));
`

/** PlayhouseUITests.serviceSlowPluginSource. */
export const serviceSlowPluginSource = `Playhouse.service.on("task.statusChanged", async function (event) {
  await Playhouse.setState("before", event.to);
  await Playhouse.mcp.call("mcp__claude_ai_Slack__slack_read_channel", { channel_id: "D1" });
  await Playhouse.setState("after", event.to);
});
`

/** PlayhouseUITests.serviceListenerPluginSource. */
export const serviceListenerPluginSource = `Playhouse.service.on("agent.finished", function (e) { return Playhouse.setState("finished", e.runID); });
`

/** PlayhouseUITests.serviceAgentPluginSource. */
export const serviceAgentPluginSource = `var TASK_SCHEMA = { type: "object", properties: { title: { type: "string" }, prompt: { type: "string" }, nothingNew: { type: "boolean" } }, required: ["title", "prompt", "nothingNew"] };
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
`
