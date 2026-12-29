import Foundation

extension LinuxUIFixture {
    /// Clicks an epic's count button with the pointer already resting on it: GTK drops a click
    /// that arrives together with the pointer's first move onto a count in a just-opened epic.
    func clickEpicCount(_ count: AccessibleElement) throws {
        try hover(count)
        Thread.sleep(forTimeInterval: 0.3)
        try click(count)
    }

    /// A CLI call whose result is a list, such as `epic list`.
    func cliList(_ arguments: [String]) throws -> [[String: Any]] {
        try unwrap(try cliEnvelope(arguments)["result"] as? [[String: Any]], "\(arguments) returned no list")
    }

    // case-contract: test_epic_groups_backlog_tasks_and_reports_progress | An epic groups board tasks under a title and can be renamed (in the window from its right-click menu): tasks join it at creation or later, a task added to another epic leaves its first one, and removed tasks stay on the board as ordinary tasks; every task record names its epic. The epic counts its tasks as waiting (Backlog), in progress (In Progress, Waiting Response, Review or Blocked) and done, keeps started and done tasks as members with their statuses (in the window its in progress and done counts list those titles, and a title opens its task), and saves whether it is open across fresh CLI reads (in the window, opening it from its header leaves the Backlog column where it was, and the header's help tag doesn't come back over the counts the click uncovered while the pointer stays on the header). It can be marked done only once every task is done, which takes it off the epic list (epic list --all still shows it); a task of it leaving Done, a task added to it, or reopening it returns it to the list. Blank titles, unknown epics, removing a task that isn't a member, and marking an unfinished or empty epic done are rejected without changing anything.
    func test_epic_groups_backlog_tasks_and_reports_progress() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        let titles = ["Design welcome screen", "Add sample repository picker", "Write first-run tips", "Audit onboarding flow"]
        let ids = try titles.map { try createTask($0) }
        let blank = try cliEnvelope(["epic", "create", "--title", " "], status: 2)
        try assert((blank["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "A blank epic title should be rejected")
        let epicID = try unwrap(try cli(["epic", "create", "--title", "Onboarding", "--task", ids[0], "--task", ids[1], "--task", ids[2]])["id"] as? String, "epic id")
        func isInsideEpic(_ index: Int) throws -> Bool { try !queryInside("epic-tasks-\(epicID)", id: "task-card-\(ids[index])").isEmpty }
        func errorCode(_ arguments: [String], status: Int32) throws -> String? {
            (try cliEnvelope(arguments, status: status)["error"] as? [String: Any])?["code"] as? String
        }

        // Closed, the epic is just its title: its tasks' cards and its progress header stay inside it.
        _ = try waitFor("epic-toggle-\(epicID)") { $0.name == "Onboarding, 3 tasks" }
        _ = try waitFor("epic-title-\(epicID)") { $0.label == "Onboarding" }
        try assert(try query("epic-progress-\(epicID)") == nil, "A closed epic shows no progress header")
        try assert(try query("epic-waiting-\(epicID)") == nil, "The counts are inside the open epic only")
        try assert(try query("epic-actions-\(epicID)") == nil, "The epic has no actions button; its menu is the right-click menu")
        let tileTexts = try queryInside("epic-\(epicID)", role: "label").map(\.label)
        try assert(!tileTexts.contains { $0 == "EPIC" || $0.hasSuffix("tasks") }, "The closed tile shows no EPIC label and no task counter: \(tileTexts)")
        for id in ids.prefix(3) { try assert(try query("task-card-\(id)") == nil, "A closed epic hides its waiting tasks") }
        _ = try waitFor("task-card-\(ids[3])") { $0.name == titles[3] }

        // Renamed from its right-click menu, like any card.
        try click(waitFor("epic-card-\(epicID)"), button: 3)
        try click(waitFor("rename-epic-menu-item-\(epicID)"))
        try click(waitFor("rename-task-title-field"))
        try keys("ctrl+a")
        _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "Onboarding revamp"])
        _ = try waitFor("rename-task-title-field") { $0.text == "Onboarding revamp" }
        try click(waitFor("save-task-rename-button") { $0.enabled })
        _ = try waitFor("epic-toggle-\(epicID)") { $0.name == "Onboarding revamp, 3 tasks" }
        try assert(try cli(["epic", "get", epicID])["title"] as? String == "Onboarding revamp", "The rename is saved")

        try seedTaskStatus("In Progress", taskIDs: [ids[0]])
        try seedTaskStatus("Blocked", taskIDs: [ids[1]])
        _ = try revealOnBoard("task-card-\(ids[0])")
        _ = try revealOnBoard("task-card-\(ids[1])")
        _ = try waitFor("task-epic-tag-\(ids[1])") { $0.name == "Epic: Onboarding revamp" }
        try assert(try query("epic-mark-done-\(epicID)") == nil, "An unfinished epic can't be marked done")
        try assert(try errorCode(["epic", "done", epicID], status: 1) == "invalid_transition", "An unfinished epic can't be marked done through the CLI")
        try attach("closed-epic")
        try attach("closed-epic-detail", elementID: "epic-\(epicID)")

        // The header opens the epic, and the choice is saved: its progress header counts the
        // started tasks as in progress, over its waiting task's card.
        let backlogLeft = try waitFor("column-backlog").left
        try click(waitFor("epic-toggle-\(epicID)"))
        try waitUntil(timeout: .seconds(5), "Opening the epic shows its waiting task inside it") { try isInsideEpic(2) }
        try assert(abs(try waitFor("column-backlog").left - backlogLeft) <= 1, "Opening the epic leaves the Backlog column where it was.")
        // The pointer rests on the header: its help tag, hidden by the click, stays away from the counts below it.
        Thread.sleep(forTimeInterval: 2.5)
        try assert(try visibleTooltipWindow(near: waitFor("epic-toggle-\(epicID)")) == nil, "The header's help tag doesn't come back over the epic's counts after the click.")
        _ = try waitFor("epic-toggle-\(epicID)") { $0.value == "Expanded" }
        try waitUntil(timeout: .seconds(5), "Opening the epic is saved") { try cli(["epic", "get", epicID])["isExpanded"] as? Bool == true }
        _ = try waitFor("epic-progress-\(epicID)")
        try assert(try query("task-epic-tag-\(ids[2])") == nil, "A card inside its own epic carries no epic tag")
        _ = try waitFor("epic-started-\(epicID)") { $0.name == "2 in progress" }
        _ = try waitFor("epic-waiting-\(epicID)") { $0.name == "1 waiting" }
        let done = try waitFor("epic-done-\(epicID)") { $0.name == "0 done" }
        try assert(!done.enabled, "With no done task there is nothing to list")
        try attach("open-epic")
        try attach("open-epic-detail", elementID: "epic-\(epicID)")

        // Waiting closes the open epic, and that is saved too; the header opens it again.
        try clickEpicCount(waitFor("epic-waiting-\(epicID)"))
        try waitForAbsence("epic-tasks-\(epicID)")
        try waitForAbsence("task-card-\(ids[2])")
        try waitForAbsence("epic-waiting-\(epicID)")
        try waitUntil(timeout: .seconds(5), "Closing the epic is saved") { try cli(["epic", "get", epicID])["isExpanded"] as? Bool == false }
        try click(waitFor("epic-toggle-\(epicID)"))
        try waitUntil(timeout: .seconds(5), "The epic opens again") { try isInsideEpic(2) }

        // In progress lists the started tasks' titles, and a title opens its task.
        try clickEpicCount(waitFor("epic-started-\(epicID)"))
        _ = try waitFor("epic-list-title") { $0.label == "In progress" }
        _ = try waitFor("epic-list-row-\(ids[0])")
        _ = try waitFor("epic-list-row-\(ids[1])")
        try assert(try query("epic-list-row-\(ids[2])") == nil, "A waiting task isn't in progress")
        try attach("epic-in-progress-list")
        try click(waitFor("epic-list-close"))
        try waitForAbsence("epic-list-started")
        try clickEpicCount(waitFor("epic-started-\(epicID)"))
        try click(waitFor("epic-list-row-\(ids[1])"))
        try waitForAbsence("epic-list-started")
        _ = try waitFor("task-view-title") { $0.text == titles[1] }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("epic-\(epicID)")

        // Add to Epic: into another epic, which takes the task out of this one; out of an epic; into a new epic.
        let other = try unwrap(try cli(["epic", "create", "--title", "Polish"])["id"] as? String, "other epic id")
        _ = try waitFor("epic-\(other)")
        try click(waitFor("task-card-\(ids[2])"), button: 3)
        try click(waitFor("move-task-to-epic-menu-item"))
        _ = try waitFor("epic-picker")
        _ = try waitFor("epic-picker-title") { $0.text == "Add to Epic" || $0.name == "Add to Epic" }
        try assert(!(try waitFor("epic-picker-choice-\(epicID)")).enabled, "The task's own epic can't be chosen again")
        try attach("epic-picker")
        try click(waitFor("epic-picker-choice-\(other)"))
        try waitUntil(timeout: .seconds(5), "Choosing another epic moves the task into it") { try cli(["task", "get", ids[2]])["epicID"] as? String == other }
        _ = try waitFor("epic-toggle-\(epicID)") { $0.name == "Onboarding revamp, 2 tasks" }
        _ = try waitFor("epic-toggle-\(other)") { $0.name == "Polish, 1 task" }
        try assert(!(try isInsideEpic(2)), "The moved task is no longer inside its first epic")
        try waitForAbsence("task-card-\(ids[2])")
        _ = try cli(["epic", "add", epicID, "--task", ids[2], "--task", ids[3]])
        try waitUntil(timeout: .seconds(5), "Both tasks show inside the open epic") { try isInsideEpic(2) && isInsideEpic(3) }
        try click(waitFor("task-card-\(ids[3])"), button: 3)
        try click(waitFor("move-task-to-epic-menu-item"))
        try click(waitFor("epic-picker-remove"))
        try waitUntil(timeout: .seconds(5), "Remove from Epic takes the task out") { try cli(["task", "get", ids[3]])["epicID"] as? String == nil }
        _ = try waitFor("epic-toggle-\(epicID)") { $0.name == "Onboarding revamp, 3 tasks" }
        try waitUntil(timeout: .seconds(5), "The removed task is a loose Backlog card again") { try !isInsideEpic(3) && query("task-card-\(ids[3])") != nil }
        try assert(try errorCode(["epic", "remove", epicID, "--task", ids[3]], status: 2) == "invalid_argument", "Removing a task that isn't a member is rejected")
        try assert(try errorCode(["epic", "get", UUID().uuidString], status: 3) == "not_found", "An unknown epic is rejected")
        try assert(try errorCode(["epic", "done", other], status: 1) == "invalid_transition", "An empty epic can't be marked done")
        try click(waitFor("task-card-\(ids[3])"), button: 3)
        try click(waitFor("move-task-to-epic-menu-item"))
        try click(waitFor("epic-picker-new-title"))
        _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "Side project"])
        _ = try waitFor("epic-picker-new-title") { $0.text == "Side project" }
        try click(waitFor("epic-picker-create") { $0.enabled })
        var sideProject: [String: Any]?
        try waitUntil(timeout: .seconds(5), "Create makes a new epic with the task in it") {
            sideProject = try cliList(["epic", "list"]).first { $0["title"] as? String == "Side project" }
            return sideProject != nil
        }
        let created = try unwrap(sideProject, "Side project")
        try assert((created["tasks"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [ids[3]], "The new epic holds the task")
        _ = try waitFor("epic-\(try unwrap(created["id"] as? String, "new epic id"))")
        try waitForAbsence("task-card-\(ids[3])")

        // Every task done: the green check marks the epic done, which takes it off the Backlog.
        try seedTaskStatus("Done", taskIDs: Array(ids.prefix(3)))
        _ = try waitFor("epic-mark-done-\(epicID)", timeout: .seconds(10))
        _ = try waitFor("epic-finished-\(epicID)") { $0.label == "All 3 tasks done" }
        try clickEpicCount(waitFor("epic-done-\(epicID)") { $0.enabled })
        _ = try waitFor("epic-list-title") { $0.label == "Done" }
        for id in ids.prefix(3) { _ = try waitFor("epic-list-row-\(id)") }
        try attach("epic-done-list")
        try click(waitFor("epic-list-close"))
        try waitForAbsence("epic-list-done")
        try attach("finished-epic", elementID: "epic-\(epicID)")
        try click(waitFor("epic-toggle-\(epicID)"))
        try waitForAbsence("epic-tasks-\(epicID)")
        _ = try waitFor("epic-toggle-\(epicID)") { $0.value == "Collapsed" }
        _ = try waitFor("epic-mark-done-\(epicID)")
        try waitUntil(timeout: .seconds(5), "Closing the epic from its header is saved") { try cli(["epic", "get", epicID])["isExpanded"] as? Bool == false }
        try click(waitFor("epic-mark-done-\(epicID)"))
        try waitForAbsence("epic-\(epicID)")
        try assert(try cli(["epic", "get", epicID])["completedAt"] != nil, "Marking the epic done is saved")
        try assert(try errorCode(["epic", "done", epicID], status: 1) == "invalid_transition", "A done epic can't be marked done again")
        try assert(try cliList(["epic", "list", "--all"]).contains { $0["id"] as? String == epicID }, "epic list --all still shows the done epic")

        // A follow-up on a done task brings the epic back; finishing the task again shows the
        // check, and the epic stays until it is marked done again.
        try click(waitFor("done-archive-button"))
        try click(waitFor("done-archive-task-\(ids[1])", timeout: .seconds(10)), atX: 0.5, y: 0.5)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: titles[1], prompt: "One more fix.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("epic-\(epicID)", timeout: .seconds(10))
        try assert(try cli(["epic", "get", epicID])["completedAt"] == nil, "A task leaving Done returns its epic to the Backlog")
        _ = try waitFor("epic-toggle-\(epicID)") { $0.value == "Collapsed" }
        try click(waitFor("epic-toggle-\(epicID)"))
        _ = try waitFor("epic-started-\(epicID)", timeout: .seconds(10)) { $0.name == "1 in progress" }
        _ = try waitFor("epic-done-\(epicID)") { $0.name == "2 done" }
        try moveTaskToDone(taskID: ids[1])
        let checkAgain = try waitFor("epic-mark-done-\(epicID)", timeout: .seconds(10))
        try assert(try cli(["epic", "get", epicID])["completedAt"] == nil, "Finishing the task again doesn't mark the epic done by itself")
        try click(checkAgain)
        try waitForAbsence("epic-\(epicID)")
        _ = try cli(["epic", "reopen", epicID])
        _ = try waitFor("epic-\(epicID)", timeout: .seconds(10))
    }

    // case-contract: test_epic_colors_are_distinct_and_recycled | Each new epic takes the next of the palette's 10 colors that no epic on the Backlog holds, so the Backlog's epics all differ (the window tints each epic in its color, and tags a task of it in every column with the epic's name in that color). Marking an epic done frees its color: once the palette has wrapped, the next new epic takes it. An epic returning to the Backlog keeps its color while it is free, and moves to the next free color when a newer epic took it. With every color on the Backlog taken, a new epic repeats the color after the newest epic's.
    func test_epic_colors_are_distinct_and_recycled() throws {
        try launchApp()
        let ids = try ["Colored task one", "Colored task two", "Colored task three"].map { try createTask($0) }
        var epics = [
            try cli(["epic", "create", "--title", "Epic 1", "--task", ids[0]]),
            try cli(["epic", "create", "--title", "Epic 2", "--task", ids[1]]),
        ]
        for index in 3...10 { epics.append(try cli(["epic", "create", "--title", "Epic \(index)"])) }
        try assert(epics.compactMap { $0["colorIndex"] as? Int } == Array(0..<10), "Each new epic takes the next color")
        let colors = epics.compactMap { $0["color"] as? String }
        try assert(Set(colors).count == 10, "The Backlog's epics all have different colors")
        let epicIDs = try epics.map { try unwrap($0["id"] as? String, "epic id") }

        // The window tints each epic in its own color, and tags its started task with it.
        // Ten epics make the board's accessibility tree slow to read, so the first read waits longer.
        for index in 0..<3 { _ = try waitFor("epic-card-\(epicIDs[index])", timeout: .seconds(30)) { $0.value == colors[index] } }
        try seedTaskStatus("In Progress", taskIDs: [ids[0]])
        _ = try revealOnBoard("task-card-\(ids[0])")
        _ = try waitFor("task-epic-tag-\(ids[0])", timeout: .seconds(10)) { $0.name == "Epic: Epic 1" && $0.value == colors[0] }
        try attach("epic-colors")
        try attach("epic-color-detail", elementID: "epic-\(epicIDs[0])")

        // Marking Epic 2 done with its check frees its color, which the next new epic takes.
        try seedTaskStatus("Done", taskIDs: [ids[1]])
        try click(waitFor("epic-mark-done-\(epicIDs[1])", timeout: .seconds(10)))
        try waitForAbsence("epic-\(epicIDs[1])")
        try waitUntil(timeout: .seconds(20), "Marking the epic done is saved") { try cli(["epic", "get", epicIDs[1]])["completedAt"] != nil }
        let recycled = try cli(["epic", "create", "--title", "Recycled", "--task", ids[2]])
        try assert(recycled["colorIndex"] as? Int == 1, "A done epic's color goes to the next new epic")
        try seedTaskStatus("In Progress", taskIDs: [ids[2]])
        _ = try revealOnBoard("task-card-\(ids[2])")
        _ = try waitFor("task-epic-tag-\(ids[2])", timeout: .seconds(10)) { $0.name == "Epic: Recycled" && $0.value == colors[1] }
        _ = try revealOnBoard("epic-card-\(try unwrap(recycled["id"] as? String, "recycled epic id"))")
        _ = try waitFor("epic-card-\(try unwrap(recycled["id"] as? String, "recycled epic id"))") { $0.value == colors[1] }
        try assert(try query("empty-state-backlog") == nil, "A Backlog of epics with no waiting task isn't empty")

        // Epic 2 returns while Recycled holds its color, so it moves to the next free one: Epic 6's, deleted.
        _ = try cli(["epic", "delete", epicIDs[5]])
        try assert(try cli(["epic", "reopen", epicIDs[1]])["colorIndex"] as? Int == 5, "A returning epic whose color was taken moves to the next free color")
        _ = try waitFor("epic-card-\(epicIDs[1])", timeout: .seconds(10)) { $0.value == colors[5] }
        try assert(Set(try cliList(["epic", "list"]).compactMap { $0["color"] as? String }).count == 10, "The Backlog's epics still all differ")

        // Epic 1 returns with its own color while nobody took it.
        try seedTaskStatus("Done", taskIDs: [ids[0]])
        try click(waitFor("epic-mark-done-\(epicIDs[0])", timeout: .seconds(10)))
        try waitForAbsence("epic-\(epicIDs[0])")
        try waitUntil(timeout: .seconds(20), "Marking the epic done is saved") { try cli(["epic", "get", epicIDs[0]])["completedAt"] != nil }
        try assert(try cli(["epic", "reopen", epicIDs[0]])["colorIndex"] as? Int == 0, "A returning epic keeps its free color")
        _ = try waitFor("epic-card-\(epicIDs[0])", timeout: .seconds(10)) { $0.value == colors[0] }

        // Every color is taken, so a new epic repeats the one after the newest epic's (Recycled's).
        try assert(try cli(["epic", "create", "--title", "Crowded"])["colorIndex"] as? Int == 2, "With every color taken, a new epic repeats the next one")
    }

    // case-contract: test_epic_delete_keeps_or_deletes_its_tasks | Deleting an epic keeps its tasks by default: they stay on the board as ordinary tasks with no epic. Deleting it with its Backlog tasks deletes only Backlog members through the task delete path. Fresh CLI reads find In Progress, Review and Done members at their original statuses with no epic, and tasks outside the epic stay. A member given a repeating schedule is off the board, so its epic neither lists nor counts it until the schedule is removed, and deleting the epic with its Backlog tasks keeps it scheduled, with no epic. An epic marked done without its repeating schedule returns to the Backlog, needing a new Mark Done, once that schedule becomes a task again. Deleting an unknown epic is rejected.
    func test_epic_delete_keeps_or_deletes_its_tasks() throws {
        try launchApp()
        let kept = try ["Kept task one", "Kept task two"].map { try createTask($0) }
        let members = try ["Backlog member", "Review member", "Done member", "In Progress member"].map { try createTask($0) }
        let bystander = try createTask("Bystander task")
        let keeping = try unwrap(try cli(["epic", "create", "--title", "Keep my tasks", "--task", kept[0], "--task", kept[1]])["id"] as? String, "epic id")
        let deleting = try unwrap(try cli(["epic", "create", "--title", "Delete my tasks", "--task", members[0], "--task", members[1], "--task", members[2], "--task", members[3]])["id"] as? String, "epic id")
        try seedTaskStatus("Review", taskIDs: [members[1]])
        try seedTaskStatus("Done", taskIDs: [members[2]])
        try seedTaskStatus("In Progress", taskIDs: [members[3]])
        try click(waitFor("epic-toggle-\(deleting)", timeout: .seconds(10)))
        _ = try waitFor("epic-done-\(deleting)", timeout: .seconds(10)) { $0.name == "1 done" }
        try click(waitFor("epic-toggle-\(deleting)"))
        try waitForAbsence("epic-tasks-\(deleting)")
        _ = try revealOnBoard("task-card-\(members[1])")
        let unknown = try cliEnvelope(["epic", "delete", UUID().uuidString], status: 3)
        try assert((unknown["error"] as? [String: Any])?["code"] as? String == "not_found", "Deleting an unknown epic should be rejected")

        // Cancel leaves everything as it was.
        try click(waitFor("epic-card-\(keeping)"), button: 3)
        try click(waitFor("delete-epic-menu-item-\(keeping)"))
        _ = try waitFor("confirm-delete-epic-keep-tasks-button", timeout: .seconds(5))
        _ = try waitFor("confirm-delete-epic-and-tasks-button")
        try clickDialogButton("cancel-delete-epic-button", title: "Cancel")
        _ = try waitFor("epic-\(keeping)")
        try assert(try cli(["epic", "get", keeping])["id"] as? String == keeping, "Cancel keeps the epic")

        // Keep Tasks: the epic goes and its tasks are ordinary Backlog cards.
        try click(waitFor("epic-card-\(keeping)"), button: 3)
        try click(waitFor("delete-epic-menu-item-\(keeping)"))
        try clickDialogButton("confirm-delete-epic-keep-tasks-button", title: "Keep Tasks")
        try waitForAbsence("epic-\(keeping)")
        for id in kept {
            _ = try waitFor("task-card-\(id)")
            try assert(try cli(["task", "get", id])["epicID"] as? String == nil, "A kept task has no epic")
        }
        let gone = try cliEnvelope(["epic", "get", keeping], status: 3)
        try assert((gone["error"] as? [String: Any])?["code"] as? String == "not_found", "The deleted epic is gone")

        try click(waitFor("epic-card-\(deleting)"), button: 3)
        try click(waitFor("delete-epic-menu-item-\(deleting)"))
        let deleteBacklog = try waitFor("confirm-delete-epic-and-tasks-button")
        try assert(deleteBacklog.name == "Delete Epic and Backlog Tasks", "The action names the tasks it deletes")
        try attach("delete-epic-dialog")
        try clickDialogButton("confirm-delete-epic-and-tasks-button", title: "Delete Epic and Backlog Tasks")
        try waitForAbsence("epic-\(deleting)")
        let goneEpic = try cliEnvelope(["epic", "get", deleting], status: 3)
        try assert((goneEpic["error"] as? [String: Any])?["code"] as? String == "not_found", "The deleted epic is gone")
        let missing = try cliEnvelope(["task", "get", members[0]], status: 3)
        try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "The Backlog member is gone")
        try waitForAbsence("task-card-\(members[0])")
        try assertTaskVisible("In Progress member", inColumn: "In Progress")
        try assertTaskVisible("Review member", inColumn: "Review")
        for (id, status) in zip(members.dropFirst(), ["Review", "Done", "In Progress"]) {
            let task = try cli(["task", "get", id])
            try assert(task["status"] as? String == status, "A surviving member keeps its status")
            try assert(task["epicID"] as? String == nil, "A surviving member has no epic")
        }
        _ = try waitFor("task-card-\(bystander)")
        _ = try revealOnBoard("task-card-\(members[1])")
        try attach("board-after-epic-deletes")
    }
    /// The board's labels by name, from `label list`.
    func labelsByName() throws -> [String: [String: Any]] {
        let labels = try cliEnvelope(["label", "list"])["result"] as? [[String: Any]] ?? []
        return Dictionary(labels.compactMap { label in (label["name"] as? String).map { ($0, label) } }, uniquingKeysWith: { first, _ in first })
    }

    func labelIDs(_ id: String) throws -> [String]? { try cli(["task", "get", id])["labelIDs"] as? [String] }

    func errorCode(_ arguments: [String], status: Int32) throws -> String? {
        (try cliEnvelope(arguments, status: status)["error"] as? [String: Any])?["code"] as? String
    }

    // case-contract: test_task_labels_tag_cards_beside_their_epic | Labels belong to the board, like epics: label create makes one, trimmed, with its own color, optionally on tasks, and label add and label remove put it on any task or take it off, a task keeping its labels in the order they were added and adding one it has being skipped; every task record (task get and task list) lists its label IDs across fresh CLI reads, an empty list for a task with none, and label get lists the label's tasks. In the window, Labels in a card's right-click menu lists every board label with its task count, creates a new label on the task from its field (by Create or Return), and puts an existing label on another task or takes it off by its row; the card's menu names its items Add to Epic, Labels, Rename, Token Stats and Delete, none ending in an ellipsis; each card shows its labels as tags in the label's color on its epic tag's row, to the right of the epic's tag, or on their own for a task with no epic, so two tasks with one label show the same tag in the same color, and renaming the epic renames its tag on the card while the labels stay to its right (the task keeping its epic and labels across fresh CLI reads). Taking a label off its last task, by label remove or by its row, deletes the label, so the board keeps no empty label. Blank, overlong and duplicate names (in any letter case), taking a label off a task that lacks it, and unknown labels and tasks are rejected without changing anything.
    func test_task_labels_tag_cards_beside_their_epic() throws {
        try launchApp()
        let labeled = try createTask("Labeled task")
        let other = try createTask("Other task")
        let plain = try createTask("Plain task")
        func labelID(_ name: String) throws -> String? { try labelsByName()[name]?["id"] as? String }
        let labelEpic = try unwrap(try cli(["epic", "create", "--title", "Label epic", "--task", labeled])["id"] as? String, "label epic id")
        // A started task of the epic carries the epic's tag on its card.
        try seedTaskStatus("In Progress", taskIDs: [labeled])
        _ = try revealOnBoard("task-card-\(labeled)")
        _ = try waitFor("task-epic-tag-\(labeled)", timeout: .seconds(10)) { $0.name == "Epic: Label epic" }
        try assert(try labelIDs(labeled) == [], "A task starts with no labels")

        // The card's menu names its items without ellipses.
        try click(waitFor("task-card-\(labeled)"), button: 3)
        for (id, title) in ["move-task-to-epic-menu-item": "Add to Epic", "edit-task-labels-menu-item": "Labels", "rename-task-menu-item": "Rename", "token-stats-task-menu-item": "Token Stats", "delete-task-menu-item": "Delete"] {
            _ = try waitFor(id, timeout: .seconds(5)) { $0.name == title }
        }
        try attach("task-card-menu")

        // On a board with no labels, Labels creates the first from its field, by Create and by Return.
        try click(waitFor("edit-task-labels-menu-item"))
        _ = try waitFor("task-labels")
        _ = try waitFor("task-labels-empty")
        try assert(!(try waitFor("task-labels-create")).enabled, "An empty name can't be created")
        try replaceText(in: waitFor("task-labels-new-label"), with: "   ")
        _ = try waitFor("task-labels-new-label") { $0.text == "   " }
        try assert(!(try waitFor("task-labels-create")).enabled, "A blank name can't be created")
        try replaceText(in: waitFor("task-labels-new-label"), with: "tests")
        try click(waitFor("task-labels-create") { $0.enabled })
        try waitUntil(timeout: .seconds(5), "Create makes the label on the task") {
            guard let id = try labelID("tests") else { return false }
            return try labelIDs(labeled) == [id]
        }
        let tests = try labelID("tests")!
        try replaceText(in: waitFor("task-labels-new-label"), with: "frontend")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Return creates the label after the others") {
            guard let id = try labelID("frontend") else { return false }
            return try labelIDs(labeled) == [tests, id]
        }
        var frontend = try labelID("frontend")!
        _ = try waitFor("task-labels-choice-\(tests)") { $0.name == "tests" && $0.value == "On, 1 task" }
        _ = try waitFor("task-labels-choice-\(frontend)") { $0.name == "frontend" && $0.value == "On, 1 task" }
        try replaceText(in: waitFor("task-labels-new-label"), with: "TESTS")
        _ = try waitFor("task-labels-new-label") { $0.text == "TESTS" }
        try assert(!(try waitFor("task-labels-create")).enabled, "A label's name can't be created twice, in any letter case")
        try replaceText(in: waitFor("task-labels-new-label"), with: String(repeating: "x", count: 41))
        _ = try waitFor("task-labels-new-label") { $0.text?.count == 41 }
        try assert(!(try waitFor("task-labels-create")).enabled, "An overlong name can't be created")
        try replaceText(in: waitFor("task-labels-new-label"), with: "")
        try attach("task-labels-sheet")

        // A label's row takes it off the task; off its last task, the label is deleted and leaves the sheet.
        try click(waitFor("task-labels-choice-\(frontend)"))
        try waitUntil(timeout: .seconds(5), "A checked row takes the label off") { try labelIDs(labeled) == [tests] }
        try waitForAbsence("task-labels-choice-\(frontend)")
        try attach("task-labels-sheet-after-last-task")
        try assert(Array(try labelsByName().keys) == ["tests"], "A label off its last task is deleted, so the board keeps no empty label")
        try replaceText(in: waitFor("task-labels-new-label"), with: "frontend")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "The label is made again") {
            guard let id = try labelID("frontend") else { return false }
            return try labelIDs(labeled) == [tests, id]
        }
        frontend = try labelID("frontend")!
        _ = try waitFor("task-labels-choice-\(frontend)") { $0.value == "On, 1 task" }
        try click(waitFor("task-labels-close"))
        try waitForAbsence("task-labels")

        // Another task's Labels offers the board's labels, so one label goes on any task.
        try click(revealOnBoard("task-card-\(other)"), button: 3)
        try click(waitFor("edit-task-labels-menu-item"))
        _ = try waitFor("task-labels-choice-\(tests)") { $0.value == "Off, 1 task" }
        try attach("task-labels-sheet-other-task")
        try click(waitFor("task-labels-choice-\(tests)"))
        try waitUntil(timeout: .seconds(5), "Choosing a label puts it on the task") { try labelIDs(other) == [tests] }
        _ = try waitFor("task-labels-choice-\(tests)", timeout: .seconds(5)) { $0.value == "On, 2 tasks" }
        try assert(Set((try cli(["label", "get", tests])["tasks"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }) == Set([labeled, other]), "label get lists the label's tasks")
        try click(waitFor("task-labels-close"))
        try waitForAbsence("task-labels")

        // The card tags each label on the epic tag's row, to its right, in the label's color.
        let colors = try labelsByName().mapValues { $0["color"] as? String }
        _ = try revealOnBoard("task-card-\(labeled)")
        let epicTag = try waitFor("task-epic-tag-\(labeled)")
        let first = try waitFor("task-label-tag-\(labeled)-0", timeout: .seconds(5)) { $0.name == "Label: tests" && $0.value == colors["tests"]! }
        let second = try waitFor("task-label-tag-\(labeled)-1") { $0.name == "Label: frontend" && $0.value == colors["frontend"]! }
        try assert(first.value != second.value, "Different labels have different colors")
        try assert(abs(first.midY - epicTag.midY) <= 3, "A label sits on the epic tag's row: \(first.bounds) vs \(epicTag.bounds)")
        try assert(first.left >= epicTag.right - 1, "A label sits to the right of the epic's tag: \(first.bounds) vs \(epicTag.bounds)")
        try assert(second.left >= first.right - 1, "Labels follow in the order they were added: \(second.bounds) vs \(first.bounds)")
        try attach("task-labels-card", elementID: "task-card-\(labeled)")
        // Renaming the epic renames the tag on the card the board keeps, its labels still to its right.
        _ = try cli(["epic", "rename", labelEpic, "--title", "Renamed label epic"])
        let renamedTag = try waitFor("task-epic-tag-\(labeled)", timeout: .seconds(10)) { $0.name == "Epic: Renamed label epic" }
        let labelAfterRename = try waitFor("task-label-tag-\(labeled)-0") { $0.name == "Label: tests" }
        try assert(labelAfterRename.left >= renamedTag.right - 1, "The labels stay to the right of the renamed epic's tag: \(labelAfterRename.bounds) vs \(renamedTag.bounds)")
        try attach("task-labels-card-renamed-epic", elementID: "task-card-\(labeled)")
        _ = try revealOnBoard("task-card-\(other)")
        let otherLabel = try waitFor("task-label-tag-\(other)-0", timeout: .seconds(5)) { $0.name == "Label: tests" && $0.value == colors["tests"]! }
        try assert(try query("task-epic-tag-\(other)") == nil, "A task with no epic shows its labels on their own")
        let otherTitle = try waitFor("task-title-\(other)")
        try assert(otherLabel.bottom <= otherTitle.top + 1, "The labels' row sits above the title: \(otherLabel.bounds) vs \(otherTitle.bounds)")
        try attach("task-label-without-epic", elementID: "task-card-\(other)")

        // A label added from the CLI reaches the card.
        _ = try cli(["label", "add", frontend, "--task", plain])
        _ = try revealOnBoard("task-card-\(plain)")
        _ = try waitFor("task-label-tag-\(plain)-0", timeout: .seconds(10)) { $0.name == "Label: frontend" }

        // Rejected changes leave the labels as they were.
        try assert(try errorCode(["label", "create", "--name", " "], status: 2) == "invalid_argument", "A blank name is rejected")
        try assert(try errorCode(["label", "create", "--name", String(repeating: "x", count: 41)], status: 2) == "invalid_argument", "An overlong name is rejected")
        try assert(try errorCode(["label", "create", "--name", "Tests", "--task", plain], status: 2) == "invalid_argument", "A duplicate name is rejected")
        try assert(try errorCode(["label", "remove", tests, "--task", plain], status: 2) == "invalid_argument", "Taking off a label the task lacks is rejected")
        try assert(try errorCode(["label", "add", UUID().uuidString, "--task", plain], status: 3) == "not_found", "An unknown label is rejected")
        try assert(try errorCode(["label", "add", tests, "--task", UUID().uuidString], status: 3) == "not_found", "An unknown task is rejected")
        try assert(try labelsByName().count == 2, "Rejected creates add no label")
        try assert(try labelIDs(labeled) == [tests, frontend], "Rejected changes leave the labels as they were")
        try assert(try labelIDs(plain) == [frontend], "Labels belong to their own task")
    }

    // case-contract: test_labels_keep_board_wide_colors_and_names | Each new label takes the next of the label palette's colors, so labels differ until the palette runs out and then repeat in order, and a label keeps its color across fresh reads. Renaming a label renames it on every task it tags and keeps its color; renaming it to another label's name is rejected. Deleting a label takes it off every task it tagged, leaving the tasks and their other labels, and the window's cards follow each change; deleting an unknown label is rejected. Deleting a task deletes the labels no other task carries and leaves the ones it shares.
    func test_labels_keep_board_wide_colors_and_names() throws {
        try launchApp()
        let first = try createTask("Tagged task 1")
        let second = try createTask("Tagged task 2")
        var labels = [try cli(["label", "create", "--name", "tests", "--task", first, "--task", second])]
        labels.append(try cli(["label", "create", "--name", "docs", "--task", first]))
        for index in 3...10 { labels.append(try cli(["label", "create", "--name", "Label \(index)"])) }
        try assert(labels.compactMap { $0["colorIndex"] as? Int } == Array(0..<10), "Each new label takes the next color")
        let colors = labels.compactMap { $0["color"] as? String }
        try assert(Set(colors).count == 10, "Labels all differ until the palette runs out")
        let repeated = try cli(["label", "create", "--name", "Label 11"])
        try assert(repeated["colorIndex"] as? Int == 0 && repeated["color"] as? String == colors[0], "With every color taken, colors repeat in order")
        let ids = labels.compactMap { $0["id"] as? String }
        try assert(try cli(["label", "get", ids[0]])["color"] as? String == colors[0], "A label keeps its color across fresh reads")

        // Both cards tag the tests label in one color; the docs label has its own.
        _ = try revealOnBoard("task-card-\(first)")
        _ = try waitFor("task-label-tag-\(first)-0", timeout: .seconds(10)) { $0.name == "Label: tests" && $0.value == colors[0] }
        _ = try waitFor("task-label-tag-\(first)-1") { $0.name == "Label: docs" && $0.value == colors[1] }
        _ = try revealOnBoard("task-card-\(second)")
        _ = try waitFor("task-label-tag-\(second)-0", timeout: .seconds(10)) { $0.name == "Label: tests" && $0.value == colors[0] }
        try attach("labels-shared-color", elementID: "task-card-\(second)")

        // Renaming renames the label on every card and keeps its color.
        let renamed = try cli(["label", "rename", ids[0], "--name", " unit tests "])
        try assert(renamed["name"] as? String == "unit tests" && renamed["color"] as? String == colors[0], "Renaming keeps the label's color")
        _ = try waitFor("task-label-tag-\(second)-0", timeout: .seconds(5)) { $0.name == "Label: unit tests" && $0.value == colors[0] }
        _ = try revealOnBoard("task-card-\(first)")
        _ = try waitFor("task-label-tag-\(first)-0", timeout: .seconds(5)) { $0.name == "Label: unit tests" && $0.value == colors[0] }
        try attach("labels-renamed", elementID: "task-card-\(first)")
        try assert(try errorCode(["label", "rename", ids[0], "--name", "DOCS"], status: 2) == "invalid_argument", "Another label's name is rejected")
        try assert(try cli(["label", "get", ids[0]])["name"] as? String == "unit tests", "A rejected rename leaves the name")

        // Deleting the label takes it off every card, leaving the tasks and their other labels.
        let deleted = try cli(["label", "delete", ids[0]])
        try assert(Set(deleted["untaggedTaskIDs"] as? [String] ?? []) == Set([first, second]), "Deleting reports the untagged tasks")
        _ = try waitFor("task-label-tag-\(first)-0", timeout: .seconds(5)) { $0.name == "Label: docs" && $0.value == colors[1] }
        try waitForAbsence("task-label-tag-\(first)-1")
        try attach("labels-after-delete", elementID: "task-card-\(first)")
        _ = try revealOnBoard("task-card-\(second)")
        try waitForAbsence("task-label-tag-\(second)-0")
        try assert(try labelIDs(first) == [ids[1]], "Deleting a label leaves the task's other labels")
        try assert(try labelIDs(second) == [], "Deleting a label takes it off the task")
        try assert(try errorCode(["label", "delete", ids[0]], status: 3) == "not_found", "An unknown label is rejected")

        // Deleting a task deletes the labels only it carried and keeps the ones it shared.
        _ = try cli(["label", "add", ids[2], "--task", first, "--task", second])
        _ = try waitFor("task-label-tag-\(second)-0", timeout: .seconds(5)) { $0.name == "Label: Label 3" }
        try assert(try cli(["task", "delete", first])["deleted"] as? Bool == true, "The task is deleted")
        try waitForAbsence("task-card-\(first)")
        try assert(try labelsByName()["docs"] == nil, "Deleting a task deletes the labels no other task carries")
        try assert(((try labelsByName()["Label 3"]?["tasks"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String } == [second], "A label the task shared stays on the others")
        _ = try waitFor("task-label-tag-\(second)-0") { $0.name == "Label: Label 3" }
        try assert(try labelIDs(second) == [ids[2]], "The other task keeps the shared label")
    }
}

extension LinuxUIFixture {
    static let casesEpics: [String: LinuxUICase] = [
        "test_epic_groups_backlog_tasks_and_reports_progress": { try $0.test_epic_groups_backlog_tasks_and_reports_progress() },
        "test_epic_colors_are_distinct_and_recycled": { try $0.test_epic_colors_are_distinct_and_recycled() },
        "test_epic_delete_keeps_or_deletes_its_tasks": { try $0.test_epic_delete_keeps_or_deletes_its_tasks() },
        "test_task_labels_tag_cards_beside_their_epic": { try $0.test_task_labels_tag_cards_beside_their_epic() },
        "test_labels_keep_board_wide_colors_and_names": { try $0.test_labels_keep_board_wide_colors_and_names() },
    ]
}
