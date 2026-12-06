"""Task sequencing: tasks that wait for other tasks and start by themselves once those are Done."""
from test_bridge_support import *
from test_bridge_support import __file__


class BridgeTestCases36:
    def dependencies(self, task_id):
        return self.assert_success(self.call_cli("task", "dependency", "list", task_id)[0])

    def dependency_ids(self, task_id):
        return self.assert_success(self.call_cli("task", "get", task_id)[0])["dependencyIDs"]

    # Auto-start sends through the shared ConversationManager.send, the same path a one-time
    # schedule uses, so one representative provider (Claude) covers it.
    # case-contract: test_task_dependencies_start_the_task_once_all_are_done | task dependency add makes a task wait for other tasks, in the order they were added, skipping one it already waits for; task get lists its dependencyIDs across fresh CLI reads (an empty list for a task with none), and task dependency list names each dependency with its status, the tasks that depend on a task, and whether the task is still waiting. In the window, the task header shows Depends on: beside the task's status with a link per dependency in its status's color, and a link opens that task. While any dependency isn't Done the task stays in Backlog and no turn starts; once the last one moves to Done (by task move, or by dragging its card to Done in the window) the task starts by itself with its saved description, records when its dependencies were met, keeps its dependencies listed and follows the ordinary lifecycle, and the header shows each link as Done. It starts once: a later start-ready starts nothing. A Backlog task given dependencies that are all Done already starts at once. Agents can reach the API: task dependency add, remove and list are in the task and chat agents' help (start-ready is internal and isn't), and the auto-started turn's injected instructions tell its agent that tasks can be sequenced with task dependency.
    def test_task_dependencies_start_the_task_once_all_are_done(self):
        environment = self.install_claude_fixture("claude-fixture-dependencies")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        first = self.create_task("First step", provider="claude")["id"]
        second = self.create_task("Second step", provider="claude")["id"]
        waiting = self.create_task("Waiting step", provider="claude")["id"]
        self.assertEqual(self.dependency_ids(waiting), [], "A task starts with no dependencies.")

        added = self.assert_success(self.call_cli(
            "task", "dependency", "add", waiting, "--on", first, "--on", second, extra_environment=environment
        )[0])
        self.assertEqual([task["id"] for task in added["dependencies"]], [first, second])
        self.assertEqual([task["status"] for task in added["dependencies"]], ["Backlog", "Backlog"])
        self.assertTrue(added["waiting"])
        self.assertEqual(added["startedTaskIDs"], [])
        self.assert_success(self.call_cli("task", "dependency", "add", waiting, "--on", first, extra_environment=environment)[0])
        self.assertEqual(self.dependency_ids(waiting), [first, second], "Adding a dependency the task has is skipped; the order stays.")
        listed = {task["id"]: task for task in self.assert_success(self.call_cli("task", "list")[0])["tasks"]}
        self.assertEqual(listed[waiting]["dependencyIDs"], [first, second], "task list carries the dependencies too.")
        self.assertEqual(listed[first]["dependencyIDs"], [])
        self.assertEqual([task["id"] for task in self.dependencies(first)["dependents"]], [waiting], "A task lists the tasks that wait for it.")
        self.assertIsNone(self.assert_success(self.call_cli("task", "get", waiting)[0]).get("dependenciesMetAt"))

        self.seed_task_status("Review", first, second)
        self.assertEqual(self.assert_success(self.call_cli("task", "move", first, "Done", extra_environment=environment)[0])["status"], "Done")
        state = self.dependencies(waiting)
        self.assertEqual([task["status"] for task in state["dependencies"]], ["Done", "Review"], "dependency list reports each dependency's status.")
        self.assertTrue(state["waiting"], "One unfinished dependency keeps the task waiting.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", waiting)[0])["status"], "Backlog")
        self.assertEqual(self.fixture_user_prompts(executable), [], "No turn starts while a dependency is unfinished.")

        self.assert_success(self.call_cli("task", "move", second, "Done", extra_environment=environment)[0])
        finished = self.wait_for_task_status(waiting, {"Review", "Waiting Response"})
        self.assertIn("Fixture task description.", self.fixture_user_prompts(executable), "The task starts with its saved description.")
        self.assertIsNotNone(finished.get("dependenciesMetAt"), "The task records when its dependencies were met.")
        self.assertEqual(finished["dependencyIDs"], [first, second], "A started task keeps its dependencies listed.")
        self.assertFalse(self.dependencies(waiting)["waiting"])
        again = self.assert_success(self.call_cli("task", "dependency", "start-ready", extra_environment=environment)[0])
        self.assertEqual(again["startedTaskIDs"], [], "A task starts after its dependencies once.")
        self.assertEqual(self.fixture_user_prompts(executable).count("Fixture task description."), 1)

        # The agents can reach the API: their help lists it and the started turn's instructions name it.
        help_environment = {**os.environ, "PLAYHOUSE_DATA_DIRECTORY": str(self.data_directory), "PLAYHOUSE_BRIDGE_SERVICE_NAME": arguments.service_name}
        for audience in ("task", "chat"):
            help_text = subprocess.run([str(self.cli), "help", "--for", audience], capture_output=True, text=True, timeout=30, env=help_environment).stdout
            for line in ["playhouse task dependency add <task-id> --on <task-id> [--on <task-id>...]",
                         "playhouse task dependency remove <task-id> --on <task-id> [--on <task-id>...]",
                         "playhouse task dependency list <task-id>"]:
                self.assertIn(line, help_text, f"The {audience} agent's help lists {line}.")
            self.assertNotIn("dependency start-ready", help_text, "start-ready is internal.")
        history = json.loads(Path(str(executable) + ".history").read_text(encoding="utf-8"))
        started_turn = next(turn for turn in history["turns"] if turn.get("userText") == "Fixture task description.")
        instructions = started_turn["arguments"][started_turn["arguments"].index("--append-system-prompt") + 1]
        self.assertIn("task dependency", instructions, "The task agent's instructions tell it tasks can be sequenced.")

        late = self.create_task("Late step", provider="claude")["id"]
        started = self.assert_success(self.call_cli("task", "dependency", "add", late, "--on", first, extra_environment=environment)[0])
        self.assertEqual(started["startedTaskIDs"], [late], "A task whose dependencies are all Done already starts at once.")
        self.wait_for_task_status(late, {"Review", "Waiting Response"})

    # case-contract: test_task_dependencies_reject_cycles_and_can_be_removed | A task can't depend on itself or on a task that depends on it, directly or only through other tasks (a chain C→B→A rejects A depending on C); an unknown task is not_found, and dependency add or remove without --on is rejected; each leaves the dependencies as they were. task dependency remove stops a task waiting for the named tasks, keeping the rest in order, and rejects a task it doesn't wait for; the window's header drops the removed link, and a task with no dependencies shows no Depends on:. Removing the last unfinished dependency starts the task when the rest are Done. Deleting a task's last unfinished dependency starts it when the rest are Done. Deleting a task takes it off every task that depended on it. A task whose dependencies are all Done but that has no description is left Blocked saying so, and no turn starts.
    def test_task_dependencies_reject_cycles_and_can_be_removed(self):
        environment = self.install_claude_fixture("claude-fixture-dependency-removal")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        base = self.create_task("Base step", provider="claude")["id"]
        middle = self.create_task("Middle step", provider="claude")["id"]
        top = self.create_task("Top step", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "dependency", "add", middle, "--on", base)[0])
        self.assert_success(self.call_cli("task", "dependency", "add", top, "--on", middle, "--on", base)[0])

        self.assert_failure(self.call_cli("task", "dependency", "add", base, "--on", base, expected_status=2)[0], "invalid_argument")
        cycle, _ = self.call_cli("task", "dependency", "add", base, "--on", top, expected_status=2)
        self.assert_failure(cycle, "invalid_argument")
        self.assertIn(top, cycle["error"]["message"], "A cycle names the task that already depends on it.")
        # A cycle only a path through other tasks reveals: C waits for B, B for A.
        chain_a, chain_b, chain_c = (self.create_task(f"Chain {name}", provider="claude")["id"] for name in "ABC")
        self.assert_success(self.call_cli("task", "dependency", "add", chain_b, "--on", chain_a)[0])
        self.assert_success(self.call_cli("task", "dependency", "add", chain_c, "--on", chain_b)[0])
        indirect, _ = self.call_cli("task", "dependency", "add", chain_a, "--on", chain_c, expected_status=2)
        self.assert_failure(indirect, "invalid_argument")
        self.assertEqual(self.dependency_ids(chain_a), [], "An indirect cycle is rejected without changing anything.")
        self.assert_failure(self.call_cli("task", "dependency", "add", base, "--on", str(uuid.uuid4()), expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "dependency", "add", str(uuid.uuid4()), "--on", base, expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "dependency", "add", base, expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("task", "dependency", "remove", top, expected_status=2)[0], "invalid_argument")
        lacking, _ = self.call_cli("task", "dependency", "remove", middle, "--on", top, expected_status=2)
        self.assert_failure(lacking, "invalid_argument")
        self.assertEqual(self.dependency_ids(base), [], "Rejected changes add nothing.")
        self.assertEqual(self.dependency_ids(middle), [base])
        self.assertEqual(self.dependency_ids(top), [middle, base])

        removed = self.assert_success(self.call_cli("task", "dependency", "remove", top, "--on", middle)[0])
        self.assertEqual([task["id"] for task in removed["dependencies"]], [base], "Removing one dependency keeps the rest.")
        self.assertEqual(self.dependency_ids(top), [base])
        self.assertEqual(self.dependencies(middle)["dependents"], [], "The removed dependency no longer lists the task.")

        # Deleting a dependency takes it off its dependents.
        self.assert_success(self.call_cli("task", "dependency", "add", top, "--on", middle)[0])
        doomed = self.create_task("Doomed step", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "dependency", "add", top, "--on", doomed)[0])
        self.assert_success(self.call_cli("task", "delete", doomed)[0])
        self.assertEqual(self.dependency_ids(top), [base, middle], "A deleted task leaves the tasks that depended on it.")

        # Removing the last unfinished dependency starts the task once the rest are Done.
        self.seed_task_status("Review", base)
        self.assert_success(self.call_cli("task", "move", base, "Done", extra_environment=environment)[0])
        started = self.wait_for_task_status(middle, {"Review", "Waiting Response"})
        self.assertIsNotNone(started.get("dependenciesMetAt"), "Middle waited only for Base, so Base's Done started it.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", top)[0])["status"], "Backlog", "Top still waits for Middle, which isn't Done.")
        self.assertIsNone(self.assert_success(self.call_cli("task", "get", top)[0]).get("dependenciesMetAt"))
        released = self.assert_success(self.call_cli("task", "dependency", "remove", top, "--on", middle, extra_environment=environment)[0])
        self.assertEqual(released["startedTaskIDs"], [top], "Removing the last unfinished dependency starts the task.")
        self.wait_for_task_status(top, {"Review", "Waiting Response"})

        # Deleting a task's last unfinished dependency starts it once the rest are Done.
        released = self.create_task("Released step", provider="claude")["id"]
        dropped = self.create_task("Dropped step", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "dependency", "add", released, "--on", base, "--on", dropped, extra_environment=environment)[0])
        self.assertEqual(self.assert_success(self.call_cli("task", "get", released)[0])["status"], "Backlog", "Dropped step isn't Done yet.")
        prompts_before_delete = self.fixture_user_prompts(executable).count("Fixture task description.")
        self.assert_success(self.call_cli("task", "delete", dropped, extra_environment=environment)[0])
        started_after_delete = self.wait_for_task_status(released, {"Review", "Waiting Response"})
        self.assertEqual(started_after_delete["dependencyIDs"], [base], "The deleted task leaves the dependent's list.")
        self.assertIsNotNone(started_after_delete.get("dependenciesMetAt"))
        self.assertEqual(self.fixture_user_prompts(executable).count("Fixture task description."), prompts_before_delete + 1, "Deleting the last unfinished dependency starts the task.")

        # A task with no description has nothing to start with.
        blank = self.create_task("Blank step", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "prompt", blank, "--text", "")[0])
        prompts_before = self.fixture_user_prompts(executable).count("Fixture task description.")
        self.assert_success(self.call_cli("task", "dependency", "add", blank, "--on", base, extra_environment=environment)[0])
        blocked = self.assert_success(self.call_cli("task", "get", blank)[0])
        self.assertEqual(blocked["status"], "Blocked", "A task with no description can't start by itself.")
        self.assertIn("no description", blocked["statusMessage"])
        self.assertEqual(self.fixture_user_prompts(executable).count("Fixture task description."), prompts_before, "No turn starts for it.")
