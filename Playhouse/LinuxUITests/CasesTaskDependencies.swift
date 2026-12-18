import Foundation

extension LinuxUIFixture {
    /// The saved description a dependent task starts with. Not `fixtureTaskPrompt`, which
    /// `cliEnvelope` clears right after `task create`.
    static let dependentTaskPrompt = "Start the next step."

    func createClaudeTask(_ title: String) throws -> String {
        try unwrap(try cli([
            "task", "create", "--title", title, "--prompt", Self.dependentTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String, "task id")
    }

    func dependencyIDs(_ taskID: String) throws -> [String]? {
        try taskRecord(id: taskID)?["dependencyIDs"] as? [String]
    }

    func errorCode(_ response: [String: Any]) -> String? {
        (response["error"] as? [String: Any])?["code"] as? String
    }

    /// Waits for a started task to settle once its fixture turn ends (Review or Waiting Response).
    func waitForSettledTask(_ taskID: String, _ message: String) throws {
        try waitUntil(timeout: .seconds(60), message) {
            ["Review", "Waiting Response"].contains(try taskRecord(id: taskID)?["status"] as? String ?? "")
        }
    }

    // Auto-start sends through the shared ConversationManager.send, the same path a one-time
    // schedule uses, so one representative provider (Claude) covers it.
    // case-contract: test_task_dependencies_start_the_task_once_all_are_done | task dependency add makes a task wait for other tasks, in the order they were added, skipping one it already waits for; task get lists its dependencyIDs across fresh CLI reads (an empty list for a task with none), and task dependency list names each dependency with its status, the tasks that depend on a task, and whether the task is still waiting. In the window, the Dependencies button beside the task status opens a popover with an empty state or a vertical list of status-colored task links. A link opens its task. Add dependencies opens a dialog that saves multiple selected tasks in selection order, confirmed by fresh CLI reads. While any dependency isn't Done the task stays in Backlog and no turn starts; once the last one moves to Done (by task move, or by dragging its card to Done in the window) the task starts by itself with its saved description, records when its dependencies were met, keeps its dependencies listed and follows the ordinary lifecycle, and the header shows each link as Done. It starts once: a later start-ready starts nothing. A Backlog task given dependencies that are all Done already starts at once. Agents can reach the API: task dependency add, remove and list are in the task and chat agents' help (start-ready is internal and isn't), and the auto-started turn's injected instructions tell its agent that tasks can be sequenced with task dependency.
    func test_task_dependencies_start_the_task_once_all_are_done() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-dependencies")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let first = try createClaudeTask("First step")
        let second = try createClaudeTask("Second step")
        let waiting = try createClaudeTask("Waiting step")
        try assert(try dependencyIDs(waiting) == [], "A task starts with no dependencies")

        try openTask(named: "Waiting step")
        let dependencies = try waitFor("task-header-dependencies")
        let status = try waitFor("task-header-status")
        try assert(abs(dependencies.midY - status.midY) < 20 && dependencies.left > status.left,
                   "The Dependencies button sits beside the status")
        try click(dependencies)
        _ = try waitFor("task-dependencies-empty")
        try attach("Empty dependencies popover")
        try click(waitFor("task-dependencies-add"))
        _ = try waitFor("task-dependencies-picker")
        _ = try waitFor("task-dependencies-save") { !$0.enabled }
        let firstChoice = try waitFor("task-dependencies-choice-\(first)")
        try assert(try query("task-dependencies-choice-\(waiting)") == nil, "The current task is excluded")
        try click(firstChoice)
        try click(waitFor("task-dependencies-choice-\(second)"))
        try attach("Add dependencies dialog with two tasks selected")
        try click(waitFor("task-dependencies-save"))
        try waitForAbsence("task-dependencies-picker")
        try assert(try dependencyIDs(waiting) == [first, second], "The dialog saves both tasks in selection order")

        try cli(["task", "dependency", "add", waiting, "--on", first], extraEnvironment: environment)
        try assert(try dependencyIDs(waiting) == [first, second], "Adding a dependency the task has is skipped; the order stays")
        let listed = try unwrap(try cli(["task", "list"])["tasks"] as? [[String: Any]], "task list")
        try assert(listed.first { $0["id"] as? String == waiting }?["dependencyIDs"] as? [String] == [first, second], "task list carries the dependencies too")
        try assert(listed.first { $0["id"] as? String == first }?["dependencyIDs"] as? [String] == [], "A task with none lists an empty list")
        try assert((try cli(["task", "dependency", "list", first])["dependents"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [waiting], "A task lists the tasks that wait for it")
        try assert(try taskRecord(id: waiting)?["dependenciesMetAt"] == nil, "The task hasn't started")

        // The popover lists the dependencies in order, with their current status.
        try click(waitFor("task-header-dependencies"))
        let firstLink = try waitFor("task-header-dependency-\(first)") { $0.name == "First step" && $0.value == "Backlog" }
        let secondLink = try waitFor("task-header-dependency-\(second)") { $0.name == "Second step" && $0.value == "Backlog" }
        try assert(firstLink.midY < secondLink.midY, "Links follow the order the dependencies were added")
        try attach("Dependency links while both dependencies wait in Backlog", elementID: "task-dependencies-popover")
        try attach("Dependencies popover with two tasks")
        let populatedAdd = try waitFor("task-dependencies-add")
        try assert(populatedAdd.midY > secondLink.midY, "Add dependencies appears below the links")
        try click(populatedAdd)
        _ = try waitFor("task-dependencies-no-choices")
        try click(waitFor("task-dependencies-picker-close"))
        try waitForAbsence("task-dependencies-picker")
        try assert(try dependencyIDs(waiting) == [first, second], "Closing the picker preserves dependencies")
        try click(waitFor("task-header-dependencies"))

        try seedTaskStatus("Review", taskIDs: [first, second])
        try assert(try cli(["task", "move", first, "Done"], extraEnvironment: environment)["status"] as? String == "Done", "First moves to Done")
        _ = try waitFor("task-header-dependency-\(first)") { $0.value == "Done" }
        _ = try waitFor("task-header-dependency-\(second)") { $0.value == "Review" }
        let state = try cli(["task", "dependency", "list", waiting])
        try assert((state["dependencies"] as? [[String: Any]])?.compactMap { $0["status"] as? String } == ["Done", "Review"], "dependency list reports each dependency's status")
        try assert(state["waiting"] as? Bool == true, "One unfinished dependency keeps the task waiting")
        try assert(try taskRecord(id: waiting)?["status"] as? String == "Backlog", "The task stays in Backlog")
        try assert(claudeFixturePrompts().isEmpty, "No turn starts while a dependency is unfinished")
        try attach("Dependency links colored Done and Review", elementID: "task-dependencies-popover")

        // Dragging the last dependency to Done in the window starts the waiting task.
        try keys("Escape")
        try backToBoardIfNeeded()
        try moveTaskToDone(taskID: second)
        try waitForSettledTask(waiting, "The waiting task starts and follows the ordinary lifecycle")
        try assert(claudeFixturePrompts().contains(Self.dependentTaskPrompt), "The task starts with its saved description")
        let finished = try unwrap(try taskRecord(id: waiting), "task")
        try assert(finished["dependenciesMetAt"] as? String != nil, "The task records when its dependencies were met")
        try assert(finished["dependencyIDs"] as? [String] == [first, second], "A started task keeps its dependencies listed")
        try assert(try cli(["task", "dependency", "start-ready"], extraEnvironment: environment)["startedTaskIDs"] as? [String] == [], "A task starts after its dependencies once")
        try assert(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count == 1, "One turn started")

        try openTask(named: "Waiting step")
        try click(waitFor("task-header-dependencies"))
        _ = try waitFor("task-header-dependency-\(first)") { $0.value == "Done" }
        _ = try waitFor("task-header-dependency-\(second)") { $0.value == "Done" }
        try attach("Dependency links after both dependencies are Done", elementID: "task-dependencies-popover")
        try attach("Started task header with its Done dependencies")
        try click(waitFor("task-header-dependency-\(first)"))
        _ = try waitFor("task-view-title", timeout: .seconds(40)) { $0.label == "First step" }
        try waitForAbsence("task-dependencies-popover")
        try attach("Dependency link opened its task")

        // The agents can reach the API: their help lists it and the started turn's instructions name it.
        for audience in ["task", "chat"] {
            let help = String(decoding: try command(cliPath, ["help", "--for", audience], status: 0, environment: baseEnvironment()), as: UTF8.self)
            for line in ["playhouse task dependency add <task-id> --on <task-id> [--on <task-id>...]",
                         "playhouse task dependency remove <task-id> --on <task-id> [--on <task-id>...]",
                         "playhouse task dependency list <task-id>"] {
                try assert(help.contains(line), "The \(audience) agent's help lists \(line)")
            }
            try assert(!help.contains("dependency start-ready"), "start-ready is internal")
        }
        let historyData = try Data(contentsOf: URL(fileURLWithPath: try unwrap(claudeFixtureExecutable, "Claude fixture") + ".history"))
        let history = try unwrap(try JSONSerialization.jsonObject(with: historyData) as? [String: Any], "fixture history")
        let startedTurn = try unwrap((history["turns"] as? [[String: Any]])?.first { $0["userText"] as? String == Self.dependentTaskPrompt }, "started turn")
        let turnArguments = try unwrap(startedTurn["arguments"] as? [String], "turn arguments")
        let promptIndex = try unwrap(turnArguments.firstIndex(of: "--append-system-prompt"), "system prompt")
        try assert(turnArguments[promptIndex + 1].contains("task dependency"), "The task agent's instructions tell it tasks can be sequenced")

        let late = try createClaudeTask("Late step")
        try openTask(named: "Late step")
        try click(waitFor("task-header-dependencies"))
        try click(waitFor("task-dependencies-add"))
        _ = try waitFor("task-dependencies-choice-\(second)")
        try click(waitFor("task-dependencies-search"))
        try type("First")
        try waitForAbsence("task-dependencies-choice-\(second)")
        try click(waitFor("task-dependencies-choice-\(first)"))
        try click(waitFor("task-dependencies-save"))
        try waitForAbsence("task-dependencies-picker")
        try assert(try dependencyIDs(late) == [first], "The Done dependency was saved")
        try waitForSettledTask(late, "The late task runs")
    }

    // case-contract: test_task_dependencies_start_after_all_pull_requests_merge | A task waits in Backlog while any linked pull request on its prerequisite remains unmerged, even after another pull request has merged. Refreshing the final merge starts the dependent exactly once with its saved description and persists its dependency claim while the prerequisite stays in Review. The board refresh shows the green checkmark on the prerequisite and the dependent leaves Backlog without clicking the checkmark. A closed unmerged pull request still prevents readiness and the checkmark, even if the prerequisite is moved to Done.
    func test_task_dependencies_start_after_all_pull_requests_merge() throws {
        let gh = try makeGitHubStateFixture(expectedNumbers: [])
        let claude = try installClaudeFixture(named: "claude-fixture-ui-merge-dependency")
        var environment = gh.merging(claude) { $1 }.merging(Self.prCheckCooldownEnvironment) { $1 }
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let stateURL = URL(fileURLWithPath: try unwrap(gh["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        let heads = "head.first=731\nhead.second=732\nhead.abandoned=733\n733.closed=true\n"
        try heads.write(to: stateURL, atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let prerequisite = try createClaudeTask("Merge prerequisite")
        let dependent = try createClaudeTask("After merge")
        func link(_ taskID: String, numbers: [Int]) throws {
            for number in numbers {
                try cli(["task", "pr", "link", taskID, "--url", "https://github.com/playhouse-test/linked/pull/\(number)"],
                        extraEnvironment: environment)
            }
        }
        func refresh(_ first: String, _ second: String) throws {
            try (heads + "731=\(first)\n732=\(second)\n").write(to: stateURL, atomically: true, encoding: .utf8)
            try activateOtherAppThenReturn()
        }
        try link(prerequisite, numbers: [731])
        try cli(["task", "repository", "add-worktree", prerequisite, "--repo", fixture.primary.path, "--branch", "second"],
                extraEnvironment: environment)
        let linked = try cli(["task", "pr", "link", prerequisite, "--repo", fixture.primary.path,
                              "--url", "https://github.com/playhouse-test/fixture/pull/732"], extraEnvironment: environment)
        try assert((linked["repositoryWorktrees"] as? [[String: Any]])?.first?["pullRequestNumber"] as? Int == 732,
                   "The second pull request is linked to the worktree")
        try cli(["task", "dependency", "add", dependent, "--on", prerequisite], extraEnvironment: environment)
        try seedTaskStatus("Review", taskIDs: [prerequisite])
        let checkmark = "task-complete-merged-pr-\(prerequisite)"
        let card = "task-card-\(dependent)"
        let backlog = try waitFor("column-backlog")
        let waiting = try waitFor(card)
        try assert(waiting.left >= backlog.left && waiting.right <= backlog.right, "The dependent is in Backlog")

        try refresh("merged", "unmerged")
        _ = try waitFor("task-pr-link-\(prerequisite)-731", timeout: .seconds(20)) { $0.value == "merged" }
        try assert(try query(checkmark) == nil, "No checkmark while a pull request is open")
        try assert(try taskRecord(id: dependent)?["status"] as? String == "Backlog", "The dependent waits")
        try assert(claudeFixturePrompts().isEmpty, "No turn starts while a pull request is open")
        try attach("Dependent waits while a pull request remains open")

        try refresh("merged", "merged")
        _ = try waitFor(checkmark, timeout: .seconds(25))
        try waitForSettledTask(dependent, "The final merge starts the dependent")
        _ = try waitFor(card) { $0.left >= backlog.right }
        try assert(try taskRecord(id: prerequisite)?["status"] as? String == "Review", "The prerequisite stays in Review")
        try assert(try taskRecord(id: dependent)?["dependenciesMetAt"] as? String != nil, "The claim is persisted")
        try attach("Green checkmark with the dependent out of Backlog")
        _ = try runCLI(["task", "pr", "status", prerequisite], extraEnvironment: environment)
        try assert(claudeFixturePrompts() == [Self.dependentTaskPrompt], "The saved description sends once")

        let abandoned = try createClaudeTask("Abandoned prerequisite")
        let stillWaiting = try createClaudeTask("Wait for abandoned prerequisite")
        try link(abandoned, numbers: [731, 733])
        try cli(["task", "dependency", "add", stillWaiting, "--on", abandoned], extraEnvironment: environment)
        try seedTaskStatus("Review", taskIDs: [abandoned])
        _ = try waitFor("task-pr-link-\(abandoned)-733") { $0.value == "closed" }
        try assert(try query("task-complete-merged-pr-\(abandoned)") == nil, "A closed unmerged PR prevents the checkmark")
        try assert(try cli(["task", "dependency", "list", stillWaiting])["waiting"] as? Bool == true, "The dependent still waits")
        try attach("Closed unmerged pull request keeps the dependent waiting")
        try cli(["task", "move", abandoned, "Done", "--allow-unmerged"], extraEnvironment: environment)
        try assert(try taskRecord(id: abandoned)?["status"] as? String == "Done", "The prerequisite can move to Done")
        try assert(try taskRecord(id: stillWaiting)?["status"] as? String == "Backlog", "Done does not bypass the unmerged PR")
        try assert(claudeFixturePrompts() == [Self.dependentTaskPrompt], "The other dependent has not started")
    }

    // case-contract: test_task_dependencies_reject_cycles_and_can_be_removed | A task can't depend on itself or on a task that depends on it, directly or only through other tasks (a chain C→B→A rejects A depending on C); an unknown task is not_found, and dependency add or remove without --on is rejected; each leaves the dependencies as they were. task dependency remove stops a task waiting for the named tasks, keeping the rest in order, and rejects a task it doesn't wait for; the Dependencies popover drops the removed link and shows an empty state when there are no dependencies. The add dialog reports a cycle and leaves the saved list empty. Removing the last unfinished dependency starts the task when the rest are Done. Deleting a task's last unfinished dependency starts it when the rest are Done. Deleting a task takes it off every task that depended on it. A task whose dependencies are all Done but that has no description is left Blocked saying so, and no turn starts.
    func test_task_dependencies_reject_cycles_and_can_be_removed() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-dependency-removal")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let base = try createClaudeTask("Base step")
        let middle = try createClaudeTask("Middle step")
        let top = try createClaudeTask("Top step")
        try cli(["task", "dependency", "add", middle, "--on", base])
        try cli(["task", "dependency", "add", top, "--on", middle, "--on", base])

        try assert(errorCode(try runCLI(["task", "dependency", "add", base, "--on", base], expectedStatus: 2)) == "invalid_argument", "A task can't depend on itself")
        let cycle = try runCLI(["task", "dependency", "add", base, "--on", top], expectedStatus: 2)
        try assert(errorCode(cycle) == "invalid_argument", "A cycle is rejected")
        try assert(((cycle["error"] as? [String: Any])?["message"] as? String)?.contains(top) == true, "A cycle names the task that already depends on it")
        // A cycle only a path through other tasks reveals: C waits for B, B for A.
        let chainA = try createClaudeTask("Chain A")
        let chainB = try createClaudeTask("Chain B")
        let chainC = try createClaudeTask("Chain C")
        try cli(["task", "dependency", "add", chainB, "--on", chainA])
        try cli(["task", "dependency", "add", chainC, "--on", chainB])
        try assert(errorCode(try runCLI(["task", "dependency", "add", chainA, "--on", chainC], expectedStatus: 2)) == "invalid_argument", "An indirect cycle is rejected")
        try assert(try dependencyIDs(chainA) == [], "An indirect cycle changes nothing")
        try assert(errorCode(try runCLI(["task", "dependency", "add", base, "--on", UUID().uuidString], expectedStatus: 3)) == "not_found", "An unknown dependency is not_found")
        try assert(errorCode(try runCLI(["task", "dependency", "add", UUID().uuidString, "--on", base], expectedStatus: 3)) == "not_found", "An unknown task is not_found")
        try assert(errorCode(try runCLI(["task", "dependency", "add", base], expectedStatus: 2)) == "invalid_argument", "add needs --on")
        try assert(errorCode(try runCLI(["task", "dependency", "remove", top], expectedStatus: 2)) == "invalid_argument", "remove needs --on")
        try assert(errorCode(try runCLI(["task", "dependency", "remove", middle, "--on", top], expectedStatus: 2)) == "invalid_argument", "Removing a task it doesn't wait for is rejected")
        try assert(try dependencyIDs(base) == [], "Rejected changes add nothing")
        try assert(try dependencyIDs(middle) == [base], "Middle keeps its dependency")
        try assert(try dependencyIDs(top) == [middle, base], "Top keeps its dependencies")

        try openTask(named: "Base step")
        _ = try waitFor("task-header-status")
        try click(waitFor("task-header-dependencies"))
        _ = try waitFor("task-dependencies-empty")
        try click(waitFor("task-dependencies-add"))
        try click(waitFor("task-dependencies-choice-\(top)"))
        try click(waitFor("task-dependencies-save"))
        _ = try waitFor("task-dependencies-error") { $0.label.contains("already depends on") }
        try assert(try dependencyIDs(base) == [], "The dialog rejects a cycle without changing dependencies")
        try attach("Add dependencies dialog after rejecting a cycle")
        try click(waitFor("task-dependencies-picker-close"))
        try waitForAbsence("task-dependencies-picker")
        try openTask(named: "Top step")
        try click(waitFor("task-header-dependencies"))
        _ = try waitFor("task-header-dependency-\(middle)")
        _ = try waitFor("task-header-dependency-\(base)")
        try attach("Top step depends on Middle and Base", elementID: "task-dependencies-popover")

        let removed = try cli(["task", "dependency", "remove", top, "--on", middle])
        try assert((removed["dependencies"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [base], "Removing one dependency keeps the rest")
        try waitForAbsence("task-header-dependency-\(middle)")
        _ = try waitFor("task-header-dependency-\(base)")
        try assert((try cli(["task", "dependency", "list", middle])["dependents"] as? [[String: Any]])?.isEmpty == true, "The removed dependency no longer lists the task")
        try attach("Header after removing the Middle dependency", elementID: "task-dependencies-popover")

        // Deleting a dependency takes it off its dependents.
        try cli(["task", "dependency", "add", top, "--on", middle])
        let doomed = try createClaudeTask("Doomed step")
        try cli(["task", "dependency", "add", top, "--on", doomed])
        _ = try waitFor("task-header-dependency-\(doomed)")
        try cli(["task", "delete", doomed])
        try assert(try dependencyIDs(top) == [base, middle], "A deleted task leaves the tasks that depended on it")
        try waitForAbsence("task-header-dependency-\(doomed)")

        // Removing the last unfinished dependency starts the task once the rest are Done.
        try seedTaskStatus("Review", taskIDs: [base])
        try cli(["task", "move", base, "Done"], extraEnvironment: environment)
        try waitForSettledTask(middle, "Middle waited only for Base, so Base's Done started it")
        try assert(try taskRecord(id: middle)?["dependenciesMetAt"] as? String != nil, "Middle records when its dependencies were met")
        try assert(try taskRecord(id: top)?["status"] as? String == "Backlog", "Top still waits for Middle, which isn't Done")
        try assert(try taskRecord(id: top)?["dependenciesMetAt"] == nil, "Top hasn't started")
        try assert(try cli(["task", "dependency", "remove", top, "--on", middle], extraEnvironment: environment)["startedTaskIDs"] as? [String] == [top], "Removing the last unfinished dependency starts the task")
        try waitForSettledTask(top, "Top runs")
        try waitForAbsence("task-header-dependency-\(middle)")
        _ = try waitFor("task-header-dependency-\(base)") { $0.value == "Done" }
        try attach("Top step started once its remaining dependency was Done", elementID: "task-dependencies-popover")

        // Deleting a task's last unfinished dependency starts it once the rest are Done.
        let released = try createClaudeTask("Released step")
        let dropped = try createClaudeTask("Dropped step")
        try cli(["task", "dependency", "add", released, "--on", base, "--on", dropped], extraEnvironment: environment)
        try assert(try taskRecord(id: released)?["status"] as? String == "Backlog", "Dropped step isn't Done yet")
        let promptsBeforeDelete = claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count
        try cli(["task", "delete", dropped], extraEnvironment: environment)
        try waitForSettledTask(released, "Deleting the last unfinished dependency starts the task")
        try assert(try dependencyIDs(released) == [base], "The deleted task leaves the dependent's list")
        try assert(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count == promptsBeforeDelete + 1, "One turn started")

        // A task with no description has nothing to start with.
        let blank = try createClaudeTask("Blank step")
        try cli(["task", "prompt", blank, "--text", ""])
        let promptsBefore = claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count
        try cli(["task", "dependency", "add", blank, "--on", base], extraEnvironment: environment)
        let blocked = try unwrap(try taskRecord(id: blank), "task")
        try assert(blocked["status"] as? String == "Blocked", "A task with no description can't start by itself")
        try assert((blocked["statusMessage"] as? String)?.contains("no description") == true, "The status says why")
        try assert(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count == promptsBefore, "No turn starts for it")
        try keys("Escape")
        try openTask(named: "Blank step")
        _ = try waitFor("task-status-message", timeout: .seconds(10)) { $0.label.contains("no description") }
        try attach("Task with no description left Blocked after its dependencies")
    }

    // The card's Send button and `task start` both reach TaskScheduler.startFromBacklog, which
    // sends through the shared ConversationManager.send as a dependency start does, so one
    // representative provider (Claude) covers it.
    // case-contract: test_task_start_sends_backlog_task_with_its_description | task start <task-id> starts a Backlog task at once with its saved description: it answers with the task In Progress, its description as the submitted prompt and no unsent draft, the turn runs with the task's provider and the task follows the ordinary lifecycle, keeping its description. Starting it again is refused as invalid_transition and sends nothing; a Backlog task with no description is refused as invalid_argument and stays in Backlog with no turn; an unknown task is not_found. In the window every Backlog card whose task hasn't started shows a Send arrow on its time row only while the pointer is over the card, anywhere on it (its padding and the arrow included), hiding it when the pointer moves away; the arrow's place in the row is kept while it is hidden, so showing it moves neither the card nor its time row, and clicking the middle of the card (its title) still opens the task without starting it. Clicking it on a card with no description raises the Couldn't start task alert saying the task has no description, and the task stays in Backlog with no turn; clicking it on a card with a description, also near its edge, anywhere in its target of at least 24 points each way around the 10-point arrow, starts the task without opening it: the card leaves Backlog with no Send arrow and the turn sends the description once. A start whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, which its card shows, and its description back as the unsent draft. The task and chat agents' help lists task start.
    func test_task_start_sends_backlog_task_with_its_description() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-backlog-start")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let ready = try createClaudeTask("Ready step")
        let blank = try createClaudeTask("Blank step")
        try cli(["task", "prompt", blank, "--text", ""])

        // Every unstarted Backlog card shows the Send arrow on its time row.
        let backlog = try waitFor("column-backlog", timeout: .seconds(10))
        let readyCard = try waitFor("task-card-\(ready)", timeout: .seconds(10))
        _ = try waitFor("task-card-\(blank)", timeout: .seconds(10))
        try assert(readyCard.left >= backlog.left && readyCard.right <= backlog.right, "The task waits in Backlog")
        try moveMouseAway()
        try waitForAbsence("task-start-button-\(ready)")

        // Clicking the middle of the card, its title, opens the task: nothing over the card's
        // open button takes the click.
        try click(try waitFor("task-title-\(ready)"))
        _ = try waitFor("back-to-board-button", timeout: .seconds(30))
        try assert(try taskRecord(id: ready)?["status"] as? String == "Backlog", "Opening the task doesn't start it")
        try click(try waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(15))
        try moveMouseAway()
        try waitForAbsence("task-start-button-\(ready)")

        // The pointer anywhere on the card, its padding included, shows Send, and Send keeps its
        // place in the row reserved, so the card doesn't move.
        let cardBefore = try waitFor("task-card-\(ready)")
        let timeBefore = try waitFor("task-created-time-\(ready)")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(cardBefore.left + 3), String(cardBefore.midY)])
        let send = try waitFor("task-start-button-\(ready)", timeout: .seconds(10)) { $0.name == "Send" }
        let createdTime = try waitFor("task-created-time-\(ready)")
        try assert(try waitFor("task-card-\(ready)").bounds == cardBefore.bounds, "Showing Send doesn't resize the card")
        try assert(createdTime.bounds == timeBefore.bounds, "Showing Send doesn't move the time row")
        try assert(abs(send.midY - createdTime.midY) < 12, "Send sits on the card's time row")
        try assert(send.left > createdTime.right, "Send follows the time, on the right")
        try assert(send.width >= 24 && send.height >= 24, "Send's target is larger than its 10-point arrow: \(send.bounds)")
        for (dx, dy) in [(0.3, 0.3), (0.5, 0.5), (0.9, 0.15), (0.5, 0.95)] {
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync",
                                                 String(cardBefore.left + Int(Double(cardBefore.bounds[2]) * dx)),
                                                 String(cardBefore.top + Int(Double(cardBefore.bounds[3]) * dy))])
            Thread.sleep(forTimeInterval: 0.3)
            try assert(try query("task-start-button-\(ready)") != nil, "Send stays while the pointer moves over the card (\(dx), \(dy))")
        }
        try hover(readyCard)
        try attach("Hovered Backlog card with its Send arrow", elementID: "task-card-\(ready)")
        try hover(send)
        Thread.sleep(forTimeInterval: 0.3)
        try assert(try query("task-start-button-\(ready)") != nil, "Send stays while the pointer is over it")
        try attach("Pointer over the Send arrow", elementID: "task-card-\(ready)")
        try hover(try waitFor("task-card-\(blank)"))
        let blankSend = try waitFor("task-start-button-\(blank)", timeout: .seconds(10))
        try waitForAbsence("task-start-button-\(ready)")
        try attach("Hovered Backlog card with no description, also with its Send arrow", elementID: "task-card-\(blank)")
        try attach("Board with sendable Backlog tasks")

        // Send on a task with no description says so and starts nothing.
        let promptsBeforeBlank = claudeFixturePrompts()
        try click(blankSend)
        let message = try waitForAlert(title: "Couldn't start task", timeout: .seconds(15))
        try assert(message.contains("no description"), "The alert says the task has no description: \(message)")
        try attach("Send on a task with no description raises the alert")
        try dismissAlert("OK")
        try assert(try taskRecord(id: blank)?["status"] as? String == "Backlog", "The task stays in Backlog")
        try assert(claudeFixturePrompts() == promptsBeforeBlank, "No turn starts for it")
        try hover(try waitFor("task-card-\(blank)"))
        _ = try waitFor("task-start-button-\(blank)")

        // Send starts the task without opening it, with its saved description, once; a click
        // near the arrow's edge, inside its padded target, still presses it.
        try hover(try waitFor("task-card-\(ready)"))
        let readySend = try waitFor("task-start-button-\(ready)", timeout: .seconds(10))
        try click(readySend, atX: 0.85, y: 0.2)
        try waitUntil(timeout: .seconds(15), "Send moves the task out of Backlog") {
            try taskRecord(id: ready)?["status"] as? String != "Backlog"
        }
        try assert(exists("board-title"), "Send doesn't open the task")
        try waitForSettledTask(ready, "The started task follows the ordinary lifecycle")
        try assert(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count == 1, "The turn sends the saved description once")
        let finished = try unwrap(try taskRecord(id: ready), "task")
        try assert(finished["conversationProvider"] as? String == "claude", "The task's provider runs the turn")
        try assert(finished["savedPrompt"] as? String == Self.dependentTaskPrompt, "The task keeps its description")
        let moved = try waitFor("task-card-\(ready)", timeout: .seconds(10)) { $0.left > backlog.right }
        try assert(moved.left > backlog.right, "The card leaves Backlog")
        try hover(moved)
        try waitForAbsence("task-start-button-\(ready)")
        try attach("Started card without its Send button", elementID: "task-card-\(ready)")
        try attach("Board after Send started the task")

        // The CLI refuses a second start, a task with no description and an unknown task.
        try assert(errorCode(try runCLI(["task", "start", ready], expectedStatus: 1, extraEnvironment: environment)) == "invalid_transition", "A started task can't start again")
        try assert(claudeFixturePrompts().filter { $0 == Self.dependentTaskPrompt }.count == 1, "A started task isn't sent twice")
        let promptsBefore = claudeFixturePrompts()
        let empty = try runCLI(["task", "start", blank], expectedStatus: 2, extraEnvironment: environment)
        try assert(errorCode(empty) == "invalid_argument", "A task with no description can't start")
        try assert(((empty["error"] as? [String: Any])?["message"] as? String)?.contains("no description") == true, "The error says why")
        try assert(try taskRecord(id: blank)?["status"] as? String == "Backlog", "A task with no description stays in Backlog")
        try assert(claudeFixturePrompts() == promptsBefore, "No turn starts for it")
        try assert(errorCode(try runCLI(["task", "start", UUID().uuidString], expectedStatus: 3)) == "not_found", "An unknown task is not_found")

        // A start whose turn can't begin leaves the task Blocked, its card saying why, with its
        // description back as the draft.
        let failing = try createClaudeTask("Missing provider step")
        try hover(try waitFor("task-card-\(failing)", timeout: .seconds(10)))
        _ = try waitFor("task-start-button-\(failing)", timeout: .seconds(10))
        try assert(try cli(["task", "start", failing], extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"])["status"] as? String == "In Progress", "task start claims the task")
        // The send's own failure handling can show Blocked first; the start's message follows it.
        try waitUntil(timeout: .seconds(30), "A start whose turn can't begin leaves the task Blocked saying so") {
            let record = try taskRecord(id: failing)
            return record?["status"] as? String == "Blocked" && (record?["statusMessage"] as? String)?.hasPrefix("It couldn't start") == true
        }
        let failed = try unwrap(try taskRecord(id: failing), "task")
        try assert((failed["statusMessage"] as? String)?.contains("Claude Code wasn't found") == true, "The message names why it couldn't start")
        try assert(failed["savedPrompt"] as? String == Self.dependentTaskPrompt, "The description is kept")
        try assert(failed["hasUnsentDraft"] as? Bool == true, "The description waits as the draft for a retry")
        try assert(failed["pendingSubmittedPrompt"] as? String == nil, "Nothing is left pending")
        _ = try waitFor("task-status-message-\(failing)", timeout: .seconds(15)) { $0.label.hasPrefix("It couldn't start") }
        try hover(try waitFor("task-card-\(failing)"))
        try waitForAbsence("task-start-button-\(failing)")
        try attach("Blocked card saying it couldn't start", elementID: "task-card-\(failing)")

        // The task and chat agents' help lists it.
        for audience in ["task", "chat"] {
            let help = String(decoding: try command(cliPath, ["help", "--for", audience], status: 0, environment: baseEnvironment()), as: UTF8.self)
            try assert(help.contains("playhouse task start <task-id>"), "The \(audience) agent's help lists task start")
        }
    }

    // The submitted prompt starts through the shared ConversationManager.send, as task start does,
    // so one representative provider (Claude) covers it.
    // case-contract: test_task_prompt_submitted_starts_its_turn | task prompt <task-id> --text <prompt> --status "In Progress" --submitted true starts the task's turn at once: it answers with the task In Progress and the prompt as its submitted prompt, and the turn sends that prompt once with the task's provider. A history read while the turn launches never takes it for a prompt a restart left behind. Prompts submitted this way to several tasks one after another each run their turn to its end (Review or Waiting Response) with a thread and no restart notice, and none is left In Progress. In the window, a task started this way while the app is open shows its prompt in the transcript and finishes its turn, and its board card leaves In Progress. A submission whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, and the prompt back as the unsent draft, not In Progress.
    func test_task_prompt_submitted_starts_its_turn() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-submitted-prompt")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let restartNotice = "Playhouse restarted before"
        let taskIDs = try (1...3).map { try createClaudeTask("Submitted step \($0)") }
        _ = try waitFor("column-backlog", timeout: .seconds(10))
        for (index, taskID) in taskIDs.enumerated() {
            let started = try cli([
                "task", "prompt", taskID, "--text", "Submitted prompt \(index + 1)", "--status", "In Progress", "--submitted", "true",
            ], extraEnvironment: environment)
            try assert(started["status"] as? String == "In Progress", "The submitted prompt answers with the task In Progress")
            try assert(started["pendingSubmittedPrompt"] as? String == "Submitted prompt \(index + 1)", "The prompt is the submitted prompt")
        }
        // Opening the first task right away reconciles it while its turn launches.
        try openTask(named: "Submitted step 1")
        try waitUntil(timeout: .seconds(20), "The task shows the prompt the CLI submitted") { try transcriptMessage("Submitted prompt 1") != nil }
        try waitForSettledTask(taskIDs[0], "The submitted prompt's turn runs to its end")
        try assert(!((try taskRecord(id: taskIDs[0])?["statusMessage"] as? String ?? "").contains(restartNotice)),
                   "A launching turn isn't taken for one a restart left behind")
        try assert(try transcriptMessage("Submitted prompt 1") != nil, "The sent prompt stays in the transcript")
        try attach("Task started by the CLI shows its turn")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        _ = try waitFor("column-in-progress", timeout: .seconds(10))
        for (index, taskID) in taskIDs.enumerated() {
            try waitForSettledTask(taskID, "Submitted step \(index + 1) runs its turn to its end")
            let record = try unwrap(try taskRecord(id: taskID), "task")
            try assert(record["claudeSessionID"] as? String != nil, "The submitted prompt's turn started a thread")
            try assert(!((record["statusMessage"] as? String ?? "").contains(restartNotice)), "No restart notice")
            // Waiting Response can stack above In Progress in one column, so the card must lie
            // outside the In Progress column's rectangle, read again as the board settles.
            try waitUntil(timeout: .seconds(10), "The card leaves In Progress") {
                guard let card = try query("task-card-\(taskID)"), let inProgress = try query("column-in-progress") else { return false }
                return card.left >= inProgress.right || card.right <= inProgress.left
                    || card.top >= inProgress.bottom || card.bottom <= inProgress.top
            }
        }
        for index in 1...3 {
            try assert(claudeFixturePrompts().filter { $0 == "Submitted prompt \(index)" }.count == 1, "Each submitted prompt is sent once")
        }
        try attach("Board after the CLI-started turns finished")

        // A submission whose turn can't begin leaves the task Blocked, its card saying why, with
        // its prompt back as the draft.
        let failing = try createClaudeTask("Missing provider submission")
        try cli(["task", "draft", failing, "--text", ""])
        let claimed = try cli(["task", "prompt", failing, "--text", "Never runs", "--status", "In Progress", "--submitted", "true"],
                              extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": "none"])
        try assert(claimed["status"] as? String == "In Progress", "The submission answers with the task In Progress")
        try waitUntil(timeout: .seconds(30), "A submission whose turn can't begin says it couldn't start") {
            (try taskRecord(id: failing)?["statusMessage"] as? String ?? "").hasPrefix("It couldn't start")
        }
        let failed = try unwrap(try taskRecord(id: failing), "task")
        try assert(failed["status"] as? String == "Blocked", "The task is Blocked")
        try assert((failed["statusMessage"] as? String ?? "").contains("Claude Code wasn't found"), "The message names why it couldn't start")
        try assert(failed["savedPrompt"] as? String == "Never runs", "The prompt is the draft again")
        try assert(failed["hasUnsentDraft"] as? Bool == true, "The prompt waits as the draft for a retry")
        try assert(failed["pendingSubmittedPrompt"] == nil || failed["pendingSubmittedPrompt"] is NSNull, "No submitted prompt is left")
        _ = try waitFor("task-status-message-\(failing)", timeout: .seconds(10))
        try attach("Card of a submission whose turn couldn't start", elementID: "task-card-\(failing)")
    }
}

extension LinuxUIFixture {
    static let casesTaskDependencies: [String: LinuxUICase] = [
        "test_task_dependencies_start_after_all_pull_requests_merge": { try $0.test_task_dependencies_start_after_all_pull_requests_merge() },
        "test_task_dependencies_start_the_task_once_all_are_done": { try $0.test_task_dependencies_start_the_task_once_all_are_done() },
        "test_task_dependencies_reject_cycles_and_can_be_removed": { try $0.test_task_dependencies_reject_cycles_and_can_be_removed() },
        "test_task_start_sends_backlog_task_with_its_description": { try $0.test_task_start_sends_backlog_task_with_its_description() },
        "test_task_prompt_submitted_starts_its_turn": { try $0.test_task_prompt_submitted_starts_its_turn() },
    ]
}
