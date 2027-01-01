from test_bridge_support import *
from test_bridge_support import __file__

class BridgeTestCases24:
    # Each test ID is prefixed with the plugin's id, so two sections never share one.
    SIDEBAR_SECTION_SOURCE = """
function Section() {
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
"""
    # case-contract: test_plugin_sidebar_bottom_sections_and_agents_context | The board sidebar's bottom is the mainSidebarBottom placement, whose plugins always use the section presentation: a manifest or an authoring request with any other presentation there, or with section anywhere else, is invalid with an error naming the rule. A section plugin gets `props.agents` with the last-known agent usage report (the same providers `usage get` reports, each with whether its CLI is installed) and `runningTasks`, each provider's count of In Progress tasks, which counts a running Codex turn. The app.launched event reaches a plugin once per launch, and the first listener a plugin adds after it was emitted still hears it once; a later listener does not. ui.confirm and ui.openURL are host calls: confirm is answered only by the board (unavailable at the conversation sidebar; in `plugin render` it resolves null), and openURL accepts only http and https URLs (anything else is invalid_argument). In the window, sections stack at the bottom of the sidebar, each under a collapsible header with the plugin's name, open by default: collapsed, they sit one above the other at the bottom, and expanding the lower one grows it upward and pushes the upper one up. A section's collapsed state is its plugin state `collapsed` and survives a relaunch. The section's plugin hears app.launched, reads both providers' running counts, gets true from ui.confirm when the user confirms the board's dialog (showing its title, message and confirm button) and false when they cancel, opens http URLs and is refused other URLs, and the built-in Agents info section is not shown when no agent CLI is installed. Authoring a plugin there starts it as a section without asking how it opens: `plugin author --placement mainSidebarBottom` with a name and the section presentation records both and the placement, and in the window Add Plugin mode shows an Add here button below the sections whose setup goes from the name straight to the editor, which says it opens as a collapsible section.
    def test_plugin_sidebar_bottom_sections_and_agents_context(self):
        # Only a section sits at the sidebar's bottom, and a section only there.
        self.write_installed_plugin("bottom-probe", self.SIDEBAR_SECTION_SOURCE, placement="mainSidebarBottom", presentation="section")
        self.write_installed_plugin("bottom-popover", self.SIDEBAR_SECTION_SOURCE, placement="mainSidebarBottom", presentation="popover")
        self.write_installed_plugin("sidebar-section", self.SIDEBAR_SECTION_SOURCE, placement="mainSidebar", presentation="section")
        self.write_installed_plugin("conversation-probe", self.SIDEBAR_SECTION_SOURCE, placement="conversationSidebar", presentation="popover")
        refreshed = {plugin["id"]: plugin for plugin in self.assert_success(self.call_cli("plugin", "refresh")[0])["plugins"]}
        probe = refreshed["bottom-probe"]
        self.assertEqual((probe["placement"], probe["presentation"], probe["valid"]), ("mainSidebarBottom", "section", True), probe["errors"])
        self.assertFalse(refreshed["bottom-popover"]["valid"])
        self.assertTrue(any('always a collapsible section; its presentation must be "section"' in error for error in refreshed["bottom-popover"]["errors"]),
                        refreshed["bottom-popover"]["errors"])
        self.assertFalse(refreshed["sidebar-section"]["valid"])
        self.assertTrue(any("only at the Main sidebar bottom" in error for error in refreshed["sidebar-section"]["errors"]), refreshed["sidebar-section"]["errors"])
        for placement, presentation, message in (("mainSidebarBottom", "popover", "always a collapsible section"),
                                                 ("mainSidebar", "section", "only at the Main sidebar bottom")):
            refused = self.call_cli("plugin", "author", "--placement", placement, "--name", "Bottom", "--presentation", presentation, expected_status=2)[0]
            self.assert_failure(refused, "invalid_argument")
            self.assertIn(message, refused["error"]["message"])
        authored = self.assert_success(self.call_cli("plugin", "author", "--placement", "mainSidebarBottom", "--name", "Usage", "--presentation", "section", "--provider", "claude")[0])["task"]
        self.assertEqual((authored["title"], authored["pluginPlacement"], authored.get("pluginAuthoringName"), authored.get("pluginAuthoringPresentation")),
                         ("Usage", "mainSidebarBottom", "Usage", "section"), "A plugin authored there starts as a section.")
        self.assertEqual(self.assert_success(self.call_cli("plugin", "edit", "--id", authored["authoredPluginID"])[0])["task"]["pluginAuthoringPresentation"], "section")

        # The placement's context: the agents' last-known usage and running tasks.
        rendered = self.assert_success(self.call_cli("plugin", "render", "--plugin", "bottom-probe")[0])
        self.assertEqual(rendered["errors"], [])
        usage = self.assert_success(self.call_cli("usage", "get")[0])
        expected = ", ".join(f"{entry['provider']} {'installed' if entry['installed'] else 'missing'}" for entry in usage["providers"])
        self.assertEqual(self.plugin_text(self.plugin_node(rendered["tree"], "bottom-probe-usage")), expected, "props.agents.usage is the usage report.")
        self.assertEqual(self.plugin_text(self.plugin_node(rendered["tree"], "bottom-probe-running")), "claude 0, codex 0")
        other = self.create_task(title="Sidebar bottom context")
        no_agents = self.assert_success(self.call_cli("plugin", "render", "--plugin", "conversation-probe", "--task", other["id"])[0])
        self.assertEqual(self.plugin_text(self.plugin_node(no_agents["tree"], "conversation-probe-running")), "no agents", "Only the sidebar's bottom gets props.agents.")
        held = {}
        def render_while_running():
            held["tree"] = self.assert_success(self.call_cli("plugin", "render", "--plugin", "bottom-probe")[0])["tree"]
        task = self.create_task(title="Sidebar bottom running task")
        self.complete_fixture_turn(task["id"], while_turn_held=render_while_running)
        self.assertEqual(self.plugin_text(self.plugin_node(held["tree"], "bottom-probe-running")), "claude 0, codex 1", "A running Codex turn counts.")

        # app.launched reaches the listeners there are, and the first one added after it.
        launched = self.assert_success(self.call_cli("plugin", "render", "--plugin", "bottom-probe",
                                                     "--event", "@app.launched", "--event", "bottom-probe-listen:onPress", "--event", "bottom-probe-listen:onPress")[0])
        self.assertEqual(launched["errors"], [])
        self.assertEqual([(event["name"], event["listeners"]) for event in launched["emitted"]], [("app.launched", 1)])
        self.assertEqual(self.plugin_text(self.plugin_node(launched["tree"], "bottom-probe-launches")), "launches 1, late 0", "One launch, heard by the mounted listener.")
        unheard = """
function Late() {
  var heard = React.useState(0);
  return h(Stack, {},
    h(Text, { testID: "heard" }, "heard " + heard[0]),
    h(Button, { testID: "listen", onPress: function () {
      Playhouse.on("app.launched", function () { heard[1](function (count) { return count + 1; }); });
    } }, h(Text, {}, "listen")));
}
Playhouse.render(h(Late));
"""
        late = self.assert_success(self.render_plugin(unheard, "--event", "@app.launched", "--event", "listen:onPress", "--event", "+1", "--event", "listen:onPress", "--event", "+1"))
        self.assertEqual(late["errors"], [])
        self.assertEqual([(event["name"], event["listeners"]) for event in late["emitted"]], [("app.launched", 0)], "No listener yet when it is emitted.")
        self.assertEqual(self.plugin_text(self.plugin_node(late["tree"], "heard")), "heard 1", "The first listener added later hears it once; the second doesn't.")
        delivered = self.assert_success(self.call_cli("plugin", "event", "app.launched")[0])
        self.assertEqual(delivered["name"], "app.launched")

        # ui.confirm is the board's to answer; ui.openURL opens only web pages.
        def press(plugin_id, button, *options):
            pressed = self.assert_success(self.call_cli("plugin", "render", "--plugin", plugin_id, *options, "--event", f"{plugin_id}-{button}:onPress")[0])
            return self.plugin_text(self.plugin_node(pressed["tree"], f"{plugin_id}-result")), pressed["hostCalls"][-1]
        text, call = press("bottom-probe", "confirm")
        self.assertEqual(text, "confirm: null", "Headless, nobody is asked.")
        self.assertEqual((call["kind"], call["name"], call["ok"], call["arguments"]),
                         ("ui", "confirm", True, {"title": "Run bottom-probe?", "message": "Asked from the sidebar bottom.", "confirm": "Run It", "destructive": True}))
        text, call = press("conversation-probe", "confirm", "--task", other["id"])
        self.assertEqual((text, call["error"]["code"]), ("confirm: unavailable", "unavailable"), "Only the board asks to confirm.")
        for plugin_id, options in (("bottom-probe", ()), ("conversation-probe", ("--task", other["id"]))):
            text, call = press(plugin_id, "open", *options)
            self.assertEqual((text, call["arguments"]), ("open: null", {"url": "https://example.com/usage"}), f"{plugin_id} opens web pages.")
            text, call = press(plugin_id, "open-file", *options)
            self.assertEqual((text, call["error"]["code"]), ("open-file: invalid_argument", "invalid_argument"), "Only http and https open.")

        # The collapsed state is the plugin's state, as the window saves it.
        self.assert_success(self.call_cli("plugin", "state", "--id", "bottom-probe", "--key", "collapsed", "--value", "true")[0])
        listed = {plugin["id"]: plugin for plugin in self.assert_success(self.call_cli("plugin", "list")[0])["plugins"]}
        self.assertEqual(listed["bottom-probe"]["state"], {"collapsed": True})

    # Each test ID is prefixed with the plugin's id; it reads props.schedules when it has them.
    SCHEDULES_PAGE_SOURCE = """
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
    # case-contract: test_plugin_main_sidebar_schedules_context_and_new_task | A plugin at the board's mainSidebar placement gets `props.schedules`: `tasks`, the scheduled tasks exactly as `schedule list` returns them (soonest first, each with its schedule's kind and paused state), and `needsLoginItemsApproval`; with no schedules the list is empty, and a conversation sidebar plugin gets no schedules. ui.newTask (with schedule "recurring", "once" or none) and ui.openLoginItems are host calls only the board answers: a conversation sidebar plugin is refused as unavailable, and any other schedule is invalid_argument. The board's Scheduled Tasks button and popover are the built-in scheduled-tasks popover plugin, which can't be rendered headlessly (invalid_argument). In the window, a mainSidebar page plugin lists the schedules and follows them live as one is paused, and its ui.newTask opens a new task with the schedule picker up; disabling the built-in Scheduled Tasks removes its sidebar button, and enabling it brings back the button, which opens the Scheduled Tasks popover.
    def test_plugin_main_sidebar_schedules_context_and_new_task(self):
        self.write_installed_plugin("schedules-probe", self.SCHEDULES_PAGE_SOURCE, placement="mainSidebar", presentation="page")
        self.write_installed_plugin("schedules-conversation", self.SCHEDULES_PAGE_SOURCE, placement="conversationSidebar", presentation="popover")
        refreshed = {plugin["id"]: plugin for plugin in self.assert_success(self.call_cli("plugin", "refresh")[0])["plugins"]}
        self.assertTrue(refreshed["schedules-probe"]["valid"], refreshed["schedules-probe"]["errors"])
        def render(plugin_id, *options):
            rendered = self.assert_success(self.call_cli("plugin", "render", "--plugin", plugin_id, *options)[0])
            self.assertEqual(rendered["errors"], [])
            return rendered
        def text(rendered, plugin_id, name):
            return self.plugin_text(self.plugin_node(rendered["tree"], f"{plugin_id}-{name}"))

        # With no schedules, the list is there and empty.
        empty = render("schedules-probe")
        self.assertEqual((text(empty, "schedules-probe", "count"), text(empty, "schedules-probe", "approval")), ("0 scheduled", "approval false"))

        # The schedules are `schedule list`'s tasks, soonest first.
        now = datetime.datetime.now(datetime.timezone.utc)
        once = self.create_task(title="Plugin one-time schedule")
        self.assert_success(self.call_cli("schedule", "set", once["id"], "--prompt", "Tell me a story.", "--once", self.schedule_iso(now + datetime.timedelta(days=3)))[0])
        daily = self.create_task(title="Plugin daily schedule")
        self.assert_success(self.call_cli("schedule", "set", daily["id"], "--prompt", "Summarize the day.", "--repeat", "daily", "--time", "09:00", "--title", "Daily summary")[0])
        listed = [task["id"] for task in self.assert_success(self.call_cli("schedule", "list")[0])["tasks"]]
        self.assertEqual(sorted(listed), sorted([once["id"], daily["id"]]))
        scheduled = render("schedules-probe")
        self.assertEqual(text(scheduled, "schedules-probe", "count"), "2 scheduled")
        self.assertEqual(text(scheduled, "schedules-probe", "ids"), ",".join(listed), "props.schedules.tasks is `schedule list` in its order.")
        kinds = {task_id: kind for task_id, kind in zip(listed, text(scheduled, "schedules-probe", "kinds").split(","))}
        self.assertEqual(kinds, {once["id"]: "once", daily["id"]: "recurring"})
        self.assert_success(self.call_cli("schedule", "pause", daily["id"])[0])
        paused = render("schedules-probe")
        self.assertIn("recurring paused", text(paused, "schedules-probe", "kinds").split(","), "A paused schedule says so.")
        conversation = render("schedules-conversation", "--task", once["id"])
        self.assertEqual(text(conversation, "schedules-conversation", "count"), "no schedules", "Only the board's sidebar gets props.schedules.")

        # ui.newTask and ui.openLoginItems are the board's to answer.
        def press(plugin_id, button, *options):
            pressed = render(plugin_id, *options, "--event", f"{plugin_id}-{button}:onPress")
            return text(pressed, plugin_id, "result"), pressed["hostCalls"][-1]
        result, call = press("schedules-probe", "new-recurring")
        self.assertEqual((result, call["kind"], call["name"], call["ok"], call["arguments"]), ("new-recurring: null", "ui", "newTask", True, {"schedule": "recurring"}))
        result, call = press("schedules-probe", "new-once")
        self.assertEqual((result, call["ok"], call["arguments"]), ("new-once: null", True, {"schedule": "once"}))
        result, call = press("schedules-probe", "new-plain")
        self.assertEqual((result, call["arguments"]), ("new-plain: null", {"schedule": None}), "No schedule opens a plain new task.")
        result, call = press("schedules-probe", "new-weekly")
        self.assertEqual((result, call["error"]["code"]), ("new-weekly: invalid_argument", "invalid_argument"))
        self.assertIn('"once", "recurring" or null', call["error"]["message"])
        result, call = press("schedules-probe", "login-items")
        self.assertEqual((result, call["name"], call["ok"]), ("login-items: null", "openLoginItems", True))
        for button in ("new-recurring", "login-items"):
            result, call = press("schedules-conversation", button, "--task", once["id"])
            self.assertEqual((result, call["error"]["code"]), (f"{button}: unavailable", "unavailable"), "Only a plugin on the board opens a new task or Login Items.")

        # The Scheduled Tasks popover itself is a built-in plugin.
        builtin = {plugin["id"]: plugin for plugin in self.assert_success(self.call_cli("plugin", "list")[0])["plugins"]}["scheduled-tasks"]
        self.assertEqual((builtin["placement"], builtin["presentation"], builtin["builtIn"]), ("mainSidebar", "popover", True))
        self.assert_failure(self.call_cli("plugin", "render", "--plugin", "scheduled-tasks", expected_status=2)[0], "invalid_argument")
    # case-contract: test_standalone_chat_page_anchors_jump_and_recall | The standalone chat's pages can be read one at a time: `conversation history --page <page-id> --limit N` returns the window that starts at that page's first message, with earlierMessageCount and laterMessageCount telling how much of the chat lies before and after it, and `--after <message-id>` continues the window forward, so jumping to an old page reads only that page's window rather than every page around it. The windows match the same slices of the full history; an unknown page or message is not_found, combining --before, --after and --page is invalid_argument, and --page on a board task is invalid_argument. In the chat, a compact column of page labels left of the transcript, centered on its height, lists the pages by title (long titles truncated), newest at the bottom, well apart, at most 10 in view at a time with no scroll bar, reading only the 10 newest labels at first and older ones, 10 at a time, only as the column is scrolled up, and shown as soon as the chat opens without waiting for the provider's model list, with the store's pages indexed by chat and age so reading the newest few never sorts the whole chat; clicking a label shows that page from its first message with only its window loaded (the transcript reports Showing earlier), scrolling down loads the following messages, the label of the page at the top of the transcript is marked current, and Latest returns to the newest messages, as does the Jump to bottom arrow centered below the labels, from an earlier page or after scrolling up the newest messages, at once and without the labels moving off the transcript's middle. Unlocked, which is the default, the labels are folded into a long thin handle at the transcript's leading edge halfway down it, and the messages keep their width: a quick pass over the handle leaves the labels folded, and resting the pointer on it slides the labels out and pushes the messages right without narrowing them, widening the chat sidebar by the labels' room, which pushes the board's columns right, instead of reflowing the messages' text, the handle's target reaches the chat's leading edge, so with the chat against the main board sidebar's border, a pointer pushed against that border beside the handle slides them out too, they stay out as the pointer moves from the handle onto them, and moving the pointer off them folds them back in, once, even when the pointer rests beside them where the folding labels pass. The handle stays beside the open labels, thicker, under a small open lock icon that is absent while they are folded, and clicking it locks them open after the pointer leaves, closing the lock while the handle keeps its color, which persists across a relaunch; clicking it again unlocks them, opening the lock, so they fold back into the handle when the pointer leaves; agent replies end at the same right edge as the user's messages. Every page offers Recall, including the newest page, and earlier pages remain recallable during a reply. A page separator's Recall button, with a hint that it references that conversation, returns to the bottom of the chat and shows Recalling <title> in the composer; the next message carries that page into the turn through the provider-neutral context-page seeding (the CLI's --context-page), and the indication can be removed and clears after sending. Page windows, labels and recall are Playhouse-owned and shared by Claude and Codex, so one representative provider (Claude) covers the case.
    def test_standalone_chat_page_anchors_jump_and_recall(self):
        self.assert_success(self.call_cli("settings", "set-default-provider", "claude")[0])
        self.assert_success(self.call_cli("settings", "clear-parent")[0])
        executable = self.data_directory / "claude-fixture-chat-page-anchors"
        copy_file(Path(__file__).resolve().parent / "fixtures" / "claude-code-fixture.py", executable)
        executable.chmod(0o755)
        (self.data_directory / ".playhouse-claude-fixture-owner").write_text(
            "Playhouse test owns this Claude Code protocol fixture (v1).\n", encoding="utf-8"
        )
        environment = {"PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": str(executable)}
        chat_id = self.assert_success(self.call_cli("chat", "open", extra_environment=environment)[0])["id"]

        def cli(*arguments, **options):
            return self.call_cli(*arguments, extra_environment=environment, **options)[0]

        # Forty-two short pages, then three long ones: more pages than the labels read at
        # once, and more messages than the transcript loads at once.
        long_title = "Deep ocean currents and the thermohaline circulation"
        topics = [(f"Topic {number:02d}", 1) for number in range(1, 43)] + [(long_title, 19), ("Glaciers", 19), ("Harbor", 19)]
        for title, replies in topics:
            self.assert_success(cli("conversation", "send", chat_id, "--message", f"anchor-page:{title.replace(' ', '-')}:{replies}"))
        pages = [page for page in self.assert_success(cli("chat", "page", "list", "--limit", "100"))["pages"] if page["messageCount"] > 0]
        self.assertEqual([page["title"] for page in pages], [title for title, _ in reversed(topics)],
                         "Each turn opens its own titled page, listed newest first.")
        self.assertEqual([page["messageCount"] for page in pages], [replies + 1 for _, replies in reversed(topics)])
        # The labels read ten pages at a time, and one past them tells that older ones remain.
        newest = [page["title"] for page in self.assert_success(cli("chat", "page", "list", "--limit", "11"))["pages"]]
        self.assertEqual(newest, [title for title, _ in reversed(topics)][:11], "The labels read the newest pages first.")
        self.assertNotIn("Topic 03", newest, "Older pages are read only when asked for.")
        # The store keeps the pages indexed by chat and age, so reading the newest few never
        # sorts the whole chat, with or without the labels' title search.
        with sqlite3.connect(self.data_directory / "StandaloneChat-v1.sqlite") as store:
            indexes = {row[0] for row in store.execute("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'chat_pages'")}
            self.assertIn("chat_pages_chat_created_idx", indexes)
            for title_filter, bindings in (("", ("default", 11)), (" AND title LIKE ? ESCAPE '\\'", ("default", "%Topic%", 11))):
                plan = " ".join(row[-1] for row in store.execute(
                    "EXPLAIN QUERY PLAN SELECT id FROM chat_pages WHERE chat_id = ?" + title_filter + " ORDER BY created_at DESC LIMIT ?;",
                    bindings,
                ))
                self.assertIn("chat_pages_chat_created_idx", plan, plan)
                self.assertNotIn("TEMP B-TREE", plan, f"The newest pages are read in order from the index: {plan}")
        page_ids = {page["title"]: page["id"] for page in pages}

        full = self.assert_success(cli("conversation", "history", chat_id))["messages"]
        full_ids = [message["id"] for message in full]
        self.assertEqual(len(full), 144)

        # A page's window starts at its first message and holds only the asked-for messages.
        window = self.assert_success(cli("conversation", "history", chat_id, "--page", page_ids["Topic 03"], "--limit", "40"))
        self.assertEqual([message["id"] for message in window["messages"]], full_ids[4:44])
        self.assertTrue(window["messages"][0]["text"].endswith("anchor-page:Topic-03:1"))
        self.assertEqual(window["messages"][1]["text"], "Topic 03 reply 1.")
        self.assertEqual((window["earlierMessageCount"], window["laterMessageCount"]), (4, 100))
        # Reading on from the window's end continues it without the pages already read.
        following = self.assert_success(cli("conversation", "history", chat_id, "--after", full_ids[43], "--limit", "80"))
        self.assertEqual([message["id"] for message in following["messages"]], full_ids[44:124])
        self.assertEqual((following["earlierMessageCount"], following["laterMessageCount"]), (44, 20))
        # The newest page's window ends with the chat.
        last = self.assert_success(cli("conversation", "history", chat_id, "--page", page_ids["Harbor"], "--limit", "40"))
        self.assertEqual([message["id"] for message in last["messages"]], full_ids[124:])
        self.assertEqual((last["earlierMessageCount"], last["laterMessageCount"]), (124, 0))
        ending = self.assert_success(cli("conversation", "history", chat_id, "--after", full_ids[-1], "--limit", "80"))
        self.assertEqual((ending["messages"], ending["laterMessageCount"]), ([], 0))
        # Reading backward from the window still works as before.
        earlier = self.assert_success(cli("conversation", "history", chat_id, "--before", full_ids[4], "--limit", "80"))
        self.assertEqual([message["id"] for message in earlier["messages"]], full_ids[:4])

        self.assert_failure(cli("conversation", "history", chat_id, "--page", "no-such-page", expected_status=3), "not_found")
        self.assert_failure(cli("conversation", "history", chat_id, "--after", "no-such-message", expected_status=3), "not_found")
        for combination in (("--before", full_ids[10], "--page", page_ids["Topic 03"]),
                            ("--before", full_ids[10], "--after", full_ids[4]),
                            ("--after", full_ids[4], "--page", page_ids["Topic 03"])):
            self.assert_failure(cli("conversation", "history", chat_id, *combination, expected_status=2), "invalid_argument")
        board_task = self.create_task("Chat page history rejection")
        self.assert_failure(cli("conversation", "history", board_task["id"], "--page", page_ids["Topic 03"], expected_status=2), "invalid_argument")

        self.assert_success(cli("conversation", "send", chat_id, "--message", "Recall Harbor now", "--context-page", page_ids["Harbor"]))
        turns = json.loads(Path(str(executable) + ".history").read_text(encoding="utf-8"))["turns"]
        self.assertTrue(any((t.get("userText") or "").endswith("Recall Harbor now") and "Harbor reply 1." in t["userText"]
                            and not t["userText"].startswith("Classify the latest user message") for t in turns))

        # Recalling a page sends it along with the next message, and only that page.
        self.assert_success(cli("conversation", "send", chat_id, "--message", "What did we say before?", "--context-page", page_ids["Topic 03"]))
        turns = json.loads(Path(str(executable) + ".history").read_text(encoding="utf-8"))["turns"]
        # The page classifier's own turns quote the message too; the chat's turn is not one of them.
        recalled = [turn for turn in turns if (turn.get("userText") or "").endswith("What did we say before?")
                    and not turn["userText"].startswith("Classify the latest user message")][-1]
        self.assertIn("anchor-page:Topic-03:1", recalled["userText"], "The recalled page travels with the turn.")
        self.assertIn("Topic 03 reply 1.", recalled["userText"])
        self.assertNotIn("Topic 04 reply 1.", recalled["userText"], "Only the recalled page is carried.")

    # case-contract: test_standalone_chat_stays_loaded_behind_open_task | With the standalone chat sidebar open on a chat longer than one history window (the CLI's newest window holds 80 of its 100 messages, with 20 earlier), scrolled up so its earlier messages have loaded, opening a board task hides the chat behind the task's conversation instead of removing it: it is invisible, unclickable and out of accessibility, so only the task's transcript and composer are found (the board behind the task is out of accessibility too: its task card isn't found), and typing goes to the task's composer, never the hidden chat's. Going back to the board shows its cards again and the chat at once with the same rendered messages and scroll position, never Loading conversation history, because it was neither rebuilt nor read again. Opening the task doesn't rebuild the covered board as a whole, nor does a task added while it is covered (macOS records no board.built_while_covered), and the board's shortcuts are off as if it were gone: the Done archive's opens no archive, then or on going back; going back shows the added task's card, and fresh CLI task lists include it beside the covering task. Going back tears the task's conversation down once, after the board shows (its composer records disappeared once, and not before). A chat turn that completes while a task is open lands in the chat's history, not the task's (the chat's newest window ends with its reply and the task's history stays empty), and shows in the chat on going back. Fresh CLI task lists still include the board task and exclude the standalone chat. After visits to eight distinct tasks, Enter in the still-mounted chat shows the new prompt and reply without reopening, and history records both. Keeping the chat mounted is Playhouse-owned presentation shared by Claude and Codex, so one representative provider (Claude) covers the case.
    def test_standalone_chat_stays_loaded_behind_open_task(self):
        self.assert_success(self.call_cli("settings", "set-default-provider", "claude")[0])
        self.assert_success(self.call_cli("settings", "clear-parent")[0])
        executable = self.data_directory / "claude-fixture-chat-behind-task"
        copy_file(Path(__file__).resolve().parent / "fixtures" / "claude-code-fixture.py", executable)
        executable.chmod(0o755)
        (self.data_directory / ".playhouse-claude-fixture-owner").write_text(
            "Playhouse test owns this Claude Code protocol fixture (v1).\n", encoding="utf-8"
        )
        environment = {"PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": str(executable)}
        chat_id = self.assert_success(self.call_cli("chat", "open", extra_environment=environment)[0])["id"]

        def cli(*arguments, **options):
            return self.call_cli(*arguments, extra_environment=environment, **options)[0]

        # Four long pages: more messages than the chat's first history window holds.
        for title in ("Fjords", "Glaciers", "Harbor", "Icebergs"):
            self.assert_success(cli("conversation", "send", chat_id, "--message", f"anchor-page:{title}:24"))
        newest = self.assert_success(cli("conversation", "history", chat_id, "--limit", "80"))
        self.assertEqual(len(newest["messages"]), 80, "The chat opens on one window of its newest messages.")
        self.assertEqual(newest["earlierMessageCount"], 20, "Earlier messages load only as the reader scrolls up.")
        earlier = self.assert_success(cli("conversation", "history", chat_id, "--before", newest["messages"][0]["id"], "--limit", "80"))
        self.assertEqual(len(earlier["messages"]), 20)
        self.assertEqual(earlier["messages"][1]["text"], "Fjords reply 1.")

        # The UI case checks navigation and focus. Here the task and chat use separate histories.
        board_task = self.create_task("Covers the loaded chat")
        before_task_ids = {task["id"] for task in self.assert_success(cli("task", "list"))["tasks"]}
        self.assertIn(board_task["id"], before_task_ids)
        self.assert_success(cli("conversation", "send", chat_id, "--message", "anchor-page:Late-tide:1"))
        latest = self.assert_success(cli("conversation", "history", chat_id, "--limit", "80"))
        self.assertEqual(latest["messages"][-1]["text"], "Late tide reply 1.", "The reply lands in the chat's own history.")
        self.assertEqual(latest["earlierMessageCount"], 22)
        task_history = self.assert_success(cli("conversation", "history", board_task["id"]))
        self.assertEqual(task_history["messages"], [], "The chat's turn never reaches the board task.")
        # The task and the chat stay separate records: the chat is still the one chat, off the board.
        self.assertEqual(self.assert_success(cli("chat", "open"))["id"], chat_id)
        after_task_ids = {task["id"] for task in self.assert_success(cli("task", "list"))["tasks"]}
        self.assertEqual(after_task_ids, before_task_ids, "Navigating preserves board membership.")
        self.assertIn(board_task["id"], after_task_ids, "The covering task remains on the board.")
        self.assertNotIn(chat_id, after_task_ids)
        # A task added while another is open joins the board the window shows on going back.
        added = self.create_task("Added behind the task")
        listed = {task["id"] for task in self.assert_success(cli("task", "list"))["tasks"]}
        self.assertEqual(listed, after_task_ids | {added["id"]}, "The added task joins the board beside the covering task.")
        for i in range(7):
            visited = self.create_task(f"Visit {i}")
            self.assertEqual(self.assert_success(cli("conversation", "history", visited["id"]))["messages"], [])
        self.assert_success(cli("conversation", "send", chat_id, "--message", "anchor-page:Still-here:1"))
        tail = self.assert_success(cli("conversation", "history", chat_id, "--limit", "2"))
        self.assertEqual([row["text"] for row in tail["messages"]], ["anchor-page:Still-here:1", "Still here reply 1."])


    # case-contract: test_standalone_chat_page_labels_search | Above the standalone chat's page labels, a small search field narrows them to the pages whose titles contain its text, read from the whole chat rather than only the newest ten labels, matching case-insensitively and literally: `chat page list --title <text>` returns those pages newest first, its --limit counting matches, surrounding spaces ignored, message text not searched, % and _ matching only themselves, no match an empty list, blank text the same as no filter, and --title without a value invalid_argument. In the chat, the field sits just above the labels the handle slides out, inside their hovered area; typing filters the labels, including a page older than the labels first read, and clicking a match jumps to that page; while the field has the keyboard, unlocked labels stay out after the pointer leaves them. Text that matches nothing shows No matching pages, and the clear button, or Escape, restores every label. The search is Playhouse-owned and shared by Claude and Codex, so one representative provider (Claude) covers the case.
    def test_standalone_chat_page_labels_search(self):
        self.assert_success(self.call_cli("settings", "set-default-provider", "claude")[0])
        self.assert_success(self.call_cli("settings", "clear-parent")[0])
        executable = self.data_directory / "claude-fixture-chat-page-search"
        copy_file(Path(__file__).resolve().parent / "fixtures" / "claude-code-fixture.py", executable)
        executable.chmod(0o755)
        (self.data_directory / ".playhouse-claude-fixture-owner").write_text(
            "Playhouse test owns this Claude Code protocol fixture (v1).\n", encoding="utf-8"
        )
        environment = {"PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": str(executable)}
        chat_id = self.assert_success(self.call_cli("chat", "open", extra_environment=environment)[0])["id"]

        def cli(*arguments, **options):
            return self.call_cli(*arguments, extra_environment=environment, **options)[0]

        def titles(*flags):
            return [page["title"] for page in self.assert_success(cli("chat", "page", "list", *flags))["pages"] if page["messageCount"] > 0]

        # The oldest page lies beyond the newest ten the labels read at first.
        topics = ["Kyoto temples"] + [f"Topic {number:02d}" for number in range(1, 43)] + ["Kyoto ramen", "Harbor"]
        for title in topics:
            self.assert_success(cli("conversation", "send", chat_id, "--message", f"anchor-page:{title.replace(' ', '-')}:1"))
        self.assertNotIn("Kyoto temples", titles("--limit", "11"), "The oldest page is not among the newest ten.")

        # The title search reads matches from the whole chat, newest first, ignoring case.
        self.assertEqual(titles("--title", "kyoto"), ["Kyoto ramen", "Kyoto temples"])
        self.assertEqual(titles("--title", "KYOTO", "--limit", "1"), ["Kyoto ramen"], "The limit applies to the matches.")
        self.assertEqual(titles("--title", "  Topic 4  "), ["Topic 42", "Topic 41", "Topic 40"], "Surrounding spaces are ignored.")
        # It matches titles only, and its wildcard characters only themselves.
        self.assertEqual(titles("--title", "reply"), [], "Message text is not searched.")
        self.assertEqual(titles("--title", "%"), [])
        self.assertEqual(titles("--title", "_"), [])
        self.assertEqual(titles("--title", "nothing like this"), [])
        # Blank search text lists the newest pages as without it.
        self.assertEqual(titles("--title", "   ", "--limit", "5"), titles("--limit", "5"))
        self.assert_failure(cli("chat", "page", "list", "--title", expected_status=2), "invalid_argument")
