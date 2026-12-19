"""Monitor behavior through the bundled CLI and daemon."""
from test_bridge_support import *


class BridgeTestCases39:
    def monitor(self, operation, *args, environment=None):
        return self.assert_success(self.call_cli("monitor", operation, *args, extra_environment=environment)[0])

    def monitor_config(self, **options):
        config = {
            "name": "Issue monitor",
            "workingDirectory": str(self.changes),
            "intervalSeconds": 60,
            "stopCondition": {"kind": "script", "text": "exit 1"},
            "action": {"kind": "script", "text": '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran"'},
        }
        config.update(options)
        path = self.data_directory / "monitor.json"
        path.write_text(json.dumps(config), encoding="utf-8")
        return path

    def monitor_tick(self, offset, environment=None):
        now = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset)
        self.assert_success(self.call_cli("schedule", "tick", "--now", now.strftime("%Y-%m-%dT%H:%M:%SZ"),
                                         extra_environment=environment)[0])

    def wait_for_monitor_settlement(self, monitor_id, environment=None):
        def settled():
            record = self.monitor("get", monitor_id, environment=environment)
            return record if record.get("lastRun") and not record["running"] else None
        return self.wait_for(settled, "Monitor poll did not settle.")

    # case-contract: test_monitor_configuration_and_history | Monitors can be created, validated, edited, disabled, enabled and removed. Hovering over the Monitors sidebar entry shows Set up recurring checks and jobs. The sidebar and monitor row count unread notifications without marking them as read, long messages open in full, opening history reads only the loaded messages, and removing the monitor deletes access to its history. While nothing changes, the window asks the bridge for the monitor list no more: for several seconds after the unread counts show, no monitor.list request of the window's reaches the bridge.
    def test_monitor_configuration_and_history(self):
        invalid = self.call_cli("monitor", "create", "--config", self.monitor_config(intervalSeconds=59), expected_status=2)[0]
        self.assertEqual(invalid["error"]["code"], "invalid_argument")
        self.assertEqual(self.monitor("list"), [])
        config = self.monitor_config().read_text(encoding="utf-8")
        monitor = self.assert_success(self.call_cli(
            "monitor", "create", "--config", "-", input_text=config
        )[0])
        monitor_id = monitor["id"]
        self.assertTrue(monitor["enabled"])
        self.assertEqual(monitor["configuration"]["timeoutSeconds"], 600)
        saved_config = self.monitor("get", monitor_id)["configuration"]
        submitted_config = json.loads(config)
        for field in ("intervalSeconds", "stopCondition", "action"):
            self.assertEqual(saved_config[field], submitted_config[field])
        changed = self.monitor("edit", monitor_id, "--config", self.monitor_config(name="Renamed monitor"))
        self.assertEqual(changed["configuration"]["name"], "Renamed monitor")

        message = "First notification " + "with details " * 30 + "end of message"
        self.monitor("notify", monitor_id, "--message", message)
        oldest = self.monitor("history", monitor_id)[0]
        self.assertEqual(oldest["message"], message)
        self.assertEqual(self.monitor("get", monitor_id)["unreadCount"], 1)
        self.monitor("notify", monitor_id, "--message", "Second notification")
        self.assertEqual(self.monitor("get", monitor_id)["unreadCount"], 2)
        other_id = self.monitor("create", "--config", self.monitor_config(name="Other monitor"))["id"]
        self.monitor("notify", other_id, "--message", "Other monitor notification")
        self.monitor("mark-read", monitor_id, "--through", oldest["id"])
        readback = self.monitor("get", monitor_id)
        self.assertEqual(readback["unreadCount"], 1)
        self.assertEqual(readback["latestUnread"]["message"], "Second notification")
        self.assertEqual([item["message"] for item in self.monitor("history", monitor_id)],
                         ["Second notification", message])
        self.assertEqual(self.monitor("get", other_id)["unreadCount"], 1)
        self.monitor("remove", other_id)

        self.assertFalse(self.monitor("disable", monitor_id)["enabled"])
        self.assertTrue(self.monitor("enable", monitor_id)["enabled"])
        self.monitor("remove", monitor_id)
        self.assertEqual(self.monitor("list"), [])
        removed = self.call_cli("monitor", "history", monitor_id, expected_status=3)[0]
        self.assertEqual(removed["error"]["code"], "not_found")
        with sqlite3.connect(f"file:{self.data_directory / 'Playhouse-v3.sqlite'}?mode=ro", uri=True) as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM monitor_notifications").fetchone()[0], 0)

    # case-contract: test_monitor_poll_lifecycle | The scheduler waits one interval before the first poll. A continuing stop check runs the action and publishes progress. A missed polling interval reports an error and schedules a later retry without running the action. A failed stop check skips the action and reports the error. A successful stop check keeps existing history by default, deletes the monitor if configured, and TTL removes a disabled monitor.
    def test_monitor_poll_lifecycle(self):
        monitor = self.monitor("create", "--config", self.monitor_config())
        monitor_id = monitor["id"]
        self.monitor_tick(1)
        self.assertIsNone(self.monitor("get", monitor_id).get("lastRun"))
        self.monitor_tick(61)
        report = self.wait_for_monitor_settlement(monitor_id)
        self.assertIsNone(report.get("error"))
        self.assertEqual(self.monitor("history", monitor_id)[0]["message"], "Poll action ran")
        self.monitor_tick(62)
        self.assertEqual(len(self.monitor("history", monitor_id)), 1)

        self.monitor_tick(185)
        missed = self.monitor("get", monitor_id)
        self.assertEqual(missed["error"], "Missed polling interval")
        self.assertFalse(missed["running"])
        self.assertEqual(missed["lastRun"], report["lastRun"])
        self.assertGreater(missed["nextRun"], report["nextRun"])
        self.monitor_tick(186)
        self.assertEqual(self.monitor("get", monitor_id), missed)
        self.assertEqual(len(self.monitor("history", monitor_id)), 1)

        self.monitor("edit", monitor_id, "--config", self.monitor_config(stopCondition={"kind": "script", "text": "exit 2"}))
        self.monitor("run-now", monitor_id)
        self.assertIn("Stop check failed (exit 2)", self.wait_for_monitor_settlement(monitor_id)["error"])
        self.assertEqual(len(self.monitor("history", monitor_id)), 1)

        self.monitor("edit", monitor_id, "--config", self.monitor_config(stopCondition={"kind": "script", "text": "exit 0"}))
        self.monitor("run-now", monitor_id)
        completed = self.wait_for_monitor_settlement(monitor_id)
        self.assertTrue(completed["completed"])
        self.assertFalse(completed["enabled"])
        self.assertNotIn("error", completed)
        self.assertEqual(len(self.monitor("history", monitor_id)), 1)

        disposable = self.monitor("create", "--config", self.monitor_config(
            name="Delete on completion", deleteWhenDone=True, stopCondition={"kind": "script", "text": "exit 0"}))
        self.monitor("notify", disposable["id"], "--message", "Delete this history, too")
        self.monitor("run-now", disposable["id"])
        self.wait_for(lambda: all(item["id"] != disposable["id"] for item in self.monitor("list")), "Finished monitor was retained.")

        expiring = self.monitor("create", "--config", self.monitor_config(name="Expiring monitor", ttlSeconds=30))
        self.monitor("disable", expiring["id"])
        self.monitor_tick(31)
        self.assertEqual([item["id"] for item in self.monitor("list")], [monitor_id])

    # case-contract: test_monitor_resumes_task_on_done_event | An event monitor ignores Done transitions of other tasks and interval ticks, then sends a follow-up to a Waiting Response task once its specified prerequisite moves to Done. Repeating the transition leaves one follow-up, and monitor delivery works with the pull request mode service disabled.
    def test_monitor_resumes_task_on_done_event(self):
        source, other, waiting = [self.create_task(name, provider="codex")["id"]
                                  for name in ("Prerequisite", "Other task", "Waiting task")]
        self.seed_task_status("Review", source, other)
        self.complete_fixture_turn(waiting, outcome="waiting-response", expected_status="Waiting Response")
        fixture = self.data_directory / "codex-fixture"
        environment = {"PLAYHOUSE_E2E_CODEX_EXECUTABLE": str(fixture)}
        self.assert_success(self.call_cli("plugin", "disable", "--id", "pull-request-mode")[0])
        message = "Resume after the prerequisite"
        action = {"kind": "script", "text": (
            f'"$PLAYHOUSE_CLI" conversation send {waiting} --message "{message}" '
            '--answer color=Blue --answer token=fixture-secret'
        )}
        trigger = {"name": "task.statusChanged", "fields": {"taskID": source, "to": "Done"}, "once": True}
        invalid = self.call_cli("monitor", "create", "--config", self.monitor_config(
            eventTrigger={**trigger, "name": "unknown"}), expected_status=2)[0]
        self.assertEqual(invalid["error"]["code"], "invalid_argument")
        monitor = self.monitor("create", "--config", self.monitor_config(action=action, eventTrigger=trigger))
        self.assertNotIn("nextRun", monitor)
        self.assert_success(self.call_cli("task", "move", other, "Done")[0])
        self.monitor_tick(61)
        self.assertNotIn("lastRun", self.monitor("get", monitor["id"]))
        self.assert_success(self.call_cli("task", "move", source, "Done", extra_environment=environment)[0])
        self.assertTrue(self.wait_for_monitor_settlement(monitor["id"])["completed"])
        self.seed_task_status("Review", source)
        self.assert_success(self.call_cli("task", "move", source, "Done", extra_environment=environment)[0])
        history = self.assert_success(self.call_cli("conversation", "history", waiting)[0])
        self.assertEqual([entry["text"] for entry in history["messages"] if entry["role"] == "user"].count(message), 1)

    # case-contract: test_monitor_subscribes_to_app_events | Named and wildcard monitors react to app launch, targeted plugin state changes and committed task creation, edits, status changes and deletion without interval polling. Payload filters ignore unrelated tasks, and actions receive the triggering event and its identifying fields.
    def test_monitor_subscribes_to_app_events(self):
        def subscribe(event, expected_event, fields=None, payload_value=None):
            trigger = {"name": event, "once": True}
            if fields is not None:
                trigger["fields"] = fields
            text = f"""grep -Fq '"{expected_event}"' "$PLAYHOUSE_MONITOR_EVENT_FILE" || exit 1"""
            if payload_value:
                text += f'\ngrep -Fiq "{payload_value}" "$PLAYHOUSE_MONITOR_EVENT_FILE"'
            monitor = self.monitor("create", "--config", self.monitor_config(
                eventTrigger=trigger, action={"kind": "script", "text": text}))
            self.assertNotIn("nextRun", monitor)
            return monitor["id"]

        launch = subscribe("app.launched", "app.launched")
        self.assert_success(self.call_cli("plugin", "event", "app.launched")[0])
        self.assertTrue(self.wait_for_monitor_settlement(launch)["completed"])
        created = subscribe("task.created", "task.created", {"title": "Watched task"})
        other = self.create_task("Other task", roots=[])["id"]
        self.monitor_tick(61)
        self.assertNotIn("lastRun", self.monitor("get", created))
        self.seed_task_status("Review", other)
        moved = subscribe("*", "task.statusChanged", {"taskID": other}, "Done")
        self.assert_success(self.call_cli("task", "move", other, "Done")[0])
        self.assertTrue(self.wait_for_monitor_settlement(moved)["completed"])
        task_id = self.create_task("Watched task", roots=[])["id"]
        self.assertTrue(self.wait_for_monitor_settlement(created)["completed"])
        updated = subscribe("*", "task.updated", {"title": "Renamed task"}, task_id)
        self.assert_success(self.call_cli("task", "rename", task_id, "--title", "Renamed task")[0])
        self.assertTrue(self.wait_for_monitor_settlement(updated)["completed"])
        deleted = subscribe("*", "task.deleted", {"taskID": task_id}, task_id)
        self.assert_success(self.call_cli("task", "delete", task_id)[0])
        self.assertTrue(self.wait_for_monitor_settlement(deleted)["completed"])
        changed = subscribe("plugin.stateChanged", "plugin.stateChanged",
                            {"pluginID": "pull-request-mode", "key": "monitor-fixture"}, "value from plugin")
        self.assert_success(self.call_cli("plugin", "state", "--id", "pull-request-mode", "--key", "monitor-fixture",
                                          "--value", json.dumps("value from plugin"))[0])
        self.assertTrue(self.wait_for_monitor_settlement(changed)["completed"])

    # case-contract: test_monitor_timeout_cancel_and_recover | A poll times out and reports an error, disabling a running monitor cancels it, and a daemon restart records an interrupted poll and waits until the next interval to retry.
    def test_monitor_timeout_cancel_and_recover(self):
        environment = self.restart_service_environment("codex", "none")
        competing_service = self.restart_service_environment("codex", "none")
        pid_file = self.data_directory / "monitor-pid"
        script = {"kind": "script", "text": (
            'printf "%s" "$$" > "$PLAYHOUSE_DATA_DIRECTORY/monitor-pid"; '
            '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Started"; sleep 30'
        )}
        monitor_id = self.monitor("create", "--config", self.monitor_config(action=script, timeoutSeconds=2),
                                  environment=environment)["id"]
        self.monitor("run-now", monitor_id, environment=environment)
        timed_out = self.wait_for_monitor_settlement(monitor_id, environment)
        self.assertIn("timed out", timed_out["error"])
        self.assertTrue(timed_out["enabled"])
        self.assertFalse(self.process_is_running(int(pid_file.read_text())))

        self.monitor("edit", monitor_id, "--config", self.monitor_config(action=script, timeoutSeconds=60), environment=environment)
        self.monitor("run-now", monitor_id, environment=environment)
        self.wait_for(lambda: len(self.monitor("history", monitor_id, environment=environment)) == 2, "Poll did not begin.")
        paused_pid = int(pid_file.read_text())
        self.monitor_tick(61, competing_service)
        self.assertTrue(self.monitor("get", monitor_id, environment=competing_service)["running"])
        self.assertTrue(self.process_is_running(paused_pid))
        overlap = self.call_cli("monitor", "run-now", monitor_id, extra_environment=competing_service, expected_status=1)[0]
        self.assertEqual(overlap["error"]["code"], "not_runnable")
        stopped = self.monitor("disable", monitor_id, environment=environment)
        self.assertFalse(stopped["running"])
        self.assertFalse(stopped["enabled"])
        self.assertFalse(self.process_is_running(paused_pid))

        self.monitor("enable", monitor_id, environment=environment)
        self.monitor("run-now", monitor_id, environment=environment)
        self.wait_for(lambda: len(self.monitor("history", monitor_id, environment=environment)) == 3, "Poll did not restart.")
        interrupted_pid = int(pid_file.read_text())
        self.kill_daemon(environment)
        recovered = self.monitor("get", monitor_id, environment=environment)
        self.assertFalse(recovered["running"])
        self.assertEqual(recovered["error"], "Poll interrupted")
        self.assertTrue(recovered["enabled"])
        self.wait_for(lambda: not self.process_is_running(interrupted_pid), "Recovery left the former poll process alive.")
        self.monitor_tick(1, environment)
        self.assertEqual(self.monitor("get", monitor_id, environment=environment)["lastRun"], recovered["lastRun"])
        self.monitor_tick(62, environment)
        self.wait_for(lambda: len(self.monitor("history", monitor_id, environment=environment)) == 4, "The interrupted poll did not retry.")
        self.monitor("remove", monitor_id, environment=environment)
        self.assertFalse(self.process_is_running(int(pid_file.read_text())))

    def assert_monitor_prompt_behavior(self, provider):
        fixture = self.install_provider_fixture(provider, f"{provider}-monitor")
        source = Path(__file__).resolve().parents[1] / "fixtures" / "monitor-provider-fixture.py"
        if provider != "opencode":
            fixture.write_bytes(source.read_bytes())
        environment = {f"PLAYHOUSE_E2E_{provider.upper()}_EXECUTABLE": str(fixture)}
        options = {"provider": provider, "action": {"kind": "prompt", "text": "Publish progress"},
                   "stopCondition": {"kind": "prompt", "text": "Keep monitoring"}}
        config = self.monitor_config(**options)
        monitor_id = self.monitor("create", "--config", config, environment=environment)["id"]
        self.monitor("run-now", monitor_id, environment=environment)
        self.assertIsNone(self.wait_for_monitor_settlement(monitor_id, environment).get("error"))
        self.assertEqual(self.monitor("history", monitor_id, environment=environment)[0]["message"], f"{provider} action ran")
        options["stopCondition"]["text"] = "Request input"
        self.monitor("edit", monitor_id, "--config", self.monitor_config(**options), environment=environment)
        self.monitor("run-now", monitor_id, environment=environment)
        self.assertIn("requested user input", self.wait_for_monitor_settlement(monitor_id, environment)["error"])
        self.assertEqual(len(self.monitor("history", monitor_id, environment=environment)), 1)
        options["stopCondition"]["text"] = "Finish monitoring"
        self.monitor("edit", monitor_id, "--config", self.monitor_config(**options), environment=environment)
        self.monitor("run-now", monitor_id, environment=environment)
        self.assertTrue(self.wait_for_monitor_settlement(monitor_id, environment)["completed"])

    # case-contract: test_monitor_claude_unattended_prompt | A fresh unattended Claude stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    def test_monitor_claude_unattended_prompt(self):
        self.assert_monitor_prompt_behavior("claude")

    # case-contract: test_monitor_codex_unattended_prompt | A fresh unattended Codex stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    def test_monitor_codex_unattended_prompt(self):
        self.assert_monitor_prompt_behavior("codex")

    # case-contract: test_monitor_opencode_unattended_prompt | A fresh unattended OpenCode stop prompt can continue to an action that publishes progress, fail when it requests user input, or finish the monitor without repeating the action.
    def test_monitor_opencode_unattended_prompt(self):
        self.assert_monitor_prompt_behavior("opencode")
