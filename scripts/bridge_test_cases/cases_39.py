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
        if config["stopCondition"] is None:
            del config["stopCondition"]
        path = self.data_directory / "monitor.json"
        path.write_text(json.dumps(config), encoding="utf-8")
        return path

    def monitor_tick(self, offset, environment=None):
        now = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset)
        self.assert_success(self.call_cli("schedule", "tick", "--now", now.strftime("%Y-%m-%dT%H:%M:%SZ"),
                                         extra_environment=environment)[0])

    def subscribe_events(self, subscription, service=None):
        """An events.subscribe connection with `subscription`'s arguments, as the Electron window opens one, to
        the suite's daemon or `service`'s."""
        connection = self.open_bridge_connection(service or arguments.service_name)
        payload = json.dumps({
            "version": 1, "id": str(uuid.uuid4()), "command": "events.subscribe", "arguments": subscription,
            "dataDirectory": str(self.data_directory), "defaultsSuite": self.defaults_suite,
            "worktreeDirectory": str(self.worktree_directory),
        }).encode("utf-8")
        connection.sendall(struct.pack(">I", len(payload)) + payload)
        return connection

    def event_types(self, connection, seconds, until):
        """The event types `connection` hears within `seconds`, stopping early once `until` arrives."""
        return [event.get("type") for event in self.bridge_events(connection, seconds, until)]

    def bridge_events(self, connection, seconds, until=None):
        """The events `connection` hears within `seconds`, stopping early once one of type `until` arrives."""
        connection.settimeout(0.2)
        # What a previous read left of a frame stays with its connection.
        buffers = self.__dict__.setdefault("_event_buffers", {})
        events, buffer, deadline = [], buffers.get(id(connection), b""), time.monotonic() + seconds
        while time.monotonic() < deadline and (until is None or until not in [event.get("type") for event in events]):
            try:
                chunk = connection.recv(65536)
            except socket.timeout:
                continue
            if not chunk:
                break
            buffer += chunk
            while len(buffer) >= 4 and len(buffer) >= 4 + struct.unpack(">I", buffer[:4])[0]:
                length = struct.unpack(">I", buffer[:4])[0]
                message = json.loads(buffer[4:4 + length])
                buffer = buffer[4 + length:]
                if message.get("kind") == "event":
                    events.append(message["value"])
        buffers[id(connection)] = buffer
        return events

    def wait_for_monitor_settlement(self, monitor_id, environment=None):
        def settled():
            record = self.monitor("get", monitor_id, environment=environment)
            return record if record.get("lastRun") and not record["running"] else None
        return self.wait_for(settled, "Monitor poll did not settle.")

    # case-contract: test_monitor_configuration_and_history | Monitors can be created, validated, edited, disabled, enabled and removed. Hovering over the Monitors sidebar entry shows Set up recurring checks and jobs. The sidebar and monitor row count unread notifications without marking them as read, long messages open in full, opening history reads only the loaded messages, and removing the monitor deletes access to its history. While nothing changes, the window asks the bridge for the monitor list no more: for several seconds after the unread counts show, no monitor.list request of the window's reaches the bridge. The trigger can switch between interval and multiple app events, shows only the selected trigger inputs, rejects an empty event selection, keeps the wildcard exclusive, reopens with its saved selections, and retains notification history.
    def test_monitor_configuration_and_history(self):
        invalid = self.call_cli("monitor", "create", "--config", self.monitor_config(intervalSeconds=0), expected_status=2)[0]
        self.assertEqual(invalid["error"]["code"], "invalid_argument")
        self.assertEqual(self.monitor("list"), [])
        # The login item that runs monitors while the app is closed: a test build registers none,
        # so no window shows the Login Items notice.
        agent = self.assert_success(self.call_cli("schedule", "agent")[0])
        self.assertEqual(agent, {"status": "unavailable", "needsLoginItemsApproval": False, "hasScheduledWork": False})
        self.call_cli("schedule", "agent", "extra", expected_status=2)
        config = self.monitor_config().read_text(encoding="utf-8")
        monitor = self.assert_success(self.call_cli(
            "monitor", "create", "--config", "-", input_text=config
        )[0])
        monitor_id = monitor["id"]
        self.assertTrue(monitor["enabled"])
        self.assertEqual(monitor["configuration"]["timeoutSeconds"], 600)
        self.assertTrue(self.assert_success(self.call_cli("schedule", "agent")[0])["hasScheduledWork"])
        saved_config = self.monitor("get", monitor_id)["configuration"]
        submitted_config = json.loads(config)
        for field in ("intervalSeconds", "stopCondition", "action"):
            self.assertEqual(saved_config[field], submitted_config[field])
        changed = self.monitor("edit", monitor_id, "--config", self.monitor_config(name="Renamed monitor"))
        self.assertEqual(changed["configuration"]["name"], "Renamed monitor")

        message = "First notification " + "with details " * 30 + "end of message"
        # The Electron window subscribes with monitorChanges (and without domain events) and
        # rereads its monitor list only when a monitor changes: a notification reaches it as
        # monitors_changed; a plain subscriber hears no such frame, only domain events, which
        # the monitor-only subscriber in turn never hears.
        watching = self.subscribe_events({"monitorChanges": True, "domainEvents": False})
        plain = self.subscribe_events({})
        try:
            time.sleep(0.3)
            self.monitor("notify", monitor_id, "--message", message)
            self.assertIn("monitors_changed", self.event_types(watching, 5, "monitors_changed"),
                          "A monitorChanges subscriber should hear the notification's monitor change.")
            self.create_task("Domain event for subscribers")
            self.assertIn("domain_event", self.event_types(plain, 5, "domain_event"),
                          "A plain event subscriber should hear the task's domain event.")
            self.assertNotIn("monitors_changed", self.event_types(plain, 0.5, "monitors_changed"),
                             "A plain event subscriber should hear no monitor change frames.")
            self.assertNotIn("domain_event", self.event_types(watching, 1, "domain_event"),
                             "A subscriber that opts out of domain events should hear none.")
        finally:
            watching.close()
            plain.close()
        oldest = self.monitor("history", monitor_id)[0]
        self.assertEqual(oldest["message"], message)
        self.assertEqual(self.monitor("get", monitor_id)["unreadCount"], 1)
        self.monitor("notify", monitor_id, "--message", "Second notification")
        self.assertEqual(self.monitor("get", monitor_id)["unreadCount"], 2)
        legacy = {"name": "task.created", "fields": {"title": "Filtered"}, "once": True}
        filtered = self.monitor("edit", monitor_id, "--config", self.monitor_config(eventTrigger=legacy))
        self.assertEqual(filtered["configuration"]["eventTrigger"], legacy)
        self.assertNotIn("nextRun", filtered)
        multi = {"names": ["task.created", "task.updated"], "once": False}
        for names in ([], ["task.unknown"], ["task.created", "task.created"], ["*", "task.created"]):
            invalid = self.call_cli("monitor", "edit", monitor_id, "--config",
                                    self.monitor_config(eventTrigger={"names": names}), expected_status=2)[0]
            self.assertEqual(invalid["error"]["code"], "invalid_argument")
        self.assertEqual(self.monitor("get", monitor_id)["configuration"]["eventTrigger"], legacy)
        cleared = self.monitor("edit", monitor_id, "--config", self.monitor_config(
            eventTrigger={"names": ["task.created"], "once": True}))
        self.assertEqual(cleared["configuration"]["eventTrigger"], {"names": ["task.created"], "once": True})
        self.monitor("edit", monitor_id, "--config", self.monitor_config(eventTrigger={"names": ["*"]}))
        self.monitor("edit", monitor_id, "--config", self.monitor_config(eventTrigger=multi))
        saved = self.monitor("get", monitor_id)
        self.assertEqual(saved["configuration"]["eventTrigger"], multi)
        self.assertNotIn("nextRun", saved)
        polling = self.monitor("edit", monitor_id, "--config", self.monitor_config(intervalSeconds=120))
        self.assertNotIn("eventTrigger", polling["configuration"])
        self.assertIn("nextRun", polling)
        self.assertEqual(polling["unreadCount"], 2)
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

    # case-contract: test_monitor_poll_lifecycle | The scheduler waits one interval before the first poll. A continuing stop check runs the action and publishes progress. A missed polling interval reports an error and schedules a later retry without running the action. A failed stop check skips the action and reports the error. An action can complete the monitor and preserve its history, disable a one-second monitor on its first scheduled run, or delete a monitor. TTL removes a disabled monitor.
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

        self.monitor("edit", monitor_id, "--config", self.monitor_config(
            stopCondition=None, action={"kind": "script", "text": '"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" stop'}))
        self.monitor("run-now", monitor_id)
        completed = self.wait_for_monitor_settlement(monitor_id)
        self.assertTrue(completed["completed"])
        self.assertFalse(completed["enabled"])
        self.assertNotIn("error", completed)
        self.assertEqual(len(self.monitor("history", monitor_id)), 1)

        fast = self.monitor("create", "--config", self.monitor_config(
            name="One-second check", stopCondition=None, action={"kind": "script", "text": "sleep 2"}))
        self.monitor("run-now", fast["id"])
        self.assertTrue(self.monitor("get", fast["id"])["running"])
        self.monitor("edit", fast["id"], "--config", self.monitor_config(
            name="One-second check", intervalSeconds=1, stopCondition=None,
            action={"kind": "script", "text": '"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" disable'}))
        self.wait_for(lambda: not self.monitor("get", fast["id"])["enabled"], "Short monitor did not disable itself.")
        disabled = self.wait_for_monitor_settlement(fast["id"])
        self.assertFalse(disabled["completed"])
        self.assertNotIn("nextRun", disabled)
        for disposition in ("disable", "invalid"):
            rejected = self.call_cli("monitor", "control", fast["id"], disposition, expected_status=2)[0]
            self.assertEqual(rejected["error"]["code"], "invalid_argument")
        self.monitor("remove", fast["id"])

        disposable = self.monitor("create", "--config", self.monitor_config(
            name="Delete after action", stopCondition=None,
            action={"kind": "script", "text": '"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" delete'}))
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

    # case-contract: test_monitor_subscribes_to_app_events | Named and wildcard monitors react to app launch, targeted plugin state changes and committed task creation, edits, status changes and deletion without interval polling. Payload filters ignore unrelated tasks, and actions receive the triggering event and its identifying fields. Legacy payload filters survive edits and can be cleared. A multi-event monitor receives each selected event and its payload, ignores an unselected event, and completes after its next successful action when switched to Run once.
    def test_monitor_subscribes_to_app_events(self):
        def subscribe(event, expected_event, fields=None, payload_value=None, environment=None):
            trigger = {"name": event, "once": True}
            if fields is not None:
                trigger["fields"] = fields
            text = f"""grep -Fq '"{expected_event}"' "$PLAYHOUSE_MONITOR_EVENT_FILE" || exit 1"""
            if payload_value:
                text += f'\ngrep -Fiq "{payload_value}" "$PLAYHOUSE_MONITOR_EVENT_FILE"'
            monitor = self.monitor("create", "--config", self.monitor_config(
                eventTrigger=trigger, action={"kind": "script", "text": text}), environment=environment)
            self.assertNotIn("nextRun", monitor)
            return monitor["id"]

        legacy_service = self.restart_service_environment("codex", "none")
        launch = subscribe("app.launched", "app.launched", environment=legacy_service)
        created = subscribe("task.created", "task.created", {"title": "Watched task"}, environment=legacy_service)
        # Reopen the real store with the v11 single-event schema and saved legacy configurations.
        self.kill_daemon(legacy_service)
        with sqlite3.connect(self.data_directory / "Playhouse-v3.sqlite") as db:
            db.executescript("""
                BEGIN;
                ALTER TABLE monitors ADD COLUMN eventName TEXT;
                UPDATE monitors SET eventName = (
                    SELECT eventName FROM monitor_event_subscriptions WHERE monitorID = monitors.id
                );
                CREATE INDEX monitors_event ON monitors(eventName) WHERE enabled = 1 AND completed = 0;
                DROP TABLE monitor_event_subscriptions;
                PRAGMA user_version = 11;
                COMMIT;
            """)
        self.assert_success(self.call_cli("plugin", "event", "app.launched", extra_environment=legacy_service)[0])
        self.assertTrue(self.wait_for_monitor_settlement(launch, legacy_service)["completed"])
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

        action = {"kind": "script", "text": (
            '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" '
            '--message "$(cat "$PLAYHOUSE_MONITOR_EVENT_FILE")"'
        )}
        trigger = {"names": ["task.created", "task.updated"]}
        monitor_id = self.monitor("create", "--config", self.monitor_config(eventTrigger=trigger, action=action))["id"]
        unrelated = subscribe("app.launched", "app.launched")
        self.assert_success(self.call_cli("plugin", "event", "app.launched")[0])
        self.assertTrue(self.wait_for_monitor_settlement(unrelated)["completed"])
        self.assertNotIn("lastRun", self.monitor("get", monitor_id))
        task = self.create_task("Multi-event task", roots=[])["id"]
        self.wait_for_monitor_settlement(monitor_id)
        self.assert_success(self.call_cli("task", "rename", task, "--title", "Multi-event renamed")[0])
        self.wait_for(lambda: len(self.monitor("history", monitor_id)) == 2, "Second event did not run.")
        self.wait_for_monitor_settlement(monitor_id)
        payloads = [json.loads(item["message"]) for item in self.monitor("history", monitor_id)]
        self.assertEqual([item["name"] for item in payloads], ["task.updated", "task.created"])
        self.assertEqual([item["payload"]["title"] for item in payloads], ["Multi-event renamed", "Multi-event task"])
        self.assertTrue(all(item["payload"]["taskID"].lower() == task.lower() for item in payloads))
        trigger["once"] = True
        self.monitor("edit", monitor_id, "--config", self.monitor_config(eventTrigger=trigger, action=action))
        self.assert_success(self.call_cli("task", "rename", task, "--title", "Multi-event final")[0])
        self.wait_for(lambda: self.monitor("get", monitor_id)["completed"], "Run-once monitor did not complete.")
        after_completion = subscribe("task.created", "task.created", {"title": "Ignored after completion"})
        self.create_task("Ignored after completion", roots=[])
        self.assertTrue(self.wait_for_monitor_settlement(after_completion)["completed"])
        self.assertEqual(len(self.monitor("history", monitor_id)), 3)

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
        if provider == "codex":
            fixture.with_name("codex-monitor-action").write_bytes(source.read_bytes())
        elif provider != "opencode":
            fixture.write_bytes(source.read_bytes())
        environment = {f"PLAYHOUSE_E2E_{provider.upper()}_EXECUTABLE": str(fixture)}
        model, display_name = {
            "opencode": ("fixture/deep", "Fixture Deep"),
            "codex": ("gpt-6-sol", "GPT-6 Sol"),
            "claude": ("monitor-test-model", "Claude Monitor Model"),
        }[provider]
        catalog = self.monitor("models", "--provider", provider, environment=environment)
        self.assertEqual(next((option["name"] for option in catalog if option["id"] == model), None), display_name)
        options = {
            "provider": provider, "action": {"kind": "prompt", "text": "Publish progress with prompt settings"},
            "stopCondition": None, "model": model, "effort": "high",
        }
        if provider == "opencode":
            invalid_model = self.call_cli(
                "monitor", "create", "--config", self.monitor_config(**{**options, "model": "malformed"}),
                extra_environment=environment, expected_status=2,
            )[0]
            self.assertEqual(invalid_model["error"]["code"], "invalid_argument")
            self.assertIn("provider/model", invalid_model["error"]["message"])
            self.assertEqual(self.monitor("list", environment=environment), [])
        config = self.monitor_config(**options)
        monitor_id = self.monitor("create", "--config", config, environment=environment)["id"]
        invalid = self.call_cli(
            "monitor", "edit", monitor_id, "--config", self.monitor_config(**{**options, "effort": "unknown"}),
            extra_environment=environment, expected_status=2,
        )[0]
        self.assertEqual(invalid["error"]["code"], "invalid_argument")
        saved = self.monitor("get", monitor_id, environment=environment)["configuration"]
        self.assertEqual((saved["model"], saved["effort"]), (model, "high"))
        self.monitor("run-now", monitor_id, environment=environment)
        self.assertIsNone(self.wait_for_monitor_settlement(monitor_id, environment).get("error"))
        self.assertEqual(self.monitor("history", monitor_id, environment=environment)[0]["message"], f"{provider} action ran")
        options.pop("model")
        options.pop("effort")
        options["stopCondition"] = {"kind": "prompt", "text": "Request input"}
        edited = self.monitor("edit", monitor_id, "--config", self.monitor_config(**options), environment=environment)
        self.assertNotIn("model", edited["configuration"])
        self.assertNotIn("effort", edited["configuration"])
        self.monitor("run-now", monitor_id, environment=environment)
        self.assertIn("requested user input", self.wait_for_monitor_settlement(monitor_id, environment)["error"])
        self.assertEqual(len(self.monitor("history", monitor_id, environment=environment)), 1)
        options["stopCondition"]["text"] = "Finish monitoring"
        self.monitor("edit", monitor_id, "--config", self.monitor_config(**options), environment=environment)
        self.monitor("run-now", monitor_id, environment=environment)
        self.assertTrue(self.wait_for_monitor_settlement(monitor_id, environment)["completed"])

    # case-contract: test_monitor_claude_unattended_prompt | A fresh unattended Claude action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
    def test_monitor_claude_unattended_prompt(self):
        self.assert_monitor_prompt_behavior("claude")

    # case-contract: test_monitor_codex_unattended_prompt | A fresh unattended Codex action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
    def test_monitor_codex_unattended_prompt(self):
        self.assert_monitor_prompt_behavior("codex")

    # case-contract: test_monitor_opencode_unattended_prompt | An invalid OpenCode model ID prevents creation. A fresh unattended OpenCode action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
    def test_monitor_opencode_unattended_prompt(self):
        self.assert_monitor_prompt_behavior("opencode")
