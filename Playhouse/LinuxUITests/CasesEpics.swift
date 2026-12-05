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

    // case-contract: test_epic_groups_backlog_tasks_and_reports_progress | An epic groups board tasks under a title and can be renamed (in the window from its right-click menu): tasks join it at creation or later, a task added to another epic leaves its first one, and removed tasks stay on the board as ordinary tasks; every task record names its epic. The epic counts its tasks as waiting (Backlog), in progress (In Progress, Waiting Response, Review or Blocked) and done, keeps started and done tasks as members with their statuses (in the window its in progress and done counts list those titles, and a title opens its task), and saves whether it is open across fresh CLI reads. It can be marked done only once every task is done, which takes it off the epic list (epic list --all still shows it); a task of it leaving Done, a task added to it, or reopening it returns it to the list. Blank titles, unknown epics, removing a task that isn't a member, and marking an unfinished or empty epic done are rejected without changing anything.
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
        try click(waitFor("epic-toggle-\(epicID)"))
        try waitUntil(timeout: .seconds(5), "Opening the epic shows its waiting task inside it") { try isInsideEpic(2) }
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

        // Move to Epic: into another epic, which takes the task out of this one; out of an epic; into a new epic.
        let other = try unwrap(try cli(["epic", "create", "--title", "Polish"])["id"] as? String, "other epic id")
        _ = try waitFor("epic-\(other)")
        try click(waitFor("task-card-\(ids[2])"), button: 3)
        try click(waitFor("move-task-to-epic-menu-item"))
        _ = try waitFor("epic-picker")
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

    // case-contract: test_epic_colors_are_distinct_and_recycled | Each new epic takes the next of the palette's 20 colors that no epic on the Backlog holds, so the Backlog's epics all differ (the window tints each epic in its color, and tags a task of it in every column with the epic's name in that color). Marking an epic done frees its color: once the palette has wrapped, the next new epic takes it. An epic returning to the Backlog keeps its color while it is free, and moves to the next free color when a newer epic took it. With every color on the Backlog taken, a new epic repeats the color after the newest epic's.
    func test_epic_colors_are_distinct_and_recycled() throws {
        try launchApp()
        let ids = try ["Colored task one", "Colored task two", "Colored task three"].map { try createTask($0) }
        var epics = [
            try cli(["epic", "create", "--title", "Epic 1", "--task", ids[0]]),
            try cli(["epic", "create", "--title", "Epic 2", "--task", ids[1]]),
        ]
        for index in 3...20 { epics.append(try cli(["epic", "create", "--title", "Epic \(index)"])) }
        try assert(epics.compactMap { $0["colorIndex"] as? Int } == Array(0..<20), "Each new epic takes the next color")
        let colors = epics.compactMap { $0["color"] as? String }
        try assert(Set(colors).count == 20, "The Backlog's epics all have different colors")
        let epicIDs = try epics.map { try unwrap($0["id"] as? String, "epic id") }

        // The window tints each epic in its own color, and tags its started task with it.
        // Twenty epics make the board's accessibility tree slow to read, so the first read waits longer.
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
        try assert(Set(try cliList(["epic", "list"]).compactMap { $0["color"] as? String }).count == 20, "The Backlog's epics still all differ")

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

    // case-contract: test_epic_delete_keeps_or_deletes_its_tasks | Deleting an epic keeps its tasks by default: they stay on the board as ordinary tasks with no epic. Deleting it with its tasks deletes every member, started and done ones too, through the task delete path, so fresh CLI reads no longer find them, while tasks outside the epic stay. Deleting an unknown epic is rejected.
    func test_epic_delete_keeps_or_deletes_its_tasks() throws {
        try launchApp()
        let kept = try ["Kept task one", "Kept task two"].map { try createTask($0) }
        let doomed = try ["Doomed task one", "Doomed task two", "Doomed task three"].map { try createTask($0) }
        let bystander = try createTask("Bystander task")
        let keeping = try unwrap(try cli(["epic", "create", "--title", "Keep my tasks", "--task", kept[0], "--task", kept[1]])["id"] as? String, "epic id")
        let deleting = try unwrap(try cli(["epic", "create", "--title", "Delete my tasks", "--task", doomed[0], "--task", doomed[1], "--task", doomed[2]])["id"] as? String, "epic id")
        try seedTaskStatus("Review", taskIDs: [doomed[1]])
        try seedTaskStatus("Done", taskIDs: [doomed[2]])
        try click(waitFor("epic-toggle-\(deleting)", timeout: .seconds(10)))
        _ = try waitFor("epic-done-\(deleting)", timeout: .seconds(10)) { $0.name == "1 done" }
        try click(waitFor("epic-toggle-\(deleting)"))
        try waitForAbsence("epic-tasks-\(deleting)")
        _ = try revealOnBoard("task-card-\(doomed[1])")
        let unknown = try cliEnvelope(["epic", "delete", UUID().uuidString], status: 3)
        try assert((unknown["error"] as? [String: Any])?["code"] as? String == "not_found", "Deleting an unknown epic should be rejected")

        // Cancel leaves everything as it was.
        try click(waitFor("epic-card-\(keeping)"), button: 3)
        try click(waitFor("delete-epic-menu-item-\(keeping)"))
        _ = try waitFor("confirm-delete-epic-keep-tasks-button", timeout: .seconds(5))
        _ = try waitFor("confirm-delete-epic-and-tasks-button")
        try attach("delete-epic-dialog")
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

        // Delete Epic and Its Tasks: the epic and every member go, the started and done ones too.
        try click(waitFor("epic-card-\(deleting)"), button: 3)
        try click(waitFor("delete-epic-menu-item-\(deleting)"))
        try clickDialogButton("confirm-delete-epic-and-tasks-button", title: "Delete Epic and Its Tasks")
        try waitForAbsence("epic-\(deleting)")
        try waitForAbsence("task-card-\(doomed[1])", timeout: .seconds(15))
        for id in doomed {
            let missing = try cliEnvelope(["task", "get", id], status: 3)
            try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "A deleted epic's task is gone")
        }
        _ = try waitFor("task-card-\(bystander)")
        try attach("backlog-after-epic-deletes")
    }
}

extension LinuxUIFixture {
    static let casesEpics: [String: LinuxUICase] = [
        "test_epic_groups_backlog_tasks_and_reports_progress": { try $0.test_epic_groups_backlog_tasks_and_reports_progress() },
        "test_epic_colors_are_distinct_and_recycled": { try $0.test_epic_colors_are_distinct_and_recycled() },
        "test_epic_delete_keeps_or_deletes_its_tasks": { try $0.test_epic_delete_keeps_or_deletes_its_tasks() },
    ]
}
