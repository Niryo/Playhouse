"""Usage limit cases: a turn the provider's usage limit stopped is continued automatically once the limit resets."""
from test_bridge_support import *
from test_bridge_support import __file__


class BridgeTestCases32:
    USAGE_LIMIT_CONTINUE = "Playhouse: the usage limit has reset. Continue the task from where you stopped."
    USAGE_LIMIT_DRAFT = "My own draft, typed while the task waited."

    @staticmethod
    def usage_limit_status(continue_at):
        """The Blocked status line for a continue at `continue_at`, in the local clock."""
        local = continue_at.astimezone()
        today = datetime.datetime.now().astimezone().date()
        if local.date() == today:
            when = f"at {local:%H:%M}"
        elif local.date() == today + datetime.timedelta(days=1):
            when = f"tomorrow at {local:%H:%M}"
        else:
            when = f"on {local:%a} {local.day} {local:%b} at {local:%H:%M}"
        return f"Usage limit reached. Continues automatically {when}."

    @staticmethod
    def parse_record_date(text):
        return datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))

    def assert_usage_limit_auto_continues(self, task_id, environment, send_limited, provider_prompts, expected_continue_at, tolerance_seconds=1):
        """Shared by the per-provider cases: the limit leaves the task Blocked with an internal
        continue a minute after the reset, which survives a daemon restart, fires only once its time
        has come, and never touches the composer draft."""
        failed = send_limited()
        self.assertFalse(failed.get("ok"), failed)
        blocked = self.task_for(task_id, environment)
        self.assertEqual(blocked["status"], "Blocked", blocked)
        continue_at = self.parse_record_date(blocked["limitContinueAt"])
        self.assertEqual(blocked["statusMessage"], self.usage_limit_status(continue_at), "The status line says when the task continues.")
        self.assertLessEqual(abs((continue_at - expected_continue_at).total_seconds()), tolerance_seconds,
                             f"The continue is a minute after the reset: {continue_at} vs {expected_continue_at}.")
        self.assertIsNone(blocked.get("schedule"), "The continue is not a schedule the user set.")
        self.assertNotIn(task_id, [task["id"] for task in self.assert_success(self.call_cli("schedule", "list", extra_environment=environment)[0])["tasks"]],
                         "The continue stays out of the scheduled task list.")

        # The user types their own draft while the task waits.
        self.assert_success(self.call_cli("task", "draft", task_id, "--text", self.USAGE_LIMIT_DRAFT, extra_environment=environment)[0])
        prompts_before = len(provider_prompts())

        early = self.assert_success(self.call_cli(
            "schedule", "tick", "--now", self.schedule_iso(continue_at - datetime.timedelta(minutes=10)), extra_environment=environment
        )[0])
        self.assertEqual((early["continued"], early["skipped"]), ([], []), "Nothing continues before the limit resets.")
        self.assertEqual(self.task_for(task_id, environment)["status"], "Blocked")

        # The continue is saved with the task, so a fresh daemon still sends it.
        self.kill_daemon(environment)
        restarted = self.task_for(task_id, environment)
        self.assertEqual(restarted["status"], "Blocked")
        self.assertEqual(self.parse_record_date(restarted["limitContinueAt"]), continue_at, "The continue survives a daemon restart.")

        due = self.assert_success(self.call_cli(
            "schedule", "tick", "--now", self.schedule_iso(continue_at + datetime.timedelta(minutes=2)), extra_environment=environment
        )[0])
        self.assertEqual((due["continued"], due["skipped"]), ([task_id], []), "The due continue fires.")
        self.assertEqual(due["fired"], [], "No user schedule fired.")
        continued = self.wait_for(
            lambda: (lambda task: task if task["status"] in ("Review", "Waiting Response") else None)(self.task_for(task_id, environment)),
            "The continued turn should finish.", timeout=60,
        )
        self.assertIsNone(continued.get("limitContinueAt"), "Firing clears the continue.")
        self.assertEqual(continued["savedPrompt"], self.USAGE_LIMIT_DRAFT, "The continue leaves the composer draft alone.")
        self.assertTrue(continued["hasUnsentDraft"], "The draft is still unsent.")
        self.assertTrue(any(self.USAGE_LIMIT_CONTINUE in prompt for prompt in provider_prompts()[prompts_before:]),
                        "The continue reaches the provider.")
        history = self.assert_success(self.call_cli("conversation", "history", task_id, extra_environment=environment)[0])
        # A turn that ends without an outcome gets Playhouse's outcome nudge after it.
        users = [message["text"] for message in history["messages"] if message["role"] == "user"
                 and not message["text"].startswith("Playhouse internal outcome nudge")]
        self.assertEqual(users[-1], self.USAGE_LIMIT_CONTINUE, "The transcript shows the continue as the latest message.")
        self.assertNotIn(self.USAGE_LIMIT_DRAFT, users, "The draft was never sent.")
        again = self.assert_success(self.call_cli(
            "schedule", "tick", "--now", self.schedule_iso(continue_at + datetime.timedelta(minutes=5)), extra_environment=environment
        )[0])
        self.assertEqual((again["continued"], again["skipped"]), ([], []), "A continue fires once.")
        return continued

    def claude_usage_limit_fixture(self, name):
        executable = self.install_provider_fixture("claude", name)
        # A private service, so the case can restart its daemon without touching the suite's.
        environment = self.restart_service_environment("claude", executable, PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME="1")
        return environment, executable

    @staticmethod
    def write_claude_usage_limit(executable, resets_at, result, rate_limit_info=None):
        limit = {"resetsAt": resets_at, "result": result}
        if rate_limit_info is not None:
            limit["rateLimitInfo"] = rate_limit_info
        Path(str(executable) + ".usage-limit").write_text(json.dumps(limit), encoding="utf-8")

    @staticmethod
    def claude_session_limit_info(session_resets_at, weekly_resets_at):
        """A rejection by the 5-hour session window while the weekly window, which resets later,
        still has capacity, with the per-window breakdown Claude Code sends."""
        return {
            "status": "rejected", "rateLimitType": "five_hour", "resetsAt": session_resets_at, "utilization": 1.0,
            "unifiedWindows": {
                "five_hour": {"utilization": 1.0, "resetsAt": session_resets_at, "status": "rejected", "surpassedThreshold": 1},
                "seven_day": {"utilization": 0.62, "resetsAt": weekly_resets_at, "status": "allowed_warning", "surpassedThreshold": 0.5},
            },
        }

    # case-contract: test_claude_usage_limit_auto_continues | A Claude turn that Claude Code rejects for the plan's usage limit (a rejected rate_limit_event naming the 5-hour session window as the limiting one, whose per-window breakdown also shows a weekly window with capacity that resets days later, then an error result) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the blocking session window's reset, not the weekly window's, shown as limitContinueAt in task get. It is not a user schedule: schedule list leaves it out and the task has no schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the same session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    def test_claude_usage_limit_auto_continues(self):
        environment, executable = self.claude_usage_limit_fixture("claude-fixture-usage-limit")
        task_id = self.create_task("Claude usage limit", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "draft", task_id, "--text", "")[0])
        resets_at = int(time.time()) + 2 * 3600
        weekly_resets_at = resets_at + 6 * 86400

        def send_limited():
            # No limit phrase in the result: only the rejected rate_limit_event marks it a usage limit.
            # The session window blocks; the weekly one, which resets days later, does not.
            self.write_claude_usage_limit(executable, resets_at, "Claude Code couldn't complete the request.",
                                          self.claude_session_limit_info(resets_at, weekly_resets_at))
            return self.call_cli("conversation", "send", task_id, "--message", "Refactor the parser.", expected_status=1, extra_environment=environment)[0]

        session_before = []

        def prompts():
            if not session_before:
                session_before.append(self.task_for(task_id, environment).get("claudeSessionID"))
            return self.fixture_user_prompts(executable)

        continued = self.assert_usage_limit_auto_continues(
            task_id, environment, send_limited, prompts,
            datetime.datetime.fromtimestamp(resets_at + 60, tz=datetime.timezone.utc),
        )
        self.assertEqual(continued["status"], "Waiting Response", "The continued turn settles on the outcome the agent reported.")
        self.assertEqual(continued["claudeSessionID"], session_before[0], "The continue resumes the same Claude session.")

    # case-contract: test_codex_usage_limit_auto_continues | A Codex turn that stops on the plan's usage limit (a non-retried error notification and a failed turn/completed carrying codexErrorInfo usageLimitExceeded, whose message says "try again at" a clock time) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after that time, read from the message. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message on the task's Codex thread, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. A continue whose turn can't start (Codex is gone when it fires) leaves the task Blocked saying the automatic continue couldn't start, with no continue pending and the draft untouched. A turn the limit stops while no daemon follows it is blocked, with a continue a minute after the reset, by the daemon that reattaches to it. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer, and after a continue that can't start the header says so.
    def test_codex_usage_limit_auto_continues(self):
        executable = self.install_provider_fixture("codex", "codex-fixture-usage-limit-success")
        environment = self.restart_service_environment("codex", executable)
        task_id = self.create_task("Codex usage limit", provider="codex")["id"]
        self.assert_success(self.call_cli("task", "draft", task_id, "--text", "")[0])
        # Codex names the reset as a local clock time, to the minute.
        reset = (datetime.datetime.now().astimezone() + datetime.timedelta(hours=2)).replace(second=0, microsecond=0)
        # No limit phrase in the message: only codexErrorInfo marks it a usage limit.
        message = f"Upgrade to Pro or try again at {reset.strftime('%-I:%M %p')}."

        def send_limited():
            Path(str(executable) + ".usage-limit").write_text(message, encoding="utf-8")
            return self.call_cli("conversation", "send", task_id, "--message", "Refactor the parser.", expected_status=1, extra_environment=environment)[0]

        self.assert_usage_limit_auto_continues(
            task_id, environment, send_limited, lambda: self.codex_turn_start_prompts(executable),
            reset + datetime.timedelta(minutes=1),
        )

        # A continue whose turn can't start (here Codex is gone) stops promising a continue.
        send_limited()
        pending = self.task_for(task_id, environment)
        self.assertEqual(pending["status"], "Blocked")
        continue_at = self.parse_record_date(pending["limitContinueAt"])
        missing = {**environment, "PLAYHOUSE_E2E_CODEX_EXECUTABLE": "none"}
        fired = self.assert_success(self.call_cli(
            "schedule", "tick", "--now", self.schedule_iso(continue_at + datetime.timedelta(minutes=2)), extra_environment=missing
        )[0])
        self.assertEqual(fired["continued"], [task_id])
        failed = self.wait_for(
            lambda: (lambda task: task if "couldn't start" in (task.get("statusMessage") or "") else None)(self.task_for(task_id, environment)),
            "A continue that can't start says so.", timeout=30,
        )
        self.assertEqual(failed["status"], "Blocked")
        self.assertTrue(failed["statusMessage"].startswith("Usage limit reached. The automatic continue couldn't start: "), failed["statusMessage"])
        self.assertIsNone(failed.get("limitContinueAt"), "No continue is pending after it failed.")
        self.assertEqual(failed["savedPrompt"], self.USAGE_LIMIT_DRAFT, "A failed continue leaves the draft alone too.")

        # A turn the usage limit stops while no daemon follows it is blocked with a continue by
        # the daemon that reattaches to it.
        reattach = self.install_provider_fixture("codex", "codex-fixture-usage-limit-reattach")
        restart = self.restart_service_environment("codex", reattach, PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS="3")
        reattach_task = self.create_task("Codex usage limit after restart", provider="codex")["id"]
        ready = Path(str(reattach) + ".reattach-ready")
        sent = {}
        sender = threading.Thread(target=lambda: sent.setdefault("send", self.call_cli(
            "conversation", "send", reattach_task, "--message", "Keep working across a restart.",
            expected_status=69, timeout=60, extra_environment=restart)), daemon=True)
        sender.start()
        self.wait_for(ready.is_file, "The turn should be running before the daemon dies.")
        self.kill_daemon(restart)
        sender.join(timeout=20)
        usage_limit = Path(str(reattach) + ".reattach-usage-limit")
        staged = usage_limit.with_suffix(".reattach-usage-limit.tmp")
        # The fixture polls for the file and reads it as soon as it appears.
        staged.write_text(message, encoding="utf-8")
        staged.replace(usage_limit)
        self.wait_for(lambda: not usage_limit.exists(), "The fixture fails the turn on the limit.")
        reattached = self.wait_for(
            lambda: (lambda task: task if task["status"] == "Blocked" else None)(self.task_for(reattach_task, restart)),
            "The reattaching daemon blocks the turn the limit stopped.", timeout=40,
        )
        self.assertEqual(self.parse_record_date(reattached["limitContinueAt"]), reset + datetime.timedelta(minutes=1),
                         "The reattached turn gets a continue a minute after the reset.")
        self.assertEqual(reattached["statusMessage"], self.usage_limit_status(reset + datetime.timedelta(minutes=1)))

    # case-contract: test_opencode_usage_limit_auto_continues | An OpenCode turn whose model request fails with a 429 rate limit (session.execution.failed with a Retry-After header of two hours) leaves the task Blocked with "Usage limit reached. Continues automatically …" and an internal continue a minute after the header's reset. It is not a user schedule. A tick before that time sends nothing; the continue survives a daemon restart, and a tick after it sends Playhouse's automatic continue message to the task's OpenCode session, which the transcript shows as the latest message, while the draft the user typed meanwhile stays unsent in the composer. Firing clears the continue, and a later tick sends nothing more. In the window the Blocked task's header shows when it continues, the typed draft stays in the composer, and after the tick the conversation shows the automatic message from Playhouse with the draft still in the composer.
    def test_opencode_usage_limit_auto_continues(self):
        executable = self.install_provider_fixture("opencode", "opencode-fixture-usage-limit")
        environment = self.restart_service_environment("opencode", executable)
        task_id = self.create_task("OpenCode usage limit", provider="opencode")["id"]
        self.assert_success(self.call_cli("task", "draft", task_id, "--text", "")[0])
        sent_at = []

        def send_limited():
            sent_at.append(datetime.datetime.now(datetime.timezone.utc))
            return self.call_cli("conversation", "send", task_id, "--message", "[[usage-limit]] Refactor the parser.", expected_status=1, extra_environment=environment)[0]

        def prompts():
            return [record["prompt"] for record in self.jsonl(f"{executable}.history")]

        self.assert_usage_limit_auto_continues(
            task_id, environment, send_limited, prompts,
            # Retry-After counts from the failed request, a few seconds after the send began.
            datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=2, minutes=1),
            tolerance_seconds=60,
        )

    # case-contract: test_usage_limit_continue_skips_unblocked_task | A usage limit whose reset Playhouse can't learn (a Claude limit message with no reset, no rate_limit_event and no usage snapshot) leaves the task Blocked with the provider's own message and no continue. With a known reset, a turn the user sends meanwhile, here after switching the model, clears the pending continue, and a tick after the reset sends nothing. When the user instead moves the Blocked task (to Review), the continue still comes due but the task is no longer Blocked by that limit, so the tick reports it skipped, clears it, and sends no turn. In the window the Blocked task first shows the provider's message; after the limit with a reset it shows when it continues, and once the user has continued on another model the status line no longer mentions the automatic continue and the tick adds no automatic message.
    def test_usage_limit_continue_skips_unblocked_task(self):
        environment, executable = self.claude_usage_limit_fixture("claude-fixture-usage-limit-skip")
        task_id = self.create_task("Usage limit skip", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "draft", task_id, "--text", "")[0])

        # No reset anywhere: Blocked as before, with no continue.
        self.write_claude_usage_limit(executable, None, "You've hit your limit")
        failed = self.call_cli("conversation", "send", task_id, "--message", "Start the work.", expected_status=1, extra_environment=environment)[0]
        self.assertFalse(failed.get("ok"))
        unknown = self.task_for(task_id, environment)
        self.assertEqual((unknown["status"], unknown["statusMessage"]), ("Blocked", "You've hit your limit"))
        self.assertIsNone(unknown.get("limitContinueAt"), "Without a reset time Playhouse doesn't continue on its own.")

        # A known reset, then the user continues on another model before it.
        resets_at = int(time.time()) + 3600
        self.write_claude_usage_limit(executable, resets_at, "You've hit your limit · resets 3pm")
        self.call_cli("conversation", "send", task_id, "--message", "Try again.", expected_status=1, extra_environment=environment)
        pending = self.task_for(task_id, environment)
        self.assertEqual(pending["status"], "Blocked")
        continue_at = self.parse_record_date(pending["limitContinueAt"])
        self.assertEqual(continue_at, datetime.datetime.fromtimestamp(resets_at + 60, tz=datetime.timezone.utc))
        self.assertEqual(pending["statusMessage"], self.usage_limit_status(continue_at))
        self.assert_success(self.call_cli("conversation", "model", task_id, "set", "sonnet", extra_environment=environment)[0])
        self.assert_success(self.call_cli("conversation", "send", task_id, "--message", "Continue on Sonnet.", extra_environment=environment)[0])
        resumed = self.task_for(task_id, environment)
        self.assertNotEqual(resumed["status"], "Blocked")
        self.assertNotIn("Continues automatically", resumed.get("statusMessage") or "")
        self.assertIsNone(resumed.get("limitContinueAt"), "The user's own turn clears the pending continue.")
        prompts = len(self.fixture_user_prompts(executable))
        late = self.assert_success(self.call_cli(
            "schedule", "tick", "--now", self.schedule_iso(continue_at + datetime.timedelta(minutes=2)), extra_environment=environment
        )[0])
        self.assertEqual((late["continued"], late["skipped"]), ([], []), "Nothing is left to continue.")
        self.assertEqual(len(self.fixture_user_prompts(executable)), prompts, "No second turn is sent.")

        # A continue still recorded when the task left that Blocked status is skipped.
        resets_at = int(time.time()) + 3600
        self.write_claude_usage_limit(executable, resets_at, "You've hit your limit · resets 3pm")
        self.call_cli("conversation", "send", task_id, "--message", "One more step.", expected_status=1, extra_environment=environment)
        second = self.task_for(task_id, environment)
        self.assertEqual(second["status"], "Blocked")
        second_continue_at = self.parse_record_date(second["limitContinueAt"])
        self.assert_success(self.call_cli("task", "move", task_id, "Review", extra_environment=environment)[0])
        moved = self.task_for(task_id, environment)
        self.assertEqual(moved["status"], "Review")
        self.assertIsNotNone(moved.get("limitContinueAt"), "Moving the task leaves the continue for the tick to judge.")
        prompts = len(self.fixture_user_prompts(executable))
        skipped = self.assert_success(self.call_cli(
            "schedule", "tick", "--now", self.schedule_iso(second_continue_at + datetime.timedelta(minutes=2)), extra_environment=environment
        )[0])
        self.assertEqual((skipped["continued"], skipped["skipped"]), ([], [task_id]), "A task no longer Blocked by the limit is skipped.")
        after = self.task_for(task_id, environment)
        self.assertEqual(after["status"], "Review")
        self.assertIsNone(after.get("limitContinueAt"), "A skipped continue is cleared.")
        self.assertEqual(len(self.fixture_user_prompts(executable)), prompts, "A skipped continue sends no turn.")
