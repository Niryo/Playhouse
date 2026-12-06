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
    // case-contract: test_task_dependencies_start_the_task_once_all_are_done | task dependency add makes a task wait for other tasks, in the order they were added, skipping one it already waits for; task get lists its dependencyIDs across fresh CLI reads (an empty list for a task with none), and task dependency list names each dependency with its status, the tasks that depend on a task, and whether the task is still waiting. In the window, the task header shows Depends on: beside the task's status with a link per dependency in its status's color, and a link opens that task. While any dependency isn't Done the task stays in Backlog and no turn starts; once the last one moves to Done (by task move, or by dragging its card to Done in the window) the task starts by itself with its saved description, records when its dependencies were met, keeps its dependencies listed and follows the ordinary lifecycle, and the header shows each link as Done. It starts once: a later start-ready starts nothing. A Backlog task given dependencies that are all Done already starts at once. Agents can reach the API: task dependency add, remove and list are in the task and chat agents' help (start-ready is internal and isn't), and the auto-started turn's injected instructions tell its agent that tasks can be sequenced with task dependency.
    func test_task_dependencies_start_the_task_once_all_are_done() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-dependencies")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let first = try createClaudeTask("First step")
        let second = try createClaudeTask("Second step")
        let waiting = try createClaudeTask("Waiting step")
        try assert(try dependencyIDs(waiting) == [], "A task starts with no dependencies")

        let added = try cli(["task", "dependency", "add", waiting, "--on", first, "--on", second], extraEnvironment: environment)
        try assert((added["dependencies"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [first, second], "Dependencies keep the order they were added: \(added)")
        try assert((added["dependencies"] as? [[String: Any]])?.compactMap { $0["status"] as? String } == ["Backlog", "Backlog"], "Each dependency carries its status")
        try assert(added["waiting"] as? Bool == true && added["startedTaskIDs"] as? [String] == [], "The task waits")
        try cli(["task", "dependency", "add", waiting, "--on", first], extraEnvironment: environment)
        try assert(try dependencyIDs(waiting) == [first, second], "Adding a dependency the task has is skipped; the order stays")
        let listed = try unwrap(try cli(["task", "list"])["tasks"] as? [[String: Any]], "task list")
        try assert(listed.first { $0["id"] as? String == waiting }?["dependencyIDs"] as? [String] == [first, second], "task list carries the dependencies too")
        try assert(listed.first { $0["id"] as? String == first }?["dependencyIDs"] as? [String] == [], "A task with none lists an empty list")
        try assert((try cli(["task", "dependency", "list", first])["dependents"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [waiting], "A task lists the tasks that wait for it")
        try assert(try taskRecord(id: waiting)?["dependenciesMetAt"] == nil, "The task hasn't started")

        // The header shows Depends on: beside the status, a link per dependency in its status's color.
        try openTask(named: "Waiting step")
        _ = try waitFor("task-header-dependencies", timeout: .seconds(10))
        let status = try waitFor("task-header-status")
        let firstLink = try waitFor("task-header-dependency-\(first)") { $0.name == "First step" && $0.value == "Backlog" }
        let secondLink = try waitFor("task-header-dependency-\(second)") { $0.name == "Second step" && $0.value == "Backlog" }
        try assert(firstLink.left < secondLink.left, "Links follow the order the dependencies were added")
        try assert(abs(firstLink.midY - status.midY) < 20, "The dependencies sit beside the task's status")
        try attach("Depends on links while both dependencies wait in Backlog", elementID: "task-header-dependencies")
        try attach("Task header with Depends on beside its status")

        try seedTaskStatus("Review", taskIDs: [first, second])
        try assert(try cli(["task", "move", first, "Done"], extraEnvironment: environment)["status"] as? String == "Done", "First moves to Done")
        _ = try waitFor("task-header-dependency-\(first)") { $0.value == "Done" }
        _ = try waitFor("task-header-dependency-\(second)") { $0.value == "Review" }
        let state = try cli(["task", "dependency", "list", waiting])
        try assert((state["dependencies"] as? [[String: Any]])?.compactMap { $0["status"] as? String } == ["Done", "Review"], "dependency list reports each dependency's status")
        try assert(state["waiting"] as? Bool == true, "One unfinished dependency keeps the task waiting")
        try assert(try taskRecord(id: waiting)?["status"] as? String == "Backlog", "The task stays in Backlog")
        try assert(claudeFixturePrompts().isEmpty, "No turn starts while a dependency is unfinished")
        try attach("Depends on links colored Done and Review", elementID: "task-header-dependencies")

        // Dragging the last dependency to Done in the window starts the waiting task.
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
        _ = try waitFor("task-header-dependency-\(first)") { $0.value == "Done" }
        _ = try waitFor("task-header-dependency-\(second)") { $0.value == "Done" }
        try attach("Depends on links after both dependencies are Done", elementID: "task-header-dependencies")
        try attach("Started task header with its Done dependencies")
        try click(waitFor("task-header-dependency-\(first)"))
        _ = try waitFor("task-view-title", timeout: .seconds(40)) { $0.label == "First step" }
        try waitForAbsence("task-header-dependencies")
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
        try assert(try cli(["task", "dependency", "add", late, "--on", first], extraEnvironment: environment)["startedTaskIDs"] as? [String] == [late], "A task whose dependencies are all Done already starts at once")
        try waitForSettledTask(late, "The late task runs")
    }

    // case-contract: test_task_dependencies_reject_cycles_and_can_be_removed | A task can't depend on itself or on a task that depends on it, directly or only through other tasks (a chain C→B→A rejects A depending on C); an unknown task is not_found, and dependency add or remove without --on is rejected; each leaves the dependencies as they were. task dependency remove stops a task waiting for the named tasks, keeping the rest in order, and rejects a task it doesn't wait for; the window's header drops the removed link, and a task with no dependencies shows no Depends on:. Removing the last unfinished dependency starts the task when the rest are Done. Deleting a task's last unfinished dependency starts it when the rest are Done. Deleting a task takes it off every task that depended on it. A task whose dependencies are all Done but that has no description is left Blocked saying so, and no turn starts.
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
        try assert(try query("task-header-dependencies") == nil, "A task with no dependencies shows no Depends on:")
        try openTask(named: "Top step")
        _ = try waitFor("task-header-dependencies", timeout: .seconds(10))
        _ = try waitFor("task-header-dependency-\(middle)")
        _ = try waitFor("task-header-dependency-\(base)")
        try attach("Top step depends on Middle and Base", elementID: "task-header-dependencies")

        let removed = try cli(["task", "dependency", "remove", top, "--on", middle])
        try assert((removed["dependencies"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [base], "Removing one dependency keeps the rest")
        try waitForAbsence("task-header-dependency-\(middle)")
        _ = try waitFor("task-header-dependency-\(base)")
        try assert((try cli(["task", "dependency", "list", middle])["dependents"] as? [[String: Any]])?.isEmpty == true, "The removed dependency no longer lists the task")
        try attach("Header after removing the Middle dependency", elementID: "task-header-dependencies")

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
        try attach("Top step started once its remaining dependency was Done", elementID: "task-header-dependencies")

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
        try openTask(named: "Blank step")
        _ = try waitFor("task-status-message", timeout: .seconds(10)) { $0.label.contains("no description") }
        try attach("Task with no description left Blocked after its dependencies")
    }
}

extension LinuxUIFixture {
    static let casesTaskDependencies: [String: LinuxUICase] = [
        "test_task_dependencies_start_the_task_once_all_are_done": { try $0.test_task_dependencies_start_the_task_once_all_are_done() },
        "test_task_dependencies_reject_cycles_and_can_be_removed": { try $0.test_task_dependencies_reject_cycles_and_can_be_removed() },
    ]
}
