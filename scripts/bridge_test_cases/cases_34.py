"""Epics: Backlog groups of related tasks, their progress, marking them done, and deleting them."""
from test_bridge_support import *
from test_bridge_support import __file__


class BridgeTestCases34:
    def seed_task_status(self, status, *task_ids):
        executable = self.data_directory / "seed-task-status"
        if not executable.exists():
            self.build_task_store_seeder("seed-task-status.swift", executable)
        result = subprocess.run([str(executable), str(self.data_directory), status, *task_ids], check=True, capture_output=True, text=True)
        self.assertIn(f"as {status}", result.stdout)

    def epic(self, epic_id):
        return self.assert_success(self.call_cli("epic", "get", epic_id)[0])

    # case-contract: test_epic_groups_backlog_tasks_and_reports_progress | An epic groups board tasks under a title and can be renamed (in the window from its right-click menu): tasks join it at creation or later, a task added to another epic leaves its first one, and removed tasks stay on the board as ordinary tasks; every task record names its epic. The epic counts its tasks as waiting (Backlog), in progress (In Progress, Waiting Response, Review or Blocked) and done, keeps started and done tasks as members with their statuses (in the window its in progress and done counts list those titles, and a title opens its task), and saves whether it is open across fresh CLI reads. It can be marked done only once every task is done, which takes it off the epic list (epic list --all still shows it); a task of it leaving Done, a task added to it, or reopening it returns it to the list. Blank titles, unknown epics, removing a task that isn't a member, and marking an unfinished or empty epic done are rejected without changing anything.
    def test_epic_groups_backlog_tasks_and_reports_progress(self):
        first, second, third, fourth = (self.create_task(f"Epic task {index}")["id"] for index in range(1, 5))
        loose = self.create_task("Loose task")["id"]

        self.assert_failure(self.call_cli("epic", "create", "--title", " ", expected_status=2)[0], "invalid_argument")
        created = self.assert_success(self.call_cli("epic", "create", "--title", "Onboarding revamp", "--task", first, "--task", second)[0])
        epic_id = created["id"]
        self.assertEqual(created["title"], "Onboarding revamp")
        self.assertEqual({task["id"] for task in created["tasks"]}, {first, second})
        self.assertEqual(created["progress"], {"waiting": 2, "started": 0, "done": 0})
        self.assertFalse(created["isExpanded"])
        self.assertIsNone(created.get("completedAt"))
        self.assertEqual(self.assert_success(self.call_cli("task", "get", first)[0])["epicID"], epic_id)
        self.assertIsNone(self.assert_success(self.call_cli("task", "get", loose)[0]).get("epicID"))

        added = self.assert_success(self.call_cli("epic", "add", epic_id, "--task", third, "--task", fourth)[0])
        self.assertEqual(len(added["tasks"]), 4)
        other = self.assert_success(self.call_cli("epic", "create", "--title", "Other epic", "--task", fourth)[0])
        self.assertEqual([task["id"] for task in other["tasks"]], [fourth])
        self.assertEqual({task["id"] for task in self.epic(epic_id)["tasks"]}, {first, second, third},
                         "A task added to another epic leaves its first one.")
        removed = self.assert_success(self.call_cli("epic", "remove", other["id"], "--task", fourth)[0])
        self.assertEqual(removed["tasks"], [])
        self.assertIsNone(self.assert_success(self.call_cli("task", "get", fourth)[0]).get("epicID"),
                          "A removed task stays on the board as an ordinary task.")
        self.assert_failure(self.call_cli("epic", "remove", epic_id, "--task", loose, expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("epic", "get", str(uuid.uuid4()), expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("epic", "add", str(uuid.uuid4()), "--task", loose, expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("epic", "rename", epic_id, "--title", "  ", expected_status=2)[0], "invalid_argument")
        self.assertEqual(self.assert_success(self.call_cli("epic", "rename", epic_id, "--title", "Onboarding 2.0")[0])["title"], "Onboarding 2.0")

        self.assertTrue(self.assert_success(self.call_cli("epic", "expand", epic_id)[0])["isExpanded"])
        self.assertTrue(self.epic(epic_id)["isExpanded"], "Opening an epic is saved.")
        self.assertFalse(self.assert_success(self.call_cli("epic", "collapse", epic_id)[0])["isExpanded"])
        self.assertFalse(self.epic(epic_id)["isExpanded"])

        empty = self.assert_success(self.call_cli("epic", "create", "--title", "Empty epic")[0])
        self.assert_failure(self.call_cli("epic", "done", empty["id"], expected_status=1)[0], "invalid_transition")

        self.seed_task_status("In Progress", first)
        self.seed_task_status("Review", second)
        progress = self.epic(epic_id)["progress"]
        self.assertEqual(progress, {"waiting": 1, "started": 2, "done": 0}, "Started tasks stay in the epic and count as in progress.")
        statuses = {task["id"]: task["status"] for task in self.epic(epic_id)["tasks"]}
        self.assertEqual(statuses, {first: "In Progress", second: "Review", third: "Backlog"})
        rejected, _ = self.call_cli("epic", "done", epic_id, expected_status=1)
        self.assert_failure(rejected, "invalid_transition")
        self.assertIn("0 of 3", rejected["error"]["message"])
        self.assertIsNone(self.epic(epic_id).get("completedAt"))

        self.seed_task_status("Waiting Response", third)
        self.assertEqual(self.epic(epic_id)["progress"], {"waiting": 0, "started": 3, "done": 0}, "Waiting Response counts as in progress.")
        self.seed_task_status("Done", first, second)
        self.seed_task_status("Blocked", third)
        self.assertEqual(self.epic(epic_id)["progress"], {"waiting": 0, "started": 1, "done": 2})
        self.assert_failure(self.call_cli("epic", "done", epic_id, expected_status=1)[0], "invalid_transition")
        self.seed_task_status("Done", third)
        self.assertEqual(self.epic(epic_id)["progress"], {"waiting": 0, "started": 0, "done": 3})

        done = self.assert_success(self.call_cli("epic", "done", epic_id)[0])
        self.assertIsNotNone(done["completedAt"])
        listed = [epic["id"] for epic in self.assert_success(self.call_cli("epic", "list")[0])]
        self.assertNotIn(epic_id, listed, "A done epic leaves the Backlog's epic list.")
        self.assertIn(empty["id"], listed)
        self.assertIn(epic_id, [epic["id"] for epic in self.assert_success(self.call_cli("epic", "list", "--all")[0])])
        self.assert_failure(self.call_cli("epic", "done", epic_id, expected_status=1)[0], "invalid_transition")

        # A follow-up turn moves a done task back to work (Done, In Progress, then Review), which
        # clears its epic's done mark, so finishing the task again needs a new epic done.
        self.complete_fixture_turn(second, message="One more fix.", expected_status="Review")
        self.assertIsNone(self.epic(epic_id).get("completedAt"), "A task leaving Done returns its epic to the Backlog.")
        self.assertIn(epic_id, [epic["id"] for epic in self.assert_success(self.call_cli("epic", "list")[0])])
        self.assertEqual(self.assert_success(self.call_cli("task", "move", second, "Done")[0])["status"], "Done")
        finished_again = self.epic(epic_id)
        self.assertEqual(finished_again["progress"], {"waiting": 0, "started": 0, "done": 3})
        self.assertIsNone(finished_again.get("completedAt"), "Finishing the task again doesn't mark the epic done by itself.")
        self.assertIn(epic_id, [epic["id"] for epic in self.assert_success(self.call_cli("epic", "list")[0])])
        self.assertIsNotNone(self.assert_success(self.call_cli("epic", "done", epic_id)[0])["completedAt"])

        reopened = self.assert_success(self.call_cli("epic", "add", epic_id, "--task", loose)[0])
        self.assertIsNone(reopened.get("completedAt"), "Adding a task to a done epic returns it to the Backlog.")
        self.assertEqual(reopened["progress"], {"waiting": 1, "started": 0, "done": 3})
        self.assertIn(epic_id, [epic["id"] for epic in self.assert_success(self.call_cli("epic", "list")[0])])
        self.assert_failure(self.call_cli("epic", "reopen", epic_id, expected_status=1)[0], "invalid_transition")
        self.assert_success(self.call_cli("epic", "remove", epic_id, "--task", loose)[0])
        self.assert_success(self.call_cli("epic", "done", epic_id)[0])
        self.assertIsNone(self.assert_success(self.call_cli("epic", "reopen", epic_id)[0]).get("completedAt"))

    # case-contract: test_epic_colors_are_distinct_and_recycled | Each new epic takes the next of the palette's 20 colors that no epic on the Backlog holds, so the Backlog's epics all differ (the window tints each epic in its color, and tags a task of it in every column with the epic's name in that color). Marking an epic done frees its color: once the palette has wrapped, the next new epic takes it. An epic returning to the Backlog keeps its color while it is free, and moves to the next free color when a newer epic took it. With every color on the Backlog taken, a new epic repeats the color after the newest epic's.
    def test_epic_colors_are_distinct_and_recycled(self):
        palette_size = 20
        task_ids = [self.create_task(f"Colored task {index}")["id"] for index in range(1, 4)]
        epics = [self.assert_success(self.call_cli("epic", "create", "--title", "Epic 1", "--task", task_ids[0])[0])]
        epics.append(self.assert_success(self.call_cli("epic", "create", "--title", "Epic 2", "--task", task_ids[1])[0]))
        for index in range(3, palette_size + 1):
            epics.append(self.assert_success(self.call_cli("epic", "create", "--title", f"Epic {index}")[0]))
        self.assertEqual([epic["colorIndex"] for epic in epics], list(range(palette_size)), "Each new epic takes the next color.")
        colors = [epic["color"] for epic in epics]
        self.assertEqual(len(set(colors)), palette_size, "The Backlog's epics all have different colors.")
        for color in colors:
            self.assertRegex(color, r"^#[0-9A-F]{6}$")
        self.assertEqual([self.epic(epic["id"])["color"] for epic in epics[:2]], colors[:2], "An epic keeps its color across fresh reads.")

        # Marking Epic 2 done frees its color, which the next epic takes once the palette wrapped.
        self.seed_task_status("Done", task_ids[1])
        self.assertEqual(self.assert_success(self.call_cli("epic", "done", epics[1]["id"])[0])["color"], colors[1], "A done epic keeps its color in its record.")
        recycled = self.assert_success(self.call_cli("epic", "create", "--title", "Recycled", "--task", task_ids[2])[0])
        self.assertEqual((recycled["colorIndex"], recycled["color"]), (1, colors[1]), "A done epic's color goes to the next new epic.")

        # Epic 2 returns while Recycled holds its color, so it moves to the next free one: Epic 6's, deleted.
        self.assert_success(self.call_cli("epic", "delete", epics[5]["id"])[0])
        reopened = self.assert_success(self.call_cli("epic", "reopen", epics[1]["id"])[0])
        self.assertEqual(reopened["colorIndex"], 5, "A returning epic whose color was taken moves to the next free color.")
        listed = self.assert_success(self.call_cli("epic", "list")[0])
        self.assertEqual(len(listed), palette_size)
        self.assertEqual(len({epic["color"] for epic in listed}), palette_size, "The Backlog's epics still all differ.")

        # Epic 1 returns with its own color while nobody took it.
        self.seed_task_status("Done", task_ids[0])
        self.assert_success(self.call_cli("epic", "done", epics[0]["id"])[0])
        self.assertEqual(self.assert_success(self.call_cli("epic", "reopen", epics[0]["id"])[0])["colorIndex"], 0, "A returning epic keeps its free color.")

        # Every color is taken, so a new epic repeats the one after the newest epic's (Recycled's).
        crowded = self.assert_success(self.call_cli("epic", "create", "--title", "Crowded")[0])
        self.assertEqual(crowded["colorIndex"], 2)

    # case-contract: test_epic_delete_keeps_or_deletes_its_tasks | Deleting an epic keeps its tasks by default: they stay on the board as ordinary tasks with no epic. Deleting it with its tasks deletes every member, started and done ones too, through the task delete path, so fresh CLI reads no longer find them, while tasks outside the epic stay. Deleting an unknown epic is rejected.
    def test_epic_delete_keeps_or_deletes_its_tasks(self):
        kept = [self.create_task(f"Kept task {index}")["id"] for index in range(1, 3)]
        doomed = [self.create_task(f"Doomed task {index}")["id"] for index in range(1, 4)]
        bystander = self.create_task("Bystander task")["id"]
        keeping = self.assert_success(self.call_cli("epic", "create", "--title", "Keep my tasks", *sum((["--task", task] for task in kept), []))[0])
        deleting = self.assert_success(self.call_cli("epic", "create", "--title", "Delete my tasks", *sum((["--task", task] for task in doomed), []))[0])
        self.seed_task_status("Review", doomed[1])
        self.seed_task_status("Done", doomed[2])

        self.assert_failure(self.call_cli("epic", "delete", str(uuid.uuid4()), expected_status=3)[0], "not_found")
        result = self.assert_success(self.call_cli("epic", "delete", keeping["id"])[0])
        self.assertEqual(set(result["ungroupedTaskIDs"]), set(kept))
        self.assertEqual(result["deletedTaskIDs"], [])
        self.assert_failure(self.call_cli("epic", "get", keeping["id"], expected_status=3)[0], "not_found")
        for task_id in kept:
            task = self.assert_success(self.call_cli("task", "get", task_id)[0])
            self.assertIsNone(task.get("epicID"), "A deleted epic's kept tasks become ordinary tasks.")
            self.assertEqual(task["status"], "Backlog")

        result = self.assert_success(self.call_cli("epic", "delete", deleting["id"], "--delete-tasks")[0])
        self.assertEqual(set(result["deletedTaskIDs"]), set(doomed))
        self.assert_failure(self.call_cli("epic", "get", deleting["id"], expected_status=3)[0], "not_found")
        for task_id in doomed:
            self.assert_failure(self.call_cli("task", "get", task_id, expected_status=3)[0], "not_found")
        listed = {task["id"] for task in self.assert_success(self.call_cli("task", "list")[0])["tasks"]}
        self.assertTrue({bystander, *kept} <= listed, "Tasks outside the deleted epic stay on the board.")
        self.assertEqual(self.assert_success(self.call_cli("epic", "list", "--all")[0]), [])
