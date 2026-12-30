"""Epics: Backlog groups of related tasks, their progress, marking them done, and deleting them; and board labels, tagged beside them."""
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

    # case-contract: test_epic_groups_backlog_tasks_and_reports_progress | An epic groups board tasks under a title and can be renamed (in the window from its right-click menu): tasks join it at creation or later, a task added to another epic leaves its first one, and removed tasks stay on the board as ordinary tasks; every task record names its epic. The epic counts its tasks as waiting (Backlog), in progress (In Progress, Waiting Response, Review or Blocked) and done, keeps started and done tasks as members with their statuses (in the window its in progress and done counts list those titles, and a title opens its task), and saves whether it is open across fresh CLI reads (in the window, opening it from its header leaves the Backlog column where it was, and the header's help tag doesn't come back over the counts the click uncovered while the pointer stays on the header). It can be marked done only once every task is done, which takes it off the epic list (epic list --all still shows it); a task of it leaving Done, a task added to it, or reopening it returns it to the list. Blank titles, unknown epics, removing a task that isn't a member, and marking an unfinished or empty epic done are rejected without changing anything.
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

    # case-contract: test_epic_colors_are_distinct_and_recycled | Each new epic takes the next of the palette's 10 colors that no epic on the Backlog holds, so the Backlog's epics all differ (the window tints each epic in its color, and tags a task of it in every column with the epic's name in that color). Marking an epic done frees its color: once the palette has wrapped, the next new epic takes it. An epic returning to the Backlog keeps its color while it is free, and moves to the next free color when a newer epic took it. With every color on the Backlog taken, a new epic repeats the color after the newest epic's. The card plus opens a new task assigned to that epic.
    def test_epic_colors_are_distinct_and_recycled(self):
        palette_size = 10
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

    # case-contract: test_epic_delete_keeps_or_deletes_its_tasks | Deleting an epic keeps its tasks by default: they stay on the board as ordinary tasks with no epic. Deleting it with its Backlog tasks deletes only Backlog members through the task delete path. Fresh CLI reads find In Progress, Review and Done members at their original statuses with no epic, and tasks outside the epic stay. A member given a repeating schedule is off the board, so its epic neither lists nor counts it until the schedule is removed, and deleting the epic with its Backlog tasks keeps it scheduled, with no epic. An epic marked done without its repeating schedule returns to the Backlog, needing a new Mark Done, once that schedule becomes a task again. Deleting an unknown epic is rejected.
    def test_epic_delete_keeps_or_deletes_its_tasks(self):
        kept = [self.create_task(f"Kept task {index}")["id"] for index in range(1, 3)]
        members = [self.create_task(f"{status} member")["id"] for status in ("Backlog", "Review", "Done", "In Progress")]
        bystander = self.create_task("Bystander task")["id"]
        scheduled = self.create_task("Scheduled member")["id"]
        keeping = self.assert_success(self.call_cli("epic", "create", "--title", "Keep my tasks", *sum((["--task", task] for task in kept), []))[0])
        deleting = self.assert_success(self.call_cli("epic", "create", "--title", "Delete my tasks", *sum((["--task", task] for task in [*members, scheduled]), []))[0])
        self.seed_task_status("Review", members[1])
        self.seed_task_status("Done", members[2])
        self.seed_task_status("In Progress", members[3])

        # A member that becomes a repeating schedule leaves the board, and its epic until it is one no more.
        def schedule_member():
            self.assert_success(self.call_cli("schedule", "set", scheduled, "--prompt", "Summarize the day.", "--repeat", "daily",
                                              "--time", "09:00", "--title", "Scheduled member")[0])
        schedule_member()
        epic = self.epic(deleting["id"])
        self.assertEqual({task["id"] for task in epic["tasks"]}, set(members), "An epic doesn't list a repeating schedule.")
        self.assertEqual(epic["progress"], {"waiting": 1, "started": 2, "done": 1})
        listed = {entry["id"]: entry for entry in self.assert_success(self.call_cli("epic", "list")[0])}
        self.assertEqual(listed[deleting["id"]]["progress"], epic["progress"])
        self.assert_success(self.call_cli("schedule", "clear", scheduled)[0])
        self.assertEqual(self.epic(deleting["id"])["progress"]["waiting"], 2, "Removing the schedule returns the task to its epic.")
        schedule_member()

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
        self.assertEqual(result["deletedTaskIDs"], [members[0]])
        self.assertEqual(set(result["ungroupedTaskIDs"]), {*members[1:], scheduled})
        schedules = self.assert_success(self.call_cli("schedule", "list")[0])["tasks"]
        self.assertEqual([(task["id"], task.get("epicID")) for task in schedules], [(scheduled, None)],
                         "Deleting the Backlog tasks keeps the repeating schedule.")
        self.assert_failure(self.call_cli("epic", "get", deleting["id"], expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("task", "get", members[0], expected_status=3)[0], "not_found")
        for task_id, status in zip(members[1:], ["Review", "Done", "In Progress"]):
            task = self.assert_success(self.call_cli("task", "get", task_id)[0])
            self.assertEqual(task["status"], status)
            self.assertIsNone(task.get("epicID"))
        listed = {task["id"] for task in self.assert_success(self.call_cli("task", "list")[0])["tasks"]}
        self.assertTrue({bystander, *kept} <= listed, "Tasks outside the deleted epic stay on the board.")
        self.assertEqual(self.assert_success(self.call_cli("epic", "list", "--all")[0]), [])

        # An epic can be marked done without its repeating schedule. The schedule becoming a task
        # again, by its removal or by running only once, is work again: it needs a new Mark Done.
        self.assert_success(self.call_cli("schedule", "clear", scheduled)[0])
        finished = self.assert_success(self.call_cli("epic", "create", "--title", "Finish without it", "--task", kept[0], "--task", scheduled)[0])["id"]
        self.seed_task_status("Done", kept[0])
        tomorrow = self.schedule_iso(datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=1))
        for become_a_task in (["schedule", "clear", scheduled], ["schedule", "set", scheduled, "--prompt", "Summarize the day.", "--once", tomorrow]):
            schedule_member()
            self.assertIsNotNone(self.assert_success(self.call_cli("epic", "done", finished)[0])["completedAt"])
            self.assert_success(self.call_cli(*become_a_task)[0])
            self.assertEqual(self.epic(finished)["progress"], {"waiting": 1, "started": 0, "done": 1})
            self.seed_task_status("Done", scheduled)
            again = self.epic(finished)
            self.assertEqual((again["progress"]["done"], again.get("completedAt")), (2, None), "Finishing the returned task doesn't mark its epic done by itself.")
            self.seed_task_status("Backlog", scheduled)

    def label_ids(self, task_id):
        return self.assert_success(self.call_cli("task", "get", task_id)[0])["labelIDs"]

    def label(self, label_id):
        return self.assert_success(self.call_cli("label", "get", label_id)[0])

    # case-contract: test_task_labels_tag_cards_beside_their_epic | Labels belong to the board, like epics: label create makes one, trimmed, with its own color, optionally on tasks, and label add and label remove put it on any task or take it off, a task keeping its labels in the order they were added and adding one it has being skipped; every task record (task get and task list) lists its label IDs across fresh CLI reads, an empty list for a task with none, and label get lists the label's tasks. In the window, Labels in a card's right-click menu lists every board label with its task count, creates a new label on the task from its field (by Create or Return), and puts an existing label on another task or takes it off by its row; the card's menu names its items Add to Epic, Labels, Rename, Token Stats and Delete, none ending in an ellipsis; each card shows its labels as tags in the label's color on its epic tag's row, to the right of the epic's tag, or on their own for a task with no epic, so two tasks with one label show the same tag in the same color, and renaming the epic renames its tag on the card while the labels stay to its right (the task keeping its epic and labels across fresh CLI reads). Taking a label off its last task, by label remove or by its row, deletes the label, so the board keeps no empty label. Blank, overlong and duplicate names (in any letter case), taking a label off a task that lacks it, and unknown labels and tasks are rejected without changing anything.
    def test_task_labels_tag_cards_beside_their_epic(self):
        labeled = self.create_task("Labeled task")["id"]
        other = self.create_task("Other task")["id"]
        plain = self.create_task("Plain task")["id"]
        label_epic = self.assert_success(self.call_cli("epic", "create", "--title", "Label epic", "--task", labeled)[0])["id"]
        self.assertEqual(self.label_ids(labeled), [], "A task starts with no labels.")
        self.assertEqual(self.assert_success(self.call_cli("label", "list")[0]), [], "The board starts with no labels.")

        bug = self.assert_success(self.call_cli("label", "create", "--name", "  Bug ", "--task", labeled)[0])
        self.assertEqual(bug["name"], "Bug", "A label's name is trimmed.")
        self.assertEqual([task["id"] for task in bug["tasks"]], [labeled], "label create can put the label on tasks.")
        frontend = self.assert_success(self.call_cli("label", "create", "--name", "frontend")[0])
        self.assertEqual(frontend["tasks"], [], "A label can start on no task.")
        self.assertNotEqual(frontend["color"], bug["color"], "Each label has its own color.")

        added = self.assert_success(self.call_cli("label", "add", frontend["id"], "--task", labeled, "--task", other)[0])
        self.assertEqual({task["id"] for task in added["tasks"]}, {labeled, other}, "One label goes on any task.")
        self.assertEqual(added["color"], frontend["color"], "Tagging tasks keeps the label's color.")
        self.assertEqual({task["id"] for task in self.label(frontend["id"])["tasks"]}, {labeled, other}, "label get lists the label's tasks.")
        self.assertEqual(self.label_ids(labeled), [bug["id"], frontend["id"]], "A task keeps its labels in the order they were added.")
        self.assert_success(self.call_cli("label", "add", bug["id"], "--task", labeled)[0])
        self.assertEqual(self.label_ids(labeled), [bug["id"], frontend["id"]], "Adding a label the task has is skipped.")
        self.assertEqual(self.label_ids(other), [frontend["id"]], "Labels are saved across fresh CLI reads.")
        listed = {task["id"]: task for task in self.assert_success(self.call_cli("task", "list")[0])["tasks"]}
        self.assertEqual(listed[labeled]["labelIDs"], [bug["id"], frontend["id"]])
        self.assertEqual(listed[plain]["labelIDs"], [])
        self.assertIsNotNone(listed[labeled].get("epicID"), "Labels sit beside the task's epic, not in place of it.")
        renamed = self.assert_success(self.call_cli("epic", "rename", label_epic, "--title", "Renamed label epic")[0])
        self.assertEqual(renamed["title"], "Renamed label epic")
        self.assertEqual(self.epic(label_epic)["title"], "Renamed label epic", "Renaming the epic is saved across fresh CLI reads.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", labeled)[0])["epicID"], label_epic, "A renamed epic keeps its tasks.")
        self.assertEqual(self.label_ids(labeled), [bug["id"], frontend["id"]], "Renaming the epic leaves the task's labels.")
        labels = self.assert_success(self.call_cli("label", "list")[0])
        self.assertEqual([label["name"] for label in labels], ["Bug", "frontend"], "label list orders labels by name.")
        self.assertEqual([len(label["tasks"]) for label in labels], [1, 2])

        self.assert_failure(self.call_cli("label", "create", "--name", "  ", expected_status=2)[0], "invalid_argument")
        self.assert_failure(self.call_cli("label", "create", "--name", "x" * 41, expected_status=2)[0], "invalid_argument")
        duplicate, _ = self.call_cli("label", "create", "--name", "BUG", "--task", plain, expected_status=2)
        self.assert_failure(duplicate, "invalid_argument")
        self.assertIn("Bug", duplicate["error"]["message"], "A duplicate name names the label it clashes with.")
        lacking, _ = self.call_cli("label", "remove", bug["id"], "--task", labeled, "--task", other, expected_status=2)
        self.assert_failure(lacking, "invalid_argument")
        self.assertIn(other, lacking["error"]["message"])
        self.assert_failure(self.call_cli("label", "add", str(uuid.uuid4()), "--task", plain, expected_status=3)[0], "not_found")
        self.assert_failure(self.call_cli("label", "add", bug["id"], "--task", str(uuid.uuid4()), expected_status=3)[0], "not_found")
        self.assertEqual(len(self.assert_success(self.call_cli("label", "list")[0])), 2, "Rejected creates add no label.")
        self.assertEqual(self.label_ids(labeled), [bug["id"], frontend["id"]], "Rejected changes leave the labels as they were.")
        self.assertEqual(self.label_ids(plain), [])

        removed = self.assert_success(self.call_cli("label", "remove", frontend["id"], "--task", labeled)[0])
        self.assertEqual([task["id"] for task in removed["tasks"]], [other], "Taking a label off one task leaves it on the others.")
        self.assertEqual(self.label_ids(labeled), [bug["id"]])
        self.assertEqual([task["id"] for task in self.label(frontend["id"])["tasks"]], [other], "label get follows the change.")
        self.assertNotIn("deleted", removed, "A label left on other tasks stays.")
        emptied = self.assert_success(self.call_cli("label", "remove", frontend["id"], "--task", other)[0])
        self.assertEqual((emptied["tasks"], emptied.get("deleted")), ([], True), "Taking a label off its last task deletes it.")
        self.assertEqual(self.label_ids(other), [])
        self.assert_failure(self.call_cli("label", "get", frontend["id"], expected_status=3)[0], "not_found")
        self.assertEqual([label["name"] for label in self.assert_success(self.call_cli("label", "list")[0])], ["Bug"], "The board keeps no empty label.")

    # case-contract: test_labels_keep_board_wide_colors_and_names | Each new label takes the next of the label palette's colors, so labels differ until the palette runs out and then repeat in order, and a label keeps its color across fresh reads. Renaming a label renames it on every task it tags and keeps its color; renaming it to another label's name is rejected. Deleting a label takes it off every task it tagged, leaving the tasks and their other labels, and the window's cards follow each change; deleting an unknown label is rejected. Deleting a task deletes the labels no other task carries and leaves the ones it shares.
    def test_labels_keep_board_wide_colors_and_names(self):
        palette_size = 10
        first, second = (self.create_task(f"Tagged task {index}")["id"] for index in (1, 2))
        labels = [self.assert_success(self.call_cli("label", "create", "--name", "tests", "--task", first, "--task", second)[0])]
        labels.append(self.assert_success(self.call_cli("label", "create", "--name", "docs", "--task", first)[0]))
        for index in range(3, palette_size + 1):
            labels.append(self.assert_success(self.call_cli("label", "create", "--name", f"Label {index}")[0]))
        self.assertEqual([label["colorIndex"] for label in labels], list(range(palette_size)), "Each new label takes the next color.")
        colors = [label["color"] for label in labels]
        self.assertEqual(len(set(colors)), palette_size, "Labels all differ until the palette runs out.")
        for color in colors:
            self.assertRegex(color, r"^#[0-9A-F]{6}$")
        repeated = self.assert_success(self.call_cli("label", "create", "--name", "Label 11")[0])
        self.assertEqual((repeated["colorIndex"], repeated["color"]), (0, colors[0]), "With every color taken, colors repeat in order.")
        self.assertEqual(self.label(labels[0]["id"])["color"], colors[0], "A label keeps its color across fresh reads.")

        renamed = self.assert_success(self.call_cli("label", "rename", labels[0]["id"], "--name", " unit tests ")[0])
        self.assertEqual((renamed["name"], renamed["color"]), ("unit tests", colors[0]), "Renaming keeps the label's color.")
        self.assertEqual({task["id"] for task in renamed["tasks"]}, {first, second}, "Renaming keeps the label on its tasks.")
        self.assert_failure(self.call_cli("label", "rename", labels[0]["id"], "--name", "DOCS", expected_status=2)[0], "invalid_argument")
        self.assertEqual(self.label(labels[0]["id"])["name"], "unit tests", "A rejected rename leaves the name.")
        self.assert_success(self.call_cli("label", "rename", labels[1]["id"], "--name", "Docs")[0])

        deleted = self.assert_success(self.call_cli("label", "delete", labels[0]["id"])[0])
        self.assertEqual(set(deleted["untaggedTaskIDs"]), {first, second})
        self.assertEqual(self.label_ids(first), [labels[1]["id"]], "Deleting a label leaves the task's other labels.")
        self.assertEqual(self.label_ids(second), [])
        self.assertEqual(self.assert_success(self.call_cli("task", "get", second)[0])["title"], "Tagged task 2", "Deleting a label keeps its tasks.")
        self.assertNotIn(labels[0]["id"], [label["id"] for label in self.assert_success(self.call_cli("label", "list")[0])])
        self.assert_failure(self.call_cli("label", "delete", labels[0]["id"], expected_status=3)[0], "not_found")

        shared = labels[2]["id"]
        self.assert_success(self.call_cli("label", "add", shared, "--task", first, "--task", second)[0])
        self.assertTrue(self.assert_success(self.call_cli("task", "delete", first)[0])["deleted"])
        remaining = {label["id"]: label for label in self.assert_success(self.call_cli("label", "list")[0])}
        self.assertNotIn(labels[1]["id"], remaining, "Deleting a task deletes the labels no other task carries.")
        self.assertEqual([task["id"] for task in remaining[shared]["tasks"]], [second], "A label the task shared stays on the others.")
        self.assertEqual(self.label_ids(second), [shared])
