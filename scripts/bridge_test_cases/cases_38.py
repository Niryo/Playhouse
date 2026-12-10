"""Turns a provider starts on its own in a task's conversation, such as a Codex Goal's work turns."""
from test_bridge_support import *
from test_bridge_support import __file__


class BridgeTestCases38:
    def goal_continuation_turns(self, executable):
        log = Path(str(executable) + ".goal-continuation-turns")
        return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines() if line.strip()] if log.is_file() else []

    def goal_history_texts(self, task_id):
        history = self.assert_success(self.call_cli("conversation", "history", task_id)[0])
        return [message.get("text") or "" for message in history.get("messages", [])]

    # Only Codex starts turns of its own: a Claude goal continues inside the turn Playhouse
    # sent, so this case covers the Codex path alone (see ConversationSelfStartedTurns.swift).
    # case-contract: test_codex_self_started_goal_turn_runs_as_the_tasks_turn | When a Codex turn reports waiting-response and ends and Codex at once starts the thread's next turn on its own (a Goal's work turn, which no send asked for), the earlier turn's outcome is superseded: the send returns with the task still In Progress and no status message, and no private outcome nudge is sent. While that turn runs the task stays In Progress across fresh CLI reads, a progress report is accepted and shows on the task (and on its board card, which shows the agent running), and the turn's commentary is in the conversation history. When it ends, the task follows the outcome reported during it (completed moves it to Review, which persists across fresh reads). A Codex-started turn that ends with no outcome as Codex starts the next one gets no recovery prompt, and the newer turn's outcome settles the task (blocked, with its reason); a Codex-started turn that ends with no outcome and no newer turn gets the one private recovery prompt a sent turn gets, whose waiting-response report leaves the task in Waiting Response. Stop during such a turn interrupts it and leaves the task in Waiting Response with no status message, the Stop control goes away, and a progress report afterwards is rejected because the task is no longer In Progress. A Done task stays Done while Codex runs a turn of its own on its thread, with no recovery prompt. All of it works from the CLI alone, with no window open.
    def test_codex_self_started_goal_turn_runs_as_the_tasks_turn(self):
        environment = self.install_codex_fixture("codex-fixture-unique-turns-goal-continuation")
        executable = environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"]
        task_id = self.create_task("Find the Contrail app source")["id"]

        self.assert_success(self.call_cli(
            "conversation", "send", task_id, "--message", "Find the Contrail app source.", extra_environment=environment
        )[0])
        self.assertEqual(len(self.goal_continuation_turns(executable)), 1, "Codex started one turn of its own after the sent turn.")
        task = self.assert_success(self.call_cli("task", "get", task_id)[0])
        self.assertEqual(task["status"], "In Progress",
                         "The sent turn's waiting-response outcome must not win over the turn Codex started after it.")
        self.assertIsNone(task.get("statusMessage"))
        reread = self.assert_success(self.call_cli("task", "get", task_id)[0])
        self.assertEqual(reread["status"], "In Progress", "The task stays In Progress across fresh reads while Codex works.")
        progress = self.assert_success(self.call_cli(
            "task", "progress", "publish", task_id, "--type", "testing", "--detail", "Goal turn checks the build",
            extra_environment=environment,
        )[0])
        self.assertEqual(progress["progressLabel"], "Testing")
        self.assertEqual(progress["progressDetail"], "Goal turn checks the build")
        task = self.assert_success(self.call_cli("task", "get", task_id)[0])
        self.assertEqual((task["status"], task["progressDetail"]), ("In Progress", "Goal turn checks the build"))
        self.assertIn("Continuing toward the goal on my own.", self.goal_history_texts(task_id))

        # The turn ends with the outcome it reported.
        Path(str(executable) + ".goal-continuation-finish").write_text("completed", encoding="utf-8")
        self.assert_success(self.call_cli("conversation", "goal", task_id, "get", extra_environment=environment)[0])
        self.wait_for_task_status(task_id, ["Review"])
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "Review",
                         "The status the Codex-started turn's outcome set persists across fresh reads.")
        self.assertIn("The goal's next step is done.", self.goal_history_texts(task_id))
        nudges = [prompt for prompt in self.codex_turn_start_prompts(executable) if "playhouse internal outcome nudge:" in prompt.lower()]
        self.assertEqual(nudges, [], "A superseded turn and a turn that reported its outcome get no recovery prompt.")

        # A Codex-started turn that ends with no outcome as Codex starts the next one is superseded
        # by it: no recovery prompt, and the newer turn's outcome settles the task.
        self.assert_success(self.call_cli(
            "conversation", "send", task_id, "--message", "Continue with the lexer.", extra_environment=environment
        )[0])
        self.assertEqual(len(self.goal_continuation_turns(executable)), 2)
        Path(str(executable) + ".goal-continuation-finish").write_text("\nstart-next", encoding="utf-8")
        self.assert_success(self.call_cli("conversation", "goal", task_id, "get", extra_environment=environment)[0])
        self.assertEqual(len(self.goal_continuation_turns(executable)), 3, "Codex chained its next turn right after the last one ended.")
        time.sleep(1)
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "In Progress",
                         "The chained turn keeps the task In Progress.")
        nudges = [prompt for prompt in self.codex_turn_start_prompts(executable) if "playhouse internal outcome nudge:" in prompt.lower()]
        self.assertEqual(nudges, [], "A Codex-started turn superseded by the next one gets no recovery prompt.")
        Path(str(executable) + ".goal-continuation-finish").write_text("blocked|Needs the staging credentials", encoding="utf-8")
        self.assert_success(self.call_cli("conversation", "goal", task_id, "get", extra_environment=environment)[0])
        blocked = self.wait_for_task_status(task_id, ["Blocked"])
        self.assertEqual(blocked.get("statusMessage"), "Needs the staging credentials", "The newer turn's outcome settles the task.")

        # A Codex-started turn that ends without an outcome gets the recovery prompt a sent turn gets.
        self.assert_success(self.call_cli(
            "conversation", "send", task_id, "--message", "Continue with the parser.", extra_environment=environment
        )[0])
        self.assertEqual(len(self.goal_continuation_turns(executable)), 4)
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "In Progress")
        Path(str(executable) + ".goal-continuation-finish").write_text("", encoding="utf-8")
        self.assert_success(self.call_cli("conversation", "goal", task_id, "get", extra_environment=environment)[0])
        self.wait_for_task_status(task_id, ["Waiting Response"])
        nudges = [prompt for prompt in self.codex_turn_start_prompts(executable) if "playhouse internal outcome nudge:" in prompt.lower()]
        self.assertEqual(len(nudges), 1, "The Codex-started turn that reported nothing gets exactly one recovery prompt.")

        # Stop interrupts the Codex-started turn and the task waits for the user.
        before_stop_turn = self.assert_success(self.call_cli("conversation", "runtime")[0])
        revision_before = before_stop_turn["unstreamedHistoryRevisions"][task_id]
        self.assert_success(self.call_cli(
            "conversation", "send", task_id, "--message", "Now check the tests.", extra_environment=environment
        )[0])
        continuations = self.goal_continuation_turns(executable)
        self.assertEqual(len(continuations), 5)
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "In Progress")
        commentary_id = f"{continuations[-1]['turnId']}-commentary"
        runtime = self.assert_success(self.call_cli("conversation", "runtime")[0])
        self.assertGreater(runtime["unstreamedHistoryRevisions"][task_id], revision_before)
        history = self.assert_success(self.call_cli("conversation", "history", task_id)[0])
        self.assertEqual(
            [message["text"] for message in history["messages"] if message["id"] == commentary_id],
            ["Continuing toward the goal on my own."],
            "The exact running turn's commentary is in history before Stop.",
        )
        stopped = self.assert_success(self.call_cli("conversation", "stop", task_id, extra_environment=environment)[0])
        self.assertTrue(stopped["interrupted"], f"Stop must interrupt the turn Codex started: {stopped}")
        stopped_task = self.wait_for_task_status(task_id, ["Waiting Response"])
        self.assertIsNone(stopped_task.get("statusMessage"), "A stopped turn leaves no failure message.")
        time.sleep(1)
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "Waiting Response",
                         "Nothing moves the stopped task back afterwards.")
        rejected = self.call_cli(
            "task", "progress", "publish", task_id, "--type", "testing", expected_status=1, extra_environment=environment
        )[0]
        self.assert_failure(rejected, "invalid_transition")

        # An archived task stays Done while Codex runs a turn of its own on its thread.
        self.assert_success(self.call_cli("task", "move", task_id, "Done", extra_environment=environment)[0])
        Path(str(executable) + ".goal-continuation-start").write_text("", encoding="utf-8")
        self.assert_success(self.call_cli("conversation", "goal", task_id, "get", extra_environment=environment)[0])
        self.assertEqual(len(self.goal_continuation_turns(executable)), 6)
        time.sleep(1)
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "Done",
                         "A Codex-started turn doesn't reopen a Done task.")
        Path(str(executable) + ".goal-continuation-finish").write_text("", encoding="utf-8")
        self.assert_success(self.call_cli("conversation", "goal", task_id, "get", extra_environment=environment)[0])
        time.sleep(1)
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["status"], "Done")
        nudges = [prompt for prompt in self.codex_turn_start_prompts(executable) if "playhouse internal outcome nudge:" in prompt.lower()]
        self.assertEqual(len(nudges), 1, "The Done task's Codex-started turn gets no recovery prompt.")
