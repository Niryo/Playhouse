import Foundation

/// The plugin scripts the Cases31/32 ports install, the same ones the macOS suite uses.
extension LinuxUIFixture {
    static let pluginContextSource = """
    function Context() {
      var props = Playhouse.useProps();
      var state = React.useState("idle");
      function report(promise, label) {
        promise.then(function () { state[1](label + ": ok"); }, function (error) { state[1](label + ": " + error.code); });
      }
      var task = props.task;
      var composer = props.composer;
      return h(Stack, { spacing: 6, align: "leading" },
        h(Text, { testID: "plugin-placement" }, props.plugin.placement),
        h(Text, { testID: "plugin-version" }, String(props.plugin.version)),
        h(Text, { testID: "plugin-task" }, task ? task.title : "no task"),
        h(Text, { testID: "plugin-repositories" }, props.repositories ? props.repositories.map(function (r) { return r.repositoryPath.split("/").pop(); }).join(",") : "no repositories"),
        h(Text, { testID: "plugin-draft" }, composer ? composer.draft : "no composer"),
        h(Text, { testID: "plugin-selection" }, composer ? composer.selection.text : "no selection"),
        h(Text, { testID: "plugin-status" }, state[0]),
        h(Button, { testID: "plugin-rename", onPress: function () {
          Playhouse.bridge("task.rename", { taskID: task.id, title: "Renamed by plugin" })
            .then(function (result) { state[1]("renamed: " + result.title); });
        } }, h(Text, null, "Rename")),
        h(Button, { testID: "plugin-upper", onPress: function () {
          Playhouse.ui.composer.replaceSelection(composer.selection.text.toUpperCase());
        } }, h(Text, null, "Uppercase")),
        h(Button, { testID: "plugin-count", onPress: function () {
          Playhouse.bridge("task.list", {}).then(function (result) { state[1]("tasks: " + result.tasks.length); }, function (error) { state[1]("count: " + error.code + " " + error.message); });
        } }, h(Text, null, "Count")),
        h(Button, { testID: "plugin-set-draft", onPress: function () { report(Playhouse.ui.composer.setDraft("fresh draft"), "setDraft"); } }, h(Text, null, "Set draft")),
        h(Button, { testID: "plugin-insert", onPress: function () { report(Playhouse.ui.composer.insertText("!"), "insert"); } }, h(Text, null, "Insert")),
        h(Button, { testID: "plugin-focus", onPress: function () { report(Playhouse.ui.composer.focus(), "focus"); } }, h(Text, null, "Focus")),
        h(Button, { testID: "plugin-recursive", onPress: function () { report(Playhouse.bridge("plugin.render", { page: "Text" }), "render"); } }, h(Text, null, "Render")),
        h(Button, { testID: "plugin-open", onPress: function () {
          Playhouse.bridge("task.list", {}).then(function (result) { return Playhouse.ui.openTask(result.tasks[0].id); });
        } }, h(Text, null, "Open")),
        h(Button, { testID: "plugin-close", onPress: function () { Playhouse.ui.close(); } }, h(Text, null, "Close")));
    }
    Playhouse.render(h(Context));
    """

    /// The same workspace probe plugin the CLI case renders headlessly (`PLUGIN_WORKSPACE_SOURCE`).
    static let pluginWorkspaceSource = """
    function Probe() {
      var props = Playhouse.useProps();
      var workspace = props.workspace || {};
      var state = React.useState("idle");
      function report(promise, label) {
        promise.then(function () { state[1](label + ": ok"); }, function (error) { state[1](label + ": " + error.code); });
      }
      function openFirst() {
        if (!props.task) { report(Playhouse.ui.openDiff({ repository: "none", path: "none.txt", group: "unviewed" }), "openDiff"); return; }
        Playhouse.bridge("task.changes.list", { taskID: props.task.id }).then(function (inventory) {
          var entry = inventory.unviewed[0] || { repository: "none", path: "none.txt", group: "unviewed" };
          report(Playhouse.ui.openDiff(entry), "openDiff");
        });
      }
      return h(Stack, { spacing: 4, align: "leading", group: true, testID: "probe" },
        h(Text, { testID: "probe-revision" }, workspace.revision === undefined ? "no workspace" : "revision " + workspace.revision),
        h(Text, { testID: "probe-open" }, workspace.openDiff ? "open " + workspace.openDiff.path : "no diff"),
        h(Text, { testID: "probe-rail" }, props.sidebar ? (props.sidebar.collapsed ? "rail" : "expanded") : "no sidebar"),
        h(Text, { testID: "probe-status" }, state[0]),
        h(Text, { testID: "probe-state" }, "saved " + ((props.state || {}).clicks || 0)),
        h(Button, { testID: "probe-refresh", onPress: function () { report(Playhouse.ui.refreshWorkspace(), "refresh"); } }, h(Text, null, "Refresh")),
        h(Button, { testID: "probe-open-diff", onPress: openFirst }, h(Text, null, "Open first diff")),
        h(Button, { testID: "probe-chat", onPress: function () { report(Playhouse.ui.toggleChat(), "chat"); } }, h(Text, null, "Chat")),
        h(Button, { testID: "probe-save", onPress: function () { report(Playhouse.setState("clicks", ((props.state || {}).clicks || 0) + 1), "save"); } }, h(Text, null, "Save")));
    }
    Playhouse.render(h(Probe));
    """

    /// The same fetch plugin the CLI case renders headlessly (`PLUGIN_FETCH_SOURCE`).
    static let pluginFetchSource = """
    function Fetcher() {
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
    """
    static let pluginImageSource = #"""
function Avatars() {
  var copies = React.useState(1);
  var avatars = [];
  for (var index = 1; index <= copies[0]; index++) {
    avatars.push(h(Image, { key: index, url: BASE + "/avatar.png", size: 48, circle: true, label: "Avatar " + index, testID: "image-remote-" + index }));
  }
  return h(Stack, { spacing: 12, align: "leading", group: true, testID: "image-plugin" },
    h(Stack, { axis: "h", spacing: 12 }, avatars),
    h(Button, { style: "bordered", testID: "image-add-copy", onPress: function () { copies[1](copies[0] + 1); } }, h(Text, null, "Add a copy")),
    h(Text, { size: 11, testID: "image-copies" }, "Copies: ", String(copies[0])),
    h(Image, { url: FILE, width: 64, height: 32, cornerRadius: 8, label: "Picture from disk", testID: "image-file" }),
    h(Image, { url: BASE + "/avatar.png", size: 24, testID: "image-decorative" }),
    h(Stack, { axis: "h", spacing: 12 },
      h(Image, { url: BASE + "/not-an-image.png", size: 48, placeholder: "person.crop.circle", label: "Not a picture", testID: "image-broken" }),
      h(Image, { url: CLOSED + "/avatar.png", size: 48, placeholder: "person.crop.circle", label: "Unreachable picture", testID: "image-refused" })));
}
Playhouse.render(h(Avatars));
"""#
    static let taskCardPluginSource = #"""
function Card() {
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
    // The plugin keeps running as its card changes columns: show only its latest entries, on one
    // line, so a trailing probe up to the throttle's 10 seconds later doesn't re-flow the card's
    // bottom row under a click aimed at its other controls.
    h(Text, { size: 10, lineLimit: 1, testID: "card-log" }, log[0].slice(-3).join(", ")));
}
Playhouse.render(h(Card));
"""#
    static let taskCardButtonSource = #"""
function CardButton() {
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
    act("button-compose", "composer", function () { return Playhouse.ui.composer.setDraft("from the card"); }),
    act("button-move", "moveTask", function () { return Playhouse.ui.moveTask(id, "Review"); }));
}
Playhouse.render(h(CardButton));
"""#
}
