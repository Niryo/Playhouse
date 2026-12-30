"""Task sequencing: tasks that wait for other tasks and start by themselves once those are Done."""
from test_bridge_support import *
from test_bridge_support import __file__


class BridgeTestCases37:
    def dependencies(self, task_id):
        return self.assert_success(self.call_cli("task", "dependency", "list", task_id)[0])

    def dependency_ids(self, task_id):
        return self.assert_success(self.call_cli("task", "get", task_id)[0])["dependencyIDs"]

    # Auto-start sends through the shared ConversationManager.send, the same path a one-time
    # schedule uses, so one representative provider (Claude) covers it.
    # case-contract: test_task_dependencies_start_the_task_once_all_are_done | task dependency add makes a task wait for other tasks, in the order they were added, skipping one it already waits for; task get lists its dependencyIDs across fresh CLI reads (an empty list for a task with none), and task dependency list names each dependency with its status, the tasks that depend on a task, and whether the task is still waiting. In the window, Add dependency opens the picker directly for an empty task and searches exclude Done tasks. Otherwise Dependencies opens a vertical list of status-colored task links. A link opens its task. Add dependencies opens a dialog that saves multiple selected tasks in selection order, confirmed by fresh CLI reads. While any dependency isn't Done the task stays in Backlog and no turn starts; once the last one moves to Done (by task move, or by dragging its card to Done in the window) the task starts by itself with its saved description, records when its dependencies were met, keeps its dependencies listed and follows the ordinary lifecycle, and the header shows each link as Done. It starts once: a later start-ready starts nothing. A Backlog task given dependencies that are all Done already starts at once. Agents can reach the API: task dependency add, remove and list are in the task and chat agents' help (start-ready is internal and isn't), and the auto-started turn's injected instructions tell its agent that tasks can be sequenced with task dependency. Done tasks disappear from choices while existing links remain. Each Done transition emits task.done once, including after reopening.
    def test_task_dependencies_start_the_task_once_all_are_done(self):
        environment = self.install_claude_fixture("claude-fixture-dependencies")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        first = self.create_task("First step", provider="claude")["id"]
        second = self.create_task("Second step", provider="claude")["id"]
        waiting = self.create_task("Waiting step", provider="claude")["id"]
        self.assertEqual(self.dependency_ids(waiting), [], "A task starts with no dependencies.")
        self.assertEqual(len(self.dependencies(waiting)["dependencies"]), 0)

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
        self.assertEqual(len(self.dependencies(waiting)["dependencies"]), 2)
        self.assertEqual(listed[first]["dependencyIDs"], [])
        self.assertEqual([task["id"] for task in self.dependencies(first)["dependents"]], [waiting], "A task lists the tasks that wait for it.")
        self.assertIsNone(self.assert_success(self.call_cli("task", "get", waiting)[0]).get("dependenciesMetAt"))
        # The Add dependencies dialog's choices: every task but the task itself and those it already
        # waits for, by title, each with its status; a search matches a title or an ID.
        finished_candidate = self.create_task("Finished step", provider="claude")["id"]
        self.seed_task_status("Done", finished_candidate)
        for query in ("Finished step", finished_candidate):
            self.assertEqual(self.assert_success(self.call_cli("task", "dependency", "choices", first, "--search", query)[0])["choices"], [])
        choices = self.assert_success(self.call_cli("task", "dependency", "choices", first)[0])
        self.assertEqual([(task["id"], task["title"], task["status"]) for task in choices["choices"]],
                         [(second, "Second step", "Backlog"), (waiting, "Waiting step", "Backlog")])
        self.assertEqual(self.assert_success(self.call_cli("task", "dependency", "choices", waiting)[0])["choices"], [],
                         "A task waiting for every other task has nothing left to choose.")
        searched = self.assert_success(self.call_cli("task", "dependency", "choices", first, "--search", " WAIT ")[0])["choices"]
        self.assertEqual([task["id"] for task in searched], [waiting], "A search matches titles in any letter case.")
        by_id = self.assert_success(self.call_cli("task", "dependency", "choices", first, "--search", second[:8])[0])["choices"]
        self.assertEqual([task["id"] for task in by_id], [second], "A search matches an ID too.")
        self.assert_failure(self.call_cli("task", "dependency", "choices", str(uuid.uuid4()), expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "dependency", "choices", expected_status=2)[0], "invalid_argument")
        # A recurring schedule's template stays off the board: it can't be offered as a dependency or choose any.
        template = self.create_task("Daily template", provider="claude")["id"]
        self.assert_success(self.call_cli(
            "schedule", "set", template, "--prompt", "Repeat this.", "--repeat", "daily", "--time", "09:00", "--title", "Daily template"
        )[0])
        self.assertNotIn(template, [task["id"] for task in self.assert_success(self.call_cli("task", "dependency", "choices", first)[0])["choices"]],
                         "A recurring template isn't offered as a dependency.")
        self.assert_failure(self.call_cli("task", "dependency", "choices", template, expected_status=2)[0], "invalid_argument")

        done_watch = self.monitor("create", "--config", self.monitor_config(eventTrigger={
            "name": "task.done", "fields": {"taskID": first}
        }))["id"]
        self.seed_task_status("Review", first, second)
        self.assertEqual(self.assert_success(self.call_cli("task", "move", first, "Done", extra_environment=environment)[0])["status"], "Done")
        self.assertEqual(self.assert_success(self.call_cli("task", "dependency", "choices", second, "--search", first)[0])["choices"], [])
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
        self.assertEqual(len(self.dependencies(waiting)["dependencies"]), 2)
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
            self.assertNotIn("dependency choices", help_text, "choices serves the window's dialog, not agents.")
        history = json.loads(Path(str(executable) + ".history").read_text(encoding="utf-8"))
        started_turn = next(turn for turn in history["turns"] if turn.get("userText") == "Fixture task description.")
        instructions = started_turn["arguments"][started_turn["arguments"].index("--append-system-prompt") + 1]
        self.assertIn("task dependency", instructions, "The task agent's instructions tell it tasks can be sequenced.")

        self.wait_for(lambda: len(self.monitor("history", done_watch)) == 1, "One Done for the first move.")
        self.assert_success(self.call_cli("task", "move", first, "Done")[0])
        self.seed_task_status("Review", first)
        self.assert_success(self.call_cli("task", "move", first, "Done")[0])
        self.wait_for(lambda: len(self.monitor("history", done_watch)) == 2, "A new Done after reopening.")
        self.assertEqual(self.fixture_user_prompts(executable).count("Fixture task description."), 1)

        late = self.create_task("Late step", provider="claude")["id"]
        started = self.assert_success(self.call_cli("task", "dependency", "add", late, "--on", first, extra_environment=environment)[0])
        self.assertEqual(started["startedTaskIDs"], [late], "A task whose dependencies are all Done already starts at once.")
        self.wait_for_task_status(late, {"Review", "Waiting Response"})

    # case-contract: test_task_dependencies_start_after_all_pull_requests_merge | A task waits in Backlog while any linked pull request on its prerequisite remains unmerged, even after another pull request has merged. Refreshing the final merge starts the dependent exactly once with its saved description and persists its dependency claim while the prerequisite stays in Review. The board refresh shows the green checkmark on the prerequisite and the dependent leaves Backlog without clicking the checkmark. Done satisfies dependencies even with open or closed PRs. Confirming Done closes open PRs independently of one task.done event and a single dependent start.
    def test_task_dependencies_start_after_all_pull_requests_merge(self):
        state, _, environment = self.install_detect_gh_fixture("dependency-gh-fixture")
        environment.update(self.install_claude_fixture("claude-fixture-merge-dependency"))
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        prerequisite = self.create_task("Merge prerequisite", provider="claude")["id"]
        dependent = self.create_task("After merge", provider="claude")["id"]
        base = "https://github.com/playhouse-test/linked/pull/"
        heads = "head.first=731\nhead.second=732\nhead.abandoned=733\n733.closed=true\n"

        merge_watch = self.monitor("create", "--config", self.monitor_config(eventTrigger={
            "name": "task.done", "fields": {"taskID": prerequisite}
        }))["id"]

        def refresh(first, second):
            state.write_text(heads + f"731={first}\n732={second}\n", encoding="utf-8")
            prs = self.assert_success(self.call_cli("task", "pr", "status", prerequisite, extra_environment=environment)[0])
            return {pr["number"]: pr["merged"] for pr in prs}

        state.write_text(heads, encoding="utf-8")
        self.assert_success(self.call_cli("task", "pr", "link", prerequisite, "--url", base + "731", extra_environment=environment)[0])
        self.assert_success(self.call_cli("task", "repository", "add-worktree", prerequisite, "--repo", str(self.primary),
                                          "--branch", "second", extra_environment=environment)[0])
        linked = self.assert_success(self.call_cli("task", "pr", "link", prerequisite, "--repo", str(self.primary),
                                                   "--url", "https://github.com/playhouse-test/fixture/pull/732", extra_environment=environment)[0])
        self.assertEqual(linked["repositoryWorktrees"][0]["pullRequestNumber"], 732)
        self.assert_success(self.call_cli("task", "dependency", "add", dependent, "--on", prerequisite, extra_environment=environment)[0])

        self.seed_task_status("Review", prerequisite)
        self.assertEqual(refresh("merged", "unmerged"), {731: True, 732: False})
        self.assertTrue(self.dependencies(dependent)["waiting"])
        self.assertEqual(self.assert_success(self.call_cli("task", "get", dependent)[0])["status"], "Backlog")
        self.assertEqual(self.fixture_user_prompts(executable), [])

        self.assertEqual(refresh("merged", "merged"), {731: True, 732: True})
        finished = self.wait_for_task_status(dependent, {"Review", "Waiting Response"})
        self.assertIsNotNone(finished.get("dependenciesMetAt"))
        self.assertEqual(self.assert_success(self.call_cli("task", "get", prerequisite)[0])["status"], "Review")
        self.assertFalse(self.dependencies(dependent)["waiting"])
        refresh("merged", "merged")
        self.assertEqual(self.fixture_user_prompts(executable), ["Fixture task description."])

        abandoned = self.create_task("Abandoned prerequisite", provider="claude")["id"]
        still_waiting = self.create_task("Wait for abandoned prerequisite", provider="claude")["id"]
        self.assertEqual(self.monitor("history", merge_watch), [])
        done_watch = self.monitor("create", "--config", self.monitor_config(eventTrigger={
            "name": "task.done", "fields": {"taskID": abandoned}
        }))["id"]
        state.write_text(heads + "731=merged\nhead.open=734\nhead.failure=735\n735.fail-close=true\n", encoding="utf-8")
        for number in (731, 733, 734, 735):
            self.assert_success(self.call_cli("task", "pr", "link", abandoned, "--url", base + str(number), extra_environment=environment)[0])
        self.assert_success(self.call_cli("task", "dependency", "add", still_waiting, "--on", abandoned, extra_environment=environment)[0])
        self.seed_task_status("Review", abandoned)
        self.assertTrue(self.dependencies(still_waiting)["waiting"])
        move = ("task", "move", abandoned, "Done", "--allow-unmerged")
        failure, _ = self.call_cli(*move, expected_status=1, extra_environment=environment)
        self.assertIn("close failed", failure["error"]["message"])
        self.assertEqual(self.monitor("history", done_watch), [])
        self.assertTrue(self.dependencies(still_waiting)["waiting"])
        state.write_text(state.read_text().replace("735.fail-close=true", "735.fail-close=false"))
        done = self.assert_success(self.call_cli(*move, extra_environment=environment)[0])
        self.assertEqual(done["status"], "Done")
        self.wait_for_task_status(still_waiting, {"Review", "Waiting Response"})
        self.assertFalse(self.dependencies(still_waiting)["waiting"])
        self.wait_for(lambda: len(self.monitor("history", done_watch)) == 1, "Done after successful retry.")
        links = {item["number"]: item for item in done["linkedPullRequests"]}
        self.assertTrue(links[734]["isPullRequestClosed"])
        self.assertTrue(links[735]["isPullRequestClosed"])
        self.assert_success(self.call_cli("task", "move", abandoned, "Done", extra_environment=environment)[0])
        fallback = self.create_task("Fallback prerequisite", provider="claude")["id"]
        queued = self.create_task("Fallback dependent", provider="claude")["id"]
        with state.open("a") as output:
            output.write("head.fallback=736\n")
        self.assert_success(self.call_cli("task", "pr", "link", fallback, "--url", base + "736", extra_environment=environment)[0])
        self.assert_success(self.call_cli("task", "dependency", "add", queued, "--on", fallback, extra_environment=environment)[0])
        self.seed_task_status("Done", fallback)
        for _ in range(2):
            self.assert_success(self.call_cli("schedule", "tick", extra_environment=environment)[0])
        self.assertEqual(len(self.monitor("history", done_watch)), 1)
        self.wait_for_task_status(queued, {"Review", "Waiting Response"})
        with state.open("a") as output:
            output.write("736=merged\n")
        self.assert_success(self.call_cli("task", "pr", "status", fallback, extra_environment=environment)[0])
        self.assertTrue(self.assert_success(self.call_cli("task", "get", fallback)[0])["linkedPullRequests"][0]["isPullRequestMerged"])
        self.assertEqual(self.fixture_user_prompts(executable), ["Fixture task description."] * 3)

    # case-contract: test_task_dependencies_reject_cycles_and_can_be_removed | A task can't depend on itself or on a task that depends on it, directly or only through other tasks (a chain C→B→A rejects A depending on C); an unknown task is not_found, and dependency add or remove without --on is rejected; each leaves the dependencies as they were. task dependency remove stops a task waiting for the named tasks, keeping the rest in order, and rejects a task it doesn't wait for; the Dependencies popover drops the removed link and shows an empty state when there are no dependencies. The add dialog reports a cycle and leaves the saved list empty. Removing the last unfinished dependency starts the task when the rest are Done. Deleting a task's last unfinished dependency starts it when the rest are Done. Deleting a task takes it off every task that depended on it. A task whose dependencies are all Done but that has no description is left Blocked saying so, and no turn starts.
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

    # The card's Send button and `task start` both reach TaskScheduler.startFromBacklog, which
    # sends through the shared ConversationManager.send as a dependency start does, so one
    # representative provider (Claude) covers it.
    # case-contract: test_task_start_sends_backlog_task_with_its_description | task start <task-id> starts a Backlog task at once with its saved description: it answers with the task In Progress, its description as the submitted prompt and no unsent draft, the turn runs with the task's provider and the task follows the ordinary lifecycle, keeping its description. Starting it again is refused as invalid_transition and sends nothing; a Backlog task with no description is refused as invalid_argument and stays in Backlog with no turn; an unknown task is not_found. In the window every Backlog card whose task hasn't started shows a Send arrow on its time row only while the pointer is over the card, anywhere on it (its padding and the arrow included), hiding it when the pointer moves away; the arrow's place in the row is kept while it is hidden, so showing it moves neither the card nor its time row, and clicking the middle of the card (its title) still opens the task without starting it. Clicking it on a card with no description raises the Couldn't start task alert saying the task has no description, and the task stays in Backlog with no turn; clicking it on a card with a description, also near its edge, anywhere in its target of at least 24 points each way around the 10-point arrow, starts the task without opening it: the card leaves Backlog with no Send arrow and the turn sends the description once. A start whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, which its card shows, and its description back as the unsent draft. The task and chat agents' help lists task start.
    def test_task_start_sends_backlog_task_with_its_description(self):
        environment = self.install_claude_fixture("claude-fixture-backlog-start")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        ready = self.create_task("Ready step", provider="claude")["id"]
        blank = self.create_task("Blank step", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "prompt", blank, "--text", "")[0])

        started = self.assert_success(self.call_cli("task", "start", ready, extra_environment=environment)[0])
        self.assertEqual(started["status"], "In Progress", "task start answers with the task In Progress.")
        self.assertEqual(started["pendingSubmittedPrompt"], "Fixture task description.", "The description is the submitted prompt.")
        self.assertFalse(started["hasUnsentDraft"], "The started description isn't an unsent draft.")
        finished = self.wait_for_task_status(ready, {"Review", "Waiting Response"})
        self.assertEqual(self.fixture_user_prompts(executable).count("Fixture task description."), 1, "The turn sends the saved description.")
        self.assertEqual(finished["conversationProvider"], "claude")
        self.assertEqual(finished["savedPrompt"], "Fixture task description.", "The task keeps its description.")

        again, _ = self.call_cli("task", "start", ready, extra_environment=environment, expected_status=1)
        self.assert_failure(again, "invalid_transition")
        self.assertEqual(self.fixture_user_prompts(executable).count("Fixture task description."), 1, "A started task isn't sent twice.")

        prompts_before = self.fixture_user_prompts(executable)
        empty, _ = self.call_cli("task", "start", blank, extra_environment=environment, expected_status=2)
        self.assert_failure(empty, "invalid_argument")
        self.assertIn("no description", empty["error"]["message"])
        self.assertEqual(self.assert_success(self.call_cli("task", "get", blank)[0])["status"], "Backlog", "A task with no description stays in Backlog.")
        self.assertEqual(self.fixture_user_prompts(executable), prompts_before, "No turn starts for it.")
        self.assert_failure(self.call_cli("task", "start", str(uuid.uuid4()), expected_status=3)[0], "not_found")

        # A start whose turn can't begin leaves the task Blocked with its description as the draft.
        failing = self.create_task("Missing provider step", provider="claude")["id"]
        claimed = self.assert_success(self.call_cli("task", "start", failing, extra_environment={"PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"})[0])
        self.assertEqual(claimed["status"], "In Progress")
        # The send's own failure handling can show Blocked first; the start's message follows it.
        deadline = time.monotonic() + 30
        failed = self.wait_for_task_status(failing, {"Blocked"})
        while not (failed.get("statusMessage") or "").startswith("It couldn't start") and time.monotonic() < deadline:
            time.sleep(0.25)
            failed = self.assert_success(self.call_cli("task", "get", failing)[0])
        self.assertEqual(failed["status"], "Blocked")
        self.assertTrue(failed["statusMessage"].startswith("It couldn't start"), failed["statusMessage"])
        self.assertIn("Claude Code wasn't found", failed["statusMessage"], "The message names why it couldn't start.")
        self.assertEqual(failed["savedPrompt"], "Fixture task description.")
        self.assertTrue(failed["hasUnsentDraft"], "The description waits as the draft for a retry.")
        self.assertIsNone(failed.get("pendingSubmittedPrompt"))

        help_environment = {**os.environ, "PLAYHOUSE_DATA_DIRECTORY": str(self.data_directory), "PLAYHOUSE_BRIDGE_SERVICE_NAME": arguments.service_name}
        for audience in ("task", "chat"):
            help_text = subprocess.run([str(self.cli), "help", "--for", audience], capture_output=True, text=True, timeout=30, env=help_environment).stdout
            self.assertIn("playhouse task start <task-id>", help_text, f"The {audience} agent's help lists task start.")

    # The submitted prompt starts through the shared ConversationManager.send, as task start does,
    # so one representative provider (Claude) covers it.
    # case-contract: test_task_prompt_submitted_starts_its_turn | task prompt <task-id> --text <prompt> --status "In Progress" --submitted true starts the task's turn at once: it answers with the task In Progress and the prompt as its submitted prompt, and the turn sends that prompt once with the task's provider. A history read while the turn launches never takes it for a prompt a restart left behind. Prompts submitted this way to several tasks one after another each run their turn to its end (Review or Waiting Response) with a thread and no restart notice, and none is left In Progress. In the window, a task started this way while the app is open shows its prompt in the transcript and finishes its turn, and its board card leaves In Progress. A submission whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, and the prompt back as the unsent draft, not In Progress.
    def test_task_prompt_submitted_starts_its_turn(self):
        environment = self.install_claude_fixture("claude-fixture-submitted-prompt")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        restart_notice = "Playhouse restarted before"
        task_ids = [self.create_task(f"Submitted step {n}", provider="claude")["id"] for n in (1, 2, 3)]
        for n, task_id in enumerate(task_ids, start=1):
            started = self.assert_success(self.call_cli(
                "task", "prompt", task_id, "--text", f"Submitted prompt {n}", "--status", "In Progress", "--submitted", "true",
                extra_environment=environment,
            )[0])
            self.assertEqual(started["status"], "In Progress", "The submitted prompt answers with the task In Progress.")
            self.assertEqual(started["pendingSubmittedPrompt"], f"Submitted prompt {n}")
            # A window opening the task right away reconciles it while the turn launches.
            opened = self.assert_success(self.call_cli("conversation", "history", task_id, "--include-task", extra_environment=environment)[0])
            self.assertNotIn(restart_notice, opened["task"].get("statusMessage") or "", "A launching turn isn't taken for one a restart left behind.")
        for n, task_id in enumerate(task_ids, start=1):
            finished = self.wait_for_task_status(task_id, {"Review", "Waiting Response"})
            self.assertTrue(finished.get("claudeSessionID"), "The submitted prompt's turn started a thread.")
            self.assertNotIn(restart_notice, finished.get("statusMessage") or "")
            history = self.assert_success(self.call_cli("conversation", "history", task_id, "--include-task")[0])
            self.assertNotIn(restart_notice, history["task"].get("statusMessage") or "")
            self.assertNotEqual(history["task"]["status"], "In Progress")
            self.assertIn(f"Submitted prompt {n}", [m["text"] for m in history["messages"] if m["role"] == "user"])
        prompts = self.fixture_user_prompts(executable)
        for n in (1, 2, 3):
            self.assertEqual(prompts.count(f"Submitted prompt {n}"), 1, "Each submitted prompt is sent once.")

        # A submission whose turn can't begin leaves the task Blocked with its prompt as the draft.
        failing = self.create_task("Missing provider submission", provider="claude")["id"]
        self.assert_success(self.call_cli("task", "draft", failing, "--text", "")[0])
        claimed = self.assert_success(self.call_cli(
            "task", "prompt", failing, "--text", "Never runs", "--status", "In Progress", "--submitted", "true",
            extra_environment={"PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"},
        )[0])
        self.assertEqual(claimed["status"], "In Progress")
        deadline = time.monotonic() + 30
        failed = self.wait_for_task_status(failing, {"Blocked"})
        while not (failed.get("statusMessage") or "").startswith("It couldn't start") and time.monotonic() < deadline:
            time.sleep(0.25)
            failed = self.assert_success(self.call_cli("task", "get", failing)[0])
        self.assertTrue(failed["statusMessage"].startswith("It couldn't start"), failed["statusMessage"])
        self.assertIn("Claude Code wasn't found", failed["statusMessage"], "The message names why it couldn't start.")
        self.assertEqual(failed["savedPrompt"], "Never runs")
        self.assertTrue(failed["hasUnsentDraft"], "The prompt waits as the draft for a retry.")
        self.assertIsNone(failed.get("pendingSubmittedPrompt"))
